"""Ways up and down, and what stands on a station: flights, lifts, footbridges, signs, clocks, benches, masts. LV95, metres above the sea."""

import collections, csv, functools, json, math, re
import numpy as np, shapely
from shapely import STRtree
import rasters
from catalogue import ROOT, to_lonlat, to_lv95
from shape import height_on, kerbs
from sources import SRC

M3D, LAY = ROOT / 'data/stations3d', ROOT / 'data/stations3d/layouts'


def js(p):
    t = p.read_text(encoding='utf8')
    i = t.index('] =') + 3 if '] =' in t[:4000] else t.index(' = ') + 3
    return json.JSONDecoder().raw_decode(t[i:].lstrip())[0]


@functools.lru_cache(1)
def index():
    t = (M3D / 'index.js').read_text()
    return json.JSONDecoder().raw_decode(t[t.index('{') :])[0]


def model(s):
    """The station's detailed models and layouts we have: ('model' | 'layout', content)."""
    keys = {index()[u] for u in s['stops'] if u in index()}
    out = [('model', js(M3D / f'{k}.solid.js')) for k in sorted(keys) if (M3D / f'{k}.solid.js').exists()]
    for u in s['stops']:
        f = LAY / f'{u[:5]}.json'
        if u not in index() and f.exists() and u in (d := _layouts(f)):
            out.append(('layout', d[u]))
    return out


@functools.lru_cache(8)
def _layouts(f):
    return json.loads(f.read_text(encoding='utf8'))['stations']


def placer(origin):
    """From a model's own metres to LV95."""
    lon0, lat0 = origin
    kx = 111320 * math.cos(math.radians(lat0))

    def to(p):
        p = np.asarray(p, float)
        e, n = to_lv95(lon0 + p[..., 0] / kx, lat0 + p[..., 1] / 110540)
        return np.stack([e, n], -1)

    return to


class Ground:
    """What one stands on at a place: a platform, or the ground."""

    def __init__(self, c, plats):
        self.c, self.plats = c, plats
        self.tree = STRtree([p['poly'] for p in plats]) if plats else None

    def at(self, q, reach=1.2):
        q = np.asarray(q, float)[:2]
        if self.tree is not None:
            k = self.tree.query_nearest(shapely.Point(q), max_distance=reach, all_matches=False)
            if len(k):
                return float(height_on(self.plats[int(k[0])], q[None])[0]), int(k[0])
        g = float(rasters.sample(self.c, 'ground', q[0], q[1]))
        return g, None


@functools.lru_cache(1)
def osm():
    f = SRC / 'osm.json'
    if not f.exists():
        return None
    d = json.loads(f.read_text())
    nodes, ways = d['nodes'], d['ways']
    return dict(
        nodes=nodes,
        ways=ways,
        node_tree=STRtree(shapely.points([(n[1], n[2]) for n in nodes])),
        way_tree=STRtree([shapely.LineString(w[2]) for w in ways]),
    )


def around(core, reach):
    d = osm()
    if d is None:
        return [], []
    a = core.buffer(reach)
    return [d['nodes'][i] for i in sorted(d['node_tree'].query(a, predicate='intersects'))], [
        d['ways'][i] for i in sorted(d['way_tree'].query(a, predicate='intersects'))
    ]


def glass(core):
    """Outlines of the roofs that are of glass."""
    return [
        shapely.make_valid(shapely.Polygon(w[2]))
        for w in around(core, 160)[1]
        if len(w[2]) > 3
        and w[3].get('building') == 'roof'
        and 'glass' in (w[3].get('roof:material') or w[3].get('material') or '')
    ]


num = lambda v, other=None: (
    float(m[0]) if (m := re.match(r'-?\d+(\.\d+)?', (v or '').replace(',', '.').strip())) else other
)
layer_of = lambda t: num(
    t.get('layer'), -1 if t.get('tunnel') in ('yes', 'building_passage') else 1 if t.get('bridge') == 'yes' else 0
)


def flights(s, c, plats, ts, rail, core):
    """[{kind: stairs | escalator | ramp, xyz (n, 3) from the top down, width, steps, well}] and [{lift xy, low, high}]"""
    ground, out, lifts = Ground(c, plats), [], []

    def add(kind, p, width, steps):
        """`p`: (n, 3) with heights that are right to one another."""
        p = np.asarray(p, float)
        p = p if p[0, 2] >= p[-1, 2] else p[::-1]
        run = float(np.hypot(*np.diff(p[:, :2], axis=0).T).sum())
        fall = p[0, 2] - p[-1, 2]
        if run < 1 or fall < 0.8 or fall / run > 1.3:
            return
        top, _ = ground.at(p[0])
        low, _ = ground.at(p[-1])
        if not np.isfinite(top):
            return
        # a flight ends on what one stands on: at its head when it goes under the ground, at its foot when it climbs over it
        up = np.isfinite(low) and low - (top - fall) < 0.35 * fall and top - low < 0.5 * fall
        q = p.copy()
        q[:, 2] += (low - p[-1, 2]) if up else (top - p[0, 2])
        if not up and np.isfinite(low) and abs(low - q[-1, 2]) < 0.45 * fall:
            q[:, 2] = top + (q[:, 2] - top) * (top - low) / fall  # (down a slope in the open)
        mid = q[len(q) // 2] if len(q) > 2 else q.mean(0)
        g, _ = ground.at(mid, 0.3)
        well = not up and np.isfinite(low) and low - q[-1, 2] > 1.2
        if q[0, 2] - q[-1, 2] < 0.7:
            return
        line = shapely.LineString(q[:, :2])
        if any(
            line.distance(o['line']) < 0.3 and shapely.Point(q[0, :2]).distance(shapely.Point(o['xyz'][0, :2])) < 1.2
            for o in out
        ):
            return
        out.append(
            dict(
                kind=kind,
                xyz=q,
                width=float(np.clip(width, 1, 9)),
                steps=int(steps or round((q[0, 2] - q[-1, 2]) / 0.165)),
                well=bool(well),
                line=line,
            )
        )

    for what, m in model(s):
        to = placer(m['origin'])
        if what == 'model':
            for k in m['connectors']:
                if k['kind'] == 'elevator':
                    lifts.append((to(k['xy']), max(k['zs']) - min(k['zs']), min(k['zs']) < -1, max(k['zs']) > 2))
                    continue
                p = np.array(k['pts'], float)
                add(k['kind'], np.column_stack([to(p[:, :2]), p[:, 2]]), k.get('width') or 2, k.get('steps'))
        else:
            for lo, hi, line, kind in m['stairs']:
                p = to(np.array(line))
                run = float(np.hypot(*np.diff(p, axis=0).T).sum())
                fall = float(np.clip(run * 0.52, 2.4, 5.2)) if abs(hi - lo) <= 1 else min(run * 0.56, 9)
                d = np.concatenate([[0], np.cumsum(np.hypot(*np.diff(p, axis=0).T))]) / max(run, 0.1)
                add(kind, np.column_stack([p, d * fall * (1 if hi > lo else -1)]), 2.2, None)
            for xy, stops in m['lifts']:
                lifts.append((to(xy), 4.2, min(stops) < 0, max(stops) > 0))
    nodes, ways = around(core, 25)
    ends = collections.defaultdict(list)
    for i, ref, line, t in ways:
        if t.get('highway') in ('footway', 'path', 'pedestrian', 'corridor', 'steps'):
            for r in (ref[0], ref[-1]):
                ends[r].append((i, t))
    for i, ref, line, t in ways:
        if t.get('highway') != 'steps' or t.get('indoor') == 'yes':
            continue
        p = np.array(line)
        run = float(np.hypot(*np.diff(p, axis=0).T).sum())

        def storey(r):
            v = [layer_of(u) for j, u in ends[r] if j != i and u.get('highway') != 'steps']
            lv = [num(u.get('level')) for j, u in ends[r] if j != i and u.get('level')]
            return (
                min(v)
                if v and min(v) < 0
                else max(v)
                if v and max(v) > 0
                else (np.sign(min(lv)) if lv and min(lv) < 0 else 0)
            )

        a, b = storey(ref[0]), storey(ref[-1])
        n = num(t.get('step_count'))
        fall = n * 0.165 if n and 0.3 < n * 0.165 / max(run, 0.1) < 1 else float(np.clip(run * 0.52, 1, 6.5))
        lv = [float(v) for v in re.findall(r'-?\d+(?:\.\d+)?', t.get('level', ''))]
        if a == b:
            if t.get('tunnel') and len(lv) == 2 or len(lv) == 2 and t.get('incline') in ('up', 'down'):
                a, b = (min(lv), max(lv)) if t.get('incline') != 'down' else (max(lv), min(lv))
            else:  # in the open: as steep as the ground there
                za, zb = ground.at(p[0])[0], ground.at(p[-1])[0]
                if not (np.isfinite(za) and np.isfinite(zb)) or abs(za - zb) < 0.8:
                    continue
                a, b, fall = za, zb, abs(za - zb)
        d = np.concatenate([[0], np.cumsum(np.hypot(*np.diff(p, axis=0).T))]) / max(run, 0.1)
        add(
            'escalator' if t.get('conveying', 'no') != 'no' else 'stairs',
            np.column_stack([p, d * fall * (1 if b > a else -1)]),
            num(t.get('width'), 2.2),
            n,
        )
    for i, x, y, t in nodes:
        if t.get('highway') != 'elevator':
            continue
        lv = [float(v) for v in re.findall(r'-?\d+(?:\.\d+)?', t.get('level', ''))]
        lifts.append(
            (
                np.array([x, y]),
                4.2 * max(1, (max(lv) - min(lv)) if lv else 1),
                bool(lv) and min(lv) < 0 or not lv,
                bool(lv) and max(lv) > 0,
            )
        )
    done = []
    for xy, _, under, over in lifts:
        z, on = ground.at(xy)
        if not np.isfinite(z) or any(np.hypot(*(xy - o['xy'])) < 3 for o in done):
            continue
        done.append(dict(xy=np.asarray(xy), z=z, up=5.6 if over else 0.0, under=under))
    return out, done


def decks(c, core, ts, rail):
    """Footbridges over the tracks: [{xyz, width}], the height from what the laser saw from above."""
    _, ways = around(core, 12)
    out = []
    lines = shapely.union_all([shapely.LineString(t['xyz'][:, :2]) for t in ts]) if ts else shapely.LineString()
    for i, _, line, t in ways:
        if (
            t.get('bridge') != 'yes'
            or t.get('highway') not in ('footway', 'path', 'pedestrian', 'steps', 'corridor')
            or len(line) < 2
            or t.get('area') == 'yes'
        ):
            continue
        l = shapely.LineString(line)
        if not l.intersects(lines) or l.length < 6 or l.length > 260:
            continue
        n = max(2, int(l.length / 3) + 1)
        p = shapely.get_coordinates(shapely.line_interpolate_point(l, np.linspace(0, l.length, n)))
        v = np.stack(
            [
                rasters.sample(c, 'surface', p[:, 0] + a, p[:, 1] + b)
                for a, b in ((0, 0), (0.6, 0), (-0.6, 0), (0, 0.6), (0, -0.6))
            ]
        )
        z = np.full(n, np.nan)
        ok = np.isfinite(v).any(0)
        z[ok] = np.nanmedian(v[:, ok], 0)
        zr = rail.at(p)[1]
        over = z - zr
        if not np.isfinite(over).any() or np.nanmedian(over) < 4.2:
            continue
        mid = np.nanmedian(z[np.isfinite(over) & (over > 4)])
        z = np.where(np.isfinite(z) & (np.abs(z - mid) < 1.5), z, mid)
        from scipy.ndimage import median_filter

        out.append(
            dict(
                xyz=np.column_stack([p, median_filter(z, 5, mode='nearest')]),
                width=float(np.clip(num(t.get('width'), 3), 1.6, 12)),
                covered=t.get('covered') == 'yes',
            )
        )
    return out


@functools.lru_cache(1)
def sbb():
    """Clocks, sector signs, ticket machines of data.sbb.ch: {kind: (tree, rows)}"""
    out = {}
    for kind, name in (('clock', 'haltestelle-uhr'), ('sector', 'sektortafel'), ('machine', 'billetautomat')):
        rows = [
            r
            for r in csv.DictReader(open(SRC / f'sbb/{name}.csv', encoding='utf-8-sig'), delimiter=';')
            if r.get('geopos')
        ]
        g = np.array([[float(v) for v in r['geopos'].split(',')] for r in rows])
        e, n = to_lv95(g[:, 1], g[:, 0])
        out[kind] = (STRtree(shapely.points(e, n)), np.column_stack([e, n]), rows)
    return out


def along(p, rail):
    """The platform's edges that have a track, as runs: [(points (n, 3), into the platform (n, 2))]"""
    out = []
    for r, f in zip(p['rings'], p['edges']):
        n = len(r)
        if not f.any():
            continue
        start = next((i for i in range(n) if f[i] and not f[i - 1]), 0)
        i = 0
        while i < n:
            k = (start + i) % n
            if not f[k]:
                i += 1
                continue
            run = [r[k]]
            while i < n and f[(start + i) % n]:
                run.append(r[(start + i + 1) % n])
                i += 1
            run = np.array(run)
            d = np.gradient(run[:, :2], axis=0) if len(run) > 1 else np.zeros((1, 2))
            d /= np.maximum(1e-9, np.hypot(*d.T))[:, None]
            out.append((run, np.stack([-d[:, 1], d[:, 0]], 1)))
    return out


def on_run(run, inward, at):
    d = np.concatenate([[0], np.cumsum(np.hypot(*np.diff(run[:, :2], axis=0).T))])
    return (
        np.array([np.interp(at, d, run[:, k]) for k in range(3)]),
        np.array([np.interp(at, d, inward[:, k]) for k in range(2)]),
        d[-1],
    )


SIGN, SECTOR, NAME, CLOCK, MACHINE, BENCH, SHELTER, BUFFER = range(8)


def things(s, c, plats, rail, core, taken, roofs):
    """[(kind, x, y, z, direction it faces in radians, text, metres)]. `taken`: flights and lifts, nothing stands in them."""
    out, ground = [], Ground(c, plats)
    free = lambda q, r=0.6: taken.is_empty or taken.distance(shapely.Point(q)) > r

    def put(kind, q, facing, text='', size=0.0, near=1.5):
        z, on = ground.at(q, near)
        if on is None or not np.isfinite(z):
            return False
        poly = plats[on]['poly']
        pt = shapely.Point(q)
        if not poly.contains(pt):
            pt = (
                shapely.get_point(shapely.shortest_line(poly.buffer(-0.4), pt), 0)
                if not poly.buffer(-0.4).is_empty
                else None
            )
        if pt is None or not free((pt.x, pt.y), 0.2):
            return False
        out.append((kind, pt.x, pt.y, z, float(facing), text, size))
        return True

    # platform numbers: at a third and two thirds of each edge, on the platform, read as one walks along it
    tree, kp, _, refs = kerbs()
    atlas = [(x, y, r) for x, y, r, _ in s['places'] if r]
    for p in plats:
        for run, inward in along(p, rail):
            length = on_run(run, inward, 0)[2]
            if length < 25:
                continue
            mid = shapely.LineString(run[:, :2])
            hit = tree.query(mid, predicate='dwithin', distance=1.0)
            ref = ''
            if len(hit):
                ref = collections.Counter(refs[hit]).most_common(1)[0][0]
            elif atlas:
                a = min(atlas, key=lambda q: mid.distance(shapely.Point(q[:2])))
                if mid.distance(shapely.Point(a[:2])) < 5:
                    ref = a[2]
            wide = p['poly'].area / max(length, 1)
            for f in (0.5,) if length < 90 else (0.25, 0.75) if length < 260 else (0.14, 0.38, 0.62, 0.86):
                q, i, _ = on_run(run, inward, length * f)
                if ref and len(ref) <= 4:
                    put(SIGN, q[:2] + i * min(2.1, max(0.9, wide * 0.3)), math.atan2(-i[0], i[1]), ref)
            for f in (0.5,) if length < 120 else (0.3, 0.7):  # the station's name, seen from the train
                q, i, _ = on_run(run, inward, length * f + 4)
                put(NAME, q[:2] + i * min(3.0, max(1.3, wide * 0.55)), math.atan2(-i[1], -i[0]), s['name'])
    b = sbb()
    lim = core.buffer(4)
    for kind, code in (('clock', CLOCK), ('sector', SECTOR), ('machine', MACHINE)):
        tree, pts, rows = b[kind]
        for k in tree.query(lim, predicate='intersects'):
            d = rail.at(pts[k][None])[3][0]
            face = math.atan2(d[1], d[0])
            r = rows[k]
            if kind == 'sector':
                a, z = (r['sektor_vorderseite'] or '').strip(), (r['sektor_ruckseiter'] or '').strip()
                text = a if a == z or not z else f'{a}|{z}'
                if text and len(text) < 6:
                    put(code, pts[k], face, text)
            else:
                put(
                    code,
                    pts[k],
                    face if kind == 'clock' else face + math.pi / 2,
                    '',
                    near=3 if kind == 'machine' else 1.5,
                )
    nodes, ways = around(core, 3)
    for i, x, y, t in nodes:
        q = np.array([x, y])
        d = rail.at(q[None])[3][0]
        face = math.atan2(d[1], d[0]) + math.pi / 2
        if t.get('amenity') == 'bench':
            put(BENCH, q, face)
        elif t.get('amenity') == 'shelter' and not any(o.contains(shapely.Point(q)) for o in roofs):
            put(SHELTER, q, face, '', 3.0)
        elif t.get('railway') == 'buffer_stop':
            dd, z, _, u = rail.at(q[None])
            (dd[0] < 1.5) and out.append((BUFFER, x, y, float(z[0]), math.atan2(u[0][1], u[0][0]), '', 0.0))
    for i, _, line, t in ways:
        if t.get('amenity') == 'bench' and len(line) > 1:
            q = np.mean(line, 0)
            a = np.subtract(line[-1], line[0])
            put(BENCH, q, math.atan2(a[1], a[0]) + math.pi / 2)
        elif t.get('amenity') == 'shelter' and len(line) > 3:
            r = shapely.minimum_rotated_rectangle(shapely.Polygon(line))
            q = np.array([r.centroid.x, r.centroid.y])
            if r.area < 40 and not any(o.contains(shapely.Point(q)) for o in roofs):
                e = np.diff(shapely.get_coordinates(r)[:3], axis=0)
                l = np.hypot(*e.T)
                u = e[l.argmax()]
                put(SHELTER, q, math.atan2(u[1], u[0]) + math.pi / 2, '', float(np.clip(l.max(), 2, 9)))
    return out


STEAM = {
    'BRB',
    'DFB',
    'MG',
    'BRB-R',
    'TL-M',
}  # Brienz Rothorn, Furka, Monte Generoso, the metros of Lausanne: no wire over the track


@functools.lru_cache(1)
def operators():
    return {
        r['number']: r['businessorganisationabbreviationde']
        for r in csv.DictReader(open(SRC / 'sbb/haltestelle-haltekante.csv', encoding='utf-8-sig'), delimiter=';')
    }


def is_electric(s, t):
    return not (
        s['kind'] in ('funicular', 'metro')
        or t['funicular']
        or t['gauge'] < 0.8
        or any(operators().get(u) in STEAM for u in s['stops'])
    )


def masts(s, c, core, ts, rail, plats, roofs):
    """Masts and portals of the overhead line: [(x, y, z, direction across the track, metres it reaches over, height)]: where OpenStreetMap has them, otherwise 45 m apart."""
    live = [t for t in ts if t['wire'] and not t['street']]
    if not live:
        return []
    covered = shapely.union_all(roofs).buffer(1) if roofs else shapely.Polygon()
    solid = shapely.union_all([p['poly'] for p in plats]) if plats else shapely.Polygon()
    nodes, _ = around(core, 95)
    own = [n for n in nodes if n[3].get('power') in ('catenary_mast', 'catenary_portal')]
    lines = [shapely.LineString(t['xyz'][:, :2]) for t in live]
    every = shapely.union_all(lines)
    out = []

    def add(q, reach, u):
        if covered.contains(shapely.Point(q)):
            return
        z = height_on_or(q)
        out.append((q[0], q[1], z, math.atan2(u[1], u[0]), reach, 7.6 if live[0]['gauge'] > 1.2 else 6.4))

    def height_on_or(q):
        for p in plats:
            if p['poly'].contains(shapely.Point(q)):
                return float(height_on(p, np.array(q)[None])[0])
        return float(rail.at(np.array(q)[None])[1][0]) - 0.5

    if len(own) >= 4:
        for _, x, y, t in own:
            d, z, k, u = rail.at(np.array([[x, y]]))
            if d[0] > 9 or d[0] < 1.2:
                continue
            near = shapely.get_coordinates(shapely.shortest_line(shapely.Point(x, y), every))[1] - (x, y)
            add((x, y), float(d[0]) + 0.3, near / max(0.1, np.hypot(*near)))
        return out
    # across the tracks, one row every 45 m along the longest of them
    main = max(range(len(lines)), key=lambda k: lines[k].length)
    l = lines[main]
    n = max(1, int(l.length / 45))
    street = shapely.box(*every.bounds)
    for d in (np.arange(n) + 0.5) * l.length / n:
        q = np.array(l.interpolate(d).coords[0])
        a, b = l.interpolate(max(0, d - 1)), l.interpolate(min(l.length, d + 1))
        u = np.array([b.x - a.x, b.y - a.y])
        u /= max(1e-9, np.hypot(*u))
        w = np.array([-u[1], u[0]])
        cross = shapely.LineString([q - w * 45, q + w * 45])
        hits = sorted(
            float((shapely.get_coordinates(h)[0] - q) @ w)
            for g in lines
            for h in shapely.get_parts(shapely.intersection(g, cross))
            if not h.is_empty
        )
        if not hits:
            continue
        run = [h for h in hits]
        rows, row = [], [run[0]]
        for h in run[1:]:
            if h - row[-1] > 13:
                rows.append(row)
                row = [h]
            else:
                row.append(h)
        rows.append(row)
        for row in rows:
            gap = 2.7
            a = row[0] - gap
            z = row[-1] + gap
            if len(row) == 1:
                side = z if not solid.contains(shapely.Point(q + w * z)) else a
                p = q + w * side
                add(p, gap + 0.3, w * (-1 if side == z else 1))
            elif row[-1] - row[0] < 26:
                add(q + w * a, z - a, w)
                add(q + w * z, 0.0, -w)
    return out
