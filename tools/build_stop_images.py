#!/usr/bin/env python3
"""Build stop-images/ (Scan mode reference-photo database + thumbnails), plus event-images copier.

Usage:
  python3 tools/build_stop_images.py --area bern | --bbox W,S,E,N | --all [--modes t,m,b,s,c] [--fast] [--resume]
  python3 tools/build_stop_images.py --gtfs GTFS.zip
  python3 tools/build_stop_images.py --thumbs
  python3 tools/build_stop_images.py --calibrate
  python3 tools/build_stop_images.py --event-images [community-programmes.js:community swiss-workshops.js:workshops]
"""
import argparse, base64, concurrent.futures as cf, csv, datetime, glob, hashlib, html, io, json, math, os, re
import struct, sys, threading, time, unicodedata, urllib.error, urllib.parse, urllib.request
from collections import Counter, defaultdict

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import osm_pbf  # noqa: E402
from tool_lib import ROOT, http_get, to_webp  # noqa: E402

OUT = os.path.join(ROOT, 'stop-images')
CACHE = os.path.join(os.path.expanduser('~'), '.cache', 'stopvision')
UA = 'santiago-de-claude-stop-images/1.0 (open-source transit app; https://github.com/justmycode37/Santiago-de-Claude)'

MODEL_REPO = 'onnx-community/dinov2-small'
MODEL_REV = '8b1f705a3a7f6f062f6bdd21986c1583d3ef105d'
MODEL_FILE = 'onnx/model_quantized.onnx'
MODEL_SHA256 = 'c179f8f7f592449c4c1bca4cd124a7538021428c5ffb89afde9503935b197efb'
INPUT, MEAN, STD = 224, (0.485, 0.456, 0.406), (0.229, 0.224, 0.225)
AREAS = {
    'bern': (7.36, 46.92, 7.50, 46.98), 'zurich': (8.45, 47.32, 8.62, 47.44), 'basel': (7.54, 47.52, 7.64, 47.59),
    'geneva': (6.08, 46.17, 6.20, 46.24), 'lausanne': (6.57, 46.50, 6.68, 46.56), 'luzern': (8.26, 47.03, 8.34, 47.07),
    'winterthur': (8.68, 47.48, 8.77, 47.52), 'stgallen': (9.33, 47.40, 9.42, 47.45), 'lugano': (8.92, 45.98, 8.98, 46.03),
}
MAX_PER_STOP, MAX_GEO_PER_STOP, MAX_STREET_PER_EDGE = 10, 4, 3
TRANSIT_WORDS = ('tram', 'bus', 'haltestelle', 'station', 'bahnhof', 'gare', 'stazione', 'fermata', 'arret', 'arrêt',
                 'perron', 'gleis', 'platform', 'quai', 'binario', 'kante', 'trolleybus', 'postauto', 'sbb', 'cff',
                 'ffs', 'bls', 'rhb', 'vbz', 'bernmobil', 'tpg', 'bvb', 'tl ', 'metro', 'funicular', 'standseilbahn',
                 'ferry', 'schiff', 'debarcadere', 'débarcadère', 'landungssteg', 'stop')
REJECT_WORDS = ('map', 'karte', 'plan ', 'logo', 'diagram', 'fahrplan', 'timetable', 'coat of arms', 'wappen',
                'interior', 'innenraum', 'cab ', 'führerstand', 'model', 'modell', 'museum', 'historic', 'history of',
                'postcard', 'postkarte', 'drawing', 'zeichnung', 'aerial', 'luftbild', 'night sky')
GAPS = {'tiles.mapillary.com': 0.1, 'commons.wikimedia.org': 0.25, 'upload.wikimedia.org': 0.25,
        'query.wikidata.org': 1.0, 'api.panoramax.xyz': 0.2, 'graph.mapillary.com': 0.02}
TILE, PCA_K, PACK_BYTES, PACK_LEVELS, DROPPED = 0.02, 128, 64_000, 5, {'sbb'}
THUMB_W, THUMB_H, THUMB_Q, THUMB_HASH_LEN = 112, 84, 80, 16
THUMB_LICENCE_OK = re.compile(r'^\s*(cc[- ]?by(?:[- ]sa)?(?:[- ]\d\.\d)?|cc0(?:[- ]1\.0)?|public domain|pd)\s*$', re.I)
THUMB_KEEP_HOSTS = ('upload.wikimedia.org', 'commons.wikimedia.org')
THUMB_REF = re.compile(r'^t:([0-9a-f]{%d}):(.*)$' % THUMB_HASH_LEN, re.S)
_TILE_LINE = re.compile(r'^STOP_IMAGES_TILE\("([\d_]+)",(.*)\);$', re.M)
PROV_ORDER = {'wd': 1, 'osm': 2, 'cat': 3, 'mly': 4, 'pnx': 5, 'geo': 6}
COMMONS = 'https://commons.wikimedia.org/w/api.php?'
II = dict(prop='imageinfo|categories|coordinates', iiprop='url|extmetadata|size|mime', iiurlwidth='500',
          iiextmetadatafilter='Artist|LicenseShortName|DateTimeOriginal|ImageDescription', clshow='!hidden',
          cllimit='max', colimit='max', format='json', formatversion='2')

_last, _lock, _stop_state = {}, threading.Lock(), threading.local()
_mly_tiles, _mly_lock, _mly_tile_locks, _mly_check, MLY = {}, threading.Lock(), {}, threading.Lock(), {'ok': None}
_emb, _emb_lock, _pca, stops_global = None, threading.Lock(), None, {}
EMB_OUT = os.path.join(CACHE, f'emb768.{os.getpid()}.tsv')


def log(*a):
    print(*a, file=sys.stderr, flush=True)


def polite(host, gap):
    with _lock:
        wait = _last.get(host, 0) + gap - time.time()
        _last[host] = max(time.time(), _last.get(host, 0) + gap)
    if wait > 0:
        time.sleep(wait)


def safe_replace(tmp, path, keep_theirs=True):
    for attempt in range(20):
        try:
            os.replace(tmp, path)
            return
        except PermissionError:
            if keep_theirs and os.path.exists(path):
                break
            time.sleep(0.1 * (attempt + 1))
    try:
        os.remove(tmp)
    except OSError:
        pass
    if not (keep_theirs and os.path.exists(path)):
        raise PermissionError(f'could not write {path}')


def atomic_write(path, text):
    tmp = f'{path}.{os.getpid()}.tmp'
    with open(tmp, 'w', encoding='utf-8') as f:
        f.write(text)
    safe_replace(tmp, path, keep_theirs=False)


def fetch(url, data=None, headers=None, cache=True, binary=False, tries=5):
    key = hashlib.sha1((url + (data.decode() if data else '')).encode()).hexdigest()
    path = os.path.join(CACHE, 'http', key[:2], key + ('.bin' if binary else '.json'))
    if cache and os.path.exists(path):
        body = open(path, 'rb').read()
        return body if binary else json.loads(body)
    host = urllib.parse.urlsplit(url).hostname or ''
    for attempt in range(tries):
        polite(host, GAPS.get(host, 0.05))
        try:
            req = urllib.request.Request(url, data=data, headers={'User-Agent': UA, **(headers or {})})
            with urllib.request.urlopen(req, timeout=90) as res:
                body = res.read()
            if not binary:
                json.loads(body)
            if cache:
                os.makedirs(os.path.dirname(path), exist_ok=True)
                tmp = f'{path}.{os.getpid()}.{threading.get_ident()}.tmp'
                open(tmp, 'wb').write(body)
                safe_replace(tmp, path)
            return body if binary else json.loads(body)
        except urllib.error.HTTPError as e:
            if e.code in (400, 401, 403, 404, 410):
                raise
            time.sleep(min(60, 2 ** attempt * 2))
        except (urllib.error.URLError, TimeoutError, ConnectionError, json.JSONDecodeError):
            time.sleep(min(60, 2 ** attempt * 2))
    raise RuntimeError(f'gave up on {url[:120]}')


def try_fetch(*a, **k):
    try:
        return fetch(*a, **k)
    except Exception as e:
        if not (isinstance(e, urllib.error.HTTPError) and e.code == 404):
            _stop_state.failed = True
        log('  !', str(e)[:160])
        return None


def norm(s):
    return re.sub(r'[^a-z0-9]+', ' ', unicodedata.normalize('NFKD', str(s)).encode('ascii', 'ignore').decode().lower()).strip()


def name_tokens(name):
    parts = [p.strip() for p in str(name).split(',')]
    generic = {'bahnhof', 'station', 'gare', 'stazione', 'post', 'dorf', 'zentrum', 'centre', 'centro', 'nord', 'sud',
               'ost', 'west', 'platz', 'strasse', 'bhf', 'sbb', 'cff', 'ffs', 'ch', 'de', 'la', 'le', 'les', 'du', 'des',
               'am', 'an', 'im', 'bei', 'via', 'b', 'st'}
    toks = {t for t in norm(parts[-1] if len(parts) > 1 else parts[0]).split() if len(t) >= 4 and t not in generic}
    return toks or {t for t in norm(parts[0]).split() if len(t) >= 4 and t not in generic}


def dist_m(a, b):
    return math.hypot((a[0] - b[0]) * math.cos(math.radians((a[1] + b[1]) / 2)), a[1] - b[1]) * 111320


def bearing(a, b):
    k = math.cos(math.radians((a[1] + b[1]) / 2))
    return (math.degrees(math.atan2((b[0] - a[0]) * k, b[1] - a[1])) + 360) % 360


def angle_diff(a, b):
    return abs((a - b + 540) % 360 - 180)


def strip_html(s):
    return re.sub(r'\s+', ' ', html.unescape(re.sub(r'<[^>]+>', ' ', s or ''))).strip()


def tile_key(lon, lat):
    return f'{math.floor(lat / TILE + 1e-9)}_{math.floor(lon / TILE + 1e-9)}'


def load_stops():
    text = open(os.path.join(ROOT, 'platforms.js'), encoding='utf-8').read()
    data = json.loads(text[text.index('{'):text.rindex('}') + 1])
    stops = {}
    for uic, (name, mode, raw) in data['stops'].items():
        edges = [(x / 1e5, y / 1e5) for x, y, *_ in raw]
        c = (sum(e[0] for e in edges) / len(edges), sum(e[1] for e in edges) / len(edges))
        stops[uic] = {'uic': uic, 'name': name, 'mode': mode, 'edges': edges, 'c': c, 'r': max(dist_m(c, e) for e in edges)}
    return stops


# ---------------------------------------------------------------- thumbnails (was stop_thumbs.py)

def thumb_original(ref):
    m = THUMB_REF.match(ref)
    return m.group(2) if m else ref


def thumb_hash(ref):
    m = THUMB_REF.match(ref)
    return m.group(1) if m else None


def localize_thumbs(db, out_dir, cache):
    tdir = os.path.join(out_dir, 'thumbs')
    os.makedirs(tdir, exist_ok=True)
    have = {f[:-5] for f in os.listdir(tdir) if f.endswith('.webp')}
    made = {thumb_original(r[4]): thumb_hash(r[4]) for tile in db.values()
            for refs in tile['s'].values() for r in refs if thumb_hash(r[4]) in have}
    n, used = Counter(), set()

    def ckey(ref):
        url = ref[2:]
        if ref.startswith('p:'):
            m = re.search(r'/derivat\w*/(\w\w)/(\w\w)/(\w\w)/(\w\w)/([\w-]+)/', url) or re.search(r'/pictures/([0-9a-f-]{36})/', url)
            if m:
                return 'pnx-' + (''.join(m.groups()[:4]) + '-' + m.group(5) if len(m.groups()) == 5 else m.group(1))
        return hashlib.sha1(url.encode()).hexdigest()

    for tile in db.values():
        for refs in tile['s'].values():
            for r in refs:
                orig = thumb_original(r[4])
                if orig[:2] not in ('p:', 'u:'):
                    continue
                host = urllib.parse.urlsplit(orig[2:]).hostname or ''
                if not host or host in THUMB_KEEP_HOSTS:
                    continue
                if not THUMB_LICENCE_OK.match(r[6] or ''):
                    r[4] = orig
                    n['licence'] += 1
                    continue
                if orig not in made:
                    made[orig] = None
                    k = ckey(orig)
                    cpath = os.path.join(cache, 'img', k[-2:], k + '.jpg')
                    data = open(cpath, 'rb').read() if os.path.exists(cpath) else None
                    if data is None:
                        try:
                            polite(host, 1.0)
                            data = http_get(orig[2:], ua='Mozilla/5.0 (compatible; stop-thumbs/1.0)', retries=5)
                            os.makedirs(os.path.dirname(cpath), exist_ok=True)
                            open(cpath + '.tmp', 'wb').write(data)
                            os.replace(cpath + '.tmp', cpath)
                        except Exception as e:
                            log('  !', orig[:120], str(e)[:80])
                    try:
                        if data:
                            body = to_webp(data, crop_wh=(THUMB_W, THUMB_H), quality=THUMB_Q)
                            h = hashlib.sha256(body).hexdigest()[:THUMB_HASH_LEN]
                            if h not in have:
                                p = os.path.join(tdir, h + '.webp')
                                open(p + '.tmp', 'wb').write(body)
                                os.replace(p + '.tmp', p)
                                have.add(h)
                                n['new'] += 1
                            made[orig] = h
                    except Exception as e:
                        log('  !', orig[:120], str(e)[:80])
                h = made[orig]
                if h:
                    r[4] = f't:{h}:{orig}'
                    used.add(h)
                    n['copied'] += 1
                else:
                    r[4] = orig
                    n['failed'] += 1
    for h in have - used:
        os.remove(os.path.join(tdir, h + '.webp'))
    size = sum(os.path.getsize(os.path.join(tdir, h + '.webp')) for h in used)
    log(f'thumbs: {n["copied"]} refs on {len(used)} copies ({size / 1e6:.1f} MB; {n["new"]} new, {len(have - used)} removed)')
    return n


# ---------------------------------------------------------------- event images (--event-images, was event_images.py)

def copy_event_images(specs):
    pat = re.compile(r'"image":("https?://[^"]+")')
    for spec in specs or ['community-programmes.js:community', 'swiss-workshops.js:workshops']:
        name, folder = spec.split(':')
        path = os.path.join(ROOT, name)
        lines = open(path, encoding='utf-8').read().split('\n')
        os.makedirs(os.path.join(ROOT, 'event-images', folder), exist_ok=True)
        done, copied, lost = {}, 0, 0
        for i, line in enumerate(lines):
            m = pat.search(line)
            if not m:
                continue
            url = json.loads(m.group(1))
            if url not in done:
                rel = f'event-images/{folder}/{hashlib.sha256(url.encode()).hexdigest()[:16]}.webp'
                file = os.path.join(ROOT, rel)
                if not os.path.exists(file):
                    try:
                        body = to_webp(http_get(url, ua='Mozilla/5.0 (event pictures copier)', retries=3), max_width=600)
                        open(file, 'wb').write(body)
                    except Exception as e:
                        print(f'  skip {url}: {e}', file=sys.stderr)
                    time.sleep(0.5)
                done[url] = rel if os.path.exists(file) else None
            rel = done[url]
            if rel:
                copied += 1
                lines[i] = line.replace(m.group(0), f'"image":{json.dumps(rel)},"imageSource":{json.dumps(url)}', 1)
            else:
                lost += 1
                lines[i] = re.sub(r',?"image":"https?://[^"]+"', '', line, count=1)
        with open(path, 'w', encoding='utf-8', newline='\n') as f:
            f.write('\n'.join(lines))
        print(f'{name}: {copied} copied ({sum(bool(v) for v in done.values())} files), {lost} missing')


# ---------------------------------------------------------------- photo sources

def commons_pages(params):
    out, cont = [], {}
    for _ in range(10):
        d = try_fetch(COMMONS + urllib.parse.urlencode({'action': 'query', **II, **params, **cont}))
        if not d:
            break
        out += (d.get('query') or {}).get('pages', [])
        if 'continue' not in d:
            break
        cont = d['continue']
    merged = {}
    for p in out:
        m = merged.setdefault(p['title'], {'title': p['title']})
        for k, v in p.items():
            if isinstance(v, list):
                m[k] = m.get(k, []) + [x for x in v if x not in m.get(k, [])]
            else:
                m.setdefault(k, v)
    return list(merged.values())


def commons_ref(p, prov, edge=None):
    ii = (p.get('imageinfo') or [{}])[0]
    if not ii.get('thumburl') or ii.get('mime') not in ('image/jpeg', 'image/png', 'image/webp') or min(ii.get('width', 0), ii.get('height', 0)) < 300:
        return None
    md = ii.get('extmetadata') or {}
    lic = strip_html(md.get('LicenseShortName', {}).get('value', ''))
    if not re.match(r'(?i)(cc[ -]?by|cc[ -]?by[ -]?sa|cc0|cc[ -]zero|public domain|pd\b|attribution)', lic) or re.search(r'(?i)\b(nc|nd)\b', lic):
        return None
    co = (p.get('coordinates') or [{}])[0]
    return {'src': 'commons', 'prov': prov, 'edge': edge, 'lon': co.get('lon'), 'lat': co.get('lat'), 'heading': None,
            'thumb': ii['thumburl'].split('?')[0], 'page': ii.get('descriptionurl', '').split('?')[0],
            'credit': strip_html(md.get('Artist', {}).get('value', ''))[:80] or 'Wikimedia Commons',
            'licence': lic[:40], 'date': strip_html(md.get('DateTimeOriginal', {}).get('value', ''))[:10],
            'text': ' '.join([p['title'], strip_html(md.get('ImageDescription', {}).get('value', ''))[:300]]
                             + [c['title'] for c in p.get('categories', [])])}


def wikidata(stops):
    out = {}
    def add(uic, b):
        e = out.setdefault(uic, {'images': set(), 'cats': set()})
        if 'img' in b:
            e['images'].add('File:' + urllib.parse.unquote(b['img']['value'].rsplit('/', 1)[-1]).replace('_', ' '))
        if 'cat' in b:
            e['cats'].add(b['cat']['value'])

    q1 = ('SELECT ?id ?img ?cat WHERE {{ ?item wdt:P954 ?id } UNION { ?item wdt:P722 ?id } '
          'OPTIONAL { ?item wdt:P18 ?img } OPTIONAL { ?item wdt:P373 ?cat }}')
    d = try_fetch('https://query.wikidata.org/sparql?' + urllib.parse.urlencode({'query': q1, 'format': 'json'}),
                  headers={'Accept': 'application/sparql-results+json'})
    for b in (d or {}).get('results', {}).get('bindings', []):
        uic = re.sub(r'\D', '', b['id']['value'])
        if len(uic) == 7 and uic.startswith('85') and uic in stops:
            add(uic, b)

    q2 = ('SELECT ?item ?coord ?img ?cat ?label WHERE { VALUES ?cls { wd:Q55488 wd:Q548662 wd:Q2175765 wd:Q953806 '
          'wd:Q928830 wd:Q1793804 wd:Q2298537 } ?item wdt:P31 ?cls; wdt:P17 wd:Q39; wdt:P625 ?coord. '
          'FILTER NOT EXISTS { ?item wdt:P954 [] } { ?item wdt:P18 ?img } UNION { ?item wdt:P373 ?cat } '
          '?item rdfs:label ?label. FILTER(LANG(?label) IN ("de","fr","it","en")) }')
    d = try_fetch('https://query.wikidata.org/sparql?' + urllib.parse.urlencode({'query': q2, 'format': 'json'}),
                  headers={'Accept': 'application/sparql-results+json'})
    grid = defaultdict(list)
    for s in stops.values():
        grid[(round(s['c'][0], 2), round(s['c'][1], 2))].append(s)
    by_pos = 0
    for b in (d or {}).get('results', {}).get('bindings', []):
        m = re.match(r'Point\(([-\d.]+) ([-\d.]+)\)', b['coord']['value'])
        if not m:
            continue
        ll = (float(m.group(1)), float(m.group(2)))
        near = [s for dx in (-0.01, 0, 0.01) for dy in (-0.01, 0, 0.01) for s in grid[(round(ll[0] + dx, 2), round(ll[1] + dy, 2))]]
        words = set(norm(b['label']['value']).split())
        best = min((s for s in near if name_tokens(s['name']) & words), default=None, key=lambda s: min(dist_m(ll, e) for e in s['edges']))
        if best and min(dist_m(ll, e) for e in best['edges']) <= 80:
            add(best['uic'], b)
            by_pos += 1
    log(f'wikidata: {len(out)} stops ({by_pos} by position+name)')
    return out


def osm_tagged(bbox):
    q = (f'[out:json][timeout:180];nwr["public_transport"]({bbox[1]},{bbox[0]},{bbox[3]},{bbox[2]})->.s;'
         '(nwr.s["image"];nwr.s["wikimedia_commons"];nwr.s["panoramax"];nwr.s["mapillary"];);out tags center;')
    try:
        d = osm_pbf.query(q)
    except (Exception, SystemExit) as e:
        log('  !', f'osm: no photo links ({e})')
        d = None
    out = []
    for el in (d or {}).get('elements', []):
        t = el.get('tags', {})
        ll = (el.get('lon') or el.get('center', {}).get('lon'), el.get('lat') or el.get('center', {}).get('lat'))
        for k in ('wikimedia_commons', 'image', 'panoramax', 'mapillary'):
            for v in str(t.get(k, '')).split(';'):
                if v.strip():
                    out.append({'kind': k, 'value': v.strip(), 'll': ll, 'uic': re.sub(r'\D', '', t.get('uic_ref', '')), 'name': t.get('name', '')})
    log(f'osm: {len(out)} photo links')
    return out


def panoramax_ref(f, ei, edge, check_geom=True):
    props, assets = f.get('properties', {}), f.get('assets', {})
    sd = (assets.get('sd') or assets.get('thumb') or {}).get('href')
    lon, lat = f['geometry']['coordinates'][:2]
    head = props.get('view:azimuth')
    if not sd or (props.get('pers:interior_orientation') or {}).get('field_of_view') == 360:
        return None
    dist = dist_m((lon, lat), edge)
    if check_geom and (head is None or not 3 <= dist <= 35 or angle_diff(bearing((lon, lat), edge), head) > 50):
        return None
    lic = next((l.get('title', '') for l in f.get('links', []) if l.get('rel') == 'license'), 'CC-BY-SA-4.0')
    who = ', '.join(p.get('name', '') for p in f.get('providers', []) if p.get('name')) or 'Panoramax'
    return {'src': 'panoramax', 'prov': 'pnx', 'edge': ei, 'lon': lon, 'lat': lat, 'heading': head, 'thumb': sd,
            'page': f'https://api.panoramax.xyz/#focus=pic&pic={f["id"]}', 'credit': who[:80], 'cache_key': f'pnx-{f["id"]}',
            'dist': dist, 'licence': lic.replace('License for this object (', '').rstrip(')')[:40],
            'date': (props.get('datetime') or '')[:10], 'text': ''}


def panoramax_facing(ei, edge):
    q = urllib.parse.urlencode({'place_position': f'{edge[0]},{edge[1]}', 'place_distance': '3-35', 'place_fov_tolerance': '50', 'limit': '12'})
    d = try_fetch('https://api.panoramax.xyz/api/search?' + q)
    return [r for f in (d or {}).get('features', []) if (r := panoramax_ref(f, ei, edge, check_geom=False))]


# Minimal protobuf/MVT reader for Mapillary coverage tiles
def _varint(b, i):
    r = s = 0
    while True:
        c = b[i]
        i += 1
        r |= (c & 0x7f) << s
        s += 7
        if c < 0x80:
            return r, i


def _fields(b):
    i = 0
    while i < len(b):
        key, i = _varint(b, i)
        f, t = key >> 3, key & 7
        if t == 0:
            v, i = _varint(b, i)
        elif t == 2:
            n, i = _varint(b, i)
            v = b[i:i + n]
            i += n
        elif t == 5:
            v = b[i:i + 4]
            i += 4
        elif t == 1:
            v = b[i:i + 8]
            i += 8
        else:
            raise ValueError('bad protobuf')
        yield f, t, v


def _packed(b):
    out, i = [], 0
    while i < len(b):
        v, i = _varint(b, i)
        out.append(v)
    return out


def _zz(n):
    return (n >> 1) ^ -(n & 1)


def mvt_points(data, z, x, y, layer_name='image'):
    out = []
    for f, _, layer in _fields(data):
        if f != 3:
            continue
        name, keys, values, feats, extent = '', [], [], [], 4096
        for lf, _, lv in _fields(layer):
            if lf == 1: name = lv.decode()
            elif lf == 2: feats.append(lv)
            elif lf == 3: keys.append(lv.decode())
            elif lf == 4:
                val = None
                for vf, _, vv in _fields(lv):
                    val = (vv.decode() if vf == 1 else struct.unpack('<f', vv)[0] if vf == 2 else
                           struct.unpack('<d', vv)[0] if vf == 3 else _zz(vv) if vf == 6 else
                           (vv - (1 << 64) if vv >= 1 << 63 else vv) if vf == 4 else bool(vv) if vf == 7 else vv)
                values.append(val)
            elif lf == 5: extent = lv
        if name != layer_name:
            continue
        n = 2 ** z
        for feat in feats:
            tags, geom = [], []
            for ff, _, fv in _fields(feat):
                if ff == 2: tags = _packed(fv)
                elif ff == 4: geom = _packed(fv)
            if len(geom) >= 3 and geom[0] & 7 == 1:
                px, py = _zz(geom[1]), _zz(geom[2])
                lon = (x + px / extent) / n * 360 - 180
                lat = math.degrees(math.atan(math.sinh(math.pi * (1 - 2 * (y + py / extent) / n))))
                out.append((lon, lat, {keys[tags[k]]: values[tags[k + 1]] for k in range(0, len(tags) - 1, 2)}))
    return out


def mapillary_points(lon, lat, token, z=14):
    dx, dy = 40 / (111320 * math.cos(math.radians(lat))), 40 / 111320
    to_t = lambda a, b: (int((a + 180) / 360 * 2 ** z), int((1 - math.asinh(math.tan(math.radians(b))) / math.pi) / 2 * 2 ** z))
    tiles = {to_t(lon + a, lat + b) for a in (-dx, dx) for b in (-dy, dy)}
    res = []
    for tx, ty in sorted(tiles):
        with _mly_lock:
            lock = _mly_tile_locks.setdefault((tx, ty), threading.Lock())
        with lock:
            grid = _mly_tiles.get((tx, ty))
            if grid is None:
                body = try_fetch(f'https://tiles.mapillary.com/maps/vtp/mly1_public/2/{z}/{tx}/{ty}?access_token={token}', binary=True)
                grid = defaultdict(list)
                for p in (mvt_points(body, z, tx, ty) if body else []):
                    grid[(round(p[0] * 1000), round(p[1] * 1000))].append(p)
                _mly_tiles[(tx, ty)] = grid
        for gx in (-1, 0, 1):
            for gy in (-1, 0, 1):
                res.extend(grid.get((round(lon * 1000) + gx, round(lat * 1000) + gy), ()))
    return res


def mapillary_usable(token):
    with _mly_check:
        if MLY['ok'] is None:
            try:
                pts = mapillary_points(7.4478, 46.9480, token)
                fetch(f'https://graph.mapillary.com/{pts[0][2]["id"]}?' + urllib.parse.urlencode({'access_token': token, 'fields': 'id'}), cache=False, tries=2)
                MLY['ok'] = True
            except Exception as e:
                MLY['ok'] = False
                log(f'Mapillary unavailable ({str(e)[:60]}); continuing without.')
        return MLY['ok']


def mapillary_candidates(ei, edge, token):
    picks = []
    for lon, lat, pr in mapillary_points(edge[0], edge[1], token):
        head = pr.get('compass_angle')
        if pr.get('is_pano') or head is None:
            continue
        dist = dist_m((lon, lat), edge)
        if 3 <= dist <= 35 and angle_diff(bearing((lon, lat), edge), head) <= 35:
            picks.append((-(pr.get('captured_at') or 0) / 3.15e10 + dist / 10, lon, lat, head, pr, dist))
    picks.sort(key=lambda x: x[0])
    out, seqs = [], set()
    for _, lon, lat, head, pr, dist in picks:
        seq = pr.get('sequence_id')
        if seq and seq in seqs:
            continue
        seqs.add(seq)
        out.append({'src': 'mapillary', 'prov': 'mly', 'edge': ei, 'lon': lon, 'lat': lat, 'heading': head,
                    'id': str(pr['id']), 'page': f'https://www.mapillary.com/app/?pKey={pr["id"]}',
                    'licence': 'CC-BY-SA-4.0', 'date': datetime.datetime.fromtimestamp((pr.get('captured_at') or 0) / 1000, datetime.UTC).strftime('%Y-%m-%d'),
                    'text': '', 'dist': dist, 'cache_key': f'mly-{pr["id"]}'})
        if len(out) >= MAX_STREET_PER_EDGE:
            break
    return out


def mapillary_links(refs, token, thumb_field='thumb_256_url'):
    ids, info = sorted({r['id'] for r in refs}), {}
    for i in range(0, len(ids), 50):
        d = try_fetch('https://graph.mapillary.com/images?' + urllib.parse.urlencode(
            {'access_token': token, 'image_ids': ','.join(ids[i:i + 50]), 'fields': f'id,{thumb_field},creator'}))
        for im in (d or {}).get('data', []):
            info[str(im['id'])] = im
    out = []
    for r in refs:
        im = info.get(r['id'])
        if im and im.get(thumb_field):
            r['thumb'] = im[thumb_field]
            r['credit'] = ((im.get('creator') or {}).get('username') or 'Mapillary')[:80]
            out.append(r)
    return out


def commons_filter(stop, pages):
    toks = name_tokens(stop['name'])
    town_only = ',' not in stop['name'] or not ({t for t in norm(stop['name'].split(',')[-1]).split()} & toks)
    st_word = re.compile(r'\b(bahnhof|hauptbahnhof|station|gare|stazione|hb|railway station|train station)\b')
    tw, rw = tuple(' ' + norm(x) + ' ' for x in TRANSIT_WORDS), tuple(' ' + norm(x) + ' ' for x in REJECT_WORDS)
    cats_found, refs = set(), []
    for p in pages:
        ref = commons_ref(p, 'geo')
        if not ref or ref['lon'] is None or (ref['date'][:4].isdigit() and int(ref['date'][:4]) < 2008):
            continue
        text = norm(ref['text'])
        padded = ' ' + text + ' '
        if any(w in padded for w in rw):
            continue
        named = any(t in text.split() for t in toks) and (not town_only or bool(st_word.search(text)))
        transit = any(w in padded for w in tw)
        for c in p.get('categories', []):
            ct = norm(c['title'][9:])
            if (toks <= set(ct.split())
                    and re.search(r'\b(tram stop|bus stop|stop|station|bahnhof|haltestelle|gare|stazione|arret|fermata)\b', ct)
                    and not re.search(r'\b(trams|buses|stops|stations|lines?|in|of|network|vehicles|rolling|history)\b', ct)
                    and (not town_only or st_word.search(ct))):
                cats_found.add(c['title'][9:])
        min_edge = min(dist_m((ref['lon'], ref['lat']), e) for e in stop['edges'])
        if (named and (transit or min_edge < 60)) or (transit and min_edge < 30):
            ref['score'] = (2 if named else 0) + (1 if transit else 0) - min_edge / 60
            refs.append(ref)
    refs.sort(key=lambda x: -x['score'])
    return refs[:MAX_GEO_PER_STOP], cats_found


def commons_category(cat, limit=12):
    pages = commons_pages({'generator': 'categorymembers', 'gcmtitle': 'Category:' + cat, 'gcmtype': 'file', 'gcmlimit': str(limit)})
    return [r for p in pages if (r := commons_ref(p, 'cat'))]


def commons_files(titles, prov):
    titles = list(titles)
    return [r for i in range(0, len(titles), 40) for p in commons_pages({'titles': '|'.join(titles[i:i + 40])}) if (r := commons_ref(p, prov))]


def dedup_refs(refs):
    seen, out = set(), []
    for r in sorted(refs, key=lambda r: PROV_ORDER[r['prov']]):
        k = r.get('cache_key') or r['thumb'].rsplit('/', 1)[-1]
        if k not in seen:
            seen.add(k)
            out.append(r)
    return out[:MAX_PER_STOP]


def collect(stop, wd, osm, token):
    refs, uic = [], stop['uic']
    w = wd.get(uic)
    if w:
        refs += commons_files(w['images'], 'wd')
    r_m = int(min(300, max(40, stop['r'] + 35)))
    pages = commons_pages({'generator': 'geosearch', 'ggsnamespace': '6', 'ggscoord': f'{stop["c"][1]}|{stop["c"][0]}',
                           'ggsradius': str(r_m), 'ggslimit': '100' if stop['mode'] == 't' else '40'})
    geo, cats = commons_filter(stop, pages)
    for cat in sorted((w['cats'] if w else set()) | cats)[:2]:
        refs += commons_category(cat)[:6]
    for o in osm:
        if o['uic'] == uic or (o['ll'][0] and min(dist_m(o['ll'], e) for e in stop['edges']) < 25
                               and name_tokens(stop['name']) & set(norm(o['name']).split())):
            m = re.search(r'(?:^|/wiki/)File:([^?#]+)$', o['value']) if o['kind'] in ('wikimedia_commons', 'image') else None
            if m:
                refs += commons_files(['File:' + urllib.parse.unquote(m.group(1)).replace('_', ' ')], 'osm')
    refs += geo
    for ei, edge in enumerate(stop['edges'][:12]):
        if stop['mode'] == 't' and len(stop['edges']) > 6:
            break
        got = panoramax_facing(ei, edge)
        if token and mapillary_usable(token):
            got += mapillary_links(mapillary_candidates(ei, edge, token), token, 'thumb_1024_url')
        got.sort(key=lambda x: (x['src'] != 'mapillary', x.get('dist', 20)))
        refs += got[:MAX_STREET_PER_EDGE]
    return dedup_refs(refs)


# ---------------------------------------------------------------- embeddings & PCA

class Embedder:
    def __init__(self):
        import numpy as np, onnxruntime as ort
        self.np = np
        path = os.path.join(CACHE, 'model', MODEL_REV, os.path.basename(MODEL_FILE))
        if not os.path.exists(path):
            log('downloading', MODEL_REPO, MODEL_FILE)
            body = fetch(f'https://github.com/justmycode37/Santiago-de-Claude/releases/download/models/{MODEL_SHA256}.onnx', binary=True, cache=False)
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
        im = im.resize((nw, nh), Image.BILINEAR)
        l, t = (nw - INPUT) // 2, (nh - INPUT) // 2
        a = self.np.asarray(im.crop((l, t, l + INPUT, t + INPUT)), dtype=self.np.float32) / 255.0
        return ((a - self.np.array(MEAN, dtype=self.np.float32)) / self.np.array(STD, dtype=self.np.float32)).transpose(2, 0, 1)

    def embed(self, arrays):
        np = self.np
        out = self.sess.run(None, {'pixel_values': np.stack(arrays).astype(np.float32)})[0]
        cls, mean = out[:, 0], out[:, 1:].mean(axis=1)
        cls /= np.linalg.norm(cls, axis=1, keepdims=True)
        mean /= np.linalg.norm(mean, axis=1, keepdims=True)
        return np.concatenate([cls, mean], axis=1) / math.sqrt(2)


def photo_key(r):
    return r.get('cache_key') or hashlib.sha1(r['thumb'].encode()).hexdigest()


def emb_cache():
    global _emb
    with _emb_lock:
        if _emb is None:
            _emb = {}
            for path in sorted(glob.glob(os.path.join(CACHE, 'emb768*.tsv'))):
                for line in open(path, encoding='utf-8'):
                    k, _, b = line.rstrip('\n').partition('\t')
                    if b and len(b) == 1024:
                        _emb[k] = b
        return _emb


def fingerprint(refs_by_stop, embedder):
    import numpy as np
    cache = emb_cache()
    jobs = []
    for uic, refs in refs_by_stop.items():
        for r in refs:
            if 'v' in r:
                continue
            b = cache.get(photo_key(r))
            if b:
                v = np.frombuffer(base64.b64decode(b), dtype=np.int8).astype(np.float32)
                r['v'] = v / np.linalg.norm(v)
            else:
                jobs.append((uic, r))
    log(f'fingerprinting {len(jobs)} new photos')

    def get_img(ref):
        try:
            k = photo_key(ref)
            p = os.path.join(CACHE, 'img', k[-2:], k + '.jpg')
            if os.path.exists(p):
                return open(p, 'rb').read()
            body = try_fetch(ref['thumb'], binary=True, cache=False)
            if body:
                os.makedirs(os.path.dirname(p), exist_ok=True)
                tmp = f'{p}.{os.getpid()}.{threading.get_ident()}.tmp'
                open(tmp, 'wb').write(body)
                safe_replace(tmp, p)
            return body
        except Exception as e:
            log(f'  ! photo {photo_key(ref)}: {e}')
            return None

    with cf.ThreadPoolExecutor(16) as pool:
        for i in range(0, len(jobs), 64):
            chunk = jobs[i:i + 64]
            arrays, keep = [], []
            for (_, r), d in zip(chunk, pool.map(lambda j: get_img(j[1]), chunk)):
                try:
                    arrays.append(embedder.prep(d))
                    keep.append(r)
                except Exception:
                    r['bad'] = True
            if arrays:
                vs = embedder.embed(arrays)
                os.makedirs(CACHE, exist_ok=True)
                with _emb_lock, open(EMB_OUT, 'a', encoding='utf-8') as f:
                    for r, v in zip(keep, vs):
                        r['v'] = v
                        b = base64.b64encode(np.round(v / np.abs(v).max() * 127).astype(np.int8).tobytes()).decode()
                        cache[photo_key(r)] = b
                        f.write(f'{photo_key(r)}\t{b}\n')
    failed = {uic for uic, refs in refs_by_stop.items() if any(r.get('v') is None for r in refs)}
    for uic in refs_by_stop:
        refs_by_stop[uic] = [r for r in refs_by_stop[uic] if r.get('v') is not None]
    return failed


def pca(vectors=None):
    global _pca
    import numpy as np
    if _pca is None:
        p = read_index().get('pca')
        if p:
            mean = np.frombuffer(base64.b64decode(p['mean']), dtype=np.float32)
            scale = np.frombuffer(base64.b64decode(p['scale']), dtype=np.float32)
            w = np.frombuffer(base64.b64decode(p['w']), dtype=np.int8).astype(np.float32).reshape(768, p['k']) * scale
            _pca = (mean, w, p)
        elif vectors is not None:
            if len(vectors) < 2 * PCA_K:
                raise SystemExit(f'only {len(vectors)} photos: need >= {2 * PCA_K} for PCA')
            X = np.stack(vectors).astype(np.float32)
            mean = X.mean(0)
            w = np.linalg.svd(X - mean, full_matrices=False)[2][:PCA_K].T.astype(np.float32)
            scale = (np.abs(w).max(0) / 127).astype(np.float32)
            wq = np.round(w / scale).astype(np.int8)
            p = {'k': int(w.shape[1]), 'n': len(vectors), 'mean': base64.b64encode(mean.tobytes()).decode(),
                 'w': base64.b64encode(wq.tobytes()).decode(), 'scale': base64.b64encode(scale.tobytes()).decode()}
            _pca = (mean, wq.astype(np.float32) * scale, p)
            log(f'fitted {PCA_K}-value PCA on {len(vectors)} photos')
    return _pca


def project(v):
    import numpy as np
    mean, w, _ = pca()
    y = (v - mean) @ w
    y /= np.linalg.norm(y) or 1
    return base64.b64encode(np.round(y / np.abs(y).max() * 127).astype(np.int8).tobytes()).decode()


# ---------------------------------------------------------------- tile DB I/O

def compact_ref(r):
    if r['src'] == 'commons' and '/commons/thumb/' in (r.get('thumb') or ''):
        return 'c:' + r['thumb'].split('/commons/thumb/', 1)[1]
    if r['src'] == 'panoramax': return 'p:' + r['thumb']
    if r['src'] == 'mapillary': return 'm:' + r['page'].rsplit('=', 1)[-1]
    return 'u:' + (r.get('thumb') or r.get('page') or '')


def read_index():
    path = os.path.join(OUT, 'index.js')
    if not os.path.exists(path):
        return {}
    t = open(path, encoding='utf-8').read()
    return json.loads(t[t.index('{'):t.rindex('}') + 1])


def load_db():
    db, pdir = {}, os.path.join(OUT, 'p')
    for name in sorted(os.listdir(pdir)) if os.path.isdir(pdir) else ():
        if name.endswith('.js'):
            for key, data in _TILE_LINE.findall(open(os.path.join(pdir, name), encoding='utf-8').read()):
                d = json.loads(data)
                db[key] = {'s': {uic: [r for r in refs if r[1] not in DROPPED] for uic, refs in d.get('s', {}).items()},
                           'd': d.get('d', {})}
    return db


def save_db(db):
    pdir = os.path.join(OUT, 'p')
    os.makedirs(pdir, exist_ok=True)
    cur = {}
    for key, tile in db.items():
        t = {'s': {k: v for k, v in tile.get('s', {}).items() if v}, 'd': {k: v for k, v in tile.get('d', {}).items() if v}}
        if not t['s'] and not t['d']:
            continue
        a, b = map(int, key.split('_'))
        cur[(0, a, b)] = [(key, f'STOP_IMAGES_TILE({json.dumps(key)},{json.dumps(t, ensure_ascii=False, separators=(",", ":"))});\n')]
    done, split = {}, set()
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
        path, text = os.path.join(pdir, name + '.js'), ''.join(l for _, l in lines)
        if not os.path.exists(path) or open(path, encoding='utf-8').read() != text:
            atomic_write(path, text)
    for name in os.listdir(pdir):
        if name.endswith('.js') and name[:-3] not in files:
            os.remove(os.path.join(pdir, name))
    index, tiles, counts, n_stops, n_lines = read_index(), {}, Counter(), 0, 0
    for key, tile in sorted(db.items()):
        if tile['s'] or tile['d']:
            tiles[key] = len(tile['s'])
        n_stops += len(tile['s'])
        n_lines += len(tile['d'])
        for refs in tile['s'].values():
            for r in refs:
                counts[r[1]] += 1
    size = sum(len(l.encode()) for ls in files.values() for _, l in ls)
    index.update({'v': 2, 'date': datetime.date.today().isoformat(), 'tile': TILE, 'tiles': tiles, 'packs': sorted(files),
                  'model': {'repo': MODEL_REPO, 'rev': MODEL_REV, 'file': MODEL_FILE, 'sha256': MODEL_SHA256, 'input': INPUT,
                            'mean': MEAN, 'std': STD, 'desc': 'cls+meanpatch l2, /sqrt2, minus pca.mean, x pca.w*scale, l2'},
                  'pca': pca()[2] if pca() else None, 'photos': dict(counts), 'stops': n_stops, 'stops_with_lines': n_lines, 'bytes': size})
    atomic_write(os.path.join(OUT, 'index.js'),
                 '// Generated by tools/build_stop_images.py\nwindow.STOP_IMAGES_INDEX = ' + json.dumps(index, separators=(',', ':')) + ';\n')
    log(f'database: {n_stops} stops ({sum(counts.values())} photos: {dict(counts)}), {n_lines} with lines, {size / 1e6:.1f} MB')


def write(refs_by_stop, stops, keep_srcs=(), lines_by_stop=None, keep_all=()):
    db = load_db()
    vectors = [r['v'] for refs in refs_by_stop.values() for r in refs]
    if pca() is None and vectors:
        pca(vectors)
    by_tile = defaultdict(list)
    for uic in set(refs_by_stop) | set(lines_by_stop or {}):
        by_tile[tile_key(*stops[uic]['c'])].append(uic)
    for key, uics in by_tile.items():
        tile = db.setdefault(key, {'s': {}, 'd': {}})
        for uic in uics:
            if uic in refs_by_stop:
                refs = [[r['src'], r['prov'], r['edge'], round(r['heading']) if r['heading'] is not None else None,
                         compact_ref(r), r['credit'], r['licence'], project(r['v'])] for r in refs_by_stop[uic]]
                refs_new = {x[4] for x in refs}
                kept = [x for x in tile['s'].get(uic, []) if (uic in keep_all or x[0] in keep_srcs) and thumb_original(x[4]) not in refs_new]
                tile['s'][uic] = refs + kept
            if lines_by_stop and uic in lines_by_stop:
                tile['d'][uic] = lines_by_stop[uic]
    localize_thumbs(db, OUT, CACHE)
    save_db(db)
    log(f'wrote {len(by_tile)} tiles')


# ---------------------------------------------------------------- fast per-tile collection

def _quarters(b):
    mx, my = (b[0] + b[2]) / 2, (b[1] + b[3]) / 2
    return [(b[0], b[1], mx, my), (mx, b[1], b[2], my), (b[0], my, mx, b[3]), (mx, my, b[2], b[3])]


def _box_query(url_fn, box, key, limit, max_depth, depth=0):
    rows = url_fn(box)
    if len(rows) >= limit and depth < max_depth:
        return [r for q in _quarters(box) for r in _box_query(url_fn, q, key, limit, max_depth, depth + 1)]
    return rows


def collect_tile(group, wd, token):
    _stop_state.failed = False
    try:
        pad = max(40, max(min(300, s['r'] + 35) for s in group)) / 111320
        lons = [e[0] for s in group for e in s['edges']] + [s['c'][0] for s in group]
        lats = [e[1] for s in group for e in s['edges']] + [s['c'][1] for s in group]
        k = math.cos(math.radians(sum(lats) / len(lats)))
        box = (min(lons) - pad / k, min(lats) - pad, max(lons) + pad / k, max(lats) + pad)
        rows = _box_query(lambda b: ((try_fetch(COMMONS + urllib.parse.urlencode(
            {'action': 'query', 'list': 'geosearch', 'gsnamespace': '6', 'gsbbox': f'{b[3]}|{b[0]}|{b[1]}|{b[2]}',
             'gslimit': '500', 'format': 'json'})) or {}).get('query') or {}).get('geosearch', []), box, 'geosearch', 500, 4)
        want, near = set(), {}
        for st in group:
            r_m = min(300, max(40, st['r'] + 35))
            close = sorted((dist_m(st['c'], (row['lon'], row['lat'])), row['title']) for row in rows)
            near[st['uic']] = [t for d, t in close if d <= r_m][:100 if st['mode'] == 't' else 40]
            want.update(near[st['uic']])
            if wd.get(st['uic']):
                want.update(wd[st['uic']]['images'])
        titles = sorted(want)
        pages = {pg['title']: pg for i in range(0, len(titles), 50) for pg in commons_pages({'titles': '|'.join(titles[i:i + 50])})}
        pnx = _box_query(lambda b: (try_fetch('https://api.panoramax.xyz/api/search?' + urllib.parse.urlencode(
            {'bbox': f'{b[0]},{b[1]},{b[2]},{b[3]}', 'limit': '1000'})) or {}).get('features', []), box, 'features', 1000, 3)
        mly_all, per_stop = [], {}
        for st in group:
            uic, w, refs = st['uic'], wd.get(st['uic']), []
            if w:
                refs += [x for t in w['images'] if t in pages and (x := commons_ref(pages[t], 'wd'))]
            geo, cats = commons_filter(st, [pages[t] for t in near[uic] if t in pages])
            for cat in sorted((w['cats'] if w else set()) | cats)[:2]:
                refs += commons_category(cat)[:6]
            refs += geo
            street = []
            for ei, edge in enumerate(st['edges'][:12]):
                if st['mode'] == 't' and len(st['edges']) > 6:
                    break
                got = sorted((x for f in pnx if (x := panoramax_ref(f, ei, edge))), key=lambda x: x['dist'])
                mly = mapillary_candidates(ei, edge, token) if token and MLY['ok'] else []
                street.append((got, mly))
                mly_all += mly
            per_stop[uic] = (refs, street)
        linked = {id(r) for r in mapillary_links(mly_all, token)} if mly_all else set()
        out = {}
        for uic, (refs, street) in per_stop.items():
            for got, mly in street:
                refs += ([r for r in mly if id(r) in linked] + got)[:MAX_STREET_PER_EDGE]
            out[uic] = dedup_refs(refs)
        return out, not _stop_state.failed
    except Exception as e:
        log(f'  ! tile {tile_key(*group[0]["c"])}: {e}')
        return {}, False


def run_fast(todo, wd, token, embedder, ckpt, workers):
    groups = defaultdict(list)
    for st in todo:
        groups[tile_key(*st['c'])].append(st)
    keys, t0, done_stops = sorted(groups), time.time(), 0
    if token:
        mapillary_usable(token)

    def finish(part, got, upto):
        nonlocal done_stops
        chunk, incomplete = {}, set()
        for g, (refs, ok) in zip(part, got):
            for st in g:
                if st['uic'] in refs: chunk[st['uic']] = refs[st['uic']]
                if not ok: incomplete.add(st['uic'])
        incomplete |= fingerprint(chunk, embedder)
        write(chunk, stops_global, keep_srcs=() if token and MLY['ok'] else ('mapillary',), keep_all=incomplete)
        with open(ckpt, 'a') as f:
            f.writelines(f'{u}\n' for u in chunk if u not in incomplete)
        done_stops += sum(len(g) for g in part)
        rate = (time.time() - t0) / done_stops
        log(f'{done_stops}/{len(todo)} stops ({upto}/{len(keys)} tiles), {rate:.2f} s/stop')

    with cf.ThreadPoolExecutor(1) as writer, cf.ThreadPoolExecutor(workers) as pool:
        pending = None
        for i in range(0, len(keys), 64):
            part = [groups[k] for k in keys[i:i + 64]]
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


# ---------------------------------------------------------------- GTFS lines & calibration

def build_lines(stops, zip_path, max_lines=10, max_dests=6):
    import zipfile
    z = zipfile.ZipFile(zip_path)
    def rows(name):
        with z.open(name) as f:
            r = csv.reader(io.TextIOWrapper(f, encoding='utf-8-sig'))
            hdr = next(r)
            for row in r:
                yield dict(zip(hdr, row))
    where = {}
    for row in rows('stops.txt'):
        st = stops.get(row.get('didok', ''))
        if not st or row.get('location_type') == '1':
            continue
        d = [dist_m((float(row['stop_lon']), float(row['stop_lat'])), e) for e in st['edges']]
        i = min(range(len(d)), key=d.__getitem__)
        where[row['stop_id']] = (st['uic'], i if d[i] <= 3 and sorted(d)[1:2] != [d[i]] else None)
    line_of = {r['route_id']: r['route_short_name'] for r in rows('routes.txt')}
    pairs, trip = {}, {}
    for r in rows('trips.txt'):
        trip[r['trip_id']] = pairs.setdefault((line_of.get(r['route_id'], ''), r.get('trip_headsign', '')), len(pairs))
    pair_list, counts = list(pairs), defaultdict(Counter)
    with z.open('stop_times.txt') as f:
        hdr = [h.strip('"') for h in f.readline().decode('utf-8-sig').strip().split(',')]
        ti, si = hdr.index('trip_id'), hdr.index('stop_id')
        pi = hdr.index('pickup_type') if 'pickup_type' in hdr else None
        for raw in f:
            parts = raw.decode('utf-8').rstrip().split(',')
            w = where.get(parts[si].strip('"'))
            if w and (pi is None or parts[pi].strip('"') != '1'):
                p = trip.get(parts[ti].strip('"'))
                if p is not None:
                    counts[w][p] += 1
    out = defaultdict(list)
    for (uic, edge), c in counts.items():
        lines, dests = Counter(), Counter()
        here = {norm(stops[uic]['name']), norm(stops[uic]['name'].split(',')[-1])}
        for p, k in c.items():
            line, dest = pair_list[p]
            if dest and (norm(dest) in here or norm(dest.split(',')[-1]) in here):
                continue
            if line: lines[line] += k
            if dest: dests[dest] += k
        out[uic].append([edge, ' '.join(l for l, _ in lines.most_common(max_lines)), '|'.join(d for d, _ in dests.most_common(max_dests))])
    write({}, stops, lines_by_stop=out)


def calibrate(stops):
    import numpy as np
    db = {u: refs for tile in load_db().values() for u, refs in tile['s'].items()}
    vecs = {u: [(r[1], v / np.linalg.norm(v)) for r in refs
                for v in (np.frombuffer(base64.b64decode(r[7]), dtype=np.int8).astype(np.float32),)] for u, refs in db.items()}
    same, other, res, uics = [], [], [], [u for u in vecs if u in stops]
    for u in uics:
        near = [w for w in uics if dist_m(stops[u]['c'], stops[w]['c']) <= 300]
        for i, (_, a) in enumerate(vecs[u]):
            best = {}
            for w in near:
                sims = [float(a @ b) for j, (_, b) in enumerate(vecs[w]) if not (w == u and j == i)]
                if sims:
                    best[w] = max(sims)
                    (same if w == u else other).extend(sims)
            if len(best) >= 2 and u in best:
                r = sorted(best.items(), key=lambda x: -x[1])
                res.append((r[0][0] == u, r[0][1], r[0][1] - r[1][1]))
    pct = lambda x: ' / '.join(f'{np.percentile(x, p):.2f}' for p in (25, 50, 75)) if x else '-'
    log(f'{len(vecs)} stops, {sum(map(len, vecs.values()))} photos; same={pct(same)}, other={pct(other)}, acc={np.mean([x[0] for x in res]):.0%}')


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--area', choices=sorted(AREAS))
    ap.add_argument('--bbox')
    ap.add_argument('--all', action='store_true')
    ap.add_argument('--modes', default='t,m,b,s,c')
    ap.add_argument('--limit', type=int, default=0)
    ap.add_argument('--mapillary-token-file')
    ap.add_argument('--workers', type=int, default=12)
    ap.add_argument('--calibrate', action='store_true')
    ap.add_argument('--fast', action='store_true')
    ap.add_argument('--gtfs', metavar='ZIP')
    ap.add_argument('--resume', action='store_true')
    ap.add_argument('--thumbs', action='store_true')
    ap.add_argument('--event-images', nargs='*', metavar='FILE:FOLDER')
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
    bbox = AREAS.get(a.area) if a.area else tuple(map(float, a.bbox.split(','))) if a.bbox else (5.9, 45.8, 10.5, 47.85) if a.all else None
    if not bbox:
        ap.error('give --area, --bbox or --all')
    token = open(a.mapillary_token_file).read().strip() if a.mapillary_token_file else os.environ.get('MAPILLARY_TOKEN', '')
    stops = load_stops()
    modes = set(a.modes.split(','))
    todo = sorted((s for s in stops.values() if s['mode'] in modes and bbox[0] <= s['c'][0] <= bbox[2] and bbox[1] <= s['c'][1] <= bbox[3]),
                  key=lambda s: (s['mode'] != 't', s['uic']))
    if a.limit:
        todo = todo[:a.limit]
    ckpt = os.path.join(CACHE, 'done-' + hashlib.sha1(f'{bbox}|{a.modes}|{bool(token)}'.encode()).hexdigest()[:12] + '.txt')
    if a.resume:
        done_before = {u for p in glob.glob(os.path.join(CACHE, 'done-*.txt')) for u in open(p).read().split()}
        todo = [s for s in todo if s['uic'] not in done_before]
    wd, osm, embedder = wikidata(stops), ([] if a.fast else osm_tagged(bbox)), Embedder()
    if a.fast:
        stops_global.update(stops)
        return run_fast(todo, wd, token, embedder, ckpt, a.workers)
    refs_by_stop, done = {}, 0
    for i in range(0, len(todo), 200):
        part = todo[i:i + 200]
        def safe_one(s):
            _stop_state.failed = False
            try: return collect(s, wd, osm, token), not _stop_state.failed
            except Exception as e:
                log(f'  ! {s["uic"]}: {e}')
                return None, False
        with cf.ThreadPoolExecutor(a.workers) as pool:
            got = list(pool.map(safe_one, part))
        chunk = {s['uic']: refs for s, (refs, _) in zip(part, got) if refs is not None}
        incomplete = {s['uic'] for s, (_, ok) in zip(part, got) if not ok} | fingerprint(chunk, embedder)
        write(chunk, stops, keep_srcs=() if token and MLY['ok'] else ('mapillary',), keep_all=incomplete)
        refs_by_stop.update(chunk)
        os.makedirs(CACHE, exist_ok=True)
        with open(ckpt, 'a') as f:
            f.writelines(f'{u}\n' for u in chunk if u not in incomplete)
        done += len(part)
        log(f'{done}/{len(todo)} stops')


if __name__ == '__main__':
    main()
