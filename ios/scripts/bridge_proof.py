"""What is still wrong with the bridges, measured, for `prove-bridges.py --worst`: how each end meets the land and its way, decks under the land, piers that stand where none can, and OpenStreetMap's bridges that have no deck here. Each finding has a weight, by what is seen of it: the kind of way, and how much it is off."""
import collections, json, math
import numpy as np
from scipy.spatial import cKDTree
import bridge_scan
from bridge_gaps import APART, LANE, MOTORWAY, NARROW, PATH, RAIL, ROAD, ROADS, STAIRS, TRAM, _heights, at, loose, run
from bridge_ends import _near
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
OTHERS = {"rail": "railway", "light_rail": "railway", "subway": "railway", "narrow_gauge": "narrow gauge", "tram": "tram", "funicular": "funicular"}
WAYS = {**dict.fromkeys(("motorway", "motorway_link", "trunk", "trunk_link"), "motorway"), **dict.fromkeys(("primary", "secondary", "tertiary", "primary_link", "secondary_link", "tertiary_link"), "main road"),
        **dict.fromkeys(("residential", "unclassified", "living_street", "service", "road", "pedestrian"), "street"), **dict.fromkeys(("cycleway", "footway", "steps"), "foot, cycle"), **dict.fromkeys(("track", "path", "bridleway"), "track, path")}
# What an end in the air may have beyond it, so that it is right as it is (`bridge_gaps.loose`); and what is likely right, but nobody has looked at each.
RIGHT = ("at another deck", "at a lift", "stairs go on", "a tunnel", "at a house", "a landmark")
LIKELY = ("the way ends there", "its way stays over the land", "over water")
CLASSES = {"railway": RAIL, "narrow gauge": NARROW, "tram": TRAM, "funicular": NARROW, "motorway": MOTORWAY, "main road": ROAD, "street": LANE, "foot, cycle": PATH, "track, path": PATH}


def steps(f, lines, road, rail, kept):
    """How far each free end is from the land, and how the joined ones meet the next one. One that goes into a tunnel's mouth lies under the land, one at a house or a lift over it.
    - Returns: rows for the list of the worst, and prints how many there are of each kind"""
    free = [(n, e) for n in range(len(lines)) for e in (0, 1) if not f["joined"][n] >> e & 1 and f["way"][n] != STAIRS and not f["climbs"][n]]
    q = np.array([lines[n][-e] for n, e in free])
    over = q[:, 2] - _heights(q, surface, kept)
    kind = f["way"][[n for n, _ in free]]
    rides = np.isin(kind, (*RAILS, MOTORWAY, ROAD, LANE))
    for name, these in (("rails and roads", rides), ("paths", ~rides)):
        o = np.abs(over[these])
        print(f"  {these.sum()} free ends of {name}: {np.nansum(o > STEP)} are more than {STEP} m over or under the land, {np.nansum(o > 1)} more than 1 m, {np.nansum(o > 2.5)} more than 2.5 m")
    word = {(n, e): w for n, e, _, w in loose(rail, road, f["id"], f["way"], f["width"], lines, f["joined"])}
    into = np.zeros(len(q), bool)
    for l in (road, rail):
        dark = np.flatnonzero(np.isin(l.kinds["KUNSTBAUTE"], ("Tunnel", "Galerie", "Unterfuehrung", "gedeckte Bruecke")))
        far, _ = cKDTree(np.concatenate([l.points[l.first[dark]], l.points[l.first[dark + 1] - 1]])).query(q)
        into |= far < 6
    out, open_ = [], 0
    for (n, e), k, o, p, dark in zip(free, kind, over, q, into):
        w = word.get((n, e), "")
        if not abs(o) > 0.6 or o < 0 and dark or w.startswith(RIGHT): continue
        open_ += abs(o) > 1
        out.append((WEIGHT[int(k)] * min(abs(o), 6) * (0.3 if w.startswith(LIKELY) else 1), f"ends {abs(o):.1f} m {'over' if o > 0 else 'under'} the land" + (f" ({w})" if w else ""), n, p))
    print(f"  {open_} of those more than 1 m off are neither at a tunnel's mouth nor at a house, a lift, stairs or another deck")
    # Two that go on into each other, end to end.
    ends = np.array([l[-e] for l in lines for e in (0, 1)])
    joined = np.array([f["joined"][n] >> e & 1 for n in range(len(lines)) for e in (0, 1)], bool)
    a, b = cKDTree(ends[:, :2]).query_pairs(1.0, output_type="ndarray").T
    same = joined[a] & joined[b] & (a // 2 != b // 2) & (np.isin(f["way"][a // 2], RAILS) == np.isin(f["way"][b // 2], RAILS))
    a, b = a[same], b[same]
    z = np.abs(ends[a, 2] - ends[b, 2])
    print(f"  of {len(z)} joints of two decks {(z > STEP).sum()} have a step of more than {STEP} m (up to {z.max(initial=0):.1f} m: they lie over each other)")
    return out


def parted(f, lines, raw, names=("rail", "road")):
    """Where the laser scan moved a deck: what joins it, on the way or at an end, has to be as near to it as the survey has the two.
    - Parameter raw: rails and roads as the survey has them (`survey(by_scan=False)`)
    - Returns: what has come apart"""
    if not bridge_scan.TABLE.exists(): return []
    rows, by, apart, met = json.loads(bridge_scan.TABLE.read_text()), collections.defaultdict(list), [], 0
    for n, i in enumerate(f["id"].tolist()): by[i].append(n)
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
                    here = [[h for h, off in (_there(lines[n], q) for n in by[int(ids[o])]) if off < 0.5] for o in (i, j)]
                    if not all(here): continue
                    met += 1
                    d = min(abs(a - b) for a in here[0] for b in here[1])
                    if d > TOGETHER: apart.append(f"{ids[i]:08X} and {ids[j]:08X} meet at {q[0]:.0f}, {q[1]:.0f} and are {d:.2f} m apart in height")
    print(f"  {len(rows)} lines were moved by the laser scan; of {met} places where two decks meet on one of them {len(apart)} have come apart by more than {TOGETHER} m")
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
    free = [(n, e) for n in range(len(lines)) for e in (0, 1) if not f["joined"][n] >> e & 1 and f["way"][n] not in (PATH, STAIRS)]
    q, rides = np.array([lines[n][-e] for n, e in free]), np.isin(f["way"][[n for n, _ in free]], RAILS)
    off = np.full(len(q), np.inf)
    for l, these in ((road, ~rides), (rail, rides)):
        k = np.flatnonzero(these)
        a, b, of = l.pieces(_near((l,), q[k])[0], 4.0)
        far, m = cKDTree((a + b) / 2).query(q[k], 6)
        m = np.where(np.isfinite(far), m, 0)
        d = b[m] - a[m]
        t = np.clip(((q[k, None] - a[m]) * d).sum(2) / np.maximum((d * d).sum(2), 1e-9), 0, 1)
        u = (q[k, None] - a[m] - d * t[:, :, None])[:, :, :2]
        # (what an end was led on is beyond its line: only sideways counts; and where the directions of a road are apart each is that far beside the survey's line)
        side = np.abs(u[:, :, 0] * d[:, :, 1] - u[:, :, 1] * d[:, :, 0]) / np.maximum(np.hypot(d[:, :, 0], d[:, :, 1]), 1e-9)
        apart = np.zeros(m.shape) if l is rail else np.where(l.kinds["RICHTUNGSG"][of[m]] == "Wahr", np.array([APART.get(v, 0) for v in l.kinds["OBJEKTART"]])[of[m]], 0)
        off[k] = np.minimum(side, np.abs(side - apart)).min(1)
    print(f"  {len(off)} free ends of rails and roads lie beside the way that goes on there: half within {np.median(off):.2f} m, 99 of 100 within {np.quantile(off, 0.99):.1f} m, {(off > 0.5).sum()} more than 0.5 m")
    return [(WEIGHT[int(f["way"][n])] * min(o, 6), f"ends {o:.1f} m beside its way", n, p) for o, (n, _), p in zip(off, free, q) if 0.7 < o < 30]


def buried(f, lines, kept):
    """Decks that lie under the land somewhere between their ends."""
    P, of = [], []
    for n, l in enumerate(lines):
        r = run(l)[-1]
        if r < 14: continue
        s = np.arange(5, r - 4.9, 4.0)
        P.append(at(l, s)); of.append(np.full(len(s), n))
    P, of = np.concatenate(P), np.concatenate(of)
    under = _heights(P, land, kept) - P[:, 2]
    deep = np.nan_to_num(under) > STEP
    n = np.bincount(of[deep], minlength=len(lines)) * 4
    most = np.zeros(len(lines)); np.maximum.at(most, of, np.nan_to_num(under))
    print(f"  {deep.sum() * 4 / 1000:.1f} km of {len(P) * 4 / 1000:.0f} km of decks lie more than {STEP} m under the land, on {(n > 0).sum()} of them")
    worst = np.zeros(len(lines), int); worst[of] = np.arange(len(of))
    for i in np.flatnonzero(deep):
        if under[i] >= most[of[i]]: worst[of[i]] = i
    return [(WEIGHT[int(f["way"][i])] * min(most[i], 6) * min(1, n[i] / 20), f"lies up to {most[i]:.1f} m under the land for {n[i]} m", i, P[worst[i]]) for i in np.flatnonzero((n > 7) & (most > 0.6))]


def standing(f, lines, road, rail):
    """What holds them: how many are known, and piers that stand on a road or a track. - Returns: rows, and what is wrong"""
    first, spines = f["body_first"], f["spine"]
    P, who, given, bad = [], [], [], []
    for (what, i), b in f["builds"].items():
        if what == "body":
            s = spines[first[i]:first[i + 1]]
            l, n = np.column_stack([*metres(s[:, 0], s[:, 1]), s[:, 2]]), int(np.flatnonzero(f["body"] == i)[0])
        else: l, n = lines[i], i
        r = run(l)
        for p in b.supports:
            if not 0 <= p.at <= r[-1] + 0.3: bad.append(f"{f['id'][n]:08X}: a support {p.at:.0f} m along a deck of {r[-1]:.0f} m")
            q, d = at(l, [p.at])[0], at(l, [min(r[-1], p.at + 0.5)])[0, :2] - at(l, [max(0, p.at - 0.5)])[0, :2]
            d = d / max(1e-9, np.hypot(*d))
            P.append(q + [d[1] * p.beside, -d[0] * p.beside, 0]); who.append(n); given.append(b.measured or p.long > 0)
    if not P: print("  what holds them is not in the file"); return [], bad
    P, who, given = np.array(P), np.array(who), np.array(given)
    builds = list(f["builds"].values())
    print(f"  what holds {len(builds)} bridges is in the file: {sum(b.measured for b in builds)} measured whole, {sum(any(p.long for p in b.supports) and not b.measured for b in builds)} in part, {sum(not b.supports for b in builds)} span from end to end; {len(P)} supports, {given.sum()} of them measured")
    on = np.zeros(len(P), bool)
    for l, width in ((road, None), (rail, 2.6)):
        some = _near((l,), P)[0]
        some = some[l.kinds["KUNSTBAUTE"][some] != "Tunnel"]
        wide = np.array([ROADS.get(a, (0, 0))[1] for a in l.kinds["OBJEKTART"][some]]) if width is None else np.full(len(some), width)
        some, wide = some[wide > 0], wide[wide > 0]
        half = np.zeros(len(l.first)); half[some] = wide / 2
        a, b, of = l.pieces(some, 1.0)
        far, k = cKDTree(((a + b) / 2)[:, :2]).query(P[:, :2], 8, distance_upper_bound=6.0)
        ok = np.isfinite(far)
        k = np.where(ok, k, 0)
        on |= (ok & (far < half[of[k]] - 0.4) & (P[:, 2:3] - a[k, 2] > 2.5)).any(1)
    print(f"  {on[~given].sum()} of those worked out stand on a road or a track, and {on[given].sum()} of the measured ones (a pavement, a wide verge, a road newer than the survey)")
    return [(WEIGHT[int(f["way"][n])], "a pier on a road or a track", n, p) for n, p, o, g in zip(who, P, on, given) if o and not g], bad


def others(f, lines, road, rail, cache, kept):
    """OpenStreetMap's bridges that no deck here carries though the land falls away below them: another survey, drawn by other people. Where swisstopo's has no way at all along one, it is newer than that, or somebody's own."""
    ways = []
    for i, t, l in osm(cache)["ways"]:
        c = OTHERS.get(t.get("railway")) or (WAYS.get(t.get("highway")) if "railway" not in t else None)
        if c and t.get("bridge") not in ("boardwalk", "building_passage", "abandoned", "construction") and t.get("indoor") != "yes" and t.get("location") != "indoor": ways.append((i, c, l))

    def dense(lines, step):
        P, of = [], []
        for n, l in enumerate(lines):
            r = run(l)
            s = np.linspace(0, r[-1], max(2, int(r[-1] / step) + 2))
            P.append(np.column_stack([np.interp(s, r, l[:, c]) for c in (0, 1)])); of.append(np.full(len(s), n))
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
    out, count, new, starts = [], collections.defaultdict(collections.Counter), collections.Counter(), np.searchsorted(its, np.arange(len(ways) + 1))
    mapped = np.zeros(len(Q), bool)
    for l, these in ((road, some & ~is_rail), (rail, some & is_rail)):
        k = np.flatnonzero(these)
        if len(k): a, b, _ = l.pieces(_near((l,), Q[k])[0], 2.0); mapped[k] = cKDTree(((a + b) / 2)[:, :2]).query(Q[k])[0] < 7
    for n in no:
        a, b = starts[n], starts[n + 1]
        h = high[a:b]
        # (of a long one the high part may have its deck)
        down = float(np.where(on[a:b], 0, np.linspace(h[0], h[-1], b - a) - h).max()) if np.isfinite(h).all() else 0.0
        if down >= 1.5 and mapped[a:b].mean() < 0.5: new[ways[n][1]] += 1; continue
        c = count[ways[n][1]]
        for v in (1.5, 2.5, 4): c[v] += down >= v
        if down >= 1.5: out.append((WEIGHT[CLASSES[ways[n][1]]] * min(down, 8) * 0.8, f"OpenStreetMap's bridge {ways[n][0]} ({ways[n][1]}), {down:.1f} m high, has no deck", None, (*Q[(a + b) // 2], 0)))
    whole = collections.Counter(w[1] for w in ways)
    print("  OpenStreetMap's bridges without a deck here, where the land falls away by 1.5, 2.5 and 4 m: " + "; ".join(f"{k} {c[1.5]}, {c[2.5]}, {c[4]} of {whole[k]}" for k in CLASSES for c in [count[k]]))
    print("  and where the survey has no way along them: " + ", ".join(f"{k} {new[k]}" for k in CLASSES))
    return out


def worst(rows, f, much=30):
    """The places still worst, one for each 60 m."""
    out, seen = [], []
    for w, what, n, p in sorted(rows, key=lambda r: -r[0]):
        if any(math.hypot(p[0] - x, p[1] - y) < 60 for x, y in seen): continue
        seen.append((p[0], p[1]))
        lon, lat = degrees(p[0], p[1])
        out.append(f"{float(lat):.5f}, {float(lon):.5f}: " + (f"{NAMES[int(f['way'][n])]} {f['id'][n]:08X} " if n is not None else "") + what)
        if len(out) == much: break
    return out
