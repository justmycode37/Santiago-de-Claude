"""Station buildings, halls and platform roofs of swissBUILDINGS3D, one small file for each station: triangles in LV95 and metres above the sea, with id and kind."""

import json, math, struct, sys, threading, time, urllib.error
import numpy as np, shapely
from pyproj import Transformer
from catalogue import ROOT, rails, rail_tree, stations, to_lonlat, to_lv95
from sources import CACHE, get

TILES = 'https://3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/'
OUT = CACHE / 'buildings'
CANOPY = {'Offenes Gebaeude', 'Flugdach'}
SETS = {'sb3_0': 11, 'sb2_0': 9}
_ecef = threading.local()


def lv95(p):
    """From the earth's own axes. (The file's heights are above the ellipsoid minus the geoid already: metres above the sea, as swisstopo makes them.)"""
    if not hasattr(_ecef, 't'):
        _ecef.t = Transformer.from_crs(4978, 4979, always_xy=True)
    lon, lat, h = _ecef.t.transform(p[:, 0], p[:, 1], p[:, 2])
    e, n = to_lv95(lon, lat)
    return np.stack([e, n, h], 1)


def b3dm(buf):
    """[(id, kind, triangles (n, 3, 3) in the earth's axes)]"""
    import DracoPy

    fj, fb, bj, bb = struct.unpack('<4I', buf[12:28])
    at = 28 + fj + fb
    g = at + bj + bb
    js = lambda b: json.loads(b.rstrip(b'\0 ') or b'{}')
    ft, batch = js(buf[28 : 28 + fj]), js(buf[at : at + bj])
    jl = struct.unpack('<I', buf[g + 12 : g + 16])[0]
    gl = js(buf[g + 20 : g + 20 + jl])
    b0 = g + 28 + jl
    tris, of = [], []

    def visit(i, m):
        nd = gl['nodes'][i]
        if 'matrix' in nd:
            m = m @ np.array(nd['matrix'], float).reshape(4, 4).T
        else:
            t = np.eye(4)
            x, y, z, w = nd.get('rotation', [0, 0, 0, 1])
            t[:3, :3] = np.array(
                [
                    [1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)],
                    [2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)],
                    [2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)],
                ]
            ) * np.array(nd.get('scale', [1, 1, 1]))
            t[:3, 3] = nd.get('translation', [0, 0, 0])
            m = m @ t
        if 'mesh' in nd:
            for pr in gl['meshes'][nd['mesh']]['primitives']:
                d = pr.get('extensions', {}).get('KHR_draco_mesh_compression')
                if not d:
                    continue
                v = gl['bufferViews'][d['bufferView']]
                o = b0 + v.get('byteOffset', 0)
                mesh = DracoPy.decode(buf[o : o + v['byteLength']])
                ids = next(
                    (a['data'] for a in mesh.attributes if a['unique_id'] == d['attributes'].get('_BATCHID')), None
                )
                p = np.asarray(mesh.points, float) @ m[:3, :3].T + m[:3, 3]
                p = np.stack([p[:, 0], -p[:, 2], p[:, 1]], 1) + np.array(ft.get('RTC_CENTER', [0, 0, 0]))
                f = np.asarray(mesh.faces)
                tris.append(p[f])
                of.append(
                    (np.zeros(len(p), int) if ids is None else np.round(np.asarray(ids)).astype(int).ravel())[f[:, 0]]
                )
        for c in nd.get('children', []):
            visit(c, m)

    for r in gl['scenes'][gl.get('scene', 0)]['nodes']:
        visit(r, np.eye(4))
    if not tris:
        return []
    tris, of = np.concatenate(tris), np.concatenate(of)
    say = lambda k, i: v[i] if i < len(v := batch.get(k) or []) else None
    return [(say('gml:id', i) or '', say('OBJEKTART', i) or '', tris[of == i]) for i in np.unique(of)]


_sets = None


def sets():
    global _sets
    if _sets is None:
        _sets = []
        for c in json.loads(get(TILES + 'tileset.json'))['root']['children']:
            uri = c['content']['uri']
            name = uri.split('/')[-2]
            if name in SETS:
                _sets.append(
                    (
                        name,
                        TILES + uri[: -len('tileset.json')],
                        json.loads(get(TILES + uri))['root']['boundingVolume']['region'],
                        2 ** SETS[name],
                    )
                )
        _sets.sort(key=lambda s: -s[3])
    return _sets


def is_open():
    """Whether the server answers at all: it says 403 to a tile that does not exist as well as to somebody it turns away."""
    try:
        return bool(get(TILES + 'tileset.json'))
    except OSError:
        return False


def fetch(url):
    """A tile, or None where there is none. One that was refused or does not come is an error: a station without it would be kept as it is for ever."""
    for i in range(5):
        try:
            return get(url)
        except urllib.error.HTTPError as e:
            if e.code == 404 or e.code == 403 and is_open():
                return None
            if i == 4:
                raise
        except OSError:
            if i == 4:
                raise
        time.sleep(1.5 * 2**i)


def once(t):
    """Each face is in the files twice, once for each side."""
    key = np.sort(np.round((t - t.min((0, 1))) * 20).astype(np.int64) @ np.array([1, 1 << 20, 1 << 40]), 1)
    _, i = np.unique(key, axis=0, return_index=True)
    t = t[np.sort(i)]
    return t[np.linalg.norm(np.cross(t[:, 1] - t[:, 0], t[:, 2] - t[:, 0]), axis=1) > 2e-3]


# Roofs on the square before a station that are its own though no platform is near: Bern's Baldachin.
SQUARE = {'8507000': [(2600132, 1199624)]}


def outline(t):
    p = shapely.polygons(np.round(t[:, :, :2], 2))
    return shapely.union_all(shapely.make_valid(p[shapely.area(p) > 0.01])).buffer(0.05).buffer(-0.05)


def belongs(shape, kind, name, plats, tracks, known, stop):
    """Whether a building is the station's: a roof over its platforms or tracks, a hall, a house already known as a station's, or one that stands on a platform."""
    if name in known:
        return True
    if shape.area < 6:
        return False
    on = shape.intersection(plats).area
    if kind in CANOPY:
        return on > max(3, 0.05 * shape.area) or shape.intersection(tracks).length > 6 and shape.distance(plats) < 25
    return on > 0.4 * shape.area or on > 60 and shape.intersection(tracks).length > 25


def fetch_station(s, known):
    core = shapely.union_all([p for p, under in s['platforms'] if not under])
    pts = shapely.MultiPoint([(x, y) for x, y, *_ in s['places']]) if s['places'] else shapely.Point()
    square = shapely.MultiPoint(SQUARE.get(s['key'], []))
    near = shapely.union_all(
        [core.buffer(22), square.buffer(2), pts.buffer(45 if s['kind'] == 'funicular' or core.is_empty else 12)]
    )
    f = OUT / f"{s['key']}.npz"
    if f.exists():
        return
    r = rails()
    plain = [k for k in rail_tree().query(near) if not r['under'][k]]
    tracks = shapely.union_all(r['line'][plain]) if plain else shapely.LineString()
    found = {}
    have = []
    b = near.bounds
    lon, lat = to_lonlat([b[0], b[2], b[0], b[2]], [b[1], b[1], b[3], b[3]])
    w, so, e, n = math.radians(min(lon)), math.radians(min(lat)), math.radians(max(lon)), math.radians(max(lat))
    for name, base, reg, k in sets():
        dx, dy = (reg[2] - reg[0]) / k, (reg[3] - reg[1]) / k
        for x in range(max(0, int((w - reg[0]) // dx)), min(k - 1, int((e - reg[0]) // dx)) + 1):
            for y in range(max(0, int((so - reg[1]) // dy)), min(k - 1, int((n - reg[1]) // dy)) + 1):
                ex, ny = to_lv95(
                    np.degrees(reg[0] + (x + np.array([0, 1])) * dx), np.degrees(reg[1] + (y + np.array([0, 1])) * dy)
                )
                if not near.intersects(shapely.box(ex[0], ny[0], ex[1], ny[1])):
                    continue
                raw = fetch(f'{base}{k.bit_length() - 1}/{x}/{y}.b3dm')
                for gid, kind, t in b3dm(raw) if raw else []:
                    if gid and gid in found:
                        continue
                    t = lv95(t.reshape(-1, 3)).reshape(-1, 3, 3)
                    lo, hi = t.min((0, 1)), t.max((0, 1))
                    if not near.intersects(shapely.box(lo[0], lo[1], hi[0], hi[1])):
                        continue
                    t = once(t)
                    if len(t) == 0:
                        continue
                    o = outline(t)
                    if not (kind in CANOPY and o.intersects(square)) and (
                        not belongs(o, kind, gid, core, tracks, known, pts)
                        and not (s['kind'] == 'funicular' or core.is_empty)
                        or (s['kind'] == 'funicular' or core.is_empty)
                        and not (gid in known or o.distance(pts) < 14 and o.area > 12)
                    ):
                        continue
                    # (the older set has the same house again, and Landquart's is there twice)
                    same = [(o.intersection(q).area, q.area, m) for q, m in have]
                    if (
                        any(i > 0.7 * max(o.area, a) for i, a, _ in same)
                        or sum(i for i, _, m in same if m != name) > 0.6 * o.area
                    ):
                        continue
                    have.append((o, name))
                    found[gid or f'?{len(found)}'] = (kind, name, t)
    OUT.mkdir(parents=True, exist_ok=True)
    keys = list(found)
    tmp = f.with_suffix('.tmp.npz')
    np.savez_compressed(
        tmp,
        ids=np.array(keys, str),
        kinds=np.array([found[k][0] for k in keys], str),
        sets=np.array([found[k][1] for k in keys], str),
        tris=np.concatenate([found[k][2] for k in keys]) if keys else np.zeros((0, 3, 3)),
        counts=np.array([len(found[k][2]) for k in keys], int),
    )
    tmp.rename(f)


def load(key):
    """[{'id', 'kind', 'set', 'tris'}]"""
    f = OUT / f'{key}.npz'
    if not f.exists():
        return []
    z = np.load(f)
    at = np.concatenate([[0], np.cumsum(z['counts'])])
    return [
        dict(id=str(i), kind=str(k), set=str(s), tris=z['tris'][at[j] : at[j + 1]])
        for j, (i, k, s) in enumerate(zip(z['ids'], z['kinds'], z['sets']))
    ]


def known():
    return {
        i for v in json.loads((ROOT / 'data/map/station-buildings.json').read_text())['stations'].values() for i in v
    }


if __name__ == '__main__':
    from concurrent.futures import ThreadPoolExecutor

    every = [s for s in stations() if len(sys.argv) < 2 or s['name'] in sys.argv[1:] or s['key'] in sys.argv[1:]]
    ids = known()
    done = [0, 0]
    began = time.time()
    sets()

    def one(s):
        try:
            fetch_station(s, ids)
        except Exception as e:
            done[1] += 1
            print(s['key'], s['name'], repr(e)[:200], flush=True)
        done[0] += 1
        if done[0] % 50 == 0:
            print(done, len(every), round(time.time() - began), 's', flush=True)

    with ThreadPoolExecutor(4) as pool:
        list(pool.map(one, every))
    print('done', done, round(time.time() - began), 's')
    if done[1]:
        sys.exit(f'{done[1]} stations are missing: run it again')
    if len(every) < 12:
        for s in every:
            for b in load(s['key']):
                print(
                    s['name'],
                    b['id'][:11],
                    b['kind'],
                    b['set'],
                    len(b['tris']),
                    b['tris'].min((0, 1)).round(1),
                    b['tris'].max((0, 1)).round(1),
                )
