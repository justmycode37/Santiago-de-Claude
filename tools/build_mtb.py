#!/usr/bin/env python3
"""The bike areas of the mountain biking add-on (mtb/, docs/mtb.md), from the Geofabrik Switzerland extract
(tools/osm_pbf.py finds it).

A bike area is the lifts that carry bikes near each other and everything rideable within R_M of them (group()):

- lifts: gondolas, cable cars, mixed lifts, chair lifts and funiculars, not those OpenStreetMap marks disused,
  abandoned or closed (bike_lift()). A bike tag (`aerialway:bicycle`, else `bicycle`) of yes/summer/permissive/designated
  counts, any other leaves the lift out, as do `seasonal=winter` and `aerialway:summer:access=no`. With no bike tag
  (most lifts) cabins count, marked "u" (bikes not confirmed); chair lifts and small cable cars (fewer than 8 seats:
  farm ropeways) do not. Lifts with points (every STEP_M along them) within MERGE_M of each other make one area, as
  do those with most of their points in one landuse=winter_sports area (unless its file would pass MAX_AREA_BYTES).
- ways, kept whole when any vertex is within R_M of the area's lifts, the first of (classify()): rated (`mtb:scale`),
  on a `route=mtb` relation, a bike path (`mtb:type`, or a path with a bicycle yes), a road for getting about. Hiking
  paths with no bike tag are left out: whether they can be ridden, and may be, is not in the data. Roads leading
  nowhere (an end touching no other kept way, not near a lift) are pruned (prune()), then every way is simplified
  (simplify(), keeping the vertices it shares with another).
- areas with under MIN_RIDE_M of trails rated S1 or harder or with an `mtb:type` are left out (town funiculars and
  sightseeing cable cars). Each is named as ski's after the winter sports areas holding most of its lifts, else
  after the town or village nearest its lowest bottom station.

Heights are swisstopo's terrain heights of every kept vertex (heights(), cached; --no-heights writes 0, for tests).
They turn lifts drawn summit to valley and downhill trails drawn uphill the right way round. Writes:

  mtb/areas.json    [{"id", "n": name, "b": [w, s, e, n]}]                     what the add-on loads first
  mtb/<id>.json     {"n", "b", "lifts": [...], "trails": [...], "places": [...]}   one area, loaded when the map shows it

  lift   {"n": name, "k": aerialway or "funicular", "c": [[lon, lat], ...] valley to summit, "s": ride in seconds
          (aerialway:duration), "j": 1 if it goes on from a piece of the same lift (chain_lifts), "u": 1 if no tag
          says it carries bikes}
  trail  {"n": name, "r": ref of its route=mtb relation (the shortest), "d": 0..5 (mtb:scale S0..S5, S6 as 5),
          "k": highway, "o": 1 if one way as drawn (oneway, or a downhill trail), "c": [[lon, lat, z], ...] z the
          terrain height in whole metres}
  place  {"n": name, "k": amenity, shop or tourism value, "c": [lon, lat]}
  (fields with nothing to say are left out)

Needs pyosmium (pip install osmium).  Usage: python tools/build_mtb.py [--pbf FILE] [--no-heights]
"""
import json
import math
import os
import re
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
PLACE_M = 150        # a place this close to a kept vertex is in the area
SAME_M = 10          # a place mapped as a point this close to its own building is that building
STUB_M = 50          # (chain_lifts)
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
            or t.get('aerialway:summer:access') == 'no' or t.get('access') == 'private' or 'canoe' in t:
        # (private: a tunnel's ventilation shaft; canoe: Rheinau's boat portages, mapped as funiculars)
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
    if b in ('no', 'dismount', 'private') or h in NEVER or t.get('area') == 'yes' \
            or (t.get('access') in ('no', 'private') and b not in YES):
        return None
    if scale(t.get('mtb:scale')) is not None:
        return 'rated'
    if routed:
        return 'route'
    if 'mtb:type' in t or (h in PATHS and b in YES):
        return 'bike'
    return 'road' if h in ROADS else None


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
    lifts, routes, resorts = [], {}, []
    for f in files:
        print(f'reading {f} (lifts)', file=sys.stderr)
        for o in (osmium.FileProcessor(f).with_locations().with_areas(osmium.filter.TagFilter(('landuse', 'winter_sports')))
                  .with_filter(osmium.filter.KeyFilter('aerialway', 'railway', 'route', 'landuse'))):
            t = o.tags
            if o.is_area():
                if t.get('landuse') == 'winter_sports' and 'name' in t:
                    try:
                        rings = [[(n.lon, n.lat) for n in ring] for ring in o.outer_rings()]
                    except osmium.InvalidLocationError:
                        continue
                    pts = [p for ring in rings for p in ring]
                    if pts:
                        xs, ys = [p[0] for p in pts], [p[1] for p in pts]
                        resorts.append((t['name'], [min(xs), min(ys), max(xs), max(ys)], rings))
            elif o.is_way():
                kind = t.get('aerialway') if t.get('aerialway') in LIFTS else 'funicular' if t.get('railway') == 'funicular' else None
                u = bike_lift(kind, t)
                c = coords(o) if u is not None else None
                if c and len(c) >= 2:
                    lift = {'n': t.get('name', ''), 'k': kind, 'c': c}
                    s = duration_s(t.get('aerialway:duration'))
                    if s and s <= 3600:  # longer is a typo (or seconds given as minutes)
                        lift['s'] = s
                    if u:
                        lift['u'] = 1
                    lifts.append(lift)
            elif o.is_relation() and t.get('route') == 'mtb':
                for m in o.members:
                    if m.type == 'w':
                        routes.setdefault(m.ref, []).append(t.get('ref', ''))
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
                w = {'n': t.get('name', ''), 'r': min(filter(None, routes.get(o.id, ())), key=lambda r: (len(r), r), default=''),
                     'd': scale(t.get('mtb:scale')), 'k': t['highway'], 'c': c, 'cls': cls,
                     'mt': 'mtb:type' in t, 'down': t.get('mtb:type') == 'downhill'}
                ow = t.get('oneway:bicycle') or t.get('oneway')
                if ow == '-1':  # drawn against the way
                    c.reverse()
                if ow in ('yes', '1', 'true', '-1') or w['down']:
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
    return SimpleNamespace(lifts=lifts, ways=ways, places=places, towns=towns, resorts=resorts)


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
    """The bike areas: [{"lifts", "ways", "near"}], lifts merged within MERGE_M, and clusters with most of their lifts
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
    return [a for a in out if a]


def trim(a):
    """An area's ways pruned and simplified, None with under MIN_RIDE_M of singletrail."""
    if sum(length_m(w['c']) for w in a['ways'] if (w['d'] or 0) >= 1 or w['mt']) < MIN_RIDE_M:
        return None
    ends = [l['c'][i] for l in a['lifts'] for i in (0, -1)]
    kept = prune(a['ways'], ends)
    return {'lifts': a['lifts'], 'ways': simplify(kept), 'near': [p for f in a['lifts'] + kept for p in f['c']]}  # (near: for the places)


def approx_bytes(a):
    """About the size of the area's file before heights (each z taken as 4 digits) and places."""
    return len(json.dumps([[{k: w[k] for k in 'nrdk'}, [[*p, 1000] for p in w['c']]] for w in a['ways']] + a['lifts'],
                          ensure_ascii=False, separators=(',', ':')).encode())


def prune(ways, ends):
    """Roads leading nowhere, until none is left: a road with an end touching no other way (at any vertex) and not
    within LIFT_END_M of a lift end. Leaves the roads that join trails, lifts and each other."""
    at_lift = {}

    def leads(p, use):
        if use[p] > 1:
            return True
        if p not in at_lift:
            at_lift[p] = any(dist_m(p, e) <= LIFT_END_M for e in ends)
        return at_lift[p]
    while True:
        use = Counter(p for w in ways for p in set(w['c']))
        keep = [w for w in ways if w['cls'] != 'road' or (leads(w['c'][0], use) and leads(w['c'][-1], use))]
        if len(keep) == len(ways):
            return ways
        ways = keep


def dp(c, tol):
    """Douglas-Peucker: the vertices of c that keep it within tol metres of itself."""
    if len(c) < 3:
        return c
    kx, ky = math.cos(math.radians(c[0][1])) * 111_195, 111_195
    keep = [False] * len(c)
    keep[0] = keep[-1] = True
    todo = [(0, len(c) - 1)]
    while todo:
        a, b = todo.pop()
        ax, ay, bx, by = c[a][0] * kx, c[a][1] * ky, c[b][0] * kx, c[b][1] * ky
        dx, dy = bx - ax, by - ay
        n = math.hypot(dx, dy) or 1e-9
        far, fi = 0, -1
        for i in range(a + 1, b):
            e = abs((c[i][0] * kx - ax) * dy - (c[i][1] * ky - ay) * dx) / n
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
    number of requests made. Stops past MAX_REQUESTS; offline, the heights there are."""
    try:
        with open(HEIGHTS, encoding='utf-8') as f:
            have = json.load(f)
    except (OSError, ValueError):
        have = {}
    want = sorted({lv95(p) for p in points} - have.keys())
    if len(want) > MAX_REQUESTS * 1000:
        sys.exit(f'terrain heights: {len(want)} points to ask for, over {MAX_REQUESTS} requests')
    done = n = 0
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
                    have[f"{row['easting']:.1f},{row['northing']:.1f}"] = row['alts'].get('DTM2') or row['alts'].get('COMB')
            done = min(len(want), i + 1000)
            if n % 20 == 0:
                print(f'terrain heights: {done} of {len(want)}', file=sys.stderr)
            time.sleep(.5)  # (a public service)
    except Exception as e:  # noqa: BLE001 — offline: the heights there are
        print(f'terrain heights: {e}; {len(want) - done} points without', file=sys.stderr)
    if done:  # (written whole, then moved over the old: a failed write keeps the heights there were)
        os.makedirs(os.path.dirname(HEIGHTS), exist_ok=True)
        with open(HEIGHTS + '.tmp', 'w', encoding='utf-8') as f:
            json.dump(have, f)
        os.replace(HEIGHTS + '.tmp', HEIGHTS)
    return have, n


def chain_lifts(lifts):
    """A lift drawn as several ways end to end: same name and kind, each piece going on (not back) from where the one
    before ends, with one ride time on every piece (each carries the whole lift's) or a piece under STUB_M with none.
    Its pieces stay apart (a station between is still one to get on or off at); they share the time by length, and
    those after the first are marked "j": no wait of their own at the router (riding on, not boarding). Pieces with
    times of their own are sections with a station between and keep their waits (also with a stub between), as do
    lifts meeting head to head. Returns how many are marked."""
    def goes_on(a, b):
        (ax, ay), (bx, by) = ((l['c'][-1][0] - l['c'][0][0], l['c'][-1][1] - l['c'][0][1]) for l in (a, b))
        return (a is not b and a['c'][-1] == b['c'][0] and ax * bx * math.cos(math.radians(a['c'][0][1])) ** 2 + ay * by > 0
                and (('s' in a and a.get('s') == b.get('s')) or any('s' not in x and length_m(x['c']) < STUB_M for x in (a, b))))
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
NAMES = {'verbier': 'La Tzoumaz', 'valbella': 'Lenzerheide'}


def finish(areas, at, places, towns, resorts=()):
    """The areas as written: [(id, {"n", "b", "lifts", "trails", "places"})]. `at(p)` is the terrain height at p, or
    None. Turns lifts drawn summit to valley (top more than max(10 m, 5 % of the length) under the bottom) and downhill
    trails drawn uphill (end more than 10 m above the start), and names each area: after the landuse=winter_sports
    outlines holding most of its lifts (from a fifth; two names when both hold a quarter, as ski's), else the town or
    village nearest its lowest bottom station."""
    lifts = [l for a in areas for l in a['lifts']]
    for l in lifts:
        a, b = at(l['c'][0]), at(l['c'][-1])
        if a is not None and b is not None and b < a - max(10, .05 * length_m(l['c'])):
            l['c'].reverse()
    chain_lifts(lifts)  # (once they go uphill: a piece drawn the wrong way round goes on too)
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
        near = Near([(p, 0) for p in a['near']], PLACE_M)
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
    pbf = argv[argv.index('--pbf') + 1] if '--pbf' in argv else None
    r = read(extracts(pbf))
    print(f'{len(r.lifts)} bike lifts ({sum("u" in l for l in r.lifts)} not tagged), {len(r.ways)} ways near them, '
          f'{len(r.places)} places', file=sys.stderr)
    areas = group(r.lifts, r.ways, r.resorts)
    if '--no-heights' in argv:
        at = lambda p: 0  # noqa: E731
    else:
        h, n = heights({p for a in areas for f in a['ways'] + a['lifts'] for p in f['c']})
        print(f'terrain heights: {n} requests', file=sys.stderr)
        at = lambda p: h.get(lv95(p)) or None  # noqa: E731 — (0 is no height: the service's answer abroad)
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
    if sum(sizes) > MAX_BYTES:
        sys.exit(f'{sum(sizes) / 1e6:.1f} MB, over {MAX_BYTES / 1e6:.0f} MB: nothing written')
    os.makedirs(OUT, exist_ok=True)
    for old in os.listdir(OUT):
        if old.endswith('.json'):
            os.remove(os.path.join(OUT, old))
    for aid, s in files.items():
        with open(os.path.join(OUT, aid + '.json'), 'w', encoding='utf-8') as f:
            f.write(s)
    with open(os.path.join(OUT, 'areas.json'), 'w', encoding='utf-8') as f:
        json.dump(sorted(({'id': aid, 'n': a['n'], 'b': a['b']} for aid, a in out), key=lambda a: a['id']),
                  f, ensure_ascii=False, separators=(',', ':'))
    print(f'written to {OUT}', file=sys.stderr)


if __name__ == '__main__':
    main(sys.argv[1:])
