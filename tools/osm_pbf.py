#!/usr/bin/env python3
"""Answer Overpass-style queries, box geometry, and OSM API /map requests from Geofabrik .osm.pbf extracts."""

import json, os, re, sys, time
from os.path import join

HOME, ROOT = os.path.expanduser('~'), os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CACHE = os.environ.get('OSM_EXTRACTS') or join(HOME, '.cache', 'osm-extracts')
PBF_CANDIDATES = [
    os.environ.get('OSM_PBF', ''),
    join(ROOT, 'data', 'raw', 'osm', 'switzerland-latest.osm.pbf'),
    join(CACHE, 'switzerland-latest.osm.pbf'),
    join(HOME, '.cache', 'station3d', 'switzerland-latest.osm.pbf'),
]
GEOFABRIK, MAX_AGE_DAYS, E7 = 'https://download.geofabrik.de/europe/', 30, 10_000_000
AROUND = (
    'liechtenstein austria france/rhone-alpes germany/baden-wuerttemberg/freiburg-regbez france/alsace '
    'germany/baden-wuerttemberg/tuebingen-regbez italy/nord-ovest france/franche-comte germany/bayern/schwaben '
    'italy/nord-est france/lorraine germany/baden-wuerttemberg/karlsruhe-regbez luxembourg '
    'germany/baden-wuerttemberg/stuttgart-regbez france/champagne-ardenne france/bourgogne france/auvergne '
    'france/ile-de-france france/centre germany/saarland'
).split()
ORDER, TYPE_CHAR = {'node': 0, 'way': 1, 'relation': 2}, {'n': 'node', 'w': 'way', 'r': 'relation'}
FILTER_RE = re.compile(
    r'''^\s*(?:(?P<kr>~)\s*(?P<key>"(?:[^"\\]|\\.)*")|(?P<neg>!)?(?P<k>"(?:[^"\\]|\\.)*"|[^=!~\s]+))\s*
                       (?:(?P<op>=|!=|~|!~)\s*(?P<val>"(?:[^"\\]|\\.)*"|.+?))?\s*$''',
    re.X,
)
_tags = lambda o: {t.k: t.v for t in o.tags}
_ll = lambda lon, lat: {'lat': round(lat, 7), 'lon': round(lon, 7)}
_bb_dict = lambda b: {
    'minlat': round(b[1], 7),
    'minlon': round(b[0], 7),
    'maxlat': round(b[3], 7),
    'maxlon': round(b[2], 7),
}
bounds_of = lambda pts: [min(p[0] for p in pts), min(p[1] for p in pts), max(p[0] for p in pts), max(p[1] for p in pts)]
mid_lat = lambda a, b: float(f'{sum(round((x + 91.0) * E7) / float(E7) - 91.0 for x in (a, b)) / 2:.7f}')
_extent = lambda bs: (min(b[0] for b in bs), max(b[2] for b in bs), min(b[1] for b in bs), max(b[3] for b in bs))
unq = lambda s: re.sub(r'\\(.)', r'\1', s[1:-1]) if (s := s.strip()).startswith('"') and s.endswith('"') else s
timestamp = lambda files: min(_header(f).get('osmosis_replication_timestamp') or '' for f in files)
query = lambda text, pbf=None, around=False: {'elements': batch({'q': text}, pbf, around)['q']}


def find_pbf(path=None):
    if p := next((p for p in (path, *PBF_CANDIDATES) if p and os.path.exists(p)), None):
        return p
    raise SystemExit('no OSM extract: pass --pbf FILE, set OSM_PBF, or put switzerland-latest.osm.pbf in data/raw/osm/')


def fetch(region, log=None):
    import urllib.request

    path = join(CACHE, f'{region.rsplit("/", 1)[-1]}-latest.osm.pbf')
    if os.path.exists(path) and time.time() - os.path.getmtime(path) < MAX_AGE_DAYS * 86400:
        return path
    os.makedirs(CACHE, exist_ok=True)
    url, tmp = f'{GEOFABRIK}{region}-latest.osm.pbf', path + '.part'
    (log or (lambda m: print(m, file=sys.stderr)))(f'downloading {url}')
    try:
        with (
            urllib.request.urlopen(
                urllib.request.Request(url, headers={'User-Agent': 'osm-pbf-builder/1.0'}), timeout=600
            ) as res,
            open(tmp, 'wb') as f,
        ):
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
    files = (
        list(pbf)
        if isinstance(pbf, (list, tuple)) and pbf
        else [p]
        if (
            p := next(
                (x for x in (pbf if isinstance(pbf, str) else None, *PBF_CANDIDATES) if x and os.path.exists(x)), None
            )
        )
        else [fetch('switzerland')]
        if around
        else [find_pbf()]
    )
    return list(dict.fromkeys(os.path.abspath(f) for f in files + ([fetch(r) for r in AROUND] if around else [])))


def _header(f):
    import osmium

    with osmium.io.Reader(f, osmium.osm.NOTHING) as r:
        return r.header()


def _logger():
    t0 = time.time()
    return lambda msg: print(f'[osm_pbf {time.time() - t0:5.1f}s] {msg}', file=sys.stderr)


def _scan(files, types=None, locs=False, filt=None, areas=None):
    import osmium

    for f in files:
        p = osmium.FileProcessor(f) if types is None else osmium.FileProcessor(f, types)
        if locs:
            p = p.with_locations()
        if areas is not None:
            p = p.with_areas(areas)
        if filt is not None:
            p = p.with_filter(filt)
        yield from p


def _req_key(sel, label):
    if (rk := next((f.key for f in sel.filters if not f.key_regex and f.op in ('has', '=', '~')), None)) is None:
        raise SystemExit(f'{label} needs at least one plain tag filter')
    return rk


class Filter:
    def __init__(self, key, op, value, key_regex=False):
        self.key, self.op, self.value, self.key_regex = key, op, value, key_regex
        self.rx, self.krx = re.compile(value) if op in ('~', '!~') else None, re.compile(key) if key_regex else None

    def ok(self, tags):
        if self.key_regex:
            return any(
                self.krx.search(k) and (self.rx.search(v) if self.rx else v == self.value) for k, v in tags.items()
            )
        v, op = tags.get(self.key), self.op
        return (
            v is not None
            if op == 'has'
            else v is None
            if op == 'not'
            else v == self.value
            if op == '='
            else v != self.value
            if op == '!='
            else (v is not None and bool(self.rx.search(v)))
            if op == '~'
            else (v is None or not self.rx.search(v))
        )


class Selector:
    def __init__(self, types, filters, scope, source, into):
        self.types, self.filters, self.scope, self.source, self.into = types, filters, scope, source, into

    def base(self):
        return (self.types, tuple((f.key, f.op, f.value, f.key_regex) for f in self.filters))

    def ok(self, tags):
        return all(f.ok(tags) for f in self.filters)


def split_top(text, sep=';'):
    out, d, q, start, i = [], 0, False, 0, 0
    while i < len(text):
        c = text[i]
        if q:
            i, q = i + (c == '\\'), q and c != '"'
        elif c == sep and d == 0:
            out.append(text[start:i])
            start = i + 1
        else:
            q, d = c == '"', d + (c in '([') - (c in ')]')
        i += 1
    return [s.strip() for s in out + [text[start:]] if s.strip()]


def parse_filter(body):
    if not (m := FILTER_RE.match(body)) or (m.group('kr') and m.group('op') != '~'):
        raise SystemExit(f'unsupported filter [{body}]')
    if m.group('kr'):
        return Filter(unq(m.group('key')), '~', unq(m.group('val')), key_regex=True)
    return Filter(
        unq(m.group('k')),
        m.group('op') or ('not' if m.group('neg') else 'has'),
        unq(m.group('val')) if m.group('op') else None,
    )


def parse_selector(text):
    if not (m := re.match(r'^(nwr|node|way|relation|rel|area)\b', text)):
        raise SystemExit(f'unsupported statement: {text[:60]}')
    kind = m.group(1)
    types = ('node', 'way', 'relation') if kind == 'nwr' else ('relation',) if kind == 'rel' else (kind,)
    rest, filters, scope, source, into = text[m.end() :].strip(), [], None, None, None
    while rest:
        if rest[0] == '[':
            d = q = 0
            for i, c in enumerate(rest):
                q = not q if c == '"' and rest[i - 1] != '\\' else q
                d += (1 if c == '[' else -1) if not q and c in '[]' else 0
                if d == 0:
                    break
            filters.append(parse_filter(rest[1:i]))
            rest = rest[i + 1 :].strip()
        elif m2 := re.match(r'\(\s*(?:area\.(\w+)|(-?[\d.]+(?:,\s*-?[\d.]+){3}))\s*\)', rest):
            scope = ('area', m2.group(1)) if m2.group(1) else ('bbox', tuple(float(x) for x in m2.group(2).split(',')))
            rest = rest[m2.end() :].strip()
        elif m2 := re.match(r'->\s*\.(\w+)$', rest):
            into, rest = m2.group(1), ''
        elif m2 := re.match(r'\.(\w+)', rest):
            source, rest = m2.group(1), rest[m2.end() :].strip()
        else:
            raise SystemExit(f'unsupported selector part: {rest[:40]}')
    return kind, Selector(types, filters, scope, source, into)


class Program:
    def __init__(self, text):
        text, self.bbox, self.steps = re.sub(r'//[^\n]*', '', text), None, []
        if m := re.match(r'^\s*((?:\[[^\]]*\]\s*)+);', text):
            self.bbox = (
                tuple(float(x) for x in b.group(1).split(','))
                if (b := re.search(r'\[bbox:([^\]]*)\]', m.group(1)))
                else None
            )
            text = text[m.end() :]
        for st in split_top(text):
            if st.startswith('out'):
                if 'geom' in (words := st.split()[1:]):
                    raise SystemExit('"out geom" is not supported')
                self.steps.append(('out', 'bb' if 'bb' in words else 'center' if 'center' in words else None))
            elif st.startswith('('):
                end = st.rindex(')')
                self.steps.append(
                    (
                        'union',
                        [parse_selector(s)[1] for s in split_top(st[1:end])],
                        into.group(1) if (into := re.match(r'^\s*->\s*\.(\w+)$', st[end + 1 :])) else None,
                    )
                )
            else:
                kind, sel = parse_selector(st)
                self.steps.append(('area' if kind == 'area' else 'sel', sel))


def relation_geometry(files, members, log):
    import osmium

    want = {ref for ms in members.values() for t, ref in ms if t != 'relation'}
    npts, wpts, cut = {}, {}, {}
    for o in _scan(files, osmium.osm.NODE | osmium.osm.WAY, True, osmium.filter.IdFilter(want)):
        if o.is_node():
            if o.location.valid():
                npts.setdefault(o.id, [(o.location.lon, o.location.lat)])
        elif o.id not in wpts and (pts := [(n.lon, n.lat) for n in o.nodes if n.location.valid()]):
            if len(pts) == len(o.nodes):
                wpts[o.id] = pts
            elif len(pts) > len(cut.get(o.id, ())):
                cut[o.id] = pts
    wpts = {**cut, **wpts}
    out = {
        rid: [pts for t, ref in ms if t != 'relation' and (pts := (npts if t == 'node' else wpts).get(ref))]
        for rid, ms in members.items()
    }
    log(f'geometry of {len(out)} relations from {len(npts)} nodes and {len(wpts)} ways')
    return out


def batch(queries, pbf=None, around=False):
    import osmium

    files, log, programs = extracts(pbf, around), _logger(), {name: Program(text) for name, text in queries.items()}
    bases = {
        sel.base(): sel
        for prog in programs.values()
        for s in prog.steps
        for sel in ((s[1],) if s[0] == 'sel' else s[1] if s[0] == 'union' else ())
        if sel.source is None
    }
    area_sigs = {s[1].base(): s[1] for prog in programs.values() for s in prog.steps if s[0] == 'area'}
    by_key = {}
    for sel in bases.values():
        by_key.setdefault(_req_key(sel, 'selector'), []).append(sel)
    els, matched, members, kf = {}, {b: set() for b in bases}, {}, osmium.filter.KeyFilter(*by_key)

    def take(o, kind):
        tags = _tags(o)
        hits = [sel.base() for k in tags for sel in by_key.get(k, ()) if kind in sel.types and sel.ok(tags)]
        for b in hits:
            matched[b].add((kind, o.id))
        return tags if hits else None

    if any('relation' in s.types for s in bases.values()):
        for r in _scan(files, osmium.osm.RELATION, filt=kf):
            if r.id not in members and (tags := take(r, 'relation')) is not None:
                els[('relation', r.id)] = {'type': 'relation', 'id': r.id, 'tags': tags}
                members[r.id] = [(TYPE_CHAR[m.type], m.ref) for m in r.members]
        log(f'{len(members)} relations')
    if any(set(s.types) & {'node', 'way'} for s in bases.values()):
        for o in _scan(files, osmium.osm.NODE | osmium.osm.WAY, True, kf):
            kind = 'node' if o.is_node() else 'way'
            if (kind, o.id) not in els and (tags := take(o, kind)) is not None:
                pts = (
                    ([(o.location.lon, o.location.lat)] if o.location.valid() else [])
                    if kind == 'node'
                    else [(n.lon, n.lat) for n in o.nodes if n.location.valid()]
                )
                if pts:
                    els[(kind, o.id)] = {'type': kind, 'id': o.id, 'tags': tags, 'pts': pts}
        log(f'{sum(1 for k in els if k[0] != "relation")} nodes and ways')
    if members:
        for rid, pts_list in relation_geometry(files, members, log).items():
            if pts_list:
                els[('relation', rid)].update(parts=pts_list, pts=[p for part in pts_list for p in part])
            else:
                del els[('relation', rid)]
    for e in els.values():
        e['bounds'] = bounds_of(e['pts'])
    areas = {}
    if area_sigs:
        import shapely

        factory, akf, seen = (
            osmium.geom.WKBFactory(),
            osmium.filter.KeyFilter(*sorted({_req_key(a, 'area') for a in area_sigs.values()})),
            set(),
        )
        for a in _scan(files, locs=True, filt=akf, areas=akf):
            if (
                a.is_area()
                and a.id not in seen
                and (hits := [sig for sig, sel in area_sigs.items() if sel.ok(_tags(a))])
            ):
                try:
                    poly = shapely.from_wkb(factory.create_multipolygon(a))
                    seen.add(a.id)
                    for sig in hits:
                        areas.setdefault(sig, []).append(poly)
                except RuntimeError:
                    pass
        areas = {sig: shapely.union_all(gs) for sig, gs in areas.items()}
    geoms, inside = [], {}

    def region_members(rkey, geom):
        if rkey not in inside:
            import numpy, shapely

            if not geoms:
                klist = list(els)
                ps_all = [els[k].get('parts') if k[0] == 'relation' else [els[k]['pts']] for k in klist]
                pts = [shapely.MultiPoint(s) if (s := [p[0] for p in ps if len(p) == 1]) else None for ps in ps_all]
                lines = [
                    shapely.MultiLineString(m) if (m := [shapely.LineString(p) for p in ps if len(p) > 1]) else None
                    for ps in ps_all
                ]
                geoms.extend([klist, numpy.array(pts, dtype=object), numpy.array(lines, dtype=object)])
            shapely.prepare(geom)
            inside[rkey] = {
                k
                for k, h in zip(geoms[0], shapely.intersects(geom, geoms[1]) | shapely.intersects(geom, geoms[2]))
                if h
            }
        return inside[rkey]

    results = {name: [] for name in programs}
    for name, prog in programs.items():
        sets, var_areas, last = {}, {}, []

        def select(sel):
            scope, reg = sel.scope or (('bbox', prog.bbox) if prog.bbox is not None else None), None
            if scope and scope[0] == 'bbox':
                import shapely

                reg = region_members(scope, shapely.box(scope[1][1], scope[1][0], scope[1][3], scope[1][2]))
            elif scope:
                reg = region_members(('area', sig), areas[sig]) if (sig := var_areas.get(scope[1])) in areas else set()
            pool = (
                [k for k in sets.get(sel.source, []) if k[0] in sel.types and sel.ok(els[k]['tags'])]
                if sel.source is not None
                else [k for k in matched[sel.base()] if k in els]
            )
            return [k for k in pool if reg is None or k in reg]

        for step in prog.steps:
            if step[0] == 'area':
                var_areas[step[1].into] = step[1].base()
            elif step[0] in ('sel', 'union'):
                sels, into = (step[1], step[2]) if step[0] == 'union' else ([step[1]], step[1].into)
                last = sorted({k for s in sels for k in select(s)}, key=lambda k: (ORDER[k[0]], k[1]))
                if into:
                    sets[into] = last
            elif step[0] == 'out':
                results[name] = [
                    {
                        'type': e['type'],
                        'id': e['id'],
                        **(
                            _ll(b[0], b[1])
                            if e['type'] == 'node'
                            else {'bounds': _bb_dict(b)}
                            if step[1] == 'bb'
                            else {'center': {'lat': mid_lat(b[1], b[3]), 'lon': round((b[0] + b[2]) / 2, 7)}}
                        ),
                        'tags': e['tags'],
                    }
                    for key in last
                    for e, b in ((els[key], els[key]['bounds']),)
                ]
    log(f'answered {len(results)} queries')
    return results


def _files_for(files, boxes, log):
    out = [
        f
        for f in files
        if not (b := _header(f).box()).valid()
        or any(
            b.bottom_left.lat <= n and b.top_right.lat >= s and b.bottom_left.lon <= e and b.top_right.lon >= w
            for s, w, n, e in boxes
        )
    ]
    log('reading ' + ', '.join(os.path.basename(f) for f in out))
    return out


def _nodes_in(files, boxes, log):
    import osmium

    e7 = {name: tuple(int(round(v * E7)) for v in b) for name, b in boxes.items()}
    lat0, lat1, lon0, lon1 = _extent(e7.values())
    inside, nodes = {name: set() for name in boxes}, {}
    for o in _scan(files, osmium.osm.NODE):
        loc = o.location
        if lat0 <= loc.y <= lat1 and lon0 <= loc.x <= lon1 and o.id not in nodes:
            if hits := [name for name, (s, w, n, e) in e7.items() if s <= loc.y <= n and w <= loc.x <= e]:
                for name in hits:
                    inside[name].add(o.id)
                nodes[o.id] = (loc.lon, loc.lat, _tags(o))
    log(f'{len(nodes)} nodes in {len(boxes)} boxes')
    return inside, nodes


def _locations(files, ids, have):
    import osmium

    want = set(ids) - set(have)
    for f in files:
        if not want:
            break
        for o in _scan([f], osmium.osm.NODE, filt=osmium.filter.IdFilter(want)):
            if o.id in want and o.location.valid():
                have[o.id] = (o.location.lon, o.location.lat, _tags(o))
                want.discard(o.id)
    return have


def box_geom(boxes, pbf=None, around=False):
    import osmium, shapely

    log = _logger()
    files = _files_for(extracts(pbf, around), list(boxes.values()), log)
    node_in, nodes = _nodes_in(files, boxes, log)
    shapes = {name: shapely.box(w, s, e, n) for name, (s, w, n, e) in boxes.items()}
    for g in shapes.values():
        shapely.prepare(g)
    lat0, lat1, lon0, lon1 = _extent(boxes.values())

    def way_pts(o):
        try:
            return [(n.lon, n.lat) for n in o.nodes]
        except osmium.InvalidLocationError:
            return None

    way_in, ways = {name: set() for name in boxes}, {}
    for o in _scan(files, osmium.osm.NODE | osmium.osm.WAY, True):
        if not o.is_way() or o.id in ways or not (pts := way_pts(o)):
            continue
        x0, y0, x1, y1 = bounds_of(pts)
        if (
            y0 > lat1
            or y1 < lat0
            or x0 > lon1
            or x1 < lon0
            or not (
                cand := [name for name, (s, w, n, e) in boxes.items() if y0 <= n and y1 >= s and x0 <= e and x1 >= w]
            )
        ):
            continue
        line = shapely.LineString(pts) if len(pts) > 1 else shapely.Point(pts[0])
        if hits := [name for name in cand if shapes[name].intersects(line)]:
            for name in hits:
                way_in[name].add(o.id)
            ways[o.id] = {'nodes': [n.ref for n in o.nodes], 'pts': pts, 'tags': _tags(o)}
    log(f'{len(ways)} ways')
    rels, rel_in = {}, {name: set() for name in boxes}
    for r in _scan(
        files, osmium.osm.RELATION, filt=osmium.filter.TagFilter(('type', 'multipolygon'), ('type', 'building'))
    ):
        if r.id not in rels and (ms := [(TYPE_CHAR[m.type], m.ref, m.role) for m in r.members]):
            if hits := [
                name
                for name in boxes
                if any(
                    (t == 'node' and ref in node_in[name]) or (t == 'way' and ref in way_in[name]) for t, ref, _ in ms
                )
            ]:
                for name in hits:
                    rel_in[name].add(r.id)
                rels[r.id] = {'members': ms, 'tags': _tags(r)}
    need_w, member_ways = {ref for r in rels.values() for t, ref, _ in r['members'] if t == 'way'} - set(ways), {}
    for o in _scan(files if need_w else (), osmium.osm.NODE | osmium.osm.WAY, True, osmium.filter.IdFilter(need_w)):
        if o.is_way() and o.id in need_w and o.id not in member_ways and (pts := way_pts(o)):
            member_ways[o.id] = pts
    _locations(files, {ref for r in rels.values() for t, ref, _ in r['members'] if t == 'node'}, nodes)
    ts, out = timestamp(files), {}
    for name in boxes:
        els = [
            {'type': 'node', 'id': nid, **_ll(*nodes[nid][:2]), 'tags': nodes[nid][2]}
            for nid in sorted(node_in[name])
            if nodes[nid][2]
        ]
        els += [
            {
                'type': 'way',
                'id': wid,
                'bounds': _bb_dict(bounds_of(w['pts'])),
                'nodes': w['nodes'],
                'geometry': [_ll(*p) for p in w['pts']],
                **({'tags': w['tags']} if w['tags'] else {}),
            }
            for wid in sorted(way_in[name])
            for w in (ways[wid],)
        ]
        for rid in sorted(rel_in[name]):
            r, ms, allp = rels[rid], [], []
            for t, ref, role in r['members']:
                m = {'type': t, 'ref': ref, 'role': role}
                if t == 'way' and (pts := ways[ref]['pts'] if ref in ways else member_ways.get(ref)):
                    m['geometry'] = [_ll(*p) for p in pts]
                    allp += pts
                elif t == 'node' and ref in nodes:
                    m.update(_ll(*nodes[ref][:2]))
                    allp.append(nodes[ref][:2])
                ms.append(m)
            els.append(
                {
                    'type': 'relation',
                    'id': rid,
                    **({'bounds': _bb_dict(bounds_of(allp))} if allp else {}),
                    'members': ms,
                    **({'tags': r['tags']} if r['tags'] else {}),
                }
            )
        out[name] = {
            'version': 0.6,
            'generator': 'tools/osm_pbf.py',
            'osm3s': {'timestamp_osm_base': ts},
            'elements': els,
        }
    return out


def api_map(boxes, out_dir, pbf=None, around=True):
    import osmium

    log, sbox = _logger(), {name: (s, w, n, e) for name, (w, s, e, n) in boxes.items()}
    files = _files_for(extracts(pbf, around), list(sbox.values()), log)
    node_in, nodes = _nodes_in(files, sbox, log)
    in_any, way_in, ways = set(nodes), {name: set() for name in boxes}, {}
    for o in _scan(files, osmium.osm.WAY):
        if o.id not in ways and (refs := [n.ref for n in o.nodes]) and any(r in in_any for r in refs):
            for name in boxes:
                if any(r in node_in[name] for r in refs):
                    way_in[name].add(o.id)
            ways[o.id] = (refs, _tags(o))
    _locations(files, {r for refs, _ in ways.values() for r in refs}, nodes)
    all_nodes, rels = {name: node_in[name] | {r for wid in way_in[name] for r in ways[wid][0]} for name in boxes}, {}
    for r in _scan(files, osmium.osm.RELATION):
        rels.setdefault(r.id, ([(m.type, m.ref, m.role) for m in r.members], _tags(r)))
    os.makedirs(out_dir, exist_ok=True)
    M = osmium.osm.mutable
    for name in boxes:
        an, wi = all_nodes[name], way_in[name]
        hit = {
            rid
            for rid, (ms, _) in rels.items()
            if any((t == 'n' and ref in an) or (t == 'w' and ref in wi) for t, ref, _ in ms)
        }
        ri = hit | {rid for rid, (ms, _) in rels.items() if any(t == 'r' and ref in hit for t, ref, _ in ms)}
        path, tmp = join(out_dir, f'{name}.osm'), join(out_dir, f'{name}.tmp.osm')
        if os.path.exists(tmp):
            os.remove(tmp)
        with osmium.SimpleWriter(tmp) as w:
            for nid in sorted(an & nodes.keys()):
                w.add_node(M.Node(id=nid, version=1, visible=True, location=nodes[nid][:2], tags=nodes[nid][2]))
            for wid in sorted(wi):
                w.add_way(M.Way(id=wid, version=1, visible=True, nodes=ways[wid][0], tags=ways[wid][1]))
            for rid in sorted(ri):
                w.add_relation(M.Relation(id=rid, version=1, visible=True, members=rels[rid][0], tags=rels[rid][1]))
        os.replace(tmp, path)
    log(f'wrote {len(boxes)} files to {out_dir}')


def main(argv):
    import argparse

    ap = argparse.ArgumentParser(description='Answer Overpass-style queries from .osm.pbf extracts.')
    ap.add_argument('--pbf', action='append', default=[])
    for k in ('--around', '--fetch-around', '--batch'):
        ap.add_argument(k, action='store_true')
    ap.add_argument('--out-dir')
    a = ap.parse_args(argv)
    pbf = a.pbf[0] if len(a.pbf) == 1 else a.pbf or None
    if a.fetch_around:
        return print('\n'.join(extracts(pbf, True)))
    text = sys.stdin.read()
    if a.out_dir:
        import gzip

        os.makedirs(a.out_dir, exist_ok=True)
        for name, els in batch(json.loads(text), pbf, a.around).items():
            with gzip.open(join(a.out_dir, name + '.json.gz'), 'wt', encoding='utf-8', compresslevel=6) as f:
                json.dump(els, f, ensure_ascii=False, separators=(',', ':'))
        return
    sys.stdout.reconfigure(encoding='utf-8')
    json.dump(
        batch(json.loads(text), pbf, a.around) if a.batch else query(text, pbf, a.around),
        sys.stdout,
        ensure_ascii=False,
        separators=(',', ':'),
    )


if __name__ == '__main__':
    main(sys.argv[1:])
