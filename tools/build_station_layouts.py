"""Build national display-only station layouts under data/stations3d/layouts/. See docs/station3d-solid.md."""

import argparse, csv, hashlib, json, math, re, sys
from collections import Counter, defaultdict
from pathlib import Path
import osmium, shapely
from shapely import STRtree
from shapely.affinity import affine_transform
from shapely.geometry import LineString, MultiPoint, Point, Polygon, box, shape
from shapely.ops import unary_union

sys.path.insert(0, str(Path(__file__).resolve().parent))
from tool_lib import load_js_obj, local_proj  # noqa: E402

ROOT, DEST = (
    Path(__file__).resolve().parents[1],
    Path(__file__).resolve().parents[1] / 'data' / 'stations3d' / 'layouts',
)
_TAGS = [
    (k, v)
    for k, vs in (
        (
            'railway',
            (
                'rail',
                'narrow_gauge',
                'light_rail',
                'tram',
                'funicular',
                'platform',
                'platform_edge',
                'station',
                'halt',
                'subway',
            ),
        ),
        ('construction', ('rail', 'narrow_gauge')),
        ('public_transport', ('platform',)),
        ('building', ('train_station', 'transportation', 'roof')),
        ('highway', ('footway', 'steps', 'elevator', 'pedestrian', 'path')),
        ('indoor', ('room', 'area', 'corridor', 'wall')),
        ('entrance', ('main',)),
    )
    for v in vs
]
_EXTRA = [
    (k, v)
    for k, vs in (
        ('building', ('yes', 'service', 'public')),
        ('amenity', ('shelter',)),
        ('railway', ('crossing', 'level_crossing')),
    )
    for v in vs
]
catalogue = lambda routed: {
    u: v for u, v in load_js_obj(ROOT / 'data/stops/platforms.js')['stops'].items() if v[1] == 't' and u not in routed
}
level_list = lambda value: [float(v) for v in (value or '').split(';') if re.fullmatch(r'-?\d+(?:\.\d+)?', v)]
coordinates = lambda line, ring=False: [[round(x, 1), round(y, 1)] for x, y in line.coords][: -1 if ring else None]
rings_of = lambda p: [coordinates(p.exterior, True)] + [coordinates(r, True) for r in p.interiors]
polygonal = lambda g: (
    shapely.make_valid(p) if not (p := Polygon(g) if isinstance(g, LineString) and g.is_ring else g).is_valid else p
)
_around = lambda edges: (lambda a, b, c, d: (a - 0.004, b - 0.003, c + 0.004, d + 0.003))(
    *MultiPoint([(e[0] / 1e5, e[1] / 1e5) for e in edges]).bounds
)
outline_signature = lambda poly: hashlib.sha256(
    shapely.to_wkb(Polygon(*rings_of(poly.simplify(0.2))).normalize(), byte_order=1)
).hexdigest()[:24]


def parts(geom, kind):
    if not geom.is_empty:
        yield from (
            [geom] if geom.geom_type == kind else (p for ch in getattr(geom, 'geoms', ()) for p in parts(ch, kind))
        )


def _affine(origin):
    sx, sy = local_proj(*origin)
    return sx, sy, [sx, 0, 0, sy, -origin[0] * sx, -origin[1] * sy]


def read_features(pbf, tree, trackside=False):
    filt, factory = osmium.filter.TagFilter(*(_TAGS + (_EXTRA if trackside else []))), osmium.geom.WKBFactory()
    for obj in osmium.FileProcessor(str(pbf)).with_locations().with_areas(filt).with_filter(filt):
        try:
            t = obj.tags
            node_ok = (
                t.get('highway') == 'elevator'
                or t.get('amenity') == 'shelter'
                or t.get('railway') in ('station', 'halt', 'crossing', 'level_crossing')
            )
            geom = (
                Point(obj.location.lon, obj.location.lat)
                if obj.is_node() and node_ok
                else shapely.from_wkb(factory.create_linestring(obj))
                if obj.is_way()
                else shapely.from_wkb(factory.create_multipolygon(obj))
                if obj.is_area() and not obj.from_way()
                else None
            )
        except (RuntimeError, osmium.InvalidLocationError):
            continue
        if geom is not None and len(tree.query(geom)):
            yield dict(t), geom


def extract(pbf, stations, cache):
    features = [
        [t, g.wkb_hex]
        for t, g in read_features(pbf, STRtree([box(*_around(edges)) for _, _, edges in stations.values()]))
    ]
    cache.write_text(
        json.dumps([osmium.FileProcessor(str(pbf)).header.get('osmosis_replication_timestamp')[:10], features]),
        encoding='utf8',
    )
    print('Extracted', len(features), 'station-area features', flush=True)


def kerb_features(path):
    grouped = defaultdict(list)
    with path.open(encoding='utf-8-sig', newline='') as f:
        for r in csv.DictReader(f, delimiter=';'):
            if r['geopos']:
                y, x = map(float, r['geopos'].split(','))
                grouped[(r['haltekante_fid'], r['kundengleisnr'], r['bps'])].append(
                    (float(r['punkt_stationierung']), x, y)
                )
    for (_, ref, station_name), points in grouped.items():
        chains = []
        for dist, x, y in sorted(set(points)):
            cand = [
                (gap, ch)
                for ch in chains
                if 0 < dist - ch[-1][0] <= 2
                and (gap := math.hypot((ch[-1][1] - x) * 76000, (ch[-1][2] - y) * 110540)) < 2.1
            ]
            min(cand, key=lambda item: item[0])[1].append((dist, x, y)) if cand else chains.append([(dist, x, y)])
        for ch in (ch for ch in chains if len(ch) > 1):
            yield (
                {'survey': 'kerb', 'ref': ref, 'station_name': station_name},
                LineString([(x, y) for _, x, y in ch]).simplify(0.000001),
            )


def atlas_lengths(path):
    lengths = defaultdict(dict)
    with path.open(encoding='utf-8-sig', newline='') as f:
        for r in csv.DictReader(f, delimiter=';'):
            if (
                r['trafficPointElementType'] == 'BOARDING_PLATFORM'
                and r['length']
                and r['wgs84East']
                and 2 <= (L := float(r['length'])) <= 650
            ):
                lengths[r['number']][tuple(round(float(r[k]) * 1e5) for k in ('wgs84East', 'wgs84North'))] = L
    return lengths


def apply_platform_outlines(shapes, corrections, transform, anchors, uic):
    credits = set()
    for props, source in corrections:
        level, action, official = props['level'], props['action'], affine_transform(source, transform)
        if (
            not official.is_valid
            or official.geom_type != 'Polygon'
            or official.distance(anchors) > 4
            or action not in ('add', 'extend', 'replace')
            or bool(
                matches := [
                    (i, p)
                    for i, (lv, p, k) in enumerate(shapes)
                    if lv == level and k == 'outline' and p.intersection(official).area > 0.1
                ]
            )
            != (action != 'add')
            or sorted({outline_signature(p) for _, p in matches}) != props['matches']
        ):
            print(f"{uic}: skipped {props['id']}", file=sys.stderr)
            continue
        footprint = unary_union([official, *(p for _, p in matches)]) if action == 'extend' else official
        if footprint.geom_type != 'Polygon' or not footprint.is_valid:
            continue
        shapes[:] = [s for i, s in enumerate(shapes) if i not in {m[0] for m in matches}]
        if action == 'replace':
            retired = unary_union([p for _, p in matches]).buffer(0.5).difference(official.buffer(1.5))
            for i in range(len(shapes) - 1, -1, -1):
                floor, line, kind = shapes[i]
                if floor == level and kind in ('mapped-edge', 'axis') and line.intersects(retired):
                    shapes[i : i + 1] = [
                        (floor, part, kind) for part in parts(line.difference(retired), 'LineString') if part.length > 1
                    ]
        shapes.append((level, footprint, 'official'))
        credits.add(props['credit'])
    return sorted(credits)


def layout(uic, station, candidates, lengths, corrections=()):
    name, _, raw = station
    origin = [sum(e[i] for e in raw) / len(raw) / 1e5 for i in (0, 1)]
    sx, sy, transform = _affine(origin)
    anchors, candidates = (
        [Point((e[0] / 1e5 - origin[0]) * sx, (e[1] / 1e5 - origin[1]) * sy) for e in raw],
        list(candidates),
    )
    if len(raw) == 1 and len(raw[0]) == 2:
        matches = [
            affine_transform(g, transform)
            for t, g in candidates
            if isinstance(g, Point)
            and t.get('railway') in ('station', 'halt')
            and (t.get('uic_ref') == uic or t.get('name', '').casefold() == name.casefold())
        ]
        if matches and 40 < (nearest := min(matches, key=anchors[0].distance)).distance(anchors[0]) < 450:
            anchors = [nearest]
    base, floors = MultiPoint(anchors), {0}
    slabs, tracks, rooms, walls, lifts, stairs, labels, platform_shapes, railways, access, evidence = (
        [],
        [],
        [],
        [],
        [],
        [],
        [],
        [],
        [],
        [],
        set(),
    )
    for tags, source in candidates:
        g, under_construction = affine_transform(source, transform), tags.get('railway') == 'construction'
        railway = tags.get('construction') if under_construction else tags.get('railway')
        platform = railway in ('platform', 'platform_edge') or tags.get('public_transport') == 'platform'
        if (
            platform
            and railway not in ('platform', 'platform_edge')
            and (tags.get('highway') == 'bus_stop' or any(tags.get(k) == 'yes' for k in ('bus', 'tram')))
        ):
            continue
        levels = level_list(tags.get('level')) or (
            level_list(tags.get('layer')) if tags.get('bridge') == 'yes' or tags.get('tunnel') == 'yes' else []
        )
        lv = levels[0] if levels else 0
        if platform or 'survey' in tags:
            if g.distance(base) <= 90:
                if 'survey' in tags:
                    evidence.add('survey')
                gp = polygonal(g) if 'survey' not in tags and railway != 'platform_edge' else g
                near = min(range(len(raw)), key=lambda i: anchors[i].distance(g))
                lv = raw[near][4] if not levels and len(raw[near]) > 4 and raw[near][4] is not None else lv
                kind = 'kerb' if 'survey' in tags else 'mapped-edge' if railway == 'platform_edge' else 'axis'
                platform_shapes.extend(
                    [(lv, p, 'outline') for p in parts(gp, 'Polygon')]
                    + [(lv, l, kind) for l in parts(gp, 'LineString') if l.length > 1]
                )
        elif railway in ('rail', 'narrow_gauge', 'light_rail', 'tram', 'funicular', 'subway'):
            railways.append(
                (lv, g, railway, bool(levels), under_construction, tags.get('bridge') == 'yes' and 'level' not in tags)
            )
        else:
            access.append((tags, g, levels))
    credits, official_slabs = apply_platform_outlines(platform_shapes, corrections, transform, base, uic), []

    def slab(poly, lv):
        for item in (p for p in parts(poly.simplify(0.2, preserve_topology=True), 'Polygon') if p.area > 0.5):
            slabs.append([lv, rings_of(item)])
            floors.add(lv)

    if not platform_shapes:
        for point, edge in zip(anchors, raw):
            if (length := lengths.get(tuple(edge[:2]))) and (
                rails := [g for _, g, *_ in railways if isinstance(g, LineString) and g.distance(point) < 25]
            ):
                at = (rail := min(rails, key=point.distance)).project(point)
                a, b = rail.interpolate(max(0, at - 5)), rail.interpolate(min(rail.length, at + 5))
                angle = (
                    math.radians(edge[3]) if len(edge) > 3 and edge[3] is not None else math.atan2(b.x - a.x, b.y - a.y)
                )
                x, y, lv = (
                    math.sin(angle) * length / 2,
                    math.cos(angle) * length / 2,
                    (edge[4] if len(edge) > 4 and edge[4] is not None else 0),
                )
                platform_shapes.append(
                    (lv, LineString([(point.x - x, point.y - y), (point.x + x, point.y + y)]), 'length')
                )
    station_shape = shapely.GeometryCollection([base] + [g for _, g, _ in platform_shapes])
    clip, track_clip = station_shape.convex_hull.buffer(36), station_shape.convex_hull.buffer(75)
    outlines = {
        lv: unary_union(
            [g for level, g, kind in platform_shapes if level == lv and kind in ('outline', 'official')]
        ).buffer(1.5)
        for lv in {level for level, _, _ in platform_shapes}
    }
    for lv, g, kind in platform_shapes:
        kind = 'kerb' if kind == 'mapped-edge' else kind
        evidence.add('outline' if kind == 'official' else kind)
        if kind in ('outline', 'official'):
            start = len(slabs)
            slab(g, lv)
            if kind == 'official':
                if len(slabs) != start + 1:
                    raise ValueError(f'{uic}: expected one rendered slab per official platform polygon')
                official_slabs.append(start)
        else:
            if kind == 'kerb':
                walls.append([lv, coordinates(g.simplify(0.15)), 'edge'])
            if not (rem := g.difference(outlines[lv])).is_empty:
                slab(rem.buffer(1 if kind == 'kerb' else 1.7, cap_style='flat'), lv)
    near_lv = lambda g, lim: (
        n[0]
        if platform_shapes and (n := min(platform_shapes, key=lambda s: s[1].distance(g)))[1].distance(g) < lim
        else None
    )
    for base_level, g, railway, explicit, construction, bridge_layer in railways:
        if corrections and bridge_layer and isinstance(g, LineString) and g.length < 45:
            ends = [Point(g.coords[0]), Point(g.coords[-1])]
            base_level = next(
                (
                    fl
                    for fl, fp, k in platform_shapes
                    if k == 'official'
                    and all(p.distance(fp) <= 4.5 for p in ends)
                    and all(
                        any(
                            p.intersects(r.boundary)
                            for h, r, rk, _, _, sp in railways
                            if h == fl and rk == railway and not sp and isinstance(r, LineString)
                        )
                        for p in ends
                    )
                ),
                base_level,
            )
        for line in (l for l in parts(g.intersection(track_clip), 'LineString') if l.length >= 1):
            lv = base_level if explicit or (nlv := near_lv(line, 8)) is None else nlv
            tracks.append([lv, coordinates(line.simplify(0.18)), railway])
            evidence |= {'track', 'construction'} if construction else {'track'}
            floors.add(lv)
    station_buildings = [
        polygonal(g)
        for tags, g, _ in access
        if tags.get('building') in ('train_station', 'transportation') and g.intersects(clip)
    ]
    interior, path_ends, steps = (
        shapely.GeometryCollection([station_shape, *station_buildings]).buffer(10),
        defaultdict(set),
        [],
    )
    for tags, g, levels in access:
        highway, indoor = tags.get('highway'), tags.get('indoor')
        if not g.intersects(clip) or ((indoor or highway == 'elevator') and not interior.intersects(g)):
            continue
        lv = (
            levels[0]
            if levels
            else (
                -1
                if tags.get('tunnel') in ('yes', 'building_passage') and tags.get('layer') == '-1'
                else 1
                if tags.get('bridge') == 'yes' and tags.get('layer') == '1'
                else 0
            )
        )
        if highway == 'elevator' and len(levels) > 1 and isinstance(g, Point):
            lifts.append([coordinates(g)[0], sorted(set(levels))])
        elif highway == 'steps' and isinstance(g, LineString):
            steps.append((tags, g, levels))
        elif indoor == 'wall' and isinstance(g, LineString):
            walls.append([lv, coordinates(g), 'wall'])
            floors.add(lv)
        elif (
            isinstance(g, Point)
            and (tags.get('railway') in ('level_crossing', 'crossing') or tags.get('amenity') == 'shelter')
            and g.distance(base) < 45
        ):
            labels.append(
                [lv, *coordinates(g)[0], 'Shelter' if tags.get('amenity') == 'shelter' else 'Crossing', 'place']
            )
            floors.add(lv)
        elif (
            indoor
            or tags.get('building') in ('train_station', 'transportation', 'roof')
            or ((tags.get('building') or tags.get('amenity') == 'shelter') and g.distance(base) < 25)
        ):
            roof = tags.get('building') == 'roof'
            for poly in (
                p
                for p in parts(polygonal(g), 'Polygon')
                if not (roof and (not platform_shapes or not p.intersects(station_shape)))
            ):
                if indoor in ('corridor', 'area'):
                    slab(poly, lv)
                else:
                    h = (
                        float(ht[1])
                        if (ht := re.fullmatch(r'(\d+(?:\.\d+)?)\s*(?:m)?', tags.get('height', '')))
                        else (3.4 if roof else 3 if indoor else 5)
                    )
                    rooms.append(
                        [
                            lv,
                            rings_of(poly.simplify(0.25)),
                            tags.get('name', ''),
                            'roof' if roof else 'room' if indoor else 'building',
                            min(120, max(0.5, h)),
                        ]
                    )
                    floors.add(lv)
        elif (
            highway in ('footway', 'pedestrian', 'path')
            and isinstance(g, LineString)
            and (g.distance(station_shape) <= 12 or levels or tags.get('tunnel'))
        ):
            for xy in (g.coords[0], g.coords[-1]):
                path_ends[xy].add(lv)
            slab(
                polygonal(g).intersection(clip)
                if g.is_ring and tags.get('area') == 'yes'
                else g.intersection(clip).buffer(1, cap_style='flat'),
                lv,
            )
    for tags, g, levels in steps:
        start, end = path_ends[g.coords[0]], path_ends[g.coords[-1]]
        lo, hi = (
            (next(iter(start)), next(iter(end)))
            if len(start) == len(end) == 1
            else sorted(levels, reverse=tags['incline'] == 'down')
            if len(levels) == 2 and tags.get('incline') in ('up', 'down')
            else (0, 0)
        )
        if lo != hi and g.length > 1 and clip.covers(g):
            stairs.append(
                [
                    lo,
                    hi,
                    coordinates(g.simplify(0.1)),
                    'escalator' if tags.get('conveying') in ('yes', 'forward', 'backward', 'reversible') else 'stairs',
                ]
            )
            floors.update((lo, hi))
    lifts = [l for l in ([xy, [lv for lv in stops if lv in floors]] for xy, stops in lifts) if len(l[1]) > 1]
    for edge, point in zip(raw, anchors):
        labels.append(
            [
                lv := (edge[4] if len(edge) > 4 and edge[4] is not None else near_lv(point, 12)) or 0,
                *coordinates(point)[0],
                (edge[2] if len(edge) > 2 and edge[2] else '') or name,
            ]
        )
        floors.add(lv)
    return dict(
        name=name,
        origin=origin,
        bbox=[round(v, 1) for v in track_clip.bounds],
        levels=sorted(floors),
        slabs=slabs,
        walls=walls,
        rooms=rooms,
        tracks=tracks,
        stairs=stairs,
        lifts=lifts,
        labels=labels,
        evidence=sorted(evidence),
        **({'officialSlabs': official_slabs, 'outlineSources': credits} if official_slabs else {}),
    )


def build(stations, cache, kerbs, border_cache, traffic, baseline_output=None, pbf=None):
    lengths, (date, raw) = atlas_lengths(traffic), json.loads(cache.read_text(encoding='utf8'))
    features, names = (
        [(tags, shapely.from_wkb(wkb)) for tags, wkb in raw],
        {st[0].casefold(): uic for uic, st in stations.items()},
    )
    features.extend(({**t, 'uic': names.get(t['station_name'].casefold())}, g) for t, g in kerb_features(kerbs))
    tree, load_geo = (
        STRtree([g for _, g in features]),
        lambda fn: json.loads((ROOT / 'tools/station3d_data' / fn).read_text(encoding='utf8'))['features'],
    )
    paved, corrections = (
        {f['properties']['uic']: shape(f['geometry']) for f in load_geo('trackside-surfaces.geojson')},
        defaultdict(list),
    )
    for f in load_geo('platform-outlines.geojson') if baseline_output is None else ():
        corrections[f['properties']['uic']].append((f['properties'], shape(f['geometry'])))
    buckets, first, needs_supp = (
        defaultdict(dict),
        {},
        lambda res: 'track' not in res['evidence'] or res['evidence'] == ['track'],
    )
    for uic, st in stations.items():
        around = _around(st[2])
        local = [
            features[i]
            for i in sorted(tree.query(box(*around)))
            if features[i][0].get('uic') in (None, uic) and features[i][0].get('uic_ref', uic) == uic
        ]
        first[uic] = (layout(uic, st, local, lengths[uic], corrections[uic]), local, around)
    border_cache.mkdir(parents=True, exist_ok=True)
    todo = {
        uic: tuple(float(f'{v:.6f}') for v in f[2])
        for uic, f in first.items()
        if needs_supp(f[0]) and not (border_cache / (uic + '.osm')).exists()
    }
    if todo:
        import osm_pbf

        print('Reading extracts around', len(todo), 'stations', flush=True)
        osm_pbf.api_map(todo, str(border_cache), pbf, around=True)
    for uic, st in stations.items():
        result, local, around = first.pop(uic)
        if needs_supp(result):
            sources = list(read_features(border_cache / (uic + '.osm'), STRtree([box(*around)]), trackside=True)) + [
                (t, g) for t, g in local if 'survey' in t
            ]
            extra = layout(uic, st, sources, lengths[uic], corrections[uic])
            if 'track' in extra['evidence'] and (
                'track' not in result['evidence'] or set(result['evidence']) <= set(extra['evidence'])
            ):
                result = extra
        if uic in paved and not set(result['evidence']).intersection({'outline', 'kerb', 'axis', 'length'}):
            result['slabs'].append(
                [0, [coordinates(affine_transform(paved[uic], _affine(result['origin'])[2]).exterior, True)]]
            )
            result['evidence'].append('paving')
        if not result['tracks']:
            raise ValueError(f'{uic} {st[0]} has no mapped railway')
        buckets[uic[:5]][uic] = result
    dest = baseline_output or DEST
    dest.mkdir(parents=True, exist_ok=True)
    for prefix, rows in buckets.items():
        (dest / (prefix + '.json')).write_text(
            json.dumps({'built': date, 'stations': rows}, ensure_ascii=False, separators=(',', ':'), allow_nan=False)
            + '\n',
            encoding='utf8',
        )
    (dest / 'index.js').write_text(
        'window.STATION_LAYOUT_IDS = ' + json.dumps(sorted(stations), separators=(',', ':')) + ';\n', encoding='utf8'
    )
    print(Counter(tuple(st['evidence']) for rows in buckets.values() for st in rows.values()))


if __name__ == '__main__':
    p = argparse.ArgumentParser()
    for k, kw in (
        ('pbf', {'type': Path}),
        *(('--' + f, {'type': Path, 'required': True}) for f in ('cache', 'traffic', 'border-cache', 'kerbs')),
        ('--baseline-output', {'type': Path}),
    ):
        p.add_argument(k, **kw)
    args = p.parse_args()
    if args.baseline_output and args.baseline_output.resolve() == DEST.resolve():
        p.error('Choose a separate output directory for the comparison baseline')
    stations = catalogue(load_js_obj(ROOT / 'data/stations3d/index.js'))
    if not args.cache.exists():
        extract(args.pbf, stations, args.cache)
    build(stations, args.cache, args.kerbs, args.border_cache, args.traffic, args.baseline_output, str(args.pbf))
