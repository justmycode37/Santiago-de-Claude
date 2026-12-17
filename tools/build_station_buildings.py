"""Which of swisstopo's buildings are train stations, for the tilted map's buildings in 3D (docs/map-terrain.md).

The tilted map draws every building of swissBUILDINGS3D 3.0 (LoD2) as swisstopo publishes it in 3D Tiles, stations
among them; those a station owns (its halls, platform roofs and station building) are drawn in a colour of their own
(src/app/buildings.ts). This finds them: for each station, the tiles over it are found (their tilesets are walked by
region) and decoded (glTF with Draco), and a building is the station's when it stands over the station's platforms and
floors, holds one of its entrances, covers a mapped station building or roof, or is a platform roof by its tracks
(owned()). Written as the buildings' ids (`gml:id` in the tiles' batch tables), by station:

    data/station-buildings.json   {"built", "attribution", "stations": {"<key>": ["ID_…", …]}}

The build packs the ids into station-buildings-<hash>.bin (scripts/build.mts stationBuildingsBin).

Needs DracoPy, numpy and Shapely 2. Downloads are kept in --cache (tilesets and tiles), so a second run is offline.
Examples:

    python tools/build_station_buildings.py --cache .cache/swissbuildings3d          # every station
    python tools/build_station_buildings.py --keys zurich,rail-8503016               # these again, the rest kept
"""
import argparse, datetime, functools, hashlib, json, math, os, re, struct, sys, tempfile, time, urllib.error, urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import numpy as np
import DracoPy
import shapely
from shapely.geometry import LineString, MultiPoint, Polygon, box

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, 'data', 'station-buildings.json')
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
    """The stations with a hand-made model (stations3d/index.js): their platforms and floors at and above the street,
    and their entrances."""
    index = json.loads(re.search(r'=\s*(\{.*\})', open(os.path.join(ROOT, 'stations3d', 'index.js'), encoding='utf8').read()).group(1))
    out = []
    for key in sorted(set(index.values())):
        model = read_js(os.path.join(ROOT, 'stations3d', key + '.js'))
        rings = [[a['ring'], *a.get('holes', [])] for a in model['areas'] if a['level'] >= 0 and a['kind'] in ('platform', 'floor')]
        doors = [e['xy'] for e in model.get('entrances', []) if e.get('level', 0) >= -0.5]
        out.append({'key': key, 'origin': model['origin'], 'footprint': rings, 'doors': doors})
    return out


def layout_stations(keys=None):
    """Every other station, from its generated layout (stations3d/layouts/): its slabs at and above the street, its
    mapped station buildings and roofs, and its tracks."""
    out = []
    folder = os.path.join(ROOT, 'stations3d', 'layouts')
    for f in sorted(os.listdir(folder)):
        if not re.fullmatch(r'\d{5}\.json', f): continue
        pack = json.load(open(os.path.join(folder, f), encoding='utf8'))
        for uic, s in pack['stations'].items():
            key = 'rail-' + uic
            if keys is not None and key not in keys: continue
            floors = [rings for level, rings in s['slabs'] if level >= 0 and rings]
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
        # (the root tileset fetched anew each run: it names the current release's folders, whose files never change)
        for attempt in range(5 if url != BASE + 'tileset.json' else 0):
            try:
                if name.exists(): return name.read_bytes()
                break
            except PermissionError:  # (Windows: another thread was putting it in place just then)
                time.sleep(0.05 * (attempt + 1))
        for attempt in range(4):
            try:
                with urllib.request.urlopen(urllib.request.Request(url, headers={'User-Agent': 'transit-map-builder'}), timeout=60) as response:
                    data = response.read()
                break
            except urllib.error.HTTPError as e:
                if e.code in (403, 404): return b''  # (no such tile: a place without buildings)
                if attempt == 3: raise
            except OSError:
                if attempt == 3: raise
        with tempfile.NamedTemporaryFile(dir=self.cache, delete=False) as f:
            f.write(data)
        try:
            os.replace(f.name, name)
        except PermissionError:  # (Windows: another thread was saving the same tile just then)
            os.unlink(f.name)
            if not name.exists(): raise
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


@functools.lru_cache(maxsize=256)
def buildings(data):
    """A b3dm tile's buildings: [{id, kind, ecef (n×3), faces (m×3)}]. A mesh may hold several buildings, told apart by
    the batch id of their corners (the batch table has each one's attributes); its node places it (local x east, y
    north, z up, rotated into the tile's y-up glTF frame)."""
    if not data: return []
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
        out.append({'id': field('gml:id', bid), 'ecef': np.concatenate(pts), 'faces': np.concatenate(faces),
                    'kind': field('OBJEKTART', bid)})
    return out


# ---------------------------------------------------------------- one station

def owned(st, fetch):
    """The ids of the buildings station `st` owns, sorted."""
    lng0, lat0 = st['origin']
    kx, ky = 111320 * math.cos(math.radians(lat0)), 110540
    polygons = [Polygon(r[0], r[1:]).buffer(0) for r in st['footprint'] if len(r[0]) >= 3]
    footprint = shapely.union_all(polygons)
    doors = MultiPoint(st['doors'])
    if footprint.is_empty and doors.is_empty: return []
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
    seen, chosen = set(), set()
    for url in leaves(fetch, region):
        for b in buildings(fetch(url)):
            if not b['id'] or b['id'] in seen: continue
            seen.add(b['id'])
            lon, lat, _ = geodetic(b['ecef'])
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
            mine = size >= MIN_SIZE and (overlap >= (OPEN if canopy else OWN) or outline.intersects(doors))
            if not mine:
                # A station building and its attached platform roof may be a single surveyed object.
                mine = any(outline.intersection(part).area >= max(0.75 * part.area, 0.25 * size) for part in structures)
            if not mine and canopy and overlap >= 0.05 and not tracks.is_empty:
                mine = outline.distance(tracks) <= 8 and outline.intersection(overhang).area >= 0.5 * size
            if mine: chosen.add(b['id'])
    return sorted(chosen)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    ap.add_argument('--keys', default='', help='only these station keys (comma-separated); the others are kept')
    ap.add_argument('--cache', default=os.path.join(ROOT, '.cache', 'swissbuildings3d'))
    ap.add_argument('--fetchers', type=int, default=8, help='tiles downloaded at once ahead of the matching')
    a = ap.parse_args()
    keys = set(k for k in a.keys.split(',') if k) or None
    stations = [s for s in detailed_stations() if keys is None or s['key'] in keys] + layout_stations(keys)
    fetch = Fetch(a.cache)
    old = json.load(open(OUT, encoding='utf8'))['stations'] if keys and os.path.exists(OUT) else {}
    found, failed = dict(old), []
    with ThreadPoolExecutor(a.fetchers) as pool:
        for i, st in enumerate(stations):
            try:
                found[st['key']] = owned(st, fetch)
            except Exception as e:  # finish the survey and report every failed station
                print(f'{st["key"]}: failed ({e})', file=sys.stderr)
                failed.append(st['key'])
                continue
            print(f'[{i + 1}/{len(stations)}] {st["key"]}: {len(found[st["key"]])} buildings', flush=True)
            # the next stations' tiles, downloaded while this one is matched (they lie near: the stations go in order)
            for nxt in stations[i + 1:i + 3] if i == 0 else stations[i + 2:i + 3]:  # (each once)
                pool.submit(prefetch, nxt, fetch)
    if failed:
        sys.exit(f'{len(failed)} stations failed ({", ".join(failed[:10])}). Downloads kept: run again to retry.')
    stations_out = {k: v for k, v in sorted(found.items()) if v}
    with open(OUT, 'w', encoding='utf8') as f:
        json.dump({'built': datetime.date.today().isoformat(), 'attribution': ATTRIBUTION, 'stations': stations_out}, f,
                  separators=(',', ':'))
        f.write('\n')
    print(f'{len(stations_out)} stations, {len({i for v in stations_out.values() for i in v})} buildings in '
          f'{os.path.relpath(OUT, ROOT)}')


def prefetch(st, fetch):
    """Downloads the tiles over a station into the cache (the matching then reads them from disk)."""
    try:
        lng0, lat0 = st['origin']
        kx, ky = 111320 * math.cos(math.radians(lat0)), 110540
        pts = [p for r in st['footprint'] for ring in r for p in ring] + list(st['doors'])
        if not pts: return
        xs, ys = [p[0] for p in pts], [p[1] for p in pts]
        x0, y0, x1, y1 = min(xs) - PAD, min(ys) - PAD, max(xs) + PAD, max(ys) + PAD
        for url in leaves(fetch, [math.radians(lng0 + x0 / kx), math.radians(lat0 + y0 / ky),
                                  math.radians(lng0 + x1 / kx), math.radians(lat0 + y1 / ky)]):
            fetch(url)
    except Exception:
        pass  # (the matching fetches it again, and reports a failure)


if __name__ == '__main__':
    main()
