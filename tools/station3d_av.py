#!/usr/bin/env python3
"""Cadastral survey (Amtliche Vermessung, AV) and SBB open-data layers for station3d models.
Usage: python tools/station3d_av.py <key|all> [--platforms] [--refetch] | --sbb <key> [--refresh] [--out DIR]
"""

import argparse, json, math, os, sys, time, urllib.parse
from collections import defaultdict
from shapely.geometry import LineString, Point, Polygon
from shapely.ops import unary_union

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from tool_lib import ROOT, atomic_write, http_get, lines_of, local_proj, polys_of, read_js, rnd2 as rnd, write_js

OUT_DIR, DATA_DIR = os.path.join(ROOT, 'data/stations3d'), os.path.join(ROOT, 'tools', 'station3d_data')
WFS = 'https://geodienste.ch/db/av_0/deu'
SBB_API = 'https://data.sbb.ch/api/explore/v2.1/catalog/datasets/{}/exports/json'
SBB_BEHIG = 'https://data.sbb.ch/api/explore/v2.1/catalog/datasets/21196_behig-haltekantepunkt/exports/json?where='
_CANTON_STATIONS = {
    'ZH': (
        'zurich winterthur oerlikon stadelhofen hardbruecke enge wiedikon wipkingen tiefenbrunnen stettbach altstetten flughafen wollishofen selnau '
        'affoltern seebach leimbach saalsporthalle brunau wetzikon uster dietikon waedenswil thalwil effretikon buelach wallisellen rueti schwerzenbach '
        'horgen oberglatt affoltern-albis bassersdorf pfaeffikon dietlikon duebendorf meilen staefa kloten richterswil maennedorf naenikon ruemlang '
        'uetikon birmensdorf kilchberg herrliberg erlenbach oberwinterthur bonstetten dielsdorf fehraltorf rueschlikon andelfingen buchs-daellikon '
        'winterthur-seen horgen-oberdorf hedingen urdorf illnau opfikon eglisau niederhasli uerikon urdorf-weihermatt elgg marthalen rafz zollikon '
        'huentwangen-wil kuesnacht-goldbach henggart niederglatt otelfingen seuzach knonau steinmaur winkel-am-zuerichsee winterthur-wallrueti '
        'glattfelden winterthur-hegi samstagern feldbach au-zh sennhof-kyburg wiesendangen niederweningen-dorf rikon dachsen burghalden kemptthal '
        'aathal otelfingen-golfpark winterthur-toess raeterschen raemismuehle-zell stammheim schottikon tann-duernten reutlingen langwiesen saland '
        'grueenfeld adliswil langnau-gattikon sood-oberleimbach wildpark-hoefli sihlau'
    ),
    'BE': (
        'bern wankdorf europaplatz bruennen buempliz-nord zollikofen biel thun spiez burgdorf interlaken-ost langenthal lyss interlaken-west '
        'lauterbrunnen ostermundigen muensingen herzogenbuchsee konolfingen frutigen zweisimmen belp worblaufen niederbipp ins'
    ),
    'AG': 'baden zofingen wettingen aarau brugg lenzburg rheinfelden wohlen-ag turgi moehlin aarburg-oftringen wildegg frick muri-ag stein-saeckingen',
    'BL': 'liestal muttenz pratteln sissach laufen gelterkinden',
    'BS': 'basel basel-bad basel-dreispitz',
    'FR': 'fribourg romont kerzers murten',
    'GE': 'geneve lancy-pont-rouge',
    'SO': 'solothurn olten dornach-arlesheim grenchen-sued grenchen-nord oensingen',
    'SZ': 'pfaeffikon-sz arth-goldau schwyz lachen-sz',
    'TG': 'frauenfeld weinfelden romanshorn kreuzlingen amriswil arbon',
    'TI': 'bellinzona locarno mendrisio chiasso lugano biasca',
    'UR': 'altdorf-ur erstfeld goeschenen andermatt',
    'VS': 'martigny sierre visp st-maurice',
    'ZG': 'zug rotkreuz baar cham',
    'SH': 'schaffhausen stein-am-rhein',
    'AI': 'appenzell',
    'GL': 'glarus',
}
CANTON = {st: c for c, sts in _CANTON_STATIONS.items() for st in sts.split()}
CREDIT = {
    **{
        k: f'Amtliche Vermessung Kanton {v}'
        for k, v in (
            ('AG', 'Aargau'),
            ('AI', 'Appenzell Innerrhoden'),
            ('AR', 'Appenzell Ausserrhoden'),
            ('BE', 'Bern'),
            ('BL', 'Basel-Landschaft'),
            ('BS', 'Basel-Stadt'),
            ('GL', 'Glarus'),
            ('SH', 'Schaffhausen'),
            ('SO', 'Solothurn'),
            ('SZ', 'Schwyz'),
            ('TG', 'Thurgau'),
            ('UR', 'Uri'),
            ('ZG', 'Zug'),
            ('ZH', 'Zürich'),
        )
    },
    'FR': 'Mensuration officielle Canton de Fribourg',
    'GE': 'Mensuration officielle Canton de Genève',
    'TI': 'Misurazione ufficiale Cantone Ticino',
    'VS': 'Mensuration officielle Canton du Valais / Amtliche Vermessung Kanton Wallis',
}
MARGIN, BAND, DEEP, TRACK, TRACK_WALL, CANOPY_TOP, PLATFORM_KERB, PLATFORM_SHARE = 60, 1.5, 1.0, 2.6, 4.5, 4.6, 1.5, 0.7
_KIND_TOKS = (
    ('unterirdisch', 'underground'),
    ('tunnel', 'tunnel'),
    ('unterfuehrung', 'tunnel'),
    ('galerie', 'tunnel'),
    ('unterstand', 'canopy'),
    ('pfeiler', 'pillar'),
)
cache_path = lambda key: os.path.join(DATA_DIR, key, 'av_objects.geojson')
credit = lambda key: CREDIT.get(CANTON.get(key))


def kind_of(art):
    a = (art or '').lower().replace('ä', 'ae').replace('ü', 'ue').replace('ö', 'oe')
    return next((k for tok, k in _KIND_TOKS if tok in a), None)


def _wfs_get(e0, n0, e1, n1, start=0, count=1000):
    q = {
        'SERVICE': 'WFS',
        'VERSION': '2.0.0',
        'REQUEST': 'GetFeature',
        'TYPENAMES': 'ms:SOSF',
        'OUTPUTFORMAT': 'geojson',
        'BBOX': f'{e0:.0f},{n0:.0f},{e1:.0f},{n1:.0f},urn:ogc:def:crs:EPSG::2056',
        'COUNT': count,
        'STARTINDEX': start,
    }
    return json.loads(
        http_get(
            WFS + '?' + urllib.parse.urlencode(q), ua='station3d-av (open-data build tool)', timeout=120, retries=1
        )
    )


def _wfs_proj(origin):
    from pyproj import Transformer

    lng0, lat0 = origin
    kx, ky = local_proj(lng0, lat0)
    return (
        (lambda lng, lat: ((lng - lng0) * kx, (lat - lat0) * ky)),
        (lambda x, y: (lng0 + x / kx, lat0 + y / ky)),
        Transformer.from_crs('EPSG:4326', 'EPSG:2056', always_xy=True),
        Transformer.from_crs('EPSG:2056', 'EPSG:4326', always_xy=True),
    )


def fetch(key, model):
    local, to_ll, fwd, back = _wfs_proj(model['origin'])
    b = model['bbox']
    (e0, n0), (e1, n1) = (
        fwd.transform(*to_ll(b[0] - MARGIN, b[1] - MARGIN)),
        fwd.transform(*to_ll(b[2] + MARGIN, b[3] + MARGIN)),
    )
    out, start, page = [], 0, 1000
    while True:
        fc = _wfs_get(e0, n0, e1, n1, start, page)
        feats, matched = fc.get('features') or [], fc.get('numberMatched')
        for f in feats:
            p, g = f.get('properties') or {}, f.get('geometry') or {}
            if not (k := kind_of(p.get('Art'))) or p.get('Gueltigkeit') not in (None, 'gueltig'):
                continue
            polys = (
                [g['coordinates']]
                if g.get('type') == 'Polygon'
                else g.get('coordinates', [])
                if g.get('type') == 'MultiPolygon'
                else []
            )
            out += [
                {
                    'kind': k,
                    'art': p.get('Art'),
                    'rings': [[rnd([local(*back.transform(e, n))])[0] for e, n in ring] for ring in poly],
                }
                for poly in polys
            ]
        print(f'  {key}: {len(feats)} objects from {start}')
        start += len(feats)
        if (
            not feats
            or (isinstance(matched, int) and start >= matched)
            or (not isinstance(matched, int) and len(feats) < page)
        ):
            break
        time.sleep(7)
    return out


def layer(model, solid, objs):
    levels, nodes = sorted(l['id'] for l in solid['levels']), model['graph']['nodes']
    poly = lambda o: Polygon(o['rings'][0], o['rings'][1:]).buffer(0)
    under = unary_union([poly(o) for o in objs if o['kind'] in ('underground', 'tunnel')])
    floors = {
        L: unary_union([Polygon(s['rings'][0]).buffer(0) for s in solid['slabs'] if s['level'] == L]) for L in levels
    }
    solid_floor = {
        L: unary_union([Polygon(s['rings'][0], s['rings'][1:]).buffer(0) for s in solid['slabs'] if s['level'] == L])
        for L in levels
    }
    paths = {
        L: unary_union(
            [
                LineString([nodes[e['a']][:2], nodes[e['b']][:2]])
                for e in model['graph']['edges']
                if abs(nodes[e['a']][2] - L) < 0.3
                and abs(nodes[e['b']][2] - L) < 0.3
                and nodes[e['a']][:2] != nodes[e['b']][:2]
            ]
        )
        for L in levels
    }
    tracks = {
        L: unary_union([LineString(t['line']) for t in model['tracks'] if t['level'] == L and len(t['line']) > 1])
        for L in levels
    }
    walls, fills, pillars, canopies = [], [], [], []
    for L in levels:
        F = floors[L]
        if L >= 0 or F.is_empty or under.is_empty:
            continue
        T = tracks[L].buffer(TRACK) if not tracks[L].is_empty else Polygon()
        near = F.buffer(BAND).difference(F.buffer(-DEEP))
        if not tracks[L].is_empty:
            near = near.difference(tracks[L].buffer(TRACK_WALL))
        got = [g for g in (g.simplify(0.1) for g in lines_of(under.boundary.intersection(near))) if g.length > 1.0]
        if not got:
            continue
        walls += [{'level': L, 'line': rnd(g.coords)} for g in got]
        band = F.buffer(BAND).intersection(under).difference(F).intersection(unary_union(got).buffer(BAND + 0.1))
        if not T.is_empty:
            band = band.difference(T)
        fills += [
            {'level': L, 'ring': rnd(p.simplify(0.1).exterior.coords)}
            for p in polys_of(band.buffer(-0.05).buffer(0.05))
            if p.area > 1.0
        ]
    shells = [
        (Polygon(s['ring']).buffer(0), s['top'])
        for s in solid.get('shell', [])
        if s.get('kind') in ('building', 'roof') and len(s['ring']) > 2
    ]
    track_levels, pillar_objs = {L for L in levels if not tracks[L].is_empty}, []
    for o in objs:
        if o['kind'] == 'pillar':
            P = poly(o)
            if P.is_empty or P.area > 30:
                continue
            c = P.representative_point()
            if not (
                on := [
                    L
                    for L in levels
                    if L >= 0 and not solid_floor[L].is_empty and solid_floor[L].buffer(0.3).contains(c)
                ]
            ):
                continue
            L = next((x for x in on if x in track_levels), min(on))
            if paths[L].is_empty or not P.buffer(0.2).intersects(paths[L]):
                pillar_objs.append((L, P))
        elif o['kind'] == 'canopy':
            P = poly(o)
            if P.is_empty or not (4 <= P.area <= 60000):
                continue
            best, lv = max(
                ((P.intersection(floors[L]).area, L) for L in levels if L >= 0 and not floors[L].is_empty),
                default=(0, None),
            )
            if lv is None or best < 0.3 * P.area:
                continue
            top = min((t for S, t in shells if t and S.intersection(P).area > 0.5 * P.area), default=None)
            z = next(l['z'] for l in solid['levels'] if l['id'] == lv)
            canopies.append(
                {
                    'level': lv,
                    'ring': rnd(P.simplify(0.1).exterior.coords),
                    'top': round(top if top is not None and top > z + 2.5 else z + CANOPY_TOP, 2),
                }
            )
    for L, P in pillar_objs:
        over = [
            k['top']
            for k in canopies
            if k['level'] == L and Polygon(k['ring']).buffer(0).intersection(P).area > 0.5 * P.area
        ]
        pillars.append(
            {
                'level': L,
                'ring': rnd(P.simplify(0.05).exterior.coords),
                **({'top': min(over)} if over and L >= 0 else {}),
            }
        )
    return {'walls': walls, 'fills': fills, 'pillars': pillars, 'canopies': canopies}


def load_cached(key):
    if not os.path.exists(p := cache_path(key)):
        return None
    return [
        {'kind': f['properties']['kind'], 'art': f['properties'].get('art'), 'rings': f['geometry']['coordinates']}
        for f in json.load(open(p, encoding='utf-8'))['features']
    ]


def save_cached(key, objs):
    os.makedirs(os.path.dirname(cache_path(key)), exist_ok=True)
    fc = {
        'type': 'FeatureCollection',
        'note': f'Amtliche Vermessung (Einzelobjekte, layer SOSF) via geodienste.ch, {time.strftime("%Y-%m-%d")}, '
        f'in the local metres of data/stations3d/{key}.js (x east, y north). Credit: {CREDIT[CANTON[key]]}.',
        'features': [
            {
                'type': 'Feature',
                'properties': {'kind': o['kind'], 'art': o['art']},
                'geometry': {'type': 'Polygon', 'coordinates': o['rings']},
            }
            for o in objs
        ],
    }
    json.dump(fc, open(cache_path(key), 'w', encoding='utf-8'), ensure_ascii=False, separators=(',', ':'))


def merge(key, refetch=False):
    _, model = read_js(os.path.join(OUT_DIR, f'{key}.js'))
    spath = os.path.join(OUT_DIR, f'{key}.solid.js')
    head, solid = read_js(spath)
    objs = None if refetch else load_cached(key)
    if objs is None:
        objs = fetch(key, model)
        save_cached(key, objs)
    solid['av'] = layer(model, solid, objs)
    if (c := credit(key)) and c not in solid['attribution']:
        solid['attribution'].append(c)
    write_js(spath, head, solid)
    a = solid['av']
    print(
        f'{key}: {len(a["walls"])} walls, {len(a["fills"])} fills, {len(a["pillars"])} pillars, {len(a["canopies"])} canopies'
    )


def platforms(key):
    import build_station3d as B

    cfg = B.STATIONS[key]
    local, to_ll, fwd, back = _wfs_proj(cfg['origin'])
    x0, y0, x1, y1 = cfg['extent']
    fc = _wfs_get(*fwd.transform(*to_ll(x0, y0)), *fwd.transform(*to_ll(x1, y1)))
    kerbs_path = os.path.join(DATA_DIR, key, 'platform_edges.geojson')
    if not os.path.exists(kerbs_path):
        raise SystemExit(f'{key}: {kerbs_path} missing: run station3d_av.py --sbb {key} first')
    kerbs = {
        f['properties']['ref']: [local(*c) for c in f['geometry']['coordinates']]
        for f in json.load(open(kerbs_path, encoding='utf-8'))['features']
    }
    out = []
    for f in fc.get('features') or []:
        p, g = f.get('properties') or {}, f.get('geometry') or {}
        if p.get('Art') != 'Bahnsteig' or p.get('Gueltigkeit') not in (None, 'gueltig') or g.get('type') != 'Polygon':
            continue
        ring = [back.transform(e, n) for e, n in g['coordinates'][0]]
        poly = Polygon([local(*c) for c in ring]).buffer(0)
        refs = sorted(
            (
                r
                for r, pts in kerbs.items()
                if sum(poly.exterior.distance(Point(q)) <= PLATFORM_KERB for q in pts) >= PLATFORM_SHARE * len(pts)
            ),
            key=lambda r: (len(r), r),
        )
        out.append(
            {
                'type': 'Feature',
                'properties': {
                    'ref': ';'.join(refs) or None,
                    'art': 'Bahnsteig',
                    'area_m2': round(poly.area),
                    'quality': p.get('Qualitaet'),
                },
                'geometry': {'type': 'Polygon', 'coordinates': [[[round(a, 7), round(b, 7)] for a, b in ring]]},
            }
        )
    path = os.path.join(DATA_DIR, key, 'platform_outlines.geojson')
    json.dump(
        {
            'type': 'FeatureCollection',
            'name': f'{cfg["name"]}: platforms of the cadastral survey',
            'attribution': [CREDIT[CANTON[key]]],
            'note': f'Amtliche Vermessung (Einzelobjekte, Art Bahnsteig, layer SOSF) via geodienste.ch, '
            f'{time.strftime("%Y-%m-%d")}; ref from the SBB kerb lines (platform_edges.geojson) along each',
            'features': out,
        },
        open(path, 'w', encoding='utf-8'),
        ensure_ascii=False,
        separators=(',', ':'),
    )
    print(f'{key}: {len(out)} survey platforms -> {path}')


def _sbb_fetch(cache_file, url, refresh=False):
    if refresh or not os.path.exists(cache_file):
        os.makedirs(os.path.dirname(cache_file), exist_ok=True)
        atomic_write(
            cache_file, http_get(url, ua='station3d-tools/1.0', timeout=300, retries=2, gzip_ok=True), binary=True
        )
    return json.load(open(cache_file, encoding='utf-8'))


def sbb_layers(argv):
    import build_station3d as B

    ap = argparse.ArgumentParser(prog='station3d_av.py --sbb')
    ap.add_argument('key')
    ap.add_argument('--refresh', action='store_true')
    ap.add_argument('--out')
    args = ap.parse_args(argv)
    cfg = B.STATIONS[args.key]
    lon0, lat0 = cfg['origin']
    kx, ky, (x0, y0, x1, y1) = *local_proj(lon0, lat0), cfg['extent']
    xy = lambda g: [round((g['lon'] - lon0) * kx, 2), round((g['lat'] - lat0) * ky, 2)]
    inside, mean = (
        (lambda p: x0 <= p[0] <= x1 and y0 <= p[1] <= y1),
        (lambda ps: [sum(p[0] for p in ps) / len(ps), sum(p[1] for p in ps) / len(ps)]),
    )
    uics, out = set(cfg['uics']), args.out or os.path.join(B.DATA_DIR, args.key)
    os.makedirs(out, exist_ok=True)
    get_sbb = lambda name: _sbb_fetch(os.path.join(B.CACHE_DIR, f'sbb-{name}.json'), SBB_API.format(name), args.refresh)
    boards = sorted(
        (
            {
                'ref': str(s['kundengleisnummer']),
                'xy': p,
                'front': s.get('sektor_vorderseite') or '-',
                'back': s.get('sektor_ruckseiter') or '-',
                'mounting': (mount := s.get('montage_an')),
                'hanging': bool(mount) and mount.startswith(('BA-Dach', 'FS-', 'IB-')),
                'ref_from': 'sbb',
                'fid': f"fid {s.get('fid')}",
            }
            for s in get_sbb('sektortafel')
            if str(s.get('bpuic')) in uics
            and 'lon' in (g := s.get('geopos') or {})
            and s.get('kundengleisnummer')
            and inside(p := xy(g))
        ),
        key=lambda b: (len(b['ref']), b['ref'], b['xy']),
    )
    sectors, END = [], '|'
    for ref in sorted({b['ref'] for b in boards}, key=lambda r: (len(r), r)):
        borders = defaultdict(list)
        for b in boards:
            if b['ref'] == ref and (faces := [c for c in (b['front'], b['back']) if c and c != '-']):
                borders[frozenset(faces + ([END] if len(faces) == 1 else []))].append(b['xy'])
        at = {k: mean(v) for k, v in borders.items()}
        for name in sorted({c for k in at for c in k if c != END}):
            if own := borders.get(frozenset([name])):
                c = mean(own)
            elif len(sides := [at[k] for k in at if name in k]) >= 2:
                a, b2 = max(((p, q) for p in sides for q in sides), key=lambda pq: math.dist(*pq))
                c = [(a[0] + b2[0]) / 2, (a[1] + b2[1]) / 2]
            elif len(sides) == 1:
                border, key = sides[0], next(k for k in at if name in k)
                nb = next((x for x in key if x != name and x != END), None)
                if not (
                    other := sorted(
                        (k for k in at if nb and nb in k and k != key and len(k) == 2),
                        key=lambda k: math.dist(at[k], border),
                    )
                ):
                    continue
                far = at[other[0]]
                c = [border[0] + (border[0] - far[0]) / 2, border[1] + (border[1] - far[1]) / 2]
            else:
                continue
            sectors.append({'ref': ref, 'name': name, 'xy': [round(c[0], 2), round(c[1], 2)]})
    sections = cfg.get('sbb_sections', {})
    furniture = [
        {
            'kind': kind,
            'xy': p,
            'mounting': r.get(mkey),
            'level': (lv := sections.get(r.get('bps_name'))),
            'source': src,
            'source_id': str(r.get('fid') or r.get('id_automat')),
            **({'level_from': 'sbb_section'} if lv is not None else {}),
        }
        for kind, name, mkey, src in (
            ('clock', 'haltestelle-uhr', 'montage_an', 'SBB haltestelle-uhr'),
            ('ticket_machine', 'billetautomat', 'typ_text', 'SBB billetautomat'),
        )
        for r in get_sbb(name)
        if 'lon' in (g := r.get('geopos') or {}) and inside(p := xy(g))
    ]
    for fname, data in (('boards.json', boards), ('sectors.json', sectors), ('furniture.json', furniture)):
        open(os.path.join(out, fname), 'w', encoding='utf-8').write(
            '[\n' + ',\n'.join(json.dumps(x, ensure_ascii=False, separators=(',', ':')) for x in data) + '\n]\n'
        )
    if 'platform_edges.geojson' in cfg.get('layers', []):
        s, w, n, e = cfg['bbox']
        behig = _sbb_fetch(
            os.path.join(B.CACHE_DIR, f'sbb-behig-{args.key}.json'),
            SBB_BEHIG + urllib.parse.quote(f'in_bbox(geopos, {s}, {w}, {n}, {e})'),
            args.refresh,
        )
        tracks = defaultdict(list)
        for r in behig:
            if 'lon' in (g := r.get('geopos') or {}) and r.get('kundengleisnr') and inside(xy(g)):
                tracks[str(r['kundengleisnr'])].append(r)
        feats = []
        for ref in sorted(tracks, key=lambda r: (len(r), r)):
            pts = tracks[ref]
            loc = [xy(r['geopos']) for r in pts]
            a, b2 = max(((p, q) for p in loc[::7] for q in loc[::7]), key=lambda pq: math.dist(*pq))
            if b2[0] < a[0]:
                a, b2 = b2, a
            d = math.dist(a, b2) or 1
            ux, uy = (b2[0] - a[0]) / d, (b2[1] - a[1]) / d
            order = sorted(range(len(pts)), key=lambda i: (loc[i][0] - a[0]) * ux + (loc[i][1] - a[1]) * uy)
            coords, last = [], None
            for i in order:
                if last is None or math.dist(loc[i], last) > 0.3:
                    coords.append([round(pts[i]['geopos']['lon'], 7), round(pts[i]['geopos']['lat'], 7)])
                    last = loc[i]
            heights = defaultdict(int)
            for r in pts:
                if (h := (r.get('konformitaet') or '').split('/')[0].strip()).startswith('P ') and h[2:].isdigit():
                    heights[int(h[2:])] += 1
            geom_len = sum(math.dist(loc[order[i]], loc[order[i + 1]]) for i in range(len(order) - 1))
            feats.append(
                {
                    'type': 'Feature',
                    'properties': {
                        'ref': ref,
                        'height_cm': max(heights, key=heights.get) if heights else None,
                        'length_m': round(max(r.get('haltekante_laenge') or 0 for r in pts), 1),
                        'geom_length_m': round(geom_len, 1),
                        'npoints': len(coords),
                        'source': 'behig-haltekantepunkt (points about 1 m apart, ordered west to east along the edge)',
                    },
                    'geometry': {'type': 'LineString', 'coordinates': coords},
                }
            )
        fc = {
            'type': 'FeatureCollection',
            'name': f'{cfg["name"]} platform edges (SBB)',
            'attribution': ['data.sbb.ch'],
            'built': B.datetime.date.today().isoformat(),
            'note': 'One line per track along the platform edge (SBB BehiG stop-edge points). height_cm = most common SBB '
            'norm height along the edge (P 55 = 55 cm above top of rail).',
            'features': feats,
        }
        json.dump(
            fc,
            open(os.path.join(out, 'platform_edges.geojson'), 'w', encoding='utf-8'),
            ensure_ascii=False,
            separators=(',', ':'),
        )
    print(f'{args.key}: {len(boards)} boards, {len(sectors)} sectors, {len(furniture)} furniture -> {out}')


def main():
    if '--sbb' in sys.argv[1:]:
        return sbb_layers([a for a in sys.argv[1:] if a != '--sbb'])
    args = [a for a in sys.argv[1:] if not a.startswith('--')]
    if not args:
        raise SystemExit(__doc__)
    if '--platforms' in sys.argv:
        for k in args:
            platforms(k)
        return
    refetch, fetched = '--refetch' in sys.argv, False
    for k in sorted(CANTON) if args[0] == 'all' else args:
        if k not in CANTON:
            print(f'{k}: canton not openly published on geodienste.ch; skipped')
            continue
        need = refetch or load_cached(k) is None
        if fetched and need:
            time.sleep(7)
        fetched = fetched or need
        merge(k, refetch)


if __name__ == '__main__':
    main()
