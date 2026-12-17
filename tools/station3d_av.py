#!/usr/bin/env python3
"""Cadastral survey (Amtliche Vermessung, AV) and SBB open-data layers for station3d models.

Usage:
  python tools/station3d_av.py zurich                 # fetch (cached) AV and merge into stations3d/zurich.solid.js
  python tools/station3d_av.py altstetten --platforms # write platform_outlines.geojson from AV
  python tools/station3d_av.py all                    # every station in open-data cantons
  python tools/station3d_av.py bern --refetch         # fetch AV again
  python tools/station3d_av.py --sbb zurich [--refresh] [--out DIR]  # SBB boards/sectors/furniture/platform_edges
"""
import argparse, json, math, os, sys, time, urllib.parse
from collections import defaultdict
from shapely.geometry import LineString, Point, Polygon
from shapely.ops import unary_union

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from tool_lib import ROOT, http_get, lines_of, local_proj, polys_of, read_js, rnd2 as rnd, write_js

OUT_DIR = os.path.join(ROOT, 'stations3d')
DATA_DIR = os.path.join(ROOT, 'tools', 'station3d_data')
WFS = 'https://geodienste.ch/db/av_0/deu'
SBB_API = 'https://data.sbb.ch/api/explore/v2.1/catalog/datasets/{}/exports/json'
SBB_BEHIG = 'https://data.sbb.ch/api/explore/v2.1/catalog/datasets/21196_behig-haltekantepunkt/exports/json?where='

_CANTON_STATIONS = {
    'ZH': ('zurich winterthur oerlikon stadelhofen hardbruecke enge wiedikon wipkingen tiefenbrunnen stettbach '
           'altstetten flughafen wollishofen selnau affoltern seebach leimbach saalsporthalle brunau wetzikon uster '
           'dietikon waedenswil thalwil effretikon buelach wallisellen rueti schwerzenbach horgen oberglatt '
           'affoltern-albis bassersdorf pfaeffikon dietlikon duebendorf meilen staefa kloten richterswil maennedorf '
           'naenikon ruemlang uetikon birmensdorf kilchberg herrliberg erlenbach oberwinterthur bonstetten dielsdorf '
           'fehraltorf rueschlikon andelfingen buchs-daellikon winterthur-seen horgen-oberdorf hedingen urdorf illnau '
           'opfikon eglisau niederhasli uerikon urdorf-weihermatt elgg marthalen rafz zollikon huentwangen-wil '
           'kuesnacht-goldbach henggart niederglatt otelfingen seuzach knonau steinmaur winkel-am-zuerichsee '
           'winterthur-wallrueti glattfelden winterthur-hegi samstagern feldbach au-zh sennhof-kyburg wiesendangen '
           'niederweningen-dorf rikon dachsen burghalden kemptthal aathal otelfingen-golfpark winterthur-toess '
           'raeterschen raemismuehle-zell stammheim schottikon tann-duernten reutlingen langwiesen saland grueenfeld '
           'adliswil langnau-gattikon sood-oberleimbach wildpark-hoefli sihlau').split(),
    'BE': ('bern wankdorf europaplatz bruennen buempliz-nord zollikofen biel thun spiez burgdorf interlaken-ost '
           'langenthal lyss interlaken-west lauterbrunnen ostermundigen muensingen herzogenbuchsee konolfingen '
           'frutigen zweisimmen belp worblaufen niederbipp ins').split(),
    'AG': 'baden zofingen wettingen aarau brugg lenzburg rheinfelden wohlen-ag turgi moehlin aarburg-oftringen wildegg frick muri-ag stein-saeckingen'.split(),
    'BL': 'liestal muttenz pratteln sissach laufen gelterkinden'.split(),
    'BS': 'basel basel-bad basel-dreispitz'.split(),
    'FR': 'fribourg romont kerzers murten'.split(),
    'GE': 'geneve lancy-pont-rouge'.split(),
    'SO': 'solothurn olten dornach-arlesheim grenchen-sued grenchen-nord oensingen'.split(),
    'SZ': 'pfaeffikon-sz arth-goldau schwyz lachen-sz'.split(),
    'TG': 'frauenfeld weinfelden romanshorn kreuzlingen amriswil arbon'.split(),
    'TI': 'bellinzona locarno mendrisio chiasso lugano biasca'.split(),
    'UR': 'altdorf-ur erstfeld goeschenen andermatt'.split(),
    'VS': 'martigny sierre visp st-maurice'.split(),
    'ZG': 'zug rotkreuz baar cham'.split(),
    'SH': 'schaffhausen stein-am-rhein'.split(),
    'AI': ['appenzell'],
    'GL': ['glarus'],
}
CANTON = {st: c for c, sts in _CANTON_STATIONS.items() for st in sts}
CREDIT = {
    'AG': 'Amtliche Vermessung Kanton Aargau', 'AI': 'Amtliche Vermessung Kanton Appenzell Innerrhoden',
    'AR': 'Amtliche Vermessung Kanton Appenzell Ausserrhoden', 'BE': 'Amtliche Vermessung Kanton Bern',
    'BL': 'Amtliche Vermessung Kanton Basel-Landschaft', 'BS': 'Amtliche Vermessung Kanton Basel-Stadt',
    'FR': 'Mensuration officielle Canton de Fribourg', 'GE': 'Mensuration officielle Canton de Genève',
    'GL': 'Amtliche Vermessung Kanton Glarus', 'SH': 'Amtliche Vermessung Kanton Schaffhausen',
    'SO': 'Amtliche Vermessung Kanton Solothurn', 'SZ': 'Amtliche Vermessung Kanton Schwyz',
    'TG': 'Amtliche Vermessung Kanton Thurgau', 'TI': 'Misurazione ufficiale Cantone Ticino',
    'UR': 'Amtliche Vermessung Kanton Uri',
    'VS': 'Mensuration officielle Canton du Valais / Amtliche Vermessung Kanton Wallis',
    'ZG': 'Amtliche Vermessung Kanton Zug', 'ZH': 'Amtliche Vermessung Kanton Zürich',
}
MARGIN, BAND, DEEP, TRACK, TRACK_WALL, CANOPY_TOP = 60, 1.5, 1.0, 2.6, 4.5, 4.6
PLATFORM_KERB, PLATFORM_SHARE = 1.5, 0.7


def kind_of(art):
    a = (art or '').lower().replace('ä', 'ae').replace('ü', 'ue').replace('ö', 'oe')
    if 'unterirdisch' in a: return 'underground'
    if 'tunnel' in a or 'unterfuehrung' in a or 'galerie' in a: return 'tunnel'
    if 'unterstand' in a: return 'canopy'
    if 'pfeiler' in a: return 'pillar'
    return None


def _wfs_get(e0, n0, e1, n1, start=0, count=1000):
    q = {'SERVICE': 'WFS', 'VERSION': '2.0.0', 'REQUEST': 'GetFeature', 'TYPENAMES': 'ms:SOSF', 'OUTPUTFORMAT': 'geojson',
         'BBOX': f'{e0:.0f},{n0:.0f},{e1:.0f},{n1:.0f},urn:ogc:def:crs:EPSG::2056', 'COUNT': count, 'STARTINDEX': start}
    return json.loads(http_get(WFS + '?' + urllib.parse.urlencode(q), ua='station3d-av (open-data build tool)', timeout=120, retries=1))


def fetch(key, model):
    from pyproj import Transformer
    lng0, lat0 = model['origin']
    kx, ky = local_proj(lng0, lat0)
    to_ll = lambda x, y: (lng0 + x / kx, lat0 + y / ky)
    b = model['bbox']
    fwd = Transformer.from_crs('EPSG:4326', 'EPSG:2056', always_xy=True)
    back = Transformer.from_crs('EPSG:2056', 'EPSG:4326', always_xy=True)
    (e0, n0), (e1, n1) = fwd.transform(*to_ll(b[0] - MARGIN, b[1] - MARGIN)), fwd.transform(*to_ll(b[2] + MARGIN, b[3] + MARGIN))
    out, start, page = [], 0, 1000
    while True:
        fc = _wfs_get(e0, n0, e1, n1, start, page)
        feats, matched = fc.get('features') or [], fc.get('numberMatched')
        for f in feats:
            p, g = f.get('properties') or {}, f.get('geometry') or {}
            k = kind_of(p.get('Art'))
            if not k or p.get('Gueltigkeit') not in (None, 'gueltig'):
                continue
            polys = [g['coordinates']] if g.get('type') == 'Polygon' else g.get('coordinates', []) if g.get('type') == 'MultiPolygon' else []
            for poly in polys:
                rings = [[[round((lng - lng0) * kx, 2), round((lat - lat0) * ky, 2)]
                          for e, n in ring for lng, lat in (back.transform(e, n),)] for ring in poly]
                out.append({'kind': k, 'art': p.get('Art'), 'rings': rings})
        print(f'  {key}: {len(feats)} objects from {start}')
        start += len(feats)
        if not feats or (isinstance(matched, int) and start >= matched) or (not isinstance(matched, int) and len(feats) < page):
            break
        time.sleep(7)
    return out


def layer(model, solid, objs):
    levels = sorted(l['id'] for l in solid['levels'])
    poly = lambda o: Polygon(o['rings'][0], o['rings'][1:]).buffer(0)
    under = unary_union([poly(o) for o in objs if o['kind'] in ('underground', 'tunnel')])
    floors = {L: unary_union([Polygon(s['rings'][0]).buffer(0) for s in solid['slabs'] if s['level'] == L]) for L in levels}
    solid_floor = {L: unary_union([Polygon(s['rings'][0], s['rings'][1:]).buffer(0) for s in solid['slabs'] if s['level'] == L]) for L in levels}
    nodes = model['graph']['nodes']
    paths = {L: unary_union([LineString([nodes[e['a']][:2], nodes[e['b']][:2]]) for e in model['graph']['edges']
                             if abs(nodes[e['a']][2] - L) < 0.3 and abs(nodes[e['b']][2] - L) < 0.3 and nodes[e['a']][:2] != nodes[e['b']][:2]])
             for L in levels}
    tracks = {L: unary_union([LineString(t['line']) for t in model['tracks'] if t['level'] == L and len(t['line']) > 1]) for L in levels}
    walls, fills, pillars, canopies = [], [], [], []
    for L in levels:
        F = floors[L]
        if L >= 0 or F.is_empty or under.is_empty:
            continue
        T = tracks[L].buffer(TRACK) if not tracks[L].is_empty else Polygon()
        near = F.buffer(BAND).difference(F.buffer(-DEEP))
        if not tracks[L].is_empty:
            near = near.difference(tracks[L].buffer(TRACK_WALL))
        got = []
        for g in lines_of(under.boundary.intersection(near)):
            g = g.simplify(0.1)
            if g.length > 1.0:
                walls.append({'level': L, 'line': rnd(g.coords)})
                got.append(g)
        if not got:
            continue
        band = F.buffer(BAND).intersection(under).difference(F).intersection(unary_union(got).buffer(BAND + 0.1))
        if not T.is_empty:
            band = band.difference(T)
        for p in polys_of(band.buffer(-0.05).buffer(0.05)):
            if p.area > 1.0:
                fills.append({'level': L, 'ring': rnd(p.simplify(0.1).exterior.coords)})
    shells = [(Polygon(s['ring']).buffer(0), s['top']) for s in solid.get('shell', [])
              if s.get('kind') in ('building', 'roof') and len(s['ring']) > 2]
    track_levels = {L for L in levels if not tracks[L].is_empty}
    pillar_objs = []
    for o in objs:
        if o['kind'] == 'pillar':
            P = poly(o)
            if P.is_empty or P.area > 30:
                continue
            c = P.representative_point()
            on = [L for L in levels if L >= 0 and not solid_floor[L].is_empty and solid_floor[L].buffer(0.3).contains(c)]
            if not on:
                continue
            L = next((x for x in on if x in track_levels), min(on))
            if not paths[L].is_empty and P.buffer(0.2).intersects(paths[L]):
                continue
            pillar_objs.append((L, P))
        elif o['kind'] == 'canopy':
            P = poly(o)
            if P.is_empty or P.area < 4 or P.area > 60000:
                continue
            best, lv = max(((P.intersection(floors[L]).area, L) for L in levels if L >= 0 and not floors[L].is_empty), default=(0, None))
            if lv is None or best < 0.3 * P.area:
                continue
            top = min((t for S, t in shells if t and S.intersection(P).area > 0.5 * P.area), default=None)
            z = next(l['z'] for l in solid['levels'] if l['id'] == lv)
            top = top if top is not None and top > z + 2.5 else z + CANOPY_TOP
            canopies.append({'level': lv, 'ring': rnd(P.simplify(0.1).exterior.coords), 'top': round(top, 2)})
    for L, P in pillar_objs:
        p = {'level': L, 'ring': rnd(P.simplify(0.05).exterior.coords)}
        over = [k['top'] for k in canopies if k['level'] == L and Polygon(k['ring']).buffer(0).intersection(P).area > 0.5 * P.area]
        if over and L >= 0:
            p['top'] = min(over)
        pillars.append(p)
    return {'walls': walls, 'fills': fills, 'pillars': pillars, 'canopies': canopies}


def cache_path(key):
    return os.path.join(DATA_DIR, key, 'av_objects.geojson')


def load_cached(key):
    p = cache_path(key)
    if not os.path.exists(p):
        return None
    fc = json.load(open(p, encoding='utf-8'))
    return [{'kind': f['properties']['kind'], 'art': f['properties'].get('art'), 'rings': f['geometry']['coordinates']} for f in fc['features']]


def save_cached(key, objs):
    os.makedirs(os.path.dirname(cache_path(key)), exist_ok=True)
    fc = {'type': 'FeatureCollection',
          'note': f'Amtliche Vermessung (Einzelobjekte, layer SOSF) via geodienste.ch, {time.strftime("%Y-%m-%d")}, '
                  f'in the local metres of stations3d/{key}.js (x east, y north). Credit: {CREDIT[CANTON[key]]}.',
          'features': [{'type': 'Feature', 'properties': {'kind': o['kind'], 'art': o['art']},
                        'geometry': {'type': 'Polygon', 'coordinates': o['rings']}} for o in objs]}
    json.dump(fc, open(cache_path(key), 'w', encoding='utf-8'), ensure_ascii=False, separators=(',', ':'))


def credit(key):
    return CREDIT.get(CANTON.get(key))


def merge(key, refetch=False):
    _, model = read_js(os.path.join(OUT_DIR, f'{key}.js'))
    spath = os.path.join(OUT_DIR, f'{key}.solid.js')
    head, solid = read_js(spath)
    objs = None if refetch else load_cached(key)
    if objs is None:
        objs = fetch(key, model)
        save_cached(key, objs)
    solid['av'] = layer(model, solid, objs)
    c = credit(key)
    if c and c not in solid['attribution']:
        solid['attribution'].append(c)
    write_js(spath, head, solid)
    a = solid['av']
    print(f'{key}: {len(a["walls"])} walls, {len(a["fills"])} fills, {len(a["pillars"])} pillars, {len(a["canopies"])} canopies')


def platforms(key):
    import build_station3d as B
    from pyproj import Transformer
    cfg = B.STATIONS[key]
    lng0, lat0 = cfg['origin']
    kx, ky = local_proj(lng0, lat0)
    local = lambda lng, lat: ((lng - lng0) * kx, (lat - lat0) * ky)
    to_ll = lambda x, y: (lng0 + x / kx, lat0 + y / ky)
    x0, y0, x1, y1 = cfg['extent']
    fwd = Transformer.from_crs('EPSG:4326', 'EPSG:2056', always_xy=True)
    back = Transformer.from_crs('EPSG:2056', 'EPSG:4326', always_xy=True)
    (e0, n0), (e1, n1) = fwd.transform(*to_ll(x0, y0)), fwd.transform(*to_ll(x1, y1))
    fc = _wfs_get(e0, n0, e1, n1)
    kerbs_path = os.path.join(DATA_DIR, key, 'platform_edges.geojson')
    if not os.path.exists(kerbs_path):
        raise SystemExit(f'{key}: {kerbs_path} missing: run station3d_av.py --sbb {key} first')
    kerbs = {f['properties']['ref']: [local(*c) for c in f['geometry']['coordinates']]
             for f in json.load(open(kerbs_path, encoding='utf-8'))['features']}
    out = []
    for f in fc.get('features') or []:
        p, g = f.get('properties') or {}, f.get('geometry') or {}
        if p.get('Art') != 'Bahnsteig' or p.get('Gueltigkeit') not in (None, 'gueltig') or g.get('type') != 'Polygon':
            continue
        ring = [back.transform(e, n) for e, n in g['coordinates'][0]]
        poly = Polygon([local(*c) for c in ring]).buffer(0)
        refs = sorted((r for r, pts in kerbs.items()
                       if sum(poly.exterior.distance(Point(q)) <= PLATFORM_KERB for q in pts) >= PLATFORM_SHARE * len(pts)),
                      key=lambda r: (len(r), r))
        out.append({'type': 'Feature', 'properties': {'ref': ';'.join(refs) or None, 'art': 'Bahnsteig',
                                                      'area_m2': round(poly.area), 'quality': p.get('Qualitaet')},
                    'geometry': {'type': 'Polygon', 'coordinates': [[[round(a, 7), round(b, 7)] for a, b in ring]]}})
    path = os.path.join(DATA_DIR, key, 'platform_outlines.geojson')
    json.dump({'type': 'FeatureCollection', 'name': f'{cfg["name"]}: platforms of the cadastral survey',
               'attribution': [CREDIT[CANTON[key]]], 'features': out},
              open(path, 'w', encoding='utf-8'), ensure_ascii=False, separators=(',', ':'))
    print(f'{key}: {len(out)} survey platforms -> {path}')


# ---------------------------------------------------------------- SBB open-data layers (--sbb)

def _sbb_fetch(cache_file, url, refresh=False):
    if refresh or not os.path.exists(cache_file):
        os.makedirs(os.path.dirname(cache_file), exist_ok=True)
        raw = http_get(url, ua='station3d-tools/1.0', timeout=300, retries=2, gzip_ok=True)
        open(cache_file, 'wb').write(raw)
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
    kx, ky = local_proj(lon0, lat0)
    xy = lambda g: [round((g['lon'] - lon0) * kx, 2), round((g['lat'] - lat0) * ky, 2)]
    x0, y0, x1, y1 = cfg['extent']
    inside = lambda p: x0 <= p[0] <= x1 and y0 <= p[1] <= y1
    uics, out = set(cfg['uics']), args.out or os.path.join(B.DATA_DIR, args.key)
    os.makedirs(out, exist_ok=True)
    get_sbb = lambda name: _sbb_fetch(os.path.join(B.CACHE_DIR, f'sbb-{name}.json'), SBB_API.format(name), args.refresh)

    boards = []
    for s in get_sbb('sektortafel'):
        g = s.get('geopos') or {}
        if str(s.get('bpuic')) not in uics or 'lon' not in g:
            continue
        p = xy(g)
        if not inside(p) or not s.get('kundengleisnummer'):
            continue
        mount = s.get('montage_an')
        boards.append({'ref': str(s['kundengleisnummer']), 'xy': p,
                       'front': s.get('sektor_vorderseite') or '-', 'back': s.get('sektor_ruckseiter') or '-',
                       'mounting': mount, 'hanging': bool(mount) and mount.startswith(('BA-Dach', 'FS-', 'IB-')),
                       'ref_from': 'sbb', 'fid': f"fid {s.get('fid')}"})
    boards.sort(key=lambda b: (len(b['ref']), b['ref'], b['xy']))

    sectors, END = [], '|'
    for ref in sorted({b['ref'] for b in boards}, key=lambda r: (len(r), r)):
        borders = defaultdict(list)
        for b in boards:
            if b['ref'] == ref:
                faces = [c for c in (b['front'], b['back']) if c and c != '-']
                if faces:
                    borders[frozenset(faces + ([END] if len(faces) == 1 else []))].append(b['xy'])
        at = {k: [sum(p[0] for p in v) / len(v), sum(p[1] for p in v) / len(v)] for k, v in borders.items()}
        for name in sorted({c for k in at for c in k if c != END}):
            own = borders.get(frozenset([name]))
            if own:
                c = [sum(p[0] for p in own) / len(own), sum(p[1] for p in own) / len(own)]
            else:
                sides = [at[k] for k in at if name in k]
                if len(sides) >= 2:
                    a, b2 = max(((p, q) for p in sides for q in sides), key=lambda pq: math.dist(*pq))
                    c = [(a[0] + b2[0]) / 2, (a[1] + b2[1]) / 2]
                elif len(sides) == 1:
                    border, key = sides[0], next(k for k in at if name in k)
                    nb = next((x for x in key if x != name and x != END), None)
                    other = sorted((k for k in at if nb and nb in k and k != key and len(k) == 2), key=lambda k: math.dist(at[k], border))
                    if not other:
                        continue
                    far = at[other[0]]
                    c = [border[0] + (border[0] - far[0]) / 2, border[1] + (border[1] - far[1]) / 2]
                else:
                    continue
            sectors.append({'ref': ref, 'name': name, 'xy': [round(c[0], 2), round(c[1], 2)]})

    furniture, sections = [], cfg.get('sbb_sections', {})
    for kind, name, mkey, src in (('clock', 'haltestelle-uhr', 'montage_an', 'SBB haltestelle-uhr'),
                                  ('ticket_machine', 'billetautomat', 'typ_text', 'SBB billetautomat')):
        for r in get_sbb(name):
            g = r.get('geopos') or {}
            if 'lon' in g and inside(p := xy(g)):
                lv = sections.get(r.get('bps_name'))
                item = {'kind': kind, 'xy': p, 'mounting': r.get(mkey), 'level': lv, 'source': src,
                        'source_id': str(r.get('fid') or r.get('id_automat'))}
                if lv is not None:
                    item['level_from'] = 'sbb_section'
                furniture.append(item)

    for fname, data in (('boards.json', boards), ('sectors.json', sectors), ('furniture.json', furniture)):
        with open(os.path.join(out, fname), 'w', encoding='utf-8') as f:
            f.write('[\n' + ',\n'.join(json.dumps(x, ensure_ascii=False, separators=(',', ':')) for x in data) + '\n]\n')

    if 'platform_edges.geojson' in cfg.get('layers', []):
        s, w, n, e = cfg['bbox']
        behig = _sbb_fetch(os.path.join(B.CACHE_DIR, f'sbb-behig-{args.key}.json'),
                           SBB_BEHIG + urllib.parse.quote(f'in_bbox(geopos, {s}, {w}, {n}, {e})'), args.refresh)
        tracks = defaultdict(list)
        for r in behig:
            g = r.get('geopos') or {}
            if 'lon' in g and r.get('kundengleisnr') and inside(xy(g)):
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
                h = (r.get('konformitaet') or '').split('/')[0].strip()
                if h.startswith('P ') and h[2:].isdigit():
                    heights[int(h[2:])] += 1
            geom_len = sum(math.dist(loc[order[i]], loc[order[i + 1]]) for i in range(len(order) - 1))
            feats.append({'type': 'Feature', 'properties': {
                'ref': ref, 'height_cm': max(heights, key=heights.get) if heights else None,
                'length_m': round(max(r.get('haltekante_laenge') or 0 for r in pts), 1), 'geom_length_m': round(geom_len, 1),
                'npoints': len(coords), 'source': 'behig-haltekantepunkt'},
                'geometry': {'type': 'LineString', 'coordinates': coords}})
        fc = {'type': 'FeatureCollection', 'name': f'{cfg["name"]} platform edges (SBB)', 'attribution': ['data.sbb.ch'],
              'built': B.datetime.date.today().isoformat(), 'features': feats}
        json.dump(fc, open(os.path.join(out, 'platform_edges.geojson'), 'w', encoding='utf-8'), ensure_ascii=False, separators=(',', ':'))
    print(f'{args.key}: {len(boards)} boards, {len(sectors)} sectors, {len(furniture)} furniture -> {out}')


def main():
    if '--sbb' in sys.argv[1:]:
        argv = [a for a in sys.argv[1:] if a != '--sbb']
        return sbb_layers(argv)
    args = [a for a in sys.argv[1:] if not a.startswith('--')]
    if not args:
        raise SystemExit(__doc__)
    if '--platforms' in sys.argv:
        for k in args:
            platforms(k)
        return
    keys = sorted(CANTON) if args[0] == 'all' else args
    refetch, fetched = '--refetch' in sys.argv, False
    for k in keys:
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
