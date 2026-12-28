"""The modelling kit: a Builder that collects surfaces in metres (x east, y north, z above sea).

Conventions
- Footprints go counter-clockwise; the outside of an edge a→b is on its right, so seen from outside u runs from left (a) to right (b).
- Parts may run into each other: what nobody can see is taken out when the file is written. But no two faces of
  different parts may lie in the same plane and overlap (they would flicker): let parts end 5 cm inside or stand proud by 3 cm.
- Every helper thins itself out for b.lod 1 and 2; what is a model's own can ask `b.lod` or `b.pick(a, b, c)`."""

import math, random
from contextlib import contextmanager
import numpy as np
import mapbox_earcut as earcut
from shapely.geometry import Polygon, MultiPolygon, box as sbox
from shapely.geometry.polygon import orient
from shapely.ops import unary_union
from .materials import INDEX

TAU = 2 * math.pi


# --- plane geometry


def ccw(p):
    """The points of a polygon (list, array or shapely) counter-clockwise, without a repeated last one."""
    if isinstance(p, Polygon):
        p = list(p.exterior.coords)
    p = [tuple(map(float, q[:2])) for q in p]
    if len(p) > 1 and math.dist(p[0], p[-1]) < 1e-9:
        p = p[:-1]
    a = sum(p[i][0] * p[(i + 1) % len(p)][1] - p[(i + 1) % len(p)][0] * p[i][1] for i in range(len(p)))
    return p if a > 0 else p[::-1]


def rect(x0, y0, x1, y1):
    return [
        (min(x0, x1), min(y0, y1)),
        (max(x0, x1), min(y0, y1)),
        (max(x0, x1), max(y0, y1)),
        (min(x0, x1), max(y0, y1)),
    ]


def circle(x, y, r, n=32, phase=0.0):
    return [(x + r * math.cos(phase + TAU * i / n), y + r * math.sin(phase + TAU * i / n)) for i in range(n)]


def ngon(x, y, across, n=8, phase=None):
    """A regular n-gon by its width from side to side, a side facing south (as octagonal towers stand) unless turned."""
    return circle(x, y, across / 2 / math.cos(math.pi / n), n, -math.pi / 2 + math.pi / n if phase is None else phase)


def offset(path, d, closed=True):
    """Every edge moved outwards by d (inwards when negative) with mitred corners; as many points as before. d may be one per edge."""
    p = np.asarray(path, float)
    n = len(p)
    out = []
    ds = np.broadcast_to(np.asarray(d, float), (n,))
    e = np.roll(p, -1, 0) - p
    l = np.linalg.norm(e, axis=1)
    l[l < 1e-9] = 1
    nrm = np.stack([e[:, 1], -e[:, 0]], 1) / l[:, None]
    for i in range(n):
        a, b = (i - 1) % n, i
        if not closed and i == 0:
            out.append(p[0] + nrm[0] * ds[0])
            continue
        if not closed and i == n - 1:
            out.append(p[-1] + nrm[n - 2] * ds[n - 2])
            continue
        det = nrm[a, 0] * nrm[b, 1] - nrm[a, 1] * nrm[b, 0]
        if abs(det) < 1e-6:
            out.append(p[i] + nrm[b] * ds[b])
            continue
        ca, cb = nrm[a] @ p[i] + ds[a], nrm[b] @ p[i] + ds[b]
        out.append(np.array([(ca * nrm[b, 1] - cb * nrm[a, 1]) / det, (nrm[a, 0] * cb - nrm[b, 0] * ca) / det]))
    return [tuple(q) for q in out]


def spread(n, a, b, w=0.0):
    """The middles of n equal bays between a and b (of windows w wide with a gap of half a bay at the ends)."""
    s = (b - a) / n
    return [a + s * (i + 0.5) for i in range(n)]


def simplify(profile, tol):
    """A profile with fewer points (Douglas-Peucker), the ends kept."""
    p = [np.array(q, float) for q in profile]

    def dp(i, j):
        if j <= i + 1:
            return []
        a, b = p[i], p[j]
        d = b - a
        l = np.hypot(*d) or 1
        k = max(
            range(i + 1, j),
            key=lambda m: (
                abs(d[0] * (p[m] - a)[1] - d[1] * (p[m] - a)[0]) / l if np.hypot(*d) > 1e-9 else np.hypot(*(p[m] - a))
            ),
        )
        h = abs(d[0] * (p[k] - a)[1] - d[1] * (p[k] - a)[0]) / l if np.hypot(*d) > 1e-9 else np.hypot(*(p[k] - a))
        return dp(i, k) + [k] + dp(k, j) if h > tol else []

    return [profile[i] for i in [0] + dp(0, len(p) - 1) + [len(p) - 1]]


def curve(kind, r, z0, h, n=8):
    """Quarter profiles [(inset from r … , z)] for domes: 'round', 'pointed', 'bell', 'onion'; r and height are free."""
    out = []
    for i in range(n + 1):
        t = i / n
        if kind == 'round':
            a = t * math.pi / 2
            out.append((r * math.cos(a), z0 + h * math.sin(a)))
        elif kind == 'pointed':
            a = t * math.pi / 3
            out.append((r * (2 * math.cos(a) - 1), z0 + h * math.sin(a) / math.sin(math.pi / 3)))
        elif kind == 'bell':
            out.append((r * (0.5 + 0.5 * math.cos(math.pi * t)), z0 + h * t))
        elif kind == 'onion':
            out.append((r * (1 + 0.55 * math.sin(math.pi * min(1, t * 1.9)) * (1 - t)) * (1 - t**1.6), z0 + h * t))
    return out


# --- roofs: a straight skeleton with its own pitch for every edge


def skeleton(poly, pitch, top=None):
    """The roof over a polygon whose edges rise inwards by `pitch` degrees (one, or one per edge; 90 is a gable).
    Returns (faces, rest): a polygon [(x, y, height)] for each edge, and what is left open at height `top`."""
    p = ccw(poly)
    n = len(p)
    if isinstance(pitch, (int, float)):
        pitch = [pitch] * n
    assert len(pitch) == n, f'{n} edges but {len(pitch)} pitches'
    P = np.array(p)
    e = np.roll(P, -1, 0) - P
    e /= np.linalg.norm(e, axis=1)[:, None]
    N = np.stack([-e[:, 1], e[:, 0]], 1)  # inwards
    W = np.array([0.0 if q >= 89.9 else 1 / math.tan(math.radians(q)) for q in pitch])
    C = (N * P).sum(1)
    limit = 1e9 if top is None else top

    def vertex(i, j, t, near=None):
        """Where the lines of edges i and j meet at height t."""
        det = N[i, 0] * N[j, 1] - N[i, 1] * N[j, 0]
        a, b = C[i] + W[i] * t, C[j] + W[j] * t
        if abs(det) < 1e-7:
            return near if near is not None else P[j] + N[j] * W[j] * t
        return np.array([(a * N[j, 1] - b * N[i, 1]) / det, (N[i, 0] * b - N[j, 0] * a) / det])

    chains = [[] for _ in range(n)]

    def note(i, q, t):  # (when several edges end at once only the points in edge i's own slope are its own)
        if abs(N[i] @ q - C[i] - W[i] * t) < 2e-3:
            chains[i].append((float(q[0]), float(q[1]), float(t)))

    loops, rest, steps = [(list(range(n)), 0.0, [P[(i + 1) % n] for i in range(n)])], [], 0
    while loops:
        steps += 1
        if steps > 500:
            raise RuntimeError('the roof does not close; check the footprint')
        E, t0, V = loops.pop()  # V[k] is the corner between E[k] and E[k + 1] at t0
        k = len(E)
        if k < 3:
            continue
        speed = []
        for a in range(k):
            i, j = E[a], E[(a + 1) % k]
            det = N[i, 0] * N[j, 1] - N[i, 1] * N[j, 0]
            speed.append(
                np.array([(W[i] * N[j, 1] - W[j] * N[i, 1]) / det, (N[i, 0] * W[j] - N[j, 0] * W[i]) / det])
                if abs(det) > 1e-7
                else N[j] * W[j]
            )
        best = (limit, None)
        for a in range(k):  # an edge shrinks to nothing
            d = V[a] - V[a - 1]
            s = speed[a] - speed[a - 1]
            u = e[E[a]]
            l, r = d @ u, s @ u
            if r < -1e-9 and (tt := t0 - l / r) < best[0] - 1e-9:
                best = (max(tt, t0), ('edge', a))
        for a in range(k):  # an inner corner runs into an edge
            i, j = E[a], E[(a + 1) % k]
            if N[i, 0] * N[j, 1] - N[i, 1] * N[j, 0] > -1e-7:
                continue
            for b in range(k):
                m = E[b]
                if b in (a, (a + 1) % k):
                    continue
                r = speed[a] @ N[m] - W[m]
                g = V[a] @ N[m] - C[m] - W[m] * t0
                if r >= -1e-9 or g < -1e-6:
                    continue
                tt = t0 + g / -r
                if tt >= best[0] - 1e-9 or tt < t0 - 1e-9:
                    continue
                q = V[a] + speed[a] * (tt - t0)
                x, y = V[b - 1] + speed[b - 1] * (tt - t0), V[b] + speed[b] * (tt - t0)
                u = e[m]
                if (q - x) @ u >= -1e-6 and (y - q) @ u >= -1e-6:
                    best = (tt, ('split', a, b))
        t, what = best
        now = [V[a] + speed[a] * (t - t0) for a in range(k)]
        if what is None:
            if top is None:
                raise RuntimeError('the roof does not close: too few edges rise')
            for a in range(k):
                note(E[a], now[a], t)
                note(E[(a + 1) % k], now[a], t)
            rest.append([tuple(q) for q in now])
            continue
        if what[0] == 'edge':
            a = what[1]
            for q in (now[a], now[a - 1]):
                for i in (E[a], E[a - 1], E[(a + 1) % k]):
                    note(i, q, t)
            E2 = E[:a] + E[a + 1 :]
            V2 = now[:a] + now[a + 1 :]
            if len(E2) >= 3:
                V2[(a - 1) % len(E2)] = now[a - 1]
                loops.append((E2, t, V2))
            else:
                for q in now:
                    for i in E:
                        note(i, q, t)
        else:
            _, a, b = what
            q = now[a]
            for i in (E[a], E[(a + 1) % k], E[b]):
                note(i, q, t)
            ring = lambda x, y: [(x + s) % k for s in range((y - x) % k + 1)]
            one, two = ring((a + 1) % k, b), ring(b, a)  # each of the two loops closes at the corner where it was cut
            for r in (one, two):
                loops.append(([E[x] for x in r], t, [now[x] for x in r[:-1]] + [q]))
    faces = []
    for i in range(n):
        a, b = p[i], p[(i + 1) % n]
        u0 = np.array(a) @ e[i]
        pts = {}
        for q in chains[i]:
            u = np.array(q[:2]) @ e[i] - u0
            pts[(round(u, 4), round(q[2], 4))] = q
        up = [pts[key] for key in sorted(pts, key=lambda s: (-s[0], s[1]))]
        up = [q for q in up if q[2] > 1e-6]
        # (of points at the same place along the edge those at the ends go up at the right and down at the left)
        ring3 = [(a[0], a[1], 0.0), (b[0], b[1], 0.0)] + up
        clean = [q for m, q in enumerate(ring3) if m == 0 or math.dist(q, ring3[m - 1]) > 1e-4]
        faces.append(clean if len(clean) >= 3 else [])
    return faces, rest


# --- openings

RIB = 0.2  # metres: slimmer ribs on a surface are left out (`seam`)


class Opening:
    """A window, door or niche in a wall: middle u and foot z (above sea) of the hole, width, height and its shape and dress.

    shape  'rect', 'arch' (round head), 'segment' (flat arch), 'pointed', 'round' (z is then its lowest point)
    depth  how deep the pane lies; glass: its material (None: an open hole, `dark` for louvres)
    frame  (width, proud) of the stone round it; sill (over the sides, proud, height); bars (across, up) of the sash
    lights a stone plate fills the hole, `plate` deep, pierced by these smaller openings (u and z in the wall, as the window's own):
           twin windows, tracery; `twin()` makes the usual ones
    head   None, 'cornice', 'pediment' or 'arched' over it, with `head_mat` as `frame_mat`"""

    def __init__(
        s,
        u,
        z,
        w,
        h,
        shape='rect',
        depth=0.25,
        glass='glass',
        frame=None,
        sill=None,
        bars=None,
        bar=0.09,
        head=None,
        rise=None,
        frame_mat=None,
        foot=False,
        bar_mat='window-frame',
        tone=None,
        lights=None,
        plate=None,
    ):
        s.u, s.z, s.w, s.h, s.shape, s.depth, s.glass, s.frame, s.sill, s.bars, s.bar, s.head = (
            u,
            z,
            w,
            h,
            shape,
            depth,
            glass,
            frame,
            sill,
            bars,
            bar,
            head,
        )
        s.rise, s.frame_mat, s.foot, s.bar_mat, s.tone, s.lights, s.plate = (
            rise,
            frame_mat,
            foot,
            bar_mat,
            tone,
            lights,
            plate,
        )

    def outline(s, grow=0.0, n=None, drop=None):
        """Counter-clockwise in (u, z), first along the foot. n: pieces of a round head, as many as its size needs."""
        n = n or (4 if s.w < 1.1 else 5 if s.w < 1.4 else 6 if s.w < 1.7 else 8 if s.w < 3 else 12 if s.w < 8 else 20)
        w, h = s.w / 2 + grow, s.h + grow
        z0 = s.z - (grow if drop is None else drop)
        top = s.z + h
        u = s.u
        if s.shape == 'round':
            r = s.w / 2 + grow
            return circle(u, s.z + s.w / 2, r, n * 2, -math.pi / 2 + math.pi / (2 * n))
        base = [(u - w, z0), (u + w, z0)]
        if s.shape == 'rect':
            return base + [(u + w, top), (u - w, top)]
        if s.shape == 'arch':
            c = top - w
            return base + [(u + w * math.cos(math.pi * i / n), c + w * math.sin(math.pi * i / n)) for i in range(n + 1)]
        rise = (s.rise or s.w * (0.15 if s.shape == 'segment' else 0.9)) + (grow * 0.3 if s.shape == 'pointed' else 0)
        c = top - rise
        if s.shape == 'segment':
            r = (w * w + rise * rise) / (2 * rise)
            a0 = math.asin(min(1, w / r))
            m = max(3, n // 2)
            return base + [
                (u + r * math.sin(a0 - 2 * a0 * i / m), c - (r - rise) + r * math.cos(a0 - 2 * a0 * i / m))
                for i in range(m + 1)
            ]
        r = (w * w + rise * rise) / (2 * w)
        a1 = math.asin(min(1, rise / r)) if rise <= r else math.pi - math.asin(rise / r)
        m = max(2, n // 2)
        right = [(u + w - r + r * math.cos(a1 * i / m), c + r * math.sin(a1 * i / m)) for i in range(m + 1)]
        return base + right + [(2 * u - x, z) for x, z in right[-2::-1]]


def twin(u, z, w, h, light, lh, gap=None, shape='arch', eye=0.0, eye_z=None, n=2, **k):
    """n lights (each `light` wide, `lh` high, round-headed) under one arch w × h, perhaps with a round eye above them."""
    g = gap if gap is not None else (w - n * light) / (n + 1)
    s = light + g
    q = [Opening(u + s * (i - (n - 1) / 2), z, light, lh, 'arch') for i in range(n)]
    if eye:
        q.append(Opening(u, (eye_z if eye_z is not None else z + lh + 0.1), eye, eye, 'round'))
    return Opening(u, z, w, h, shape, lights=q, **k)


# --- the builder


class Builder:
    def __init__(b, lod=0, seed=7):
        b.lod, b.parts, b.M, b.tone, b.names, b.random = lod, [], np.eye(4), 0, [], random.Random(seed)

    def pick(b, near, middle=None, far=None):
        return (near, middle, far)[b.lod]

    # -- frames and names

    @contextmanager
    def at(b, x=0.0, y=0.0, z=0.0, turn=0.0, mirror=False, scale=1.0):
        """Everything inside is built round (x, y, z), turned by `turn` degrees counter-clockwise; mirror flips x before."""
        c, s = math.cos(math.radians(turn)), math.sin(math.radians(turn))
        k = np.broadcast_to(np.asarray(scale, float), (3,))
        f = -1 if mirror else 1
        m = np.array([[c * k[0] * f, -s * k[1], 0, x], [s * k[0] * f, c * k[1], 0, y], [0, 0, k[2], z], [0, 0, 0, 1.0]])
        old, b.M = b.M, b.M @ m
        try:
            yield b
        finally:
            b.M = old

    @contextmanager
    def part(b, name, tone=None):
        """Names what is built inside (for the checks) and may shift its brightness (tone −100 … 100)."""
        b.names.append(name)
        old = b.tone
        if tone is not None:
            b.tone = tone
        try:
            yield b
        finally:
            b.names.pop()
            b.tone = old

    # -- surfaces

    def add(b, v, f, mat, crease=0.0, tone=None):
        """Triangles f over points v, counter-clockwise seen from outside. Edges flatter than `crease` degrees are shaded round."""
        v, f = np.asarray(v, float).reshape(-1, 3), np.asarray(f, int).reshape(-1, 3)
        if not len(f):
            return
        v = v @ b.M[:3, :3].T + b.M[:3, 3]
        if np.linalg.det(b.M[:3, :3]) < 0:
            f = f[:, ::-1]
        t = v[f]
        keep = np.linalg.norm(np.cross(t[:, 1] - t[:, 0], t[:, 2] - t[:, 0]), axis=1) > 1e-7
        b.parts.append((v, f[keep], INDEX[mat], crease, int(b.tone if tone is None else tone), '/'.join(b.names)))

    def face(b, pts, mat, holes=(), tone=None):
        """A flat polygon in space (counter-clockwise from outside), with holes."""
        rings = [np.asarray(r, float) for r in [pts, *holes]]
        allp = np.concatenate(rings)
        p = rings[0]
        nrm = np.cross(p, np.roll(p, -1, 0)).sum(0)
        l = np.linalg.norm(nrm)
        if l < 1e-9:
            return
        nrm /= l
        a = np.array([0, 0, 1.0]) if abs(nrm[2]) < 0.9 else np.array([1.0, 0, 0])
        x = np.cross(a, nrm)
        x /= np.linalg.norm(x)
        y = np.cross(nrm, x)
        q = np.stack([allp @ x, allp @ y], 1)
        f = (
            earcut.triangulate_float64(q, np.cumsum([len(r) for r in rings]).astype(np.uint32))
            .reshape(-1, 3)
            .astype(int)
        )
        t = q[f]
        d1, d2 = t[:, 1] - t[:, 0], t[:, 2] - t[:, 0]
        flip = d1[:, 0] * d2[:, 1] - d1[:, 1] * d2[:, 0] < 0
        f[flip] = f[flip][:, ::-1]
        b.add(allp, f, mat, tone=tone)

    def flat(b, poly, z, mat, up=True, tone=None):
        """A level face; poly may be a list of points or a shapely (multi)polygon with holes."""
        for g in (
            poly.geoms if isinstance(poly, MultiPolygon) else [poly if isinstance(poly, Polygon) else Polygon(poly)]
        ):
            if g.is_empty:
                continue
            g = orient(g)
            rings = [[(x, y, z) for x, y in list(r.coords)[:-1]] for r in [g.exterior, *g.interiors]]
            if not up:
                rings = [r[::-1] for r in rings]
            b.face(rings[0], mat, rings[1:], tone)

    def rings(b, rings, mat, crease=0.0, closed=True, cap0=None, cap1=None, tone=None):
        """Skin over rings of equally many points, from bottom to top (counter-clockwise from above, seen from outside)."""
        R = np.asarray(rings, float)
        m, n = R.shape[:2]
        k = n if closed else n - 1
        f = []
        for i in range(m - 1):
            for j in range(k):
                a, c = i * n + j, i * n + (j + 1) % n
                f += [(a, c, c + n), (a, c + n, a + n)]
        b.add(R.reshape(-1, 3), f, mat, crease, tone)
        if cap0:
            b.face(R[0][::-1], cap0, tone=tone)
        if cap1:
            b.face(R[-1], cap1, tone=tone)

    # -- solids

    def prism(b, poly, z0, z1, mat, top=None, bottom=None, tone=None):
        """A footprint pulled up from z0 to z1. top=False leaves it open; bottom=True closes it."""
        for g in (
            poly.geoms if isinstance(poly, MultiPolygon) else [poly if isinstance(poly, Polygon) else Polygon(poly)]
        ):
            if g.is_empty:
                continue
            g = orient(g)
            for r in [g.exterior, *g.interiors]:
                p = list(r.coords)[:-1]
                for i in range(len(p)):
                    a, c = p[i], p[(i + 1) % len(p)]
                    b.add([(*a, z0), (*c, z0), (*c, z1), (*a, z1)], [(0, 1, 2), (0, 2, 3)], mat, tone=tone)
            if top is not False:
                b.flat(g, z1, mat if top in (None, True) else top, tone=tone)
            if bottom:
                b.flat(g, z0, mat if bottom is True else bottom, up=False, tone=tone)

    def box(b, x0, y0, z0, x1, y1, z1, mat, top=None, bottom=None, tone=None):
        b.prism(rect(x0, y0, x1, y1), z0, z1, mat, top, bottom, tone)

    def loft(b, poly, levels, mat, crease=0.0, cap=None, bottom=None, tone=None):
        """The footprint carried through levels [(inset, z)] (inset < 0 stands out): curved mansards, cloister domes, battered walls."""
        p = ccw(poly)
        lv = levels if b.lod == 0 else simplify(levels, b.pick(0, 0.12, 0.5))
        b.rings(
            [[(x, y, z) for x, y in (offset(p, -d) if abs(d) > 1e-9 else p)] for d, z in lv],
            mat,
            crease,
            cap1=(mat if cap is True else cap),
            cap0=(mat if bottom is True else bottom),
            tone=tone,
        )

    def morph(b, polys, mat, crease=0.0, cap=None, bottom=None, tone=None):
        """Between different footprints of equally many points: [(poly, z), …], e.g. a square tower into its octagon (repeat points)."""
        b.rings(
            [[(x, y, z) for x, y in p] for p, z in polys],
            mat,
            crease,
            cap1=(mat if cap is True else cap),
            cap0=(mat if bottom is True else bottom),
            tone=tone,
        )

    def lathe(b, x, y, profile, mat, n=32, crease=50.0, phase=None, start=0.0, turn=360.0, tone=None):
        """A profile [(radius, z)] from bottom to top turned round (x, y): domes, columns, urns. n sides at full detail."""
        n = n if b.lod == 0 else max(8 if n >= 24 else 6 if n >= 12 else 4, n // b.pick(1, 2, 4))
        pr = profile if b.lod == 0 else simplify(profile, b.pick(0, 0.1, 0.4))
        full = abs(turn) >= 359.9
        k = n if full else max(2, int(round(n * turn / 360)))
        ph = math.radians(start) if phase is None else phase
        ang = [ph + math.radians(turn) * i / k for i in range(k if full else k + 1)]
        v, f, m = [], [], len(ang)
        idx = []
        for r, z in pr:
            if r < 1e-6:
                idx.append([len(v)] * m)
                v.append((x, y, z))
            else:
                idx.append(list(range(len(v), len(v) + m)))
                v += [(x + r * math.cos(a), y + r * math.sin(a), z) for a in ang]
        for i in range(len(pr) - 1):
            for j in range(m if full else m - 1):
                a, c, d, g = idx[i][j], idx[i][(j + 1) % m], idx[i + 1][(j + 1) % m], idx[i + 1][j]
                if a != c:
                    f.append((a, c, d))
                if d != g:
                    f.append((a, d, g))
        b.add(v, f, mat, crease, tone)

    def ball(b, x, y, z, r, mat, n=12):
        m = b.pick(3 if r < 0.35 else 5, 3, 2)
        b.lathe(
            x, y, [(r * math.sin(math.pi * i / m), z - r * math.cos(math.pi * i / m)) for i in range(m + 1)], mat, n, 90
        )

    def beam(b, p, q, w, h, mat, up=(0, 0, 1), caps=True):
        """A bar of cross-section w × h from p to q in space (rafters, cables, braces, hands of clocks)."""
        p, q = np.asarray(p, float), np.asarray(q, float)
        d = q - p
        l = np.linalg.norm(d)
        if l < 1e-6:
            return
        d /= l
        up = np.asarray(up, float)
        s = np.cross(d, up)
        if np.linalg.norm(s) < 1e-4:
            s = np.cross(d, (1.0, 0, 0))
        s /= np.linalg.norm(s)
        t = np.cross(s, d)
        c = [(-1, -1), (1, -1), (1, 1), (-1, 1)]
        v = [o + s * (a * w / 2) + t * (k * h / 2) for o in (p, q) for a, k in c]
        f = [(0, 5, 1), (0, 4, 5), (1, 6, 2), (1, 5, 6), (2, 7, 3), (2, 6, 7), (3, 4, 0), (3, 7, 4)] + (
            [(0, 1, 2), (0, 2, 3), (4, 6, 5), (4, 7, 6)] if caps else []
        )
        b.add(v, f, mat)

    def seam(b, pts, w, h, mat, out, tone=None, sink=0.02):
        """A low rib on a surface, along points on it: the edges of a dome, the ridge of a roof (a third of a beam's triangles). out(p): away from
        the surface; sink: how far its sides reach into it (more along an edge). What is slimmer than RIB is a seam between sheets: it would only
        be seen as a drawn line, so it is left out."""
        if w < RIB:
            return
        P = [np.asarray(p, float) for p in pts]
        R = []
        for i, p in enumerate(P):
            d = P[min(i + 1, len(P) - 1)] - P[max(i - 1, 0)]
            o = np.asarray(out(p), float)
            o /= np.linalg.norm(o)
            s = np.cross(d, o)
            s /= max(1e-9, np.linalg.norm(s))
            R.append((p + s * w / 2 - o * sink, p + o * h, p - s * w / 2 - o * sink))
        for q, r in zip(R, R[1:]):
            b.add([*q, *r], [(0, 4, 1), (0, 3, 4), (1, 5, 2), (1, 4, 5)], mat, tone=tone)

    def tube(b, pts, r, mat, n=8, crease=60):
        """A round bar along points in space (cables, arches, railings)."""
        P = np.asarray(pts, float)
        n = n if b.lod == 0 else 4 if b.lod == 1 else 3
        R = []
        up = np.array([0, 0, 1.0])
        for i in range(len(P)):
            d = P[min(i + 1, len(P) - 1)] - P[max(i - 1, 0)]
            d /= np.linalg.norm(d)
            s = np.cross(d, up)
            s = np.cross(d, (1.0, 0, 0)) if np.linalg.norm(s) < 1e-3 else s
            s /= np.linalg.norm(s)
            t = np.cross(s, d)
            R.append(
                [
                    P[i] + (r if np.isscalar(r) else r[i]) * (math.cos(TAU * j / n) * s + math.sin(TAU * j / n) * t)
                    for j in range(n)
                ]
            )
        b.rings([q[::-1] for q in R], mat, crease, cap0=mat if b.lod == 0 else None, cap1=mat if b.lod == 0 else None)

    def hull(b, pts, mat, crease=0.0, tone=None):
        """The convex body round some points: whatever has no other name (wings, flags, crests, rocks, little hipped roofs)."""
        from scipy.spatial import ConvexHull

        p = np.asarray(pts, float)
        h = ConvexHull(p, qhull_options='QJ' if len(p) < 5 else 'Qt')
        c = p[h.vertices].mean(0)
        f = h.simplices.copy()
        t = p[f]
        out = (np.cross(t[:, 1] - t[:, 0], t[:, 2] - t[:, 0]) * (t.mean(1) - c)).sum(1)
        f[out < 0] = f[out < 0][:, ::-1]
        b.add(p, f, mat, crease, tone)

    def raking(b, x0, z0, x1, z1, y, out, h, mat, back=0.1, tone=None):
        """A straight slab between two points of a front that looks to −y at depth y: raking cornices. `out` proud, h thick below."""
        b.hull(
            [(x, yy, z - k) for x, z in ((x0, z0), (x1, z1)) for yy in (y - out, y + back) for k in (0, h)],
            mat,
            tone=tone,
        )

    # -- mouldings

    def sweep(b, path, profile, mat, closed=True, least=0.0, tone=None):
        """A profile [(out, z)] from bottom to top drawn along a footprint: cornices, string courses, plinths, eaves.
        It has no back: its first and last point should lie in or behind the wall (out ≤ 0). `least`: at lod 1 (2) it is only a strip that
        closes the wall behind it if it stands out less than that (three times that); where a wall is there anyway, the strip goes as hidden."""
        if b.lod and max(o for o, _ in profile) < (least or 0.25) * b.pick(1, 1, 3):
            (o0, z0), (o1, z1) = profile[0], profile[-1]
            flush = lambda o: o if o < -0.1 else -0.02
            profile = [(flush(o0), z0), (flush(o1), z1)]
        p = ccw(path) if closed else [tuple(q[:2]) for q in path]
        pr = profile if b.lod == 0 else simplify(profile, b.pick(0, 0.15, 0.4))
        R = [[(x, y, z) for x, y in offset(p, o, closed)] for o, z in pr]
        b.rings(R, mat, closed=closed, tone=tone)
        if not closed and b.lod < 2 and len(R) > 2:
            for k, flip in ((0, False), (-1, True)):
                ring = [r[k] for r in R]
                b.face(ring[::-1] if flip else ring, mat, tone=tone)

    def cornice(b, path, z, out, h, mat, closed=True, dentils=0.0, tone=None):
        """A classical main cornice whose top is at z: bed moulding, overhanging slab, sima. dentils: their spacing in metres."""
        b.sweep(
            path,
            [
                (-0.05, z - h),
                (out * 0.12, z - h),
                (out * 0.12, z - h * 0.72),
                (out * 0.38, z - h * 0.55),
                (out * 0.82, z - h * 0.5),
                (out * 0.82, z - h * 0.24),
                (out, z - h * 0.06),
                (out, z),
                (-0.05, z + 0.04),
            ],
            mat,
            closed,
            tone=tone,
        )
        if dentils and b.lod == 0:
            p = ccw(path) if closed else path
            n = len(p)
            for i in range(n if closed else n - 1):
                a, c = np.array(p[i][:2]), np.array(p[(i + 1) % n][:2])
                l = np.linalg.norm(c - a)
                if l < dentils * 2:
                    continue
                u = (c - a) / l
                o = np.array([u[1], -u[0]])
                k = int(l / dentils)
                s = l / k
                w = s * 0.5
                d0, d1 = out * 0.1, out * 0.68
                zt, zb = z - h * 0.52, z - h * 0.72
                for j in range(k):
                    m = a + u * (s * (j + 0.5))
                    q = [m - u * w / 2, m + u * w / 2]
                    f = [(*(q[0] + o * d1), zb), (*(q[1] + o * d1), zb), (*(q[1] + o * d1), zt), (*(q[0] + o * d1), zt)]
                    k0, k1 = (*(q[0] + o * d0), zb), (*(q[1] + o * d0), zb)
                    b.add(
                        [*f, k0, k1, (*(q[0] + o * d0), zt), (*(q[1] + o * d0), zt)],
                        [(0, 1, 2), (0, 2, 3), (4, 0, 3), (4, 3, 6), (1, 5, 7), (1, 7, 2), (4, 5, 1), (4, 1, 0)],
                        mat,
                        tone=tone,
                    )

    def band(b, path, z0, z1, out, mat, closed=True, tone=None):
        """A plain string course or plinth."""
        b.sweep(path, [(-0.05, z0), (out, z0), (out, z1), (-0.05, z1 + out * 0.2)], mat, closed, tone=tone)

    # -- walls

    def wall(b, a, c, z0, z1, mat, openings=(), gable=None, tone=None):
        """A wall from a to c (outside on the right) with openings. gable: more points (u, z) over its top, from right to left."""
        P, l = b.on_wall(a, c)
        b._wall(P, l, z0, z1, mat, openings, gable, tone)

    def bow(b, x, y, r, a0, a1, z0, z1, mat, openings=(), step=1.6, tone=None):
        """A wall bent round (x, y) from angle a0 to a1 (degrees counter-clockwise from east; a1 > a0, outside outwards). Openings
        have their u in metres along the arc from a0. Returns its P(u, z, out), for blocks and columns on it (`_block(P, …)`)."""
        P, l = b.on_bow(x, y, r, a0, a1)
        st = step * b.pick(1, 2, 3)
        b._wall(b._chords(P, l, int(math.ceil(l / st))), l, z0, z1, mat, openings, None, tone, st)
        return P

    def on_bow(b, x, y, r, a0, a1):
        def P(s, z, d=0.0):
            t = math.radians(a0) + s / r
            return (x + (r + d) * math.cos(t), y + (r + d) * math.sin(t), z)

        return P, r * math.radians(a1 - a0)

    def _chords(b, P, l, k):
        """The same P with k flat strips instead of the bend: all corners of a strip in one plane, so that its shade is one calm gradient."""

        def flat(s, z, d=0.0):
            i = min(k - 1, max(0, int(s * k / l + 1e-9)))
            f = s * k / l - i
            return tuple(p + (q - p) * f for p, q in zip(P(l * i / k, z, d), P(l * (i + 1) / k, z, d)))

        return flat

    def _wall(b, P, l, z0, z1, mat, openings=(), gable=None, tone=None, strips=None):
        ring = [(0, z0), (l, z0), (l, z1), *(gable or []), (0, z1)]
        ops = [q for q in openings if q is not None]
        dark = 0

        def put(g, m, d=0.0, t=None):  # (a bent wall is cut into upright strips first)
            if strips and g.bounds[2] - g.bounds[0] > strips * 1.01:
                k = int(math.ceil(l / strips))
                g = (
                    unary_union([])
                    if g.is_empty
                    else MultiPolygon(
                        [
                            p
                            for i in range(k)
                            for p in (
                                lambda q: [
                                    e
                                    for e in (q.geoms if hasattr(q, 'geoms') else [q])
                                    if e.geom_type == 'Polygon' and e.area > 1e-6
                                ]
                            )(g.intersection(sbox(l * i / k, -1e4, l * (i + 1) / k, 1e5)))
                        ]
                    )
                )
            for p in g.geoms if hasattr(g, 'geoms') else [g]:
                if p.is_empty or p.geom_type != 'Polygon':
                    continue
                p = orient(p)
                b.face(
                    [P(s, z, d) for s, z in list(p.exterior.coords)[:-1]],
                    m,
                    [[P(s, z, d) for s, z in list(r.coords)[:-1]] for r in p.interiors],
                    t,
                )

        if b.lod == 2 and ops:  # (from far a wall is as dark as its windows make it)
            dark = -int(55 * min(0.6, sum(q.w * q.h for q in ops if q.glass) / Polygon(ring).area))
        if b.lod == 2 or not ops:
            put(Polygon(ring), mat, 0, (b.tone if tone is None else tone) + dark)
            return
        if b.lod == 1:
            put(Polygon(ring), mat, 0, tone)
            for q in ops:
                for p in q.lights or [q]:
                    if q.glass and p.w * p.h > 0.5:
                        b.face(
                            [P(s, z, 0.07 + (p.w * p.w / 200 if strips else 0)) for s, z in p.outline(n=4)],
                            q.glass,
                            tone=b._pane(q),
                        )
            return
        put(Polygon(ring).difference(unary_union([Polygon(q.outline()) for q in ops])), mat, 0, tone)
        for q in ops:

            def in_one(s, z, d=0.0, u=q.u, w=q.w):
                f = (s - u) / w + 0.5
                return (
                    tuple(p + (e - p) * f for p, e in zip(P(u - w / 2, z, d), P(u + w / 2, z, d)))
                    if d < 0
                    else P(s, z, d)
                )  # (panes are flat)

            b._opening(q, in_one if strips else P, mat, z0, tone)

    def _pane(b, q):
        return q.tone if q.tone is not None else b.random.choice((-5, -2, 0, 0, 2, 4))

    def _opening(b, q, P, mat, z0, tone):
        out = q.outline()
        n = len(out)
        fm = q.frame_mat or mat
        pw, proud = q.frame or (0, 0)
        foot = q.foot or q.z <= z0 + 0.02
        at_foot = lambda i: q.shape != 'round' and i == 0
        for i in range(n):  # the reveals, seen from inside the hole
            if at_foot(i) and foot and q.glass is None:
                continue
            if q.depth <= 0 and not proud:
                continue
            (s, z), (s2, z2) = out[i], out[(i + 1) % n]
            p = 0 if at_foot(i) and not (q.frame and not foot) else proud
            b.add(
                [P(s, z, p), P(s, z, -q.depth), P(s2, z2, -q.depth), P(s2, z2, p)],
                [(0, 2, 1), (0, 3, 2)],
                fm if pw else mat,
                tone=tone,
            )
        if q.glass:
            b.face([P(s, z, -q.depth) for s, z in out], q.glass, tone=b._pane(q))
        if q.lights:
            d = -(q.plate if q.plate is not None else q.depth * 0.45)
            g = Polygon(out).difference(unary_union([Polygon(p.outline()) for p in q.lights]))
            for k in g.geoms if hasattr(g, 'geoms') else [g]:
                if k.geom_type == 'Polygon' and k.area > 1e-4:
                    k = orient(k)
                    b.face(
                        [P(s, z, d) for s, z in list(k.exterior.coords)[:-1]],
                        fm,
                        [[P(s, z, d) for s, z in list(r.coords)[:-1]] for r in k.interiors],
                        tone,
                    )
            for p in q.lights:
                o = p.outline()
                for i in range(len(o)):
                    if i or p.shape == 'round':
                        (s, z), (s2, z2) = o[i], o[(i + 1) % len(o)]
                        b.add(
                            [P(s, z, d), P(s, z, -q.depth), P(s2, z2, -q.depth), P(s2, z2, d)],
                            [(0, 2, 1), (0, 3, 2)],
                            fm,
                            tone=tone,
                        )
        if q.bars and q.glass and q.shape != 'round':
            nx, ny = q.bars
            w = q.bar
            d = -q.depth + 0.04
            u0, u1, zb, zt = q.u - q.w / 2, q.u + q.w / 2, q.z, q.z + q.h
            inside = Polygon(out)
            strips = [
                sbox(q.u - q.w / 2 + q.w * i / nx - w / 2, zb, q.u - q.w / 2 + q.w * i / nx + w / 2, zt)
                for i in range(1, nx)
            ]
            strips += [
                sbox(u0, z - w / 2, u1, z + w / 2)
                for z in (
                    [zb + q.h * f for f in ny]
                    if isinstance(ny, (list, tuple))
                    else [zb + q.h * i / ny for i in range(1, ny)]
                )
            ]
            g = unary_union(strips).intersection(inside) if strips else None
            for k in [] if g is None or g.is_empty else g.geoms if hasattr(g, 'geoms') else [g]:
                if k.geom_type == 'Polygon':
                    k = orient(k)
                    b.face(
                        [P(s, z, d) for s, z in list(k.exterior.coords)[:-1]],
                        q.bar_mat,
                        [[P(s, z, d) for s, z in list(r.coords)[:-1]] for r in k.interiors],
                    )
        if pw:
            o2 = q.outline(pw, drop=0 if foot or q.sill else pw)
            ring = orient(Polygon(o2).difference(Polygon(out)))
            for g in ring.geoms if hasattr(ring, 'geoms') else [ring]:
                if g.is_empty or g.geom_type != 'Polygon':
                    continue
                g = orient(g)
                b.face(
                    [P(s, z, proud) for s, z in list(g.exterior.coords)[:-1]],
                    fm,
                    [[P(s, z, proud) for s, z in list(r.coords)[:-1]] for r in g.interiors],
                    tone,
                )
            for i in range(n):
                if at_foot(i) and (foot or q.sill):
                    continue
                (s, z), (s2, z2) = o2[i], o2[(i + 1) % n]
                b.add(
                    [P(s, z, 0), P(s2, z2, 0), P(s2, z2, proud), P(s, z, proud)], [(0, 1, 2), (0, 2, 3)], fm, tone=tone
                )
        if q.sill:
            over, d, h = q.sill
            w = q.w / 2 + over
            b._block(P, q.u - w, q.u + w, q.z - h, q.z, d, fm, tone)
        if q.head:
            w = q.w / 2 + pw + 0.18
            z = q.z + q.h + pw + 0.12
            d = proud + 0.28
            h = 0.26
            b._block(P, q.u - w, q.u + w, z, z + h, d, fm, tone)
            if q.head in ('pediment', 'arched'):
                r = q.w * (0.26 if q.head == 'pediment' else 0.22) + 0.1
                m = 1 if q.head == 'pediment' else 3
                arc = [
                    (q.u + w * math.cos(math.pi * i / (2 * m)), z + h + r * math.sin(math.pi * i / (2 * m)))
                    for i in range(2 * m + 1)
                ]
                b.face([P(s, zz, d - 0.03) for s, zz in arc], fm, tone=tone)
                for i in range(2 * m):
                    (s, zz), (s2, z2) = arc[i], arc[i + 1]
                    b.add(
                        [P(s, zz, 0), P(s2, z2, 0), P(s2, z2, d - 0.03), P(s, zz, d - 0.03)],
                        [(0, 1, 2), (0, 2, 3)],
                        fm,
                        tone=tone,
                    )

    def _block(b, P, s0, s1, z0, z1, d, mat, tone=None, back=0.0):
        v = [
            P(s0, z0, d),
            P(s1, z0, d),
            P(s1, z1, d),
            P(s0, z1, d),
            P(s0, z0, back),
            P(s1, z0, back),
            P(s1, z1, back),
            P(s0, z1, back),
        ]
        b.add(
            v,
            [
                (0, 1, 2),
                (0, 2, 3),
                (4, 0, 3),
                (4, 3, 7),
                (1, 5, 6),
                (1, 6, 2),
                (3, 2, 6),
                (3, 6, 7),
                (4, 5, 1),
                (4, 1, 0),
            ],
            mat,
            tone=tone,
        )

    def on_wall(b, a, c):
        """P(u, z, out): points on the wall from a to c, and its length."""
        a, c = np.array(a[:2], float), np.array(c[:2], float)
        l = float(np.linalg.norm(c - a))
        u = (c - a) / l
        o = np.array([u[1], -u[0]])
        return (lambda s, z, d=0.0: (*(a + u * s + o * d), z)), l

    def block(b, a, c, s0, s1, z0, z1, out, mat, tone=None):
        """A slab on a wall, `out` proud of it: lesenes, panels, balcony slabs, keystones."""
        P, _ = b.on_wall(a, c)
        b._block(P, s0, s1, z0, z1, out, mat, tone)

    def pilaster(b, a, c, u, w, z0, z1, out, mat, order='plain', tone=None):
        """A pilaster at u on the wall a→c with base and capital."""
        if b.lod == 2:
            return
        P, _ = b.on_wall(a, c)
        b._block(P, u - w / 2, u + w / 2, z0, z1, out, mat, tone)
        if b.lod == 0:
            b._block(P, u - w * 0.6, u + w * 0.6, z0, z0 + w * 0.45, out + w * 0.1, mat, tone)
            hc = w * (1.0 if order == 'corinthian' else 0.45)
            if order == 'corinthian':
                v = [
                    P(u - w / 2, z1 - hc, out + 0.01),
                    P(u + w / 2, z1 - hc, out + 0.01),
                    P(u + w * 0.68, z1 - w * 0.14, out + w * 0.2),
                    P(u - w * 0.68, z1 - w * 0.14, out + w * 0.2),
                    P(u - w / 2, z1 - hc, 0),
                    P(u + w / 2, z1 - hc, 0),
                    P(u + w * 0.68, z1 - w * 0.14, 0),
                    P(u - w * 0.68, z1 - w * 0.14, 0),
                ]
                b.add(v, [(0, 1, 2), (0, 2, 3), (4, 0, 3), (4, 3, 7), (1, 5, 6), (1, 6, 2)], mat, tone=tone)
                b._block(P, u - w * 0.72, u + w * 0.72, z1 - w * 0.14, z1, out + w * 0.24, mat, tone)
            else:
                b._block(P, u - w * 0.6, u + w * 0.6, z1 - hc, z1, out + w * 0.12, mat, tone)

    # -- columns, balustrades, stairs

    def column(b, x, y, z0, z1, r, mat, order='ionic', n=16, tone=None):
        """A column with base, swelling shaft and capital; r at the foot of the shaft. order: 'doric', 'ionic', 'corinthian', 'plain'."""
        if b.lod == 2:
            b.rings(
                [[(x + r * i, y + r * j, z) for i, j in ((-1, 0), (0, -1), (1, 0), (0, 1))] for z in (z0, z1)],
                mat,
                tone=tone,
            )
            return
        hc = {'corinthian': 2.2, 'ionic': 0.95, 'doric': 0.7, 'plain': 0}[order] * r
        hb = 0 if order == 'plain' else 0.9 * r
        zs, zt = z0 + hb, z1 - hc
        shaft = [(r, zs), (r * 0.985, zs + (zt - zs) / 3), (r * 0.85, zt)]
        if b.lod == 1:
            b.lathe(
                x,
                y,
                [(0, z0), (r * 1.08, z0), (r * 0.86, zt), (r * 1.25, z1), (0, z1)],
                mat,
                14 if r > 0.6 else 12,
                50,
                tone=tone,
            )
            return
        if r < 0.3:  # (a slim one: base, shaft and capital in one piece)
            b.lathe(
                x,
                y,
                [
                    (r * 1.3, z0),
                    (r * 1.3, z0 + r * 0.5),
                    (r, z0 + r * 0.9),
                    (r * 0.86, z1 - hc),
                    (r * 1.3, z1 - hc * 0.45),
                    (r * 1.3, z1),
                    (0, z1),
                ],
                mat,
                min(n, 10),
                40,
                tone=tone,
            )
            return
        if hb:
            b.box(x - r * 1.35, y - r * 1.35, z0, x + r * 1.35, y + r * 1.35, z0 + r * 0.35, mat, tone=tone)
            b.lathe(x, y, [(r * 1.32, z0 + r * 0.35), (r * 1.32, z0 + r * 0.6), (r, zs)], mat, n, 50, tone=tone)
        b.lathe(x, y, shaft, mat, n, 50, tone=tone)
        if order == 'corinthian':
            b.lathe(
                x,
                y,
                [
                    (r * 0.85, zt),
                    (r * 0.98, zt + 0.1 * hc),
                    (r * 0.95, zt + hc * 0.45),
                    (r * 1.12, zt + hc * 0.5),
                    (r * 1.0, zt + hc * 0.6),
                    (r * 1.3, z1 - r * 0.25),
                ],
                mat,
                12,
                30,
                tone=tone,
            )
        elif order == 'ionic':
            b.lathe(x, y, [(r * 0.85, zt), (r * 1.1, zt + hc * 0.35), (r * 1.1, zt + hc * 0.5)], mat, n, 30, tone=tone)
            for s in (-1, 1) if r > 0.3 else ():
                b.box(
                    x + s * r * 0.95 - r * 0.32,
                    y - r * 0.95,
                    zt + hc * 0.08,
                    x + s * r * 0.95 + r * 0.32,
                    y + r * 0.95,
                    z1 - r * 0.24,
                    mat,
                    bottom=True,
                    tone=tone,
                )
        elif order == 'doric':
            b.lathe(x, y, [(r * 0.85, zt), (r * 0.9, zt + hc * 0.3), (r * 1.2, z1 - r * 0.28)], mat, n, 30, tone=tone)
        if hc:
            b.box(x - r * 1.3, y - r * 1.3, z1 - r * 0.26, x + r * 1.3, y + r * 1.3, z1, mat, bottom=True, tone=tone)

    def balustrade(b, path, z, h, mat, closed=True, posts=2.8, w=0.32, gap=0.54, tone=None):
        """A stone balustrade standing on z along a path (its middle line): foot, balusters, rail and posts."""
        if b.lod == 2:
            return
        p = [tuple(q[:2]) for q in path]
        n = len(p)
        for i in range(n if closed else n - 1):
            a, c = np.array(p[i]), np.array(p[(i + 1) % n])
            l = np.linalg.norm(c - a)
            if l < 0.3:
                continue
            u = (c - a) / l
            o = np.array([u[1], -u[0]])
            P = lambda s, zz, d=0.0: (*(a + u * s + o * d), zz)
            if b.lod:
                b._bar(P, 0, l, z, z + h, w * 0.7, mat, tone)
                continue
            b._bar(P, 0, l, z, z + h * 0.16, w, mat, tone)
            b._bar(P, 0, l, z + h * 0.84, z + h, w, mat, tone)
            k = max(1, int(round(l / posts)))
            e = l / k
            for j in range(k + 1):
                b._bar(
                    P,
                    max(-w / 2, e * j - w * 0.6),
                    min(l + w / 2, e * j + w * 0.6),
                    z,
                    z + h * 1.03,
                    w * 1.1,
                    mat,
                    tone,
                )
            for j in range(k):
                m = int((e - w * 1.4) / gap)
                for t in range(m):
                    s = e * j + w * 0.7 + (e - w * 1.4) * (t + 0.5) / m
                    b._baluster(np.array(P(s, 0))[:2], u, o, z + h * 0.16, z + h * 0.84, 0.085, mat, tone)

    def _baluster(b, q, u, o, z0, z1, r, mat, tone):
        R = []
        for z, k in ((z0, 1.15), (z1, 0.65)):
            R.append([(*(q + (u * x + o * y) * r * k), z) for x, y in ((-1, 1), (-1, -1), (1, -1), (1, 1))][::-1])
        R = [x if Polygon([(p[0], p[1]) for p in x]).exterior.is_ccw else x[::-1] for x in R]
        b.rings(R, mat, tone=tone)

    def _bar(b, P, s0, s1, z0, z1, w, mat, tone=None):
        v = [P(s, z, d) for z in (z0, z1) for s, d in ((s0, w / 2), (s1, w / 2), (s1, -w / 2), (s0, -w / 2))]
        b.add(
            v,
            [
                (0, 1, 5),
                (0, 5, 4),
                (1, 2, 6),
                (1, 6, 5),
                (2, 3, 7),
                (2, 7, 6),
                (3, 0, 4),
                (3, 4, 7),
                (4, 5, 6),
                (4, 6, 7),
                (0, 2, 1),
                (0, 3, 2),
            ],
            mat,
            tone=tone,
        )

    def rail(b, path, z, h, mat='steel', closed=False, step=1.6, r=0.03):
        """A thin metal railing (near only)."""
        if b.lod:
            return
        p = list(path) + ([path[0]] if closed else [])
        for a, c in zip(p, p[1:]):
            za, zc = (a[2] if len(a) > 2 else z), (c[2] if len(c) > 2 else z)
            for f in (1.0, 0.5):
                b.beam((a[0], a[1], za + h * f), (c[0], c[1], zc + h * f), 2 * r, 2 * r, mat, caps=False)
            l = math.dist(a[:2], c[:2])
            k = max(1, int(l / step))
            for j in range(k):
                t = j / k
                x, y, zz = a[0] + (c[0] - a[0]) * t, a[1] + (c[1] - a[1]) * t, za + (zc - za) * t
                b.beam((x, y, zz), (x, y, zz + h), 2 * r, 2 * r, mat, caps=False)

    def stairs(b, a, c, z0, z1, run, mat, steps=None, tone=None):
        """Steps rising from z0, their top edge at z1 along a→c, coming out `run` metres to the right of it."""
        k = b.pick(steps or max(2, int(round((z1 - z0) / 0.16))), 4, 1)
        P, l = b.on_wall(a, c)
        f = z0 - 0.6
        for i in range(k):
            d = run * (1 - i / k) if k > 1 else run / 2
            z = z0 + (z1 - z0) * (i + 1) / k
            d1 = run * (1 - (i + 1) / k)
            zb = z0 + (z1 - z0) * i / k
            b.face([P(0, zb, d), P(l, zb, d), P(l, z, d), P(0, z, d)], mat, tone=tone)
            b.face([P(0, z, d), P(l, z, d), P(l, z, d1), P(0, z, d1)], mat, tone=tone)
            for s, w in ((0, 1), (l, 0)):
                q = [P(s, f, d), P(s, z, d), P(s, z, d1), P(s, f, d1)]
                b.face(q if w else q[::-1], mat, tone=tone)

    # -- roofs

    def roof(
        b, poly, z, pitch, mat, top=None, eaves=0.0, edge=0.0, gable=None, flat=None, thick=None, crease=0.0, tone=None
    ):
        """A roof over any footprint: hipped, or with gables where the pitch of an edge is 90 (one pitch, or one per edge from
        its first point on). The slopes start at height z over the footprint's edge; `eaves` brings them out (and down) beyond it, by `edge`
        thickness. top: cut off at that height above z (a mansard's lower part), closed with material `flat`.
        Returns the open polygons at the top."""
        p = [tuple(q[:2]) for q in (poly.exterior.coords[:-1] if isinstance(poly, Polygon) else poly)]
        w = Polygon(p).exterior.is_ccw
        n = len(p)
        ps = [pitch] * n if isinstance(pitch, (int, float)) else list(pitch)
        if not w:
            p = p[::-1]
            ps = [ps[(n - 2 - i) % n] for i in range(n)]
        drop = 0.0
        if eaves:
            slopes = [math.tan(math.radians(q)) for q in ps if q < 89.9]
            s = min(slopes)
            drop = eaves * s
            p = offset(p, [drop / math.tan(math.radians(q)) if q < 89.9 else eaves * 0.6 for q in ps])
        faces, rest = skeleton(p, ps, None if top is None else top + drop)
        z -= drop
        for q, f in zip(ps, faces):
            if len(f) >= 3:
                b.face([(x, y, z + h) for x, y, h in f], mat if q < 89.9 else (gable or mat), tone=tone)
        if eaves and edge:
            b.rings([[(x, y, z - edge) for x, y in p], [(x, y, z) for x, y in p]], mat, tone=tone)
        if eaves and b.lod < 2:
            b.flat(p, z - edge, mat, up=False, tone=tone)
        if flat:
            for r in rest:
                b.flat(r, z + drop + top, flat, tone=tone)
        return rest

    def pyramid(b, poly, z0, z1, mat, at=None, crease=0.0, tone=None):
        """A spire: the footprint drawn together in one point."""
        p = ccw(poly)
        x, y = at or np.mean(p, 0)
        n = len(p)
        b.add([(*q, z0) for q in p] + [(x, y, z1)], [(i, (i + 1) % n, n) for i in range(n)], mat, crease, tone)

    def dormer(
        b,
        x,
        y,
        face,
        z,
        w,
        h,
        back,
        wall='plaster',
        roof='tile',
        kind='gable',
        pitch=40,
        glass=True,
        frame=None,
        over=0.18,
        win=None,
        bars=(2, 2),
        cheek=None,
    ):
        """A dormer whose front stands at (x, y) looking to `face` degrees (0 north, 90 east …), foot at z; it runs `back` metres into the roof.
        kind: 'gable', 'hip', 'shed', 'flat', 'round' (arched), 'eye' (round window)."""
        if b.lod == 2 and w < 3:
            return
        with b.at(x, y, z, turn=180 - face):  # front looks to −y, u runs along +x
            a, c = (-w / 2, 0), (w / 2, 0)
            ww, wh = win or (w * 0.62, h * 0.72)
            t = math.tan(math.radians(pitch))
            k = cheek or wall
            op = (
                [
                    Opening(
                        w / 2, h * 0.12, ww, wh, 'arch' if kind == 'round' else 'rect', 0.12, 'glass', frame, bars=bars
                    )
                ]
                if glass
                else []
            )
            zt = h
            if kind in ('gable', 'hip'):
                g = [(w / 2, h + t * w / 2)] if kind == 'gable' else None
                b.wall(a, c, 0, h, wall, op, g)
            elif kind == 'round':
                b.wall(
                    a,
                    c,
                    0,
                    h,
                    wall,
                    op,
                    [
                        (w / 2 + w / 2 * math.cos(math.pi * i / 6), h + w * 0.3 * math.sin(math.pi * i / 6))
                        for i in range(1, 6)
                    ],
                )
            elif kind == 'eye':
                b.wall(
                    a,
                    c,
                    0,
                    h,
                    wall,
                    [Opening(w / 2, h * 0.3, w * 0.5, w * 0.5, 'round', 0.12, 'glass', frame)] if glass else [],
                )
            else:
                b.wall(a, c, 0, h, wall, op)
            for s in (-1, 1):
                q = [(s * w / 2, 0, 0), (s * w / 2, back, 0), (s * w / 2, back, h), (s * w / 2, 0, h)]
                b.face(q if s > 0 else q[::-1], k)
            o, f = over, over
            if kind == 'gable':
                e = w / 2 + o
                zr = h + t * w / 2 + 0.06
                ze = h - t * o + 0.06
                for s in (-1, 1):
                    q = [(s * e, -f, ze), (s * e, back, ze), (0, back, zr), (0, -f, zr)]
                    b.face(q if s > 0 else q[::-1], roof)
                if b.lod == 0:
                    for s in (-1, 1):
                        q = [(s * e, -f, ze - 0.14), (s * e, -f, ze), (0, -f, zr), (0, -f, zr - 0.14)]
                        b.face(q if s > 0 else q[::-1], roof, tone=-10)
                        q = [(s * e, -f, ze - 0.14), (0, -f, zr - 0.14), (0, 0, zr - 0.14), (s * e, 0, ze - 0.14)]
                        b.face(q if s > 0 else q[::-1], roof, tone=-10)
                    for s in (-1, 1):  # closed at the eaves too: their edge, and the underside back to the cheek
                        q = [(s * e, -f, ze - 0.14), (s * e, back, ze - 0.14), (s * e, back, ze), (s * e, -f, ze)]
                        b.face(q if s > 0 else q[::-1], roof, tone=-10)
                        q = [
                            (s * e, 0, ze - 0.14),
                            (s * w / 2, 0, h - 0.08),
                            (s * w / 2, back, h - 0.08),
                            (s * e, back, ze - 0.14),
                        ]
                        b.face(q if s > 0 else q[::-1], roof, tone=-10)
            elif kind == 'hip':
                b.roof(rect(-w / 2, 0, w / 2, back + w), h, pitch, roof, eaves=o, edge=0.1)
            elif kind == 'round':
                arc = [
                    (-(w / 2 + o) * math.cos(math.pi * i / 6), h + (w * 0.3 + o) * math.sin(math.pi * i / 6))
                    for i in range(7)
                ]
                for (x0, z0), (x1, z1) in zip(arc, arc[1:]):
                    b.face([(x0, -f, z0), (x1, -f, z1), (x1, back, z1), (x0, back, z0)], roof)
                b.face(
                    [(px, -f, pz) for px, pz in arc[::-1]]
                    + [
                        (px, -f, pz)
                        for px, pz in [
                            (-(w / 2) * math.cos(math.pi * i / 6), h + w * 0.3 * math.sin(math.pi * i / 6))
                            for i in range(7)
                        ]
                    ],
                    roof,
                )
            else:
                zb = h + (back * t if kind == 'shed' else 0)
                b.face(
                    [
                        (-w / 2 - o, -f, h + 0.05),
                        (w / 2 + o, -f, h + 0.05),
                        (w / 2 + o, back, zb + 0.05),
                        (-w / 2 - o, back, zb + 0.05),
                    ],
                    roof,
                )
                b.face(
                    [
                        (-w / 2 - o, -f, h - 0.1),
                        (w / 2 + o, -f, h - 0.1),
                        (w / 2 + o, -f, h + 0.05),
                        (-w / 2 - o, -f, h + 0.05),
                    ],
                    roof,
                )
                for s in (-1, 1):
                    q = [
                        (s * (w / 2 + o), -f, h - 0.1),
                        (s * (w / 2 + o), back, zb - 0.1),
                        (s * (w / 2 + o), back, zb + 0.05),
                        (s * (w / 2 + o), -f, h + 0.05),
                    ]
                    b.face(q if s > 0 else q[::-1], roof)

    def chimney(b, x, y, z0, z1, w, d, mat='plaster', turn=0.0, cap=True):
        if b.lod == 2:
            return
        with b.at(x, y, 0, turn):
            b.box(-w / 2, -d / 2, z0, w / 2, d / 2, z1, mat)
            if cap and b.lod == 0:
                b.box(-w / 2 - 0.08, -d / 2 - 0.08, z1 - 0.22, w / 2 + 0.08, d / 2 + 0.08, z1 + 0.05, mat, bottom=True)

    # -- modern fronts

    def curtain(
        b,
        a,
        c,
        z0,
        z1,
        floors,
        module,
        glass='glass-wall',
        slab='aluminium',
        band=0.9,
        proud=0.08,
        fin=0.0,
        fin_w=0.12,
        fin_mat=None,
        tone=None,
    ):
        """A curtain wall: glass, a spandrel band at every floor, and fins every `module` metres where they stand out 0.15 m or more
        (`fin`); flat mullions are drawn lines and left out. A front that is glass all over ('glass-wall') is one plain wall: no bands
        at its floors unless they stand out 0.25 m or more. Ribbons of windows between walls: glass='glass'."""
        P, l = b.on_wall(a, c)
        fh = (z1 - z0) / floors
        m = max(1, int(round(l / module)))
        if b.lod == 2:
            b.face([P(0, z0), P(l, z0), P(l, z1), P(0, z1)], glass, tone=12)
            return
        plain = glass == 'glass-wall' and proud < 0.25
        if b.lod == 0 and not plain:
            for i in range(floors):
                b.add(
                    [P(0, z0 + fh * i), P(l, z0 + fh * i), P(l, z0 + fh * (i + 1)), P(0, z0 + fh * (i + 1))],
                    [(0, 1, 2), (0, 2, 3)],
                    glass,
                )
        else:
            b.face([P(0, z0), P(l, z0), P(l, z1), P(0, z1)], glass)
        for i in range(floors + 1) if not plain else ():
            zb = max(z0, z0 + fh * i - band * 0.5)
            zt = min(z1, z0 + fh * i + band * 0.5)
            if b.lod == 0:
                b._block(P, 0, l, zb, zt, proud, slab, tone)
            else:
                b.face([P(0, zb, proud), P(l, zb, proud), P(l, zt, proud), P(0, zt, proud)], slab, tone=tone)
        if b.lod == 0 and fin >= 0.15:
            d = max(fin, proud + 0.03)
            for j in range(m + 1):
                s = min(max(l * j / m, fin_w / 2), l - fin_w / 2)
                b._fin(P, s, fin_w, z0, z1, d, fin_mat or slab, tone)

    def _fin(b, P, s, w, z0, z1, d, mat, tone):
        v = [
            P(s - w / 2, z0, 0),
            P(s - w / 2, z0, d),
            P(s + w / 2, z0, d),
            P(s + w / 2, z0, 0),
            P(s - w / 2, z1, 0),
            P(s - w / 2, z1, d),
            P(s + w / 2, z1, d),
            P(s + w / 2, z1, 0),
        ]
        b.add(
            v, [(0, 1, 5), (0, 5, 4), (1, 2, 6), (1, 6, 5), (2, 3, 7), (2, 7, 6), (4, 5, 6), (4, 6, 7)], mat, tone=tone
        )

    # -- ornaments

    def statue(b, x, y, z, h, mat='bern', face=180, seated=False, arms=0):
        """A figure as a simple mass, looking to `face`; h with its head (seated: as it sits). arms 1: one raised, 2: both hang free."""
        if b.lod == 2:
            return
        with b.at(x, y, z, turn=180 - face):
            n = b.pick(8, 4)
            ring = lambda w, d, cy, t: [
                (w * h * math.cos(TAU * (i + 0.5) / n), cy * h + d * h * math.sin(TAU * (i + 0.5) / n), t * h)
                for i in range(n)
            ]
            if seated:
                lap = [
                    ring(0.21, 0.24, -0.14, 0),
                    ring(0.19, 0.22, -0.14, 0.32),
                    ring(0.17, 0.2, -0.12, 0.42),
                    ring(0.13, 0.1, 0.03, 0.47),
                    ring(0.17, 0.1, 0.04, 0.72),
                    ring(0.13, 0.08, 0.04, 0.79),
                    ring(0.045, 0.045, 0.02, 0.87),
                ]
                cy = 0.02
            else:
                lap = [
                    ring(0.15, 0.13, 0, 0),
                    ring(0.135, 0.115, 0, 0.28),
                    ring(0.1, 0.085, 0, 0.58),
                    ring(0.135, 0.08, 0, 0.78),
                    ring(0.1, 0.065, 0, 0.83),
                    ring(0.04, 0.04, 0, 0.88),
                ]
                cy = 0
            b.rings(lap if b.lod == 0 else lap[::2] + lap[-1:], mat, 75, cap1=mat)
            r = 0.058 * h
            b.lathe(0, cy * h - 0.01 * h, [(0, h * 0.84), (r, h * 0.885), (r, h * 0.945), (0, h)], mat, 7, 90)
            if b.lod == 0:
                for s in (-1, 1):
                    if arms == 1 and s > 0:
                        b.beam(
                            (s * 0.12 * h, cy * h, 0.78 * h),
                            (s * 0.27 * h, (cy - 0.06) * h, 1.0 * h),
                            0.055 * h,
                            0.055 * h,
                            mat,
                        )
                    else:
                        b.beam(
                            (s * 0.15 * h, cy * h, 0.79 * h),
                            (s * 0.19 * h, (cy - 0.03) * h, 0.6 * h),
                            0.06 * h,
                            0.06 * h,
                            mat,
                        )
                        b.beam(
                            (s * 0.19 * h, (cy - 0.03) * h, 0.61 * h),
                            (s * 0.1 * h, (cy - 0.16) * h, 0.5 * h),
                            0.05 * h,
                            0.05 * h,
                            mat,
                        )

    def urn(b, x, y, z, h, mat):
        if b.lod < 2:
            b.lathe(
                x,
                y,
                [
                    (h * 0.16, z),
                    (h * 0.09, z + h * 0.15),
                    (h * 0.24, z + h * 0.45),
                    (h * 0.26, z + h * 0.6),
                    (h * 0.1, z + h * 0.75),
                    (h * 0.07, z + h * 0.9),
                    (0, z + h),
                ],
                mat,
                10,
                40,
            )

    def finial(b, x, y, z, h, mat='gold', ball=0.12, r=0.04):
        """A spike with a ball on the top of a spire."""
        b.lathe(x, y, [(r * 1.6, z), (r, z + h * 0.45), (0, z + h)], mat, 6, 60)
        if b.lod == 0:
            b.ball(x, y, z + h * 0.4, ball, mat, 10)

    def cross(b, x, y, z, h, w, t, mat='gold', turn=0.0, swiss=False):
        """A cross h high; swiss: arms of equal length as in the arms of the country."""
        with b.at(x, y, z, turn):
            a = w if not swiss else h / 3
            if swiss:
                b.box(-h / 6, -t / 2, 0, h / 6, t / 2, h, mat, bottom=True)
                b.box(-h / 2, -t / 2 + 0.005, h / 3, -h / 6, t / 2 - 0.005, h * 2 / 3, mat, bottom=True)
                b.box(h / 6, -t / 2 + 0.005, h / 3, h / 2, t / 2 - 0.005, h * 2 / 3, mat, bottom=True)
            else:
                s = t / 2
                b.box(-s, -s, 0, s, s, h, mat, bottom=True)
                b.box(-w / 2, -s * 0.9, h * 0.6, -s, s * 0.9, h * 0.6 + t, mat, bottom=True)
                b.box(s, -s * 0.9, h * 0.6, w / 2, s * 0.9, h * 0.6 + t, mat, bottom=True)

    def clock(b, a, c, u, z, r, face='clock', ring='gold', hands='black', time=(10, 9), proud=0.08):
        """A dial on the wall a→c: middle u, z, radius r."""
        P, _ = b.on_wall(a, c)
        n = b.pick(28, 14, 8)
        disc = lambda q, d: [P(u + q * math.cos(TAU * i / n), z + q * math.sin(TAU * i / n), d) for i in range(n)]
        b.face(disc(r, proud), face)
        if b.lod == 2:
            return
        if b.lod == 0:
            R = [
                [P(u + q * math.cos(TAU * i / n), z + q * math.sin(TAU * i / n), d) for i in range(n)]
                for q, d in ((r * 0.9, proud + 0.05), (r * 1.04, proud + 0.05), (r * 1.04, 0))
            ]
            b.rings([x[::-1] for x in R], ring)
            for i in range(12):
                t = TAU * i / 12
                w = r * (0.05 if i % 3 else 0.08)
                d = np.array([math.sin(t), math.cos(t)])
                s = np.array([d[1], -d[0]])
                q = [d * r * 0.7 - s * w, d * r * 0.7 + s * w, d * r * 0.86 + s * w, d * r * 0.86 - s * w]
                b.face([P(u + x, z + y, proud + 0.03) for x, y in q], hands)
        for t, l, w, d in (
            (TAU * (time[0] % 12 + time[1] / 60) / 12, 0.5, 0.07, 0.05),
            (TAU * time[1] / 60, 0.8, 0.05, 0.07),
        ):
            v = np.array([math.sin(t), math.cos(t)])
            s = np.array([v[1], -v[0]])
            q = [
                -v * 0.15 * r - s * w * r,
                -v * 0.15 * r + s * w * r,
                v * l * r + s * w * r * 0.5,
                v * l * r - s * w * r * 0.5,
            ]
            b.face([P(u + x, z + y, proud + d) for x, y in q], hands)

    def flag(b, x, y, z, h, w=2.4, mat='red', pole='white-metal', face=90):
        """A pole h high with a flag (near only)."""
        b.lathe(x, y, [(0.06, z), (0.04, z + h)], pole, 6, 60)
        if b.lod == 0:
            with b.at(x, y, 0, 90 - face):
                b.beam((0.05, 0, z + h - w * 0.5), (w, 0, z + h - w * 0.5), 0.04, w * 0.9, mat)

    # -- the end

    def triangles(b):
        """All that was built: corners (n, 3, 3), normals (n, 3, 3), material, tone and part name of each triangle."""
        T, N, M, S, Q = [], [], [], [], []
        for v, f, mat, crease, tone, name in b.parts:
            if not len(f):
                continue
            t = v[f]
            g = np.cross(t[:, 1] - t[:, 0], t[:, 2] - t[:, 0])
            l = np.linalg.norm(g, axis=1)
            fn = g / l[:, None]
            nn = np.repeat(fn[:, None], 3, 1)
            if crease > 0:
                key = np.unique(np.round(v * 500).astype(np.int64), axis=0, return_inverse=True)[1].ravel()[f]
                e1 = np.roll(t, -1, 1) - t
                e2 = np.roll(t, 1, 1) - t
                ang = np.arccos(
                    np.clip(
                        (e1 * e2).sum(2) / np.maximum(1e-12, np.linalg.norm(e1, axis=2) * np.linalg.norm(e2, axis=2)),
                        -1,
                        1,
                    )
                )
                lim = math.cos(math.radians(crease))
                corners = {}
                for i, row in enumerate(key):
                    for k in range(3):
                        corners.setdefault(row[k], []).append((i, k))
                nn = nn.copy()
                for c in corners.values():
                    ii = np.array([q[0] for q in c])
                    kk = np.array([q[1] for q in c])
                    F = fn[ii]
                    near = (F @ F.T) > lim - 1e-9
                    s = near @ (F * ang[ii, kk][:, None])
                    nn[ii, kk] = s / np.maximum(1e-9, np.linalg.norm(s, axis=1))[:, None]
            T.append(t)
            N.append(nn)
            M.append(np.full(len(f), mat))
            S.append(np.full(len(f), tone))
            Q += [name] * len(f)
        return np.concatenate(T), np.concatenate(N), np.concatenate(M), np.concatenate(S), np.array(Q)
