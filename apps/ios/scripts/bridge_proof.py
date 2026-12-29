"""What is still wrong with the bridges, measured, for `prove-bridges.py --worst`: how each end meets the land and its way, decks under the land, piers that stand where none can, and OpenStreetMap's bridges that have no deck here. Each finding has a weight, by what is seen of it: the kind of way, and how much it is off."""

import collections, json, math
import numpy as np
from scipy.spatial import cKDTree
import bridge_build, bridge_scan, bridge_walls
from bridge_file import FOOT, PYLON
from bridge_gaps import APART, LANE, MOTORWAY, NARROW, PATH, RAIL, ROAD, ROADS, STAIRS, TRAM, _heights, at, loose, run
from bridge_ends import _near, off_its_way
from bridge_sources import osm
from swiss_land import degrees, land, metres, surface

RAILS = (RAIL, NARROW, TRAM)
NAMES = ["rail", "narrow", "motorway", "road", "lane", "path", "stairs", "tram"]
# How much a metre counts there: trains and big roads are seen by all.
WEIGHT = {RAIL: 4, NARROW: 4, TRAM: 3, MOTORWAY: 4, ROAD: 3, LANE: 1.5, PATH: 0.7, STAIRS: 0.4}
# Metres from which on an end is a step.
STEP = 0.3
# Metres two decks that meet may lie apart in height, where one of them was moved: some centimetres of rounding.
TOGETHER = 0.06
# Metres of room under a deck for a car, for how long two may have less, and how far the deck above may bend away from a straight one below.
ROOM, ALONG, BENT = 3.6, 16, 1.0
# Metres a lane may reach over its slab's edge, and for how long: where two part, the edge has to cross one of them.
IN_LANE, CROSSES = 0.3, 12
# How much of a covered bridge's length its deck may reach through a wall: a corner of a house, where two meet.
OUT_FOR = 0.2
OTHERS = {
    "rail": "railway",
    "light_rail": "railway",
    "subway": "railway",
    "narrow_gauge": "narrow gauge",
    "tram": "tram",
    "funicular": "funicular",
}
WAYS = {
    **dict.fromkeys(("motorway", "motorway_link", "trunk", "trunk_link"), "motorway"),
    **dict.fromkeys(
        ("primary", "secondary", "tertiary", "primary_link", "secondary_link", "tertiary_link"), "main road"
    ),
    **dict.fromkeys(("residential", "unclassified", "living_street", "service", "road", "pedestrian"), "street"),
    **dict.fromkeys(("cycleway", "footway", "steps"), "foot, cycle"),
    **dict.fromkeys(("track", "path", "bridleway"), "track, path"),
}
# What an end in the air may have beyond it, so that it is right as it is (`bridge_gaps.loose`); and what is likely right, but nobody has looked at each.
RIGHT = ("at another deck", "at a lift", "stairs go on", "a tunnel", "at a house", "a landmark")
LIKELY = ("the way ends there", "its way stays over the land", "over water")
CLASSES = {
    "railway": RAIL,
    "narrow gauge": NARROW,
    "tram": TRAM,
    "funicular": NARROW,
    "motorway": MOTORWAY,
    "main road": ROAD,
    "street": LANE,
    "foot, cycle": PATH,
    "track, path": PATH,
}


def steps(f, lines, road, rail, kept):
    """How far each free end is from the land, and how the joined ones meet the next one. One that goes into a tunnel's mouth lies under the land, one at a house or a lift over it.
    - Returns: rows for the list of the worst, and prints how many there are of each kind"""
    free = [
        (n, e)
        for n in range(len(lines))
        for e in (0, 1)
        if not f["joined"][n] >> e & 1 and f["way"][n] != STAIRS and not f["climbs"][n]
    ]
    q = np.array([lines[n][-e] for n, e in free])
    over = q[:, 2] - _heights(q, surface, kept)
    kind = f["way"][[n for n, _ in free]]
    rides = np.isin(kind, (*RAILS, MOTORWAY, ROAD, LANE))
    for name, these in (("rails and roads", rides), ("paths", ~rides)):
        o = np.abs(over[these])
        print(
            f"  {these.sum()} free ends of {name}: {np.nansum(o > STEP)} are more than {STEP} m over or under the land, {np.nansum(o > 1)} more than 1 m, {np.nansum(o > 2.5)} more than 2.5 m"
        )
    word = {(n, e): w for n, e, _, w in loose(rail, road, f["id"], f["way"], f["width"], lines, f["joined"])}
    into = np.zeros(len(q), bool)
    for l in (road, rail):
        dark = np.flatnonzero(
            np.isin(l.kinds["KUNSTBAUTE"], ("Tunnel", "Galerie", "Unterfuehrung", "Gedeckte Bruecke"))
        )
        far, _ = cKDTree(np.concatenate([l.points[l.first[dark]], l.points[l.first[dark + 1] - 1]])).query(q)
        into |= far < 6
    out, open_ = [], 0
    for (n, e), k, o, p, dark in zip(free, kind, over, q, into):
        w = word.get((n, e), "")
        if not abs(o) > 0.6 or o < 0 and dark or w.startswith(RIGHT):
            continue
        open_ += abs(o) > 1
        out.append(
            (
                WEIGHT[int(k)] * min(abs(o), 6) * (0.3 if w.startswith(LIKELY) else 1),
                f"ends {abs(o):.1f} m {'over' if o > 0 else 'under'} the land" + (f" ({w})" if w else ""),
                n,
                p,
            )
        )
    print(
        f"  {open_} of those more than 1 m off are neither at a tunnel's mouth nor at a house, a lift, stairs or another deck"
    )
    # Two that go on into each other, end to end.
    ends = np.array([l[-e] for l in lines for e in (0, 1)])
    joined = np.array([f["joined"][n] >> e & 1 for n in range(len(lines)) for e in (0, 1)], bool)
    a, b = cKDTree(ends[:, :2]).query_pairs(1.0, output_type="ndarray").T
    same = (
        joined[a]
        & joined[b]
        & (a // 2 != b // 2)
        & (np.isin(f["way"][a // 2], RAILS) == np.isin(f["way"][b // 2], RAILS))
    )
    a, b = a[same], b[same]
    z = np.abs(ends[a, 2] - ends[b, 2])
    print(
        f"  of {len(z)} joints of two decks {(z > STEP).sum()} have a step of more than {STEP} m (up to {z.max(initial=0):.1f} m: they lie over each other)"
    )
    return out


def parted(f, lines, raw, names=("rail", "road")):
    """Where the laser scan moved a deck: what joins it, on the way or at an end, has to be as near to it as the survey has the two.
    - Parameter raw: rails and roads as the survey has them (`survey(by_scan=False)`)
    - Returns: what has come apart"""
    if not bridge_scan.TABLE.exists():
        return []
    rows, by, apart, met = json.loads(bridge_scan.TABLE.read_text()), collections.defaultdict(list), [], 0
    for n, i in enumerate(f["id"].tolist()):
        by[i].append(n)
    for l, name in zip(raw, names):
        ids = l.t["id"].astype(int)
        moved = np.flatnonzero(np.isin(ids, [int(r[1], 16) for r in rows if r[0] == name]))
        of, p = np.repeat(np.arange(len(l)), l.t["counts"]), l.points
        tips = np.concatenate([l.first[:-1], l.first[1:] - 1])[np.tile(l.t["counts"] > 1, 2)]
        tree = cKDTree(p[tips])
        for i in moved.tolist():
            for q, near in zip(l[i], tree.query_ball_point(l[i], 0.12)):
                for j in {int(of[tips[k]]) for k in near} - {i}:
                    # (the decks of the two that come to this place; roads with two carriageways lie some metres beside the survey's line)
                    here = [
                        [h for h, off in (_there(lines[n], q) for n in by[int(ids[o])]) if off < 0.5] for o in (i, j)
                    ]
                    if not all(here):
                        continue
                    met += 1
                    d = min(abs(a - b) for a in here[0] for b in here[1])
                    if d > TOGETHER:
                        apart.append(
                            f"{ids[i]:08X} and {ids[j]:08X} meet at {q[0]:.0f}, {q[1]:.0f} and are {d:.2f} m apart in height"
                        )
    print(
        f"  {len(rows)} lines were moved by the laser scan; of {met} places where two decks meet on one of them {len(apart)} have come apart by more than {TOGETHER} m"
    )
    return sorted(set(apart))


def _there(l, q):
    """The height of a deck at the place nearest to q, and how far beside that is."""
    a, d = l[:-1], np.diff(l, axis=0)
    t = np.clip(((q[:2] - a[:, :2]) * d[:, :2]).sum(1) / np.maximum((d[:, :2] ** 2).sum(1), 1e-9), 0, 1)
    p = a + d * t[:, None]
    off = np.hypot(*(p[:, :2] - q[:2]).T)
    k = int(off.argmin())
    return float(p[k, 2]), float(off[k])


def beside(f, lines, road, rail):
    """How far the free ends are to the side of the next way of the survey's at their height."""
    free = [
        (n, e)
        for n in range(len(lines))
        for e in (0, 1)
        if not f["joined"][n] >> e & 1 and f["way"][n] not in (PATH, STAIRS)
    ]
    q, rides = np.array([lines[n][-e] for n, e in free]), np.isin(f["way"][[n for n, _ in free]], RAILS)
    off = off_its_way(q, rides, rail, road)
    print(
        f"  {len(off)} free ends of rails and roads lie beside the way that goes on there: half within {np.median(off):.2f} m, 99 of 100 within {np.quantile(off, 0.99):.1f} m, {(off > 0.5).sum()} more than 0.5 m"
    )
    return [
        (WEIGHT[int(f["way"][n])] * min(o, 6), f"ends {o:.1f} m beside its way", n, p)
        for o, (n, _), p in zip(off, free, q)
        if 0.7 < o < 30
    ]


def buried(f, lines, road, rail, kept):
    """Decks that lie under the land somewhere between their ends; those in a gallery or under a roof do."""
    P, of = [], []
    roofed = {
        int(v)
        for l in (road, rail)
        for v in l.t["id"][
            np.isin(l.kinds["KUNSTBAUTE"], ("Bruecke mit Galerie", "Gedeckte Bruecke", "Galerie", "in/auf Gebaeude"))
        ]
    }
    for n, l in enumerate(lines):
        r = run(l)[-1]
        if r < 14 or int(f["id"][n]) in roofed:
            continue
        s = np.arange(5, r - 4.9, 4.0)
        P.append(at(l, s))
        of.append(np.full(len(s), n))
    P, of = np.concatenate(P), np.concatenate(of)
    under = _heights(P, land, kept) - P[:, 2]
    deep = np.nan_to_num(under) > STEP
    n = np.bincount(of[deep], minlength=len(lines)) * 4
    most = np.zeros(len(lines))
    np.maximum.at(most, of, np.nan_to_num(under))
    print(
        f"  {deep.sum() * 4 / 1000:.1f} km of {len(P) * 4 / 1000:.0f} km of decks lie more than {STEP} m under the land, on {(n > 0).sum()} of them"
    )
    worst = np.zeros(len(lines), int)
    worst[of] = np.arange(len(of))
    for i in np.flatnonzero(deep):
        if under[i] >= most[of[i]]:
            worst[of[i]] = i
    return [
        (
            WEIGHT[int(f["way"][i])] * min(most[i], 6) * min(1, n[i] / 20),
            f"lies up to {most[i]:.1f} m under the land for {n[i]} m",
            i,
            P[worst[i]],
        )
        for i in np.flatnonzero((n > 7) & (most > 0.6))
    ]


def edge_in_lane(f):
    """Where a slab's edge lies inside a way it carries, or short of it: its parapet would stand on the lane, and the lane hangs in the air.
    - Returns: metres with the edge in the lane, metres of lanes wholly beside the slab, and the places [(metres, of them with the edge in the lane, the farthest, the way's number, x, y)]"""
    first, spines, slabs = f["body_first"], f["spine"], {}
    flat = lambda l: np.column_stack([*metres(l[:, 0], l[:, 1]), l[:, 2]])
    begins = np.concatenate([[0], np.cumsum(f["counts"])])
    out = []
    for i in np.flatnonzero((f["body"] >= 0) & (f["way"] != STAIRS)):
        k = int(f["body"][i])
        if k not in slabs:
            s = spines[first[k] : first[k + 1]]
            slabs[k] = flat(s)[:, :2], s[:, 3:5]
        (m, edges), l = slabs[k], flat(f["line"][begins[i] : begins[i + 1]])
        q = at(l, np.arange(0.5, max(run(l)[-1], 0.6), 1.0))[:, :2]
        d = np.diff(m, axis=0)
        long = np.maximum(np.hypot(*d.T), 1e-9)
        d = d / long[:, None]
        u = q[:, None] - m[:-1]
        ahead, off = (u * d).sum(2), u[:, :, 0] * d[:, 1] - u[:, :, 1] * d[:, 0]
        within = np.clip(ahead, 0, long)
        j, n = np.hypot(off, ahead - within).argmin(1), np.arange(len(q))
        t, off, there = within[n, j] / long[j], off[n, j], np.abs(ahead - within)[n, j] < 0.05
        side = np.where(
            off > 0, edges[j, 1] * (1 - t) + edges[j + 1, 1] * t, edges[j, 0] * (1 - t) + edges[j + 1, 0] * t
        )
        # (how far the lane's outer edge is beyond the slab's; its inner one, where that is beyond it, too)
        beyond = np.abs(off) + f["width"][i] / 2 - side
        wrong = there & (beyond > IN_LANE)
        if wrong.any():
            w = int(np.where(wrong, beyond, 0).argmax())
            out.append(
                (
                    int(wrong.sum()),
                    int((wrong & (beyond <= f["width"][i])).sum()),
                    float(beyond[w]),
                    f"{f['id'][i]:08X}",
                    *q[w].tolist(),
                )
            )
    return sum(o[1] for o in out), sum(o[0] - o[1] for o in out), sorted(out, reverse=True)


def in_walls(f, lines, survey, cache):
    """Decks of covered bridges that stick out through the walls of their house, for `OUT_FOR` of their length. - Returns: what is wrong"""
    roofed = bridge_walls.covered(survey)
    its = [i for i in range(len(lines)) if int(f["id"][i]) in roofed]
    found, bad, inside, at_all = bridge_walls.houses(cache, survey), [], 0, 0
    first, alone = (
        f["body_first"],
        {k for k, n in collections.Counter(f["body"][f["body"] >= 0].tolist()).items() if n == 1},
    )
    for i in its:
        k = int(f["body"][i])
        if k >= 0 and k not in alone:
            continue
        q = f["spine"][first[k] : first[k + 1]]
        l = (
            np.column_stack([*metres(q[:, 0], q[:, 1]), q[:, 2:]])
            if k >= 0
            else np.column_stack([lines[i], np.broadcast_to(f["width"][i] / 2 + f["margins"][i], (len(lines[i]), 2))])
        )
        if (r := bridge_walls.room(l[:, :3], found)) is None:
            continue
        s, *wall = r
        out = np.maximum(*(np.interp(s, run(l), l[:, c]) - w for c, w in zip((3, 4), wall)))
        inside, at_all = inside + 1, at_all + (out > 0.05).any()
        if (out > 0.05).mean() > OUT_FOR:
            bad.append(
                (
                    float(np.median(out[out > 0.05])),
                    f"{f['id'][i]:08X} ({NAMES[f['way'][i]]}, {run(l)[-1]:.0f} m) sticks out of its house by {np.median(out[out > 0.05]):.1f} m, over {(out > 0.05).mean() * 100:.0f} % of its length",
                )
            )
    print(
        f"  {len(its)} covered bridges, {inside} of them between the walls of a house: {at_all} decks go through a wall somewhere, {len(bad)} for more than a {round(1 / OUT_FOR)}th of their length"
    )
    return [w for _, w in sorted(bad, reverse=True)]


def doubled(f, lines):
    """Two decks where there is one: a way for wheels right over another with less room than a car needs, for `ALONG` metres and more; and a line that runs straight from bank to bank under the bent deck of a bridge with two of them, `BENT` metres and more off its bend.
    - Returns: what is wrong"""
    kind, off = f["way"], ~np.isin(f["way"], (PATH, STAIRS))
    P = [at(l, np.arange(1, max(1.1, run(l)[-1]), 2.0)) for l in lines]
    of, s = np.repeat(np.arange(len(P)), [len(p) for p in P]), np.concatenate([np.arange(len(p)) * 2.0 for p in P])
    D = np.concatenate([np.gradient(p[:, :2], axis=0) if len(p) > 1 else np.ones((len(p), 2)) for p in P])
    D, P = D / np.maximum(np.hypot(*D.T), 1e-9)[:, None], np.concatenate(P)
    tree, first = cKDTree(P[:, :2]), np.searchsorted(of, np.arange(len(lines) + 1))
    a, b = tree.query_pairs(2.0, output_type="ndarray").T
    a, b = np.where(P[a, 2] > P[b, 2], a, b), np.where(P[a, 2] > P[b, 2], b, a)
    room = P[a, 2] - P[b, 2]
    # (rails beside each other are higher in a bend; two ways that part come from one height)
    ok = (
        (of[a] != of[b])
        & (room > 0.8)
        & (room < ROOM)
        & (np.abs((D[a] * D[b]).sum(1)) > 0.95)
        & off[of[a]]
        & off[of[b]]
    )
    under, bad = collections.defaultdict(set), []
    for i, j, k in zip(of[a[ok]].tolist(), of[b[ok]].tolist(), b[ok].tolist()):
        under[i, j].add(k)
    for (i, j), there in under.items():
        if len(there) * 2 >= ALONG:
            bad.append(
                f"{f['id'][i]:08X} runs right over {f['id'][j]:08X} for {len(there) * 2} m with less than {ROOM} m between them"
            )
    level = 0
    for i, l in enumerate(lines):
        r = run(l)
        if (
            r[-1] < 40
            or f["cut"][i]
            or not off[i]
            or np.abs(l[:, 2] - np.interp(r, r[[0, -1]], l[[0, -1], 2])).max() > 0.15
        ):
            continue
        above = collections.defaultdict(lambda: collections.defaultdict(list))
        for k in range(first[i], first[i + 1]):
            for m in tree.query_ball_point(P[k, :2], 7.0):
                if of[m] != i and 3 < P[m, 2] - P[k, 2] < 12 and off[of[m]]:
                    above[int(of[m])][s[k]].append(P[m, 2] - P[k, 2])
        bends = [0.0]
        for d in above.values():
            if len(d) * 2 < 0.5 * r[-1]:
                continue
            x = np.array(sorted(d))
            z = np.array([min(d[v]) for v in x])
            bends.append(float(np.ptp(z - np.polyval(np.polyfit(x, z, 1), x))))
        level += len(bends) > 1
        if max(bends) > BENT:
            bad.append(
                f"{f['id'][i]:08X} runs straight from bank to bank, {max(bends):.1f} m off the bend of the deck above it"
            )
    print(
        f"  {len(bad)} decks lie on another one or run straight under a bent one; {level} straight ones run along under another deck"
    )
    return bad


def standing(f, lines, road, rail):
    """What holds them: how many are known, and piers that stand on a road or a track. - Returns: rows, and what is wrong"""
    first, spines = f["body_first"], f["spine"]
    P, D, who, given, bad = [], [], [], [], []
    for (what, i), b in f["builds"].items():
        if what == "body":
            s = spines[first[i] : first[i + 1]]
            l, n = np.column_stack([*metres(s[:, 0], s[:, 1]), s[:, 2]]), int(np.flatnonzero(f["body"] == i)[0])
        else:
            l, n = lines[i], i
        r = run(l)
        for p in b.supports:
            if not 0 <= p.at <= r[-1] + 0.3:
                bad.append(f"{f['id'][n]:08X}: a support {p.at:.0f} m along a deck of {r[-1]:.0f} m")
            q, d = at(l, [p.at])[0], at(l, [min(r[-1], p.at + 0.5)])[0, :2] - at(l, [max(0, p.at - 0.5)])[0, :2]
            d = d / max(1e-9, np.hypot(*d))
            P.append(q + [d[1] * p.beside, -d[0] * p.beside, 0])
            D.append(d)
            who.append(n)
            given.append(b.measured or p.long > 0)
    if not P:
        print("  what holds them is not in the file")
        return [], bad
    P, D, who, given = np.array(P), np.array(D), np.array(who), np.array(given)
    builds = list(f["builds"].values())
    print(
        f"  what holds {len(builds)} bridges is in the file: {sum(b.measured for b in builds)} measured whole, {sum(any(p.long for p in b.supports) and not b.measured for b in builds)} in part, {sum(not b.supports for b in builds)} span from end to end; {len(P)} supports, {given.sum()} of them measured"
    )
    on = np.zeros(len(P), bool)
    # (a train needs 2.2 m to either side of its track's middle; 0.4 m of a way's edge are left out below)
    for l, width in ((road, None), (rail, 5.2)):
        some = _near((l,), P)[0]
        some = some[l.kinds["KUNSTBAUTE"][some] != "Tunnel"]
        wide = (
            np.array([ROADS.get(a, (0, 0))[1] for a in l.kinds["OBJEKTART"][some]])
            if width is None
            else np.full(len(some), width)
        )
        some, wide = some[wide > 0], wide[wide > 0]
        half = np.zeros(len(l.first))
        half[some] = wide / 2
        a, b, of = l.pieces(some, 1.0)
        far, k = cKDTree(((a + b) / 2)[:, :2]).query(P[:, :2], 8, distance_upper_bound=6.0)
        ok = np.isfinite(far)
        k = np.where(ok, k, 0)
        # (a walk on a deck of its own along under this one is held by its piers, or they stand in the middle of it)
        walk = np.array(
            [width is None and ROADS.get(a, (0, 0))[0] == PATH for a in l.kinds["OBJEKTART"]], bool
        ) & np.isin(l.kinds["KUNSTBAUTE"], ("Bruecke", "Bruecke mit Galerie"))
        e = (b - a)[k, :2]
        walk = walk[of[k]] & (np.abs((e * D[:, None]).sum(2)) > 0.96 * np.hypot(*np.moveaxis(e, 2, 0)))
        # (and a steep funicular's own track, two metres lower a little further on, is as high as the deck beside the pier)
        beside = a[k, 2] + (b - a)[k, 2] * ((P[:, None, :2] - a[k, :2]) * e).sum(2) / np.maximum((e**2).sum(2), 1e-9)
        on |= (ok & ~walk & (far < half[of[k]] - 0.4) & (P[:, 2:3] - a[k, 2] > 2.5) & (P[:, 2:3] - beside > 1.0)).any(1)
    print(
        f"  {on[~given].sum()} of those worked out stand on a road or a track, and {on[given].sum()} of the measured ones (a pavement, a wide verge, a road newer than the survey)"
    )
    bad += [
        f"{f['id'][n]:08X}: a pier nobody has measured stands on a road or a track at {p[0]:.0f}, {p[1]:.0f}"
        for n, p, o, g in zip(who, P, on, given)
        if o and not g
    ]
    return [
        (WEIGHT[int(f["way"][n])], "a pier on a road or a track", n, p)
        for n, p, o, g in zip(who, P, on, given)
        if o and not g
    ], bad


class Held:
    """The bridges of a finished file, each from one end to the other as `bridge_build.Chains` has them: its structure, and where something holds it."""

    def __init__(self, f, words):
        """- Parameter words: the names of the structures"""
        flat = lambda l: np.column_stack([*metres(l[:, 0], l[:, 1]), l[:, 2]])
        first, spines, own = f["body_first"], f["spine"], np.flatnonzero(f["body"] < 0)
        line = flat(f["line"])
        side = f["width"][:, None] / 2 + f["margins"]
        self.c = c = bridge_build.Carriers(
            [
                (("body", i), flat(spines[a:b]), spines[a:b, 3], spines[a:b, 4])
                for i, (a, b) in enumerate(zip(first[:-1], first[1:]))
            ]
            + [(("piece", int(i)), line[f["first"][i] : f["first"][i + 1]], *side[i]) for i in own]
        )
        on = np.full(len(f["bodies"]), -1)
        on[f["body"][::-1]] = np.arange(len(f["body"]))[::-1]
        # (one piece that names it, and of a body most of what runs on it)
        self.piece = [int(on[i]) if what == "body" else i for what, i in c.keys]
        self.word = [words[int(f["body_structure"][i] if what == "body" else f["structure"][i])] for what, i in c.keys]
        self.banks = {n for n, w in enumerate(self.word) if w in ("dam", "ramp")}
        self.chains, self.f = bridge_build.Chains(c, self.banks), f

    def name(self, k):
        return f"{self.f['id'][self.piece[self.chains.all[k][0][0]]]:08X}"

    def published(self, table):
        """Which of its chains each of the well-known bridges is."""
        return bridge_build.published(
            self.c,
            self.chains,
            self.word,
            table,
            {
                n
                for n, k in enumerate(self.c.keys)
                if k in self.f["builds"] and any(p.long for p in self.f["builds"][k].supports)
            },
        )

    def rows(self, table):
        """Of its chains those of which the width of every opening is published."""
        return {k: {"spans": spans} for k, spans in bridge_build.in_rows(self.c, self.chains, table).items()}

    def supports(self, k):
        """Of one of the chains: [(metres along it, support)], whether each of its carriers is measured whole, and its length."""
        out, before, whole = [], 0.0, []
        for i, back in self.chains.all[k]:
            b, l = self.f["builds"].get(self.c.keys[i]), float(self.c.long[i])
            whole.append(b is not None and b.measured)
            for p in b.supports if b else ():
                out.append((before + (l - p.at if back else p.at), p))
            before += l
        return sorted(out, key=lambda q: q[0]), all(whole), before


def _openings(held, k):
    """Where one of them opens, and whether that is one great arch or hangs from ropes. - Returns: [(from, to, whether)]"""
    at_, _, long = held.supports(k)
    places = bridge_build._places([p._replace(at=a) for a, p in at_], long)
    feet = [a for a, p in at_ if p.kind == FOOT]
    arches = list(zip(feet[::2], feet[1::2]))
    is_held = any(p.kind == PYLON for _, p in at_)
    return [
        (a, b, is_held or any(u - 1 < (a + b) / 2 < v + 1 for u, v in arches)) for a, b in zip(places, places[1:])
    ], arches


def _over(held, ks, kept):
    """Of these chains the metres over the land every 2 m. - Returns: {chain: (metres along it, metres over the land)}"""
    ways = {k: held.chains.stations(held.chains.all[k]) for k in sorted(ks)}
    if not ways:
        return {}
    every = {k: np.arange(0, len(w[0]), 2) for k, w in ways.items()}
    p = np.concatenate([held.c.p[ways[k][0][w]] for k, w in every.items()])
    over = np.split(
        np.nan_to_num(p[:, 2] - (_heights(p, land, kept) if kept else land(p[:, :2]))),
        np.cumsum([len(w) for w in every.values()])[:-1],
    )
    return {k: (ways[k][1][w], o) for (k, w), o in zip(every.items(), over)}


def as_published(held, table, kept, but):
    """The well-known bridges against what is published of them: the structure, no opening wider than its widest one, no fewer openings than it has.
    - Parameters: kept: a file for heights, or None; but: {name: why it is right that it differs}
    - Returns: what is not as it should be"""
    of, bad, count, used = held.published(table), [], collections.Counter(), set()
    over = _over(held, of, kept)
    for k, x in sorted(of.items(), key=lambda q: q[1]["name"]):
        words = {held.word[i] for i, _ in held.chains.all[k]}
        spans, arches = _openings(held, k)
        # (its last metres may lie on the ground)
        high = over[k][0][over[k][1] > 1]
        if len(high):
            spans = [
                (max(a, high[0] - 1), min(b, high[-1] + 1), g)
                for a, b, g in spans
                if min(b, high[-1] + 1) - max(a, high[0] - 1) > 3
            ] or spans
        widest, whole, long = (
            max([b - a for a, b, _ in spans] + [b - a for a, b in arches]),
            held.supports(k)[1],
            held.supports(k)[2],
        )
        say, near = [], x.get("length", long) * 1.3 > long
        if x.get("structure") and x["structure"] not in words:
            say.append(f"{' and '.join(str(w) for w in words)}, not {x['structure']}")
        if x.get("span") and widest > bridge_build.as_wide(x["span"]):
            say.append(f"opens {widest:.0f} m wide, not {x['span']:.0f}")
        if x.get("span") and not whole and near and widest < 0.8 * x["span"] - 4:
            say.append(f"opens {widest:.0f} m wide only, not {x['span']:.0f}")
        if x.get("span") and len(arches) > (m := len(as_wide_as(x, long))):
            say.append(f"opens in {len(arches)} great arches, not {m}")
        if near and len(spans) < x.get("openings", 0):
            say.append(f"has {len(spans)} openings, not {x['openings']}")
        for w in say:
            count["openings" if w.startswith("has") else "span" if w.startswith("opens") else "structure"] += 1
        if say and x["name"] in but:
            used.add(x["name"])
        elif say:
            bad.append(f"{x['name']} ({held.name(k)}): " + ", ".join(say))
    print(
        f"  of {len(table)} well-known bridges {len({x['name'] for x in of.values()})} are here; not as published: "
        + ", ".join(f"{count[w]} by their {w}" for w in ("structure", "span", "openings"))
        + f"; {len(used)} bridges of them for a reason"
    )
    return bad + [
        f"{n}: is as published by now, so it needs no word"
        for n in but
        if n not in used and any(x["name"] == n for x in of.values())
    ]


def aside(f):
    """Measured supports that stand beside their deck and hold another one: farther out than a cap or a drawn edge explains, or a wall with no more than its very edge under it. - Returns: what is wrong"""
    first, spine_first, bad, many = np.r_[f["first"], len(f["line"])], np.r_[f["body_first"], len(f["spine"])], [], 0
    for (what, i), b in f["builds"].items():
        mine = [p for p in b.supports if p.long]
        if not mine:
            continue
        l = f["spine"][spine_first[i] : spine_first[i + 1]] if what == "body" else f["line"][first[i] : first[i + 1]]
        r = run(np.column_stack([*metres(l[:, 0], l[:, 1]), l[:, 2]]))
        name = f"{int(f['id'][np.flatnonzero(f['body'] == i)[0] if what == 'body' else i]):08X}"
        for p in mine:
            left, right = (
                (np.interp(p.at, r, l[:, 3]), np.interp(p.at, r, l[:, 4]))
                if what == "body"
                else f["width"][i] / 2 + f["margins"][i]
            )
            many += 1
            over, out = (
                min(p.beside + p.wide / 2, right) - max(p.beside - p.wide / 2, -left),
                max(-left - p.beside, p.beside - right),
            )
            # (the file has decimetres)
            if over < 0.45 and out > (0.05 if p.wide > 3 else 1.1):
                bad.append(f"{name}: a measured pier {p.at:.0f} m along stands {out:.1f} m beside its deck")
    print(f"  {len(bad)} of {many} measured supports stand beside the deck they are said to hold")
    return bad


# No bridge in the country without an arch or ropes opens wider than the Biaschina viaduct's 160 m: a wider one lacks a pier, or somebody has published it.
GIRDER = 165.0


def as_wide_as(fact, long):
    """Of the openings of a well-known bridge those whose width is published, in metres, each of them once: the widest one, or all if so many as it has are as wide as that together."""
    if "spans" in fact:
        return list(fact["spans"])
    if "span" not in fact:
        return []
    n = fact.get("openings", 1)
    return [fact["span"]] * (n if n * fact["span"] <= 1.1 * fact.get("length", long) else 1)


def is_surveyed(real, a, b, high):
    """Whether the survey has an opening as it is, by limits that are the prover's own and not those of `bridge_build.py`. - Parameters: real: where the measured piers stand, with both ends; high: metres over the land
    - Returns: why, or None"""
    on = [min(range(len(real)), key=lambda n: abs(real[n] - x)) for x in (a, b)]
    is_pier = [0 < n < len(real) - 1 and abs(real[n] - x) < 3 for n, x in zip(on, (a, b))]
    if not any(is_pier) or b - a > GIRDER:
        return None
    gaps = np.diff(real)
    if on[1] - on[0] == 1 and all(abs(real[n] - x) < 3 for n, x in zip(on, (a, b))):
        # (the widest one between two that are not much narrower, or one of those)
        is_main = lambda k: (
            0 < k < len(gaps) - 1
            and min(gaps[k - 1], gaps[k + 1]) >= 0.35 * gaps[k]
            and max(gaps[k - 1], gaps[k + 1]) <= 1.5 * gaps[k]
        )
        if is_main(on[0]) or any(is_main(k) and gaps[on[0]] <= 1.2 * gaps[k] for k in (on[0] - 1, on[0] + 1)):
            return "a main span between measured piers"
    others = np.delete(gaps, on[0]) if on[0] < len(gaps) and len(gaps) > 1 else gaps
    return "beside a measured pier" if b - a <= max(60.0, 2.5 * float(np.median(others)), 1.6 * high) else None


def too_wide(held, table, kept, survey, but, most=2.5):
    """Openings more than so many times as wide as is usual where the deck is over the land: a pier lacks there, unless it is as wide as is published, hangs from ropes, is one arch or lies beside a measured pier of a bridge where
    others are not much narrower or is a main span (`is_surveyed`), or no pier can help at all, for a road or a track as wide as the deck runs along below. What is published counts for as many openings as it says, the others are
    as wide as is usual.
    - Parameters: table: the well-known bridges; kept: a file for heights; survey: rails, roads, waters; but: {number: why it is so}
    - Returns: what is wrong"""
    c, rows, of = held.c, [], {**held.published(table), **held.rows(table)}
    for k, chain in enumerate(held.chains.all):
        if chain[0][0] in held.banks or not any(held.c.keys[i] in held.f["builds"] for i, _ in chain):
            continue
        rows += [(k, a, b) for a, b, _ in _openings(held, k)[0] if b - a > most * 10]
    over = _over(held, {r[0] for r in rows}, kept)
    wide, why, left = [], collections.Counter(), {}
    # (the widest one first: what is published of a bridge is for that one)
    for k, a, b in sorted(rows, key=lambda r: r[1] - r[2]):
        chain, fact, (at_, _, long), (s, o) = held.chains.all[k], of.get(k, {}), held.supports(k), over[k]
        word = fact.get("structure") or next((held.word[i] for i, _ in chain if held.word[i]), None)
        high = float(np.percentile(o, 90))
        span = bridge_build.usual(
            int(held.f["way"][held.piece[max((i for i, _ in chain), key=lambda i: c.long[i])]]), word, high
        )
        # (where the land comes up to the deck it holds it: the widest stretch without)
        ends = np.concatenate([[a], s[(s > a) & (s < b) & (o <= bridge_build.LOW)], [b]])
        n = int(np.diff(ends).argmax())
        u, v = float(ends[n]), float(ends[n + 1])
        if v - u <= most * span:
            continue
        real = bridge_build._places([p._replace(at=x) for x, p in at_ if p.long], long)
        tops = float(o[(s >= u) & (s <= v)].max(initial=0))
        if k not in left:
            left[k] = as_wide_as(fact, long)
        fits = min((w for w in left[k] if 0.6 * w < b - a <= 1.25 * w + 4), default=None)
        # (it has as many as are published: none is wider than the widest is, or much wider than they are on average)
        alike = (
            fact.get("span", 3 * fact.get("length", long) / fact["openings"])
            if "openings" in fact
            and long < 1.3 * fact.get("length", long)
            and len(_openings(held, k)[0]) >= fact["openings"]
            else 0
        )
        if fits:
            left[k].remove(fits)
        if fits or b - a <= alike:
            why["as is published"] += 1
        elif word in bridge_build.ROPES:
            why["hang from ropes"] += 1
        elif (
            word == "arch"
            and len(real) > 2
            and b - a <= min(GIRDER, 8 * tops)
            and all(min(abs(x - y) for y in real) < 3 for x in (a, b))
        ):
            why["one arch between two measured supports"] += 1
        elif (say := is_surveyed(real, a, b, high)) and (word != "arch" or say.startswith("a main")):
            why[say] += 1
        else:
            wide.append(((v - u) / span, k, u, v, span, tops))
    total, bad = sum(why.values()) + len(wide), []
    if wide:
        ways = {k: held.chains.stations(held.chains.all[k]) for k in sorted({w[1] for w in wide})}
        under = bridge_build.Under(c, survey, np.concatenate([w[0] for w in ways.values()]))
        for by, k, a, b, span, tops in sorted(wide, reverse=True):
            chain, (idx, s, long) = held.chains.all[k], ways[k]
            hard, _, _, sides = under.on(
                idx, s, long, np.concatenate([np.full(c.first[i + 1] - c.first[i], back) for i, back in chain])
            )
            free = [a, *(x for x in range(int(a) + 4, int(b) - 3) if not hard[min(x, len(hard) - 1)] or sides(x)), b]
            n = int(np.diff(free).argmax())
            # (and none that could stand right before or after it is missing)
            if free[n + 1] - free[n] > most * span and max(free[n] - a, b - free[n + 1]) < 0.6 * span:
                why["over a road or a track as wide as the deck"] += 1
                continue
            name, p = held.name(k), c.p[idx[min(len(idx) - 1, np.searchsorted(s, (a + b) / 2))]]
            if name in but:
                why["looked at"] += 1
                continue
            bad.append(
                f"{name} opens {b - a:.0f} m wide at {p[0]:.0f}, {p[1]:.0f}, {tops:.0f} m over the land, where {span:.0f} is usual"
            )
    print(
        f"  {total} openings are more than {most} times as wide as is usual: "
        + ", ".join(f"{n} {w}" for w, n in why.most_common())
        + f"; {len(bad)} without a reason"
    )
    return bad


def crowded(held):
    """Worked-out piers that stand up against another one (`bridge_build.crowds`), from one end of a bridge to the other. (Two that are measured may: a joint stands on two.) - Returns: what is wrong"""
    bad = []
    for k in range(len(held.chains.all)):
        s = held.supports(k)[0]
        for n, (x, p) in enumerate(s):
            for y, q in s[n + 1 :]:
                if y - x > 60:
                    break
                # (the file has decimetres)
                if bridge_build.crowds(p, q, y - x, 2.7):
                    bad.append(
                        f"{held.name(k)}: a pier nobody has measured stands {y - x:.1f} m from the next one, {min(x, y):.0f} m along"
                    )
    print(f"  {len(bad)} worked-out piers stand up against another one")
    return bad


def _along(l, p):
    """Metres along a line at which these places are, and how far beside it."""
    a, d = l[:-1, :2], np.diff(l[:, :2], axis=0)
    t = np.clip(((p[:, None] - a) * d).sum(2) / np.maximum((d**2).sum(1), 1e-9), 0, 1)
    far = np.hypot(*np.moveaxis(p[:, None] - a - d * t[..., None], 2, 0))
    k, n = far.argmin(1), np.arange(len(p))
    return run(l)[k] + t[n, k] * np.hypot(*d[k].T), far[n, k]


def _piers(f, is_measured, only=None):
    """Of each piece the piers near it (east, north, whether measured), and its line. (Of two parts of one number the one with more of them.) - Parameters: is_measured: those only; only: the numbers that are asked for"""
    out, first, there, none = {}, f["body_first"], {}, np.zeros((0, 3))
    lines, spines = (np.column_stack([*metres(l[:, 0], l[:, 1]), l[:, 2]]) for l in (f["line"], f["spine"]))
    for (what, i), b in f["builds"].items():
        mine = [p for p in b.supports if p.long or b.measured or not is_measured]
        if not mine:
            continue
        l = spines[first[i] : first[i + 1]] if what == "body" else lines[f["first"][i] : f["first"][i + 1]]
        s = np.array([p.at for p in mine])
        d = (at(l, np.minimum(s + 0.5, run(l)[-1])) - at(l, np.maximum(s - 0.5, 0)))[:, :2]
        q = at(l, s)[:, :2] + np.column_stack([d[:, 1], -d[:, 0]]) / np.maximum(np.hypot(*d.T), 1e-9)[
            :, None
        ] * np.array([[p.beside] for p in mine])
        there[what, i] = np.column_stack([q, [p.long > 0 for p in mine]])
    for n in np.flatnonzero(f["cut"] == 0).tolist():
        l, i = lines[f["first"][n] : f["first"][n + 1]], int(f["id"][n])
        p = (
            there.get(("body", int(f["body"][n])) if f["body"][n] >= 0 else ("piece", n))
            if only is None or i in only
            else none
        )
        p = none if p is None else p[_along(l, p[:, :2])[1] < 20] if len(p) else p
        if len(p) >= len(out.get(i, (none,))[0]):
            out[i] = p, l
    return out


def lost(f, old, but, near=4.0):
    """Pieces that had three measured piers and more in another file, and have one at less than half of those places here.
    - Parameters: old: that file; but: {number: why}
    - Returns: what is wrong"""
    was = {i: v for i, v in _piers(old, True).items() if len(v[0]) > 2}
    # (a file without any would say that all is well)
    if len(was) < 100:
        return [f"the file before has {len(was)} pieces with measured piers: nothing to compare with"]
    now, bad, many = _piers(f, False, was), [], 0
    for i, (p, _) in was.items():
        if i not in now:
            continue
        # (both along the line it has now: that of a motorway lies elsewhere than it did; columns side by side are one)
        q, l = now[i]
        s, r = np.sort(_along(l, p[:, :2])[0]), _along(l, q[:, :2])[0]
        s = s[np.r_[True, np.diff(s) > 3]]
        if len(s) < 3:
            continue
        many += 1
        kept = int((np.abs(s[:, None] - r) < near).any(1).sum()) if len(r) else 0
        if kept < len(s) / 2:
            bad.append(
                (
                    len(s) - kept,
                    f"{i:08X}",
                    f"{i:08X} had {len(s)} measured piers and has one at {kept} of those places",
                )
            )
    print(
        f"  {many} pieces had three measured piers and more in the file before; {len(bad)} have one at less than half of those places now, {sum(n in but for _, n, _ in bad)} for a reason"
    )
    return [w for _, n, w in sorted(bad, reverse=True) if n not in but]


def opened(held, old, words, table, but, by=1.5, least=40.0):
    """Openings that are more than so many times as wide as the widest one was there in another file, for a pier nobody has measured has gone from there. It may if the survey or somebody else says how wide it is, if the bridge is
    known to be of another kind by now, if it is no wider than is usual, or if the land comes up to the deck.
    - Parameters: old: that file; words: the names of the structures; table: the well-known bridges; but: {number: why}; least: metres from which on one is looked at
    - Returns: what is wrong"""
    f = held.f
    was = {i: v for i, v in _piers(old, False).items() if len(v[0])}
    if len(was) < 1000:
        return [f"the last file has {len(was)} pieces with piers: nothing to compare with"]
    now, bad, why, wide = _piers(f, False), [], collections.Counter(), []
    word = lambda g: {
        i: words[int(g["body_structure"][b] if b >= 0 else s)]
        for i, b, s in zip(g["id"].tolist(), g["body"].tolist(), g["structure"].tolist())
    }
    kind, before = word(f), word(old)
    of = {key: k for k, chain in enumerate(held.chains.all) for i, _ in chain for key in (held.c.keys[i],)}
    chain = {
        i: of.get(("body", b) if b >= 0 else ("piece", n))
        for n, (i, b) in enumerate(zip(f["id"].tolist(), f["body"].tolist()))
    }
    facts = {**held.published(table), **held.rows(table)}
    for i, (p, _) in was.items():
        if i not in now or chain[i] is None:
            continue
        q, l = now[i]
        long, k = float(run(l)[-1]), chain[i]
        s = np.sort(np.r_[0, np.clip(_along(l, p[:, :2])[0], 0, long), long])
        r, is_real = np.r_[0, np.clip(_along(l, q[:, :2])[0], 0, long), long], np.r_[False, q[:, 2] > 0, False]
        order = np.argsort(r)
        r, is_real = r[order], is_real[order]
        for n in np.flatnonzero(np.diff(r) > least):
            a, b = float(r[n]), float(r[n + 1])
            if not ((s > a + 4) & (s < b - 4)).any():
                continue
            widest = float(np.diff(s)[max(0, np.searchsorted(s, a + 4) - 1) : np.searchsorted(s, b - 4) + 1].max())
            if b - a <= by * widest:
                continue
            fact = facts.get(k, {})
            fits = (
                any(0.6 * w < b - a <= 1.25 * w + 4 for w in as_wide_as(fact, long))
                or fact.get("openings") == len(_openings(held, k)[0])
                or "openings" in fact
                and "span" not in fact
                and b - a <= 3 * fact.get("length", long) / fact["openings"]
            )
            say = (
                "between two measured piers"
                if is_real[n] and is_real[n + 1]
                else "of a bridge measured whole"
                if held.supports(k)[1] and any(p.long for _, p in held.supports(k)[0])
                else "beside a measured pier"
                if (is_real[n] or is_real[n + 1]) and b - a <= 62
                else "as is published"
                if fits
                else "hang from ropes"
                if kind[i] in bridge_build.ROPES
                else "of a kind nobody knew before"
                if kind[i] != before.get(i)
                else None
            )
            if say:
                why[say] += 1
            else:
                wide.append((b - a, i, k, l, a, b, widest))
    over = _over(held, {w[2] for w in wide}, None)
    for far, i, k, l, a, b, widest in sorted(wide, key=lambda w: -w[0]):
        way = int(f["way"][held.piece[max((j for j, _ in held.chains.all[k]), key=lambda j: held.c.long[j])]])
        if far <= 1.6 * bridge_build.usual(way, kind[i], float(np.percentile(over[k][1], 90))):
            why["no wider than is usual"] += 1
            continue
        x = np.arange(a, b, 2.0)
        p = at(l, x)
        low = np.nan_to_num(p[:, 2] - land(p[:, :2])) <= bridge_build.LOW
        if np.diff(np.r_[a, x[low], b]).max() <= by * widest:
            why["where the land comes up to the deck"] += 1
            continue
        m = at(l, [(a + b) / 2])[0]
        bad.append(
            (
                far,
                f"{i:08X}",
                f"{i:08X} opens {far:.0f} m wide at {m[0]:.0f}, {m[1]:.0f}, where the widest had {widest:.0f}",
            )
        )
    print(
        f"  {sum(why.values()) + len(bad)} openings are more than {by} times as wide as in the last file: "
        + ", ".join(f"{n} {w}" for w, n in why.most_common())
        + f"; {len(bad)} others, {sum(n in but for _, n, _ in bad)} for a reason"
    )
    return [w for _, n, w in bad if n not in but]


def others(f, lines, road, rail, cache, kept):
    """OpenStreetMap's bridges that no deck here carries though the land falls away below them: another survey, drawn by other people. Where swisstopo's has no way at all along one, it is newer than that, or somebody's own."""
    ways = []
    for i, t, l in osm(cache)["ways"]:
        c = OTHERS.get(t.get("railway")) or (WAYS.get(t.get("highway")) if "railway" not in t else None)
        if (
            c
            and t.get("bridge") not in ("boardwalk", "building_passage", "abandoned", "construction")
            and t.get("indoor") != "yes"
            and t.get("location") != "indoor"
        ):
            ways.append((i, c, l))

    def dense(lines, step):
        P, of = [], []
        for n, l in enumerate(lines):
            r = run(l)
            s = np.linspace(0, r[-1], max(2, int(r[-1] / step) + 2))
            P.append(np.column_stack([np.interp(s, r, l[:, c]) for c in (0, 1)]))
            of.append(np.full(len(s), n))
        return np.concatenate(P), np.concatenate(of)

    D, of = dense(lines, 1.5)
    Q, its = dense([w[2] for w in ways], 3.0)
    # (a deck reaches as far as its slab does: what walks on the edge of a road's bridge has none of its own)
    reach = f["width"] / 2 + f["margins"].max(1)
    # (and what lies on one body with others: as far as that does)
    sides = np.maximum.reduceat(f["spine"][:, 3:].sum(1), f["body_first"][:-1]) / 2
    reach = np.where(f["body"] >= 0, np.maximum(reach, sides[np.maximum(f["body"], 0)]), reach)
    rails, on = np.isin(f["way"], RAILS), np.zeros(len(Q), bool)
    is_rail = np.array([w[1] in ("railway", "narrow gauge", "tram", "funicular") for w in ways])[its]
    for r in (True, False):
        m = np.flatnonzero(rails[of] == r)
        q = np.flatnonzero(is_rail == r)
        far, k = cKDTree(D[m]).query(Q[q], 24, distance_upper_bound=16.0)
        ok = np.isfinite(far)
        on[q] = (ok & (far < reach[of[m[np.where(ok, k, 0)]]] + (4.5 if r else 3.5))).any(1)
    share = np.bincount(its, on, len(ways)) / np.bincount(its, minlength=len(ways))
    no = np.flatnonzero(share < 0.5)
    some = np.isin(its, no)
    high = np.full(len(Q), np.nan)
    high[some] = _heights(Q[some], land, kept)
    out, count, new, starts = (
        [],
        collections.defaultdict(collections.Counter),
        collections.Counter(),
        np.searchsorted(its, np.arange(len(ways) + 1)),
    )
    mapped = np.zeros(len(Q), bool)
    for l, these in ((road, some & ~is_rail), (rail, some & is_rail)):
        k = np.flatnonzero(these)
        if len(k):
            a, b, _ = l.pieces(_near((l,), Q[k])[0], 2.0)
            mapped[k] = cKDTree(((a + b) / 2)[:, :2]).query(Q[k])[0] < 7
    for n in no:
        a, b = starts[n], starts[n + 1]
        h = high[a:b]
        # (of a long one the high part may have its deck)
        down = float(np.where(on[a:b], 0, np.linspace(h[0], h[-1], b - a) - h).max()) if np.isfinite(h).all() else 0.0
        if down >= 1.5 and mapped[a:b].mean() < 0.5:
            new[ways[n][1]] += 1
            continue
        c = count[ways[n][1]]
        for v in (1.5, 2.5, 4):
            c[v] += down >= v
        if down >= 1.5:
            out.append(
                (
                    WEIGHT[CLASSES[ways[n][1]]] * min(down, 8) * 0.8,
                    f"OpenStreetMap's bridge {ways[n][0]} ({ways[n][1]}), {down:.1f} m high, has no deck",
                    None,
                    (*Q[(a + b) // 2], 0),
                )
            )
    whole = collections.Counter(w[1] for w in ways)
    print(
        "  OpenStreetMap's bridges without a deck here, where the land falls away by 1.5, 2.5 and 4 m: "
        + "; ".join(f"{k} {c[1.5]}, {c[2.5]}, {c[4]} of {whole[k]}" for k in CLASSES for c in [count[k]])
    )
    print("  and where the survey has no way along them: " + ", ".join(f"{k} {new[k]}" for k in CLASSES))
    return out


def worst(rows, f, much=30):
    """The places still worst, one for each 60 m."""
    out, seen = [], []
    for w, what, n, p in sorted(rows, key=lambda r: -r[0]):
        if any(math.hypot(p[0] - x, p[1] - y) < 60 for x, y in seen):
            continue
        seen.append((p[0], p[1]))
        lon, lat = degrees(p[0], p[1])
        out.append(
            f"{float(lat):.5f}, {float(lon):.5f}: "
            + (f"{NAMES[int(f['way'][n])]} {f['id'][n]:08X} " if n is not None else "")
            + what
        )
        if len(out) == much:
            break
    return out
