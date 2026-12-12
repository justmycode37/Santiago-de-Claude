#!/usr/bin/env python3
"""The ski areas of the ski add-on (ski/, docs/ski.md), from the Geofabrik Switzerland extract (tools/osm_pbf.py finds it).

Reads the downhill pistes (lines: an area has no direction to ski it in), the lifts that carry skiers and the places
to eat, groups pistes and lifts that lie within GAP_M of each other into ski areas, names each after the
landuse=winter_sports area it overlaps most (else the nearest village), and writes:

  ski/areas.json    [{"id", "n": name, "b": [w, s, e, n]}]                  what the add-on loads first
  ski/<id>.json     {"n", "b", "lifts": [...], "pistes": [...], "places": [...]}   one area, loaded when the map shows it

  lift   {"n": name, "k": aerialway, "c": [[lon, lat], ...] valley to summit, "s": ride in seconds (aerialway:duration)}
  piste  {"n": name, "r": ref, "d": difficulty, "c": [[lon, lat], ...] downhill, "w": 1 if both ways (oneway=no,
          piste:type=connection)}
  place  {"n": name, "k": amenity, "c": [lon, lat]}

Needs pyosmium (pip install osmium).  Usage: python tools/build_ski.py [--pbf FILE]
"""
import json
import math
import os
import re
import sys
import unicodedata

import osmium

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from osm_pbf import ROOT, extracts  # noqa: E402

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


class Read(osmium.SimpleHandler):
    def __init__(self):
        super().__init__()
        self.lifts, self.pistes, self.places, self.towns, self.resorts = [], [], [], [], []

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
            c = self.coords(w)
            if c and len(c) >= 2:
                lift = {'n': t.get('name', ''), 'k': kind, 'c': c}
                s = duration_s(t.get('aerialway:duration'))
                if s and s <= 3600:  # longer is a typo (or seconds given as minutes): the line speed is better
                    lift['s'] = s
                self.lifts.append(lift)
        elif types & {'downhill', 'connection'} and not (closed and t.get('area') != 'no'):
            c = self.coords(w)
            if not c or len(c) < 2:
                return
            p = {'n': t.get('piste:name') or t.get('name', ''), 'r': t.get('piste:ref') or t.get('ref', ''), 'c': c}
            d = t.get('piste:difficulty')
            if d in DIFFICULTY:
                p['d'] = d
            if 'downhill' not in types or t.get('oneway') == 'no' or t.get('piste:oneway') == 'no':
                p['w'] = 1
            elif '-1' in (t.get('oneway'), t.get('piste:oneway')):  # drawn uphill
                c.reverse()
            self.pistes.append({k: v for k, v in p.items() if v != ''})
        elif t.get('amenity') in EAT and 'name' in t and closed:
            c = self.coords(w)
            if c:
                self.places.append({'n': t['name'], 'k': t['amenity'],
                                    'c': rnd(sum(x for x, _ in c) / len(c), sum(y for _, y in c) / len(c))})

    def area(self, a):
        if a.tags.get('landuse') == 'winter_sports' and 'name' in a.tags:
            try:
                pts = [(n.lon, n.lat) for ring in a.outer_rings() for n in ring]
            except osmium.InvalidLocationError:
                return
            if pts:
                xs, ys = [p[0] for p in pts], [p[1] for p in pts]
                self.resorts.append((a.tags['name'], [min(xs), min(ys), max(xs), max(ys)]))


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


def overlap(a, b):
    w, h = min(a[2], b[2]) - max(a[0], b[0]), min(a[3], b[3]) - max(a[1], b[1])
    return w * h if w > 0 and h > 0 else 0


def main(argv):
    pbf = argv[argv.index('--pbf') + 1] if '--pbf' in argv else None
    r = Read()
    for f in extracts(pbf):
        print(f'reading {f}', file=sys.stderr)
        r.apply_file(f, locations=True)
    feats = [('lifts', f) for f in r.lifts] + [('pistes', f) for f in r.pistes]
    g = Groups([f for _, f in feats])
    groups = {}
    for i, (kind, f) in enumerate(feats):
        groups.setdefault(g.find(i), {'lifts': [], 'pistes': []})[kind].append(f)

    areas, used = [], {}
    os.makedirs(OUT, exist_ok=True)
    for old in os.listdir(OUT):
        if old.endswith('.json'):
            os.remove(os.path.join(OUT, old))
    for grp in groups.values():
        if len(grp['lifts']) < MIN_LIFTS or sum(length_m(p['c']) for p in grp['pistes']) < MIN_PISTE_M:
            continue
        pts = [p for f in grp['lifts'] + grp['pistes'] for p in f['c']]
        box = [min(p[0] for p in pts), min(p[1] for p in pts), max(p[0] for p in pts), max(p[1] for p in pts)]
        # the winter-sports area that matches the group best: overlap over the larger of the two (a canton-wide
        # area holding many groups scores low against each)
        size = lambda b: max((b[2] - b[0]) * (b[3] - b[1]), 1e-9)
        best = max(r.resorts, key=lambda rs: overlap(rs[1], box) / max(size(rs[1]), size(box)), default=None)
        if best and overlap(best[1], box) > 0:
            name = best[0]
        else:
            mid = [(box[0] + box[2]) / 2, (box[1] + box[3]) / 2]
            name = min(r.towns, key=lambda t: dist_m(t[1], mid))[0] if r.towns else 'Ski area'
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
