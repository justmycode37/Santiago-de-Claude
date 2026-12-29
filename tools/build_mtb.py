#!/usr/bin/env python3
"""Build data/mtb/ bike areas from Geofabrik Switzerland OSM extract. Usage: python tools/build_mtb.py [--pbf FILE] [--no-heights]"""

import json, math, os, re, shutil, sys, osmium
from collections import Counter
from types import SimpleNamespace

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from osm_pbf import CACHE, ROOT, extracts  # noqa: E402
from tool_lib import (  # noqa: E402
    DSU,
    Near,
    chain_lifts as _chain_lifts,
    dedup_places,
    dist_m,
    duration_s,
    inside_ring as inside,
    length_m,
    lift_onward as onward,
    lv95,
    resort_shares as holding,
    simplify_idx,
    slug as _slug,
    swisstopo_heights,
    winter_resort,
)

OUT, HEIGHTS = os.path.join(ROOT, 'data/mtb'), os.path.join(CACHE, 'mtb-heights.json')
LIFTS, CABINS = (
    {'gondola', 'cable_car', 'mixed_lift', 'chair_lift'},
    {'gondola', 'cable_car', 'mixed_lift', 'funicular'},
)
YES, PATHS, TOWNS = (
    {'yes', 'summer', 'permissive', 'designated'},
    {'path', 'footway', 'bridleway'},
    {'city', 'town', 'village'},
)
ROADS = {'track', 'cycleway', 'unclassified', 'tertiary', 'residential', 'living_street'}
NEVER, NOT_RIDDEN = (
    {'steps', 'construction', 'proposed', 'motorway', 'trunk'},
    {'no', 'private', 'dismount', 'use_sidepath'},
)
AMENITY = {'restaurant', 'cafe', 'fast_food', 'bar', 'pub', 'bicycle_rental', 'bicycle_repair_station'}
WORK_ONLY, ONEWAY = {'agricultural', 'forestry', 'delivery'}, {'yes': 1, '1': 1, 'true': 1, '-1': -1, 'no': 0}
TOL_M, NAMES = {'path': 2, 'footway': 2, 'bridleway': 2}, {'heremence': 'Veysonnaz', 'valbella': 'Lenzerheide'}
STEP_M, MERGE_M, R_M, LIFT_END_M, MIN_RIDE_M, MIN_SEATS = 150, 1000, 2000, 100, 3000, 8
PLACE_M, PLACE_STEP_M, SAME_M, STUB_M, STATION_M, TRAIL_M, CLIMB_M, JOIN_M = 150, 25, 10, 50, 30, 300, 150, 40
OUTSIDE_SHARE, MAX_BYTES, MAX_AREA_BYTES, MAX_REQUESTS = 0.005, 15_000_000, 300_000, 400
rnd, slug, chain_lifts = (
    (lambda x, y: (round(x, 5), round(y, 5))),
    (lambda n: _slug(n, 'bike-area')),
    (lambda ls: _chain_lifts(ls, STUB_M)),
)
lift_points, seg_m = (
    (lambda a: [p for l in a['lifts'] for p in dense(l['c'])]),
    (lambda p, a, b: dist_m(p, foot(p, a, b))),
)
scale = lambda v: min(5, max(map(int, d))) if (d := re.findall(r'[0-6]', v or '')) else None
_same_lift = lambda a, b: a['k'] == b['k'] and (not a['n'] or not b['n'] or a['n'] == b['n'])
heights = lambda pts: swisstopo_heights(
    pts, HEIGHTS, ua='mtb-areas-build/1.0', max_requests=MAX_REQUESTS, outside_share=OUTSIDE_SHARE
)
dead = lambda t, lift=False: (
    'yes' in (t.get('disused'), t.get('abandoned'))
    or t.get('operational_status') in ('closed', 'out_of_order', 'abandoned')
    or (lift and 'no' in (t.get('access'), t.get('aerialway:access')))
)
approx_bytes = lambda a: len(
    json.dumps(
        [[{k: w[k] for k in 'nrdk'}, [[*p, 1000] for p in w['c']]] for w in a['ways']] + a['lifts'],
        ensure_ascii=False,
        separators=(',', ':'),
    ).encode()
)


def bike_lift(kind, t):
    b = t.get('aerialway:bicycle') or t.get('bicycle')
    if (
        kind not in CABINS | {'chair_lift'}
        or dead(t, lift=True)
        or t.get('seasonal') == 'winter'
        or t.get('aerialway:summer:access') == 'no'
        or t.get('access') == 'private'
        or 'canoe' in t
        or t.get('funicular') in ('inclined_elevator', 'miniature')
        or t.get('usage') in ('industrial', 'private')
        or t.get('passenger') == 'no'
        or (kind == 'funicular' and re.search(r'aufzug|lift\b', t.get('name', ''), re.I))
    ):
        return None
    if b is not None:
        return 0 if b in YES else None
    seats = re.match(r'\d+', t.get('aerialway:occupancy', ''))
    return None if kind not in CABINS or (kind == 'cable_car' and seats and int(seats.group()) < MIN_SEATS) else 1


def direction(t):
    ow = next(
        (ONEWAY[v] for v in (t.get('oneway:bicycle'), t.get('oneway')) if v in ONEWAY),
        1 if t.get('junction') == 'roundabout' else 0,
    )
    free = t.get('oneway:bicycle') == 'no'

    def shut(d):
        k = next(
            (
                k
                for m in ('bicycle', 'vehicle', 'access')
                for k in (f'{m}:{d}', m)
                if k in t and not (free and m != 'bicycle' and k != m and t[k] == 'no')
            ),
            None,
        )
        return bool(k) and {x.strip() for x in t[k].split(';')} <= NOT_RIDDEN | (
            set() if k.startswith('bicycle') else WORK_ONLY
        )

    on, back = ow != -1 and not shut('forward'), ow != 1 and not shut('backward')
    return 0 if on and back else 1 if on else -1 if back else None


def classify(t, routed):
    h, b = t.get('highway'), t.get('bicycle')
    if h in NEVER or t.get('area') == 'yes' or direction(t) is None:
        return None
    return (
        'rated'
        if scale(t.get('mtb:scale')) is not None
        else 'route'
        if routed
        else 'bike'
        if ('mtb:type' in t or (h in PATHS and b in YES))
        else ('road' if h in ROADS else None)
    )


def coords(w):
    try:
        return [rnd(n.lon, n.lat) for n in w.nodes]
    except osmium.InvalidLocationError:
        return None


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
        for o in (
            osmium.FileProcessor(f)
            .with_locations()
            .with_areas(osmium.filter.TagFilter(('landuse', 'winter_sports')))
            .with_filter(osmium.filter.KeyFilter('aerialway', 'railway', 'route', 'landuse', 'public_transport'))
        ):
            t = o.tags
            st = (
                t.get('aerialway') == 'station'
                or t.get('railway') in ('station', 'halt', 'stop')
                or t.get('public_transport') in ('stop_position', 'station')
            )
            if o.is_node() and st:
                stations.append((rnd(o.location.lon, o.location.lat), 0))
            elif o.is_area() and (res := winter_resort(o)):
                resorts.append(res)
            elif o.is_way() and st and o.is_closed() and (c := coords(o)):
                halls.append(([fn(v) for fn in (min, max) for v in zip(*c)], c))
            elif o.is_way() and not st:
                kind = (
                    t.get('aerialway')
                    if t.get('aerialway') in LIFTS
                    else 'funicular'
                    if t.get('railway') == 'funicular'
                    else None
                )
                if (u := bike_lift(kind, t)) is not None and (c := coords(o)) and len(c) >= 2:
                    s = duration_s(t.get('aerialway:duration'))
                    lifts.append(
                        {
                            'n': t.get('name', ''),
                            'k': kind,
                            'c': c,
                            **({'s': s} if s and 0 < s <= 3600 else {}),
                            **({'u': 1} if u else {}),
                        }
                    )
            elif o.is_relation() and t.get('route') == 'mtb':
                for m in (m for m in o.members if m.type == 'w'):
                    routes.setdefault(m.ref, []).append(t.get('ref') or t.get('name') or 'MTB')
    near = Near([(p, 0) for l in lifts for p in dense(l['c'])], R_M)
    cells, ways, places, buildings, towns = (
        {(gx + dx, gy + dy) for gx, gy in near.grid for dx in (-1, 0, 1) for dy in (-1, 0, 1)},
        [],
        [],
        [],
        [],
    )
    for f in files:
        print(f'reading {f} (ways, places)', file=sys.stderr)
        for o in (
            osmium.FileProcessor(f)
            .with_locations()
            .with_filter(osmium.filter.KeyFilter('highway', 'amenity', 'shop', 'tourism', 'place'))
        ):
            t = o.tags
            k = (
                t.get('amenity')
                if t.get('amenity') in AMENITY
                else 'bicycle'
                if t.get('shop') == 'bicycle'
                else 'alpine_hut'
                if t.get('tourism') == 'alpine_hut'
                else None
            )
            n = t.get('name') or ('Repair station' if k == 'bicycle_repair_station' else None)
            if o.is_node() and k and n:
                places.append({'n': n, 'k': k, 'c': rnd(o.location.lon, o.location.lat)})
            elif o.is_node() and t.get('place') in TOWNS and 'name' in t:
                towns.append((t['name'], rnd(o.location.lon, o.location.lat)))
            elif (
                o.is_way()
                and 'highway' in t
                and (cls := classify(t, o.id in routes))
                and (c := coords(o))
                and len(c) >= 2
                and any(near.cell(p) in cells for p in c)
            ):
                if (ow := direction(t)) == -1:
                    c.reverse()
                down = (
                    t.get('mtb:type') == 'downhill'
                    and ow == 0
                    and 'no' not in (t.get('oneway'), t.get('oneway:bicycle'))
                )
                ways.append(
                    {
                        'n': t.get('name', ''),
                        'r': min(routes.get(o.id, ()), key=lambda r: (r == 'MTB', len(r), r), default=''),
                        'd': scale(t.get('mtb:scale')),
                        'k': t['highway'],
                        'c': c,
                        'cls': cls,
                        'mt': 'mtb:type' in t,
                        'down': down,
                        **({'o': 1} if ow or down else {}),
                    }
                )
            elif o.is_way() and k and n and o.is_closed() and (c := coords(o)):
                buildings.append(
                    ({'n': n, 'k': k, 'c': rnd(sum(x for x, _ in c) / len(c), sum(y for _, y in c) / len(c))}, c)
                )
    near_station = Near(stations, STATION_M)
    at_station = lambda p: (
        bool(near_station.hits(p))
        or any(b[0] <= p[0] <= b[2] and b[1] <= p[1] <= b[3] and inside(p, ring) for b, ring in halls)
    )
    return SimpleNamespace(
        lifts=lifts,
        ways=ways,
        places=dedup_places(places, buildings, SAME_M),
        towns=towns,
        resorts=resorts,
        at_station=at_station,
    )


def foot(p, a, b):
    k, dx, dy = math.cos(math.radians(p[1])) ** 2, b[0] - a[0], b[1] - a[1]
    f = min(1, max(0, ((p[0] - a[0]) * dx * k + (p[1] - a[1]) * dy) / (dx * dx * k + dy * dy or 1e-18)))
    return a[0] + f * dx, a[1] + f * dy


def dp(c, tol):
    if len(c) < 3:
        return c
    if c[0] == c[-1]:
        i = max(range(len(c)), key=lambda i: dist_m(c[0], c[i]))
        return [c[0], c[-1]] if i == 0 else dp(c[: i + 1], tol) + dp(c[i:], tol)[1:]
    kx, ky = math.cos(math.radians(c[0][1])) * 111_195, 111_195
    return [c[i] for i in simplify_idx([(p[0] * kx, p[1] * ky) for p in c], tol)]


def prune(ways, ends):
    lift_ends, at_lift = Near([(e, 0) for e in ends], LIFT_END_M), {}
    by_lift = lambda p: at_lift.setdefault(p, bool(lift_ends.hits(p)))
    use = Counter(p for w in ways for p in set(w['c']))
    pieces = [
        q
        for w in ways
        for q in (
            [w]
            if w['cls'] != 'road'
            else [
                dict(w, c=w['c'][a : b + 1], of=(id(w), j))
                for cut in (
                    [0]
                    + [i for i in range(1, len(w['c']) - 1) if use[w['c'][i]] > 1 or by_lift(w['c'][i])]
                    + [len(w['c']) - 1],
                )
                for j, (a, b) in enumerate(zip(cut, cut[1:]))
            ]
        )
    ]
    while True:
        use = Counter(p for w in pieces for p in set(w['c']))
        if len(
            keep := [
                w
                for w in pieces
                if w['cls'] != 'road' or all(use[p] > 1 or by_lift(p) for p in (w['c'][0], w['c'][-1]))
            ]
        ) == len(pieces):
            break
        pieces = keep
    out = []
    for w in pieces:
        if out and 'of' in w and (last := out[-1].get('of')) and last[0] == w['of'][0] and last[1] + 1 == w['of'][1]:
            out[-1] = dict(out[-1], c=out[-1]['c'] + w['c'][1:], of=w['of'])
        else:
            out.append(w)
    return [{k: v for k, v in w.items() if k != 'of'} for w in out]


def simplify(ways):
    use = Counter(p for w in ways for p in set(w['c']))
    return [
        dict(w, c=[c[0]] + [p for a, b in zip(fixed, fixed[1:]) for p in dp(c[a : b + 1], TOL_M.get(w['k'], 5))[1:]])
        for w in ways
        for c in (w['c'],)
        for fixed in ([i for i, p in enumerate(c) if i in (0, len(c) - 1) or use[p] > 1],)
    ]


def trim(a):
    if sum(length_m(w['c']) for w in a['ways'] if (w['d'] or 0) >= 1 or w['mt']) < MIN_RIDE_M:
        return None
    return {'lifts': a['lifts'], 'ways': simplify(prune(a['ways'], [l['c'][i] for l in a['lifts'] for i in (0, -1)]))}


def by_lifts(a):
    ends, dy = [l['c'][i] for l in a['lifts'] for i in (0, -1)], JOIN_M / 111_195
    dx, ways = dy / math.cos(math.radians(48)), []
    for w in a['ways']:
        c, (xs, ys) = w['c'], zip(*w['c'])
        for e in ends:
            if (
                min(xs) - dx <= e[0] <= max(xs) + dx
                and min(ys) - dy <= e[1] <= max(ys) + dy
                and not any(dist_m(e, p) <= JOIN_M for p in c)
            ):
                i, p = min(
                    ((i, rnd(*foot(e, c[i - 1], c[i]))) for i in range(1, len(c))), key=lambda x: dist_m(e, x[1])
                )
                if dist_m(e, p) <= JOIN_M:
                    c = c[:i] + [p] + c[i:]
        ways.append(w if c is w['c'] else dict(w, c=c))
    return dict(a, ways=ways)


def group(lifts, ways, resorts=()):
    dsu, pts = DSU(len(lifts)), [(p, i) for i, l in enumerate(lifts) for p in dense(l['c'])]
    merge, areas, by_resort = Near(pts, MERGE_M), {}, {}
    for i, j in ((i, j) for p, i in pts for j in merge.hits(p)):
        dsu.union(i, j)
    for i, l in enumerate(lifts):
        areas.setdefault(dsu.find(i), {'lifts': [], 'ways': []})['lifts'].append(l)
    bound = Near([(p, dsu.find(i)) for p, i in pts], R_M)
    for w in ways:
        for a in {a for p in w['c'] for a in bound.hits(p)}:
            areas[a]['ways'].append(w)
    for a in areas.values():
        if (s := holding(lift_points(a), resorts)) and s[0][0] >= 0.5:
            by_resort.setdefault(s[0][1], []).append(a)
    out = [trim(a) for a in areas.values() if not any(a in parts for parts in by_resort.values())]
    for name, parts in by_resort.items():
        while parts:
            g = [parts.pop(0)]
            first, best = lift_points(g[0]), trim(g[0])
            for p in sorted(parts, key=lambda p: min(dist_m(x, y) for x in first for y in lift_points(p))):
                a = trim(
                    {
                        'lifts': [l for q in g + [p] for l in q['lifts']],
                        'ways': list({id(w): w for q in g + [p] for w in q['ways']}.values()),
                    }
                )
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
    for l, p in ((l, l['c'][i]) for l in lifts for i in (0, -1)):
        by.setdefault(p, []).append(l)
    c = lambda l: l['c'][::-1] if flip[id(l)] else l['c']

    def nxt(l, end, name):
        ab = by[p := c(l)[end]]
        if (
            len(ab) != 2
            or ab[0] is ab[1]
            or id(o := ab[0] if ab[1] is l else ab[1]) in flip
            or o['k'] != l['k']
            or (name and o['n'] and name != o['n'])
            or at_station(p)
        ):
            return None
        flip[id(o)] = (o['c'][0] if end else o['c'][-1]) != p
        if onward({'c': c(l if end else o)}, {'c': c(o if end else l)}):
            return o
        del flip[id(o)]
        return None

    for l in (l for l in lifts if id(l) not in flip):
        flip[id(l)], chain, name = False, [l], l['n']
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
    tracks, other, ends, on = {}, set(), Counter(l['c'][-1] for l in lifts), {}
    for l in lifts:
        key = (l['k'], frozenset((l['c'][0], l['c'][-1])))
        o = tracks.setdefault(key, l)
        if o is not l and _same_lift(o, l) and not at_station(l['c'][0]) and not at_station(l['c'][-1]):
            if ends[l['c'][0]] > ends[o['c'][0]]:
                tracks[key], l = l, o
            other.add(id(l))
        for p in l['c']:
            on.setdefault(p, []).append(l)
    other |= {
        id(l)
        for l in lifts
        if id(l) not in other
        and (a := l['c'][0]) != (b := l['c'][-1])
        and not at_station(a)
        and not at_station(b)
        and any(
            o is not l and id(o) not in other and _same_lift(o, l) and b in o['c'] and {a, b} & set(o['c'][1:-1])
            for o in on[a]
        )
    }
    loops, lifts = len(other), [l for l in lifts if id(l) not in other]
    starts, ends, first = (
        Counter(l['c'][0] for l in lifts),
        Counter(l['c'][-1] for l in lifts),
        {l['c'][0]: l for l in lifts},
    )
    after = {
        id(a): b
        for a in lifts
        if (b := first.get(p := a['c'][-1]))
        and starts[p] == 1
        and ends[p] == 1
        and _same_lift(a, b)
        and onward(a, b)
        and not at_station(p)
    }
    later, out, seen = {id(b) for b in after.values()}, [], set()
    for l in (l for l in [l for l in lifts if id(l) not in later] + lifts if id(l) not in seen):
        parts, name = [l], l['n']
        seen.add(id(l))
        while (
            id(parts[-1]) in after
            and id(b := after[id(parts[-1])]) not in seen
            and not (name and b['n'] and b['n'] != name)
        ):
            parts.append(b)
            seen.add(id(b))
            name = name or b['n']
        s = (ss[0] if len(set(ss)) == 1 else sum(ss)) if (ss := [q['s'] for q in parts if 's' in q]) else None
        out.append(
            {
                'n': name,
                'k': l['k'],
                'c': [p for q in parts for p in q['c'][:-1]] + [parts[-1]['c'][-1]],
                **({'s': s} if s and s <= 3600 else {}),
                **({'u': 1} if all('u' in q for q in parts) else {}),
            }
        )
    if n := len(lifts) - len(out) + loops:
        out, more = join_lifts(out, at_station)
        n += more
    return out, n


def bike_lifts(r, at):
    lifts, n = join_lifts(r.lifts, r.at_station)
    for l in lifts:
        a, b = at(l['c'][0]), at(l['c'][-1])
        if a is not None and b is not None and b < a - max(10, 0.05 * length_m(l['c'])):
            l['c'].reverse()
    cx, segs = (cy := TRAIL_M / 111_195) / math.cos(math.radians(48)), {}
    for a, b in (ab for w in r.ways if w['cls'] in ('rated', 'route') for ab in zip(w['c'], w['c'][1:])):
        for gxy in (
            (gx, gy)
            for gx in range(int(min(a[0], b[0]) // cx), int(max(a[0], b[0]) // cx) + 1)
            for gy in range(int(min(a[1], b[1]) // cy), int(max(a[1], b[1]) // cy) + 1)
        ):
            segs.setdefault(gxy, []).append((a, b))
    by_trail = lambda p: any(
        seg_m(p, a, b) <= TRAIL_M
        for dx in (-1, 0, 1)
        for dy in (-1, 0, 1)
        for a, b in segs.get((int(p[0] // cx) + dx, int(p[1] // cy) + dy), ())
    )
    ski = lambda p: any(
        b[0] <= p[0] <= b[2] and b[1] <= p[1] <= b[3] and any(inside(p, x) for x in rings) for _, b, rings in r.resorts
    )
    climbs = lambda a, b: a is not None and b is not None and b - a >= CLIMB_M
    kept = [
        l
        for l in lifts
        if 'u' not in l
        or ski(l['c'][0])
        or ski(l['c'][-1])
        or (by_trail(l['c'][-1]) and climbs(at(l['c'][0]), at(l['c'][-1])))
    ]
    chain_lifts(kept)
    print(f'{n} lift pieces joined, {len(lifts) - len(kept)} lifts with no bike tag left out', file=sys.stderr)
    return kept


def with_z(c, at):
    z = [at(p) for p in c]
    if all(v is None for v in z):
        return None
    for i, step in (
        (i, step) for rng, step in ((range(1, len(z)), -1), (range(len(z) - 2, -1, -1), 1)) for i in rng if z[i] is None
    ):
        z[i] = z[i + step]
    return [[p[0], p[1], round(v)] for p, v in zip(c, z)]


def finish(areas, at, places, towns, resorts=()):
    out = []
    for a in areas:
        trails = [
            {
                k: v
                for k, v in (
                    ('n', w['n']),
                    ('r', w['r']),
                    ('d', w['d']),
                    ('k', w['k']),
                    ('o', w.get('o')),
                    ('c', c[::-1] if w['down'] and c[-1][2] > c[0][2] + 10 else c),
                )
                if v not in ('', None)
            }
            for w in a['ways']
            if (c := with_z(w['c'], at))
        ]
        ls = [{k: v for k, v in l.items() if v != ''} for l in a['lifts']]
        box = [round(fn(v), 5) for fn in (min, max) for v in zip(*((p[0], p[1]) for f in ls + trails for p in f['c']))]
        bottoms = [l['c'][0] for l in a['lifts'] if at(l['c'][0]) is not None] or [l['c'][0] for l in a['lifts']]
        name = town = (
            min(towns, key=lambda t: dist_m(t[1], min(bottoms, key=lambda p: at(p) or 0)))[0] if towns else 'Bike area'
        )
        bb = (
            [min(towns, key=lambda t: dist_m(t[1], p))[0] for p in sorted(bottoms, key=lambda p: at(p) or 0)]
            if towns
            else [name]
        )
        busiest = max(bb, key=bb.count)
        if (s := holding(lift_points(a), resorts)) and s[0][0] >= 0.2:
            name = f'{s[0][1]} / {s[1][1]}' if len(s) > 1 and s[1][0] >= 0.25 else s[0][1]
        near = Near(
            [
                (p, 0)
                for p in [l['c'][i] for l in ls for i in (0, -1)]
                + [p for t in trails for p in dense(t['c'], PLACE_STEP_M)]
            ],
            PLACE_M,
        )
        here = [
            p
            for p in places
            if box[0] - 0.01 < p['c'][0] < box[2] + 0.01
            and box[1] - 0.01 < p['c'][1] < box[3] + 0.01
            and near.hits(p['c'])
        ]
        longest = max((l for l in a['lifts'] if l['n']), key=lambda l: length_m(l['c']), default={'n': ''})['n']
        out.append(
            [
                name,
                longest,
                {'n': name, 'b': box, 'lifts': ls, 'trails': trails, 'places': here},
                name != town,
                busiest,
                sum(length_m(l['c']) for l in a['lifts']),
            ]
        )
    top = {
        name: max((o for o in out if o[3] and o[0] == name), key=lambda o: o[5]) for name in {o[0] for o in out if o[3]}
    }
    for o in out:
        o[3], o[0] = (r := o[3] and top[o[0]] is not o), (o[4] if r else o[0])
    seen, moved, used, res = Counter(o[0] for o in out), {o[0] for o in out if o[3]}, {}, []
    for name, longest, area, renamed, _, _ in sorted(out, key=lambda o: (o[0], o[1], o[2]['b'])):
        if seen[name] > 1 and longest and (renamed or name not in moved):
            name = f'{name} · {longest}'
        area['n'] = name = NAMES.get(slug(name), name)
        base = slug(name)
        used[base] = used.get(base, 0) + 1
        res.append((base if used[base] == 1 else f'{base}-{used[base]}', area))
    return res


def main(argv):
    new, old = OUT + '.new', OUT + '.old'
    if not os.path.exists(OUT) and os.path.exists(old):
        os.replace(old, OUT)
    r, h, n = read(extracts(argv[argv.index('--pbf') + 1] if '--pbf' in argv else None)), {}, 0
    at = (lambda p: 0) if '--no-heights' in argv else lambda p: h.get(lv95(p)) or None
    if '--no-heights' not in argv:
        h, n = heights({l['c'][i] for l in r.lifts for i in (0, -1)})
    areas = group(bike_lifts(r, at), r.ways, r.resorts)
    if '--no-heights' not in argv:
        h, m = heights({p for a in areas for f in a['ways'] + a['lifts'] for p in f['c']})
        print(f'terrain heights: {n + m} requests', file=sys.stderr)
    out = finish(areas, at, r.places, r.towns, r.resorts)
    files = {aid: json.dumps(a, ensure_ascii=False, separators=(',', ':')) for aid, a in out}
    sizes, bare = sorted(len(s.encode()) for s in files.values()), [aid for aid, a in out if not a['trails']]
    if not out or bare or sum(sizes) > MAX_BYTES or sizes[-1] > MAX_AREA_BYTES:
        sys.exit(f'{sum(sizes) / 1e6:.1f} MB, largest {sizes[-1] / 1e3:.0f} KB, {len(bare)} empty: nothing written')
    shutil.rmtree(new, ignore_errors=True)
    os.makedirs(new)
    idx = json.dumps(
        sorted(({'id': aid, 'n': a['n'], 'b': a['b']} for aid, a in out), key=lambda a: a['id']),
        ensure_ascii=False,
        separators=(',', ':'),
    )
    for aid, s in (files | {'areas': idx}).items():
        open(os.path.join(new, aid + '.json'), 'w', encoding='utf-8').write(s)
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
    print(f'{len(out)} bike areas ({sum(sizes) / 1e6:.1f} MB) -> {OUT}', file=sys.stderr)


if __name__ == '__main__':
    main(sys.argv[1:])
