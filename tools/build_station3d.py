#!/usr/bin/env python3
"""Build data/stations3d/<key>.js: 3D multi-level station models with walking graphs (data/stations3d/SCHEMA.md).
Usage: python tools/build_station3d.py [keys...] [--refresh] [--pbf FILE] [--osm FILE] [--data DIR] [--verbose]
"""

import argparse, datetime, heapq, json, math, os, re, sys, time
from collections import Counter, defaultdict

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from tool_lib import (
    CACHE as CACHE_DIR,
    DSU,
    ROOT,
    interp_tab,
    key_of,
    load_js_obj,
    local_proj,
    parse_levels,
    rename_levels,
    simplify_idx,
    write_js,
)

try:
    import numpy as np, shapely
    from shapely.geometry import LineString, MultiPoint, MultiPolygon, Point, Polygon, box
    from shapely.ops import nearest_points, substring, unary_union
    from shapely.prepared import prep
    from shapely.strtree import STRtree
except ImportError:  # pragma: no cover
    raise SystemExit('build_station3d.py needs shapely 2 (pip install shapely)')

OUT_DIR, DATA_DIR, PLATFORMS_JS = (
    os.path.join(ROOT, 'data/stations3d'),
    os.path.join(ROOT, 'tools', 'station3d_data'),
    os.path.join(ROOT, 'data/stops/platforms.js'),
)
LAYERS_4, CREDITS_SW = ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson'], ['© swisstopo']
WALK_HIGHWAYS = {
    'footway',
    'path',
    'pedestrian',
    'steps',
    'corridor',
    'living_street',
    'track',
    'residential',
    'unclassified',
}
ROAD_HIGHWAYS = {'residential', 'unclassified', 'living_street', 'track'}
NO_ACCESS = {'no', 'private', 'customers', 'delivery', 'permit', 'agricultural', 'forestry', 'military'}
LIFECYCLE = (
    'construction',
    'proposed',
    'planned',
    'razed',
    'disused',
    'abandoned',
    'demolished',
    'removed',
    'was',
    'destroyed',
    'dismantled',
)
LIFECYCLE_KEYS = ('highway', 'railway', 'building', 'building:part', 'indoor', 'public_transport', 'shop', 'amenity')
MODES, RAILWAYS = (
    {'t': 'train', 'm': 'tram', 'b': 'bus', 's': 'boat', 'c': 'cable'},
    ('rail', 'narrow_gauge', 'tram', 'light_rail'),
)
SNAP_LEVEL, SPANNER, STAIR_SLOPE = 0.15, 1.2, 0.55
RAMP_MAX_MAPPED, RAMP_MAX_INFERRED, STEP_RISE, STEEPEST_PATH = 0.16, 0.12, 0.17, 0.35
LIFT_LINK, ISLAND_LINK, STOP_SEARCH = 9.0, 30.0, 45.0


def _load_stations():
    out = {}
    for k, v in json.load(open(os.path.join(DATA_DIR, 'stations.json'), encoding='utf-8')).items():
        c = {
            **v,
            **{tk: tuple(v[tk]) for tk in ('origin', 'bbox', 'extent')},
            'levels': {int(lv): tuple(val) for lv, val in v['levels'].items()},
            'entrances': [e if len(e) == 4 else [*e, 0] for e in v['entrances']],
            **(
                {'platform_heights': {int(lv): h for lv, h in v['platform_heights'].items()}}
                if 'platform_heights' in v
                else {}
            ),
        }
        c.setdefault('level_height', abs(c['levels'][-1][0]) if -1 in c['levels'] else 4.0)
        if 'spots' in c:
            c['spots'] = [s if len(s) == 4 else [*s, 'ground'] for s in c['spots']]
        if (ly := c.pop('layers', 4)) is not None:
            c['layers'] = LAYERS_4[:ly] if isinstance(ly, int) else ly
        if (cr := c.pop('credits', CREDITS_SW)) is not None:
            c['credits'] = list(cr)
        out[k] = c
    return out


STATIONS = _load_stations()
zurich_szu_edits = lambda: list(STATIONS['zurich']['osm_edits'])
log = lambda *a: print(*a, file=sys.stderr, flush=True)
near_border = lambda b: not (45.86 < b[0] and b[2] < 47.76 and 6.02 < b[1] and b[3] < 10.43)
load_platforms = lambda: load_js_obj(PLATFORMS_JS)
dist = lambda a, b: math.hypot(a[0] - b[0], a[1] - b[1])
line_len = lambda pts: sum(dist(pts[i], pts[i + 1]) for i in range(len(pts) - 1))
shift_level = lambda v, d: ';'.join(f'{l + d:g}' for l in lv) if (lv := parse_levels({'level': v})) else v
ring_xy = lambda ring: [[round(x, 2), round(y, 2)] for x, y in list(ring.coords)[:-1]]
_lvl = lambda v: int(v) if float(v).is_integer() else round(v, 2)
_r2, _r1, _pt = (
    (lambda p: [round(p[0], 2), round(p[1], 2)]),
    (lambda p: [round(p[0], 1), round(p[1], 1)]),
    (lambda p: f'({p[0]:.0f}, {p[1]:.0f})'),
)
_geoms, _is_int = (lambda g: getattr(g, 'geoms', [g])), (lambda v: float(v).is_integer())
_poly_item = lambda q, **kw: {
    **kw,
    'ring': ring_xy(q.exterior),
    **({'holes': [ring_xy(h) for h in q.interiors]} if q.interiors else {}),
}
_no_entry_foot = ('yes', 'designated', 'permissive')
no_entry = lambda t: (
    False
    if (f := t.get('foot')) in _no_entry_foot
    else (f in NO_ACCESS or f == 'use_sidepath' or t.get('access') in NO_ACCESS)
)
tidy = lambda poly, tol=0.2: [
    shapely.geometry.polygon.orient(Polygon(p.exterior, [h for h in p.interiors if Polygon(h).area >= 0.3]), 1.0)
    for p in clean_polys(poly.simplify(tol, preserve_topology=True))
]
iso_date = lambda v: (
    f'{int(m.group(3)):04d}-{int(m.group(2)):02d}-{int(m.group(1)):02d}'
    if (m := re.match(r'^(\d{1,2})\.(\d{1,2})\.(\d{4})$', s := str(v).strip()))
    else (s if re.match(r'^\d{4}-\d{2}-\d{2}$', s) else '')
)


def _group(pairs):
    out = defaultdict(list)
    for k, v in pairs:
        out[k].append(v)
    return out


def fetch_osm(stations, refresh=False, pbf=None):
    out, todo = {}, {}
    for key, cfg in stations.items():
        if os.path.exists(cache := os.path.join(CACHE_DIR, f'{key}.osm.json')) and not refresh:
            out[key] = json.load(open(cache, encoding='utf-8'))
        else:
            todo[key] = cfg['bbox']
    if todo:
        import osm_pbf

        os.makedirs(CACHE_DIR, exist_ok=True)
        for key, data in osm_pbf.box_geom(todo, pbf, around=any(near_border(b) for b in todo.values())).items():
            if not data['elements']:
                raise SystemExit(f'{key}: nothing in its box in the extract')
            json.dump(
                data,
                open(os.path.join(CACHE_DIR, f'{key}.osm.json'), 'w', encoding='utf-8'),
                ensure_ascii=False,
                separators=(',', ':'),
            )
            out[key] = data
    return out


def num(v, default=None):
    try:
        return float(re.match(r'\s*-?\d+(?:[.,]\d+)?', str(v)).group(0).replace(',', '.'))
    except (AttributeError, ValueError):
        return default


def in_future(v):
    s = str(v).strip()
    if m := re.match(r'^(\d{1,2})\.(\d{1,2})\.(\d{4})$', s):
        y, mo, d = int(m.group(3)), int(m.group(2)), int(m.group(1))
    elif m := re.match(r'^(\d{4})(?:-(\d{1,2}))?(?:-(\d{1,2}))?$', s):
        y, mo, d = int(m.group(1)), int(m.group(2) or 1), int(m.group(3) or 1)
    else:
        return False
    try:
        return datetime.date(y, mo, d) > datetime.date.today()
    except ValueError:
        return False


def is_dead(tags):
    return (
        any(k in tags for k in ('highway', 'railway', 'public_transport', 'indoor'))
        and (in_future(tags.get('opening_date', '')) or in_future(tags.get('start_date', '')))
    ) or any(
        ((h := k.partition(':')[0]) in LIFECYCLE and (not (tl := k.partition(':')[2]) or tl in LIFECYCLE_KEYS))
        or (k in LIFECYCLE_KEYS and v in LIFECYCLE)
        for k, v in tags.items()
    )


def clean_polys(geom, min_area=0.5):
    if geom is None or geom.is_empty:
        return []
    return [
        q
        for g in _geoms(geom if geom.is_valid else shapely.make_valid(geom))
        for q in (
            clean_polys(g, min_area)
            if isinstance(g, MultiPolygon) or g.geom_type == 'GeometryCollection'
            else ([g] if isinstance(g, Polygon) and g.area >= min_area else [])
        )
    ]


def island_sides(poly, end=1.0):
    r = list(poly.minimum_rotated_rectangle.exterior.coords)[:4]
    short = sorted((LineString([r[i], r[(i + 1) % 4]]) for i in range(4)), key=lambda l: l.length)[:2]
    return poly.exterior.difference(unary_union([l.buffer(end, cap_style=2) for l in short]))


def _snap_in(poly, pt, inset=-0.8):
    inner = poly.buffer(inset)
    return nearest_points(
        poly.representative_point() if inner.is_empty and inset == -0.8 else (poly if inner.is_empty else inner), pt
    )[0]


class Builder:
    def __init__(self, key, cfg, osm, platforms, data_dir=None):
        self.key, self.cfg, self.data_dir = key, cfg, os.path.join(data_dir or DATA_DIR, key)
        self.credits, self.today = list(cfg.get('credits', [])), datetime.date.today().isoformat()
        self.lon0, self.lat0 = cfg['origin']
        self.kx, self.ky = local_proj(self.lon0, self.lat0)
        self.osm, self.platforms, self.extent = osm, platforms, box(*cfg['extent'])
        if cuts := cfg.get('extent_cut'):
            self.extent = self.extent.difference(unary_union([box(*c) for c in cuts]))
        self.notes, self.ztab, self.h = (
            defaultdict(list),
            sorted((float(l), float(z)) for l, (z, _) in cfg['levels'].items()),
            cfg.get('level_height', 4.0),
        )

    def _walk_pts(self, floating=False, use_lv=True):
        return [
            (wid, i)
            for wid, w in self.walk.items()
            if not (w['lv'] if use_lv else parse_levels(w['tags']))
            and bool(self.floats(w['tags'])) == floating
            and w['tags'].get('highway') != 'steps'
            for i in range(len(w['nodes']))
        ]

    def _kerbs(self, credit=None):
        return (
            {
                key_of(f['properties']['ref']): LineString([self.xy(c[0], c[1]) for c in f['geometry']['coordinates']])
                for f in file['features']
            }
            if (file := self.data('platform_edges.geojson', credit))
            else None
        )

    def _add_credits(self, credits):
        self.credits += [c for c in (credits or ()) if c not in self.credits]

    def data(self, name, credit=None):
        if not os.path.exists(path := os.path.join(self.data_dir, name)):
            if name in self.cfg.get('layers', []):
                self.note('layers', f'{path} is not there: built without it')
            return None
        self._add_credits(credit)
        return json.load(open(path, encoding='utf-8'))

    def shut(self, c):
        return (
            None
            if not c or (c.get('until') and c['until'] <= self.today)
            else {k: c[k] for k in ('from', 'until', 'note') if c.get(k)}
        )

    def _area_shut(self, a):
        return next(
            (
                self.shut(s['closed'])
                for s in self.stops
                if s.get('area') is a and s.get('closed') and s['closed'].get('whole')
            ),
            None,
        )

    def xy(self, lon, lat):
        return ((lon - self.lon0) * self.kx, (lat - self.lat0) * self.ky)

    def z_of(self, level):
        return interp_tab(level, self.ztab, self.h, 0)

    def level_of(self, z):
        return interp_tab(z, self.ztab, 1.0 / self.h, 1)

    def snap(self, level):
        r, d = round(level), level - round(level)
        return (
            float(r)
            if abs(d) <= SNAP_LEVEL
            else round(r + math.copysign((abs(d) - SNAP_LEVEL) * 0.5 / (0.5 - SNAP_LEVEL), d), 2)
        )

    def note(self, section, text):
        self.notes[section].append(text)

    @staticmethod
    def floats(t):
        return (
            t.get('bridge') not in (None, 'no')
            or t.get('tunnel') not in (None, 'no')
            or t.get('layer') not in (None, '0')
        )

    # -- 1. read OSM
    def read(self):
        self.nodes, self.ways, self.rels, self.node_xy, dead = {}, {}, {}, {}, 0
        self.edit_osm()
        self.survey_platforms()
        if renames := self.cfg.get('level_map') or {}:
            self.osm, renamed = dict(self.osm, elements=[dict(e) for e in self.osm['elements']]), 0
            for e in self.osm['elements']:
                if (lv := (e.get('tags') or {}).get('level')) is not None and (
                    new := rename_levels(e['tags'], renames)
                ) != lv:
                    e['tags'], renamed = dict(e['tags'], level=new), renamed + 1
            if renamed:
                self.note('input', f'level=* of {renamed} things renamed (level_map)')
        if shifts := [(box(*b[:4]), b[4]) for b in self.cfg.get('level_shift', [])]:
            shifted = 0
            for e in (e for e in self.osm['elements'] if 'level' in e.get('tags', {})):
                pts = (
                    [e]
                    if e['type'] == 'node'
                    else [g for g in e.get('geometry') or [] if g]
                    if e['type'] == 'way'
                    else [g for m in e.get('members', []) for g in m.get('geometry') or [] if g]
                )
                for zone, d in shifts:
                    if pts and all(zone.covers(Point(self.xy(g['lon'], g['lat']))) for g in pts):
                        e['tags'], shifted = dict(e['tags'], level=shift_level(e['tags']['level'], d)), shifted + 1
                        break
            if shifted:
                self.note(
                    'input', f'level=* of {shifted} things shifted to the count of floors of the station (level_shift)'
                )
        for e in self.osm['elements']:
            t = e.setdefault('tags', {})
            if e['type'] == 'node':
                e['xy'] = self.node_xy[e['id']] = self.xy(e['lon'], e['lat'])
                if is_dead(t):
                    dead += 1
                else:
                    self.nodes[e['id']] = e
            elif e['type'] == 'way':
                if e.get('geometry') and e.get('nodes'):
                    e['pts'] = [self.xy(g['lon'], g['lat']) for g in e['geometry']]
                    self.node_xy.update(zip(e['nodes'], e['pts']))
                    e['closed'] = len(e['nodes']) > 3 and e['nodes'][0] == e['nodes'][-1]
                    date = iso_date(t.get('opening_date') or t.get('start_date') or '')
                    if (
                        t.get('highway') == 'construction'
                        and t.get('construction') in WALK_HIGHWAYS
                        and date
                        and (date > self.today or e['id'] < 0)
                    ):
                        kind = t['construction']
                        e['tags'] = t = {
                            **{k: v for k, v in t.items() if k not in ('construction', 'opening_date', 'start_date')},
                            'highway': kind,
                        }
                        if date > self.today:
                            e['opens'] = self.cfg.get('opens', {}).get('date', date)
                            self.note(
                                'opening later (in the model, closed until then)',
                                f'way {e["id"]} ({kind} level={t.get("level")}): OSM start date {date}, closed until {e["opens"]}',
                            )
                        else:
                            self.note('reopened (station table)', f'way {e["id"]} ({kind}): open since {date}')
                    e['dead'] = is_dead(e['tags'])
                    dead, self.ways[e['id']] = dead + e['dead'], e
            elif is_dead(t):
                dead += 1
            else:
                self.rels[e['id']] = e
        self.note(
            'input',
            f'{len(self.nodes)} tagged nodes, {len(self.ways)} ways, {len(self.rels)} relations; '
            f'{dead} skipped as not open today (construction / proposed / razed / disused)',
        )
        self.osm_date = (self.osm.get('osm3s') or {}).get('timestamp_osm_base', '')[:10]

    def edit_osm(self):
        if not (edits := self.cfg.get('osm_edits')):
            return
        els, at, by_key, node_ways = [dict(e) for e in self.osm['elements']], {}, defaultdict(list), defaultdict(list)
        for idx, e in enumerate(els):
            by_key[(e['type'], e['id'])].append(idx)
            if e['type'] == 'node':
                at[e['id']] = {'lon': e['lon'], 'lat': e['lat']}
            elif e['type'] == 'way' and e.get('geometry') and e.get('nodes'):
                for n, g in zip(e['nodes'], e['geometry']):
                    if g:
                        at.setdefault(n, {'lon': g['lon'], 'lat': g['lat']})
                    node_ways[n].append(idx)
        ll, named, fresh, count = (
            (lambda x, y: {'lon': self.lon0 + x / self.kx, 'lat': self.lat0 + y / self.ky}),
            {},
            [-1],
            Counter(),
        )

        def new_node(x, y):
            nid = fresh[0]
            at[nid], fresh[0] = ll(x, y), nid - 1
            return nid

        for op in edits:
            kind = op[0]
            if kind == 'node':
                named[op[1]] = new_node(op[2], op[3])
            elif kind == 'move':
                if op[1] not in at:
                    self.note('config', f'osm_edits move {op[1]}: no such node in the download, not used')
                    continue
                at[op[1]] = ll(op[2], op[3])
                for idx in (i for i in by_key.get(('node', op[1]), ()) if els[i] is not None):
                    els[idx].update(at[op[1]])
                for idx in set(node_ways.get(op[1], ())):
                    if (w := els[idx]) is not None and w.get('geometry'):
                        w['geometry'] = [dict(at[n]) if n == op[1] else g for n, g in zip(w['nodes'], w['geometry'])]
            elif kind == 'tags':
                if not (hit := [els[idx] for idx in by_key.get((op[1], op[2]), ()) if els[idx] is not None]):
                    self.note('config', f'osm_edits tags {op[1]} {op[2]}: no such element in the download, not used')
                    continue
                for e in hit:
                    e['tags'] = {k: v for k, v in {**(e.get('tags') or {}), **op[3]}.items() if v is not None}
            elif kind == 'drop':
                if not (idxs := [idx for idx in by_key.get(('way', op[1]), ()) if els[idx] is not None]):
                    self.note('config', f'osm_edits drop {op[1]}: no such way in the download, not used')
                    continue
                for idx in idxs:
                    els[idx] = None
            elif kind == 'way':
                here = {}
                ids = [
                    here.setdefault((r[0], r[1]), new_node(r[0], r[1]))
                    if isinstance(r, (list, tuple))
                    else named.get(r, r)
                    for r in op[1]
                ]
                if any(n not in at for n in ids):
                    self.note('config', f'osm_edits way {op[1]}: a node of it is not in the download, not used')
                    continue
                idx = len(els)
                els.append(
                    {
                        'type': 'way',
                        'id': fresh[0],
                        'nodes': ids,
                        'geometry': [dict(at[n]) for n in ids],
                        'tags': dict(op[2]),
                        'holes': op[3] if len(op) > 3 else None,
                    }
                )
                by_key[('way', fresh[0])].append(idx)
                for n in ids:
                    node_ways[n].append(idx)
                fresh[0] -= 1
            else:
                self.note('config', f'osm_edits {op}: not understood, not used')
                continue
            count[kind] += 1
        self.osm = dict(self.osm, elements=[e for e in els if e is not None])
        self.note(
            'input',
            'OpenStreetMap corrected from the station table (osm_edits): '
            + ', '.join(f'{n} {k}' for k, n in sorted(count.items())),
        )

    def survey_platforms(self):
        if not (file := self.data('platform_outlines.geojson')):
            return
        mapped = {
            key_of(r)
            for e in self.osm['elements']
            for t in [e.get('tags') or {}]
            if t.get('railway') == 'platform' or (t.get('public_transport') == 'platform' and t.get('train') == 'yes')
            for r in re.split(r'[;/,]', t.get('ref') or '')
            if r.strip()
        }
        els, used, nid = list(self.osm['elements']), [], min([0] + [e['id'] for e in self.osm['elements']]) - 1000000
        for f in (
            f
            for f in file['features']
            if (ref := f['properties'].get('ref')) and not ({key_of(r) for r in ref.split(';')} & mapped)
        ):
            ref, ring = f['properties']['ref'], f['geometry']['coordinates'][0]
            ids, nid = list(range(nid, nid - (len(ring) - 1), -1)), nid - (len(ring) - 1)
            els.append(
                {
                    'type': 'way',
                    'id': nid,
                    'nodes': ids + [ids[0]],
                    'geometry': [{'lon': lo, 'lat': la} for lo, la in ring[:-1] + ring[:1]],
                    'tags': {
                        'railway': 'platform',
                        'public_transport': 'platform',
                        'area': 'yes',
                        'ref': ref,
                        'source': 'cadastral survey',
                    },
                }
            )
            nid -= 1
            used.append(f'{ref} ({f["properties"].get("area_m2")} m2)')
        if used:
            self._add_credits(file.get('attribution'))
            self.osm = dict(self.osm, elements=els)
            self.note('input', 'platforms from the cadastral survey, where OSM has none: ' + ', '.join(used))

    def rel_polygons(self, rel):
        rings, ids, key = {'outer': [], 'inner': []}, set(), (lambda p: (round(p[0], 3), round(p[1], 3)))
        for role in rings:
            segs = []
            for m in (
                m
                for m in rel['members']
                if m['type'] == 'way' and m.get('geometry') and (m.get('role') or 'outer') == role
            ):
                if len(pts := [self.xy(g['lon'], g['lat']) for g in m['geometry'] if g]) >= 2:
                    segs.append(pts)
                if m['ref'] in self.ways:
                    ids.update(self.ways[m['ref']]['nodes'])
            while segs:
                ring = segs.pop()
                while key(ring[0]) != key(ring[-1]):
                    for i, s in enumerate(segs):
                        if key(s[0]) == key(ring[-1]):
                            ring += s[1:]
                        elif key(s[-1]) == key(ring[-1]):
                            ring += s[-2::-1]
                        else:
                            continue
                        segs.pop(i)
                        break
                    else:
                        break
                if len(ring) >= 4 and key(ring[0]) == key(ring[-1]):
                    rings[role].append(ring)
        outers, holes = (
            [p for r in rings['outer'] for p in clean_polys(Polygon(r))],
            [p for r in rings['inner'] for p in clean_polys(Polygon(r), 0.2)],
        )
        return [
            p
            for o in outers
            for inside in [[h for h in holes if o.contains(h.representative_point())]]
            for p in clean_polys(o.difference(unary_union(inside)) if inside else o)
        ], ids

    # -- 2. areas, paths and lifts
    def collect(self):
        self.areas, self.rooms, self.walk, self.lifts, self.buildings, lift_polys = [], [], {}, [], [], []
        near = prep(self.extent.buffer(40))

        def area_kind(t, is_rel):
            hw = t.get('highway')
            if hw == 'elevator':
                return 'lift'
            if t.get('railway') == 'platform' or t.get('public_transport') == 'platform' or hw == 'platform':
                return 'platform'
            if 'building' in t or 'building:part' in t:
                return 'building'
            if hw in ('pedestrian', 'footway', 'path', 'corridor') and (is_rel or t.get('area') == 'yes'):
                return (
                    'floor' if (t.get('indoor') not in (None, 'no') or t.get('tunnel') not in (None, 'no')) else 'plaza'
                )
            if t.get('indoor') in ('corridor', 'area') and hw is None:
                return 'floor'
            if 'level' in t and (
                t.get('indoor') == 'room'
                or t.get('room')
                or any(
                    k in t for k in ('shop', 'amenity', 'office', 'craft', 'tourism', 'disused:shop', 'disused:amenity')
                )
            ):
                return (
                    'deck'
                    if t.get('amenity') in ('parking', 'motorcycle_parking', 'bus_station', 'bicycle_parking', 'taxi')
                    else 'room'
                )
            return 'deck' if t.get('man_made') == 'bridge' else None

        def add_area(kind, polys, ids, t, src):
            lv = parse_levels(t)
            if kind == 'building':
                if t.get('location') != 'underground':
                    self.buildings += [(p, t, src) for p in polys]
            elif kind == 'deck':
                self.buildings += [(p, dict(t, _deck='yes'), src) for p in polys]
            elif kind == 'lift':
                if not no_entry(t):
                    lift_polys.extend({'poly': p, 'ids': set(ids), 'levels': set(lv or []), 'src': src} for p in polys)
            elif kind == 'room':
                self.rooms += [{'poly': p, 'level': lv[0], 'tags': t, 'src': src} for p in polys]
            elif not no_entry(t):
                if lv and len(lv) > 1:
                    self.note(
                        'skipped',
                        f'{src}: walkable area on several levels ({t.get("level")}), a slope; only the paths drawn on it are used',
                    )
                    return
                refs = sorted(
                    {
                        r.strip()
                        for k in ('ref', 'local_ref', 'loc_ref')
                        for r in re.split(r'[;,/]', t.get(k, ''))
                        if r.strip()
                    },
                    key=lambda r: (len(r), r),
                )
                covered = t.get('covered') not in (None, 'no') or t.get('shelter') == 'yes'
                indoor = t.get('indoor') not in (None, 'no') or bool(lv and lv[0] < 0)
                self.areas += [
                    {
                        'kind': kind,
                        'level': lv[0] if lv else None,
                        'poly': p,
                        'ids': set(ids),
                        'tags': t,
                        'refs': refs,
                        'src': [src],
                        'name': '' if kind == 'platform' else t.get('name', ''),
                        'uic': t.get('uic_ref'),
                        'indoor': indoor,
                        'covered': covered,
                        'float': self.floats(t),
                    }
                    for p in polys
                ]

        for w in (w for w in self.ways.values() if not w['dead'] and w['tags']):
            t, src, kind, hw = w['tags'], f'way {w["id"]}', area_kind(w['tags'], False), w['tags'].get('highway')
            if kind == 'platform' and not (w['closed'] and t.get('area') != 'no'):
                add_area(
                    'platform',
                    clean_polys(LineString(w['pts']).buffer(num(t.get('width'), 2.4) / 2, cap_style=2, join_style=2)),
                    w['nodes'],
                    t,
                    src,
                )
            elif kind and w['closed']:
                add_area(kind, clean_polys(Polygon(w['pts'], w.get('holes'))), w['nodes'], t, src)
            elif (
                hw in WALK_HIGHWAYS
                and not no_entry(t)
                and near.intersects(LineString(w['pts']))
                and not (
                    hw in ROAD_HIGHWAYS
                    and (
                        t.get('sidewalk') == 'separate'
                        or t.get('sidewalk:both') == 'separate'
                        or t.get('tunnel') == 'yes'
                    )
                )
            ):
                self.walk[w['id']] = w
        for r in self.rels.values():
            if kind := area_kind(r['tags'], True):
                add_area(kind, *self.rel_polygons(r), r['tags'], f'relation {r["id"]}')
        ldsu = DSU(len(lift_polys))
        for i, j in (
            (i, j)
            for i in range(len(lift_polys))
            for j in range(i + 1, len(lift_polys))
            if lift_polys[i]['poly'].distance(lift_polys[j]['poly']) < 0.3
        ):
            ldsu.union(i, j)
        for pile in _group((ldsu.find(i), lp) for i, lp in enumerate(lift_polys)).values():
            u = unary_union([c['poly'] for c in pile])
            self.lifts.append(
                {
                    'ids': set().union(*[c['ids'] for c in pile]),
                    'xy': (u.centroid.x, u.centroid.y),
                    'poly': u,
                    'levels': set().union(*[c['levels'] for c in pile]),
                    'src': ', '.join(c['src'] for c in pile),
                    'wheelchair': True,
                }
            )
        for n in (n for n in self.nodes.values() if n['tags'].get('highway') == 'elevator' and not no_entry(n['tags'])):
            t = n['tags']
            if pile := next(
                (l for l in self.lifts if l['poly'] is not None and l['poly'].distance(Point(n['xy'])) < 1.0), None
            ):
                pile['ids'].add(n['id'])
                pile['levels'] |= set(parse_levels(t) or [])
                pile['src'] += f', node {n["id"]}'
            else:
                self.lifts.append(
                    {
                        'ids': {n['id']},
                        'xy': n['xy'],
                        'poly': None,
                        'levels': set(parse_levels(t) or []),
                        'src': f'node {n["id"]}',
                        'wheelchair': t.get('wheelchair') != 'no',
                    }
                )
        self.lift_of = {n: i for i, l in enumerate(self.lifts) for n in l['ids']}
        for x, y in self.cfg.get('squares', []):
            found = [
                (p, w)
                for w in self.ways.values()
                if w['closed'] and not w['dead'] and w['tags'].get('place') == 'square'
                if (p := Polygon(w['pts'])).is_valid and p.covers(Point(x, y))
            ]
            if not found:
                self.note('config', f'squares [{x}, {y}]: no place=square outline around this point')
                continue
            poly, w = min(found, key=lambda f: f[0].area)
            inside = [
                a
                for a in self.areas
                if a['kind'] == 'plaza'
                and a['level'] is None
                and a['poly'].intersection(poly).area > 0.8 * a['poly'].area
            ]
            whole = (
                unary_union([poly] + [a['poly'] for a in inside]).buffer(0.3, join_style=2).buffer(-0.3, join_style=2)
            )
            before = len(self.areas)
            add_area(
                'plaza',
                [max(clean_polys(whole), key=lambda q: q.area)],
                set(w['nodes']).union(*[a['ids'] for a in inside]),
                w['tags'],
                f'way {w["id"]}',
            )
            if len(self.areas) == before:
                self.note('config', f'squares [{x}, {y}]: way {w["id"]} is closed to the public, left out')
                continue
            self.areas[-1]['square'] = True
            self.areas = [a for a in self.areas if not any(a is b for b in inside)]
            self.note(
                'squares',
                f'{w["tags"].get("name", "")} (way {w["id"]}, place=square): one square of {self.areas[-1]["poly"].area:.0f} m2 '
                f'to walk across, with the pedestrian areas {", ".join(a["src"][0] for a in inside) or "(none)"} in it',
            )
        self.merge_platforms()
        self.extend_platforms()
        self.areas.sort(key=lambda a: bool(a.get('square')))
        for a in self.areas:
            a['osm_level'] = a['level']
        for l in self.lifts:
            l['osm_levels'] = set(l['levels'])
        self.pinned = {}
        for x, y, lvl in self.cfg.get('structures', []):
            near = [
                (LineString(w['pts']).distance(Point(x, y)), wid)
                for wid, w in self.walk.items()
                if self.floats(w['tags']) and not parse_levels(w['tags']) and w['tags'].get('highway') != 'steps'
            ]
            if near and min(near)[0] <= 15:
                self.pinned[min(near)[1]] = float(lvl)
            else:
                self.note(
                    'config',
                    f'structures [{x}, {y}, {lvl}]: no path on a bridge or in a tunnel without level=* within 15 m',
                )

    def extend_platforms(self):
        if not (kerbs := self._kerbs(['data.sbb.ch'])):
            return
        want = {key_of(r) for r in self.cfg.get('extend_platforms', [])}
        for a in (a for a in self.areas if a['kind'] == 'platform'):
            if not (keys := sorted({key_of(r) for r in a['refs']} & set(kerbs), key=lambda k: (len(k), k))):
                continue
            for k in keys:
                off = sorted(
                    a['poly'].exterior.distance(q)
                    for d in np.arange(0, kerbs[k].length, 5.0)
                    if a['poly'].distance(q := kerbs[k].interpolate(d)) < 3
                )
                out = kerbs[k].difference(a['poly'].buffer(3)).length
                if off:
                    self.note(
                        'SBB kerb lines against the OSM platform outlines',
                        f'track {k}: median {off[len(off) // 2]:.2f} m, '
                        f'largest {off[-1]:.1f} m; {out:.0f} of {kerbs[k].length:.0f} m of the kerb lie beyond the OSM platform',
                    )
            if len(keys) == 2 and (set(keys) & want):
                near = a['poly'].buffer(0.8)
                parts = [
                    [g for g in _geoms(kerbs[k].difference(near)) if g.geom_type == 'LineString' and g.length > 8]
                    for k in keys
                ]
                if added := [
                    ring
                    for g0 in parts[0]
                    for g1 in parts[1]
                    if g0.distance(g1) <= 20
                    if (
                        ring := max(
                            (
                                Polygon(list(g0.coords) + list(g1.coords)[::-1]),
                                Polygon(list(g0.coords) + list(g1.coords)),
                            ),
                            key=lambda q: q.area if q.is_valid else -1,
                        )
                    ).is_valid
                    and ring.area > 20
                ]:
                    before = a['poly'].area
                    a['poly'] = max(
                        clean_polys(
                            unary_union([a['poly']] + added).buffer(1.0, join_style=2).buffer(-1.0, join_style=2)
                        ),
                        key=lambda q: q.area,
                    )
                    self.note(
                        'platforms extended along the SBB kerb',
                        f'{"/".join(a["refs"])}: +{a["poly"].area - before:.0f} m2, '
                        + ', '.join(
                            f'{max(g.length for g in ps):.0f} m of kerb {k}' for k, ps in zip(keys, parts) if ps
                        ),
                    )

    def merge_platforms(self):
        groups, rest = defaultdict(list), []
        for a in self.areas:
            (
                groups[(tuple(a['refs']), a['level'], a['uic'])] if a['kind'] == 'platform' and a['refs'] else rest
            ).append(a)
        for items in groups.values():
            if len(items) == 1:
                rest.append(items[0])
            else:
                rest += [
                    {
                        **parts[0],
                        'poly': p,
                        'ids': set().union(*[a['ids'] for a in parts]),
                        'src': [s for a in parts for s in a['src']],
                        'covered': any(a['covered'] for a in parts),
                        'indoor': any(a['indoor'] for a in parts),
                    }
                    for p in clean_polys(
                        unary_union([a['poly'].buffer(0.35, join_style=2) for a in items]).buffer(-0.35, join_style=2)
                    )
                    if (parts := [a for a in items if a['poly'].representative_point().distance(p) < 0.5])
                ]
        self.areas = rest

    # -- 3. levels
    def rail_levels(self, final):
        rails = {wid: w for wid, w in self.ways.items() if not w['dead'] and w['tags'].get('railway') in RAILWAYS}
        level, plats, self.rail_along = {}, [], defaultdict(list)
        for a in (a for a in self.areas if a['kind'] == 'platform' and not (final and a['level'] is None)):
            modes = {s['mode'] for s in self.stops if s.get('area') is a}
            if kinds := ({'rail', 'narrow_gauge', 'light_rail'} if 'train' in modes else set()) | (
                {'tram', 'light_rail'} if 'tram' in modes else set()
            ):
                plats.append((a, kinds, a['poly'].buffer(6)))
        for wid, w in rails.items():
            line = LineString(w['pts'])
            self.rail_along[wid] += [
                (along, a)
                for a, kinds, zone in plats
                if w['tags']['railway'] in kinds
                and zone.intersects(line)
                and (along := line.intersection(zone).length) >= min(20.0, 0.6 * line.length)
                and line.intersection(a['poly']).length < 0.5 * along
            ]
            if lv := parse_levels(w['tags']):
                level[wid] = lv[0]
            elif here := [(along, a['level']) for along, a in self.rail_along[wid] if a['level'] is not None]:
                level[wid] = max(here)[1]
        at = _group((n, wid) for wid, w in rails.items() for n in (w['nodes'][0], w['nodes'][-1]))
        heap, done = [(0.0, wid, lvl) for wid, lvl in sorted(level.items())], set()
        heapq.heapify(heap)
        while heap:
            d, wid, lvl = heapq.heappop(heap)
            if wid not in done:
                done.add(wid)
                level.setdefault(wid, lvl)
                w = rails[wid]
                for other in (
                    o
                    for n in (w['nodes'][0], w['nodes'][-1])
                    for o in at[n]
                    if o not in done and o not in level and rails[o]['tags']['railway'] == w['tags']['railway']
                ):
                    heapq.heappush(heap, (d + line_len(rails[other]['pts']), other, lvl))
        for wid, w in ((wid, w) for wid, w in rails.items() if wid not in level):
            t = w['tags']
            level[wid] = (
                num(t.get('layer'), -1.0 if t.get('tunnel') == 'yes' else 1.0)
                if final and (t.get('tunnel') == 'yes' or t.get('bridge') == 'yes')
                else 0.0
            )
        return level

    def crossing_bounds(self):
        rail = self.rail_levels(final=False)
        if not (lines := [(wid, LineString(self.ways[wid]['pts'])) for wid in rail]):
            return {}
        tree, out = STRtree([l for _, l in lines]), {}
        layer_of = lambda t: (
            num(t['layer'], 0.0)
            if t.get('layer') is not None
            else (
                1.0
                if t.get('bridge') not in (None, 'no')
                else (-1.0 if t.get('tunnel') not in (None, 'no', 'building_passage') else 0.0)
            )
        )
        for wid, w in (
            (wid, w)
            for wid, w in self.walk.items()
            if not parse_levels(w['tags'])
            and w['tags'].get('highway') != 'steps'
            and self.floats(w['tags'])
            and len(w['pts']) >= 2
        ):
            mine, wnodes, over, under = layer_of(w['tags']), set(w['nodes']), [], []
            for k in tree.query(LineString(w['pts']), predicate='intersects'):
                if not (wnodes & set((r := self.ways[rid := lines[int(k)][0]])['nodes'])):
                    if mine > (theirs := layer_of(r['tags'])):
                        over.append(rail[rid])
                    elif mine < theirs:
                        under.append(rail[rid])
            if over or under:
                words = ' and '.join(
                    x
                    for x in (
                        f'over tracks on level {max(over):g}' if over else '',
                        f'under tracks on level {min(under):g}' if under else '',
                    )
                    if x
                )
                out[wid] = (
                    self.z_of(max(over)) + 4.5 if over else None,
                    self.z_of(min(under)) - 2.5 if under else None,
                    words,
                )
        return out

    def repair_crossings(self):
        table, moved = [l for l, _ in self.ztab], False
        for wid, (lo, hi, words) in ((k, v) for k, v in self.crossing_bounds().items() if k not in self.pinned):
            w, z = self.walk[wid], sum(self.z_of(l) for l in self.wl[wid]) / len(self.wl[wid])
            fit = [
                l
                for l in table
                if (lo is None or self.z_of(l) >= lo - 0.01) and (hi is None or self.z_of(l) <= hi + 0.01)
            ]
            if lo is not None and z < lo - 0.5:
                lvl = fit[0] if fit else (None if hi is not None else math.floor(self.level_of(lo - 4.5) + 1e-6) + 1.0)
            elif hi is not None and z > hi + 0.5:
                lvl = fit[-1] if fit else (None if lo is not None else math.ceil(self.level_of(hi + 2.5) - 1e-6) - 1.0)
            else:
                continue
            if lvl is not None:
                self.pinned[wid], moved, t = lvl, True, w['tags']
                self.note(
                    'levels inferred from the tracks a path crosses',
                    f'way {wid} at {_pt(w["pts"][0])}, {line_len(w["pts"]):.0f} m, layer={t.get("layer")} bridge={t.get("bridge")} '
                    f'tunnel={t.get("tunnel")}, no level: {words}, but its ends put it at {z:+.1f} m -> level {lvl:g}',
                )
        return moved

    def solve_levels(self):
        walk, areas, lifts, lift_of, z_of, note = self.walk, self.areas, self.lifts, self.lift_of, self.z_of, self.note
        claims, lift_levels = defaultdict(Counter), defaultdict(set)
        for a in areas:
            a['level'], a['inner'] = a['osm_level'], set()
        for l in lifts:
            l['levels'] = set(l['osm_levels'])
        for section in ('fixed', 'guess', 'platforms on the level of their track', 'lifts without a level in OSM'):
            self.notes.pop(section, None)
        rail = self.rail_levels(final=False)
        for a in (
            a
            for a in areas
            if a['kind'] == 'platform'
            and a['level'] is None
            and not a['float']
            and any(s['mode'] == 'train' for s in self.stops if s.get('area') is a)
        ):
            here = [(along, rail[wid]) for wid, items in self.rail_along.items() for along, b in items if b is a]
            a['level'] = max(here)[1] if here else 0.0
            if a['level'] != 0:
                note(
                    'platforms on the level of their track',
                    f'platform {",".join(a["refs"])} ({a["src"][0]}): no level in OSM, its track is on level {a["level"]:g}',
                )
        dsu = DSU()
        find, union = dsu.find, dsu.union
        self.walk_nodes = walk_nodes = _group(
            (n, (wid, i)) for wid, w in walk.items() for i, n in enumerate(w['nodes'])
        )
        tree, rings = (
            (STRtree([a['poly'] for a in areas]) if areas else None),
            Counter(n for a in areas for n in a['ids']),
        )
        if tree is not None:
            for wid, w in (
                (wid, w) for wid, w in walk.items() if not parse_levels(w['tags']) and not self.floats(w['tags'])
            ):
                steps = w['tags'].get('highway') == 'steps'
                for i, (n, p) in enumerate(zip(w['nodes'], w['pts'])):
                    if n not in lift_of and not (steps and 0 < i < len(w['nodes']) - 1):
                        for a in (areas[int(k)] for k in tree.query(Point(p), predicate='intersects')):
                            if not (
                                steps
                                and n not in a['ids']
                                and (
                                    rings[n] or any(o != wid and self.floats(walk[o]['tags']) for o, _ in walk_nodes[n])
                                )
                            ) and (n in a['ids'] or (not a['float'] and not a['indoor'] and a['level'] in (None, 0))):
                                a['inner'].add(n)
        off, off_levelled = defaultdict(set), defaultdict(set)
        for wid, w in ((wid, w) for wid, w in walk.items() if w['tags'].get('highway') == 'steps'):
            ends = (w['nodes'][0], w['nodes'][-1])
            for target, cond in (
                (off, lambda n: any(o != wid for o, _ in walk_nodes[n])),
                (
                    off_levelled,
                    lambda n: not parse_levels(w['tags']) and (rings[n] > 1 or any(o != wid for o, _ in walk_nodes[n])),
                ),
            ):
                if len(onward := [n for n in ends if cond(n)]) == 1:
                    target[onward[0]].add(ends[0] if onward[0] == ends[1] else ends[1])
        for a in areas:
            members = [n for n in (a['ids'] | a['inner']) if n not in lift_of]
            have, excl = set(members), (off if a['osm_level'] is None else off_levelled)
            a['members'] = members = [n for n in members if not (excl.get(n, set()) & have)]
            if a['level'] is not None:
                for n in members:
                    claims[n][a['level']] += 1
            else:
                for n in members[1:]:
                    union(members[0], n)
        for wid, w in walk.items():
            lv = [self.pinned[wid]] if wid in self.pinned else parse_levels(w['tags'])
            soft = bool(lv and len(lv) == 1 and w['tags'].get('highway') == 'steps')
            w.update(lv=lv, inferred=wid in self.pinned, soft=soft, free=not lv or soft)
            if lv and len(lv) == 1 and not soft:
                for n in w['nodes']:
                    if n in lift_of:
                        lift_levels[lift_of[n]].add(lv[0])
                    else:
                        claims[n][lv[0]] += 1
        for i, l in enumerate(lifts):
            l['levels'] |= lift_levels[i]

        def pin_nearest(where, x, y, lim, lvl):
            if where:
                wid, i = min(where, key=lambda s: dist(walk[s[0]]['pts'][s[1]], (x, y)))
                if dist(walk[wid]['pts'][i], (x, y)) <= lim and walk[wid]['nodes'][i] not in lift_of:
                    claims[walk[wid]['nodes'][i]][lvl] += 1
                    return True
            return False

        spots, measured, on_bridge = self._walk_pts(False), self.spot_heights(), self._walk_pts(True)
        for x, y, z, kind, name in measured:
            if not pin_nearest(
                on_bridge if kind == 'bridge' else spots,
                x,
                y,
                20 if kind == 'bridge' else 40,
                round(self.level_of(z), 3),
            ):
                note('layers', f'spot height {name} ({z:+.1f} m at {x:.0f}, {y:.0f}): no {kind} path near it, not used')
        for x, y, lvl in self.cfg.get('ground', []):
            pin_nearest(spots, x, y, 40, float(lvl))
        group_level, tall = (
            {},
            [
                (w['nodes'][0], w['nodes'][-1])
                for w in walk.values()
                if w['free']
                and not w['lv']
                and w['tags'].get('highway') == 'steps'
                and (num(w['tags'].get('step_count')) or 0) * STEP_RISE > 2.0
            ],
        )

        def regroup():
            votes = defaultdict(Counter)
            for n, c in ((n, c) for n, c in claims.items() if n in dsu.p or find(n) != n):
                votes[find(n)].update(c)
            for u, v in (pair for ends in tall for pair in (ends, ends[::-1])):
                if (c := claims.get(v)) and len(c) == 1 and find(u) != find(v) and find(u) in votes:
                    votes[find(u)].pop(next(iter(c)), None)
            group_level.clear()
            group_level.update(
                {g: max(c.items(), key=lambda kv: (kv[1], -abs(kv[0])))[0] for g, c in votes.items() if c}
            )

        known = lambda n: (
            None
            if n in lift_of
            else (
                group_level[g]
                if (g := find(n)) in group_level
                else (next(iter(c)) if (c := claims.get(n)) and len(c) == 1 else None)
            )
        )
        self.wl, todo, progress = {}, [wid for wid, w in walk.items() if w['lv'] and len(w['lv']) > 1], True
        regroup()
        while todo and progress:
            progress = False
            for wid in list(todo):
                w = walk[wid]
                lo, hi, inc = w['lv'][0], w['lv'][-1], self.incline_sign(w['tags'])
                vote = sum(
                    sign if abs(val - lo) < 0.01 else (-sign if abs(val - hi) < 0.01 else 0)
                    for val, sign in ((known(w['nodes'][0]), 1), (known(w['nodes'][-1]), -1))
                    if val is not None
                )
                if vote or inc:
                    up = vote > 0 if vote else inc > 0
                    if vote and inc and (vote > 0) != (inc > 0):
                        note(
                            'fixed',
                            f'way {wid} ({w["tags"].get("highway")} level={w["tags"]["level"]}): '
                            f'incline={w["tags"].get("incline")} contradicts the levels it connects; connections win',
                        )
                    self.wl[wid] = self.spread(w, lo if up else hi, hi if up else lo, known)
                    for n, lvl in ((w['nodes'][0], self.wl[wid][0]), (w['nodes'][-1], self.wl[wid][-1])):
                        if n in lift_of:
                            lifts[lift_of[n]]['levels'].add(lvl)
                        else:
                            claims[n][lvl] += 1
                    todo.remove(wid)
                    regroup()
                    progress = True
        for wid in todo:
            w = walk[wid]
            note(
                'guess',
                f'way {wid} ({w["tags"].get("highway")} level={w["tags"]["level"]}): no incline and '
                'nothing levelled at its ends, assumed to rise in drawing direction',
            )
            self.wl[wid] = self.spread(w, w['lv'][0], w['lv'][-1], known)
        split = set()
        for wid, w in (
            (wid, w)
            for wid, w in walk.items()
            if not w['lv']
            and w['tags'].get('highway') != 'steps'
            and not self.floats(w['tags'])
            and w['tags'].get('indoor') in (None, 'no')
        ):
            pinned = [(i, k) for i, n in enumerate(w['nodes']) if (k := known(n)) is not None]
            for (i, la), (j, lb) in zip(pinned, pinned[1:]):
                rise, run = abs(z_of(la) - z_of(lb)), line_len(w['pts'][i : j + 1])
                if rise > 2.0 and rise > 0.25 * run and (la == 0) != (lb == 0):
                    k = j if la == 0 else i
                    if (n := w['nodes'][k]) not in split:
                        note(
                            'fixed',
                            f'node {n} at {_pt(w["pts"][k])}: the ground path way {wid} shares it with level {lb if la == 0 else la:g}, '
                            f'{rise:.1f} m away in height over {run:.0f} m without steps; taken as an OSM slip, not connected',
                        )
                    split.add(n)
        var, fixed, eqs = {}, {}, []
        key_of_node = lambda n, wid: ('lift', n, wid) if n in lift_of else (('ground', n) if n in split else find(n))

        def register(k, n):
            if k not in var and k not in fixed:
                if (lvl := known(n) if not isinstance(k, tuple) else None) is not None:
                    fixed[k] = z_of(lvl)
                else:
                    var[k] = len(var)

        for wid, w in ((wid, w) for wid, w in walk.items() if w['free']):
            t, pts, ns = w['tags'], w['pts'], w['nodes']
            steps, inc, total = t.get('highway') == 'steps', self.incline_sign(t), line_len(pts) or 0.1
            rise = (
                inc * ((c * STEP_RISE) if (c := num(t.get('step_count'))) else min(total * STAIR_SLOPE, 12.0))
                if steps and inc
                else None
            )
            for i in range(len(ns) - 1):
                ku, kv = key_of_node(ns[i], wid), key_of_node(ns[i + 1], wid)
                register(ku, ns[i])
                register(kv, ns[i + 1])
                if w['soft']:
                    home = ('level', w['lv'][0])
                    fixed[home] = z_of(w['lv'][0])
                    eqs += [(ku, home, 0.01, 0.0)] + ([(kv, home, 0.01, 0.0)] if i == len(ns) - 2 else [])
                if ku != kv:
                    seg = max(dist(pts[i], pts[i + 1]), 0.3)
                    eqs.append(
                        (ku, kv, (20.0 if t.get('step_count') else 3.0) / seg, rise * seg / total)
                        if steps and rise is not None
                        else (ku, kv, (0.05 if steps else 1.0) / seg, 0.0)
                    )
        ground = [
            (wid, w)
            for wid, w in walk.items()
            if not w['lv'] and not self.floats(w['tags']) and w['tags'].get('highway') != 'steps'
        ]
        gtree = STRtree([LineString(w['pts']) for _, w in ground]) if ground else None
        for a in (
            a
            for a in areas
            if a['level'] is None
            and a['members']
            and not any(n in walk_nodes for n in a['members'])
            and gtree is not None
        ):
            wid, w = ground[int(gtree.nearest(a['poly']))]
            if LineString(w['pts']).distance(a['poly']) <= ISLAND_LINK:
                c = a['poly'].centroid
                i = min(range(len(w['pts'])), key=lambda i: dist(w['pts'][i], (c.x, c.y)))
                k, kv = find(a['members'][0]), key_of_node(w['nodes'][i], wid)
                register(k, a['members'][0])
                register(kv, w['nodes'][i])
                if k != kv:
                    eqs.append((k, kv, 50.0, 0.0))
        zs, table_levels, refit = self.least_squares(var, fixed, eqs), [l for l, _ in self.ztab], False
        for s in [] if measured else self.stops:
            if (
                s.get('anchor') is not None
                and s['anchor'] in walk_nodes
                and (k := find(s['anchor'])) in var
                and k not in fixed
            ):
                fixed[k], refit = z_of(min(table_levels, key=lambda l: abs(z_of(l) - zs.get(k, 0.0)))), True
        for a in (a for a in areas if a['level'] is None):
            if a['members']:
                k = find(a['members'][0])
                a['level'] = min(table_levels, key=lambda l: abs(z_of(l) - fixed.get(k, zs.get(k, 0.0))))
                if k in var:
                    fixed[k], refit = z_of(a['level']), True
            else:
                a['level'] = 0.0
        if refit:
            zs = self.least_squares({k: i for i, k in enumerate(k for k in var if k not in fixed)}, fixed, eqs)
        for l in lifts:
            if not l['osm_levels'] and (
                on := sorted({a['level'] for a in areas if a['ids'] & l['ids'] and _is_int(a['level'])} - l['levels'])
            ):
                l['levels'] |= set(on)
                note(
                    'lifts without a level in OSM',
                    f'{l["src"]} at {_pt(l["xy"])}: stands on the outline of '
                    + ' and '.join(
                        f'{a["kind"]} {",".join(a["refs"]) or a["name"] or a["src"][0]} (level {a["level"]:g})'
                        for a in areas
                        if a['ids'] & l['ids'] and a['level'] in on
                    )
                    + ': serves those levels',
                )
        for wid, w in walk.items():
            if w['lv'] and len(w['lv']) == 1 and not w['soft']:
                self.wl[wid] = [w['lv'][0]] * len(w['nodes'])
            elif w['free']:
                out = []
                for n in w['nodes']:
                    z = fixed[k] if (k := key_of_node(n, wid)) in fixed else zs.get(k, 0.0)
                    lvl = self.level_of(z)
                    if n in lift_of:
                        lift = lifts[lift_of[n]]
                        if lift['levels'] and min(abs(z_of(l) - z) for l in lift['levels']) < 2.5:
                            lvl = min(lift['levels'], key=lambda l: abs(z_of(l) - z))
                        else:
                            lvl = float(round(lvl))
                            lift['levels'].add(lvl)
                    else:
                        lvl = self.snap(lvl)
                    out.append(lvl)
                self.wl[wid] = out
        for n, uses in ((n, u) for n, u in walk_nodes.items() if n not in lift_of and n not in split and len(u) >= 2):
            if len(lv := _group((self.wl[wid][i], (wid, i)) for wid, i in uses)) >= 2:
                own = parse_levels(self.nodes.get(n, {}).get('tags', {}))
                main = (
                    own[0] if (own and len(own) == 1 and own[0] in lv) else max(lv, key=lambda l: (len(lv[l]), -abs(l)))
                )
                for lvl, wid, i in ((l, wid, i) for l, it in lv.items() if l != main for wid, i in it):
                    w, p = walk[wid], self.node_xy[n]
                    far = w['nodes'][0] if i else w['nodes'][-1]
                    if not w['free'] and far in lift_of and line_len(w['pts']) <= 12:
                        self.wl[wid] = [main] * len(w['nodes'])
                        lifts[lift_of[far]]['levels'].add(main)
                        note(
                            'fixed',
                            f'way {wid} at {_pt(p)}: tagged level {lvl:g}, but it joins the lift '
                            f'{lifts[lift_of[far]]["src"]} to a path on level {main:g}; taken as level {main:g}',
                        )
                    else:
                        self.wl[wid][i] = main
                        note(
                            'fixed',
                            f'node {n} at {_pt(p)}: way {wid} (level {lvl:g}) meets level {main:g} without stairs or lift; '
                            'its last piece is treated as a slope',
                        )
        for wid, w in (
            (wid, w)
            for wid, w in walk.items()
            if w['free'] and w['tags'].get('highway') == 'steps' and len(self.wl[wid]) >= 3
        ):
            lv = self.wl[wid]
            lo, hi = min(lv[0], lv[-1]), max(lv[0], lv[-1])
            loose = [
                i for i in range(1, len(lv) - 1) if len(walk_nodes[w['nodes'][i]]) == 1 and w['nodes'][i] not in lift_of
            ]
            if len(loose) == len(lv) - 2 and any(not (lo - 0.01 <= lv[i] <= hi + 0.01) for i in loose):
                total, run = line_len(w['pts']) or 1.0, 0.0
                for i in range(1, len(lv) - 1):
                    run += dist(w['pts'][i - 1], w['pts'][i])
                    lv[i] = round(lv[0] + (lv[-1] - lv[0]) * run / total, 2)
                note(
                    'fixed',
                    f'way {wid} (steps) at {_pt(w["pts"][0])}: incline={w["tags"].get("incline")} step_count={w["tags"].get("step_count")} '
                    f'contradicts the levels of its ends ({lv[0]:g} and {lv[-1]:g}); the ends win, '
                    'the nodes between them are put on the line from one to the other',
                )

    def spot_heights(self):
        want = dict(self.cfg.get('spot_heights', []))
        file = self.data('heights.json', ['© swisstopo', 'Geodaten Stadt Bern']) if want else None
        return [(x, y, z, kind, 'from the station table') for x, y, z, kind in self.cfg.get('spots', [])] + [
            (*self.xy(h['lon'], h['lat']), h['rel_m'], want[h['id']], h['id'])
            for h in (file or {}).get('heights', [])
            if h['id'] in want and h.get('rel_m') is not None
        ]

    @staticmethod
    def incline_sign(t):
        return (
            (1 if v == 'up' else -1)
            if (v := t.get('incline')) in ('up', 'down')
            else (0 if not (n := num(v)) else (1 if n > 0 else -1))
        )

    def spread(self, w, first, last, known):
        pts, ns, lo, hi = w['pts'], w['nodes'], min(first, last), max(first, last)
        pins = {
            0: first,
            len(ns) - 1: last,
            **{i: k for i in range(1, len(ns) - 1) if (k := known(ns[i])) is not None and lo - 0.01 <= k <= hi + 0.01},
        }
        idx, out = sorted(pins), [None] * len(ns)
        for a, b in zip(idx, idx[1:]):
            total, run = line_len(pts[a : b + 1]) or 1.0, 0.0
            for i in range(a, b + 1):
                run += dist(pts[i - 1], pts[i]) if i > a else 0.0
                out[i] = round(pins[a] + (pins[b] - pins[a]) * run / total, 2)
        return out

    def least_squares(self, var, fixed, eqs):
        if not (n := len(var)):
            return {}
        diag, rhs, pairs = np.full(n, 1e-7), np.zeros(n), []
        for ku, kv, w, d in eqs:
            fu, fv = ku in fixed, kv in fixed
            if not fu and not fv:
                u, v = var[ku], var[kv]
                diag[u], diag[v], rhs[u], rhs[v] = diag[u] + w, diag[v] + w, rhs[u] - w * d, rhs[v] + w * d
                pairs.append((u, v, w))
            elif not (fu and fv):
                k, val = (var[kv], fixed[ku] + d) if fu else (var[ku], fixed[kv] - d)
                diag[k], rhs[k] = diag[k] + w, rhs[k] + w * val
        iu, iv, ww = (
            (np.array(x, dtype=t) for x, t in zip(zip(*pairs), (int, int, float)))
            if pairs
            else (np.array([], int), np.array([], int), np.array([]))
        )
        mul = lambda x: diag * x - (np.bincount(iu, ww * x[iv], n) + np.bincount(iv, ww * x[iu], n) if len(iu) else 0)
        x = np.zeros(n)
        r = rhs - mul(x)
        zv = r / diag
        p, rz, target = zv.copy(), float(r @ zv), 1e-10 * max(float(rhs @ rhs), 1e-12)
        for _ in range(40000):
            if float(r @ r) <= target:
                break
            ap = mul(p)
            alpha = rz / float(p @ ap)
            x, r = x + alpha * p, r - alpha * ap
            zv = r / diag
            rz2 = float(r @ zv)
            p, rz = zv + (rz2 / rz) * p, rz2
        return {k: float(x[i]) for k, i in var.items()}

    # -- 4. graph
    def node(self, key, x, y, level, **meta):
        if (i := self.gkey.get(key) if key is not None else None) is None:
            i = len(self.gn)
            self.gn.append([x, y, level])
            self.gmeta.append(meta)
            if key is not None:
                self.gkey[key] = i
        else:
            self.gmeta[i].update(meta)
        if meta.get('float'):
            self.gmeta[i]['off'] = True
        return i

    def edge(self, a, b, kind, length=None, **attrs):
        if a == b:
            return None
        e = {
            'a': a,
            'b': b,
            'kind': kind,
            'len': dist(self.gn[a], self.gn[b]) if length is None else length,
            **{k: v for k, v in attrs.items() if v not in (None, False, '')},
        }
        self.edges.append(e)
        return e

    def build_graph(self):
        self.gn, self.gmeta, self.gkey, self.edges, self.connectors = [], [], {}, [], []
        btree = STRtree([b[0] for b in self.buildings]) if self.buildings else None

        def under_roof(p):
            best = None
            for k in btree.query(Point(p), predicate='intersects') if btree is not None else ():
                if not (t := self.buildings[int(k)][1]).get('_deck'):
                    best = (
                        (best or 'covered')
                        if (t.get('building') == 'roof' or t.get('building:part') == 'roof')
                        else 'indoor'
                    )
            return best

        for wid, w in self.walk.items():
            t, lv, hw, pts, ns = w['tags'], self.wl[wid], w['tags'].get('highway'), w['pts'], w['nodes']
            if not any(inside := [self.extent.covers(Point(p)) for p in pts]):
                continue
            conveying = t.get('conveying') if t.get('conveying') not in (None, 'no') else None
            base = ('escalator' if conveying else 'stairs') if hw == 'steps' else None
            explicit = t.get('indoor') not in (None, 'no') or t.get('tunnel') == 'yes'
            covered = t.get('covered') not in (None, 'no') or t.get('tunnel') == 'building_passage'
            mapped, where = (None if w.get('inferred') else w['lv']), None
            if not explicit and not covered:
                mid = LineString(pts).interpolate(0.5, normalized=True)
                where = under_roof((mid.x, mid.y)) if not (mapped and max(mapped) < 0) else 'indoor'
                if where == 'indoor' and not mapped:
                    where = 'covered'
            outdoor, opens = not explicit and where != 'indoor', None
            covered = outdoor and (covered or where == 'covered')
            if w.get('opens', '') > self.today:
                opens = self.opening = getattr(self, 'opening', None) or {
                    k: v for k, v in (('until', w['opens']), ('note', self.cfg.get('opens', {}).get('note'))) if v
                }
            attrs = {
                'outdoor': outdoor,
                'covered': covered,
                'name': t.get('name'),
                'closed': opens,
                'wheelchair': False if t.get('wheelchair') == 'no' else None,
            }
            ids = [
                self.node((n, lv[i]), pts[i][0], pts[i][1], lv[i], osm=n, float=self.floats(t) and not mapped)
                if inside[i]
                else None
                for i, n in enumerate(ns)
            ]
            sloped = False
            for i in (i for i in range(len(ns) - 1) if ids[i] is not None and ids[i + 1] is not None):
                a, b = ids[i], ids[i + 1]
                built = not outdoor or (w['lv'] and len(w['lv']) > 1) or (_is_int(lv[i]) and _is_int(lv[i + 1]))
                kind, extra = base or ('ramp' if built and abs(lv[i] - lv[i + 1]) >= 0.005 else 'walk'), dict(attrs)
                if kind == 'escalator' and conveying in ('forward', 'backward'):
                    if conveying == 'backward':
                        a, b = b, a
                    extra['oneway'] = True
                self.edge(a, b, kind, dist(pts[i], pts[i + 1]), way=wid, **extra)
                sloped = sloped or kind == 'ramp'
            if (base or sloped or (w['lv'] and len(w['lv']) > 1)) and all(inside):
                keep = simplify_idx([(p[0], p[1], self.z_of(l)) for p, l in zip(pts, lv)], 0.15)
                self.connectors.append(
                    {
                        'kind': base or 'ramp',
                        'line': [[*_r2(pts[i]), lv[i]] for i in keep],
                        'closed': opens,
                        'width': num(t.get('width')) or {'stairs': 2.0, 'escalator': 1.0}.get(base, 3.0),
                        'way': wid,
                        **(
                            {'oneway': 'up' if (lv[-1] > lv[0]) == (conveying == 'forward') else 'down'}
                            if base == 'escalator' and conveying in ('forward', 'backward')
                            else {}
                        ),
                    }
                )
                if base and abs(lv[0] - lv[-1]) < 0.005:
                    self.note(
                        'same-level stairs',
                        f'way {wid} at {_pt(pts[0])} level {lv[0]:g}'
                        + ('' if w['lv'] else ' (no level in OSM, no height difference found)'),
                    )
                if (rise := abs(self.z_of(lv[0]) - self.z_of(lv[-1]))) > 9 and base:
                    self.note(
                        'big jumps',
                        f'way {wid} ({base}) at {_pt(pts[0])} from level {lv[0]:g} to '
                        f'{lv[-1]:g}: {rise:.0f} m in one flight, drawn {line_len(pts):.0f} m long',
                    )
        self.add_lifts()

    def add_links(self):
        for x1, y1, x2, y2, lvl in self.cfg.get('links', []):
            ends = []
            for p in ((x1, y1), (x2, y2)):
                pt, best = Point(p), None
                for k, e in enumerate(self.edges):
                    a, b = self.gn[e['a']], self.gn[e['b']]
                    if (
                        e['kind'] == 'walk'
                        and a[2] == lvl
                        and b[2] == lvl
                        and (d := (seg := LineString([a[:2], b[:2]])).distance(pt)) <= 8
                    ):
                        if best is None or d < best[0]:
                            q = seg.interpolate(seg.project(pt))
                            best = (d, k, (q.x, q.y))
                if best:
                    ends.append(self.split(best[1], best[2]))
            if len(ends) == 2 and ends[0] != ends[1]:
                self.edge(ends[0], ends[1], 'walk', outdoor=True, inferred=True)
                self.note(
                    'inferred links',
                    f'link of the station table from {_pt(self.gn[ends[0]])} to {_pt(self.gn[ends[1]])} '
                    f'on level {lvl:g}, {dist(self.gn[ends[0]], self.gn[ends[1]]):.1f} m',
                )
            else:
                self.note(
                    'config',
                    f'links [{x1}, {y1}, {x2}, {y2}, {lvl}]: no path on level {lvl:g} within 8 m of one of its ends, left out',
                )

    def add_lifts(self):
        for li, lift in ((li, l) for li, l in enumerate(self.lifts) if self.extent.covers(Point(l['xy']))):
            x, y = lift['xy']
            arrive = _group((k[1], i) for k, i in list(self.gkey.items()) if len(k) == 2 and k[0] in lift['ids'])
            if lift['poly'] is not None:
                zone = prep(lift['poly'].buffer(0.25))
                for i, (gx, gy, lvl) in enumerate(self.gn):
                    if self.gmeta[i].get('osm') not in lift['ids'] and zone.covers(Point(gx, gy)):
                        arrive[lvl].append(i)
            lift['hubs'] = {}
            for lvl in sorted({l for l in lift['levels'] if _is_int(l)} | set(arrive)):
                if lift['poly'] is None and arrive.get(lvl):
                    hub = arrive[lvl][0]
                    self.gmeta[hub]['lift'] = li
                    for i in arrive[lvl][1:]:
                        self.edge(hub, i, 'walk', 0.0)
                else:
                    hub = self.node(('lift', li, lvl), x, y, lvl, lift=li, bare=not arrive.get(lvl))
                    for i in arrive.get(lvl, []):
                        self.edge(hub, i, 'walk', dist((x, y), self.gn[i]))
                lift['hubs'][lvl] = hub

    def finish_lifts(self):
        deg = Counter(n for e in self.edges for n in (e['a'], e['b']))
        for lift in (l for l in self.lifts if l.get('hubs')):
            hubs, (x, y) = lift['hubs'], lift['xy']
            for lvl, h in (
                (l, h) for l, h in sorted(hubs.items()) if deg[h] == 0 and l in lift['osm_levels'] and _is_int(l)
            ):
                near = [
                    (dist(n, (x, y)), i)
                    for i, n in enumerate(self.gn)
                    if n[2] == lvl and deg[i] > 0 and self.gmeta[i].get('lift') is None
                ]
                if near and min(near)[0] <= LIFT_LINK:
                    d, i = min(near)
                    self.edge(h, i, 'walk', inferred=True)
                    deg[h], deg[i] = deg[h] + 1, deg[i] + 1
                    self.note(
                        'inferred links',
                        f'lift {lift["src"]} at {_pt((x, y))}: OSM gives it level {lvl:g} '
                        f'but draws no path to it there; linked to the nearest path on that level, {d:.1f} m away',
                    )
            live, dead = (
                [(lvl, h) for lvl, h in sorted(hubs.items()) if deg[h] > 0],
                [f'{lvl:g}' for lvl, h in sorted(hubs.items()) if deg[h] == 0],
            )
            if len(live) < 2:
                self.note(
                    'lifts reached on fewer than two levels (left out)',
                    f'{lift["src"]} at {_pt((x, y))}: OSM levels '
                    f'{[f"{l:g}" for l in sorted(hubs)]}, a path arrives on {[f"{l:g}" for l, _ in live]}',
                )
                continue
            if dead:
                self.note(
                    'lift stops without a path (left out)',
                    f'{lift["src"]} at {_pt((x, y))}: '
                    f'level {", ".join(dead)}; kept: {", ".join(f"{l:g}" for l, _ in live)}',
                )
            for (_, a), (_, b) in zip(live, live[1:]):
                self.edge(a, b, 'elevator', 0.0, wheelchair=None if lift['wheelchair'] else False)
            self.connectors.append(
                {'kind': 'elevator', 'xy': _r2((x, y)), 'levels': [int(l) for l, _ in live], 'hub': live[0][1]}
            )

    # -- 5. stops
    def match_stops(self):
        train_platform = lambda a: (
            a['tags'].get('train') == 'yes'
            and not any(a['tags'].get(k) == 'yes' for k in ('bus', 'tram', 'trolleybus'))
        )
        self.stops, plats, note = [], [a for a in self.areas if a['kind'] == 'platform'], self.note
        plat_keys = [{key_of(r) for r in a['refs']} for a in plats]
        shut, ground = (
            [c for c in self.cfg.get('closed', []) if self.shut(c) or c.get('remark')],
            self._walk_pts(False, use_lv=False),
        )
        stations = {
            n['tags'].get('uic_ref') for n in self.nodes.values() if n['tags'].get('railway') in ('station', 'halt')
        }
        for uic in self.cfg['uics']:
            if not (st := self.platforms['stops'].get(uic)):
                note('stops', f'{uic}: not in data/stops/platforms.js')
                continue
            name, mode, edges = st
            if uic in self.cfg.get('modes', {}):
                mode = {'train': 't', 'tram': 'm', 'bus': 'b'}[self.cfg['modes'][uic]]
            for _, sx, sy, why in (x for x in self.cfg.get('skip_edges', []) if x[0] == uic):
                if (
                    edges
                    and (
                        di := min(
                            (math.dist(self.xy(e[0] / 1e5, e[1] / 1e5), (sx, sy)), i) for i, e in enumerate(edges)
                        )
                    )[0]
                    <= 10
                ):
                    note(
                        'config',
                        f'skip_edges: {name} [{uic}] edge {edges[di[1]][2] or "(no letter)"} at ({sx}, {sy}) left out: {why}',
                    )
                    edges = edges[: di[1]] + edges[di[1] + 1 :]
            road = {}
            if mode != 't' and (uic in stations or self.cfg.get('modes_from_osm')):
                road_tags = [
                    (Point(n['xy']), n['tags'])
                    for n in self.nodes.values()
                    if n['tags'].get('public_transport') in ('stop_position', 'platform')
                ] + [(a['poly'], a['tags']) for a in plats if not train_platform(a)]
                for i, e in enumerate(edges):
                    ref, p = (e[2] if len(e) > 2 and e[2] else ''), Point(self.xy(e[0] / 1e5, e[1] / 1e5))
                    if on := [
                        t
                        for g, t in road_tags
                        if ref
                        and g.distance(p) <= STOP_SEARCH * 2
                        and key_of(ref) in {key_of(t.get(k, '')) for k in ('ref', 'local_ref')}
                        and any(t.get(k) == 'yes' for k in ('bus', 'trolleybus', 'tram'))
                    ]:
                        road[i] = 'm' if any(t.get('tram') == 'yes' for t in on) else 'b'
                if any(m != mode for m in road.values()) or (road and uic in stations):
                    note(
                        'stops',
                        f'{name} [{uic}]: edges {", ".join(edges[i][2] for i in road)} are bus or tram stops in OSM: mode from OSM',
                    )
            if mode != 't' and uic in stations:
                note(
                    'stops',
                    f'{name} [{uic}]: ATLAS calls it "{MODES.get(mode, mode)}", OSM has a railway station with this number: taken as a train stop',
                )
                mode = 't'
            for i, e in enumerate(edges):
                p, ref = self.xy(e[0] / 1e5, e[1] / 1e5), (e[2] if len(e) > 2 and e[2] else '')
                pt, kref, emode, atlas_level = (
                    Point(p),
                    (key_of(ref) if ref else ''),
                    road.get(i, mode),
                    (e[4] if len(e) > 4 else None),
                )
                if (
                    atlas_level not in (None, 0)
                    and emode != 't'
                    and not any(
                        a['level'] is not None
                        and abs(a['level'] - atlas_level) <= 0.5
                        and a['poly'].distance(pt) <= 40
                        and (
                            a['uic'] == uic
                            or (a['tags'].get('name') and name.endswith(a['tags']['name']))
                            or any(a['tags'].get(k) == 'yes' for k in ('bus', 'tram', 'trolleybus'))
                        )
                        for a in plats
                    )
                ):
                    note(
                        'stops',
                        f'{name} {ref} [{uic}]: data/stops/platforms.js says level {atlas_level:g}, '
                        f'OSM has no platform on that level within 40 m: taken as on the street',
                    )
                    atlas_level = None
                cl = next(
                    (c for c in reversed(shut) if c['uic'] == uic and ref and kref in {key_of(r) for r in c['refs']}),
                    None,
                )
                s = {
                    'uic': uic,
                    'ref': ref,
                    'mode': MODES.get(emode, 'bus'),
                    'name': name,
                    'p': p,
                    'atlas_level': atlas_level,
                    'node': None,
                    'how': None,
                    'area': None,
                    'anchor': None,
                    'bearing': e[3] if len(e) > 3 else None,
                    **({'closed': cl} if cl else {}),
                }
                self.stops.append(s)
                if not self.extent.covers(pt):
                    s['how'] = 'outside the extent'
                    continue
                best = None
                for a, keys in zip(plats, plat_keys):
                    d, same_ref = a['poly'].distance(pt), bool(ref) and kref in keys
                    if not (
                        d > STOP_SEARCH
                        or (emode != 't' and train_platform(a))
                        or (not same_ref and d > 12)
                        or (a['uic'] and a['uic'] != uic and not same_ref)
                        or (a['refs'] and ref and not same_ref)
                        or (emode != 't' and not same_ref and a['refs'] and not ref)
                        or (
                            atlas_level is not None
                            and a['level'] is not None
                            and abs(a['level'] - atlas_level) > 0.5
                            and not same_ref
                        )
                    ):
                        rank = (0 if same_ref else 1, d)
                        if best is None or rank < best[0]:
                            best = (rank, a)
                if (
                    not best
                    and ref
                    and (
                        far := [
                            (a['poly'].distance(pt), a)
                            for a, keys in zip(plats, plat_keys)
                            if kref in keys
                            and not (emode != 't' and train_platform(a))
                            and (a['uic'] == uic or (not a['uic'] and a['tags'].get('name') == name))
                            and a['poly'].intersects(self.extent)
                        ]
                    )
                ):
                    d, a = min(far, key=lambda f: f[0])
                    best = ((0, d), a)
                    note(
                        'stops',
                        f'{name} {ref} [{uic}]: ATLAS position {_pt(p)} is {d:.0f} m from the OSM platform '
                        f'{",".join(a["refs"])} ({a["src"][0]}); put on that platform, at its point nearest to the ATLAS position',
                    )
                if best:
                    s['area'] = best[1]
                elif atlas_level is None and ground:
                    wid, gi = min(ground, key=lambda g: dist(self.walk[g[0]]['pts'][g[1]], p))
                    if dist(self.walk[wid]['pts'][gi], p) <= 30:
                        s['anchor'] = self.walk[wid]['nodes'][gi]

    def place_stops(self):
        for s in (s for s in self.stops if s['area'] is not None and not s['how']):
            a = s['area']
            q = _snap_in(a['poly'], Point(s['p']), -0.8)
            s['node'], s['how'] = self.node(None, q.x, q.y, a['level'], stop=True), 'platform ' + ', '.join(a['src'])
            a.setdefault('stops', []).append(s['node'])

    def name_areas(self):
        named = [
            (Point(n['xy']), parse_levels(n['tags']), n['tags']['name'], 'place')
            for n in self.nodes.values()
            if n['tags'].get('name') and n['tags'].get('place') in ('square', 'locality')
        ]
        for w in (w for w in self.ways.values() if not w['dead'] and w['tags'].get('name')):
            t = w['tags']
            if t.get('highway') in ('footway', 'pedestrian', 'corridor', 'path', 'steps') and not w['closed']:
                named.append((LineString(w['pts']), parse_levels(t), t['name'], 'path'))
            elif t.get('place') in ('square', 'locality') and w['closed']:
                named.append((Polygon(w['pts']), parse_levels(t), t['name'], 'place'))
        for a in (a for a in self.areas if a['kind'] != 'platform' and not a['name']):
            score = defaultdict(float)
            for geom, lv, name, what in (
                x for x in named if (a['level'] in x[1] if x[1] else a['level'] == 0) and x[0].intersects(a['poly'])
            ):
                if what == 'path':
                    if (inside := geom.intersection(a['poly']).length) >= 0.6 * geom.length and inside >= 8:
                        score[name] += inside
                elif geom.geom_type == 'Point' or geom.intersection(a['poly']).area > 0.5 * min(
                    geom.area, a['poly'].area
                ):
                    score[name] += 1000
            if score:
                a['name'] = max(score, key=score.get)
        for x, y, lvl, name in self.cfg.get('area_names', []):
            pt = Point(x, y)
            for a in (a for a in self.areas if a['kind'] != 'platform' and a['level'] == lvl and a['poly'].covers(pt)):
                a['name'] = name

    # -- 4b. across open areas
    def spine(self, poly):
        ext = Polygon(poly.exterior)
        if ext.length < 50 or ext.area / (ext.length / 2) > 18:
            return []
        boundary = ext.exterior
        try:
            vor = shapely.voronoi_polygons(
                MultiPoint([boundary.interpolate(d) for d in np.arange(0, boundary.length, 1.5)]), only_edges=True
            )
        except Exception:
            return []
        inside, adj = prep(ext), defaultdict(dict)
        for seg in _geoms(vor):
            if len(c := list(seg.coords)) == 2 and inside.contains(seg) and boundary.distance(seg) >= 0.8:
                a, b = tuple(_r2(c[0])), tuple(_r2(c[1]))
                adj[a][b] = adj[b][a] = seg.length
        if not adj:
            return []

        def far(src):
            seen, heap, last = {src: (0.0, None)}, [(0.0, src)], src
            while heap:
                d, u = heapq.heappop(heap)
                if d <= seen[u][0]:
                    last = u
                    for v, w in adj[u].items():
                        if v not in seen or d + w < seen[v][0]:
                            seen[v] = (d + w, u)
                            heapq.heappush(heap, (d + w, v))
            return last, seen

        best, left = None, set(adj)
        while left:
            _, seen = far(s := left.pop())
            left -= set(seen)
            if best is None or len(seen) > best[1]:
                best = (s, len(seen))
        v, seen = far(far(best[0])[0])
        path = [v]
        while seen[path[-1]][1] is not None:
            path.append(seen[path[-1]][1])
        if line_len(path) < 25:
            return []
        path = [path[i] for i in simplify_idx(path, 0.4)]
        return [path[0]] + [
            (a[0] + (b[0] - a[0]) * k / n, a[1] + (b[1] - a[1]) * k / n)
            for a, b in zip(path, path[1:])
            for n in [max(1, math.ceil(dist(a, b) / 10.0))]
            for k in range(1, n + 1)
        ]

    def mesh_areas(self):
        gn, gmeta = self.gn, self.gmeta
        rooms_by_level, by_level = (
            _group((r['level'], r['poly']) for r in self.rooms),
            _group((lvl, i) for i, (_, _, lvl) in enumerate(gn)),
        )
        pair, self.area_nodes = (
            {(min(e['a'], e['b']), max(e['a'], e['b'])): e['len'] for e in self.edges if e['kind'] == 'walk'},
            [],
        )
        for ai, a in ((ai, a) for ai, a in enumerate(self.areas) if a['poly'].intersects(self.extent)):
            poly, lvl, free = a['poly'], a['level'], a['poly']
            if a['kind'] == 'floor' and (cut := [r for r in rooms_by_level.get(lvl, ()) if r.intersects(poly)]):
                if parts := clean_polys(poly.difference(unary_union(cut).buffer(0.1))):
                    free = parts[0] if len(parts) == 1 else MultiPolygon(parts)
            a['free'], reach, near, local = free, prep(free.buffer(0.25)), prep(free.buffer(0.2)), []
            minx, miny, maxx, maxy = free.bounds
            for i in [i for i in range(len(gn)) if gn[i][2] == lvl] if a.get('square') else by_level.get(lvl, []):
                x, y, _ = gn[i]
                m, on_ring = gmeta[i], gmeta[i].get('osm') in a['ids']
                if (
                    minx - 1 <= x <= maxx + 1
                    and miny - 1 <= y <= maxy + 1
                    and not (m.get('float') and not on_ring and not a['float'])
                    and not (m.get('stop') and i not in a.get('stops', []))
                ):
                    pt = Point(x, y)
                    if on_ring or near.covers(pt):
                        local.append(i)
                        m['bare'] = False
                    elif m.get('bare') and free.distance(pt) <= 3.0:
                        q = _snap_in(free, pt, -0.4)
                        door = self.node(None, q.x, q.y, lvl, helper=True)
                        self.edge(i, door, 'walk', outdoor=not a['indoor'], covered=a['covered'] and not a['indoor'])
                        local.append(door)
                        m['bare'] = False
            portals, inner = len(local), prep(free.buffer(-0.3))
            spine_ids = [
                self.node(None, p[0], p[1], lvl, helper=True, keep=True) if inner.covers(Point(p)) else None
                for p in (self.spine(poly) if a['kind'] == 'platform' else ())
            ]
            helpers = [i for i in spine_ids if i is not None]
            for simple in (
                s
                for part in _geoms(free)
                if not (s := part.simplify(0.3, preserve_topology=True)).is_empty and isinstance(s, Polygon)
            ):
                simple = shapely.geometry.polygon.orient(simple, 1.0)
                for ring in [simple.exterior] + list(simple.interiors):
                    c = list(ring.coords)[:-1]
                    for p0, p1, p2 in ((c[k - 1], c[k], c[(k + 1) % len(c)]) for k in range(len(c))):
                        if (p1[0] - p0[0]) * (p2[1] - p1[1]) - (p1[1] - p0[1]) * (p2[0] - p1[0]) < -1e-9:
                            d0, d2 = dist(p0, p1) or 1, dist(p2, p1) or 1
                            bx, by = (
                                (p0[0] - p1[0]) / d0 + (p2[0] - p1[0]) / d2,
                                (p0[1] - p1[1]) / d0 + (p2[1] - p1[1]) / d2,
                            )
                            if (bl := math.hypot(bx, by)) >= 1e-6:
                                for off in (0.7, 0.35):
                                    if inner.covers(Point(q := (p1[0] - bx / bl * off, p1[1] - by / bl * off))):
                                        helpers.append(self.node(None, q[0], q[1], lvl, helper=True))
                                        break
            if a['kind'] != 'platform' and not helpers and portals < 2 and not a.get('stops'):
                self.area_nodes.append([])
                continue
            if not local and not helpers:
                c = free.representative_point()
                helpers.append(self.node(None, c.x, c.y, lvl, helper=True))
            local += helpers
            self.area_nodes.append(local)
            a['nodes'], adj = (
                local,
                {
                    i: {
                        j: pair[(i, j) if i < j else (j, i)]
                        for j in local
                        if i != j and ((i, j) if i < j else (j, i)) in pair
                    }
                    for i in local
                },
            )
            attrs = {
                'outdoor': not a['indoor'],
                'covered': a['covered'] and not a['indoor'],
                'name': a['name'] if a['kind'] != 'platform' else None,
                'area': ai,
            }

            def link(i, j, d, **more):
                adj[i][j] = adj[j][i] = pair[(i, j) if i < j else (j, i)] = d
                if e := self.edge(i, j, 'walk', d, **attrs):
                    e.update(more)

            def add_spanner(items, **more):
                for d, i, j in items:
                    if j not in adj[i] and (
                        d <= 0.05
                        or (
                            not self.within(adj, i, j, SPANNER * d + 0.3)
                            and reach.covers(LineString([gn[i][:2], gn[j][:2]]))
                        )
                    ):
                        link(i, j, d, **more)

            kerbs = None
            if a.get('square'):
                sides = [
                    s
                    for b in self.areas
                    if b is not a
                    and b['kind'] == 'platform'
                    and b['level'] == lvl
                    and poly.buffer(1.0).covers(b['poly'])
                    if not (s := island_sides(b['poly'])).is_empty
                ]
                kerbs = prep(unary_union(sides)) if sides else None
            for i, j in zip(spine_ids, spine_ids[1:]):
                if i is not None and j is not None and j not in adj[i]:
                    link(i, j, dist(gn[i], gn[j]))
            cands = sorted(
                (d, local[u], local[v])
                for u in range(len(local))
                for v in range(u + 1, len(local))
                if local[v] not in adj[local[u]] and (d := dist(gn[local[u]], gn[local[v]])) <= 250
            )
            if kerbs is not None:
                stepped = {
                    (i, j)
                    for d, i, j in cands
                    if d > 0.3 and kerbs.intersects(substring(LineString([gn[i][:2], gn[j][:2]]), 0.1, d - 0.1))
                }
                add_spanner([c for c in cands if (c[1], c[2]) not in stepped])
                cands = [c for c in cands if (c[1], c[2]) in stepped]
            made = len(self.edges)
            add_spanner(cands, **({'wheelchair': False} if kerbs is not None else {}))
            if kerbs is not None:
                self.note(
                    'squares',
                    f'{a["name"] or a["src"][0]}: {len(stepped)} of the straight lines across it cross the long side of a tram or bus '
                    f'island (a kerb); {len(self.edges) - made} of them were needed as links for walkers (wheelchair: false), the others '
                    'are no shorter than the way round the ends of the islands',
                )

    def within(self, adj, src, dst, limit):
        tx, ty = self.gn[dst][0], self.gn[dst][1]
        best, heap = {src: 0.0}, [(math.hypot(self.gn[src][0] - tx, self.gn[src][1] - ty), 0.0, src)]
        while heap:
            _, d, u = heapq.heappop(heap)
            if u == dst:
                return True
            if d <= best.get(u, 1e18):
                for v, w in adj[u].items():
                    if (nd := d + w) < best.get(v, 1e18) and nd + (
                        h := math.hypot(self.gn[v][0] - tx, self.gn[v][1] - ty)
                    ) <= limit:
                        best[v] = nd
                        heapq.heappush(heap, (nd + h, nd, v))
        return False

    # -- 6. one connected graph
    def components(self):
        dsu = DSU(len(self.gn))
        for e in self.edges:
            dsu.union(e['a'], e['b'])
        return [dsu.find(i) for i in range(len(self.gn))]

    def _main_comp(self, stop_nodes):
        comp = self.components()
        count, size = Counter(comp[i] for i in stop_nodes), Counter(comp)
        return comp, max(size, key=lambda c: (count[c], size[c]))

    def connect(self):
        gn, edges = self.gn, self.edges
        stop_nodes = [s['node'] for s in self.stops if s['node'] is not None]
        for _ in range(6):
            comp, main = self._main_comp(stop_nodes)
            lines = _group(
                (gn[e['a']][2], k)
                for k, e in enumerate(edges)
                if e['kind'] == 'walk' and comp[e['a']] == main and e['len'] > 0.01
            )
            trees = {
                l: STRtree([LineString([gn[edges[k]['a']][:2], gn[edges[k]['b']][:2]]) for k in ks])
                for l, ks in lines.items()
            }
            linked, done = 0, set()
            for a in self.areas:
                nodes = [i for i in a.get('nodes', []) if comp[i] != main]
                if (
                    not nodes
                    or a['level'] not in trees
                    or not (a.get('stops') or a['kind'] == 'platform')
                    or comp[nodes[0]] in done
                ):
                    continue
                tree, ks = trees[a['level']], lines[a['level']]
                if tree.geometries[int(tree.nearest(a['poly']))].distance(a['poly']) <= ISLAND_LINK:
                    _, j, i = min(
                        (tree.geometries[int(j2)].distance(Point(gn[i2][:2])), int(j2), i2)
                        for j2 in tree.query(a['poly'].buffer(ISLAND_LINK), predicate='intersects')
                        for i2 in nodes
                    )
                    k, seg = ks[j], tree.geometries[j]
                    on_seg = seg.interpolate(seg.project(Point(gn[i][:2])))
                    m, e = self.split(k, (on_seg.x, on_seg.y)), edges[k]
                    self.edge(i, m, 'walk', outdoor=e.get('outdoor'), covered=e.get('covered'), inferred=True)
                    self.note(
                        'inferred links',
                        f'{a["kind"]} {",".join(a["refs"]) or a["name"] or ""} ({a["src"][0]}) at {_pt(gn[i])} '
                        f'level {a["level"]:g}: no way mapped to it, linked to the nearest path {dist(gn[i], gn[m]):.1f} m away',
                    )
                    done.add(comp[nodes[0]])
                    linked += 1
            if not linked:
                break
        self.comp, self.main = comp, main = self._main_comp(stop_nodes)
        open_air = {n for e in edges if e.get('outdoor') for n in (e['a'], e['b'])}
        siblings = _group(
            (s['uic'], gn[s['node']][2]) for s in self.stops if s['node'] is not None and comp[s['node']] == main
        )
        taken = {s['node'] for s in self.stops if s['node'] is not None}
        for s in (
            s
            for s in self.stops
            if s['how'] != 'outside the extent' and not (s['node'] is not None and comp[s['node']] == main)
        ):
            why = 'no OSM platform' if s['node'] is None else 'its OSM platform is not connected to any path'
            want = (
                s['atlas_level']
                if s['atlas_level'] is not None
                else (max(set(siblings[s['uic']]), key=siblings[s['uic']].count) if siblings[s['uic']] else None)
            )
            slope_ok, sp_pt = s['atlas_level'] is None, Point(s['p'])
            score = lambda pt_xy, lv, is_out, sloped_ok: (
                dist(pt_xy, s['p'])
                + (25 if slope_ok and not is_out else 0)
                + (40 * abs(lv - want) if want is not None and not (slope_ok and sloped_ok) else 0)
            )
            best = min(
                (score((x, y), lvl, i in open_air, not _is_int(lvl)), i)
                for i, (x, y, lvl) in enumerate(gn)
                if comp[i] == main
                and not self.gmeta[i].get('helper')
                and i not in taken
                and (_is_int(lvl) or i in open_air)
            )
            spot = None
            for k, e in (
                (k, e)
                for k, e in enumerate(edges)
                if e['kind'] == 'walk'
                and comp[e['a']] == main
                and e['len'] >= 6
                and e.get('area') is None
                and not e.get('inferred')
                and (_is_int(gn[e['a']][2]) or e.get('outdoor'))
            ):
                a, b = gn[e['a']], gn[e['b']]
                q = (seg := LineString([a[:2], b[:2]])).interpolate(seg.project(sp_pt))
                if min(dist((q.x, q.y), a), dist((q.x, q.y), b)) >= 3:
                    d = score(
                        (q.x, q.y),
                        a[2],
                        e.get('outdoor'),
                        bool(e.get('outdoor')) and not (_is_int(a[2]) and _is_int(b[2])),
                    )
                    if d < best[0] - 3 and (spot is None or d < spot[0]):
                        spot = (d, k, (q.x, q.y))
            if spot:
                best = (spot[0], self.split(spot[1], spot[2]))
                comp.append(main)
                self.gmeta[best[1]]['keep'] = True
            s['node'] = best[1]
            taken.add(best[1])
            s['how'] = f'nearest place on a path ({why}), {dist(gn[best[1]], s["p"]):.0f} m from the ATLAS position'
            self.note(
                'stops tied to the nearest path', f'{s["name"]} {s["ref"] or "(no ref)"} [{s["uic"]}]: {s["how"]}'
            )

    def split(self, k, p):
        e = self.edges[k]
        a, b = e['a'], e['b']
        if dist(self.gn[a], p) < 0.3:
            return a
        if dist(self.gn[b], p) < 0.3:
            return b
        la, lb = self.gn[a][2], self.gn[b][2]
        t = dist(self.gn[a], p) / max(dist(self.gn[a], self.gn[b]), 0.01)
        m = self.node(None, p[0], p[1], la if la == lb else round(la + (lb - la) * t, 2))
        self.edges.append({**e, 'a': m, 'len': dist(self.gn[b], p)})
        e.update(b=m, len=dist(self.gn[a], p))
        return m

    def nearest_node(self, p, level, limit=60.0, only=None, tol=0.01):
        return min(
            (
                (d, i)
                for i, (x, y, lvl) in enumerate(self.gn)
                if self.comp[i] == self.main
                and abs(lvl - level) <= tol
                and not self.gmeta[i].get('helper')
                and (not only or only(i))
                and (d := dist((x, y), p)) <= limit
            ),
            default=None,
        )

    def add_entrances(self):
        self.entrances, items = (
            [],
            [(n, (x, y), float(lvl), 'config') for n, x, y, lvl in self.cfg.get('entrances', [])],
        )
        for n in self.nodes.values():
            t = n['tags']
            if (
                t.get('name')
                and (t.get('railway') in ('train_station_entrance', 'subway_entrance') or t.get('entrance'))
                and self.extent.covers(Point(n['xy']))
                and not any(dist(i[1], n['xy']) < 20 for i in items)
            ):
                items.append((t['name'], n['xy'], lv[0] if (lv := parse_levels(t)) else 0.0, f'node {n["id"]}'))
        for name, p, lvl, src in items:
            if not (hit := self.nearest_node(p, lvl, 25.0)) and (hit := self.nearest_node(p, lvl, 25.0, tol=0.95)):
                self.note(
                    'entrances',
                    f'{name} ({src}): no path node on level {lvl:g} within 25 m; tied to the '
                    f'end of the sloping path at level {self.gn[hit[1]][2]:g}',
                )
            if not hit:
                self.note('entrances', f'{name} ({src}): no path node on level {lvl:g} within 25 m, left out')
            else:
                self.gmeta[i := hit[1]]['keep'] = True
                self.entrances.append(
                    {'name': name, 'level': self.gn[i][2], 'xy': self.gn[i][:2], 'node': i, 'gap': hit[0]}
                )

    def prune(self):
        comp, main, dropped = self.comp, self.main, defaultdict(lambda: [0, 0.0, None])
        for e in (e for e in self.edges if comp[e['a']] != main):
            d = dropped[comp[e['a']]]
            d[0], d[1], d[2] = d[0] + 1, d[1] + e['len'], e
        for _, (_, length, e) in ((k, v) for k, v in sorted(dropped.items(), key=lambda kv: -kv[1][1]) if v[1] >= 15):
            x, y, lvl = self.gn[e['a']]
            self.note(
                'dropped parts (not connected to the stops)',
                f'{length:.0f} m around {_pt((x, y))} level {lvl:g}'
                + (f', e.g. way {e["way"]}' if e.get('way') else '')
                + (' [levelled]' if e.get('way') and self.walk[e['way']]['lv'] else ''),
            )
        self.edges = [e for e in self.edges if comp[e['a']] == main]
        deg = _group((n, k) for k, e in enumerate(self.edges) for n in (e['a'], e['b']))
        keep = {s['node'] for s in self.stops if s['node'] is not None} | {
            i for i, m in enumerate(self.gmeta) if m.get('keep') or m.get('lift') is not None or m.get('stop')
        }
        sig = lambda e: tuple(
            e.get(k)
            for k in ('kind', 'outdoor', 'covered', 'name', 'wheelchair', 'closed', 'oneway', 'way', 'area', 'inferred')
        )
        joint = lambda i: (
            i in keep
            or len(deg[i]) != 2
            or sig(e1 := self.edges[deg[i][0]]) != sig(e2 := self.edges[deg[i][1]])
            or (bool(e1.get('oneway')) and (e1['b'] == i) == (e2['b'] == i))
        )
        new_edges, seen = [], set()
        for k, e in enumerate(self.edges):
            if k not in seen and (joint(e['a']) or joint(e['b'])):
                for start in (s for s in (e['a'], e['b']) if joint(s) and k not in seen):
                    chain, ks, cur, ek = [start], [], start, k
                    while True:
                        seen.add(ek)
                        ks.append(ek)
                        cur = ee['b'] if (ee := self.edges[ek])['a'] == cur else ee['a']
                        chain.append(cur)
                        if joint(cur) or (ek := deg[cur][0] if deg[cur][1] == ek else deg[cur][1]) in seen:
                            break
                    pts = [(self.gn[i][0], self.gn[i][1], self.z_of(self.gn[i][2])) for i in chain]
                    idx = simplify_idx(pts, 0.2) if len(chain) > 2 else [0, len(chain) - 1]
                    first, forward = self.edges[ks[0]], self.edges[ks[0]]['a'] == chain[0]
                    new_edges += [
                        {
                            **first,
                            'a': chain[u] if forward else chain[v],
                            'b': chain[v] if forward else chain[u],
                            'len': sum(self.edges[q]['len'] for q in ks[u:v]),
                        }
                        for u, v in zip(idx, idx[1:])
                    ]
        new_edges += [e for k, e in enumerate(self.edges) if k not in seen]
        used = sorted({n for e in new_edges for n in (e['a'], e['b'])})
        remap = {old: new for new, old in enumerate(used)}
        self.gn, self.gmeta, best = [self.gn[i] for i in used], [self.gmeta[i] for i in used], {}
        for e in new_edges:
            e['a'], e['b'] = remap[e['a']], remap[e['b']]
            if (
                k := (min(e['a'], e['b']), max(e['a'], e['b']), e['kind'], bool(e.get('oneway')) and e['a'] < e['b'])
            ) not in best or e['len'] < best[k]['len']:
                best[k] = e
        self.edges, self.remap = list(best.values()), remap
        for s in self.stops:
            s['node'] = remap.get(s['node']) if s['node'] is not None else None
        for en in self.entrances:
            en['node'] = remap[en['node']]
        live_ways = {e.get('way') for e in self.edges}
        self.connectors = [
            c for c in self.connectors if (c['kind'] == 'elevator' and c['hub'] in remap) or c.get('way') in live_ways
        ]

    # -- 7. things around the graph
    def add_pois(self):
        self.pois, seen, items = [], set(), []
        default_names = {
            'toilets': 'Toilets',
            'lockers': 'Lockers',
            'info': 'Information',
            'meeting-point': 'Meeting point',
        }
        kind_of = lambda t: (
            'toilets'
            if t.get('amenity') == 'toilets'
            else 'lockers'
            if t.get('amenity') in ('luggage_locker', 'lockers', 'left_luggage', 'locker')
            else 'tickets'
            if t.get('shop') == 'ticket' or t.get('vending') == 'public_transport_tickets'
            else 'info'
            if t.get('tourism') == 'information'
            and t.get('information') in ('office', 'tactile_map', 'map')
            and (t.get('information') == 'office' or 'level' in t)
            else ('meeting-point' if t.get('amenity') == 'meeting_point' else None)
        )
        for e in list(self.nodes.values()) + [w for w in self.ways.values() if not w['dead']]:
            if (k := kind_of(t := e['tags'])) and not no_entry(t):
                p = (
                    e['xy']
                    if 'xy' in e
                    else (
                        (
                            c := (
                                Polygon(e['pts']).representative_point()
                                if e['closed']
                                else LineString(e['pts']).centroid
                            )
                        ).x,
                        c.y,
                    )
                )
                lv = parse_levels(t)
                items.append(
                    (
                        k,
                        t.get('name') or default_names.get(k, 'Ticket machine' if t.get('vending') else 'Tickets'),
                        p,
                        lv[0] if lv else None,
                        t.get('layer') not in (None, '0'),
                    )
                )
        items += [(k, name, (x, y), float(lvl), False) for k, name, x, y, lvl in self.cfg.get('pois', [])]
        ground = [i for i in range(len(self.gn)) if not self.gmeta[i].get('float')] or list(range(len(self.gn)))
        for k, name, p, lvl, layered in (it for it in items if self.extent.covers(Point(it[2]))):
            if lvl is None:
                lvl = float(
                    round(
                        self.gn[min(range(len(self.gn)) if layered else ground, key=lambda i: dist(self.gn[i], p))][2]
                    )
                )
            if (key := (k, round(p[0] / 3), round(p[1] / 3), lvl)) not in seen:
                seen.add(key)
                self.pois.append({'kind': k, 'name': name, 'level': int(lvl) if _is_int(lvl) else lvl, 'xy': _r2(p)})

    def add_tracks(self):
        self.tracks, plats = [], [a for a in self.areas if a['kind'] == 'platform' and a['refs']]
        for a in plats:
            a['keys'] = {key_of(r) for r in a['refs']}
        levels = self.rail_levels(final=True)
        for w in (w for w in self.ways.values() if not w['dead'] and w['tags'].get('railway') in RAILWAYS):
            t, level, ref = w['tags'], levels[w['id']], w['tags'].get('railway:track_ref')
            self.tracks += [
                {
                    'level': int(level) if _is_int(level) else level,
                    'line': [_r2(p) for p in part.simplify(0.25).coords],
                    **(
                        {'ref': ref}
                        if ref and any(key_of(ref) in a['keys'] and a['poly'].distance(part) < 6 for a in plats)
                        else {}
                    ),
                    **({'kind': t['railway']} if t.get('railway') != 'rail' else {}),
                }
                for part in _geoms(LineString(w['pts']).intersection(self.extent))
                if part.geom_type == 'LineString' and part.length >= 2
            ]

    def ground_z(self, p):
        best = min(
            (
                (dist((x, y), p), lvl)
                for i, (x, y, lvl) in enumerate(self.gn)
                if not (self.gmeta[i].get('float') or self.gmeta[i].get('off') or self.gmeta[i].get('helper'))
                and 'osm' in self.gmeta[i]
            ),
            key=lambda q: q[0],
            default=None,
        )  # of equally near nodes the first
        return self.z_of(best[1]) if best and best[0] < 120 else 0.0

    def add_shell(self):
        self.shell, levelled = [], [a for a in self.areas if a.get('nodes')]
        outlines = [(p, t, s) for p, t, s in self.buildings if 'building' in t and not t.get('_deck')]
        parts = [(p, t, s) for p, t, s in self.buildings if 'building:part' in t and 'building' not in t]
        part_tree = STRtree([p.representative_point() for p, _, _ in parts]) if parts else None
        todo = [
            (p, t, s)
            for p, t, s in outlines
            if not (
                part_tree is not None
                and t.get('building') != 'roof'
                and len(part_tree.query(p, predicate='contains')) > 0
            )
        ]
        for p, t, _ in (
            x
            for x in todo + parts + [(p, t, s) for p, t, s in self.buildings if t.get('_deck')]
            if x[0].intersects(self.extent) and x[0].area >= 6
        ):
            c, lv, height, floors = (
                p.representative_point(),
                parse_levels(t),
                num(t.get('height')),
                num(t.get('building:levels')),
            )
            given = (
                next((d for d in self.cfg.get('decks', []) if p.covers(Point(d[0], d[1]))), None)
                if t.get('_deck')
                else None
            )
            if given:
                top, t, kind, base, p = (
                    given[2],
                    dict(t, name=given[3]),
                    'deck',
                    given[2] - 2.0,
                    p.intersection(self.extent.buffer(15)),
                )
            elif t.get('_deck'):
                if lv:
                    top = self.z_of(lv[0])
                elif on := [
                    self.gn[i][2]
                    for i in range(len(self.gn))
                    if self.gmeta[i].get('float') and p.covers(Point(self.gn[i][:2]))
                ]:
                    top = self.z_of(sorted(on)[len(on) // 2])
                else:
                    continue
                kind, base = 'deck', top - 1.0
            elif t.get('building') == 'roof' or t.get('building:part') == 'roof':
                under = [a['level'] for a in levelled if a['poly'].intersects(p) and a['kind'] != 'plaza']
                ground = self.z_of(max(under)) if under else (self.z_of(lv[0]) if lv else self.ground_z((c.x, c.y)))
                top, kind, base = ground + (height or 5.0), 'roof', ground + (height or 5.0) - 0.4
            else:
                ground, min_lv = (
                    (self.z_of(lv[0]) if lv else self.ground_z((c.x, c.y))),
                    num(t.get('building:min_level')),
                )
                base = ground + (min_lv * 3.2 if min_lv else (num(t.get('min_height'), 0.0) or 0.0))
                top = (
                    ground + height
                    if height
                    else ground + floors * 3.2 + (num(t.get('roof:levels'), 0.0) or 0.0) * 2.0 + 0.5
                    if floors
                    else ground + (4.0 if p.area < 40 else 12.0)
                )
                kind = 'building'
            if top > base:
                self.shell += [
                    _poly_item(
                        q,
                        kind=kind,
                        base=round(base, 1),
                        top=round(top, 1),
                        **({'name': t['name']} if t.get('name') else {}),
                    )
                    for q in ([r for g in clean_polys(p) for r in tidy(g, 0.5)] if given else tidy(p, 0.5))
                ]

    # -- 8. check and emit
    def model(self):
        gn, z_of, note = self.gn, self.z_of, self.note
        used_levels = sorted(
            {int(l) for _, _, l in gn if _is_int(l)}
            | {
                int(a['level'])
                for a in self.areas
                if a.get('nodes') and any(self.gkey.get((n, a['level'])) is not None for n in a['ids'])
            }
        )
        names = self.cfg['levels']
        levels = [
            {'id': l, 'z': round(z_of(l), 2), 'name': names[l][1] if l in names else f'Level {l}'} for l in used_levels
        ]
        lo, hi, areas, live = used_levels[0], used_levels[-1], [], self.extent.buffer(1)
        for a in (
            a
            for a in self.areas
            if a['poly'].intersects(self.extent)
            and lo <= a['level'] <= hi
            and (
                a.get('nodes')
                or a['kind'] == 'platform'
                or any(self.gkey.get((n, a['level'])) is not None for n in a['ids'])
            )
        ):
            shut = self._area_shut(a)
            areas += [
                _poly_item(
                    q,
                    level=int(a['level']),
                    kind=a['kind'],
                    **({'refs': a['refs']} if a['kind'] == 'platform' else {}),
                    **({'name': a['name']} if a['name'] else {}),
                    **({'closed': shut} if shut else {}),
                )
                for q in tidy(a['poly'] if live.contains(a['poly']) else a['poly'].intersection(live))
            ]
        for r in (
            r
            for r in self.rooms
            if r['poly'].intersects(self.extent) and lo <= r['level'] <= hi and _is_int(r['level'])
        ):
            name = r['tags'].get('name') or (r['tags'].get('shop') or r['tags'].get('amenity') or '').replace('_', ' ')
            areas += [
                _poly_item(
                    q,
                    level=int(r['level']),
                    kind='room',
                    height=3,
                    **({'name': name} if name and name != 'yes' else {}),
                )
                for q in tidy(r['poly'])
            ]
        nodes, edges, steep, short, steps = [[*_r2((x, y)), _lvl(l)] for x, y, l in gn], [], [], set(), []
        for e in self.edges:
            o = {
                'a': e['a'],
                'b': e['b'],
                'kind': e['kind'],
                'len': round(e['len'], 2),
                **{k: True for k in ('oneway', 'outdoor', 'covered', 'inferred') if e.get(k)},
                **{k: e[k] for k in ('closed', 'name') if e.get(k)},
            }
            rise = abs(z_of(gn[e['a']][2]) - z_of(gn[e['b']][2]))
            if e['kind'] in ('walk', 'ramp') and rise > 0.5 and rise > STEEPEST_PATH * max(e['len'], 0.3):
                a, b = gn[e['a']], gn[e['b']]
                note(
                    'paths steeper than stairs (taken as steps)',
                    f'{e["kind"]} at {_pt(a)}, levels {a[2]:g} to {b[2]:g}: '
                    f'{rise:.1f} m over {e["len"]:.1f} m' + (f', way {e["way"]}' if e.get('way') else ''),
                )
                o['kind'] = e['kind'] = 'stairs'
                steps.append(
                    {
                        'kind': 'stairs',
                        'line': [[*_r2(a), _lvl(a[2])], [*_r2(b), _lvl(b[2])]],
                        'width': 1.5,
                        '_way': e.get('way'),
                    }
                )
            if e['kind'] == 'ramp' or (e['kind'] == 'walk' and rise > 0.005):
                o['incline'] = round(slope := rise / max(e['len'], 0.3), 3)
                if (
                    slope
                    > (
                        RAMP_MAX_MAPPED
                        if e.get('way') and len(self.walk[e['way']]['lv'] or []) > 1
                        else RAMP_MAX_INFERRED
                    )
                    and rise > 0.3
                ):
                    o['wheelchair'] = False
                    steep.append((o, e))
            elif e['kind'] in ('stairs', 'escalator') and rise > 2 and rise > 1.2 * e['len'] and e.get('way'):
                short.add(e['way'])
            if e.get('wheelchair') is False:
                o['wheelchair'] = False
            edges.append(o)
        for o, e in ((o, e) for o, e in steep if o['len'] > 2):
            note(
                'steep slopes (not step-free)',
                f'{o["len"]:.0f} m at {o["incline"] * 100:.0f} % at {_pt(a := gn[e["a"]])}, '
                f'levels {a[2]:g} to {gn[e["b"]][2]:g}' + (f', way {e["way"]}' if e.get('way') else ''),
            )
        for wid in sorted(short):
            w = self.walk[wid]
            note(
                'stairs drawn shorter than they are high (steeper than 50 degrees)',
                f'way {wid} at {_pt(w["pts"][0])}: {line_len(w["pts"]):.1f} m long, '
                f'{abs(z_of(self.wl[wid][0]) - z_of(self.wl[wid][-1])):.1f} m high'
                + (' (escalator)' if w['tags'].get('conveying') else ''),
            )
        connectors = []
        for c in self.connectors:
            if c['kind'] == 'elevator':
                connectors.append({'kind': 'elevator', 'xy': c['xy'], 'levels': c['levels'], '_hub': c['hub']})
                continue
            o = {
                'kind': c['kind'],
                'line': [[x, y, _lvl(l)] for x, y, l in c['line']],
                'width': c['width'],
                **{k: c[k] for k in ('oneway', 'closed') if c.get(k)},
                '_way': c.get('way'),
            }
            rise, run = abs(z_of(c['line'][0][2]) - z_of(c['line'][-1][2])), line_len(c['line'])
            if (
                c['kind'] == 'escalator'
                and len(c['line']) == 2
                and rise > 1
                and run < rise / math.tan(math.radians(35))
            ):
                (x0, y0, l0), (x1, y1, l1) = c['line']
                grow = (rise / math.tan(math.radians(30)) - run) / 2 / max(run, 0.1)
                ends = [
                    [x0 - (x1 - x0) * grow, y0 - (y1 - y0) * grow, l0],
                    [x1 + (x1 - x0) * grow, y1 + (y1 - y0) * grow, l1],
                ]
                if any(r['level'] == q[2] and r['poly'].covers(Point(q[0], q[1])) for q in ends for r in self.rooms):
                    note(
                        'escalators drawn steeper than 35 degrees',
                        f'way {c.get("way")} at {_pt((x0, y0))}: {run:.1f} m for {rise:.1f} m; left, a longer line would run into a room',
                    )
                else:
                    o['line'] = [[*_r2(q), _lvl(q[2])] for q in ends]
                    note(
                        'escalators drawn steeper than 35 degrees',
                        f'way {c.get("way")} at {_pt((x0, y0))}: {run:.1f} m for {rise:.1f} m in OSM; drawn {line_len(ends):.1f} m long (30 degrees)',
                    )
            connectors.append(o)
        entrances = [
            {'name': e['name'], 'level': _lvl(gn[e['node']][2]), 'xy': _r2(gn[e['node']]), 'node': e['node']}
            for e in self.entrances
        ]
        xs = [n[0] for n in nodes] + [p[0] for a in areas for p in a['ring']]
        ys = [n[1] for n in nodes] + [p[1] for a in areas for p in a['ring']]
        return {
            'key': self.key,
            'name': self.cfg['name'],
            'built': datetime.date.today().isoformat(),
            'origin': [self.lon0, self.lat0],
            'attribution': ['© OpenStreetMap contributors', 'opentransportdata.swiss'] + self.credits,
            'bbox': [round(min(xs), 2), round(min(ys), 2), round(max(xs), 2), round(max(ys), 2)],
            'uics': sorted({s['uic'] for s in self.stops if s['node'] is not None}),
            'levels': levels,
            'areas': areas,
            'connectors': connectors + steps,
            'shell': [p for p in self.shell if p['kind'] != 'deck' or p['top'] >= levels[0]['z'] - 0.5],
            'tracks': [t for t in self.tracks if lo <= t['level'] <= hi],
            'stops': [],
            'sectors': [],
            'entrances': entrances,
            'pois': self.pois,
            'graph': {'nodes': nodes, 'edges': edges},
        }

    # -- 7b. layers and what hangs on them
    def enrich(self, model):
        N, E, lo, hi, note = (
            model['graph']['nodes'],
            model['graph']['edges'],
            model['levels'][0]['id'],
            model['levels'][-1]['id'],
            self.note,
        )
        live = lambda a: [self.remap[i] for i in a.get('nodes', []) if i in self.remap]
        stops, seen, merged = [], {}, 0
        for st in (st for st in self.stops if st['node'] is not None):
            x, y, l = self.gn[st['node']]
            a = st.get('area')
            along, gap = (
                (live(a) if a is not None and str(st['how']).startswith('platform') else []),
                dist((x, y), st['p']),
            )
            item = {
                'uic': st['uic'],
                'ref': st['ref'],
                'mode': st['mode'],
                'name': st['name'],
                'level': _lvl(l),
                'xy': _r2((x, y)),
                'node': st['node'],
                'nodes': sorted(set(along) | {st['node']}),
                **({'at': _r2(st['p'])} if not st['ref'] else {}),
                **({'closed': cl} if st.get('closed') and (cl := self.shut(st['closed'])) else {}),
                **({'note': st['closed']['remark']} if st.get('closed') and st['closed'].get('remark') else {}),
            }
            for _, _, sx, sy, _ in (
                x for x in self.cfg.get('stop_areas', []) if x[0] == st['uic'] and x[1] in (st['ref'], st['name'])
            ):
                pt = Point(sx, sy)
                extra = {
                    i
                    for ar in self.areas
                    if ar['kind'] == 'platform' and ar['poly'].buffer(0.5).contains(pt)
                    for i in live(ar)
                }
                if extra:
                    item['nodes'] = sorted(set(item['nodes']) | extra)
            if (key := (st['uic'], key_of(st['ref'])) if st['ref'] else None) in seen:
                first, best = seen[key]
                first['nodes'] = sorted(set(first['nodes']) | set(item['nodes']))
                if gap < best - 0.01:
                    first.update(level=item['level'], xy=item['xy'], node=item['node'])
                    seen[key] = (first, gap)
                merged += 1
                continue
            if key:
                seen[key] = (item, gap)
            item['_p'], item['_bearing'] = st['p'], st.get('bearing')
            stops.append(item)
        used = set()
        for item in stops:
            if item['node'] in used and (free := [i for i in item['nodes'] if i not in used]):
                i = min(free, key=lambda i: dist(N[i], item['_p']))
                item.update(node=i, xy=[N[i][0], N[i][1]], level=N[i][2])
                note(
                    'stops',
                    f'{item["name"]} {item["ref"]}: its point was taken by another stop, moved along the platform to {_pt(N[i])}',
                )
            used.add(item['node'])
        winds = ['north', 'north-east', 'east', 'south-east', 'south', 'south-west', 'west', 'north-west']
        for items in (v for v in _group((i['uic'], i) for i in stops if not i['ref']).values() if len(v) >= 2):
            cx, cy = sum(i['xy'][0] for i in items) / len(items), sum(i['xy'][1] for i in items) / len(items)
            side = lambda p: (
                ('east' if p[0] > cx else 'west')
                if abs(p[0] - cx) > abs(p[1] - cy)
                else ('north' if p[1] > cy else 'south')
            )
            names = [
                f'{i["name"]} (towards {winds[int((i["_bearing"] % 360 + 22.5) // 45) % 8]})'
                if i['_bearing'] is not None
                else f'{i["name"]} ({side(i["xy"])} side)'
                for i in items
            ]
            if len(set(names)) == len(names):
                for i, n in zip(items, names):
                    i['name'] = n
        for x, y, name, mode in self.cfg.get('stop_names', []):
            if len(near := [i for i in stops if not i['ref'] and dist(i['xy'], (x, y)) <= 10]) == 1:
                near[0].update(name=name, mode=mode)
            else:
                note(
                    'config', f'stop_names [{x}, {y}, {name}]: {len(near)} stops without a number within 10 m, not used'
                )
        for item in stops:
            item.pop('_p')
            item.pop('_bearing')
        if merged:
            note(
                'stops',
                f'{merged} ATLAS points merged into the stop of the same number ({len(self.stops) - merged} stops in the model)',
            )
        model['stops'] = stops
        for a, c in ((a, c) for a in self.areas if (c := self._area_shut(a))):
            zone = prep(a['poly'].buffer(4))
            on = set(live(a)) | {
                i
                for i, m in enumerate(self.gmeta)
                if m.get('lift') is not None and N[i][2] == a['level'] and zone.covers(Point(N[i][:2]))
            }
            ways, lifts = set(), set()
            for e, o in (
                (e, o) for e, o in zip(self.edges, E) if o['kind'] != 'walk' and (o['a'] in on or o['b'] in on)
            ):
                o.setdefault('closed', c)
                ways.add(e.get('way'))
                if o['kind'] == 'elevator':
                    lifts.add(tuple(_r1(N[o['a']])))
            ways.discard(None)
            n = 0
            for cn in (
                cn
                for cn in model['connectors']
                if cn.get('_way') in ways or (cn['kind'] == 'elevator' and tuple(_r1(cn['xy'])) in lifts)
            ):
                cn.setdefault('closed', c)
                n += 1
            note(
                'closures',
                f'platform {",".join(a["refs"])}: closed {c}; '
                f'with it {n} connectors ({len(ways)} stairs / escalators / ramps, {len(lifts)} lifts)',
            )
        for x, y, name in self.cfg.get('exit_names', []):
            hit = [o for o in E if o['kind'] != 'walk' and min(dist(N[o['a']], (x, y)), dist(N[o['b']], (x, y))) <= 8]
            for o in hit:
                o['name'] = name
            note(
                'exits',
                f'{name}: {len(hit)} stairs / escalator / lift edges within 8 m of ({x}, {y}) named '
                f'({", ".join(sorted({o["kind"] for o in hit})) or "none found"})',
            )
        if notices := [
            {k: n[k] for k in ('text', 'from', 'until') if n.get(k)}
            for n in self.cfg.get('notices', [])
            if not n.get('until') or n['until'] > self.today
        ]:
            model['notices'] = notices
        have, derived = defaultdict(list), []
        for a in (a for a in model['areas'] if a['kind'] != 'room'):
            have[a['level']] += clean_polys(Polygon(a['ring'], a.get('holes')))
        for poly, t, _ in self.buildings:
            if (
                t.get('_deck')
                and (lv := parse_levels(t))
                and _is_int(lv[0])
                and lo <= lv[0] <= hi
                and lv[0] != 0
                and poly.intersects(self.extent)
                and t.get('man_made') != 'bridge'
            ):
                derived.append((int(lv[0]), poly, 'plaza', ''))
                have[int(lv[0])].append(poly)
        for L in (l['id'] for l in model['levels']):
            under = unary_union(have[L]) if have[L] else None
            cover = prep(under.buffer(0.6)) if under is not None else None
            if lines := [
                (line, bool(o.get('outdoor')), o.get('name', ''))
                for o in E
                if o['kind'] == 'walk'
                and N[o['a']][2] == L
                and N[o['b']][2] == L
                and o['len'] >= 0.5
                and not (L == 0 and o.get('outdoor'))
                and (line := LineString([N[o['a']][:2], N[o['b']][:2]]))
                and (cover is None or not cover.covers(line))
            ]:
                u = (
                    unary_union([l.buffer(2.0, cap_style=2, join_style=2) for l, _, _ in lines])
                    .buffer(1.5, join_style=2)
                    .buffer(-1.5, join_style=2)
                )
                for q in clean_polys(u.difference(under) if under is not None else u, 10):
                    qbuf = prep(q.buffer(0.5))
                    inside = [(l.length, out, name) for l, out, name in lines if qbuf.covers(l)]
                    total, names = sum(i[0] for i in inside) or 1.0, defaultdict(float)
                    for length, _, name in inside:
                        names[name] += length
                    name = max(names, key=names.get) if names else ''
                    derived.append(
                        (
                            L,
                            q,
                            'plaza' if sum(i[0] for i in inside if i[1]) > 0.5 * total else 'floor',
                            name if names.get(name, 0) > 0.5 * total else '',
                        )
                    )
        count = Counter()
        for L, poly, kind, name in derived:
            for x, y, lv_, given in self.cfg.get('area_names', []):
                if lv_ == L and poly.distance(Point(x, y)) <= 6:
                    name = given
            for q in tidy(poly.intersection(self.extent.buffer(1)), 0.4):
                model['areas'].append(
                    _poly_item(q, level=L, kind=kind, derived=True, **({'name': name} if name else {}))
                )
                count[L] += 1
        if count:
            note('floors derived from paths', ', '.join(f'level {l}: {n}' for l, n in sorted(count.items())))
        plats, sbb = [a for a in self.areas if a['kind'] == 'platform' and a.get('keys')], ['data.sbb.ch']
        if sectors := self.data('sectors.json', sbb):
            out, moved, lost = [], 0, []
            for sc in sectors:
                pt = Point(sc['xy'])
                if not (near := [(a['poly'].distance(pt), a) for a in plats if key_of(sc['ref']) in a['keys']]):
                    lost.append(f'{sc["ref"]}{sc["name"]}')
                    continue
                item, (d, a) = (
                    {'ref': sc['ref'], 'name': sc['name'], 'xy': _r2(sc['xy'])},
                    min(near, key=lambda n: n[0]),
                )
                if d > 0.5:
                    q = _snap_in(a['poly'], pt, -0.8)
                    item['xy'], moved = _r2((q.x, q.y)), moved + 1
                    if d > 15:
                        lost.append(f'{sc["ref"]}{sc["name"]} ({d:.0f} m off the platform polygon, snapped to its end)')
                if (nodes := live(a)) and dist(
                    N[i := min(nodes, key=lambda i: dist(N[i], item['xy']))], item['xy']
                ) <= 20:
                    item['node'] = i
                out.append(item)
            model['sectors'], order = out, _group((item['ref'], item) for item in out)
            wrong = [
                ref
                for ref, items in order.items()
                if [i['name'] for i in sorted(items, key=lambda i: -i['xy'][0])] != sorted(i['name'] for i in items)
            ]
            note(
                'layers',
                f'sectors: {len(out)} of {len(sectors)}, {moved} moved onto their platform; letters run from A in the east westwards on '
                f'{len(order) - len(wrong)} of {len(order)} tracks'
                + (f' (not on {", ".join(wrong)})' if wrong else '')
                + (f'; problems: {"; ".join(lost)}' if lost else ''),
            )
        if spans := self.data('spans.json', sbb):
            model['sectorSpans'] = [
                {'ref': ref, 'name': sp['name'], 'a': _r2(sp['a']), 'b': _r2(sp['b'])}
                for ref, track in spans.items()
                for sp in track['sectors']
            ]
            lines, bent = self._kerbs(sbb) or {}, 0
            for sp in model['sectorSpans']:
                if (kerb := lines.get(key_of(sp['ref']))) is not None and max(
                    kerb.distance(Point(sp['a'])), kerb.distance(Point(sp['b']))
                ) <= 3:
                    part = substring(
                        kerb, *sorted((kerb.project(Point(sp['a'])), kerb.project(Point(sp['b']))))
                    ).simplify(0.3)
                    if part.geom_type == 'LineString' and len(part.coords) > 2:
                        pts = [_r2(p) for p in part.coords]
                        sp['line'], bent = (
                            (pts if dist(pts[0], sp['a']) <= dist(pts[-1], sp['a']) else pts[::-1]),
                            bent + 1,
                        )
            note(
                'layers',
                f'sector spans: {len(model["sectorSpans"])}, {bent} of them with the kerb line between their ends (curved platform)',
            )
        props, track_level = (
            [],
            {key_of(s['ref']): s['level'] for s in model['stops'] if s['mode'] == 'train' and s.get('ref')},
        )
        levels_seen = list(track_level.values())
        main = max(set(levels_seen), key=lambda l: (levels_seen.count(l), -abs(l), -l)) if levels_seen else 0
        for b in self.data('boards.json', sbb) or []:
            name = '|'.join(
                dict.fromkeys(x for x in ((b.get('front') or '').strip('- '), (b.get('back') or '').strip('- ')) if x)
            )
            item = {
                'kind': 'sector-sign',
                'xy': _r1(b['xy']),
                'level': track_level.get(key_of(b.get('ref') or ''), main),
                'mount': 'hang' if b.get('hanging') else 'stand',
                **({'ref': b['ref']} if b.get('ref') else {}),
                **({'name': name} if name else {}),
            }
            if track := (spans or {}).get(b.get('ref') or '', {}).get('sectors', []):
                sp = min(track, key=lambda sp: LineString([sp['a'], sp['b']]).distance(Point(b['xy'])))
                item['heading'] = round(
                    math.degrees(math.atan2(sp['b'][0] - sp['a'][0], sp['b'][1] - sp['a'][1])) % 360
                )
            props.append(item)
        walk = [
            (Polygon(a['ring'], a.get('holes')), a['level'], a['kind']) for a in model['areas'] if a['kind'] != 'room'
        ]
        levels_here, dropped, unmodelled, doubted = {l['id'] for l in model['levels']}, 0, 0, 0
        for f in self.data('furniture.json', sbb) or []:
            pt = Point(f['xy'])
            on = [l for poly, l, k in walk if k == 'platform' and l == main and poly.covers(pt)]
            near = sorted((poly.distance(pt), abs(l), l) for poly, l, _ in walk)
            given, section = f.get('level'), f.get('level_from') == 'sbb_section'
            hung = section and (f.get('mounting') or '').startswith(('BA-Dach', 'FS-'))
            if given is not None and not section:
                if given not in levels_here:
                    unmodelled += 1
                    continue
                level = given
            elif (
                given is not None
                and not hung
                and given in levels_here
                and min((poly.distance(pt) for poly, l, _ in walk if l == given), default=1e9) <= 15
            ):
                level = given
            elif hung and any(d <= 15 for d, _, _ in near):
                level = max(l for d, _, l in near if d <= 15)
            elif on:
                level = main
            elif near and near[0][0] <= 15:
                level = near[0][2]
            else:
                dropped += 1
                continue
            doubted += bool(section and given is not None and level != given)
            props.append({'kind': f['kind'].replace('_', '-'), 'xy': _r1(f['xy']), 'level': level})
        props += [
            {'kind': 'meeting-point', 'xy': _r1(poi['xy']), 'level': poi['level'], 'name': poi['name']}
            for poi in model['pois']
            if poi['kind'] == 'meeting-point'
        ]
        if props:
            model['props'] = props
            note(
                'layers',
                'props: '
                + ', '.join(f'{n} {k}' for k, n in sorted(Counter(item['kind'] for item in props).items()))
                + (f'; {dropped} pieces of furniture not near any walkable area, left out' if dropped else '')
                + (f'; {doubted} not on the floor of their SBB section (placed by the model)' if doubted else '')
                + (f'; {unmodelled} on a floor the model does not have, left out' if unmodelled else ''),
            )
        if mesh := self.data('shell_mesh.json', ['© swisstopo']):
            floor, out, cover = self.cfg.get('mesh_floor', -1.0), [], []
            for st in mesh['structures']:
                v, tri, index, pos, idx = st['verts'], st['tris'], {}, [], []
                for k in range(0, len(tri), 3):
                    if max(v[3 * tri[k] + 2], v[3 * tri[k + 1] + 2], v[3 * tri[k + 2] + 2]) > floor:
                        for j in tri[k : k + 3]:
                            if j not in index:
                                index[j] = len(index)
                                pos += [round(v[3 * j], 2), round(v[3 * j + 1], 2), round(max(v[3 * j + 2], floor), 2)]
                            idx.append(index[j])
                        cover.append(Polygon([(v[3 * j], v[3 * j + 1]) for j in tri[k : k + 3]]))
                out.append({'name': st['name'], 'kind': st['kind'], 'positions': pos, 'indices': idx})
            model['shellMesh'], before = out, len(model['shell'])
            under = unary_union([c for c in cover if c.is_valid and c.area > 0.01]).buffer(0.5)
            model['shell'] = [
                sh
                for sh in model['shell']
                if sh['kind'] == 'deck'
                or (sp := Polygon(sh['ring']).buffer(0)).intersection(under).area < 0.5 * max(sp.area, 0.1)
            ]
            note(
                'layers',
                f'shellMesh: {len(out)} structures, {sum(len(o["indices"]) for o in out) // 3} triangles (clipped at {floor:g} m); '
                f'{before - len(model["shell"])} OSM prisms under them left out, {len(model["shell"])} kept',
            )
        if prisms := self.data('shell.geojson', ['© swisstopo']):
            n, b_polys = 0, [(sh, Polygon(sh['ring']).buffer(0)) for sh in model['shell'] if sh['kind'] == 'building']
            for f in prisms['features']:
                geo, top, base = f['geometry'], f['properties'].get('top'), f['properties'].get('base')
                rings = [geo['coordinates']] if geo['type'] == 'Polygon' else geo['coordinates']
                theirs = unary_union(
                    [q for r in rings for q in clean_polys(Polygon([self.xy(c[0], c[1]) for c in r[0]]))]
                )
                if not theirs.is_empty and top is not None and base is not None and top > base:
                    for sh, ours in b_polys:
                        inter = ours.intersection(theirs).area
                        if inter >= 0.6 * max(ours.area, 0.1) or inter >= 0.6 * theirs.area:
                            sh['base'], sh['top'], n = round(max(base, -1.0), 1), round(top, 1), n + 1
            note('layers', f'heights of {n} shell buildings taken from swissBUILDINGS3D (shell.geojson)')
        drawn = {c.get('_way') for c in model['connectors']} - {None}
        lifts, ways = {tuple(_r1(c['xy'])) for c in model['connectors'] if c['kind'] == 'elevator'}, defaultdict(list)
        for e, o in zip(self.edges, E):
            if o['kind'] == 'elevator':
                if tuple(_r1(N[o['a']])) not in lifts:
                    note('edges without a drawn connector', f'lift at {N[o["a"]][:2]}')
            elif o['kind'] != 'walk':
                ways[e.get('way')].append(o)
        for wid, es in ((wid, es) for wid, es in ways.items() if wid not in drawn):
            lvs = [l for o in es for l in (N[o['a']][2], N[o['b']][2])]
            note(
                'edges without a drawn connector',
                f'{es[0]["kind"]} way {wid} at {_pt(N[es[0]["a"]])}, '
                f'levels {min(lvs):g} to {max(lvs):g}, {sum(o["len"] for o in es):.0f} m'
                + (
                    ' (leaves the model)'
                    if wid in self.walk and not all(self.extent.covers(Point(q)) for q in self.walk[wid]['pts'])
                    else ''
                ),
            )
        for c in model['connectors']:
            if c['kind'] != 'elevator' and c.get('_way') not in ways:
                note('drawn connectors without an edge', f'{c["kind"]} way {c.get("_way")}')
            if c['kind'] == 'ramp':
                length, rise = line_len(c['line']), abs(self.z_of(c['line'][0][2]) - self.z_of(c['line'][-1][2]))
                note(
                    'built ramps (length along the path, rise, slope)',
                    f'way {c.get("_way")} at {_pt(c["line"][0])}, '
                    f'levels {c["line"][0][2]:g} to {c["line"][-1][2]:g}: {length:.0f} m, {rise:.1f} m, {100 * rise / max(length, 0.3):.1f} %',
                )
            c.pop('_way', None)
            c.pop('_hub', None)
        model['attribution'] = ['© OpenStreetMap contributors', 'opentransportdata.swiss'] + self.credits

    def validate(self, model):
        g, n = model['graph'], len(model['graph']['nodes'])
        adj, rev, und = ([[] for _ in range(n)] for _ in range(3))
        for e in g['edges']:
            adj[e['a']].append((e['b'], e))
            rev[e['b']].append((e['a'], e))
            und[e['a']].append(e['b'])
            und[e['b']].append(e['a'])
            if not e.get('oneway'):
                adj[e['b']].append((e['a'], e))
                rev[e['a']].append((e['b'], e))

        def reach(src, ok=lambda e: True, graph=adj):
            seen, stack = {src}, [src]
            while stack:
                for v, e in graph[stack.pop()]:
                    if v not in seen and ok(e):
                        seen.add(v)
                        stack.append(v)
            return seen

        ends = [s['node'] for s in model['stops']] + [e['node'] for e in model['entrances']]
        src = model['entrances'][0]['node'] if model['entrances'] else (ends[0] if ends else 0)
        fwd, back = reach(src), reach(src, graph=rev)
        bad = [i for i in ends if i not in fwd or i not in back]
        step_free = reach(src, lambda e: e['kind'] not in ('stairs', 'escalator') and e.get('wheelchair') is not False)
        no_stairs = reach(src, lambda e: e['kind'] != 'stairs')
        missing = [s for s in model['stops'] if s['node'] not in step_free]
        out = [
            f'connected: {len(ends) - len(bad)} of {len(ends)} stops and entrances reach each other '
            '(both ways, respecting one-way escalators)' + (f'; NOT connected: nodes {bad}' if bad else ''),
            f'step-free from "{model["entrances"][0]["name"] if model["entrances"] else "first stop"}" '
            f'(no stairs, no escalators, no wheelchair=no): {len(model["stops"]) - len(missing)} of {len(model["stops"])} stops',
            *[
                f'    not step-free: {s["name"]} {s["ref"] or "(no ref)"} [{s["uic"]}] level {s["level"]}'
                + ('' if s['node'] in no_stairs else ' (stairs only, not even an escalator)')
                for s in missing
            ],
        ]
        per = defaultdict(Counter)
        for lv, k in (
            [(math.floor(l + 0.5) if _is_int(l) else 'between', 'nodes') for _, _, l in g['nodes']]
            + [(a['level'], a['kind']) for a in model['areas']]
            + [(s['level'] if _is_int(s['level']) else 'between', 'stops') for s in model['stops']]
            + [(l, 'lifts') for c in model['connectors'] if c['kind'] == 'elevator' for l in c['levels']]
        ):
            per[lv][k] += 1
        out += [
            'per level:',
            *[
                f'    {str(l):>7}  {next((lv["name"] for lv in model["levels"] if lv["id"] == l), "on stairs, ramps and slopes")}: '
                + ', '.join(f'{v} {k}' for k, v in sorted(per[l].items()))
                for l in [lv['id'] for lv in model['levels']] + ['between']
                if l in per
            ],
        ]
        kinds = Counter(e['kind'] for e in g['edges'])
        out += [
            f'    BUG: walk edge between levels {e}'
            for e in g['edges']
            if e['kind'] == 'walk'
            and (la := g['nodes'][e['a']][2]) != (lb := g['nodes'][e['b']][2])
            and (not e.get('outdoor') or (_is_int(la) and _is_int(lb)))
        ]
        out += ['edges: ' + ', '.join(f'{v} {k}' for k, v in sorted(kinds.items())), 'ways off the train platforms:']
        for a in sorted(
            (
                a
                for a in self.areas
                if a['kind'] == 'platform' and a.get('nodes') and any(r.isdigit() for r in a['refs'])
            ),
            key=lambda a: min(int(r) for r in a['refs'] if r.isdigit()),
        ):
            zone, start = prep(a['poly'].buffer(4)), [self.remap[i] for i in a['nodes'] if i in self.remap]
            seen, stack, off = set(start), list(start), Counter()
            while stack:
                u = stack.pop()
                for v, e in adj[u]:
                    if e['kind'] == 'walk':
                        if v not in seen and zone.covers(Point(g['nodes'][v][:2])):
                            seen.add(v)
                            stack.append(v)
                    elif e['a'] == u or not e.get('oneway'):
                        off[
                            'lift'
                            if e['kind'] == 'elevator'
                            else f'{e["kind"]} {"up" if g["nodes"][v][2] > g["nodes"][u][2] else "down"}'
                        ] += 1
            out.append(
                f'    {"/".join(a["refs"]):>6} (level {a["level"]:g}): '
                + (
                    ', '.join(f'{v} {k}' for k, v in sorted(off.items()))
                    or 'only a walk link (the stairs and ramps are further than 4 m from the platform)'
                )
            )
        out.append(
            'connectors: '
            + ', '.join(f'{v} {k}' for k, v in sorted(Counter(c['kind'] for c in model['connectors']).items()))
        )
        special, dead = set(ends), 0
        for i in (
            i for i in range(n) if len(set(und[i])) == 1 and i not in special and self.gmeta[i].get('lift') is None
        ):
            m, node = self.gmeta[i], self.nodes.get(self.gmeta[i].get('osm'), {}).get('tags', {})
            if g['nodes'][i][2] != 0 and not ('entrance' in node or 'door' in node or 'amenity' in node):
                dead += 1
                if dead <= 25:
                    self.note(
                        'dead ends off level 0',
                        f'{_pt(g["nodes"][i])} level {g["nodes"][i][2]}'
                        + (f' node {m["osm"]}' if m.get('osm') else ''),
                    )
        for a in (
            a
            for a in self.areas
            if a['kind'] == 'platform'
            and a['poly'].intersects(self.extent)
            and a.get('nodes')
            and not any(i in self.remap for i in a['nodes'])
        ):
            self.note(
                'platforms without access', f'{",".join(a["refs"]) or a["name"]} ({a["src"][0]}) level {a["level"]:g}'
            )
        return out

    def run(self):
        t0 = time.time()
        for fn in (self.read, self.collect, self.match_stops, self.solve_levels):
            fn()
        if self.repair_crossings():
            self.solve_levels()
        for fn in (
            self.name_areas,
            self.build_graph,
            self.add_links,
            self.place_stops,
            self.mesh_areas,
            self.finish_lifts,
            self.connect,
            self.add_entrances,
            self.prune,
            self.add_pois,
            self.add_tracks,
            self.add_shell,
        ):
            fn()
        model = self.model()
        self.enrich(model)
        report, self.seconds = self.validate(model), time.time() - t0
        return model, report


def main():
    ap = argparse.ArgumentParser(description='Build the 3D station models in data/stations3d/.')
    ap.add_argument('keys', nargs='*', help='stations to build (default: all): ' + ', '.join(STATIONS))
    for fl, kw in (
        ('--refresh', {'action': 'store_true', 'help': 'read OpenStreetMap from the extract again'}),
        ('--pbf', {'help': 'the extract of Switzerland (default: as tools/osm_pbf.py finds it)'}),
        ('--osm', {'help': 'use this Overpass-format JSON file (only with one station)'}),
        ('--verbose', {'action': 'store_true', 'help': 'print every finding instead of the first 12 per kind'}),
        (
            '--data',
            {
                'default': DATA_DIR,
                'help': 'folder with the open-data layers per station (default: tools/station3d_data)',
            },
        ),
    ):
        ap.add_argument(fl, **kw)
    args = ap.parse_args()
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding='utf-8', errors='replace')
        except Exception:
            pass
    keys = args.keys or list(STATIONS)
    if bad := [k for k in keys if k not in STATIONS]:
        raise SystemExit(f'unknown station {bad[0]!r}; known: {", ".join(STATIONS)}')
    if args.osm and len(keys) != 1:
        raise SystemExit('--osm needs exactly one station')
    platforms = load_platforms()
    os.makedirs(OUT_DIR, exist_ok=True)
    osm_of = (
        {keys[0]: json.load(open(args.osm, encoding='utf-8'))}
        if args.osm
        else fetch_osm({k: STATIONS[k] for k in keys}, args.refresh, args.pbf)
    )
    for key in keys:
        cfg = STATIONS[key]
        b = Builder(key, cfg, osm_of[key], platforms, args.data)
        model, report = b.run()
        out = os.path.join(OUT_DIR, f'{key}.js')
        write_js(
            out,
            f'// Generated by tools/build_station3d.py. Sources: OpenStreetMap ({b.osm_date}), '
            f'opentransportdata.swiss ATLAS ({platforms.get("date", "")}). Format: data/stations3d/SCHEMA.md\n'
            f'(window.STATION3D = window.STATION3D || {{}})[{json.dumps(key)}] = ',
            model,
        )
        size = os.path.getsize(out)
        log(
            f'\n== {key}: {cfg["name"]} ==\n'
            + ', '.join(
                f'{len(model[k])} {lbl}'
                for k, lbl in (
                    ('levels', 'levels'),
                    ('areas', 'areas'),
                    ('tracks', 'tracks'),
                    ('connectors', 'connectors'),
                    ('shell', 'shell pieces'),
                    ('stops', 'stops'),
                    ('entrances', 'entrances'),
                    ('pois', 'pois'),
                )
            )
            + f', {len(model["graph"]["nodes"])} nodes, {len(model["graph"]["edges"])} edges'
        )
        if report:
            log('\n'.join(report))
        for section, items in b.notes.items():
            log(
                f'-- {section} ({len(items)})\n'
                + '\n'.join('    ' + x for x in (items if args.verbose else items[:12]))
                + (f'\n    ... {len(items) - 12} more (--verbose)' if not args.verbose and len(items) > 12 else '')
            )
        log(
            f'{out}: {size / 1024:.0f} KB'
            + ('  ** over the 1.5 MB budget **' if size > 1.5e6 else '')
            + f', {b.seconds:.1f} s'
        )
    index = {}
    for key, cfg in STATIONS.items():
        if os.path.exists(path := os.path.join(OUT_DIR, f'{key}.js')):
            with open(path, encoding='utf-8') as f:
                m = re.search(r'"uics":(\[[^\]]*\])', f.read())
            for uic in json.loads(m.group(1)) if m else cfg['uics']:
                index[uic] = key
    write_js(
        os.path.join(OUT_DIR, 'index.js'),
        '// Generated by tools/build_station3d.py: stop id -> station model (data/stations3d/<key>.js).\nwindow.STATION3D_INDEX = ',
        index,
    )
    log(f'{os.path.join(OUT_DIR, "index.js")}: {len(index)} stop ids')


if __name__ == '__main__':
    main()
