"""Build bridges/*.json: 3D bridge deck centre lines from swissTLM3D 3D Tiles and OSM bridge:structure.

Usage:
  python tools/build_bridges.py --cache ~/.cache/swisstlm3d-tiles
  python tools/build_bridges.py --box 9.66,46.67,9.69,46.69
"""
import argparse, datetime, json, math, os, sys
from collections import Counter, defaultdict
import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from tool_lib import ROOT, TileFetch, decode_b3dm, ecef_to_geodetic, local_proj, tile_leaves

OUT = os.path.join(ROOT, 'bridges')
BASE = 'https://3d.geo.admin.ch/ch.swisstopo.swisstlm3d.3d/v1/'
ATTRIBUTION = ['© swisstopo (swissTLM3D)', '© OpenStreetMap contributors']
KEEP = {200, 300, 450, 500}
CLASSES = ('rail', 'road', 'other')
Z = 12
STRUCTURES = {'arch': 'arch', 'humpback': 'arch', 'beam': 'beam', 'box_girder': 'beam', 'girder': 'beam',
              'cantilever': 'beam', 'truss': 'truss', 'suspension': 'suspension', 'simple-suspension': 'suspension',
              'cable-stayed': 'cable-stayed'}


def features(data):
    out = []
    for bt, mesh, bid, pts, faces in decode_b3dm(data):
        attrs = {k: v[bid] for k, v in bt.items() if isinstance(v, list) and bid < len(v) and v[bid] is not None}
        out.append({'attrs': attrs, 'lonlath': np.stack(ecef_to_geodetic(pts), axis=1), 'faces': faces, 'mesh': mesh})
    return out


def weld_xy(xyz, tol=0.01):
    n = len(xyz)
    label, order = np.arange(n), np.argsort(xyz[:, 0], kind='stable')
    xs, pairs = xyz[order], []
    for k in range(1, n):
        near = np.abs(xs[k:, 0] - xs[:-k, 0]) < tol
        if not near.any():
            break
        near &= np.abs(xs[k:, 1] - xs[:-k, 1]) < tol
        i = np.nonzero(near)[0]
        if len(i):
            pairs.append(np.stack([order[i], order[i + k]], axis=1))
    if pairs:
        p = np.concatenate(pairs)
        while True:
            m = np.minimum(label[p[:, 0]], label[p[:, 1]])
            new = label.copy()
            np.minimum.at(new, p[:, 0], m)
            np.minimum.at(new, p[:, 1], m)
            new = new[new]
            if np.array_equal(new, label):
                break
            label = new
    return np.unique(label, return_inverse=True)[1]


def top_surface(xyz, faces):
    ids = weld_xy(xyz)
    k = ids.max() + 1
    zmax, zmin = np.full(k, -np.inf), np.full(k, np.inf)
    np.maximum.at(zmax, ids, xyz[:, 2])
    np.minimum.at(zmin, ids, xyz[:, 2])
    upper = (xyz[:, 2] > zmax[ids] - 0.2) | (zmax[ids] - zmin[ids] < 0.3)
    cnt = np.bincount(ids)
    pts = np.stack([np.bincount(ids, xyz[:, 0]) / cnt, np.bincount(ids, xyz[:, 1]) / cnt, zmax], axis=1)
    f = ids[faces[upper[faces].all(axis=1)]]
    a, b, c = pts[f[:, 0], :2], pts[f[:, 1], :2], pts[f[:, 2], :2]
    area = (b[:, 0] - a[:, 0]) * (c[:, 1] - a[:, 1]) - (b[:, 1] - a[:, 1]) * (c[:, 0] - a[:, 0])
    return pts, np.unique(np.sort(f[np.abs(area) > 1e-6], axis=1), axis=0)


def outline(faces):
    e = np.sort(np.concatenate([faces[:, [0, 1]], faces[:, [1, 2]], faces[:, [2, 0]]]), axis=1)
    u, n = np.unique(e, axis=0, return_counts=True)
    nxt = defaultdict(list)
    for a, b in u[n == 1]:
        nxt[a].append(b)
        nxt[b].append(a)
    seen, best = set(), []
    for start in nxt:
        if start in seen:
            continue
        loop, prev, cur = [start], None, start
        seen.add(start)
        while True:
            opts = [v for v in nxt[cur] if v != prev]
            if not opts:
                break
            prev, cur = cur, opts[0]
            if cur == start or cur in seen:
                break
            loop.append(cur)
            seen.add(cur)
        if len(loop) > len(best):
            best = loop
    return best


def nearest_on(p, line):
    a, b = line[:-1], line[1:]
    d = b[:, :2] - a[:, :2]
    t = np.clip(np.einsum('ij,ij->i', p[:2] - a[:, :2], d) / np.maximum(np.einsum('ij,ij->i', d, d), 1e-12), 0, 1)
    q = a + t[:, None] * (b - a)
    return q[np.argmin(np.hypot(q[:, 0] - p[0], q[:, 1] - p[1]))]


def centre_line(pts, loop, width=None):
    ring = pts[loop]
    xy = ring[:, :2]
    if ((np.roll(xy[:, 0], -1) - xy[:, 0]) * (np.roll(xy[:, 1], -1) + xy[:, 1])).sum() > 0:
        ring, xy = ring[::-1], xy[::-1]
    seg = np.roll(xy, -1, axis=0) - xy
    seglen = np.hypot(seg[:, 0], seg[:, 1])
    keep = seglen > 1e-4
    ring, xy, seg, seglen = ring[keep], xy[keep], seg[keep], seglen[keep]
    if len(ring) < 4:
        return None
    head = np.arctan2(seg[:, 1], seg[:, 0])
    turn = (head - np.roll(head, 1) + np.pi) % (2 * np.pi) - np.pi
    if width is None:
        area = 0.5 * np.abs((xy[:, 0] * np.roll(xy[:, 1], -1) - np.roll(xy[:, 0], -1) * xy[:, 1]).sum())
        perim = seglen.sum()
        width = (perim - math.sqrt(max(perim * perim - 16 * area, 0))) / 4
    breaks = np.nonzero(np.abs(turn) > math.radians(20))[0]
    if len(breaks) < 4:
        return None
    runs = []
    for k, i in enumerate(breaks):
        j = breaks[(k + 1) % len(breaks)]
        length = seglen[i:j].sum() if j > i else seglen[i:].sum() + seglen[:j].sum()
        runs.append((i, j, length, turn[i] > math.radians(50) and turn[j] > math.radians(50)))
    best, m = None, len(runs)
    for a in range(m):
        for b in range(a + 2, m):
            if (a == 0 and b == m - 1) or not (runs[a][3] and runs[b][3]):
                continue
            score = abs(runs[a][2] - width) + abs(runs[b][2] - width)
            if best is None or score < best[0]:
                best = (score, runs[a], runs[b])
    if best is None:
        return None
    _, (a0, a1, la, _), (b0, b1, lb, _) = best
    if max(la, lb) > 2.5 * width + 2:
        return None
    side = lambda i, j: ring[i:j + 1] if j >= i else np.concatenate([ring[i:], ring[:j + 1]])
    one, other = side(a1, b0), side(b1, a0)[::-1]
    if len(one) < 2 or len(other) < 2:
        return None
    return np.array([(p + nearest_on(p, other)) / 2 for p in one])


def along_axis(pts):
    c = pts[:, :2].mean(axis=0)
    u = np.linalg.svd(pts[:, :2] - c, full_matrices=False)[2][0]
    t = (pts[:, :2] - c) @ u
    n = max(2, min(20, int((t.max() - t.min()) / 3) + 1))
    k = np.digitize(t, np.linspace(t.min(), t.max() + 1e-9, n + 1)) - 1
    out = [pts[k == i].mean(axis=0) for i in range(n) if (k == i).any()]
    out[0] = out[0] + (t.min() - (out[0][:2] - c) @ u) * np.array([u[0], u[1], 0])
    out[-1] = out[-1] + (t.max() - (out[-1][:2] - c) @ u) * np.array([u[0], u[1], 0])
    return np.array(out)


def plan_length(line):
    return float(np.hypot(*np.diff(line[:, :2], axis=0).T).sum())


def trim(line, d):
    if d <= 0:
        return line
    d = min(d, plan_length(line) / 4)
    for _ in range(2):
        seg = np.hypot(*np.diff(line[:, :2], axis=0).T)
        cum = np.concatenate([[0], np.cumsum(seg)])
        i = np.searchsorted(cum, d, side='right')
        if i >= len(line):
            return line
        f = (d - cum[i - 1]) / max(seg[i - 1], 1e-9)
        line = np.concatenate([[line[i - 1] + f * (line[i] - line[i - 1])], line[i:]])[::-1]
    return line


def simplify(line, tol=0.1, ztol=0.05, gap=1.0):
    keep = np.zeros(len(line), bool)
    keep[[0, -1]] = True
    stack = [(0, len(line) - 1)]
    while stack:
        i, j = stack.pop()
        if j <= i + 1:
            continue
        a, b, p = line[i], line[j], line[i + 1:j]
        d = b - a
        t = np.clip(((p[:, 0] - a[0]) * d[0] + (p[:, 1] - a[1]) * d[1]) / max(d[0] * d[0] + d[1] * d[1], 1e-12), 0, 1)
        q = a + t[:, None] * d
        err = np.maximum(np.hypot(p[:, 0] - q[:, 0], p[:, 1] - q[:, 1]) / tol, np.abs(p[:, 2] - q[:, 2]) / ztol)
        k = int(np.argmax(err))
        if err[k] > 1:
            keep[i + 1 + k] = True
            stack += [(i, i + 1 + k), (i + 1 + k, j)]
    out = [line[0]]
    for p in line[keep][1:-1]:
        if math.hypot(*(p[:2] - out[-1][:2])) >= gap:
            out.append(p)
    if len(out) > 1 and math.hypot(*(line[-1][:2] - out[-1][:2])) < gap:
        out.pop()
    out.append(line[-1])
    return np.array(out)


def deck_line(lonlath, faces, length=None, width=None, run_on=0.0):
    lon0, lat0 = lonlath[:, 0].mean(), lonlath[:, 1].mean()
    kx, ky = local_proj(lon0, lat0)
    xyz = np.stack([(lonlath[:, 0] - lon0) * kx, (lonlath[:, 1] - lat0) * ky, lonlath[:, 2]], axis=1)
    pts, top = top_surface(xyz, faces)
    if len(top) == 0:
        return None, 'no top'
    loop = outline(top)
    expect = [plan_length(pts[loop + loop[:1], :2]) / 2 - (width or 0)] + ([length] if length else [])
    ok = lambda line: line is not None and len(line) >= 2 and any(abs(plan_length(line) - e) < 0.15 * e + 2 for e in expect)
    line, how = centre_line(pts, loop, width), 'sides'
    if not ok(line):
        line, how = along_axis(pts[np.unique(top)]), 'axis'
        if not ok(line):
            return None, 'shape'
    excess = (plan_length(line) - length) / 2 if length else 0
    line = simplify(trim(line, excess if 0 < excess <= (width or 0) + 0.5 else run_on))
    return np.stack([lon0 + line[:, 0] / kx, lat0 + line[:, 1] / ky, line[:, 2]], axis=1), how


def encode(line):
    q = np.rint(np.asarray(line) * [1e6, 1e6, 10]).astype(np.int64)
    return [int(v) for v in np.concatenate([q[:1], np.diff(q, axis=0)]).reshape(-1)]


def decode(p):
    return (np.cumsum(np.asarray(p, dtype=np.int64).reshape(-1, 3), axis=0) / [1e6, 1e6, 10]).tolist()


def tile_xy(lon, lat, z=Z):
    n = 2 ** z
    x = int((lon + 180) / 360 * n)
    y = int((1 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2 * n)
    return min(max(x, 0), n - 1), min(max(y, 0), n - 1)


def tiles_of(line):
    x0, y1 = tile_xy(min(p[0] for p in line), min(p[1] for p in line))
    x1, y0 = tile_xy(max(p[0] for p in line), max(p[1] for p in line))
    return [(x, y) for x in range(x0, x1 + 1) for y in range(y0, y1 + 1)]


def structure(value):
    return STRUCTURES.get((value or '').split(';')[0].strip().lower())


def osm_structures(pbf):
    import osmium
    ways = []
    for o in osmium.FileProcessor(pbf, osmium.osm.WAY).with_filter(osmium.filter.KeyFilter('bridge:structure')):
        tags = {t.k: t.v for t in o.tags}
        s = structure(tags['bridge:structure'])
        if not s:
            continue
        refs = [n.ref for n in o.nodes]
        kind = ('area' if tags.get('man_made') == 'bridge' and len(refs) > 3 and refs[0] == refs[-1]
                else 'rail' if 'railway' in tags else 'road' if 'highway' in tags else None)
        ways.append({'s': s, 'kind': kind, 'refs': refs})
    want = {r for w in ways for r in w['refs']}
    loc = {o.id: (o.location.lon, o.location.lat) for o in osmium.FileProcessor(pbf, osmium.osm.NODE).with_filter(osmium.filter.IdFilter(want))}
    return [{**w, 'pts': np.array(pts)} for w in ways if len(pts := [loc[r] for r in w.pop('refs') if r in loc]) >= 2]


def sample(line, step=2.0):
    out, dirs = [], []
    for a, b in zip(line[:-1], line[1:]):
        d = b - a
        L = math.hypot(*d)
        if L < 1e-6:
            continue
        k = max(1, int(math.ceil(L / step)))
        out.append(a + ((np.arange(k) + 0.5) / k)[:, None] * d)
        dirs.append(np.repeat([d / L], k, axis=0))
    return (np.concatenate(out), np.concatenate(dirs)) if out else (np.zeros((0, 2)), np.zeros((0, 2)))


def near_along(p, dirs, line, dist=8.0, angle=30):
    a, b = line[:-1], line[1:]
    d = b - a
    L2 = np.maximum((d * d).sum(1), 1e-12)
    t = np.clip(((p[:, None, :] - a[None]) * d[None]).sum(2) / L2, 0, 1)
    q = a[None] + t[..., None] * d[None]
    dd = np.hypot(*(p[:, None, :] - q).transpose(2, 0, 1))
    k = dd.argmin(1)
    u = d[k] / np.sqrt(L2[k])[:, None]
    dd = dd[np.arange(len(p)), k]
    return (dd <= dist) & (np.abs((u * dirs).sum(1)) >= math.cos(math.radians(angle))), dd


def inside(p, ring):
    x, y = p[:, 0][:, None], p[:, 1][:, None]
    a, b = ring[None, :-1], ring[None, 1:]
    cross = (a[..., 1] > y) != (b[..., 1] > y)
    xi = a[..., 0] + (y - a[..., 1]) * (b[..., 0] - a[..., 0]) / np.where(b[..., 1] == a[..., 1], 1e-12, b[..., 1] - a[..., 1])
    return (cross & (x < xi)).sum(1) % 2 == 1


def match_structure(line, c, ways):
    lon0, lat0 = line[:, 0].mean(), line[:, 1].mean()
    kx, ky = local_proj(lon0, lat0)
    m = lambda pts: np.stack([(pts[:, 0] - lon0) * kx, (pts[:, 1] - lat0) * ky], axis=1)
    tlm = m(line[:, :2])
    tp, td = sample(tlm)
    if not len(tp):
        return None
    best, best_d = None, math.inf
    for w in ways:
        if w['kind'] in ('rail', 'road') and c in ('rail', 'road') and w['kind'] != c:
            continue
        osm = m(w['pts'])
        if w['kind'] == 'area':
            ok, d = inside(tp, osm), 0.0
        else:
            op, od = sample(osm)
            if not len(op):
                continue
            ok, dd = near_along(op, od, tlm) if len(op) <= len(tp) else near_along(tp, td, osm)
            d = float(dd[ok].mean()) if ok.any() else math.inf
        if ok.mean() >= 0.6 and d < best_d:
            best, best_d = w['s'], d
    return best


def kind(a):
    if a.get('VERKEHRSMITTEL') is not None:
        return 'rail'
    if any(a.get(k) is not None for k in ('BELAGSART', 'KBNUM', 'BEFAHRBARKEIT', 'VERKEHRSBEDEUTUNG')):
        return 'road'
    return 'other'


def width(a):
    if a.get('HalfBreite') is not None:
        return 2 * a['HalfBreite']
    return 2 * ((a.get('HalfBreite_Centre') or 0) + (a.get('HalfBreite_Edge') or 0)) or None


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    ap.add_argument('--cache', default=os.path.join(ROOT, '.cache', 'swisstlm3d-tiles'))
    ap.add_argument('--box')
    ap.add_argument('--limit', type=int)
    ap.add_argument('--pbf')
    a = ap.parse_args()
    box = [float(v) for v in a.box.split(',')] if a.box else [5.9, 45.8, 10.5, 47.9]
    fetch = TileFetch(a.cache, BASE)
    urls = tile_leaves(fetch, BASE, [math.radians(v) for v in box])
    if a.limit:
        urls = urls[:a.limit]
    print(f'{len(urls)} tiles', flush=True)
    pieces, skipped = defaultdict(list), Counter()
    for n, url in enumerate(urls):
        for f in features(fetch(url)):
            at = f['attrs']
            if at.get('KUNSTBAUTE') not in KEEP or kind(at) not in CLASSES:
                skipped[(kind(at), at.get('KUNSTBAUTE'), at.get('OBJEKTART'))] += 1
                continue
            pieces[at['UUID']].append(f)
        if n % 200 == 0:
            print(f'  [{n}/{len(urls)}] {len(pieces)} bridges', flush=True)
    import osm_pbf
    ways = osm_structures(osm_pbf.find_pbf(a.pbf))
    grid = defaultdict(list)
    for w in ways:
        (x0, y0), (x1, y1) = np.floor(w['pts'].min(0) * 100).astype(int), np.floor(w['pts'].max(0) * 100).astype(int)
        for x in range(x0, x1 + 1):
            for y in range(y0, y1 + 1):
                grid[x, y].append(w)
    tiles, count, how, ids = defaultdict(list), Counter(), Counter(), {}
    for uuid, fs in pieces.items():
        at = fs[0]['attrs']
        lonlath = np.concatenate([f['lonlath'] for f in fs])
        off = np.cumsum([0] + [len(f['lonlath']) for f in fs])
        faces = np.concatenate([f['faces'] + o for f, o in zip(fs, off)])
        line, why = deck_line(lonlath, faces, at.get('SHAPE_Length'), width(at),
                              width(at) / 2 if at.get('HalfBreite') is not None else 0)
        how[why] += 1
        if line is None:
            continue
        lo, hi = line[:, :2].min(0), line[:, :2].max(0)
        if hi[0] < box[0] or lo[0] > box[2] or hi[1] < box[1] or lo[1] > box[3]:
            continue
        c = kind(at)
        glo, ghi = lo - 0.0002, hi + 0.0002
        near = {id(w): w for x in range(int(np.floor(glo[0] * 100)), int(np.floor(ghi[0] * 100)) + 1)
                for y in range(int(np.floor(glo[1] * 100)), int(np.floor(ghi[1] * 100)) + 1) for w in grid.get((x, y), [])}
        s = match_structure(line, c, near.values())
        i = -int(at['OBJECTID']) if c == 'rail' else int(at['OBJECTID'])
        if ids.setdefault(i, uuid) != uuid:
            count['same id'] += 1
        b = {'i': i, 'c': c, **({'s': s} if s else {}), 'p': encode(line)}
        for t in tiles_of(line):
            tiles[t].append(b)
        count[c] += 1
        count['s:' + (s or '-')] += 1
        count[c + ' s'] += bool(s)
    os.makedirs(OUT, exist_ok=True)
    for f in os.listdir(OUT):
        if f.endswith('.json'):
            os.remove(os.path.join(OUT, f))
    for (x, y), bs in tiles.items():
        with open(os.path.join(OUT, f'{Z}-{x}-{y}.json'), 'w', encoding='utf8') as f:
            json.dump({'bridges': sorted(bs, key=lambda b: b['i'])}, f, separators=(',', ':'))
    with open(os.path.join(OUT, 'index.json'), 'w', encoding='utf8') as f:
        json.dump({'built': datetime.date.today().isoformat(), 'attribution': ATTRIBUTION, 'z': Z,
                   'tiles': [f'{x}-{y}' for x, y in sorted(tiles)]}, f, separators=(',', ':'))
    sizes = {f: os.path.getsize(os.path.join(OUT, f)) for f in os.listdir(OUT)}
    big = max(sizes, key=sizes.get) if sizes else None
    print(f'{sum(count[c] for c in CLASSES)} bridges in {len(tiles)} tiles: {dict(count)}')
    print(f'centre lines: {dict(how)}; left out: {skipped.most_common(10)}')
    print(f'{sum(sizes.values()) / 1e6:.1f} MB, largest {big} {sizes.get(big, 0) / 1e3:.0f} kB')


if __name__ == '__main__':
    main()
