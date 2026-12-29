"""Build data/bridges/*.json: 3D bridge deck centre lines from swissTLM3D 3D Tiles and OSM bridge:structure."""

import argparse, datetime, json, math, os, sys
from collections import Counter, defaultdict
import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from tool_lib import DSU, ROOT, TileFetch, decode_b3dm, ecef_to_geodetic, local_proj, tile_leaves, tile_xy as _tile_xy

OUT, BASE = os.path.join(ROOT, 'data/bridges'), 'https://3d.geo.admin.ch/ch.swisstopo.swisstlm3d.3d/v1/'
ATTRIBUTION, KEEP, CLASSES, Z = (
    ['© swisstopo (swissTLM3D)', '© OpenStreetMap contributors'],
    {200, 300, 450, 500},
    ('rail', 'road', 'other'),
    12,
)
STRUCTURES = {
    'arch': 'arch',
    'humpback': 'arch',
    'beam': 'beam',
    'box_girder': 'beam',
    'girder': 'beam',
    'cantilever': 'beam',
    'truss': 'truss',
    'suspension': 'suspension',
    'simple-suspension': 'suspension',
    'cable-stayed': 'cable-stayed',
}
plan_length = lambda line: float(np.hypot(*np.diff(line[:, :2], axis=0).T).sum())
decode = lambda p: (np.cumsum(np.asarray(p, dtype=np.int64).reshape(-1, 3), axis=0) / [1e6, 1e6, 10]).tolist()
tile_xy, structure = (
    (lambda lon, lat, z=Z: _tile_xy(lon, lat, z)),
    (lambda v: STRUCTURES.get((v or '').split(';')[0].strip().lower())),
)
features = lambda data: [
    {
        'attrs': {k: v[bid] for k, v in bt.items() if isinstance(v, list) and bid < len(v) and v[bid] is not None},
        'lonlath': np.stack(ecef_to_geodetic(pts), axis=1),
        'faces': faces,
        'mesh': mesh,
    }
    for bt, mesh, bid, pts, faces in decode_b3dm(data)
]
kind = lambda a: (
    'rail'
    if a.get('VERKEHRSMITTEL') is not None
    else 'road'
    if any(a.get(k) is not None for k in ('BELAGSART', 'KBNUM', 'BEFAHRBARKEIT', 'VERKEHRSBEDEUTUNG'))
    else 'other'
)
width = lambda a: (
    2 * a['HalfBreite']
    if a.get('HalfBreite') is not None
    else 2 * ((a.get('HalfBreite_Centre') or 0) + (a.get('HalfBreite_Edge') or 0)) or None
)


def encode(line):
    q = np.rint(np.asarray(line) * [1e6, 1e6, 10]).astype(np.int64)
    return [int(v) for v in np.concatenate([q[:1], np.diff(q, axis=0)]).reshape(-1)]


def weld_xy(xyz, tol=0.01):
    n, order, dsu = len(xyz), np.argsort(xyz[:, 0], kind='stable'), DSU(len(xyz))
    xs = xyz[order]
    for k in range(1, n):
        if not (near := np.abs(xs[k:, 0] - xs[:-k, 0]) < tol).any():
            break
        for i in np.nonzero(near & (np.abs(xs[k:, 1] - xs[:-k, 1]) < tol))[0]:
            dsu.union(int(order[i]), int(order[i + k]))
    first = {}  # clusters numbered by their first point: the outline's start hangs on it
    return np.array([first.setdefault(dsu.find(i), len(first)) for i in range(n)])


def top_surface(xyz, faces):
    ids = weld_xy(xyz)
    zmax, zmin = np.full(ids.max() + 1, -np.inf), np.full(ids.max() + 1, np.inf)
    np.maximum.at(zmax, ids, xyz[:, 2])
    np.minimum.at(zmin, ids, xyz[:, 2])
    upper, cnt = (xyz[:, 2] > zmax[ids] - 0.2) | (zmax[ids] - zmin[ids] < 0.3), np.bincount(ids)
    pts = np.stack([np.bincount(ids, xyz[:, 0]) / cnt, np.bincount(ids, xyz[:, 1]) / cnt, zmax], axis=1)
    f = ids[faces[upper[faces].all(axis=1)]]
    a, b, c = pts[f[:, 0], :2], pts[f[:, 1], :2], pts[f[:, 2], :2]
    return pts, np.unique(
        np.sort(
            f[np.abs((b[:, 0] - a[:, 0]) * (c[:, 1] - a[:, 1]) - (b[:, 1] - a[:, 1]) * (c[:, 0] - a[:, 0])) > 1e-6],
            axis=1,
        ),
        axis=0,
    )


def outline(faces):
    u, n = np.unique(
        np.sort(np.concatenate([faces[:, [0, 1]], faces[:, [1, 2]], faces[:, [2, 0]]]), axis=1),
        axis=0,
        return_counts=True,
    )
    nxt, seen, best = defaultdict(list), set(), []
    for a, b in u[n == 1]:
        nxt[a].append(b)
        nxt[b].append(a)
    for start in (s for s in nxt if s not in seen):
        loop, prev, cur = [start], None, start
        seen.add(start)
        while (opts := [v for v in nxt[cur] if v != prev]) and (cur := opts[0]) not in seen:
            prev = loop[-1]
            loop.append(cur)
            seen.add(cur)
        best = max(best, loop, key=len)
    return best


def nearest_on(p, line):
    a, d = line[:-1], line[1:] - line[:-1]
    q = (
        a
        + np.clip(((p[:2] - a[:, :2]) * d[:, :2]).sum(1) / np.maximum((d[:, :2] ** 2).sum(1), 1e-12), 0, 1)[:, None] * d
    )
    return q[np.argmin(np.hypot(*(q[:, :2] - p[:2]).T))]


def centre_line(pts, loop, width=None):
    ring = pts[loop]
    ring = (
        ring[::-1]
        if ((np.roll(ring[:, 0], -1) - ring[:, 0]) * (np.roll(ring[:, 1], -1) + ring[:, 1])).sum() > 0
        else ring
    )
    seg = np.roll(ring[:, :2], -1, axis=0) - ring[:, :2]
    keep = (seglen := np.hypot(seg[:, 0], seg[:, 1])) > 1e-4
    ring, seg, seglen = ring[keep], seg[keep], seglen[keep]
    if len(ring) < 4:
        return None
    turn = ((head := np.arctan2(seg[:, 1], seg[:, 0])) - np.roll(head, 1) + np.pi) % (2 * np.pi) - np.pi
    if width is None:
        area, perim = (
            0.5 * np.abs((ring[:, 0] * np.roll(ring[:, 1], -1) - np.roll(ring[:, 0], -1) * ring[:, 1]).sum()),
            seglen.sum(),
        )
        width = (perim - math.sqrt(max(perim * perim - 16 * area, 0))) / 4
    if len(breaks := np.nonzero(np.abs(turn) > math.radians(20))[0]) < 4:
        return None
    runs = [
        (
            i,
            j := breaks[(k + 1) % len(breaks)],
            seglen[i:j].sum() if j > i else seglen[i:].sum() + seglen[:j].sum(),
            turn[i] > math.radians(50) and turn[j] > math.radians(50),
        )
        for k, i in enumerate(breaks)
    ]
    m = len(runs)
    best = min(
        (
            (abs(runs[a][2] - width) + abs(runs[b][2] - width), runs[a], runs[b])
            for a in range(m)
            for b in range(a + 2, m)
            if not (a == 0 and b == m - 1) and runs[a][3] and runs[b][3]
        ),
        default=None,
    )
    if best is None or max(best[1][2], best[2][2]) > 2.5 * width + 2:
        return None
    side = lambda i, j: ring[i : j + 1] if j >= i else np.concatenate([ring[i:], ring[: j + 1]])
    one, other = side(best[1][1], best[2][0]), side(best[2][1], best[1][0])[::-1]
    return np.array([(p + nearest_on(p, other)) / 2 for p in one]) if len(one) >= 2 and len(other) >= 2 else None


def along_axis(pts):
    u = np.linalg.svd(pts[:, :2] - (c := pts[:, :2].mean(axis=0)), full_matrices=False)[2][0]
    t = (pts[:, :2] - c) @ u
    n = max(2, min(20, int((t.max() - t.min()) / 3) + 1))
    k = np.digitize(t, np.linspace(t.min(), t.max() + 1e-9, n + 1)) - 1
    out = np.array([pts[k == i].mean(axis=0) for i in range(n) if (k == i).any()])
    for idx, tv in ((0, t.min()), (-1, t.max())):
        out[idx] += (tv - (out[idx][:2] - c) @ u) * np.array([u[0], u[1], 0])
    return out


def trim(line, d):
    if d <= 0:
        return line
    d = min(d, plan_length(line) / 4)
    for _ in range(2):
        cum = np.concatenate([[0], np.cumsum(seg := np.hypot(*np.diff(line[:, :2], axis=0).T))])
        if (i := np.searchsorted(cum, d, side='right')) >= len(line):
            return line
        f = (d - cum[i - 1]) / max(seg[i - 1], 1e-9)
        line = np.concatenate([[line[i - 1] + f * (line[i] - line[i - 1])], line[i:]])[::-1]
    return line


def simplify(line, tol=0.1, ztol=0.05, gap=1.0):
    keep, stack = np.isin(np.arange(len(line)), [0, len(line) - 1]), [(0, len(line) - 1)]
    while stack:
        i, j = stack.pop()
        if j > i + 1:
            a, d, p = line[i], line[j] - line[i], line[i + 1 : j]
            q = (
                a
                + np.clip(
                    ((p[:, 0] - a[0]) * d[0] + (p[:, 1] - a[1]) * d[1]) / max(d[0] * d[0] + d[1] * d[1], 1e-12), 0, 1
                )[:, None]
                * d
            )
            err = np.maximum(np.hypot(p[:, 0] - q[:, 0], p[:, 1] - q[:, 1]) / tol, np.abs(p[:, 2] - q[:, 2]) / ztol)
            if err[k := int(np.argmax(err))] > 1:
                keep[i + 1 + k] = True
                stack += [(i, i + 1 + k), (i + 1 + k, j)]
    out = [line[0]]
    for p in line[keep][1:-1]:
        if math.hypot(*(p[:2] - out[-1][:2])) >= gap:
            out.append(p)
    if len(out) > 1 and math.hypot(*(line[-1][:2] - out[-1][:2])) < gap:
        out.pop()
    return np.array(out + [line[-1]])


def deck_line(lonlath, faces, length=None, width=None, run_on=0.0):
    lon0, lat0, (kx, ky) = *lonlath[:, :2].mean(axis=0), local_proj(*lonlath[:, :2].mean(axis=0))
    pts, top = top_surface(
        np.stack([(lonlath[:, 0] - lon0) * kx, (lonlath[:, 1] - lat0) * ky, lonlath[:, 2]], axis=1), faces
    )
    if len(top) == 0:
        return None, 'no top'
    loop = outline(top)
    expect = [plan_length(pts[loop + loop[:1], :2]) / 2 - (width or 0)] + ([length] if length else [])
    ok = lambda ln: ln is not None and len(ln) >= 2 and any(abs(plan_length(ln) - e) < 0.15 * e + 2 for e in expect)
    line, how = centre_line(pts, loop, width), 'sides'
    if not ok(line):
        line, how = along_axis(pts[np.unique(top)]), 'axis'
        if not ok(line):
            return None, 'shape'
    excess = (plan_length(line) - length) / 2 if length else 0
    line = simplify(trim(line, excess if 0 < excess <= (width or 0) + 0.5 else run_on))
    return np.stack([lon0 + line[:, 0] / kx, lat0 + line[:, 1] / ky, line[:, 2]], axis=1), how


def tiles_of(line):
    (x0, y1), (x1, y0) = (
        tile_xy(min(p[0] for p in line), min(p[1] for p in line)),
        tile_xy(max(p[0] for p in line), max(p[1] for p in line)),
    )
    return [(x, y) for x in range(x0, x1 + 1) for y in range(y0, y1 + 1)]


def osm_structures(pbf):
    import osmium

    ways = []
    for o in osmium.FileProcessor(pbf, osmium.osm.WAY).with_filter(osmium.filter.KeyFilter('bridge:structure')):
        tags = {t.k: t.v for t in o.tags}
        if s := structure(tags['bridge:structure']):
            refs = [n.ref for n in o.nodes]
            kind_w = (
                'area'
                if tags.get('man_made') == 'bridge' and len(refs) > 3 and refs[0] == refs[-1]
                else 'rail'
                if 'railway' in tags
                else 'road'
                if 'highway' in tags
                else None
            )
            ways.append({'s': s, 'kind': kind_w, 'refs': refs})
    want = {r for w in ways for r in w['refs']}
    loc = {
        o.id: (o.location.lon, o.location.lat)
        for o in osmium.FileProcessor(pbf, osmium.osm.NODE).with_filter(osmium.filter.IdFilter(want))
    }
    return [{**w, 'pts': np.array(pts)} for w in ways if len(pts := [loc[r] for r in w.pop('refs') if r in loc]) >= 2]


def sample(line, step=2.0):
    out, dirs = [], []
    for a, b in zip(line[:-1], line[1:]):
        if (L := math.hypot(*(d := b - a))) >= 1e-6:
            k = max(1, int(math.ceil(L / step)))
            out.append(a + ((np.arange(k) + 0.5) / k)[:, None] * d)
            dirs.append(np.repeat([d / L], k, axis=0))
    return (np.concatenate(out), np.concatenate(dirs)) if out else (np.zeros((0, 2)), np.zeros((0, 2)))


def near_along(p, dirs, line, dist=8.0, angle=30):
    a, d = line[:-1], line[1:] - line[:-1]
    L2 = np.maximum((d * d).sum(1), 1e-12)
    dd = np.hypot(
        *(
            p[:, None, :]
            - (a[None] + np.clip(((p[:, None, :] - a[None]) * d[None]).sum(2) / L2, 0, 1)[..., None] * d[None])
        ).transpose(2, 0, 1)
    )
    k = dd.argmin(1)
    return ((dd := dd[np.arange(len(p)), k]) <= dist) & (
        np.abs((d[k] / np.sqrt(L2[k])[:, None] * dirs).sum(1)) >= math.cos(math.radians(angle))
    ), dd


def inside(p, ring):
    x, y, a, b = p[:, 0][:, None], p[:, 1][:, None], ring[None, :-1], ring[None, 1:]
    xi = a[..., 0] + (y - a[..., 1]) * (b[..., 0] - a[..., 0]) / np.where(
        b[..., 1] == a[..., 1], 1e-12, b[..., 1] - a[..., 1]
    )
    return (((a[..., 1] > y) != (b[..., 1] > y)) & (x < xi)).sum(1) % 2 == 1


def match_structure(line, c, ways):
    lon0, lat0, (kx, ky) = *line[:, :2].mean(axis=0), local_proj(*line[:, :2].mean(axis=0))
    m = lambda pts: np.stack([(pts[:, 0] - lon0) * kx, (pts[:, 1] - lat0) * ky], axis=1)
    tp, td = sample(tlm := m(line[:, :2]))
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


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    for k, kw in (
        ('--cache', {'default': os.path.join(ROOT, '.cache', 'swisstlm3d-tiles')}),
        ('--limit', {'type': int}),
        ('--box', {}),
        ('--pbf', {}),
    ):
        ap.add_argument(k, **kw)
    a = ap.parse_args()
    box, fetch = ([float(v) for v in a.box.split(',')] if a.box else [5.9, 45.8, 10.5, 47.9]), TileFetch(a.cache, BASE)
    urls = tile_leaves(fetch, BASE, [math.radians(v) for v in box])[: a.limit or None]
    print(f'{len(urls)} tiles', flush=True)
    pieces, skipped = defaultdict(list), Counter()
    for n, url in enumerate(urls):
        for f in features(fetch(url)):
            at = f['attrs']
            if at.get('KUNSTBAUTE') not in KEEP or kind(at) not in CLASSES:
                skipped[(kind(at), at.get('KUNSTBAUTE'), at.get('OBJEKTART'))] += 1
            else:
                pieces[at['UUID']].append(f)
        if n % 200 == 0:
            print(f'  [{n}/{len(urls)}] {len(pieces)} bridges', flush=True)
    import osm_pbf

    grid = defaultdict(list)
    for w in osm_structures(osm_pbf.find_pbf(a.pbf)):
        (x0, y0), (x1, y1) = np.floor(w['pts'].min(0) * 100).astype(int), np.floor(w['pts'].max(0) * 100).astype(int)
        for xy in ((x, y) for x in range(x0, x1 + 1) for y in range(y0, y1 + 1)):
            grid[xy].append(w)
    tiles, count, how, ids = defaultdict(list), Counter(), Counter(), {}
    for uuid, fs in pieces.items():
        at, lonlath = fs[0]['attrs'], np.concatenate([f['lonlath'] for f in fs])
        faces = np.concatenate([f['faces'] + o for f, o in zip(fs, np.cumsum([0] + [len(f['lonlath']) for f in fs]))])
        line, why = deck_line(
            lonlath, faces, at.get('SHAPE_Length'), width(at), width(at) / 2 if at.get('HalfBreite') is not None else 0
        )
        how[why] += 1
        if (
            line is None
            or (hi := line[:, :2].max(0))[0] < box[0]
            or (lo := line[:, :2].min(0))[0] > box[2]
            or hi[1] < box[1]
            or lo[1] > box[3]
        ):
            continue
        c, glo, ghi = kind(at), lo - 0.0002, hi + 0.0002
        near = {
            id(w): w
            for x in range(int(np.floor(glo[0] * 100)), int(np.floor(ghi[0] * 100)) + 1)
            for y in range(int(np.floor(glo[1] * 100)), int(np.floor(ghi[1] * 100)) + 1)
            for w in grid.get((x, y), [])
        }
        s, i = match_structure(line, c, near.values()), -int(at['OBJECTID']) if c == 'rail' else int(at['OBJECTID'])
        count['same id'] += ids.setdefault(i, uuid) != uuid
        b = {'i': i, 'c': c, **({'s': s} if s else {}), 'p': encode(line)}
        for t in tiles_of(line):
            tiles[t].append(b)
        count[c], count['s:' + (s or '-')], count[c + ' s'] = (
            count[c] + 1,
            count['s:' + (s or '-')] + 1,
            count[c + ' s'] + bool(s),
        )
    os.makedirs(OUT, exist_ok=True)
    for f in (f for f in os.listdir(OUT) if f.endswith('.json')):
        os.remove(os.path.join(OUT, f))
    for (x, y), bs in tiles.items():
        json.dump(
            {'bridges': sorted(bs, key=lambda b: b['i'])},
            open(os.path.join(OUT, f'{Z}-{x}-{y}.json'), 'w', encoding='utf8'),
            separators=(',', ':'),
        )
    json.dump(
        {
            'built': datetime.date.today().isoformat(),
            'attribution': ATTRIBUTION,
            'z': Z,
            'tiles': [f'{x}-{y}' for x, y in sorted(tiles)],
        },
        open(os.path.join(OUT, 'index.json'), 'w', encoding='utf8'),
        separators=(',', ':'),
    )
    sizes = {f: os.path.getsize(os.path.join(OUT, f)) for f in os.listdir(OUT)}
    big = max(sizes, key=sizes.get, default=None)
    print(f'{sum(count[c] for c in CLASSES)} bridges in {len(tiles)} tiles: {dict(count)}')
    print(f'centre lines: {dict(how)}; left out: {skipped.most_common(10)}')
    print(f'{sum(sizes.values()) / 1e6:.1f} MB, largest {big} {sizes.get(big, 0) / 1e3:.0f} kB')


if __name__ == '__main__':
    main()
