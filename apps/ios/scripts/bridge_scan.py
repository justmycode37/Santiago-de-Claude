#!/usr/bin/env python3
"""How high the bridges are by swisstopo's laser scan, for `make-bridges.py` and `prove-bridges.py`: `bridge-heights.json`, what is added to the survey's heights (`bridge_gaps.survey` does it).

The survey's lines (swissTLM3D) are measured to some decimetres; a few of its bridges lie half a metre to two metres off, or have a height at their two ends only and run straight below a road that rises between them.
swissSURFACE3D Raster has the top of everything every half metre, from the laser scan. A bridge is compared with it every two metres, at three places across. It is moved where the two differ by more than `MOVES` along 8 m or more
and the difference is calm: not a car, a tree, a railing or a roof over it, no other bridge above, and the scan has the bridge at all (it may be newer than the scan). What joins it, stairs and ramps included, is led there (`led`); an end that lies on the land stays there.
Where another deck above hides a way from the raster the heights are read from the scan's points, by hand (`BY_HAND`).

Usage: bridge_scan.py --cache folder        (numpy, scipy, imagecodecs; some 20 GB pass through, of which 10 MB stay)"""

import argparse, collections, json, pathlib, re, struct, sys, time, urllib.request, zlib
from concurrent.futures import ThreadPoolExecutor
import numpy as np

HERE = pathlib.Path(__file__).resolve().parent
TABLE = HERE / "bridge-heights.json"
AGENT = {"User-Agent": "MapClient/1.0"}
ITEMS = "https://data.geo.admin.ch/api/stac/v0.9/collections/ch.swisstopo.swisssurface3d-raster/items?bbox={},{},{},{}&limit=100"
TILE = "https://data.geo.admin.ch/ch.swisstopo.swisssurface3d-raster/{0}/{0}_0.5_2056_5728.tif"
# Metres: between two places along a bridge, how much it has to be off for how long, and at most (more is a roof or another bridge); and so far along what joins it is led to it.
STEP, MOVES, LONG, FARTHEST, TAPER = 2.0, 0.5, 8.0, 2.1, 30.0
# A lane of a wide bridge may be off by more, up to so much: where another line of that bridge, so near beside it, is as high as the scan says, and the lane's own ends are nearly right.
ON_ONE_DECK, BESIDE = 4.5, 12.0
# Metres an end may be from the land to lie on it, and how steep a stair is, which takes all of it: its foot stays.
ON_LAND, STEEP = 0.3, 0.3
# A walk's railing, and how much the difference may change with each metre along a rail, a motorway, a road, a lane, a path, stairs (`bridge_gaps`: its kinds): the old stone bridges of paths are bent, the survey has two points of them.
RAILING, SLOPES = 1.1, collections.defaultdict(lambda: 0.05, {2: 0.08, 3: 0.08, 4: 0.12, 5: 0.35, 6: 0.5})
# Metres the places across may differ, and what is left when the difference is smoothed: half of it, and four fifths.
ACROSS, CALM, ROUGH = 0.45, 0.12, 0.3
# A footbridge that hangs from ropes, of so many metres and more: how much of it the scan has to have, and how deep it hangs at the most, as a part of its length.
HANGS, SEEN, DEEP = 60.0, 0.5, 0.08
# The scan's points under another deck, where the raster has that one: the way's height there, or its heights at these places from west to east.
# (The Dreirosenbrücke's motorway in Basel: the survey has its two ends only. The points are on the lower deck's rim, left and right within 0.2 m of each other, 6.4 m below the street; the two decks were designed 6.5 m apart.)
LOWER = [
    (2610000 + e, z)
    for e, z in (
        (885, 254.05),
        (905, 254.57),
        (925, 255.0),
        (945, 255.34),
        (965, 255.64),
        (985, 255.83),
        (1005, 255.94),
        (1025, 255.94),
        (1045, 255.9),
        (1065, 255.75),
        (1085, 255.56),
        (1105, 255.27),
        (1125, 254.93),
        (1145, 254.48),
        (1155, 254.24),
    )
]
BY_HAND = {0x9FC3B7C5: 592.9, 0x1C110C85: 649.4, 0xE15CB8E7: LOWER, 0x53444D98: LOWER}


def get(url, first=None, last=None):
    for again in (8, 4, 2, 1, 0):
        try:
            with urllib.request.urlopen(
                urllib.request.Request(url, headers=AGENT | ({"Range": f"bytes={first}-{last}"} if last else {})),
                timeout=60,
            ) as r:
                data = r.read()
                # (a server that sends the whole file, or not all of the part, would give heights of another place; a file may end before the part does)
                if last and (
                    r.status != 206 or len(data) != min(last + 1, int(r.headers["Content-Range"].split("/")[1])) - first
                ):
                    raise OSError(f"{url}: not the part asked for")
                return data
        except OSError:
            if not again:
                raise
            time.sleep(10 / again)


def index(cache):
    """The newest scan of each square kilometre: {(east, north): its name}."""
    kept = pathlib.Path(cache) / "scan-index.json"
    if not kept.exists():

        def strip(lat):
            url, out = ITEMS.format(5.9, round(lat, 3), 10.6, round(lat + 0.05, 3)), []
            while url:
                d = json.loads(get(url))
                out += [f["id"] for f in d["features"]]
                url = next((l["href"] for l in d.get("links", []) if l["rel"] == "next"), None)
            return out

        with ThreadPoolExecutor(8) as p:
            names = {n for some in p.map(strip, np.arange(45.8, 47.9, 0.05)) for n in some}
        kept.write_text(json.dumps(sorted(names)))
    out = {}
    for n in sorted(json.loads(kept.read_text())):
        if m := re.search(r"_(\d{4})_(\d{4})-(\d{4})$", n):
            out[int(m[2]), int(m[3])] = n
    return out


def raster(name, places):
    """The scan's heights at places (east, north) of one square: only the parts of the picture they are in are read. Not a number: it has none there."""
    import imagecodecs

    url = TILE.format(name)
    head = get(url, 0, 4095)
    order = {b"II": "<", b"MM": ">"}[head[:2]]
    (at,) = struct.unpack(order + "I", head[4:8])
    tags = {}
    for i in range(struct.unpack(order + "H", head[at : at + 2])[0]):
        tag, kind, count, _ = struct.unpack(order + "HHII", head[at + 2 + 12 * i : at + 14 + 12 * i])
        code = {3: "H", 4: "I", 12: "d", 2: "s"}.get(kind)
        if not code:
            continue
        size = struct.calcsize(code) * count
        v = at + 10 + 12 * i if size <= 4 else struct.unpack(order + "I", head[at + 10 + 12 * i : at + 14 + 12 * i])[0]
        if v + size > len(head):
            raise ValueError(f"{name}: a long head")
        tags[tag] = head[v : v + size] if code == "s" else struct.unpack(order + code * count, head[v : v + size])
    wide, side, starts, sizes, pixel, (_, _, _, west, north, _) = (
        tags[256][0],
        tags[322][0],
        tags[324],
        tags[325],
        tags[33550][0],
        tags[33922],
    )
    if tags[258][0] != 32 or tags[339][0] != 3 or tags[259][0] != 5 or tags.get(317, (1,))[0] != 1:
        raise ValueError(f"{name}: another kind of picture")
    # (down, not towards nought: a place just beside the picture is none of its first ones)
    x, y = np.floor((places[:, 0] - west) / pixel).astype(int), np.floor((north - places[:, 1]) / pixel).astype(int)
    out, across = np.full(len(places), np.nan, np.float32), -(-wide // side)
    ok = (x >= 0) & (y >= 0) & (x < wide) & (y < tags[257][0])
    part = np.where(ok, y // side * across + x // side, -1)
    for k in np.unique(part[ok]):
        if not sizes[k]:
            continue
        d = np.frombuffer(imagecodecs.lzw_decode(get(url, starts[k], starts[k] + sizes[k] - 1)), order + "f4").reshape(
            side, side
        )
        i = part == k
        out[i] = d[y[i] % side, x[i] % side]
    return np.where(np.abs(out) < 6000, out, np.nan)


def heights(cache, places, name):
    """The scan's at all these places; asked for once."""
    kept, of = pathlib.Path(cache) / f"scan-{name}.npz", zlib.crc32(np.round(places, 1).tobytes())
    if kept.exists():
        with np.load(kept) as f:
            if int(f["of"]) == of:
                return f["high"]
    names, km, out, t = (
        index(cache),
        np.floor(places / 1000).astype(int),
        np.full(len(places), np.nan, np.float32),
        time.time(),
    )
    order = np.lexsort((km[:, 1], km[:, 0]))
    first = np.flatnonzero(np.any(np.diff(km[order], axis=0, prepend=-1), axis=1))
    groups = [g for g in np.split(order, first[1:]) if tuple(km[g[0]].tolist()) in names]

    def one(g):
        out[g] = raster(names[tuple(km[g[0]].tolist())], places[g])

    with ThreadPoolExecutor(32) as p:
        for n, _ in enumerate(p.map(one, groups)):
            if n % 2000 == 1999:
                print(f"  {n + 1} of {len(groups)} squares, {time.time() - t:.0f} s", flush=True)
    np.savez_compressed(kept, high=out, of=of)
    return out


def smooth(d, within=3):
    """What most of the places round each one say, a little on the low side: a car stands on a bridge, nothing hangs under it."""
    pad = np.full(within, np.nan)
    w = np.lib.stride_tricks.sliding_window_view(np.concatenate([pad, d, pad]), 2 * within + 1)
    n = np.isfinite(w).sum(1)
    out = np.full(len(d), np.nan)
    if (n > 1).any():
        out[n > 1] = np.nanpercentile(w[n > 1], 45, axis=1)
    k = np.flatnonzero(np.isfinite(out))
    return np.interp(np.arange(len(d)), k, out[k]) if len(k) else out


def one_line(s, c, slope, loose=0.15):
    """The most of these places that one deck can have, of which the difference changes by `slope` a metre at most: a tree over an end or a parapet at one place is left out, and what is between is as those beside it.
    - Returns: the difference everywhere, and the share of the places it is from"""
    k = np.flatnonzero(np.isfinite(c))
    best, before = np.ones(len(k), int), np.full(len(k), -1)
    for j in range(1, len(k)):
        i = np.arange(max(0, j - 40), j)
        fits = np.abs(c[k[i]] - c[k[j]]) <= slope * (s[k[j]] - s[k[i]]) + loose
        if fits.any():
            m = i[fits][np.argmax(best[i[fits]])]
            best[j], before[j] = best[m] + 1, m
    if not len(k):
        return c, 0.0
    j, keep = int(best.argmax()), []
    while j >= 0:
        keep.append(k[j])
        j = before[j]
    keep = np.array(keep[::-1])
    return np.interp(s, s[keep], c[keep]), len(keep) / len(c)


def hangs(s, z, v, low):
    """A walk that hangs from ropes and that the survey draws straight from bank to bank: the scan's own heights of its deck, the land below and trees over it left out.
    - Parameters: s: metres along it; z: its heights in the survey; v: the scan's in its middle; low: the land's
    - Returns: what is to be added to the survey's heights, or nothing if the scan has too little of it, or it does not hang"""
    long, over = s[-1], low < z - 3
    if long < HANGS or np.abs(z - (z[0] + (z[-1] - z[0]) * s / long)).max() > 0.5 or over.sum() < 8:
        return None
    d = v - z
    # (what is the land's says nothing about a bridge)
    c, _ = one_line(s, np.where((v - low > 1.5) & (d < 1.5) & (d > -DEEP * long), d, np.nan), SLOPES[5])
    seen = over & (np.abs(d - c) < 0.3)
    if seen.sum() < SEEN * over.sum() or np.ptp(s[seen]) < 0.8 * np.ptp(s[over]):
        return None
    ends, middle = np.median([c[:4], c[-4:]], axis=1), float(np.median(c[len(c) // 2 - 2 : len(c) // 2 + 3]))
    return c if ends.min() - middle > MOVES and np.abs(ends).max() < 1.7 else None


def compared(lines, some, kinds, cache, name):
    """Each of these lines beside the scan. - Returns: {line: (metres along it, what is to be added there)} for those that are measured, and {word: number} of the others"""
    from scipy.spatial import cKDTree
    from bridge_gaps import at, run
    from swiss_land import land

    S, P, Q, of = [], [], [], []
    for i, (_, wide) in zip(some, kinds):
        l = lines(i)
        r = run(l)[-1]
        s = np.linspace(0, r, max(2, int(r / STEP) + 1))
        p, d = at(l, s), at(l, np.minimum(s + 0.5, r))[:, :2] - at(l, np.maximum(s - 0.5, 0))[:, :2]
        side = (
            np.column_stack([d[:, 1], -d[:, 0]])
            / np.maximum(np.hypot(*d.T), 1e-9)[:, None]
            * min(1.6, max(0.5, wide / 4))
        )
        S.append(s)
        P.append(p)
        Q.append(np.stack([p[:, :2] - side, p[:, :2], p[:, :2] + side], 1))
        of.append(np.full(len(s), len(of)))
    n = np.array([len(s) for s in S])
    first = np.concatenate([[0], np.cumsum(n)])
    P, Q, of = np.concatenate(P), np.concatenate(Q), np.concatenate(of)
    v = heights(cache, Q.reshape(-1, 2), name).reshape(-1, 3).astype(float)
    wide = np.array([w for _, w in kinds])[of]
    # (across a narrow one the places at its sides may lie beside it)
    top = np.where(wide < 2, v[:, 1], np.where(np.ptp(v, axis=1) < ACROSS, np.median(v, axis=1), np.nan))
    d = top - P[:, 2]
    # What a kind of way is off all over the country is how it is measured (a rail's head and its sleepers): that stays.
    kind = np.array([k for k, _ in kinds])[of]
    for k in np.unique(kind):
        m = (kind == k) & (np.abs(d) < 1)
        if m.sum() > 200:
            print(
                f"  kind {k}: {m.sum()} places, the scan is {np.median(d[m]):+.2f} m off, half of them within {np.median(np.abs(d[m] - np.median(d[m]))):.2f} m of that"
            )
            d[kind == k] -= np.median(d[m])
    # Another deck above, which the scan has instead.
    tree = cKDTree(P[:, :2])
    off = np.flatnonzero(np.abs(d) > MOVES)
    near = tree.query_ball_point(P[off, :2], 5.0)
    for k, some_ in zip(off, near):
        o = np.array(some_)
        o = o[of[o] != of[k]]
        if len(o) and (np.abs(P[o, 2] - P[k, 2] - d[k]) < 0.4).any() and (np.abs(P[o, 2] - P[k, 2]) > 0.7).any():
            d[k] = np.nan
    d[np.abs(d) > 6] = np.nan
    out, words, ask = {}, collections.Counter(), []
    for j in range(len(S)):
        e = d[first[j] : first[j + 1]]
        if S[j][-1] < LONG:
            words["short"] += 1
            continue
        if np.isfinite(e).mean() < 0.6:
            words["hidden, or the scan is not even"] += 1
            continue
        c = smooth(e)
        rest = np.abs(e - c)[np.isfinite(e)]
        if np.median(rest) > CALM or np.percentile(rest, 80) > ROUGH:
            words["not calm"] += 1
            continue
        if np.abs(c).max() > MOVES:
            c, share = one_line(S[j], np.where(np.isfinite(e), c, np.nan), SLOPES[kinds[j][0]])
            if share < 0.6:
                words["not one line"] += 1
                continue
            # (a narrow walk's railing is all the raster has of it: one that is as high at both ends, where the walk is on the land)
            if kinds[j][1] < 2 and min(np.median(c[:4]), np.median(c[-4:])) > RAILING - 0.4:
                c = np.maximum(0, c - RAILING)
                words["with a railing"] += 1
        out[j] = c
        far = np.abs(c) > MOVES
        need = min(len(c), int(LONG / STEP))
        if far.sum() >= need and np.convolve(far, np.ones(need), "valid").max() >= need - 0.5:
            ask.append(j)
    # The bridge may be newer than the scan, which then has the land.
    if ask:
        places = np.concatenate([np.arange(first[j], first[j + 1]) for j in ask])
        low = dict(zip(places.tolist(), land(P[places, :2])))
    moved = set()
    for j in ask:
        k = np.arange(first[j], first[j + 1])
        g = np.array([low[i] for i in k.tolist()])
        if ((P[k, 2] + d[k] - g < 0.4) & (d[k] < 0)).mean() > 0.3:
            words["not in the scan"] += 1
            del out[j]
            continue
        if np.abs(out[j]).max() > FARTHEST:
            if not of_one_deck(P, of, j, k, out[j], tree):
                words["too far off"] += 1
                del out[j]
                continue
            words["far off, but on one deck with the line beside it"] += 1
        moved.add(j)
    # (what is left of the paths: one that hangs is nowhere near its straight line)
    ask = [j for j in range(len(S)) if j not in out and kinds[j][0] == 5 and S[j][-1] >= HANGS]
    for j in ask:
        k = np.arange(first[j], first[j + 1])
        c = hangs(S[j], P[k, 2], v[k, 1], land(P[k, :2]))
        if c is not None:
            out[j] = c
            moved.add(j)
            words["hang from their ropes"] += 1
    return {some[j]: (S[j], c) for j, c in out.items()}, {some[j] for j in moved}, words


def of_one_deck(P, of, j, k, c, tree):
    """Whether a line that is far off lies on the deck of the one beside it: that one is as high as the scan has this one, nearly everywhere where it is off, and its two ends are nearly right. (A lane that runs below the rim of another bridge is not at that one's height at its ends.)
    - Parameters: P: all the places; of: whose they are; j, k: this line and its places; c: what the scan says is to be added there; tree: of the places"""
    if np.abs(c).max() > ON_ONE_DECK or max(np.abs(np.median(c[:4])), np.abs(np.median(c[-4:]))) > 2 * MOVES:
        return False
    far = np.flatnonzero(np.abs(c) > MOVES)
    near = tree.query_ball_point(P[k[far], :2], BESIDE)
    return (
        np.mean(
            [
                (np.abs(P[(o := np.array(n))[of[o] != j], 2] - P[k[i], 2] - c[i]) < MOVES).any()
                for i, n in zip(far, near)
            ]
        )
        > 0.8
    )


def reach(by):
    """How far along what joins it a line that is moved by so much leads it there: 30 m, and where it is moved by more than most, so far that it is one in twenty."""
    return TAPER if abs(by) <= FARTHEST else abs(by) * 20


def led(raw, moved, some, still={}):
    """What is added to each line so that those that meet still do: the moved ones by their own, what joins them (at an end or on the way: a stair, a ramp, the next bridge) as much as they are there, and ever less over `TAPER` metres. An end that lies on the land stays there.
    - Parameters:
        - raw: the lines as the survey has them; those that meet have the same point there
        - moved: {line: (metres along it, what is added)}
        - some: the lines there are
        - still: {line: the same} of those that are measured, too, and stay: what they say where they meet a moved one counts as much
    - Returns: {line: (metres along it, what is added)}"""
    from bridge_gaps import run
    from swiss_land import land

    key = lambda p: (round(p[0] * 20), round(p[1] * 20), round(p[2] * 10))
    ends = collections.defaultdict(list)
    for i in some:
        l = raw(i)
        for e in (0, -1):
            ends[key(l[e])].append(i)

    # The points where lines meet: an end of one of them, at any point of the other.
    def meets(i):
        l, r = raw(i), run(raw(i)).tolist()
        k = [key(p) for p in l]
        return dict([(s, q) for s, q in zip(r, k) if q in ends][::-1]) | {r[0]: k[0], r[-1]: k[-1]}

    on, through = {}, collections.defaultdict(set)

    def lies(keys):
        """Whether the land is at these points as the survey has them."""
        new = [k for k in keys if k not in on]
        if new:
            on.update(
                zip(
                    new,
                    (
                        np.abs(land(np.array([k[:2] for k in new]) / 20.0) - np.array([k[2] for k in new]) / 10.0)
                        < ON_LAND
                    ).tolist(),
                )
            )
        return [on[k] for k in keys]

    for i in some:
        for p in raw(i)[1:-1]:
            if key(p) in ends:
                through[key(p)].add(i)
    says, tips = collections.defaultdict(list), {key(raw(i)[e]) for i in moved for e in (0, -1)}
    for i, (s, c) in moved.items():
        for r, k in meets(i).items():
            says[k].append(float(np.interp(r, s, c)))
    for k in says:
        for i in {*ends.get(k, ()), *through.get(k, ())}:
            if i in still and i not in moved:
                says[k].append(float(np.interp(next(r for r, q in meets(i).items() if q == k), *still[i])))
    at = {k: 0.0 if o and k in tips else float(np.median(says[k])) for k, o in zip(says, lies(list(says)))}
    # From there on along what joins them.
    out, queue, done = {}, collections.deque(k for k in at if at[k]), set(moved)
    while queue:
        for i in sorted({*ends.get(queue[0], ()), *through.get(queue[0], ())} - done):
            done.add(i)
            m, l = meets(i), raw(i)
            r = max(m)
            known = {s: at[k] for s, k in m.items() if k in at}
            said = dict(known)
            nearest = lambda x: min(said, key=lambda q: abs(x - q))
            less = lambda x: said[nearest(x)] * max(0.0, 1 - abs(x - nearest(x)) / reach(said[nearest(x)]))
            steep = abs(l[-1][2] - l[0][2]) > STEEP * r
            for (s, k), o in zip(m.items(), lies(list(m.values()))):
                if s in known:
                    continue
                known[s] = at[k] = 0.0 if o or steep and s in (0, r) else less(s)
                if abs(at[k]) > 0.03:
                    queue.append(k)
            s = np.unique(
                np.concatenate(
                    [list(known), [x for q in said for x in (q - reach(said[q]), q + reach(said[q])) if 0 < x < r]]
                )
            )
            out[i] = s, np.array([known[x] if x in known else less(x) for x in s.tolist()])
        queue.popleft()
    for i, (s, c) in moved.items():
        m, own = meets(i), c
        # (from each place where it meets another to the next one: straight, or down to nothing in between where they are far enough apart)
        there = sorted(m)
        less, bend = [at[m[r]] - float(np.interp(r, s, own)) for r in there], []
        for (r, a), (q, b) in zip(zip(there, less), zip(there[1:], less[1:])):
            t = min(TAPER, (q - r) / 2)
            bend += [(r, a)] + ([(r + t, 0.0), (q - t, 0.0)] if q - r > TAPER else [])
        bend = np.array(bend + [(there[-1], less[-1])])
        s = np.unique(np.concatenate([s, bend[:, 0]]))
        out[i] = s, np.interp(s, moved[i][0], own) + np.interp(s, *bend.T)
    return {i: few(s, c) for i, (s, c) in out.items() if np.abs(c).max() > 0.03}


def few(s, c, off=0.04):
    """As few of the places as say the same."""
    keep = [0, len(s) - 1]
    while True:
        rest = np.abs(np.interp(s, s[keep], c[keep]) - c)
        if rest.max() <= off:
            return s[keep], c[keep]
        keep = sorted([*keep, int(rest.argmax())])


def apply(lines, names=("rail", "road")):
    """Adds what the table has to the survey's lines (`Lines`; those of rails and roads), with the points that takes. The first and the last point stay where they are."""
    from bridge_gaps import at, run

    if not TABLE.exists():
        return
    rows = json.loads(TABLE.read_text())
    for l, name in zip(lines, names):
        there = collections.defaultdict(list)
        ids, new = l.t["id"].astype(int), {}
        want = {int(r[1], 16) for r in rows if r[0] == name}
        for i in np.flatnonzero(np.isin(ids, list(want))):
            there[int(ids[i])].append(int(i))
        for _, i, x, y, *c in (r for r in rows if r[0] == name):
            for k in there[int(i, 16)]:
                # (each road's line may have been moved to its side of the survey's: 10 m is near enough to tell two of one number apart)
                if len(l[k]) < 2 or np.hypot(l[k][0, 0] - x, l[k][0, 1] - y) > 10:
                    continue
                s, z = np.array(c[::2], float), np.array(c[1::2], float)
                r = run(l[k])
                s = s * r[-1] / max(s[-1], 1e-9)
                p = at(l[k], np.unique(np.concatenate([r, s[(s > 0.5) & (s < r[-1] - 0.5)]])))
                p[:, 2] += np.interp(run(p), s, z)
                new[k] = p
        l.change(new)


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--cache", required=True)
    cache = p.parse_args().cache
    import bridge_gaps, swiss_lines

    swiss_lines.fetch(cache)
    raw, (rail, road, _), rows = (
        [swiss_lines.Lines(cache, n) for n in ("rail", "road")],
        bridge_gaps.survey(cache, by_scan=False),
        [],
    )
    for name, r, l, kind in (
        ("rail", raw[0], rail, bridge_gaps.rail_kind),
        ("road", raw[1], road, bridge_gaps.road_kind),
    ):
        some = [
            int(i)
            for i in np.flatnonzero(np.isin(l.kinds["KUNSTBAUTE"], ["Bruecke", "Bruecke mit Galerie"]))
            if len(l[i]) > 1 and kind(l, i)
        ]
        found, off, words = compared(lambda i: l[i], some, [kind(l, i) for i in some], cache, name)
        moved = {i: found[i] for i in off}
        for i in np.flatnonzero(np.isin(l.t["id"], list(BY_HAND))):
            z = BY_HAND[int(l.t["id"][i])]
            s = bridge_gaps.run(l[i]) if isinstance(z, float) else np.linspace(0, bridge_gaps.run(l[i])[-1], len(z))
            q = bridge_gaps.at(l[i], s)
            moved[int(i)] = s, (z if isinstance(z, float) else np.interp(q[:, 0], *np.array(z).T)) - q[:, 2]
        # What lies beside a moved one at its height moves with it, if the scan says so too: two tracks, or a road and its pavement, are one bridge.
        ends = [e for e in (0, -1)]
        near = {
            (round(l[i][e, 0] / 25) + a, round(l[i][e, 1] / 25) + b)
            for i in moved
            for e in ends
            for a in (-1, 0, 1)
            for b in (-1, 0, 1)
        }
        more = [
            i
            for i in found
            if i not in moved
            and np.abs(found[i][1]).max() > MOVES / 2
            and np.abs(found[i][1]).max() < FARTHEST
            and any((round(l[i][e, 0] / 25), round(l[i][e, 1] / 25)) in near for e in ends)
        ]
        moved |= {i: found[i] for i in more}
        # (only what is near them can join them)
        cell = lambda p: np.floor(p[:, 0] / 40).astype(int) * 100000 + np.floor(p[:, 1] / 40).astype(int)
        round_ = np.unique(
            np.concatenate(
                [cell(bridge_gaps.at(r[i], np.arange(0, bridge_gaps.run(r[i])[-1] + 10, 10.0))) for i in moved]
                or [np.zeros(0, int)]
            )
        )
        close = np.unique(
            np.repeat(np.arange(len(r)), r.t["counts"])[
                np.isin(
                    cell(r.points), (round_[:, None] + [a * 100000 + b for a in (-1, 0, 1) for b in (-1, 0, 1)]).ravel()
                )
            ]
        )
        own = led(lambda i: r[i], moved, [i for i in close.tolist() if len(r[i]) > 1], found)
        worst = sorted(moved, key=lambda i: -np.abs(moved[i][1]).max())
        print(
            f"{name}: {len(some)} bridges, {len(found)} measured by the scan, half of them within {np.median([np.median(np.abs(c)) for _, c in found.values()]):.2f} m, nine tenths within {np.quantile([np.median(np.abs(c)) for _, c in found.values()], 0.9):.2f} m; "
            f"{len(off)} more than {MOVES} m off and {len(more)} beside them are moved, {len(own) - len(moved)} lines that join them are led there; not measured: "
            + ", ".join(f"{n} {w}" for w, n in words.most_common())
        )
        for i in worst[:12]:
            print(
                f"   {int(l.t['id'][i]):08X} {l.kinds['OBJEKTART'][i]} at {l[i][0, 0]:.0f}, {l[i][0, 1]:.0f}, {bridge_gaps.run(l[i])[-1]:.0f} m: {moved[i][1].min():+.1f} to {moved[i][1].max():+.1f} m"
            )
        rows += [
            [
                name,
                f"{int(l.t['id'][i]):08X}",
                round(float(l[i][0, 0]), 1),
                round(float(l[i][0, 1]), 1),
                *(round(float(v), 2) for sc in zip(s, c) for v in sc),
            ]
            for i, (s, c) in sorted(own.items())
        ]
    TABLE.write_text("[\n" + ",\n".join(json.dumps(r) for r in rows) + "\n]\n")
    print(f"{len(rows)} lines in {TABLE.name}, {TABLE.stat().st_size / 1e3:.0f} kB")
