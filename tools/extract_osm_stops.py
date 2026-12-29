#!/usr/bin/env python3
"""Extract bus/tram stop poles, nearby road/tram segments, and off-street platform levels from OSM PBF."""

import csv, json, math, sys, osmium

BUS_ROADS = set(
    'motorway motorway_link trunk trunk_link primary primary_link secondary secondary_link '
    'tertiary tertiary_link unclassified residential living_street service busway bus_guideway road'.split()
)
CELL = 0.0005
cell = lambda lon, lat: (int(math.floor(lon / CELL)), int(math.floor(lat / CELL)))
stop_modes = lambda t: (
    (
        'b'
        if t.get('highway') == 'bus_stop' or t.get('bus') in ('yes', 'designated') or t.get('trolleybus') == 'yes'
        else ''
    )
    + (
        'm'
        if t.get('railway') == 'tram_stop' or t.get('tram') in ('yes', 'designated') or t.get('light_rail') == 'yes'
        else ''
    )
)
oneway_of = lambda t: (
    0
    if t.get('oneway:bus') == 'no' or t.get('oneway:psv') == 'no' or t.get('busway') == 'opposite_lane'
    else 1
    if (v := t.get('oneway', '')) in ('yes', '1', 'true')
    or (t.get('junction') in ('roundabout', 'circular') and v != 'no')
    else (-1 if v == '-1' else 0)
)


def main(pbf, traffic_csv, out_path):
    interest = {
        cell(float(r['wgs84East']), float(r['wgs84North']))
        for r in csv.DictReader(open(traffic_csv, encoding='utf-8-sig'), delimiter=';')
        if r['uicCountryCode'] == '85' and r['wgs84East']
    }
    stops, levels = [], []
    for o in (
        osmium.FileProcessor(pbf)
        .with_locations()
        .with_areas()
        .with_filter(osmium.filter.KeyFilter('highway', 'railway', 'public_transport'))
    ):
        t = o.tags
        if (
            'platform' in (t.get('public_transport'), t.get('railway'))
            and t.get('level') not in (None, '0')
            and (o.is_node() or o.is_way() or (o.is_area() and not o.from_way()))
        ):
            locs = (
                [o.location]
                if o.is_node()
                else [n.location for n in o.nodes]
                if o.is_way()
                else [n.location for ring in o.outer_rings() for n in ring]
            )
            xs, ys = zip(*([(n.lon, n.lat) for n in locs if n.valid()] or [(0, 0)]))
            levels.append(
                {
                    'tags': {k: t[k] for k in ('level', 'ref', 'local_ref', 'uic_ref') if k in t},
                    'bounds': {'minlon': min(xs), 'minlat': min(ys), 'maxlon': max(xs), 'maxlat': max(ys)},
                }
            )
        if not (
            (
                t.get('highway') == 'bus_stop'
                or t.get('railway') == 'tram_stop'
                or t.get('public_transport') in ('platform', 'stop_position')
            )
            and (modes := stop_modes(t))
        ):
            continue
        pts = (
            ([o.location] if o.location.valid() else ())
            if o.is_node()
            else [n.location for n in o.nodes if n.location.valid()]
            if o.is_way()
            else ()
        )
        if not pts:
            continue
        lon, lat = sum(p.lon for p in pts) / len(pts), sum(p.lat for p in pts) / len(pts)
        kind = 's' if t.get('public_transport') == 'stop_position' else 'p'
        stops.append(
            [
                round(lon, 7),
                round(lat, 7),
                kind,
                t.get('name', ''),
                t.get('local_ref') or t.get('ref', ''),
                t.get('uic_ref', ''),
                modes,
            ]
        )
        if kind == 'p':
            interest.add(cell(lon, lat))
    print(f'{len(stops)} OSM stop objects, {len(levels)} platforms off street level', file=sys.stderr)
    near, roads = {(x + dx, y + dy) for x, y in interest for dx in (-1, 0, 1) for dy in (-1, 0, 1)}, []
    for w in (
        osmium.FileProcessor(pbf, osmium.osm.NODE | osmium.osm.WAY)
        .with_locations()
        .with_filter(osmium.filter.KeyFilter('highway', 'railway'))
    ):
        t, hw = w.tags, w.tags.get('highway')
        kind = (
            't'
            if t.get('railway') == 'tram'
            else 'r'
            if hw in BUS_ROADS or (hw == 'pedestrian' and (t.get('bus') or t.get('psv')) in ('yes', 'designated'))
            else None
        )
        if not w.is_way() or not kind:
            continue
        ow, pts = (0 if kind == 't' else oneway_of(t)), [(n.lon, n.lat) for n in w.nodes if n.location.valid()]
        for a, b in zip(pts, pts[1:]):
            steps = max(1, int(math.hypot(b[0] - a[0], b[1] - a[1]) / (CELL / 2)))
            if any(
                cell(a[0] + (b[0] - a[0]) * i / steps, a[1] + (b[1] - a[1]) * i / steps) in near
                for i in range(steps + 1)
            ):
                roads.append([round(a[0], 7), round(a[1], 7), round(b[0], 7), round(b[1], 7), kind, ow])
    print(f'{len(roads)} road / track segments near stops', file=sys.stderr)
    json.dump(
        {'source': pbf.replace('\\', '/').rsplit('/', 1)[-1], 'elements': levels, 'stops': stops, 'roads': roads},
        open(out_path, 'w', encoding='utf-8'),
        ensure_ascii=False,
        separators=(',', ':'),
    )


if __name__ == '__main__':
    main(*sys.argv[1:4])
