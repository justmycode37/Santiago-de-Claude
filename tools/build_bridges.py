"""Every bridge's real deck in Switzerland, for the tilted map's 3D bridges (src/app/bridge-3d.ts, docs/map-terrain.md).

From swisstopo's swissTLM3D as published in 3D Tiles (ch.swisstopo.swisstlm3d.3d: every bridge of the roads, paths and
railways is a 1 m deck slab along its swissTLM3D 3D line; the tilesets are walked by region and the tiles decoded,
glTF with Draco, as tools/build_station_exteriors.py does): each bridge's centre line on top of its deck, with its
height. From OpenStreetMap (the Geofabrik extract, as tools/osm_pbf.py finds it): how it is built, the
bridge:structure of the OSM bridge way running along it or of the man_made=bridge outline round it.

Kept: KUNSTBAUTE 200 (bridge), 300 (bridge with a gallery), 450 and 500 (footbridges and walkways, covered bridges
such as the Kapellbrücke); left out: 800 (roads on dams and weirs) and the cableways (no KUNSTBAUTE).

    bridges/index.json        {"built", "attribution", "z": 12, "tiles": ["x-y", ...]}: the z12 tiles with a file
    bridges/12-<x>-<y>.json   {"bridges": [{"i", "c", "s", "p"}]}: every bridge whose bounding box touches the tile

i: the swissTLM3D OBJECTID; a railway's is negative (the roads and railways are numbered apart, 1240 numbers are both)
c: rail | road | other
s: arch | beam | truss | suspension | cable-stayed, left out when OSM does not say
p: the centre line on top of the deck: the first point as lon·1e6, lat·1e6, h·10 (h: metres above the WGS84
   ellipsoid as the tiles give it, which is in fact about the height above the sea: the Pont du Mont-Blanc's deck is
   at 375.4, the lake at 372), whole numbers; every further point as the change of those three from the point before

Needs DracoPy, numpy and pyosmium. Downloads are kept in --cache, so a second run is offline. Examples:

    python tools/build_bridges.py --cache ~/.cache/swisstlm3d-tiles
    python tools/build_bridges.py --box 9.66,46.67,9.69,46.69      # the Landwasser Viaduct
"""
import argparse, datetime, functools, hashlib, json, math, os, struct, sys, tempfile, urllib.request
from collections import Counter, defaultdict
from pathlib import Path
import numpy as np
import DracoPy

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, 'bridges')
BASE = 'https://3d.geo.admin.ch/ch.swisstopo.swisstlm3d.3d/v1/'
ATTRIBUTION = ['© swisstopo (swissTLM3D)', '© OpenStreetMap contributors']
KEEP = {200, 300, 450, 500}  # KUNSTBAUTE: the bridges
CLASSES = ('rail', 'road', 'other')


# ---------------------------------------------------------------- 3D Tiles (as tools/build_station_exteriors.py)

class Fetch:
    def __init__(self, cache):
        self.cache = cache
        os.makedirs(cache, exist_ok=True)

    @functools.lru_cache(maxsize=16)
    def tileset(self, url):
        return json.loads(self(url))['root']

    def __call__(self, url):
        name = Path(self.cache) / (hashlib.sha1(url.encode()).hexdigest()[:20] + os.path.splitext(url)[1])
        if name.exists():
            return name.read_bytes()
        with urllib.request.urlopen(urllib.request.Request(url, headers={'User-Agent': 'transit-map-builder'}), timeout=60) as response:
            data = response.read()
        with tempfile.NamedTemporaryFile(dir=self.cache, delete=False) as f:
            f.write(data)
        os.replace(f.name, name)
        return data


def leaves(fetch, region):
    """The content tiles (b3dm) whose region meets `region` (west, south, east, north, radians)."""
    w, s, e, n = region
    found = []

    def walk(node, base):
        r = node.get('boundingVolume', {}).get('region')
        if r and (r[2] < w or r[0] > e or r[3] < s or r[1] > n): return
        c = node.get('content')
        if c:
            url = base + c['uri']
            if c['uri'].endswith('.json'):
                walk(fetch.tileset(url), url.rsplit('/', 1)[0] + '/')
            elif url not in found:
                found.append(url)
        for ch in node.get('children', []): walk(ch, base)

    walk(fetch.tileset(BASE + 'tileset.json'), BASE)
    return found


def quat(q):
    x, y, z, w = q
    return np.array([[1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)],
                     [2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)],
                     [2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)]])


def geodetic(p):
    """ECEF (n×3) → longitude, latitude (degrees), height over the WGS84 ellipsoid (m)."""
    a, f = 6378137.0, 1 / 298.257223563
    e2 = f * (2 - f); b = a * (1 - f); ep2 = (a * a - b * b) / (b * b)
    x, y, z = p[:, 0], p[:, 1], p[:, 2]
    lon = np.arctan2(y, x)
    r = np.hypot(x, y)
    th = np.arctan2(z * a, r * b)
    lat = np.arctan2(z + ep2 * b * np.sin(th) ** 3, r - e2 * a * np.cos(th) ** 3)
    n = a / np.sqrt(1 - e2 * np.sin(lat) ** 2)
    h = r / np.cos(lat) - n
    return np.degrees(lon), np.degrees(lat), h


def features(data):
    """A b3dm tile's features: [{attrs, lonlath (n×3), faces (m×3), mesh}], one per batch id and glTF mesh. The batch
    table's columns are aligned by batch id; a shorter column lacks its trailing ids (None)."""
    ftj, ftb, btj, btb = struct.unpack('<4I', data[12:28])
    ft = json.loads(data[28:28 + ftj])
    bt = json.loads(data[28 + ftj + ftb:28 + ftj + ftb + btj]) if btj else {}
    glb = data[28 + ftj + ftb + btj + btb:]
    jl = struct.unpack('<I', glb[12:16])[0]
    gj = json.loads(glb[20:20 + jl])
    binary = glb[20 + jl + 8:]
    rtc = np.array(ft.get('RTC_CENTER', [0, 0, 0]))
    attrs = lambda i: {k: v[i] for k, v in bt.items() if isinstance(v, list) and i < len(v) and v[i] is not None}
    out = []
    for node in gj.get('nodes', []):
        if 'mesh' not in node: continue
        rot = quat(node.get('rotation', [0, 0, 0, 1]))
        t = np.array(node.get('translation', [0, 0, 0])); sc = np.array(node.get('scale', [1, 1, 1]))
        for prim in gj['meshes'][node['mesh']]['primitives']:
            ext = prim.get('extensions', {}).get('KHR_draco_mesh_compression')
            if not ext: continue
            bv = gj['bufferViews'][ext['bufferView']]
            m = DracoPy.decode(binary[bv.get('byteOffset', 0):bv.get('byteOffset', 0) + bv['byteLength']])
            p = np.asarray(m.points, dtype=float).reshape(-1, 3)
            f = np.asarray(m.faces, dtype=np.int64).reshape(-1, 3)
            bid_attr = ext['attributes'].get('_BATCHID')
            ids = next((np.rint(np.asarray(a['data']).reshape(-1)).astype(int) for a in m.attributes if a['unique_id'] == bid_attr), np.zeros(len(p), int))
            p = (rot @ (p * sc).T).T + t
            p = np.stack([p[:, 0], -p[:, 2], p[:, 1]], axis=1) + rtc  # glTF is y-up; the tile's frame is z-up
            llh = np.stack(geodetic(p), axis=1)
            for bid in np.unique(ids[f[:, 0]]):
                ff = f[ids[f[:, 0]] == bid]
                used = np.unique(ff)
                remap = np.full(len(p), -1); remap[used] = np.arange(len(used))
                out.append({'attrs': attrs(int(bid)), 'lonlath': llh[used], 'faces': remap[ff], 'mesh': node['mesh']})
    return out


# ---------------------------------------------------------------- the deck's centre line

def weld_xy(xyz, tol=0.01):
    """Cluster ids of points closer than `tol` in plan (a slab's top corner and the one 1 m under it are one)."""
    n = len(xyz)
    label = np.arange(n)
    order = np.argsort(xyz[:, 0], kind='stable')
    xs = xyz[order]
    pairs = []
    for k in range(1, n):
        near = (np.abs(xs[k:, 0] - xs[:-k, 0]) < tol)
        if not near.any(): break
        near &= np.abs(xs[k:, 1] - xs[:-k, 1]) < tol
        i = np.nonzero(near)[0]
        pairs.append(np.stack([order[i], order[i + k]], axis=1))
    if pairs:
        pairs = np.concatenate(pairs)
        while True:  # propagate the smallest label along the pairs
            m = np.minimum(label[pairs[:, 0]], label[pairs[:, 1]])
            new = label.copy()
            np.minimum.at(new, pairs[:, 0], m); np.minimum.at(new, pairs[:, 1], m)
            new = new[new]
            if np.array_equal(new, label): break
            label = new
    return np.unique(label, return_inverse=True)[1]


def top_surface(xyz, faces):
    """The slab's top: plan-welded points (z: the top corner's) and the triangles whose corners are all top corners
    (the bottom is triangulated on its own, the walls join the two)."""
    ids = weld_xy(xyz)
    k = ids.max() + 1
    zmax = np.full(k, -np.inf); np.maximum.at(zmax, ids, xyz[:, 2])
    zmin = np.full(k, np.inf); np.minimum.at(zmin, ids, xyz[:, 2])
    upper = (xyz[:, 2] > zmax[ids] - 0.2) | (zmax[ids] - zmin[ids] < 0.3)
    cnt = np.bincount(ids)
    pts = np.stack([np.bincount(ids, xyz[:, 0]) / cnt, np.bincount(ids, xyz[:, 1]) / cnt, zmax], axis=1)
    f = faces[upper[faces].all(axis=1)]
    f = ids[f]
    a, b, c = pts[f[:, 0], :2], pts[f[:, 1], :2], pts[f[:, 2], :2]
    area = (b[:, 0] - a[:, 0]) * (c[:, 1] - a[:, 1]) - (b[:, 1] - a[:, 1]) * (c[:, 0] - a[:, 0])
    f = f[np.abs(area) > 1e-6]
    return pts, np.unique(np.sort(f, axis=1), axis=0)


def outline(faces):
    """The longest closed loop of edges used by one triangle only (vertex indices, in order)."""
    e = np.sort(np.concatenate([faces[:, [0, 1]], faces[:, [1, 2]], faces[:, [2, 0]]]), axis=1)
    u, n = np.unique(e, axis=0, return_counts=True)
    nxt = defaultdict(list)
    for a, b in u[n == 1]:
        nxt[a].append(b); nxt[b].append(a)
    seen, best = set(), []
    for start in nxt:
        if start in seen: continue
        loop, prev, cur = [start], None, start
        seen.add(start)
        while True:
            options = [v for v in nxt[cur] if v != prev]
            if not options: break
            prev, cur = cur, options[0]
            if cur == start or cur in seen: break
            loop.append(cur); seen.add(cur)
        if len(loop) > len(best): best = loop
    return best


def nearest_on(p, line):
    """The point of polyline `line` (n×3) nearest `p` in plan, with its height interpolated."""
    a, b = line[:-1], line[1:]
    d = b[:, :2] - a[:, :2]
    t = np.clip(np.einsum('ij,ij->i', p[:2] - a[:, :2], d) / np.maximum(np.einsum('ij,ij->i', d, d), 1e-12), 0, 1)
    q = a + t[:, None] * (b - a)
    return q[np.argmin(np.hypot(q[:, 0] - p[0], q[:, 1] - p[1]))]


def centre_line(pts, loop, width=None):
    """The centre of a deck's top from its outline: two sides between two end caps. The caps are the straight runs of
    the outline that turn about square at both ends, about `width` long (estimated from the outline if not given).
    Each point of one side is paired with the nearest point of the other; their middles, in order, are the line."""
    ring = pts[loop]
    xy = ring[:, :2]
    if ((np.roll(xy[:, 0], -1) - xy[:, 0]) * (np.roll(xy[:, 1], -1) + xy[:, 1])).sum() > 0:  # clockwise: turn it
        ring, xy = ring[::-1], xy[::-1]
    seg = np.roll(xy, -1, axis=0) - xy
    seglen = np.hypot(seg[:, 0], seg[:, 1])
    keep = seglen > 1e-4
    ring, xy, seg, seglen = ring[keep], xy[keep], seg[keep], seglen[keep]
    n = len(ring)
    if n < 4: return None
    head = np.arctan2(seg[:, 1], seg[:, 0])
    turn = (head - np.roll(head, 1) + np.pi) % (2 * np.pi) - np.pi  # at vertex i, from segment i-1 to i; left > 0
    if width is None:
        area = 0.5 * np.abs((xy[:, 0] * np.roll(xy[:, 1], -1) - np.roll(xy[:, 0], -1) * xy[:, 1]).sum())
        perim = seglen.sum()
        width = (perim - math.sqrt(max(perim * perim - 16 * area, 0))) / 4  # a rectangle's short side
    # straight runs: break the ring where it turns more than 20°
    breaks = np.nonzero(np.abs(turn) > math.radians(20))[0]
    if len(breaks) < 4: return None
    best = None
    runs = []
    for k, i in enumerate(breaks):
        j = breaks[(k + 1) % len(breaks)]
        length = (seglen[i:j].sum() if j > i else seglen[i:].sum() + seglen[:j].sum())
        square = turn[i] > math.radians(50) and turn[j] > math.radians(50)
        runs.append((i, j, length, square))
    m = len(runs)
    for a in range(m):
        for b in range(a + 2, m):
            if a == 0 and b == m - 1: continue  # neighbours round the ring
            ra, rb = runs[a], runs[b]
            if not (ra[3] and rb[3]): continue
            score = abs(ra[2] - width) + abs(rb[2] - width)
            if best is None or score < best[0]: best = (score, ra, rb)
    if best is None: return None
    _, (a0, a1, la, _), (b0, b1, lb, _) = best
    if max(la, lb) > 2.5 * width + 2: return None
    side = lambda i, j: ring[i:j + 1] if j >= i else np.concatenate([ring[i:], ring[:j + 1]])
    one = side(a1, b0)          # from cap a to cap b
    other = side(b1, a0)[::-1]  # the other side, also from cap a to cap b
    if len(one) < 2 or len(other) < 2: return None
    mids = [(p + nearest_on(p, other)) / 2 for p in one]
    return np.array(mids)


def along_axis(pts):
    """Fallback for an outline that is not two sides and two caps (a short bent path whose joins overlap): the top's
    points in bins along their main axis, each bin's mean. Good for a bridge that does not bend much."""
    c = pts[:, :2].mean(axis=0)
    u = np.linalg.svd(pts[:, :2] - c, full_matrices=False)[2][0]
    t = (pts[:, :2] - c) @ u
    n = max(2, min(20, int((t.max() - t.min()) / 3) + 1))
    edges = np.linspace(t.min(), t.max() + 1e-9, n + 1)
    k = np.digitize(t, edges) - 1
    out = [pts[k == i].mean(axis=0) for i in range(n) if (k == i).any()]
    # the ends: the bins' line carried out to the extremes
    out[0] = out[0] + (t.min() - (out[0][:2] - c) @ u) * np.array([u[0], u[1], 0])
    out[-1] = out[-1] + (t.max() - (out[-1][:2] - c) @ u) * np.array([u[0], u[1], 0])
    return np.array(out)


def plan_length(line):
    return float(np.hypot(*np.diff(line[:, :2], axis=0).T).sum())


def trim(line, d):
    """`line` shortened by `d` metres (plan) at each end (the rail slabs run on past the line's ends by their half width)."""
    if d <= 0: return line
    d = min(d, plan_length(line) / 4)  # (a bridge shorter than its run-on: its middle half, not one end cut)
    for _ in range(2):
        seg = np.hypot(*np.diff(line[:, :2], axis=0).T)
        cum = np.concatenate([[0], np.cumsum(seg)])
        i = np.searchsorted(cum, d, side='right')  # first point past d
        if i >= len(line): return line
        f = (d - cum[i - 1]) / max(seg[i - 1], 1e-9)
        line = np.concatenate([[line[i - 1] + f * (line[i] - line[i - 1])], line[i:]])[::-1]
    return line


def simplify(line, tol=0.1, ztol=0.05, gap=1.0):
    """Douglas-Peucker in plan and height, then no point within `gap` m of the one before (the ends stay)."""
    keep = np.zeros(len(line), bool); keep[[0, -1]] = True
    stack = [(0, len(line) - 1)]
    while stack:
        i, j = stack.pop()
        if j <= i + 1: continue
        a, b, p = line[i], line[j], line[i + 1:j]
        d = b - a
        L2 = max(d[0] * d[0] + d[1] * d[1], 1e-12)
        t = np.clip(((p[:, 0] - a[0]) * d[0] + (p[:, 1] - a[1]) * d[1]) / L2, 0, 1)
        q = a + t[:, None] * d
        err = np.maximum(np.hypot(p[:, 0] - q[:, 0], p[:, 1] - q[:, 1]) / tol, np.abs(p[:, 2] - q[:, 2]) / ztol)
        k = int(np.argmax(err))
        if err[k] > 1:
            keep[i + 1 + k] = True
            stack += [(i, i + 1 + k), (i + 1 + k, j)]
    out = [line[0]]
    for p in line[keep][1:-1]:
        if math.hypot(*(p[:2] - out[-1][:2])) >= gap: out.append(p)
    if len(out) > 1 and math.hypot(*(line[-1][:2] - out[-1][:2])) < gap: out.pop()
    out.append(line[-1])
    return np.array(out)


def deck_line(lonlath, faces, length=None, width=None, run_on=0.0):
    """A bridge's deck: its centre line on top as lon, lat, height (n×3), from its slab (points as lon, lat, height;
    triangles). The line's length must be about the swissTLM3D line's (`length`, SHAPE_Length) or the outline's (half
    its perimeter less the width: SHAPE_Length is sometimes much shorter than the slab). Its ends are trimmed to
    `length` when the slab runs on less than its width past it, else by `run_on` (the rail slabs run on by their half
    width). Returns (line, how) or (None, why)."""
    lon0, lat0 = lonlath[:, 0].mean(), lonlath[:, 1].mean()
    kx, ky = 111320 * math.cos(math.radians(lat0)), 110540
    xyz = np.stack([(lonlath[:, 0] - lon0) * kx, (lonlath[:, 1] - lat0) * ky, lonlath[:, 2]], axis=1)
    pts, top = top_surface(xyz, faces)
    if len(top) == 0: return None, 'no top'
    loop = outline(top)
    ring = pts[loop + loop[:1], :2]
    expect = [plan_length(ring) / 2 - (width or 0)] + ([length] if length else [])
    ok = lambda line: line is not None and len(line) >= 2 and any(
        abs(plan_length(line) - e) < 0.15 * e + 2 for e in expect)
    line, how = centre_line(pts, loop, width), 'sides'
    if not ok(line):
        line, how = along_axis(pts[np.unique(top)]), 'axis'
        if not ok(line): return None, 'shape'
    excess = (plan_length(line) - length) / 2 if length else 0
    line = trim(line, excess if 0 < excess <= (width or 0) + 0.5 else run_on)
    line = simplify(line)
    return np.stack([lon0 + line[:, 0] / kx, lat0 + line[:, 1] / ky, line[:, 2]], axis=1), how


# ---------------------------------------------------------------- the output

def encode(line):
    """lon, lat, height (n×3) → [lon·1e6, lat·1e6, h·10 of the first point, then each point's change from the one before]."""
    q = np.rint(np.asarray(line) * [1e6, 1e6, 10]).astype(np.int64)
    return [int(v) for v in np.concatenate([q[:1], np.diff(q, axis=0)]).reshape(-1)]


def decode(p):
    return (np.cumsum(np.asarray(p, dtype=np.int64).reshape(-1, 3), axis=0) / [1e6, 1e6, 10]).tolist()


Z = 12


def tile_xy(lon, lat, z=Z):
    n = 2 ** z
    x = int((lon + 180) / 360 * n)
    y = int((1 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2 * n)
    return min(max(x, 0), n - 1), min(max(y, 0), n - 1)


def tiles_of(line):
    """The z12 tiles the line's bounding box touches."""
    x0, y1 = tile_xy(min(p[0] for p in line), min(p[1] for p in line))
    x1, y0 = tile_xy(max(p[0] for p in line), max(p[1] for p in line))
    return [(x, y) for x in range(x0, x1 + 1) for y in range(y0, y1 + 1)]


# ---------------------------------------------------------------- how it is built, from OpenStreetMap

STRUCTURES = {'arch': 'arch', 'humpback': 'arch', 'beam': 'beam', 'box_girder': 'beam', 'girder': 'beam',
              'cantilever': 'beam', 'truss': 'truss', 'suspension': 'suspension', 'simple-suspension': 'suspension',
              'cable-stayed': 'cable-stayed'}


def structure(value):
    """OSM bridge:structure → one of the five, or None (floating, movable, unknown: left out)."""
    return STRUCTURES.get((value or '').split(';')[0].strip().lower())


def osm_structures(pbf):
    """The OSM ways with a bridge:structure the five know: [{s, kind ('rail', 'road', 'area' or None), pts (n×2 lon, lat)}].
    A closed man_made=bridge way is an area (the bridge's outline)."""
    import osmium
    ways = []
    for o in osmium.FileProcessor(pbf, osmium.osm.WAY).with_filter(osmium.filter.KeyFilter('bridge:structure')):
        tags = {t.k: t.v for t in o.tags}
        s = structure(tags['bridge:structure'])
        if not s: continue
        refs = [n.ref for n in o.nodes]
        kind = ('area' if tags.get('man_made') == 'bridge' and len(refs) > 3 and refs[0] == refs[-1] else
                'rail' if 'railway' in tags else 'road' if 'highway' in tags else None)
        ways.append({'s': s, 'kind': kind, 'refs': refs})
    want = {r for w in ways for r in w['refs']}
    loc = {}
    for o in osmium.FileProcessor(pbf, osmium.osm.NODE).with_filter(osmium.filter.IdFilter(want)):
        loc[o.id] = (o.location.lon, o.location.lat)
    out = []
    for w in ways:
        pts = [loc[r] for r in w.pop('refs') if r in loc]
        if len(pts) >= 2: out.append({**w, 'pts': np.array(pts)})
    return out


def sample(line, step=2.0):
    """Points every `step` m along a polyline (n×2, metres), with the direction (unit) of the segment each is on."""
    out, dirs = [], []
    for a, b in zip(line[:-1], line[1:]):
        d = b - a; L = math.hypot(*d)
        if L < 1e-6: continue
        k = max(1, int(math.ceil(L / step)))
        t = (np.arange(k) + 0.5) / k
        out.append(a + t[:, None] * d); dirs.append(np.repeat([d / L], k, axis=0))
    if not out: return np.zeros((0, 2)), np.zeros((0, 2))
    return np.concatenate(out), np.concatenate(dirs)


def near_along(p, dirs, line, dist=8.0, angle=30):
    """Which of the points `p` (with directions `dirs`) lie within `dist` m of polyline `line` on a segment that runs the
    same way (either sense) within `angle` degrees; and how far each is."""
    a, b = line[:-1], line[1:]
    d = b - a
    L2 = np.maximum((d * d).sum(1), 1e-12)
    t = np.clip(((p[:, None, :] - a[None]) * d[None]).sum(2) / L2, 0, 1)
    q = a[None] + t[..., None] * d[None]
    dd = np.hypot(*(p[:, None, :] - q).transpose(2, 0, 1))
    k = dd.argmin(1)
    u = d[k] / np.sqrt(L2[k])[:, None]
    dd = dd[np.arange(len(p)), k]
    return (dd <= dist) & (np.abs((u * dirs).sum(1)) >= math.cos(math.radians(angle))), dd


def inside(p, ring):
    """Points `p` (n×2) inside polygon `ring` (m×2, closed or not): even-odd rule."""
    x, y = p[:, 0][:, None], p[:, 1][:, None]
    a, b = ring[None, :-1], ring[None, 1:]
    cross = ((a[..., 1] > y) != (b[..., 1] > y))
    xi = a[..., 0] + (y - a[..., 1]) * (b[..., 0] - a[..., 0]) / np.where(b[..., 1] == a[..., 1], 1e-12, b[..., 1] - a[..., 1])
    return (cross & (x < xi)).sum(1) % 2 == 1


def match_structure(line, c, ways):
    """The bridge:structure of the OSM way that runs along the bridge's centre line `line` (lon, lat; most of the
    shorter of the two within 8 m, the same way; the nearest of several) or of the man_made=bridge area holding
    most of it; None if none does.
    `ways`: the OSM ways near it (osm_structures). A rail way is not a road bridge's, nor a road way a railway's."""
    lon0, lat0 = line[:, 0].mean(), line[:, 1].mean()
    kx, ky = 111320 * math.cos(math.radians(lat0)), 110540
    m = lambda pts: np.stack([(pts[:, 0] - lon0) * kx, (pts[:, 1] - lat0) * ky], axis=1)
    tlm = m(line[:, :2])
    tp, td = sample(tlm)
    if not len(tp): return None
    best, best_d = None, math.inf
    for w in ways:
        if w['kind'] in ('rail', 'road') and c in ('rail', 'road') and w['kind'] != c: continue
        osm = m(w['pts'])
        if w['kind'] == 'area':
            ok, d = inside(tp, osm), 0.0
        else:
            # the shorter one's points along the other
            op, od = sample(osm)
            if not len(op): continue
            ok, dd = near_along(op, od, tlm) if len(op) <= len(tp) else near_along(tp, td, osm)
            d = float(dd[ok].mean()) if ok.any() else math.inf
        if ok.mean() >= 0.6 and d < best_d: best, best_d = w['s'], d
    return best


# ---------------------------------------------------------------- the whole

def kind(a):
    """rail, road or other from a feature's attributes (the table it comes from shows in which ones it has)."""
    if a.get('VERKEHRSMITTEL') is not None: return 'rail'
    if any(a.get(k) is not None for k in ('BELAGSART', 'KBNUM', 'BEFAHRBARKEIT', 'VERKEHRSBEDEUTUNG')): return 'road'
    return 'other'


def width(a):
    if a.get('HalfBreite') is not None: return 2 * a['HalfBreite']
    w = 2 * ((a.get('HalfBreite_Centre') or 0) + (a.get('HalfBreite_Edge') or 0))
    return w or None


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    ap.add_argument('--cache', default=os.path.join(ROOT, '.cache', 'swisstlm3d-tiles'), help='downloaded tilesets and tiles')
    ap.add_argument('--box', help='only this area: west,south,east,north (degrees)')
    ap.add_argument('--limit', type=int, help='only the first N content tiles (a quick try)')
    ap.add_argument('--pbf', help='the OSM extract (default: as tools/osm_pbf.py finds it)')
    a = ap.parse_args()
    box = [float(v) for v in a.box.split(',')] if a.box else [5.9, 45.8, 10.5, 47.9]
    fetch = Fetch(a.cache)
    urls = leaves(fetch, [math.radians(v) for v in box])
    if a.limit: urls = urls[:a.limit]
    print(f'{len(urls)} tiles', flush=True)
    pieces = defaultdict(list)  # UUID -> its pieces (a road: its middle and its edges; a bridge cut by tiles)
    skipped = Counter()
    for n, url in enumerate(urls):
        for f in features(fetch(url)):
            at = f['attrs']
            if at.get('KUNSTBAUTE') not in KEEP or kind(at) not in CLASSES:
                skipped[(kind(at), at.get('KUNSTBAUTE'), at.get('OBJEKTART'))] += 1
                continue
            pieces[at['UUID']].append(f)
        if n % 200 == 0: print(f'  [{n}/{len(urls)}] {len(pieces)} bridges', flush=True)
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import osm_pbf
    ways = osm_structures(osm_pbf.find_pbf(a.pbf))
    grid = defaultdict(list)  # 0.01° cells -> the OSM ways over them
    for w in ways:
        (x0, y0), (x1, y1) = (np.floor(w['pts'].min(0) * 100).astype(int), np.floor(w['pts'].max(0) * 100).astype(int))
        for x in range(x0, x1 + 1):
            for y in range(y0, y1 + 1): grid[x, y].append(w)
    print(f'{len(ways)} OSM ways and areas with a bridge:structure', flush=True)
    tiles = defaultdict(list)
    count, how = Counter(), Counter()
    ids = {}
    for uuid, fs in pieces.items():
        at = fs[0]['attrs']
        lonlath = np.concatenate([f['lonlath'] for f in fs])
        off = np.cumsum([0] + [len(f['lonlath']) for f in fs])
        faces = np.concatenate([f['faces'] + o for f, o in zip(fs, off)])
        line, why = deck_line(lonlath, faces, at.get('SHAPE_Length'), width(at),
                              width(at) / 2 if at.get('HalfBreite') is not None else 0)
        how[why] += 1
        if line is None: continue
        lo, hi = line[:, :2].min(0), line[:, :2].max(0)
        if hi[0] < box[0] or lo[0] > box[2] or hi[1] < box[1] or lo[1] > box[3]: continue
        c = kind(at)
        glo, ghi = lo - 0.0002, hi + 0.0002  # (the cells within match_structure's 8 m too, across a cell's edge)
        near = {id(w): w for x in range(int(np.floor(glo[0] * 100)), int(np.floor(ghi[0] * 100)) + 1)
                for y in range(int(np.floor(glo[1] * 100)), int(np.floor(ghi[1] * 100)) + 1) for w in grid.get((x, y), [])}
        s = match_structure(line, c, near.values())
        i = -int(at['OBJECTID']) if c == 'rail' else int(at['OBJECTID'])
        if ids.setdefault(i, uuid) != uuid: count['same id'] += 1
        b = {'i': i, 'c': c, **({'s': s} if s else {}), 'p': encode(line)}
        for t in tiles_of(line): tiles[t].append(b)
        count[c] += 1; count['s:' + (s or '-')] += 1; count[c + ' s'] += bool(s)
    os.makedirs(OUT, exist_ok=True)
    for f in os.listdir(OUT):  # an earlier run's
        if f.endswith('.json'): os.remove(os.path.join(OUT, f))
    for (x, y), bs in tiles.items():
        with open(os.path.join(OUT, f'{Z}-{x}-{y}.json'), 'w', encoding='utf8') as f:
            json.dump({'bridges': sorted(bs, key=lambda b: b['i'])}, f, separators=(',', ':'))
    with open(os.path.join(OUT, 'index.json'), 'w', encoding='utf8') as f:
        json.dump({'built': datetime.date.today().isoformat(), 'attribution': ATTRIBUTION, 'z': Z,
                   'tiles': [f'{x}-{y}' for x, y in sorted(tiles)]}, f, separators=(',', ':'))
    sizes = {f: os.path.getsize(os.path.join(OUT, f)) for f in os.listdir(OUT)}
    big = max(sizes, key=sizes.get) if sizes else None
    print(f'{sum(count[c] for c in CLASSES)} bridges in {len(tiles)} tiles: {dict(count)}')
    print(f'centre lines: {dict(how)}')
    print(f'left out: {skipped.most_common(30)}')
    print(f'{sum(sizes.values()) / 1e6:.1f} MB, the largest {big} {sizes.get(big, 0) / 1e3:.0f} kB')


if __name__ == '__main__':
    main()
