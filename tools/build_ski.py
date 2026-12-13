#!/usr/bin/env python3
"""The ski areas of the ski add-on (ski/, docs/ski.md), from the Geofabrik Switzerland extract (tools/osm_pbf.py finds it).

Reads the downhill pistes (lines: an area has no direction to ski it in) and the lifts that carry skiers, leaving out
those OpenStreetMap marks disused, abandoned or closed, and the places to eat. Turns lifts drawn summit to valley,
and one-way runs drawn uphill, the right way round by swisstopo's terrain heights (heights(), cached; --no-heights
skips it). Marks lifts drawn as several ways (chain_lifts), takes runs' missing names from their route=piste relations
and writes a restaurant mapped as a point and as its building once (Read.finish). Groups pistes and lifts that lie
within GAP_M of each other into ski areas, names each after the landuse=winter_sports areas holding most of it (both,
when two each hold a quarter; else the nearest village), and writes:

  ski/areas.json    [{"id", "n": name, "b": [w, s, e, n]}]                  what the add-on loads first
  ski/<id>.json     {"n", "b", "lifts": [...], "pistes": [...], "places": [...]}   one area, loaded when the map shows it

  lift   {"n": name, "k": aerialway, "c": [[lon, lat], ...] valley to summit, "s": ride in seconds (aerialway:duration),
          "j": 1 if it goes on from a piece of the same lift (chain_lifts)}
  piste  {"n": name, "r": ref, "d": difficulty, "c": [[lon, lat], ...] downhill, "w": 1 if both ways (oneway=no,
          piste:type=connection)}
  place  {"n": name, "k": amenity, "c": [lon, lat]}

Needs pyosmium (pip install osmium).  Usage: python tools/build_ski.py [--pbf FILE] [--no-heights]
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

import osmium

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from osm_pbf import CACHE, ROOT, extracts  # noqa: E402

OUT = os.path.join(ROOT, 'ski')
# lifts a skier rides; goods, zip_line, station, pylon are not
LIFTS = {'chair_lift', 'gondola', 'cable_car', 'mixed_lift', 'drag_lift', 't-bar', 'j-bar', 'platter', 'rope_tow',
         'magic_carpet', 'funicular'}
DIFFICULTY = {'novice', 'easy', 'intermediate', 'advanced', 'expert', 'freeride'}
EAT = {'restaurant', 'cafe', 'fast_food', 'bar', 'pub'}
TOWNS = {'city', 'town', 'village'}
GAP_M = 200          # pistes and lifts this close belong to one ski area (Groups)
PLACE_M = 150        # a restaurant this close to a piste or lift is on the ski area
MIN_LIFTS, MIN_PISTE_M = 1, 1000  # smaller groups (a sledge run by a rope tow) are left out
STUB_M = 50          # a piece of a lift this short with no ride time of its own is part of the lift it goes on from
SAME_M = 10          # a restaurant mapped as a point this close to its own building is that building (Read.finish)
HEIGHTS = os.path.join(CACHE, 'ski-heights.json')  # swisstopo terrain heights of lift and run ends, by LV95 point
PROFILE = 'https://api3.geo.admin.ch/rest/services/profile.json'


def dead(t, lift=False):
    """Marked as no longer in use (a lift taken down, a run given up, a lift closed for good)."""
    return ('yes' in (t.get('disused'), t.get('abandoned'), t.get('piste:abandoned'))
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
    return [round(lon, 5), round(lat, 5)]


def difficulty(t):
    """piste:difficulty, '' when the add-on does not know it; extreme (climbing gear) as freeride, the hardest it
    knows, so no option for easier runs takes it."""
    d = t.get('piste:difficulty')
    d = 'freeride' if d == 'extreme' else d
    return d if d in DIFFICULTY else ''


class Read(osmium.SimpleHandler):
    def __init__(self):
        super().__init__()
        self.lifts, self.pistes, self.places, self.towns, self.resorts = [], [], [], [], []
        self.piste_ids, self.routes, self.buildings = [], {}, []  # (for finish())

    def coords(self, w):
        try:
            return [rnd(n.lon, n.lat) for n in w.nodes]
        except osmium.InvalidLocationError:
            return None

    def node(self, n):
        t = n.tags
        if t.get('amenity') in EAT and 'name' in t:
            self.places.append({'n': t['name'], 'k': t['amenity'], 'c': rnd(n.location.lon, n.location.lat)})
        elif t.get('place') in TOWNS and 'name' in t:
            self.towns.append((t['name'], rnd(n.location.lon, n.location.lat)))

    def way(self, w):
        t = w.tags
        kind = t.get('aerialway')
        types = set(t.get('piste:type', '').split(';'))
        closed = len(w.nodes) > 2 and w.nodes[0].ref == w.nodes[-1].ref
        if kind in LIFTS:
            if dead(t, lift=True):
                return
            c = self.coords(w)
            if c and len(c) >= 2:
                lift = {'n': t.get('name', ''), 'k': kind, 'c': c}
                s = duration_s(t.get('aerialway:duration'))
                if s and s <= 3600:  # longer is a typo (or seconds given as minutes): the line speed is better
                    lift['s'] = s
                self.lifts.append(lift)
        elif types & {'downhill', 'connection'} and not (closed and t.get('area') != 'no'):
            if dead(t):
                return
            c = self.coords(w)
            if not c or len(c) < 2:
                return
            p = {'n': t.get('piste:name') or t.get('name', ''), 'r': t.get('piste:ref') or t.get('ref', ''), 'c': c,
                 'd': difficulty(t)}
            if 'downhill' not in types or t.get('oneway') == 'no' or t.get('piste:oneway') == 'no':
                p['w'] = 1
            elif '-1' in (t.get('oneway'), t.get('piste:oneway')):  # drawn uphill
                c.reverse()
            self.pistes.append(p)
            self.piste_ids.append(w.id)
        elif t.get('amenity') in EAT and 'name' in t and closed:
            c = self.coords(w)
            if c:
                self.buildings.append(({'n': t['name'], 'k': t['amenity'],
                                        'c': rnd(sum(x for x, _ in c) / len(c), sum(y for _, y in c) / len(c))}, c))

    def relation(self, r):
        t = r.tags
        if t.get('route') == 'piste' and 'downhill' in t.get('piste:type', '').split(';') and not dead(t):
            v = (t.get('piste:name') or t.get('name', ''), t.get('piste:ref') or t.get('ref', ''), difficulty(t))
            for m in r.members:
                if m.type == 'w':
                    self.routes.setdefault(m.ref, []).append(v)

    def finish(self):
        """After the last file: a run's name, number and difficulty from the downhill route=piste relations holding it,
        where the way has none and they all agree; a restaurant mapped both as a point and as its building, once."""
        for p, i in zip(self.pistes, self.piste_ids):
            for j, k in enumerate('nrd'):
                vals = {v[j] for v in self.routes.get(i, ())}
                if not p[k] and len(vals) == 1:
                    p[k] = vals.pop()
        self.pistes = [{k: v for k, v in p.items() if v != ''} for p in self.pistes]
        rings = {}
        for b, ring in self.buildings:
            rings.setdefault((b['n'], b['k']), []).append(ring)
        self.places = [p for p in self.places if not any(
            inside(p['c'], ring) or min(dist_m(p['c'], q) for q in ring) <= SAME_M for ring in rings.get((p['n'], p['k']), ()))]
        self.places += [b for b, _ in self.buildings]

    def area(self, a):
        if a.tags.get('landuse') == 'winter_sports' and 'name' in a.tags:
            try:
                rings = [[(n.lon, n.lat) for n in ring] for ring in a.outer_rings()]
            except osmium.InvalidLocationError:
                return
            pts = [p for ring in rings for p in ring]
            if pts:
                xs, ys = [p[0] for p in pts], [p[1] for p in pts]
                self.resorts.append((a.tags['name'], [min(xs), min(ys), max(xs), max(ys)], rings))


class Groups:
    """Union-find over the features, joined when vertices of both lie in one GAP_M grid cell or in neighbouring ones
    (so within about 1.5 to 3 GAP_M: a ski area is far looser than that)."""

    def __init__(self, feats):
        self.up = list(range(len(feats)))
        cell = GAP_M / 111_195  # degrees of latitude; longitude cells are narrower in metres
        grid = {}
        for i, f in enumerate(feats):
            for p in f['c']:
                grid.setdefault((int(p[0] // cell), int(p[1] // cell)), set()).add(i)
        for (gx, gy), here in grid.items():
            first = next(iter(here))
            for i in here:
                self.join(first, i)
            for dx, dy in ((1, 0), (0, 1), (1, 1), (1, -1)):
                there = grid.get((gx + dx, gy + dy))
                if there:
                    self.join(first, next(iter(there)))

    def join(self, a, b):
        a, b = self.find(a), self.find(b)
        if a != b:
            self.up[a] = b

    def find(self, i):
        while self.up[i] != i:
            self.up[i] = self.up[self.up[i]]
            i = self.up[i]
        return i


def slug(name):
    plain = unicodedata.normalize('NFKD', name.lower()).encode('ascii', 'ignore').decode()
    s = re.sub(r'[^a-z0-9]+', '-', plain).strip('-')
    return s or 'ski-area'


def inside(p, ring):
    """Ray casting: p in the polygon `ring`."""
    x, y, n, j, yes = p[0], p[1], len(ring), len(ring) - 1, False
    for i in range(n):
        (xi, yi), (xj, yj) = ring[i], ring[j]
        if (yi > y) != (yj > y) and x < (xj - xi) * (y - yi) / (yj - yi) + xi:
            yes = not yes
        j = i
    return yes


def name_of(pts, box, resorts, towns):
    """The landuse=winter_sports areas holding the most of `pts` (from a fifth; two when both hold a quarter), else
    the nearest town or village."""
    sample = pts[::max(1, len(pts) // 400)]
    by_name = {}  # (a resort may be mapped as several polygons of one name)
    for name, b, rings in resorts:
        if b[0] > box[2] or b[2] < box[0] or b[1] > box[3] or b[3] < box[1]:
            continue
        share = sum(any(inside(p, ring) for ring in rings) for p in sample if b[0] <= p[0] <= b[2] and b[1] <= p[1] <= b[3]) / len(sample)
        by_name[name] = by_name.get(name, 0) + share
    shares = sorted(((v, k) for k, v in by_name.items()), reverse=True)
    if shares and shares[0][0] >= .2:
        two = len(shares) > 1 and shares[1][0] >= .25
        return f'{shares[0][1]} / {shares[1][1]}' if two else shares[0][1]
    mid = [(box[0] + box[2]) / 2, (box[1] + box[3]) / 2]
    return min(towns, key=lambda t: dist_m(t[1], mid))[0] if towns else 'Ski area'


def lv95(p):
    """swisstopo's approximate WGS84 to LV95 formulas (about 1 m), as the key of a height."""
    a, l = (p[1] * 3600 - 169028.66) / 10000, (p[0] * 3600 - 26782.5) / 10000
    e = 2600072.37 + 211455.93 * l - 10938.51 * l * a - 0.36 * l * a * a - 44.54 * l ** 3
    n = 1200147.07 + 308807.95 * a + 3745.25 * l * l + 76.63 * a * a - 194.56 * l * l * a + 119.79 * a ** 3
    return f'{e:.1f},{n:.1f}'


def heights(points):
    """Terrain heights (m) of `points` from swisstopo's profile service, 1000 a request, kept in HEIGHTS; {} when it
    cannot be reached (the build then keeps every line the way OpenStreetMap draws it)."""
    try:
        with open(HEIGHTS, encoding='utf-8') as f:
            have = json.load(f)
    except (OSError, ValueError):
        have = {}
    want = sorted({lv95(p) for p in points} - have.keys())
    done = 0
    try:
        for i in range(0, len(want), 1000):
            chunk = [[float(v) for v in k.split(',')] for k in want[i:i + 1000]]
            if len(chunk) == 1:  # (a line needs two points: one 1 m east, its height kept too)
                chunk.append([chunk[0][0] + 1, chunk[0][1]])
            geom = json.dumps({'type': 'LineString', 'coordinates': chunk}, separators=(',', ':'))
            body = urllib.parse.urlencode({'geom': geom, 'sr': '2056', 'nb_points': '2', 'distinct_points': 'true'}).encode()
            req = urllib.request.Request(PROFILE, data=body, headers={'User-Agent': 'ski-areas-build/1.0'})
            with urllib.request.urlopen(req, timeout=90) as res:
                for row in json.load(res):
                    have[f"{row['easting']:.1f},{row['northing']:.1f}"] = row['alts'].get('DTM2') or row['alts'].get('COMB')
            done = min(len(want), i + 1000)
            time.sleep(.5)  # (a public service)
    except Exception as e:  # noqa: BLE001 — offline: the heights there are
        print(f'terrain heights: {e}; {len(want) - done} points without', file=sys.stderr)
    if done:  # (written whole, then moved over the old: a failed write keeps the heights there were)
        os.makedirs(os.path.dirname(HEIGHTS), exist_ok=True)
        with open(HEIGHTS + '.tmp', 'w', encoding='utf-8') as f:
            json.dump(have, f)
        os.replace(HEIGHTS + '.tmp', HEIGHTS)
    return have


def turn_round(lifts, pistes):
    """Lifts drawn summit to valley (top more than max(10 m, 5 % of the length) under the bottom) and one-way runs drawn
    uphill (end more than 30 m above the start), the right way round. Returns how many of each."""
    h = heights([f['c'][i] for f in lifts + pistes for i in (0, -1)])
    at = lambda p: h.get(lv95(p))
    nl = nr = 0
    for l in lifts:
        a, b = at(l['c'][0]), at(l['c'][-1])
        if a is not None and b is not None and b < a - max(10, .05 * length_m(l['c'])):
            l['c'].reverse()
            nl += 1
    for p in pistes:
        a, b = at(p['c'][0]), at(p['c'][-1])
        if 'w' not in p and a is not None and b is not None and b > a + 30:
            p['c'].reverse()
            nr += 1
    return nl, nr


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


def main(argv):
    pbf = argv[argv.index('--pbf') + 1] if '--pbf' in argv else None
    r = Read()
    for f in extracts(pbf):
        print(f'reading {f}', file=sys.stderr)
        r.apply_file(f, locations=True)
    r.finish()
    if '--no-heights' not in argv:
        nl, nr = turn_round(r.lifts, r.pistes)
        print(f'turned {nl} lifts and {nr} runs the right way round', file=sys.stderr)
    n = chain_lifts(r.lifts)  # (once they go uphill: a piece drawn the wrong way round goes on too)
    print(f'{n} pieces of lifts go on from the piece before', file=sys.stderr)
    feats = [('lifts', f) for f in r.lifts] + [('pistes', f) for f in r.pistes]
    g = Groups([f for _, f in feats])
    groups = {}
    for i, (kind, f) in enumerate(feats):
        groups.setdefault(g.find(i), {'lifts': [], 'pistes': []})[kind].append(f)

    areas, used = [], {}
    os.makedirs(OUT, exist_ok=True)
    for old in os.listdir(OUT):
        if old.endswith('.json') and old != 'maps.json':  # (maps.json is made by hand: docs/ski.md)
            os.remove(os.path.join(OUT, old))
    for grp in groups.values():
        if len(grp['lifts']) < MIN_LIFTS or sum(length_m(p['c']) for p in grp['pistes']) < MIN_PISTE_M:
            continue
        pts = [p for f in grp['lifts'] + grp['pistes'] for p in f['c']]
        box = [min(p[0] for p in pts), min(p[1] for p in pts), max(p[0] for p in pts), max(p[1] for p in pts)]
        name = name_of(pts, box, r.resorts, r.towns)
        # places near any vertex (a grid of PLACE_M cells over this area's vertices)
        cell = PLACE_M / 111_195
        grid = {}
        for p in pts:
            grid.setdefault((int(p[0] // cell), int(p[1] // cell)), []).append(p)
        def near(c):
            gx, gy = int(c[0] // cell), int(c[1] // cell)
            # (cells are narrower in metres east-west: at 46° N two of them make PLACE_M)
            return any(dist_m(c, q) <= PLACE_M for dx in (-2, -1, 0, 1, 2) for dy in (-1, 0, 1) for q in grid.get((gx + dx, gy + dy), ()))
        places = [p for p in r.places if box[0] - .01 < p['c'][0] < box[2] + .01 and box[1] - .01 < p['c'][1] < box[3] + .01 and near(p['c'])]
        base = slug(name)
        used[base] = used.get(base, 0) + 1
        aid = base if used[base] == 1 else f'{base}-{used[base]}'
        box = [round(v, 5) for v in box]
        areas.append({'id': aid, 'n': name, 'b': box})
        with open(os.path.join(OUT, aid + '.json'), 'w', encoding='utf-8') as f:
            json.dump({'n': name, 'b': box, 'lifts': grp['lifts'], 'pistes': grp['pistes'], 'places': places},
                      f, ensure_ascii=False, separators=(',', ':'))
    areas.sort(key=lambda a: a['id'])
    with open(os.path.join(OUT, 'areas.json'), 'w', encoding='utf-8') as f:
        json.dump(areas, f, ensure_ascii=False, separators=(',', ':'))
    print(f'{len(areas)} ski areas, {sum(len(g["lifts"]) for g in groups.values())} lifts, '
          f'{len(r.pistes)} pistes, written to {OUT}', file=sys.stderr)


if __name__ == '__main__':
    main(sys.argv[1:])
