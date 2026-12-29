#!/usr/bin/env python3
"""Build data/ski/ areas from Geofabrik Switzerland OSM extract, plus `pistemap {check,grid,stations,fit}` tooling."""

import argparse, hashlib, json, math, os, re, sys, tempfile, urllib.error, urllib.parse, urllib.request, osmium
from types import SimpleNamespace

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from osm_pbf import CACHE, ROOT, extracts  # noqa: E402
from tool_lib import (  # noqa: E402
    DSU,
    Near,
    chain_lifts,
    dedup_places,
    dist_m,
    duration_s,
    length_m,
    lv95,
    resort_shares,
    slug as _slug,
    swisstopo_heights,
    winter_resort,
)

OUT, HEIGHTS = os.path.join(ROOT, 'data/ski'), os.path.join(CACHE, 'ski-heights.json')
LIFTS = set(
    'chair_lift gondola cable_car mixed_lift drag_lift t-bar j-bar platter rope_tow magic_carpet funicular'.split()
)
DIFFICULTY = {'novice', 'easy', 'intermediate', 'advanced', 'expert', 'freeride'}
EAT, TOWNS = {'restaurant', 'cafe', 'fast_food', 'bar', 'pub'}, {'city', 'town', 'village'}
GAP_M, PLACE_M, MIN_LIFTS, MIN_PISTE_M, STUB_M, SAME_M = 200, 150, 1, 1000, 50, 10
rnd, slug = (lambda lon, lat: [round(lon, 5), round(lat, 5)]), (lambda name: _slug(name, 'ski-area'))
difficulty = lambda t: (
    d
    if (d := 'freeride' if t.get('piste:difficulty') == 'extreme' else t.get('piste:difficulty')) in DIFFICULTY
    else ''
)
heights = lambda points: swisstopo_heights(points, HEIGHTS, ua='ski-areas-build/1.0')[0]
dead = lambda t, lift=False: (
    'yes' in (t.get('disused'), t.get('abandoned'), t.get('piste:abandoned'))
    or t.get('operational_status') in ('closed', 'out_of_order', 'abandoned')
    or (lift and 'no' in (t.get('access'), t.get('aerialway:access')))
)


def coords(w):
    try:
        return [rnd(n.lon, n.lat) for n in w.nodes]
    except osmium.InvalidLocationError:
        return None


def read(files):
    lifts, pistes, places, towns, resorts, piste_ids, routes, buildings = [], [], [], [], [], [], {}, []
    for f in files:
        print(f'reading {f}', file=sys.stderr)
        for o in (
            osmium.FileProcessor(f)
            .with_locations()
            .with_areas(osmium.filter.TagFilter(('landuse', 'winter_sports')))
            .with_filter(osmium.filter.KeyFilter('aerialway', 'piste:type', 'amenity', 'place', 'route', 'landuse'))
        ):
            t = o.tags
            if o.is_node() and 'name' in t:
                if t.get('amenity') in EAT:
                    places.append({'n': t['name'], 'k': t['amenity'], 'c': rnd(o.location.lon, o.location.lat)})
                elif t.get('place') in TOWNS:
                    towns.append((t['name'], rnd(o.location.lon, o.location.lat)))
            elif o.is_area() and (res := winter_resort(o)):
                resorts.append(res)
            elif o.is_way():
                kind, types, closed = (
                    t.get('aerialway'),
                    set(t.get('piste:type', '').split(';')),
                    len(o.nodes) > 2 and o.nodes[0].ref == o.nodes[-1].ref,
                )
                if kind in LIFTS and not dead(t, lift=True) and (c := coords(o)) and len(c) >= 2:
                    s = duration_s(t.get('aerialway:duration'))
                    lifts.append({'n': t.get('name', ''), 'k': kind, 'c': c, **({'s': s} if s and s <= 3600 else {})})
                elif (
                    types & {'downhill', 'connection'}
                    and not (closed and t.get('area') != 'no')
                    and not dead(t)
                    and (c := coords(o))
                    and len(c) >= 2
                ):
                    p = {
                        'n': t.get('piste:name') or t.get('name', ''),
                        'r': t.get('piste:ref') or t.get('ref', ''),
                        'c': c,
                        'd': difficulty(t),
                    }
                    if 'downhill' not in types or 'no' in (t.get('oneway'), t.get('piste:oneway')):
                        p['w'] = 1
                    elif '-1' in (t.get('oneway'), t.get('piste:oneway')):
                        c.reverse()
                    pistes.append(p)
                    piste_ids.append(o.id)
                elif t.get('amenity') in EAT and 'name' in t and closed and (c := coords(o)):
                    buildings.append(
                        (
                            {
                                'n': t['name'],
                                'k': t['amenity'],
                                'c': rnd(sum(x for x, _ in c) / len(c), sum(y for _, y in c) / len(c)),
                            },
                            c,
                        )
                    )
            elif (
                o.is_relation()
                and t.get('route') == 'piste'
                and 'downhill' in t.get('piste:type', '').split(';')
                and not dead(t)
            ):
                v = (t.get('piste:name') or t.get('name', ''), t.get('piste:ref') or t.get('ref', ''), difficulty(t))
                for m in (m for m in o.members if m.type == 'w'):
                    routes.setdefault(m.ref, []).append(v)
    for p, i in zip(pistes, piste_ids):
        for j, k in enumerate('nrd'):
            if not p[k] and len(vals := {v[j] for v in routes.get(i, ())}) == 1:
                p[k] = vals.pop()
    return SimpleNamespace(
        lifts=lifts,
        pistes=[{k: v for k, v in p.items() if v != ''} for p in pistes],
        places=dedup_places(places, buildings, SAME_M),
        towns=towns,
        resorts=resorts,
    )


def group_feats(feats):
    dsu, cell, grid = DSU(len(feats)), GAP_M / 111_195, {}
    for i, p in ((i, p) for i, f in enumerate(feats) for p in f['c']):
        grid.setdefault((int(p[0] // cell), int(p[1] // cell)), set()).add(i)
    for (gx, gy), here in grid.items():
        first = next(iter(here))
        for i in here:
            dsu.union(first, i)
        for there in (t for dx, dy in ((1, 0), (0, 1), (1, 1), (1, -1)) if (t := grid.get((gx + dx, gy + dy)))):
            dsu.union(first, next(iter(there)))
    return dsu


def name_of(pts, box, resorts, towns):
    if (shares := resort_shares(pts, resorts)) and shares[0][0] >= 0.2:
        return f'{shares[0][1]} / {shares[1][1]}' if len(shares) > 1 and shares[1][0] >= 0.25 else shares[0][1]
    return (
        min(towns, key=lambda t: dist_m(t[1], [(box[0] + box[2]) / 2, (box[1] + box[3]) / 2]))[0]
        if towns
        else 'Ski area'
    )


def turn_round(lifts, pistes):
    h, nl, nr = heights([f['c'][i] for f in lifts + pistes for i in (0, -1)]), 0, 0
    for kind, items in ((0, lifts), (1, pistes)):
        for f in items:
            a, b = h.get(lv95(f['c'][0])), h.get(lv95(f['c'][-1]))
            if (
                a is not None
                and b is not None
                and (b < a - max(10, 0.05 * length_m(f['c'])) if kind == 0 else ('w' not in f and b > a + 30))
            ):
                f['c'].reverse()
                nl, nr = nl + (kind == 0), nr + (kind == 1)
    return nl, nr


def _pistemap_cli(argv):
    TMP, NEAR = os.path.join(tempfile.gettempdir(), 'ski_pistemap'), 1.5 / 111.195
    UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36'
    SIGNED = re.compile(r'sig|token|expir|x-amz-|policy|key-pair-id|hmac', re.I)

    def fetch(url, accept):
        try:
            with urllib.request.urlopen(
                urllib.request.Request(url, headers={'User-Agent': UA, 'Accept': accept}), timeout=60
            ) as r:
                return r.status, r.headers, r.read()
        except urllib.error.HTTPError as e:
            return e.code, e.headers, b''
        except urllib.error.URLError as e:
            sys.exit(f'GET {url}: {e.reason}')

    def cache_path(url):
        os.makedirs(TMP, exist_ok=True)
        return os.path.join(TMP, hashlib.sha1(url.encode()).hexdigest()[:16] + '.img')

    def load(src):
        if os.path.isfile(src):
            return open(src, 'rb').read()
        if not os.path.isfile(path := cache_path(src)):
            status, _, data = fetch(src, 'image/jpeg')
            if status != 200:
                sys.exit(f'GET {src}: HTTP {status}')
            open(path, 'wb').write(data)
        return open(path, 'rb').read()

    def pix_size(data):
        try:
            return (p := pymupdf.Pixmap(data)).width, p.height
        except Exception:
            return None

    def page_with(doc, pix, w, h, ox=0, oy=0, s=1):
        pg = doc.new_page(width=w, height=h)
        pg.insert_image(pymupdf.Rect(-ox * s, -oy * s, (pix.width - ox) * s, (pix.height - oy) * s), pixmap=pix)
        return pg

    def label(pg, x, y, text, sz=11, color=(0, 0, 0)):
        pg.draw_rect(
            pymupdf.Rect(x - 1, y - sz, x + pymupdf.get_text_length(text, fontsize=sz) + 1, y + 2),
            color=None,
            fill=(1, 1, 1),
            fill_opacity=0.8,
        )
        pg.insert_text((x, y), text, fontsize=sz, color=color)

    def draw_grid(pg, x0, y0, x1, y1, s, step, ox=0, oy=0):
        for axis, lo, hi, o, span in ((0, x0, x1, ox, (y1 - oy) * s), (1, y0, y1, oy, (x1 - ox) * s)):
            for v in range(math.ceil(lo / step) * step, hi + 1, step):
                maj, c = v % (2 * step) == 0, (v - o) * s
                pg.draw_line(
                    (c, 0) if axis == 0 else (0, c),
                    (c, span) if axis == 0 else (span, c),
                    color=(1, 0, 0) if maj else (0, 0.3, 1),
                    width=0.6 if maj else 0.4,
                    stroke_opacity=0.7,
                )
                if maj:
                    label(pg, c + 2 if axis == 0 else 2, 12 if axis == 0 else c - 2, str(v), color=(0.8, 0, 0))

    def map_pixel(p, ll):
        n, (lon0, lat0) = len(p), p[0][:2]
        N, k = n + 3, math.cos(math.radians(lat0))
        basis = lambda lon, lat: (
            [math.hypot((lon - lon0) * k - (q[0] - lon0) * k, lat - q[1]) for q in p]
            + [1, (lon - lon0) * k, lat - lat0]
        )
        a = [basis(lon, lat) + [x, y] for lon, lat, x, y in p]
        a += [[a[i][j] for i in range(n)] + [0] * 5 for j in range(n, N)]
        for c in range(N):
            r = max(range(c, N), key=lambda i: abs(a[i][c]))
            a[c], a[r] = a[r], a[c]
            if not abs(a[c][c]) > 1e-10:
                return math.nan, math.nan
            for i in (i for i in range(N) if i != c):
                f = a[i][c] / a[c][c]
                for j in range(c, N + 2):
                    a[i][j] -= f * a[c][j]
        return tuple(sum(v * a[i][N + d] / a[i][i] for i, v in enumerate(basis(*ll))) for d in (0, 1))

    def on_map(m, ll):
        k = math.cos(math.radians(ll[1]))
        return (
            (x, y)
            if any(math.hypot((q[0] - ll[0]) * k, q[1] - ll[1]) <= NEAR for q in m['p'])
            and 0 <= (x := (xy := map_pixel(m['p'], ll))[0]) <= m['w']
            and 0 <= (y := xy[1]) <= m['h']
            else None
        )

    ap = argparse.ArgumentParser(prog='build_ski.py pistemap')
    sub = ap.add_subparsers(dest='cmd', required=True)
    for name, args in (
        ('check', [('url', {})]),
        ('stations', [('area', {})]),
        (
            'grid',
            [
                ('src', {}),
                *(('--' + c, {'type': int, 'default': 0}) for c in ('x0', 'y0', 'x1', 'y1')),
                ('--overview', {'action': 'store_true'}),
                ('--out', {}),
            ],
        ),
        (
            'fit',
            [('area', {}), ('points', {}), ('--url', {}), ('--overlay', {}), ('--panel', {'type': int, 'default': 0})],
        ),
    ):
        sp = sub.add_parser(name)
        for k, kw in args:
            sp.add_argument(k, **kw)
    a = ap.parse_args(argv)
    sys.stdout.reconfigure(encoding='utf-8')
    area_fn = lambda aid: json.load(open(os.path.join(ROOT, 'data/ski', f'{aid}.json'), encoding='utf8'))
    if a.cmd != 'stations':
        import pymupdf
    if a.cmd == 'check':
        u, ok = urllib.parse.urlsplit(a.url), True
        keys = [k for k, _ in urllib.parse.parse_qsl(u.query, keep_blank_values=True) if SIGNED.search(k)]
        (st, hdr, data), (st2, hdr2, data2) = (
            fetch(a.url, 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8'),
            fetch(a.url, 'image/jpeg'),
        )
        ctype, corp = (
            (hdr.get('Content-Type') or '').split(';')[0].strip(),
            (hdr.get('Cross-Origin-Resource-Policy') or '').lower(),
        )
        wh, wh2 = (pix_size(data) if st == 200 else None), (pix_size(data2) if st2 == 200 else None)
        checks = [
            (u.scheme == 'https', 'https'),
            (not keys, f"no signed or expiring query params{': ' + ', '.join(keys) if keys else ''}"),
            (st == 200, f'GET as a browser: HTTP {st}'),
            (ctype in ('image/jpeg', 'image/png', 'image/webp'), f'content-type {ctype}'),
            (corp not in ('same-origin', 'same-site'), f"CORP: {corp or 'none'}"),
            (wh is not None, 'pymupdf reads the picture'),
            (
                (hdr2.get('Cross-Origin-Resource-Policy') or '').lower() not in ('same-origin', 'same-site'),
                'no CORP on jpeg',
            ),
            (wh is not None and wh == wh2, f'same size for jpeg: {wh} vs {wh2}'),
        ]
        if wh:
            w, h = wh
            checks += [
                (1200 <= w <= 4500, f'width {w} px within 1200-4500'),
                (w * h <= 12e6, f'{w * h / 1e6:.1f} MP <= 12'),
                (len(data) <= 4e6, f'{len(data)} bytes <= 4 MB', len(data) <= 8e6),
            ]
            open(cache_path(a.url), 'wb').write(data)
        for passed, what, *wf in checks:
            ok &= passed or (warn := bool(wf and wf[0]))
            print(f"  {'ok  ' if passed else 'WARN' if warn else 'FAIL'}  {what}")
        print(
            f"w {wh[0] if wh else '?'}  h {wh[1] if wh else '?'}  bytes {len(data)}  {ctype}  {'PASS' if ok else 'FAIL'}"
        )
        if not ok:
            sys.exit(1)
    elif a.cmd == 'grid':
        pix = pymupdf.Pixmap(load(a.src))
        pix = pymupdf.Pixmap(pix, 0) if pix.alpha else pix
        W, H, out, doc = pix.width, pix.height, a.out or TMP, pymupdf.open()
        os.makedirs(out, exist_ok=True)
        stem = (
            os.path.splitext(os.path.basename(a.src))[0]
            if os.path.isfile(a.src)
            else hashlib.sha1(a.src.encode()).hexdigest()[:8]
        )
        s, (x0, y0, x1, y1) = min(1, 1600 / W), (max(0, a.x0), max(0, a.y0), min(W, a.x1 or W), min(H, a.y1 or H))
        tiles = (
            [
                (
                    f'{stem}-overview.png',
                    W * s,
                    H * s,
                    0,
                    0,
                    s,
                    next(st for st in (50, 100, 250, 500) if 2 * st * s >= 80),
                    0,
                    0,
                    W,
                    H,
                )
            ]
            if a.overview
            else [
                (
                    f'{stem}-{tx}-{ty}.png',
                    min(1000, x1 - tx),
                    min(1000, y1 - ty),
                    tx,
                    ty,
                    1,
                    50,
                    tx,
                    ty,
                    min(x1, tx + 1000),
                    min(y1, ty + 1000),
                )
                for ty in range(y0, y1, 1000)
                for tx in range(x0, x1, 1000)
            ]
        )
        for name, w, h, ox, oy, sc, step, gx0, gy0, gx1, gy1 in tiles:
            pg = page_with(doc, pix, w, h, ox, oy, sc)
            draw_grid(pg, gx0, gy0, gx1, gy1, sc, step, ox, oy)
            pg.get_pixmap(alpha=False).save(p := os.path.join(out, name))
            print(p)
    elif a.cmd == 'stations':
        ar = area_fn(a.area)
        print(
            '\n'.join(
                [
                    f"{ar['n']}: lifts",
                    *(f"{i:3}  {l['n']}  {l['k']}  {l['c'][0]}  {l['c'][-1]}" for i, l in enumerate(ar['lifts'])),
                    *(f"     {p['n']}  {p['k']}  {p['c']}" for p in ar.get('places', [])),
                ]
            )
        )
    elif a.cmd == 'fit':
        ar, d = area_fn(a.area), json.load(open(a.points, encoding='utf8'))
        if isinstance(d, dict) and a.area not in d and 'p' not in d and 'url' not in d:
            sys.exit(f'{a.area}: no entry in {a.points}')
        m = d.get(a.area, d) if isinstance(d, dict) else {'p': d}
        m = m[a.panel] if isinstance(m, list) and m and isinstance(m[0], dict) else m
        if 'url' in m and 'p' not in m:
            sys.exit('a link only: no points to fit')
        m['url'] = a.url or m.get('url')
        pix = pymupdf.Pixmap(load(m['url'])) if m['url'] and (a.overlay or 'w' not in m) else None
        if pix:
            if 'w' in m and (m['w'], m['h']) != (pix.width, pix.height):
                print(f"  WARN  w, h {m['w']} x {m['h']} but the picture is {pix.width} x {pix.height}")
            m['w'], m['h'] = pix.width, pix.height
        if 'w' not in m:
            sys.exit('need the picture: --url, or {url, w, h, p}')
        p, w, miss = m['p'], m['w'], []
        known = {tuple(c) for x in ar['lifts'] + ar.get('pistes', []) for c in x['c']} | {
            tuple(q['c']) for q in ar.get('places', [])
        }
        for i, (lon, lat, x, y) in enumerate(p):
            miss.append(e := math.hypot(*((u - v) for u, v in zip(map_pixel(p[:i] + p[i + 1 :], (lon, lat)), (x, y)))))
            flags = (
                (' > 15 %' if e > 0.15 * w else '')
                + ('' if (lon, lat) in known else ' NOT IN AREA')
                + ('' if 0 <= x <= w and 0 <= y <= m['h'] else ' OFF PICTURE')
            )
            print(f"{i:3}  [{lon}, {lat}, {x}, {y}]  left out: {e:.0f} px, {100 * e / w:.1f} %{flags}")
        med = sorted(miss)[len(p) >> 1]
        for l in ar['lifts']:  # a painted lift is straight
            if len(q := [on_map(m, c) for c in l['c']]) > 2 and all(q):
                (x0, y0), (x1, y1) = q[0], q[-1]
                dev = max(abs((x1 - x0) * (y0 - y) - (x0 - x) * (y1 - y0)) for x, y in q[1:-1]) / (
                    math.hypot(x1 - x0, y1 - y0) or 1
                )
                if dev > 0.02 * w:
                    print(f"  STRAYS  {l['n']}: its middle {100 * dev / w:.1f} % off the line between its ends")
        ok = med <= 0.05 * w and len(p) >= 8 and all(map(math.isfinite, miss))
        print(f"{len(p)} points, median {med:.0f} px = {100 * med / w:.1f} %  {'PASS' if ok else 'FAIL'}")
        if a.overlay:
            if not pix:
                sys.exit('--overlay needs the picture')
            pix, s = (pymupdf.Pixmap(pix, 0) if pix.alpha else pix), min(1, 2000 / w)
            pg, ctrl = page_with(pymupdf.open(), pix, w * s, m['h'] * s, s=s), {(q[0], q[1]) for q in p}
            for i, l in enumerate(ar['lifts']):
                line = [on_map(m, c) for c in l['c']]
                for u, v in ((u, v) for u, v in zip(line, line[1:]) if u and v):
                    pg.draw_line((u[0] * s, u[1] * s), (v[0] * s, v[1] * s), color=(1, 0, 1), width=2)
                for j, e in ((j, e) for j, e in zip((0, -1), (line[0], line[-1])) if e):
                    c = tuple(l['c'][j]) in ctrl
                    pg.draw_circle(
                        (e[0] * s, e[1] * s),
                        5,
                        color=(1, 0, 0) if c else (0, 0.4, 1),
                        fill=(1, 0, 0) if c else None,
                        width=2,
                    )
                if line[-1]:
                    label(pg, line[-1][0] * s + 6, line[-1][1] * s - 4, f"{i} {l['n'][:16]}", sz=9)
            for _, _, x, y in p:
                pg.draw_circle((x * s, y * s), 5, color=(1, 0, 0), fill=(1, 0, 0))
            pg.get_pixmap(alpha=False).save(a.overlay)
            print(a.overlay)


def main(argv):
    if argv and argv[0] == 'pistemap':
        return _pistemap_cli(argv[1:])
    r = read(extracts(argv[argv.index('--pbf') + 1] if '--pbf' in argv else None))
    if '--no-heights' not in argv:
        nl, nr = turn_round(r.lifts, r.pistes)
        print(f'turned {nl} lifts and {nr} runs the right way round', file=sys.stderr)
    print(f'{chain_lifts(r.lifts, STUB_M)} pieces of lifts go on from the piece before', file=sys.stderr)
    feats = [('lifts', f) for f in r.lifts] + [('pistes', f) for f in r.pistes]
    g, groups = group_feats([f for _, f in feats]), {}
    for i, (kind, f) in enumerate(feats):
        groups.setdefault(g.find(i), {'lifts': [], 'pistes': []})[kind].append(f)
    areas, used = [], {}
    os.makedirs(OUT, exist_ok=True)
    for old in (o for o in os.listdir(OUT) if o.endswith('.json') and o != 'maps.json'):
        os.remove(os.path.join(OUT, old))
    for grp in (
        g
        for g in groups.values()
        if len(g['lifts']) >= MIN_LIFTS and sum(length_m(p['c']) for p in g['pistes']) >= MIN_PISTE_M
    ):
        pts = [p for f in grp['lifts'] + grp['pistes'] for p in f['c']]
        box = [fn(v) for fn in (min, max) for v in zip(*pts)]
        name, near = name_of(pts, box, r.resorts, r.towns), Near([(p, 0) for p in pts], PLACE_M)
        places = [
            p
            for p in r.places
            if box[0] - 0.01 < p['c'][0] < box[2] + 0.01
            and box[1] - 0.01 < p['c'][1] < box[3] + 0.01
            and near.hits(p['c'])
        ]
        base = slug(name)
        used[base] = used.get(base, 0) + 1
        aid, box = (base if used[base] == 1 else f'{base}-{used[base]}'), [round(v, 5) for v in box]
        areas.append({'id': aid, 'n': name, 'b': box})
        json.dump(
            {'n': name, 'b': box, 'lifts': grp['lifts'], 'pistes': grp['pistes'], 'places': places},
            open(os.path.join(OUT, aid + '.json'), 'w', encoding='utf-8'),
            ensure_ascii=False,
            separators=(',', ':'),
        )
    json.dump(
        sorted(areas, key=lambda a: a['id']),
        open(os.path.join(OUT, 'areas.json'), 'w', encoding='utf-8'),
        ensure_ascii=False,
        separators=(',', ':'),
    )
    print(
        f'{len(areas)} ski areas, {sum(len(g["lifts"]) for g in groups.values())} lifts, {len(r.pistes)} pistes -> {OUT}',
        file=sys.stderr,
    )


if __name__ == '__main__':
    main(sys.argv[1:])
