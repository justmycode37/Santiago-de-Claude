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
z up in metres over the station's ground (`ground`: the estimated station ground, metres above the ellipsoid).
Positions are stored as whole decimetres: multiply by `scale` (0.1) for metres.

Needs DracoPy, numpy and Shapely 2. Downloads are kept in --cache (tilesets and tiles), so a second run is offline.
Examples:

    python tools/build_station_exteriors.py --detailed --layouts 0 --cache .cache/swissbuildings3d
    python tools/build_station_exteriors.py --keys zurich,rail-8503016
"""
import argparse, datetime, functools, hashlib, json, math, os, re, struct, sys, tempfile, urllib.request
from pathlib import Path
import numpy as np
import DracoPy
import shapely
from shapely.geometry import LineString, MultiPoint, Polygon, box

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, 'stations3d', 'exterior')
BASE = 'https://3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/'
ATTRIBUTION = ['© swisstopo (swissBUILDINGS3D 3.0)']
PAD = 40          # metres round the station's footprint where buildings are looked for
OWN = 0.4         # a building is the station's when this share of its projected area lies on the station's footprint
OPEN = 0.25       # (an open structure, a platform roof: this share)
MIN_SIZE = 40     # minimum footprint for a match on ordinary floor overlap alone, m²
CANOPY = {'Offenes Gebaeude', 'Flugdach'}
MIN_SHELTER = 12  # smaller roofs need explicit layout or trackside evidence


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
        rings = [[a['ring'], *a.get('holes', [])] for a in model['areas'] if a['level'] >= 0 and a['kind'] in ('platform', 'floor')]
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
            floors = [rings for level, rings in s['slabs'] if level >= 0 and rings]
            if keys is None and len(floors) < min_pieces: continue
            own = [room[1] for room in s['rooms'] if room[0] >= 0 and room[3] in ('building', 'roof') and room[1]]
            tracks = [line for level, line, _ in s['tracks'] if level >= 0 and len(line) >= 2]
            out.append({'key': key, 'origin': s['origin'], 'footprint': floors + own, 'doors': [],
                        'structures': own, 'tracks': tracks})
    return out


# ---------------------------------------------------------------- 3D Tiles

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
                    'height': field('GESAMTHOEHE', bid), 'kind': field('OBJEKTART', bid), 'egid': field('EGID', bid)})
    return out


# ---------------------------------------------------------------- one station

def exterior(st, fetch):
    lng0, lat0 = st['origin']
    kx, ky = 111320 * math.cos(math.radians(lat0)), 110540
    polygons = [Polygon(r[0], r[1:]).buffer(0) for r in st['footprint'] if len(r[0]) >= 3]
    footprint = shapely.union_all(polygons)
    doors = MultiPoint(st['doors'])
    if footprint.is_empty and doors.is_empty: return None
    structures = [Polygon(r[0], r[1:]).buffer(0) for r in st.get('structures', [])]
    tracks = shapely.union_all([LineString(line) for line in st.get('tracks', [])])
    # Layout kerbs and platform axes are drawn as 2–3.4 m strips. Allow a roof to overhang these.
    # Expanding full platform polygons also catches adjacent forecourt shelters (e.g. Payerne).
    strips = [p for p in polygons if not tracks.is_empty and p.buffer(-1.8).is_empty]
    overhang = footprint.union(shapely.union_all(strips).buffer(1.5))
    search = overhang.union(doors)
    x0, y0, x1, y1 = search.bounds
    x0 -= PAD; y0 -= PAD; x1 += PAD; y1 += PAD
    shapely.prepare(search)
    region = [math.radians(lng0 + x0 / kx), math.radians(lat0 + y0 / ky), math.radians(lng0 + x1 / kx), math.radians(lat0 + y1 / ky)]
    seen, chosen = set(), []
    for url in leaves(fetch, region):
        for b in buildings(fetch(url)):
            if b['id'] in seen: continue
            seen.add(b['id'])
            lon, lat, h = geodetic(b['ecef'])
            x, y = (lon - lng0) * kx, (lat - lat0) * ky
            if x.max() < x0 or x.min() > x1 or y.max() < y0 or y.min() > y1: continue
            if not search.intersects(box(x.min(), y.min(), x.max(), y.max())): continue
            # Project the actual triangles: corners alone miss a roof over a narrower platform and can
            # accept the eaves of a neighbour along the platform edge. Preserve holes in both footprints.
            xy = np.round(np.column_stack([x, y]), 2)
            projected = shapely.polygons(xy[b['faces']])
            outline = shapely.union_all(projected[shapely.area(projected) > 0])
            size = outline.area
            if size < MIN_SHELTER: continue
            canopy = b['kind'] in CANOPY
            overlap = outline.intersection(footprint).area / size
            owned = size >= MIN_SIZE and (overlap >= (OPEN if canopy else OWN) or outline.intersects(doors))
            if not owned:
                # A station building and its attached platform roof may be a single surveyed object.
                owned = any(outline.intersection(part).area >= max(0.75 * part.area, 0.25 * size)
                            for part in structures)
            if not owned and canopy and overlap >= 0.05 and not tracks.is_empty:
                owned = outline.distance(tracks) <= 8 and outline.intersection(overhang).area >= 0.5 * size
            if not owned: continue
            chosen.append({'b': b, 'xyz': np.stack([x, y, h], axis=1)})
    if not chosen: return None
    # Roof-only meshes have no foot. Full building meshes can extend below grade.
    # The roof altitude minus swisstopo's measured above-ground height is in our ellipsoid datum.
    measured = [c['xyz'][:, 2].max() - c['b']['height'] for c in chosen if (c['b']['height'] or 0) > 0]
    feet = [c['xyz'][:, 2].min() for c in chosen if c['b']['kind'] not in CANOPY]
    ground = float(np.median(measured or feet or [c['xyz'][:, 2].min() - 3.4 for c in chosen]))
    meshes = []
    for c in chosen:
        b, xyz = c['b'], c['xyz'].copy()
        xyz[:, 2] -= ground
        # whole decimetres; corners that are then the same point are one
        q = np.rint(xyz * 10).astype(np.int64)
        uniq, inverse = np.unique(q, axis=0, return_inverse=True)
        faces = inverse.reshape(-1)[b['faces']]
        start, middle, end = uniq[faces].transpose(1, 0, 2)
        faces = faces[np.any(np.cross(middle - start, end - start), axis=1)]
        # The glass renderer draws both sides. Keep one copy of each triangle, in its original winding.
        _, first = np.unique(np.sort(faces, axis=1), axis=0, return_index=True)
        faces = faces[np.sort(first)]
        if not len(faces): continue
        meshes.append({
            'name': f"{b['kind'] or 'Gebaeude'}{' EGID ' + str(b['egid']) if b['egid'] else ''}",
            'kind': 'canopy' if b['kind'] in CANOPY else 'building',
            'positions': [int(v) for v in uniq.reshape(-1)],
            'indices': [int(i) for i in faces.reshape(-1)],
        })
    if not meshes: return None
    return {'key': st['key'], 'built': datetime.date.today().isoformat(), 'attribution': ATTRIBUTION,
            'ground': round(ground, 2), 'scale': 0.1, 'meshes': meshes}


PACK_BYTES = 64_000


def write_packs(rails):
    """The layout stations' exteriors in pack files, in UIC order, each under PACK_BYTES (a station bigger than that
    alone in one). Removes the packs of an earlier run. Returns {pack name: [its keys]}."""
    old = {f for f in os.listdir(OUT) if re.fullmatch(r'rails?-\d+\.json', f)}
    wrapper = len('{"stations":{}}')
    packs, cur, size = {}, {}, wrapper
    def flush():
        if cur:
            name = 'rails-' + next(iter(cur))[5:]
            with open(os.path.join(OUT, name + '.json'), 'w', encoding='utf8') as f:
                json.dump({'stations': cur}, f, separators=(',', ':'))
            packs[name] = list(cur)
    for key in sorted(rails):
        n = len(json.dumps(key)) + 1 + len(json.dumps(rails[key], separators=(',', ':')))
        if cur and size + 1 + n > PACK_BYTES:
            flush()
            cur, size = {}, wrapper
        size += n + bool(cur)
        cur[key] = rails[key]
    flush()
    for f in old - {name + '.json' for name in packs}:
        os.remove(os.path.join(OUT, f))
    return packs


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    ap.add_argument('--detailed', action='store_true', help='the modelled stations (stations3d/index.js)')
    ap.add_argument('--layouts', type=int, help='minimum above-ground layout slab count (0 considers every layout)')
    ap.add_argument('--keys', default='', help='only these station keys (comma-separated)')
    ap.add_argument('--cache', default=os.path.join(ROOT, '.cache', 'swissbuildings3d'))
    a = ap.parse_args()
    keys = set(k for k in a.keys.split(',') if k) or None
    stations = []
    if a.detailed or (keys and any(not k.startswith('rail-') for k in keys)):
        stations += [s for s in detailed_stations() if keys is None or s['key'] in keys]
    if a.layouts is not None or (keys and any(k.startswith('rail-') for k in keys)):
        stations += layout_stations(a.layouts or 0, keys)
    os.makedirs(OUT, exist_ok=True)
    fetch = Fetch(a.cache)
    rails = {}  # the layout stations' exteriors, from the packs: this run's replace theirs
    for f in os.listdir(OUT):
        if f.startswith('rails-'):
            rails.update(json.load(open(os.path.join(OUT, f), encoding='utf8'))['stations'])
    results = {}
    failed = []
    for i, st in enumerate(stations):
        try:
            ex = exterior(st, fetch)
        except Exception as e:  # finish the survey and report every failed station
            print(f'{st["key"]}: failed ({e})', file=sys.stderr)
            failed.append(st['key'])
            continue
        results[st['key']] = ex
        if not ex:
            print(f'[{i + 1}/{len(stations)}] {st["key"]}: no buildings')
            continue
        print(f'[{i + 1}/{len(stations)}] {st["key"]}: {len(ex["meshes"])} buildings, '
              f'{sum(len(m["indices"]) for m in ex["meshes"]) // 3} triangles')
    if failed:
        sys.exit(f'{len(failed)} stations failed. Outputs preserved. Retry with the same arguments.')
    if a.layouts == 0 and keys is None:
        rails.clear()
    for key, ex in results.items():
        if key.startswith('rail-'):
            if ex: rails[key] = ex
            else: rails.pop(key, None)
        else:
            path = os.path.join(OUT, key + '.json')
            if ex:
                with open(path, 'w', encoding='utf8') as f:
                    json.dump(ex, f, separators=(',', ':'))
            elif os.path.exists(path):
                os.remove(path)
    packs = write_packs(rails)
    keys_out = sorted([f[:-5] for f in os.listdir(OUT) if f.endswith('.json') and f != 'index.json'
                       and not f.startswith('rails-')] + list(rails))
    json.dump({'built': datetime.date.today().isoformat(), 'keys': keys_out, 'packs': packs},
              open(os.path.join(OUT, 'index.json'), 'w', encoding='utf8'), separators=(',', ':'))
    print(f'{len(keys_out)} stations in {os.path.relpath(OUT, ROOT)}/index.json')


if __name__ == '__main__':
    main()
