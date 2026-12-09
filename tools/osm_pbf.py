#!/usr/bin/env python3
"""Answer an Overpass query from a Geofabrik extract (.osm.pbf), so the data builds need no Overpass server.

One shared adapter for the build tools (tools/lib.mts, build_platforms.py, build-line-colors.mts,
build_stop_images.py). It reads the small part of Overpass QL those tools use and answers in Overpass's JSON:

  header     [out:json][timeout:N][bbox:S,W,N,E];     (only bbox counts)
  areas      area["ISO3166-2"="CH-BE"][admin_level=4]->.a;     (administrative boundaries)
  selectors  node|way|relation|nwr  [k] [!k] [k=v] [k!=v] [k~"re"] [k!~"re"] [~"re"~"re"]  (area.a) | (S,W,N,E) | .set  ->.set
  union      ( selector; selector; );
  output     out tags center;   out tags bb;   (also "out center tags", "out body")

Same rules as Overpass: a node is in a box or area when its point is, a way or relation when any part of it is
(a way that crosses the edge counts); `center` is the middle of the element's bounding box, `bb` its bounds; `!=`
also matches a missing tag. A relation of relations (a route_master) has no box, so no box or area holds it.
`out geom` and `around` are not supported (build_station3d.py still uses Overpass for those).

The extract stops at the border: what lies beyond it is not here, and a relation across it keeps only the members
inside, so its centre moves. Measured against Overpass in December 2026 that cost 8 of 1,810 line colours, which is
why build-line-colors.mts asks Overpass unless given --pbf; the other builds lost nothing (docs/external-services.md).

Needs pyosmium and shapely (pip install osmium shapely).
Input: https://download.geofabrik.de/europe/switzerland-latest.osm.pbf, found by --pbf, $OSM_PBF,
data/raw/osm/switzerland-latest.osm.pbf, or ~/.cache/station3d/ (where build_station3d.py keeps it).

Usage:
  python tools/osm_pbf.py [--pbf FILE] < query.ql > answer.json                      # one query, Overpass's answer
  python tools/osm_pbf.py [--pbf FILE] --batch < queries.json > answers.json         # {"name": "query"} → {"name": [elements]}
  python tools/osm_pbf.py [--pbf FILE] --out-dir DIR < queries.json                  # the same, one DIR/name.json.gz per query
As a module: osm_pbf.query(text, pbf) → {"elements": [...]}, osm_pbf.batch({name: text}, pbf) → {name: [elements]}.
A batch reads the file once for all its queries, which is what a Switzerland-wide build wants (26 cantons × 7 queries).
"""
import json
import os
import re
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PBF_CANDIDATES = [
    os.environ.get('OSM_PBF', ''),
    os.path.join(ROOT, 'data', 'raw', 'osm', 'switzerland-latest.osm.pbf'),
    os.path.join(os.path.expanduser('~'), '.cache', 'station3d', 'switzerland-latest.osm.pbf'),
]
ORDER = {'node': 0, 'way': 1, 'relation': 2}
TYPE_CHAR = {'n': 'node', 'w': 'way', 'r': 'relation'}


def find_pbf(path=None):
    for p in [path] + PBF_CANDIDATES:
        if p and os.path.exists(p):
            return p
    raise SystemExit('no OSM extract: pass --pbf FILE, set OSM_PBF, or put switzerland-latest.osm.pbf in data/raw/osm/ '
                     '(https://download.geofabrik.de/europe/switzerland-latest.osm.pbf)')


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

def bounds_of(pts):
    xs, ys = [p[0] for p in pts], [p[1] for p in pts]
    return [min(xs), min(ys), max(xs), max(ys)]


def batch(queries, pbf=None):
    import osmium
    pbf = find_pbf(pbf)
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
    if want_rel:
        for r in osmium.FileProcessor(pbf, osmium.osm.RELATION).with_filter(osmium.filter.KeyFilter(*keys)):
            tags = take(r, 'relation')
            if tags is not None:
                els[('relation', r.id)] = {'type': 'relation', 'id': r.id, 'tags': tags}
                members[r.id] = [(TYPE_CHAR[m.type], m.ref) for m in r.members]
        log(f'{len(members)} relations')
    # nodes and ways with their geometry
    for o in osmium.FileProcessor(pbf, osmium.osm.NODE | osmium.osm.WAY).with_locations().with_filter(
            osmium.filter.KeyFilter(*keys)):
        kind = 'node' if o.is_node() else 'way'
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
        geom = relation_geometry(pbf, members, log)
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
        for a in osmium.FileProcessor(pbf).with_locations().with_areas(osmium.filter.KeyFilter(*akeys)).with_filter(
                osmium.filter.KeyFilter(*akeys)):
            if not a.is_area():
                continue
            tags = {t.k: t.v for t in a.tags}
            for sig, sel in area_sigs.items():
                if sel.ok(tags):
                    try:
                        g = shapely.from_wkb(factory.create_multipolygon(a))
                    except RuntimeError:
                        continue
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
                        o['center'] = {'lat': round((b[1] + b[3]) / 2, 7), 'lon': round((b[0] + b[2]) / 2, 7)}
                    o['tags'] = e['tags']
                    out.append(o)
                results[name] = out
        results.setdefault(name, [])
    log(f'answered {len(results)} queries')
    return results


def relation_geometry(pbf, members, log):
    """relation id → [[points of one member], ...], from the nodes and ways it lists. Like Overpass, a relation
    of relations (a route_master) gets nothing from the relations it lists, so it has no box or centre."""
    import osmium
    want_ids = {ref for ms in members.values() for t, ref in ms if t != 'relation'}
    node_pts, way_pts = {}, {}
    for o in osmium.FileProcessor(pbf, osmium.osm.NODE | osmium.osm.WAY).with_locations().with_filter(
            osmium.filter.IdFilter(want_ids)):
        if o.is_node():
            if o.location.valid():
                node_pts[o.id] = [(o.location.lon, o.location.lat)]
        else:
            way_pts[o.id] = [(n.lon, n.lat) for n in o.nodes if n.location.valid()]
    out = {}
    for rid, ms in members.items():
        out[rid] = [pts for t, ref in ms if t != 'relation' for pts in [(node_pts if t == 'node' else way_pts).get(ref)] if pts]
    log(f'geometry of {len(out)} relations from {len(node_pts)} nodes and {len(way_pts)} ways')
    return out


def query(text, pbf=None):
    return {'elements': batch({'q': text}, pbf)['q']}


def main(argv):
    pbf, mode, out_dir = None, 'one', None
    args = list(argv)
    while args:
        a = args.pop(0)
        if a == '--pbf':
            pbf = args.pop(0)
        elif a == '--batch':
            mode = 'batch'
        elif a == '--out-dir':
            out_dir, mode = args.pop(0), 'batch'
        else:
            raise SystemExit(f'unknown argument {a}')
    text = sys.stdin.read()
    if out_dir:  # one gzipped JSON array per query, what tools/lib.mts reads back
        import gzip
        os.makedirs(out_dir, exist_ok=True)
        for name, els in batch(json.loads(text), pbf).items():
            with gzip.open(os.path.join(out_dir, name + '.json.gz'), 'wt', encoding='utf-8', compresslevel=6) as f:
                json.dump(els, f, ensure_ascii=False, separators=(',', ':'))
        return
    out = batch(json.loads(text), pbf) if mode == 'batch' else query(text, pbf)
    sys.stdout.reconfigure(encoding='utf-8')
    json.dump(out, sys.stdout, ensure_ascii=False, separators=(',', ':'))


if __name__ == '__main__':
    main(sys.argv[1:])
