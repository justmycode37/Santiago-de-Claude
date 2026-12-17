#!/usr/bin/env python3
"""Build platforms.js (ATLAS + OSM stop levels/poles/road directions), plus shelter.js and plan-label color tools.

Usage:
  python3 tools/build_platforms.py [TRAFFIC.csv SERVICE.csv [OSM.json [SECTORS.csv [BASEL.json]]]]
  python3 tools/build_platforms.py --shelter [shelter.csv]
  python3 tools/build_platforms.py --plan-colors TEXT.xml PAGE.ppm SCALE [REGEX]
"""
import collections, csv, datetime, io, json, math, os, re, sys, xml.etree.ElementTree as ET

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from tool_lib import ROOT, http_get, local_proj

OUT = os.path.join(ROOT, 'platforms.js')
OTD = 'https://data.opentransportdata.swiss/dataset/'
BASEL_STOPS = 'https://data.bs.ch/api/explore/v2.1/catalog/datasets/100065/exports/json'
UA = 'Mozilla/5.0 (platforms.js builder)'
TEMPORARY = re.compile(r'ersatz|umleitung|remplacement|sostitut', re.I)
PREFIX = re.compile(r'^(gleis|gl\.|kante|quai|voie|binario|steg|perron)\s+', re.I)
LEVELS_QUERY = ('[out:json][timeout:300];area["ISO3166-1"="CH"][admin_level=2]->.ch;'
                '(nwr(area.ch)["public_transport"="platform"]["level"]["level"!="0"];'
                'nwr(area.ch)["railway"="platform"]["level"]["level"!="0"];);out tags bb;')
GRID, SIDE_MIN = 0.0005, 1.5


def get(url):
    return http_get(url, ua=UA, timeout=300, retries=2)


def actual_date_csv(package, suffix):
    m = re.search(r'https://[^"\'\s]*/download/' + re.escape(suffix) + r'(?=["\'\s])', get(OTD + package).decode('utf-8'))
    if not m:
        raise SystemExit(f'{suffix} not found in {package}')
    print('downloading', suffix, file=sys.stderr)
    return get(m.group(0)).decode('utf-8-sig')


def key_of(ref):
    s = PREFIX.sub('', ref.strip()).upper()
    m = re.match(r'\d+', s)
    return m.group(0) if m else re.sub(r'[^0-9A-Z]', '', s)


def ref_of(designation):
    ref = PREFIX.sub('', designation.strip())
    return ref if len(ref) <= 4 else ''


def offset_m(ll, origin):
    kx, ky = local_proj(*origin)
    return (ll[0] - origin[0]) * kx, (ll[1] - origin[1]) * ky


def near(a, b, metres):
    dx, dy = offset_m(a, b)
    return dx * dx + dy * dy <= metres * metres


def angle_diff(a, b):
    return abs((a - b + 180) % 360 - 180)


def osm_levels(path=None):
    try:
        if path:
            data = json.load(open(path, encoding='utf-8'))
        else:
            import osm_pbf
            print('reading platform levels from OSM extract', file=sys.stderr)
            data = osm_pbf.query(LEVELS_QUERY)
    except (Exception, SystemExit) as e:
        print(f'no OSM levels ({e})', file=sys.stderr)
        return []
    out = []
    for el in data.get('elements', []):
        t = el.get('tags', {})
        try:
            level = float(str(t['level']).split(';')[0].split(',')[0])
        except ValueError:
            continue
        b = el.get('bounds') or {'minlon': el.get('lon'), 'maxlon': el.get('lon'), 'minlat': el.get('lat'), 'maxlat': el.get('lat')}
        if b['minlon'] is None:
            continue
        refs = {key_of(r) for r in re.split(r'[;,]', f"{t.get('ref', '')};{t.get('local_ref', '')}") if r.strip()}
        out.append({'refs': refs, 'uic': t.get('uic_ref', ''), 'level': int(level) if level.is_integer() else level,
                    'box': (b['minlon'], b['minlat'], b['maxlon'], b['maxlat'])})
    return out


def level_of(edge, uic, levels):
    best = None
    for p in levels:
        if p['uic'] and p['uic'] != uic:
            continue
        if p['refs'] and ((edge['ref'] and key_of(edge['ref']) not in p['refs']) or (not edge['ref'] and p['uic'] != uic)):
            continue
        x = min(max(edge['ll'][0], p['box'][0]), p['box'][2])
        y = min(max(edge['ll'][1], p['box'][1]), p['box'][3])
        d = math.hypot(*offset_m(edge['ll'], (x, y)))
        if d <= 20 and (best is None or d < best[0]):
            best = (d, p['level'])
    return best[1] if best else None


def rows(text):
    return csv.DictReader(io.StringIO(text), delimiter=';')


def mode_of(means):
    m = means.upper()
    if 'TRAIN' in m or 'RACK_RAILWAY' in m: return 't'
    if 'TRAM' in m or 'METRO' in m: return 'm'
    if 'BOAT' in m: return 's'
    if 'CABLE' in m or 'CHAIRLIFT' in m or 'ELEVATOR' in m: return 'c'
    return 'b'


def sector_index(traffic, sectors):
    points, by_id, out = {}, {}, {}
    for r in rows(traffic):
        if r['uicCountryCode'] == '85' and r['trafficPointElementType'] == 'BOARDING_PLATFORM' and r['wgs84East']:
            key = ','.join(str(round(float(r[k]) * 1e5)) for k in ('wgs84East', 'wgs84North'))
            points.setdefault(key, []).append((r['sloid'], r['number'], r['designation']))
    for r in rows(sectors):
        if r['type'] == 'SECTOR' and re.fullmatch('[A-Z]', r['designation']) and r['wgs84East']:
            by_id.setdefault(r['trafficPointSloid'], []).append(
                [r['designation'], round(float(r['wgs84East']) * 1e5), round(float(r['wgs84North']) * 1e5)])
    for key, edges in points.items():
        if len({(uic, ref) for _, uic, ref in edges}) != 1:
            continue
        for sloid, uic, ref in edges:
            if sloid in by_id:
                out[key] = [uic, ref, sorted(by_id[sloid])]
    return out


def tram_marks(traffic, records):
    stations, out = {}, {}
    for r in records:
        if r['kt'] == 'BS' and r['art'] == 'Regelhaltestelle' and r['tramlinien'] and r['geo_point_2d']:
            p = r['geo_point_2d']
            stations.setdefault('85' + str(r['hst_nr']).zfill(5), []).append(((p['lon'], p['lat']), r['tramlinien']))
    for r in rows(traffic):
        if r['number'] not in stations or r['trafficPointElementType'] != 'BOARDING_PLATFORM' or not r['wgs84East']:
            continue
        pt = float(r['wgs84East']), float(r['wgs84North'])
        key = ','.join(str(round(x * 1e5)) for x in pt)
        for mark, lines in stations[r['number']]:
            if near(pt, mark, 5):
                for line in lines:
                    if sum(line in ls and near(pt, p, 10) for p, ls in stations[r['number']]) == 1:
                        out.setdefault(key, {})[line] = [round(x * 1e5) for x in mark]
    return out


def grid_of(ll):
    return int(math.floor(ll[0] / GRID)), int(math.floor(ll[1] / GRID))


def index_points(items, ll_of):
    grid = {}
    for it in items:
        grid.setdefault(grid_of(ll_of(it)), []).append(it)
    return grid


def around(grid, ll, rings=1):
    x, y = grid_of(ll)
    for dx in range(-rings, rings + 1):
        for dy in range(-rings, rings + 1):
            yield from grid.get((x + dx, y + dy), ())


class Roads:
    def __init__(self, segments):
        self.grid = {}
        for seg in segments:
            a, b = (seg[0], seg[1]), (seg[2], seg[3])
            steps = max(1, int(math.hypot(b[0] - a[0], b[1] - a[1]) / (GRID / 2)))
            for c in {grid_of((a[0] + (b[0] - a[0]) * i / steps, a[1] + (b[1] - a[1]) * i / steps)) for i in range(steps + 1)}:
                self.grid.setdefault(c, []).append(seg)

    def bearing_at(self, ll, kinds):
        found = []
        for seg in {id(s): s for s in around(self.grid, ll)}.values():
            if seg[4] not in kinds:
                continue
            ax, ay = offset_m((seg[0], seg[1]), ll)
            bx, by = offset_m((seg[2], seg[3]), ll)
            dx, dy = bx - ax, by - ay
            n = dx * dx + dy * dy
            if not n:
                continue
            t = max(0, min(1, -(ax * dx + ay * dy) / n))
            fx, fy = ax + t * dx, ay + t * dy
            found.append((math.hypot(fx, fy), math.degrees(math.atan2(dx, dy)) % 360, seg[5], -fx, -fy))
        if not found:
            return None
        found.sort()
        d, heading, oneway, px, py = found[0]
        if d > 25 or (d < SIDE_MIN and not oneway):
            return None
        if any(d2 - d < 3 and min(angle_diff(h2, heading), angle_diff(h2, heading + 180)) > 30 for d2, h2, *_ in found[1:]):
            return None
        if oneway:
            return round(heading if oneway > 0 else heading + 180) % 360
        on_right = px * math.cos(math.radians(heading)) - py * math.sin(math.radians(heading)) > 0
        return round(heading if on_right else heading + 180) % 360


def norm_name(name):
    return re.sub(r'[^0-9a-zäöüéèàâêîôûç]+', ' ', name.lower()).strip()


def osm_poles(st, uic, osm_grid, taken):
    full, short, poles = norm_name(st['name']), norm_name(st['name'].split(',', 1)[-1]), []
    for lon, lat, kind, name, _, uic_ref, modes in around(osm_grid, st['ll'], rings=7):
        if kind != 'p' or (st['mode'] == 'b' and 'b' not in modes):
            continue
        if not near((lon, lat), st['ll'], 300) or (uic_ref != uic and norm_name(name) not in (full, short)):
            continue
        if any(near((lon, lat), q, 20) for q in around(taken, (lon, lat))):
            continue
        if not any(near((lon, lat), q, 12) for q in poles):
            poles.append((lon, lat))
    return poles if len(poles) <= 6 else []


# ---------------------------------------------------------------- shelter.js (--shelter)

def build_shelter(argv):
    ORDER = ['open', 'roof', 'underground', 'indoor']
    CODE = {'open': 'o', 'roof': 'r', 'underground': 'u', 'indoor': 'i'}
    PFX = 'ch:1:sloid:'
    src = argv[0] if argv else 'shelter.csv'
    out = os.path.join(ROOT, 'shelter.js')
    by, refuge = collections.defaultdict(collections.Counter), {}
    with open(src, encoding='utf-8') as f:
        for r in csv.DictReader(f):
            s = r['sloid']
            if not s.startswith(PFX):
                continue
            by[s][r['class']] += 1
            if r['refuge_s']:
                refuge[s] = min(round(float(r['refuge_s'])), refuge.get(s, 10**9))
    q = {}
    for s, c in by.items():
        cls = max(c.items(), key=lambda kv: (kv[1], -ORDER.index(kv[0])))[0]
        if cls != 'open' or s in refuge:
            q[s[len(PFX):]] = [CODE[cls], refuge.get(s)]
    by_stop = collections.defaultdict(list)
    for sloid, (code, secs) in q.items():
        stop, _, rest = sloid.partition(':')
        assert stop.isdigit() and stop == str(int(stop)) and (rest or ':' not in sloid), sloid
        assert all(c.isdigit() or c in ':A' for c in rest), sloid
        by_stop[int(stop)].append(f"{rest}{code}{'' if secs is None else secs}")
    parts, last = [], 0
    for stop in sorted(by_stop):
        parts.append(f"{stop - last} {','.join(sorted(by_stop[stop]))}")
        last = stop
    date = datetime.date.fromtimestamp(os.path.getmtime(src)).isoformat()
    with open(out, 'w', encoding='utf-8') as f:
        f.write('// Generated by tools/build_platforms.py --shelter from the engine shelter tool (OSM). See docs/less-outside.md.\n')
        f.write('window.SHELTER_DATA = ')
        json.dump({'date': date, 's': ';'.join(parts)}, f, separators=(',', ':'))
        f.write(';\n')
    print(f'{len(q)} boarding points -> {out}', file=sys.stderr)


# ---------------------------------------------------------------- PDF plan label colors (--plan-colors)

def plan_label_colors(argv):
    if len(argv) < 3:
        sys.exit('Usage: build_platforms.py --plan-colors TEXT.xml PAGE.ppm SCALE [REGEX]')
    xml, ppm, scale = argv[0], argv[1], float(argv[2])
    wanted = re.compile(argv[3] if len(argv) > 3 else r'^(\d{1,3}[A-Z]?|[A-Z]{1,2}\d{1,3}|[a-z]\d)$')
    with open(ppm, 'rb') as f:
        if f.readline().strip() != b'P6':
            sys.exit('picture must be a binary PPM')
        line = f.readline()
        while line.startswith(b'#'):
            line = f.readline()
        width, height = map(int, line.split())
        f.readline()
        pixels = f.read()
    found = collections.defaultdict(collections.Counter)
    for label in ET.parse(xml).getroot().iter('line'):
        text = label.get('text', '').strip()
        if not wanted.match(text):
            continue
        x0, y0, x1, y1 = [float(v) * scale for v in label.get('bbox').split()]
        ch = label.find('.//char')
        ink = ch.get('color') if ch is not None else ''
        size = label.find('font').get('size')
        margin = (y1 - y0) * 0.18
        around_c = collections.Counter()
        for y in range(max(0, int(y0 - margin)), min(height, int(y1 + margin))):
            for x in range(max(0, int(x0 - margin)), min(width, int(x1 + margin))):
                i = (y * width + x) * 3
                around_c[(pixels[i], pixels[i + 1], pixels[i + 2])] += 1
        ink_rgb = tuple(int(ink[i:i + 2], 16) for i in (1, 3, 5)) if ink else None
        ground = [c for c, _ in around_c.most_common(6) if not ink_rgb or max(abs(a - b) for a, b in zip(c, ink_rgb)) > 40]
        if ground:
            found[text]['#%02X%02X%02X' % ground[0] + f' text {ink} size {size}'] += 1
    order = lambda lbl: (m.group(1), int(m.group(2))) if (m := re.match(r'([A-Za-z]*)(\d+)', lbl)) else (lbl, 0)
    for text in sorted(found, key=order):
        print(text, dict(found[text]))


def main():
    if len(sys.argv) > 1 and sys.argv[1] == '--shelter':
        return build_shelter(sys.argv[2:])
    if len(sys.argv) > 1 and sys.argv[1] == '--plan-colors':
        return plan_label_colors(sys.argv[2:])
    if len(sys.argv) >= 3:
        traffic = open(sys.argv[1], encoding='utf-8-sig').read()
        service = open(sys.argv[2], encoding='utf-8-sig').read()
        marks = json.load(open(sys.argv[5], encoding='utf-8')) if len(sys.argv) > 5 else []
        sectors = open(sys.argv[4], encoding='utf-8-sig').read() if len(sys.argv) > 4 else ''
        levels = osm_levels(sys.argv[3] if len(sys.argv) > 3 else None)
        osm = json.load(open(sys.argv[3], encoding='utf-8')) if len(sys.argv) > 3 else {}
    else:
        traffic = actual_date_csv('traffic-point-v2', 'actual-date-world-traffic-point.csv')
        service = actual_date_csv('service-point-v2', 'actual-date-swiss-service-point.csv')
        marks = json.loads(get(BASEL_STOPS))
        page = get(OTD + '52c157d0-e6bc-406b-8e7d-63713aa28585').decode()
        sectors = get(re.search(r'https://[^"< ]+/download/actual-date-sectors-and-sector-groups.csv', page).group()).decode('utf-8-sig')
        osm_file = os.path.join(ROOT, 'data', 'raw', 'osm-stops.json')
        osm = json.load(open(osm_file, encoding='utf-8')) if os.path.exists(osm_file) else {}
        levels = osm_levels(osm_file if osm else None)

    roads, osm_grid = Roads(osm.get('roads', [])), index_points(osm.get('stops', []), lambda s: (s[0], s[1]))
    stops = {}
    for r in rows(service):
        if r['uicCountryCode'] == '85' and r['wgs84East']:
            stops[r['number']] = {'name': r['designationOfficial'], 'mode': mode_of(r['meansOfTransport']),
                                  'stop': r['stopPoint'] == 'true', 'll': (float(r['wgs84East']), float(r['wgs84North'])), 'edges': []}
    for r in rows(traffic):
        if r['trafficPointElementType'] != 'BOARDING_PLATFORM' or r['uicCountryCode'] != '85' or not r['wgs84East'] or TEMPORARY.search(r['designation']):
            continue
        st = stops.setdefault(r['number'], {'name': r['designationOfficial'], 'mode': 'b', 'stop': True,
                                            'll': (float(r['wgs84East']), float(r['wgs84North'])), 'edges': []})
        st['edges'].append({'ref': ref_of(r['designation']), 'main': r['designation'] == r['designationOperational'],
                            'bearing': round(float(r['compassDirection'])) % 360 if r['compassDirection'] else None,
                            'll': (float(r['wgs84East']), float(r['wgs84North']))})

    taken = index_points([e['ll'] for st in stops.values() for e in st['edges']], lambda ll: ll)
    out, n_edges, n_levels, score = {}, 0, 0, []
    stats = collections.Counter()
    for uic in sorted(stops):
        st = stops[uic]
        edges, street = st['edges'], st['mode'] in 'bm'
        if edges and all(e['bearing'] == 0 for e in edges):
            stats['0deg'] += 1
            for e in edges:
                e['bearing'] = None
        if not edges:
            if not st['stop']:
                continue
            poles = osm_poles(st, uic, osm_grid, taken) if street else []
            stats['osm_stops'] += bool(poles)
            stats['osm_poles'] += len(poles)
            stats['no_data'] += not poles
            edges = ([{'ref': '', 'main': True, 'bearing': None, 'll': ll, 'src': 'o'} for ll in poles]
                     or [{'ref': '', 'main': True, 'bearing': None, 'll': st['ll'], 'src': 's'}])
        edges.sort(key=lambda e: (e['ref'], not e['main']))
        kept = []
        for e in edges:
            twin = next((k for k in kept if k['ref'] == e['ref'] and near(k['ll'], e['ll'], 8)
                         and (k['bearing'] is None or e['bearing'] is None or angle_diff(k['bearing'], e['bearing']) <= 30)), None)
            if twin:
                if twin['bearing'] is None:
                    twin['bearing'] = e['bearing']
            else:
                kept.append(e)
        for e in kept:
            if not street or e.get('src') == 's':
                continue
            guess = roads.bearing_at(e['ll'], 'rt' if st['mode'] == 'm' else 'r')
            if e['bearing'] is not None:
                score.append((e['bearing'], guess))
            elif guess is not None:
                e['bearing'], e['src'] = guess, e.get('src', '') + 'b'
                stats['road_dir'] += 1
        guessed = [e for e in kept if 'b' in e.get('src', '')]
        if len(kept) == 2 and guessed and kept[0]['bearing'] is not None and kept[1]['bearing'] is not None and angle_diff(kept[0]['bearing'], kept[1]['bearing']) < 60:
            for e in guessed:
                e['bearing'], e['src'] = None, e['src'].replace('b', '')
                stats['road_dir'] -= 1
        packed = []
        for e in kept:
            level = level_of(e, uic, levels)
            item = [round(e['ll'][0] * 1e5), round(e['ll'][1] * 1e5), e['ref'], e['bearing'], level, e.get('src', '')]
            while len(item) > 2 and item[-1] in (None, ''):
                item.pop()
            n_levels += level is not None
            packed.append(item)
        out[uic] = [st['name'], st['mode'], packed]
        n_edges += len(packed)

    with open(OUT, 'w', encoding='utf-8') as f:
        f.write('// Generated by tools/build_platforms.py. Source: opentransportdata.swiss (ATLAS service + traffic points).\n')
        f.write('window.PLATFORM_DATA = ')
        json.dump({'date': datetime.date.today().isoformat(), 'stops': out}, f, ensure_ascii=False, separators=(',', ':'))
        f.write(';\n')
        if sectors:
            f.write('window.PLATFORM_DATA.sectors = ')
            json.dump(sector_index(traffic, sectors), f, separators=(',', ':'))
            f.write(';\n')
        if marks:
            f.write('window.PLATFORM_DATA.tramMarks = ')
            json.dump(tram_marks(traffic, marks), f, separators=(',', ':'))
            f.write(';\n')
    tried = [(a, b) for a, b in score if b is not None]
    if tried:
        good = sum(angle_diff(a, b) <= 60 for a, b in tried)
        print(f'road direction check: {len(tried)}/{len(score)}, {good} ({100 * good / len(tried):.1f}%) within 60deg', file=sys.stderr)
    print(f'{len(out)} stops, {n_edges} edges ({n_levels} levelled), {dict(stats)} -> {OUT} ({os.path.getsize(OUT) // 1024} KB)', file=sys.stderr)


if __name__ == '__main__':
    main()
