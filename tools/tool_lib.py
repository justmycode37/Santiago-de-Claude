"""Shared utilities for Python data-build tools under tools/."""

import functools, gzip, hashlib, io, json, math, os, re, struct, sys, tempfile, time, unicodedata
import urllib.error, urllib.parse, urllib.request
from pathlib import Path

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CACHE, PROFILE_URL = os.path.join(ROOT, 'tools', 'cache'), 'https://api3.geo.admin.ch/rest/services/profile.json'
_REF_PREFIX = re.compile(r'^(gleis|gl\.|kante|quai|voie|binario|steg|perron)\s+', re.I)


def safe_replace(tmp, path, keep_theirs=False):
    for attempt in range(20):
        try:
            os.replace(tmp, path)
            return
        except PermissionError:
            if keep_theirs and os.path.exists(path):
                break
            time.sleep(0.05 * (attempt + 1))
    try:
        os.remove(tmp)
    except OSError:
        pass
    if not (keep_theirs and os.path.exists(path)):
        raise PermissionError(f'could not write {path}')


def atomic_write(path, data, binary=False):
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    tmp = f'{path}.{os.getpid()}.tmp'
    with open(tmp, 'wb' if binary else 'w', **({} if binary else {'encoding': 'utf-8', 'newline': '\n'})) as f:
        f.write(data)
    safe_replace(tmp, path)


def read_js(path):
    """Read `window.X[key] = {...};` -> (prefix, obj)."""
    txt = open(path, encoding='utf-8').read()
    i = txt.index('] = ') + 4
    return txt[:i], json.loads(txt[i:].rstrip().rstrip(';'))


load_js_obj = lambda path: json.JSONDecoder().raw_decode(t := open(path, encoding='utf-8').read(), t.index('{'))[0]
write_js = lambda path, head, obj: atomic_write(
    path, head + json.dumps(obj, ensure_ascii=False, separators=(',', ':')) + ';\n'
)
key_of = lambda ref: (
    m.group(0)
    if (m := re.match(r'\d+', s := _REF_PREFIX.sub('', str(ref).strip()).upper()))
    else re.sub(r'[^0-9A-Z]', '', s)
)
dist_m = lambda a, b: math.hypot((a[0] - b[0]) * math.cos(math.radians((a[1] + b[1]) / 2)), a[1] - b[1]) * 111_195
length_m = lambda c: sum(dist_m(c[i], c[i + 1]) for i in range(len(c) - 1))
local_proj = lambda lon0, lat0: (111320 * math.cos(math.radians(lat0)), 110540)
angle_diff = lambda a, b: abs((a - b + 180) % 360 - 180)
polys_of = lambda g: (
    []
    if g.is_empty
    else ([g] if g.geom_type == 'Polygon' else [x for x in getattr(g, 'geoms', []) if x.geom_type == 'Polygon'])
)
rnd2 = lambda pts, z=None: [[round(p[0], 2), round(p[1], 2), *([] if z is None else [round(z, 2)])] for p in pts]
rename_levels = lambda tags, renames: ';'.join(renames.get(l.strip(), l.strip()) for l in tags['level'].split(';'))


def parse_levels(tags):
    if (v := tags.get('level')) is None:
        return None
    out = set()
    for part in (p.strip() for p in re.split(r'[;,]', v)):
        try:
            if m := re.match(r'^(-?\d+(?:\.\d+)?)\s*-\s*(-?\d+(?:\.\d+)?)$', part):
                a, b = float(m.group(1)), float(m.group(2))
                while a <= b + 1e-9:
                    out.add(a)
                    a += 1
            else:
                out.add(float(part))
        except ValueError:
            pass
    return sorted(out) or None


def http_get(url, ua='transit-map-builder', timeout=60, retries=3, gzip_ok=False, data=None, allow_404=False):
    headers = {'User-Agent': ua, **({'Accept-Encoding': 'gzip'} if gzip_ok else {})}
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
        time.sleep(min(30, 2**attempt))


def interp_tab(val, tab, slope, idx=0):
    o = 1 - idx
    if val <= tab[0][idx]:
        return tab[0][o] + (val - tab[0][idx]) * slope
    if val >= tab[-1][idx]:
        return tab[-1][o] + (val - tab[-1][idx]) * slope
    return next(
        p0[o] + (p1[o] - p0[o]) * (val - p0[idx]) / (p1[idx] - p0[idx])
        for p0, p1 in zip(tab, tab[1:])
        if p0[idx] <= val <= p1[idx]
    )


def simplify_idx(pts, tol):
    keep, stack = [0, len(pts) - 1], [(0, len(pts) - 1)]
    while stack:
        i, j = stack.pop()
        if j - i < 2:
            continue
        a, b = pts[i], pts[j]
        ab = [q - p for p, q in zip(a, b)]
        ab2, worst, wk = sum(v * v for v in ab), -1.0, None
        for k in range(i + 1, j):
            ap = [q - p for p, q in zip(a, pts[k])]
            t = max(0.0, min(1.0, sum(u * v for u, v in zip(ap, ab)) / ab2)) if ab2 else 0.0
            if (d := math.sqrt(sum((u - t * v) ** 2 for u, v in zip(ap, ab)))) > worst:
                worst, wk = d, k
        if worst > tol:
            keep.append(wk)
            stack += [(i, wk), (wk, j)]
    return sorted(keep)


class DSU:
    def __init__(self, n=None):
        self.p = list(range(n)) if n is not None else {}

    def find(self, a):
        p, is_l = self.p, isinstance(self.p, list)
        while (p[a] if is_l else p.get(a, a)) != a:
            p[a] = p[p[a]] if is_l else p.get(p[a], p[a])
            a = p[a]
        return a

    def union(self, a, b):
        if (a := self.find(a)) != (b := self.find(b)):
            self.p[b] = a


class Near:
    def __init__(self, pts, m):
        self.m, self.cy = m, m / 111_195
        self.cx, self.grid = self.cy / math.cos(math.radians(48)), {}
        for p, v in pts:
            self.grid.setdefault(self.cell(p), []).append((p, v))

    def cell(self, p):
        return int(p[0] // self.cx), int(p[1] // self.cy)

    def around(self, p):
        gx, gy = self.cell(p)
        return (x for dx in (-1, 0, 1) for dy in (-1, 0, 1) for x in self.grid.get((gx + dx, gy + dy), ()))

    def hits(self, p, skip=()):
        return {v for q, v in self.around(p) if v not in skip and dist_m(p, q) <= self.m}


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
    x, y = p[0], p[1]
    return (
        bool(ring)
        and sum(
            (yi > y) != (yj > y) and x < (xj - xi) * (y - yi) / (yj - yi) + xi
            for (xi, yi), (xj, yj) in zip(ring, (ring[-1], *ring[:-1]))
        )
        % 2
        == 1
    )


def lv95(p):
    a, l = (p[1] * 3600 - 169028.66) / 10000, (p[0] * 3600 - 26782.5) / 10000
    e = 2600072.37 + 211455.93 * l - 10938.51 * l * a - 0.36 * l * a * a - 44.54 * l**3
    n = 1200147.07 + 308807.95 * a + 3745.25 * l * l + 76.63 * a * a - 194.56 * l * l * a + 119.79 * a**3
    return f'{e:.1f},{n:.1f}'


def dedup_places(places, buildings, same_m=10):
    rings = {}
    for b, ring in buildings:
        rings.setdefault((b['n'], b['k']), []).append(ring)
    return [
        p
        for p in places
        if not any(
            inside_ring(p['c'], ring) or min(dist_m(p['c'], q) for q in ring) <= same_m
            for ring in rings.get((p['n'], p['k']), ())
        )
    ] + [b for b, _ in buildings]


def winter_resort(area):
    import osmium

    if area.tags.get('landuse') != 'winter_sports' or 'name' not in area.tags:
        return None
    try:
        rings = [[(n.lon, n.lat) for n in ring] for ring in area.outer_rings()]
    except osmium.InvalidLocationError:
        return None
    if not (pts := [p for ring in rings for p in ring]):
        return None
    xs, ys = [p[0] for p in pts], [p[1] for p in pts]
    return area.tags['name'], [min(xs), min(ys), max(xs), max(ys)], rings


def tile_xy(lon, lat, z):
    n = 2**z
    return (
        min(max(int((lon + 180) / 360 * n), 0), n - 1),
        min(max(int((1 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2 * n), 0), n - 1),
    )


def resort_shares(pts, resorts):
    xs, ys = [p[0] for p in pts], [p[1] for p in pts]
    box, sample, by_name = [min(xs), min(ys), max(xs), max(ys)], pts[:: max(1, len(pts) // 400)], {}
    for name, b, rings in resorts:
        if b[0] <= box[2] and b[2] >= box[0] and b[1] <= box[3] and b[3] >= box[1]:
            share = sum(
                any(inside_ring(p, ring) for ring in rings)
                for p in sample
                if b[0] <= p[0] <= b[2] and b[1] <= p[1] <= b[3]
            ) / len(sample)
            by_name[name] = by_name.get(name, 0) + share
    return sorted(((v, k) for k, v in by_name.items() if v), reverse=True)


def swisstopo_heights(points, cache_path, ua='transit-map-builder', max_requests=None, outside_share=None):
    try:
        have = json.load(open(cache_path, encoding='utf-8'))
    except (OSError, ValueError):
        have = {}
    want = sorted({lv95(p) for p in points} - have.keys())
    reqs, done, got = (len(want) + 999) // 1000, 0, 0
    if max_requests is not None and reqs > max_requests:
        sys.exit(f'{len(want)} heights to ask for ({reqs} requests, limit {max_requests})')
    try:
        for i in range(0, len(want), 1000):
            chunk = [[float(v) for v in k.split(',')] for k in want[i : i + 1000]]
            if len(chunk) == 1:
                chunk.append([chunk[0][0] + 1, chunk[0][1]])
            body = urllib.parse.urlencode(
                {
                    'geom': json.dumps({'type': 'LineString', 'coordinates': chunk}, separators=(',', ':')),
                    'sr': '2056',
                    'nb_points': '2',
                    'distinct_points': 'true',
                }
            ).encode()
            for row in json.loads(http_get(PROFILE_URL, ua=ua, timeout=90, retries=3, data=body)):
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
    return a is not b and a['c'][-1] == b['c'][0] and ax * bx * math.cos(math.radians(a['c'][0][1])) ** 2 + ay * by > 0


def chain_lifts(lifts, stub_m=50):
    goes_on = lambda a, b: (
        lift_onward(a, b)
        and (('s' in a and a.get('s') == b.get('s')) or any('s' not in x and length_m(x['c']) < stub_m for x in (a, b)))
    )
    starts, after, taken, n = {}, {}, set(), 0
    for l in lifts:
        starts.setdefault((l['n'], l['k'], *l['c'][0]), []).append(l)
    for a in lifts:
        if b := next(
            (b for b in starts.get((a['n'], a['k'], *a['c'][-1]), ()) if id(b) not in taken and goes_on(a, b)), None
        ):
            after[id(a)] = b
            taken.add(id(b))

    def share(chain):
        same = [l for l in chain if 's' in l]
        total = sum(length_m(l['c']) for l in same)
        for l in same:
            l['s'] = max(1, round(l['s'] * length_m(l['c']) / total))

    for l in (l for l in lifts if id(l) not in taken and id(l) in after):
        chain = [l]
        while id(l) in after:
            l = after[id(l)]
            t = next((x['s'] for x in chain if 's' in x), None)
            if 's' in l and t is not None and l['s'] != t:
                share(chain)
                chain = [l]
            else:
                l['j'], n = 1, n + 1
                chain.append(l)
        share(chain)
    return n


def lines_of(g):
    from shapely.geometry import LineString

    if g.is_empty:
        return []
    if g.geom_type in ('LineString', 'LinearRing'):
        return [LineString(g.coords)]
    return [
        y
        for x in getattr(g, 'geoms', [])
        for y in (
            [LineString(x.coords)]
            if x.geom_type in ('LineString', 'LinearRing')
            else x.geoms
            if x.geom_type == 'MultiLineString'
            else ()
        )
    ]


class TileFetch:
    def __init__(self, cache, base, refresh_root=False):
        self.cache, self.base, self.refresh_root = cache, base, refresh_root
        os.makedirs(cache, exist_ok=True)

    @functools.lru_cache(maxsize=16)
    def tileset(self, url):
        return json.loads(self(url))['root']

    def __call__(self, url):
        name = Path(self.cache) / (hashlib.sha1(url.encode()).hexdigest()[:20] + os.path.splitext(url)[1])
        for attempt in range(0 if self.refresh_root and url == self.base + 'tileset.json' else 5):
            try:
                if name.exists():
                    return name.read_bytes()
                break
            except PermissionError:
                time.sleep(0.05 * (attempt + 1))
        data = http_get(url, retries=4, allow_404=self.refresh_root)
        with tempfile.NamedTemporaryFile(dir=self.cache, delete=False) as f:
            f.write(data)
        safe_replace(f.name, name, keep_theirs=True)
        return data


def tile_leaves(fetch, base, region):
    w, s, e, n = region
    found, seen = [], set()

    def walk(node, root):
        r = node.get('boundingVolume', {}).get('region')
        if r and (r[2] < w or r[0] > e or r[3] < s or r[1] > n):
            return
        if c := node.get('content'):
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
    return np.array(
        [
            [1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)],
            [2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)],
            [2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)],
        ]
    )


def ecef_to_geodetic(p):
    import numpy as np

    a, f = 6378137.0, 1 / 298.257223563
    e2, b, x, y, z = f * (2 - f), a * (1 - f), p[:, 0], p[:, 1], p[:, 2]
    r = np.hypot(x, y)
    th = np.arctan2(z * a, r * b)
    lat = np.arctan2(z + (a * a - b * b) / b * np.sin(th) ** 3, r - e2 * a * np.cos(th) ** 3)
    return np.degrees(np.arctan2(y, x)), np.degrees(lat), r / np.cos(lat) - a / np.sqrt(1 - e2 * np.sin(lat) ** 2)


def decode_b3dm(data):
    if not data:
        return
    import DracoPy, numpy as np

    ftj, ftb, btj, btb = struct.unpack('<4I', data[12:28])
    ft = json.loads(data[28 : 28 + ftj])
    bt = json.loads(data[28 + ftj + ftb : 28 + ftj + ftb + btj]) if btj else {}
    glb = data[28 + ftj + ftb + btj + btb :]
    jl = struct.unpack('<I', glb[12:16])[0]
    gj, binary, rtc = json.loads(glb[20 : 20 + jl]), glb[20 + jl + 8 :], np.array(ft.get('RTC_CENTER', [0, 0, 0]))
    for node in (n for n in gj.get('nodes', []) if 'mesh' in n):
        rot, t, sc = (
            quat_mat(node.get('rotation', [0, 0, 0, 1])),
            np.array(node.get('translation', [0, 0, 0])),
            np.array(node.get('scale', [1, 1, 1])),
        )
        for prim in gj['meshes'][node['mesh']]['primitives']:
            if not (ext := prim.get('extensions', {}).get('KHR_draco_mesh_compression')):
                continue
            bv = gj['bufferViews'][ext['bufferView']]
            m = DracoPy.decode(binary[(off := bv.get('byteOffset', 0)) : off + bv['byteLength']])
            p, f = np.asarray(m.points, dtype=float).reshape(-1, 3), np.asarray(m.faces, dtype=np.int64).reshape(-1, 3)
            bid_attr = ext['attributes'].get('_BATCHID')
            ids = next(
                (
                    np.rint(np.asarray(a['data']).reshape(-1)).astype(int)
                    for a in m.attributes
                    if a['unique_id'] == bid_attr
                ),
                np.zeros(len(p), int),
            )
            p = (rot @ (p * sc).T).T + t
            p = np.stack([p[:, 0], -p[:, 2], p[:, 1]], axis=1) + rtc
            for bid in np.unique(ids[f[:, 0]]):
                ff = f[ids[f[:, 0]] == bid]
                used, remap = np.unique(ff), np.full(len(p), -1)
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
