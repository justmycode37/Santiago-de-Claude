#!/usr/bin/env python3
"""The bike areas of the mountain biking add-on (mtb/, docs/mtb.md), from the Geofabrik Switzerland extract
(tools/osm_pbf.py finds it).

A bike area is the lifts that carry bikes near each other and everything rideable within R_M of them (group()):

- lifts: gondolas, cable cars, mixed lifts, chair lifts and funiculars, not those OpenStreetMap marks disused,
  abandoned or closed (bike_lift()). A bike tag (`aerialway:bicycle`, else `bicycle`) of yes/summer/permissive/designated
  counts, any other leaves the lift out, as do `seasonal=winter` and `aerialway:summer:access=no`. With no bike tag
  (most lifts) cabins count, marked "u" (bikes not confirmed), when in a winter sports area or with a rated or route
  trail by their top (bike_lifts()); chair lifts, small cable cars (fewer than 8 seats: farm ropeways) and inclined
  lifts do not. A lift drawn as several ways is one, but where a station is between (join_lifts()). Lifts with points (every STEP_M along them) within MERGE_M of each other make one area, as
  do those with most of their points in one landuse=winter_sports area (unless its file would pass MAX_AREA_BYTES).
- ways, kept whole when any vertex is within R_M of the area's lifts, the first of (classify()): rated (`mtb:scale`),
  on a `route=mtb` relation, a bike path (`mtb:type`, or a path with a bicycle yes), a road for getting about. Hiking
  paths with no bike tag are left out: whether they can be ridden, and may be, is not in the data; so are ways
  `bicycle` (else `vehicle`, else `access`) closes to bikes (no, private, dismount, use_sidepath). Roads leading
  nowhere (an end touching no other kept way, not near a lift) are pruned (prune()), then every way is simplified
  (simplify(), keeping the vertices it shares with another), and given a vertex where it passes a lift end (by_lifts()).
- areas with under MIN_RIDE_M of trails rated S1 or harder or with an `mtb:type` are left out (town funiculars and
  sightseeing cable cars). Each is named as ski's after the winter sports areas holding most of its lifts, else
  after the town or village nearest its lowest bottom station.

Heights are swisstopo's terrain heights of every kept vertex (heights(), cached; --no-heights writes 0, for tests).
They turn lifts drawn summit to valley and downhill trails drawn uphill the right way round. Writes:

  mtb/areas.json    [{"id", "n": name, "b": [w, s, e, n]}]                     what the add-on loads first
  mtb/<id>.json     {"n", "b", "lifts": [...], "trails": [...], "places": [...]}   one area, loaded when the map shows it

  lift   {"n": name, "k": aerialway or "funicular", "c": [[lon, lat], ...] valley to summit, "s": ride in seconds
          (aerialway:duration), "j": 1 if it goes on past a station from a piece of the same lift (chain_lifts), "u": 1 if no tag
          says it carries bikes}
  trail  {"n": name, "r": ref of its route=mtb relation (the shortest), "d": 0..5 (mtb:scale S0..S5, S6 as 5),
          "k": highway, "o": 1 if one way as drawn for bikes (direction(), or a downhill trail), "c": [[lon, lat, z], ...] z the
          terrain height in whole metres}
  place  {"n": name, "k": amenity, shop or tourism value, "c": [lon, lat]}
  (fields with nothing to say are left out)

Needs pyosmium (pip install osmium).  Usage: python tools/build_mtb.py [--pbf FILE] [--no-heights]
"""
import json
import math
import os
import re
import shutil
import sys
import time
import unicodedata
import urllib.parse
import urllib.request
from collections import Counter
from types import SimpleNamespace

import osmium

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from osm_pbf import CACHE, ROOT, extracts  # noqa: E402

OUT = os.path.join(ROOT, 'mtb')
LIFTS = {'gondola', 'cable_car', 'mixed_lift', 'chair_lift'}  # and railway=funicular
CABINS = {'gondola', 'cable_car', 'mixed_lift', 'funicular'}  # count with no bike tag
YES = {'yes', 'summer', 'permissive', 'designated'}
PATHS = {'path', 'footway', 'bridleway'}
ROADS = {'track', 'cycleway', 'unclassified', 'tertiary', 'residential', 'living_street'}
NEVER = {'steps', 'construction', 'proposed', 'motorway', 'trunk'}
AMENITY = {'restaurant', 'cafe', 'fast_food', 'bar', 'pub', 'bicycle_rental', 'bicycle_repair_station'}
TOWNS = {'city', 'town', 'village'}
STEP_M = 150         # a lift as a point every STEP_M
MERGE_M = 1000       # lifts this close are one area
R_M = 2000           # a way this close to an area's lifts is in it
LIFT_END_M = 100     # a road ending this close to a lift end leads somewhere
MIN_RIDE_M = 3000    # of trails rated S1 or harder or with mtb:type, for an area
MIN_SEATS = 8        # an untagged cable car with fewer is a farm ropeway
TOL_M = {'path': 2, 'footway': 2, 'bridleway': 2}  # simplify() tolerance; 5 m on the rest
PLACE_M = 150        # a place this close to a trail or a lift end is in the area
PLACE_STEP_M = 25    # (the trails as points this far apart, for that)
SAME_M = 10          # a place mapped as a point this close to its own building is that building
STUB_M = 50          # (chain_lifts)
STATION_M = 30       # a lift's pieces meeting this close to a station node meet at the station (join_lifts)
TRAIL_M = 300        # a lift no tag says carries bikes counts with a rated or route trail this close to its top
CLIMB_M = 150        # ... and climbing this much (Luzern's Gütschbahn 90 m, Rothrist's boat lift 10; Gurten 260)
NOT_RIDDEN = {'no', 'private', 'dismount', 'use_sidepath'}  # bicycle, else vehicle, else access
WORK_ONLY = {'agricultural', 'forestry', 'delivery'}  # vehicle or access: not for riding either
ONEWAY = {'yes': 1, '1': 1, 'true': 1, '-1': -1, 'no': 0}
JOIN_M = 40          # the router (route.ts) joins a lift end to trail vertices this close: one is made there (by_lifts)
OUTSIDE_SHARE = .005  # heights(): points the service has no height for (beyond its coverage) tolerated, of those asked
MAX_BYTES = 15_000_000
MAX_AREA_BYTES = 300_000  # a merge by winter sports area making a bigger file is not made
MAX_REQUESTS = 400   # heights(): a first build needs about 250
HEIGHTS = os.path.join(CACHE, 'mtb-heights.json')  # swisstopo terrain heights, by LV95 point
PROFILE = 'https://api3.geo.admin.ch/rest/services/profile.json'


def dead(t, lift=False):
    """Marked as no longer in use (a lift taken down, a lift closed for good)."""
    return ('yes' in (t.get('disused'), t.get('abandoned'))
            or t.get('operational_status') in ('closed', 'out_of_order', 'abandoned')
            or (lift and 'no' in (t.get('access'), t.get('aerialway:access'))))


def dist_m(a, b):
    k = math.cos(math.radians((a[1] + b[1]) / 2))
    return math.hypot((a[0] - b[0]) * k, a[1] - b[1]) * 111_195


def length_m(c):
    return sum(dist_m(c[i], c[i + 1]) for i in range(len(c) - 1))


def duration_s(v):
    """aerialway:duration in minutes: '6', '6.5', '5:10' (m:ss), '5-6' (a range: its middle)."""
    v = (v or '').strip()
    try:
        if re.fullmatch(r'\d+:\d\d', v):
            m, s = v.split(':')
            return int(m) * 60 + int(s)
        if re.fullmatch(r'\d+(\.\d+)?\s*-\s*\d+(\.\d+)?', v):
            a, b = re.split(r'\s*-\s*', v)
            return round((float(a) + float(b)) * 30)
        return round(float(v) * 60) if v else None
    except ValueError:
        return None


def rnd(lon, lat):
    return (round(lon, 5), round(lat, 5))


def slug(name):
    plain = unicodedata.normalize('NFKD', name.lower()).encode('ascii', 'ignore').decode()
    s = re.sub(r'[^a-z0-9]+', '-', plain).strip('-')
    return s or 'bike-area'


def inside(p, ring):
    """Ray casting: p in the polygon `ring`."""
    x, y, n, j, yes = p[0], p[1], len(ring), len(ring) - 1, False
    for i in range(n):
        (xi, yi), (xj, yj) = ring[i], ring[j]
        if (yi > y) != (yj > y) and x < (xj - xi) * (y - yi) / (yj - yi) + xi:
            yes = not yes
        j = i
    return yes


def bike_lift(kind, t):
    """None: not a bike lift; 0: tagged as carrying bikes; 1: no tag says so, but a cabin (counted, marked "u").
    `kind` is the aerialway, or "funicular"."""
    b = t.get('aerialway:bicycle') or t.get('bicycle')
    if kind not in CABINS | {'chair_lift'} or dead(t, lift=True) or t.get('seasonal') == 'winter' \
            or t.get('aerialway:summer:access') == 'no' or t.get('access') == 'private' or 'canoe' in t \
            or t.get('funicular') in ('inclined_elevator', 'miniature') or t.get('usage') in ('industrial', 'private') \
            or t.get('passenger') == 'no' or (kind == 'funicular' and re.search(r'aufzug|lift\b', t.get('name', ''), re.I)):
        # (private: a tunnel's ventilation shaft; canoe: Rheinau's boat portages, mapped as funiculars; aufzug, lift:
        # an inclined lift in a town, Wettingen's Schrägaufzug Webermühle)
        return None
    if b is not None:
        return 0 if b in YES else None
    seats = re.match(r'\d+', t.get('aerialway:occupancy', ''))
    if kind not in CABINS or (kind == 'cable_car' and seats and int(seats.group()) < MIN_SEATS):
        return None
    return 1


def scale(v):
    """mtb:scale as 0..5: the largest digit 0-6 in it ('1;2' and '2-' are 2), S6 as 5; None with no digit."""
    d = re.findall(r'[0-6]', v or '')
    return min(5, max(map(int, d))) if d else None


def classify(t, routed):
    """Why a way is ridden ('rated', 'route', 'bike', 'road'), or None: not one for bikes."""
    h, b = t.get('highway'), t.get('bicycle')
    if h in NEVER or t.get('area') == 'yes' or direction(t) is None:  # (closed both ways)
        return None
    if scale(t.get('mtb:scale')) is not None:
        return 'rated'
    if routed:
        return 'route'
    if 'mtb:type' in t or (h in PATHS and b in YES):
        return 'bike'
    return 'road' if h in ROADS else None


def direction(t):
    """For a bike: 1 one way as drawn, -1 one way against it, 0 both ways, None neither (each way on its own: the
    oneway, oneway:bicycle overriding it, and the first of bicycle, vehicle, access, each :forward / :backward
    overriding it, closing it: NOT_RIDDEN, or WORK_ONLY from vehicle or access)."""
    ow = next((ONEWAY[v] for v in (t.get('oneway:bicycle'), t.get('oneway')) if v in ONEWAY),
              1 if t.get('junction') == 'roundabout' else 0)
    free = t.get('oneway:bicycle') == 'no'  # (a vehicle or access `no` one way is then the oneway bikes are spared)
    def shut(d):
        k = next((k for m in ('bicycle', 'vehicle', 'access') for k in (f'{m}:{d}', m)
                  if k in t and not (free and m != 'bicycle' and k != m and t[k] == 'no')), None)
        return bool(k) and {x.strip() for x in t[k].split(';')} <= NOT_RIDDEN | (set() if k.startswith('bicycle') else WORK_ONLY)
    on, back = ow != -1 and not shut('forward'), ow != 1 and not shut('backward')
    return 0 if on and back else 1 if on else -1 if back else None


def coords(w):
    try:
        return [rnd(n.lon, n.lat) for n in w.nodes]
    except osmium.InvalidLocationError:
        return None


class Near:
    """The points within `m` of a point: a grid of cells at least `m` wide (at Switzerland's north end too)."""

    def __init__(self, pts, m):
        self.m, self.cy = m, m / 111_195
        self.cx = self.cy / math.cos(math.radians(48))
        self.grid = {}
        for p, v in pts:
            self.grid.setdefault(self.cell(p), []).append((p, v))

    def cell(self, p):
        return int(p[0] // self.cx), int(p[1] // self.cy)

    def around(self, p):
        gx, gy = self.cell(p)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                yield from self.grid.get((gx + dx, gy + dy), ())

    def hits(self, p, skip=()):
        """The values of the points within m of p, but those in `skip`."""
        return {v for q, v in self.around(p) if v not in skip and dist_m(p, q) <= self.m}


def dense(c, step=STEP_M):
    out = [c[0]]
    for a, b in zip(c, c[1:]):
        n = max(1, int(dist_m(a, b) // step))
        out += [(a[0] + (b[0] - a[0]) * j / n, a[1] + (b[1] - a[1]) * j / n) for j in range(1, n + 1)]
    return out


def read(files):
    """Two passes: the bike lifts and the route=mtb relations, then the ways near those lifts, the places and towns."""
    lifts, routes, resorts, stations, halls = [], {}, [], [], []
    for f in files:
        print(f'reading {f} (lifts)', file=sys.stderr)
        for o in (osmium.FileProcessor(f).with_locations().with_areas(osmium.filter.TagFilter(('landuse', 'winter_sports')))
                  .with_filter(osmium.filter.KeyFilter('aerialway', 'railway', 'route', 'landuse', 'public_transport'))):
            t = o.tags
            station = (t.get('aerialway') == 'station' or t.get('railway') in ('station', 'halt', 'stop')
                       or t.get('public_transport') in ('stop_position', 'station'))
            if o.is_node():
                if station:
                    stations.append((rnd(o.location.lon, o.location.lat), 0))
            elif o.is_area():
                if t.get('landuse') == 'winter_sports' and 'name' in t:
                    try:
                        rings = [[(n.lon, n.lat) for n in ring] for ring in o.outer_rings()]
                    except osmium.InvalidLocationError:
                        continue
                    pts = [p for ring in rings for p in ring]
                    if pts:
                        xs, ys = [p[0] for p in pts], [p[1] for p in pts]
                        resorts.append((t['name'], [min(xs), min(ys), max(xs), max(ys)], rings))
            elif o.is_way() and station:
                c = coords(o) if o.is_closed() else None
                if c:
                    halls.append(([min(x for x, _ in c), min(y for _, y in c), max(x for x, _ in c), max(y for _, y in c)], c))
            elif o.is_way():
                kind = t.get('aerialway') if t.get('aerialway') in LIFTS else 'funicular' if t.get('railway') == 'funicular' else None
                u = bike_lift(kind, t)
                c = coords(o) if u is not None else None
                if c and len(c) >= 2:
                    lift = {'n': t.get('name', ''), 'k': kind, 'c': c}
                    s = duration_s(t.get('aerialway:duration'))
                    if s and 0 < s <= 3600:  # longer is a typo (or seconds given as minutes); negative too
                        lift['s'] = s
                    if u:
                        lift['u'] = 1
                    lifts.append(lift)
            elif o.is_relation() and t.get('route') == 'mtb':
                for m in o.members:
                    if m.type == 'w':
                        routes.setdefault(m.ref, []).append(t.get('ref') or t.get('name') or 'MTB')
    near = Near([(p, 0) for l in lifts for p in dense(l['c'])], R_M)
    cells = {(gx + dx, gy + dy) for gx, gy in near.grid for dx in (-1, 0, 1) for dy in (-1, 0, 1)}
    ways, places, buildings, towns = [], [], [], []
    for f in files:
        print(f'reading {f} (ways, places)', file=sys.stderr)
        for o in osmium.FileProcessor(f).with_locations().with_filter(osmium.filter.KeyFilter('highway', 'amenity', 'shop', 'tourism', 'place')):
            t = o.tags
            k = (t.get('amenity') if t.get('amenity') in AMENITY else 'bicycle' if t.get('shop') == 'bicycle'
                 else 'alpine_hut' if t.get('tourism') == 'alpine_hut' else None)
            n = t.get('name') or ('Repair station' if k == 'bicycle_repair_station' else None)
            if o.is_node():
                if k and n:
                    places.append({'n': n, 'k': k, 'c': rnd(o.location.lon, o.location.lat)})
                elif t.get('place') in TOWNS and 'name' in t:
                    towns.append((t['name'], rnd(o.location.lon, o.location.lat)))
            elif not o.is_way():
                continue
            elif 'highway' in t:
                cls = classify(t, o.id in routes)
                c = coords(o) if cls else None
                if not c or len(c) < 2 or not any(near.cell(p) in cells for p in c):
                    continue  # (cells are R_M wide: one next to a lift's may hold a vertex in reach; group() decides)
                ow = direction(t)
                if ow == -1:  # drawn against the way
                    c.reverse()
                # (a downhill trail is ridden down, unless a tag says both ways or which way)
                down = t.get('mtb:type') == 'downhill' and ow == 0 and 'no' not in (t.get('oneway'), t.get('oneway:bicycle'))
                w = {'n': t.get('name', ''), 'r': min(routes.get(o.id, ()), key=lambda r: (r == 'MTB', len(r), r), default=''),
                     'd': scale(t.get('mtb:scale')), 'k': t['highway'], 'c': c, 'cls': cls, 'mt': 'mtb:type' in t, 'down': down}
                if ow or down:
                    w['o'] = 1
                ways.append(w)
            elif k and n and o.is_closed():
                c = coords(o)
                if c:
                    buildings.append(({'n': n, 'k': k, 'c': rnd(sum(x for x, _ in c) / len(c), sum(y for _, y in c) / len(c))}, c))
    # a place mapped both as a point and as its building: once, the building
    rings = {}
    for b, ring in buildings:
        rings.setdefault((b['n'], b['k']), []).append(ring)
    places = [p for p in places if not any(
        inside(p['c'], ring) or min(dist_m(p['c'], q) for q in ring) <= SAME_M for ring in rings.get((p['n'], p['k']), ()))]
    places += [b for b, _ in buildings]
    near_station = Near(stations, STATION_M)
    at_station = lambda p: bool(near_station.hits(p)) or any(  # noqa: E731
        b[0] <= p[0] <= b[2] and b[1] <= p[1] <= b[3] and inside(p, ring) for b, ring in halls)
    return SimpleNamespace(lifts=lifts, ways=ways, places=places, towns=towns, resorts=resorts, at_station=at_station)


def holding(pts, resorts):
    """[(share, name)], most first: how much of `pts` each landuse=winter_sports name's outlines hold (as ski's)."""
    xs, ys = [p[0] for p in pts], [p[1] for p in pts]
    box, sample = [min(xs), min(ys), max(xs), max(ys)], pts[::max(1, len(pts) // 400)]
    by_name = {}  # (a resort may be mapped as several polygons of one name)
    for name, b, rings in resorts:
        if b[0] > box[2] or b[2] < box[0] or b[1] > box[3] or b[3] < box[1]:
            continue
        share = sum(any(inside(p, ring) for ring in rings) for p in sample if b[0] <= p[0] <= b[2] and b[1] <= p[1] <= b[3]) / len(sample)
        by_name[name] = by_name.get(name, 0) + share
    return sorted(((v, k) for k, v in by_name.items() if v), reverse=True)


def lift_points(a):
    return [p for l in a['lifts'] for p in dense(l['c'])]


def group(lifts, ways, resorts=()):
    """The bike areas: [{"lifts", "ways"}], lifts merged within MERGE_M, and clusters with most of their lifts
    in one winter sports area merged too (Lenzerheide's Rothorn and Scalottas) unless that makes a file over
    MAX_AREA_BYTES; the ways within R_M of them, pruned and simplified; those with under MIN_RIDE_M of singletrail
    left out."""
    up = list(range(len(lifts)))

    def find(i):
        while up[i] != i:
            up[i] = up[up[i]]
            i = up[i]
        return i
    pts = [(p, i) for i, l in enumerate(lifts) for p in dense(l['c'])]
    merge = Near(pts, MERGE_M)
    for p, i in pts:
        for q, j in merge.around(p):
            if find(i) != find(j) and dist_m(p, q) <= MERGE_M:
                up[find(i)] = find(j)
    areas = {}
    for i, l in enumerate(lifts):
        areas.setdefault(find(i), {'lifts': [], 'ways': []})['lifts'].append(l)
    bound = Near([(p, find(i)) for p, i in pts], R_M)
    for w in ways:
        hit = set()
        for p in w['c']:
            hit |= bound.hits(p, hit)
        for a in hit:
            areas[a]['ways'].append(w)
    by_resort = {}
    for a in areas.values():
        s = holding(lift_points(a), resorts)
        if s and s[0][0] >= .5:
            by_resort.setdefault(s[0][1], []).append(a)
    out = [trim(a) for a in areas.values() if not any(a in parts for parts in by_resort.values())]
    for name, parts in by_resort.items():
        while parts:  # (from the first, the nearest parts that still fit)
            g = [parts.pop(0)]
            first, best = lift_points(g[0]), trim(g[0])
            for p in sorted(parts, key=lambda p: min(dist_m(x, y) for x in first for y in lift_points(p))):
                a = trim({'lifts': [l for q in g + [p] for l in q['lifts']],
                          'ways': list({id(w): w for q in g + [p] for w in q['ways']}.values())})
                if a and approx_bytes(a) > MAX_AREA_BYTES:
                    print(f'{name}: {p["lifts"][0]["n"]}… kept apart ({approx_bytes(a) / 1e3:.0f} KB together)', file=sys.stderr)
                elif a:
                    g.append(p)
                    parts.remove(p)
                    best = a
            out.append(best)
    return [by_lifts(a) for a in out if a]


def by_lifts(a):
    """A way passing within JOIN_M of a lift end with no vertex that close gets one at its nearest point there: the
    router joins lift ends to trail vertices only (a simplified way can pass close between two far vertices)."""
    ends = [l['c'][i] for l in a['lifts'] for i in (0, -1)]
    dy = JOIN_M / 111_195
    dx = dy / math.cos(math.radians(48))
    ways = []
    for w in a['ways']:
        c = w['c']
        x0, x1, y0, y1 = min(p[0] for p in c) - dx, max(p[0] for p in c) + dx, min(p[1] for p in c) - dy, max(p[1] for p in c) + dy
        for e in ends:
            if not (x0 <= e[0] <= x1 and y0 <= e[1] <= y1) or any(dist_m(e, p) <= JOIN_M for p in c):
                continue
            i, p = min(((i, rnd(*foot(e, c[i - 1], c[i]))) for i in range(1, len(c))), key=lambda x: dist_m(e, x[1]))
            if dist_m(e, p) <= JOIN_M:
                c = c[:i] + [p] + c[i:]  # (a copy: a way can be in two areas)
        ways.append(w if c is w['c'] else dict(w, c=c))
    return dict(a, ways=ways)


def trim(a):
    """An area's ways pruned and simplified, None with under MIN_RIDE_M of singletrail."""
    if sum(length_m(w['c']) for w in a['ways'] if (w['d'] or 0) >= 1 or w['mt']) < MIN_RIDE_M:
        return None
    ends = [l['c'][i] for l in a['lifts'] for i in (0, -1)]
    kept = prune(a['ways'], ends)
    return {'lifts': a['lifts'], 'ways': simplify(kept)}


def approx_bytes(a):
    """About the size of the area's file before heights (each z taken as 4 digits) and places."""
    return len(json.dumps([[{k: w[k] for k in 'nrdk'}, [[*p, 1000] for p in w['c']]] for w in a['ways']] + a['lifts'],
                          ensure_ascii=False, separators=(',', ':')).encode())


def prune(ways, ends):
    """Roads leading nowhere, until none is left: a piece of road (between the vertices it shares with other ways or
    near a lift end) with an end touching no other way and not within LIFT_END_M of a lift end. Leaves the roads that
    join trails, lifts and each other; the pieces left of one road joined again."""
    lift_ends, at_lift = Near([(e, 0) for e in ends], LIFT_END_M), {}

    def by_lift(p):
        if p not in at_lift:
            at_lift[p] = bool(lift_ends.hits(p))
        return at_lift[p]
    use = Counter(p for w in ways for p in set(w['c']))
    pieces = []
    for w in ways:
        if w['cls'] != 'road':
            pieces.append(w)
            continue
        cut = [0] + [i for i in range(1, len(w['c']) - 1) if use[w['c'][i]] > 1 or by_lift(w['c'][i])] + [len(w['c']) - 1]
        pieces += [dict(w, c=w['c'][a:b + 1], of=(id(w), j)) for j, (a, b) in enumerate(zip(cut, cut[1:]))]
    while True:
        use = Counter(p for w in pieces for p in set(w['c']))
        keep = [w for w in pieces if w['cls'] != 'road' or all(use[p] > 1 or by_lift(p) for p in (w['c'][0], w['c'][-1]))]
        if len(keep) == len(pieces):
            break
        pieces = keep
    out = []
    for w in pieces:  # (in order: a road's pieces one after the other)
        last = out[-1].get('of') if out else None
        if 'of' in w and last and last[0] == w['of'][0] and last[1] + 1 == w['of'][1]:
            out[-1] = dict(out[-1], c=out[-1]['c'] + w['c'][1:], of=w['of'])
        else:
            out.append(w)
    return [{k: v for k, v in w.items() if k != 'of'} for w in out]


def dp(c, tol):
    """Douglas-Peucker: the vertices of c that keep it within tol metres of itself."""
    if len(c) < 3:
        return c
    if c[0] == c[-1]:  # a closed line: its two halves, split at its point farthest from the start
        i = max(range(len(c)), key=lambda i: dist_m(c[0], c[i]))
        if i == 0:  # (all one point)
            return [c[0], c[-1]]
        return dp(c[:i + 1], tol) + dp(c[i:], tol)[1:]
    kx, ky = math.cos(math.radians(c[0][1])) * 111_195, 111_195
    keep = [False] * len(c)
    keep[0] = keep[-1] = True
    todo = [(0, len(c) - 1)]
    while todo:
        a, b = todo.pop()
        ax, ay, bx, by = c[a][0] * kx, c[a][1] * ky, c[b][0] * kx, c[b][1] * ky
        dx, dy = bx - ax, by - ay
        n = dx * dx + dy * dy or 1e-18
        far, fi = 0, -1
        for i in range(a + 1, b):  # (the distance to the segment, not the line through it)
            px, py = c[i][0] * kx - ax, c[i][1] * ky - ay
            f = min(1, max(0, (px * dx + py * dy) / n))
            e = math.hypot(px - f * dx, py - f * dy)
            if e > far:
                far, fi = e, i
        if far > tol:
            keep[fi] = True
            todo += [(a, fi), (fi, b)]
    return [p for p, k in zip(c, keep) if k]


def simplify(ways):
    """Each way simplified (TOL_M), keeping every vertex it shares with another way, as copies (a way can be in two
    areas)."""
    use = Counter(p for w in ways for p in set(w['c']))
    out = []
    for w in ways:
        c = w['c']
        fixed = [i for i, p in enumerate(c) if i in (0, len(c) - 1) or use[p] > 1]
        new = [c[0]]
        for a, b in zip(fixed, fixed[1:]):
            new += dp(c[a:b + 1], TOL_M.get(w['k'], 5))[1:]
        out.append(dict(w, c=new))
    return out


def lv95(p):
    """swisstopo's approximate WGS84 to LV95 formulas (about 1 m), as the key of a height."""
    a, l = (p[1] * 3600 - 169028.66) / 10000, (p[0] * 3600 - 26782.5) / 10000
    e = 2600072.37 + 211455.93 * l - 10938.51 * l * a - 0.36 * l * a * a - 44.54 * l ** 3
    n = 1200147.07 + 308807.95 * a + 3745.25 * l * l + 76.63 * a * a - 194.56 * l * l * a + 119.79 * a ** 3
    return f'{e:.1f},{n:.1f}'


def heights(points):
    """Terrain heights (m) of `points` from swisstopo's profile service, 1000 a request, kept in HEIGHTS, and the
    number of requests made. Stops the build past MAX_REQUESTS, and when a request fails or leaves points without
    (what it fetched kept)."""
    try:
        with open(HEIGHTS, encoding='utf-8') as f:
            have = json.load(f)
    except (OSError, ValueError):
        have = {}
    want = sorted({lv95(p) for p in points} - have.keys())
    if len(want) > MAX_REQUESTS * 1000:
        sys.exit(f'terrain heights: {len(want)} points to ask for, over {MAX_REQUESTS} requests')
    done = n = 0
    err = None
    try:
        for i in range(0, len(want), 1000):
            chunk = [[float(v) for v in k.split(',')] for k in want[i:i + 1000]]
            if len(chunk) == 1:  # (a line needs two points: one 1 m east, its height kept too)
                chunk.append([chunk[0][0] + 1, chunk[0][1]])
            geom = json.dumps({'type': 'LineString', 'coordinates': chunk}, separators=(',', ':'))
            body = urllib.parse.urlencode({'geom': geom, 'sr': '2056', 'nb_points': '2', 'distinct_points': 'true'}).encode()
            req = urllib.request.Request(PROFILE, data=body, headers={'User-Agent': 'mtb-areas-build/1.0'})
            n += 1
            with urllib.request.urlopen(req, timeout=90) as res:
                for row in json.load(res):
                    v = (row.get('alts') or {}).get('DTM2') or (row.get('alts') or {}).get('COMB')
                    if isinstance(v, (int, float)) and v > 0:  # (none, or 0: no height there; not kept, asked again)
                        have[f"{row['easting']:.1f},{row['northing']:.1f}"] = v
            done = min(len(want), i + 1000)
            if n % 20 == 0:
                print(f'terrain heights: {done} of {len(want)}', file=sys.stderr)
            time.sleep(.5)  # (a public service)
    except Exception as e:  # noqa: BLE001 — offline, the service down: nothing written
        err = e
    if done:  # (written whole, then moved over the old: a failed write keeps the heights there were)
        os.makedirs(os.path.dirname(HEIGHTS), exist_ok=True)
        with open(HEIGHTS + '.tmp', 'w', encoding='utf-8') as f:
            json.dump(have, f)
        os.replace(HEIGHTS + '.tmp', HEIGHTS)
    missing = len(set(want) - have.keys())
    # beyond swisstopo's coverage (the extract reaches a little over the border) a point has no height: a few are
    # left to their neighbours' (with_z), many mean the service answered wrong
    if err or missing > OUTSIDE_SHARE * len(points):
        sys.exit(f'terrain heights: {err or "incomplete"}; {missing} points without, nothing written')
    if missing:
        print(f'terrain heights: {missing} points beyond the coverage', file=sys.stderr)
    return have, n


def foot(p, a, b):
    """The point of the segment a-b nearest p."""
    k = math.cos(math.radians(p[1])) ** 2
    dx, dy = b[0] - a[0], b[1] - a[1]
    f = min(1, max(0, ((p[0] - a[0]) * dx * k + (p[1] - a[1]) * dy) / (dx * dx * k + dy * dy or 1e-18)))
    return a[0] + f * dx, a[1] + f * dy


def seg_m(p, a, b):
    """Metres from p to the segment a-b."""
    return dist_m(p, foot(p, a, b))


def onward(a, b):
    """b goes on (not back) from where a ends."""
    (ax, ay), (bx, by) = ((l['c'][-1][0] - l['c'][0][0], l['c'][-1][1] - l['c'][0][1]) for l in (a, b))
    return a is not b and a['c'][-1] == b['c'][0] and ax * bx * math.cos(math.radians(a['c'][0][1])) ** 2 + ay * by > 0


def orient(lifts, at_station):
    """Pieces of one lift (the same kind, the same name or one without) meeting at a point no other lift touches, not
    a station, one drawn against the other: turned to go on from each other, a chain of them the way most of its
    pieces are drawn (a passing loop's track with a piece drawn backwards; join_lifts)."""
    by = {}
    for l in lifts:
        for p in (l['c'][0], l['c'][-1]):
            by.setdefault(p, []).append(l)
    flip = {}
    c = lambda l: l['c'][::-1] if flip[id(l)] else l['c']  # noqa: E731

    def nxt(l, end, name):
        """The piece going on from l's end (-1) or coming to its start (0), turned to, or None; not one named other than
        the chain (`name`: its first name)."""
        p = c(l)[end]
        ab = by[p]
        if len(ab) != 2 or ab[0] is ab[1]:
            return None
        o = ab[0] if ab[1] is l else ab[1]
        if id(o) in flip or o['k'] != l['k'] or (name and o['n'] and name != o['n']) or at_station(p):
            return None
        flip[id(o)] = (o['c'][0] if end else o['c'][-1]) != p  # (going on: o starts at p; coming: o ends at p)
        a, b = (l, o) if end else (o, l)
        if onward({'c': c(a)}, {'c': c(b)}):
            return o
        del flip[id(o)]
        return None
    turned = set()
    for l in lifts:
        if id(l) in flip:
            continue
        flip[id(l)] = False
        chain, name = [l], l['n']
        for end in (-1, 0):
            o = l
            while (o := nxt(o, end, name)) is not None:
                chain.append(o)
                name = name or o['n']
        turn = 2 * sum(flip[id(o)] for o in chain) > len(chain)
        turned |= {id(o) for o in chain if flip[id(o)] != turn}
    return [dict(l, c=l['c'][::-1]) if id(l) in turned else l for l in lifts]


def join_lifts(lifts, at_station):
    """A lift drawn as several ways end to end (the same kind, the same name or one without, each going on from the
    one before, nothing else starting or ending there) as one, unless they meet at a station (`at_station(p)`): where
    they meet is a pylon or a funicular's passing loop, not somewhere to get on. Its ride time: the pieces' one time,
    else their times added up. Pieces named differently are not joined through one with no name. A funicular's passing
    loop (two ways of the lift between the same two points, neither a station, or a way between two vertices of
    another, one inside it) as one of its tracks, also when each track is drawn in pieces (joined first, then the loop
    found on the next pass). Returns the lifts and how many joins."""
    lifts = orient(lifts, at_station)
    tracks, other, ends = {}, set(), Counter(l['c'][-1] for l in lifts)
    for l in lifts:
        key = (l['k'], frozenset((l['c'][0], l['c'][-1])))
        o = tracks.setdefault(key, l)
        if o is not l and (not o['n'] or not l['n'] or o['n'] == l['n']) and not at_station(l['c'][0]) and not at_station(l['c'][-1]):
            if ends[l['c'][0]] > ends[o['c'][0]]:  # (kept: the track drawn the way the line is, going on from it)
                tracks[key], l = l, o
            other.add(id(l))
    on = {}
    for l in lifts:
        for p in l['c']:
            on.setdefault(p, []).append(l)
    for l in lifts:  # (a track from a piece's end or inner vertex back to an inner vertex of it: a loop too, Braunwaldbahn)
        a, b = l['c'][0], l['c'][-1]
        if id(l) not in other and a != b and not at_station(a) and not at_station(b) and any(
                o is not l and id(o) not in other and o['k'] == l['k'] and (not o['n'] or not l['n'] or o['n'] == l['n'])
                and b in o['c'] and {a, b} & set(o['c'][1:-1]) for o in on[a]):
            other.add(id(l))
    loops = len(other)
    lifts = [l for l in lifts if id(l) not in other]
    starts, ends = Counter(l['c'][0] for l in lifts), Counter(l['c'][-1] for l in lifts)
    first = {l['c'][0]: l for l in lifts}
    after = {}
    for a in lifts:
        p, b = a['c'][-1], first.get(a['c'][-1])
        if b and starts[p] == 1 and ends[p] == 1 and b['k'] == a['k'] and (not a['n'] or not b['n'] or a['n'] == b['n']) \
                and onward(a, b) and not at_station(p):
            after[id(a)] = b
    later = {id(b) for b in after.values()}
    out, seen = [], set()
    for l in [l for l in lifts if id(l) not in later] + lifts:  # (then from any piece: a ring of pieces has no first)
        if id(l) in seen:
            continue
        parts, name = [l], l['n']
        seen.add(id(l))
        while id(parts[-1]) in after and id(b := after[id(parts[-1])]) not in seen and not (name and b['n'] and b['n'] != name):
            parts.append(b)
            seen.add(id(b))
            name = name or b['n']
        lift = {'n': name, 'k': l['k'], 'c': [p for q in parts for p in q['c'][:-1]] + [parts[-1]['c'][-1]]}
        ss = [q['s'] for q in parts if 's' in q]
        if ss:  # shortcut: one time on every piece is the whole lift's, else each its section's; equal sections' times are taken for the whole
            s = ss[0] if len(set(ss)) == 1 else sum(ss)
            if s <= 3600:  # (as one way's: longer is a typo; none, the router takes the line's speed)
                lift['s'] = s
        if all('u' in q for q in parts):  # (a tag on one piece says the lift carries bikes)
            lift['u'] = 1
        out.append(lift)
    n = len(lifts) - len(out) + loops
    if n:  # (again, till nothing joins: a loop's tracks in pieces are a loop only once their pieces are joined)
        out, more = join_lifts(out, at_station)
        n += more
    return out, n


def turn_lifts(lifts, at):
    """Lifts drawn summit to valley (top more than max(10 m, 5 % of the length) under the bottom) the right way round."""
    for l in lifts:
        a, b = at(l['c'][0]), at(l['c'][-1])
        if a is not None and b is not None and b < a - max(10, .05 * length_m(l['c'])):
            l['c'].reverse()


def bike_lifts(r, at):
    """The lifts of the bike areas: pieces joined (join_lifts), valley to summit, marked "j" where a lift goes on past a
    station (chain_lifts); a lift no tag says carries bikes kept only in a winter sports area (either end) or with a
    rated or route=mtb trail within TRAIL_M of its top and a climb of CLIMB_M (a town's funicular, a boat lift: not a
    bike lift; a town's paths are often rated)."""
    lifts, n = join_lifts(r.lifts, r.at_station)
    turn_lifts(lifts, at)
    cy = TRAIL_M / 111_195
    cx, segs = cy / math.cos(math.radians(48)), {}  # (a segment under each cell its box touches)
    for w in r.ways:
        if w['cls'] in ('rated', 'route'):
            for a, b in zip(w['c'], w['c'][1:]):
                for gx in range(int(min(a[0], b[0]) // cx), int(max(a[0], b[0]) // cx) + 1):
                    for gy in range(int(min(a[1], b[1]) // cy), int(max(a[1], b[1]) // cy) + 1):
                        segs.setdefault((gx, gy), []).append((a, b))
    by_trail = lambda p: any(seg_m(p, a, b) <= TRAIL_M for dx in (-1, 0, 1) for dy in (-1, 0, 1)  # noqa: E731
                             for a, b in segs.get((int(p[0] // cx) + dx, int(p[1] // cy) + dy), ()))
    ski = lambda p: any(b[0] <= p[0] <= b[2] and b[1] <= p[1] <= b[3] and any(inside(p, x) for x in rings)  # noqa: E731
                        for _, b, rings in r.resorts)
    climbs = lambda l, a, b: a is not None and b is not None and b - a >= CLIMB_M  # noqa: E731 — (unknown: no)
    kept = [l for l in lifts if 'u' not in l or ski(l['c'][0]) or ski(l['c'][-1])
            or (by_trail(l['c'][-1]) and climbs(l, at(l['c'][0]), at(l['c'][-1])))]
    chain_lifts(kept)
    print(f'{n} lift pieces joined, {len(lifts) - len(kept)} lifts with no bike tag left out', file=sys.stderr)
    return kept


def chain_lifts(lifts):
    """A lift drawn as several ways end to end: same name and kind, each piece going on (not back) from where the one
    before ends, with one ride time on every piece (each carries the whole lift's) or a piece under STUB_M with none.
    Its pieces stay apart (a station between is still one to get on or off at); they share the time by length, and
    those after the first are marked "j": no wait of their own at the router (riding on, not boarding). Pieces with
    times of their own are sections with a station between and keep their waits (also with a stub between), as do
    lifts meeting head to head. Returns how many are marked."""
    def goes_on(a, b):
        return onward(a, b) and (('s' in a and a.get('s') == b.get('s')) or any('s' not in x and length_m(x['c']) < STUB_M for x in (a, b)))
    starts, after = {}, {}
    for l in lifts:
        starts.setdefault((l['n'], l['k'], *l['c'][0]), []).append(l)
    for a in lifts:
        taken = {id(b) for b in after.values()}
        b = next((b for b in starts.get((a['n'], a['k'], *a['c'][-1]), ()) if id(b) not in taken and goes_on(a, b)), None)
        if b:
            after[id(a)] = b
    def share(chain):
        same = [l for l in chain if 's' in l]
        total = sum(length_m(l['c']) for l in same)
        for l in same:
            l['s'] = max(1, round(l['s'] * length_m(l['c']) / total))
    taken, n = {id(b) for b in after.values()}, 0
    for l in (l for l in lifts if id(l) not in taken and id(l) in after):
        chain = [l]
        while id(l) in after:
            l = after[id(l)]
            t = next((x['s'] for x in chain if 's' in x), None)
            if 's' in l and t is not None and l['s'] != t:  # a section of its own past a stub: boarded, with a wait
                share(chain)
                chain = [l]
            else:
                l['j'] = 1
                chain.append(l)
                n += 1
        share(chain)
    return n


def with_z(c, at):
    """c as [lon, lat, z], a vertex with no height taking its neighbour's along the way; None when none has one."""
    z = [at(p) for p in c]
    if all(v is None for v in z):
        return None
    for i in range(1, len(z)):
        z[i] = z[i - 1] if z[i] is None else z[i]
    for i in range(len(z) - 2, -1, -1):
        z[i] = z[i + 1] if z[i] is None else z[i]
    return [[p[0], p[1], round(v)] for p, v in zip(c, z)]


# by hand: parts of split ski areas the town rule names after a neighbour (December 2026)
NAMES = {'heremence': 'Veysonnaz', 'valbella': 'Lenzerheide'}


def finish(areas, at, places, towns, resorts=()):
    """The areas as written: [(id, {"n", "b", "lifts", "trails", "places"})]. `at(p)` is the terrain height at p, or
    None. Turns downhill trails drawn uphill (end more than 10 m above the start), and names each area: after the landuse=winter_sports
    outlines holding most of its lifts (from a fifth; two names when both hold a quarter, as ski's), else the town or
    village nearest its lowest bottom station."""
    out = []
    for a in areas:
        trails = []
        for w in a['ways']:
            c = with_z(w['c'], at)
            if not c:
                continue
            if w['down'] and c[-1][2] > c[0][2] + 10:
                c.reverse()
            trails.append({k: v for k, v in (('n', w['n']), ('r', w['r']), ('d', w['d']), ('k', w['k']), ('o', w.get('o')),
                                              ('c', c)) if v not in ('', None)})
        ls = [{k: v for k, v in l.items() if v != ''} for l in a['lifts']]
        pts = [p for f in ls + trails for p in f['c']]
        box = [round(v, 5) for v in (min(p[0] for p in pts), min(p[1] for p in pts), max(p[0] for p in pts), max(p[1] for p in pts))]
        bottoms = [l['c'][0] for l in a['lifts'] if at(l['c'][0]) is not None] or [l['c'][0] for l in a['lifts']]
        low = min(bottoms, key=lambda p: at(p) or 0)
        name = town = min(towns, key=lambda t: dist_m(t[1], low))[0] if towns else 'Bike area'
        # (the town nearest the most bottom stations, the lowest winning a tie: for a part of a split ski area)
        by_bottom = [min(towns, key=lambda t: dist_m(t[1], p))[0] for p in sorted(bottoms, key=lambda p: at(p) or 0)] if towns else [name]
        busiest = max(by_bottom, key=by_bottom.count)
        s = holding(lift_points(a), resorts)
        if s and s[0][0] >= .2:
            name = f'{s[0][1]} / {s[1][1]}' if len(s) > 1 and s[1][0] >= .25 else s[0][1]
        # (by the trails, every PLACE_STEP_M along them, and the lift ends: where a route can start or end, route.ts nearestOn)
        near = Near([(p, 0) for p in [l['c'][i] for l in ls for i in (0, -1)] + [p for t in trails for p in dense(t['c'], PLACE_STEP_M)]], PLACE_M)
        here = [p for p in places if box[0] - .01 < p['c'][0] < box[2] + .01 and box[1] - .01 < p['c'][1] < box[3] + .01 and near.hits(p['c'])]
        named = [l for l in a['lifts'] if l['n']]
        longest = max(named, key=lambda l: length_m(l['c']))['n'] if named else ''
        out.append([name, longest, {'n': name, 'b': box, 'lifts': ls, 'trails': trails, 'places': here},
                    name != town, busiest, sum(length_m(l['c']) for l in a['lifts'])])
    # a winter sports area split in several (MAX_AREA_BYTES): the one with the most lift keeps its name, the others
    # take the name of the town nearest most of their bottom stations (Arosa Lenzerheide and Arosa)
    top = {}
    for o in out:
        if o[3] and o[5] > top.get(o[0], (0, None))[0]:
            top[o[0]] = (o[5], id(o))
    for o in out:
        o[3] = o[3] and top[o[0]][1] != id(o)
        o[0] = o[4] if o[3] else o[0]
    seen = Counter(o[0] for o in out)
    moved = {o[0] for o in out if o[3]}
    used, res = {}, []
    for name, longest, area, renamed, _, _ in sorted(out, key=lambda o: (o[0], o[1], o[2]['b'])):
        if seen[name] > 1 and longest and (renamed or name not in moved):
            # two areas named after one village: the one renamed so, else each, also after its longest lift
            name = f'{name} · {longest}'
        name = NAMES.get(slug(name), name)
        area['n'] = name
        base = slug(name)
        used[base] = used.get(base, 0) + 1
        res.append((base if used[base] == 1 else f'{base}-{used[base]}', area))
    return res


def main(argv):
    new, old = OUT + '.new', OUT + '.old'
    if not os.path.exists(OUT) and os.path.exists(old):  # (a swap that failed half way: the files there were, back)
        os.replace(old, OUT)
    pbf = argv[argv.index('--pbf') + 1] if '--pbf' in argv else None
    r = read(extracts(pbf))
    print(f'{len(r.lifts)} bike lifts ({sum("u" in l for l in r.lifts)} not tagged), {len(r.ways)} ways near them, '
          f'{len(r.places)} places', file=sys.stderr)
    h, n = {}, 0
    at = (lambda p: 0) if '--no-heights' in argv else lambda p: h.get(lv95(p)) or None  # noqa: E731 — (0 is no height: abroad)
    if '--no-heights' not in argv:  # (the lifts' ends first: which way up, and which lifts count, decide the areas)
        h, n = heights({l['c'][i] for l in r.lifts for i in (0, -1)})
    areas = group(bike_lifts(r, at), r.ways, r.resorts)
    if '--no-heights' not in argv:
        h, m = heights({p for a in areas for f in a['ways'] + a['lifts'] for p in f['c']})
        print(f'terrain heights: {n + m} requests', file=sys.stderr)
    out = finish(areas, at, r.places, r.towns, r.resorts)
    files = {aid: json.dumps(a, ensure_ascii=False, separators=(',', ':')) for aid, a in out}
    sizes = sorted(len(s.encode()) for s in files.values())
    km = Counter()
    for _, a in out:
        for t in a['trails']:
            km['S%d' % t['d'] if 'd' in t else t['k']] += length_m(t['c']) / 1000
    print(f'{len(out)} bike areas, {sum(sizes) / 1e6:.1f} MB, median {sizes[len(sizes) // 2] / 1e3:.0f} KB, '
          f'p90 {sizes[int(len(sizes) * .9)] / 1e3:.0f} KB, largest {sizes[-1] / 1e3:.0f} KB; km '
          + ', '.join(f'{k} {v:.0f}' for k, v in km.most_common()), file=sys.stderr)
    bare = [aid for aid, a in out if not a['trails']]
    if not out or bare or sum(sizes) > MAX_BYTES or sizes[-1] > MAX_AREA_BYTES:
        sys.exit(f'{sum(sizes) / 1e6:.1f} MB, largest {sizes[-1] / 1e3:.0f} KB, {len(bare)} areas with no trails: nothing written')
    # (written beside, then swapped in: a build that fails leaves the files there were)
    shutil.rmtree(new, ignore_errors=True)
    os.makedirs(new)
    for aid, s in files.items():
        with open(os.path.join(new, aid + '.json'), 'w', encoding='utf-8') as f:
            f.write(s)
    with open(os.path.join(new, 'areas.json'), 'w', encoding='utf-8') as f:
        json.dump(sorted(({'id': aid, 'n': a['n'], 'b': a['b']} for aid, a in out), key=lambda a: a['id']),
                  f, ensure_ascii=False, separators=(',', ':'))
    shutil.rmtree(old, ignore_errors=True)
    if os.path.exists(OUT):
        os.replace(OUT, old)
    try:
        os.replace(new, OUT)
    except OSError:
        if os.path.exists(old):
            os.replace(old, OUT)
        raise
    shutil.rmtree(old, ignore_errors=True)
    print(f'written to {OUT}', file=sys.stderr)


if __name__ == '__main__':
    main(sys.argv[1:])
