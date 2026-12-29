"""Where the 3D map paints water: the edges of the lakes and rivers of swisstopo's vector map, bent as `GroundDrawing.bent` bends them. The land has to meet just that line, not the survey's, which has corners."""

import gzip, math, os, pathlib, threading, time, urllib.error, urllib.request
import numpy as np
from shapely import contains_xy
from shapely.geometry import LineString, Polygon, box
from shapely.ops import linemerge, unary_union
from shapely.geometry.polygon import orient
import swiss_mesh
from swiss_land import metres

TILES = "https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/{}/{}/{}.pbf"
AGENT = {"User-Agent": "MapClient/1.0"}
# The finest the vector map has: closer up the app draws that larger.
LEVEL = 14
# Metres before and after a corner a line bends (`GroundStyle.bends`), and where it turns by more than 75°.
BEND, TIGHT = 4.0, 3.0
FETCH = swiss_mesh.fetch
# Not a shore: a pool's rim is a building's matter.
LEFT_OUT = {"pool"}


class Store:
    """Files from the web, asked for once, no more than so many a second."""

    def __init__(self, folder, pace=8.0):
        self.folder, self.gap, self.next, self.lock, self.asked = (
            pathlib.Path(folder),
            1 / pace,
            0.0,
            threading.Lock(),
            0,
        )
        self.folder.mkdir(parents=True, exist_ok=True)

    def wait(self):
        with self.lock:
            now = time.monotonic()
            self.next = max(self.next + self.gap, now)
            rest = self.next - now
            self.asked += 1
        if rest > 0:
            time.sleep(rest)

    def get(self, name, ask):
        f = self.folder / name
        if f.exists():
            return f.read_bytes()
        self.wait()
        d = ask()
        part = f.with_suffix(f".{os.getpid()}-{threading.get_ident()}")
        part.write_bytes(d)
        part.rename(f)
        return d

    def vector(self, z, x, y):
        return self.get(f"vt-{z}-{x}-{y}", lambda: vector(z, x, y))

    def land(self, z, x, y):
        return self.get(f"land-{z}-{x}-{y}", lambda: FETCH(z, x, y))


def vector(z, x, y):
    for again in (3, 2, 1, 0):
        try:
            with urllib.request.urlopen(urllib.request.Request(TILES.format(z, x, y), headers=AGENT), timeout=60) as r:
                d = r.read()
            return gzip.decompress(d) if d[:2] == b"\x1f\x8b" else d
        except urllib.error.HTTPError as e:
            if e.code in (204, 400, 403, 404):
                return b""
            if not again:
                raise
        except OSError:
            if not again:
                raise
        time.sleep(3 * (4 - again))


def fields(b):
    i, n = 0, len(b)
    while i < n:
        k = s = 0
        while True:
            c = b[i]
            i += 1
            k |= (c & 127) << s
            s += 7
            if c < 128:
                break
        w = k & 7
        if w in (0, 2):
            v = s = 0
            while True:
                c = b[i]
                i += 1
                v |= (c & 127) << s
                s += 7
                if c < 128:
                    break
            if w == 2:
                v, i = b[i : i + v], i + v
        else:
            size = 4 if w == 5 else 8
            v, i = b[i : i + size], i + size
        yield k >> 3, v


def ints(b):
    b = np.frombuffer(b, np.uint8)
    if not len(b):
        return []
    ends = np.flatnonzero(b < 128)
    starts = np.concatenate([[0], ends[:-1] + 1])
    v = np.zeros(len(ends), np.int64)
    for i in range(int((ends - starts).max()) + 1):
        on = starts + i <= ends
        v[on] |= (b[starts[on] + i] & 127).astype(np.int64) << 7 * i
    return v.tolist()


def layer(data, want, tag=lambda t: t.get("class")):
    """The features of a layer: what kind (3: an area), their lines in the tile's units (a ring without its first point again), and their class or what else `tag` takes; and the tile's units."""
    for k, v in fields(data):
        if k != 3:
            continue
        l = list(fields(v))
        if next(x for a, x in l if a == 1) != want.encode():
            continue
        keys, values = [x.decode() for a, x in l if a == 3], []
        for a, x in l:
            if a == 4:
                f = next(iter(fields(x)), (0, None))
                values.append(f[1].decode() if f[0] == 1 else f[1])
        out = []
        for a, x in l:
            if a != 2:
                continue
            f = dict(fields(x))
            g, rings, cur, px, py, i = ints(f.get(4, b"")), [], [], 0, 0, 0
            while i < len(g):
                c, n = g[i] & 7, g[i] >> 3
                i += 1
                if c == 7:
                    rings.append(cur)
                    cur = []
                    continue
                for _ in range(n):
                    px += g[i] >> 1 ^ -(g[i] & 1)
                    py += g[i + 1] >> 1 ^ -(g[i + 1] & 1)
                    i += 2
                    if c == 1 and len(cur) > 1:
                        rings.append(cur)
                    if c == 1:
                        cur = []
                    cur.append((px, py))
            if len(cur) > 1:
                rings.append(cur)
            t = ints(f.get(2, b""))
            tags = {keys[t[j]]: values[t[j + 1]] for j in range(0, len(t) - 1, 2)}
            out.append((f.get(3, 0), rings, tag(tags)))
        return out, next((x for a, x in l if a == 5), 4096)
    return [], 4096


def lonlat(z, x, y, extent, p):
    p, n = np.asarray(p, float).reshape(-1, 2), 2**z
    return (x + p[:, 0] / extent) / n * 360 - 180, np.degrees(
        np.arctan(np.sinh(np.pi * (1 - 2 * (y + p[:, 1] / extent) / n)))
    )


def tile(z, lon, lat):
    return int((lon + 180) / 360 * 2**z), int((1 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2 * 2**z)


def held(features, extent):
    """The corners that stay sharp (`GroundDrawing.pinnedAreaVertices`): those two areas share or that lie on another's edge, and those on the tile's."""
    owner, out = {}, set()
    for k, (_, rings, _) in enumerate(features):
        for r in rings:
            for p in r:
                if p[0] <= 0 or p[0] >= extent or p[1] <= 0 or p[1] >= extent or owner.setdefault(p, k) != k:
                    out.add(p)
    if len(features) < 2:
        return out
    edges = []
    for _, rings, _ in features:
        a = np.array([p for r in rings for p in r], float).reshape(-1, 2)
        b = np.array([p for r in rings for p in r[1:] + r[:1]], float).reshape(-1, 2)
        edges.append((a, b, a.min(0) - 2, a.max(0) + 2))
    for i, (a, b, low, high) in enumerate(edges):
        for m, (c, d, other_low, other_high) in enumerate(edges):
            if i == m or (low > other_high).any() or (high < other_low).any():
                continue
            for p in a[((a >= other_low) & (a <= other_high)).all(1)]:
                v = d - c
                long = np.maximum((v**2).sum(1), 1e-9)
                t = np.clip(((p - c) * v).sum(1) / long, 0, 1)
                j = np.flatnonzero((((p - c) - v * t[:, None]) ** 2).sum(1) <= 4)
                if len(j):
                    out |= {tuple(int(q) for q in p), tuple(int(q) for q in c[j[0]]), tuple(int(q) for q in d[j[0]])}
    return out


def bent(ring, metre, pins):
    """`GroundDrawing.bent` for a ring, a curve as three straight lines. `metre`: the tile's units for one."""
    p = [np.array(q, float) for q in ring]
    out, a, n = [], p[-1], len(p)
    for j in range(n):
        q, b = p[j], p[(j + 1) % n]
        if tuple(ring[j]) in pins:
            out.append(q)
            a = q
            continue
        u, v = a - q, b - q
        lu, lv = math.hypot(*u), math.hypot(*v)
        if lu < 1e-6 or lv < 1e-6:
            continue
        turn = -float(u[0] * v[0] + u[1] * v[1]) / (lu * lv)
        d = min((TIGHT if turn < 0.26 else BEND) * metre, lu / 2, lv / 2)
        if turn > 0.9999 or d < 0.1 * metre:
            out.append(q)
        else:
            s, e = q + u / lu * d, q + v / lv * d
            # (bent so little that nobody sees it: one point fewer in the file)
            parts = 1 if turn > 0.995 else 2 if turn > 0.9 else 4
            out += [s * (1 - t) ** 2 + q * 2 * t * (1 - t) + e * t * t for t in np.linspace(0, 1, parts + 1)]
        a = q
    return out


def woods(data, x, y, z=LEVEL):
    """What is wood on a tile, in LV95; None: nothing."""
    features, extent = layer(data, "landcover")
    some = []
    for kind, rings, name in features:
        if kind != 3 or name != "wood":
            continue
        area = None
        for r in rings:
            if len(r) < 3:
                continue
            way = sum(a[0] * b[1] - b[0] * a[1] for a, b in zip(r, r[1:] + r[:1]))
            e = Polygon(np.column_stack(metres(*lonlat(z, x, y, extent, r)))).buffer(0)
            area = e if area is None else area.union(e) if way > 0 else area.difference(e)
        if area is not None and not area.is_empty:
            some.append(area)
    return unary_union(some) if some else None


def built(data, x, y, z=LEVEL):
    """Places a metre from each other on what people have built on a tile: on the middle of paved ways and of railways, and on the edges of houses, car parks and platforms, in LV95. What is under the ground or on a bridge does not count."""
    out = []
    for name in ("transportation", "building", "landuse", "construct"):
        features, extent = layer(data, name, lambda t: (t.get("class"), t.get("surface"), t.get("brunnel")))
        some = []
        for kind, rings, (what, surface, where) in features:
            if (
                name == "transportation"
                and (where or surface != "paved" and what not in ("rail", "transit"))
                or name == "landuse"
                and what != "parking"
                or name == "construct"
                and what != "platform"
            ):
                continue
            some += [r + r[:1] if kind == 3 else r for r in rings]
        if not some:
            continue
        p, of = (
            np.column_stack(metres(*lonlat(z, x, y, extent, [q for r in some for q in r]))),
            np.repeat(np.arange(len(some)), [len(r) for r in some]),
        )
        i = np.flatnonzero(of[1:] == of[:-1])
        n = np.ceil(np.hypot(*(p[i + 1] - p[i]).T)).astype(int) + 1
        k = np.repeat(i, n)
        t = (np.arange(len(k)) - np.repeat(np.cumsum(n) - n, n)) / np.repeat(n, n)
        out += [p[k] + (p[k + 1] - p[k]) * t[:, None], p[i + 1]]
    return np.concatenate(out) if out else np.zeros((0, 2))


def painted(data, x, y, z=LEVEL):
    """What a tile paints as water, in LV95, also beyond the tile's edge as far as it knows it; None: nothing."""
    features, extent = layer(data, "water")
    features = [(k, [r for r in rings if len(r) > 2], c) for k, rings, c in features if k == 3]
    if not features:
        return None
    lat = lonlat(z, x, y, extent, [(extent / 2, extent / 2)])[1][0]
    metre = extent * 2**z / (40_075_016.7 * math.cos(math.radians(lat)))
    pins, some = held(features, extent), []
    for _, rings, name in features:
        if name in LEFT_OUT:
            continue
        area = None
        for r in rings:
            q = bent(r, metre, pins)
            if len(q) < 3:
                continue
            way = sum(a[0] * b[1] - b[0] * a[1] for a, b in zip(r, r[1:] + r[:1]))
            e = Polygon(np.column_stack(metres(*lonlat(z, x, y, extent, q)))).buffer(0)
            area = e if area is None else area.union(e) if way > 0 else area.difference(e)
        if area is not None and not area.is_empty:
            some.append(area)
    if not some:
        return None
    # (the seam between two areas is no shore)
    return (
        unary_union([s.buffer(0.08, join_style=2) for s in some]).buffer(-0.08, join_style=2)
        if len(some) > 1
        else some[0]
    )


def corners(x, y, z=LEVEL):
    return np.column_stack(metres(*lonlat(z, x, y, 1, [(0, 0), (1, 0), (1, 1), (0, 1)])))


def shores(water, x, y, z=LEVEL):
    """The edges of the water on a tile, the land on the right; lines of LV95."""
    cell, out = Polygon(corners(x, y, z)), []
    for a in getattr(water, "geoms", [water]):
        if a.geom_type != "Polygon" or a.area < 20:
            continue
        a = orient(a)
        for r in (a.exterior, *a.interiors):
            p = np.array(r.coords)
            if cell.covers(r):
                out.append(p)
                continue
            # (cut by hand: the direction has to stay)
            cut = LineString(p).intersection(cell.buffer(-1e-3))
            lines = [g for g in getattr(cut, "geoms", [cut]) if g.geom_type == "LineString" and g.length > 0.05]
            if not lines:
                continue
            merged = linemerge(lines) if len(lines) > 1 else lines[0]
            for g in getattr(merged, "geoms", [merged]):
                q = np.array(g.coords)
                # (the longest step tells the side the water is on)
                d = np.diff(q, axis=0)
                k = int(np.hypot(*d.T).argmax())
                m, long = (q[k] + q[k + 1]) / 2, math.hypot(*d[k])
                side = np.array([-d[k][1], d[k][0]]) / long * min(0.2, long)
                left, right = contains_xy(a, *(m + side)), contains_xy(a, *(m - side))
                if left == right:
                    continue
                out.append(q if left else q[::-1])
    return out


def joined(lines, near=1.0):
    """Lines that end at a tile's edge go on in the next one's: so a quay has no end there."""
    from scipy.spatial import cKDTree

    lines = [np.asarray(l) for l in lines]
    closed = [math.hypot(*(l[0] - l[-1])) < 1e-6 for l in lines]
    open_ = [i for i, c in enumerate(closed) if not c]
    if not open_:
        return lines
    starts = cKDTree([lines[i][0] for i in open_])
    after, before = {}, {}
    pairs = sorted(
        (d, i, open_[j])
        for i in open_
        for j, d in [
            (j, math.hypot(*(lines[open_[j]][0] - lines[i][-1]))) for j in starts.query_ball_point(lines[i][-1], near)
        ]
    )
    for _, i, j in pairs:
        if i in after or j in before:
            continue
        after[i], before[j] = j, i
    out, seen = [l for l, c in zip(lines, closed) if c], set()
    for i in [i for i in open_ if i not in before] + open_:
        if i in seen:
            continue
        parts, k = [], i
        while k is not None and k not in seen:
            seen.add(k)
            l = lines[k]
            if parts:
                parts[-1][-1] = (parts[-1][-1] + l[0]) / 2
                l = l[1:]
            if len(l):
                parts.append(l.copy())
            k = after.get(k)
        p = np.concatenate(parts)
        if k == i:
            p = np.concatenate([p, p[:1]])
        out.append(p)
    return out
