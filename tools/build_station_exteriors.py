"""The real outside of train stations, for the tilted map's glass stations (docs/map-terrain.md).

From swisstopo's swissBUILDINGS3D 3.0 (LoD2: real roofs, open structures such as platform roofs) as published in
3D Tiles: for each station, the tiles over it are found (their tilesets are walked by region), decoded (glTF with
Draco), and the buildings that stand over the station (its platforms and halls, or its own buildings as its data has
them; or that holds one of its entrances: the station building) are written as triangle meshes in the station's own metres, in the format of `shellMesh` (stations3d/SCHEMA.md):

    stations3d/exterior/<key>.json   {"key", "built", "attribution", "ground", "scale", "meshes": [{name, kind, positions, indices}]}
    stations3d/exterior/rails-<uic>.json   {"stations": {"rail-<uic>": <as above>, …}}: the layout stations, several
                                     to a file in UIC order (up to PACK_BYTES), so the map fetches few small files
    stations3d/exterior/index.json   {"built", "keys": [...], "packs": {"rails-<uic>": [its keys]}}

x = (lng - lng0) * 111320 * cos(lat0), y = (lat - lat0) * 110540 (metres, x east, y north, as the station's data);
z up in metres over the station's ground (`ground`: the median foot of its buildings, metres above the ellipsoid).
Positions are stored as whole decimetres: multiply by `scale` (0.1) for metres.

Needs Python packages `DracoPy` and `numpy`. Downloads are kept in --cache (tilesets and tiles), so a second run is
offline. Examples:

    python tools/build_station_exteriors.py --detailed
    python tools/build_station_exteriors.py --layouts 8 --cache .cache/swissbuildings3d   # + layout stations with >= 8 platform pieces
    python tools/build_station_exteriors.py --keys zurich,rail-8503016
"""
import argparse, datetime, hashlib, json, math, os, re, struct, sys, urllib.request
import numpy as np
import DracoPy

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, 'stations3d', 'exterior')
BASE = 'https://3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/'
ATTRIBUTION = ['© swisstopo (swissBUILDINGS3D 3.0)']
PAD = 40          # metres round the station's footprint where buildings are looked for
OWN = 0.4         # a building is the station's when this share of its corners lies on the station's footprint
OPEN = 0.25       # (an open structure, a platform roof: this share)
MIN_SIZE = 40     # buildings smaller than this (m², of their box) are left out


# ---------------------------------------------------------------- the stations and their footprints

def read_js(path):
    """The object a stations3d/*.js file assigns (window.X = ...)[key] = {...};"""
    text = open(path, encoding='utf8').read()
    start = text.index('= {', text.index(']')) + 2
    return json.loads(text[start:text.rindex('}') + 1])


def detailed_stations():
    index = json.loads(re.search(r'=\s*(\{.*\})', open(os.path.join(ROOT, 'stations3d', 'index.js'), encoding='utf8').read()).group(1))
    out = []
    for key in sorted(set(index.values())):
        model = read_js(os.path.join(ROOT, 'stations3d', key + '.js'))
        rings = [a['ring'] for a in model['areas'] if a['level'] >= 0 and a['kind'] in ('platform', 'floor')]
        doors = [e['xy'] for e in model.get('entrances', []) if e.get('level', 0) >= -0.5]
        out.append({'key': key, 'origin': model['origin'], 'footprint': rings, 'doors': doors})
    return out


def layout_stations(min_pieces, keys=None):
    out = []
    folder = os.path.join(ROOT, 'stations3d', 'layouts')
    for f in sorted(os.listdir(folder)):
        if not f.endswith('.json'): continue
        pack = json.load(open(os.path.join(folder, f), encoding='utf8'))
        for uic, s in pack['stations'].items():
            key = 'rail-' + uic
            if keys is not None and key not in keys: continue
            floors = [rings[0] for level, rings in s['slabs'] if level >= 0 and rings]
            if keys is None and len(floors) < min_pieces: continue
            own = [room[1][0] for room in s['rooms'] if room[3] in ('building', 'roof') and room[1]]
            out.append({'key': key, 'origin': s['origin'], 'footprint': floors + own, 'doors': []})
    return out


def in_ring(x, y, r):
    c = False
    j = len(r) - 1
    for i in range(len(r)):
        xi, yi = r[i]; xj, yj = r[j]
        if (yi > y) != (yj > y) and x < (xj - xi) * (y - yi) / (yj - yi) + xi: c = not c
        j = i
    return c


def convex_hull(points):
    p = sorted(set(points))
    if len(p) < 3: return p
    cross = lambda o, a, b: (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0])
    lower, upper = [], []
    for q in p:
        while len(lower) >= 2 and cross(lower[-2], lower[-1], q) <= 0: lower.pop()
        lower.append(q)
    for q in reversed(p):
        while len(upper) >= 2 and cross(upper[-2], upper[-1], q) <= 0: upper.pop()
        upper.append(q)
    return lower[:-1] + upper[:-1]


# ---------------------------------------------------------------- 3D Tiles

class Fetch:
    def __init__(self, cache):
        self.cache = cache
        os.makedirs(cache, exist_ok=True)

    def __call__(self, url):
        name = os.path.join(self.cache, hashlib.sha1(url.encode()).hexdigest()[:20] + os.path.splitext(url)[1])
        if os.path.exists(name):
            return open(name, 'rb').read()
        data = urllib.request.urlopen(urllib.request.Request(url, headers={'User-Agent': 'transit-map-builder'}), timeout=60).read()
        open(name, 'wb').write(data)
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
                walk(json.loads(fetch(url))['root'], url.rsplit('/', 1)[0] + '/')
            elif url not in found:
                found.append(url)
        for ch in node.get('children', []): walk(ch, base)

    walk(json.loads(fetch(BASE + 'tileset.json'))['root'], BASE)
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


def buildings(data):
    """A b3dm tile's buildings: [{id, kind, egid, ecef (n×3), faces (m×3)}]. A mesh may hold several buildings, told
    apart by the batch id of their corners (the batch table has each one's attributes); its node places it (local
    x east, y north, z up, rotated into the tile's y-up glTF frame)."""
    ftj, ftb, btj, btb = struct.unpack('<4I', data[12:28])
    ft = json.loads(data[28:28 + ftj])
    bt = json.loads(data[28 + ftj + ftb:28 + ftj + ftb + btj]) if btj else {}
    glb = data[28 + ftj + ftb + btj + btb:]
    jl = struct.unpack('<I', glb[12:16])[0]
    gj = json.loads(glb[20:20 + jl])
    binary = glb[20 + jl + 8:]
    rtc = np.array(ft.get('RTC_CENTER', [0, 0, 0]))
    field = lambda name, i: (bt.get(name) or [None] * (i + 1))[i] if i < len(bt.get(name) or []) else None
    parts = {}  # batch id -> [points, faces]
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
            for bid in np.unique(ids[f[:, 0]]):
                ff = f[ids[f[:, 0]] == bid]
                used = np.unique(ff)
                remap = np.full(len(p), -1); remap[used] = np.arange(len(used))
                pts, faces = parts.setdefault(int(bid), [[], []])
                base = sum(len(q) for q in pts)
                pts.append(p[used]); faces.append(remap[ff] + base)
    out = []
    for bid, (pts, faces) in parts.items():
        out.append({'id': field('gml:id', bid) or f'{rtc[0]:.0f}/{bid}', 'ecef': np.concatenate(pts), 'faces': np.concatenate(faces),
                    'kind': field('OBJEKTART', bid), 'egid': field('EGID', bid)})
    return out


# ---------------------------------------------------------------- one station

def exterior(st, fetch):
    lng0, lat0 = st['origin']
    kx, ky = 111320 * math.cos(math.radians(lat0)), 110540
    rings = [r for r in st['footprint'] if len(r) >= 3]
    if not rings: return None
    xs = [p[0] for r in rings for p in r]; ys = [p[1] for r in rings for p in r]
    x0, x1, y0, y1 = min(xs) - PAD, max(xs) + PAD, min(ys) - PAD, max(ys) + PAD
    region = [math.radians(lng0 + x0 / kx), math.radians(lat0 + y0 / ky), math.radians(lng0 + x1 / kx), math.radians(lat0 + y1 / ky)]
    seen, chosen = set(), []
    for url in leaves(fetch, region):
        for b in buildings(fetch(url)):
            if b['id'] in seen: continue
            seen.add(b['id'])
            lon, lat, h = geodetic(b['ecef'])
            x, y = (lon - lng0) * kx, (lat - lat0) * ky
            if x.max() < x0 or x.min() > x1 or y.max() < y0 or y.min() > y1: continue
            if (x.max() - x.min()) * (y.max() - y.min()) < MIN_SIZE: continue
            step = max(1, len(x) // 200)
            share = np.mean([any(in_ring(px, py, r) for r in rings) for px, py in zip(x[::step], y[::step])])
            # the station building: one of the station's entrances is in it (it stands beside the platforms)
            hull = convex_hull(list(zip(x.tolist(), y.tolist())))
            door = any(in_ring(dx, dy, hull) for dx, dy in st.get('doors', []))
            if not door and share < (OPEN if b['kind'] == 'Offenes Gebaeude' else OWN): continue
            chosen.append({'b': b, 'xyz': np.stack([x, y, h], axis=1)})
    if not chosen: return None
    ground = float(np.median([c['xyz'][:, 2].min() for c in chosen]))
    meshes = []
    for c in chosen:
        b, xyz = c['b'], c['xyz'].copy()
        xyz[:, 2] -= ground
        # whole decimetres; corners that are then the same point are one
        q = np.rint(xyz * 10).astype(np.int64)
        uniq, inverse = np.unique(q, axis=0, return_inverse=True)
        faces = inverse.reshape(-1)[b['faces']]
        faces = faces[(faces[:, 0] != faces[:, 1]) & (faces[:, 1] != faces[:, 2]) & (faces[:, 0] != faces[:, 2])]
        if not len(faces): continue
        meshes.append({
            'name': f"{b['kind'] or 'Gebaeude'}{' EGID ' + str(b['egid']) if b['egid'] else ''}",
            'kind': 'canopy' if b['kind'] == 'Offenes Gebaeude' else 'building',
            'positions': [int(v) for v in uniq.reshape(-1)],
            'indices': [int(i) for i in faces.reshape(-1)],
        })
    return {'key': st['key'], 'built': datetime.date.today().isoformat(), 'attribution': ATTRIBUTION,
            'ground': round(ground, 2), 'scale': 0.1, 'meshes': meshes}


PACK_BYTES = 64_000


def write_packs(rails):
    """The layout stations' exteriors in pack files, in UIC order, each under PACK_BYTES (a station bigger than that
    alone in one). Removes the packs of an earlier run. Returns {pack name: [its keys]}."""
    for f in os.listdir(OUT):
        if f.startswith('rails-') or re.fullmatch(r'rail-\d+\.json', f):
            os.remove(os.path.join(OUT, f))
    packs, cur, size = {}, {}, 0
    def flush():
        if cur:
            name = 'rails-' + next(iter(cur))[5:]
            json.dump({'stations': cur}, open(os.path.join(OUT, name + '.json'), 'w', encoding='utf8'), separators=(',', ':'))
            packs[name] = list(cur)
    for key in sorted(rails):
        n = len(json.dumps(rails[key], separators=(',', ':')))
        if cur and size + n > PACK_BYTES:
            flush()
            cur, size = {}, 0
        cur[key] = rails[key]
        size += n
    flush()
    return packs


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    ap.add_argument('--detailed', action='store_true', help='the modelled stations (stations3d/index.js)')
    ap.add_argument('--layouts', type=int, default=0, help='layout stations with at least this many platform pieces')
    ap.add_argument('--keys', default='', help='only these station keys (comma-separated)')
    ap.add_argument('--cache', default=os.path.join(ROOT, '.cache', 'swissbuildings3d'))
    a = ap.parse_args()
    keys = set(k for k in a.keys.split(',') if k) or None
    stations = []
    if a.detailed or (keys and any(not k.startswith('rail-') for k in keys)):
        stations += [s for s in detailed_stations() if keys is None or s['key'] in keys]
    if a.layouts or (keys and any(k.startswith('rail-') for k in keys)):
        stations += layout_stations(a.layouts, keys)
    os.makedirs(OUT, exist_ok=True)
    fetch = Fetch(a.cache)
    rails = {}  # the layout stations' exteriors, from the packs: this run's replace theirs
    for f in os.listdir(OUT):
        if f.startswith('rails-'):
            rails.update(json.load(open(os.path.join(OUT, f), encoding='utf8'))['stations'])
    for i, st in enumerate(stations):
        try:
            ex = exterior(st, fetch)
        except Exception as e:  # one station's tiles failing leaves the others
            print(f'{st["key"]}: failed ({e})', file=sys.stderr)
            continue
        if not ex:
            print(f'[{i + 1}/{len(stations)}] {st["key"]}: no buildings')
            continue
        if st['key'].startswith('rail-'):
            rails[st['key']] = ex
        else:
            json.dump(ex, open(os.path.join(OUT, st['key'] + '.json'), 'w', encoding='utf8'), separators=(',', ':'))
        print(f'[{i + 1}/{len(stations)}] {st["key"]}: {len(ex["meshes"])} buildings, '
              f'{sum(len(m["indices"]) for m in ex["meshes"]) // 3} triangles')
    packs = write_packs(rails)
    keys_out = sorted([f[:-5] for f in os.listdir(OUT) if f.endswith('.json') and f != 'index.json'
                       and not f.startswith('rails-')] + list(rails))
    json.dump({'built': datetime.date.today().isoformat(), 'keys': keys_out, 'packs': packs},
              open(os.path.join(OUT, 'index.json'), 'w', encoding='utf8'), separators=(',', ':'))
    print(f'{len(keys_out)} stations in {os.path.relpath(OUT, ROOT)}/index.json')


if __name__ == '__main__':
    main()
