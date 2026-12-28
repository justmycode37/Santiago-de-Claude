"""How far the ropes really hang, how far apart they are and how high they lie on the supports, from the points `cableway_scan.py` kept of the laser scan. For `make-cableways.py`."""

import functools, math, os, pathlib
from concurrent.futures import ProcessPoolExecutor
import numpy as np

BIN, THIN = (
    4.0,
    0.3,
)  # metres along a rope that count once, however many points it has there; and how far a point may be from it


@functools.lru_cache(maxsize=24)
def _tile(folder, e, n):
    f = pathlib.Path(folder) / f"{e}-{n}.npz"
    if not f.exists():
        return None
    with np.load(f) as d:
        return d["p"].astype(np.float64) / 100, d["cls"], int(d["year"])


def around(folder, p, wide):
    """The scan's points within so many metres of a line, as metres along it, across it (to the left +), height, class and year."""
    s = np.concatenate([[0], np.cumsum(np.hypot(*np.diff(p[:, :2], axis=0).T))])
    out, d = [], np.diff(p[:, :2], axis=0) / np.maximum(1e-9, np.diff(s))[:, None]
    for i in range(len(d)):
        a, b = p[i, :2], p[i + 1, :2]
        lo, hi = np.minimum(a, b) - wide, np.maximum(a, b) + wide
        for e in range(int(lo[0] // 1000), int(hi[0] // 1000) + 1):
            for n in range(int(lo[1] // 1000), int(hi[1] // 1000) + 1):
                if (t := _tile(folder, e, n)) is None:
                    continue
                q, cls, year = t
                k = np.flatnonzero((q[:, 0] > lo[0]) & (q[:, 0] < hi[0]) & (q[:, 1] > lo[1]) & (q[:, 1] < hi[1]))
                v = q[k, :2] - a
                t_, u = v @ d[i], v[:, 1] * d[i, 0] - v[:, 0] * d[i, 1]
                on = (t_ >= 0) & (t_ < s[i + 1] - s[i]) & (np.abs(u) < wide)
                if on.any():
                    out.append(
                        np.column_stack([s[i] + t_[on], u[on], q[k[on], 2], cls[k[on]], np.full(on.sum(), year)])
                    )
    return s, np.concatenate(out) if out else np.zeros((0, 5))


def _filled(rows, bins, size):
    """How many bins along the rope have a point, for each row."""
    pairs = np.unique(rows.astype(np.int64) * size + bins)
    return np.bincount(pairs // size)


def _one(t, long, y, most, free, two):
    """The parabola through the points of one rope: (sag, how much higher than surveyed at both ends, share of the way that has points on it), or None. y: height over the straight line between the surveyed ends."""
    w, bins = 4 * t * (1 - t), (t * long / BIN).astype(np.int64)
    size, step = int(long / BIN) + 2, 0.25
    best = []
    for f in np.arange(0, most + step, max(step, most / 60)):
        r = np.floor((y + f * w + free) / step).astype(np.int64)
        # (beside a support every rope is near every other)
        ok = (r >= 0) & (r < 2 * free / step) & (w > 0.15)
        if ok.sum() < 6:
            continue
        n = np.append(_filled(r[ok], bins[ok], size), 0)
        lo, hi = np.ones(len(n)), np.zeros(len(n))
        np.minimum.at(lo, r[ok], t[ok])
        np.maximum.at(hi, r[ok], t[ok])
        # (two rows together; points at one end only say nothing about the sag)
        n = (n[:-1] + n[1:]) * (np.maximum(hi[:-1], hi[1:]) - np.minimum(lo[:-1], lo[1:]) > 0.45)
        k = int(n.argmax())
        if n[k]:
            best.append((int(n[k]), f, (k + 1) * step - free))
    if not best:
        return None
    top = max(b[0] for b in best)
    # (a tram has a second rope that pulls, below the one that carries and often better seen: the highest of the good ones)
    n, f, e = min((b for b in best if b[0] > (0.4 if two else 0.72) * top), key=lambda b: b[1] - b[2])
    a = b = e
    for far in (1.2, 0.6, THIN, THIN):
        on = np.abs(y - (a * (1 - t) + b * t - f * w)) < far
        if on.sum() < 6 or np.ptp(t[on]) < 0.45:
            return None
        # (each part of the way counts the same)
        weight = 1 / np.sqrt(np.bincount(bins[on])[bins[on]])
        m = np.column_stack([1 - t[on], t[on], -w[on]])
        pull = np.eye(3) * [0.4, 0.4, 0.0]
        (a, b, f), *_ = np.linalg.lstsq(
            np.concatenate([m * weight[:, None], pull]), np.concatenate([y[on] * weight, pull @ [e, e, 0]]), rcond=None
        )
    there = len(np.unique(bins[on]))
    return (f, a, b, there * BIN / long, there, on) if f > -0.3 and there >= 6 else None


def span(s0, s1, z0, z1, pts, most, free, two):
    """Both ropes between two supports: [(across in the middle, sag, higher at the first, at the second, share, places, across at the first, at the second)], from the left to the right."""
    long = s1 - s0
    t = (pts[:, 0] - s0) / long
    k = (t > min(0.2, 5 / long)) & (t < 1 - min(0.2, 5 / long))
    t, u, y = t[k], pts[k, 1], pts[k, 2] - (z0 + (z1 - z0) * t[k])
    k = (y < free) & (y > -most * 4 * t * (1 - t) - free)
    t, u, y = t[k], u[k], y[k]
    if len(t) < 12:
        return []
    out, bins, size = [], (t * long / BIN).astype(np.int64), int(long / BIN) + 2
    n = np.convolve(np.append(_filled(np.floor((u + 14) / 0.25), bins, size), [0] * 4), [1, 1, 1], "same")
    for _ in range(4):
        c = int(n.argmax())
        if n[c] < 6:
            break
        at = (c + 0.5) * 0.25 - 14
        n[max(0, c - 4) : c + 5] = 0
        on = np.abs(u - at) < 0.7
        got = _one(t[on], long, y[on], most, free, two) if on.sum() > 5 else None
        if got:
            t_, u_ = t[on][got[-1]], u[on][got[-1]]
            (c, m), *_ = np.linalg.lstsq(np.column_stack([1 - t_, t_]), u_, rcond=None)
            out.append(((c + m) / 2, *got[:-1], c, m))
    # the one that has the most of the way, and the one that lies as far on the other side of the survey's line
    out.sort(key=lambda o: -o[4])
    if not out:
        return []
    first = out[0]
    other = min(
        (
            o
            for o in out[1:]
            if 1.6 < abs(o[0] - first[0]) < 18
            and abs(o[1] - first[1]) < 1.5 + 0.3 * first[1]
            and o[4] > 0.25 * first[4]
        ),
        key=lambda o: abs(o[0] + first[0]),
        default=None,
    )
    return sorted([first] + ([other] if other else []))


def lean(q, rope, slopes, land):
    """How far the foot of a mast is from its head along the line, for each metre of height, None: not to be seen. (They stand square to the rope and not upright, or the rope would push them over.)
    q: along, across, height, class of the points round it."""
    high = rope - land
    if high < 8:
        return None
    k = (q[:, 2] > land + 0.35 * high) & (q[:, 2] < rope - 2) & (q[:, 3] != 6) & (np.abs(q[:, 1]) < 6)
    # (without the ropes, which come down to both sides, and the one that pulls below them)
    for m in slopes:
        k &= np.abs(q[:, 2] - rope + 1 - m * q[:, 0]) > 2.5
    q = q[k]
    if (q[:, 3] == 15).sum() > 20:
        q = q[q[:, 3] == 15]
    if len(q) < 15:
        return None
    down, middles = rope - q[:, 2], []
    for l in np.unique(np.floor(down / 2)):
        x = q[np.floor(down / 2) == l, 0]
        if len(x) > 2:
            middles.append((l * 2 + 1, (np.percentile(x, 10) + np.percentile(x, 90)) / 2))
    if len(middles) < 4:
        return None
    h, x = np.array(middles).T
    i, j = np.triu_indices(len(h), 1)
    m = np.median((x[j] - x[i]) / (h[j] - h[i]))
    rest = x - m * h
    return (
        float(m)
        if abs(np.median(rest)) < 2.5 and np.median(np.abs(rest - np.median(rest))) < 0.7 and abs(m) < 0.7
        else None
    )


def mast(p, d, land, rope, pts):
    """What stands at a support: "tube", "lattice" or "portal", None: too few points. pts: x, y, z round it; d: which way the rope goes."""
    v = pts[:, :2] - p
    h = pts[:, 2] - land
    k = (h > 2.5) & (h < (rope - land) - 2.5) & (np.hypot(*v.T) < 8)
    if k.sum() < 25:
        return None
    u, h = v[k] @ [-d[1], d[0]], h[k]
    x = v[k] @ d
    level = np.floor(h / 2).astype(int)
    wide, gap, n = [], [], 0
    for l in np.unique(level):
        on = level == l
        if on.sum() < 4:
            continue
        a, b = np.percentile(u[on], [10, 90])
        c, e = np.percentile(x[on], [10, 90])
        wide.append(max(b - a, e - c))
        q = np.sort(u[on])
        gap.append(np.diff(q).max() if len(q) > 1 else 0)
    if len(wide) < 3:
        return None
    w, g = np.median(wide), np.median(gap)
    if w < 1.7:
        return "tube"
    return "portal" if g > 0.65 * w and w > 3 else "lattice"


def line(job):
    """All spans of a rope: (key, spans, higher at each spot, gauge, kinds of masts, years, how far the middle of both ropes is beside each spot, how much each mast leans)."""
    folder, key, spots, most, free, two = job
    p = np.array([s[:2] for s in spots], float)
    # (the rope goes from support to support: a bend in a station is none)
    s, pts = around(folder, p, 13.0)
    n = len(spots)
    found, high, gauges, masts, across, feet = (
        [None] * n,
        [[] for _ in spots],
        [],
        [None] * n,
        [[] for _ in spots],
        [None] * n,
    )
    if len(pts) == 0:
        return key, found, [None] * n, None, masts, [], across, feet
    order = np.argsort(pts[:, 0])
    pts = pts[order]
    # (sag for each part of weight over pull)
    long = np.diff(s)
    lever = long**2 * (1 + (np.diff([z[3] for z in spots]) / np.maximum(1, long)) ** 2) / 8

    def look(i, most):
        a, b = np.searchsorted(pts[:, 0], (s[i], s[i + 1]))
        return (
            a,
            b,
            span(s[i], s[i + 1], spots[i][3], spots[i + 1][3], pts[a:b], 1.0 + 1.6 * most * lever[i], free, two)
            if long[i] > 25
            else [],
        )

    got = [look(i, most) for i in range(n - 1)]
    # One rope is pulled alike on its whole way: where a span says something else, it was another rope, a branch or a cabin.
    sure = [
        (np.mean([r[1] for r in ropes]) / lever[i], max(r[4] for r in ropes) * long[i] ** 2)
        for i, (_, _, ropes) in enumerate(got)
        if ropes and long[i] > 60 and max(r[4] for r in ropes) > 0.2
    ]
    if sure:
        c, w = np.array(sorted(sure)).T
        c = c[np.searchsorted(np.cumsum(w), w.sum() / 2)]
        for i, (_, _, ropes) in enumerate(got):
            if ropes and abs(np.mean([r[1] for r in ropes]) - c * lever[i]) > 0.5 + 0.35 * c * lever[i]:
                got[i] = look(i, 1.25 * c / 1.6)
                if got[i][2] and abs(np.mean([r[1] for r in got[i][2]]) - c * lever[i]) > 0.5 + 0.35 * c * lever[i]:
                    got[i] = (*got[i][:2], [])
    for i, (a, b, ropes) in enumerate(got):
        if not ropes:
            continue
        year = int(np.median(pts[a:b, 4]))
        w = np.array([r[4] for r in ropes])
        found[i] = (
            float(np.average([r[1] for r in ropes], weights=w)),
            float(w.max()),
            len(ropes),
            year,
            float(np.mean([r[0] for r in ropes])) if len(ropes) == 2 else None,
        )
        for r in ropes:
            high[i].append((r[2], min(1, r[4]) * min(1, 60 / long[i])))
            high[i + 1].append((r[3], min(1, r[4]) * min(1, 60 / long[i])))
        if len(ropes) == 2:
            gauges.append((ropes[1][0] - ropes[0][0], w.min()))
            across[i].append((ropes[0][6] + ropes[1][6]) / 2)
            across[i + 1].append((ropes[0][7] + ropes[1][7]) / 2)
    for i in range(1, n - 1):
        a, b = np.searchsorted(pts[:, 0], (s[i] - 9, s[i] + 9))
        d = (p[i + 1] - p[i - 1]) / max(1e-6, np.hypot(*(p[i + 1] - p[i - 1])))
        q = pts[a:b]
        # (along and across back to the plan; round a support the line is as good as straight)
        xy = p[i] + (q[:, :1] - s[i]) * d + q[:, 1:2] * np.array([-d[1], d[0]])
        slopes = [(spots[j][3] - spots[i][3]) / (s[j] - s[i]) for j in (i - 1, i + 1) if abs(s[j] - s[i]) > 1]
        feet[i] = lean(np.column_stack([q[:, 0] - s[i], q[:, 1:4]]), spots[i][3], slopes, spots[i][2])
        # (each point as if the mast stood upright)
        xy -= d * ((feet[i] or 0) * (spots[i][3] - q[:, 2:3]))
        masts[i] = mast(p[i], d, spots[i][2], spots[i][3], np.column_stack([xy, q[:, 2]]))
    gauge = None
    if gauges:
        g, w = np.array(gauges).T
        o = np.argsort(g)
        gauge = float(g[o][np.searchsorted(np.cumsum(w[o]), w.sum() / 2)])
        if len(g) > 3 and (np.abs(g - gauge) < 0.6).mean() < 0.4:
            gauge = None
    return (
        key,
        found,
        [(float(np.average([v for v, _ in h], weights=[w for _, w in h])), len(h)) if h else None for h in high],
        gauge,
        masts,
        sorted({int(y) for y in np.unique(pts[:, 4])}),
        across,
        feet,
    )


def lines(folder, jobs, workers=None):
    """Of each (key, spots, usual weight over pull, how far the heights may be off, whether a second rope pulls below the one that carries) what `line` finds."""
    with ProcessPoolExecutor(workers or min(4, os.cpu_count())) as pool:
        return {r[0]: r[1:] for r in pool.map(line, [(str(folder), *j) for j in jobs], chunksize=8)}
