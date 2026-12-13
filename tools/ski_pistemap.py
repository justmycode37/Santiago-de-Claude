#!/usr/bin/env python3
"""Helps add an area's piste map to ski/maps.json (docs/ski.md): checks the picture's address will last, draws a pixel
grid over it to read station pixels off, lists the stations that may be control points, and fits the points the way
src/extensions/ski/pistemap.ts does, with an overlay that shows where every lift lands on the painting.

  python tools/ski_pistemap.py check <url>
  python tools/ski_pistemap.py grid <url|file> [--x0 X --y0 Y --x1 X --y1 Y] [--overview] [--out DIR]
  python tools/ski_pistemap.py stations <area-id>
  python tools/ski_pistemap.py fit <area-id> <points.json> [--url URL] [--overlay OUT.png]

points.json: [[lon, lat, x, y], ...], an entry {url, w, h, p}, or ski/maps.json itself (the area's entry is taken).
Downloads are cached in <temp>/ski_pistemap, keyed by the address; PNGs go there too unless --out says otherwise.
Needs pymupdf only.
"""
import argparse, hashlib, json, math, os, re, sys, tempfile, urllib.error, urllib.parse, urllib.request
import pymupdf

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TMP = os.path.join(tempfile.gettempdir(), 'ski_pistemap')
UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36'
BROWSER_ACCEPT = 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8'
SIGNED = re.compile(r'sig|token|expir|x-amz-|policy|key-pair-id|hmac', re.I)
NEAR = 1.5 / 111.195  # onMap's: within 1.5 km of a control point


def fetch(url, accept):
    req = urllib.request.Request(url, headers={'User-Agent': UA, 'Accept': accept})  # no Referer
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            return r.status, r.headers, r.read()
    except urllib.error.HTTPError as e:
        return e.code, e.headers, b''
    except urllib.error.URLError as e:  # a certificate Python refuses fails too: an address must not need leniency
        sys.exit(f'GET {url}: {e.reason}')


def cache_path(url):
    os.makedirs(TMP, exist_ok=True)
    return os.path.join(TMP, hashlib.sha1(url.encode()).hexdigest()[:16] + '.img')


def load(src):
    """The picture's bytes, from a local file, the cache or the address."""
    if os.path.isfile(src):
        return open(src, 'rb').read()
    path = cache_path(src)
    if not os.path.isfile(path):
        status, _, data = fetch(src, 'image/jpeg')
        if status != 200:
            sys.exit(f'GET {src}: HTTP {status}')
        open(path, 'wb').write(data)
    return open(path, 'rb').read()


def size(data):
    try:
        pix = pymupdf.Pixmap(data)
        return pix.width, pix.height
    except Exception:
        return None


def cmd_check(a):
    ok = True
    def res(passed, what, warn=False):
        nonlocal ok
        ok &= passed or warn
        print(f"  {'ok  ' if passed else 'WARN' if warn else 'FAIL'}  {what}")
    u = urllib.parse.urlsplit(a.url)
    res(u.scheme == 'https', 'https')
    keys = [k for k, _ in urllib.parse.parse_qsl(u.query, keep_blank_values=True) if SIGNED.search(k)]
    res(not keys, f"no signed or expiring query params{': ' + ', '.join(keys) if keys else ''}")
    status, hdr, data = fetch(a.url, BROWSER_ACCEPT)
    ctype = (hdr.get('Content-Type') or '').split(';')[0].strip()
    res(status == 200, f'GET as a browser, no Referer: HTTP {status}')
    res(ctype in ('image/jpeg', 'image/png', 'image/webp'), f'content-type {ctype}')
    corp = (hdr.get('Cross-Origin-Resource-Policy') or '').lower()
    res(corp not in ('same-origin', 'same-site'), f"Cross-Origin-Resource-Policy: {corp or 'none'}")
    wh = size(data) if status == 200 else None
    res(wh is not None, 'pymupdf reads the picture')
    status2, hdr2, data2 = fetch(a.url, 'image/jpeg')
    res((hdr2.get('Cross-Origin-Resource-Policy') or '').lower() not in ('same-origin', 'same-site'), 'no CORP on the second answer either')
    wh2 = size(data2) if status2 == 200 else None
    res(wh is not None and wh == wh2, f'same size when asked for image/jpeg: {wh} vs {wh2}')
    if wh:
        w, h = wh
        res(1200 <= w <= 4500, f'width {w} px within 1200-4500')
        res(w * h <= 12e6, f'{w * h / 1e6:.1f} MP <= 12')
        n = len(data)
        res(n <= 4e6, f'{n} bytes <= 4 MB' + (' (8 MB is the hard limit)' if n > 4e6 else ''), warn=n <= 8e6)
        open(cache_path(a.url), 'wb').write(data)
    print(f"w {wh[0] if wh else '?'}  h {wh[1] if wh else '?'}  bytes {len(data)}  {ctype}  {'PASS' if ok else 'FAIL'}")
    if not ok:
        sys.exit(1)


def page_with(doc, pix, w, h, ox=0, oy=0, s=1):
    """A page w x h showing the picture scaled by s, its pixel (ox, oy) at the top left."""
    page = doc.new_page(width=w, height=h)
    page.insert_image(pymupdf.Rect(-ox * s, -oy * s, (pix.width - ox) * s, (pix.height - oy) * s), pixmap=pix)
    return page


def label(page, x, y, text, size=11, color=(0, 0, 0)):
    tw = pymupdf.get_text_length(text, fontsize=size)
    page.draw_rect(pymupdf.Rect(x - 1, y - size, x + tw + 1, y + 2), color=None, fill=(1, 1, 1), fill_opacity=.8)
    page.insert_text((x, y), text, fontsize=size, color=color)


def grid(page, x0, y0, x1, y1, s, step, ox=0, oy=0):
    """Lines every step px of the picture (darker every 2 steps), labelled in picture px along the top and left."""
    for v in range(math.ceil(x0 / step) * step, x1 + 1, step):
        major = v % (2 * step) == 0
        X = (v - ox) * s
        page.draw_line((X, 0), (X, (y1 - oy) * s), color=(1, 0, 0) if major else (0, .3, 1), width=.6 if major else .4, stroke_opacity=.7)
        if major:
            label(page, X + 2, 12, str(v), color=(.8, 0, 0))
    for v in range(math.ceil(y0 / step) * step, y1 + 1, step):
        major = v % (2 * step) == 0
        Y = (v - oy) * s
        page.draw_line((0, Y), ((x1 - ox) * s, Y), color=(1, 0, 0) if major else (0, .3, 1), width=.6 if major else .4, stroke_opacity=.7)
        if major:
            label(page, 2, Y - 2, str(v), color=(.8, 0, 0))


def save(page, path):
    page.get_pixmap(alpha=False).save(path)
    print(path)


def cmd_grid(a):
    pix = pymupdf.Pixmap(load(a.src))
    if pix.alpha:
        pix = pymupdf.Pixmap(pix, 0)
    W, H = pix.width, pix.height
    out = a.out or TMP
    os.makedirs(out, exist_ok=True)
    stem = os.path.splitext(os.path.basename(a.src))[0] if os.path.isfile(a.src) else hashlib.sha1(a.src.encode()).hexdigest()[:8]
    doc = pymupdf.open()
    if a.overview:
        s = min(1, 1600 / W)
        step = next(st for st in (50, 100, 250, 500) if 2 * st * s >= 80)  # labelled lines at least 80 px apart
        page = page_with(doc, pix, W * s, H * s, s=s)
        grid(page, 0, 0, W, H, s, step)
        save(page, os.path.join(out, f'{stem}-overview.png'))
        return
    x0, y0, x1, y1 = max(0, a.x0), max(0, a.y0), min(W, a.x1 or W), min(H, a.y1 or H)
    for ty in range(y0, y1, 1000):
        for tx in range(x0, x1, 1000):
            tw, th = min(1000, x1 - tx), min(1000, y1 - ty)
            page = page_with(doc, pix, tw, th, tx, ty)
            grid(page, tx, ty, tx + tw, ty + th, 1, 50, tx, ty)
            save(page, os.path.join(out, f'{stem}-{tx}-{ty}.png'))


def area(id):
    return json.load(open(os.path.join(ROOT, 'ski', f'{id}.json'), encoding='utf8'))


def cmd_stations(a):
    ar = area(a.area)
    print(f"{ar['n']}: lifts (index, name, kind, valley [lon,lat], top [lon,lat])")
    for i, l in enumerate(ar['lifts']):
        print(f"{i:3}  {l['n']}  {l['k']}  {l['c'][0]}  {l['c'][-1]}")
    print('places')
    for p in ar.get('places', []):
        print(f"     {p['n']}  {p['k']}  {p['c']}")


def map_pixel(p, ll):
    """mapPixel of pistemap.ts: an affine picture plus a cone at each control point (a linear radial basis)."""
    n, (lon0, lat0) = len(p), p[0][:2]
    N, k = n + 3, math.cos(lat0 * math.pi / 180)

    def basis(lon, lat):
        u, v = (lon - lon0) * k, lat - lat0
        return [math.hypot(u - (q[0] - lon0) * k, v - (q[1] - lat0)) for q in p] + [1, u, v]
    a = [basis(lon, lat) + [x, y] for lon, lat, x, y in p]
    a += [[a[i][j] for i in range(n)] + [0] * 5 for j in range(n, N)]
    for c in range(N):  # Gauss-Jordan, pivoting: the diagonal starts as zeros
        r = max(range(c, N), key=lambda i: abs(a[i][c]))
        a[c], a[r] = a[r], a[c]
        if not abs(a[c][c]) > 1e-10:  # points in a line, or one twice: no fit, as mapPixel (round-off leaves ~1e-18, not 0)
            return math.nan, math.nan
        for i in range(N):
            if i != c:
                f = a[i][c] / a[c][c]
                for j in range(c, N + 2):
                    a[i][j] -= f * a[c][j]
    b = basis(*ll)
    return tuple(sum(v * a[i][N + d] / a[i][i] for i, v in enumerate(b)) for d in (0, 1))


def on_map(m, ll):
    k = math.cos(ll[1] * math.pi / 180)
    if not any(math.hypot((q[0] - ll[0]) * k, q[1] - ll[1]) <= NEAR for q in m['p']):
        return None
    x, y = map_pixel(m['p'], ll)
    return (x, y) if 0 <= x <= m['w'] and 0 <= y <= m['h'] else None


def cmd_fit(a):
    ar, d = area(a.area), json.load(open(a.points, encoding='utf8'))
    if isinstance(d, dict) and a.area not in d and 'p' not in d and 'url' not in d:  # the catalog, without the area
        sys.exit(f'{a.area}: no entry in {a.points}')
    m = d.get(a.area, d) if isinstance(d, dict) else {'p': d}
    if isinstance(m, list) and m and isinstance(m[0], dict):  # an area's panels: --panel picks one
        m = m[a.panel]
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
    p, w = m['p'], m['w']
    known = {tuple(c) for w in ar['lifts'] + ar.get('pistes', []) for c in w['c']} | {tuple(q['c']) for q in ar.get('places', [])}
    miss = []
    for i, (lon, lat, x, y) in enumerate(p):
        px, py = map_pixel(p[:i] + p[i + 1:], (lon, lat))
        e = math.hypot(px - x, py - y)
        miss.append(e)
        flags = (' > 15 %' if e > .15 * w else '') + ('' if (lon, lat) in known else ' NOT A LIFT OR RUN VERTEX OR A PLACE OF THIS AREA') + \
                ('' if 0 <= x <= w and 0 <= y <= m['h'] else ' OFF THE PICTURE')
        print(f"{i:3}  [{lon}, {lat}, {x}, {y}]  left out: {e:.0f} px, {100 * e / w:.1f} %{flags}")
    med = sorted(miss)[len(p) >> 1]  # as tools/test_ski.mts takes it
    ok = med <= .05 * w and len(p) >= 8 and all(map(math.isfinite, miss))  # NaN: points in a line, no fit
    for l in ar['lifts']:  # a painted lift is straight: how far its middle lands off the line between its ends
        q = [on_map(m, c) for c in l['c']]
        if len(q) > 2 and q[0] and q[-1] and all(q):
            (x0, y0), (x1, y1) = q[0], q[-1]
            L = math.hypot(x1 - x0, y1 - y0) or 1
            dev = max(abs((x1 - x0) * (y0 - y) - (x0 - x) * (y1 - y0)) / L for x, y in q[1:-1])
            if dev > .02 * w:
                print(f"  STRAYS  {l['n']}: its middle {100 * dev / w:.1f} % off the line between its ends")
    print(f"{len(p)} points, left-out median {med:.0f} px of {w} = {100 * med / w:.1f} %  {'PASS' if ok else 'FAIL'} (<= 5 %, >= 8 points)")
    if a.overlay:
        if not pix:
            sys.exit('--overlay needs the picture: --url or an entry with url')
        if pix.alpha:
            pix = pymupdf.Pixmap(pix, 0)
        s = min(1, 2000 / w)
        page = page_with(pymupdf.open(), pix, w * s, m['h'] * s, s=s)
        ctrl = {(q[0], q[1]) for q in p}
        for i, l in enumerate(ar['lifts']):
            ends = [on_map(m, l['c'][j]) for j in (0, -1)]
            line = [on_map(m, c) for c in l['c']]  # every vertex: a lift the fit bends shows where it lands
            for u, v in zip(line, line[1:]):
                if u and v:
                    page.draw_line((u[0] * s, u[1] * s), (v[0] * s, v[1] * s), color=(1, 0, 1), width=2)
            for j, e in zip((0, -1), ends):
                if e:
                    c = tuple(l['c'][j]) in ctrl
                    page.draw_circle((e[0] * s, e[1] * s), 5, color=(1, 0, 0) if c else (0, .4, 1), fill=(1, 0, 0) if c else None, width=2)
            if ends[-1]:
                label(page, ends[-1][0] * s + 6, ends[-1][1] * s - 4, f"{i} {l['n'][:16]}", size=9)
        for lon, lat, x, y in p:  # places used as points
            page.draw_circle((x * s, y * s), 5, color=(1, 0, 0), fill=(1, 0, 0))
        save(page, a.overlay)


ap = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
sub = ap.add_subparsers(dest='cmd', required=True)
sub.add_parser('check').add_argument('url')
g = sub.add_parser('grid')
g.add_argument('src')
for k in ('x0', 'y0', 'x1', 'y1'):
    g.add_argument('--' + k, type=int, default=0)
g.add_argument('--overview', action='store_true')
g.add_argument('--out')
sub.add_parser('stations').add_argument('area')
f = sub.add_parser('fit')
f.add_argument('area')
f.add_argument('points')
f.add_argument('--url')
f.add_argument('--overlay')
f.add_argument('--panel', type=int, default=0)
a = ap.parse_args()
sys.stdout.reconfigure(encoding='utf-8')  # lift names have dashes and umlauts; the Windows console default is cp1252
{'check': cmd_check, 'grid': cmd_grid, 'stations': cmd_stations, 'fit': cmd_fit}[a.cmd](a)
