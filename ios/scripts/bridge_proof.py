"""What is still wrong with the bridges, measured, for `prove-bridges.py --worst`: how each end meets the land and its way, decks under the land, piers that stand where none can, and OpenStreetMap's bridges that have no deck here. Each finding has a weight, by what is seen of it: the kind of way, and how much it is off."""
import collections, json, math
import numpy as np
from scipy.spatial import cKDTree
import bridge_build, bridge_scan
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
        dark = np.flatnonzero(np.isin(l.kinds["KUNSTBAUTE"], ("Tunnel", "Galerie", "Unterfuehrung", "Gedeckte Bruecke")))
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
    off = off_its_way(q, rides, rail, road)
    print(f"  {len(off)} free ends of rails and roads lie beside the way that goes on there: half within {np.median(off):.2f} m, 99 of 100 within {np.quantile(off, 0.99):.1f} m, {(off > 0.5).sum()} more than 0.5 m")
    return [(WEIGHT[int(f["way"][n])] * min(o, 6), f"ends {o:.1f} m beside its way", n, p) for o, (n, _), p in zip(off, free, q) if 0.7 < o < 30]


def buried(f, lines, road, rail, kept):
    """Decks that lie under the land somewhere between their ends; those in a gallery or under a roof do."""
    P, of = [], []
    roofed = {int(v) for l in (road, rail) for v in l.t["id"][np.isin(l.kinds["KUNSTBAUTE"], ("Bruecke mit Galerie", "Gedeckte Bruecke", "Galerie", "in/auf Gebaeude"))]}
    for n, l in enumerate(lines):
        r = run(l)[-1]
        if r < 14 or int(f["id"][n]) in roofed: continue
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
    P, D, who, given, bad = [], [], [], [], []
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
            P.append(q + [d[1] * p.beside, -d[0] * p.beside, 0]); D.append(d); who.append(n); given.append(b.measured or p.long > 0)
    if not P: print("  what holds them is not in the file"); return [], bad
    P, D, who, given = np.array(P), np.array(D), np.array(who), np.array(given)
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
        # (a walk on a deck of its own along under this one is held by its piers, or they stand in the middle of it)
        walk = np.array([width is None and ROADS.get(a, (0, 0))[0] == PATH for a in l.kinds["OBJEKTART"]], bool) & np.isin(l.kinds["KUNSTBAUTE"], ("Bruecke", "Bruecke mit Galerie"))
        e = (b - a)[k, :2]
        walk = walk[of[k]] & (np.abs((e * D[:, None]).sum(2)) > 0.96 * np.hypot(*np.moveaxis(e, 2, 0)))
        on |= (ok & ~walk & (far < half[of[k]] - 0.4) & (P[:, 2:3] - a[k, 2] > 2.5)).any(1)
    print(f"  {on[~given].sum()} of those worked out stand on a road or a track, and {on[given].sum()} of the measured ones (a pavement, a wide verge, a road newer than the survey)")
    bad += [f"{f['id'][n]:08X}: a pier nobody has measured stands on a road or a track at {p[0]:.0f}, {p[1]:.0f}" for n, p, o, g in zip(who, P, on, given) if o and not g]
    return [(WEIGHT[int(f["way"][n])], "a pier on a road or a track", n, p) for n, p, o, g in zip(who, P, on, given) if o and not g], bad


class Held:
    """The bridges of a finished file, each from one end to the other as `bridge_build.Chains` has them: its structure, and where something holds it."""
    def __init__(self, f, words):
        """- Parameter words: the names of the structures"""
        flat = lambda l: np.column_stack([*metres(l[:, 0], l[:, 1]), l[:, 2]])
        first, spines, own = f["body_first"], f["spine"], np.flatnonzero(f["body"] < 0)
        line = flat(f["line"])
        side = f["width"][:, None] / 2 + f["margins"]
        self.c = c = bridge_build.Carriers([(("body", i), flat(spines[a:b]), spines[a:b, 3], spines[a:b, 4]) for i, (a, b) in enumerate(zip(first[:-1], first[1:]))] +
                                           [(("piece", int(i)), line[f["first"][i]:f["first"][i + 1]], *side[i]) for i in own])
        on = np.full(len(f["bodies"]), -1); on[f["body"][::-1]] = np.arange(len(f["body"]))[::-1]
        # (one piece that names it, and of a body most of what runs on it)
        self.piece = [int(on[i]) if what == "body" else i for what, i in c.keys]
        self.word = [words[int(f["body_structure"][i] if what == "body" else f["structure"][i])] for what, i in c.keys]
        self.banks = {n for n, w in enumerate(self.word) if w in ("dam", "ramp")}
        self.chains, self.f = bridge_build.Chains(c, self.banks), f

    def name(self, k): return f"{self.f['id'][self.piece[self.chains.all[k][0][0]]]:08X}"

    def published(self, table):
        """Which of its chains each of the well-known bridges is."""
        return bridge_build.published(self.c, self.chains, self.word, table, {n for n, k in enumerate(self.c.keys) if k in self.f["builds"] and any(p.long for p in self.f["builds"][k].supports)})

    def supports(self, k):
        """Of one of the chains: [(metres along it, support)], whether each of its carriers is measured whole, and its length."""
        out, before, whole = [], 0.0, []
        for i, back in self.chains.all[k]:
            b, l = self.f["builds"].get(self.c.keys[i]), float(self.c.long[i])
            whole.append(b is not None and b.measured)
            for p in b.supports if b else (): out.append((before + (l - p.at if back else p.at), p))
            before += l
        return sorted(out, key=lambda q: q[0]), all(whole), before


def _openings(held, k):
    """Where one of them opens, and whether that is one great arch or hangs from ropes. - Returns: [(from, to, whether)]"""
    at_, _, long = held.supports(k)
    places = bridge_build._places([p._replace(at=a) for a, p in at_], long)
    feet = [a for a, p in at_ if p.kind == FOOT]
    arches = list(zip(feet[::2], feet[1::2]))
    is_held = any(p.kind == PYLON for _, p in at_)
    return [(a, b, is_held or any(u - 1 < (a + b) / 2 < v + 1 for u, v in arches)) for a, b in zip(places, places[1:])], arches


def _over(held, ks, kept):
    """Of these chains the metres over the land every 2 m. - Returns: {chain: (metres along it, metres over the land)}"""
    ways = {k: held.chains.stations(held.chains.all[k]) for k in sorted(ks)}
    if not ways: return {}
    every = {k: np.arange(0, len(w[0]), 2) for k, w in ways.items()}
    p = np.concatenate([held.c.p[ways[k][0][w]] for k, w in every.items()])
    over = np.split(np.nan_to_num(p[:, 2] - (_heights(p, land, kept) if kept else land(p[:, :2]))), np.cumsum([len(w) for w in every.values()])[:-1])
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
        if len(high): spans = [(max(a, high[0] - 1), min(b, high[-1] + 1), g) for a, b, g in spans if min(b, high[-1] + 1) - max(a, high[0] - 1) > 3] or spans
        widest, whole, long = max([b - a for a, b, _ in spans] + [b - a for a, b in arches]), held.supports(k)[1], held.supports(k)[2]
        say, near = [], x.get("length", long) * 1.3 > long
        if x.get("structure") and x["structure"] not in words: say.append(f"{' and '.join(str(w) for w in words)}, not {x['structure']}")
        if x.get("span") and widest > bridge_build.as_wide(x["span"]): say.append(f"opens {widest:.0f} m wide, not {x['span']:.0f}")
        if x.get("span") and not whole and near and widest < 0.8 * x["span"] - 4: say.append(f"opens {widest:.0f} m wide only, not {x['span']:.0f}")
        if near and len(spans) < x.get("openings", 0): say.append(f"has {len(spans)} openings, not {x['openings']}")
        for w in say: count["openings" if w.startswith("has") else "span" if w.startswith("opens") else "structure"] += 1
        if say and x["name"] in but: used.add(x["name"])
        elif say: bad.append(f"{x['name']} ({held.name(k)}): " + ", ".join(say))
    print(f"  of {len(table)} well-known bridges {len({x['name'] for x in of.values()})} are here; not as published: " + ", ".join(f"{count[w]} by their {w}" for w in ("structure", "span", "openings")) + f"; {len(used)} bridges of them for a reason")
    return bad + [f"{n}: is as published by now, so it needs no word" for n in but if n not in used and any(x["name"] == n for x in of.values())]


def is_main(real, a, b):
    """Whether from `a` to `b` metres is a main span between measured piers, or the one beside it (`bridge_build.main_spans`). - Parameter real: where the measured ones stand, with both ends"""
    return any(abs(real[k] - a) < 3 and abs(real[k + 1] - b) < 3 for k in bridge_build.main_spans(np.diff(real)))


def too_wide(held, table, kept, survey, but, most=2.5):
    """Openings more than so many times as wide as is usual where the deck is over the land: a pier lacks there, unless it is as wide as is published, hangs from ropes, is one arch or lies beside a measured pier of a bridge where
    others are not much narrower or is a main span (`make-bridges.py` takes them for right by the same words), or no pier can help at all, for a road or a track as wide as the deck runs along below.
    - Parameters: table: the well-known bridges; kept: a file for heights; survey: rails, roads, waters; but: {number: why it is so}
    - Returns: what is wrong"""
    c, rows, of = held.c, [], held.published(table)
    for k, chain in enumerate(held.chains.all):
        if chain[0][0] in held.banks or not any(held.c.keys[i] in held.f["builds"] for i, _ in chain): continue
        rows += [(k, a, b) for a, b, _ in _openings(held, k)[0] if b - a > most * 10]
    over = _over(held, {r[0] for r in rows}, kept)
    wide, why = [], collections.Counter()
    for k, a, b in rows:
        chain, fact, (at_, _, long), (s, o) = held.chains.all[k], of.get(k, {}), held.supports(k), over[k]
        word = fact.get("structure") or next((held.word[i] for i, _ in chain if held.word[i]), None)
        high = float(np.percentile(o, 90))
        span = bridge_build.usual(int(held.f["way"][held.piece[max((i for i, _ in chain), key=lambda i: c.long[i])]]), word, high)
        # (where the land comes up to the deck it holds it: the widest stretch without)
        ends = np.concatenate([[a], s[(s > a) & (s < b) & (o <= bridge_build.LOW)], [b]])
        n = int(np.diff(ends).argmax())
        u, v = float(ends[n]), float(ends[n + 1])
        if v - u <= most * span: continue
        real = bridge_build._places([p._replace(at=x) for x, p in at_ if p.long], long)
        tops = float(o[(s >= u) & (s <= v)].max(initial=0))
        if "span" in fact and b - a <= bridge_build.as_wide(fact["span"]) or fact.get("openings", 99) < len(bridge_build._places([p._replace(at=x) for x, p in at_], long)): why["as is published"] += 1
        elif word in bridge_build.ROPES: why["hang from ropes"] += 1
        elif word == "arch" and len(real) > 2 and b - a <= 6 * tops: why["one arch between two measured supports"] += 1
        elif len(real) > 2 and any(0 < x < long and min(abs(x - y) for y in real) < 3 for x in (a, b)) and b - a <= bridge_build.widest(np.diff(real), span, word, high, {})[0]: why["beside a measured pier"] += 1
        elif word != "arch" and is_main(real, a, b): why["a main span between measured piers"] += 1
        else: wide.append(((v - u) / span, k, u, v, span, tops))
    total, bad = sum(why.values()) + len(wide), []
    if wide:
        ways = {k: held.chains.stations(held.chains.all[k]) for k in sorted({w[1] for w in wide})}
        under = bridge_build.Under(c, survey, np.concatenate([w[0] for w in ways.values()]))
        for by, k, a, b, span, tops in sorted(wide, reverse=True):
            chain, (idx, s, long) = held.chains.all[k], ways[k]
            hard, _, _, sides = under.on(idx, s, long, np.concatenate([np.full(c.first[i + 1] - c.first[i], back) for i, back in chain]))
            free = [a, *(x for x in range(int(a) + 4, int(b) - 3) if not hard[min(x, len(hard) - 1)] or sides(x)), b]
            if max(np.diff(free)) > most * span: why["over a road or a track as wide as the deck"] += 1; continue
            name, p = held.name(k), c.p[idx[min(len(idx) - 1, np.searchsorted(s, (a + b) / 2))]]
            if name in but: why["looked at"] += 1; continue
            bad.append(f"{name} opens {b - a:.0f} m wide at {p[0]:.0f}, {p[1]:.0f}, {tops:.0f} m over the land, where {span:.0f} is usual")
    print(f"  {total} openings are more than {most} times as wide as is usual: " + ", ".join(f"{n} {w}" for w, n in why.most_common()) + f"; {len(bad)} without a reason")
    return bad


def crowded(held):
    """Worked-out piers that stand up against another one (`bridge_build.crowds`), from one end of a bridge to the other. (Two that are measured may: a joint stands on two.) - Returns: what is wrong"""
    bad = []
    for k in range(len(held.chains.all)):
        s = held.supports(k)[0]
        for n, (x, p) in enumerate(s):
            for y, q in s[n + 1:]:
                if y - x > 60: break
                # (the file has decimetres)
                if bridge_build.crowds(p, q, y - x, 2.7): bad.append(f"{held.name(k)}: a pier nobody has measured stands {y - x:.1f} m from the next one, {min(x, y):.0f} m along")
    print(f"  {len(bad)} worked-out piers stand up against another one")
    return bad


def lost(f, old, but, near=4.0):
    """Pieces that had three measured piers and more in another file, and have one at less than half of those places here.
    - Parameters: old: that file; but: {number: why}
    - Returns: what is wrong"""
    none = np.zeros((0, 2))

    def piers(f, is_measured, only=None):
        """Of each piece the piers near it, and its line. (Of two parts of one number the one with more of them.)"""
        out, first, there = {}, f["body_first"], {}
        lines, spines = (np.column_stack([*metres(l[:, 0], l[:, 1]), l[:, 2]]) for l in (f["line"], f["spine"]))
        for (what, i), b in f["builds"].items():
            mine = [p for p in b.supports if p.long or b.measured or not is_measured]
            if not mine: continue
            l = spines[first[i]:first[i + 1]] if what == "body" else lines[f["first"][i]:f["first"][i + 1]]
            s = np.array([p.at for p in mine])
            d = (at(l, np.minimum(s + 0.5, run(l)[-1])) - at(l, np.maximum(s - 0.5, 0)))[:, :2]
            there[what, i] = at(l, s)[:, :2] + np.column_stack([d[:, 1], -d[:, 0]]) / np.maximum(np.hypot(*d.T), 1e-9)[:, None] * np.array([[p.beside] for p in mine])
        for n in np.flatnonzero(f["cut"] == 0).tolist():
            l, i = lines[f["first"][n]:f["first"][n + 1]], int(f["id"][n])
            p = there.get(("body", int(f["body"][n])) if f["body"][n] >= 0 else ("piece", n)) if only is None or i in only else none
            p = none if p is None else p[along(l, p)[1] < 20] if len(p) else p
            if len(p) >= len(out.get(i, (none,))[0]): out[i] = p, l
        return out

    def along(l, p):
        """Metres along a line at which these places are, and how far beside it."""
        a, d = l[:-1, :2], np.diff(l[:, :2], axis=0)
        t = np.clip(((p[:, None] - a) * d).sum(2) / np.maximum((d ** 2).sum(1), 1e-9), 0, 1)
        far = np.hypot(*np.moveaxis(p[:, None] - a - d * t[..., None], 2, 0))
        k, n = far.argmin(1), np.arange(len(p))
        return run(l)[k] + t[n, k] * np.hypot(*d[k].T), far[n, k]
    was = {i: v for i, v in piers(old, True).items() if len(v[0]) > 2}
    now, bad, many = piers(f, False, was), [], 0
    for i, (p, _) in was.items():
        if i not in now: continue
        # (both along the line it has now: that of a motorway lies elsewhere than it did; columns side by side are one)
        q, l = now[i]
        s, r = np.sort(along(l, p)[0]), along(l, q)[0]
        s = s[np.r_[True, np.diff(s) > 3]]
        if len(s) < 3: continue
        many += 1
        kept = int((np.abs(s[:, None] - r) < near).any(1).sum()) if len(r) else 0
        if kept < len(s) / 2: bad.append((len(s) - kept, f"{i:08X}", f"{i:08X} had {len(s)} measured piers and has one at {kept} of those places"))
    print(f"  {many} pieces had three measured piers and more in the file before; {len(bad)} have one at less than half of those places now, {sum(n in but for _, n, _ in bad)} for a reason")
    return [w for _, n, w in sorted(bad, reverse=True) if n not in but]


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
