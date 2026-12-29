"""Heights and shapes of one station, out of the surveyed data: tracks, platforms, roofs. Everything in LV95 and metres above the sea."""

import csv, functools
import numpy as np, shapely
from scipy.ndimage import median_filter, uniform_filter1d
from shapely import STRtree
import buildings, rasters
from catalogue import INDOORS, rails, rail_tree
from sources import SRC

HEAD = 0.17  # the rail's head over the bed the scan sees
KINDS = {'P 55': 0.55, 'P 42': 0.42, 'P 35': 0.35, 'P 30': 0.30, 'P 25': 0.25, 'P 20': 0.20, '<=P20': 0.15}


@functools.lru_cache(1)
def kerbs():
    """SBB's kerbs: places a metre apart, and how far each is over the rail."""
    f = SRC / 'kerbs.npz'
    if not f.exists():
        p, h, ref = [], [], []
        for r in csv.DictReader(open(SRC / 'sbb/21196_behig-haltekantepunkt.csv', encoding='utf-8-sig'), delimiter=';'):
            k = KINDS.get(r['konformitaet'].split('/')[0].replace('HT', '').strip())
            if r['e'] and k:
                p.append((float(r['e']), float(r['n'])))
                h.append(k)
                ref.append(r['kundengleisnr'])
        np.savez_compressed(f, p=np.array(p), h=np.array(h), ref=np.array(ref, str))
    z = np.load(f)
    return STRtree(shapely.points(z['p'])), z['p'], z['h'], z['ref']


def smooth(d, v, reach):
    """Values along a line (places `d`, metres), freed from what sticks out and evened over `reach` metres. NaN where nothing is known: filled between its neighbours."""
    ok = np.isfinite(v)
    if not ok.any():
        return v
    g = np.arange(0, d[-1] + 1, 1.0)
    w = np.interp(g, d[ok], v[ok])
    n = max(3, int(reach) | 1)
    if len(g) > 3:
        w = uniform_filter1d(
            median_filter(w, min(n, len(g) | 1), mode='nearest'), max(3, min(n // 2 | 1, len(g) | 1)), mode='nearest'
        )
    return np.interp(d, g, w)


def track_heights(c, line, kind):
    """The track with its rail head's height at every few metres. The survey's own line is up to a metre off in height; the difference to the raster is even along the track, so it is taken from where the raster sees the bed."""
    n = max(2, int(line.length / 4) + 1)
    d = np.linspace(0, line.length, n)
    base = shapely.get_coordinates(shapely.line_interpolate_point(line, d), include_z=True)
    side = (
        shapely.get_coordinates(shapely.line_interpolate_point(line, np.clip(d + 0.5, 0, line.length)))[:, :2]
        - shapely.get_coordinates(shapely.line_interpolate_point(line, np.clip(d - 0.5, 0, line.length)))[:, :2]
    )
    side = np.stack([-side[:, 1], side[:, 0]], 1) / np.maximum(1e-6, np.hypot(*side.T))[:, None]
    best = np.full(n, np.nan)
    for name in ('surface', 'ground') if kind in ('Bruecke', 'Gedeckte Bruecke') else ('ground', 'surface'):
        v = (
            np.stack(
                [
                    rasters.sample(c, name, base[:, 0] + side[:, 0] * o, base[:, 1] + side[:, 1] * o)
                    for o in (-0.45, 0, 0.45)
                ]
            )
            - base[:, 2]
        )
        v[np.abs(v) > 1.6] = np.nan
        seen = np.isfinite(v).sum(0) > 1
        m = np.full(n, np.nan)
        m[seen] = np.nanmedian(v[:, seen], 0)
        best = np.where(np.isfinite(best), best, m)
    off = smooth(d, best, 45)
    known = np.isfinite(best).mean()
    off = np.where(np.isfinite(off), off, 0)
    return np.column_stack([base[:, :2], base[:, 2] + off + HEAD]), known


def tracks(c, core, reach=95, near=32):
    """[{line (n, 3), gauge, kind, ...}] of the tracks at a station and some way on: joined where nothing changes, thinned to 3 cm."""
    r = rails()
    area = core.buffer(reach)
    out = []
    groups = {}
    for k in rail_tree().query(core, predicate='dwithin', distance=near + reach):
        if r['under'][k]:
            continue
        flags = (
            float(r['gauge'][k]),
            bool(r['dual'][k]),
            r['kind'][k],
            bool(r['rack'][k]),
            bool(r['funicular'][k]),
            bool(r['street'][k]),
        )
        groups.setdefault(flags, []).append(r['line'][k])
    for flags, lines in groups.items():
        for l in merged(lines):
            for q in shapely.get_parts(shapely.intersection(l, area)):
                # (scraps at the area's edge go; a short piece between two switches stays, or all behind it would be cut off)
                if q.geom_type != 'LineString' or q.length < (3 if q.length < l.length - 0.01 else 0.3):
                    continue
                xyz, known = track_heights(c, q, flags[2])
                out.append(
                    dict(
                        xyz=xyz,
                        gauge=flags[0],
                        dual=flags[1],
                        kind=flags[2],
                        rack=flags[3],
                        funicular=flags[4],
                        street=flags[5],
                        known=known,
                    )
                )
    # only what is joined to the station's tracks or runs through it
    flat = [shapely.LineString(t['xyz'][:, :2]) for t in out]
    kept = {i for i, l in enumerate(flat) if l.distance(core) < near}
    new = set(kept)
    while new:
        ends = shapely.union_all([flat[i] for i in new])
        new = {i for i, l in enumerate(flat) if i not in kept and l.distance(ends) < 0.3}
        kept |= new
    keep = [out[i] for i in sorted(kept)]
    meet(keep)
    bend(keep)
    # An end where the railway goes on but the station's piece of it does not: it fades there. (Into a tunnel it does not.)
    own = shapely.STRtree(shapely.points([t['xyz'][i, :2] for t in keep for i in (0, -1)])) if keep else None

    def goes_on(t, i):
        p = shapely.Point(t['xyz'][i, :2])
        if len(own.query(p, predicate='dwithin', distance=0.3)) > 1:
            return False
        there = [k for k in rail_tree().query(p, predicate='dwithin', distance=0.3)]
        if any(r['under'][k] for k in there):
            return False
        return (
            len(there) > 1
            or any(
                shapely.Point(shapely.get_coordinates(r['line'][k])[j]).distance(p) > 0.5
                for k in there
                for j in (0, -1)
            )
            and not any(
                shapely.Point(shapely.get_coordinates(r['line'][k])[j]).distance(p) < 0.5
                for k in there
                for j in (0, -1)
            )
        )

    on = [[goes_on(t, i) for i in (0, -1)] for t in keep]
    for t, f in zip(keep, on):
        t['xyz'] = thin(t['xyz'], 0.03)
        t['fades'] = f
    return keep


def merged(lines):
    """Lines joined end to end where just two of them meet, heights kept."""
    return [
        g
        for g in shapely.get_parts(
            shapely.line_merge(shapely.multilinestrings([shapely.get_parts(l)[0] for l in lines]))
        )
        if g.geom_type == 'LineString'
    ]


def meet(ts):
    """Tracks that touch are at one height there, and lead up to it over 25 m."""
    ends = [(t, i) for t in ts for i in (0, -1)]
    if len(ends) < 2:
        return
    p = np.array([t['xyz'][i, :2] for t, i in ends])
    z = np.array([t['xyz'][i, 2] for t, i in ends])
    tree = STRtree(shapely.points(p))
    a, b = tree.query(shapely.points(p), predicate='dwithin', distance=0.4)
    goal = np.array([z[b[a == k]].mean() if np.ptp(z[b[a == k]]) < 1.5 else z[k] for k in range(len(z))])
    for k, (t, i) in enumerate(ends):
        d = np.concatenate([[0], np.cumsum(np.hypot(*np.diff(t['xyz'][:, :2], axis=0).T))])
        d = d if i == 0 else d[-1] - d
        t['xyz'][:, 2] += (goal[k] - z[k]) * np.clip(1 - d / min(25, max(d.max(), 1)), 0, 1)


def bend(ts, over=7.0, reach=16.0):
    """Tracks are curves: the survey's corners are evened over 7 m to each side, and a track that leaves another in a switch does so along it, turning to its own way over 16 m."""
    lines = [shapely.LineString(t['xyz'][:, :2]) for t in ts]
    for t, l in zip(ts, lines):
        n = max(3, int(l.length / 2) + 1)
        at = np.concatenate([[0], np.cumsum(np.hypot(*np.diff(t['xyz'][:, :2], axis=0).T))])
        d = np.linspace(0, l.length, n)
        q = np.column_stack([np.interp(d, at, t['xyz'][:, i]) for i in range(3)])
        step = d[1]
        # (the window shrinks towards the ends, which stay where they are)
        room = np.minimum(np.minimum(np.arange(n), np.arange(n)[::-1]), max(1, int(over / step)))
        sums = np.vstack([np.zeros(2), np.cumsum(q[:, :2] - q[0, :2], axis=0)])
        i = np.arange(n)
        even = (sums[i + room + 1] - sums[i - room]) / (2 * room + 1)[:, None] + q[0, :2]
        # (a real sharp corner, a track surveyed round a bend of few metres, stays)
        ok = np.hypot(*(even - q[:, :2]).T) < 0.35
        q[ok, :2] = even[ok]
        t['xyz'] = q
    tree = STRtree(lines)
    best = {}
    ways = {}
    for k, l in enumerate(lines):
        for end in (0, -1):
            c = np.array(l.coords)[:, :2]
            c = c if end == 0 else c[::-1]
            there = shapely.Point(c[0])
            own = np.array(l.interpolate(3 if end == 0 else l.length - 3).coords[0][:2]) - c[0]
            ways[k, end] = own = own / max(1e-6, np.hypot(*own))
            for j in tree.query(there, predicate='dwithin', distance=0.35):
                if j == k:
                    continue
                o = lines[j]
                a = o.project(there)
                e = np.array(o.interpolate(min(o.length, a + 3)).coords[0][:2]) - np.array(
                    o.interpolate(max(0, a - 3)).coords[0][:2]
                )
                e /= max(1e-6, np.hypot(*e))
                f = float(e @ own)
                e, f = (e, f) if f > 0 else (-e, -f)
                # (its own straight continuation, or the main track of the switch: the one it leaves least)
                if 0.94 < f and f > best.get((k, end), (0,))[0]:
                    best[k, end] = (f, e, j)
    for (k, end), (f, e, j) in best.items():
        q = ts[k]['xyz']
        n = len(q)
        m = min(int(reach / max(0.1, np.hypot(*(q[1] - q[0])[:2]))), n // 2)
        if m < 3 or f > 0.99999:
            continue
        # (two that go on into each other meet half way)
        if any(best.get((j, i), (0, 0, -1))[2] == k for i in (0, -1)):
            e = e + ways[k, end]
            e /= np.hypot(*e)
        x = q if end == 0 else q[::-1]
        far = x[min(m + 1, n - 1), :2] - x[m - 1, :2]
        far /= max(1e-6, np.hypot(*far))
        long = np.hypot(*(x[m, :2] - x[0, :2]))
        s = (np.arange(m + 1) / m)[:, None]
        x[: m + 1, :2] = (
            (2 * s**3 - 3 * s**2 + 1) * x[0, :2]
            + (s**3 - 2 * s**2 + s) * long * e
            + (3 * s**2 - 2 * s**3) * x[m, :2]
            + (s**3 - s**2) * long * far
        )


def thin(xyz, off):
    """Douglas-Peucker in all three dimensions, but no piece longer than 40 m."""
    keep = np.zeros(len(xyz), bool)
    keep[[0, -1]] = True
    todo = [(0, len(xyz) - 1)]
    while todo:
        a, b = todo.pop()
        if b - a < 2:
            continue
        d = xyz[b] - xyz[a]
        l = d @ d
        t = np.clip((xyz[a : b + 1] - xyz[a]) @ d / max(l, 1e-9), 0, 1)[:, None]
        e = np.linalg.norm(xyz[a : b + 1] - xyz[a] - t * d, axis=1)
        k = int(e.argmax())
        if e[k] > off or l > 1600:
            k = k if e[k] > off else (b - a) // 2
            keep[a + k] = True
            todo += [(a, a + k), (a + k, b)]
    return xyz[keep]


class Rail:
    """The nearest track of a place: how far, and how high its rail head is there."""

    def __init__(self, ts):
        self.ts = ts
        seg = [(t['xyz'][i], t['xyz'][i + 1], k) for k, t in enumerate(ts) for i in range(len(t['xyz']) - 1)]
        self.a = np.array([s[0] for s in seg]).reshape(-1, 3)
        self.b = np.array([s[1] for s in seg]).reshape(-1, 3)
        self.of = np.array([s[2] for s in seg], int)
        self.tree = STRtree(shapely.linestrings(np.stack([self.a[:, :2], self.b[:, :2]], 1))) if seg else None

    def at(self, p):
        """(metres away, height, which track, direction along it) for places (n, 2)"""
        p = np.asarray(p, float).reshape(-1, 2)
        n = len(p)
        if self.tree is None or n == 0:
            return np.full(n, np.inf), np.full(n, np.nan), np.zeros(n, int), np.zeros((n, 2))
        k = self.tree.query_nearest(shapely.points(p), all_matches=False)[1]
        a, d = self.a[k], (self.b - self.a)[k]
        l = np.maximum(1e-9, (d[:, :2] ** 2).sum(1))
        t = np.clip(((p - a[:, :2]) * d[:, :2]).sum(1) / l, 0, 1)
        q = a + d * t[:, None]
        return np.hypot(*(p - q[:, :2]).T), q[:, 2], self.of[k], d[:, :2] / np.sqrt(l)[:, None]


def as_high(q, p):
    """The polygon `q` as high as the outline of the surveyed `p` is beside each of its corners."""
    c = shapely.get_coordinates(p.exterior if p.geom_type == 'Polygon' else p, include_z=True)
    at = np.concatenate([[0], np.cumsum(np.hypot(*np.diff(c[:, :2], axis=0).T))])
    ring = shapely.LineString(c[:, :2])
    return shapely.transform(
        shapely.force_3d(q),
        lambda v: np.column_stack(
            [v[:, :2], np.interp(shapely.line_locate_point(ring, shapely.points(v[:, :2])), at, c[:, 2])]
        ),
        include_z=True,
    )


def height_in(p):
    """The survey's height in the middle of a platform: the median of its corners, the nearer the more. (Plainly it is that of the end that has most of them.)"""
    c = shapely.get_coordinates(p, include_z=True)
    m = shapely.get_coordinates(shapely.force_2d(p).representative_point())[0]
    w = np.maximum(3, np.hypot(*(c[:, :2] - m).T)) ** -1.0
    i = np.argsort(c[:, 2])
    return float(c[i, 2][np.searchsorted(np.cumsum(w[i]), w.sum() / 2)])


def split(poly, ts):
    """The pieces of a platform a track runs through: never the track itself. (Small stations' are surveyed right across it.)"""
    flat = shapely.make_valid(shapely.force_2d(poly))
    z = height_in(poly) if poly.has_z else None
    lines = []
    for t in ts:
        l = shapely.LineString(t['xyz'][:, :2])
        if t['street'] or not l.intersects(flat):
            continue
        # (one that crosses over or under it is on another level)
        if (
            z is not None
            and abs(
                float(
                    np.interp(
                        l.project(flat.representative_point()),
                        shapely.line_locate_point(l, shapely.points(t['xyz'][:, :2])),
                        t['xyz'][:, 2],
                    )
                )
                - z
            )
            > 2.2
        ):
            continue
        lines.append((l, 1.35 if t['gauge'] < 1.2 else 1.52))
    if sum(l.intersection(flat.buffer(-0.2)).length for l, _ in lines) < 4:
        return [poly]
    q = [
        p
        for p in shapely.get_parts(
            flat.difference(shapely.union_all([l.buffer(w, cap_style='flat') for l, w in lines]))
        )
        if p.geom_type == 'Polygon' and p.area > 6 and not p.buffer(-0.35).is_empty
    ]
    return [as_high(p, poly) if z is not None else p for p in q]


def dense(q, most=8.0):
    """With a corner at least every `most` metres. (Shapely's `segmentize` gives an empty polygon where the outline is not quite valid.)"""

    def ring(r):
        c = shapely.get_coordinates(r)
        return np.concatenate(
            [
                a + (b - a) * np.arange(n)[:, None] / n
                for a, b in zip(c[:-1], c[1:])
                for n in [max(1, int(np.ceil(np.hypot(*(b - a)) / most)))]
            ]
            + [c[-1:]]
        )

    out = shapely.Polygon(ring(q.exterior), [ring(i) for i in q.interiors])
    # (where an outline all but touches itself a new corner may cross it by a hair)
    return (
        out
        if out.is_valid
        else max(
            (g for g in shapely.get_parts(shapely.get_parts(shapely.make_valid(out))) if g.geom_type == 'Polygon'),
            key=lambda g: g.area,
        )
    )


def rounded(polys, r=1.5):
    """Platforms with round corners, inside their outlines: 1.5 m, less on narrow ones. Where two of them touch there is no corner."""
    if not polys:
        return polys
    flat = [shapely.make_valid(shapely.force_2d(p)) for p in polys]
    tree = STRtree(flat)
    out = []
    for p, f in zip(polys, flat):
        near = [flat[k] for k in tree.query(f, predicate='dwithin', distance=0.4)]
        whole = (
            shapely.union_all(near).buffer(0.21, join_style='mitre').buffer(-0.21, join_style='mitre')
            if len(near) > 1
            else f
        )
        best = f
        for v in (r, 1.0, 0.6, 0.3):
            q = f.difference(whole.difference(whole.buffer(-v).buffer(v, quad_segs=4)))
            q = max(shapely.get_parts(q), key=lambda g: g.area) if not q.is_empty else q
            if q.geom_type == 'Polygon' and q.area > 0.965 * f.area:
                best = q
                break
        if best is f:
            out.append(p)
            continue
        if p.has_z:
            best = as_high(best, p)
        out.append(best)
    return out


def platform(c, poly, rail, edge=2.4):
    """A platform as a solid thing: rings (n, 3) with a corner at least every 12 m, which edges have a track, how far it is over the rail; None: nothing to stand on (it lies under the ground)."""
    # The survey's own height (it is within some 0.3 m) says which tracks are at its level where there are two, one over the other.
    survey = shapely.get_coordinates(poly, include_z=True) if poly.has_z else None
    own = height_in(poly) if poly.has_z else np.nan
    near = []
    for t in rail.ts if np.isfinite(own) else []:
        line = shapely.LineString(t['xyz'][:, :2])
        if (away := line.distance(poly)) < 40:
            near.append(
                (
                    away,
                    abs(
                        float(
                            np.interp(
                                line.project(poly.representative_point()),
                                shapely.line_locate_point(line, shapely.points(t['xyz'][:, :2])),
                                t['xyz'][:, 2],
                            )
                        )
                        - own
                    )
                    > 2.2,
                )
            )
        else:
            near.append((away, False))
    if any(off for _, off in near):
        rail = Rail([t for t, (_, off) in zip(rail.ts, near) if not off])
    poly = shapely.force_2d(poly)
    poly = poly if poly.is_valid else poly.buffer(0)
    if poly.geom_type != 'Polygon':
        poly = max(shapely.get_parts(poly), key=lambda q: q.area)
    # room for the trains: a survey's outline may lie a little too near to the track
    near = [
        k for k, t in enumerate(rail.ts) if shapely.LineString(t['xyz'][:, :2]).distance(poly) < 1.6 and not t['street']
    ]
    if near:
        cut = poly.difference(
            shapely.union_all(
                [
                    shapely.LineString(rail.ts[k]['xyz'][:, :2]).buffer(
                        1.35 if rail.ts[k]['gauge'] < 1.2 else 1.52, cap_style='flat'
                    )
                    for k in near
                ]
            )
        )
        parts = [q for q in shapely.get_parts(cut) if q.geom_type == 'Polygon' and q.area > 3]
        if parts and sum(q.area for q in parts) > 0.6 * poly.area:
            poly = max(parts, key=lambda q: q.area)
    poly = shapely.simplify(poly, 0.04)
    poly = dense(
        poly
        if poly.is_valid
        else max(
            (g for g in shapely.get_parts(shapely.get_parts(shapely.make_valid(poly))) if g.geom_type == 'Polygon'),
            key=lambda g: g.area,
        ),
        12.0,
    )
    inner = poly.buffer(-0.7)
    inner = inner if inner.area > 2 else poly
    x0, y0, x1, y1 = poly.bounds
    s = 1.0 if poly.area < 4000 else 1.5
    X, Y = np.meshgrid(np.arange(x0 + 0.3, x1, s), np.arange(y0 + 0.3, y1, s))
    m = shapely.contains_xy(inner, X, Y)
    p = np.column_stack([X[m], Y[m]])
    if len(p) < 3:
        p = shapely.get_coordinates(poly.exterior)[:-1]
    # over the rail beside it: even along a platform, whatever roofs, trains and stairs do to the scan
    away, zr, of, _ = rail.at(p)
    g = rasters.sample(c, 'ground', p[:, 0], p[:, 1])
    ok = (away < 9) & np.isfinite(g) & np.isfinite(zr)
    over = g - zr
    tree, kp, kh, _ = kerbs()
    hit = tree.query(poly, predicate='dwithin', distance=0.9)
    sbb = float(np.median(kh[hit])) if len(hit) > 5 else None
    v = over[ok & (over > -0.25) & (over < 1.35)]
    seen = len(v) / max(1, len(p))
    level = float(np.median(v)) if len(v) > 8 else None
    if sbb is not None:
        h = sbb if level is None or abs(level - sbb) > 0.22 else (level + sbb) / 2
    else:
        h = np.clip(level, 0.05, 1.1) if level is not None else 0.35
    # (below a deck the scan sees only the deck)
    indoors = [t for t in rail.ts if t['kind'] == INDOORS]
    covered = (
        bool(indoors)
        and np.median(over[ok]) > 3
        and shapely.union_all([shapely.LineString(t['xyz'][:, :2]) for t in indoors]).distance(poly) < 3
        if ok.any()
        else False
    )
    if ok.sum() > 20 and np.median(over[ok]) > 3.0 and not covered:
        return None
    if covered and sbb is None:
        h = 0.55 if indoors[0]['gauge'] > 1.2 else 0.35
    slope = ramps(poly, p, g - zr - h) if len(rail.ts) else None
    if slope is not None:
        poly = slope[0]
    rings = []
    flags = []
    for i, ring in enumerate([poly.exterior, *poly.interiors]):
        q = shapely.get_coordinates(ring)[:-1]
        mid = (q + np.roll(q, -1, 0)) / 2
        ad, z, _, _ = rail.at(q)
        ma, _, _, md = rail.at(mid)
        way = np.roll(q, -1, 0) - q
        way /= np.maximum(1e-6, np.hypot(*way.T))[:, None]
        rings.append(np.column_stack([q, z + h]))
        flags.append((ma < edge) & (np.abs((way * md).sum(1)) > 0.9) & (i == 0))
    if not np.isfinite(rings[0][:, 2]).all():  # no track near by: the ground itself
        for r in rings:
            r[:, 2] = rasters.sample(c, 'ground', r[:, 0], r[:, 1])
            r[:, 2] = np.where(
                np.isfinite(r[:, 2]) & ~(np.abs(r[:, 2] - own) > 1.2),
                r[:, 2],
                own if np.isfinite(own) else np.nanmedian(g) if np.isfinite(g).any() else 0,
            )
    else:
        refine(c, rings, p, g, h, rail)
        if slope is not None:
            for r in rings:
                r[:, 2] += slope[1](r[:, :2])
    # What is far from the survey's own height, or without one from the ground, followed the wrong track.
    for r in rings:
        there = (
            survey[np.hypot(r[:, None, 0] - survey[None, :, 0], r[:, None, 1] - survey[None, :, 1]).argmin(1), 2]
            if survey is not None
            else rasters.sample(c, 'ground', r[:, 0], r[:, 1]) + 0.1
        )
        off = np.isfinite(there) & (np.abs(r[:, 2] - there) > 1.3) & (not covered)
        if off.mean() > 0.5 and np.isfinite(there).all():
            r[:, 2] = there
        elif off.any() and off.mean() <= 0.5:  # (a few of them: as high as the ones before and after)
            d = np.concatenate([[0], np.cumsum(np.hypot(*np.diff(r[:, :2], axis=0).T))])
            long = d[-1] + np.hypot(*(r[0, :2] - r[-1, :2]))
            r[off, 2] = np.interp(d[off], d[~off], r[~off, 2], period=max(long, 0.1))
    return dict(poly=poly, rings=rings, edges=flags, over=float(h), sbb=sbb, seen=seen, measured=level, own=own)


def step_of(ring):
    """The highest step in a platform's outline: what rises by more than 0.4 m and one in three."""
    q = np.vstack([ring, ring[:1]])
    z = np.abs(np.diff(q[:, 2]))
    far = np.hypot(*np.diff(q[:, :2], axis=0).T)
    hit = (z > 0.4) & (z / np.maximum(0.5, far) > 0.35)
    return float(z[hit].max()) if hit.any() else 0.0


def onward(x, q):
    """A track's height beside places, going on as steep as it ends for 25 m: a funicular is often surveyed only up to its station's door."""
    line = shapely.LineString(x[:, :2])
    at = shapely.line_locate_point(line, shapely.points(q))
    d = shapely.line_locate_point(line, shapely.points(x[:, :2]))
    z = np.interp(at, d, x[:, 2])
    for end, back, m in ((0, 1, at < 1e-6), (-1, -2, at > line.length - 1e-6)):
        e = x[end] - x[back]
        l = np.hypot(*e[:2])
        far = np.clip((q - x[end, :2]) @ e[:2] / l, 0, 25)
        z = np.where(m, z + e[2] / l * far, z)
    return z


def evened(p, rail):
    """A platform has no steps. Beside a steep track it is a flight of stairs (returned as one), else as high as its track, or an even slope where none is near."""
    ring = p['rings'][0]
    if step_of(ring) == 0:
        return None
    r = shapely.get_coordinates(shapely.minimum_rotated_rectangle(p['poly']))[:4]
    e = np.diff(np.vstack([r, r[:1]]), axis=0)
    l = np.hypot(*e.T)
    k = int(l.argmax())
    mid = (r[0] + r[2]) / 2
    d = rail.at(mid[None])
    k = (
        k
        if not np.isfinite(d[1][0]) or l[k] > 3 * l[(k + 1) % 4]
        else max((0, 1), key=lambda i: abs(e[i] @ d[3][0]) / l[i])
    )
    u = e[k] / l[k]
    long, wide = l[k], l[(k + 1) % 4]
    at = np.linspace(-long / 2 + 0.2, long / 2 - 0.2, max(3, int(long / 3) + 2))
    q = mid + u * at[:, None]
    away, z, of, way = rail.at(q)
    near = np.isfinite(z) & (away < wide / 2 + 4)
    # (one track for all of it: the one most of it is beside)
    if near.any():
        t = rail.ts[int(np.bincount(of[near]).argmax())]
        z = onward(t['xyz'], q) + p['over']
        along = abs(float((way[near] @ u).mean()))
        fall = abs(z[-1] - z[0]) / max(long, 1)
        # (a track on another level says nothing about it)
        if np.isfinite(p['own']) and abs(np.median(z) - p['own']) > 1.6:
            z = np.full(len(z), p['own'])
            fall = 0.0
        if fall >= 0.12 and along > 0.7:
            xyz = np.column_stack([q, z])
            xyz = xyz if z[0] >= z[-1] else xyz[::-1]
            return dict(
                kind='stairs',
                xyz=xyz,
                width=float(np.clip(p['poly'].area / long, 1.2, 6.0)),
                steps=max(2, int(round(abs(z[-1] - z[0]) / 0.17))),
                well=False,
                line=shapely.LineString(xyz[:, :2]),
            )
        a, b = np.polyfit(at, z, 1) if fall < 0.12 else (0.0, float(np.median(z)))
    else:
        x = (ring[:, :2] - mid) @ u
        b = float(np.median(ring[:, 2]))
        ok = np.abs(ring[:, 2] - b) < 1.0
        a, b = np.polyfit(x[ok], ring[ok, 2], 1) if ok.sum() > 3 and np.ptp(x[ok]) > 0.5 * long else (0.0, b)
        a = float(np.clip(a, -0.1, 0.1))
    for i in p['rings']:
        i[:, 2] = b + a * ((i[:, :2] - mid) @ u)
    return None


def ramps(poly, p, d, zone=16.0):
    """Where a platform runs down to the track's level at an end: (the outline with corners along the ramps, how much lower it is at places). `d`: how much higher the ground at `p` is than the platform would be."""
    r = shapely.get_coordinates(shapely.minimum_rotated_rectangle(poly))[:4]
    e = np.diff(np.vstack([r, r[:1]]), axis=0)
    l = np.hypot(*e.T)
    k = int(l.argmax())
    long = l[k]
    if long < 45 or long < 5 * l[(k + 1) % 4]:
        return None
    u, o = e[k] / long, r[k]
    found = []
    for end, way in ((0, 1), (long, -1)):
        far = (((p - o) @ u) - end) * way
        v = np.array(
            [
                np.median(q) if len(q := d[(far >= a) & (far < a + 1.5) & np.isfinite(d)]) else np.nan
                for a in np.arange(0, zone + 6, 1.5)
            ]
        )
        if (
            not np.isfinite(v[:4]).all()
            or not np.isfinite(v).sum() > 10
            or v[0] > -0.28
            or v[0] < -1.2
            or np.nanmedian(np.abs(v[-5:])) > 0.12
        ):
            continue
        low = np.minimum.accumulate(np.nan_to_num(v[::-1]))[::-1]
        start = np.flatnonzero(low < -0.1).max() * 1.5 + 1.5
        if start <= zone and start >= 1.5:
            found.append((end, way, start, float(np.clip(v[0], -1.1, 0))))
    if not found:
        return None

    def lower(q):
        out = np.zeros(len(q))
        for end, way, start, deep in found:
            far = (((q - o) @ u) - end) * way
            out += deep * np.clip(1 - (far - 0.7) / max(0.8, start - 0.7), 0, 1)
        return out

    def corners(ring):
        q = shapely.get_coordinates(ring)
        out = [q[0]]
        for a, b in zip(q[:-1], q[1:]):
            cuts = []
            for end, way, start, _ in found:
                for at in (0.7, start):
                    x, y = (((a - o) @ u) - end) * way - at, (((b - o) @ u) - end) * way - at
                    if x * y < 0:
                        cuts.append(x / (x - y))
            out += [a + (b - a) * t for t in sorted(cuts)] + [b]
        return np.array(out)

    new = shapely.Polygon(corners(poly.exterior), [corners(i) for i in poly.interiors])
    return (new, lower) if new.is_valid else None


def refine(c, rings, p, g, h, rail):
    """Where the ground raster sees the platform itself a little higher or lower than track and kerb say, it is right: its even part is taken over (cross-fall, slopes, ramps at the ends)."""
    from scipy.spatial import cKDTree

    away, z, _, _ = rail.at(p)
    d = g - z - h
    ok = np.isfinite(d) & (np.abs(d) < 0.45)
    if ok.sum() < 12:
        return
    tree = cKDTree(p[ok])
    v = d[ok]
    for r in rings:
        for i, near in enumerate(tree.query_ball_point(r[:, :2], 9.0)):
            if len(near) >= 6:
                r[i, 2] += float(np.median(v[near])) * min(1, len(near) / 20)


BED = 1.0  # how far the ballast's flat top reaches beyond the rail


def beds(ts, plats, houses, reach=2.6):
    """The ballast between the tracks of one group and up to the platforms: [(points (n, 3), triangles)]. The ground is seen only where tracks are further from each other than some 8 m."""
    own = [t for t in ts if not t['street'] and not t['funicular'] and t['kind'] not in ('Bruecke', 'Gedeckte Bruecke')]
    if not own:
        return []
    rail = Rail(own)
    tops = [
        shapely.LineString(t['xyz'][:, :2]).buffer(
            t['gauge'] / 2 + (BED if t['gauge'] > 1.2 else 0.73), cap_style='flat'
        )
        for t in own
    ]
    # (no nearer to where a track fades than 44 m, where it is still all there)
    ends = shapely.union_all([shapely.Point(t['xyz'][i, :2]) for t in own for i in (0, -1) if t['fades'][i]]).buffer(44)
    top = shapely.union_all(tops)
    solid = shapely.union_all([p['poly'] for p in plats])
    fill = (
        shapely.union_all([top, solid])
        .buffer(reach, join_style='mitre', mitre_limit=2)
        .buffer(-reach - 0.02, join_style='mitre', mitre_limit=2)
        .difference(shapely.union_all([top.buffer(-0.04), solid.buffer(-0.02), ends, houses]))
    )
    out = []
    # (a polygon whose hole touches its outline may come out of this as two)
    for q in shapely.get_parts(
        shapely.segmentize(shapely.get_parts(shapely.get_parts(shapely.make_valid(shapely.simplify(fill, 0.05)))), 8.0)
    ):
        if q.geom_type != 'Polygon' or q.area < 0.8 or q.buffer(-0.06).is_empty:
            continue
        rings = [shapely.get_coordinates(r)[:-1] for r in (q.exterior, *q.interiors)]
        p = np.concatenate(rings)
        away, z, _, _ = rail.at(p)
        if not np.isfinite(z).all() or np.median(away) > 6:
            continue
        # (tracks at two heights: that is a slope of the land's own)
        if np.ptp(z) > max(1.2, 0.05 * max(q.bounds[2] - q.bounds[0], q.bounds[3] - q.bounds[1])):
            continue
        import mapbox_earcut

        t = mapbox_earcut.triangulate_float64(p, np.cumsum([len(r) for r in rings]).astype(np.uint32)).reshape(-1, 3)
        if len(t):
            out.append((np.column_stack([p, z - 0.165]), t))
    return out


BRIDGE = ('Bruecke', 'Gedeckte Bruecke')
# Metres over the ground from which on stairs that are only guessed (`spare.py`) are left out: beside a bridge there is air, and in a house nothing of them is seen.
AIR = 2.5


def over_ground(c, xyz):
    """How high most of a line hangs over the ground."""
    d = xyz[:, 2] - rasters.sample(c, 'ground', xyz[:, 0], xyz[:, 1])
    return float(np.median(d[np.isfinite(d)])) if np.isfinite(d).any() else 0.0


def supports(c, plats, ts, gap=17.0):
    """Nothing floats: says how deep each platform's outer walls go (`deep`), and gives the piers of bridges and of platforms on them: [(x, y, foot, height, direction, breadth across)]."""
    decks = [shapely.LineString(t['xyz'][:, :2]) for t in ts if t['kind'] in BRIDGE and not t['street']]
    bridges = shapely.union_all(decks) if decks else shapely.Point()
    others = [shapely.LineString(t['xyz'][:, :2]) for t in ts if t['kind'] not in BRIDGE]
    ways = shapely.union_all(others).buffer(2.3) if others else shapely.Polygon()
    out = []

    def pier(q, top, d, wide):
        low = float(rasters.sample(c, 'ground', q[:1], q[1:2])[0])
        # (not on a track that passes below)
        if np.isfinite(low) and 2.2 < top - low < 60 and not ways.contains(shapely.Point(q)):
            out.append((q[0], q[1], low - 0.4, top - low + 0.4, float(np.arctan2(d[1], d[0])), wide))

    for p in plats:
        r = p['rings'][0]
        g = rasters.sample(c, 'ground', r[:, 0], r[:, 1])
        d = r[:, 2] - g
        d = d[np.isfinite(d)]
        usual = max(0, p['over']) + 2.1
        p['deep'] = usual
        # (for what hides what it counts as 1.25 m higher than it is: what is under the land would be seen, so no more of it than the land's mesh may be off)
        if len(d) > 2:
            p['deep'] = float(np.clip(d.max() + 0.3, max(0, p['over']) + 0.35, usual))
        if len(d) < 3 or np.percentile(d, 80) < usual - 0.3:
            continue
        line = p['poly'].buffer(3)
        along = shapely.intersection(bridges, line).length if decks else 0
        q = shapely.get_coordinates(shapely.minimum_rotated_rectangle(p['poly']))[:4]
        e = np.diff(np.vstack([q, q[:1]]), axis=0)
        l = np.hypot(*e.T)
        k = int(l.argmax())
        long, wide = l[k], l[(k + 1) % 4]
        if along < 0.4 * long:
            p['deep'] = float(np.clip(d.max() + 0.3, usual, 14))
            continue
        p['deep'] = max(0, p['over']) + 1.1
        axis = shapely.LineString([(q[k] + q[(k + 3) % 4]) / 2, (q[(k + 1) % 4] + q[(k + 2) % 4]) / 2])
        u = e[k] / long
        for a in np.arange(long % gap / 2, long, gap):
            m = shapely.get_coordinates(
                shapely.intersection(
                    shapely.LineString(
                        [np.array(axis.interpolate(a).coords[0]) + np.array([-u[1], u[0]]) * s for s in (-99, 99)]
                    ),
                    p['poly'],
                )
            )
            if len(m) > 1:
                mid = (m[0] + m[-1]) / 2
                pier(
                    mid,
                    float(height_on(p, mid[None])[0]) - p['deep'] + 0.1,
                    u,
                    max(0.8, 0.7 * float(np.hypot(*(m[-1] - m[0])))),
                )
    for t in ts:
        if t['kind'] not in BRIDGE or t['street']:
            continue
        l = shapely.LineString(t['xyz'][:, :2])
        at = shapely.line_locate_point(l, shapely.points(t['xyz'][:, :2]))
        for a in np.arange(l.length % gap / 2, l.length, gap):
            q, e = (
                np.array(l.interpolate(v).coords[0][:2])
                for v in (a, min(l.length, a + 1) if a < l.length - 1 else a - 1)
            )
            d = e - q
            pier(q, float(np.interp(a, at, t['xyz'][:, 2])) - 1.2, d / max(1e-6, np.hypot(*d)), t['gauge'] + 1.1)
    return out


def open_sky(c, t, roofs):
    """Where nothing is over a track that its wire (up to 7 m over the rail) would run into or below: [(from, to)], metres along it."""
    l = shapely.LineString(t['xyz'][:, :2])
    n = max(2, int(l.length) + 1)
    d = np.linspace(0, l.length, n)
    q = shapely.get_coordinates(shapely.line_interpolate_point(l, d))
    z = np.interp(d, shapely.line_locate_point(l, shapely.points(t['xyz'][:, :2])), t['xyz'][:, 2])
    e = q[np.minimum(np.arange(n) + 1, n - 1)] - q[np.maximum(np.arange(n) - 1, 0)]
    e = np.stack([-e[:, 1], e[:, 0]], 1) / np.maximum(1e-6, np.hypot(*e.T))[:, None]
    over = np.stack(
        [rasters.sample(c, 'surface', q[:, 0] + e[:, 0] * o, q[:, 1] + e[:, 1] * o) - z for o in (-1.2, 0, 1.2)]
    )
    shut = ((over > 3.2).sum(0) >= 2) | (shapely.contains_xy(roofs, q[:, 0], q[:, 1]) if not roofs.is_empty else False)
    # (single leaves of a tree are no roof; what is shut has 1.5 m to spare)
    run = np.convolve(shut, np.ones(5), 'same') >= 3
    run = np.convolve(run, np.ones(3), 'same') > 0
    at = np.flatnonzero(np.diff(np.concatenate([[True], run, [True]]).astype(int)))
    return [(float(d[a]), float(d[min(b, n) - 1])) for a, b in zip(at[::2], at[1::2]) if b - a > 6]


# --- roofs and buildings


def weld(tris, step=0.02):
    k = np.round(tris.reshape(-1, 3) / step).astype(np.int64)
    u, inv = np.unique(k, axis=0, return_inverse=True)
    t = inv.reshape(-1, 3)
    t = t[(t[:, 0] != t[:, 1]) & (t[:, 1] != t[:, 2]) & (t[:, 0] != t[:, 2])]
    return u * step, t


def clip_above(t, low):
    """The part of triangles above a height for each (n,)."""
    out = [t[(t[:, :, 2] >= low[:, None] - 1e-6).all(1)]]
    part = (t[:, :, 2] < low[:, None] - 1e-6).any(1) & (t[:, :, 2] > low[:, None] + 1e-6).any(1)
    for tri, l in zip(t[part], low[part]):
        poly = []
        for i in range(3):
            a, b = tri[i], tri[(i + 1) % 3]
            if a[2] >= l:
                poly.append(a)
            if (a[2] - l) * (b[2] - l) < 0:
                poly.append(a + (b - a) * (l - a[2]) / (b[2] - a[2]))
        for i in range(1, len(poly) - 1):
            out.append(np.array([[poly[0], poly[i], poly[i + 1]]]))
    return np.concatenate(out) if out else t[:0]


# Bern's Welle: OpenStreetMap only says so of its lower parts.
GLASS = {'9BFBCD49', '5A7A2712', '3026C677', 'B7968CF7'}


def bodies(c, key, plats, ts, rail, glass=()):
    """[{id, kind: roof | hall | house | glass, tris, foot}]. `glass`: outlines of roofs that are of it. A building the tracks run into is a hall: its walls stay only where neither a platform nor a track passes, and hang down from the eaves elsewhere."""
    solid = shapely.union_all([p['poly'] for p in plats])
    lines = shapely.union_all([shapely.LineString(t['xyz'][:, :2]) for t in ts]) if ts else shapely.LineString()
    out = []
    for b in buildings.load(key):
        t = b['tris']
        o = buildings.outline(t)
        inside = shapely.intersection(lines, o.buffer(-1)).length
        on = o.intersection(solid).area
        n = np.cross(t[:, 1] - t[:, 0], t[:, 2] - t[:, 0])
        a = np.linalg.norm(n, axis=1)
        steep = np.abs(n[:, 2]) < 0.15 * a
        if o.is_empty:
            continue
        mid = shapely.get_coordinates(o.representative_point())[0]
        z = rail.at(mid[None])[1][0] if rail.tree is not None else np.nan
        if b['kind'] in buildings.CANOPY:
            out.append(dict(id=b['id'], kind='roof', tris=t, outline=o))
            continue
        if inside > 25 or on > 0.55 * o.area and np.isfinite(z) and t[:, :, 2].max() - z > 3:
            way = shapely.union_all([solid.buffer(0.3), lines.buffer(2.4)])
            m = t[:, :, :2].mean(1)
            ends = shapely.linestrings(
                np.stack([t[:, :, :2][np.arange(len(t)), 0], t[:, :, :2][np.arange(len(t)), 1]], 1)
            )
            open_ = steep & (
                shapely.contains_xy(way, m[:, 0], m[:, 1]) | (shapely.length(shapely.intersection(ends, way)) > 0.5)
            )
            near = rail.at(m)[1]
            flat = ~steep & (np.abs(n[:, 2]) > 0.5 * a)
            keep_flat = ~flat | (t[:, :, 2].min(1) > near + 2.7) | ~np.isfinite(near)
            # (each wall's own top is the eave there)
            top = np.where(np.isfinite(near), np.maximum(near + 4.6, t[:, :, 2].max(1) - 1.1), t[:, :, 2].min(1))
            low = np.where(open_, top, t[:, :, 2].min(1))
            t = clip_above(t[keep_flat], low[keep_flat])
            out.append(dict(id=b['id'], kind='hall', tris=t, outline=o))
            continue
        out.append(dict(id=b['id'], kind='house', tris=t, outline=o))
    for b in out:
        if b['kind'] != 'house' and (
            b['id'].removeprefix('ID_')[:8] in GLASS
            or sum(b['outline'].intersection(g).area for g in glass) > 0.55 * b['outline'].area
        ):
            b['kind'] = 'glass'
    # (what sits on a hall's roof, its skylights, throws no shadow on the platforms)
    halls = shapely.union_all([b['outline'] for b in out if b['kind'] == 'hall'])
    for b in out:
        if b['kind'] in ('roof', 'glass') and b['outline'].intersection(halls).area > 0.7 * b['outline'].area:
            b['kind'] = 'skylight'
    return out


def under_side(tris, p):
    """The lowest face over each place (n, 2): its height, NaN where there is none."""
    a = tris[:, :, :2]
    out = np.full(len(p), np.nan)
    d = (a[:, 1, 0] - a[:, 0, 0]) * (a[:, 2, 1] - a[:, 0, 1]) - (a[:, 2, 0] - a[:, 0, 0]) * (a[:, 1, 1] - a[:, 0, 1])
    ok = np.abs(d) > 1e-3
    tris, a, d = tris[ok], a[ok], d[ok]
    for i, q in enumerate(p):
        u = ((q[0] - a[:, 0, 0]) * (a[:, 2, 1] - a[:, 0, 1]) - (a[:, 2, 0] - a[:, 0, 0]) * (q[1] - a[:, 0, 1])) / d
        v = ((a[:, 1, 0] - a[:, 0, 0]) * (q[1] - a[:, 0, 1]) - (q[0] - a[:, 0, 0]) * (a[:, 1, 1] - a[:, 0, 1])) / d
        k = (u >= -1e-6) & (v >= -1e-6) & (u + v <= 1 + 1e-6)
        if k.any():
            out[i] = (
                tris[k, 0, 2] + u[k] * (tris[k, 1, 2] - tris[k, 0, 2]) + v[k] * (tris[k, 2, 2] - tris[k, 0, 2])
            ).min()
    return out


def columns(body, plats, rail, wells=None, gap=9.5):
    """What carries a roof: rows of columns along the platforms under it, 9.5 m apart, one row in the middle, two where the platform is wide, none in a stairwell."""
    out = []
    for p in plats:
        part = body['outline'].buffer(-0.5).intersection(p['poly'].buffer(-1.1))
        for q in shapely.get_parts(part):
            if q.geom_type != 'Polygon' or q.area < 8:
                continue
            r = shapely.get_coordinates(shapely.minimum_rotated_rectangle(q))
            e = np.diff(r[:3], axis=0)
            l = np.hypot(*e.T)
            u = e[l.argmax()] / l.max()
            w = np.array([-u[1], u[0]])
            o = r[:4].mean(0)
            long = l.max()
            n = max(1, int(round((long - 3) / gap)))
            at = np.linspace(-(long / 2 - 1.8), long / 2 - 1.8, n + 1) if long > 7 else np.array([0.0])
            for s in at:
                cut = shapely.intersection(shapely.LineString([o + u * s - w * 60, o + u * s + w * 60]), q)
                for piece in shapely.get_parts(cut):
                    if piece.length < 0.4:
                        continue
                    c2 = shapely.get_coordinates(piece)
                    a, b = c2[0], c2[-1]
                    wide = piece.length
                    for f in (0.5,) if wide < 6.5 else (0.18, 0.82) if wide < 16 else (0.1, 0.5, 0.9):
                        out.append(a + (b - a) * f)
    if not out:
        return np.zeros((0, 4))
    out = np.array(out)
    solid = shapely.union_all([p['poly'] for p in plats])
    keep = shapely.contains_xy(solid, out[:, 0], out[:, 1])
    if wells is not None and not wells.is_empty:
        keep &= shapely.distance(shapely.points(out), wells) > 0.35
    out = out[keep]
    top = under_side(body['tris'], out)
    foot = np.full(len(out), np.nan)
    for p in plats:
        m = shapely.contains_xy(p['poly'], out[:, 0], out[:, 1])
        foot[m] = height_on(p, out[m])
    ok = np.isfinite(top) & np.isfinite(foot) & (top - foot > 1.9) & (top - foot < 25)
    return np.column_stack([out, foot, top])[ok]


def under_all(bodies, step=1.0):
    """Columns end at the lowest roof over them, and stand once where roofs lie over one another."""
    had = np.zeros((0, 2))
    for b in sorted((b for b in bodies if len(b['columns'])), key=lambda b: float(np.median(b['columns'][:, 3]))):
        k = b['columns']
        box = shapely.MultiPoint(k[:, :2]).buffer(1)
        for o in bodies:
            if o is b or not o['outline'].intersects(box):
                continue
            z = under_side(o['tris'], k[:, :2])
            lower = np.isfinite(z) & (z > k[:, 2] + 1.9) & (z < k[:, 3])
            k[lower, 3] = z[lower]
        far = np.array([not len(had) or np.hypot(*(had - q).T).min() > 2.5 for q in k[:, :2]], bool)
        b['columns'] = k[far]
        had = np.concatenate([had, k[far, :2]])


def height_on(p, q):
    """The platform's height at places: from its corners, the nearer the more."""
    r = np.concatenate(p['rings'])
    d = np.maximum(0.05, np.hypot(q[:, None, 0] - r[None, :, 0], q[:, None, 1] - r[None, :, 1]))
    w = d**-3.0
    return (w * r[None, :, 2]).sum(1) / w.sum(1)
