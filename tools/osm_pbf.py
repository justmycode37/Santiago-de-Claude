#!/usr/bin/env python3
"""Answer the data builds' OpenStreetMap questions from Geofabrik extracts (.osm.pbf): no Overpass server, no OSM API.

One shared adapter for the build tools (tools/lib.mts, build_platforms.py, build-line-colors.mts,
build_stop_images.py, build_station3d.py, build_station_layouts.py). Three kinds of question:

1. An Overpass query (`query`, `batch`), in the small part of Overpass QL those tools use, answered in Overpass's JSON:

  header     [out:json][timeout:N][bbox:S,W,N,E];     (only bbox counts)
  areas      area["ISO3166-2"="CH-BE"][admin_level=4]->.a;     (administrative boundaries)
  selectors  node|way|relation|nwr  [k] [!k] [k=v] [k!=v] [k~"re"] [k!~"re"] [~"re"~"re"]  (area.a) | (S,W,N,E) | .set  ->.set
  union      ( selector; selector; );
  output     out tags center;   out tags bb;   (also "out center tags", "out body")

  Same rules as Overpass: a node is in a box or area when its point is, a way or relation when any part of it is
  (a way that crosses the edge counts); `center` is the middle of the element's bounding box, `bb` its bounds; `!=`
  also matches a missing tag. A relation of relations (a route_master) has no box, so no box or area holds it.

2. Everything in a box with its geometry (`box_geom`): Overpass's
  `[bbox:S,W,N,E];(node(if:count_tags()>0); way; rel[type~"^(multipolygon|building)$"];);out body geom;`
  (build_station3d.py).

3. The OSM API's `/api/0.6/map?bbox=` (`api_map`): the nodes in a box, the ways that use them with all their nodes,
  and the relations that list any of those (and the relations that list those), as an .osm file
  (build_station_layouts.py, for stations across the border).

Which extracts: Switzerland alone by default. With `around` (`--around`) also Liechtenstein and the whole Geofabrik
regions around the border (AROUND, the same list as BORDER_REGIONS in kante/scripts/fetch-data.sh). The engine's own
copies of those (kante raw/osm/border/) are cut to the land around its stops, which keeps no route relation whole,
so these are the full regions, kept in a cache of their own and downloaded when missing or older than 30 days. Read
together, an element in several of them counts once. A relation reaching beyond all of them (a train to Vienna) keeps
only the members inside, so its centre can move; measured in December 2026 that changed no line colour
(docs/external-services.md).

Needs pyosmium and shapely (pip install osmium shapely).
Switzerland: https://download.geofabrik.de/europe/switzerland-latest.osm.pbf, found by --pbf, $OSM_PBF,
data/raw/osm/switzerland-latest.osm.pbf, the cache, or ~/.cache/station3d/ (downloaded to the cache when none is
there and `around` is asked for). The cache: $OSM_EXTRACTS, else ~/.cache/osm-extracts/.

Usage:
  python tools/osm_pbf.py [--pbf FILE]... [--around] < query.ql > answer.json                # one query
  python tools/osm_pbf.py [--pbf FILE]... [--around] --batch < queries.json > answers.json   # {"name": "query"} → {"name": [elements]}
  python tools/osm_pbf.py [--pbf FILE]... [--around] --out-dir DIR < queries.json            # the same, one DIR/name.json.gz per query
  python tools/osm_pbf.py --fetch-around                                                     # download the extracts the cache lacks
As a module: osm_pbf.query(text, pbf) → {"elements": [...]}, osm_pbf.batch({name: text}, pbf) → {name: [elements]},
osm_pbf.box_geom({name: (s, w, n, e)}, pbf) → {name: {"elements": [...]}}, osm_pbf.api_map({name: (w, s, e, n)}, dir, pbf).
`pbf` is a file, a list of files, or None (Switzerland), and `around=True` adds the regions around.
A batch reads the files once for all its queries, which is what a Switzerland-wide build wants (26 cantons × 7 queries).
"""
import json
import os
import re
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CACHE = os.environ.get('OSM_EXTRACTS') or os.path.join(os.path.expanduser('~'), '.cache', 'osm-extracts')
PBF_CANDIDATES = [
    os.environ.get('OSM_PBF', ''),
    os.path.join(ROOT, 'data', 'raw', 'osm', 'switzerland-latest.osm.pbf'),
    os.path.join(CACHE, 'switzerland-latest.osm.pbf'),
    os.path.join(os.path.expanduser('~'), '.cache', 'station3d', 'switzerland-latest.osm.pbf'),
]
GEOFABRIK = 'https://download.geofabrik.de/europe/'
# Liechtenstein and the regions around the border, as BORDER_REGIONS in kante/scripts/fetch-data.sh
AROUND = [
    'liechtenstein',
    'austria',
    'france/rhone-alpes',
    'germany/baden-wuerttemberg/freiburg-regbez',
    'france/alsace',
    'germany/baden-wuerttemberg/tuebingen-regbez',
    'italy/nord-ovest',
    'france/franche-comte',
    'germany/bayern/schwaben',
    'italy/nord-est',
    'france/lorraine',
    'germany/baden-wuerttemberg/karlsruhe-regbez',
    'luxembourg',
    'germany/baden-wuerttemberg/stuttgart-regbez',
    'france/champagne-ardenne',
    'france/bourgogne',
    'france/auvergne',
    'france/ile-de-france',
    'france/centre',
    'germany/saarland',
]
MAX_AGE_DAYS = 30
ORDER = {'node': 0, 'way': 1, 'relation': 2}
TYPE_CHAR = {'n': 'node', 'w': 'way', 'r': 'relation'}


def find_pbf(path=None):
    for p in [path] + PBF_CANDIDATES:
        if p and os.path.exists(p):
            return p
    raise SystemExit('no OSM extract: pass --pbf FILE, set OSM_PBF, or put switzerland-latest.osm.pbf in data/raw/osm/ '
                     '(https://download.geofabrik.de/europe/switzerland-latest.osm.pbf)')


def fetch(region, log=None):
    """The cached extract of a Geofabrik region ("france/alsace"), downloaded when missing or older than 30 days."""
    import urllib.request
    name = region.rsplit('/', 1)[-1]
    path = os.path.join(CACHE, f'{name}-latest.osm.pbf')
    if os.path.exists(path) and time.time() - os.path.getmtime(path) < MAX_AGE_DAYS * 86400:
        return path
    os.makedirs(CACHE, exist_ok=True)
    url = f'{GEOFABRIK}{region}-latest.osm.pbf'
    (log or (lambda m: print(m, file=sys.stderr)))(f'downloading {url}')
    tmp = path + '.part'
    try:
        req = urllib.request.Request(url, headers={'User-Agent': 'osm-pbf-builder/1.0'})
        with urllib.request.urlopen(req, timeout=600) as res, open(tmp, 'wb') as f:
            while True:
                chunk = res.read(1 << 20)
                if not chunk:
                    break
                f.write(chunk)
        os.replace(tmp, path)
    except Exception as e:
        if os.path.exists(tmp):
            os.remove(tmp)
        if os.path.exists(path):  # an old copy is better than none
            print(f'could not fetch {url} ({e}); keeping the copy of {time.ctime(os.path.getmtime(path))}', file=sys.stderr)
            return path
        raise SystemExit(f'could not fetch {url}: {e}')
    return path


def extracts(pbf=None, around=False):
    """The files to read: `pbf` (a file or a list of them) or Switzerland's, and with `around` the regions around."""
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
    out = []
    for f in files:  # the same file once
        if os.path.abspath(f) not in map(os.path.abspath, out):
            out.append(f)
    return out


def timestamp(files):
    """The extracts' replication time (the oldest, where they differ)."""
    import osmium
    stamps = []
    for f in files:
        r = osmium.io.Reader(f, osmium.osm.NOTHING)
        stamps.append(r.header().get('osmosis_replication_timestamp') or '')
        r.close()
    return min(stamps)


# ---------------------------------------------------------------- the query language

class Filter:
    """One [..] tag filter."""

    def __init__(self, key, op, value, key_regex=False):
        self.key, self.op, self.value, self.key_regex = key, op, value, key_regex
        self.rx = re.compile(value) if op in ('~', '!~') else None
        self.krx = re.compile(key) if key_regex else None

    def sig(self):
        return (self.key, self.op, self.value, self.key_regex)

    def ok(self, tags):
        if self.key_regex:
            return any(self.krx.search(k) and (self.rx.search(v) if self.rx else v == self.value) for k, v in tags.items())
        v = tags.get(self.key)
        op = self.op
        if op == 'has':
            return v is not None
        if op == 'not':
            return v is None
        if op == '=':
            return v == self.value
        if op == '!=':
            return v != self.value
        if op == '~':
            return v is not None and bool(self.rx.search(v))
        return v is None or not self.rx.search(v)  # !~

    def required_key(self):
        """A key every match must carry, for pre-filtering the file; None when there is none to name."""
        if not self.key_regex and self.op in ('has', '=', '~'):
            return self.key
        return None


def split_top(text, sep=';'):
    """Split at `sep` outside quotes and brackets."""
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
    if ''.join(cur).strip():
        out.append(''.join(cur))
    return [s.strip() for s in out if s.strip()]


def unq(s):
    s = s.strip()
    if s.startswith('"') and s.endswith('"'):
        return re.sub(r'\\(.)', r'\1', s[1:-1])
    return s


FILTER_RE = re.compile(r'''^\s*(?:(?P<kr>~)\s*(?P<key>"(?:[^"\\]|\\.)*")|(?P<neg>!)?(?P<k>"(?:[^"\\]|\\.)*"|[^=!~\s]+))\s*
                       (?:(?P<op>=|!=|~|!~)\s*(?P<val>"(?:[^"\\]|\\.)*"|.+?))?\s*$''', re.X)


def parse_filter(body):
    m = FILTER_RE.match(body)
    if not m:
        raise SystemExit(f'unsupported filter [{body}]')
    if m.group('kr'):
        if m.group('op') != '~':
            raise SystemExit(f'unsupported filter [{body}]')
        return Filter(unq(m.group('key')), '~', unq(m.group('val')), key_regex=True)
    key = unq(m.group('k'))
    if m.group('op'):
        return Filter(key, m.group('op'), unq(m.group('val')))
    return Filter(key, 'not' if m.group('neg') else 'has', None)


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
            depth, quote, i = 0, False, 0
            for i, c in enumerate(rest):
                if c == '"' and rest[i - 1] != '\\':
                    quote = not quote
                elif not quote and c == '[':
                    depth += 1
                elif not quote and c == ']':
                    depth -= 1
                    if depth == 0:
                        break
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
            source = m2.group(1)
            rest = rest[m2.end():].strip()
        else:
            raise SystemExit(f'unsupported selector part: {rest[:40]}')
    return kind, Selector(types, filters, scope, source, into)


class Program:
    """A parsed query: header bbox and a list of steps."""

    def __init__(self, text):
        text = re.sub(r'//[^\n]*', '', text)
        self.bbox = None
        m = re.match(r'^\s*((?:\[[^\]]*\]\s*)+);', text)
        if m:
            b = re.search(r'\[bbox:([^\]]*)\]', m.group(1))
            if b:
                self.bbox = tuple(float(x) for x in b.group(1).split(','))
            text = text[m.end():]
        self.steps = []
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
            if s[0] == 'sel':
                yield s[1]
            elif s[0] == 'union':
                yield from s[1]

    def area_defs(self):
        return [s[1] for s in self.steps if s[0] == 'area']


# ---------------------------------------------------------------- reading the file

def mid_lat(a, b):
    """The middle of two latitudes as Overpass prints it: it keeps a latitude as round((lat + 91) * 1e7) and
    turns that back into lat + 91 - 91, whose last digit can round the other way (47.3109176, not …177)."""
    ov = [round((x + 91.0) * 10000000) / 10000000.0 - 91.0 for x in (a, b)]
    return float(f'{(ov[0] + ov[1]) / 2:.7f}')


def bounds_of(pts):
    xs, ys = [p[0] for p in pts], [p[1] for p in pts]
    return [min(xs), min(ys), max(xs), max(ys)]


def batch(queries, pbf=None, around=False):
    import osmium
    files = extracts(pbf, around)
    t0 = time.time()

    def log(msg):
        print(f'[osm_pbf {time.time() - t0:5.1f}s] {msg}', file=sys.stderr)

    programs = {name: Program(text) for name, text in queries.items()}
    # the unique tag selectors to look for, and the keys that let the file be pre-filtered
    bases, area_keys, area_sigs = {}, set(), {}
    for prog in programs.values():
        for sel in prog.selectors():
            if sel.source is None:
                bases.setdefault(sel.base(), sel)
        for a in prog.area_defs():
            area_sigs[a.base()] = a
    keys = set()
    for sel in bases.values():
        rk = next((f.required_key() for f in sel.filters if f.required_key()), None)
        if rk is None:
            raise SystemExit('a selector needs at least one plain tag filter ([k], [k=v], [k~"re"])')
        keys.add(rk)
    for a in area_sigs.values():
        rk = next((f.required_key() for f in a.filters if f.required_key()), None)
        if rk is None:
            raise SystemExit('an area needs at least one plain tag filter')
        area_keys.add(rk)
    by_key = {}  # required key → the selectors it can match
    for sel in bases.values():
        for f in sel.filters:
            if f.required_key():
                by_key.setdefault(f.required_key(), []).append(sel)
                break
    want_rel = any('relation' in s.types for s in bases.values())
    want_nw = any(set(s.types) & {'node', 'way'} for s in bases.values())

    els = {}  # (type, id) → {tags, ...}
    matched = {b: set() for b in bases}  # base selector → {(type, id)}

    def take(o, kind):
        tags = {t.k: t.v for t in o.tags}
        hit = False
        for k in tags:
            for sel in by_key.get(k, ()):
                if kind in sel.types and sel.ok(tags):
                    matched[sel.base()].add((kind, o.id))
                    hit = True
        return tags if hit else None

    # relations (tags and members)
    members = {}  # relation id → [(type, ref)]
    # (an element in several of the files counts once: the regions overlap)
    if want_rel:
        for pbf in files:
            for r in osmium.FileProcessor(pbf, osmium.osm.RELATION).with_filter(osmium.filter.KeyFilter(*keys)):
                if r.id in members:
                    continue
                tags = take(r, 'relation')
                if tags is not None:
                    els[('relation', r.id)] = {'type': 'relation', 'id': r.id, 'tags': tags}
                    members[r.id] = [(TYPE_CHAR[m.type], m.ref) for m in r.members]
        log(f'{len(members)} relations')
    # nodes and ways with their geometry
    for pbf in files if want_nw else []:
        for o in osmium.FileProcessor(pbf, osmium.osm.NODE | osmium.osm.WAY).with_locations().with_filter(
                osmium.filter.KeyFilter(*keys)):
            kind = 'node' if o.is_node() else 'way'
            if (kind, o.id) in els:
                continue
            tags = take(o, kind)
            if tags is None:
                continue
            e = {'type': kind, 'id': o.id, 'tags': tags}
            if kind == 'node':
                if not o.location.valid():
                    continue
                e['pts'] = [(o.location.lon, o.location.lat)]
            else:
                e['pts'] = [(n.lon, n.lat) for n in o.nodes if n.location.valid()]
                if not e['pts']:
                    continue
            els[(kind, o.id)] = e
        log(f'{sum(1 for k in els if k[0] != "relation")} nodes and ways')

    # relations: the geometry of the nodes and ways they list
    if members:
        geom = relation_geometry(files, members, log)
        for rid, pts_list in geom.items():
            e = els[('relation', rid)]
            e['parts'] = pts_list
            allp = [p for part in pts_list for p in part]
            e['pts'] = allp
        for key in [k for k, e in els.items() if k[0] == 'relation' and not e.get('pts')]:
            del els[key]  # nothing of it is in the file (or only relations, as a route_master)
    for e in els.values():
        e['bounds'] = bounds_of(e['pts'])

    # areas
    areas = {}
    if area_sigs:
        import shapely
        factory = osmium.geom.WKBFactory()
        akeys = sorted(area_keys)
        seen_areas = set()
        for pbf in files:
            for a in osmium.FileProcessor(pbf).with_locations().with_areas(osmium.filter.KeyFilter(*akeys)).with_filter(
                    osmium.filter.KeyFilter(*akeys)):
                if not a.is_area() or a.id in seen_areas:
                    continue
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
        log(f'{len(areas)} of {len(area_sigs)} areas')

    # which elements are in a box or an area (a way or relation crossing the edge counts), worked out on all of
    # them at once, and once per region however many queries ask
    geoms = []
    inside = {}

    def region_members(rkey, geom):
        if rkey not in inside:
            import shapely
            if not geoms:
                keys = list(els)
                pts, lines = [], []
                for k in keys:
                    e = els[k]
                    parts = e.get('parts') if k[0] == 'relation' else [e['pts']]
                    single = [p[0] for p in parts if len(p) == 1]
                    multi = [shapely.LineString(p) for p in parts if len(p) > 1]
                    pts.append(shapely.MultiPoint(single) if single else None)
                    lines.append(shapely.MultiLineString(multi) if multi else None)
                geoms.extend([keys, pts, lines])
            keys, pts, lines = geoms
            import numpy
            shapely.prepare(geom)
            hit = shapely.intersects(geom, numpy.array(pts, dtype=object)) | shapely.intersects(geom, numpy.array(lines, dtype=object))
            inside[rkey] = {k for k, h in zip(keys, hit) if h}
            log(f'{len(inside[rkey])} of {len(keys)} elements in a {rkey[0]}')
        return inside[rkey]

    # the answers
    results = {}

    def region(scope, prog, var_areas):
        """The set of element keys inside the scope, or None for no scope."""
        if scope is None and prog.bbox is not None:
            scope = ('bbox', prog.bbox)
        if scope is None:
            return None
        if scope[0] == 'bbox':
            import shapely
            s, w, n, e = scope[1]
            return region_members(scope, shapely.box(w, s, e, n))
        sig = var_areas.get(scope[1])
        return region_members(('area', sig), areas[sig]) if sig in areas else set()

    for name, prog in programs.items():
        sets, var_areas = {}, {}
        last = []

        def select(sel):
            reg = region(sel.scope, prog, var_areas)
            if sel.source is not None:
                pool = [k for k in sets.get(sel.source, []) if k[0] in sel.types and sel.ok(els[k]['tags'])]
            else:
                pool = [k for k in matched[sel.base()] if k in els]
            return [k for k in pool if reg is None or k in reg]

        for step in prog.steps:
            if step[0] == 'area':
                var_areas[step[1].into] = step[1].base()
            elif step[0] == 'sel':
                last = sorted(set(select(step[1])), key=lambda k: (ORDER[k[0]], k[1]))
                if step[1].into:
                    sets[step[1].into] = last
            elif step[0] == 'union':
                got = set()
                for sel in step[1]:
                    got.update(select(sel))
                last = sorted(got, key=lambda k: (ORDER[k[0]], k[1]))
                if step[2]:
                    sets[step[2]] = last
            elif step[0] == 'out':
                mode = step[1]
                out = []
                for key in last:
                    e = els[key]
                    o = {'type': e['type'], 'id': e['id']}
                    b = e['bounds']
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


def relation_geometry(files, members, log):
    """relation id → [[points of one member], ...], from the nodes and ways it lists. Like Overpass, a relation
    of relations (a route_master) gets nothing from the relations it lists, so it has no box or centre."""
    import osmium
    want_ids = {ref for ms in members.values() for t, ref in ms if t != 'relation'}
    node_pts, way_pts, cut = {}, {}, {}
    for pbf in files:
        for o in osmium.FileProcessor(pbf, osmium.osm.NODE | osmium.osm.WAY).with_locations().with_filter(
                osmium.filter.IdFilter(want_ids)):
            if o.is_node():
                if o.location.valid() and o.id not in node_pts:
                    node_pts[o.id] = [(o.location.lon, o.location.lat)]
            elif o.id not in way_pts:
                pts = [(n.lon, n.lat) for n in o.nodes if n.location.valid()]
                if len(pts) == len(o.nodes):
                    way_pts[o.id] = pts
                elif pts and len(pts) > len(cut.get(o.id, ())):
                    cut[o.id] = pts  # some of its nodes missing: kept unless another file has it whole
    for wid, pts in cut.items():
        way_pts.setdefault(wid, pts)
    out = {}
    for rid, ms in members.items():
        out[rid] = [pts for t, ref in ms if t != 'relation' for pts in [(node_pts if t == 'node' else way_pts).get(ref)] if pts]
    log(f'geometry of {len(out)} relations from {len(node_pts)} nodes and {len(way_pts)} ways')
    return out


# ---------------------------------------------------------------- everything in a box

E7 = 10000000


def _box_e7(box):
    """(s, w, n, e) in degrees → the same in OSM's integer units (1e-7 degrees)."""
    return tuple(int(round(v * E7)) for v in box)


def _files_for(files, boxes, log):
    """The files whose bounds (the region's, in its header) reach one of the boxes (s, w, n, e): an element in a box
    is in the extract of the region the box lies in, which keeps its ways whole."""
    import osmium
    out = []
    for f in files:
        r = osmium.io.Reader(f, osmium.osm.NOTHING)
        b = r.header().box()
        r.close()
        if not b.valid() or any(b.bottom_left.lat <= n and b.top_right.lat >= s and b.bottom_left.lon <= e and
                                b.top_right.lon >= w for s, w, n, e in boxes):
            out.append(f)
    log('reading ' + ', '.join(os.path.basename(f) for f in out))
    return out


def _nodes_in(files, boxes, log, only_tagged=False):
    """(name → {node id}), {node id: (lon, lat, tags)}: every node in each box (s, w, n, e), edges included."""
    import osmium
    e7 = {name: _box_e7(b) for name, b in boxes.items()}
    lat0, lat1 = min(b[0] for b in e7.values()), max(b[2] for b in e7.values())
    lon0, lon1 = min(b[1] for b in e7.values()), max(b[3] for b in e7.values())
    inside, nodes = {name: set() for name in boxes}, {}
    for f in files:
        for o in osmium.FileProcessor(f, osmium.osm.NODE):
            loc = o.location
            y, x = loc.y, loc.x
            if not (lat0 <= y <= lat1 and lon0 <= x <= lon1) or o.id in nodes:
                continue
            hit = False
            for name, (s, w, n, e) in e7.items():
                if s <= y <= n and w <= x <= e:
                    inside[name].add(o.id)
                    hit = True
            if hit:
                nodes[o.id] = (loc.lon, loc.lat, {t.k: t.v for t in o.tags})
    log(f'{len(nodes)} nodes in {len(boxes)} boxes')
    return inside, nodes


def _locations(files, ids, have):
    """{node id: (lon, lat, tags)} of these nodes, added to `have`."""
    import osmium
    want = set(ids) - set(have)
    for f in files:
        if not want:
            break
        for o in osmium.FileProcessor(f, osmium.osm.NODE).with_filter(osmium.filter.IdFilter(want)):
            if o.id in want and o.location.valid():
                have[o.id] = (o.location.lon, o.location.lat, {t.k: t.v for t in o.tags})
                want.discard(o.id)
    return have


def box_geom(boxes, pbf=None, around=False):
    """{name: (s, w, n, e)} → {name: Overpass's answer to
    [bbox:s,w,n,e];(node(if:count_tags()>0); way; rel[type~"^(multipolygon|building)$"];);out body geom;}

    As Overpass: a node is in the box when its point is (edges included), a way when any of its segments touches the
    box, a relation when one of its member nodes or ways is; `out geom` gives every way and member its whole geometry
    (the box crops nothing), `bounds` the box of all of it. Nodes, then ways, then relations, each by id."""
    import osmium
    import shapely
    t0 = time.time()

    def log(msg):
        print(f'[osm_pbf {time.time() - t0:5.1f}s] {msg}', file=sys.stderr)

    files = _files_for(extracts(pbf, around), list(boxes.values()), log)
    node_in, nodes = _nodes_in(files, boxes, log)
    shapes = {name: shapely.box(w, s, e, n) for name, (s, w, n, e) in boxes.items()}
    for g in shapes.values():
        shapely.prepare(g)
    lat0, lat1 = min(b[0] for b in boxes.values()), max(b[2] for b in boxes.values())
    lon0, lon1 = min(b[1] for b in boxes.values()), max(b[3] for b in boxes.values())

    # ways: every way that touches a box, with its geometry
    way_in, ways = {name: set() for name in boxes}, {}
    for f in files:
        for o in osmium.FileProcessor(f, osmium.osm.NODE | osmium.osm.WAY).with_locations():
            if not o.is_way() or o.id in ways:
                continue
            try:
                pts = [(n.lon, n.lat) for n in o.nodes]
            except osmium.InvalidLocationError:
                continue
            xs, ys = [p[0] for p in pts], [p[1] for p in pts]
            if min(ys) > lat1 or max(ys) < lat0 or min(xs) > lon1 or max(xs) < lon0:
                continue
            line = shapely.LineString(pts) if len(pts) > 1 else shapely.Point(pts[0])
            hit = False
            for name, g in shapes.items():
                s, w, n, e = boxes[name]
                if min(ys) <= n and max(ys) >= s and min(xs) <= e and max(xs) >= w and g.intersects(line):
                    way_in[name].add(o.id)
                    hit = True
            if hit:
                ways[o.id] = {'nodes': [n.ref for n in o.nodes], 'pts': pts, 'tags': {t.k: t.v for t in o.tags}}
    log(f'{len(ways)} ways')

    # relations of a building or multipolygon with a member in a box
    rels, rel_in = {}, {name: set() for name in boxes}
    for f in files:
        for r in osmium.FileProcessor(f, osmium.osm.RELATION).with_filter(
                osmium.filter.TagFilter(('type', 'multipolygon'), ('type', 'building'))):
            if r.id in rels:
                continue
            ms = [(TYPE_CHAR[m.type], m.ref, m.role) for m in r.members]
            hit = False
            for name in boxes:
                if any((t == 'node' and ref in node_in[name]) or (t == 'way' and ref in way_in[name]) for t, ref, _ in ms):
                    rel_in[name].add(r.id)
                    hit = True
            if hit:
                rels[r.id] = {'members': ms, 'tags': {t.k: t.v for t in r.tags}}
    # the geometry of their members outside the box
    need_w = {ref for r in rels.values() for t, ref, _ in r['members'] if t == 'way'} - set(ways)
    member_ways = {}
    for f in files if need_w else []:
        for o in osmium.FileProcessor(f, osmium.osm.NODE | osmium.osm.WAY).with_locations().with_filter(
                osmium.filter.IdFilter(need_w)):
            if o.is_way() and o.id in need_w and o.id not in member_ways:
                try:
                    member_ways[o.id] = [(n.lon, n.lat) for n in o.nodes]
                except osmium.InvalidLocationError:
                    pass
    need_n = {ref for r in rels.values() for t, ref, _ in r['members'] if t == 'node'}
    _locations(files, need_n, nodes)
    log(f'{len(rels)} relations')

    def ll(p):
        return {'lat': round(p[1], 7), 'lon': round(p[0], 7)}

    def bounds(pts):
        xs, ys = [p[0] for p in pts], [p[1] for p in pts]
        return {'minlat': round(min(ys), 7), 'minlon': round(min(xs), 7), 'maxlat': round(max(ys), 7), 'maxlon': round(max(xs), 7)}

    out = {}
    for name in boxes:
        els = []
        for nid in sorted(node_in[name]):
            lon, lat, tags = nodes[nid]
            if tags:
                els.append({'type': 'node', 'id': nid, 'lat': round(lat, 7), 'lon': round(lon, 7), 'tags': tags})
        for wid in sorted(way_in[name]):
            w = ways[wid]
            e = {'type': 'way', 'id': wid, 'bounds': bounds(w['pts']), 'nodes': w['nodes'], 'geometry': [ll(p) for p in w['pts']]}
            if w['tags']:
                e['tags'] = w['tags']
            els.append(e)
        for rid in sorted(rel_in[name]):
            r = rels[rid]
            members, allp = [], []
            for t, ref, role in r['members']:
                m = {'type': t, 'ref': ref, 'role': role}
                if t == 'way':
                    pts = ways[ref]['pts'] if ref in ways else member_ways.get(ref)
                    if pts:
                        m['geometry'] = [ll(p) for p in pts]
                        allp += pts
                elif t == 'node' and ref in nodes:
                    m['lat'], m['lon'] = round(nodes[ref][1], 7), round(nodes[ref][0], 7)
                    allp.append(nodes[ref][:2])
                members.append(m)
            e = {'type': 'relation', 'id': rid}
            if allp:
                e['bounds'] = bounds(allp)
            e['members'] = members
            if r['tags']:
                e['tags'] = r['tags']
            els.append(e)
        out[name] = {'version': 0.6, 'generator': 'tools/osm_pbf.py', 'osm3s': {'timestamp_osm_base': timestamp(files)},
                     'elements': els}
        log(f'{name}: {len(els)} elements')
    return out


def api_map(boxes, out_dir, pbf=None, around=True):
    """{name: (w, s, e, n)} → out_dir/name.osm for each, what the OSM API's /api/0.6/map?bbox=w,s,e,n answers:
    the nodes in the box (edges included), every way that uses one of them, every node of those ways, the relations
    that list any of those nodes or ways, and the relations that list those relations. A relation keeps its whole
    member list, but its members outside that are not in the file, as in the API's answer."""
    import osmium
    t0 = time.time()

    def log(msg):
        print(f'[osm_pbf {time.time() - t0:5.1f}s] {msg}', file=sys.stderr)

    sbox = {name: (s, w, n, e) for name, (w, s, e, n) in boxes.items()}
    files = _files_for(extracts(pbf, around), list(sbox.values()), log)
    node_in, nodes = _nodes_in(files, sbox, log)
    in_any = set(nodes)
    way_in, ways = {name: set() for name in boxes}, {}
    for f in files:
        for o in osmium.FileProcessor(f, osmium.osm.WAY):
            if o.id in ways:
                continue
            refs = [n.ref for n in o.nodes]
            if not any(r in in_any for r in refs):
                continue
            for name in boxes:
                if any(r in node_in[name] for r in refs):
                    way_in[name].add(o.id)
            ways[o.id] = (refs, {t.k: t.v for t in o.tags})
    _locations(files, {r for refs, _ in ways.values() for r in refs}, nodes)
    log(f'{len(ways)} ways')
    all_nodes = {name: node_in[name] | {r for wid in way_in[name] for r in ways[wid][0]} for name in boxes}
    rels, rel_in = {}, {name: set() for name in boxes}
    for f in files:
        for r in osmium.FileProcessor(f, osmium.osm.RELATION):
            if r.id not in rels:
                rels[r.id] = ([(m.type, m.ref, m.role) for m in r.members], {t.k: t.v for t in r.tags})
    for name in boxes:
        hit = {rid for rid, (ms, _) in rels.items()
               if any((t == 'n' and ref in all_nodes[name]) or (t == 'w' and ref in way_in[name]) for t, ref, _ in ms)}
        hit |= {rid for rid, (ms, _) in rels.items() if any(t == 'r' and ref in hit for t, ref, _ in ms)}
        rel_in[name] = hit
    log(f'{sum(map(len, rel_in.values()))} relations')
    os.makedirs(out_dir, exist_ok=True)
    for name in boxes:
        path = os.path.join(out_dir, f'{name}.osm')
        tmp = os.path.join(out_dir, f'{name}.tmp.osm')
        if os.path.exists(tmp):
            os.remove(tmp)
        with osmium.SimpleWriter(tmp) as w:
            for nid in sorted(all_nodes[name]):
                if nid in nodes:
                    lon, lat, tags = nodes[nid]
                    w.add_node(osmium.osm.mutable.Node(id=nid, version=1, visible=True, location=(lon, lat), tags=tags))
            for wid in sorted(way_in[name]):
                refs, tags = ways[wid]
                w.add_way(osmium.osm.mutable.Way(id=wid, version=1, visible=True, nodes=refs, tags=tags))
            for rid in sorted(rel_in[name]):
                ms, tags = rels[rid]
                w.add_relation(osmium.osm.mutable.Relation(id=rid, version=1, visible=True, members=ms, tags=tags))
        os.replace(tmp, path)
    log(f'wrote {len(boxes)} files to {out_dir}')


def query(text, pbf=None, around=False):
    return {'elements': batch({'q': text}, pbf, around)['q']}


def main(argv):
    pbfs, mode, out_dir, around = [], 'one', None, False
    args = list(argv)
    while args:
        a = args.pop(0)
        if a == '--pbf':
            pbfs.append(args.pop(0))
        elif a == '--around':
            around = True
        elif a == '--fetch-around':
            mode = 'fetch'
        elif a == '--batch':
            mode = 'batch'
        elif a == '--out-dir':
            out_dir, mode = args.pop(0), 'batch'
        else:
            raise SystemExit(f'unknown argument {a}')
    pbf = pbfs[0] if len(pbfs) == 1 else pbfs or None
    if mode == 'fetch':
        print('\n'.join(extracts(pbf, True)))
        return
    text = sys.stdin.read()
    if out_dir:  # one gzipped JSON array per query, what tools/lib.mts reads back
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
