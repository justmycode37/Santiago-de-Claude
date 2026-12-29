#!/usr/bin/env python3
"""Makes `walls.bin`: retaining walls beside railways, in the form of `shores.bin` (`shore_file.py`), for the 3D map's land.

The land's mesh knows a wall only as a row of teeth, up to a metre or two before or behind it: it hung over the outer track in shreds. swisstopo's land of half a metre (swissALTI3D) has it as a step of a cell or two (`rail_steps.py`); which of
those are walls for certain, and how far the app's land has to be put right: `rail_walls.py`.

So far round the big stations, `STATIONS`, not in the whole country: that would be some megabytes. `--box` makes any other part of it.

Usage: python make-walls.py --cache folder [--out walls.bin] [--station name …] [--box e0 n0 e1 n1 …]       (numpy, scipy, shapely, imagecodecs; kilometres of LV95)
       python make-walls.py --tidy [--cache folder]       (does with a file from before what `finished` does with new ones; once: each time evens out more)
       python make-walls.py --without Zug [--without …]       (takes the walls of a station out of the file there is; all the others stay as they are)
"""

import argparse, collections, hashlib, importlib.util, json, math, pathlib, pickle, struct, sys, time, urllib.request, zlib
import numpy as np

HERE = pathlib.Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE / "world-stations")]
import imagecodecs, shapely
from scipy.spatial import cKDTree
import rail_steps, rail_walls, rasters, shore_file, shore_lines, shore_walls, station_file, swiss_mesh
from shore_walls import median
from swiss_land import degrees, metres

spec = importlib.util.spec_from_file_location("make_shores", HERE / "make-shores.py")
shores = importlib.util.module_from_spec(spec)
spec.loader.exec_module(shores)
RAILS, OUT = shores.OUT.with_name("rails.bin"), shores.OUT.with_name("walls.bin")
PLACES, STANDS = (
    shores.ROOT / "tools/station3d_data/stations.json",
    shores.ROOT / "apps/ios/Santiago/Resources/Stations/stations.bin",
)
STATIONS = [
    "Bern",
    "Bern Wankdorf",
    "Zürich HB",
    "Zürich Hardbrücke",
    "Zürich Oerlikon",
    "Zürich Wipkingen",
    "Zürich Altstetten",
    "Zürich Stadelhofen",
    "Zürich Wiedikon",
    "Zürich Enge",
    "Zürich Wollishofen",
    "Zürich Tiefenbrunnen",
    "Lausanne",
    "Luzern",
    "Basel SBB",
    "Basel Bad Bf",
    "Genève",
    "Winterthur",
    "St. Gallen",
    "Olten",
    "Biel/Bienne",
    "Thun",
    "Zug",
    "Aarau",
    "Baden",
    "Fribourg/Freiburg",
    "Neuchâtel",
    "Chur",
    "Lugano",
    "Bellinzona",
    "Brig",
    "Visp",
    "Sion",
    "Arth-Goldau",
    "Schaffhausen",
]
# Those of them that are not clean in the app: what is nearest to them is left out. (`--without` takes it out of the file there is; the name goes in here for the next one.)
LEFT_OUT = []
# Single walls the picture is not calmer with, by a place on them (latitude, longitude): seen in the app.
NOT_CALM = [
    (47.49003, 8.71338),  # Winterthur: the bed before it is torn, and shows more beside a straight face
    (47.35451, 7.90902),  # Olten: a patch above the street
    (47.04967, 8.53516),  # Arth-Goldau: breaks off where it is highest
]
# Metres round a station a wall has to come to, and how much more is looked at, for the whole of it.
ROUND, MARGIN = 1500, 400
BRIDGE, UNDER, INSIDE, TRAM = 1, 2, 4, 8
# Metres from a track a wall is looked for; nearer than the first on its low side, and lower than the second, an edge is a platform's; so near to a tunnel's front or wing the land is that one's; so near to a track on top of it there is no edge; so near to a quay it is that.
NEAR, PLATFORM, TUNNEL, EDGE, QUAY = 30, (2.15, 1.4), 4.0, 1.4, 4.0
# Metres a wall has to be high and long, and near to a track; one lower than that, but as high as the last, only where the picture from the air has it hard before and behind.
HIGH, LONG, CLOSE, LOW = 2.0, 25, 15, 1.2
# Seen in the app: metres a wall has to be long to stand alone (a shorter one is a patch in a torn slope), and from a longer one's end it may begin to go on from that, and beside its line;
# and how far nine tenths of its crest may be from the mean of so many metres along it.
ALONE, NEXT, BESIDE, CREST, CREST_OVER = 60, 20, 3, 0.4, 11
# Metres to both sides over which a wall's foot and crest are evened out, and how far that may take them from where they were.
CALM, FOOT_OFF, CREST_OFF = 10, 0.25, 0.5
# Half of how long a dip or a peak in them is that is left out altogether.
DIP = 3
# A wall's end that is higher than the first stands free where the app's land beyond it has less than so much of its step: there it comes down over as many metres as it is high.
STANDS, GOES_ON = 1.5, 0.5
# Ends that reach into something, by a place on them (latitude, longitude), and how many metres are taken off: seen in the app.
SHORTER = [(46.99754, 6.93639, 3.0)]  # Neuchâtel: into the stair of the footbridge
# How wide the step of such a lower one may be: a bank of ballast is as low, and as grey.
SHARP = 1.3
# Metres its line may go to and fro (half of it does so less, over 8 m each): a hedge, rocks and a bank's edge do, a wall is straight. The second where it is green behind it.
RAGGED = 0.06, 0.04
# Metres round a platform or a stair of the app in which there is no wall, and how far before and behind it the land is not moved through one of them, or through a track.
ROOM, REACH = 0.3, np.arange(0.5, 3.1, 0.5)
# Metres a track needs beside a wall's foot, and how far the wall is moved for it at most.
BED, ASIDE = 2.0, 1.0
# The picture from the air (SWISSIMAGE): its level, and from how much on a colour is green. Metres from which on what stands on the land is a tree. How steep land is a bank. So much of what lies before a wall (metres), within so many metres along it, may be green; and beside a track so near it is not asked.
PICTURE = "https://wmts.geo.admin.ch/1.0.0/ch.swisstopo.swissimage/default/current/3857/{}/{}/{}.jpeg"
LEVEL, GREEN, TREE, BANK, FOOT, ALONG, MOST, TRACK = 18, 0.08, 1.5, 0.35, np.arange(0.75, 4.1, 0.5), 5, 0.3, 6.0


def rails():
    """The tracks of the app: kind and places (LV95, height)."""
    d = zlib.decompress(RAILS.read_bytes()[12:], -15)
    n, m = struct.unpack("<II", d[:8])
    at, col = 8, []
    for k in range(5):
        (size,) = struct.unpack("<I", d[at : at + 4])
        b = np.frombuffer(d, np.uint8, size, at + 4)
        at += 4 + size
        if k == 1:
            col.append(b)
            continue
        ends = np.flatnonzero(b < 128)
        starts, v = np.concatenate([[0], ends[:-1] + 1]), np.zeros(len(ends), np.int64)
        for i in range(int((ends - starts).max()) + 1):
            on = starts + i <= ends
            v[on] |= (b[starts[on] + i] & 127).astype(np.int64) << 7 * i
        col.append(v >> 1 ^ -(v & 1))
    e, h = metres(np.cumsum(col[2]) / 1e6, np.cumsum(col[3]) / 1e6), np.cumsum(col[4]) / 20
    return list(zip(col[1].tolist(), np.split(np.column_stack([*e, h]), np.cumsum(col[0])[:-1])))


def tiles(box):
    e0, n0, e1, n1 = box
    lon, lat = degrees(np.array([e0, e1, e0, e1]), np.array([n0, n0, n1, n1]))
    (x0, y1), (x1, y0) = shore_lines.tile(14, lon.min(), lat.min()), shore_lines.tile(14, lon.max(), lat.max())
    return [(x, y) for x in range(x0, x1 + 1) for y in range(y0, y1 + 1)]


def houses(store, box):
    out = []
    for x, y in tiles(box):
        fs, extent = shore_lines.layer(store.vector(14, x, y), "building", lambda t: t)
        for kind, rings, t in fs:
            for r in rings:
                if kind == 3 and len(r) > 2:
                    out.append(
                        (
                            shapely.Polygon(np.column_stack(metres(*shore_lines.lonlat(14, x, y, extent, r)))).buffer(
                                0
                            ),
                            t.get("render_height", 5),
                        )
                    )
    return out


def picture(store, q):
    """How green the places are on the picture from the air: 0 is grey."""
    lon, lat = degrees(*q.T)
    x, y = (v * 256 * 2**LEVEL for v in ((lon + 180) / 360, (1 - np.arcsinh(np.tan(np.radians(lat))) / math.pi) / 2))
    x, y = np.floor(x).astype(int), np.floor(y).astype(int)
    out = np.zeros(len(q))
    keys = (x >> 8) * 2**LEVEL + (y >> 8)
    for k in np.unique(keys):
        on, a, b = keys == k, int(k) >> LEVEL, int(k) & 2**LEVEL - 1
        ask = urllib.request.Request(PICTURE.format(LEVEL, a, b), headers=shore_lines.AGENT)
        c = imagecodecs.jpeg_decode(
            store.get(f"air-{LEVEL}-{a}-{b}", lambda: urllib.request.urlopen(ask, timeout=60).read())
        ).astype(float)[y[on] & 255, x[on] & 255]
        out[on] = (2 * c[:, 1] - c[:, 0] - c[:, 2]) / np.maximum(60, c.sum(1))
    return out


class Place:
    """A part of the country with what stands there."""

    def __init__(self, store, box, tracks, ends, mouths, quays):
        self.store, self.box, (self.ends, self.endtree), self.mouths, self.quays = store, box, ends, mouths, quays
        e0, n0, e1, n1 = box
        some = [
            (k, shapely.LineString(p[:, :2]), p)
            for k, p in tracks
            if not k & (UNDER | TRAM) and ((p[:, 0] > e0) & (p[:, 0] < e1) & (p[:, 1] > n0) & (p[:, 1] < n1)).any()
        ]
        every = [(k, p) for k, p in tracks if ((p[:, 0] > e0) & (p[:, 0] < e1) & (p[:, 1] > n0) & (p[:, 1] < n1)).any()]
        here = shapely.box(*box)
        self.long = sum(shapely.length(shapely.intersection(l, here)) for _, l, _ in some)
        if not some:
            return
        self.area = shapely.union_all([l.buffer(NEAR + 12) for _, l, _ in some]).intersection(here)
        self.land = self.raster("ground")
        self.near = shapely.union_all([l.buffer(NEAR) for _, l, _ in some])
        self.built = shapely.union_all([g.buffer(-0.7) for g, _ in houses(store, box)])
        shapely.prepare(self.near)
        shapely.prepare(self.built)
        self.wet = [w for x, y in tiles(box) if (w := shore_lines.painted(store.vector(14, x, y), x, y)) is not None]
        for w in self.wet:
            shapely.prepare(w)
        self.dots = np.concatenate([shore_walls.stations(p[:, :2], 1.0)[0] for _, _, p in some])
        # (and those of them no bridge carries, with their height)
        self.firm = np.concatenate(
            [
                np.column_stack(
                    [
                        (q := shore_walls.stations(p[:, :2], 1.0))[0],
                        np.interp(
                            q[2], np.concatenate([[0], np.cumsum(np.hypot(*np.diff(p[:, :2], axis=0).T))]), p[:, 2]
                        ),
                    ]
                )
                for k, p in every
                if not k & (BRIDGE | UNDER)
            ]
            or [np.zeros((1, 3))]
        )
        # (all of them, those in tunnels, too: with the way they go)
        self.all = np.concatenate(
            [
                np.column_stack(
                    [
                        (q := shore_walls.stations(p[:, :2], 1.0))[0],
                        np.interp(q[2], rail_walls.far(p[:, :2]), p[:, 2]),
                        q[1],
                    ]
                )
                for _, p in every
            ]
        )
        self.track = cKDTree(self.all[:, :2])
        self.rail, self.bed = cKDTree(self.dots), cKDTree(self.firm[:, :2])
        # (what the app builds there: platforms and stairs with their height, a dot each half metre)
        plates, steps = [], []
        for s in station_file.read(STANDS.read_bytes(), box):
            plates += [
                (shapely.Polygon(q[0][:, :2], [h[:, :2] for h in q[1:]]).buffer(ROOM), float(np.median(q[0][:, 2])))
                for q in s["platforms"]
                if len(q[0]) > 2
            ]
            for _, isWell, width, q in s["flights"]:
                p, go, _, _ = shore_walls.stations(q[:, :2], 0.5)
                z = np.interp(rail_walls.far(p), rail_walls.far(q[:, :2]), q[:, 2])
                steps += [
                    np.column_stack([p + go * v, z, np.full(len(p), isWell)])
                    for v in np.arange(-width / 2, width / 2 + 0.01, 0.5)
                ]
        self.plates, self.plate = shapely.STRtree([g for g, _ in plates]), np.array([z for _, z in plates] + [np.nan])
        self.steps = np.concatenate(steps or [np.full((1, 4), -1e6)])
        self.step = cKDTree(self.steps[:, :2])

    def raster(self, kind):
        # (only what lies near a track is in it: other tracks, another file)
        area = hashlib.sha256(shapely.to_wkb(shapely.normalize(self.area))).hexdigest()[:12]
        file = (
            self.store.folder
            / f"{dict(ground='alti').get(kind, kind)}-{'-'.join(f'{v:.0f}' for v in self.box)}-{area}.npy"
        )
        if not file.exists():
            np.save(file, rasters.window(kind, *self.box, self.area))
        return np.load(file)

    def fine(self, q):
        return rail_walls.grid(self.land, *self.box[:2], q)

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
        head = level + high
        # (what goes through it: a track, into a tunnel below it, too)
        near = self.track.query_ball_point(p, 2.6)
        for i in np.flatnonzero([len(n) > 0 for n in near]):
            q = self.all[near[i]]
            why[9, i] = (
                (np.abs(q[:, 3:] @ [go[i, 1], -go[i, 0]]) > 0.4)
                .__and__((q[:, 2] > level[i] - 1) & (q[:, 2] < head[i] - 0.5))
                .any()
            )
        for w in self.wet:
            why[11] |= shapely.contains_xy(w, *(p - go * 1.5).T)
        # (nor does a wall go through what the app builds, or lift or lower the land there)
        for away in (0, *REACH, *-REACH):
            q = p + go * away
            i, k = self.plates.query(shapely.points(q), predicate="intersects")
            z = self.plate[k]
            why[
                7,
                i[
                    (z < head[i] - 0.2) & (z > level[i] - 1)
                    if away > 0
                    else z > level[i] + 1.3
                    if away < 0
                    else np.isfinite(z)
                ],
            ] = True
            d, k = self.step.query(q, distance_upper_bound=0.3 + ROOM)
            on, s = np.isfinite(d), self.steps[np.minimum(k, len(self.steps) - 1)]
            why[8] |= (
                on
                & (s[:, 2] > level - 0.3)
                & (s[:, 2] < head - (0.2 if away else -0.3))
                & (away >= 0)
                & ((away == 0) | (s[:, 3] == 0))
            )
            d, k = self.bed.query(q, distance_upper_bound=1)
            on, z = np.isfinite(d), self.firm[np.minimum(k, len(self.firm) - 1), 2]
            if away:
                why[10] |= on & (z > level - 1) & (z < head - 0.5) if away > 0 else on & (z > level + 0.8)
        return why

    def tell(self, why, level, high, count):
        for k in range(7, len(WHY)):
            count[f"through {WHY[k]}"] += 0.5 * (why[k] & ~why[:k].any(0) & (high > LOW)).sum()
        return why

    def short(self, p, go, level, high):
        """How many metres each place of a wall is too near to the track before it."""
        need = np.zeros(len(p))
        for i, js in enumerate(self.bed.query_ball_point(p, BED + 1)):
            if not js:
                continue
            v = self.firm[js, :2] - p[i]
            away, aside = -(v @ go[i]) - shore_walls.RAMP / 2, np.abs(v @ [go[i, 1], -go[i, 0]])
            on = (aside < 0.8) & (away > -0.5) & (self.firm[js, 2] < level[i] + max(1, high[i] / 2))
            if on.any():
                need[i] = max(0, BED - away[on].min())
        return need

    def moved(self, r):
        """A piece so far from the track before it that its bed does not cut into it, and which of its places cannot be."""
        p, go = r["p"], rail_walls.ways(r["p"])
        need = self.short(p, go, r["level"], r["high"])
        if not need.any():
            return r, np.ones(len(p), bool)
        s = rail_walls.far(p)
        good = need <= ASIDE + 0.05
        most = np.array([np.where(good, need, 0)[np.abs(s - v) < 4].max() for v in s])
        by = np.minimum(ASIDE, np.array([most[np.abs(s - v) < 4].mean() for v in s]))
        return {**r, "p": p + go * by[:, None], "before": np.minimum(r["before"] + by, 6)}, good

    def evened(self, r, tracks=False):
        """A piece without the small steps to the side its line has, but where it would come into something for that (`tracks`: too near to one, too)."""
        p, go, z = r["p"], rail_walls.ways(r["p"]), (r["level"], r["high"])
        had, held = self.without(p, go, *z).any(0), np.zeros(len(p), bool)
        near = self.short(p, go, *z) + 0.1
        for _ in range(4):
            q = rail_walls.even(p, held)
            to = rail_walls.ways(q)
            bad = self.without(q, to, *z).any(0) & ~had
            if tracks:
                bad |= self.short(q, to, *z) > near
            if not bad.any():
                break
            held |= bad
        else:
            return r
        by = ((q - p) * go).sum(1)
        return {**r, "p": q, "before": r["before"] + np.maximum(by, 0), "behind": r["behind"] + np.maximum(-by, 0)}

    def sound(self, p, go, level, high):
        """Whether the land has that step at all but a few of the places."""
        if self.without(p, go, level, high).any():
            return False
        at = lambda a: median(np.stack([self.fine(p + go * v) for v in a]), 0)
        step = at((2, 2.5, 3)) - at((-2, -2.5, -3))
        return (np.abs(step - high) < np.maximum(0.6, 0.3 * high)).mean() >= 0.7

    def soft(self, r):
        """How much of what lies before a piece, and right behind it, is green, wooded or a bank."""
        p, go = r["p"], rail_walls.ways(r["p"])
        if not hasattr(self, "top"):
            self.top = self.raster("surface")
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
        before = np.where(
            np.isfinite(d) & (((e[:, :2] - p) * go).sum(1) < 0) & (np.abs(e[:, 2] - r["level"]) < 1.2), 0, before
        )
        return np.array([before[np.abs(s - v) <= ALONG].mean() for v in s]), out[1]

    def walls(self, say, count):
        """Its walls: the pieces the land has, without what is not certain, straight at their ends, evened out, moved off the tracks and put together."""
        e0, n0 = self.box[:2]
        lines = [
            rail_walls.turned(rail_steps.fitted(p * 0.5) + 0.25 + [e0, n0], self.land, e0, n0)
            for p, _ in rail_steps.chains(self.land)
        ]
        lines = [
            l
            for l in lines
            if len(l) > 1 and rail_walls.far(l)[-1] >= rail_walls.PIECE and shapely.intersects_xy(self.near, *l.T).any()
        ]
        if not lines:
            return []
        q = [shore_walls.stations(l, 0.5) for l in lines]
        # (the app's land is asked for once for all of them)
        mesh = swiss_mesh.heights(
            np.concatenate(
                [(p[:, None] + go[:, None] * rail_walls.AWAY[None, :, None]).reshape(-1, 2) for p, go, _, _ in q]
            ),
            17,
            4,
        )
        at, pieces = 0, []
        for line, (p, *_) in zip(lines, q):
            m = mesh[at : at + len(p) * len(rail_walls.AWAY)]
            at += len(m)
            pieces += rail_walls.along(
                line, self.fine, lambda x: m, lambda *a: self.tell(self.without(*a), *a[2:], count).any(0)
            )
        long = lambda rs: sum(rail_walls.far(r["p"])[-1] for r in rs)
        say(f"{len(lines)} steps, {len(pieces)} pieces of wall, {long(pieces) / 1000:.2f} km")
        count["found"] += long(pieces)
        firm = []
        for r in pieces:
            r["soft"], r["crest"] = self.soft(r)
            r["rough"] = rail_walls.rough(r["p"])
            firm += rail_walls.split(r, r["soft"] <= MOST)
        count["green"] += long(pieces) - long(firm)
        clear = []
        for r in firm:
            if not (r := rail_walls.ended(r)):
                continue
            r, good = self.moved(self.evened(r))
            clear += rail_walls.split(r, good)
        count["track in it"] += long(firm) - long(clear)
        straight = [e for r in clear if (e := rail_walls.ended(r))]
        count["ends"] += long(clear) - long(straight)
        whole = [self.evened(r, True) for r in rail_walls.joined(straight, self.sound)]
        count["joined"] += long(whole) - long(straight)
        count["joints"] += len(straight) - len(whole)
        out = []
        for r in whole:
            s, tall, off = rail_walls.far(r["p"]), float(np.median(r["high"])), self.rail.query(r["p"])[0]
            rough = float(
                np.median(np.interp(np.arange(min(4, s[-1] / 2), max(s[-1] - 4, s[-1] / 2 + 0.1), 0.5), s, r["rough"]))
            )
            # (a long one may run away from the track: half of it has to be beside it, or so much as a wall is long at least)
            near = float(np.sort(off)[min(len(off) // 2, int(2 * LONG))])
            isHard = (r["soft"] < 0.2).mean() > 0.8 and (r["crest"] < 0.4).mean() > 0.8
            why = (
                "short"
                if s[-1] < LONG
                else "ragged"
                if rough > RAGGED[int(r["crest"].mean() > 0.3)]
                else "far from the track"
                if near > CLOSE
                else "low"
                if tall < (LOW if isHard and np.median(r["wide"]) <= SHARP else HIGH)
                else None
            )
            if why:
                count[why] += s[-1]
                continue
            out.append(
                dict(
                    rail_walls.thinned(r),
                    p=r["p"],
                    long=float(s[-1]),
                    tall=tall,
                    near=near,
                    wide=float(np.median(r["wide"])),
                    isHard=isHard,
                    soft=float(r["soft"].mean()),
                    crest=float(r["crest"].mean()),
                )
            )
        return out


WHY = (
    "far",
    "in a house",
    "platform",
    "tunnel",
    "bridge lower",
    "track on it",
    "quay",
    "a platform",
    "stairs",
    "a track",
    "land under a track",
    "water",
)


def once(walls):
    """Each wall once: two parts of the country may both have it."""
    out, dots, ways = [], np.zeros((0, 2)), np.zeros((0, 2))
    for w in sorted(walls, key=lambda w: -w["long"]):
        p, go = w["p"], rail_walls.ways(w["p"])
        if len(dots):
            d, i = cKDTree(dots).query(p, distance_upper_bound=1.5)
            same = np.isfinite(d) & ((ways[np.minimum(i, len(dots) - 1)] * go).sum(1) > 0.8)
            if same.mean() > 0.3:
                continue
        out.append(w)
        dots, ways = np.concatenate([dots, p]), np.concatenate([ways, go])
    return out


def known():
    """The stations of `STATIONS`: where they are."""
    all_ = {s["name"]: s["origin"] for s in json.loads(PLACES.read_text()).values()}
    return {n: np.array([float(v) for v in metres(*all_[n])]) for n in STATIONS}


def nearest(p, places):
    """Whose a wall is: the station's nearest to its middle."""
    return min(places, key=lambda n: math.hypot(*(places[n] - p[len(p) // 2])))


def dense(lines):
    """A place each metre along the lines."""
    return [shore_walls.stations(q, 1.0)[0] for q in lines]


def tidy(whole):
    """The walls of a file (`shore_file.read`) that make the picture calmer: none with a ragged crest, and no short patch in a torn slope, unless it goes on from a longer one."""
    lines = [np.column_stack(metres(*(p[:, :2] / shore_file.UNIT).T)) for _, p in whole]
    long, calm = [], []
    for q, (_, p) in zip(lines, whole):
        s = rail_walls.far(q)
        at = np.arange(0, s[-1], 1.0)
        crest = np.interp(at, s, (p[:, 2] + p[:, 3]) / shore_file.UP)
        n = CREST_OVER // 2
        off = np.abs(crest - np.convolve(np.pad(crest, n, mode="edge"), np.ones(CREST_OVER) / CREST_OVER, "valid"))
        calm.append(np.percentile(off, 90) <= CREST)
        long.append(s[-1] >= ALONE)
    # (the ends of the long ones, and the way each goes on from there)
    ends = [(q[k], q[k] - q[i]) for q, l, c in zip(lines, long, calm) if l and c for k, i in ((0, 1), (-1, -2))]
    at, on = (np.array([e[k] for e in ends]).reshape(-1, 2) for k in (0, 1))
    on /= np.maximum(np.hypot(*on.T), 1e-9)[:, None]

    def follows(p):
        v = p - at
        return (
            (np.hypot(*v.T) < NEXT)
            & ((v * on).sum(1) > -1)
            & (np.abs(v[:, 0] * on[:, 1] - v[:, 1] * on[:, 0]) < BESIDE)
        ).any()

    places = np.array([metres(lon, lat) for lat, lon in NOT_CALM], float).reshape(-1, 2)
    seen = [len(places) > 0 and np.hypot(*(q[:, None] - places[None]).T).min() < 1.5 for q in dense(lines)]
    goes_on = [follows(q[0]) or follows(q[-1]) for q in lines]
    return [w for w, l, c, g, n in zip(whole, long, calm, goes_on, seen) if c and (l or g) and not n]


def on_land(p):
    """The places of a wall of a file, in metres (LV95), and how far along it they are."""
    q = np.column_stack(metres(*(p[:, :2] / shore_file.UNIT).T))
    return q, rail_walls.far(q)


def with_heights(p, q, s, t, level, high):
    """A wall of a file with other heights, given at the places `t` metres along it: with as many points as that needs."""
    keep = np.unique(
        np.concatenate(
            [
                s[shore_walls.straight(q, 0.05)],
                t[shore_walls.few(t, np.column_stack([level, level + high]), (0.1, 0.12))],
            ]
        )
    )
    keep = keep[np.concatenate([[True], np.diff(keep) > 0.3])]
    keep[-1] = s[-1]
    at = lambda v, x: np.interp(keep, x, v)
    lon, lat = degrees(at(q[:, 0], s), at(q[:, 1], s))
    out = np.column_stack(
        [
            np.rint(lon * shore_file.UNIT),
            np.rint(lat * shore_file.UNIT),
            np.rint(at(level, t) * shore_file.UP),
            np.maximum(4, np.rint(at(high, t) * shore_file.UP)),
            np.rint(at(p[:, 4], s)),
            np.rint(at(p[:, 5], s)),
        ]
    ).astype(np.int64)
    # (what was there stays to the last bit)
    for i in np.flatnonzero(np.isin(keep, s)):
        out[i, :2] = p[np.searchsorted(s, keep[i]), :2]
    return out[np.concatenate([[True], np.abs(np.diff(out[:, :2], axis=0)).sum(1) > 0])]


def level_ones(whole):
    """The walls with a foot and a crest that go up and down as the ground does, not as each metre of the survey: straight between two places they had a corner at each."""
    out = []
    for c, p in whole:
        q, s = on_land(p)
        t = np.unique(np.concatenate([np.arange(0, s[-1], 0.5), s]))
        even_ = []
        for v, most in ((p[:, 2], FOOT_OFF), (p[:, 2] + p[:, 3], CREST_OFF)):
            # (a dip or a peak shorter than some metres is none of it)
            v = np.interp(t, s, v / shore_file.UP)
            near = np.abs(t[:, None] - t[None]) <= np.minimum(DIP, np.minimum(t, t[-1] - t))[:, None] + 1e-6
            was = now = np.array([np.median(v[k]) for k in near])
            # (twice, so that no corner is left; as far to the one side as to the other, so its ends stay)
            for _ in range(2):
                sums = np.concatenate([[0], np.cumsum((now[1:] + now[:-1]) / 2 * np.diff(t))])
                r = np.minimum(CALM, np.minimum(t, t[-1] - t))
                now = np.where(
                    r > 0.01, (np.interp(t + r, t, sums) - np.interp(t - r, t, sums)) / np.maximum(2 * r, 0.02), now
                )
            even_.append(was + np.clip(now - was, -most, most))
        out.append((c, with_heights(p, q, s, t, even_[0], np.maximum(even_[1] - even_[0], 0.2))))
    return out


def beyond(whole):
    """How high the step of the app's land is right beyond each wall's two ends."""
    ask = []
    for _, p in whole:
        q, s = on_land(p)
        for a, side in ((q, 1), (q[::-1], -1)):
            to = np.array([np.interp(3, rail_walls.far(a), a[:, k]) for k in (0, 1)]) - a[0]
            to /= math.hypot(*to)
            go = np.array([to[1], -to[0]]) * side
            ask += [a[0] - to * b + go * w for b in (1, 2, 3) for w in (-3.5, -2.5, 2.5, 3.5)]
    h = swiss_mesh.heights(np.array(ask), 17, 4).reshape(len(whole), 2, 3, 4)
    return np.nanmedian(h[..., 2:].mean(-1) - h[..., :2].mean(-1), -1)


def with_ends(whole):
    """The walls with ends that come down where the land beyond does not go on as high, and without what of them reaches into something (`SHORTER`)."""
    for lat, lon, by in SHORTER:
        place = np.array(metres(lon, lat), float)
        for i, (c, p) in enumerate(whole):
            q, s = on_land(p)
            for isLast in (False, True):
                if np.hypot(*(q[-isLast] - place)) > 1.5:
                    continue
                t = np.array([s[0], s[-1] - by] if isLast else [by, s[-1]])
                on = (s > t[0]) & (s < t[1])
                s_ = np.concatenate([[t[0]], s[on], [t[1]]])
                p = np.column_stack([np.rint(np.interp(s_, s, p[:, k])) for k in range(6)]).astype(np.int64)
                whole[i], q, s = (c, p), *on_land(p)
    out, count = [], 0
    for (c, p), steps in zip(whole, beyond(whole)):
        q, s = on_land(p)
        t = np.unique(np.concatenate([np.arange(0, s[-1], 0.5), s]))
        level, high = np.interp(t, s, p[:, 2] / shore_file.UP), np.interp(t, s, p[:, 3] / shore_file.UP)
        isFree = False
        for step, off, tall in zip(steps, (t, s[-1] - t), (high[0], high[-1])):
            if tall > STANDS and step < GOES_ON * tall:
                least, over = max(0.3, step), min(max(3, tall), s[-1] / 3)
                high = np.minimum(high, least + (np.maximum(high, least) - least) * np.minimum(1, off / over))
                isFree, count = True, count + 1
        out.append((c, with_heights(p, q, s, t, level, high) if isFree else p))
    print(f"{count} ends come down")
    return out


def finished(whole):
    """The walls as the app gets them."""
    return with_ends(level_ones(tidy(whole)))


def without(names, file):
    """The file without the walls of these stations."""
    places, whole = known(), shore_file.read(file.read_bytes())
    if not set(names) <= set(places):
        raise SystemExit(f"not in the list: {set(names) - set(places)}")
    left = [
        w for w in whole if nearest(np.column_stack(metres(*(w[1][:, :2] / shore_file.UNIT).T)), places) not in names
    ]
    if not left:
        raise SystemExit(
            "that would be all of them: take the file out of the app instead, the land is then as it comes"
        )
    file.write_bytes(shore_file.pack(left))
    print(
        f"{len(whole) - len(left)} of {len(whole)} walls taken out, {file.stat().st_size} bytes. For the next one, too: LEFT_OUT = {sorted({*LEFT_OUT, *names})}"
    )


def main():
    a = argparse.ArgumentParser()
    a.add_argument("--cache")
    a.add_argument("--out", help="the app's own file, but for a part of the country: that has to be another one")
    a.add_argument("--station", action="append")
    a.add_argument("--box", type=float, nargs=4, action="append", default=[])
    a.add_argument("--each", help="the walls with what they are like, for whoever sets the limits")
    a.add_argument("--pace", type=float, default=8.0, help="files asked for a second")
    a.add_argument("--put", nargs="+", help="what other runs had as --each, put together")
    a.add_argument(
        "--tidy",
        action="store_true",
        help="takes the short and the ragged ones out of --out, and evens out the others and their ends",
    )
    a.add_argument("--without", action="append", help="takes a station's walls out of --out")
    o, began = a.parse_args(), time.time()
    if (o.station or o.box) and not o.out:
        a.error("--station and --box make only a part of the walls: say with --out where to")
    o.out = o.out or OUT
    if o.tidy:
        if o.cache:
            swiss_mesh.fetch = shore_lines.Store(o.cache, o.pace).land
        file = pathlib.Path(o.out)
        whole = shore_file.read(file.read_bytes())
        file.write_bytes(shore_file.pack(left := finished(whole)))
        return print(f"{len(whole) - len(left)} of {len(whole)} walls taken out, {file.stat().st_size} bytes")
    if o.without:
        return without(o.without, pathlib.Path(o.out))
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
        quays = cKDTree(
            np.concatenate(
                [
                    shore_walls.stations(np.column_stack(metres(*(p[:, :2] / shore_file.UNIT).T)), 1.0)[0]
                    for _, p in shore_file.read(shores.OUT.read_bytes())
                ]
            )
        )
        places = known()
        parts = [(str(b), [v * 1000 for v in b], None) for b in o.box]
        for name in o.station or ([] if o.box else STATIONS):
            c = places[name]
            parts.append(
                (name, [*(np.floor((c - ROUND - MARGIN) / 100) * 100), *(np.ceil((c + ROUND + MARGIN) / 100) * 100)], c)
            )
        found, count = [], collections.Counter()
        for name, box, c in parts:
            place = Place(store, box, tracks, ends, mouths, quays)
            say(f"{name}: {place.long / 1000:.1f} km of track")
            if not place.long:
                continue
            some = place.walls(say, count)
            if c is not None:
                some = [w for w in some if np.hypot(*(w["p"] - c).T).min() < ROUND]
            found += some
            say(f"{len(some)} walls, {sum(w['long'] for w in some) / 1000:.2f} km; asked {store.asked}")
        say({k: f"{v:.0f}" + (" m" if k != "joints" else "") for k, v in count.items()})
    all_, places = once(found), known()
    for w in all_:
        w["of"] = nearest(w["at"], places)
    all_ = [w for w in all_ if w["of"] not in LEFT_OUT]
    for n in STATIONS:
        some = [w for w in all_ if w["of"] == n]
        if some:
            say(
                f"{n}: {len(some)} walls, {sum(w['long'] for w in some):.0f} m, {sum(len(w['at']) for w in some)} points, the highest {max(w['tall'] for w in some):.1f} m"
            )
    if o.each:
        pickle.dump(all_, open(o.each, "wb"))
    if not all_:
        return say("no walls, nothing written")
    whole, left, _ = shores.packed(all_)
    say(f"{len(whole)} walls before the short and the ragged ones are left out")
    whole = finished(whole)
    data = shore_file.pack(whole)
    pathlib.Path(o.out).write_bytes(data)
    high = np.concatenate([w[1][:, 3] for w in whole]) / shore_file.UP
    say(
        f"{len(whole)} walls, {sum(len(w[1]) for w in whole)} points, {len(data)} bytes; height p10/50/90/max {np.percentile(high, [10, 50, 90, 100]).round(1)}; left out {dict(left)}"
    )


if __name__ == "__main__":
    main()
