#!/usr/bin/env python3
"""Build mtb/ bike areas from Geofabrik Switzerland OSM extract.

Usage: python tools/build_mtb.py [--pbf FILE] [--no-heights]
"""
import json, math, os, re, shutil, sys
from collections import Counter
from types import SimpleNamespace
import osmium

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from osm_pbf import CACHE, ROOT, extracts  # noqa: E402
from tool_lib import (  # noqa: E402
    chain_lifts as _chain_lifts, dedup_places, dist_m, duration_s,
    inside_ring as inside, length_m, lift_onward as onward, lv95,
    resort_shares as holding, slug as _slug, swisstopo_heights,
)

OUT = os.path.join(ROOT, 'mtb')
LIFTS = {'gondola', 'cable_car', 'mixed_lift', 'chair_lift'}
CABINS = {'gondola', 'cable_car', 'mixed_lift', 'funicular'}
YES = {'yes', 'summer', 'permissive', 'designated'}
PATHS = {'path', 'footway', 'bridleway'}
ROADS = {'track', 'cycleway', 'unclassified', 'tertiary', 'residential', 'living_street'}
NEVER = {'steps', 'construction', 'proposed', 'motorway', 'trunk'}
AMENITY = {'restaurant', 'cafe', 'fast_food', 'bar', 'pub', 'bicycle_rental', 'bicycle_repair_station'}
TOWNS = {'city', 'town', 'village'}
NOT_RIDDEN = {'no', 'private', 'dismount', 'use_sidepath'}
WORK_ONLY = {'agricultural', 'forestry', 'delivery'}
ONEWAY = {'yes': 1, '1': 1, 'true': 1, '-1': -1, 'no': 0}
TOL_M = {'path': 2, 'footway': 2, 'bridleway': 2}
STEP_M, MERGE_M, R_M, LIFT_END_M, MIN_RIDE_M, MIN_SEATS = 150, 1000, 2000, 100, 3000, 8
PLACE_M, PLACE_STEP_M, SAME_M, STUB_M, STATION_M, TRAIL_M, CLIMB_M, JOIN_M = 150, 25, 10, 50, 30, 300, 150, 40
OUTSIDE_SHARE, MAX_BYTES, MAX_AREA_BYTES, MAX_REQUESTS = .005, 15_000_000, 300_000, 400
HEIGHTS = os.path.join(CACHE, 'mtb-heights.json')
NAMES = {'heremence': 'Veysonnaz', 'valbella': 'Lenzerheide'}


def dead(t, lift=False):
    return ('yes' in (t.get('disused'), t.get('abandoned'))
            or t.get('operational_status') in ('closed', 'out_of_order', 'abandoned')
            or (lift and 'no' in (t.get('access'), t.get('aerialway:access'))))


def rnd(lon, lat):
    return (round(lon, 5), round(lat, 5))


def slug(name):
    return _slug(name, 'bike-area')


def chain_lifts(lifts):
    return _chain_lifts(lifts, STUB_M)


def bike_lift(kind, t):
    b = t.get('aerialway:bicycle') or t.get('bicycle')
    if (kind not in CABINS | {'chair_lift'} or dead(t, lift=True) or t.get('seasonal') == 'winter'
            or t.get('aerialway:summer:access') == 'no' or t.get('access') == 'private' or 'canoe' in t
            or t.get('funicular') in ('inclined_elevator', 'miniature') or t.get('usage') in ('industrial', 'private')
            or t.get('passenger') == 'no' or (kind == 'funicular' and re.search(r'aufzug|lift\b', t.get('name', ''), re.I))):
        return None
    if b is not None:
        return 0 if b in YES else None
    seats = re.match(r'\d+', t.get('aerialway:occupancy', ''))
    return None if kind not in CABINS or (kind == 'cable_car' and seats and int(seats.group()) < MIN_SEATS) else 1


def scale(v):
    d = re.findall(r'[0-6]', v or '')
    return min(5, max(map(int, d))) if d else None


def direction(t):
    ow = next((ONEWAY[v] for v in (t.get('oneway:bicycle'), t.get('oneway')) if v in ONEWAY),
              1 if t.get('junction') == 'roundabout' else 0)
    free = t.get('oneway:bicycle') == 'no'
    def shut(d):
        k = next((k for m in ('bicycle', 'vehicle', 'access') for k in (f'{m}:{d}', m)
                  if k in t and not (free and m != 'bicycle' and k != m and t[k] == 'no')), None)
        return bool(k) and {x.strip() for x in t[k].split(';')} <= NOT_RIDDEN | (set() if k.startswith('bicycle') else WORK_ONLY)
    on, back = ow != -1 and not shut('forward'), ow != 1 and not shut('backward')
    return 0 if on and back else 1 if on else -1 if back else None


def classify(t, routed):
    h, b = t.get('highway'), t.get('bicycle')
    if h in NEVER or t.get('area') == 'yes' or direction(t) is None:
        return None
    if scale(t.get('mtb:scale')) is not None: return 'rated'
    if routed: return 'route'
    if 'mtb:type' in t or (h in PATHS and b in YES): return 'bike'
    return 'road' if h in ROADS else None


def coords(w):
    try:
        return [rnd(n.lon, n.lat) for n in w.nodes]
    except osmium.InvalidLocationError:
        return None


class Near:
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
        return {v for q, v in self.around(p) if v not in skip and dist_m(p, q) <= self.m}


def dense(c, step=STEP_M):
    out = [c[0]]
    for a, b in zip(c, c[1:]):
        n = max(1, int(dist_m(a, b) // step))
        out += [(a[0] + (b[0] - a[0]) * j / n, a[1] + (b[1] - a[1]) * j / n) for j in range(1, n + 1)]
    return out


def read(files):
    lifts, routes, resorts, stations, halls = [], {}, [], [], []
    for f in files:
        print(f'reading {f} (lifts)', file=sys.stderr)
        for o in (osmium.FileProcessor(f).with_locations().with_areas(osmium.filter.TagFilter(('landuse', 'winter_sports')))
                  .with_filter(osmium.filter.KeyFilter('aerialway', 'railway', 'route', 'landuse', 'public_transport'))):
            t = o.tags
            st = (t.get('aerialway') == 'station' or t.get('railway') in ('station', 'halt', 'stop')
                  or t.get('public_transport') in ('stop_position', 'station'))
            if o.is_node():
                if st:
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
            elif o.is_way() and st:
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
                    if s and 0 < s <= 3600: lift['s'] = s
                    if u: lift['u'] = 1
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
                if k and n: places.append({'n': n, 'k': k, 'c': rnd(o.location.lon, o.location.lat)})
                elif t.get('place') in TOWNS and 'name' in t: towns.append((t['name'], rnd(o.location.lon, o.location.lat)))
            elif not o.is_way():
                continue
            elif 'highway' in t:
                cls = classify(t, o.id in routes)
                c = coords(o) if cls else None
                if not c or len(c) < 2 or not any(near.cell(p) in cells for p in c):
                    continue
                ow = direction(t)
                if ow == -1: c.reverse()
                down = t.get('mtb:type') == 'downhill' and ow == 0 and 'no' not in (t.get('oneway'), t.get('oneway:bicycle'))
                w = {'n': t.get('name', ''), 'r': min(routes.get(o.id, ()), key=lambda r: (r == 'MTB', len(r), r), default=''),
                     'd': scale(t.get('mtb:scale')), 'k': t['highway'], 'c': c, 'cls': cls, 'mt': 'mtb:type' in t, 'down': down}
                if ow or down: w['o'] = 1
                ways.append(w)
            elif k and n and o.is_closed() and (c := coords(o)):
                buildings.append(({'n': n, 'k': k, 'c': rnd(sum(x for x, _ in c) / len(c), sum(y for _, y in c) / len(c))}, c))
    places = dedup_places(places, buildings, SAME_M)
    near_station = Near(stations, STATION_M)
    at_station = lambda p: bool(near_station.hits(p)) or any(b[0] <= p[0] <= b[2] and b[1] <= p[1] <= b[3] and inside(p, ring) for b, ring in halls)
    return SimpleNamespace(lifts=lifts, ways=ways, places=places, towns=towns, resorts=resorts, at_station=at_station)


def lift_points(a):
    return [p for l in a['lifts'] for p in dense(l['c'])]


def foot(p, a, b):
    k = math.cos(math.radians(p[1])) ** 2
    dx, dy = b[0] - a[0], b[1] - a[1]
    f = min(1, max(0, ((p[0] - a[0]) * dx * k + (p[1] - a[1]) * dy) / (dx * dx * k + dy * dy or 1e-18)))
    return a[0] + f * dx, a[1] + f * dy


def seg_m(p, a, b):
    return dist_m(p, foot(p, a, b))


def dp(c, tol):
    if len(c) < 3:
        return c
    if c[0] == c[-1]:
        i = max(range(len(c)), key=lambda i: dist_m(c[0], c[i]))
        return [c[0], c[-1]] if i == 0 else dp(c[:i + 1], tol) + dp(c[i:], tol)[1:]
    kx, ky = math.cos(math.radians(c[0][1])) * 111_195, 111_195
    keep = [False] * len(c)
    keep[0] = keep[-1] = True
    todo = [(0, len(c) - 1)]
    while todo:
        a, b = todo.pop()
        ax, ay, bx, by = c[a][0] * kx, c[a][1] * ky, c[b][0] * kx, c[b][1] * ky
        dx, dy = bx - ax, by - ay
        n, far, fi = dx * dx + dy * dy or 1e-18, 0, -1
        for i in range(a + 1, b):
            px, py = c[i][0] * kx - ax, c[i][1] * ky - ay
            f = min(1, max(0, (px * dx + py * dy) / n))
            e = math.hypot(px - f * dx, py - f * dy)
            if e > far: far, fi = e, i
        if far > tol:
            keep[fi] = True
            todo += [(a, fi), (fi, b)]
    return [p for p, k in zip(c, keep) if k]


def prune(ways, ends):
    lift_ends, at_lift = Near([(e, 0) for e in ends], LIFT_END_M), {}
    by_lift = lambda p: at_lift.setdefault(p, bool(lift_ends.hits(p)))
    use = Counter(p for w in ways for p in set(w['c']))
    pieces = []
    for w in ways:
        if w['cls'] != 'road':
            pieces.append(w)
        else:
            cut = [0] + [i for i in range(1, len(w['c']) - 1) if use[w['c'][i]] > 1 or by_lift(w['c'][i])] + [len(w['c']) - 1]
            pieces += [dict(w, c=w['c'][a:b + 1], of=(id(w), j)) for j, (a, b) in enumerate(zip(cut, cut[1:]))]
    while True:
        use = Counter(p for w in pieces for p in set(w['c']))
        keep = [w for w in pieces if w['cls'] != 'road' or all(use[p] > 1 or by_lift(p) for p in (w['c'][0], w['c'][-1]))]
        if len(keep) == len(pieces): break
        pieces = keep
    out = []
    for w in pieces:
        last = out[-1].get('of') if out else None
        if 'of' in w and last and last[0] == w['of'][0] and last[1] + 1 == w['of'][1]:
            out[-1] = dict(out[-1], c=out[-1]['c'] + w['c'][1:], of=w['of'])
        else:
            out.append(w)
    return [{k: v for k, v in w.items() if k != 'of'} for w in out]


def simplify(ways):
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


def approx_bytes(a):
    return len(json.dumps([[{k: w[k] for k in 'nrdk'}, [[*p, 1000] for p in w['c']]] for w in a['ways']] + a['lifts'],
                          ensure_ascii=False, separators=(',', ':')).encode())


def trim(a):
    if sum(length_m(w['c']) for w in a['ways'] if (w['d'] or 0) >= 1 or w['mt']) < MIN_RIDE_M:
        return None
    ends = [l['c'][i] for l in a['lifts'] for i in (0, -1)]
    return {'lifts': a['lifts'], 'ways': simplify(prune(a['ways'], ends))}


def by_lifts(a):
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
                c = c[:i] + [p] + c[i:]
        ways.append(w if c is w['c'] else dict(w, c=c))
    return dict(a, ways=ways)


def group(lifts, ways, resorts=()):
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
        while parts:
            g = [parts.pop(0)]
            first, best = lift_points(g[0]), trim(g[0])
            for p in sorted(parts, key=lambda p: min(dist_m(x, y) for x in first for y in lift_points(p))):
                a = trim({'lifts': [l for q in g + [p] for l in q['lifts']],
                          'ways': list({id(w): w for q in g + [p] for w in q['ways']}.values())})
                if a and approx_bytes(a) > MAX_AREA_BYTES:
                    print(f'{name}: {p["lifts"][0]["n"]}… kept apart', file=sys.stderr)
                elif a:
                    g.append(p)
                    parts.remove(p)
                    best = a
            out.append(best)
    return [by_lifts(a) for a in out if a]


def orient(lifts, at_station):
    by, flip, turned = {}, {}, set()
    for l in lifts:
        for p in (l['c'][0], l['c'][-1]):
            by.setdefault(p, []).append(l)
    c = lambda l: l['c'][::-1] if flip[id(l)] else l['c']
    def nxt(l, end, name):
        p = c(l)[end]
        ab = by[p]
        if len(ab) != 2 or ab[0] is ab[1]:
            return None
        o = ab[0] if ab[1] is l else ab[1]
        if id(o) in flip or o['k'] != l['k'] or (name and o['n'] and name != o['n']) or at_station(p):
            return None
        flip[id(o)] = (o['c'][0] if end else o['c'][-1]) != p
        a, b = (l, o) if end else (o, l)
        if onward({'c': c(a)}, {'c': c(b)}):
            return o
        del flip[id(o)]
        return None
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
    lifts = orient(lifts, at_station)
    tracks, other, ends = {}, set(), Counter(l['c'][-1] for l in lifts)
    for l in lifts:
        key = (l['k'], frozenset((l['c'][0], l['c'][-1])))
        o = tracks.setdefault(key, l)
        if o is not l and (not o['n'] or not l['n'] or o['n'] == l['n']) and not at_station(l['c'][0]) and not at_station(l['c'][-1]):
            if ends[l['c'][0]] > ends[o['c'][0]]:
                tracks[key], l = l, o
            other.add(id(l))
    on = {}
    for l in lifts:
        for p in l['c']:
            on.setdefault(p, []).append(l)
    for l in lifts:
        a, b = l['c'][0], l['c'][-1]
        if id(l) not in other and a != b and not at_station(a) and not at_station(b) and any(
                o is not l and id(o) not in other and o['k'] == l['k'] and (not o['n'] or not l['n'] or o['n'] == l['n'])
                and b in o['c'] and {a, b} & set(o['c'][1:-1]) for o in on[a]):
            other.add(id(l))
    loops = len(other)
    lifts = [l for l in lifts if id(l) not in other]
    starts, ends = Counter(l['c'][0] for l in lifts), Counter(l['c'][-1] for l in lifts)
    first, after = {l['c'][0]: l for l in lifts}, {}
    for a in lifts:
        p, b = a['c'][-1], first.get(a['c'][-1])
        if b and starts[p] == 1 and ends[p] == 1 and b['k'] == a['k'] and (not a['n'] or not b['n'] or a['n'] == b['n']) and onward(a, b) and not at_station(p):
            after[id(a)] = b
    later, out, seen = {id(b) for b in after.values()}, [], set()
    for l in [l for l in lifts if id(l) not in later] + lifts:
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
        if ss:
            s = ss[0] if len(set(ss)) == 1 else sum(ss)
            if s <= 3600: lift['s'] = s
        if all('u' in q for q in parts):
            lift['u'] = 1
        out.append(lift)
    n = len(lifts) - len(out) + loops
    if n:
        out, more = join_lifts(out, at_station)
        n += more
    return out, n


def bike_lifts(r, at):
    lifts, n = join_lifts(r.lifts, r.at_station)
    for l in lifts:
        a, b = at(l['c'][0]), at(l['c'][-1])
        if a is not None and b is not None and b < a - max(10, .05 * length_m(l['c'])):
            l['c'].reverse()
    cy = TRAIL_M / 111_195
    cx, segs = cy / math.cos(math.radians(48)), {}
    for w in r.ways:
        if w['cls'] in ('rated', 'route'):
            for a, b in zip(w['c'], w['c'][1:]):
                for gx in range(int(min(a[0], b[0]) // cx), int(max(a[0], b[0]) // cx) + 1):
                    for gy in range(int(min(a[1], b[1]) // cy), int(max(a[1], b[1]) // cy) + 1):
                        segs.setdefault((gx, gy), []).append((a, b))
    by_trail = lambda p: any(seg_m(p, a, b) <= TRAIL_M for dx in (-1, 0, 1) for dy in (-1, 0, 1)
                             for a, b in segs.get((int(p[0] // cx) + dx, int(p[1] // cy) + dy), ()))
    ski = lambda p: any(b[0] <= p[0] <= b[2] and b[1] <= p[1] <= b[3] and any(inside(p, x) for x in rings) for _, b, rings in r.resorts)
    climbs = lambda a, b: a is not None and b is not None and b - a >= CLIMB_M
    kept = [l for l in lifts if 'u' not in l or ski(l['c'][0]) or ski(l['c'][-1])
            or (by_trail(l['c'][-1]) and climbs(at(l['c'][0]), at(l['c'][-1])))]
    chain_lifts(kept)
    print(f'{n} lift pieces joined, {len(lifts) - len(kept)} lifts with no bike tag left out', file=sys.stderr)
    return kept


def with_z(c, at):
    z = [at(p) for p in c]
    if all(v is None for v in z):
        return None
    for i in range(1, len(z)):
        if z[i] is None: z[i] = z[i - 1]
    for i in range(len(z) - 2, -1, -1):
        if z[i] is None: z[i] = z[i + 1]
    return [[p[0], p[1], round(v)] for p, v in zip(c, z)]


def finish(areas, at, places, towns, resorts=()):
    out = []
    for a in areas:
        trails = []
        for w in a['ways']:
            c = with_z(w['c'], at)
            if not c:
                continue
            if w['down'] and c[-1][2] > c[0][2] + 10:
                c.reverse()
            trails.append({k: v for k, v in (('n', w['n']), ('r', w['r']), ('d', w['d']), ('k', w['k']), ('o', w.get('o')), ('c', c)) if v not in ('', None)})
        ls = [{k: v for k, v in l.items() if v != ''} for l in a['lifts']]
        pts = [p for f in ls + trails for p in f['c']]
        box = [round(v, 5) for v in (min(p[0] for p in pts), min(p[1] for p in pts), max(p[0] for p in pts), max(p[1] for p in pts))]
        bottoms = [l['c'][0] for l in a['lifts'] if at(l['c'][0]) is not None] or [l['c'][0] for l in a['lifts']]
        low = min(bottoms, key=lambda p: at(p) or 0)
        name = town = min(towns, key=lambda t: dist_m(t[1], low))[0] if towns else 'Bike area'
        by_bottom = [min(towns, key=lambda t: dist_m(t[1], p))[0] for p in sorted(bottoms, key=lambda p: at(p) or 0)] if towns else [name]
        busiest = max(by_bottom, key=by_bottom.count)
        s = holding(lift_points(a), resorts)
        if s and s[0][0] >= .2:
            name = f'{s[0][1]} / {s[1][1]}' if len(s) > 1 and s[1][0] >= .25 else s[0][1]
        near = Near([(p, 0) for p in [l['c'][i] for l in ls for i in (0, -1)] + [p for t in trails for p in dense(t['c'], PLACE_STEP_M)]], PLACE_M)
        here = [p for p in places if box[0] - .01 < p['c'][0] < box[2] + .01 and box[1] - .01 < p['c'][1] < box[3] + .01 and near.hits(p['c'])]
        named = [l for l in a['lifts'] if l['n']]
        longest = max(named, key=lambda l: length_m(l['c']))['n'] if named else ''
        out.append([name, longest, {'n': name, 'b': box, 'lifts': ls, 'trails': trails, 'places': here},
                    name != town, busiest, sum(length_m(l['c']) for l in a['lifts'])])
    top = {}
    for o in out:
        if o[3] and o[5] > top.get(o[0], (0, None))[0]:
            top[o[0]] = (o[5], id(o))
    for o in out:
        o[3] = o[3] and top[o[0]][1] != id(o)
        o[0] = o[4] if o[3] else o[0]
    seen, moved, used, res = Counter(o[0] for o in out), {o[0] for o in out if o[3]}, {}, []
    for name, longest, area, renamed, _, _ in sorted(out, key=lambda o: (o[0], o[1], o[2]['b'])):
        if seen[name] > 1 and longest and (renamed or name not in moved):
            name = f'{name} · {longest}'
        name = NAMES.get(slug(name), name)
        area['n'] = name
        base = slug(name)
        used[base] = used.get(base, 0) + 1
        res.append((base if used[base] == 1 else f'{base}-{used[base]}', area))
    return res


def heights(points):
    return swisstopo_heights(points, HEIGHTS, ua='mtb-areas-build/1.0', max_requests=MAX_REQUESTS, outside_share=OUTSIDE_SHARE)


def main(argv):
    new, old = OUT + '.new', OUT + '.old'
    if not os.path.exists(OUT) and os.path.exists(old):
        os.replace(old, OUT)
    pbf = argv[argv.index('--pbf') + 1] if '--pbf' in argv else None
    r = read(extracts(pbf))
    h, n = {}, 0
    at = (lambda p: 0) if '--no-heights' in argv else lambda p: h.get(lv95(p)) or None
    if '--no-heights' not in argv:
        h, n = heights({l['c'][i] for l in r.lifts for i in (0, -1)})
    areas = group(bike_lifts(r, at), r.ways, r.resorts)
    if '--no-heights' not in argv:
        h, m = heights({p for a in areas for f in a['ways'] + a['lifts'] for p in f['c']})
        print(f'terrain heights: {n + m} requests', file=sys.stderr)
    out = finish(areas, at, r.places, r.towns, r.resorts)
    files = {aid: json.dumps(a, ensure_ascii=False, separators=(',', ':')) for aid, a in out}
    sizes = sorted(len(s.encode()) for s in files.values())
    bare = [aid for aid, a in out if not a['trails']]
    if not out or bare or sum(sizes) > MAX_BYTES or sizes[-1] > MAX_AREA_BYTES:
        sys.exit(f'{sum(sizes) / 1e6:.1f} MB, largest {sizes[-1] / 1e3:.0f} KB, {len(bare)} empty: nothing written')
    shutil.rmtree(new, ignore_errors=True)
    os.makedirs(new)
    for aid, s in files.items():
        open(os.path.join(new, aid + '.json'), 'w', encoding='utf-8').write(s)
    json.dump(sorted(({'id': aid, 'n': a['n'], 'b': a['b']} for aid, a in out), key=lambda a: a['id']),
              open(os.path.join(new, 'areas.json'), 'w', encoding='utf-8'), ensure_ascii=False, separators=(',', ':'))
    shutil.rmtree(old, ignore_errors=True)
    if os.path.exists(OUT): os.replace(OUT, old)
    try:
        os.replace(new, OUT)
    except OSError:
        if os.path.exists(old): os.replace(old, OUT)
        raise
    shutil.rmtree(old, ignore_errors=True)
    print(f'{len(out)} bike areas ({sum(sizes) / 1e6:.1f} MB) -> {OUT}', file=sys.stderr)


if __name__ == '__main__':
    main(sys.argv[1:])
