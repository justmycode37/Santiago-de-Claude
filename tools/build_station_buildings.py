"""Find which swissBUILDINGS3D 3.0 buildings belong to train stations (data/map/station-buildings.json)."""

import argparse, datetime, functools, json, math, os, re, sys
from concurrent.futures import ThreadPoolExecutor
import numpy as np, shapely
from shapely.geometry import LineString, MultiPoint, Polygon, box

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from tool_lib import (
    ROOT,
    TileFetch,
    atomic_write,
    decode_b3dm,
    ecef_to_geodetic,
    load_js_obj,
    local_proj,
    read_js,
    tile_leaves,
)

OUT, BASE = (
    os.path.join(ROOT, 'data/map', 'station-buildings.json'),
    'https://3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/',
)
ATTRIBUTION, PAD, OWN, OPEN, MIN_SIZE, MIN_SHELTER, CANOPY = (
    ['© swisstopo (swissBUILDINGS3D 3.0)'],
    40,
    0.4,
    0.25,
    40,
    12,
    {'Offenes Gebaeude', 'Flugdach'},
)
_region = lambda a, b, kx, ky, r: [
    math.radians((a if i % 2 == 0 else b) + r[i] / (kx if i % 2 == 0 else ky)) for i in range(4)
]
_polys = lambda rs: [Polygon(r[0], r[1:]).buffer(0) for r in rs if len(r[0]) >= 3]


def load_stations(keys=None):
    s3d, folder = os.path.join(ROOT, 'data/stations3d'), os.path.join(ROOT, 'data/stations3d', 'layouts')
    return [
        {
            'key': k,
            'origin': m['origin'],
            'doors': [e['xy'] for e in m.get('entrances', []) if e.get('level', 0) >= -0.5],
            'footprint': [
                [a['ring'], *a.get('holes', [])]
                for a in m['areas']
                if a['level'] >= 0 and a['kind'] in ('platform', 'floor')
            ],
        }
        for k in sorted(set(load_js_obj(os.path.join(s3d, 'index.js')).values()))
        if keys is None or k in keys
        for _, m in (read_js(os.path.join(s3d, k + '.js')),)
    ] + [
        {
            'key': 'rail-' + uic,
            'origin': s['origin'],
            'doors': [],
            'structures': own,
            'footprint': [r for lv, r in s['slabs'] if lv >= 0 and r] + own,
            'tracks': [l for lv, l, _ in s['tracks'] if lv >= 0 and len(l) >= 2],
        }
        for f in sorted(os.listdir(folder))
        if re.fullmatch(r'\d{5}\.json', f)
        for uic, s in json.load(open(os.path.join(folder, f), encoding='utf8'))['stations'].items()
        if keys is None or 'rail-' + uic in keys
        for own in ([r[1] for r in s['rooms'] if r[0] >= 0 and r[3] in ('building', 'roof') and r[1]],)
    ]


@functools.lru_cache(maxsize=256)
def buildings(data):
    parts, bt_ref = {}, None
    for bt, _, bid, pts, faces in decode_b3dm(data):
        bt_ref = bt
        pl, fl = parts.setdefault(bid, ([], []))
        fl.append(faces + sum(len(q) for q in pl))
        pl.append(pts)
    field = lambda name, i: bt_ref[name][i] if bt_ref and name in bt_ref and i < len(bt_ref[name]) else None
    return [
        {
            'id': field('gml:id', bid),
            'ecef': np.concatenate(pts),
            'faces': np.concatenate(faces),
            'kind': field('OBJEKTART', bid),
        }
        for bid, (pts, faces) in parts.items()
    ]


def owned(st, fetch):
    lng0, lat0, (kx, ky) = *st['origin'], local_proj(*st['origin'])
    footprint, doors = shapely.union_all(polygons := _polys(st['footprint'])), MultiPoint(st['doors'])
    if footprint.is_empty and doors.is_empty:
        return []
    structures, tracks = (
        _polys(st.get('structures', [])),
        shapely.union_all([LineString(line) for line in st.get('tracks', [])]),
    )
    overhang = footprint.union(
        shapely.union_all([p for p in polygons if not tracks.is_empty and p.buffer(-1.8).is_empty]).buffer(1.5)
    )
    search = overhang.union(doors)
    x0, y0, x1, y1 = (v + s * PAD for v, s in zip(search.bounds, (-1, -1, 1, 1)))
    shapely.prepare(search)
    seen, chosen = set(), set()
    for b in (
        b
        for u in tile_leaves(fetch, BASE, _region(lng0, lat0, kx, ky, (x0, y0, x1, y1)))
        for b in buildings(fetch(u))
        if b['id'] and b['id'] not in seen
    ):
        seen.add(b['id'])
        x, y = ((c - o) * k for c, o, k in zip(ecef_to_geodetic(b['ecef'])[:2], (lng0, lat0), (kx, ky)))
        if (
            x.max() < x0
            or x.min() > x1
            or y.max() < y0
            or y.min() > y1
            or not search.intersects(box(x.min(), y.min(), x.max(), y.max()))
        ):
            continue
        proj = shapely.polygons(np.round(np.column_stack([x, y]), 2)[b['faces']])
        if (size := (ol := shapely.union_all(proj[shapely.area(proj) > 0])).area) < MIN_SHELTER:
            continue
        canopy, overlap = b['kind'] in CANOPY, ol.intersection(footprint).area / size
        if (
            (size >= MIN_SIZE and (overlap >= (OPEN if canopy else OWN) or ol.intersects(doors)))
            or any(ol.intersection(p).area >= max(0.75 * p.area, 0.25 * size) for p in structures)
            or (
                canopy
                and overlap >= 0.05
                and not tracks.is_empty
                and ol.distance(tracks) <= 8
                and ol.intersection(overhang).area >= 0.5 * size
            )
        ):
            chosen.add(b['id'])
    return sorted(chosen)


def prefetch(st, fetch):
    try:
        if pts := [p for r in st['footprint'] for ring in r for p in ring] + list(st['doors']):
            lng0, lat0, (xs, ys) = *st['origin'], zip(*pts)
            for url in tile_leaves(
                fetch,
                BASE,
                _region(
                    lng0, lat0, *local_proj(lng0, lat0), (min(xs) - PAD, min(ys) - PAD, max(xs) + PAD, max(ys) + PAD)
                ),
            ):
                fetch(url)
    except Exception:
        pass


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    for k, kw in (
        ('--keys', {'default': ''}),
        ('--cache', {'default': os.path.join(ROOT, '.cache', 'swissbuildings3d')}),
        ('--fetchers', {'type': int, 'default': 8}),
    ):
        ap.add_argument(k, **kw)
    a = ap.parse_args()
    stations, fetch = (
        load_stations(keys := {k for k in a.keys.split(',') if k} or None),
        TileFetch(a.cache, BASE, refresh_root=True),
    )
    found, failed = (
        (dict(json.load(open(OUT, encoding='utf8'))['stations']) if keys and os.path.exists(OUT) else {}),
        [],
    )
    with ThreadPoolExecutor(a.fetchers) as pool:
        for i, st in enumerate(stations):
            try:
                found[st['key']] = owned(st, fetch)
            except Exception as e:
                print(f'{st["key"]}: failed ({e})', file=sys.stderr)
                failed.append(st['key'])
                continue
            print(f'[{i + 1}/{len(stations)}] {st["key"]}: {len(found[st["key"]])} buildings', flush=True)
            for nxt in stations[i + 1 : i + 3] if i == 0 else stations[i + 2 : i + 3]:
                pool.submit(prefetch, nxt, fetch)
    if failed:
        sys.exit(f'{len(failed)} stations failed ({", ".join(failed[:10])}). Downloads kept: run again to retry.')
    out = {k: v for k, v in sorted(found.items()) if v}
    atomic_write(
        OUT,
        json.dumps(
            {'built': datetime.date.today().isoformat(), 'attribution': ATTRIBUTION, 'stations': out},
            separators=(',', ':'),
        )
        + '\n',
    )
    print(f'{len(out)} stations, {len({i for v in out.values() for i in v})} buildings in {os.path.relpath(OUT, ROOT)}')


if __name__ == '__main__':
    main()
