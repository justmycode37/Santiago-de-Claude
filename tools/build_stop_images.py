#!/usr/bin/env python3
"""Build data/stop-images/ (Scan mode reference-photo database + thumbnails), plus event-images copier."""

import argparse, base64, concurrent.futures as cf, csv, datetime, glob, hashlib, html, io, json, math, os, re
import struct, sys, threading, time, unicodedata, urllib.error, urllib.parse, urllib.request
from collections import Counter, defaultdict
from os.path import exists, join

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import osm_pbf  # noqa: E402
from tool_lib import (  # noqa: E402
    ROOT,
    angle_diff,
    atomic_write,
    dist_m,
    http_get,
    load_js_obj,
    safe_replace,
    tile_xy,
    to_webp,
    write_js,
)

OUT, CACHE = join(ROOT, 'data/stop-images'), join(os.path.expanduser('~'), '.cache', 'stopvision')
UA = 'santiago-de-claude-stop-images/1.0 (open-source transit app; https://github.com/justmycode37/Santiago-de-Claude)'
MODEL_REPO, MODEL_REV = 'onnx-community/dinov2-small', '8b1f705a3a7f6f062f6bdd21986c1583d3ef105d'
MODEL_FILE, MODEL_SHA256 = (
    'onnx/model_quantized.onnx',
    'c179f8f7f592449c4c1bca4cd124a7538021428c5ffb89afde9503935b197efb',
)
INPUT, MEAN, STD = 224, (0.485, 0.456, 0.406), (0.229, 0.224, 0.225)
AREAS = {
    'bern': (7.36, 46.92, 7.50, 46.98),
    'zurich': (8.45, 47.32, 8.62, 47.44),
    'basel': (7.54, 47.52, 7.64, 47.59),
    'geneva': (6.08, 46.17, 6.20, 46.24),
    'lausanne': (6.57, 46.50, 6.68, 46.56),
    'luzern': (8.26, 47.03, 8.34, 47.07),
    'winterthur': (8.68, 47.48, 8.77, 47.52),
    'stgallen': (9.33, 47.40, 9.42, 47.45),
    'lugano': (8.92, 45.98, 8.98, 46.03),
}
MAX_PER_STOP, MAX_GEO_PER_STOP, MAX_STREET_PER_EDGE, TILE, PCA_K, PACK_BYTES, PACK_LEVELS, DROPPED = (
    10,
    4,
    3,
    0.02,
    128,
    64_000,
    5,
    {'sbb'},
)
TRANSIT_WORDS = (
    'tram|bus|haltestelle|station|bahnhof|gare|stazione|fermata|arret|arrêt|perron|gleis|platform|quai|binario|'
    'kante|trolleybus|postauto|sbb|cff|ffs|bls|rhb|vbz|bernmobil|tpg|bvb|tl |metro|funicular|standseilbahn|ferry|'
    'schiff|debarcadere|débarcadère|landungssteg|stop'
).split('|')
REJECT_WORDS = (
    'map|karte|plan |logo|diagram|fahrplan|timetable|coat of arms|wappen|interior|innenraum|cab |führerstand|'
    'model|modell|museum|historic|history of|postcard|postkarte|drawing|zeichnung|aerial|luftbild|night sky'
).split('|')
GENERIC_WORDS = set(
    (
        'bahnhof station gare stazione post dorf zentrum centre centro nord sud ost west platz strasse '
        'bhf sbb cff ffs ch de la le les du des am an im bei via b st'
    ).split()
)
GAPS = {
    'tiles.mapillary.com': 0.1,
    'commons.wikimedia.org': 0.25,
    'upload.wikimedia.org': 0.25,
    'query.wikidata.org': 1.0,
    'api.panoramax.xyz': 0.2,
    'graph.mapillary.com': 0.02,
}
THUMB_W, THUMB_H, THUMB_Q, THUMB_HASH_LEN, THUMB_KEEP_HOSTS = (
    112,
    84,
    80,
    16,
    ('upload.wikimedia.org', 'commons.wikimedia.org'),
)
THUMB_LICENCE_OK = re.compile(r'^\s*(cc[- ]?by(?:[- ]sa)?(?:[- ]\d\.\d)?|cc0(?:[- ]1\.0)?|public domain|pd)\s*$', re.I)
THUMB_REF, _TILE_LINE = (
    re.compile(r'^t:([0-9a-f]{%d}):(.*)$' % THUMB_HASH_LEN, re.S),
    re.compile(r'^STOP_IMAGES_TILE\("([\d_]+)",(.*)\);$', re.M),
)
_ST_WORD = re.compile(r'\b(bahnhof|hauptbahnhof|station|gare|stazione|hb|railway station|train station)\b')
_CAT_OK = re.compile(r'\b(tram stop|bus stop|stop|station|bahnhof|haltestelle|gare|stazione|arret|fermata)\b')
_CAT_BAD = re.compile(r'\b(trams|buses|stops|stations|lines?|in|of|network|vehicles|rolling|history)\b')
COMMONS, PNX, PROV_ORDER = (
    'https://commons.wikimedia.org/w/api.php?',
    'https://api.panoramax.xyz/api/search?',
    dict(wd=1, osm=2, cat=3, mly=4, pnx=5, geo=6),
)
II = dict(
    prop='imageinfo|categories|coordinates',
    iiprop='url|extmetadata|size|mime',
    iiurlwidth='500',
    clshow='!hidden',
    cllimit='max',
    colimit='max',
    iiextmetadatafilter='Artist|LicenseShortName|DateTimeOriginal|ImageDescription',
    format='json',
    formatversion='2',
)
_last, _lock, _stop_state = {}, threading.Lock(), threading.local()
_mly_tiles, _mly_lock, _mly_tile_locks, _mly_check, MLY = {}, threading.Lock(), {}, threading.Lock(), {'ok': None}
_emb, _emb_lock, _pca, stops_global, EMB_OUT = (
    None,
    threading.Lock(),
    None,
    {},
    join(CACHE, f'emb768.{os.getpid()}.tsv'),
)

log = lambda *a: print(*a, file=sys.stderr, flush=True)
_sha1 = lambda s: hashlib.sha1(s.encode()).hexdigest()
_qs = lambda base, p: base + urllib.parse.urlencode(p)
_img_cache = lambda k, c=CACHE: join(c, 'img', k[-2:], k + '.jpg')
norm = lambda s: re.sub(
    r'[^a-z0-9]+', ' ', unicodedata.normalize('NFKD', str(s)).encode('ascii', 'ignore').decode().lower()
).strip()
strip_html = lambda s: re.sub(r'\s+', ' ', html.unescape(re.sub(r'<[^>]+>', ' ', s or ''))).strip()
tile_key = lambda lon, lat: f'{math.floor(lat / TILE + 1e-9)}_{math.floor(lon / TILE + 1e-9)}'
bearing = lambda a, b: (
    (math.degrees(math.atan2((b[0] - a[0]) * math.cos(math.radians((a[1] + b[1]) / 2)), b[1] - a[1])) + 360) % 360
)
thumb_original = lambda ref: m.group(2) if (m := THUMB_REF.match(ref)) else ref
thumb_hash = lambda ref: m.group(1) if (m := THUMB_REF.match(ref)) else None
photo_key = lambda r: r.get('cache_key') or _sha1(r['thumb'])
_b64e = lambda a: base64.b64encode(a.tobytes()).decode()
_zz = lambda n: (n >> 1) ^ -(n & 1)
_stop_r = lambda st: int(min(300, max(40, st['r'] + 35)))
_street_edges = lambda st: () if st['mode'] == 't' and len(st['edges']) > 6 else st['edges'][:12]
_db_refs = lambda db: (r for t in db.values() for refs in t['s'].values() for r in refs)
read_out = lambda name: load_js_obj(p) if exists(p := join(OUT, name)) else {}
_TW, _RW = tuple(' ' + norm(x) + ' ' for x in TRANSIT_WORDS), tuple(' ' + norm(x) + ' ' for x in REJECT_WORDS)
_MVT_VAL = {
    1: bytes.decode,
    2: lambda v: struct.unpack('<f', v)[0],
    3: lambda v: struct.unpack('<d', v)[0],
    4: lambda v: v - (1 << 64) if v >= 1 << 63 else v,
    6: _zz,
    7: bool,
}


def polite(host, gap):
    with _lock:
        now = time.time()
        _last[host] = nxt = max(now, _last.get(host, 0) + gap)
    if nxt > now:
        time.sleep(nxt - now)


def _write_cache(path, body):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = f'{path}.{os.getpid()}.{threading.get_ident()}.tmp'
    open(tmp, 'wb').write(body)
    safe_replace(tmp, path, keep_theirs=True)


def fetch(url, data=None, headers=None, cache=True, binary=False, tries=5):
    key = _sha1(url + (data.decode() if data else ''))
    path = join(CACHE, 'http', key[:2], key + ('.bin' if binary else '.json'))
    if cache and exists(path):
        b = open(path, 'rb').read()
        return b if binary else json.loads(b)
    host = urllib.parse.urlsplit(url).hostname or ''
    for attempt in range(tries):
        polite(host, GAPS.get(host, 0.05))
        try:
            with urllib.request.urlopen(
                urllib.request.Request(url, data=data, headers={'User-Agent': UA, **(headers or {})}), timeout=90
            ) as res:
                body = res.read()
            parsed = body if binary else json.loads(body)
            if cache:
                _write_cache(path, body)
            return parsed
        except urllib.error.HTTPError as e:
            if e.code in (400, 401, 403, 404, 410):
                raise
        except (urllib.error.URLError, TimeoutError, ConnectionError, json.JSONDecodeError):
            pass
        time.sleep(min(60, 2**attempt * 2))
    raise RuntimeError(f'gave up on {url[:120]}')


def try_fetch(*a, **k):
    try:
        return fetch(*a, **k)
    except Exception as e:
        if not (isinstance(e, urllib.error.HTTPError) and e.code == 404):
            _stop_state.failed = True
        log('  !', str(e)[:160])
        return None


def name_tokens(name):
    pick = lambda s: {t for t in norm(s).split() if len(t) >= 4 and t not in GENERIC_WORDS}
    return pick((parts := [p.strip() for p in str(name).split(',')])[-1]) or pick(parts[0])


def load_stops():
    return {
        uic: {'uic': uic, 'name': name, 'mode': mode, 'edges': edges, 'c': c, 'r': max(dist_m(c, e) for e in edges)}
        for uic, (name, mode, raw) in load_js_obj(join(ROOT, 'data/stops/platforms.js'))['stops'].items()
        for edges in ([(x / 1e5, y / 1e5) for x, y, *_ in raw],)
        for c in ((sum(e[0] for e in edges) / len(edges), sum(e[1] for e in edges) / len(edges)),)
    }


def localize_thumbs(db, out_dir, cache):
    tdir = join(out_dir, 'thumbs')
    os.makedirs(tdir, exist_ok=True)
    have = {f[:-5] for f in os.listdir(tdir) if f.endswith('.webp')}
    made = {thumb_original(r[4]): thumb_hash(r[4]) for r in _db_refs(db) if thumb_hash(r[4]) in have}
    n, used = Counter(), set()
    ckey = lambda ref: (
        'pnx-' + (f"{m.group(1).replace('/', '')}-{m.group(2)}" if m.lastindex == 2 else m.group(1))
        if ref.startswith('p:')
        and (
            m := re.search(r'/derivat\w*/(\w\w/\w\w/\w\w/\w\w)/([\w-]+)/', ref[2:])
            or re.search(r'/pictures/([0-9a-f-]{36})/', ref[2:])
        )
        else _sha1(ref[2:])
    )
    for r in _db_refs(db):
        orig = thumb_original(r[4])
        host = urllib.parse.urlsplit(orig[2:]).hostname or '' if orig[:2] in ('p:', 'u:') else ''
        if not host or host in THUMB_KEEP_HOSTS:
            continue
        if not THUMB_LICENCE_OK.match(r[6] or ''):
            r[4], n['licence'] = orig, n['licence'] + 1
            continue
        if orig not in made:
            made[orig], cpath = None, _img_cache(ckey(orig), cache)
            try:
                if not exists(cpath):
                    polite(host, 1.0)
                    _write_cache(cpath, http_get(orig[2:], ua='Mozilla/5.0 (compatible; stop-thumbs/1.0)', retries=5))
                body = to_webp(open(cpath, 'rb').read(), crop_wh=(THUMB_W, THUMB_H), quality=THUMB_Q)
                if (h := hashlib.sha256(body).hexdigest()[:THUMB_HASH_LEN]) not in have:
                    atomic_write(join(tdir, h + '.webp'), body, binary=True)
                    have.add(h)
                    n['new'] += 1
                made[orig] = h
            except Exception as e:
                log('  !', orig[:120], str(e)[:80])
        h = made[orig]
        r[4], n['copied' if h else 'failed'] = f't:{h}:{orig}' if h else orig, n['copied' if h else 'failed'] + 1
        if h:
            used.add(h)
    for h in have - used:
        os.remove(join(tdir, h + '.webp'))
    size = sum(os.path.getsize(join(tdir, h + '.webp')) for h in used)
    log(
        f'thumbs: {n["copied"]} refs on {len(used)} copies ({size / 1e6:.1f} MB; {n["new"]} new, {len(have - used)} removed)'
    )
    return n


def copy_event_images(specs):
    pat = re.compile(r'"image":("https?://[^"]+")')
    for spec in specs or ['data/events/community-programmes.js:community', 'data/events/swiss-workshops.js:workshops']:
        name, folder = spec.split(':')
        path, done, copied, lost = join(ROOT, name), {}, 0, 0
        lines = open(path, encoding='utf-8').read().split('\n')
        os.makedirs(join(ROOT, 'data/event-images', folder), exist_ok=True)
        for i, line in enumerate(lines):
            if m := pat.search(line):
                url = json.loads(m.group(1))
                if url not in done:
                    rel = f'event-images/{folder}/{hashlib.sha256(url.encode()).hexdigest()[:16]}.webp'
                    if not exists(file := join(ROOT, 'data', rel)):
                        try:
                            atomic_write(
                                file,
                                to_webp(
                                    http_get(url, ua='Mozilla/5.0 (event pictures copier)', retries=3), max_width=600
                                ),
                                binary=True,
                            )
                        except Exception as e:
                            print(f'  skip {url}: {e}', file=sys.stderr)
                        time.sleep(0.5)
                    done[url] = rel if exists(file) else None
                rel = done[url]
                copied, lost = copied + bool(rel), lost + (not rel)
                lines[i] = (
                    line.replace(m.group(0), f'"image":{json.dumps(rel)},"imageSource":{json.dumps(url)}', 1)
                    if rel
                    else re.sub(r',?"image":"https?://[^"]+"', '', line, count=1)
                )
        atomic_write(path, '\n'.join(lines))
        print(f'{name}: {copied} copied ({sum(bool(v) for v in done.values())} files), {lost} missing')


def commons_pages(params):
    out, cont, merged = [], {}, {}
    for _ in range(10):
        if not (d := try_fetch(_qs(COMMONS, {'action': 'query', **II, **params, **cont}))):
            break
        out += (d.get('query') or {}).get('pages', [])
        if not (cont := d.get('continue')):
            break
    for p in out:
        m = merged.setdefault(p['title'], {'title': p['title']})
        for k, v in p.items():
            m[k] = m.get(k, []) + [x for x in v if x not in m.get(k, [])] if isinstance(v, list) else m.get(k, v)
    return list(merged.values())


def commons_ref(p, prov, edge=None):
    ii = (p.get('imageinfo') or [{}])[0]
    if (
        not ii.get('thumburl')
        or ii.get('mime') not in ('image/jpeg', 'image/png', 'image/webp')
        or min(ii.get('width', 0), ii.get('height', 0)) < 300
    ):
        return None
    md = ii.get('extmetadata') or {}
    meta = lambda k, n=80: strip_html(md.get(k, {}).get('value', ''))[:n]
    lic = meta('LicenseShortName', 200)
    if not re.match(
        r'(?i)(cc[ -]?by|cc[ -]?by[ -]?sa|cc0|cc[ -]zero|public domain|pd\b|attribution)', lic
    ) or re.search(r'(?i)\b(nc|nd)\b', lic):
        return None
    co = (p.get('coordinates') or [{}])[0]
    return {
        'src': 'commons',
        'prov': prov,
        'edge': edge,
        'lon': co.get('lon'),
        'lat': co.get('lat'),
        'heading': None,
        'thumb': ii['thumburl'].split('?')[0],
        'page': ii.get('descriptionurl', '').split('?')[0],
        'credit': meta('Artist') or 'Wikimedia Commons',
        'licence': lic[:40],
        'date': meta('DateTimeOriginal', 10),
        'text': ' '.join([p['title'], meta('ImageDescription', 300)] + [c['title'] for c in p.get('categories', [])]),
    }


def wikidata(stops):
    out, grid, by_pos = {}, defaultdict(list), 0

    def add(uic, b):
        e = out.setdefault(uic, {'images': set(), 'cats': set()})
        e['images'].update(
            ['File:' + urllib.parse.unquote(b['img']['value'].rsplit('/', 1)[-1]).replace('_', ' ')]
            if 'img' in b
            else ()
        )
        e['cats'].update([b['cat']['value']] if 'cat' in b else ())

    sparql = lambda q: (
        (
            try_fetch(
                _qs('https://query.wikidata.org/sparql?', {'query': q, 'format': 'json'}),
                headers={'Accept': 'application/sparql-results+json'},
            )
            or {}
        )
        .get('results', {})
        .get('bindings', [])
    )
    for b in sparql(
        'SELECT ?id ?img ?cat WHERE {{ ?item wdt:P954 ?id } UNION { ?item wdt:P722 ?id } '
        'OPTIONAL { ?item wdt:P18 ?img } OPTIONAL { ?item wdt:P373 ?cat }}'
    ):
        if len(uic := re.sub(r'\D', '', b['id']['value'])) == 7 and uic.startswith('85') and uic in stops:
            add(uic, b)
    for s in stops.values():
        grid[(round(s['c'][0], 2), round(s['c'][1], 2))].append(s)
    for b in sparql(
        'SELECT ?item ?coord ?img ?cat ?label WHERE { VALUES ?cls { wd:Q55488 wd:Q548662 wd:Q2175765 wd:Q953806 '
        'wd:Q928830 wd:Q1793804 wd:Q2298537 } ?item wdt:P31 ?cls; wdt:P17 wd:Q39; wdt:P625 ?coord. '
        'FILTER NOT EXISTS { ?item wdt:P954 [] } { ?item wdt:P18 ?img } UNION { ?item wdt:P373 ?cat } '
        '?item rdfs:label ?label. FILTER(LANG(?label) IN ("de","fr","it","en")) }'
    ):
        if m := re.match(r'Point\(([-\d.]+) ([-\d.]+)\)', b['coord']['value']):
            ll, words = (float(m.group(1)), float(m.group(2))), set(norm(b['label']['value']).split())
            near = [
                s
                for dx in (-0.01, 0, 0.01)
                for dy in (-0.01, 0, 0.01)
                for s in grid[(round(ll[0] + dx, 2), round(ll[1] + dy, 2))]
            ]
            best = min(
                (s for s in near if name_tokens(s['name']) & words),
                default=None,
                key=lambda s: min(dist_m(ll, e) for e in s['edges']),
            )
            if best and min(dist_m(ll, e) for e in best['edges']) <= 80:
                add(best['uic'], b)
                by_pos += 1
    log(f'wikidata: {len(out)} stops ({by_pos} by position+name)')
    return out


def osm_tagged(bbox):
    q = (
        f'[out:json][timeout:180];nwr["public_transport"]({bbox[1]},{bbox[0]},{bbox[3]},{bbox[2]})->.s;'
        '(nwr.s["image"];nwr.s["wikimedia_commons"];nwr.s["panoramax"];nwr.s["mapillary"];);out tags center;'
    )
    try:
        d = osm_pbf.query(q)
    except (Exception, SystemExit) as e:
        log('  !', f'osm: no photo links ({e})')
        d = None
    out = [
        {
            'kind': k,
            'value': v.strip(),
            'll': (el.get('lon') or el.get('center', {}).get('lon'), el.get('lat') or el.get('center', {}).get('lat')),
            'uic': re.sub(r'\D', '', t.get('uic_ref', '')),
            'name': t.get('name', ''),
        }
        for el in (d or {}).get('elements', [])
        for t in (el.get('tags', {}),)
        for k in ('wikimedia_commons', 'image', 'panoramax', 'mapillary')
        for v in str(t.get(k, '')).split(';')
        if v.strip()
    ]
    log(f'osm: {len(out)} photo links')
    return out


def panoramax_ref(f, ei, edge, check_geom=True):
    props, assets = f.get('properties', {}), f.get('assets', {})
    sd, (lon, lat), head = (
        (assets.get('sd') or assets.get('thumb') or {}).get('href'),
        f['geometry']['coordinates'][:2],
        props.get('view:azimuth'),
    )
    if not sd or (props.get('pers:interior_orientation') or {}).get('field_of_view') == 360:
        return None
    dist = dist_m((lon, lat), edge)
    if check_geom and (head is None or not 3 <= dist <= 35 or angle_diff(bearing((lon, lat), edge), head) > 50):
        return None
    lic = next((l.get('title', '') for l in f.get('links', []) if l.get('rel') == 'license'), 'CC-BY-SA-4.0')
    who = ', '.join(p.get('name', '') for p in f.get('providers', []) if p.get('name')) or 'Panoramax'
    return {
        'src': 'panoramax',
        'prov': 'pnx',
        'edge': ei,
        'lon': lon,
        'lat': lat,
        'heading': head,
        'thumb': sd,
        'page': f'https://api.panoramax.xyz/#focus=pic&pic={f["id"]}',
        'credit': who[:80],
        'cache_key': f'pnx-{f["id"]}',
        'dist': dist,
        'licence': lic.replace('License for this object (', '').rstrip(')')[:40],
        'date': (props.get('datetime') or '')[:10],
        'text': '',
    }


def panoramax_facing(ei, edge):
    q = {'place_position': f'{edge[0]},{edge[1]}', 'place_distance': '3-35', 'place_fov_tolerance': '50', 'limit': '12'}
    return [
        r
        for f in (try_fetch(_qs(PNX, q)) or {}).get('features', [])
        if (r := panoramax_ref(f, ei, edge, check_geom=False))
    ]


def _varint(b, i):
    r = s = 0
    while True:
        c, i = b[i], i + 1
        r, s = r | ((c & 0x7F) << s), s + 7
        if c < 0x80:
            return r, i


def _fields(b):
    i = 0
    while i < len(b):
        key, i = _varint(b, i)
        f, t = key >> 3, key & 7
        if t == 0:
            v, i = _varint(b, i)
        elif t in (1, 2, 5):
            n, i = _varint(b, i) if t == 2 else (8 if t == 1 else 4, i)
            v, i = b[i : i + n], i + n
        else:
            raise ValueError('bad protobuf')
        yield f, t, v


def _packed(b):
    out, i = [], 0
    while i < len(b):
        v, i = _varint(b, i)
        out.append(v)
    return out


def mvt_points(data, z, x, y, layer_name='image'):
    out, n = [], 2**z
    for f, _, layer in _fields(data):
        if f != 3:
            continue
        lf = defaultdict(list)
        for k, _, v in _fields(layer):
            lf[k].append(v)
        if not lf[1] or lf[1][-1].decode() != layer_name:
            continue
        keys, extent = [v.decode() for v in lf[3]], lf[5][-1] if lf[5] else 4096
        values = [
            (vs[-1] if (vs := [_MVT_VAL.get(vf, lambda v: v)(vv) for vf, _, vv in _fields(lv)]) else None)
            for lv in lf[4]
        ]
        for feat in lf[2]:
            fd = {ff: _packed(fv) for ff, _, fv in _fields(feat) if ff in (2, 4)}
            tags, geom = fd.get(2, []), fd.get(4, [])
            if len(geom) >= 3 and geom[0] & 7 == 1:
                lon = (x + _zz(geom[1]) / extent) / n * 360 - 180
                lat = math.degrees(math.atan(math.sinh(math.pi * (1 - 2 * (y + _zz(geom[2]) / extent) / n))))
                out.append((lon, lat, {keys[tags[k]]: values[tags[k + 1]] for k in range(0, len(tags) - 1, 2)}))
    return out


def mapillary_points(lon, lat, token, z=14):
    dx, dy, cx, cy, res = (
        40 / (111320 * math.cos(math.radians(lat))),
        40 / 111320,
        round(lon * 1000),
        round(lat * 1000),
        [],
    )
    for tx, ty in sorted({tile_xy(lon + a, lat + b, z) for a in (-dx, dx) for b in (-dy, dy)}):
        with _mly_lock:
            lock = _mly_tile_locks.setdefault((tx, ty), threading.Lock())
        with lock:
            if (grid := _mly_tiles.get((tx, ty))) is None:
                body = try_fetch(
                    f'https://tiles.mapillary.com/maps/vtp/mly1_public/2/{z}/{tx}/{ty}?access_token={token}',
                    binary=True,
                )
                grid = defaultdict(list)
                for p in mvt_points(body, z, tx, ty) if body else []:
                    grid[(round(p[0] * 1000), round(p[1] * 1000))].append(p)
                _mly_tiles[(tx, ty)] = grid
        res += [p for gx in (-1, 0, 1) for gy in (-1, 0, 1) for p in grid.get((cx + gx, cy + gy), ())]
    return res


def mapillary_usable(token):
    with _mly_check:
        if MLY['ok'] is None:
            try:
                pts = mapillary_points(7.4478, 46.9480, token)
                fetch(
                    _qs(f'https://graph.mapillary.com/{pts[0][2]["id"]}?', {'access_token': token, 'fields': 'id'}),
                    cache=False,
                    tries=2,
                )
                MLY['ok'] = True
            except Exception as e:
                MLY['ok'] = False
                log(f'Mapillary unavailable ({str(e)[:60]}); continuing without.')
        return MLY['ok']


def mapillary_candidates(ei, edge, token):
    picks = [
        (-(pr.get('captured_at') or 0) / 3.15e10 + dist / 10, lon, lat, head, pr, dist)
        for lon, lat, pr in mapillary_points(edge[0], edge[1], token)
        if not pr.get('is_pano')
        and (head := pr.get('compass_angle')) is not None
        and 3 <= (dist := dist_m((lon, lat), edge)) <= 35
        and angle_diff(bearing((lon, lat), edge), head) <= 35
    ]
    out, seqs = [], set()
    for _, lon, lat, head, pr, dist in sorted(picks, key=lambda x: x[0]):
        if not ((seq := pr.get('sequence_id')) and seq in seqs):
            seqs.add(seq)
            out.append(
                {
                    'src': 'mapillary',
                    'prov': 'mly',
                    'edge': ei,
                    'lon': lon,
                    'lat': lat,
                    'heading': head,
                    'id': str(pr['id']),
                    'page': f'https://www.mapillary.com/app/?pKey={pr["id"]}',
                    'licence': 'CC-BY-SA-4.0',
                    'date': datetime.datetime.fromtimestamp((pr.get('captured_at') or 0) / 1000, datetime.UTC).strftime(
                        '%Y-%m-%d'
                    ),
                    'text': '',
                    'dist': dist,
                    'cache_key': f'mly-{pr["id"]}',
                }
            )
            if len(out) >= MAX_STREET_PER_EDGE:
                break
    return out


def mapillary_links(refs, token, thumb_field='thumb_256_url'):
    ids, base = sorted({r['id'] for r in refs}), 'https://graph.mapillary.com/images?'
    info = {
        str(im['id']): im
        for i in range(0, len(ids), 50)
        for im in (
            try_fetch(
                _qs(
                    base,
                    {
                        'access_token': token,
                        'image_ids': ','.join(ids[i : i + 50]),
                        'fields': f'id,{thumb_field},creator',
                    },
                )
            )
            or {}
        ).get('data', [])
    }
    return [
        r
        for r in refs
        if (im := info.get(r['id']))
        and im.get(thumb_field)
        and not r.update(thumb=im[thumb_field], credit=((im.get('creator') or {}).get('username') or 'Mapillary')[:80])
    ]


def commons_filter(stop, pages):
    toks = name_tokens(stop['name'])
    town_only = ',' not in stop['name'] or not (set(norm(stop['name'].split(',')[-1]).split()) & toks)
    cats_found, refs = set(), []
    for p in pages:
        ref = commons_ref(p, 'geo')
        if (
            not ref
            or ref['lon'] is None
            or (ref['date'][:4].isdigit() and int(ref['date'][:4]) < 2008)
            or any(w in (padded := ' ' + (text := norm(ref['text'])) + ' ') for w in _RW)
        ):
            continue
        named = any(t in text.split() for t in toks) and (not town_only or bool(_ST_WORD.search(text)))
        transit, me = any(w in padded for w in _TW), min(dist_m((ref['lon'], ref['lat']), e) for e in stop['edges'])
        cats_found.update(
            c['title'][9:]
            for c in p.get('categories', [])
            if (ct := norm(c['title'][9:]))
            and toks <= set(ct.split())
            and _CAT_OK.search(ct)
            and not _CAT_BAD.search(ct)
            and (not town_only or _ST_WORD.search(ct))
        )
        if (named and (transit or me < 60)) or (transit and me < 30):
            refs.append({**ref, 'score': (2 if named else 0) + (1 if transit else 0) - me / 60})
    return sorted(refs, key=lambda x: -x['score'])[:MAX_GEO_PER_STOP], cats_found


def commons_category(cat, limit=12):
    pages = commons_pages(
        {'generator': 'categorymembers', 'gcmtitle': 'Category:' + cat, 'gcmtype': 'file', 'gcmlimit': str(limit)}
    )
    return [r for p in pages if (r := commons_ref(p, 'cat'))]


def commons_files(titles, prov):
    titles = list(titles)
    return [
        r
        for i in range(0, len(titles), 40)
        for p in commons_pages({'titles': '|'.join(titles[i : i + 40])})
        if (r := commons_ref(p, prov))
    ]


def dedup_refs(refs):
    seen, out = set(), []
    for r in sorted(refs, key=lambda r: PROV_ORDER[r['prov']]):
        if (k := r.get('cache_key') or r['thumb'].rsplit('/', 1)[-1]) not in seen:
            seen.add(k)
            out.append(r)
    return out[:MAX_PER_STOP]


def _commons_for_stop(stop, w, geo_pages, wd_refs):
    geo, cats = commons_filter(stop, geo_pages)
    return (
        wd_refs + [r for cat in sorted((w['cats'] if w else set()) | cats)[:2] for r in commons_category(cat)[:6]] + geo
    )


def collect(stop, wd, osm, token):
    uic, w = stop['uic'], wd.get(stop['uic'])
    pages = commons_pages(
        {
            'generator': 'geosearch',
            'ggsnamespace': '6',
            'ggscoord': f'{stop["c"][1]}|{stop["c"][0]}',
            'ggsradius': str(_stop_r(stop)),
            'ggslimit': '100' if stop['mode'] == 't' else '40',
        }
    )
    refs = _commons_for_stop(stop, w, pages, commons_files(w['images'], 'wd') if w else [])
    for o in osm:
        if (
            o['kind'] in ('wikimedia_commons', 'image')
            and (
                o['uic'] == uic
                or (
                    o['ll'][0]
                    and min(dist_m(o['ll'], e) for e in stop['edges']) < 25
                    and name_tokens(stop['name']) & set(norm(o['name']).split())
                )
            )
            and (m := re.search(r'(?:^|/wiki/)File:([^?#]+)$', o['value']))
        ):
            refs += commons_files(['File:' + urllib.parse.unquote(m.group(1)).replace('_', ' ')], 'osm')
    for ei, edge in enumerate(_street_edges(stop)):
        mly = (
            mapillary_links(mapillary_candidates(ei, edge, token), token, 'thumb_1024_url')
            if token and mapillary_usable(token)
            else []
        )
        refs += sorted(panoramax_facing(ei, edge) + mly, key=lambda x: (x['src'] != 'mapillary', x.get('dist', 20)))[
            :MAX_STREET_PER_EDGE
        ]
    return dedup_refs(refs)


class Embedder:
    def __init__(self):
        import numpy as np, onnxruntime as ort

        self.np, self.mean, self.std = np, np.array(MEAN, dtype=np.float32), np.array(STD, dtype=np.float32)
        path = join(CACHE, 'model', MODEL_REV, os.path.basename(MODEL_FILE))
        if not exists(path):
            log('downloading', MODEL_REPO, MODEL_FILE)
            body = fetch(
                f'https://github.com/justmycode37/Santiago-de-Claude/releases/download/models/{MODEL_SHA256}.onnx',
                binary=True,
                cache=False,
            )
            if hashlib.sha256(body).hexdigest() != MODEL_SHA256:
                sys.exit(f'{MODEL_FILE}: SHA-256 mismatch')
            os.makedirs(os.path.dirname(path), exist_ok=True)
            open(path, 'wb').write(body)
        self.sess = ort.InferenceSession(path, providers=['CPUExecutionProvider'])

    def prep(self, data):
        from PIL import Image, ImageOps

        im = ImageOps.exif_transpose(Image.open(io.BytesIO(data))).convert('RGB')
        s = INPUT / min(im.size)
        nw, nh = max(INPUT, round(im.width * s)), max(INPUT, round(im.height * s))
        l, t = (nw - INPUT) // 2, (nh - INPUT) // 2
        a = (
            self.np.asarray(
                im.resize((nw, nh), Image.BILINEAR).crop((l, t, l + INPUT, t + INPUT)), dtype=self.np.float32
            )
            / 255.0
        )
        return ((a - self.mean) / self.std).transpose(2, 0, 1)

    def embed(self, arrays):
        out = self.sess.run(None, {'pixel_values': self.np.stack(arrays).astype(self.np.float32)})[0]
        return self.np.concatenate(
            [x / self.np.linalg.norm(x, axis=1, keepdims=True) for x in (out[:, 0], out[:, 1:].mean(axis=1))], axis=1
        ) / math.sqrt(2)


def emb_cache():
    global _emb
    with _emb_lock:
        if _emb is None:
            _emb = {
                k: b
                for path in sorted(glob.glob(join(CACHE, 'emb768*.tsv')))
                for line in open(path, encoding='utf-8')
                for k, _, b in (line.rstrip('\n').partition('\t'),)
                if len(b) == 1024
            }
        return _emb


def _quant8(v):
    import numpy as np

    return _b64e(np.round(v / np.abs(v).max() * 127).astype(np.int8))


def _dequant8(b):
    import numpy as np

    v = np.frombuffer(base64.b64decode(b), dtype=np.int8).astype(np.float32)
    return v / np.linalg.norm(v)


def fingerprint(refs_by_stop, embedder):
    cache = emb_cache()
    jobs = [
        (uic, r)
        for uic, refs in refs_by_stop.items()
        for r in refs
        if 'v' not in r and not ((b := cache.get(photo_key(r))) and not r.update(v=_dequant8(b)))
    ]
    log(f'fingerprinting {len(jobs)} new photos')

    def get_img(ref):
        try:
            if exists(p := _img_cache(photo_key(ref))):
                return open(p, 'rb').read()
            if body := try_fetch(ref['thumb'], binary=True, cache=False):
                _write_cache(p, body)
            return body
        except Exception as e:
            log(f'  ! photo {photo_key(ref)}: {e}')

    with cf.ThreadPoolExecutor(16) as pool:
        for i in range(0, len(jobs), 64):
            chunk, arrays, keep = jobs[i : i + 64], [], []
            for (_, r), d in zip(chunk, pool.map(lambda j: get_img(j[1]), chunk)):
                try:
                    arrays.append(embedder.prep(d))
                    keep.append(r)
                except Exception:
                    r['bad'] = True
            if arrays:
                os.makedirs(CACHE, exist_ok=True)
                with _emb_lock, open(EMB_OUT, 'a', encoding='utf-8') as f:
                    for r, v in zip(keep, embedder.embed(arrays)):
                        r['v'], k = v, photo_key(r)
                        cache[k] = b = _quant8(v)
                        f.write(f'{k}\t{b}\n')
    failed = {uic for uic, refs in refs_by_stop.items() if any(r.get('v') is None for r in refs)}
    refs_by_stop.update({u: [r for r in rs if r.get('v') is not None] for u, rs in refs_by_stop.items()})
    return failed


def pca(vectors=None):
    global _pca
    import numpy as np

    if _pca is None:
        if p := read_out('pca.js'):
            dec = lambda k, dt: np.frombuffer(base64.b64decode(p[k]), dtype=dt)
            _pca = (
                dec('mean', np.float32),
                dec('w', np.int8).astype(np.float32).reshape(768, p['k']) * dec('scale', np.float32),
                p,
            )
        elif vectors is not None:
            if len(vectors) < 2 * PCA_K:
                raise SystemExit(f'only {len(vectors)} photos: need >= {2 * PCA_K} for PCA')
            X = np.stack(vectors).astype(np.float32)
            mean = X.mean(0)
            w = np.linalg.svd(X - mean, full_matrices=False)[2][:PCA_K].T.astype(np.float32)
            scale = (np.abs(w).max(0) / 127).astype(np.float32)
            wq = np.round(w / scale).astype(np.int8)
            _pca = (
                mean,
                wq.astype(np.float32) * scale,
                {'k': int(w.shape[1]), 'n': len(vectors), 'mean': _b64e(mean), 'w': _b64e(wq), 'scale': _b64e(scale)},
            )
            log(f'fitted {PCA_K}-value PCA on {len(vectors)} photos')
    return _pca


def project(v):
    import numpy as np

    mean, w, _ = pca()
    return _quant8((y := (v - mean) @ w) / (np.linalg.norm(y) or 1))


def compact_ref(r):
    s, th = r['src'], r.get('thumb') or ''
    return (
        'c:' + th.split('/commons/thumb/', 1)[1]
        if s == 'commons' and '/commons/thumb/' in th
        else 'p:' + th
        if s == 'panoramax'
        else 'm:' + r['page'].rsplit('=', 1)[-1]
        if s == 'mapillary'
        else 'u:' + (th or r.get('page') or '')
    )


def load_db():
    pdir = join(OUT, 'p')
    return {
        key: {
            's': {uic: [r for r in refs if r[1] not in DROPPED] for uic, refs in d.get('s', {}).items()},
            'd': d.get('d', {}),
        }
        for name in (sorted(os.listdir(pdir)) if os.path.isdir(pdir) else ())
        if name.endswith('.js')
        for key, data in _TILE_LINE.findall(open(join(pdir, name), encoding='utf-8').read())
        for d in (json.loads(data),)
    }


def save_db(db):
    pdir, done, split = join(OUT, 'p'), {}, set()
    os.makedirs(pdir, exist_ok=True)
    cur = {
        (0, *map(int, k.split('_'))): [
            (k, f'STOP_IMAGES_TILE({json.dumps(k)},{json.dumps(t, ensure_ascii=False, separators=(",", ":"))});\n')
        ]
        for k, tile in db.items()
        for t in (
            {
                's': {u: v for u, v in tile.get('s', {}).items() if v},
                'd': {u: v for u, v in tile.get('d', {}).items() if v},
            },
        )
        if t['s'] or t['d']
    }
    for level in range(1, PACK_LEVELS + 1):
        groups = defaultdict(list)
        for (_, a, b), lines in cur.items():
            groups[(a >> 1, b >> 1)].append(((level - 1, a, b), lines))
        cur, split = {}, {(a >> 1, b >> 1) for a, b in split}
        for (a, b), parts in groups.items():
            if (a, b) not in split and sum(len(l.encode()) for _, ls in parts for _, l in ls) <= PACK_BYTES:
                cur[(level, a, b)] = [x for _, ls in parts for x in ls]
            else:
                done.update(parts)
                split.add((a, b))
    done.update(cur)
    files = {f'{lv}_{a}_{b}': sorted(lines) for (lv, a, b), lines in done.items()}
    for name, lines in files.items():
        path, text = join(pdir, name + '.js'), ''.join(l for _, l in lines)
        if not exists(path) or open(path, encoding='utf-8').read() != text:
            atomic_write(path, text)
    for name in (n for n in os.listdir(pdir) if n.endswith('.js') and n[:-3] not in files):
        os.remove(join(pdir, name))
    tiles = {k: len(t['s']) for k, t in sorted(db.items()) if t['s'] or t['d']}
    n_stops, n_lines, counts = (
        sum(len(t['s']) for t in db.values()),
        sum(len(t['d']) for t in db.values()),
        Counter(r[1] for r in _db_refs(db)),
    )
    size = sum(len(l.encode()) for ls in files.values() for _, l in ls)
    index = {
        **read_out('index.js'),
        'v': 2,
        'date': datetime.date.today().isoformat(),
        'tile': TILE,
        'tiles': tiles,
        'packs': sorted(files),
        'model': {
            'repo': MODEL_REPO,
            'rev': MODEL_REV,
            'file': MODEL_FILE,
            'sha256': MODEL_SHA256,
            'input': INPUT,
            'mean': MEAN,
            'std': STD,
            'desc': 'cls+meanpatch l2, /sqrt2, minus pca.mean, x pca.w*scale, l2',
        },
        'photos': dict(counts),
        'stops': n_stops,
        'stops_with_lines': n_lines,
        'bytes': size,
    }
    if pca():
        write_js(join(OUT, 'pca.js'), '// Generated by tools/build_stop_images.py\nwindow.STOP_IMAGES_PCA = ', pca()[2])
    write_js(join(OUT, 'index.js'), '// Generated by tools/build_stop_images.py\nwindow.STOP_IMAGES_INDEX = ', index)
    log(
        f'database: {n_stops} stops ({sum(counts.values())} photos: {dict(counts)}), {n_lines} with lines, {size / 1e6:.1f} MB'
    )


def write(refs_by_stop, stops, keep_srcs=(), lines_by_stop=None, keep_all=()):
    db, vectors = load_db(), [r['v'] for refs in refs_by_stop.values() for r in refs]
    if pca() is None and vectors:
        pca(vectors)
    by_tile = defaultdict(list)
    for uic in set(refs_by_stop) | set(lines_by_stop or {}):
        by_tile[tile_key(*stops[uic]['c'])].append(uic)
    for key, uics in by_tile.items():
        tile = db.setdefault(key, {'s': {}, 'd': {}})
        for uic in uics:
            if uic in refs_by_stop:
                refs = [
                    [
                        r['src'],
                        r['prov'],
                        r['edge'],
                        round(r['heading']) if r['heading'] is not None else None,
                        compact_ref(r),
                        r['credit'],
                        r['licence'],
                        project(r['v']),
                    ]
                    for r in refs_by_stop[uic]
                ]
                refs_new = {x[4] for x in refs}
                tile['s'][uic] = refs + [
                    x
                    for x in tile['s'].get(uic, [])
                    if (uic in keep_all or x[0] in keep_srcs) and thumb_original(x[4]) not in refs_new
                ]
            if lines_by_stop and uic in lines_by_stop:
                tile['d'][uic] = lines_by_stop[uic]
    localize_thumbs(db, OUT, CACHE)
    save_db(db)
    log(f'wrote {len(by_tile)} tiles')


def _box_query(fn, box, limit, max_depth, depth=0):
    rows = fn(box)
    if len(rows) >= limit and depth < max_depth:
        mx, my = (box[0] + box[2]) / 2, (box[1] + box[3]) / 2
        qs = [(box[0], box[1], mx, my), (mx, box[1], box[2], my), (box[0], my, mx, box[3]), (mx, my, box[2], box[3])]
        return [r for q in qs for r in _box_query(fn, q, limit, max_depth, depth + 1)]
    return rows


def collect_tile(group, wd, token):
    _stop_state.failed = False
    try:
        lons, lats = zip(*(e for s in group for e in (*s['edges'], s['c'])))
        pad, k = max(_stop_r(s) for s in group) / 111320, math.cos(math.radians(sum(lats) / len(lats)))
        box = (min(lons) - pad / k, min(lats) - pad, max(lons) + pad / k, max(lats) + pad)
        rows = _box_query(
            lambda b: (
                (
                    try_fetch(
                        _qs(
                            COMMONS,
                            {
                                'action': 'query',
                                'list': 'geosearch',
                                'gsnamespace': '6',
                                'gsbbox': f'{b[3]}|{b[0]}|{b[1]}|{b[2]}',
                                'gslimit': '500',
                                'format': 'json',
                            },
                        )
                    )
                    or {}
                ).get('query')
                or {}
            ).get('geosearch', []),
            box,
            500,
            4,
        )
        near = {
            st['uic']: [
                t
                for d, t in sorted((dist_m(st['c'], (r['lon'], r['lat'])), r['title']) for r in rows)
                if d <= _stop_r(st)
            ][: 100 if st['mode'] == 't' else 40]
            for st in group
        }
        titles = sorted(
            {t for ts in near.values() for t in ts}
            | {t for st in group if (w := wd.get(st['uic'])) for t in w['images']}
        )
        pages = {
            pg['title']: pg
            for i in range(0, len(titles), 50)
            for pg in commons_pages({'titles': '|'.join(titles[i : i + 50])})
        }
        pnx = _box_query(
            lambda b: (try_fetch(_qs(PNX, {'bbox': f'{b[0]},{b[1]},{b[2]},{b[3]}', 'limit': '1000'})) or {}).get(
                'features', []
            ),
            box,
            1000,
            3,
        )
        per_stop = {
            st['uic']: (
                _commons_for_stop(
                    st,
                    w,
                    [pages[t] for t in near[st['uic']] if t in pages],
                    [x for t in w['images'] if t in pages and (x := commons_ref(pages[t], 'wd'))] if w else [],
                ),
                [
                    (
                        sorted((x for f in pnx if (x := panoramax_ref(f, ei, edge))), key=lambda x: x['dist']),
                        mapillary_candidates(ei, edge, token) if token and MLY['ok'] else [],
                    )
                    for ei, edge in enumerate(_street_edges(st))
                ],
            )
            for st in group
            for w in (wd.get(st['uic']),)
        }
        mly_all = [r for _, street in per_stop.values() for _, mly in street for r in mly]
        linked = {id(r) for r in mapillary_links(mly_all, token)} if mly_all else set()
        out = {
            uic: dedup_refs(
                refs
                + [r for got, mly in street for r in ([x for x in mly if id(x) in linked] + got)[:MAX_STREET_PER_EDGE]]
            )
            for uic, (refs, street) in per_stop.items()
        }
        return out, not _stop_state.failed
    except Exception as e:
        log(f'  ! tile {tile_key(*group[0]["c"])}: {e}')
        return {}, False


def _flush_chunk(chunk, incomplete, stops, embedder, token, ckpt):
    incomplete = set(incomplete) | fingerprint(chunk, embedder)
    write(chunk, stops, keep_srcs=() if token and MLY['ok'] else ('mapillary',), keep_all=incomplete)
    os.makedirs(CACHE, exist_ok=True)
    with open(ckpt, 'a') as f:
        f.writelines(f'{u}\n' for u in chunk if u not in incomplete)


def run_fast(todo, wd, token, embedder, ckpt, workers):
    groups = defaultdict(list)
    for st in todo:
        groups[tile_key(*st['c'])].append(st)
    keys, t0, done_stops = sorted(groups), time.time(), 0
    if token:
        mapillary_usable(token)

    def finish(part, got, upto):
        nonlocal done_stops
        chunk = {st['uic']: refs[st['uic']] for g, (refs, _) in zip(part, got) for st in g if st['uic'] in refs}
        _flush_chunk(
            chunk,
            {st['uic'] for g, (_, ok) in zip(part, got) if not ok for st in g},
            stops_global,
            embedder,
            token,
            ckpt,
        )
        done_stops += sum(len(g) for g in part)
        log(f'{done_stops}/{len(todo)} stops ({upto}/{len(keys)} tiles), {(time.time() - t0) / done_stops:.2f} s/stop')

    with cf.ThreadPoolExecutor(1) as writer, cf.ThreadPoolExecutor(workers) as pool:
        pending = None
        for i in range(0, len(keys), 64):
            part = [groups[k] for k in keys[i : i + 64]]
            got = list(pool.map(lambda g: collect_tile(g, wd, token), part))
            if pending:
                pending.result()
            pending = writer.submit(finish, part, got, i + len(part))
            if len(_mly_tiles) > 120:
                with _mly_lock:
                    for key in list(_mly_tiles)[:60]:
                        _mly_tiles.pop(key, None)
        if pending:
            pending.result()


def build_lines(stops, zip_path, max_lines=10, max_dests=6):
    import zipfile

    z = zipfile.ZipFile(zip_path)

    def rows(name):
        with z.open(name) as f:
            yield from csv.DictReader(io.TextIOWrapper(f, encoding='utf-8-sig'))

    where = {
        r['stop_id']: (st['uic'], i if d[i] <= 3 and sorted(d)[1:2] != [d[i]] else None)
        for r in rows('stops.txt')
        if (st := stops.get(r.get('didok', ''))) and r.get('location_type') != '1'
        for d in ([dist_m((float(r['stop_lon']), float(r['stop_lat'])), e) for e in st['edges']],)
        for i in (min(range(len(d)), key=d.__getitem__),)
    }
    line_of, pairs = {r['route_id']: r['route_short_name'] for r in rows('routes.txt')}, {}
    trip = {
        r['trip_id']: pairs.setdefault((line_of.get(r['route_id'], ''), r.get('trip_headsign', '')), len(pairs))
        for r in rows('trips.txt')
    }
    pair_list, counts = list(pairs), defaultdict(Counter)
    with z.open('stop_times.txt') as f:
        hdr = [h.strip('"') for h in f.readline().decode('utf-8-sig').strip().split(',')]
        ti, si, pi = (
            hdr.index('trip_id'),
            hdr.index('stop_id'),
            hdr.index('pickup_type') if 'pickup_type' in hdr else None,
        )
        for raw in f:
            parts = raw.decode('utf-8').rstrip().split(',')
            if (
                (w := where.get(parts[si].strip('"')))
                and (pi is None or parts[pi].strip('"') != '1')
                and (p := trip.get(parts[ti].strip('"'))) is not None
            ):
                counts[w][p] += 1
    out = defaultdict(list)
    for (uic, edge), c in counts.items():
        lines, dests, here = Counter(), Counter(), {norm(stops[uic]['name']), norm(stops[uic]['name'].split(',')[-1])}
        for (line, dest), k in ((pair_list[p], k) for p, k in c.items()):
            if not (dest and (norm(dest) in here or norm(dest.split(',')[-1]) in here)):
                lines.update({line: k} if line else ())
                dests.update({dest: k} if dest else ())
        out[uic].append(
            [
                edge,
                ' '.join(l for l, _ in lines.most_common(max_lines)),
                '|'.join(d for d, _ in dests.most_common(max_dests)),
            ]
        )
    write({}, stops, lines_by_stop=out)


def calibrate(stops):
    import numpy as np

    vecs = {u: [(r[1], _dequant8(r[7])) for r in refs] for tile in load_db().values() for u, refs in tile['s'].items()}
    same, other, res, uics = [], [], [], [u for u in vecs if u in stops]
    for u in uics:
        near = [w for w in uics if dist_m(stops[u]['c'], stops[w]['c']) <= 300]
        for i, (_, a) in enumerate(vecs[u]):
            best = {}
            for w in near:
                if sims := [float(a @ b) for j, (_, b) in enumerate(vecs[w]) if not (w == u and j == i)]:
                    best[w] = max(sims)
                    (same if w == u else other).extend(sims)
            if len(best) >= 2 and u in best:
                r = sorted(best.items(), key=lambda x: -x[1])
                res.append((r[0][0] == u, r[0][1], r[0][1] - r[1][1]))
    pct = lambda x: ' / '.join(f'{np.percentile(x, p):.2f}' for p in (25, 50, 75)) if x else '-'
    log(
        f'{len(vecs)} stops, {sum(map(len, vecs.values()))} photos; same={pct(same)}, other={pct(other)}, acc={np.mean([x[0] for x in res]):.0%}'
    )


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    for k, kw in [
        ('--area', {'choices': sorted(AREAS)}),
        ('--bbox', {}),
        ('--mapillary-token-file', {}),
        *[(f, {'action': 'store_true'}) for f in ('--all', '--calibrate', '--fast', '--resume', '--thumbs')],
        ('--modes', {'default': 't,m,b,s,c'}),
        ('--limit', {'type': int, 'default': 0}),
        ('--workers', {'type': int, 'default': 12}),
        ('--gtfs', {'metavar': 'ZIP'}),
        ('--event-images', {'nargs': '*', 'metavar': 'FILE:FOLDER'}),
    ]:
        ap.add_argument(k, **kw)
    a = ap.parse_args()
    if a.event_images is not None:
        return copy_event_images(a.event_images)
    if a.thumbs:
        db = load_db()
        localize_thumbs(db, OUT, CACHE)
        return save_db(db)
    if a.calibrate:
        return calibrate(load_stops())
    if a.gtfs:
        return build_lines(load_stops(), a.gtfs)
    bbox = (
        AREAS.get(a.area)
        if a.area
        else tuple(map(float, a.bbox.split(',')))
        if a.bbox
        else (5.9, 45.8, 10.5, 47.85)
        if a.all
        else None
    )
    if not bbox:
        ap.error('give --area, --bbox or --all')
    token = (
        open(a.mapillary_token_file).read().strip() if a.mapillary_token_file else os.environ.get('MAPILLARY_TOKEN', '')
    )
    stops, modes = load_stops(), set(a.modes.split(','))
    todo = sorted(
        (
            s
            for s in stops.values()
            if s['mode'] in modes and bbox[0] <= s['c'][0] <= bbox[2] and bbox[1] <= s['c'][1] <= bbox[3]
        ),
        key=lambda s: (s['mode'] != 't', s['uic']),
    )[: a.limit or None]
    done_before = (
        {u for p in glob.glob(join(CACHE, 'done-*.txt')) for u in open(p).read().split()} if a.resume else set()
    )
    todo = [s for s in todo if s['uic'] not in done_before]
    ckpt = join(CACHE, 'done-' + _sha1(f'{bbox}|{a.modes}|{bool(token)}')[:12] + '.txt')
    wd, osm, embedder = wikidata(stops), ([] if a.fast else osm_tagged(bbox)), Embedder()
    if a.fast:
        stops_global.update(stops)
        return run_fast(todo, wd, token, embedder, ckpt, a.workers)

    def safe_one(s):
        _stop_state.failed = False
        try:
            return collect(s, wd, osm, token), not _stop_state.failed
        except Exception as e:
            log(f'  ! {s["uic"]}: {e}')
            return None, False

    with cf.ThreadPoolExecutor(a.workers) as pool:
        for i in range(0, len(todo), 200):
            part = todo[i : i + 200]
            got = list(pool.map(safe_one, part))
            _flush_chunk(
                {s['uic']: refs for s, (refs, _) in zip(part, got) if refs is not None},
                {s['uic'] for s, (_, ok) in zip(part, got) if not ok},
                stops,
                embedder,
                token,
                ckpt,
            )
            log(f'{min(i + 200, len(todo))}/{len(todo)} stops')


if __name__ == '__main__':
    main()
