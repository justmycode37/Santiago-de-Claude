#!/usr/bin/env python3
"""Build ski/ areas from Geofabrik Switzerland OSM extract, plus piste-map tooling.

Usage:
  python tools/build_ski.py [--pbf FILE] [--no-heights]
  python tools/build_ski.py pistemap {check,grid,stations,fit} ...
"""
import argparse, hashlib, json, math, os, re, sys, tempfile, urllib.error, urllib.parse, urllib.request
import osmium

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from osm_pbf import CACHE, ROOT, extracts  # noqa: E402
from tool_lib import (  # noqa: E402
    chain_lifts, dedup_places, dist_m, duration_s, inside_ring as inside,
    length_m, lv95, resort_shares, slug as _slug, swisstopo_heights,
)

OUT = os.path.join(ROOT, 'ski')
LIFTS = {'chair_lift', 'gondola', 'cable_car', 'mixed_lift', 'drag_lift', 't-bar', 'j-bar', 'platter', 'rope_tow',
         'magic_carpet', 'funicular'}
DIFFICULTY = {'novice', 'easy', 'intermediate', 'advanced', 'expert', 'freeride'}
EAT = {'restaurant', 'cafe', 'fast_food', 'bar', 'pub'}
TOWNS = {'city', 'town', 'village'}
GAP_M, PLACE_M, MIN_LIFTS, MIN_PISTE_M, STUB_M, SAME_M = 200, 150, 1, 1000, 50, 10
HEIGHTS = os.path.join(CACHE, 'ski-heights.json')


def dead(t, lift=False):
    return ('yes' in (t.get('disused'), t.get('abandoned'), t.get('piste:abandoned'))
            or t.get('operational_status') in ('closed', 'out_of_order', 'abandoned')
            or (lift and 'no' in (t.get('access'), t.get('aerialway:access'))))


def rnd(lon, lat):
    return [round(lon, 5), round(lat, 5)]


def slug(name):
    return _slug(name, 'ski-area')


def difficulty(t):
    d = 'freeride' if t.get('piste:difficulty') == 'extreme' else t.get('piste:difficulty')
    return d if d in DIFFICULTY else ''


class Read(osmium.SimpleHandler):
    def __init__(self):
        super().__init__()
        self.lifts, self.pistes, self.places, self.towns, self.resorts = [], [], [], [], []
        self.piste_ids, self.routes, self.buildings = [], {}, []

    def coords(self, w):
        try:
            return [rnd(n.lon, n.lat) for n in w.nodes]
        except osmium.InvalidLocationError:
            return None

    def node(self, n):
        t = n.tags
        if t.get('amenity') in EAT and 'name' in t:
            self.places.append({'n': t['name'], 'k': t['amenity'], 'c': rnd(n.location.lon, n.location.lat)})
        elif t.get('place') in TOWNS and 'name' in t:
            self.towns.append((t['name'], rnd(n.location.lon, n.location.lat)))

    def way(self, w):
        t = w.tags
        kind = t.get('aerialway')
        types = set(t.get('piste:type', '').split(';'))
        closed = len(w.nodes) > 2 and w.nodes[0].ref == w.nodes[-1].ref
        if kind in LIFTS and not dead(t, lift=True):
            c = self.coords(w)
            if c and len(c) >= 2:
                lift = {'n': t.get('name', ''), 'k': kind, 'c': c}
                s = duration_s(t.get('aerialway:duration'))
                if s and s <= 3600:
                    lift['s'] = s
                self.lifts.append(lift)
        elif types & {'downhill', 'connection'} and not (closed and t.get('area') != 'no') and not dead(t):
            c = self.coords(w)
            if c and len(c) >= 2:
                p = {'n': t.get('piste:name') or t.get('name', ''), 'r': t.get('piste:ref') or t.get('ref', ''),
                     'c': c, 'd': difficulty(t)}
                if 'downhill' not in types or t.get('oneway') == 'no' or t.get('piste:oneway') == 'no':
                    p['w'] = 1
                elif '-1' in (t.get('oneway'), t.get('piste:oneway')):
                    c.reverse()
                self.pistes.append(p)
                self.piste_ids.append(w.id)
        elif t.get('amenity') in EAT and 'name' in t and closed:
            c = self.coords(w)
            if c:
                self.buildings.append(({'n': t['name'], 'k': t['amenity'],
                                        'c': rnd(sum(x for x, _ in c) / len(c), sum(y for _, y in c) / len(c))}, c))

    def relation(self, r):
        t = r.tags
        if t.get('route') == 'piste' and 'downhill' in t.get('piste:type', '').split(';') and not dead(t):
            v = (t.get('piste:name') or t.get('name', ''), t.get('piste:ref') or t.get('ref', ''), difficulty(t))
            for m in r.members:
                if m.type == 'w':
                    self.routes.setdefault(m.ref, []).append(v)

    def finish(self):
        for p, i in zip(self.pistes, self.piste_ids):
            for j, k in enumerate('nrd'):
                vals = {v[j] for v in self.routes.get(i, ())}
                if not p[k] and len(vals) == 1:
                    p[k] = vals.pop()
        self.pistes = [{k: v for k, v in p.items() if v != ''} for p in self.pistes]
        self.places = dedup_places(self.places, self.buildings, SAME_M)

    def area(self, a):
        if a.tags.get('landuse') == 'winter_sports' and 'name' in a.tags:
            try:
                rings = [[(n.lon, n.lat) for n in ring] for ring in a.outer_rings()]
            except osmium.InvalidLocationError:
                return
            pts = [p for ring in rings for p in ring]
            if pts:
                xs, ys = [p[0] for p in pts], [p[1] for p in pts]
                self.resorts.append((a.tags['name'], [min(xs), min(ys), max(xs), max(ys)], rings))


class Groups:
    def __init__(self, feats):
        self.up = list(range(len(feats)))
        cell, grid = GAP_M / 111_195, {}
        for i, f in enumerate(feats):
            for p in f['c']:
                grid.setdefault((int(p[0] // cell), int(p[1] // cell)), set()).add(i)
        for (gx, gy), here in grid.items():
            first = next(iter(here))
            for i in here:
                self.join(first, i)
            for dx, dy in ((1, 0), (0, 1), (1, 1), (1, -1)):
                there = grid.get((gx + dx, gy + dy))
                if there:
                    self.join(first, next(iter(there)))

    def join(self, a, b):
        a, b = self.find(a), self.find(b)
        if a != b:
            self.up[a] = b

    def find(self, i):
        while self.up[i] != i:
            self.up[i] = self.up[self.up[i]]
            i = self.up[i]
        return i


def name_of(pts, box, resorts, towns):
    shares = resort_shares(pts, resorts)
    if shares and shares[0][0] >= .2:
        return f'{shares[0][1]} / {shares[1][1]}' if len(shares) > 1 and shares[1][0] >= .25 else shares[0][1]
    mid = [(box[0] + box[2]) / 2, (box[1] + box[3]) / 2]
    return min(towns, key=lambda t: dist_m(t[1], mid))[0] if towns else 'Ski area'


def heights(points):
    return swisstopo_heights(points, HEIGHTS, ua='ski-areas-build/1.0')[0]


def turn_round(lifts, pistes):
    h = heights([f['c'][i] for f in lifts + pistes for i in (0, -1)])
    at = lambda p: h.get(lv95(p))
    nl = nr = 0
    for l in lifts:
        a, b = at(l['c'][0]), at(l['c'][-1])
        if a is not None and b is not None and b < a - max(10, .05 * length_m(l['c'])):
            l['c'].reverse()
            nl += 1
    for p in pistes:
        a, b = at(p['c'][0]), at(p['c'][-1])
        if 'w' not in p and a is not None and b is not None and b > a + 30:
            p['c'].reverse()
            nr += 1
    return nl, nr


# ---------------------------------------------------------------- piste-map helper (subcommand `pistemap`)

def _pistemap_cli(argv):
    TMP = os.path.join(tempfile.gettempdir(), 'ski_pistemap')
    UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36'
    SIGNED = re.compile(r'sig|token|expir|x-amz-|policy|key-pair-id|hmac', re.I)
    NEAR = 1.5 / 111.195

    def fetch(url, accept):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers={'User-Agent': UA, 'Accept': accept}), timeout=60) as r:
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
        path = cache_path(src)
        if not os.path.isfile(path):
            status, _, data = fetch(src, 'image/jpeg')
            if status != 200:
                sys.exit(f'GET {src}: HTTP {status}')
            open(path, 'wb').write(data)
        return open(path, 'rb').read()

    def pix_size(data):
        try:
            p = pymupdf.Pixmap(data)
            return p.width, p.height
        except Exception:
            return None

    def page_with(doc, pix, w, h, ox=0, oy=0, s=1):
        pg = doc.new_page(width=w, height=h)
        pg.insert_image(pymupdf.Rect(-ox * s, -oy * s, (pix.width - ox) * s, (pix.height - oy) * s), pixmap=pix)
        return pg

    def label(pg, x, y, text, sz=11, color=(0, 0, 0)):
        tw = pymupdf.get_text_length(text, fontsize=sz)
        pg.draw_rect(pymupdf.Rect(x - 1, y - sz, x + tw + 1, y + 2), color=None, fill=(1, 1, 1), fill_opacity=.8)
        pg.insert_text((x, y), text, fontsize=sz, color=color)

    def draw_grid(pg, x0, y0, x1, y1, s, step, ox=0, oy=0):
        for axis, lo, hi, o, span in ((0, x0, x1, ox, (y1 - oy) * s), (1, y0, y1, oy, (x1 - ox) * s)):
            for v in range(math.ceil(lo / step) * step, hi + 1, step):
                maj = v % (2 * step) == 0
                c = (v - o) * s
                p0, p1 = ((c, 0), (c, span)) if axis == 0 else ((0, c), (span, c))
                pg.draw_line(p0, p1, color=(1, 0, 0) if maj else (0, .3, 1), width=.6 if maj else .4, stroke_opacity=.7)
                if maj:
                    label(pg, c + 2 if axis == 0 else 2, 12 if axis == 0 else c - 2, str(v), color=(.8, 0, 0))

    def map_pixel(p, ll):
        n, (lon0, lat0) = len(p), p[0][:2]
        N, k = n + 3, math.cos(math.radians(lat0))
        basis = lambda lon, lat: [math.hypot((lon - lon0) * k - (q[0] - lon0) * k, lat - q[1]) for q in p] + [1, (lon - lon0) * k, lat - lat0]
        a = [basis(lon, lat) + [x, y] for lon, lat, x, y in p]
        a += [[a[i][j] for i in range(n)] + [0] * 5 for j in range(n, N)]
        for c in range(N):
            r = max(range(c, N), key=lambda i: abs(a[i][c]))
            a[c], a[r] = a[r], a[c]
            if not abs(a[c][c]) > 1e-10:
                return math.nan, math.nan
            for i in range(N):
                if i != c:
                    f = a[i][c] / a[c][c]
                    for j in range(c, N + 2):
                        a[i][j] -= f * a[c][j]
        return tuple(sum(v * a[i][N + d] / a[i][i] for i, v in enumerate(basis(*ll))) for d in (0, 1))

    def on_map(m, ll):
        k = math.cos(math.radians(ll[1]))
        if not any(math.hypot((q[0] - ll[0]) * k, q[1] - ll[1]) <= NEAR for q in m['p']):
            return None
        x, y = map_pixel(m['p'], ll)
        return (x, y) if 0 <= x <= m['w'] and 0 <= y <= m['h'] else None

    ap = argparse.ArgumentParser(prog='build_ski.py pistemap')
    sub = ap.add_subparsers(dest='cmd', required=True)
    sub.add_parser('check').add_argument('url')
    g = sub.add_parser('grid')
    g.add_argument('src')
    for k in ('x0', 'y0', 'x1', 'y1'):
        g.add_argument('--' + k, type=int, default=0)
    g.add_argument('--overview', action='store_true')
    g.add_argument('--out')
    sub.add_parser('stations').add_argument('area')
    fp = sub.add_parser('fit')
    fp.add_argument('area')
    fp.add_argument('points')
    fp.add_argument('--url')
    fp.add_argument('--overlay')
    fp.add_argument('--panel', type=int, default=0)
    a = ap.parse_args(argv)
    sys.stdout.reconfigure(encoding='utf-8')
    area_fn = lambda aid: json.load(open(os.path.join(ROOT, 'ski', f'{aid}.json'), encoding='utf8'))
    if a.cmd != 'stations':
        import pymupdf

    if a.cmd == 'check':
        ok = True
        def res(passed, what, warn=False):
            nonlocal ok
            ok &= passed or warn
            print(f"  {'ok  ' if passed else 'WARN' if warn else 'FAIL'}  {what}")
        u = urllib.parse.urlsplit(a.url)
        res(u.scheme == 'https', 'https')
        keys = [k for k, _ in urllib.parse.parse_qsl(u.query, keep_blank_values=True) if SIGNED.search(k)]
        res(not keys, f"no signed or expiring query params{': ' + ', '.join(keys) if keys else ''}")
        st, hdr, data = fetch(a.url, 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8')
        ctype = (hdr.get('Content-Type') or '').split(';')[0].strip()
        res(st == 200, f'GET as a browser: HTTP {st}')
        res(ctype in ('image/jpeg', 'image/png', 'image/webp'), f'content-type {ctype}')
        corp = (hdr.get('Cross-Origin-Resource-Policy') or '').lower()
        res(corp not in ('same-origin', 'same-site'), f"CORP: {corp or 'none'}")
        wh = pix_size(data) if st == 200 else None
        res(wh is not None, 'pymupdf reads the picture')
        st2, hdr2, data2 = fetch(a.url, 'image/jpeg')
        res((hdr2.get('Cross-Origin-Resource-Policy') or '').lower() not in ('same-origin', 'same-site'), 'no CORP on jpeg')
        wh2 = pix_size(data2) if st2 == 200 else None
        res(wh is not None and wh == wh2, f'same size for jpeg: {wh} vs {wh2}')
        if wh:
            w, h = wh
            res(1200 <= w <= 4500, f'width {w} px within 1200-4500')
            res(w * h <= 12e6, f'{w * h / 1e6:.1f} MP <= 12')
            res(len(data) <= 4e6, f'{len(data)} bytes <= 4 MB', warn=len(data) <= 8e6)
            open(cache_path(a.url), 'wb').write(data)
        if not ok:
            sys.exit(1)
    elif a.cmd == 'grid':
        pix = pymupdf.Pixmap(load(a.src))
        if pix.alpha:
            pix = pymupdf.Pixmap(pix, 0)
        W, H, out = pix.width, pix.height, a.out or TMP
        os.makedirs(out, exist_ok=True)
        stem = os.path.splitext(os.path.basename(a.src))[0] if os.path.isfile(a.src) else hashlib.sha1(a.src.encode()).hexdigest()[:8]
        doc = pymupdf.open()
        if a.overview:
            s = min(1, 1600 / W)
            step = next(st for st in (50, 100, 250, 500) if 2 * st * s >= 80)
            pg = page_with(doc, pix, W * s, H * s, s=s)
            draw_grid(pg, 0, 0, W, H, s, step)
            p = os.path.join(out, f'{stem}-overview.png')
            pg.get_pixmap(alpha=False).save(p)
            print(p)
        else:
            x0, y0, x1, y1 = max(0, a.x0), max(0, a.y0), min(W, a.x1 or W), min(H, a.y1 or H)
            for ty in range(y0, y1, 1000):
                for tx in range(x0, x1, 1000):
                    tw, th = min(1000, x1 - tx), min(1000, y1 - ty)
                    pg = page_with(doc, pix, tw, th, tx, ty)
                    draw_grid(pg, tx, ty, tx + tw, ty + th, 1, 50, tx, ty)
                    p = os.path.join(out, f'{stem}-{tx}-{ty}.png')
                    pg.get_pixmap(alpha=False).save(p)
                    print(p)
    elif a.cmd == 'stations':
        ar = area_fn(a.area)
        print(f"{ar['n']}: lifts")
        for i, l in enumerate(ar['lifts']):
            print(f"{i:3}  {l['n']}  {l['k']}  {l['c'][0]}  {l['c'][-1]}")
        for p in ar.get('places', []):
            print(f"     {p['n']}  {p['k']}  {p['c']}")
    elif a.cmd == 'fit':
        ar, d = area_fn(a.area), json.load(open(a.points, encoding='utf8'))
        if isinstance(d, dict) and a.area not in d and 'p' not in d and 'url' not in d:
            sys.exit(f'{a.area}: no entry in {a.points}')
        m = d.get(a.area, d) if isinstance(d, dict) else {'p': d}
        if isinstance(m, list) and m and isinstance(m[0], dict):
            m = m[a.panel]
        if 'url' in m and 'p' not in m:
            sys.exit('a link only: no points to fit')
        m['url'] = a.url or m.get('url')
        pix = pymupdf.Pixmap(load(m['url'])) if m['url'] and (a.overlay or 'w' not in m) else None
        if pix:
            m['w'], m['h'] = pix.width, pix.height
        if 'w' not in m:
            sys.exit('need the picture: --url, or {url, w, h, p}')
        p, w = m['p'], m['w']
        known = {tuple(c) for x in ar['lifts'] + ar.get('pistes', []) for c in x['c']} | {tuple(q['c']) for q in ar.get('places', [])}
        miss = []
        for i, (lon, lat, x, y) in enumerate(p):
            px, py = map_pixel(p[:i] + p[i + 1:], (lon, lat))
            e = math.hypot(px - x, py - y)
            miss.append(e)
            flags = (' > 15 %' if e > .15 * w else '') + ('' if (lon, lat) in known else ' NOT IN AREA') + ('' if 0 <= x <= w and 0 <= y <= m['h'] else ' OFF PICTURE')
            print(f"{i:3}  [{lon}, {lat}, {x}, {y}]  left out: {e:.0f} px, {100 * e / w:.1f} %{flags}")
        med = sorted(miss)[len(p) >> 1]
        ok = med <= .05 * w and len(p) >= 8 and all(map(math.isfinite, miss))
        print(f"{len(p)} points, median {med:.0f} px = {100 * med / w:.1f} %  {'PASS' if ok else 'FAIL'}")
        if a.overlay:
            if not pix:
                sys.exit('--overlay needs the picture')
            if pix.alpha:
                pix = pymupdf.Pixmap(pix, 0)
            s = min(1, 2000 / w)
            pg = page_with(pymupdf.open(), pix, w * s, m['h'] * s, s=s)
            ctrl = {(q[0], q[1]) for q in p}
            for i, l in enumerate(ar['lifts']):
                line = [on_map(m, c) for c in l['c']]
                for u, v in zip(line, line[1:]):
                    if u and v:
                        pg.draw_line((u[0] * s, u[1] * s), (v[0] * s, v[1] * s), color=(1, 0, 1), width=2)
                for j, e in zip((0, -1), (line[0], line[-1])):
                    if e:
                        c = tuple(l['c'][j]) in ctrl
                        pg.draw_circle((e[0] * s, e[1] * s), 5, color=(1, 0, 0) if c else (0, .4, 1), fill=(1, 0, 0) if c else None, width=2)
                if line[-1]:
                    label(pg, line[-1][0] * s + 6, line[-1][1] * s - 4, f"{i} {l['n'][:16]}", sz=9)
            for lon, lat, x, y in p:
                pg.draw_circle((x * s, y * s), 5, color=(1, 0, 0), fill=(1, 0, 0))
            pg.get_pixmap(alpha=False).save(a.overlay)
            print(a.overlay)


def main(argv):
    if argv and argv[0] == 'pistemap':
        return _pistemap_cli(argv[1:])
    pbf = argv[argv.index('--pbf') + 1] if '--pbf' in argv else None
    r = Read()
    for f in extracts(pbf):
        print(f'reading {f}', file=sys.stderr)
        r.apply_file(f, locations=True)
    r.finish()
    if '--no-heights' not in argv:
        nl, nr = turn_round(r.lifts, r.pistes)
        print(f'turned {nl} lifts and {nr} runs the right way round', file=sys.stderr)
    print(f'{chain_lifts(r.lifts, STUB_M)} pieces of lifts go on from the piece before', file=sys.stderr)
    feats = [('lifts', f) for f in r.lifts] + [('pistes', f) for f in r.pistes]
    g, groups = Groups([f for _, f in feats]), {}
    for i, (kind, f) in enumerate(feats):
        groups.setdefault(g.find(i), {'lifts': [], 'pistes': []})[kind].append(f)
    areas, used = [], {}
    os.makedirs(OUT, exist_ok=True)
    for old in os.listdir(OUT):
        if old.endswith('.json') and old != 'maps.json':
            os.remove(os.path.join(OUT, old))
    for grp in groups.values():
        if len(grp['lifts']) < MIN_LIFTS or sum(length_m(p['c']) for p in grp['pistes']) < MIN_PISTE_M:
            continue
        pts = [p for f in grp['lifts'] + grp['pistes'] for p in f['c']]
        box = [min(p[0] for p in pts), min(p[1] for p in pts), max(p[0] for p in pts), max(p[1] for p in pts)]
        name = name_of(pts, box, r.resorts, r.towns)
        cell, grid = PLACE_M / 111_195, {}
        for p in pts:
            grid.setdefault((int(p[0] // cell), int(p[1] // cell)), []).append(p)
        near = lambda c: any(dist_m(c, q) <= PLACE_M for dx in (-2, -1, 0, 1, 2) for dy in (-1, 0, 1)
                             for q in grid.get((int(c[0] // cell) + dx, int(c[1] // cell) + dy), ()))
        places = [p for p in r.places if box[0] - .01 < p['c'][0] < box[2] + .01 and box[1] - .01 < p['c'][1] < box[3] + .01 and near(p['c'])]
        base = slug(name)
        used[base] = used.get(base, 0) + 1
        aid = base if used[base] == 1 else f'{base}-{used[base]}'
        box = [round(v, 5) for v in box]
        areas.append({'id': aid, 'n': name, 'b': box})
        with open(os.path.join(OUT, aid + '.json'), 'w', encoding='utf-8') as f:
            json.dump({'n': name, 'b': box, 'lifts': grp['lifts'], 'pistes': grp['pistes'], 'places': places},
                      f, ensure_ascii=False, separators=(',', ':'))
    areas.sort(key=lambda a: a['id'])
    with open(os.path.join(OUT, 'areas.json'), 'w', encoding='utf-8') as f:
        json.dump(areas, f, ensure_ascii=False, separators=(',', ':'))
    print(f'{len(areas)} ski areas, {sum(len(g["lifts"]) for g in groups.values())} lifts, {len(r.pistes)} pistes -> {OUT}', file=sys.stderr)


if __name__ == '__main__':
    main(sys.argv[1:])
