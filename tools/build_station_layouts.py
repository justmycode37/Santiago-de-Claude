"""Build the national, display-only station layouts. See docs/station3d-solid.md."""
import argparse
import csv
import hashlib
import json
import math
import re
import sys
from collections import defaultdict
from pathlib import Path

import osmium
import shapely
from shapely import STRtree
from shapely.affinity import affine_transform
from shapely.geometry import LineString, MultiPoint, Point, Polygon, box, shape
from shapely.ops import unary_union

ROOT = Path(__file__).resolve().parents[1]
DEST = ROOT / 'stations3d' / 'layouts'


def assigned(path):
    return json.loads(path.read_text(encoding='utf8').split(' = ', 1)[1].split(';\n', 1)[0].rstrip(';\n'))


def catalogue(routed):
    return {u: v for u, v in assigned(ROOT / 'platforms.js')['stops'].items()
            if v[1] == 't' and u not in routed}


def extract(pbf, stations, cache):
    # Keep large rail ways crossing the station even when their first vertex is kilometres away.
    regions = []
    for _, _, edges in stations.values():
        pts = MultiPoint([(e[0] / 1e5, e[1] / 1e5) for e in edges])
        a, b, c, d = pts.bounds
        regions.append(box(a - .004, b - .003, c + .004, d + .003))
    tree = STRtree(regions)
    features = [[t, g.wkb_hex] for t, g in read_features(pbf, tree)]
    cache.write_text(json.dumps([osmium.FileProcessor(str(pbf)).header.get('osmosis_replication_timestamp')[:10], features]), encoding='utf8')
    print('Extracted', len(features), 'station-area features', flush=True)


def read_features(pbf, tree, trackside=False):
    tags = [('railway', v) for v in ('rail', 'narrow_gauge', 'light_rail', 'tram', 'funicular', 'platform', 'platform_edge', 'station', 'halt')]
    tags += [('construction', 'rail'), ('construction', 'narrow_gauge'), ('public_transport', 'platform'), ('building', 'train_station'), ('building', 'transportation'),
             ('building', 'roof'), ('highway', 'footway'), ('highway', 'steps'), ('highway', 'elevator'),
             ('highway', 'pedestrian'), ('highway', 'path'), ('indoor', 'room'), ('indoor', 'area'),
             ('indoor', 'corridor'), ('indoor', 'wall'), ('entrance', 'main'), ('railway', 'subway')]
    if trackside:
        tags.extend([('building', 'yes'), ('building', 'service'), ('building', 'public'),
                     ('amenity', 'shelter'), ('railway', 'crossing'), ('railway', 'level_crossing')])
    filt = osmium.filter.TagFilter(*tags)
    stream = osmium.FileProcessor(str(pbf)).with_locations().with_areas(filt).with_filter(filt)
    factory = osmium.geom.WKBFactory()
    for obj in stream:
        try:
            if obj.is_node():
                if obj.tags.get('highway') != 'elevator' and obj.tags.get('railway') not in ('station', 'halt', 'crossing', 'level_crossing') and obj.tags.get('amenity') != 'shelter':
                    continue
                geom = Point(obj.location.lon, obj.location.lat)
            elif obj.is_way():
                geom = shapely.from_wkb(factory.create_linestring(obj))
            elif obj.is_area() and not obj.from_way():
                geom = shapely.from_wkb(factory.create_multipolygon(obj))
            else:
                continue
        except (RuntimeError, osmium.InvalidLocationError):
            continue
        if len(tree.query(geom)) == 0:
            continue
        yield dict(obj.tags), geom


def parts(geom, kind):
    if geom.is_empty:
        return
    if geom.geom_type == kind:
        yield geom
    elif hasattr(geom, 'geoms'):
        for child in geom.geoms:
            yield from parts(child, kind)


def level_list(value):
    return [float(v) for v in (value or '').split(';') if re.fullmatch(r'-?\d+(?:\.\d+)?', v)]


def coordinates(line, ring=False):
    xy = [[round(x, 1), round(y, 1)] for x, y in line.coords]
    return xy[:-1] if ring else xy


def polygonal(g):
    if isinstance(g, LineString) and g.is_ring:
        g = Polygon(g)
    return shapely.make_valid(g) if not g.is_valid else g


def kerb_features(path):
    grouped = defaultdict(list)
    with path.open(encoding='utf-8-sig', newline='') as f:
        for r in csv.DictReader(f, delimiter=';'):
            if not r['geopos']:
                continue
            y, x = map(float, r['geopos'].split(','))
            grouped[(r['haltekante_fid'], r['kundengleisnr'], r['bps'])].append((float(r['punkt_stationierung']), x, y))
    for (_, ref, station_name), points in grouped.items():
        # Stationing restarts within some FIDs. Follow metre-spaced samples, never join distant runs.
        chains = []
        for dist, x, y in sorted(set(points)):
            nearest = None
            best = 2.1
            for chain in chains:
                last, a, b = chain[-1]
                if not 0 < dist - last <= 2:
                    continue
                gap = math.hypot((a-x) * 76000, (b-y) * 110540)
                if gap < best:
                    nearest, best = chain, gap
            if nearest is None:
                nearest = []
                chains.append(nearest)
            nearest.append((dist, x, y))
        for chain in chains:
            if len(chain) > 1:
                yield {'survey': 'kerb', 'ref': ref, 'station_name': station_name}, LineString(
                    [(x, y) for _, x, y in chain]).simplify(.000001)


def atlas_lengths(path):
    # Match the boarding position as well as the station; a service-point-only row has no measured length.
    lengths = defaultdict(dict)
    with path.open(encoding='utf-8-sig', newline='') as f:
        for row in csv.DictReader(f, delimiter=';'):
            if row['trafficPointElementType'] != 'BOARDING_PLATFORM' or not row['length'] or not row['wgs84East']:
                continue
            length = float(row['length'])
            if 2 <= length <= 650:
                xy = tuple(round(float(row[k])*1e5) for k in ('wgs84East', 'wgs84North'))
                lengths[row['number']][xy] = length
    return lengths


def outline_signature(poly):
    # Match the footprint that was reviewed, independent of ring order or winding.
    p = poly.simplify(.2)
    rounded = Polygon(coordinates(p.exterior, True), [coordinates(r, True) for r in p.interiors])
    return hashlib.sha256(shapely.to_wkb(rounded.normalize(), byte_order=1)).hexdigest()[:24]


def apply_platform_outlines(shapes, corrections, transform, anchors, uic):
    credits = set()
    for props, source in corrections:
        level = props['level']
        official = affine_transform(source, transform)
        if not official.is_valid or official.geom_type != 'Polygon' or official.distance(anchors) > 4:
            print(f"{uic}: skipped {props['id']}; review the footprint and boarding position", file=sys.stderr)
            continue
        matches = [(i, p) for i, (lv, p, kind) in enumerate(shapes)
                   if lv == level and kind == 'outline' and p.intersection(official).area > .1]
        action = props['action']
        if (action not in ('add', 'extend', 'replace') or bool(matches) != (action != 'add')
                or sorted({outline_signature(p) for _, p in matches}) != props['matches']):
            print(f"{uic}: skipped {props['id']}; review the changed mapped platforms", file=sys.stderr)
            continue
        footprint = unary_union([official, *(p for _, p in matches)]) if action == 'extend' else official
        if footprint.geom_type != 'Polygon' or not footprint.is_valid:
            print(f"{uic}: skipped invalid platform outline for {props['id']}", file=sys.stderr)
            continue
        for i, _ in reversed(matches):
            shapes.pop(i)
        if action == 'replace':
            # An OSM outline can also have a separately mapped edge/centre line.
            # Avoid recreating its superseded portion as a narrow schematic slab.
            retired = unary_union([p for _, p in matches]).buffer(.5).difference(official.buffer(1.5))
            for i in range(len(shapes) - 1, -1, -1):
                floor, line, kind = shapes[i]
                if floor == level and kind in ('mapped-edge', 'axis') and line.intersects(retired):
                    shapes[i:i+1] = [(floor, part, kind) for part in parts(line.difference(retired), 'LineString')
                                     if part.length > 1]
        shapes.append((level, footprint, 'official'))
        credits.add(props['credit'])
    return sorted(credits)


def layout(uic, station, candidates, lengths, corrections=()):
    name, _, raw = station
    origin = [sum(e[i] for e in raw) / len(raw) / 1e5 for i in (0, 1)]
    sx, sy = 111320 * math.cos(math.radians(origin[1])), 110540
    transform = [sx, 0, 0, sy, -origin[0] * sx, -origin[1] * sy]
    anchors = [Point((e[0] / 1e5 - origin[0]) * sx, (e[1] / 1e5 - origin[1]) * sy) for e in raw]
    # Some catalogue service points are in a forecourt or by a road. A matching station node locates the railway.
    candidates = list(candidates)
    if len(raw) == 1 and len(raw[0]) == 2:
        matches = [affine_transform(g, transform) for t, g in candidates if isinstance(g, Point)
                   and t.get('railway') in ('station', 'halt')
                   and (t.get('uic_ref') == uic or t.get('name', '').casefold() == name.casefold())]
        if matches:
            nearest = min(matches, key=anchors[0].distance)
            if 40 < nearest.distance(anchors[0]) < 450:
                anchors = [nearest]
    base = MultiPoint(anchors)
    slabs, tracks, rooms, walls, lifts, stairs, labels = [], [], [], [], [], [], []
    floors = {0}
    platform_shapes, railways, access = [], [], []
    evidence = set()
    for tags, source in candidates:
        g = affine_transform(source, transform)
        railway = tags.get('railway')
        under_construction = railway == 'construction'
        if under_construction:
            railway = tags.get('construction')
        platform = railway in ('platform', 'platform_edge') or tags.get('public_transport') == 'platform'
        if platform and railway not in ('platform', 'platform_edge') and (
                tags.get('highway') == 'bus_stop' or any(tags.get(k) == 'yes' for k in ('bus', 'tram'))):
            continue
        levels = level_list(tags.get('level'))
        if not levels and (tags.get('bridge') == 'yes' or tags.get('tunnel') == 'yes'):
            levels = level_list(tags.get('layer'))
        lv = levels[0] if levels else 0
        if platform or 'survey' in tags:
            if g.distance(base) > 90:
                continue
            if 'survey' in tags:
                evidence.add('survey')
            gp = polygonal(g) if 'survey' not in tags and railway != 'platform_edge' else g
            near = min(range(len(raw)), key=lambda i: anchors[i].distance(g))
            if not levels and len(raw[near]) > 4 and raw[near][4] is not None:
                lv = raw[near][4]
            for poly in parts(gp, 'Polygon'):
                platform_shapes.append((lv, poly, 'outline'))
            for line in parts(gp, 'LineString'):
                if line.length > 1:
                    kind = 'kerb' if 'survey' in tags else 'mapped-edge' if railway == 'platform_edge' else 'axis'
                    platform_shapes.append((lv, line, kind))
            continue
        if railway in ('rail', 'narrow_gauge', 'light_rail', 'tram', 'funicular', 'subway'):
            bridge_layer = tags.get('bridge') == 'yes' and 'level' not in tags
            railways.append((lv, g, railway, bool(levels), under_construction, bridge_layer))
        else:
            access.append((tags, g, levels))

    credits = apply_platform_outlines(platform_shapes, corrections, transform, base, uic)
    official_slabs = []

    def slab(poly, lv):
        for item in parts(poly.simplify(.2, preserve_topology=True), 'Polygon'):
            if item.area > .5:
                slabs.append([lv, [coordinates(item.exterior, True)] + [coordinates(r, True) for r in item.interiors]])
                floors.add(lv)

    if not platform_shapes:
        for point, edge in zip(anchors, raw):
            length = lengths.get(tuple(edge[:2]))
            rails = [g for _, g, *_ in railways if isinstance(g, LineString) and g.distance(point) < 25]
            if not length or not rails:
                continue
            rail = min(rails, key=point.distance)
            at = rail.project(point)
            a, b = rail.interpolate(max(0, at-5)), rail.interpolate(min(rail.length, at+5))
            angle = math.atan2(b.x-a.x, b.y-a.y)
            if len(edge) > 3 and edge[3] is not None:
                angle = math.radians(edge[3])
            x, y = math.sin(angle)*length/2, math.cos(angle)*length/2
            lv = edge[4] if len(edge) > 4 and edge[4] is not None else 0
            platform_shapes.append((lv, LineString([(point.x-x, point.y-y), (point.x+x, point.y+y)]), 'length'))
    station_shape = shapely.GeometryCollection([base] + [g for _, g, _ in platform_shapes])
    clip = station_shape.convex_hull.buffer(36)
    track_clip = station_shape.convex_hull.buffer(75)
    outlines = {lv: unary_union([g for level, g, kind in platform_shapes if level == lv and kind in ('outline', 'official')]).buffer(1.5)
                for lv in {level for level, _, _ in platform_shapes}}
    for lv, g, kind in platform_shapes:
        if kind == 'mapped-edge':
            kind = 'kerb'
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
                walls.append([lv, coordinates(g.simplify(.15)), 'edge'])
            # The line's course is measured/mapped. Only the display width is schematic.
            remainder = g.difference(outlines[lv])
            if not remainder.is_empty:
                slab(remainder.buffer(1 if kind == 'kerb' else 1.7, cap_style='flat'), lv)

    # A short rail bridge can carry the same station floor across a stream or road.
    # OSM's layer on the span orders the crossing; the rails join at both ends.
    for base_level, g, railway, explicit, construction, bridge_layer in railways:
        if corrections and bridge_layer and isinstance(g, LineString) and g.length < 45:
            ends = [Point(g.coords[0]), Point(g.coords[-1])]
            for floor, footprint, kind in platform_shapes:
                if kind != 'official' or any(p.distance(footprint) > 4.5 for p in ends):
                    continue
                neighbours = [r.boundary for h, r, k, _, _, span in railways
                              if h == floor and k == railway and not span and isinstance(r, LineString)]
                if all(any(p.intersects(q) for q in neighbours) for p in ends):
                    base_level = floor
                    break
        for line in parts(g.intersection(track_clip), 'LineString'):
            if line.length < 1:
                continue
            lv = base_level
            if construction:
                evidence.add('construction')
            if not explicit and platform_shapes:
                nearest = min(platform_shapes, key=lambda s: s[1].distance(line))
                if nearest[1].distance(line) < 8:
                    lv = nearest[0]
            tracks.append([lv, coordinates(line.simplify(.18)), railway])
            evidence.add('track')
            floors.add(lv)

    station_buildings = [polygonal(g) for tags, g, _ in access if tags.get('building') in ('train_station', 'transportation')
                         and g.intersects(clip)]
    interior = shapely.GeometryCollection([station_shape, *station_buildings]).buffer(10)
    path_ends = defaultdict(set)
    steps = []
    for tags, g, levels in access:
        if not g.intersects(clip):
            continue
        lv = levels[0] if levels else (-1 if tags.get('tunnel') in ('yes', 'building_passage') and tags.get('layer') == '-1'
                                        else 1 if tags.get('bridge') == 'yes' and tags.get('layer') == '1' else 0)
        highway, indoor = tags.get('highway'), tags.get('indoor')
        if (indoor or highway == 'elevator') and not interior.intersects(g):
            continue
        if highway == 'elevator':
            if len(levels) > 1 and isinstance(g, Point):
                lifts.append([coordinates(g)[0], sorted(set(levels))])
        elif highway == 'steps' and isinstance(g, LineString):
            steps.append((tags, g, levels))
        elif indoor == 'wall' and isinstance(g, LineString):
            walls.append([lv, coordinates(g), 'wall'])
            floors.add(lv)
        elif isinstance(g, Point) and (tags.get('railway') in ('level_crossing', 'crossing') or tags.get('amenity') == 'shelter'):
            if g.distance(base) < 45:
                labels.append([lv, *coordinates(g)[0], 'Shelter' if tags.get('amenity') == 'shelter' else 'Crossing', 'place'])
                floors.add(lv)
        elif indoor or tags.get('building') in ('train_station', 'transportation', 'roof') or (
                (tags.get('building') or tags.get('amenity') == 'shelter') and g.distance(base) < 25):
            for poly in parts(polygonal(g), 'Polygon'):
                # A roof beside the station could be a carport. Only show canopies over the boarding area.
                roof = tags.get('building') == 'roof'
                if roof and (not platform_shapes or not poly.intersects(station_shape)):
                    continue
                if indoor in ('corridor', 'area'):
                    slab(poly, lv)
                else:
                    footprint = poly.simplify(.25)
                    rings = [coordinates(footprint.exterior, True)] + [coordinates(r, True) for r in footprint.interiors]
                    kind = 'roof' if roof else 'room' if indoor else 'building'
                    height_tag = re.fullmatch(r'(\d+(?:\.\d+)?)\s*(?:m)?', tags.get('height', ''))
                    height = float(height_tag[1]) if height_tag else (3.4 if roof else 3 if indoor else 5)
                    rooms.append([lv, rings, tags.get('name', ''), kind, min(120, max(0.5, height))])
                    floors.add(lv)
        elif highway in ('footway', 'pedestrian', 'path') and isinstance(g, LineString):
            if g.distance(station_shape) > 12 and not levels and not tags.get('tunnel'):
                continue
            for xy in (g.coords[0], g.coords[-1]):
                path_ends[xy].add(lv)
            if g.is_ring and tags.get('area') == 'yes':
                slab(polygonal(g).intersection(clip), lv)
            else:
                slab(g.intersection(clip).buffer(1, cap_style='flat'), lv)

    for tags, g, levels in steps:
        start, end = path_ends[g.coords[0]], path_ends[g.coords[-1]]
        if len(start) == len(end) == 1:
            lo, hi = next(iter(start)), next(iter(end))
        elif len(levels) == 2 and tags.get('incline') in ('up', 'down'):
            lo, hi = sorted(levels, reverse=tags['incline'] == 'down')
        else:
            continue
        if lo != hi and g.length > 1 and clip.covers(g):
            stairs.append([lo, hi, coordinates(g.simplify(.1)), 'escalator' if tags.get('conveying') in ('yes','forward','backward','reversible') else 'stairs'])
            floors.update((lo, hi))

    # Level lists for lifts in adjoining office towers can extend far beyond the mapped station floors.
    lifts = [[xy, [lv for lv in stops if lv in floors]] for xy, stops in lifts]
    lifts = [lift for lift in lifts if len(lift[1]) > 1]
    for edge, point in zip(raw, anchors):
        ref = edge[2] if len(edge) > 2 and edge[2] else ''
        lv = edge[4] if len(edge) > 4 and edge[4] is not None else None
        if lv is None and platform_shapes:
            nearest = min(platform_shapes, key=lambda s: s[1].distance(point))
            if nearest[1].distance(point) < 12:
                lv = nearest[0]
        lv = lv or 0
        labels.append([lv, *coordinates(point)[0], ref or name])
        floors.add(lv)
    bounds = track_clip.bounds
    return dict(name=name, origin=origin, bbox=[round(v, 1) for v in bounds],
                levels=sorted(floors), slabs=slabs, walls=walls, rooms=rooms, tracks=tracks,
                stairs=stairs, lifts=lifts, labels=labels, evidence=sorted(evidence),
                **({'officialSlabs': official_slabs, 'outlineSources': credits} if official_slabs else {}))


def map_box(bounds):
    """A station's box as the OSM API's /map?bbox= was asked for it (six decimals)."""
    return tuple(float(f'{v:.6f}') for v in bounds)


def fetch_supplements(wanted, folder, pbf):
    """Some Swiss timetable IDs lie across the national PBF boundary, and some stops have sparse platform mapping:
    for those, everything around the stop from the extracts of Switzerland and the regions around it
    (tools/osm_pbf.py), cached as <uic>.osm, what the OSM API's /map?bbox= gives (with all the ways through it)."""
    folder.mkdir(parents=True, exist_ok=True)
    todo = {uic: map_box(bounds) for uic, bounds in wanted.items() if not (folder / (uic + '.osm')).exists()}
    if todo:
        sys.path.insert(0, str(ROOT / 'tools'))
        import osm_pbf
        print('Reading the extracts around', len(todo), 'stations', flush=True)
        osm_pbf.api_map(todo, str(folder), pbf, around=True)


def supplement(uic, bounds, folder):
    return read_features(folder / (uic + '.osm'), STRtree([box(*bounds)]), trackside=True)


def needs_supplement(result):
    return 'track' not in result['evidence'] or result['evidence'] == ['track']


def build(stations, cache, kerbs, border_cache, traffic, baseline_output=None, pbf=None):
    lengths = atlas_lengths(traffic)
    date, raw = json.loads(cache.read_text(encoding='utf8'))
    features = [(tags, shapely.from_wkb(wkb)) for tags, wkb in raw]
    names = {st[0].casefold(): uic for uic, st in stations.items()}
    survey = list(kerb_features(kerbs))
    for tags, g in survey:
        tags['uic'] = names.get(tags['station_name'].casefold())
    features.extend(survey)
    tree = STRtree([g for _, g in features])
    traced = json.loads((ROOT / 'tools/station3d_data/trackside-surfaces.geojson').read_text(encoding='utf8'))
    paved = {f['properties']['uic']: shape(f['geometry']) for f in traced['features']}
    corrections = defaultdict(list)
    if baseline_output is None:
        reviewed = json.loads((ROOT / 'tools/station3d_data/platform-outlines.geojson').read_text(encoding='utf8'))
        for f in reviewed['features']:
            props = f['properties']
            corrections[props['uic']].append((props, shape(f['geometry'])))
    buckets = defaultdict(dict)
    first = {}
    for uic, st in stations.items():
        points = MultiPoint([(e[0]/1e5, e[1]/1e5) for e in st[2]])
        a, b, c, d = points.bounds
        indices = tree.query(box(a-.004, b-.003, c+.004, d+.003))
        local = [features[i] for i in sorted(indices) if features[i][0].get('uic') in (None, uic) and features[i][0].get('uic_ref', uic) == uic]
        first[uic] = (layout(uic, st, local, lengths[uic], corrections[uic]), local, (a-.004, b-.003, c+.004, d+.003))
    fetch_supplements({uic: f[2] for uic, f in first.items() if needs_supplement(f[0])}, border_cache, pbf)
    for uic, st in stations.items():
        result, local, around = first.pop(uic)
        if needs_supplement(result):
            sources = list(supplement(uic, around, border_cache))
            sources.extend((t, g) for t, g in local if 'survey' in t)
            extra = layout(uic, st, sources, lengths[uic], corrections[uic])
            if ('track' in extra['evidence'] and set(result['evidence']) <= set(extra['evidence'])) or (
                    'track' not in result['evidence'] and 'track' in extra['evidence']):
                result = extra
        if uic in paved and not set(result['evidence']).intersection({'outline', 'kerb', 'axis', 'length'}):
            x, y = result['origin']
            sx = 111320 * math.cos(math.radians(y))
            surface = affine_transform(paved[uic], [sx, 0, 0, 110540, -x*sx, -y*110540])
            result['slabs'].append([0, [coordinates(surface.exterior, True)]])
            result['evidence'].append('paving')
        if not result['tracks']:
            raise ValueError(f'{uic} {st[0]} has no mapped railway; check the source extract')
        buckets[uic[:5]][uic] = result
        if sum(map(len, buckets.values())) % 250 == 0:
            print('Built through', uic, flush=True)
    dest = baseline_output or DEST
    dest.mkdir(parents=True, exist_ok=True)
    for prefix, rows in buckets.items():
        (dest / (prefix + '.json')).write_text(json.dumps({'built':date, 'stations':rows}, ensure_ascii=False,
                                                        separators=(',', ':'), allow_nan=False)+'\n', encoding='utf8')
    ids = json.dumps(sorted(stations), separators=(',', ':'))
    (dest / 'index.js').write_text('window.STATION_LAYOUT_IDS = ' + ids + ';\n', encoding='utf8')
    from collections import Counter
    print(Counter(tuple(st['evidence']) for rows in buckets.values() for st in rows.values()))


if __name__ == '__main__':
    p = argparse.ArgumentParser()
    p.add_argument('pbf', type=Path)
    p.add_argument('--cache', type=Path, required=True)
    p.add_argument('--traffic', type=Path, required=True)
    p.add_argument('--border-cache', type=Path, required=True)
    p.add_argument('--kerbs', type=Path, required=True)
    p.add_argument('--baseline-output', type=Path, help='Build the comparison without reviewed outlines in a separate directory')
    args = p.parse_args()
    if args.baseline_output and args.baseline_output.resolve() == DEST.resolve():
        p.error('Choose a separate output directory for the comparison baseline')
    stations = catalogue(assigned(ROOT / 'stations3d/index.js'))
    if not args.cache.exists():
        extract(args.pbf, stations, args.cache)
    build(stations, args.cache, args.kerbs, args.border_cache, args.traffic, args.baseline_output, str(args.pbf))
