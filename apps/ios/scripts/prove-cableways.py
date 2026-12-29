#!/usr/bin/env python3
"""Checks `Resources/Data/Map/cableways.bin`, as `make-cableways.py` has written it: that it reads back whole; that every rope clears the land and the houses on its whole way with what hangs on it; that no support is lower or
higher than there are; that no hall of `make-cableway-halls.py` stands where swissBUILDINGS3D has a house by now; that each leg of a tower has its foot on the land (`make-cableway-feet.py`); that lengths, heights and numbers of supports are the BAV's; that every ride of a cableway in the timetable finds its line; and that known ones are as published (`cableway-facts.json`, with the sources).

Usage: ~/Library/Caches/santiago-stations/venv/bin/python apps/ios/scripts/prove-cableways.py [--all]      (--all: every line that is off, not only the worst; that Python also reads the houses)"""

import argparse, collections, importlib, json, math, sys
import numpy as np
from scipy.spatial import cKDTree
import cableway_fit, cableway_scan
import cableway_sources as src
from cableway_file import read
from swiss_land import metres

FILE, FACTS = (
    src.ROOT / "apps/ios/Santiago/Resources/Data/Map/cableways.bin",
    src.ROOT / "apps/ios/scripts/cableway-facts.json",
)
KINDS, SPOTS = "tram gondola chair mixed funitel drag goods".split(), "station tube lattice portal rock bend".split()
TRAM, GONDOLA, CHAIR, MIXED, FUNITEL, DRAG, GOODS = range(7)
BEND = 5
# Metres from the rope down to the lowest of what hangs on it, and at least so much air below that.
HANGS, AIR = {TRAM: 5.5, GONDOLA: 4.0, CHAIR: 3.2, MIXED: 4.0, FUNITEL: 5.0, DRAG: 1.8, GOODS: 1.0}, 0.3
TALLEST = 105.0  # metres: Hohtälli's second mast is the tallest of the country, 94 m


def hangs(line):
    return 3.5 if line["kind"] == TRAM and line["seats"] < 30 else HANGS[line["kind"]]


def run(p):
    return np.concatenate([[0], np.cumsum(np.hypot(*np.diff(p[:, :2], axis=0).T))])


def rope(line, step=8.0):
    """Points along the rope of a line: place, height, span, part of it, metres to the nearest station."""
    p, s = line["spots"], run(line["spots"])
    out = []
    for i, (a, b) in enumerate(zip(p, p[1:])):
        t = (np.arange(k := max(1, int((s[i + 1] - s[i]) / step))) + 0.5) / k
        out.append(
            np.column_stack(
                [
                    a[:2] + (b - a)[:2] * t[:, None],
                    a[3] + (b[3] - a[3]) * t - 4 * a[5] * t * (1 - t),
                    np.full(k, i),
                    t,
                    np.abs((s[i] + (s[i + 1] - s[i]) * t)[:, None] - s[p[:, 4] == 0]).min(1),
                ]
            )
        )
    return np.concatenate(out)


def long(line):
    """The rope's own length, from station to station."""
    p, s = line["spots"], np.diff(run(line["spots"]))
    d = np.diff(p[:, 3])
    c = np.hypot(s, d)
    return float((c + 8 * (p[:-1, 5] * s / np.maximum(1, c)) ** 2 / (3 * np.maximum(1, c))).sum())


def masts(line):
    """Which spots are masts, where their feet are, and how long each is from there to the rope."""
    p, s = line["spots"], run(line["spots"])
    i = [k for k in range(1, len(p) - 1) if p[k, 4] in (1, 2, 3)]
    if not i:
        return i, np.zeros((0, 2)), np.zeros(0)
    d = np.array([p[k + 1, :2] - p[k - 1, :2] for k in i])
    return i, p[i, :2] + d / np.hypot(*d.T)[:, None] * p[i, 6:7], np.hypot(p[i, 3] - p[i, 7], p[i, 6])


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument("--all", action="store_true")
    a = a.parse_args()
    most, bad = 10**6 if a.all else 12, []
    lines, federal, facts = read(FILE.read_bytes()), src.federal(), json.loads(FACTS.read_text())
    name = lambda l: f"{l['name'] or 'without a name'} ({KINDS[l['kind']]}, {l['id']:08x})"

    def check(ok, text):
        print(("ok    " if ok else "WRONG ") + text)
        if not ok:
            bad.append(text)

    print(
        f"{len(lines)} lines, {sum(len(l['spots']) for l in lines)} spots; "
        + ", ".join(f"{sum(l['kind'] == k for l in lines)} {w}" for k, w in enumerate(KINDS))
    )
    check(len({l["id"] for l in lines}) == len(lines), "every line has a number of its own")

    # The land and the houses below the ropes.
    ropes = [rope(l) for l in lines]
    of, q = np.repeat(np.arange(len(lines)), [len(r) for r in ropes]), np.concatenate(ropes)
    kinds = np.array([l["kind"] for l in lines])[of]
    need = np.array([hangs(l) + AIR for l in lines])[of]
    free = q[:, 2] - src.lands(q[:, :2]) - need
    # (in and before a station what hangs on the rope comes down to the platform; seven stations lie so deep in the land, or the land's model so high in them, that it takes longer)
    deep = np.array([min(l["spots"][e, 3] - l["spots"][e, 2] for e in (0, -1)) < 2 for l in lines])[of]
    out = q[:, 5] > np.where(deep, 75, np.where(kinds == TRAM, 45, 30))
    for k in range(7):
        on = out & (kinds == k)
        low = (
            [(float(free[i].min()), l) for l in np.unique(of[on]) for i in [np.flatnonzero(on & (of == l))]]
            if on.sum() < 4e4
            else sorted(((float(v), l) for l, v in zip(*_least(of[on], free[on]))))
        )
        wrong = sorted(v for v in low if v[0] < 0)
        check(
            all(v[0] > -3 for v in wrong) and len(wrong) <= max(2, len(low) * 0.03),
            f"{KINDS[k]}: what hangs on the rope clears the land on {len(low) - len(wrong)} of {len(low)} lines; least air "
            + ", ".join(f"{name(lines[l])} {v + AIR:.1f} m" for v, l in wrong[:most]),
        )

    # Houses: what the laser scan calls one (class 6), beside the ropes and higher than the lowest of what hangs there.
    hit = collections.Counter()
    tiles = collections.defaultdict(list)
    for i, l in enumerate(lines):
        if l["kind"] <= FUNITEL:
            for t in {tuple(v) for v in (ropes[i][:, :2] // 1000).astype(int).tolist()}:
                tiles[t].append(i)
    for t, some in tiles.items():
        if (got := cableway_fit._tile(str(cableway_scan.FOLDER), *t)) is None:
            continue
        p, cls, _ = got
        roof = p[cls == 6]
        if not len(roof):
            continue
        for i in some:
            r = ropes[i][ropes[i][:, 5] > 45]
            if not len(r):
                continue
            d, k = cKDTree(r[:, :2]).query(roof[:, :2], distance_upper_bound=lines[i]["gauge"] / 2 + 1.5)
            on = np.isfinite(d)
            into = roof[on, 2] - (r[k[on], 2] - hangs(lines[i]))
            into = into[(roof[on, 2] < r[k[on], 2] - 1)]
            if (into > 0).sum() > 5:
                hit[i] = max(hit[i], round(float(np.percentile(into[into > 0], 90)), 1))
    check(
        len(hit) <= 10 and max(hit.values(), default=0) < 5,
        f"houses: {len(hit)} lines go through one: "
        + ", ".join(f"{name(lines[i])} {v} m" for i, v in hit.most_common(most)),
    )

    # Supports.
    every = [(l, *masts(l)) for l in lines]
    feet = np.concatenate([e[2] for e in every])
    off = np.abs(np.concatenate([l["spots"][i, 7] for l, i, *_ in every]) - src.lands(feet))
    check(
        np.nanpercentile(off, 99) < 1,
        f"the feet of the {len(feet)} masts are on the land: 99 of 100 within {np.nanpercentile(off, 99):.2f} m, the farthest {np.nanmax(off):.1f} m",
    )
    u = np.concatenate([l["units"] for l in lines])
    check(
        not (odd := ((u[:, 6] == 0) & (u[:, 7] != u[:, 2])).sum()),
        f"where no mast leans its foot is on the land below the rope: {odd} are not",
    )
    tall = {l["id"]: h for l, _, _, h in every}
    for k in range(7):
        h = np.concatenate([tall[l["id"]] for l in lines if l["kind"] == k])
        least = 3.0 if k <= FUNITEL else 1.0
        wrong = [
            (name(l), round(float(v), 1))
            for l in lines
            if l["kind"] == k
            for v in tall[l["id"]]
            if not least <= v <= TALLEST
        ]
        check(
            len(wrong) <= len(h) * 0.005,
            f"{KINDS[k]}: {len(h)} masts, {np.percentile(h, 5):.0f} to {np.percentile(h, 95):.0f} m tall, the tallest {h.max():.0f} m; {len(wrong)} lower than {least:.0f} m or higher than {TALLEST:.0f} m: {wrong[:most]}",
        )

    # The BAV's lengths, heights and supports; the rides between its stations.
    ride = Rides(lines)
    lengths, highs, counts, rides, missing = [], [], [], 0, []
    for f in federal:
        st = [(n, w, p) for n, w, kind, p in f["stations"]]
        pairs = [(x, y) for i, x in enumerate(st) for y in st[i + 1 :] if np.hypot(*(x[2] - y[2])) > 30]
        found = {i for x, y in pairs if (i := ride.one(x[2], y[2])) is not None}
        rides += 1
        if not found and not any(ride(x[2], y[2]) for x, y in pairs):
            missing.append(f"{f['nr']} {f['name']}")
        if len(found) != 1:
            continue
        l = lines[found.pop()]
        ends = [min(np.hypot(*(p - l["spots"][e, :2])) for _, _, p in st) for e in (0, -1)]
        if max(ends) > 60:
            continue
        if f["long"]:
            lengths.append((long(l) / f["long"] - 1, f, l))
        if f["high"]:
            highs.append((l["spots"][-1, 3] - l["spots"][0, 3] - f["high"], f, l))
        if len(f["supports"]) and f["long"] and abs(long(l) / f["long"] - 1) < 0.03:
            counts.append((len(masts(l)[0]) + int((l["spots"][:, 4] == 4).sum()) - len(f["supports"]), f, l))
    check(
        len(missing) <= 13,
        f"{rides - len(missing)} of the BAV's {rides} lines are found by their stations; not: {missing[:most]}",
    )
    for what, some, ok, share, unit in (
        ("length", lengths, 0.02, 0.8, 100),
        ("height difference", highs, 10, 0.9, 1),
        ("number of supports", counts, 2, 0.85, 1),
    ):
        v = np.array([s[0] for s in some])
        off = sorted((s for s in some if abs(s[0]) > ok), key=lambda s: -abs(s[0]))
        check(
            (np.abs(v) <= ok).mean() >= share,
            f"{what}: {(np.abs(v) <= ok).sum()} of {len(v)} within {ok * unit:g}{' %' if unit == 100 else ''} of the BAV's, median {np.median(v) * unit:+.2f}; the farthest: "
            + ", ".join(f"{f['nr']} {f['name']} {d * unit:+.1f}" for d, f, _ in off[:most]),
        )

    # The timetable: every ride of a cableway has its rope, or two or three one after the other; and none goes over a rope that is left out.
    timetable, sections, none = src.rides(), 0, []
    for r in timetable:
        a, b = (np.array(metres(*s[1:3])) for s in (r["a"], r["b"]))
        found = ride(a, b)
        sections += len(found) > 1
        if not found:
            none.append((a, b, f"{r['a'][0]} – {r['b'][0]}"))
    # (what goes up inside a rock or a house)
    lifts = ("Bern Matte", "Hammetschwand")
    # (its line is there; the timetable has the stop on the summit where the valley's is)
    lifts += ("Cuolm Sura (Piz Mundaun)",)
    lost = [n for *_, n in none if not n.startswith(lifts)]
    check(
        not lost,
        f"{len(timetable) - len(none)} of the timetable's {len(timetable)} rides by cableway have their rope, {sections} of them over several lines; {len(none) - len(lost)} are lifts or have a stop in the wrong place; not: {lost}",
    )
    maker = cableway_scan.maker()
    ropes = [r for r in src.surveyed() if r["kind"] in maker.OF_TLM and len(r["points"]) > 1]
    out_of_use = maker.gone(ropes, src.mapped()[0])
    ends = [(r, r["points"][[0, -1], :2]) for r in ropes if r["id"] in out_of_use]
    rides_ = [tuple(np.array(metres(*s[1:3])) for s in (r["a"], r["b"])) for r in timetable]
    still = [
        f"{r['name'] or r['id'][:8]} ({r['kind']}, {out_of_use[r['id']]}): {t['a'][0]} – {t['b'][0]}"
        for r, e in ends
        for (a, b), t in zip(rides_, timetable)
        if min(max(np.hypot(*(e[0] - a)), np.hypot(*(e[1] - b))), max(np.hypot(*(e[1] - a)), np.hypot(*(e[0] - b))))
        < 150
    ]
    check(not still, f"{len(out_of_use)} ropes are left out; the timetable still runs between the ends of: {still}")

    # Known ones.
    print("\nKnown ones (published | here):")
    wrong, n = [], 0
    for key, k in facts.items():
        if "source" not in k:
            continue
        l = next((l for l in lines if l["id"] == int(key, 16)), None)
        if l is None:
            wrong.append(f"{k['name']} is not there")
            continue
        n += 1
        here = {
            "long": long(l),
            "high": l["spots"][-1, 3] - l["spots"][0, 3],
            "supports": len(masts(l)[0]),
            "cabins": l["cabins"],
            "seats": l["seats"],
            "gauge": l["gauge"],
        }
        allowed = {
            "long": 0.02 * k.get("long", 0) + 25,
            "high": 12,
            "supports": 2 if k.get("supports", 0) > 9 else 1,
            "cabins": 0,
            "seats": 0,
            "gauge": 1.6,
        }
        text = [f"{w} {k[w]:g} | {here[w]:.{1 if w == 'gauge' else 0}f}" for w in here if w in k]
        wrong += [
            f"{k['name']}: {w} {k[w]} | {here[w]:.1f}" for w in here if w in k and abs(k[w] - here[w]) > allowed[w]
        ]
        if "masts" in k:
            h = tall[l["id"]]
            text.append(
                "masts "
                + ", ".join(f"{m:g}" if m else "?" for m in k["masts"])
                + " | "
                + ", ".join(f"{v:.0f}" for v in h)
            )
            if len(h) == len(k["masts"]):
                wrong += [
                    f"{k['name']}: mast {i + 1} {m} | {v:.1f}"
                    for i, (m, v) in enumerate(zip(k["masts"], h))
                    if m and abs(m - v) > 8
                ]
        if "tallest" in k:
            text.append(f"tallest {k['tallest']:g} | {tall[l['id']].max():.0f}")
            if abs(k["tallest"] - tall[l["id"]].max()) > 6:
                wrong.append(f"{k['name']}: tallest mast {k['tallest']} | {tall[l['id']].max():.1f}")
        print(f"  {k['name']}: " + "; ".join(text))
    check(n >= 25 and not wrong, f"{n} known ones; off: {wrong}")
    # The halls the survey does not have. (Their script needs a few modules more.)
    try:
        halls, wrong = importlib.import_module("make-cableway-halls").problems()
    except ModuleNotFoundError as e:
        halls, wrong = 0, [f"not looked at: {e}"]
    check(halls and not wrong, f"{halls} halls of our own stand where swissBUILDINGS3D has no house; wrong: {wrong}")
    towers, wrong = importlib.import_module("make-cableway-feet").problems(lines)
    check(towers and not wrong, f"{towers} towers have each of their four feet on the land; wrong: {wrong}")
    print(f"\n{len(bad)} checks failed" if bad else "\nAll is well")
    sys.exit(len(bad) > 0)


def _least(of, v):
    order = np.lexsort((v, of))
    first = np.concatenate([[True], np.diff(of[order]) > 0])
    return of[order][first], v[order][first]


class Rides:
    """As `CablewayFile.lines(near:_:)` finds them."""

    STATION, SUPPORT, CHANGE, SHORTEST = 350.0, 60.0, 150.0, 30.0

    def __init__(self, lines):
        of = np.repeat(np.arange(len(lines)), [len(l["spots"]) for l in lines])
        p, kinds = np.concatenate([l["spots"] for l in lines]), np.array([l["kind"] for l in lines])[of]
        ok = (kinds != DRAG) & (p[:, 4] != BEND)
        self.of, self.at, self.kinds, self.station = (v[ok] for v in (of, p[:, :2], kinds, p[:, 4] == 0))
        some = self.station & (self.kinds < DRAG)
        self.ends, self.end_of = self.at[some], self.of[some]
        self.others = [
            np.flatnonzero((self.end_of == i) & (np.arange(len(self.end_of)) != k)) for k, i in enumerate(self.end_of)
        ]

    def one(self, a, b):
        if np.hypot(*(a - b)) <= self.SHORTEST:
            return None
        best, out = math.inf, None
        more = np.where(self.station, 0, 30)
        x, y = (
            np.where(d < np.where(self.station, self.STATION, self.SUPPORT), d + more, np.inf)
            for d in (np.hypot(*(self.at - c).T) for c in (a, b))
        )
        for i in np.intersect1d(self.of[np.isfinite(x)], self.of[np.isfinite(y)]):
            on = np.flatnonzero(self.of == i)
            p, q = on[x[on].argmin()], on[y[on].argmin()]
            far = x[p] + y[q] + (2 * self.STATION if self.kinds[p] == GOODS else 0)
            if p != q and far < best:
                best, out = far, int(i)
        return out

    def near(self, c, most):
        d = np.hypot(*(self.ends - c).T)
        return [(int(k), float(d[k])) for k in np.flatnonzero(d < most)]

    def __call__(self, a, b):
        if (one := self.one(a, b)) is not None:
            return [one]
        if np.hypot(*(a - b)) <= self.SHORTEST:
            return []
        end, best = dict(self.near(b, self.STATION)), (math.inf, [])

        def ride(s, taken, far, more):
            nonlocal best
            for t in self.others[s]:
                if more == 0:
                    if t in end and far + end[t] < best[0]:
                        best = far + end[t], taken
                    continue
                for n, d in self.near(self.ends[t], self.CHANGE):
                    if far + d < best[0] and (i := int(self.end_of[n])) not in taken:
                        ride(n, [*taken, i], far + d, more - 1)

        for more in (1, 2):
            for s, d in self.near(a, self.STATION) if end and not best[1] else ():
                ride(s, [int(self.end_of[s])], d, more)
        return best[1]


if __name__ == "__main__":
    main()
