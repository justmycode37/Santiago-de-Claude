#!/usr/bin/env python3
"""Build data/stops/platforms.js (ATLAS + OSM stop levels/poles/road directions), plus --shelter and --plan-colors tools."""

import collections, csv, datetime, io, json, math, os, re, sys, xml.etree.ElementTree as ET

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from tool_lib import ROOT, _REF_PREFIX as PREFIX, angle_diff, atomic_write, http_get, key_of, local_proj

OUT, OTD = os.path.join(ROOT, 'data/stops/platforms.js'), 'https://data.opentransportdata.swiss/dataset/'
BASEL_STOPS = 'https://data.bs.ch/api/explore/v2.1/catalog/datasets/100065/exports/json'
UA, TEMPORARY, GRID, SIDE_MIN = (
    'Mozilla/5.0 (data/stops/platforms.js builder)',
    re.compile(r'ersatz|umleitung|remplacement|sostitut', re.I),
    0.0005,
    1.5,
)
LEVELS_QUERY = (
    '[out:json][timeout:300];area["ISO3166-1"="CH"][admin_level=2]->.ch;'
    '(nwr(area.ch)["public_transport"="platform"]["level"]["level"!="0"];'
    'nwr(area.ch)["railway"="platform"]["level"]["level"!="0"];);out tags bb;'
)
get = lambda url: http_get(url, ua=UA, timeout=300, retries=2)
ref_of = lambda d: ref if len(ref := PREFIX.sub('', d.strip())) <= 4 else ''
rows, grid_of = (
    (lambda t: csv.DictReader(io.StringIO(t), delimiter=';')),
    (lambda ll: (int(math.floor(ll[0] / GRID)), int(math.floor(ll[1] / GRID)))),
)
norm_name = lambda name: re.sub(r'[^0-9a-zäöüéèàâêîôûç]+', ' ', name.lower()).strip()
around = lambda g, ll, r=1: (
    it
    for dx in range(-r, r + 1)
    for dy in range(-r, r + 1)
    for it in g.get((grid_of(ll)[0] + dx, grid_of(ll)[1] + dy), ())
)
offset_m = lambda ll, origin: (
    (ll[0] - origin[0]) * local_proj(*origin)[0],
    (ll[1] - origin[1]) * local_proj(*origin)[1],
)
near = lambda a, b, metres: math.hypot(*offset_m(a, b)) <= metres


def actual_date_csv(package, suffix):
    if not (
        m := re.search(
            r'https://[^"\'\s]*/download/' + re.escape(suffix) + r'(?=["\'\s])', get(OTD + package).decode('utf-8')
        )
    ):
        raise SystemExit(f'{suffix} not found in {package}')
    print('downloading', suffix, file=sys.stderr)
    return get(m.group(0)).decode('utf-8-sig')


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
        b = el.get('bounds') or {
            'minlon': el.get('lon'),
            'maxlon': el.get('lon'),
            'minlat': el.get('lat'),
            'maxlat': el.get('lat'),
        }
        if b['minlon'] is not None:
            refs = {key_of(r) for r in re.split(r'[;,]', f"{t.get('ref', '')};{t.get('local_ref', '')}") if r.strip()}
            out.append(
                {
                    'refs': refs,
                    'uic': t.get('uic_ref', ''),
                    'level': int(level) if level.is_integer() else level,
                    'box': (b['minlon'], b['minlat'], b['maxlon'], b['maxlat']),
                }
            )
    return out


# All four tracks of Zürich Hardbrücke are on the ground. OpenStreetMap has them on levels 1 and 2. The planner's
# answers put the same right with `mapped_level` (engine/rust/crates/ways/src/numbers.rs).
ON_THE_GROUND = {'8503020'}


def level_of(edge, uic, levels):
    if uic in ON_THE_GROUND:
        return None
    return min(
        (
            (d, p['level'])
            for p in levels
            if not (p['uic'] and p['uic'] != uic)
            and not (
                p['refs']
                and ((edge['ref'] and key_of(edge['ref']) not in p['refs']) or (not edge['ref'] and p['uic'] != uic))
            )
            if (
                d := math.hypot(
                    *offset_m(
                        edge['ll'],
                        (
                            min(max(edge['ll'][0], p['box'][0]), p['box'][2]),
                            min(max(edge['ll'][1], p['box'][1]), p['box'][3]),
                        ),
                    )
                )
            )
            <= 20
        ),
        key=lambda x: x[0],
        default=(0, None),
    )[1]


def mode_of(means):
    m = means.upper()
    return next(
        (
            c
            for c, ks in (
                ('t', ('TRAIN', 'RACK_RAILWAY')),
                ('m', ('TRAM', 'METRO')),
                ('s', ('BOAT',)),
                ('c', ('CABLE', 'CHAIRLIFT', 'ELEVATOR')),
            )
            if any(k in m for k in ks)
        ),
        'b',
    )


def sector_index(traffic, sectors):
    points, by_id = collections.defaultdict(list), collections.defaultdict(list)
    for r in rows(traffic):
        if r['uicCountryCode'] == '85' and r['trafficPointElementType'] == 'BOARDING_PLATFORM' and r['wgs84East']:
            points[','.join(str(round(float(r[k]) * 1e5)) for k in ('wgs84East', 'wgs84North'))].append(
                (r['sloid'], r['number'], r['designation'])
            )
    for r in rows(sectors):
        if r['type'] == 'SECTOR' and re.fullmatch('[A-Z]', r['designation']) and r['wgs84East']:
            by_id[r['trafficPointSloid']].append(
                [r['designation'], round(float(r['wgs84East']) * 1e5), round(float(r['wgs84North']) * 1e5)]
            )
    return {
        key: [uic, ref, sorted(by_id[sloid])]
        for key, edges in points.items()
        if len({(u, r) for _, u, r in edges}) == 1
        for sloid, uic, ref in edges
        if sloid in by_id
    }


def tram_marks(traffic, records):
    stations, out = collections.defaultdict(list), collections.defaultdict(dict)
    for r in records:
        if r['kt'] == 'BS' and r['art'] == 'Regelhaltestelle' and r['tramlinien'] and r['geo_point_2d']:
            stations['85' + str(r['hst_nr']).zfill(5)].append(
                ((r['geo_point_2d']['lon'], r['geo_point_2d']['lat']), r['tramlinien'])
            )
    for r in rows(traffic):
        if r['number'] in stations and r['trafficPointElementType'] == 'BOARDING_PLATFORM' and r['wgs84East']:
            pt = float(r['wgs84East']), float(r['wgs84North'])
            key = ','.join(str(round(x * 1e5)) for x in pt)
            for mark, line in (
                (m, l)
                for m, ls in stations[r['number']]
                if near(pt, m, 5)
                for l in ls
                if sum(l in s2 and near(pt, p, 10) for p, s2 in stations[r['number']]) == 1
            ):
                out[key][line] = [round(x * 1e5) for x in mark]
    return dict(out)


def index_points(items, ll_of=lambda p: p):
    grid = collections.defaultdict(list)
    for it in items:
        grid[grid_of(ll_of(it))].append(it)
    return grid


class Roads:
    def __init__(self, segments):
        self.grid = collections.defaultdict(list)
        for seg in segments:
            a, b = (seg[0], seg[1]), (seg[2], seg[3])
            steps = max(1, int(math.hypot(b[0] - a[0], b[1] - a[1]) / (GRID / 2)))
            for c in {
                grid_of((a[0] + (b[0] - a[0]) * i / steps, a[1] + (b[1] - a[1]) * i / steps)) for i in range(steps + 1)
            }:
                self.grid[c].append(seg)

    def bearing_at(self, ll, kinds):
        found = []
        for seg in (s for s in {id(s): s for s in around(self.grid, ll)}.values() if s[4] in kinds):
            (ax, ay), (bx, by) = offset_m((seg[0], seg[1]), ll), offset_m((seg[2], seg[3]), ll)
            dx, dy = bx - ax, by - ay
            if n := dx * dx + dy * dy:
                t = max(0, min(1, -(ax * dx + ay * dy) / n))
                fx, fy = ax + t * dx, ay + t * dy
                found.append((math.hypot(fx, fy), math.degrees(math.atan2(dx, dy)) % 360, seg[5], -fx, -fy))
        if not (found := sorted(found)):
            return None
        d, heading, oneway, px, py = found[0]
        if (
            d > 25
            or (d < SIDE_MIN and not oneway)
            or any(
                d2 - d < 3 and min(angle_diff(h2, heading), angle_diff(h2, heading + 180)) > 30
                for d2, h2, *_ in found[1:]
            )
        ):
            return None
        fwd = oneway > 0 if oneway else px * math.cos(math.radians(heading)) - py * math.sin(math.radians(heading)) > 0
        return round(heading if fwd else heading + 180) % 360


def osm_poles(st, uic, osm_grid, taken):
    full, short, poles = norm_name(st['name']), norm_name(st['name'].split(',', 1)[-1]), []
    for lon, lat, kind, name, _, uic_ref, modes in around(osm_grid, st['ll'], r=7):
        if (
            kind == 'p'
            and (st['mode'] != 'b' or 'b' in modes)
            and near((lon, lat), st['ll'], 300)
            and (uic_ref == uic or norm_name(name) in (full, short))
            and not any(near((lon, lat), q, 20) for q in around(taken, (lon, lat)))
            and not any(near((lon, lat), q, 12) for q in poles)
        ):
            poles.append((lon, lat))
    return poles if len(poles) <= 6 else []


def build_shelter(argv):
    ORDER, CODE, PFX = (
        ['open', 'roof', 'underground', 'indoor'],
        {'open': 'o', 'roof': 'r', 'underground': 'u', 'indoor': 'i'},
        'ch:1:sloid:',
    )
    src, out = argv[0] if argv else 'shelter.csv', os.path.join(ROOT, 'engine/rust/crates/answer/src/shelter.json')
    by, refuge = collections.defaultdict(collections.Counter), {}
    for r in csv.DictReader(open(src, encoding='utf-8')):
        if (s := r['sloid']).startswith(PFX):
            by[s][r['class']] += 1
            if r['refuge_s']:
                refuge[s] = min(round(float(r['refuge_s'])), refuge.get(s, 10**9))
    by_stop, n_q = collections.defaultdict(list), 0
    for s, c in by.items():
        if (cls := max(c.items(), key=lambda kv: (kv[1], -ORDER.index(kv[0])))[0]) != 'open' or s in refuge:
            n_q += 1
            stop, _, rest = (sloid := s[len(PFX) :]).partition(':')
            assert (
                stop.isdigit()
                and stop == str(int(stop))
                and (rest or ':' not in sloid)
                and all(ch.isdigit() or ch in ':A' for ch in rest)
            ), sloid
            by_stop[int(stop)].append(f"{rest}{CODE[cls]}{refuge.get(s, '')}")
    stops = sorted(by_stop)
    parts = [f"{s - p} {','.join(sorted(by_stop[s]))}" for p, s in zip([0, *stops], stops)]
    data = {'date': datetime.date.fromtimestamp(os.path.getmtime(src)).isoformat(), 's': ';'.join(parts)}
    atomic_write(out, json.dumps(data, separators=(',', ':')))
    print(f'{n_q} boarding points -> {out}; now: npm run shared', file=sys.stderr)


def plan_label_colors(argv):
    if len(argv) < 3:
        sys.exit('Usage: build_platforms.py --plan-colors TEXT.xml PAGE.ppm SCALE [REGEX]')
    xml, ppm, scale, wanted = (
        argv[0],
        argv[1],
        float(argv[2]),
        re.compile(argv[3] if len(argv) > 3 else r'^(\d{1,3}[A-Z]?|[A-Z]{1,2}\d{1,3}|[a-z]\d)$'),
    )
    with open(ppm, 'rb') as f:
        if f.readline().strip() != b'P6':
            sys.exit('picture must be a binary PPM')
        while (line := f.readline()).startswith(b'#'):
            pass
        width, height = map(int, line.split())
        f.readline()
        pixels = f.read()
    found = collections.defaultdict(collections.Counter)
    for label in ET.parse(xml).getroot().iter('line'):
        if wanted.match(text := label.get('text', '').strip()):
            x0, y0, x1, y1 = [float(v) * scale for v in label.get('bbox').split()]
            ink = ch.get('color') if (ch := label.find('.//char')) is not None else ''
            size, margin = label.find('font').get('size'), (y1 - y0) * 0.18
            around_c = collections.Counter(
                (pixels[i], pixels[i + 1], pixels[i + 2])
                for y in range(max(0, int(y0 - margin)), min(height, int(y1 + margin)))
                for x in range(max(0, int(x0 - margin)), min(width, int(x1 + margin)))
                for i in ((y * width + x) * 3,)
            )
            ink_rgb = tuple(int(ink[i : i + 2], 16) for i in (1, 3, 5)) if ink else None
            if ground := [
                c for c, _ in around_c.most_common(6) if not ink_rgb or max(abs(a - b) for a, b in zip(c, ink_rgb)) > 40
            ]:
                found[text]['#%02X%02X%02X' % ground[0] + f' text {ink} size {size}'] += 1
    for text in sorted(
        found, key=lambda lbl: (m.group(1), int(m.group(2))) if (m := re.match(r'([A-Za-z]*)(\d+)', lbl)) else (lbl, 0)
    ):
        print(text, dict(found[text]))


def main():
    if len(sys.argv) > 1 and sys.argv[1] in ('--shelter', '--plan-colors'):
        return (build_shelter if sys.argv[1] == '--shelter' else plan_label_colors)(sys.argv[2:])
    rd = lambda p: open(p, encoding='utf-8-sig').read()
    if len(sys.argv) >= 3:
        traffic, service = rd(sys.argv[1]), rd(sys.argv[2])
        marks, sectors = (
            (json.load(open(sys.argv[5], encoding='utf-8')) if len(sys.argv) > 5 else []),
            (rd(sys.argv[4]) if len(sys.argv) > 4 else ''),
        )
        osm_file = sys.argv[3] if len(sys.argv) > 3 else None
        osm, levels = (json.load(open(osm_file, encoding='utf-8')) if osm_file else {}), osm_levels(osm_file)
    else:
        traffic = actual_date_csv('traffic-point-v2', 'actual-date-world-traffic-point.csv')
        service = actual_date_csv('service-point-v2', 'actual-date-swiss-service-point.csv')
        marks, page = json.loads(get(BASEL_STOPS)), get(OTD + '52c157d0-e6bc-406b-8e7d-63713aa28585').decode()
        sectors = get(
            re.search(r'https://[^"< ]+/download/actual-date-sectors-and-sector-groups.csv', page).group()
        ).decode('utf-8-sig')
        osm_file = os.path.join(ROOT, 'data', 'raw', 'osm-stops.json')
        osm = json.load(open(osm_file, encoding='utf-8')) if os.path.exists(osm_file) else {}
        levels = osm_levels(osm_file if osm else None)
    roads, osm_grid, stops = Roads(osm.get('roads', [])), index_points(osm.get('stops', []), lambda s: (s[0], s[1])), {}
    ll = lambda r: (float(r['wgs84East']), float(r['wgs84North']))
    for r in rows(service):
        if r['uicCountryCode'] == '85' and r['wgs84East']:
            stops[r['number']] = {
                'name': r['designationOfficial'],
                'mode': mode_of(r['meansOfTransport']),
                'stop': r['stopPoint'] == 'true',
                'll': ll(r),
                'edges': [],
            }
    for r in rows(traffic):
        if (
            r['trafficPointElementType'] == 'BOARDING_PLATFORM'
            and r['uicCountryCode'] == '85'
            and r['wgs84East']
            and not TEMPORARY.search(r['designation'])
        ):
            st = stops.setdefault(
                r['number'], {'name': r['designationOfficial'], 'mode': 'b', 'stop': True, 'll': ll(r), 'edges': []}
            )
            st['edges'].append(
                {
                    'ref': ref_of(r['designation']),
                    'main': r['designation'] == r['designationOperational'],
                    'bearing': round(float(r['compassDirection'])) % 360 if r['compassDirection'] else None,
                    'll': ll(r),
                }
            )
    taken, out, n_edges, n_levels, score, stats = (
        index_points([e['ll'] for st in stops.values() for e in st['edges']]),
        {},
        0,
        0,
        [],
        collections.Counter(),
    )
    for uic, st in sorted(stops.items()):
        edges, street = st['edges'], st['mode'] in 'bm'
        if edges and all(e['bearing'] == 0 for e in edges):
            stats['0deg'] += 1
            for e in edges:
                e['bearing'] = None
        if not edges:
            if not st['stop']:
                continue
            poles = osm_poles(st, uic, osm_grid, taken) if street else []
            stats.update({'osm_stops': int(bool(poles)), 'osm_poles': len(poles), 'no_data': int(not poles)})
            edges = [{'ref': '', 'main': True, 'bearing': None, 'll': p, 'src': 'o'} for p in poles] or [
                {'ref': '', 'main': True, 'bearing': None, 'll': st['ll'], 'src': 's'}
            ]
        kept = []
        for e in sorted(edges, key=lambda e: (e['ref'], not e['main'])):
            twin = next(
                (
                    k
                    for k in kept
                    if k['ref'] == e['ref']
                    and near(k['ll'], e['ll'], 8)
                    and (k['bearing'] is None or e['bearing'] is None or angle_diff(k['bearing'], e['bearing']) <= 30)
                ),
                None,
            )
            if twin:
                twin['bearing'] = e['bearing'] if twin['bearing'] is None else twin['bearing']
            else:
                kept.append(e)
        for e in kept:
            if street and e.get('src') != 's':
                guess = roads.bearing_at(e['ll'], 'rt' if st['mode'] == 'm' else 'r')
                if e['bearing'] is not None:
                    score.append((e['bearing'], guess))
                elif guess is not None:
                    e['bearing'], e['src'], stats['road_dir'] = guess, e.get('src', '') + 'b', stats['road_dir'] + 1
        guessed = [e for e in kept if 'b' in e.get('src', '')]
        if (
            len(kept) == 2
            and guessed
            and all(k['bearing'] is not None for k in kept)
            and angle_diff(kept[0]['bearing'], kept[1]['bearing']) < 60
        ):
            for e in guessed:
                e['bearing'], e['src'], stats['road_dir'] = None, e['src'].replace('b', ''), stats['road_dir'] - 1
        packed = []
        for e in kept:
            item = [
                round(e['ll'][0] * 1e5),
                round(e['ll'][1] * 1e5),
                e['ref'],
                e['bearing'],
                (lv := level_of(e, uic, levels)),
                e.get('src', ''),
            ]
            packed.append(item[: max(2, max((i + 1 for i, v in enumerate(item) if v not in (None, '')), default=2))])
            n_levels += lv is not None
        out[uic], n_edges = [st['name'], st['mode'], packed], n_edges + len(packed)
    with open(OUT, 'w', encoding='utf-8') as f:
        f.write(
            '// Generated by tools/build_platforms.py. Source: opentransportdata.swiss (ATLAS service + traffic points).\nwindow.PLATFORM_DATA = '
        )
        json.dump(
            {'date': datetime.date.today().isoformat(), 'stops': out}, f, ensure_ascii=False, separators=(',', ':')
        )
        f.write(';\n')
        for prop, val in (
            ('sectors', sector_index(traffic, sectors) if sectors else None),
            ('tramMarks', tram_marks(traffic, marks) if marks else None),
        ):
            if val is not None:
                f.write(f'window.PLATFORM_DATA.{prop} = ' + json.dumps(val, separators=(',', ':')) + ';\n')
    if tried := [(a, b) for a, b in score if b is not None]:
        print(
            f'road direction check: {len(tried)}/{len(score)}, {(g := sum(angle_diff(a, b) <= 60 for a, b in tried))} '
            f'({100 * g / len(tried):.1f}%) within 60deg',
            file=sys.stderr,
        )
    print(
        f'{len(out)} stops, {n_edges} edges ({n_levels} levelled), {dict(stats)} -> {OUT} ({os.path.getsize(OUT) // 1024} KB)',
        file=sys.stderr,
    )


if __name__ == '__main__':
    main()
