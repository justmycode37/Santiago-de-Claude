#!/usr/bin/env python3
"""Makes `Resources/Data/Map/cableways.bin`: every cableway of Switzerland for the 3D map, with its supports, how high the rope is on each and how far it hangs between them.
What it is made from and how good it is: `apps/ios/docs/cableways.md`. `CablewayFile` in the app reads it, `prove-cableways.py` checks it.

Usage: ~/Library/Caches/santiago-landmarks/venv/bin/python apps/ios/scripts/make-cableways.py [--only "Titlis,Eiger Express"]      (numpy, scipy)"""

import argparse, collections, json, math, pathlib, pickle, zlib
import numpy as np
from scipy.spatial import cKDTree
import cableway_file, cableway_fit, cableway_scan
import cableway_sources as src
from cableway_file import LEAN

OUT, FACTS = (
    src.ROOT / "apps/ios/Santiago/Resources/Data/Map/cableways.bin",
    src.ROOT / "apps/ios/scripts/cableway-facts.json",
)
KINDS = TRAM, GONDOLA, CHAIR, MIXED, FUNITEL, DRAG, GOODS = range(7)
KIND_NAMES = "tram gondola chair mixed funitel drag goods".split()
SPOTS = STATION, TUBE, LATTICE, PORTAL, ROCK, BEND = range(6)
OF_TLM = {"Luftseilbahn": TRAM, "Gondelbahn": GONDOLA, "Sesselbahn": CHAIR, "Skilift": DRAG, "Transportseil": GOODS}
# What is usual where nothing says it: metres between the directions, carrying ropes, vehicles, persons; the rope's weight for each metre over its pull (1/m: how far it hangs), and metres of the rope above the land in a station.
USUAL = {
    TRAM: (8.0, 1, 2, 0, 2.8e-4, 6.0),
    GONDOLA: (6.1, 1, 0, 8, 6.7e-4, 5.5),
    CHAIR: (5.6, 1, 0, 4, 6.5e-4, 4.6),
    MIXED: (6.1, 1, 0, 6, 6.7e-4, 5.0),
    FUNITEL: (9.0, 2, 0, 24, 4.0e-4, 8.0),
    DRAG: (2.6, 1, 0, 2, 5.0e-4, 4.4),
    GOODS: (0.0, 1, 1, 0, 2.5e-4, 1.5),
}
# Metres between the vehicles of one direction.
APART = {GONDOLA: 90, CHAIR: 30, MIXED: 50, FUNITEL: 160, DRAG: 12}
# Lines that run and that the survey does not have yet, from OpenStreetMap's way: which kind, how many supports (0: not known), and by whose word. Where these stand is not known: they are put where the land asks for them.
NEWER = {
    1595381836: ("Luftseilbahn", 3, "Wiler - Weissenried, since 13 December 2026: srf.ch, imticker.ch"),
    1335953873: (
        "Sesselbahn",
        0,
        "replaces Greppon Blanc 3, Les Chottes and La Meina in 2026: remontees-mecaniques.net",
    ),
}
# Ropes of the survey that a newer line has replaced, though neither the survey nor OpenStreetMap says so.
REPLACED = {"2476D8C4": "Greppon Blanc 3", "7A136DD7": "Les Chottes"}
NEAR = 30  # metres two sources may have one line apart
PULL_3S = 2.8e-4  # of a cabin's that runs on ropes of its own, as a tram's does
# Metres the rope has to be above the land for what hangs on it to pass (a person on a drag lift stands on the snow).
NEEDS = {TRAM: 8.0, GONDOLA: 5.0, CHAIR: 4.5, MIXED: 5.0, FUNITEL: 7.0, DRAG: 2.2, GOODS: 1.5}


def chain(p):
    return np.concatenate([[0], np.cumsum(np.hypot(*np.diff(p[:, :2], axis=0).T))])


def beside(points, line):
    """Of each point: how far from the line, and how many metres along it the nearest place is."""
    a, d, s = line[:-1, :2], np.diff(line[:, :2], axis=0), chain(line)
    v = np.asarray(points, float)[:, None, :2] - a
    t = np.clip((v * d).sum(2) / np.maximum(1e-9, (d * d).sum(1)), 0, 1)
    off = np.hypot(*np.moveaxis(v - d * t[..., None], 2, 0))
    k = off.argmin(1)
    i = np.arange(len(k))
    return off[i, k], s[k] + t[i, k] * np.diff(s)[k]


def along(line, step=40.0):
    s = chain(line)
    q = np.linspace(0, s[-1], max(2, int(s[-1] / step) + 1))
    return np.column_stack([np.interp(q, s, line[:, c]) for c in (0, 1)])


def share(one, other):
    """What part of the one line runs along the other, and how far from it in the middle."""
    off = beside(along(one), other)[0]
    return (off < NEAR).mean(), float(np.median(off))


class Index:
    """Which lines have a point near a place."""

    def __init__(self, lines):
        some = [along(l) for l in lines]
        self.tree, self.of = cKDTree(np.concatenate(some)), np.repeat(np.arange(len(some)), [len(s) for s in some])

    def near(self, line, far=NEAR + 25):
        return sorted({int(self.of[k]) for ks in self.tree.query_ball_point(along(line), far) for k in ks})


def mapped_beside(ropes, mapped):
    """Of each rope: OpenStreetMap's lines along more than half of it."""
    at = Index([m["line"] for m in mapped])
    return [[mapped[k] for k in at.near(r["points"]) if share(r["points"], mapped[k]["line"])[0] > 0.5] for r in ropes]


def doubtful(ropes, mapped):
    """The drag lifts that OpenStreetMap does not have, in use or not (it has 99 of 100): only the laser scan can say whether they stand."""
    ropes = [r for r in ropes if OF_TLM.get(r["kind"]) == DRAG and len(r["points"]) > 1 and not r["closed"]]
    return [r for r, there in zip(ropes, mapped_beside(ropes, mapped)) if not there]


def gone(ropes, mapped):
    """Why a rope is not to be drawn, for each that is out of use or taken down: the survey says so; OpenStreetMap has a line there and none that runs; a newer line replaced it; or it is a drag lift that OpenStreetMap does not have and whose masts are not in the laser scan of its place."""
    if not (cableway_scan.DRAGS.is_dir() and any(cableway_scan.DRAGS.glob("*.npz"))):
        raise SystemExit(
            f"{cableway_scan.DRAGS} is not there: run cableway_scan.py --drags first, or drag lifts that still stand would be left out"
        )
    out = {}
    for r, beside_ in zip(ropes, mapped_beside(ropes, mapped)):
        there = [m["runs"] for m in beside_]
        if r["closed"]:
            out[r["id"]] = "the survey has them as out of service"
        elif there and not any(there):
            out[r["id"]] = "OpenStreetMap has them as disused, abandoned or razed"
        elif (
            "Zauberteppich" in r["name"]
            or beside_
            and all(m["tags"].get("aerialway") == "magic_carpet" for m in beside_)
        ):
            out[r["id"]] = "moving carpets, without a rope"
        elif r["id"][:8] in REPLACED:
            out[r["id"]] = "replaced by a newer line"
        elif not there and OF_TLM[r["kind"]] == DRAG and not stands(r):
            out[r["id"]] = "drag lifts that neither OpenStreetMap nor the laser scan has"
    return out


def stands(r):
    """Whether the laser scan (`cableway_scan.py --drags`) shows the masts of a drag lift; it also counts as standing where no square of the scan is there to say otherwise."""
    p, s = r["points"], chain(r["points"])
    if not any(
        (cableway_scan.DRAGS / f"{e}-{n}.npz").exists()
        for e, n in {tuple(v) for v in (along(p, 20) // 1000).astype(int).tolist()}
    ):
        return True
    at, q = cableway_fit.around(str(cableway_scan.DRAGS), p, 4.0)
    seen = [
        np.ptp(q[k, 2]) > 0.5 * (z - g)
        if (k := (np.abs(q[:, 0] - s[i]) < 2) & (np.abs(q[:, 1]) < 2) & (q[:, 2] > g + 1.5) & (q[:, 2] < z + 2)).sum()
        > 4
        else False
        for i, (_, _, z, g) in enumerate(p)
        if 0 < i < len(p) - 1 and z - g > 3
    ]
    return len(seen) > 0 and np.mean(seen) > 0.4


def newer(mapped):
    """The lines of `NEWER` as if the survey had them: rope and land at the stations."""
    out = []
    for m in mapped:
        if m["id"] not in NEWER:
            continue
        kind, supports, _ = NEWER[m["id"]]
        # (swisstopo has no land beyond the border: there it goes on as high as the nearest point that has)
        g, s = src.lands(m["line"]), chain(m["line"])
        if np.isnan(g).all():
            raise SystemExit(f"no land below {m['tags']['name']}")
        g = np.interp(s, s[~np.isnan(g)], g[~np.isnan(g)])
        out.append(
            dict(
                id=f"{zlib.crc32(b'osm%d' % m['id']):08X}",
                kind=kind,
                name=m["tags"]["name"],
                closed=False,
                year=2026,
                supports=supports,
                points=np.column_stack([m["line"], g + USUAL[OF_TLM[kind]][5], g]),
            )
        )
    return out


def propped(lines, step=10.0):
    """Puts in supports where a straight rope would touch the land, which some ropeways for goods do whose supports nobody surveyed; and all those of lines the survey does not have. They are made up: the place is where the land comes nearest, the height a usual one."""
    high, much = {TRAM: 18.0, CHAIR: 10.0, DRAG: 6.0, GOODS: 4.0}, 0

    def put(l, i, x, y, g):
        l["spots"].insert(i + 1, (x, y, g, g + high[l["kind"]], TUBE))
        l["measured"] = False

    todo = [l for l in lines if l["kind"] >= DRAG or l["new"] is not None]
    while todo:
        at = []
        for l in todo:
            for i, (a, b) in enumerate(zip(l["spots"], l["spots"][1:])):
                far = math.hypot(b[0] - a[0], b[1] - a[1])
                for u in np.arange(step, far - step / 2, step):
                    # (from a station or a low support it takes some metres to rise)
                    need = min(
                        {DRAG: 1.5, GOODS: 0.8}.get(l["kind"], NEEDS[l["kind"]] + 1),
                        a[3] - a[2] + 0.1 * u,
                        b[3] - b[2] + 0.1 * (far - u),
                    )
                    at.append((l, i, *(a[c] + (b[c] - a[c]) * u / far for c in (0, 1, 3)), need))
        worst = {}
        for (l, i, x, y, z, need), g in zip(at, src.lands([v[2:4] for v in at])):
            if g + need - z > worst.get((id(l), i), (0.0,))[0]:
                worst[id(l), i] = g + need - z, x, y, g
        todo = [l for l in todo if any(k == id(l) for k, _ in worst)]
        for l in todo:
            for i in sorted((i for k, i in worst if k == id(l)), reverse=True):
                put(l, i, *worst[id(l), i][1:])
        much += len(worst)
    for l in lines:
        while l["new"] is not None:
            sp = l["spots"]
            far = [math.hypot(b[0] - a[0], b[1] - a[1]) for a, b in zip(sp, sp[1:])]
            if sum(s[4] == TUBE for s in sp) >= l["new"] and not (l["kind"] == CHAIR and max(far) > 150):
                break
            i = int(np.argmax(far))
            x, y = ((sp[i][c] + sp[i + 1][c]) / 2 for c in (0, 1))
            g = float(src.lands([(x, y)])[0])
            put(l, i, x, y, g if g == g else (sp[i][2] + sp[i + 1][2]) / 2)
            much += 1
    return much


def match(ropes, federal, mapped):
    """Gives each rope the lines of the BAV and of OpenStreetMap that run along it; and the BAV's lines that no rope runs along."""
    at, left = Index([r["points"] for r in ropes]), []
    people = [OF_TLM[r["kind"]] <= CHAIR for r in ropes]
    for r in ropes:
        r["federal"], r["map"] = [], None
    for f in federal:
        found = []
        for k in at.near(f["line"]):
            if not people[k]:
                continue
            (one, off), (other, _) = share(f["line"], ropes[k]["points"]), share(ropes[k]["points"], f["line"])
            # (one of them may be several sections of the other)
            if max(one, other) > 0.85 and min(one, other) > 0.12:
                found.append((k, one, other, off))
        whole = [m for m in found if m[1] > 0.85]
        best = [min(whole, key=lambda m: m[3])] if whole else [m for m in found if m[2] > 0.85]
        # (the rope that lies nearest for each part; two side by side are two lines)
        best = [
            m
            for m in best
            if not any(
                n is not m and n[3] < m[3] and share(ropes[m[0]]["points"], ropes[n[0]]["points"])[0] > 0.7
                for n in best
            )
        ]
        covered = np.zeros(len(along(f["line"])), bool)
        for k, *_ in best:
            covered |= beside(along(f["line"]), ropes[k]["points"])[0] < NEAR
        if covered.mean() > 0.8:
            for k, *_ in best:
                ropes[k]["federal"].append(f)
        else:
            left.append(f)
    mapped = [m for m in mapped if m["runs"]]
    if not mapped:
        return left
    osm = Index([m["line"] for m in mapped])
    for r in ropes:
        found = [(share(r["points"], mapped[k]["line"]), mapped[k]) for k in osm.near(r["points"])]
        found = [
            (off, m)
            for (part, off), m in found
            if part > 0.7 and m["tags"]["aerialway"] not in ("station", "zip_line", "magic_carpet")
        ]
        r["map"] = min(found, key=lambda m: m[0])[1] if found else None
    return left


def number(text):
    """The first number in a tag."""
    t = "".join(c if c.isdigit() or c == "." else " " for c in text or "").split()
    return float(t[0]) if t and t[0] != "." else 0.0


def kind_of(kind, r, facts):
    tags, on = (r["map"] or {"tags": {}})["tags"], {f["on"] for f in r.get("federal", [])}
    if "kind" in facts:
        return KIND_NAMES.index(facts["kind"])
    if "Sessel_Kabine" in on or tags.get("aerialway") == "mixed_lift":
        return MIXED
    if kind == TRAM and tags.get("aerialway") == "gondola" and number(tags.get("aerialway:capacity")) > 900:
        return GONDOLA
    return kind


def seconds(tags, long):
    """How long the ride takes, by OpenStreetMap (minutes, or minutes:seconds); nothing if no cableway is that fast or slow."""
    t = tags.get("aerialway:duration", "")
    try:
        s = 60 * sum(float(v) / 60**i for i, v in enumerate(t.split(":")[-2:]))
    except ValueError:
        return 0
    return s if s and 0.8 < long / s < 13 else 0


def vehicles(kind, long, tags, facts):
    """How many there are on the line, and for how many persons."""
    _, _, some, seats, *_ = USUAL[kind]
    seats = facts.get("seats") or int(number(tags.get("aerialway:occupancy"))) or seats
    if "cabins" in facts:
        return facts["cabins"], seats
    if kind in (TRAM, GOODS):
        return some, seats
    an_hour, ride = number(tags.get("aerialway:capacity")), seconds(tags, long)
    if an_hour and ride and seats:
        n = 2 * ride * an_hour / 3600 / seats
        if 8 < 2 * long / n < 400:
            return round(n), seats
    return max(2, round(2 * long / APART[kind])), seats


def spots(kind, points, supports, ends_at, before):
    """The spots of a rope from its surveyed points (east, north, rope, land) and the places where the others have supports: (east, north, land, rope, kind).
    A point near an end (`before` so many metres) is the station's own saddle, one further out a support; one that hangs below its neighbours, where none has a support, is only a point of the rope."""
    p, s = points, chain(points)
    near = cKDTree(supports[:, :2]).query(p[:, :2])[0] if len(supports) else np.full(len(p), np.inf)
    out = []
    for i in range(len(p)):
        x, y, z, g = p[i]
        end = min(s[i], s[-1] - s[i])
        if i in (0, len(p) - 1):
            k = STATION
        elif any(np.hypot(*(e - (x, y))) < 25 for e in ends_at) and end > 40:
            k = STATION
        elif near[i] < 12:
            k = None
        elif end < before:
            k = BEND
        else:
            k = None
        if k is None:
            over = z - g
            if kind == TRAM:
                k = ROCK if over < 3 else LATTICE if over > 14 else TUBE
            elif kind == GOODS:
                k = (
                    ROCK if over < 1.5 else TUBE if over < 30 else BEND
                )  # (in the middle of the air: only a point of the rope)
            elif kind == FUNITEL:
                k = PORTAL
            else:
                k = TUBE if over > 1.8 else BEND
        out.append((x, y, g, z, k))
    # (of two stations beside each other in the middle of a line the first counts)
    return [o for i, o in enumerate(out) if not (o[4] == STATION and 0 < i < len(out) - 1 and out[i - 1][4] == STATION)]


def halls(l, step=4.0):
    """Where the laser scan has a roof over the rope on more than 10 m of its way, away from its ends: (from, to) in metres along it. Those are stations in the middle of a line, which the survey does not mark."""
    p = np.array([s[:4] for s in l["spots"]])
    s = chain(p)
    q = np.arange(45, s[-1] - 45, step)
    if len(q) < 2:
        return []
    way, roofs = np.column_stack([np.interp(q, s, p[:, c]) for c in (0, 1, 3)]), []
    for t in {tuple(v) for v in (way[:, :2] // 1000).astype(int).tolist()}:
        if (got := cableway_fit._tile(str(cableway_scan.FOLDER), *t)) is None or not (got[1] == 6).any():
            continue
        roof = got[0][got[1] == 6]
        d, k = cKDTree(way[:, :2]).query(roof[:, :2], distance_upper_bound=max(l["gauge"], 4) / 2 + 1.5)
        on = np.flatnonzero(np.isfinite(d))
        roofs.append(np.column_stack([q[k[on]], roof[on, 2] - way[k[on], 2]]))
    if not roofs or not len(r := np.concatenate(roofs)):
        return []
    r = r[r[:, 1] > -5]
    r = r[np.argsort(r[:, 0])]
    return [
        (float(c[0, 0]), float(c[-1, 0]))
        for c in np.split(r, np.flatnonzero(np.diff(r[:, 0]) > 2.5 * step) + 1)
        if len(c) > 50 and np.ptp(c[:, 0]) >= 10 and np.percentile(c[:, 1], 95) >= 0
    ]


def stops_between(lines):
    """Makes stations of the `halls`: what the survey has as supports in there carries nothing on its own."""
    much = []
    for l in lines:
        for a, b in halls(l):
            sp = l["spots"]
            s = chain(np.array([q[:2] for q in sp]))
            inside = [i for i in range(1, len(sp) - 1) if a - 4 < s[i] < b + 4]
            if any(sp[i][4] == STATION for i in inside):
                continue
            much.append(l["name"])
            for i in inside:
                sp[i] = (*sp[i][:4], BEND)
            if inside:
                i = min(inside, key=lambda i: abs(s[i] - (a + b) / 2))
                sp[i] = (*sp[i][:4], STATION)
            else:
                i = int(np.searchsorted(s, (a + b) / 2))
                t = ((a + b) / 2 - s[i - 1]) / (s[i] - s[i - 1])
                x, y, z = (sp[i - 1][c] + (sp[i][c] - sp[i - 1][c]) * t for c in (0, 1, 3))
                g = float(src.lands([(x, y)])[0])
                sp.insert(i, (x, y, g if g == g else z - USUAL[l["kind"]][5], z, STATION))
    return much


def measure(lines):
    """Puts in what the laser scan shows: sags, the height of the rope on its supports, how far apart the two directions are, and what kind of masts carry a cable car. What it does not show gets what the rest of the same rope says, then what is usual."""
    some = [l for l in lines if l["kind"] <= FUNITEL]
    # (a bend in a station carries nothing; what lies close behind another support is of one with it)
    solid = lambda l: [i for i, s in enumerate(l["spots"]) if s[4] != BEND]
    jobs = [
        (k, [l["spots"][i] for i in solid(l)], l["pull"], 2.5, l["kind"] in (TRAM, FUNITEL) or l["ropes"] > 1)
        for k, l in enumerate(some)
    ]
    # (minutes of work: kept for each rope as long as neither it nor the way of measuring changes)
    squares = sorted((t.name, (v := t.stat()).st_size, v.st_mtime_ns) for t in cableway_scan.FOLDER.glob("*.npz"))
    how = zlib.crc32(pathlib.Path(cableway_fit.__file__).read_bytes() + repr(squares).encode())
    f = src.FOLDER / f"measured-{how:08x}.pickle"
    kept = pickle.loads(f.read_bytes()) if f.exists() else {}
    if new := [j for j in jobs if repr(j[1:]) not in kept]:
        print(f"measuring {len(new)} of {len(jobs)} ropes", flush=True)
        got = cableway_fit.lines(cableway_scan.FOLDER, new)
        kept |= {repr(j[1:]): got[j[0]] for j in new}
        for old in src.FOLDER.glob("measured-*.pickle"):
            old.unlink()
        f.write_bytes(pickle.dumps(kept))
    found = [kept[repr(j[1:])] for j in jobs]
    pulls, moved = collections.defaultdict(list), []
    for k, l in enumerate(some):
        at, (spans, high, gauge, masts, years, across, feet) = solid(l), found[k]
        sp = [l["spots"][i] for i in at]
        lever = levers(sp)
        ok = [i for i, f in enumerate(spans) if f]
        l["scan"], l["seen"] = (
            max(years, default=0),
            sum(lever[i] ** 0.5 for i in ok) / max(1e-9, sum(v**0.5 for v in lever)),
        )
        if ok:
            w = np.array([min(1, spans[i][1]) * lever[i] for i in ok])
            l["pull"] = float(
                np.clip(
                    sum(spans[i][0] * w[n] for n, i in enumerate(ok)) / sum(lever[i] * w[n] for n, i in enumerate(ok)),
                    0.4 * l["pull"],
                    1.6 * l["pull"],
                )
            )
            if l["seen"] > 0.4:
                pulls[l["kind"], l["ropes"]].append(l["pull"])
        # (not that of a neighbour's rope)
        if gauge and not l["known"] and 0.6 < gauge / l["gauge"] < 1.7:
            l["gauge"] = gauge
        l["fit"], l["leans"] = {}, {}
        for n, i in enumerate(at):
            x, y, land_, rope, kind = l["spots"][i]
            if kind != STATION and 0 < n < len(at) - 1:
                a, b = sp[n - 1], sp[n + 1]
                dx, dy = (b[0] - a[0]) / (r := max(1.0, math.hypot(b[0] - a[0], b[1] - a[1]))), (b[1] - a[1]) / r
                side = float(np.mean(across[n])) if across[n] else 0.0
                if 0.3 < abs(side) < 4:
                    x, y = x - dy * side, y + dx * side
                    moved.append((l, i))
            # (stations keep the survey's height: a rope runs level through them, the parabola does not)
            if high[n] and kind != STATION:
                rope += high[n][0] if high[n][1] > 1 else high[n][0] / 2
            if masts[n] and kind in (TUBE, LATTICE, PORTAL) and (l["kind"] in (TRAM, FUNITEL) or l["ropes"] > 1):
                kind = {"tube": TUBE, "lattice": LATTICE, "portal": PORTAL}[masts[n]]
            l["spots"][i] = (x, y, land_, rope, kind)
            if spans[n]:
                l["fit"][i] = spans[n]
            if feet[n] is not None:
                l["leans"][i] = feet[n]
    # (beyond the border the land stays as the survey's point has it)
    for (l, i), g in zip(moved, src.lands([l["spots"][i][:2] for l, i in moved])):
        if g == g:
            l["spots"][i] = (*l["spots"][i][:2], float(g), *l["spots"][i][3:])
    usual = {k: float(np.median(v)) for k, v in pulls.items()}
    print(
        "weight over pull, by the scan: "
        + ", ".join(
            f"{KIND_NAMES[k]}{'' if r == 1 else f' on {r} ropes'} {v:.2e} ({len(pulls[k, r])} lines, {np.percentile(pulls[k, r], 10):.1e} to {np.percentile(pulls[k, r], 90):.1e})"
            for (k, r), v in sorted(usual.items())
        )
    )
    for l in some:
        if not l["fit"]:
            l["pull"] = usual.get((l["kind"], l["ropes"]), l["pull"])
    return usual


def leaning(lines):
    """Puts in for each spot how many metres the foot of its mast is from the head, along the line from the spot before to the one after, and the land there. Masts stand about square to the rope: the scan's 465 of every fifth line lean by 0.55 of
    its slope in the middle, and the others are taken to do so too."""
    some = []
    for l in lines:
        sp, l["feet"], l["below"] = l["spots"], [0.0] * len(l["spots"]), [s[2] for s in l["spots"]]
        for i, s in enumerate(sp):
            if s[4] not in (TUBE, LATTICE, PORTAL) or l["kind"] >= DRAG:
                continue
            (ax, ay, _, az, _), (bx, by, _, bz, _) = sp[i - 1], sp[i + 1]
            slopes = [
                math.atan2(s[3] - az, math.hypot(s[0] - ax, s[1] - ay)),
                math.atan2(bz - s[3], math.hypot(bx - s[0], by - s[1])),
            ]
            some.append(
                (
                    l,
                    i,
                    l.get("leans", {}).get(i, LEAN * math.tan(sum(slopes) / 2)),
                    (bx - ax) / (d := max(1.0, math.hypot(bx - ax, by - ay))),
                    (by - ay) / d,
                )
            )
    # (the foot is on other land than what is below the head, and that much longer or shorter is the mast)
    for _ in range(2):
        for l, i, k, *_ in some:
            l["feet"][i] = k * (l["spots"][i][3] - l["below"][i])
        for (l, i, *_), g in zip(
            some,
            src.lands(
                [(l["spots"][i][0] + x * l["feet"][i], l["spots"][i][1] + y * l["feet"][i]) for l, i, _, x, y in some]
            ),
        ):
            if g == g:
                l["below"][i] = float(g)
    # (at a cliff the two rounds jump from its foot to its rim and back: there the mast goes down from its head, leaning as it does, to where it meets the land first, and stands a metre in from the edge: the file rounds by up to 0.2 m)
    lost, down = (
        [v for v in some if abs(v[0]["feet"][v[1]] - v[2] * (v[0]["spots"][v[1]][3] - v[0]["below"][v[1]])) > 3],
        np.arange(0, 100, 0.5),
    )
    for l, i, k, dx, dy in lost:
        x, y, _, rope, kind = l["spots"][i]
        there = src.lands([(x + dx * k * z, y + dy * k * z) for z in down])
        if not (meets := np.flatnonzero(there >= rope - down)).size:
            raise SystemExit(f"a mast of {l['name']} meets no land")
        l["feet"][i] = float(k * down[meets[0]]) + math.copysign(1, k)
        l["below"][i] = float(src.lands([(x + dx * l["feet"][i], y + dy * l["feet"][i])])[0])
        # (what it is was taken from its height over the land below its head)
        if l["kind"] == TRAM and kind == LATTICE and rope - l["below"][i] <= 14:
            l["spots"][i] = (*l["spots"][i][:4], TUBE)
    print(
        "masts at a cliff: "
        + ", ".join(
            f"{l['name']} {l['spots'][i][3] - l['below'][i]:.0f} m tall, {abs(l['feet'][i]):.1f} m from below its head"
            for l, i, *_ in lost
        )
    )
    # (less than the file counts is no lean, and the foot is right below the head)
    for l, i, *_ in some:
        if cableway_file.half(l["feet"][i] * 10) == 0:
            l["feet"][i], l["below"][i] = 0.0, l["spots"][i][2]


def levers(sp):
    """Of each span: its sag for each part of weight over pull."""
    return [((b[0] - a[0]) ** 2 + (b[1] - a[1]) ** 2 + (b[3] - a[3]) ** 2) / 8 for a, b in zip(sp, sp[1:])]


def sagging(l):
    """The sags of a line: measured ones, drawn to what the whole rope says where little of a span was seen."""
    out = []
    for i, v in enumerate(levers(l["spots"])):
        f = l.get("fit", {}).get(i)
        # (a span that a bend divides is no longer the one measured)
        if f and l["spots"][i + 1][4] != BEND and l["spots"][i][4] != BEND:
            out.append(max(0.0, (f[1] * f[0] + 0.15 * l["pull"] * v) / (f[1] + 0.15)))
        else:
            out.append(l["pull"] * v)
    return out + [0.0]


def clear(lines, step=9.0):
    """No rope hangs lower than what runs on it needs: where the usual sag would bring it down to the land, it is pulled tighter. Returns the spans where even a straight rope would touch it, and by how much."""
    spans = [
        (l, i, a, b, s[i], s[-1] - s[i])
        for l in lines
        for s in [chain(np.array([p[:2] for p in l["spots"]]))]
        for i, (a, b) in enumerate(zip(l["spots"], l["spots"][1:]))
    ]
    count = np.array([max(1, int(math.hypot(b[0] - a[0], b[1] - a[1]) / step)) for _, _, a, b, *_ in spans])
    of = np.repeat(np.arange(len(spans)), count)
    t = (np.arange(len(of)) - np.repeat(np.cumsum(count) - count, count) + 0.5) / count[of]
    a, b = (np.array([s[k][:4] for s in spans])[of] for k in (2, 3))
    p = a + (b - a) * t[:, None]
    need = np.array([NEEDS[s[0]["kind"]] for s in spans])[of]
    # (near a low support what hangs there comes down to the land by itself; and a station lies in its land, or the land's model in the station)
    need = np.minimum(need, np.minimum(a[:, 3] - a[:, 2] + 40 * t, b[:, 3] - b[:, 2] + 40 * (1 - t)))
    on = np.hypot(*(p - a)[:, :2].T)
    start, to = (np.array([s[k] for s in spans])[of] for k in (4, 5))
    out = np.minimum(start + on, to - on) > 40
    room = np.where(out, p[:, 3] - src.lands(p[:, :2]) - need, np.inf)
    most, least = np.full(len(spans), np.inf), np.full(len(spans), np.inf)
    np.minimum.at(most, of, room / (4 * t * (1 - t)))
    np.minimum.at(least, of, room + need)
    for (l, i, *_), m in zip(spans, most):
        if m < l["sags"][i]:
            l["sags"][i] = max(0.0, float(m))
    return [(l, i, float(v)) for (l, i, *_), v in zip(spans, least) if v < 0]


def build():
    facts = json.loads(FACTS.read_text())
    federal, (mapped, pylons), stops = src.federal(), src.mapped(), src.stops()
    ropes = [r for r in src.surveyed() if r["kind"] in OF_TLM and len(r["points"]) > 1] + newer(mapped)
    out_of_use = gone(ropes, mapped)
    print(
        f"{len(out_of_use)} ropes out of use are left out: "
        + "; ".join(f"{n} {why}" for why, n in collections.Counter(out_of_use.values()).items())
    )
    print(
        "  of these for people: "
        + ", ".join(f"{r['name']} ({r['kind']})" for r in ropes if r["id"] in out_of_use and OF_TLM[r["kind"]] < DRAG)
    )
    ropes = [r for r in ropes if r["id"] not in out_of_use]
    left = match(ropes, federal, mapped)
    # (looked at one by one: replaced by a newer rope that the survey has, or drawn wrongly by the BAV; OpenStreetMap has none of them either)
    print(
        f"{len(left)} lines of the BAV without a rope are left out: "
        + ", ".join(f"{f['nr']} {f['name']}" for f in left)
    )
    at, out = cKDTree([s[2] for s in stops]), []
    for r in ropes:
        nrs = [f["nr"] for f in r["federal"]]
        fact = facts.get(r["id"][:8], {})
        kind, p = kind_of(OF_TLM[r["kind"]], r, fact), r["points"]
        if p[0, 2] > p[-1, 2]:
            p = p[::-1]
        long = chain(p)[-1]
        known = [st for f in r["federal"] for st in f["stations"]]
        supports = (
            np.concatenate(
                [f["supports"] for f in r["federal"]]
                + [pylons[beside(pylons, p)[0] < 12] if kind < DRAG else np.zeros((0, 2))]
            )
            if kind < DRAG
            else np.zeros((0, 2))
        )
        middle = [st[3] for st in known if min(np.hypot(*(st[3] - e[:2])) for e in (p[0], p[-1])) > 60]
        gauge, carry, *_ = USUAL[kind]
        if kind == GONDOLA and "3S" in r["name"]:
            gauge, carry = 12.0, 2
        gauge, carry = fact.get("gauge", gauge), fact.get("ropes", carry)
        sp = spots(
            kind, p, supports, middle, fact.get("near", {TRAM: 60, FUNITEL: 75}.get(kind, 75 if carry > 1 else 14))
        )
        # (what the survey does not have comes with its stations only)
        if "supports" in r:
            sp = [(*s[:4], STATION) for s in sp]

        def stop(e):
            """The timetable's number of a station: the BAV's, or the nearest stop of a cableway."""
            for n, _, _, q in known:
                if n and np.hypot(*(q - e[:2])) < 90:
                    return n
            if kind >= DRAG:
                return 0
            d, k = at.query(e[:2])
            return stops[k][0] if d < 120 else 0

        cabins, seats = vehicles(kind, long, (r["map"] or {"tags": {}})["tags"], fact)
        name = (
            fact.get("name")
            or r["name"]
            or (nrs and r["federal"][0]["name"])
            or (r["map"] or {"tags": {}})["tags"].get("name", "")
        )
        out.append(
            dict(
                kind=kind,
                id=int(r["id"][:8], 16),
                name=name if kind != GOODS else "",
                stops=(stop(p[0]), stop(p[-1])),
                gauge=gauge,
                ropes=carry,
                cabins=min(2000, cabins),
                seats=seats,
                spots=sp,
                new=r.get("supports"),
                known="gauge" in fact,
                pull=PULL_3S if kind == GONDOLA and carry > 1 else USUAL[kind][4],
                measured="supports" not in r,
                year=r["year"],
                nrs=nrs,
                federal=r["federal"],
            )
        )
    print(
        "stations in the middle of a line, by their roofs: "
        + ", ".join(stops_between([l for l in out if l["kind"] <= FUNITEL and l["new"] is None]))
    )
    measure([l for l in out if l["new"] is None])
    print(
        f"{propped(out)} supports made up on {sum(not l['measured'] for l in out)} lines: "
        + ", ".join(f"{sum(not l['measured'] and l['kind'] == k for l in out)} {w}" for k, w in enumerate(KIND_NAMES))
    )
    leaning(out)
    for l in out:
        l["sags"] = sagging(l)
    low = clear(out)
    print(
        f"{len(low)} spans go through the land, even if straight ({sum(l['kind'] <= FUNITEL for l, *_ in low)} of them for people): "
        + ", ".join(
            f"{l['name'] or KIND_NAMES[l['kind']]} {m:.0f} m" for l, _, m in sorted(low, key=lambda v: v[2])[:12]
        )
    )
    return sorted(out, key=lambda l: (round(l["spots"][0][0] / 5000), l["spots"][0][1]))


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument(
        "--only",
        help="lines whose names have one of these words in them: to look at, in the cache folder and not in the app",
    )
    a = a.parse_args()
    lines = build()
    to = OUT
    if a.only:
        lines, to = (
            [l for l in lines if any(w.strip().lower() in l["name"].lower() for w in a.only.split(","))],
            src.FOLDER / "only.bin",
        )
    if not lines:
        raise SystemExit("no line has such a name")
    data = cableway_file.pack(lines)
    for l, there in zip(lines, cableway_file.read(data), strict=True):
        s = np.array([(*s, *more) for s, *more in zip(l["spots"], l["sags"], l["feet"], l["below"])])
        assert (np.abs(there["spots"] - s) < [0.3, 0.3, 0.06, 0.06, 0.1, 0.06, 0.06, 0.06]).all(), l["name"]
    to.write_bytes(data)
    n = collections.Counter(l["kind"] for l in lines)
    print(
        f"{to}: {len(lines)} lines ({', '.join(f'{n[k]} {w}' for k, w in enumerate(KIND_NAMES))}), {sum(len(l['spots']) for l in lines)} spots, {len(data) / 1000:.0f} KB"
    )


if __name__ == "__main__":
    main()
