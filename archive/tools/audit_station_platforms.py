"""Compare the horizontal boundaries of rendered platform polygons with SBB kerb samples."""
import argparse
import csv
import json
import math
from collections import defaultdict
from pathlib import Path

import numpy as np
import shapely
from shapely.affinity import affine_transform
from shapely.geometry import Polygon, box

from build_station_layouts import DEST, coordinates, parts, polygonal


def mapped_platforms(cache):
    _, features = json.loads(cache.read_text(encoding='utf8'))
    polygons = []
    for tags, wkb in features:
        if tags.get('railway') == 'platform' or tags.get('public_transport') == 'platform':
            polygons.extend(parts(polygonal(shapely.from_wkb(wkb)), 'Polygon'))
    return shapely.STRtree(polygons)


def survey_points(path):
    stations = defaultdict(set)
    with path.open(encoding='utf-8-sig', newline='') as f:
        for row in csv.DictReader(f, delimiter=';'):
            if row['geopos']:
                lat, lon = map(float, row['geopos'].split(','))
                stations[row['bps'].casefold()].add((lon, lat))
    return stations


def measure(station, survey, osm):
    x, y = station['origin']
    sx, sy = 111320 * math.cos(math.radians(y)), 110540
    transform = [sx, 0, 0, sy, -x*sx, -y*sy]
    # Historical packs contain untyped slabs. Identify genuine mapped footprints by the
    # exterior actually emitted. A buffered kerb, access path or indoor floor is ineligible.
    rings = {tuple(map(tuple, r[0])): r for _, r in station['slabs']}
    outlines = {}
    for i in osm.query(box(x-.015, y-.012, x+.015, y+.012)):
        g = affine_transform(osm.geometries[i], transform).simplify(.2)
        key = tuple(map(tuple, coordinates(g.exterior, True)))
        if key in rings:
            outlines[key] = rings[key]
    for i in station.get('officialSlabs', []):
        _, r = station['slabs'][i]
        outlines[tuple(map(tuple, r[0]))] = r
    if not outlines:
        return None
    boundaries = [Polygon(r[0], r[1:]).boundary for r in outlines.values()]
    xy = np.array(sorted(survey))
    points = shapely.points((xy[:, 0]-x)*sx, (xy[:, 1]-y)*sy)
    _, distances = shapely.STRtree(boundaries).query_nearest(points, all_matches=False, return_distance=True)
    return float(np.percentile(distances, 95))


def audit(layouts, surveys, osm):
    scores = {}
    for path in sorted(layouts.glob('*.json')):
        for uic, st in json.loads(path.read_text(encoding='utf8'))['stations'].items():
            survey = surveys.get(st['name'].casefold())
            if survey and {'outline', 'survey'} <= set(st['evidence']):
                score = measure(st, survey, osm)
                if score is not None:
                    scores[uic] = (st['name'], len(survey), score)
    return scores


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--layouts', type=Path, default=DEST)
    parser.add_argument('--cache', type=Path, required=True)
    parser.add_argument('--kerbs', type=Path, required=True)
    parser.add_argument('--baseline', type=Path, help='Previous layout pack directory for a paired comparison')
    args = parser.parse_args()
    osm = mapped_platforms(args.cache)
    surveys = survey_points(args.kerbs)
    after = audit(args.layouts, surveys, osm)
    print(f'{len(after)} stations measured; {sum(p > 5 for _, _, p in after.values())} above 5 m')
    if args.baseline:
        before = audit(args.baseline, surveys, osm)
        if before.keys() != after.keys() or any(before[u][:2] != after[u][:2] for u in before):
            raise SystemExit('The populations differ; inspect the input snapshots')
        print('| UIC | Station | Kerb points | Before (m) | After (m) |')
        print('| --- | --- | ---: | ---: | ---: |')
        for uic, (name, n, prev) in sorted(before.items(), key=lambda row: row[1][0].casefold()):
            if prev > 5 or after[uic][2] > 5:
                print(f'| {uic} | {name} | {n} | {prev:.2f} | {after[uic][2]:.2f} |')
        if any(after[u][2] > p + .01 or p <= 5 < after[u][2] for u, (_, _, p) in before.items()):
            raise SystemExit('A station regressed by more than 1 cm or crossed the 5 m threshold')
