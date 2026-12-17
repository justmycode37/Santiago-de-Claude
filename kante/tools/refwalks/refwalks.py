#!/usr/bin/env python3
"""Reference walks workflow: mine candidates, select frozen set, render overlays, record verdicts, and score engines.

  refwalks.py mine    --a URL --b URL --data DATA --bin compare --out DIR [--per-city 90] [--seed 11]
  refwalks.py select  --candidates DIR/candidates.json --out refwalks.json [--seed 5]
  refwalks.py render  --set refwalks.json --a URL --b URL --data DATA --bin compare --out DIR [--only ID,ID]
  refwalks.py verdict --set refwalks.json --verdicts DIR --walks IMG/walks.json --data DATA --bin compare
  refwalks.py score   --set refwalks.json --engine URL --data DATA --bin compare [--out FILE] [--time ISO] [--hills MODE]
"""
import argparse
import collections
import concurrent.futures as cf
import csv
import datetime
import glob
import io
import json
import math
import os
import random
import subprocess
import sys
import urllib.request
import zipfile
import zoneinfo

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from kante_client import Engine, flat_walk  # noqa: E402

CITIES = {
    'bern': ((46.935, 7.420, 46.962, 7.462), (46.9490, 7.4391)),
    'zurich': ((47.362, 8.520, 47.392, 8.556), (47.3779, 8.5403)),
    'basel': ((47.540, 7.575, 47.567, 7.607), (47.5476, 7.5897)),
    'geneva': ((46.193, 6.130, 46.215, 6.160), (46.2102, 6.1424)),
    'lausanne': ((46.510, 6.617, 46.528, 6.646), (46.5167, 6.6291)),
    'luzern': ((47.040, 8.293, 47.058, 8.322), (47.0502, 8.3102)),
    'winterthur': ((47.492, 8.715, 47.508, 8.740), (47.5003, 8.7237)),
    'stgallen': ((47.418, 9.357, 47.432, 9.385), (47.4232, 9.3700)),
    'lugano': ((45.995, 8.942, 46.012, 8.962), (46.0054, 8.9469)),
    'biel': ((47.128, 7.233, 47.146, 7.258), (47.1325, 7.2430)),
}
PROFILES = {'normal': {}, 'stepfree': {'stairs': 'never', 'escalators': False, 'wheelchair': True}}
QUOTA = {'road': 45, 'cross': 30, 'door': 25, 'zigzag': 20, 'control': 30}
TILE = 'https://wmts.geo.admin.ch/1.0.0/ch.swisstopo.swissimage/default/current/3857/{z}/{x}/{y}.jpeg'
MIN_M = 15.0


def lv95_to_wgs84(e, n):
    y, x = (e - 2600000) / 1e6, (n - 1200000) / 1e6
    lon = 2.6779094 + 4.728982 * y + 0.791484 * y * x + 0.1306 * y * x * x - 0.0436 * y ** 3
    lat = 16.9023892 + 3.238272 * x - 0.270978 * y * y - 0.002528 * x * x - 0.0447 * y * y * x - 0.0140 * x ** 3
    return lat * 100 / 36, lon * 100 / 36


def dist(a, b):
    return math.hypot((a[0] - b[0]) * 111195, (a[1] - b[1]) * 111195 * math.cos(math.radians(a[0])))


def post_walk(base, w, at=None, hills=None, timeout=60):
    opts = {**PROFILES[w['profile']], **({'hills': hills} if hills else {})}
    body = {'from': {'pos': {'lat': w['from'][0], 'lon': w['from'][1]}}, 'to': {'pos': {'lat': w['to'][0], 'lon': w['to'][1]}}, 'options': opts}
    if at is not None:
        body['time'] = at
    try:
        return flat_walk(Engine(base).ask('PlanWalk', body, timeout))
    except Exception as ex:  # noqa: BLE001
        return {'error': str(ex)}


def run_metrics(bin_, data, items):
    lines = [json.dumps({'key': k, 'geometry': g}) for k, g in items if g]
    out = subprocess.run([bin_, 'metrics', data], input='\n'.join(lines) + '\n', capture_output=True, text=True, check=True).stdout
    return {m.pop('key'): m for m in map(json.loads, out.splitlines())}


def dump_refwalks(doc):
    head = json.dumps({k: v for k, v in doc.items() if k != 'walks'}, ensure_ascii=False, separators=(',', ':'))[:-1]
    return head + ',"walks":[\n' + ',\n'.join(json.dumps(w, ensure_ascii=False, separators=(',', ':')) for w in doc['walks']) + '\n]}\n'


# ---------------------------------------------------------------- mine

def cmd_mine(args):
    rnd = random.Random(args.seed)
    adr = {c: [] for c in CITIES}
    with zipfile.ZipFile(f'{args.data}/raw/register/adr.csv.zip') as z:
        name = next(n for n in z.namelist() if n.endswith('.csv'))
        r = csv.reader(io.TextIOWrapper(z.open(name), encoding='utf-8-sig'), delimiter=';')
        head = next(r)
        st, nb, e, n, street = (head.index(c) for c in ['ADR_STATUS', 'ADR_NUMBER', 'ADR_EASTING', 'ADR_NORTHING', 'STN_LABEL'])
        for row in r:
            if len(row) != len(head) or row[st] != 'real' or not row[nb]:
                continue
            try:
                lat, lon = lv95_to_wgs84(float(row[e]), float(row[n]))
            except ValueError:
                continue
            for c, ((s, w, no, ea), _) in CITIES.items():
                if s <= lat <= no and w <= lon <= ea:
                    adr[c].append((round(lat, 6), round(lon, 6), f'{row[street]} {row[nb]}'))
    walks = []
    for c, (_, station) in CITIES.items():
        pool, got = adr[c], 0
        print(f'{c}: {len(pool)} addresses', file=sys.stderr)
        while got < args.per_city and pool:
            to = rnd.choice(pool)
            fr = (station[0], station[1], 'station') if rnd.random() < 0.33 else rnd.choice(pool)
            d = dist(fr, to)
            if 200 <= d <= 1500:
                walks.append({'city': c, 'profile': 'stepfree' if rnd.random() < 0.3 else 'normal',
                              'from': [fr[0], fr[1]], 'from_name': fr[2], 'to': [to[0], to[1]], 'to_name': to[2], 'beeline_m': round(d)})
                got += 1
    keep = ['distanceM', 'durationS', 'approximate', 'approxStart', 'approxEnd', 'door', 'startDoor', 'stepFree', 'geometry']
    slim = lambda r: r if 'error' in r else {k: r.get(k) for k in keep}
    with cf.ThreadPoolExecutor(8) as ex:
        for i, (a, b) in enumerate(ex.map(lambda w: (slim(post_walk(args.a, w)), slim(post_walk(args.b, w))), walks)):
            walks[i]['a'], walks[i]['b'] = a, b
    m = run_metrics(args.bin, args.data, [(f'{i}/{s}', (w.get(s) or {}).get('geometry')) for i, w in enumerate(walks) for s in 'ab'])
    for i, w in enumerate(walks):
        for s in 'ab':
            if f'{i}/{s}' in m:
                w[s]['metrics'] = m[f'{i}/{s}']
    with open(f'{args.out}/candidates.json', 'w', encoding='utf-8') as f:
        json.dump(walks, f)
    print(f'{len(walks)} candidates', file=sys.stderr)


# ---------------------------------------------------------------- select

def cmd_select(args):
    def category(w):
        a = w['a'].get('metrics') or {}
        if a.get('sep_m', 0) >= 30:
            return 'road'
        if a.get('crossings', 0) >= 1:
            return 'cross'
        da, db = (w['a'].get('door') or {}), (w['b'].get('door') or {})
        if (da.get('lat'), da.get('lon')) != (db.get('lat'), db.get('lon')):
            return 'door'
        if a.get('len_m', 0) > 100 and a.get('turns', 0) * 1000 / a['len_m'] >= 12:
            return 'zigzag'
        return 'control'

    rnd = random.Random(args.seed)
    W = [w for w in json.load(open(args.candidates, encoding='utf-8'))
         if 'error' not in w['a'] and 'error' not in w['b'] and w['a'].get('geometry') and w['b'].get('geometry')]
    by = collections.defaultdict(list)
    for i, w in enumerate(W):
        by[category(w)].append(i)
    chosen = []
    for cat, n in QUOTA.items():
        pool = by[cat]
        rnd.shuffle(pool)
        per_city = collections.defaultdict(list)
        for i in pool:
            per_city[W[i]['city']].append(i)
        picked = []
        while len(picked) < n and any(per_city.values()):
            for c in sorted(per_city):
                if per_city[c] and len(picked) < n:
                    picked.append(per_city[c].pop())
        chosen += [(cat, i) for i in picked]
    out = [{'id': f'{W[i]["city"]}-{k + 1:03d}', 'city': W[i]['city'], 'category': cat, 'profile': W[i]['profile'],
            'from': W[i]['from'], 'from_name': W[i]['from_name'], 'to': W[i]['to'], 'to_name': W[i]['to_name'], 'check': None}
           for k, (cat, i) in enumerate(chosen)]
    with open(args.out, 'w', encoding='utf-8') as f:
        f.write(dump_refwalks({'data': 'OpenStreetMap Switzerland 2026-11-21 (switzerland-latest.osm.pbf), register 2026-11-24', 'walks': out}))
    print(collections.Counter(w['category'] for w in out), collections.Counter(w['city'] for w in out), collections.Counter(w['profile'] for w in out))


# ---------------------------------------------------------------- render

def _world(lon, lat, z):
    n = 256 * 2 ** z
    s = math.sin(math.radians(lat))
    return (lon + 180) / 360 * n, (0.5 - math.log((1 + s) / (1 - s)) / (4 * math.pi)) * n


def _apart(g, h, tol=3.0):
    def segd(p, u, v):
        k = math.cos(math.radians(p[1])) * 111195
        px_, py_, dx, dy = (p[0] - u[0]) * k, (p[1] - u[1]) * 111195, (v[0] - u[0]) * k, (v[1] - u[1]) * 111195
        L = dx * dx + dy * dy
        t = 0 if L == 0 else max(0, min(1, (px_ * dx + py_ * dy) / L))
        return math.hypot(px_ - t * dx, py_ - t * dy)
    out = []
    for u, v in zip(g, g[1:]):
        n = max(1, int(math.hypot((v[0] - u[0]) * 76000, (v[1] - u[1]) * 111195) / 5))
        for i in range(n + 1):
            p = [u[0] + (v[0] - u[0]) * i / n, u[1] + (v[1] - u[1]) * i / n]
            if all(segd(p, a, b) > tol for a, b in zip(h, h[1:])):
                out.append(p)
    return out


def _clusters(pts, size_m=200.0, keep=3):
    runs, cur = [], []
    for p in pts:
        if cur:
            la, lo = [q[1] for q in cur] + [p[1]], [q[0] for q in cur] + [p[0]]
            if (max(la) - min(la)) * 111195 > size_m or (max(lo) - min(lo)) * 76000 > size_m:
                runs.append(cur)
                cur = []
        cur.append(p)
    if cur:
        runs.append(cur)
    return sorted([r for r in runs if len(r) >= 2], key=len, reverse=True)[:keep]


def cmd_render(args):
    from PIL import Image, ImageDraw, ImageFont

    def tile(cache, z, x, y):
        p = os.path.join(cache, f'{z}_{x}_{y}.jpeg')
        if not os.path.exists(p):
            req = urllib.request.Request(TILE.format(z=z, x=x, y=y), headers={'User-Agent': 'kante-refwalks/0.1'})
            try:
                with urllib.request.urlopen(req, timeout=30) as r:
                    data = r.read()
            except Exception:
                return Image.new('RGB', (256, 256), (60, 60, 60))
            with open(p, 'wb') as f:
                f.write(data)
        return Image.open(p).convert('RGB')

    def render_one(w, a, b, geo, cache, path, focus=None):
        lines = [x['geometry'] for x in (a, b) if x.get('geometry')]
        pts = focus or ([p for g in lines for p in g] + [[w['from'][1], w['from'][0]], [w['to'][1], w['to'][0]]])
        lo0, lo1, la0, la1 = min(p[0] for p in pts), max(p[0] for p in pts), min(p[1] for p in pts), max(p[1] for p in pts)
        m = 40 / 111195
        la0, la1, lo0, lo1 = la0 - m, la1 + m, lo0 - m / math.cos(math.radians(la0)), lo1 + m / math.cos(math.radians(la0))
        z = 20
        while z > 14:
            x0, y0 = _world(lo0, la1, z)
            x1, y1 = _world(lo1, la0, z)
            if x1 - x0 <= (1000 if focus else 1400) and y1 - y0 <= (1000 if focus else 1400):
                break
            z -= 1
        x0, y0 = _world(lo0, la1, z)
        x1, y1 = _world(lo1, la0, z)
        tx0, ty0, tx1, ty1 = int(x0 // 256), int(y0 // 256), int(x1 // 256), int(y1 // 256)
        img = Image.new('RGB', ((tx1 - tx0 + 1) * 256, (ty1 - ty0 + 1) * 256))
        for tx in range(tx0, tx1 + 1):
            for ty in range(ty0, ty1 + 1):
                img.paste(tile(cache, z, tx, ty), ((tx - tx0) * 256, (ty - ty0) * 256))
        img = Image.blend(img.crop((int(x0) - tx0 * 256, int(y0) - ty0 * 256, int(x1) - tx0 * 256, int(y1) - ty0 * 256)),
                          Image.new('RGB', (int(x1) - int(x0), int(y1) - int(y0)), (0, 0, 0)), 0.25)
        d, font = ImageDraw.Draw(img, 'RGBA'), ImageFont.load_default()
        px = lambda p: (_world(p[0], p[1], z)[0] - x0, _world(p[0], p[1], z)[1] - y0)
        for o in geo['buildings']:
            if len(o) >= 3:
                d.polygon([px(p) for p in o], outline=(170, 170, 170, 200))
        for kind, road, apart_, _side, _name, g in geo['edges']:
            xy = [px(p) for p in g]
            if kind in ('Road', 'RoadBusy'):
                d.line(xy, fill=(255, 0, 255, 230) if apart_ else (255, 255, 255, 200), width=3 if road >= 3 else 2)
            elif kind == 'Crossing':
                d.line(xy, fill=(255, 140, 0, 230), width=2)
            elif kind in ('Footway', 'Sidewalk', 'Path', 'Pedestrian', 'Steps'):
                d.line(xy, fill=(255, 230, 0, 200), width=1)
            else:
                d.line(xy, fill=(160, 220, 160, 180), width=1)
        for lon, lat, sig in geo['crossings']:
            x, y = px([lon, lat])
            d.ellipse((x - 4, y - 4, x + 4, y + 4), fill=(0, 255, 255, 230) if sig else (0, 230, 0, 230))
        for lon, lat, _kind, _faces in geo['doors']:
            x, y = px([lon, lat])
            d.rectangle((x - 2, y - 2, x + 2, y + 2), fill=(255, 255, 255, 230))
        for g, col, wd in [(a.get('geometry'), (255, 40, 40, 170), 7), (b.get('geometry'), (40, 120, 255, 190), 4)]:
            if g:
                d.line([px(p) for p in g], fill=col, width=wd, joint='curve')
        for r, col in [(a, (255, 40, 40, 255)), (b, (40, 120, 255, 255))]:
            if r.get('door'):
                x, y = px([r['door']['lon'], r['door']['lat']])
                d.ellipse((x - 9, y - 9, x + 9, y + 9), outline=col, width=3)
        for p, t in [(w['from'], 'S'), (w['to'], 'E')]:
            x, y = px([p[1], p[0]])
            d.ellipse((x - 8, y - 8, x + 8, y + 8), fill=(0, 0, 0, 220), outline=(255, 255, 255, 255), width=2)
            d.text((x - 3, y - 6), t, fill=(255, 255, 255, 255), font=font)
        head = ("DETAIL " if focus else "") + f"{w['id']} {w['profile']}  A(red): {a.get('distanceM')} m {a.get('durationS')} s   B(blue): {b.get('distanceM')} m {b.get('durationS')} s   {w['from_name']} -> {w['to_name']}"
        d.rectangle((0, 0, img.size[0], 14), fill=(0, 0, 0, 200))
        d.text((3, 1), head, fill=(255, 255, 255, 255), font=font)
        k = 256 * 2 ** z / (40075016.7 * math.cos(math.radians((la0 + la1) / 2)))
        d.line((10, img.size[1] - 12, 10 + 50 * k, img.size[1] - 12), fill=(255, 255, 255, 255), width=3)
        d.text((14 + 50 * k, img.size[1] - 18), '50 m', fill=(255, 255, 255, 255), font=font)
        img.save(path)

    S = json.load(open(args.set, encoding='utf-8'))['walks']
    if args.only:
        keep = set(args.only.split(','))
        S = [w for w in S if w['id'] in keep]
    os.makedirs(os.path.join(args.out, 'tiles'), exist_ok=True)
    with cf.ThreadPoolExecutor(8) as ex:
        ans = list(ex.map(lambda w: (post_walk(args.a, w), post_walk(args.b, w)), S))
    m = 60 / 111195
    boxes = []
    for w, (a, b) in zip(S, ans):
        pts = [p for r in (a, b) for p in (r.get('geometry') or [])] + [[w['from'][1], w['from'][0]], [w['to'][1], w['to'][0]]]
        boxes.append(f"{w['id']} {min(p[1] for p in pts) - m} {min(p[0] for p in pts) - 1.5 * m} {max(p[1] for p in pts) + m} {max(p[0] for p in pts) + 1.5 * m}")
    out = subprocess.run([args.bin, 'geo', args.data], input='\n'.join(boxes) + '\n', capture_output=True, text=True, check=True).stdout
    geos = {g['key']: g for g in map(json.loads, out.splitlines())}
    record = {}
    for w, (a, b) in zip(S, ans):
        render_one(w, a, b, geos[w['id']], os.path.join(args.out, 'tiles'), os.path.join(args.out, w['id'] + '.png'))
        ga, gb = a.get('geometry') or [], b.get('geometry') or []
        parts = (_clusters(_apart(ga, gb)) + _clusters(_apart(gb, ga))) if ga and gb else []
        shown = []
        for run in sorted(parts, key=len, reverse=True):
            c = (sum(p[0] for p in run) / len(run), sum(p[1] for p in run) / len(run))
            if not any(abs(c[0] - s[0]) * 76000 < 120 and abs(c[1] - s[1]) * 111195 < 120 for s in shown):
                shown.append(c)
        focus_sets = [[p for run in parts for p in run if abs(p[0] - c[0]) * 76000 < 150 and abs(p[1] - c[1]) * 111195 < 150] for c in shown[:3]]
        if w['category'] == 'door' or not focus_sets:
            end = ga[-8:] + gb[-8:]
            if end and (w['category'] == 'door' or ga != gb):
                focus_sets.append(end)
        for k, focus in enumerate(focus_sets):
            render_one(w, a, b, geos[w['id']], os.path.join(args.out, 'tiles'), os.path.join(args.out, f"{w['id']}-detail{k + 1}.png"), focus)
        record[w['id']] = {'a': a, 'b': b}
        print(w['id'], file=sys.stderr)
    with open(os.path.join(args.out, 'walks.json'), 'w', encoding='utf-8') as f:
        json.dump(record, f)


# ---------------------------------------------------------------- verdict

def cmd_verdict(args):
    doc = json.load(open(args.set, encoding='utf-8'))
    V = {v['id']: v for f in sorted(glob.glob(args.verdicts + '/verdicts-*.jsonl')) for line in open(f, encoding='utf-8') if line.strip() and (v := json.loads(line))}
    ans = json.load(open(args.walks, encoding='utf-8'))
    M = run_metrics(args.bin, args.data, [(f'{wid}/{s}', (r[s] or {}).get('geometry')) for wid, r in ans.items() for s in 'ab'])
    today, n_golden = datetime.date.today().isoformat(), 0
    for w in doc['walks']:
        v = V.get(w['id'])
        if not v:
            continue
        chk = {'verdict': v['verdict'], 'confidence': v.get('confidence'), 'issue': v.get('issue'), 'reason': v.get('reason'),
               'checked': today, 'how': 'by eye on SWISSIMAGE with the OpenStreetMap overlay (render.py), A = main, B = this change'}
        good = {'A': 'a', 'B': 'b'}.get(v['verdict'])
        if good and v.get('confidence') in ('high', 'medium'):
            bad = 'b' if good == 'a' else 'a'
            mg = {x[0]: x[1] for x in (M.get(f"{w['id']}/{good}") or {}).get('ways', []) if x[0] != 0}
            mb = {x[0]: x[1] for x in (M.get(f"{w['id']}/{bad}") or {}).get('ways', []) if x[0] != 0}
            chk['must_use'] = [[k, round(m)] for k, m in mg.items() if m >= MIN_M and mb.get(k, 0) < 0.3 * m]
            chk['must_avoid'] = [[k, round(m)] for k, m in mb.items() if m >= MIN_M and mg.get(k, 0) < 0.3 * m]
            door, other = (ans[w['id']][good] or {}).get('door'), (ans[w['id']][bad] or {}).get('door')
            if door and (not other or (door['lat'], door['lon']) != (other['lat'], other['lon'])):
                chk['door'] = [door['lat'], door['lon']]
            chk['right_m'] = (ans[w['id']][good] or {}).get('distanceM')
            chk['golden'] = bool(chk['must_use'] or chk['must_avoid'] or chk.get('door'))
            n_golden += chk['golden']
        else:
            chk['golden'] = False
        w['check'] = chk
    with open(args.set, 'w', encoding='utf-8') as f:
        f.write(dump_refwalks(doc))
    print(f'{len(V)} verdicts, {n_golden} golden walks')


# ---------------------------------------------------------------- score

def cmd_score(args):
    at = int(datetime.datetime.fromisoformat(args.time).replace(tzinfo=zoneinfo.ZoneInfo('Europe/Zurich')).timestamp()) if args.time else None
    W = json.load(open(args.set, encoding='utf-8'))['walks']
    with cf.ThreadPoolExecutor(8) as ex:
        R = list(ex.map(lambda w: post_walk(args.engine, w, at=at, hills=args.hills), W))
    M = run_metrics(args.bin, args.data, [(w['id'], r.get('geometry')) for w, r in zip(W, R)])
    tot, groups, fails, per = collections.Counter(), collections.defaultdict(lambda: [0, 0]), [], []
    for w, r in zip(W, R):
        m, c = M.get(w['id'], {}), w.get('check') or {}
        keys = [('all',), ('category', w['category']), ('city', w['city']), ('profile', w['profile']), ('issue', c.get('issue'))]
        if 'error' in r or not m:
            tot['errors'] += 1
            if c.get('golden'):
                for key in keys:
                    groups[key][1] += 1
                fails.append({'id': w['id'], 'category': w['category'], 'issue': c.get('issue'), 'why': ['no answer or no line: ' + str(r.get('error', ''))], 'check': c.get('reason')})
            continue
        for k in ['sep_m', 'busy_m', 'car_m', 'crossings', 'blocked', 'turns', 'len_m']:
            tot[k] += m.get(k, 0)
        tot['walks'] += 1
        tot['walks_sep'] += m.get('sep_m', 0) > 0
        tot['walks_cross'] += m.get('crossings', 0) > 0
        tot['closed_m'] += r.get('closedM', 0)
        tot['distance_m'] += r.get('distanceM', 0)
        tot['duration_s'] += r.get('durationS', 0)
        rec = {'id': w['id'], 'distanceM': r.get('distanceM'), 'durationS': r.get('durationS'), 'sep_m': m.get('sep_m'), 'crossings': m.get('crossings')}
        if c.get('golden'):
            ways = dict(m.get('ways', []))
            need = sum(v for _, v in c.get('must_use', []))
            got = sum(min(ways.get(k, 0), v) for k, v in c.get('must_use', []))
            bad = sum(ways.get(k, 0) for k, _ in c.get('must_avoid', []))
            why = []
            if need and got < 0.7 * need:
                why.append(f'uses {got:.0f} of {need:.0f} m of the right ways')
            if bad > 15:
                why.append(f'{bad:.0f} m on ways the wrong walk took')
            if c.get('door') and (not r.get('door') or dist((r['door']['lat'], r['door']['lon']), c['door']) > 5):
                why.append('another door')
            ok = not why
            rec['golden'] = ok
            for key in keys:
                groups[key][0] += ok
                groups[key][1] += 1
            if not ok:
                fails.append({'id': w['id'], 'category': w['category'], 'issue': c.get('issue'), 'why': why, 'check': c.get('reason')})
        per.append(rec)
    res = {'engine': args.engine, 'time': args.time, 'totals': dict(tot),
           'golden': {' '.join(map(str, k)): f'{v[0]}/{v[1]}' for k, v in sorted(groups.items(), key=lambda x: (len(x[0]), x[0]))},
           'failures': fails, 'walks': per}
    g = groups[('all',)]
    print(f"golden walks passed: {g[0]} of {g[1]}")
    for k, v in sorted(groups.items(), key=lambda x: (len(x[0]), x[0])):
        if len(k) > 1:
            print(f"  {k[0]:8} {str(k[1]):12} {v[0]}/{v[1]}")
    print(f"all {tot['walks']} walks: {tot['sep_m']:.0f} m on carriageways with sidewalks drawn apart ({tot['walks_sep']} walks), {tot['busy_m']:.0f} m on busy carriageways, {tot['car_m']:.0f} m car-only, "
          f"{tot['crossings']} busy roads walked over without a crossing ({tot['walks_cross']} walks), {tot['blocked']} crossing=no, {tot['closed_m']} m closed; "
          f"{tot['distance_m']} m, {tot['duration_s']} s, {tot['turns']} turns; {tot['errors']} errors")
    if args.out:
        with open(args.out, 'w', encoding='utf-8') as f:
            json.dump(res, f, indent=1, ensure_ascii=False)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest='cmd', required=True)
    p = sub.add_parser('mine')
    for k in ('a', 'b', 'data', 'bin', 'out'):
        p.add_argument('--' + k, required=True)
    p.add_argument('--per-city', type=int, default=90)
    p.add_argument('--seed', type=int, default=11)
    p = sub.add_parser('select')
    p.add_argument('--candidates', required=True)
    p.add_argument('--out', required=True)
    p.add_argument('--seed', type=int, default=5)
    p = sub.add_parser('render')
    for k in ('set', 'a', 'b', 'data', 'bin', 'out'):
        p.add_argument('--' + k, required=True)
    p.add_argument('--only', default='')
    p = sub.add_parser('verdict')
    for k in ('set', 'verdicts', 'walks', 'data', 'bin'):
        p.add_argument('--' + k, required=True)
    p = sub.add_parser('score')
    for k in ('set', 'engine', 'data', 'bin'):
        p.add_argument('--' + k, required=True)
    p.add_argument('--out')
    p.add_argument('--time')
    p.add_argument('--hills')
    args = ap.parse_args()
    {'mine': cmd_mine, 'select': cmd_select, 'render': cmd_render, 'verdict': cmd_verdict, 'score': cmd_score}[args.cmd](args)


if __name__ == '__main__':
    main()
