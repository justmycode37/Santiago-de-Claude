"""What OpenStreetMap knows round the stations: stairs, paths under and over the tracks, lifts, masts, benches, shelters, platforms, roofs, points, buffers."""

import json, subprocess, sys
import numpy as np
from sources import CACHE, SRC

RAW, OUT = CACHE / 'raw/ch.osm.pbf', SRC / 'osm.json'
NODE = {
    ('highway', 'elevator'),
    ('power', 'catenary_mast'),
    ('power', 'catenary_portal'),
    ('railway', 'switch'),
    ('railway', 'buffer_stop'),
    ('amenity', 'bench'),
    ('amenity', 'shelter'),
    ('amenity', 'clock'),
    ('amenity', 'vending_machine'),
    ('railway', 'subway_entrance'),
    ('railway', 'train_station_entrance'),
    ('amenity', 'waste_basket'),
}
WAY = {
    ('highway', 'steps'),
    ('highway', 'footway'),
    ('highway', 'pedestrian'),
    ('highway', 'path'),
    ('highway', 'corridor'),
    ('highway', 'elevator'),
    ('railway', 'platform'),
    ('railway', 'platform_edge'),
    ('public_transport', 'platform'),
    ('building', 'roof'),
    ('amenity', 'shelter'),
    ('amenity', 'bench'),
    ('power', 'catenary_portal'),
}
KEYS = (
    'highway',
    'railway',
    'public_transport',
    'amenity',
    'building',
    'power',
    'conveying',
    'tunnel',
    'bridge',
    'layer',
    'level',
    'width',
    'step_count',
    'incline',
    'ref',
    'local_ref',
    'covered',
    'indoor',
    'area',
    'train',
    'tram',
    'bus',
    'vending',
    'backrest',
    'direction',
    'ramp',
    'handrail',
    'surface',
    'height',
    'name',
    'support',
    'material',
    'subway',
    'funicular',
    'light_rail',
    'ferry',
    'aerialway',
    'roof:shape',
    'roof:material',
)


def cells():
    """Squares of 0.001° within some 150 m of a station."""
    from catalogue import stations, to_lonlat
    import shapely

    out = set()
    for s in stations():
        shapes = [p for p, _ in s['platforms']] + [shapely.Point(x, y) for x, y, *_ in s['places']]
        for g in shapes:
            c = shapely.get_coordinates(shapely.segmentize(g, 60))
            lon, lat = to_lonlat(c[:, 0], c[:, 1])
            for a, b in {(int(x * 1000), int(y * 1000)) for x, y in zip(lon, lat)}:
                out.update((a + i, b + j) for i in (-2, -1, 0, 1, 2) for j in (-1, 0, 1))
    return out


def download():
    if RAW.exists():
        return
    # (a part of it goes on where it stopped, and only the whole one gets the name)
    part = RAW.with_suffix('.part')
    part.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(
        [
            'curl',
            '-fsL',
            '-A',
            'curl/8',
            '-C',
            '-',
            '--retry',
            '20',
            '--retry-all-errors',
            '--speed-time',
            '30',
            '--speed-limit',
            '5000',
            '-o',
            str(part),
            'https://download.geofabrik.de/europe/switzerland-latest.osm.pbf',
        ],
        check=True,
    )
    part.rename(RAW)


def fetch(again=False, keep_raw=False):
    import osmium
    from catalogue import to_lv95

    if OUT.exists() and not again:
        return
    download()
    near, nodes, ways = cells(), [], []
    keep = lambda t: {k: t[k] for k in KEYS if k in t}
    f = (
        osmium.FileProcessor(str(RAW), osmium.osm.NODE | osmium.osm.WAY)
        .with_locations('sparse_mem_array')
        .with_filter(osmium.filter.TagFilter(*(NODE | WAY)))
    )
    for o in f:
        if o.is_node():
            if (int(o.location.lon * 1000), int(o.location.lat * 1000)) in near:
                nodes.append([o.id, o.location.lon, o.location.lat, keep(o.tags)])
        elif o.is_way():
            p = [(n.ref, n.lon, n.lat) for n in o.nodes if n.location.valid()]
            if len(p) > 1 and any((int(x * 1000), int(y * 1000)) in near for _, x, y in p):
                ways.append([o.id, [q[0] for q in p], [q[1:] for q in p], keep(o.tags)])
    e, n = to_lv95([p[1] for p in nodes], [p[2] for p in nodes])
    nodes = [[i, round(x, 2), round(y, 2), t] for (i, _, _, t), x, y in zip(nodes, e, n)]
    done = []
    for i, ref, p, t in ways:
        e, n = to_lv95([q[0] for q in p], [q[1] for q in p])
        done.append([i, ref, [[round(x, 2), round(y, 2)] for x, y in zip(e, n)], t])
    OUT.write_text(json.dumps({'nodes': nodes, 'ways': done}, ensure_ascii=False, separators=(',', ':')))
    print(len(nodes), 'nodes', len(done), 'ways', OUT.stat().st_size)
    if not keep_raw:
        RAW.unlink()
