#!/usr/bin/env python3
"""Makes `walls.bin`: retaining walls beside railways, in the form of `shores.bin` (`shore_file.py`), for the 3D map's land.

The land's mesh knows a wall only as a row of teeth, up to a metre or two before or behind it: it hung over the outer track in shreds. swisstopo's land of half a metre (swissALTI3D) has it as a step of a cell or two (`rail_steps.py`); which of
those are walls for certain, and how far the app's land has to be put right: `rail_walls.py`.

So far round the big stations, `STATIONS`, not in the whole country: that would be some megabytes. `--box` makes any other part of it.

Usage: python make-walls.py --cache folder [--out walls.bin] [--station name …] [--box e0 n0 e1 n1 …]       (numpy, scipy, shapely, imagecodecs; kilometres of LV95)
"""
import argparse, collections, importlib.util, json, math, pathlib, pickle, struct, sys, time, urllib.request, zlib
import numpy as np
HERE = pathlib.Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE / "world-stations")]
import imagecodecs, shapely
from scipy.spatial import cKDTree
import rail_steps, rail_walls, rasters, shore_file, shore_lines, shore_walls, swiss_mesh
from shore_walls import median
from swiss_land import degrees, metres
spec = importlib.util.spec_from_file_location("make_shores", HERE / "make-shores.py")
shores = importlib.util.module_from_spec(spec)
spec.loader.exec_module(shores)
RAILS, OUT = shores.OUT.with_name("rails.bin"), shores.OUT.with_name("walls.bin")
PLACES = shores.ROOT / "tools/station3d_data/stations.json"
STATIONS = ["Bern", "Bern Wankdorf", "Zürich HB", "Zürich Hardbrücke", "Zürich Oerlikon", "Zürich Wipkingen", "Zürich Altstetten", "Zürich Stadelhofen", "Zürich Wiedikon", "Zürich Enge", "Zürich Wollishofen", "Zürich Tiefenbrunnen", "Lausanne", "Luzern",
            "Basel SBB", "Basel Bad Bf", "Genève", "Winterthur", "St. Gallen", "Olten", "Biel/Bienne", "Thun", "Zug", "Aarau", "Baden", "Fribourg/Freiburg", "Neuchâtel", "Chur", "Lugano", "Bellinzona", "Brig", "Visp", "Sion", "Arth-Goldau", "Schaffhausen"]
# Metres round a station a wall has to come to, and how much more is looked at, for the whole of it.
ROUND, MARGIN = 1500, 400
BRIDGE, UNDER, INSIDE, TRAM = 1, 2, 4, 8
# Metres from a track a wall is looked for; nearer than the first on its low side, and lower than the second, an edge is a platform's; so near to a tunnel's front or wing the land is that one's; so near to a track on top of it there is no edge; so near to a quay it is that.
NEAR, PLATFORM, TUNNEL, EDGE, QUAY = 30, (2.15, 1.4), 4.0, 1.4, 4.0
# Metres a wall has to be high and long, and near to a track; one lower than that, but as high as the last, only where the picture from the air has it hard before and behind.
HIGH, LONG, CLOSE, LOW = 2.0, 25, 15, 1.2
# Metres a track needs beside a wall's foot, and how far the wall is moved for it at most.
BED, ASIDE = 2.0, 1.0
# The picture from the air (SWISSIMAGE): its level, and from how much on a colour is green. Metres from which on what stands on the land is a tree. How steep land is a bank. So much of what lies before a wall (metres), within so many metres along it, may be green; and beside a track so near it is not asked.
PICTURE = "https://wmts.geo.admin.ch/1.0.0/ch.swisstopo.swissimage/default/current/3857/{}/{}/{}.jpeg"
LEVEL, GREEN, TREE, BANK, FOOT, ALONG, MOST, TRACK = 18, 0.08, 1.5, 0.35, np.arange(0.75, 4.1, 0.5), 5, 0.4, 6.0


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


def picture(store, q):
    """How green the places are on the picture from the air: 0 is grey."""
    lon, lat = degrees(*q.T)
    x, y = (v * 256 * 2 ** LEVEL for v in ((lon + 180) / 360, (1 - np.arcsinh(np.tan(np.radians(lat))) / math.pi) / 2))
    x, y = np.floor(x).astype(int), np.floor(y).astype(int)
    out = np.zeros(len(q))
    keys = (x >> 8) * 2 ** LEVEL + (y >> 8)
    for k in np.unique(keys):
        on, a, b = keys == k, int(k) >> LEVEL, int(k) & 2 ** LEVEL - 1
        ask = urllib.request.Request(PICTURE.format(LEVEL, a, b), headers=shore_lines.AGENT)
        c = imagecodecs.jpeg_decode(store.get(f"air-{LEVEL}-{a}-{b}", lambda: urllib.request.urlopen(ask, timeout=60).read())).astype(float)[y[on] & 255, x[on] & 255]
        out[on] = (2 * c[:, 1] - c[:, 0] - c[:, 2]) / np.maximum(60, c.sum(1))
    return out


class Place:
    """A part of the country with what stands there."""

    def __init__(self, store, box, tracks, ends, mouths, quays):
        self.store, self.box, (self.ends, self.endtree), self.mouths, self.quays = store, box, ends, mouths, quays
        e0, n0, e1, n1 = box
        some = [(k, shapely.LineString(p[:, :2]), p) for k, p in tracks if not k & (UNDER | TRAM) and ((p[:, 0] > e0) & (p[:, 0] < e1) & (p[:, 1] > n0) & (p[:, 1] < n1)).any()]
        here = shapely.box(*box)
        self.long = sum(shapely.length(shapely.intersection(l, here)) for _, l, _ in some)
        if not some: return
        self.area = shapely.union_all([l.buffer(NEAR + 12) for _, l, _ in some]).intersection(here)
        self.land = self.raster("ground")
        self.near = shapely.union_all([l.buffer(NEAR) for _, l, _ in some])
        self.built = shapely.union_all([g.buffer(-0.7) for g, _ in houses(store, *box)])
        shapely.prepare(self.near); shapely.prepare(self.built)
        self.dots = np.concatenate([shore_walls.stations(p[:, :2], 1.0)[0] for _, _, p in some])
        # (and those of them no bridge carries, with their height)
        self.firm = np.concatenate([np.column_stack([(q := shore_walls.stations(p[:, :2], 1.0))[0], np.interp(q[2], np.concatenate([[0], np.cumsum(np.hypot(*np.diff(p[:, :2], axis=0).T))]), p[:, 2])]) for k, _, p in some if not k & BRIDGE] or [np.zeros((1, 3))])
        self.rail, self.bed = cKDTree(self.dots), cKDTree(self.firm[:, :2])

    def raster(self, kind):
        file = self.store.folder / f"{dict(ground='alti').get(kind, kind)}-{'-'.join(f'{v:.0f}' for v in self.box)}.npy"
        if not file.exists(): np.save(file, rasters.window(kind, *self.box, self.area))
        return np.load(file)

    def fine(self, q): return rail_walls.grid(self.land, *self.box[:2], q)

    def without(self, p, go, level, high):
        """Which places are no wall whatever the land says, for each reason (`WHY`)."""
        why = np.zeros((len(WHY), len(p)), bool)
        why[0] = ~shapely.intersects_xy(self.near, *p.T)
        why[1] = shapely.contains_xy(self.built, *(p + go * 0.6).T) & shapely.contains_xy(self.built, *(p - go * 0.6).T)
        # (the low side's track: from the line's foot on)
        d, i = self.rail.query(p, distance_upper_bound=PLATFORM[0])
        e = np.where(np.isfinite(d)[:, None], self.dots[np.minimum(i, len(self.dots) - 1)] - p, 0)
        why[2] = np.isfinite(d) & (high < PLATFORM[1]) & ((e * go).sum(1) < 0)
        why[3] = self.mouths.query(p, distance_upper_bound=TUNNEL)[0] < TUNNEL
        # (a bridge that ends above the wall's head hides nothing of it, and the land behind it is not brought down)
        for x, y, z, half in self.ends[sorted({j for k in self.endtree.query_ball_point(p[::4], 14) for j in k})]:
            v = np.array([x, y]) - p
            away, aside = (v * go).sum(1), np.abs(v[:, 0] * go[:, 1] - v[:, 1] * go[:, 0])
            why[4] |= (aside < half + 1) & (np.abs(away) < 5) & (z < level + high - shore_walls.PASS)
        # (a track that lies on the edge itself would hang in the air: it, or the land, is not quite where it says)
        d, i = self.bed.query(p, distance_upper_bound=EDGE)
        why[5] = np.isfinite(d) & (self.firm[np.minimum(i, len(self.firm) - 1), 2] > level + high - 1)
        why[6] = np.isfinite(self.quays.query(p, distance_upper_bound=QUAY)[0])
        return why

    def moved(self, r):
        """A piece so far from the track before it that its bed does not cut into it, and which of its places cannot be."""
        p, go = r["p"], rail_walls.ways(r["p"])
        need = np.zeros(len(p))
        for i, js in enumerate(self.bed.query_ball_point(p, BED + 1)):
            if not js: continue
            v = self.firm[js, :2] - p[i]
            away, aside = -(v @ go[i]) - shore_walls.RAMP / 2, np.abs(v @ [go[i, 1], -go[i, 0]])
            on = (aside < 0.8) & (away > -0.5) & (self.firm[js, 2] < r["level"][i] + max(1, r["high"][i] / 2))
            if on.any(): need[i] = max(0, BED - away[on].min())
        if not need.any(): return r, np.ones(len(p), bool)
        s = rail_walls.far(p)
        good = need <= ASIDE + 0.05
        most = np.array([np.where(good, need, 0)[np.abs(s - v) < 4].max() for v in s])
        by = np.minimum(ASIDE, np.array([most[np.abs(s - v) < 4].mean() for v in s]))
        return {**r, "p": p + go * by[:, None], "before": np.minimum(r["before"] + by, 6)}, good

    def sound(self, p, go, level, high):
        """Whether the land has that step at all but a few of the places."""
        if self.without(p, go, level, high).any(): return False
        at = lambda a: median(np.stack([self.fine(p + go * v) for v in a]), 0)
        step = at((2, 2.5, 3)) - at((-2, -2.5, -3))
        return (np.abs(step - high) < np.maximum(0.6, 0.3 * high)).mean() >= 0.7

    def soft(self, r):
        """How much of what lies before a piece, and right behind it, is green, wooded or a bank."""
        p, go = r["p"], rail_walls.ways(r["p"])
        if not hasattr(self, "top"): self.top = self.raster("surface")
        out = []
        for away in (-FOOT, np.arange(0.5, 1.6, 0.5)):
            q = (p[:, None] + go[:, None] * away[None, :, None]).reshape(-1, 2)
            tall = rail_walls.grid(self.top, *self.box[:2], q) - self.fine(q)
            wood = (tall > TREE) & ~shapely.intersects_xy(self.built, *q.T)
            out.append(((picture(self.store, q) > GREEN) | wood).reshape(len(p), -1).mean(1))
        f = np.stack([self.fine(p - go * v) for v in FOOT])
        bank = np.abs(np.nanmean(np.diff(f, axis=0), 0)) / (FOOT[1] - FOOT[0]) > BANK
        s, before = rail_walls.far(p), np.where(bank, 1, out[0])
        d, i = self.bed.query(p, distance_upper_bound=TRACK + 0.5)
        e = self.firm[np.minimum(i, len(self.firm) - 1)]
        before = np.where(np.isfinite(d) & (((e[:, :2] - p) * go).sum(1) < 0) & (np.abs(e[:, 2] - r["level"]) < 1.2), 0, before)
        return np.array([before[np.abs(s - v) <= ALONG].mean() for v in s]), out[1]

    def walls(self, say, count):
        """Its walls: the pieces the land has, without what is not certain, straight at their ends, moved off the tracks and put together."""
        e0, n0 = self.box[:2]
        lines = [rail_walls.turned(rail_steps.fitted(p * 0.5) + 0.25 + [e0, n0], self.land, e0, n0) for p, _ in rail_steps.chains(self.land)]
        lines = [l for l in lines if len(l) > 1 and rail_walls.far(l)[-1] >= rail_walls.PIECE and shapely.intersects_xy(self.near, *l.T).any()]
        if not lines: return []
        q = [shore_walls.stations(l, 0.5) for l in lines]
        # (the app's land is asked for once for all of them)
        mesh = swiss_mesh.heights(np.concatenate([(p[:, None] + go[:, None] * rail_walls.AWAY[None, :, None]).reshape(-1, 2) for p, go, _, _ in q]), 17, 4)
        at, pieces = 0, []
        for line, (p, *_) in zip(lines, q):
            m = mesh[at:at + len(p) * len(rail_walls.AWAY)]
            at += len(m)
            pieces += rail_walls.along(line, self.fine, lambda x: m, lambda *a: self.without(*a).any(0))
        long = lambda rs: sum(rail_walls.far(r["p"])[-1] for r in rs)
        say(f"{len(lines)} steps, {len(pieces)} pieces of wall, {long(pieces) / 1000:.2f} km")
        count["found"] += long(pieces)
        firm = []
        for r in pieces:
            r["soft"], r["crest"] = self.soft(r)
            firm += rail_walls.split(r, r["soft"] <= MOST)
        count["green"] += long(pieces) - long(firm)
        clear = []
        for r in firm:
            r, good = self.moved(r)
            clear += rail_walls.split(r, good)
        count["track in it"] += long(firm) - long(clear)
        straight = [e for r in clear if (e := rail_walls.ended(r))]
        count["ends"] += long(clear) - long(straight)
        whole = rail_walls.joined(straight, self.sound)
        count["joined"] += long(whole) - long(straight); count["joints"] += len(straight) - len(whole)
        out = []
        for r in whole:
            s, tall, near = rail_walls.far(r["p"]), float(np.median(r["high"])), float(np.median(self.rail.query(r["p"])[0]))
            isHard = (r["soft"] < 0.2).mean() > 0.8 and (r["crest"] < 0.4).mean() > 0.8
            why = "short" if s[-1] < LONG else "far from the track" if near > CLOSE else "low" if tall < (LOW if isHard else HIGH) else None
            if why: count[why] += s[-1]; continue
            out.append(dict(rail_walls.thinned(r), p=r["p"], long=float(s[-1]), tall=tall, near=near, isHard=isHard, soft=float(r["soft"].mean()), crest=float(r["crest"].mean())))
        return out


WHY = ("far", "in a house", "platform", "tunnel", "bridge lower", "track on it", "quay")


def once(walls):
    """Each wall once: two parts of the country may both have it."""
    out, dots, ways = [], np.zeros((0, 2)), np.zeros((0, 2))
    for w in sorted(walls, key=lambda w: -w["long"]):
        p, go = w["p"], rail_walls.ways(w["p"])
        if len(dots):
            d, i = cKDTree(dots).query(p, distance_upper_bound=1.5)
            same = np.isfinite(d) & ((ways[np.minimum(i, len(dots) - 1)] * go).sum(1) > 0.8)
            if same.mean() > 0.3: continue
        out.append(w)
        dots, ways = np.concatenate([dots, p]), np.concatenate([ways, go])
    return out


def main():
    a = argparse.ArgumentParser()
    a.add_argument("--cache"); a.add_argument("--out", default=OUT); a.add_argument("--station", action="append"); a.add_argument("--box", type=float, nargs=4, action="append", default=[]); a.add_argument("--each", help="the walls with what they are like, for whoever sets the limits")
    a.add_argument("--pace", type=float, default=8.0, help="files asked for a second")
    a.add_argument("--put", nargs="+", help="what other runs had as --each, put together")
    o, began = a.parse_args(), time.time()
    say = lambda *t: print(f"{time.time() - began:6.0f} s ", *t, flush=True)
    if o.put:
        found = [w for f in o.put for w in pickle.load(open(f, "rb"))]
    else:
        store = shore_lines.Store(o.cache, o.pace)
        swiss_mesh.fetch = store.land
        # (parts of the big files, too)
        ask = rasters.get
        rasters.get = lambda *a: (store.wait(), ask(*a))[1]
        tracks, ends, (_, mouths) = rails(), shores.bridges(), shores.tunnels()
        quays = cKDTree(np.concatenate([shore_walls.stations(np.column_stack(metres(*(p[:, :2] / shore_file.UNIT).T)), 1.0)[0] for _, p in shore_file.read(shores.OUT.read_bytes())]))
        known = {s["name"]: s["origin"] for s in json.loads(PLACES.read_text()).values()}
        parts = [(str(b), [v * 1000 for v in b], None) for b in o.box]
        for name in o.station or ([] if o.box else STATIONS):
            c = np.array([float(v) for v in metres(*known[name])])
            parts.append((name, [*(np.floor((c - ROUND - MARGIN) / 100) * 100), *(np.ceil((c + ROUND + MARGIN) / 100) * 100)], c))
        found, count = [], collections.Counter()
        for name, box, c in parts:
            place = Place(store, box, tracks, ends, mouths, quays)
            say(f"{name}: {place.long / 1000:.1f} km of track")
            if not place.long: continue
            some = place.walls(say, count)
            if c is not None: some = [w for w in some if np.hypot(*(w["p"] - c).T).min() < ROUND]
            for w in some: w["of"] = name
            found += some
            say(f"{len(some)} walls, {sum(w['long'] for w in some) / 1000:.2f} km; asked {store.asked}")
        say({k: f"{v:.0f}" + (" m" if k != "joints" else "") for k, v in count.items()})
    all_ = once(found)
    if o.each: pickle.dump(all_, open(o.each, "wb"))
    whole, left, data = shores.packed(all_)
    pathlib.Path(o.out).write_bytes(data)
    high = np.concatenate([w[1][:, 3] for w in whole]) / shore_file.UP
    say(f"{len(whole)} walls, {sum(w['long'] for w in all_) / 1000:.1f} km, {sum(len(w[1]) for w in whole)} points, {len(data)} bytes; height p10/50/90/max {np.percentile(high, [10, 50, 90, 100]).round(1)}; left out {dict(left)}")


if __name__ == "__main__": main()
