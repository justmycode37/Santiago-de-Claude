#!/usr/bin/env python3
"""Compares every baked station with the laser scan (swissALTI3D and swissSURFACE3D raster, 0.5 m), SBB's platform edges and common sense: check.py [--worst 15]. All that is wrong goes to `check.txt` in the cache."""

import argparse, collections, pickle, time
from multiprocessing import Pool
import numpy as np, shapely
import rasters, shape
from sources import CACHE


def grid(poly, most=400):
    x0, y0, x1, y1 = poly.bounds
    s = max(0.7, (poly.area / most) ** 0.5)
    X, Y = np.meshgrid(np.arange(x0 + s / 2, x1, s), np.arange(y0 + s / 2, y1, s))
    m = shapely.contains_xy(poly, X, Y)
    return np.column_stack([X[m], Y[m]])


def one(f):
    b = pickle.loads(f.read_bytes())
    c = rasters.unpack(np.load(rasters.CROPS / f"{b['key']}.npz"))
    say = []
    tops, kerbs, roofs = [], [], []
    name = b['name']
    bad = lambda what, v, at: say.append((what, round(float(v), 2), name, b['key'], [round(float(q)) for q in at]))
    lines = [shapely.LineString(t['xyz'][:, :2]) for t in b['tracks'] if not t['street']]
    tree, kp, kh, _ = shape.kerbs()
    for i, p in enumerate(b['platforms']):
        at = shapely.get_coordinates(p['poly'].representative_point())[0]
        if not all(np.isfinite(r).all() for r in p['rings']):
            bad('platform without height', 0, at)
            continue
        inner = p['poly'].buffer(-1.0)
        q = grid(inner if inner.area > 4 else p['poly'])
        if len(q):
            # (on a bridge the ground is far below: the scan's surface then)
            d = min(
                (shape.height_on(p, q) - rasters.sample(c, k, q[:, 0], q[:, 1]) for k in ('ground', 'surface')),
                key=lambda v: abs(np.nanmedian(v)) if np.isfinite(v).any() else 99,
            )
            d = d[np.isfinite(d)]
            if len(d) > 4:
                m = float(np.median(d))
                tops.append((m, float(np.median(np.abs(d)))))
                if m > 0.6:
                    bad('platform flies', m, at)
                if m < -0.45:
                    bad('platform sunk', m, at)
        hit = tree.query(p['poly'].exterior, predicate='dwithin', distance=2.0)
        if len(hit) > 3:
            kerbs += list(shapely.distance(p['poly'].exterior, shapely.points(np.asarray(kp)[hit][:, :2])))
        # (tracks over or under it are not its own)
        level = lambda t, l: float(
            np.interp(
                l.project(shapely.Point(at)),
                shapely.line_locate_point(l, shapely.points(t['xyz'][:, :2])),
                t['xyz'][:, 2],
            )
        )
        high = float(np.median(p['rings'][0][:, 2]))
        on = sum(
            l.intersection(p['poly'].buffer(-0.2)).length
            for t, l in zip([t for t in b['tracks'] if not t['street']], lines)
            if l.intersects(p['poly']) and abs(level(t, l) - high) < 2.2
        )
        if on > 2:
            bad('track through platform', on, at)
        for o in b['platforms'][:i]:
            a = o['poly'].intersection(p['poly']).area
            if a > 2:
                bad('platforms cross', a, at)
        near = [l for l in lines if l.distance(p['poly']) < 2]
        if near and p['poly'].area > 150 and not np.concatenate(p['edges']).any():
            bad('platform without a kerb', p['poly'].area, at)
        if v := shape.step_of(p['rings'][0]):
            bad('platform has a step', v, at)
    for t in b['tracks']:
        x = t['xyz']
        l = np.hypot(*np.diff(x[:, :2], axis=0).T)
        g = np.abs(np.diff(x[:, 2])) / np.maximum(l, 0.3)
        limit = 1.3 if t['funicular'] else 0.52 if t['rack'] else 0.1
        if not np.isfinite(x).all():
            bad('track without height', 0, x[0, :2])
            continue
        k = int(np.argmax(g * (l > 1.5)))
        if g[k] > limit and l[k] > 1.5:
            bad('track too steep', g[k], x[k, :2])
        d = min(
            (x[:, 2] - rasters.sample(c, k, x[:, 0], x[:, 1]) for k in ('ground', 'surface')),
            key=lambda v: abs(np.nanmedian(v)) if np.isfinite(v).any() else 99,
        )
        d = d[np.isfinite(d)]
        if len(d) > 2 and t['kind'] == 'Keine' and abs(np.median(d)) > 0.8:
            bad('track off the ground', np.median(d), x[len(x) // 2, :2])
    for q in b['flights']:
        if q.get('guess') and (v := shape.over_ground(c, q['xyz'])) > shape.AIR:
            bad('guessed stairs fly', v, q['xyz'][len(q['xyz']) // 2, :2])
    solid = [p['poly'] for p in b['platforms']]
    for r in b['bodies']:
        at = shapely.get_coordinates(r['outline'].representative_point())[0]
        v, t = r['mesh']
        tri = v[t]
        if not np.isfinite(v).all():
            bad('building without height', 0, at)
            continue
        inner = r['outline'].buffer(-1.0)
        q = grid(inner, 60) if inner.area > 4 else np.zeros((0, 2))
        if len(q):
            up = tri.copy()
            up[:, :, 2] *= -1
            top = -shape.under_side(up, q)
            d = top - rasters.sample(c, 'surface', q[:, 0], q[:, 1])
            d = d[np.isfinite(d)]
            if len(d) > 4:
                m = float(np.median(d))
                roofs.append(m)
                if abs(m) > 2:
                    bad(f"{r['kind']} is not where the scan has it", m, at)
        if r['kind'] == 'roof' and len(q):
            for p in b['platforms']:
                w = q[shapely.contains_xy(p['poly'], q[:, 0], q[:, 1])]
                if len(w) > 3:
                    free = np.nanmedian(shape.under_side(tri, w) - shape.height_on(p, w))
                    if free < 2.1:
                        bad('roof too low', free, at)
        if len(r['columns']) and (r['columns'][:, 3] - r['columns'][:, 2]).max() > 16:
            bad('column too long', (r['columns'][:, 3] - r['columns'][:, 2]).max(), at)
    if not b['platforms'] and not b['tracks']:
        bad('nothing there', 0, (0, 0))
    elif not b['platforms'] and not b['flights']:
        bad('no platform', 0, b['tracks'][0]['xyz'][0, :2])
    return tops, kerbs, roofs, say


if __name__ == '__main__':
    a = argparse.ArgumentParser()
    a.add_argument('--worst', type=int, default=12)
    a.add_argument('--jobs', type=int, default=3)
    a.add_argument('which', nargs='*', help='only these')
    a = a.parse_args()
    began = time.time()
    files = sorted((CACHE / 'baked').glob('*.pickle'))
    files = [f for f in files if not a.which or f.stem in a.which]
    tops, kerbs, roofs, say = [], [], [], []
    with Pool(a.jobs) as pool:
        for t, k, r, s in pool.imap_unordered(one, files, chunksize=8):
            tops += t
            kerbs += k
            roofs += r
            say += s
    m, e = np.array(tops).T
    q = lambda v: ' '.join(f'{x:.2f}' for x in np.percentile(np.abs(v), [50, 90, 95, 99])) if len(v) else 'none'
    print(len(files), 'stations; off by, metres: half, 90, 95, 99 % under')
    print('platform tops:', q(m), f'({len(m)} platforms, mean {m.mean():+.2f})')
    print('within a platform:', q(e))
    print('platform edges:', q(kerbs), f'({len(kerbs)} of SBB\'s points)')
    print('roofs:', q(roofs), f'({len(roofs)})')
    (CACHE / ('check.txt' if not a.which else 'check-some.txt')).write_text(
        '\n'.join(map(str, sorted(say, key=lambda r: (r[0], -abs(r[1])))))
    )
    for what, n in collections.Counter(r[0] for r in say).most_common():
        print(
            f'{n:5} {what}:',
            '; '.join(
                f'{r[2]} {r[1]}' for r in sorted([r for r in say if r[0] == what], key=lambda r: -abs(r[1]))[: a.worst]
            ),
        )
    print(round(time.time() - began), 's')
