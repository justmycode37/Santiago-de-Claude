#!/usr/bin/env python3
"""Makes `walls.bin`: retaining walls beside railways, in the form of `shores.bin` (`shore_file.py`), for the 3D map's land.

The land's mesh knows a wall only as a row of teeth, up to a metre or two before or behind it: it hung over the outer track in shreds. swisstopo's land of half a metre (swissALTI3D) has it as a step of a cell or two (`rail_steps.py`); which of
those are walls for certain, and how far the app's land has to be put right: `rail_walls.py`.

Usage: python make-walls.py --cache folder --out walls.bin --box e0 n0 e1 n1 [--box …]       (numpy, scipy, shapely, imagecodecs; kilometres of LV95)
"""
import argparse, collections, importlib.util, pathlib, pickle, struct, sys, time, zlib
import numpy as np
HERE = pathlib.Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE / "world-stations")]
import shapely
from scipy.spatial import cKDTree
import rail_steps, rail_walls, rasters, shore_file, shore_lines, shore_walls, swiss_mesh
from swiss_land import degrees, metres
spec = importlib.util.spec_from_file_location("make_shores", HERE / "make-shores.py")
shores = importlib.util.module_from_spec(spec)
spec.loader.exec_module(shores)
RAILS = shores.OUT.with_name("rails.bin")
BRIDGE, UNDER, INSIDE, TRAM = 1, 2, 4, 8
# Metres from a track a wall is looked for; nearer than the first on its low side, and lower than the second, an edge is a platform's; so near to a tunnel's front or wing the land is that one's; so near to a track on top of it there is no edge.
NEAR, PLATFORM, TUNNEL, EDGE = 30, (2.15, 1.4), 4.0, 1.4


def rails():
    """The tracks of the app: kind and places (LV95, height)."""
    d = zlib.decompress(RAILS.read_bytes()[12:], -15)
    n, m = struct.unpack("<II", d[:8])
    at, col = 8, []
    for k in range(5):
        size, = struct.unpack("<I", d[at:at + 4])
        b = np.frombuffer(d, np.uint8, size, at + 4)
        at += 4 + size
        if k == 1: col.append(b); continue
        ends = np.flatnonzero(b < 128)
        starts, v = np.concatenate([[0], ends[:-1] + 1]), np.zeros(len(ends), np.int64)
        for i in range(int((ends - starts).max()) + 1):
            on = starts + i <= ends
            v[on] |= (b[starts[on] + i] & 127).astype(np.int64) << 7 * i
        col.append(v >> 1 ^ -(v & 1))
    e, h = metres(np.cumsum(col[2]) / 1e6, np.cumsum(col[3]) / 1e6), np.cumsum(col[4]) / 20
    return list(zip(col[1].tolist(), np.split(np.column_stack([*e, h]), np.cumsum(col[0])[:-1])))


def houses(store, e0, n0, e1, n1):
    lon, lat = degrees(np.array([e0, e1, e0, e1]), np.array([n0, n0, n1, n1]))
    (x0, y1), (x1, y0) = shore_lines.tile(14, lon.min(), lat.min()), shore_lines.tile(14, lon.max(), lat.max())
    out = []
    for x in range(x0, x1 + 1):
        for y in range(y0, y1 + 1):
            fs, extent = shore_lines.layer(store.vector(14, x, y), "building", lambda t: t)
            for kind, rings, t in fs:
                for r in rings:
                    if kind == 3 and len(r) > 2: out.append((shapely.Polygon(np.column_stack(metres(*shore_lines.lonlat(14, x, y, extent, r)))).buffer(0), t.get("render_height", 5)))
    return out


def main():
    a = argparse.ArgumentParser()
    a.add_argument("--cache", required=True); a.add_argument("--out", required=True); a.add_argument("--box", type=float, nargs=4, action="append"); a.add_argument("--list"); a.add_argument("--each", help="the walls with what they are like, for whoever sets the limits")
    o, began = a.parse_args(), time.time()
    say = lambda *t: print(f"{time.time() - began:6.0f} s ", *t, flush=True)
    store = shore_lines.Store(o.cache)
    swiss_mesh.fetch = store.land
    tracks, (ends, endtree), (mouths, mouthtree) = rails(), shores.bridges(), shores.tunnels()
    all_, rows, count = [], [], collections.Counter()
    for box in o.box:
        e0, n0, e1, n1 = (v * 1000 for v in box)
        here = shapely.box(e0, n0, e1, n1)
        some = [(k, shapely.LineString(p[:, :2]), p) for k, p in tracks if not k & (UNDER | TRAM) and ((p[:, 0] > e0) & (p[:, 0] < e1) & (p[:, 1] > n0) & (p[:, 1] < n1)).any()]
        long = sum(shapely.length(shapely.intersection(l, here)) for _, l, _ in some)
        area = shapely.union_all([l.buffer(NEAR + 12) for _, l, _ in some]).intersection(here)
        file = store.folder / f"alti-{'-'.join(f'{v:.0f}' for v in (e0, n0, e1, n1))}.npy"
        if not file.exists(): np.save(file, rasters.window("ground", e0, n0, e1, n1, area))
        h = np.load(file)
        say(box, f"{long / 1000:.1f} km of track, {area.area / 1e6:.2f} km² near it, land {h.shape}, known {np.isfinite(h).mean():.2f}")
        near = shapely.union_all([l.buffer(NEAR) for _, l, _ in some])
        shapely.prepare(near)
        built = shapely.union_all([g.buffer(-0.7) for g, _ in houses(store, e0, n0, e1, n1)])
        shapely.prepare(built)
        dots = np.concatenate([shore_walls.stations(p[:, :2], 1.0)[0] for _, _, p in some])
        # (and those of them no bridge carries, with their height)
        firm = np.concatenate([np.column_stack([(q := shore_walls.stations(p[:, :2], 1.0))[0], np.interp(q[2], np.concatenate([[0], np.cumsum(np.hypot(*np.diff(p[:, :2], axis=0).T))]), p[:, 2])]) for k, _, p in some if not k & BRIDGE] or [np.zeros((1, 3))])
        ground = cKDTree(firm[:, :2])
        rail = cKDTree(dots)
        # (cells without land beside those with some are no step)
        lines = [rail_walls.turned(rail_steps.fitted(p * 0.5) + 0.25 + [e0, n0], h, e0, n0) for p, _ in rail_steps.chains(h)]
        lines = [l for l in lines if len(l) > 1 and np.hypot(*np.diff(l, axis=0).T).sum() >= rail_walls.LONG and shapely.intersects_xy(near, *l.T).any()]
        if not lines: continue
        q = [shore_walls.stations(l, 0.5) for l in lines]
        say(len(lines), "steps,", round(sum(s[2][-1] for s in q) / 1000, 1), "km")
        # (the app's land is asked for once for all of them)
        places = np.concatenate([(p[:, None] + go[:, None] * rail_walls.AWAY[None, :, None]).reshape(-1, 2) for p, go, _, _ in q])
        mesh = swiss_mesh.heights(places, 17, 4)
        at = 0
        for line, (p, go, s, _) in zip(lines, q):
            m = mesh[at:at + len(p) * len(rail_walls.AWAY)]
            at += len(m)

            def without(p, go, level, high):
                why = np.zeros((7, len(p)), bool)
                why[0] = ~shapely.intersects_xy(near, *p.T)
                why[1] = shapely.contains_xy(built, *(p + go * 0.6).T) & shapely.contains_xy(built, *(p - go * 0.6).T)
                # (the low side's track: from the line's foot on)
                d, i = rail.query(p, distance_upper_bound=PLATFORM[0])
                e = np.where(np.isfinite(d)[:, None], dots[np.minimum(i, len(dots) - 1)] - p, 0)
                why[2] = np.isfinite(d) & (high < PLATFORM[1]) & ((e * go).sum(1) < 0)
                why[3] = mouthtree.query(p, distance_upper_bound=TUNNEL)[0] < TUNNEL
                for x, y, z, half in ends[sorted({j for k in endtree.query_ball_point(p[::4], 14) for j in k})]:
                    v = np.array([x, y]) - p
                    away, aside = (v * go).sum(1), np.abs(v[:, 0] * go[:, 1] - v[:, 1] * go[:, 0])
                    on = (aside < half + 1) & (np.abs(away) < 5)
                    why[4] |= on & (z < level + high - shore_walls.PASS)
                    why[5] |= on & (z > level + high + shore_walls.PASS)
                # (a track that lies on the edge itself would hang in the air: it, or the land, is not quite where it says)
                d, i = ground.query(p, distance_upper_bound=EDGE)
                why[6] = np.isfinite(d) & (firm[np.minimum(i, len(firm) - 1), 2] > level + high - 1)
                told_.append(why)
                # (a bridge that ends above the wall's head hides nothing of it, and the land behind it is not brought down)
                return why[[0, 1, 2, 3, 4, 6]].any(0)
            told_ = []
            out, told = rail_walls.along(line, lambda x: rail_walls.grid(h, e0, n0, x), lambda x: m, without)
            why = told_[0]
            good = told["ok"] & (told["high"] >= rail_walls.LOWEST) & ~why[0]
            count["stations"] += good.sum(); count["wide"] += (good & (told["wide"] > rail_walls.WIDE[0] + rail_walls.WIDE[1] * told["high"])).sum(); count["other land"] += (good & ~told["alike"]).sum()
            for k, n in enumerate(("far", "in a house", "platform", "tunnel", "bridge lower", "bridge higher", "track on it")): count[n] += (good & why[k]).sum()
            for w in out:
                i = np.arange(*w["stations"])
                w["near"], w["tall"] = float(np.median(rail.query(p[i])[0])), float(np.median(told["high"][i]))
                w["wide"] = float(np.median(told["wide"][i]))
            all_ += out
            lon, lat = degrees(*p[len(p) // 2])
            rows.append((lat, lon, s[-1], np.nanmedian(told["high"]), np.median(told["wide"]), good.mean(), told["alike"].mean(), *why.mean(1), sum(w["long"] for w in out)))
        say(f"{len(all_)} walls so far")
    if o.list: pathlib.Path(o.list).write_text("lat lon long high wide ok alike far house platform tunnel lower higher track walls\n" + "\n".join(" ".join(f"{v:.5f}" if i < 2 else f"{v:.2f}" for i, v in enumerate(r)) for r in rows) + "\n")
    if o.each: pickle.dump(all_, open(o.each, "wb"))
    whole, left, data = shores.packed(all_)
    pathlib.Path(o.out).write_bytes(data)
    high = np.concatenate([w[1][:, 3] for w in whole]) / shore_file.UP
    say({k: f"{v / 2:.0f} m" for k, v in count.items()})
    say(f"{len(whole)} walls, {sum(w['long'] for w in all_) / 1000:.1f} km, {sum(len(w[1]) for w in whole)} points, {len(data)} bytes; height p10/50/90/max {np.percentile(high, [10, 50, 90, 100]).round(1)}; left out {dict(left)}")


if __name__ == "__main__": main()
