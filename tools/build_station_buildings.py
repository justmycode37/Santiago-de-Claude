"""Find which swissBUILDINGS3D 3.0 buildings belong to train stations (data/station-buildings.json).

Usage:
  python tools/build_station_buildings.py --cache .cache/swissbuildings3d
  python tools/build_station_buildings.py --keys zurich,rail-8503016
"""
import argparse, datetime, functools, json, math, os, re, sys
from concurrent.futures import ThreadPoolExecutor
import numpy as np
import shapely
from shapely.geometry import LineString, MultiPoint, Polygon, box

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from tool_lib import ROOT, TileFetch, decode_b3dm, ecef_to_geodetic, local_proj, read_js, tile_leaves

OUT = os.path.join(ROOT, 'data', 'station-buildings.json')
BASE = 'https://3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/'
ATTRIBUTION = ['© swisstopo (swissBUILDINGS3D 3.0)']
PAD, OWN, OPEN, MIN_SIZE, MIN_SHELTER = 40, 0.4, 0.25, 40, 12
CANOPY = {'Offenes Gebaeude', 'Flugdach'}


def detailed_stations():
    index = json.loads(re.search(r'=\s*(\{.*\})', open(os.path.join(ROOT, 'stations3d', 'index.js'), encoding='utf8').read()).group(1))
    out = []
    for key in sorted(set(index.values())):
        _, model = read_js(os.path.join(ROOT, 'stations3d', key + '.js'))
        rings = [[a['ring'], *a.get('holes', [])] for a in model['areas'] if a['level'] >= 0 and a['kind'] in ('platform', 'floor')]
        doors = [e['xy'] for e in model.get('entrances', []) if e.get('level', 0) >= -0.5]
        out.append({'key': key, 'origin': model['origin'], 'footprint': rings, 'doors': doors})
    return out


def layout_stations(keys=None):
    out, folder = [], os.path.join(ROOT, 'stations3d', 'layouts')
    for f in sorted(os.listdir(folder)):
        if not re.fullmatch(r'\d{5}\.json', f):
            continue
        pack = json.load(open(os.path.join(folder, f), encoding='utf8'))
        for uic, s in pack['stations'].items():
            key = 'rail-' + uic
            if keys is not None and key not in keys:
                continue
            floors = [rings for level, rings in s['slabs'] if level >= 0 and rings]
            own = [room[1] for room in s['rooms'] if room[0] >= 0 and room[3] in ('building', 'roof') and room[1]]
            tracks = [line for level, line, _ in s['tracks'] if level >= 0 and len(line) >= 2]
            out.append({'key': key, 'origin': s['origin'], 'footprint': floors + own, 'doors': [], 'structures': own, 'tracks': tracks})
    return out


@functools.lru_cache(maxsize=256)
def buildings(data):
    parts, bt_ref = {}, None
    for bt, _, bid, pts, faces in decode_b3dm(data):
        bt_ref = bt
        p_list, f_list = parts.setdefault(bid, [[], []])
        base = sum(len(q) for q in p_list)
        p_list.append(pts)
        f_list.append(faces + base)
    if not parts:
        return []
    field = lambda name, i: bt_ref[name][i] if name in bt_ref and i < len(bt_ref[name]) else None
    return [{'id': field('gml:id', bid), 'ecef': np.concatenate(pts), 'faces': np.concatenate(faces),
             'kind': field('OBJEKTART', bid)} for bid, (pts, faces) in parts.items()]


def owned(st, fetch):
    lng0, lat0 = st['origin']
    kx, ky = local_proj(lng0, lat0)
    polygons = [Polygon(r[0], r[1:]).buffer(0) for r in st['footprint'] if len(r[0]) >= 3]
    footprint, doors = shapely.union_all(polygons), MultiPoint(st['doors'])
    if footprint.is_empty and doors.is_empty:
        return []
    structures = [Polygon(r[0], r[1:]).buffer(0) for r in st.get('structures', [])]
    tracks = shapely.union_all([LineString(line) for line in st.get('tracks', [])])
    strips = [p for p in polygons if not tracks.is_empty and p.buffer(-1.8).is_empty]
    overhang = footprint.union(shapely.union_all(strips).buffer(1.5))
    search = overhang.union(doors)
    x0, y0, x1, y1 = (v + s * PAD for v, s in zip(search.bounds, (-1, -1, 1, 1)))
    shapely.prepare(search)
    region = [math.radians(lng0 + x0 / kx), math.radians(lat0 + y0 / ky), math.radians(lng0 + x1 / kx), math.radians(lat0 + y1 / ky)]
    seen, chosen = set(), set()
    for url in tile_leaves(fetch, BASE, region):
        for b in buildings(fetch(url)):
            if not b['id'] or b['id'] in seen:
                continue
            seen.add(b['id'])
            lon, lat, _ = ecef_to_geodetic(b['ecef'])
            x, y = (lon - lng0) * kx, (lat - lat0) * ky
            if x.max() < x0 or x.min() > x1 or y.max() < y0 or y.min() > y1:
                continue
            if not search.intersects(box(x.min(), y.min(), x.max(), y.max())):
                continue
            projected = shapely.polygons(np.round(np.column_stack([x, y]), 2)[b['faces']])
            outline = shapely.union_all(projected[shapely.area(projected) > 0])
            size = outline.area
            if size < MIN_SHELTER:
                continue
            canopy = b['kind'] in CANOPY
            overlap = outline.intersection(footprint).area / size
            mine = size >= MIN_SIZE and (overlap >= (OPEN if canopy else OWN) or outline.intersects(doors))
            if not mine:
                mine = any(outline.intersection(part).area >= max(0.75 * part.area, 0.25 * size) for part in structures)
            if not mine and canopy and overlap >= 0.05 and not tracks.is_empty:
                mine = outline.distance(tracks) <= 8 and outline.intersection(overhang).area >= 0.5 * size
            if mine:
                chosen.add(b['id'])
    return sorted(chosen)


def prefetch(st, fetch):
    try:
        lng0, lat0 = st['origin']
        kx, ky = local_proj(lng0, lat0)
        pts = [p for r in st['footprint'] for ring in r for p in ring] + list(st['doors'])
        if not pts:
            return
        xs, ys = [p[0] for p in pts], [p[1] for p in pts]
        x0, y0, x1, y1 = min(xs) - PAD, min(ys) - PAD, max(xs) + PAD, max(ys) + PAD
        for url in tile_leaves(fetch, BASE, [math.radians(lng0 + x0 / kx), math.radians(lat0 + y0 / ky),
                                             math.radians(lng0 + x1 / kx), math.radians(lat0 + y1 / ky)]):
            fetch(url)
    except Exception:
        pass


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    ap.add_argument('--keys', default='', help='only these station keys (comma-separated); the others are kept')
    ap.add_argument('--cache', default=os.path.join(ROOT, '.cache', 'swissbuildings3d'))
    ap.add_argument('--fetchers', type=int, default=8, help='tiles downloaded at once ahead of the matching')
    a = ap.parse_args()
    keys = {k for k in a.keys.split(',') if k} or None
    stations = [s for s in detailed_stations() if keys is None or s['key'] in keys] + layout_stations(keys)
    fetch = TileFetch(a.cache, BASE, refresh_root=True)
    found = dict(json.load(open(OUT, encoding='utf8'))['stations']) if keys and os.path.exists(OUT) else {}
    failed = []
    with ThreadPoolExecutor(a.fetchers) as pool:
        for i, st in enumerate(stations):
            try:
                found[st['key']] = owned(st, fetch)
            except Exception as e:
                print(f'{st["key"]}: failed ({e})', file=sys.stderr)
                failed.append(st['key'])
                continue
            print(f'[{i + 1}/{len(stations)}] {st["key"]}: {len(found[st["key"]])} buildings', flush=True)
            for nxt in stations[i + 1:i + 3] if i == 0 else stations[i + 2:i + 3]:
                pool.submit(prefetch, nxt, fetch)
    if failed:
        sys.exit(f'{len(failed)} stations failed ({", ".join(failed[:10])}). Downloads kept: run again to retry.')
    stations_out = {k: v for k, v in sorted(found.items()) if v}
    with open(OUT, 'w', encoding='utf8') as f:
        json.dump({'built': datetime.date.today().isoformat(), 'attribution': ATTRIBUTION, 'stations': stations_out}, f, separators=(',', ':'))
        f.write('\n')
    print(f'{len(stations_out)} stations, {len({i for v in stations_out.values() for i in v})} buildings in {os.path.relpath(OUT, ROOT)}')


if __name__ == '__main__':
    main()
