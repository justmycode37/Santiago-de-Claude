"""Shared utilities for Python data-build tools under tools/."""
import functools
import gzip
import hashlib
import io
import json
import math
import os
import re
import struct
import sys
import tempfile
import time
import unicodedata
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CACHE = os.path.join(ROOT, 'tools', 'cache')
PROFILE_URL = 'https://api3.geo.admin.ch/rest/services/profile.json'


def atomic_write(path, data, binary=False):
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    tmp = f'{path}.{os.getpid()}.tmp'
    if binary:
        with open(tmp, 'wb') as f:
            f.write(data)
    else:
        with open(tmp, 'w', encoding='utf-8', newline='\n') as f:
            f.write(data)
    os.replace(tmp, path)


def read_js(path):
    """Read a `window.X[key] = {...};` file -> (prefix_up_to_obj, parsed_obj)."""
    with open(path, encoding='utf-8') as f:
        txt = f.read()
    i = txt.index('] = ') + 4
    return txt[:i], json.loads(txt[i:].rstrip().rstrip(';'))


def write_js(path, head, obj):
    body = head + json.dumps(obj, ensure_ascii=False, separators=(',', ':')) + ';\n'
    atomic_write(path, body)


def http_get(url, ua='transit-map-builder', timeout=60, retries=3, gzip_ok=False, data=None, allow_404=False):
    headers = {'User-Agent': ua}
    if gzip_ok:
        headers['Accept-Encoding'] = 'gzip'
    for attempt in range(retries):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, data=data, headers=headers), timeout=timeout) as r:
                raw = r.read()
            return gzip.decompress(raw) if raw[:2] == b'\x1f\x8b' else raw
        except urllib.error.HTTPError as e:
            if allow_404 and e.code in (403, 404):
                return b''
            if attempt == retries - 1 or e.code in (400, 401, 403, 404, 410):
                raise
        except OSError:
            if attempt == retries - 1:
                raise
        time.sleep(min(30, 2 ** attempt))


def dist_m(a, b):
    k = math.cos(math.radians((a[1] + b[1]) / 2))
    return math.hypot((a[0] - b[0]) * k, a[1] - b[1]) * 111_195


def length_m(c):
    return sum(dist_m(c[i], c[i + 1]) for i in range(len(c) - 1))


def local_proj(lon0, lat0):
    kx = 111320 * math.cos(math.radians(lat0))
    return kx, 110540


def duration_s(v):
    """Parse aerialway:duration in minutes: '6', '6.5', '5:10', '5-6'."""
    v = (v or '').strip()
    try:
        if re.fullmatch(r'\d+:\d\d', v):
            m, s = v.split(':')
            return int(m) * 60 + int(s)
        if re.fullmatch(r'\d+(\.\d+)?\s*-\s*\d+(\.\d+)?', v):
            a, b = re.split(r'\s*-\s*', v)
            return round((float(a) + float(b)) * 30)
        return round(float(v) * 60) if v else None
    except ValueError:
        return None


def slug(name, default='area'):
    plain = unicodedata.normalize('NFKD', name.lower()).encode('ascii', 'ignore').decode()
    return re.sub(r'[^a-z0-9]+', '-', plain).strip('-') or default


def inside_ring(p, ring):
    """Ray casting: point p in polygon ring."""
    x, y, j, yes = p[0], p[1], len(ring) - 1, False
    for i, (xi, yi) in enumerate(ring):
        xj, yj = ring[j]
        if (yi > y) != (yj > y) and x < (xj - xi) * (y - yi) / (yj - yi) + xi:
            yes = not yes
        j = i
    return yes


def lv95(p):
    """swisstopo approximate WGS84 -> LV95 string key (~1 m)."""
    a, l = (p[1] * 3600 - 169028.66) / 10000, (p[0] * 3600 - 26782.5) / 10000
    e = 2600072.37 + 211455.93 * l - 10938.51 * l * a - 0.36 * l * a * a - 44.54 * l ** 3
    n = 1200147.07 + 308807.95 * a + 3745.25 * l * l + 76.63 * a * a - 194.56 * l * l * a + 119.79 * a ** 3
    return f'{e:.1f},{n:.1f}'


def dedup_places(places, buildings, same_m=10):
    rings = {}
    for b, ring in buildings:
        rings.setdefault((b['n'], b['k']), []).append(ring)
    kept = [p for p in places if not any(
        inside_ring(p['c'], ring) or min(dist_m(p['c'], q) for q in ring) <= same_m
        for ring in rings.get((p['n'], p['k']), ()))]
    return kept + [b for b, _ in buildings]


def resort_shares(pts, resorts):
    """[(share, name)] descending for landuse=winter_sports polygons holding pts."""
    xs, ys = [p[0] for p in pts], [p[1] for p in pts]
    box = [min(xs), min(ys), max(xs), max(ys)]
    sample = pts[::max(1, len(pts) // 400)]
    by_name = {}
    for name, b, rings in resorts:
        if b[0] > box[2] or b[2] < box[0] or b[1] > box[3] or b[3] < box[1]:
            continue
        share = sum(any(inside_ring(p, ring) for ring in rings)
                    for p in sample if b[0] <= p[0] <= b[2] and b[1] <= p[1] <= b[3]) / len(sample)
        by_name[name] = by_name.get(name, 0) + share
    return sorted(((v, k) for k, v in by_name.items() if v), reverse=True)


def swisstopo_heights(points, cache_path, ua='transit-map-builder', max_requests=None, outside_share=None):
    """Fetch & cache terrain heights (m) from swisstopo profile.json in chunks of 1000 LV95 points."""
    try:
        with open(cache_path, encoding='utf-8') as f:
            have = json.load(f)
    except (OSError, ValueError):
        have = {}
    want = sorted({lv95(p) for p in points} - have.keys())
    reqs = (len(want) + 999) // 1000
    if max_requests is not None and reqs > max_requests:
        sys.exit(f'{len(want)} heights to ask for ({reqs} requests, limit {max_requests})')
    done = got = 0
    try:
        for i in range(0, len(want), 1000):
            chunk = [[float(v) for v in k.split(',')] for k in want[i:i + 1000]]
            if len(chunk) == 1:
                chunk.append([chunk[0][0] + 1, chunk[0][1]])
            geom = json.dumps({'type': 'LineString', 'coordinates': chunk}, separators=(',', ':'))
            body = urllib.parse.urlencode({'geom': geom, 'sr': '2056', 'nb_points': '2', 'distinct_points': 'true'}).encode()
            rows = json.loads(http_get(PROFILE_URL, ua=ua, timeout=90, retries=3, data=body))
            for row in rows:
                alt = row['alts'].get('DTM2') or row['alts'].get('COMB')
                have[f"{row['easting']:.1f},{row['northing']:.1f}"] = alt
                got += alt is not None
            done = min(len(want), i + 1000)
            time.sleep(0.5)
    except Exception as e:
        if outside_share is not None:
            raise
        print(f'terrain heights: {e}; {len(want) - done} points without', file=sys.stderr)
    if done:
        atomic_write(cache_path, json.dumps(have))
    if outside_share is not None and want and (len(want) - got) / len(want) > outside_share:
        sys.exit(f'terrain heights: {len(want) - got} of {len(want)} missing (limit {outside_share:.1%})')
    return have, reqs


def lift_onward(a, b):
    (ax, ay), (bx, by) = ((l['c'][-1][0] - l['c'][0][0], l['c'][-1][1] - l['c'][0][1]) for l in (a, b))
    return (a is not b and a['c'][-1] == b['c'][0]
            and ax * bx * math.cos(math.radians(a['c'][0][1])) ** 2 + ay * by > 0)


def chain_lifts(lifts, stub_m=50):
    """Link multi-way lifts end to end, split shared ride times by length, and mark continuations 'j'."""
    def goes_on(a, b):
        return lift_onward(a, b) and (
            ('s' in a and a.get('s') == b.get('s'))
            or any('s' not in x and length_m(x['c']) < stub_m for x in (a, b)))

    starts, after = {}, {}
    for l in lifts:
        starts.setdefault((l['n'], l['k'], *l['c'][0]), []).append(l)
    taken = set()
    for a in lifts:
        b = next((b for b in starts.get((a['n'], a['k'], *a['c'][-1]), ()) if id(b) not in taken and goes_on(a, b)), None)
        if b:
            after[id(a)] = b
            taken.add(id(b))

    def share(chain):
        same = [l for l in chain if 's' in l]
        total = sum(length_m(l['c']) for l in same)
        for l in same:
            l['s'] = max(1, round(l['s'] * length_m(l['c']) / total))

    n = 0
    for l in (l for l in lifts if id(l) not in taken and id(l) in after):
        chain = [l]
        while id(l) in after:
            l = after[id(l)]
            t = next((x['s'] for x in chain if 's' in x), None)
            if 's' in l and t is not None and l['s'] != t:
                share(chain)
                chain = [l]
            else:
                l['j'] = 1
                chain.append(l)
                n += 1
        share(chain)
    return n


def polys_of(g):
    if g.is_empty:
        return []
    if g.geom_type == 'Polygon':
        return [g]
    return [x for x in getattr(g, 'geoms', []) if x.geom_type == 'Polygon']


def lines_of(g):
    from shapely.geometry import LineString
    if g.is_empty:
        return []
    if g.geom_type in ('LineString', 'LinearRing'):
        return [LineString(g.coords)]
    out = []
    for x in getattr(g, 'geoms', []):
        if x.geom_type in ('LineString', 'LinearRing'):
            out.append(LineString(x.coords))
        elif x.geom_type == 'MultiLineString':
            out.extend(x.geoms)
    return out


def rnd2(pts, z=None):
    if z is None:
        return [[round(p[0], 2), round(p[1], 2)] for p in pts]
    rz = round(z, 2)
    return [[round(p[0], 2), round(p[1], 2), rz] for p in pts]


class TileFetch:
    """Thread-safe disk-cached fetcher for swisstopo 3D Tilesets and b3dm tiles."""
    def __init__(self, cache, base, refresh_root=False):
        self.cache, self.base, self.refresh_root = cache, base, refresh_root
        os.makedirs(cache, exist_ok=True)

    @functools.lru_cache(maxsize=16)
    def tileset(self, url):
        return json.loads(self(url))['root']

    def __call__(self, url):
        name = Path(self.cache) / (hashlib.sha1(url.encode()).hexdigest()[:20] + os.path.splitext(url)[1])
        use_cache = not (self.refresh_root and url == self.base + 'tileset.json')
        for attempt in range(5 if use_cache else 0):
            try:
                if name.exists():
                    return name.read_bytes()
                break
            except PermissionError:
                time.sleep(0.05 * (attempt + 1))
        data = http_get(url, retries=4, allow_404=self.refresh_root)
        with tempfile.NamedTemporaryFile(dir=self.cache, delete=False) as f:
            f.write(data)
        try:
            os.replace(f.name, name)
        except PermissionError:
            os.unlink(f.name)
            if not name.exists():
                raise
        return data


def tile_leaves(fetch, base, region):
    """Return content b3dm tile URLs intersecting region (w, s, e, n in radians)."""
    w, s, e, n = region
    found, seen = [], set()

    def walk(node, root):
        r = node.get('boundingVolume', {}).get('region')
        if r and (r[2] < w or r[0] > e or r[3] < s or r[1] > n):
            return
        c = node.get('content')
        if c:
            url = root + c['uri']
            if c['uri'].endswith('.json'):
                walk(fetch.tileset(url), url.rsplit('/', 1)[0] + '/')
            elif url not in seen:
                seen.add(url)
                found.append(url)
        for ch in node.get('children', []):
            walk(ch, root)

    walk(fetch.tileset(base + 'tileset.json'), base)
    return found


def quat_mat(q):
    import numpy as np
    x, y, z, w = q
    return np.array([[1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)],
                     [2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)],
                     [2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)]])


def ecef_to_geodetic(p):
    import numpy as np
    a, f = 6378137.0, 1 / 298.257223563
    e2 = f * (2 - f)
    b = a * (1 - f)
    ep2 = (a * a - b * b) / (b * b)
    x, y, z = p[:, 0], p[:, 1], p[:, 2]
    r = np.hypot(x, y)
    th = np.arctan2(z * a, r * b)
    lat = np.arctan2(z + ep2 * b * np.sin(th) ** 3, r - e2 * a * np.cos(th) ** 3)
    h = r / np.cos(lat) - a / np.sqrt(1 - e2 * np.sin(lat) ** 2)
    return np.degrees(np.arctan2(y, x)), np.degrees(lat), h


def decode_b3dm(data):
    """Yield (bt, node_mesh, bid, ecef_pts, faces) for each Draco-compressed primitive batch in a b3dm tile."""
    if not data:
        return
    import DracoPy
    import numpy as np
    ftj, ftb, btj, btb = struct.unpack('<4I', data[12:28])
    ft = json.loads(data[28:28 + ftj])
    bt = json.loads(data[28 + ftj + ftb:28 + ftj + ftb + btj]) if btj else {}
    glb = data[28 + ftj + ftb + btj + btb:]
    jl = struct.unpack('<I', glb[12:16])[0]
    gj = json.loads(glb[20:20 + jl])
    binary = glb[20 + jl + 8:]
    rtc = np.array(ft.get('RTC_CENTER', [0, 0, 0]))
    for node in gj.get('nodes', []):
        if 'mesh' not in node:
            continue
        rot = quat_mat(node.get('rotation', [0, 0, 0, 1]))
        t = np.array(node.get('translation', [0, 0, 0]))
        sc = np.array(node.get('scale', [1, 1, 1]))
        for prim in gj['meshes'][node['mesh']]['primitives']:
            ext = prim.get('extensions', {}).get('KHR_draco_mesh_compression')
            if not ext:
                continue
            bv = gj['bufferViews'][ext['bufferView']]
            off = bv.get('byteOffset', 0)
            m = DracoPy.decode(binary[off:off + bv['byteLength']])
            p = np.asarray(m.points, dtype=float).reshape(-1, 3)
            f = np.asarray(m.faces, dtype=np.int64).reshape(-1, 3)
            bid_attr = ext['attributes'].get('_BATCHID')
            ids = next((np.rint(np.asarray(a['data']).reshape(-1)).astype(int)
                        for a in m.attributes if a['unique_id'] == bid_attr), np.zeros(len(p), int))
            p = (rot @ (p * sc).T).T + t
            p = np.stack([p[:, 0], -p[:, 2], p[:, 1]], axis=1) + rtc
            for bid in np.unique(ids[f[:, 0]]):
                ff = f[ids[f[:, 0]] == bid]
                used = np.unique(ff)
                remap = np.full(len(p), -1)
                remap[used] = np.arange(len(used))
                yield bt, node['mesh'], int(bid), p[used], remap[ff]


def to_webp(data, max_width=None, crop_wh=None, quality=80):
    from PIL import Image, ImageOps
    im = ImageOps.exif_transpose(Image.open(io.BytesIO(data)))
    if crop_wh:
        w, h = crop_wh
        im = im.convert('RGB')
        s = max(w / im.width, h / im.height)
        im = im.resize((max(w, round(im.width * s)), max(h, round(im.height * s))), Image.Resampling.LANCZOS)
        left, top = (im.width - w) // 2, (im.height - h) // 2
        im = im.crop((left, top, left + w, top + h))
    else:
        im = im.convert('RGBA' if im.mode in ('RGBA', 'LA', 'P') else 'RGB')
        if max_width and im.width > max_width:
            im = im.resize((max_width, round(im.height * max_width / im.width)), Image.Resampling.LANCZOS)
    out = io.BytesIO()
    im.save(out, 'WEBP', quality=quality, method=6)
    return out.getvalue()
