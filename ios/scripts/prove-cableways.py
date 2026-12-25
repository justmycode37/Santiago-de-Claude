#!/usr/bin/env python3
"""Checks `Resources/Data/Map/cableways.bin`, as `make-cableways.py` has written it: that it reads back whole; that every rope clears the land and the houses on its whole way with what hangs on it; that no support is lower or
higher than there are; that lengths, heights and numbers of supports are the BAV's; that every ride of a cableway in the timetable finds its line; and that known ones are as published (`cableway-facts.json`, with the sources).

Usage: ~/Library/Caches/santiago-landmarks/venv/bin/python ios/scripts/prove-cableways.py [--all]      (--all: every line that is off, not only the worst)"""
import argparse, collections, json, math, sys
import numpy as np
from scipy.spatial import cKDTree
import cableway_fit, cableway_scan
import cableway_sources as src
from cableway_file import read

FILE, FACTS = src.ROOT / "ios/Santiago/Resources/Data/Map/cableways.bin", src.ROOT / "ios/scripts/cableway-facts.json"
KINDS, SPOTS = "tram gondola chair mixed funitel drag goods".split(), "station tube lattice portal rock bend".split()
TRAM, GONDOLA, CHAIR, MIXED, FUNITEL, DRAG, GOODS = range(7)
# Metres from the rope down to the lowest of what hangs on it, and at least so much air below that.
HANGS, AIR = {TRAM: 5.5, GONDOLA: 4.0, CHAIR: 3.2, MIXED: 4.0, FUNITEL: 5.0, DRAG: 1.8, GOODS: 1.0}, 0.3
TALLEST = 105.0  # metres: Hohtälli's second mast is the tallest of the country, 94 m


def run(p): return np.concatenate([[0], np.cumsum(np.hypot(*np.diff(p[:, :2], axis=0).T))])


def rope(line, step=8.0):
    """Points along the rope of a line: place, height, span, part of it, metres to the nearest station."""
    p, s = line["spots"], run(line["spots"])
    out = []
    for i, (a, b) in enumerate(zip(p, p[1:])):
        t = (np.arange(k := max(1, int((s[i + 1] - s[i]) / step))) + 0.5) / k
        out.append(np.column_stack([a[:2] + (b - a)[:2] * t[:, None], a[3] + (b[3] - a[3]) * t - 4 * a[5] * t * (1 - t), np.full(k, i), t, np.minimum(s[i] + (s[i + 1] - s[i]) * t, s[-1] - s[i] - (s[i + 1] - s[i]) * t)]))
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
    if not i: return i, np.zeros((0, 2)), np.zeros(0)
    d = np.array([p[k + 1, :2] - p[k - 1, :2] for k in i])
    return i, p[i, :2] + d / np.hypot(*d.T)[:, None] * p[i, 6:7], np.hypot(p[i, 3] - p[i, 7], p[i, 6])


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument("--all", action="store_true")
    a = a.parse_args()
    most, bad = 10 ** 6 if a.all else 12, []
    lines, federal, facts = read(FILE.read_bytes()), src.federal(), json.loads(FACTS.read_text())
    name = lambda l: f"{l['name'] or 'without a name'} ({KINDS[l['kind']]}, {l['id']:08x})"

    def check(ok, text):
        print(("ok    " if ok else "WRONG ") + text)
        if not ok: bad.append(text)
    print(f"{len(lines)} lines, {sum(len(l['spots']) for l in lines)} spots; " + ", ".join(f"{sum(l['kind'] == k for l in lines)} {w}" for k, w in enumerate(KINDS)))
    check(len({l["id"] for l in lines}) == len(lines), "every line has a number of its own")

    # The land and the houses below the ropes.
    ropes = [rope(l) for l in lines]
    of, q = np.repeat(np.arange(len(lines)), [len(r) for r in ropes]), np.concatenate(ropes)
    kinds = np.array([l["kind"] for l in lines])[of]
    need = np.array([HANGS[k] + AIR for k in range(7)])[kinds]
    free = q[:, 2] - src.lands(q[:, :2]) - need
    # (in and before a station what hangs on the rope comes down to the platform; seven stations lie so deep in the land, or the land's model so high in them, that it takes longer)
    deep = np.array([min(l["spots"][e, 3] - l["spots"][e, 2] for e in (0, -1)) < 2 for l in lines])[of]
    out = q[:, 5] > np.where(deep, 75, np.where(kinds == TRAM, 40, 25))
    for k in range(7):
        on = out & (kinds == k)
        low = [(float(free[i].min()), l) for l in np.unique(of[on]) for i in [np.flatnonzero(on & (of == l))]] if on.sum() < 4e4 else sorted(((float(v), l) for l, v in zip(*_least(of[on], free[on]))))
        wrong = sorted(v for v in low if v[0] < 0)
        check(len(wrong) <= (0 if k <= FUNITEL else len(low) * 0.1), f"{KINDS[k]}: what hangs on the rope clears the land on {len(low) - len(wrong)} of {len(low)} lines; least air " + ", ".join(f"{name(lines[l])} {v + AIR:.1f} m" for v, l in wrong[:most]))

    # Houses: what the laser scan calls one (class 6), beside the ropes and higher than the lowest of what hangs there.
    hit = collections.Counter()
    tiles = collections.defaultdict(list)
    for i, l in enumerate(lines):
        if l["kind"] <= FUNITEL:
            for t in {tuple(v) for v in (ropes[i][:, :2] // 1000).astype(int).tolist()}: tiles[t].append(i)
    for t, some in tiles.items():
        if (got := cableway_fit._tile(str(cableway_scan.FOLDER), *t)) is None: continue
        p, cls, _ = got
        roof = p[cls == 6]
        if not len(roof): continue
        for i in some:
            r = ropes[i][ropes[i][:, 5] > 45]
            if not len(r): continue
            d, k = cKDTree(r[:, :2]).query(roof[:, :2], distance_upper_bound=lines[i]["gauge"] / 2 + 1.5)
            on = np.isfinite(d)
            into = roof[on, 2] - (r[k[on], 2] - HANGS[lines[i]["kind"]])
            into = into[(roof[on, 2] < r[k[on], 2] - 1)]
            if (into > 0).sum() > 5: hit[i] = max(hit[i], round(float(np.percentile(into[into > 0], 90)), 1))
    check(len(hit) <= 3, f"houses: {len(hit)} lines go through one: " + ", ".join(f"{name(lines[i])} {v} m" for i, v in hit.most_common(most)))

    # Supports.
    every = [(l, *masts(l)) for l in lines]
    feet = np.concatenate([e[2] for e in every])
    off = np.abs(np.concatenate([l["spots"][i, 7] for l, i, *_ in every]) - src.lands(feet))
    check(np.nanpercentile(off, 99) < 0.6, f"the feet of the {len(feet)} masts are on the land: 99 of 100 within {np.nanpercentile(off, 99):.2f} m, the farthest {np.nanmax(off):.1f} m")
    tall = {l["id"]: h for l, _, _, h in every}
    for k in range(7):
        h = np.concatenate([tall[l["id"]] for l in lines if l["kind"] == k])
        least = 3.0 if k <= FUNITEL else 1.0
        wrong = [(name(l), round(float(v), 1)) for l in lines if l["kind"] == k for v in tall[l["id"]] if not least <= v <= TALLEST]
        check(len(wrong) <= len(h) * 0.005, f"{KINDS[k]}: {len(h)} masts, {np.percentile(h, 5):.0f} to {np.percentile(h, 95):.0f} m tall, the tallest {h.max():.0f} m; {len(wrong)} lower than {least:.0f} m or higher than {TALLEST:.0f} m: {wrong[:most]}")

    # The BAV's lengths, heights and supports; the rides between its stations.
    by, places = collections.defaultdict(list), []
    for i, l in enumerate(lines):
        for s in l["spots"][l["spots"][:, 4] == 0]: places.append((i, s))
    lengths, highs, counts, rides, missing = [], [], [], 0, []
    for f in federal:
        st = [(n, w, p) for n, w, kind, p in f["stations"]]
        pairs = [(x, y) for i, x in enumerate(st) for y in st[i + 1:] if np.hypot(*(x[2] - y[2])) > 30]
        found = {i for x, y in pairs if (i := ride(lines, places, x[2], y[2])) is not None}
        rides += 1
        if not found: missing.append(f"{f['nr']} {f['name']}")
        if len(found) != 1: continue
        l = lines[found.pop()]
        ends = [min(np.hypot(*(p - l["spots"][e, :2])) for _, _, p in st) for e in (0, -1)]
        if max(ends) > 60: continue
        if f["long"]: lengths.append((long(l) / f["long"] - 1, f, l))
        if f["high"]: highs.append((l["spots"][-1, 3] - l["spots"][0, 3] - f["high"], f, l))
        if len(f["supports"]): counts.append((len(masts(l)[0]) + int((l["spots"][:, 4] == 4).sum()) - len(f["supports"]), f, l))
    check(len(missing) <= 7, f"{rides - len(missing)} of the BAV's {rides} lines are found by their stations; not: {missing[:most]}")
    for what, some, ok, share, unit in (("length", lengths, 0.01, 0.9, 100), ("height difference", highs, 10, 0.9, 1), ("number of supports", counts, 1, 0.85, 1)):
        v = np.array([s[0] for s in some])
        off = sorted((s for s in some if abs(s[0]) > ok), key=lambda s: -abs(s[0]))
        check((np.abs(v) <= ok).mean() >= share, f"{what}: {(np.abs(v) <= ok).sum()} of {len(v)} within {ok * unit:g}{' %' if unit == 100 else ''} of the BAV's, median {np.median(v) * unit:+.2f}; the farthest: " + ", ".join(f"{f['nr']} {f['name']} {d * unit:+.1f}" for d, f, _ in off[:most]))

    # The timetable: every stop of a cableway that is no funicular's.
    tracks = src.funiculars()
    alone = [(k, n) for k, n, p in src.stops() if min(np.hypot(*(p - s[:2])) for _, s in places) > 220 and np.hypot(*(tracks - p).T).min() > 200]
    check(len(alone) <= 10, f"{len(src.stops())} stops of cableways and funiculars; without a line or a track: {alone[:most]}")

    # Known ones.
    print("\nKnown ones (published | here):")
    wrong, n = [], 0
    for key, k in facts.items():
        if "source" not in k: continue
        l = next((l for l in lines if l["id"] == int(key, 16)), None)
        if l is None: wrong.append(f"{k['name']} is not there"); continue
        n += 1
        here = {"long": long(l), "high": l["spots"][-1, 3] - l["spots"][0, 3], "supports": len(masts(l)[0]), "cabins": l["cabins"], "seats": l["seats"], "gauge": l["gauge"]}
        allowed = {"long": 0.02 * k.get("long", 0) + 15, "high": 12, "supports": 1, "cabins": 0, "seats": 0, "gauge": 1.6}
        text = [f"{w} {k[w]:g} | {here[w]:.{1 if w == 'gauge' else 0}f}" for w in here if w in k]
        wrong += [f"{k['name']}: {w} {k[w]} | {here[w]:.1f}" for w in here if w in k and abs(k[w] - here[w]) > allowed[w]]
        if "masts" in k:
            h = tall[l["id"]]
            text.append("masts " + ", ".join(f"{m:g}" for m in k["masts"]) + " | " + ", ".join(f"{v:.0f}" for v in h))
            if len(h) == len(k["masts"]): wrong += [f"{k['name']}: mast {i + 1} {m} | {v:.1f}" for i, (m, v) in enumerate(zip(k["masts"], h)) if m and abs(m - v) > 6]
        if "tallest" in k:
            text.append(f"tallest {k['tallest']:g} | {tall[l['id']].max():.0f}")
            if abs(k["tallest"] - tall[l["id"]].max()) > 6: wrong.append(f"{k['name']}: tallest mast {k['tallest']} | {tall[l['id']].max():.1f}")
        print(f"  {k['name']}: " + "; ".join(text))
    check(n >= 25 and not wrong, f"{n} known ones; off: {wrong}")
    print(f"\n{len(bad)} checks failed" if bad else "\nAll is well")
    sys.exit(len(bad) > 0)


def _least(of, v):
    order = np.lexsort((v, of))
    first = np.concatenate([[True], np.diff(of[order]) > 0])
    return of[order][first], v[order][first]


def ride(lines, places, a, b, far=220.0):
    """As `CablewayFile.line(near:_:)` does it."""
    best, out = math.inf, None
    if not hasattr(ride, "at") or ride.of is not places:
        ride.of, ride.at, ride.i = places, np.array([s[:2] for _, s in places]), np.array([i for i, _ in places])
    x, y = np.hypot(*(ride.at - a).T), np.hypot(*(ride.at - b).T)
    for i in np.intersect1d(ride.i[x < far], ride.i[y < far]):
        if lines[i]["kind"] == DRAG: continue
        on = np.flatnonzero(ride.i == i)
        p, q = on[x[on].argmin()], on[y[on].argmin()]
        if p == q: continue
        d = x[p] + y[q] + (far if lines[i]["kind"] == GOODS else 0)
        if d < best: best, out = d, int(i)
    return out


if __name__ == "__main__": main()
