#!/usr/bin/env python3
"""Answer Overpass-style queries, box geometry, and OSM API /map requests from Geofabrik .osm.pbf extracts.

Usage:
  python tools/osm_pbf.py [--pbf FILE]... [--around] < query.ql > answer.json
  python tools/osm_pbf.py [--pbf FILE]... [--around] --batch < queries.json > answers.json
  python tools/osm_pbf.py [--pbf FILE]... [--around] --out-dir DIR < queries.json
  python tools/osm_pbf.py --fetch-around
"""
import json, os, re, sys, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CACHE = os.environ.get('OSM_EXTRACTS') or os.path.join(os.path.expanduser('~'), '.cache', 'osm-extracts')
PBF_CANDIDATES = [
    os.environ.get('OSM_PBF', ''),
    os.path.join(ROOT, 'data', 'raw', 'osm', 'switzerland-latest.osm.pbf'),
    os.path.join(CACHE, 'switzerland-latest.osm.pbf'),
    os.path.join(os.path.expanduser('~'), '.cache', 'station3d', 'switzerland-latest.osm.pbf'),
]
GEOFABRIK = 'https://download.geofabrik.de/europe/'
AROUND = [
    'liechtenstein', 'austria', 'france/rhone-alpes', 'germany/baden-wuerttemberg/freiburg-regbez',
    'france/alsace', 'germany/baden-wuerttemberg/tuebingen-regbez', 'italy/nord-ovest', 'france/franche-comte',
    'germany/bayern/schwaben', 'italy/nord-est', 'france/lorraine', 'germany/baden-wuerttemberg/karlsruhe-regbez',
    'luxembourg', 'germany/baden-wuerttemberg/stuttgart-regbez', 'france/champagne-ardenne', 'france/bourgogne',
    'france/auvergne', 'france/ile-de-france', 'france/centre', 'germany/saarland',
]
MAX_AGE_DAYS, E7 = 30, 10_000_000
ORDER = {'node': 0, 'way': 1, 'relation': 2}
TYPE_CHAR = {'n': 'node', 'w': 'way', 'r': 'relation'}
FILTER_RE = re.compile(r'''^\s*(?:(?P<kr>~)\s*(?P<key>"(?:[^"\\]|\\.)*")|(?P<neg>!)?(?P<k>"(?:[^"\\]|\\.)*"|[^=!~\s]+))\s*
                       (?:(?P<op>=|!=|~|!~)\s*(?P<val>"(?:[^"\\]|\\.)*"|.+?))?\s*$''', re.X)


def find_pbf(path=None):
    for p in [path] + PBF_CANDIDATES:
        if p and os.path.exists(p):
            return p
    raise SystemExit('no OSM extract: pass --pbf FILE, set OSM_PBF, or put switzerland-latest.osm.pbf in data/raw/osm/')


def fetch(region, log=None):
    import urllib.request
    path = os.path.join(CACHE, f'{region.rsplit("/", 1)[-1]}-latest.osm.pbf')
    if os.path.exists(path) and time.time() - os.path.getmtime(path) < MAX_AGE_DAYS * 86400:
        return path
    os.makedirs(CACHE, exist_ok=True)
    url, tmp = f'{GEOFABRIK}{region}-latest.osm.pbf', path + '.part'
    (log or (lambda m: print(m, file=sys.stderr)))(f'downloading {url}')
    try:
        req = urllib.request.Request(url, headers={'User-Agent': 'osm-pbf-builder/1.0'})
        with urllib.request.urlopen(req, timeout=600) as res, open(tmp, 'wb') as f:
            while chunk := res.read(1 << 20):
                f.write(chunk)
        os.replace(tmp, path)
    except Exception as e:
        if os.path.exists(tmp):
            os.remove(tmp)
        if os.path.exists(path):
            print(f'could not fetch {url} ({e}); keeping cached copy', file=sys.stderr)
            return path
        raise SystemExit(f'could not fetch {url}: {e}')
    return path


def extracts(pbf=None, around=False):
    if isinstance(pbf, (list, tuple)) and pbf:
        files = list(pbf)
    else:
        try:
            files = [find_pbf(pbf if isinstance(pbf, str) else None)]
        except SystemExit:
            if not around:
                raise
            files = [fetch('switzerland')]
    if around:
        files += [fetch(r) for r in AROUND]
    out, seen = [], set()
    for f in files:
        if (ap := os.path.abspath(f)) not in seen:
            seen.add(ap)
            out.append(f)
    return out


def timestamp(files):
    import osmium
    stamps = []
    for f in files:
        r = osmium.io.Reader(f, osmium.osm.NOTHING)
        stamps.append(r.header().get('osmosis_replication_timestamp') or '')
        r.close()
    return min(stamps)


# ---------------------------------------------------------------- query parser

class Filter:
    def __init__(self, key, op, value, key_regex=False):
        self.key, self.op, self.value, self.key_regex = key, op, value, key_regex
        self.rx = re.compile(value) if op in ('~', '!~') else None
        self.krx = re.compile(key) if key_regex else None

    def sig(self):
        return (self.key, self.op, self.value, self.key_regex)

    def ok(self, tags):
        if self.key_regex:
            return any(self.krx.search(k) and (self.rx.search(v) if self.rx else v == self.value) for k, v in tags.items())
        v, op = tags.get(self.key), self.op
        if op == 'has': return v is not None
        if op == 'not': return v is None
        if op == '=': return v == self.value
        if op == '!=': return v != self.value
        if op == '~': return v is not None and bool(self.rx.search(v))
        return v is None or not self.rx.search(v)

    def required_key(self):
        return self.key if not self.key_regex and self.op in ('has', '=', '~') else None


def split_top(text, sep=';'):
    out, depth, quote, cur, i = [], 0, False, [], 0
    while i < len(text):
        c = text[i]
        if quote:
            cur.append(c)
            if c == '\\':
                i += 1
                cur.append(text[i])
            elif c == '"':
                quote = False
        elif c == '"':
            quote = True
            cur.append(c)
        elif c in '([':
            depth += 1
            cur.append(c)
        elif c in ')]':
            depth -= 1
            cur.append(c)
        elif c == sep and depth == 0:
            out.append(''.join(cur))
            cur = []
        else:
            cur.append(c)
        i += 1
    out.append(''.join(cur))
    return [s.strip() for s in out if s.strip()]


def unq(s):
    s = s.strip()
    return re.sub(r'\\(.)', r'\1', s[1:-1]) if s.startswith('"') and s.endswith('"') else s


def parse_filter(body):
    m = FILTER_RE.match(body)
    if not m or (m.group('kr') and m.group('op') != '~'):
        raise SystemExit(f'unsupported filter [{body}]')
    if m.group('kr'):
        return Filter(unq(m.group('key')), '~', unq(m.group('val')), key_regex=True)
    key = unq(m.group('k'))
    return Filter(key, m.group('op'), unq(m.group('val'))) if m.group('op') else Filter(key, 'not' if m.group('neg') else 'has', None)


class Selector:
    def __init__(self, types, filters, scope, source, into):
        self.types, self.filters, self.scope, self.source, self.into = types, filters, scope, source, into

    def base(self):
        return (self.types, tuple(f.sig() for f in self.filters))

    def ok(self, tags):
        return all(f.ok(tags) for f in self.filters)


def parse_selector(text):
    m = re.match(r'^(nwr|node|way|relation|rel|area)\b', text)
    if not m:
        raise SystemExit(f'unsupported statement: {text[:60]}')
    kind = m.group(1)
    types = ('node', 'way', 'relation') if kind == 'nwr' else ('relation',) if kind == 'rel' else (kind,)
    rest, filters, scope, source, into = text[m.end():].strip(), [], None, None, None
    while rest:
        if rest[0] == '[':
            depth, quote = 0, False
            for i, c in enumerate(rest):
                if c == '"' and rest[i - 1] != '\\': quote = not quote
                elif not quote and c == '[': depth += 1
                elif not quote and c == ']':
                    depth -= 1
                    if depth == 0: break
            filters.append(parse_filter(rest[1:i]))
            rest = rest[i + 1:].strip()
        elif rest[0] == '(':
            end = rest.index(')')
            arg = rest[1:end].strip()
            if re.match(r'^area\.\w+$', arg):
                scope = ('area', arg[5:])
            elif re.match(r'^-?[\d.]+(,\s*-?[\d.]+){3}$', arg):
                scope = ('bbox', tuple(float(x) for x in arg.split(',')))
            else:
                raise SystemExit(f'unsupported area/box ({arg})')
            rest = rest[end + 1:].strip()
        elif rest.startswith('->'):
            into = re.match(r'->\s*\.(\w+)$', rest).group(1)
            rest = ''
        elif rest[0] == '.':
            m2 = re.match(r'\.(\w+)', rest)
            source, rest = m2.group(1), rest[m2.end():].strip()
        else:
            raise SystemExit(f'unsupported selector part: {rest[:40]}')
    return kind, Selector(types, filters, scope, source, into)


class Program:
    def __init__(self, text):
        text = re.sub(r'//[^\n]*', '', text)
        self.bbox, self.steps = None, []
        if m := re.match(r'^\s*((?:\[[^\]]*\]\s*)+);', text):
            if b := re.search(r'\[bbox:([^\]]*)\]', m.group(1)):
                self.bbox = tuple(float(x) for x in b.group(1).split(','))
            text = text[m.end():]
        for st in split_top(text):
            if st.startswith('out'):
                words = st.split()[1:]
                if 'geom' in words:
                    raise SystemExit('"out geom" is not supported')
                self.steps.append(('out', 'bb' if 'bb' in words else 'center' if 'center' in words else None))
            elif st.startswith('('):
                end = st.rindex(')')
                inner = [parse_selector(s)[1] for s in split_top(st[1:end])]
                into = re.match(r'^\s*->\s*\.(\w+)$', st[end + 1:])
                self.steps.append(('union', inner, into.group(1) if into else None))
            else:
                kind, sel = parse_selector(st)
                self.steps.append(('area' if kind == 'area' else 'sel', sel))

    def selectors(self):
        for s in self.steps:
            if s[0] == 'sel': yield s[1]
            elif s[0] == 'union': yield from s[1]

    def area_defs(self):
        return [s[1] for s in self.steps if s[0] == 'area']


# ---------------------------------------------------------------- Overpass batch engine

def mid_lat(a, b):
    ov = [round((x + 91.0) * E7) / float(E7) - 91.0 for x in (a, b)]
    return float(f'{(ov[0] + ov[1]) / 2:.7f}')


def bounds_of(pts):
    xs, ys = [p[0] for p in pts], [p[1] for p in pts]
    return [min(xs), min(ys), max(xs), max(ys)]


def relation_geometry(files, members, log):
    import osmium
    want_ids = {ref for ms in members.values() for t, ref in ms if t != 'relation'}
    node_pts, way_pts, cut = {}, {}, {}
    for pbf in files:
        for o in osmium.FileProcessor(pbf, osmium.osm.NODE | osmium.osm.WAY).with_locations().with_filter(osmium.filter.IdFilter(want_ids)):
            if o.is_node():
                if o.location.valid() and o.id not in node_pts:
                    node_pts[o.id] = [(o.location.lon, o.location.lat)]
            elif o.id not in way_pts:
                pts = [(n.lon, n.lat) for n in o.nodes if n.location.valid()]
                if len(pts) == len(o.nodes):
                    way_pts[o.id] = pts
                elif pts and len(pts) > len(cut.get(o.id, ())):
                    cut[o.id] = pts
    for wid, pts in cut.items():
        way_pts.setdefault(wid, pts)
    out = {rid: [pts for t, ref in ms if t != 'relation' and (pts := (node_pts if t == 'node' else way_pts).get(ref))]
           for rid, ms in members.items()}
    log(f'geometry of {len(out)} relations from {len(node_pts)} nodes and {len(way_pts)} ways')
    return out


def batch(queries, pbf=None, around=False):
    import osmium
    files, t0 = extracts(pbf, around), time.time()
    log = lambda msg: print(f'[osm_pbf {time.time() - t0:5.1f}s] {msg}', file=sys.stderr)
    programs = {name: Program(text) for name, text in queries.items()}
    bases, area_sigs = {}, {}
    for prog in programs.values():
        for sel in prog.selectors():
            if sel.source is None: bases.setdefault(sel.base(), sel)
        for a in prog.area_defs():
            area_sigs[a.base()] = a

    keys, area_keys, by_key = set(), set(), {}
    for sel in bases.values():
        rk = next((f.required_key() for f in sel.filters if f.required_key()), None)
        if rk is None: raise SystemExit('selector needs at least one plain tag filter')
        keys.add(rk)
        by_key.setdefault(rk, []).append(sel)
    for a in area_sigs.values():
        rk = next((f.required_key() for f in a.filters if f.required_key()), None)
        if rk is None: raise SystemExit('area needs at least one plain tag filter')
        area_keys.add(rk)

    els, matched, members = {}, {b: set() for b in bases}, {}
    def take(o, kind):
        tags = {t.k: t.v for t in o.tags}
        hit = False
        for k in tags:
            for sel in by_key.get(k, ()):
                if kind in sel.types and sel.ok(tags):
                    matched[sel.base()].add((kind, o.id))
                    hit = True
        return tags if hit else None

    if any('relation' in s.types for s in bases.values()):
        for f in files:
            for r in osmium.FileProcessor(f, osmium.osm.RELATION).with_filter(osmium.filter.KeyFilter(*keys)):
                if r.id not in members and (tags := take(r, 'relation')) is not None:
                    els[('relation', r.id)] = {'type': 'relation', 'id': r.id, 'tags': tags}
                    members[r.id] = [(TYPE_CHAR[m.type], m.ref) for m in r.members]
        log(f'{len(members)} relations')
    if any(set(s.types) & {'node', 'way'} for s in bases.values()):
        for f in files:
            for o in osmium.FileProcessor(f, osmium.osm.NODE | osmium.osm.WAY).with_locations().with_filter(osmium.filter.KeyFilter(*keys)):
                kind = 'node' if o.is_node() else 'way'
                if (kind, o.id) in els or (tags := take(o, kind)) is None:
                    continue
                if kind == 'node':
                    pts = [(o.location.lon, o.location.lat)] if o.location.valid() else []
                else:
                    pts = [(n.lon, n.lat) for n in o.nodes if n.location.valid()]
                if pts:
                    els[(kind, o.id)] = {'type': kind, 'id': o.id, 'tags': tags, 'pts': pts}
        log(f'{sum(1 for k in els if k[0] != "relation")} nodes and ways')

    if members:
        for rid, pts_list in relation_geometry(files, members, log).items():
            e = els[('relation', rid)]
            e['parts'], e['pts'] = pts_list, [p for part in pts_list for p in part]
        for key in [k for k, e in els.items() if k[0] == 'relation' and not e.get('pts')]:
            del els[key]
    for e in els.values():
        e['bounds'] = bounds_of(e['pts'])

    areas = {}
    if area_sigs:
        import shapely
        factory, akeys, seen_areas = osmium.geom.WKBFactory(), sorted(area_keys), set()
        for f in files:
            for a in osmium.FileProcessor(f).with_locations().with_areas(osmium.filter.KeyFilter(*akeys)).with_filter(osmium.filter.KeyFilter(*akeys)):
                if not a.is_area() or a.id in seen_areas: continue
                tags = {t.k: t.v for t in a.tags}
                for sig, sel in area_sigs.items():
                    if sel.ok(tags):
                        try:
                            g = shapely.from_wkb(factory.create_multipolygon(a))
                        except RuntimeError:
                            continue
                        seen_areas.add(a.id)
                        areas.setdefault(sig, []).append(g)
        areas = {sig: shapely.union_all(gs) for sig, gs in areas.items()}

    geoms, inside = [], {}
    def region_members(rkey, geom):
        if rkey not in inside:
            import numpy, shapely
            if not geoms:
                klist, pts, lines = list(els), [], []
                for k in klist:
                    e = els[k]
                    parts = e.get('parts') if k[0] == 'relation' else [e['pts']]
                    single = [p[0] for p in parts if len(p) == 1]
                    multi = [shapely.LineString(p) for p in parts if len(p) > 1]
                    pts.append(shapely.MultiPoint(single) if single else None)
                    lines.append(shapely.MultiLineString(multi) if multi else None)
                geoms.extend([klist, numpy.array(pts, dtype=object), numpy.array(lines, dtype=object)])
            klist, pts_arr, lines_arr = geoms
            shapely.prepare(geom)
            hit = shapely.intersects(geom, pts_arr) | shapely.intersects(geom, lines_arr)
            inside[rkey] = {k for k, h in zip(klist, hit) if h}
        return inside[rkey]

    results = {}
    for name, prog in programs.items():
        sets, var_areas, last = {}, {}, []
        def select(sel):
            scope = sel.scope or (('bbox', prog.bbox) if prog.bbox is not None else None)
            if scope is None:
                reg = None
            elif scope[0] == 'bbox':
                import shapely
                s, w, n, e = scope[1]
                reg = region_members(scope, shapely.box(w, s, e, n))
            else:
                sig = var_areas.get(scope[1])
                reg = region_members(('area', sig), areas[sig]) if sig in areas else set()
            pool = ([k for k in sets.get(sel.source, []) if k[0] in sel.types and sel.ok(els[k]['tags'])]
                    if sel.source is not None else [k for k in matched[sel.base()] if k in els])
            return [k for k in pool if reg is None or k in reg]

        for step in prog.steps:
            if step[0] == 'area':
                var_areas[step[1].into] = step[1].base()
            elif step[0] == 'sel':
                last = sorted(set(select(step[1])), key=lambda k: (ORDER[k[0]], k[1]))
                if step[1].into: sets[step[1].into] = last
            elif step[0] == 'union':
                last = sorted({k for sel in step[1] for k in select(sel)}, key=lambda k: (ORDER[k[0]], k[1]))
                if step[2]: sets[step[2]] = last
            elif step[0] == 'out':
                mode, out = step[1], []
                for key in last:
                    e, b = els[key], els[key]['bounds']
                    o = {'type': e['type'], 'id': e['id']}
                    if e['type'] == 'node':
                        o['lat'], o['lon'] = round(b[1], 7), round(b[0], 7)
                    elif mode == 'bb':
                        o['bounds'] = {'minlat': round(b[1], 7), 'minlon': round(b[0], 7), 'maxlat': round(b[3], 7), 'maxlon': round(b[2], 7)}
                    else:
                        o['center'] = {'lat': mid_lat(b[1], b[3]), 'lon': round((b[0] + b[2]) / 2, 7)}
                    o['tags'] = e['tags']
                    out.append(o)
                results[name] = out
        results.setdefault(name, [])
    log(f'answered {len(results)} queries')
    return results


# ---------------------------------------------------------------- box_geom & api_map

def _files_for(files, boxes, log):
    import osmium
    out = []
    for f in files:
        r = osmium.io.Reader(f, osmium.osm.NOTHING)
        b = r.header().box()
        r.close()
        if not b.valid() or any(b.bottom_left.lat <= n and b.top_right.lat >= s and b.bottom_left.lon <= e and b.top_right.lon >= w for s, w, n, e in boxes):
            out.append(f)
    log('reading ' + ', '.join(os.path.basename(f) for f in out))
    return out


def _nodes_in(files, boxes, log):
    import osmium
    e7 = {name: tuple(int(round(v * E7)) for v in b) for name, b in boxes.items()}
    lat0, lat1 = min(b[0] for b in e7.values()), max(b[2] for b in e7.values())
    lon0, lon1 = min(b[1] for b in e7.values()), max(b[3] for b in e7.values())
    inside, nodes = {name: set() for name in boxes}, {}
    for f in files:
        for o in osmium.FileProcessor(f, osmium.osm.NODE):
            loc = o.location
            if not (lat0 <= loc.y <= lat1 and lon0 <= loc.x <= lon1) or o.id in nodes:
                continue
            hit = False
            for name, (s, w, n, e) in e7.items():
                if s <= loc.y <= n and w <= loc.x <= e:
                    inside[name].add(o.id)
                    hit = True
            if hit:
                nodes[o.id] = (loc.lon, loc.lat, {t.k: t.v for t in o.tags})
    log(f'{len(nodes)} nodes in {len(boxes)} boxes')
    return inside, nodes


def _locations(files, ids, have):
    import osmium
    want = set(ids) - set(have)
    for f in files:
        if not want: break
        for o in osmium.FileProcessor(f, osmium.osm.NODE).with_filter(osmium.filter.IdFilter(want)):
            if o.id in want and o.location.valid():
                have[o.id] = (o.location.lon, o.location.lat, {t.k: t.v for t in o.tags})
                want.discard(o.id)
    return have


def box_geom(boxes, pbf=None, around=False):
    import osmium, shapely
    t0 = time.time()
    log = lambda msg: print(f'[osm_pbf {time.time() - t0:5.1f}s] {msg}', file=sys.stderr)
    files = _files_for(extracts(pbf, around), list(boxes.values()), log)
    node_in, nodes = _nodes_in(files, boxes, log)
    shapes = {name: shapely.box(w, s, e, n) for name, (s, w, n, e) in boxes.items()}
    for g in shapes.values():
        shapely.prepare(g)
    lat0, lat1 = min(b[0] for b in boxes.values()), max(b[2] for b in boxes.values())
    lon0, lon1 = min(b[1] for b in boxes.values()), max(b[3] for b in boxes.values())

    way_in, ways = {name: set() for name in boxes}, {}
    for f in files:
        for o in osmium.FileProcessor(f, osmium.osm.NODE | osmium.osm.WAY).with_locations():
            if not o.is_way() or o.id in ways: continue
            try:
                pts = [(n.lon, n.lat) for n in o.nodes]
            except osmium.InvalidLocationError:
                continue
            xs, ys = [p[0] for p in pts], [p[1] for p in pts]
            x0, x1, y0, y1 = min(xs), max(xs), min(ys), max(ys)
            if y0 > lat1 or y1 < lat0 or x0 > lon1 or x1 < lon0: continue
            cand = [name for name, (s, w, n, e) in boxes.items() if y0 <= n and y1 >= s and x0 <= e and x1 >= w]
            if not cand: continue
            line = shapely.LineString(pts) if len(pts) > 1 else shapely.Point(pts[0])
            hit = False
            for name in cand:
                if shapes[name].intersects(line):
                    way_in[name].add(o.id)
                    hit = True
            if hit:
                ways[o.id] = {'nodes': [n.ref for n in o.nodes], 'pts': pts, 'tags': {t.k: t.v for t in o.tags}}
    log(f'{len(ways)} ways')

    rels, rel_in = {}, {name: set() for name in boxes}
    for f in files:
        for r in osmium.FileProcessor(f, osmium.osm.RELATION).with_filter(osmium.filter.TagFilter(('type', 'multipolygon'), ('type', 'building'))):
            if r.id in rels: continue
            ms = [(TYPE_CHAR[m.type], m.ref, m.role) for m in r.members]
            hit = False
            for name in boxes:
                if any((t == 'node' and ref in node_in[name]) or (t == 'way' and ref in way_in[name]) for t, ref, _ in ms):
                    rel_in[name].add(r.id)
                    hit = True
            if hit:
                rels[r.id] = {'members': ms, 'tags': {t.k: t.v for t in r.tags}}
    need_w = {ref for r in rels.values() for t, ref, _ in r['members'] if t == 'way'} - set(ways)
    member_ways = {}
    for f in files if need_w else []:
        for o in osmium.FileProcessor(f, osmium.osm.NODE | osmium.osm.WAY).with_locations().with_filter(osmium.filter.IdFilter(need_w)):
            if o.is_way() and o.id in need_w and o.id not in member_ways:
                try:
                    member_ways[o.id] = [(n.lon, n.lat) for n in o.nodes]
                except osmium.InvalidLocationError:
                    pass
    _locations(files, {ref for r in rels.values() for t, ref, _ in r['members'] if t == 'node'}, nodes)

    ll = lambda p: {'lat': round(p[1], 7), 'lon': round(p[0], 7)}
    bounds = lambda pts: {'minlat': round(min(p[1] for p in pts), 7), 'minlon': round(min(p[0] for p in pts), 7),
                          'maxlat': round(max(p[1] for p in pts), 7), 'maxlon': round(max(p[0] for p in pts), 7)}
    ts, out = timestamp(files), {}
    for name in boxes:
        els = [{'type': 'node', 'id': nid, 'lat': round(nodes[nid][1], 7), 'lon': round(nodes[nid][0], 7), 'tags': nodes[nid][2]}
               for nid in sorted(node_in[name]) if nodes[nid][2]]
        for wid in sorted(way_in[name]):
            w = ways[wid]
            e = {'type': 'way', 'id': wid, 'bounds': bounds(w['pts']), 'nodes': w['nodes'], 'geometry': [ll(p) for p in w['pts']]}
            if w['tags']: e['tags'] = w['tags']
            els.append(e)
        for rid in sorted(rel_in[name]):
            r, ms, allp = rels[rid], [], []
            for t, ref, role in r['members']:
                m = {'type': t, 'ref': ref, 'role': role}
                if t == 'way' and (pts := ways[ref]['pts'] if ref in ways else member_ways.get(ref)):
                    m['geometry'] = [ll(p) for p in pts]
                    allp += pts
                elif t == 'node' and ref in nodes:
                    m['lat'], m['lon'] = round(nodes[ref][1], 7), round(nodes[ref][0], 7)
                    allp.append(nodes[ref][:2])
                ms.append(m)
            e = {'type': 'relation', 'id': rid}
            if allp: e['bounds'] = bounds(allp)
            e['members'] = ms
            if r['tags']: e['tags'] = r['tags']
            els.append(e)
        out[name] = {'version': 0.6, 'generator': 'tools/osm_pbf.py', 'osm3s': {'timestamp_osm_base': ts}, 'elements': els}
    return out


def api_map(boxes, out_dir, pbf=None, around=True):
    import osmium
    t0 = time.time()
    log = lambda msg: print(f'[osm_pbf {time.time() - t0:5.1f}s] {msg}', file=sys.stderr)
    sbox = {name: (s, w, n, e) for name, (w, s, e, n) in boxes.items()}
    files = _files_for(extracts(pbf, around), list(sbox.values()), log)
    node_in, nodes = _nodes_in(files, sbox, log)
    in_any, way_in, ways = set(nodes), {name: set() for name in boxes}, {}
    for f in files:
        for o in osmium.FileProcessor(f, osmium.osm.WAY):
            if o.id in ways: continue
            refs = [n.ref for n in o.nodes]
            if not any(r in in_any for r in refs): continue
            for name in boxes:
                if any(r in node_in[name] for r in refs): way_in[name].add(o.id)
            ways[o.id] = (refs, {t.k: t.v for t in o.tags})
    _locations(files, {r for refs, _ in ways.values() for r in refs}, nodes)
    all_nodes = {name: node_in[name] | {r for wid in way_in[name] for r in ways[wid][0]} for name in boxes}
    rels, rel_in = {}, {}
    for f in files:
        for r in osmium.FileProcessor(f, osmium.osm.RELATION):
            if r.id not in rels:
                rels[r.id] = ([(m.type, m.ref, m.role) for m in r.members], {t.k: t.v for t in r.tags})
    for name in boxes:
        hit = {rid for rid, (ms, _) in rels.items() if any((t == 'n' and ref in all_nodes[name]) or (t == 'w' and ref in way_in[name]) for t, ref, _ in ms)}
        rel_in[name] = hit | {rid for rid, (ms, _) in rels.items() if any(t == 'r' and ref in hit for t, ref, _ in ms)}
    os.makedirs(out_dir, exist_ok=True)
    for name in boxes:
        path, tmp = os.path.join(out_dir, f'{name}.osm'), os.path.join(out_dir, f'{name}.tmp.osm')
        if os.path.exists(tmp): os.remove(tmp)
        with osmium.SimpleWriter(tmp) as w:
            for nid in sorted(all_nodes[name]):
                if nid in nodes:
                    lon, lat, tags = nodes[nid]
                    w.add_node(osmium.osm.mutable.Node(id=nid, version=1, visible=True, location=(lon, lat), tags=tags))
            for wid in sorted(way_in[name]):
                w.add_way(osmium.osm.mutable.Way(id=wid, version=1, visible=True, nodes=ways[wid][0], tags=ways[wid][1]))
            for rid in sorted(rel_in[name]):
                w.add_relation(osmium.osm.mutable.Relation(id=rid, version=1, visible=True, members=rels[rid][0], tags=rels[rid][1]))
        os.replace(tmp, path)
    log(f'wrote {len(boxes)} files to {out_dir}')


def query(text, pbf=None, around=False):
    return {'elements': batch({'q': text}, pbf, around)['q']}


def main(argv):
    pbfs, mode, out_dir, around, args = [], 'one', None, False, list(argv)
    while args:
        a = args.pop(0)
        if a == '--pbf': pbfs.append(args.pop(0))
        elif a == '--around': around = True
        elif a == '--fetch-around': mode = 'fetch'
        elif a == '--batch': mode = 'batch'
        elif a == '--out-dir': out_dir, mode = args.pop(0), 'batch'
        else: raise SystemExit(f'unknown argument {a}')
    pbf = pbfs[0] if len(pbfs) == 1 else pbfs or None
    if mode == 'fetch':
        print('\n'.join(extracts(pbf, True)))
        return
    text = sys.stdin.read()
    if out_dir:
        import gzip
        os.makedirs(out_dir, exist_ok=True)
        for name, els in batch(json.loads(text), pbf, around).items():
            with gzip.open(os.path.join(out_dir, name + '.json.gz'), 'wt', encoding='utf-8', compresslevel=6) as f:
                json.dump(els, f, ensure_ascii=False, separators=(',', ':'))
        return
    out = batch(json.loads(text), pbf, around) if mode == 'batch' else query(text, pbf, around)
    sys.stdout.reconfigure(encoding='utf-8')
    json.dump(out, sys.stdout, ensure_ascii=False, separators=(',', ':'))


if __name__ == '__main__':
    main(sys.argv[1:])
