#!/usr/bin/env python3
"""Makes `Resources/Data/Map/shores.bin`: the quays of Switzerland for the 3D map, where water that is painted on the land meets a wall.

The picture on the land is swisstopo's vector map, whose water ends at a line to some decimetres; the land's mesh knows a quay only as a row of teeth, up to some metres before or behind that line. So water is painted up the walls,
and dry crumbs lie before them. The file says where along the painted line a wall stands, how high the water and the land behind it are; the app cuts it into its land (`LandCut`).
Where nothing says for certain that it is a wall (banks, steps, landing places, ramps) there is nothing in the file, and the land stays.

Only shores near houses are looked at. The lines: `shore_lines.py`; what is a wall: `shore_walls.py`; the file: `shore_file.py`.

Usage: python apps/ios/scripts/make-shores.py --cache folder [--out file] [--some 0.1]       (numpy, scipy, shapely; the folder gets some 500 MB, each file asked for once, no more than eight a second)
"""

import argparse, collections, json, math, pathlib, sys, time
from concurrent.futures import ThreadPoolExecutor
from multiprocessing import get_context
import numpy as np
from scipy.spatial import cKDTree
from shapely import contains_xy, prepare
from shapely.geometry import LineString, Polygon, box
from shapely.ops import unary_union
import bridge_file, shore_file, shore_lines, shore_walls, swiss_mesh, tunnel_file
from swiss_land import degrees, metres

ROOT = pathlib.Path(__file__).resolve().parents[3]
OUT = ROOT / "apps/ios/Santiago/Resources/Data/Map/shores.bin"
BRIDGES, TUNNELS = OUT.with_name("bridges.bin"), OUT.with_name("tunnels.bin")
COUNTRY = (5.94, 45.81, 10.50, 47.82)
# The level of the overview, and of the land that is measured: a finer one has the same quays.
ROUGH, FINE = 11, 17
# Metres: a shore this near to a house is looked at, and so much of it to both sides.
HOUSE, MORE = 60, 60
# The part of a wall's land that may be wood; metres its face may be wide, also where it is lower than that; metres it is long at least, or where it goes on after a gap.
WOODED, STEEP, LONG, SHORT, BESIDE = 0.5, 1, 15, 6, 8
# Metres of water before it, from which on a wall may stand in the green; otherwise at least that part of it has something built that near behind its edge, metres.
BROOK, PART, BUILT = 12, 0.3, 8
store = None


def rough(k):
    """The vector tiles of an overview tile that have a shore near a place people live in."""
    d, some = store.vector(ROUGH, *k), []
    homes, waters = [], []
    for name, wants, to in (
        ("landuse", {"residential"}, homes),
        ("water", {"lake", "river"}, waters),
        ("waterway", {"river"}, waters),
    ):
        fs, extent = shore_lines.layer(d, name)
        for kind, rings, c in fs:
            if c not in wants:
                continue
            for r in rings:
                p = np.column_stack(metres(*shore_lines.lonlat(ROUGH, *k, extent, r)))
                if kind == 3 and len(p) > 2:
                    to.append(Polygon(p).buffer(0) if name == "landuse" else LineString(np.concatenate([p, p[:1]])))
                elif kind == 2 and len(p) > 1:
                    to.append(LineString(p))
    if not homes or not waters:
        return []
    near = unary_union(homes).buffer(100)
    prepare(near)
    step = 1 << shore_lines.LEVEL - ROUGH
    met = unary_union([w for w in waters if near.intersects(w)]).intersection(near)
    if met.is_empty:
        return []
    prepare(met)
    for x in range(k[0] * step, (k[0] + 1) * step):
        for y in range(k[1] * step, (k[1] + 1) * step):
            if met.intersects(Polygon(shore_lines.corners(x, y))):
                some.append((x, y))
    return some


def shore(k):
    """What a tile paints as water, its shores, where houses stand, what is wood, and what is built near the water."""
    d = store.vector(shore_lines.LEVEL, *k)
    water = shore_lines.painted(d, *k)
    if water is None:
        return k, None, [], np.zeros((0, 2)), None, np.zeros((0, 2))
    fs, extent = shore_lines.layer(d, "building")
    p = [q for kind, rings, _ in fs if kind == 3 for r in rings for q in r]
    houses = np.column_stack(metres(*shore_lines.lonlat(shore_lines.LEVEL, *k, extent, p))) if p else np.zeros((0, 2))
    b, by = shore_lines.built(d, *k), water.buffer(BUILT + 2)
    prepare(by)
    return (
        k,
        water,
        shore_lines.shores(water, *k),
        houses,
        shore_lines.woods(d, *k),
        b[contains_xy(by, b[:, 0], b[:, 1])],
    )


def near_houses(line, tree):
    """The parts of a line near houses."""
    p, _, s, isRing = shore_walls.stations(line, 5.0)
    on = tree.query(p, distance_upper_bound=HOUSE)[0] < HOUSE
    if not on.any():
        return []
    many = int(math.ceil(MORE / (s[1] - s[0])))
    on = np.convolve(on, np.ones(2 * many + 1))[many:-many] > 0
    if on.all():
        return [line]
    if isRing:
        # (from a place that is left out, so that none is cut in two)
        k = int(np.flatnonzero(~on)[0])
        at = np.concatenate([[0], np.cumsum(np.hypot(*np.diff(line, axis=0).T))])
        j = int(np.searchsorted(at, s[k], "right"))
        line = np.concatenate([p[k : k + 1], line[j:], line[1:j], p[k : k + 1]])
        line = line[np.concatenate([[True], np.hypot(*np.diff(line, axis=0).T) > 1e-6])]
        on = np.concatenate([np.roll(on[:-1], -k), on[k : k + 1]])
    at = np.concatenate([[0], np.cumsum(np.hypot(*np.diff(line, axis=0).T))])
    s, out = np.linspace(0, at[-1], len(on)), []
    for a, b in shore_walls.groups(on):
        if b - a < 2:
            continue
        inner = np.flatnonzero((at > s[a]) & (at < s[b - 1]))
        ends = [np.array([np.interp(v, at, line[:, 0]), np.interp(v, at, line[:, 1])]) for v in (s[a], s[b - 1])]
        out.append(np.concatenate([ends[:1], line[inner], ends[1:]]))
    return out


waters, woods = {}, {}


def begin(folder, water, wood):
    """In every process of its own: where the files are, what is painted as water, and what is wood."""
    global store
    store = shore_lines.Store(folder)
    swiss_mesh.fetch = store.land
    waters.update(water)
    woods.update(wood)


def inside(areas, q):
    """Which places lie in a tile's area."""
    lon, lat = degrees(q[:, 0], q[:, 1])
    n = 2**shore_lines.LEVEL
    x = np.floor((lon + 180) / 360 * n).astype(int)
    y = np.floor((1 - np.arcsinh(np.tan(np.radians(lat))) / np.pi) / 2 * n).astype(int)
    out = np.zeros(len(q), bool)
    for k in set(zip(x.tolist(), y.tolist())):
        if areas.get(k) is not None:
            i = (x == k[0]) & (y == k[1])
            out[i] = contains_xy(areas[k], q[i, 0], q[i, 1])
    return out


def wet(q):
    return inside(waters, q)


ends, mouths = [], []


def bridges():
    """Where the bridges of the app end: LV95, how high, half their width; and a tree to find them."""
    b = bridge_file.read(BRIDGES.read_bytes())
    at = np.concatenate([b["line"][b["first"][:-1].astype(int)], b["line"][b["first"][1:].astype(int) - 1]])
    e, n = metres(at[:, 0], at[:, 1])
    out = np.column_stack([e, n, at[:, 2], np.tile(b["width"] / 2, 2)])
    return out, cKDTree(out[:, :2])


def tunnels():
    """Where the walls of the app's tunnels and the edges of its galleries stand: places in LV95, half a metre from each other; and a tree to find them."""
    c, _ = tunnel_file.read(TUNNELS.read_bytes())
    turn, many, wings = np.radians(c["turn"] / 100), c["roofMany"] >> 3, c["parts"] & 3
    right, front, of = (
        np.column_stack([np.cos(turn), np.sin(turn)]),
        np.arange(len(turn)),
        np.repeat(np.arange(len(many)), many),
    )
    w, q = c["wingAt"].reshape(-1, 4) / 100, tunnel_file.summed(c["cornerAt"].reshape(-1, 4) / 100, many)
    on = np.flatnonzero(of[1:] == of[:-1])
    sides = [
        (front, -right * c["left"][:, None] / 100, right * c["right"][:, None] / 100),
        (np.repeat(front, wings), w[:, :2], w[:, 2:]),
    ]
    roofs = [(of[on], q[on, k : k + 2], q[on + 1, k : k + 2]) for k in (0, 2)]
    out = []
    for lon, lat, some in (("lon", "lat", sides), ("rooflon", "rooflat", roofs)):
        at = np.column_stack(metres(c[lon] / 4e6, c[lat] / 4e6))
        for i, a, b in some:
            n = np.maximum(1, np.ceil(np.hypot(*(b - a).T) * 2)).astype(int)
            k = np.repeat(np.arange(len(i)), n + 1)
            t = (np.arange(len(k)) - np.repeat(np.cumsum(n + 1) - n - 1, n + 1)) / n[k]
            out.append(at[i[k]] + a[k] + (b - a)[k] * t[:, None])
    out = np.concatenate(out)
    return out, cKDTree(out)


def walls(line):
    if not ends:
        ends.append(bridges())
        mouths.append(tunnels())
    places = shore_walls.stations(line, 5.0)[0]
    near, by = (
        all_[sorted({i for k in tree.query_ball_point(places, 12) for i in k})] for all_, tree in (ends[0], mouths[0])
    )
    found, told = shore_walls.along(line, lambda q: swiss_mesh.heights(q, FINE, 1), wet, near, by)
    for w in found:
        w["wood"] = float(inside(woods, w.pop("behind")).mean())
    # For the count: how high the water is painted up the land today, and how wide a dry strip lies before it.
    up, z = told["up"], shore_walls.ZERO
    ok = np.isfinite(told["level"]) & (np.abs(up[:, z : z + 12]).max(1) > 0)
    on = np.zeros(len(up), bool)
    first = np.where((up[:, z:] > 0.3).any(1), (up[:, z:] > 0.3).argmax(1) * shore_walls.STEP, 9)
    long = sum(w["long"] for w in found)
    return found, np.array(
        [
            len(up),
            ok.sum(),
            (ok & (up[:, z] > 0.3)).sum(),
            (ok & (up[:, z] > 0.8)).sum(),
            (ok & (first > 0.5)).sum(),
            long,
        ]
    )


def certain(found):
    """The ones that are quays for certain, which was looked up on aerial pictures: banks of gravel and blocks are flatter, those of brooks are in a wood or have no road, railway, house or car park beside them, and a short one is
    mostly something else, unless it goes on where one of the others ends (steps, a ladder, a landing stage)."""
    sound = [
        w
        for w in found
        if w["wood"] < WOODED
        and w["steep"] <= max(STEEP, np.median(w["value"][:, 1]))
        and (w["over"] >= BROOK or w["built"] >= PART)
    ]
    isLong = [w["isClosed"] or w["long"] >= max(LONG, 5 * np.median(w["value"][:, 1])) for w in sound]
    tree = cKDTree(np.array([w["at"][i] for w, ok in zip(sound, isLong) if ok for i in (0, -1)]).reshape(-1, 2))
    beside = lambda w: w["long"] >= SHORT and tree.query(w["at"][[0, -1]])[0].min() < BESIDE
    return [w for w, ok in zip(sound, isLong) if ok or beside(w)]


def packed(out):
    """The walls as the file has them, how many it cannot have, and the file."""
    whole, left = [], collections.Counter()
    for w in out:
        lon, lat = degrees(*w["at"].T)
        v = w["value"]
        p = np.column_stack(
            [
                np.rint(lon * shore_file.UNIT),
                np.rint(lat * shore_file.UNIT),
                np.rint(v[:, 0] * shore_file.UP),
                np.rint(v[:, 1] * shore_file.UP),
                np.ceil(v[:, 2] * shore_file.LAND - 0.2),
                np.floor(v[:, 3] * shore_file.WATER + 0.2),
            ]
        ).astype(np.int64)
        p = p[np.concatenate([[True], np.abs(np.diff(p[:, :2], axis=0)).sum(1) > 0])]
        bad = shore_file.refused([(w["isClosed"], p)])
        if bad:
            left[bad[0][0]] += 1
            continue
        whole.append((w["isClosed"], p))
    data = shore_file.pack(whole)
    back = shore_file.read(data)
    if len(back) != len(whole) or any(a[0] != b[0] or not np.array_equal(a[1], b[1]) for a, b in zip(back, whole)):
        raise SystemExit("reads otherwise than written")
    return whole, left, data


def land_tiles(line):
    p, go, s, _ = shore_walls.stations(line, 5.0)
    q = (p[:, None] + go[:, None] * np.array([-6, 0, 8.0])[None, :, None]).reshape(-1, 2)
    lon, lat = degrees(q[:, 0], q[:, 1])
    side = 180 / 2**FINE
    return set(zip(np.floor((lon + 180) / side).astype(int).tolist(), np.floor((lat + 90) / side).astype(int).tolist()))


def main():
    global store
    a = argparse.ArgumentParser()
    a.add_argument("--cache", required=True)
    a.add_argument("--out", default=OUT)
    a.add_argument("--some", type=float, default=1.0)
    a.add_argument("--workers", type=int, default=4)
    a.add_argument("--box", type=float, nargs=4, default=COUNTRY)
    a.add_argument("--list", help="what each wall found is like, for whoever sets the limits")
    o, began = a.parse_args(), time.time()
    say = lambda *t: print(f"{time.time() - began:6.0f} s ", *t, flush=True)
    store = shore_lines.Store(o.cache)
    swiss_mesh.fetch = store.land
    # (a process that is begun as a copy of this one, after its threads, stands still on a Mac)
    pool_of = lambda water={}, wood={}: get_context("spawn").Pool(o.workers, begin, (o.cache, water, wood))

    def load(what, keys):
        with ThreadPoolExecutor(8) as pool:
            list(pool.map(lambda k: what(*k), keys))

    (x0, y1), (x1, y0) = shore_lines.tile(ROUGH, o.box[0], o.box[1]), shore_lines.tile(ROUGH, o.box[2], o.box[3])
    keys = [(x, y) for x in range(x0, x1 + 1) for y in range(y0, y1 + 1)]
    load(store.vector, [(ROUGH, *k) for k in keys])
    with pool_of() as pool:
        some = sorted({k for r in pool.imap_unordered(rough, keys) for k in r})
    if tuple(o.box) != COUNTRY:
        (x0, y1), (x1, y0) = (
            shore_lines.tile(shore_lines.LEVEL, o.box[0], o.box[1]),
            shore_lines.tile(shore_lines.LEVEL, o.box[2], o.box[3]),
        )
        some = [k for k in some if x0 <= k[0] <= x1 and y0 <= k[1] <= y1]
    # (a part of them for a first count: whole squares of eight, so that shores stay in one piece)
    if o.some < 1:
        some = [k for k in some if hash((k[0] // 8 * 7919 + k[1] // 8 * 104729) % 1000) < o.some * 1000]
    say(len(keys), "overview tiles,", len(some), "tiles with a shore near homes")
    load(store.vector, [(shore_lines.LEVEL, *k) for k in some])
    lines, houses, builds = [], [], []
    with pool_of() as pool:
        for k, water, ls, h, wood, b in pool.imap(shore, some, chunksize=4):
            waters[k], woods[k] = water, wood
            lines += ls
            if len(h):
                houses.append(h)
            builds.append(b)
    say(len(lines), "lines,", round(sum(np.hypot(*np.diff(l, axis=0).T).sum() for l in lines) / 1000), "km of shore")
    lines, tree = shore_lines.joined(lines), cKDTree(np.concatenate(houses))
    parts = [q for l in lines if len(l) > 1 for q in near_houses(l, tree) if np.hypot(*np.diff(q, axis=0).T).sum() > 8]
    # (the same order each time. The file is not always quite the same: on other machines two runs differed in some 300 of 7,190 walls, by a little or by being there at all)
    parts.sort(key=lambda l: (round(l[0][1] / 5000), l[0][0], l[0][1]))
    say(
        len(lines),
        "shores,",
        len(parts),
        "parts near houses,",
        round(sum(np.hypot(*np.diff(l, axis=0).T).sum() for l in parts) / 1000),
        "km",
    )
    tiles = sorted(set().union(*map(land_tiles, parts)))
    say(len(tiles), "tiles of land")
    if len(tiles) > 40_000:
        raise SystemExit("more than is polite to ask for")
    load(store.land, [(FINE, *k) for k in tiles])
    say("all there,", store.asked, "asked for")
    out, count, by = [], np.zeros(6), cKDTree(np.concatenate(builds))
    with pool_of(waters, woods) as pool:
        for found, n in pool.imap(walls, parts, chunksize=8):
            out += found
            count += n
    say(
        f"{count[0] / 1000:.0f} km near houses, {count[1] / 1000:.0f} known; water painted more than 0.3 m up {count[2] / 1000:.0f} km, more than 0.8 m {count[3] / 1000:.0f}; a dry strip over 0.5 m {count[4] / 1000:.0f}"
    )
    for w in out:
        w["built"] = float((by.query(w.pop("edge"), distance_upper_bound=BUILT)[0] < BUILT).mean())
    if o.list:
        near = lambda w: float(np.median(tree.query(w["at"])[0]))
        rows = [
            (
                *np.ravel(degrees(*w["at"][len(w["at"]) // 2])),
                w["long"],
                np.median(w["value"][:, 1]),
                w["steep"],
                w["wood"],
                near(w),
                len(w["at"]),
                w["over"],
                w["built"],
            )
            for w in out
        ]
        pathlib.Path(o.list).write_text(
            "lon lat long high steep wood house points over built\n"
            + "".join(" ".join(f"{v:.5f}" for v in r) + "\n" for r in rows)
        )
    every, out = len(out), certain(out)
    say(f"{every} walls, {len(out)} of them certain")
    whole, left, data = packed(out)
    pathlib.Path(o.out).write_bytes(data)
    high = np.concatenate([w[1][:, 3] for w in whole]) / shore_file.UP
    say(
        f"{len(whole)} walls, {sum(w['long'] for w in out) / 1000:.0f} km, {sum(len(w[1]) for w in whole)} points, {len(data) / 1000:.0f} KB; height p10/50/90/max {np.percentile(high, [10, 50, 90, 100]).round(1)}; left out {dict(left)}"
    )


if __name__ == "__main__":
    main()
