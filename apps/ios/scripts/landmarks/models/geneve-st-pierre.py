"""Cathédrale Saint-Pierre, Genève (1160 – 1250; chapel of the Maccabees 1405; portico by Benedetto Alfieri 1752 – 1756; copper spire 1895; both towers' tops restored 1890s).

Measured: swissSURFACE3D of 2025 (19 points a square metre: walls, buttresses, cornices, roofs and spires read off sections through it), swissBUILDINGS3D (what it replaces). Read off photos solved against the scan
(views/geneve-st-pierre.json): columns, windows, roses, arcades. All on Wikimedia Commons; addresses, authors and licences in the views file. Only looked at: photos in "Category:Exterior of Saint-Pierre cathedral,
Geneva" and its sisters (portico from the north, roofs from the towers, north tower from the lake).
Frame: x along the nave to the choir (about east-south-east), y to the left of it, origin under the crossing spire. Heights: ground 398 (north-west) to 402.6 (south), aisles' eaves 413.0, nave's eaves 422.2 and ridge 428.4,
transept's and choir's ridge 430.2, south tower's eaves 438.1 and roof 446.6, north tower's gallery 434.9 and roof 448.5, spire 470.3.
Not seen in any photo: the foot of the north tower's north front behind the neighbouring house (its great rose from far away only) and the north aisle's windows (taken like the southern ones).
Left out: crockets, foliage and figures, the arms in the pediment's field, the lattice of the south tower's parapet, down-pipes, flag poles."""

import math
from kit.build import Opening as O, rect, ngon, circle, offset
from shapely.geometry import Polygon
from shapely.geometry.polygon import orient
from shapely.ops import unary_union

M, W, TILE, OLD, LEAD, CU, DARK, WOOD = (
    'molasse',
    'limestone',
    'tile',
    'tile-brown',
    'zinc',
    'copper',
    'dark',
    'wood-dark',
)
Z0 = 397.4
_26 = 'the scan did catch this thin tip, but its points are sorted under class 26, which the check does not read: '
_at = lambda x, y, r=0.9: [(x - r, y - r), (x + r, y - r), (x + r, y + r), (x - r, y + r)]
IGNORE = [
    (_at(-0.4, -15.35), 446.6, 452, _26 + 'up to 450.7'),
    (_at(0, 15.4), 448.55, 452, _26 + 'up to 451.3'),
    (_at(-49.7, -16.5), 428.35, 430, _26 + 'the cross, up to 429.3'),
]
BAYS = (-40.4, -31.35, -22.35, -13.35)  # buttresses of the nave
APSE = [(12.9, -6.1), (16.35, -5.0), (18.35, -2.1), (18.35, 2.1), (16.35, 5.0), (12.9, 6.1)]


def build(b):
    if b.lod == 2:
        return far(b)
    nave(b)
    choir(b)
    spire(b)
    south_tower(b)
    north_tower(b)
    portico(b)
    chapel(b)
    for m in (False, True):
        with b.at(turn=180, mirror=True) if m else b.at():
            side(b, m)  # built at the south; the north is its picture


# --- small pieces


def few(q, n):
    """The opening q with a head of n pieces."""
    f = q.outline
    q.outline = lambda grow=0.0, n=n, drop=None: f(grow, n, drop)
    return q


def order(u, z, w, h, W, H, drop=0.0, shape='arch', depth=0.7, plate=0.3, inner=None, **k):
    """A window inside a wider, round-headed or pointed recess, as most of them are here."""
    return few(
        O(u, z - drop, W, H, shape, depth, lights=[few(O(u, z + 0.02, w, h, inner or shape), 4)], plate=plate, **k), 6
    )


def steps(b, x0, x1, back, z0, stages, foot=None, mat=M):
    """A buttress standing out to −y: stages of (front y, its top, top of the slope behind it), in one piece. foot: closed at the back from this height up."""
    if foot:
        b.face([(x1, back, foot), (x0, back, foot), (x0, back, stages[-1][2]), (x1, back, stages[-1][2])], mat)
    if b.lod:
        stages = [
            s for i, s in enumerate(stages) if i == len(stages) - 1 or abs(s[0] - stages[i + 1][0]) > 0.6
        ] or stages[-1:]
    p = [(back, z0), (stages[0][0], z0)]
    for i, (y, z, s) in enumerate(stages):
        p += [(y, z), (stages[i + 1][0] if i + 1 < len(stages) else back, s)]
    slab(b, x0, x1, p, mat, back=False)


def slab(b, x0, x1, p, mat=M, back=True):
    """A plate between x0 and x1 with the outline p, [(y, z)] clockwise seen from the east (first edge along the foot); back: the last edge too."""
    p = p[::-1]
    b.face([(x1, y, z) for y, z in p], mat)
    b.face([(x0, y, z) for y, z in p[::-1]], mat)
    n = len(p)
    for i in range(n):
        (y, z), (v, w) = p[i], p[(i + 1) % n]
        if i == n - 1 and not back:
            continue
        if math.dist((y, z), (v, w)) > 1e-4:
            b.face([(x0, y, z), (x0, v, w), (x1, v, w), (x1, y, z)], mat)


def saddle(b, x0, x1, y0, y1, z, h, mat=M, over=0.0):
    """A small gabled cap with its ridge along y."""
    x = (x0 + x1) / 2
    x0 -= over
    x1 += over
    b.face([(x0, y0, z), (x1, y0, z), (x, y0, z + h)], mat)
    b.face([(x1, y1, z), (x0, y1, z), (x, y1, z + h)], mat)
    b.face([(x1, y0, z), (x1, y1, z), (x, y1, z + h), (x, y0, z + h)], mat)
    b.face([(x0, y1, z), (x0, y0, z), (x, y0, z + h), (x, y1, z + h)], mat)


def colonnette(b, x, y, z0, z1, r, n=4):
    if b.lod == 0:
        b.lathe(
            x, y, [(r * 1.25, z0), (r * 0.95, z1 - r * 2.4), (r * 1.8, z1), (0, z1 + 0.02)], M, n, phase=math.pi / 4
        )


def course(b, path, z, out=0.16, h=0.28, closed=False, mat=M):
    """A string course with a sloping top."""
    if b.lod == 0:
        b.sweep(path, [(-0.05, z - 0.05), (out, z + h * 0.2), (-0.05, z + h)], mat, closed)


def eaves(b, path, z, out, h=1.3, closed=False, mat=M):
    """Frieze and cornice under a roof's edge at height z."""
    b.sweep(
        path,
        [(-0.05, z - h), (0.16, z - h + 0.1), (0.2, z - 0.45), (out - 0.1, z - 0.3), (out, z - 0.02), (0.0, z + 0.05)]
        if b.lod == 0
        else [(-0.05, z - 0.6), (out, z - 0.25), (out, z - 0.02), (0.0, z + 0.05)],
        mat,
        closed,
    )


def quilt(b, P, q, holes, d0, mat=M):
    """A plate of stone with free holes (polygons in u, z) in front of the glass of q."""
    g = Polygon(q.outline()).difference(unary_union([Polygon(h).buffer(0) for h in holes]))
    for k in g.geoms if hasattr(g, 'geoms') else [g]:
        k = orient(k)
        b.face(
            [P(s, z, d0) for s, z in list(k.exterior.coords)[:-1]],
            mat,
            [[P(s, z, d0) for s, z in list(i.coords)[:-1]] for i in k.interiors],
        )
        for i in k.interiors:
            c = list(i.coords)[:-1]
            for (s, z), (v, w) in zip(c, c[1:] + c[:1]):
                b.face([P(s, z, d0), P(s, z, -q.depth), P(v, w, -q.depth), P(v, w, d0)], mat)


def finial(b, x, y, z0, z1, r=0.3, mat=CU):
    """A ball on a stem with a thin point."""
    h = z1 - z0
    b.lathe(
        x,
        y,
        [(r * 0.55, z0 - 0.15), (r * 0.35, z0 + h * 0.35), (r, z0 + h * 0.5), (r * 0.3, z0 + h * 0.65), (0, z1)],
        mat,
        b.pick(5, 4, 3),
    )


def pinnacle(b, x, y, z0, z1, w, mat=W, turn=45, stem=0.35):
    """A square pinnacle: stem and pointed cap."""
    r = w / math.sqrt(2)
    z = z0 + (z1 - z0) * stem
    b.lathe(
        x,
        y,
        [(r, z0), (r, z), (r * 1.25, z + 0.02), (0, z1)] if b.lod == 0 else [(r, z0), (0, z1)],
        mat,
        4,
        1,
        phase=math.radians(turn),
    )


def rose(b, a, c, q, n, R, r):
    """The stone wheel in the round window q: n petals round a hub."""
    if b.lod:
        return
    P, _ = b.on_wall(a, c)
    u, z = q.u, q.z + q.w / 2
    holes = [circle(u, z, r * 0.62, 6)]
    for i in range(n):
        t = 2 * math.pi * i / n
        e = lambda p, s: (u + p * math.cos(t) - s * math.sin(t), z + p * math.sin(t) + s * math.cos(t))
        m = math.sin(math.pi / n)
        k = R * m / (1 + m) * 0.84
        p = R * 0.97 - k
        s = r * m * 0.72
        holes.append(
            [e(r, -s), e(p, -k), e(p + k * 0.75, -k * 0.66), e(p + k, 0), e(p + k * 0.75, k * 0.66), e(p, k), e(r, s)]
        )
    quilt(b, P, q, holes, -q.depth + 0.4, W)


# --- nave, transept

RIB = [(6.95, 422.16), (6.3, 422.42), (4.2, 423.85), (0.0, 428.45)]
ARM = [(5.45, 422.2), (4.5, 423.2), (0.0, 430.2)]


def nave(b):
    with b.part('nave roof'):
        for s in (1, -1):
            r = RIB if b.lod == 0 else [RIB[0], RIB[2], RIB[3]]
            for (y, z), (v, w) in zip(r, r[1:]):
                b.face(
                    [
                        (x, s * p, k)
                        for x, p, k in (
                            (-44.0, -y, z),
                            (-3.6 if y > 5 else -2.6, -y, z),
                            (-3.6 if v > 5 else -2.6 if v else -1.0, -v, w),
                            (-44.0, -v, w),
                        )
                    ][::s],
                    OLD,
                )
            for t in (1, -1):
                for (x, z), (u, w) in zip(ARM, ARM[1:]):
                    b.face(
                        [
                            (t * x, s * 10.8, z),
                            (t * x, s * 3.0, z),
                            (t * u, s * (3.0 if u else 1.0), w),
                            (t * u, s * 10.8, w),
                        ][:: -s * t],
                        OLD,
                    )
        r = RIB if b.lod == 0 else [RIB[0], RIB[2], RIB[3]]
        b.face(
            [
                (-44.0, 6.95, 417.0),
                (-44.0, -6.95, 417.0),
                *[(-44.0, -y, z) for y, z in r],
                *[(-44.0, y, z) for y, z in r[-2::-1]],
            ],
            M,
        )
        if b.lod == 0:
            b.beam((-43.8, 0, 428.42), (-3.0, 0, 428.42), 0.34, 0.16, CU, caps=False)
            for s in (1, -1):
                b.beam((0, s * 3.6, 430.17), (0, s * 10.8, 430.17), 0.34, 0.16, CU, caps=False)
    with b.part('transept walls'):
        for s in (1, -1):
            a, c = ((-5.05, 10.9), (-5.05, 5.9)) if s > 0 else ((-5.05, -5.9), (-5.05, -10.9))
            b.wall(a, c, 412.5, 422.0, M, [order(2.55, 415.9, 1.0, 3.7, 2.0, 4.75)])
            eaves(b, [a, c], 422.2, 0.42)
            a, c = ((5.1, 5.9), (5.1, 10.9)) if s > 0 else ((5.1, -10.9), (5.1, -5.9))
            b.wall(a, c, 412.5, 422.0, M, [order(2.55, 415.9, 1.0, 3.7, 2.0, 4.75)])
            eaves(b, [a, c], 422.2, 0.42)


# --- the sides: clerestory, aisle with its buttresses; built at the south


def side(b, north):
    ground = Z0
    with b.part('clerestory'):
        a, c = (-43.8, -6.05), (-4.9, -6.05)
        u = lambda x: x - a[0]
        w = []
        for x in (-35.9, -26.85, -17.85, -8.0):
            w += [
                order(
                    u(x + 2.2 * i),
                    416.45,
                    0.95,
                    3.2 + (0.45 if i == 0 else 0),
                    1.75,
                    4.05 + (0.45 if i == 0 else 0),
                    0.05,
                )
                for i in (-1, 0, 1)
            ]
        b.wall(a, c, 414.0, 422.0, M, w)
        eaves(b, [a, c], 422.2, 0.85)
        for x in BAYS:
            b.box(x - 0.65, -7.1, 415.0, x + 0.65, -6.0, 419.95, M, top=False)
            saddle(b, x - 0.65, x + 0.65, -7.1, -6.0, 419.95, 0.95, over=0.08)
        if b.lod == 0:
            P, _ = b.on_wall(a, c)
            for x in (-35.9, -26.85, -17.85, -8.0):
                for d in (-1.1, 1.1):
                    k = P(u(x + d), 0, 0.02)
                    colonnette(b, k[0], k[1], 416.4, 418.9, 0.13)
    x0, x1 = (-39.3 if north else -30.4), -7.5
    with b.part('aisle'):
        a, c = (x0, -12.15), (x1 + 0.1, -12.15)
        u = lambda x: x - x0
        w = [ring(u(x)) for x in ((-35.6, -26.85, -17.6) if north else (-26.6, -17.6))]
        w.append(ring(u(-10.05), 0.75))
        b.wall(a, c, ground, 412.9, M, w)
        eaves(b, [a, c], 413.05, 0.55, 1.1)
        if b.lod == 0:
            P, _ = b.on_wall(a, c)
            e = [x0, *[v for x in (-31.35, -22.35, -13.35) if x > x0 for v in (x - 0.95, x + 0.95)], x1]
            for s, t in zip(e[::2], e[1::2]):
                course(b, [(s, -12.15), (t, -12.15)], 406.05, 0.2, 0.35)
            for q in w:
                hood(b, P, q.u, 408.85, q.w / 2 + 0.12, 0.34, 0.12, n=8)
                for d in (-1, 1):
                    x, y, _ = P(q.u + d * (q.w / 2 + 0.05), 0, 0.02)
                    colonnette(b, x, y, 406.4, 408.85, 0.15)
        X = x0 - 0.7 if north else -32.45
        b.face([(X, -12.75, 413.03), (-5.0, -12.75, 413.03), (-5.0, -6.0, 416.05), (X, -6.0, 416.05)], OLD)
        if not north:
            b.wall((X, -6.0), (X, -11.5), 412.0, 413.0, M, gable=[(5.5, 413.59), (0.0, 416.05)])
            b.flat(rect(-39.3, -10.9, X + 0.05, -6.0), 414.8, LEAD)  # the terrace between nave and chapel
    with b.part('aisle buttresses'):
        for x in (-22.35, -13.35):
            steps(
                b,
                x - 0.95,
                x + 0.95,
                -12.1,
                ground,
                [(-14.25, 408.9 if north else 407.0, 409.3 if north else 407.4), (-14.1, 411.4, 412.2)],
            )
            aedicule(b, x)
            slab(b, x - 0.4, x + 0.4, [(-6.0, 415.0), (-10.4, 413.2), (-10.4, 414.75), (-6.0, 416.75)], back=False)
        if not north:
            slab(b, -32.3, -30.45, [(-6.0, 415.0), (-10.4, 413.2), (-10.4, 414.55), (-6.0, 416.75)], OLD, back=False)
        if north:  # the wide turret in the third bay
            b.box(-33.05, -13.95, ground, -29.7, -9.6, 415.4, M, top=False)
            saddle(b, -33.05, -29.7, -13.95, -9.6, 415.4, 1.85, over=0.05)
            course(b, [(-33.05, -12.1), (-33.05, -13.95), (-29.7, -13.95), (-29.7, -12.1)], 411.2, 0.16, 0.3)
            b.lod or b.face(
                [
                    (-31.37 + v, -13.97, z)
                    for v, z in ((-0.35, 412.2), (0.35, 412.2), (0.35, 413.9), (0, 414.25), (-0.35, 413.9))
                ],
                DARK,
            )
            b.wall((-26.8, -14.0), (-23.3, -14.0), ground, 404.1, M)
            b.wall((-26.8, -12.1), (-26.8, -14.0), ground, 404.1, M, gable=[(0.0, 404.95)])
            b.face(
                [(-26.85, -14.1, 404.08), (-23.3, -14.1, 404.08), (-23.3, -12.1, 404.98), (-26.85, -12.1, 404.98)], OLD
            )


def ring(u, k=1.0):
    """The aisle's window: a small round-headed light deep in a splayed, wide arch."""
    return order(u, 406.75, 1.15, 2.5, 2.75 * k, 2.42 + 1.375 * k, 0.32, depth=0.85, plate=0.42)


def hood(b, P, u, z, r, w, out, mat=M, n=10, top=None):
    """A raised half ring round an arch springing at z."""
    A = [math.pi * i / n for i in range(n + 1)]
    R = [
        [P(u + k * math.cos(t), z + k * math.sin(t), d) for t in A]
        for k, d in ((r, 0.0), (r, out), (r + w, out), (r + w, 0.0))
    ]
    for p, q in zip(R, R[1:]):
        for i in range(n):
            b.face([p[i], q[i], q[i + 1], p[i + 1]], mat)
    for i, s in ((0, 1), (n, -1)):
        b.face([R[k][i] for k in range(4)][::-s], mat)


def aedicule(b, x):
    """The little gabled house on an aisle buttress."""
    y0, y1, z0, z1, w = -13.75, -10.3, 411.6, 415.2, 0.63
    q = O(w, 412.6, 0.72, 2.1, 'arch', 0.3, M)
    b.wall((x - w, y0), (x + w, y0), z0, z1, M, [few(q, 4)] if b.lod == 0 else [])
    b.wall((x + w, y0), (x + w, y1), z0, z1, M)
    b.wall((x - w, y1), (x - w, y0), z0, z1, M)
    saddle(b, x - w, x + w, y0 - 0.1, y1, z1, 1.1, over=0.12)
    b.lod or b.flat(rect(x - w - 0.12, y0 - 0.1, x + w + 0.12, y1), z1, M, up=False)
    for s in (-1, 1):
        colonnette(b, x + s * 0.5, y0 - 0.08, 412.4, 414.2, 0.11)


# --- choir with the chapels at its sides


def choir(b):
    with b.part('choir'):
        line = [(5.0, -6.1), *APSE, (5.0, 6.1)]
        for i, (a, c) in enumerate(zip(line, line[1:])):
            l = math.dist(a, c)
            us = {0: [5.85, 2.0], 6: [7.9 - 5.85, 7.9 - 2.0]}.get(i, [l / 2])
            w = []
            for u in us:
                w.append(order(u, 415.75, 1.1, 3.9, 2.25, 4.85, 0.1))
            if 1 <= i <= 5:
                w += [
                    O(l / 2, 412.6, 0.5, 2.0, 'arch', 0.35),
                    order(l / 2, 406.45, 1.25, 3.95, 2.35, 4.85, 0.1, shape='arch', inner='pointed'),
                ]
            elif i == 0:
                w += [
                    O(5.85, 412.6, 0.5, 2.0, 'arch', 0.35),
                    order(5.85, 406.45, 1.25, 3.95, 2.35, 4.85, 0.1, shape='arch', inner='pointed'),
                ]
            b.wall(a, c, Z0, 422.0, M, w)
            if b.lod == 0:
                P, _ = b.on_wall(a, c)
                for u in us:
                    for s in (-1, 1):
                        x, y, _ = P(u + s * 0.98, 0, -0.12)
                        colonnette(b, x, y, 415.7, 419.1, 0.12)
                    hood(b, P, u, 419.4, 1.18, 0.24, 0.1, n=6)
        eaves(b, line, 422.2, 0.82)
        course(b, line, 415.3, 0.18, 0.35)
        course(b, line[:-1], 405.95, 0.22, 0.4)
        b.lod or b.band(line[:-1], Z0, 403.1, 0.2, M, closed=False)
    with b.part('choir roof'):
        g = [(5.0, -6.95), *offset(APSE, 0.8, False), (5.0, 6.95)]
        h = [(5.0, -5.7), *offset(APSE, -0.45, False), (5.0, 5.7)]
        h[1], h[6] = (12.9, -5.7), (12.9, 5.7)
        T, U = (12.9, 0.0, 430.2), (0.6, 0.0, 430.2)
        for i in range(7):
            b.face([(*g[i], 422.2), (*g[i + 1], 422.2), (*h[i + 1], 422.95), (*h[i], 422.95)], OLD)
        for i in range(1, 6):
            b.face([(*h[i], 422.95), (*h[i + 1], 422.95), T], OLD)
        for s in (1, -1):
            b.face([(5.0 - 0.45, s * -5.7, 422.95), (12.9, s * -5.7, 422.95), T, U][::s], OLD)
            b.face(
                [(4.45, s * -6.95, 422.2), (5.0, s * -6.95, 422.2), (5.0, s * -5.7, 422.95), (4.45, s * -5.7, 422.95)][
                    ::s
                ],
                OLD,
            )
        if b.lod == 0:
            b.beam((3.0, 0, 430.17), (12.9, 0, 430.17), 0.34, 0.16, CU, caps=False)
            for i in range(1, 7):
                x, y = g[i]
                a = math.atan2(y, x - 12.9)
                b.seam(
                    [(x, y, 422.24), (*h[i], 422.97), T],
                    0.3,
                    0.09,
                    CU,
                    lambda p, a=a: (math.cos(a) * 0.7, math.sin(a) * 0.7, 0.7),
                )
            b.dormer(18.0, -0.9, 90, 423.6, 0.95, 1.1, 1.6, 'wood', CU, pitch=45, bars=None)
    with b.part('choir buttresses'):
        for (x, y), t in zip([(8.75, -6.1), *APSE, (8.75, 6.1)], (0, 9, 36.5, 72.5, 107.5, 143.5, 171, 180)):
            low = Z0 if t < 140 else 411.0
            with b.at(x, y, turn=t):
                steps(
                    b,
                    -0.62,
                    0.62,
                    0.25,
                    low,
                    [
                        s
                        for s in (
                            (-1.75, 405.6, 406.0),
                            (-1.6, 410.2, 410.9),
                            (-1.2, 415.9, 417.1),
                            (-0.72, 420.0, 420.5),
                        )
                        if s[1] > low + 0.5
                    ],
                )
    with b.part('side chapels'):
        for s, y1 in ((-1, 20.05), (1, 20.05)):  # east of the towers, one on each side
            k = 9.1 if s < 0 else 9.3
            a, c = ((k, -y1), (k, -6.0)) if s < 0 else ((k, 6.0), (k, y1))
            l = y1 - 6.0
            b.wall(
                a,
                c,
                Z0,
                411.9,
                M,
                [
                    order(u if s < 0 else l - u, 405.0, 1.1, 3.6, 2.2, 4.6, 0.1)
                    for u in ((3.4, 10.0) if s < 0 else (3.6,))
                ],
            )
            p = [(5.0, -y1), (k, -y1)] if s < 0 else [(k, y1), (5.0, y1)]
            b.wall(
                *p,
                Z0,
                411.9,
                M,
                gable=[(k - 5.0, 412.45), (0.0, 415.45)] if s < 0 else [(k - 5.0, 415.45), (0.0, 412.45)],
            )
            eaves(b, [a, c], 412.1, 0.5, 1.0)
            q = [
                (k + 0.5, s * 6.0, 412.08),
                (k + 0.5, s * (y1 + 0.04), 412.08),
                (5.0, s * (y1 + 0.04), 415.45),
                (5.0, s * 6.0, 415.45),
            ]
            b.face(q[::s], OLD)
            for z in (403.2, 406.0):
                course(b, [a, c], z, 0.2, 0.35)
        with b.at(9.3, 17.85, turn=90):
            steps(b, -0.55, 0.55, 0.05, Z0, [(-1.15, 409.8, 410.6)])
        x1, y1 = 13.35, 12.35
        b.wall((x1, 6.0), (x1, y1), Z0, 410.5, M, [order(3.4, 405.0, 1.0, 3.6, 2.1, 4.5, 0.1)])
        b.wall((x1, y1), (9.2, y1), Z0, 410.5, M, [order(2.0, 405.0, 1.0, 3.6, 2.1, 4.5, 0.1)], gable=[(4.15, 412.0)])
        b.sweep(
            [(x1, 6.2), (x1, y1), (9.3, y1)],
            [(-0.05, 409.7), (0.15, 409.8), (0.45, 410.45), (0.45, 410.65), (0.0, 410.75)],
            M,
            closed=False,
        )
        b.face(
            [(x1 + 0.5, 6.0, 410.62), (x1 + 0.5, y1 + 0.5, 410.62), (9.25, y1 + 0.5, 412.15), (9.25, 6.0, 412.15)], OLD
        )
        b.face(
            [
                (x1 + 0.5, y1 + 0.5, 410.62),
                (x1 - 0.3, y1 - 0.1, 410.6),
                (9.25, y1 - 0.1, 412.0),
                (9.25, y1 + 0.5, 412.15),
            ],
            M,
        )
        course(b, [(x1, 6.2), (x1, y1), (9.3, y1)], 406.0, 0.18, 0.3)


# --- the copper spire over the crossing


def spire(b):
    e = lambda r, i, z, k=0.0: (r * math.cos(math.radians(45 * i + k)), r * math.sin(math.radians(45 * i + k)), z)
    with b.part('spire'):
        X = -0.1
        with b.at(X, 0):
            oct = lambda prof, mat=CU: b.lathe(0, 0, prof, mat, 8, 1, phase=0.0)
            if b.lod:
                oct(
                    [
                        (4.4, 423.8),
                        (4.1, 431.0),
                        (3.2, 431.3),
                        (2.95, 439.4),
                        (3.2, 440.0),
                        (2.3, 441.0),
                        (1.38, 450.0),
                        (0.12, 465.0),
                    ]
                    if b.lod == 1
                    else [(4.4, 423.8), (4.1, 431.0), (3.0, 440.0), (0, 466.5)]
                )
                if b.lod == 1:
                    for i in range(8):
                        x, y, _ = e(4.0, i, 0)
                        pinnacle(b, x, y, 430.8, 438.0, 0.6, CU, 45 * i)
                        x, y, _ = e(2.95, i, 0)
                        pinnacle(b, x, y, 439.0, 444.6, 0.45, CU, 45 * i)
                b.lathe(0, 0, [(0.1, 464.9), (0.7, 465.9), (0.1, 466.7), (0, 470.3)], CU, 4)
                return
            oct(
                [
                    (4.45, 423.6),
                    (4.12, 430.5),
                    (4.4, 430.75),
                    (4.4, 431.1),
                    (3.2, 431.2),
                    (2.95, 435.9),
                    (3.2, 436.05),
                    (3.2, 436.25),
                    (2.75, 436.3),
                ]
            )
            # the open storey: eight piers, a rail, a dark room behind
            oct([(2.35, 436.2), (2.35, 439.2)], DARK)
            for i in range(8):
                p, q = e(2.8, i, 0)[:2], e(2.8, i + 1, 0)[:2]
                l = math.dist(p, q)
                m = l / 2
                b.wall(
                    p,
                    q,
                    436.2,
                    439.3,
                    CU,
                    [few(O(m + s * 0.42, 436.95, 0.6, 1.95, 'arch', 0.22, None), 4) for s in (-1, 1)],
                )
            oct(
                [
                    (2.8, 439.2),
                    (3.25, 439.4),
                    (3.25, 439.75),
                    (2.15, 440.2),
                    (2.08, 440.9),
                    (1.38, 450.0),
                    (0.7, 459.0),
                    (0.13, 465.0),
                ]
            )
            for i in range(8):  # ribs, gables at the foot, piers with their arches
                b.seam(
                    [e(2.06, i, 441.0), e(1.38, i, 450.0), e(0.7, i, 459.0), e(0.16, i, 464.6)],
                    0.2,
                    0.08,
                    CU,
                    lambda p, i=i: (math.cos(math.radians(45 * i)), math.sin(math.radians(45 * i)), 0.1),
                    sink=0.05,
                )
                with b.at(turn=45 * i + 22.5 + 90):
                    r = 2.95
                    g = 0.95
                    b.face([(-g, -r, 439.7), (g, -r, 439.7), (0, -r, 442.6)], CU)
                    b.face([(g, -r, 439.7), (g * 0.3, -1.75, 441.6), (0, -1.75, 442.6), (0, -r, 442.6)], CU)
                    b.face([(-g * 0.3, -1.75, 441.6), (-g, -r, 439.7), (0, -r, 442.6), (0, -1.75, 442.6)], CU)
                    b.face(
                        [
                            (u, -r - 0.02, z)
                            for u, z in ((-0.4, 440.1), (0.4, 440.1), (0.3, 440.9), (0, 441.4), (-0.3, 440.9))
                        ],
                        DARK,
                    )
                    b.lathe(0, -r + 0.1, [(0.07, 442.4), (0.18, 442.9), (0, 443.5)], CU, 4)
                    b.face(
                        [
                            (u, -2.92, z)
                            for u, z in ((-0.16, 432.6), (0.16, 432.6), (0.16, 434.6), (0, 434.8), (-0.16, 434.6))
                        ],
                        DARK,
                    )
                with b.at(turn=45 * i + 90):  # radial: front to −y
                    slab(
                        b,
                        -0.24,
                        0.24,
                        [
                            (-2.7, 431.0),
                            (-4.25, 431.0),
                            (-4.2, 434.2),
                            (-3.85, 434.5),
                            (-3.75, 435.9),
                            (-3.4, 435.9),
                            (-3.35, 434.4),
                            (-2.95, 434.0),
                        ],
                        CU,
                    )
                    b.lathe(
                        0,
                        -3.95,
                        [(0.36, 430.9), (0.3, 435.2), (0.4, 435.3), (0.05, 437.45), (0.2, 437.75), (0, 438.1)],
                        CU,
                        4,
                        1,
                        phase=math.pi / 4,
                    )
                    slab(b, -0.1, 0.1, [(-3.0, 437.1), (-3.7, 435.7), (-3.7, 436.2), (-3.0, 438.2)], CU)
                    b.box(-0.2, -3.15, 435.9, 0.2, -2.6, 440.6, CU, top=False)
                    b.lathe(
                        0,
                        -2.98,
                        [(0.3, 440.4), (0.28, 441.9), (0.36, 442.0), (0.05, 444.1), (0.2, 444.4), (0, 444.75)],
                        CU,
                        4,
                        1,
                        phase=math.pi / 4,
                    )
                    slab(b, -0.08, 0.08, [(-1.7, 442.6), (-2.85, 441.0), (-2.85, 441.5), (-1.7, 443.6)], CU)
            b.lathe(
                0,
                0,
                [
                    (0.13, 464.9),
                    (0.3, 465.2),
                    (0.78, 465.9),
                    (0.35, 466.2),
                    (0.5, 466.8),
                    (0.15, 467.4),
                    (0.05, 467.8),
                    (0.14, 468.1),
                    (0.04, 468.4),
                    (0, 470.35),
                ],
                CU,
                6,
            )


# --- south tower


def south_tower(b):
    x0, x1, y0, y1 = -5.75, 5.2, -20.1, -10.75
    low = Z0
    with b.part('south tower'):
        belfry = lambda us: [few(O(u, 427.95, 1.22, 4.95, 'pointed', 0.95, DARK, rise=1.0), 6) for u in us]
        big = lambda z, w: O(5.45, z - w / 2, w, w, 'round', 0.75)
        S = [big(430.55, 4.7), big(419.0, 4.9)]
        b.wall((x0, y0), (x1, y0), low, 436.0, W, S if b.lod < 2 else S)
        for q, k in zip(S, (12, 12)):
            rose(b, (x0, y0), (x1, y0), q, k, q.w / 2, 0.62)
        b.wall(
            (x1, y0),
            (x1, y1),
            411.0,
            436.0,
            W,
            [
                *belfry((3.0, 4.95, 6.9)),
                O(5.0, 424.1, 0.95, 1.6, 'arch', 0.5, DARK),
                order(5.0, 416.6, 0.95, 3.3, 2.0, 4.2),
            ],
        )
        b.wall((x1, y1), (x0, y1), 413.0, 436.0, W)
        v = lambda y: y1 - y
        b.wall(
            (x0, y1),
            (x0, y0),
            low,
            436.0,
            W,
            [
                *belfry((v(-13.65), v(-15.5), v(-17.35))),
                order(v(-16.65), 416.7, 0.75, 3.3, 1.35, 3.9, 0.1, plate=0.35),
                order(v(-16.65), 412.2, 0.75, 2.8, 1.35, 3.4, 0.1, plate=0.35),
            ],
        )
        if b.lod == 0:
            for a, c, us in (
                ((x1, y0), (x1, y1), (3.0, 4.95, 6.9)),
                ((x0, y1), (x0, y0), (v(-13.65), v(-15.5), v(-17.35))),
            ):
                P, _ = b.on_wall(a, c)
                d = 1.95 if us[0] == 3.0 else 1.85
                for i in range(4):
                    x, y, _ = P(us[0] + d * (i - 0.5), 0, 0.02)
                    colonnette(b, x, y, 427.8, 431.95, 0.17)
                b.sweep(
                    [P(us[0] - 1.1, 0)[:2], P(us[2] + 1.1, 0)[:2]],
                    [(-0.05, 427.3), (0.3, 427.5), (0.3, 427.75), (-0.05, 427.9)],
                    W,
                    closed=False,
                )
                for u in us:
                    hood(b, P, u, 431.95, 0.64, 0.2, 0.12, W, 6)
            P, _ = b.on_wall((x0, y0), (x1, y0))
            for q in S:
                r = q.w / 2
                ring = ((r + 0.42, 0.0), (r + 0.3, 0.2), (r, 0.14), (r, -0.05))
                C = [
                    [
                        P(q.u + k * math.sin(2 * math.pi * i / 18), q.z + r - k * math.cos(2 * math.pi * i / 18), d)
                        for i in range(18)
                    ]
                    for k, d in ring
                ]
                b.rings(C, W)
    f = [(-2.0, 406.6, 406.9), (-1.92, 411.3, 411.6), (-1.88, 420.4, 422.6), (-0.6, 436.0, 436.0)]
    with b.part('south tower buttresses'):
        for a, c, foot in ((-6.0, -4.35, low), (3.42, 5.12, None)):
            with b.at(y=y0):
                steps(b, a, c, 0.02, low, [(-2.2, 403.4, 403.7), *f[:-1]], foot, W)
                steps(b, a + 0.25 if a < 0 else a + 0.35, c - 0.1 if a < 0 else c - 0.1, 0.02, 420.5, f[-1:], None, W)
        with b.at(x0, -18.85, turn=-90):
            steps(
                b,
                -1.0,
                0.9,
                0.02,
                low,
                [(-2.5, 403.4, 403.7), (-2.32, 406.6, 406.9), (-2.2, 411.3, 411.6), (-2.17, 420.4, 422.3)],
                None,
                W,
            )
            steps(b, -0.45, 0.45, 0.02, 420.5, [(-1.38, 436.0, 436.0)], None, W)
        with b.at(x1, -19.0, turn=90):
            steps(b, -0.95, 0.95, 0.02, 411.0, [(-1.47, 420.4, 422.3)], None, W)
            steps(b, -0.35, 0.55, 0.02, 420.5, [(-0.77, 436.0, 436.0)], None, W)
        with b.at(x1, -11.3, turn=90):
            steps(b, -0.85, 0.53, 0.02, 411.0, [(-1.5, 420.6, 422.0)], None, W)
            steps(b, -0.25, 0.53, 0.02, 420.5, [(-0.75, 436.0, 436.0)], None, W)
        with b.at(x0, -11.4, turn=-90):
            steps(b, -0.6, 0.55, 0.02, 424.0, [(-0.87, 436.0, 436.0)], None, W)
        # stair turret with its green lean-to roof
        a, c, d, e = (-7.75, y1 + 0.02), (-7.75, -15.15), (x0, -15.15), (x0, y1 + 0.02)
        slit = [
            O(2.3, z, 0.28, h, 'rect', 0.3, DARK) for z, h in ((411.3, 1.1), (415.0, 1.0), (419.0, 0.9), (422.7, 0.85))
        ]
        b.wall(a, c, low, 424.3, W, slit if b.lod == 0 else [])
        b.wall(c, d, low, 424.3, W, gable=[(2.0, 426.95), (0.0, 424.85)])
        b.wall(e, a, 412.0, 424.3, W, gable=[(2.0, 424.85), (0.0, 426.95)])
        b.lod or b.band([a, c, d], low, 406.7, 0.22, W, closed=False)
        r = [(-8.35, y1 + 0.35), (-8.35, -15.5)]
        b.face([(-8.35, y1 + 0.35, 424.3), (-8.35, -15.5, 424.3), (x0, -15.5, 427.05), (x0, y1 + 0.35, 427.05)], CU)
        b.lod == 0 and (
            b.face(
                [(-8.35, y1 + 0.35, 424.12), (-8.35, -15.5, 424.12), (-8.35, -15.5, 424.3), (-8.35, y1 + 0.35, 424.3)],
                CU,
            ),
            b.face([(-8.35, -15.5, 424.12), (x0, -15.5, 426.87), (x0, -15.5, 427.05), (-8.35, -15.5, 424.3)], CU),
            b.face(
                [(-8.35, y1 + 0.35, 424.12), (x0, y1 + 0.35, 426.87), (x0, -15.5, 426.87), (-8.35, -15.5, 424.12)], CU
            ),
            b.face(
                [
                    (x0, y1 + 0.35, 426.87),
                    (-8.35, y1 + 0.35, 424.12),
                    (-8.35, y1 + 0.35, 424.3),
                    (x0, y1 + 0.35, 427.05),
                ],
                CU,
            ),
        )
        b.box(x0 - 0.02, y1 - 0.02, 413.0, x0 + 0.3, y1 + 0.02, 414.0, W, top=False)
    out = [
        (-5.72, -20.7),
        (-4.45, -20.7),
        (-4.45, y0),
        (3.77, y0),
        (3.77, -20.7),
        (5.02, -20.7),
        (5.02, y0),
        (x1, y0),
        (x1, -19.35),
        (5.97, -19.35),
        (5.97, -18.45),
        (x1, -18.45),
        (x1, -11.55),
        (5.95, -11.55),
        (5.95, y1),
        (x0 - 0.87, y1),
        (x0 - 0.87, -11.95),
        (x0, -11.95),
        (x0, -18.4),
        (-7.13, -18.4),
        (-7.13, -19.3),
        (x0 + 0.03, -19.3),
    ]
    with b.part('south tower top'):
        if b.lod == 0:
            for z in (411.3, 415.95, 422.35, 426.85):
                b.sweep([(x1, y0), (x1, y1)], [(-0.05, z - 0.05), (0.18, z + 0.08), (-0.05, z + 0.35)], W, closed=False)
                z < 420 or b.sweep(
                    [(-4.4, y0), (3.7, y0)], [(-0.05, z - 0.05), (0.18, z + 0.08), (-0.05, z + 0.35)], W, closed=False
                )
            course(b, out, 426.85, 0.18, 0.35, True, W)
            course(b, [(-7.75, y1), (-7.75, -15.15), (x0, -15.15), (x0, -17.95)], 422.35, 0.2, 0.35, False, W)
            course(b, [(-7.75, y1), (-7.75, -15.15), (x0, -15.15), (x0, -17.95)], 415.95, 0.2, 0.35, False, W)
        o = out if b.lod == 0 else [(-6.3, -20.6), (5.7, -20.6), (5.7, y1), (-6.3, y1)]
        b.sweep(
            o,
            [(-0.05, 434.3), (0.3, 434.8), (0.3, 436.05), (-0.12, 436.05), (-0.12, 435.0)]
            if b.lod == 0
            else [(-0.05, 434.4), (0.3, 434.8), (0.3, 436.05), (-0.5, 436.05)],
            W,
        )
        b.box(x0 + 0.1, y0 + 0.1, 435.9, x1 - 0.1, y1 - 0.1, 438.3, WOOD, top=False)
        if b.lod == 0:
            for u, v, k, l in (
                (-5.55, -20.45, -4.6, y0 + 0.2),
                (3.92, -20.45, 4.87, y0 + 0.2),
                (-6.88, -19.15, x0 + 0.2, -18.55),
                (x1 - 0.2, -19.2, 5.75, -18.6),
                (x1 - 0.2, -11.4, 5.75, y1 - 0.15),
                (-6.4, -11.8, x0 + 0.2, y1 - 0.15),
            ):
                b.box(u, v, 435.9, k, l, 438.3, WOOD, top=False)
    with b.part('south tower roof'):
        z, X, Y = 438.12, -0.35, -15.35
        E = [(-6.55, -20.95), (5.85, -20.95), (5.85, -9.8), (-6.55, -9.8)]
        T = (X, Y, 446.7)
        b.pyramid(E, z, T[2], OLD, at=(X, Y))
        if b.lod == 0:
            b.flat(E, z - 0.14, WOOD, up=False)
            b.rings([[(*p, z - 0.14) for p in E], [(*p, z) for p in E]], OLD)
            # the corners' own little hips: (side, from, to, front): S, E, W
            for turn, m0, m1, front, edge, peak in (
                (0, -6.35, -3.75, -21.55, -20.95, True),
                (0, 3.05, 5.55, -21.55, -20.95, True),
                (90, -20.15, -17.65, -6.7, -5.85, False),
                (90, -12.4, -9.85, -6.7, -5.85, False),
                (-90, 17.6, 20.1, -7.75, -6.55, True),
                (-90, 9.9, 12.55, -7.3, -6.55, True),
            ):
                with b.at(turn=turn):
                    c = X if turn == 0 else 0
                    m = (m0 + m1) / 2
                    run = {0: (Y + 20.95), 90: 5.85 - X, -90: X + 6.55}[turn]
                    s = (446.7 - z) / run
                    h = 1.35
                    back = edge + h / s
                    b.face([(m0, front, z), (m1, front, z), (m, front + 0.95, z + h)], OLD)
                    b.face([(m1, front, z), (m1, edge, z), (m, back, z + h), (m, front + 0.95, z + h)], OLD)
                    b.face([(m0, edge, z), (m0, front, z), (m, front + 0.95, z + h), (m, back, z + h)], OLD)
                    q = [(m0, edge), (m0, front), (m1, front), (m1, edge)]
                    b.face([(*p, z - 0.14) for p in q[::-1]], WOOD)
                    b.sweep(q, [(0, z - 0.14), (0, z)], OLD, closed=False)
                    finial(b, m, front + 0.95, z + h, 441.55, 0.27)
            for t, y, x in ((180, -18.75, -0.35), (0, -11.95, -0.35)):
                b.dormer(x, y, t, 441.6, 0.8, 0.75, 1.0, WOOD, CU, pitch=45, bars=None)
            for t, x, y in ((90, 3.45, -15.35), (270, -4.15, -15.35)):
                b.dormer(x, y, t, 441.6, 0.8, 0.75, 1.0, WOOD, CU, pitch=45, bars=None)
        else:
            b.flat(E, z, WOOD, up=False)
        b.lathe(
            X,
            Y,
            [(0.35, 446.2), (0.12, 447.4), (0.1, 448.2), (0.3, 448.45), (0.08, 448.75), (0, 451.0)],
            CU,
            b.pick(6, 4, 3),
        )
        b.lod or b.box(X - 1.1, Y - 0.03, 450.2, X + 0.9, Y + 0.03, 450.7, 'gold', bottom=True)


# --- north tower


def north_tower(b):
    x0, x1, y0, y1 = -5.4, 5.25, 10.65, 20.1
    low = Z0
    l = y1 - y0
    v = lambda y: y1 - y
    with b.part('north tower'):
        arch = lambda us, z, h, w=1.0: [few(O(u, z, w, h, 'arch', 0.85, DARK), 6) for u in us]
        three = lambda c: (c - 1.75, c, c + 1.75)
        a, c = (x1, y0), (x1, y1)
        b.wall(
            a,
            c,
            411.0,
            434.8,
            W,
            [
                *arch(three(4.7), 427.6, 4.3),
                O(4.7, 423.3, 0.35, 1.1, 'rect', 0.4, DARK),
                order(4.7, 416.5, 0.95, 3.6, 2.0, 4.5),
            ],
        )
        N = [
            O(5.3, 415.0, 4.9, 4.9, 'round', 0.6),
            O(5.3, 423.6, 0.9, 1.7, 'arch', 0.5, DARK),
            *arch([5.3 + 1.68 * (i - 1.5) for i in range(4)], 427.6, 4.3, 0.95),
        ]
        b.wall((x1, y1), (x0, y1), low, 434.8, W, N)
        rose(b, (x1, y1), (x0, y1), N[0], 12, 2.45, 0.62)
        b.wall(
            (x0, y1), (x0, y0), 411.0, 434.8, W, [*arch(three(4.75), 427.6, 4.3), O(3.6, 416.9, 0.9, 3.2, 'arch', 0.45)]
        )
        b.wall((x0, y0), (x1, y0), 412.0, 434.8, W, arch(three(5.35), 430.4, 1.9)) if b.lod else b.wall(
            (x0, y0), (x1, y0), 412.0, 434.8, W, arch((3.4, 7.3), 428.6, 3.3)
        )
        if b.lod == 0:
            for p, q, us in (
                ((x1, y0), (x1, y1), three(4.7)),
                ((x0, y1), (x0, y0), three(4.75)),
                ((x1, y1), (x0, y1), [5.3 + 1.68 * (i - 1.5) for i in range(4)]),
            ):
                P, _ = b.on_wall(p, q)
                d = us[1] - us[0]
                for i in range(len(us) + 1):
                    x, y, _ = P(us[0] + d * (i - 0.5), 0, 0.02)
                    colonnette(b, x, y, 427.5, 431.4, 0.2)
                for u in us:
                    hood(b, P, u, 431.4, 0.52, 0.22, 0.14, W, 6)
                b.sweep(
                    [P(us[0] - 1.2, 0)[:2], P(us[-1] + 1.2, 0)[:2]],
                    [(-0.05, 427.0), (0.25, 427.15), (0.25, 427.35), (-0.05, 427.5)],
                    W,
                    closed=False,
                )
    with b.part('north tower buttresses'):
        f = [
            (-2.35, 410.7, 411.2),
            (-1.95, 415.9, 416.6),
            (-1.5, 419.4, 419.9),
            (-1.25, 422.6, 423.0),
            (-1.08, 434.7, 434.7),
        ]
        with b.at(turn=180):
            for a, c, z, foot in ((4.2, 5.75, low, low), (-5.6, -3.85, low, low)):
                with b.at(y=-y1):
                    steps(b, a, c, 0.02, z, f[:4], foot, W)
                    steps(b, a + 0.12, c - 0.24, 0.02, 420.0, f[4:], None, W)
        w = [
            (-3.0, 403.0, 403.3),
            (-2.45, 410.4, 411.0),
            (-2.1, 415.9, 416.6),
            (-1.5, 419.4, 420.0),
            (-1.32, 422.6, 423.0),
            (-1.2, 434.7, 434.7),
        ]
        with b.at(x0, 19.1, turn=-90):
            steps(b, -0.95, 0.85, 0.02, low, w[:5], None, W)
            steps(b, -0.75, 0.75, 0.02, 420.0, w[5:], None, W)
        with b.at(x0, 11.35, turn=-90):
            steps(b, -0.6, 0.68, 0.02, 420.0, [(-0.95, 434.7, 434.7)], None, W)
        with b.at(x1, 11.6, turn=90):
            steps(b, -0.75, 0.75, 0.02, 411.0, [(-1.5, 419.4, 420.0), (-1.1, 434.7, 434.7)], None, W)
        with b.at(x1, 19.1, turn=90):
            steps(b, -0.9, 0.9, 0.02, 411.0, [(-1.5, 419.4, 420.0), (-1.1, 434.7, 434.7)], None, W)
        # stair turret, and the low room beside it
        a, c, d, e = (-7.55, 14.9), (-7.55, y0 + 0.05), (x0, y0 + 0.05), (x0, 14.9)
        b.wall(
            a,
            c,
            low,
            423.8,
            W,
            [O(2.0, z, 0.28, 1.0, 'rect', 0.3, DARK) for z in (406.0, 411.0, 416.0, 420.5)] if b.lod == 0 else [],
        )
        b.wall(e, a, low, 423.8, W, gable=[(2.15, 424.28), (0.0, 427.0)])
        b.wall(c, d, 412.0, 423.8, W, gable=[(2.15, 427.0), (0.0, 424.28)])
        b.face([(-8.0, 14.93, 423.75), (-8.0, y0 + 0.02, 423.75), (x0, y0 + 0.02, 427.05), (x0, 14.93, 427.05)], W)
        b.lod or b.sweep([(-8.0, 14.93), (-8.0, y0 + 0.02)], [(-0.5, 423.6), (0, 423.6), (0, 423.76)], W, closed=False)
        b.wall((-7.65, 18.3), (-7.65, 14.9), low, 410.4, W, [O(1.7, 404.0, 1.0, 3.0, 'arch', 0.4)])
        b.face([(-8.05, 18.3, 410.3), (-8.05, 14.9, 410.3), (x0, 14.9, 412.4), (x0, 18.3, 412.4)], OLD)
        b.lod or b.face([(-8.05, 14.9, 410.15), (-8.05, 18.3, 410.15), (-7.65, 18.3, 410.15), (-7.65, 14.9, 410.15)], W)
        b.lod or b.face([(-8.05, 18.3, 410.15), (-8.05, 14.9, 410.15), (-8.05, 14.9, 410.32), (-8.05, 18.3, 410.32)], W)
    out = [
        (-5.52, 21.18),
        (-4.32, 21.18),
        (-4.32, y1),
        (4.09, y1),
        (4.09, 21.18),
        (5.36, 21.18),
        (5.36, 20.0),
        (6.35, 20.0),
        (6.35, 18.2),
        (x1, 18.2),
        (x1, 12.35),
        (6.35, 12.35),
        (6.35, y0),
        (-6.35, y0),
        (-6.35, 11.95),
        (x0, 11.95),
        (x0, 18.35),
        (-6.6, 18.35),
        (-6.6, 19.85),
        (-5.52, 19.85),
    ][::-1]
    with b.part('north tower gallery'):
        if b.lod == 0:
            for z in (422.7, 426.0):
                course(b, out, z, 0.16, 0.32, True, W)
            for z in (411.0, 416.1, 419.5):
                course(b, [(x1, 12.4), (x1, 18.1)], z, 0.16, 0.32, False, W)
        o = out if b.lod == 0 else [(-6.4, y0), (6.3, y0), (6.3, 21.0), (-6.4, 21.0)]
        b.sweep(
            o,
            [(-0.05, 433.6), (0.12, 433.7), (0.35, 434.35), (0.5, 434.7), (0.5, 434.92), (0.0, 434.95)]
            if b.lod == 0
            else [(-0.05, 434.0), (0.5, 434.6), (0.5, 434.92), (0.0, 434.95)],
            W,
        )
        b.flat(o, 434.93, W)
        rail = [
            ((-4.2, y1 + 0.12), (4.0, y1 + 0.12)),
            ((x1 + 0.12, 12.4), (x1 + 0.12, 18.1)),
            ((4.7, y0 + 0.1), (-4.7, y0 + 0.1)),
            ((x0 - 0.12, 18.3), (x0 - 0.12, 12.0)),
        ]
        for a, c in rail:
            if b.lod:
                b._bar(b.on_wall(a, c)[0], 0, math.dist(a, c), 434.9, 436.3, 0.25, W)
                continue
            P, k = b.on_wall(a, c)
            b._bar(P, 0, k, 434.9, 435.1, 0.34, W)
            b._bar(P, 0, k, 436.05, 436.3, 0.34, W)
            n = int(k / 0.8)
            for i in range(n):
                x, y, _ = P(k * (i + 0.5) / n, 0)
                b.lathe(x, y, [(0.12, 435.05), (0.1, 436.1)], W, 4, 1, phase=math.pi / 4)
        g = 4.25
        Y0, Y1 = 11.6, 19.15
        q = [(-g, Y0), (g + 0.1, Y0), (g + 0.1, Y1), (-g, Y1)]
        for i in range(4):
            a, c = q[i], q[(i + 1) % 4]
            k = math.dist(a, c) / 2
            b.wall(
                a, c, 434.9, 439.2, W, [few(O(k + 1.75 * j, 435.95, 1.0, 2.05, 'arch', 0.35), 5) for j in (-1, 0, 1)]
            )
        b.lod or b.sweep(
            q, [(-0.05, 438.6), (0.12, 438.7), (0.16, 439.0), (0.4, 439.3), (0.4, 439.4), (0.0, 439.45)], W
        )
        # corner turrets
        for cx, cy, sx, sy in ((-5.3, 19.75, -1, 1), (5.3, 19.75, 1, 1), (5.3, 11.4, 1, -1), (-5.3, 11.4, -1, -1)):
            ax = 6.55 if sx < 0 else 6.4
            ox = (cx + sx * 0.25, sx * ax)
            hy = 0.72
            if b.lod:
                b.box(
                    min(sx * 4.4, sx * ax),
                    min(cy - 1.0, cy + 1.0),
                    434.9,
                    max(sx * 4.4, sx * ax),
                    max(cy - 1.0, cy + 1.0),
                    438.7,
                    W,
                )
                pinnacle(b, cx, cy, 438.6, 442.6, 1.3, W, 45)
                continue
            south = sy < 0
            boxes = [(sx * 5.35, sx * ax, (18.4, 19.85) if not south else (y0 + 0.02, 12.0), 'x')] + (
                [(sx * 4.25, sx * 5.4, (19.85, 21.15), 'y')] if not south else []
            )
            for p, k, (r, s), way in boxes:
                p, k = sorted((p, k))
                r0 = [(p, r), (k, r), (k, s), (p, s)]
                for i in range(4):
                    a, c = r0[i], r0[(i + 1) % 4]
                    m = math.dist(a, c)
                    b.wall(
                        a,
                        c,
                        434.9,
                        438.65,
                        W,
                        [few(O(m / 2, 435.7, 0.36, 2.0, 'arch', 0.3, DARK), 4)] if m > 1.2 else [],
                    )
                b.sweep(r0, [(-0.05, 438.4), (0.1, 438.5), (0.1, 438.68), (-0.1, 438.75)], W)
                b.flat(r0, 438.72, W)
                X, Y = (p + k) / 2, (r + s) / 2
                for i, j in ((-1, -1), (1, -1), (1, 1), (-1, 1)):
                    pinnacle(b, X + i * (k - p) * 0.34, Y + j * (s - r) * 0.34, 438.7, 441.25, 0.4, W, 45)
            b.box(cx - 0.55, cy - 0.55, 434.9, cx + 0.55, cy + 0.55, 439.4, W)
            pinnacle(b, cx, cy, 439.3, 442.65, 0.9, W, 45, 0.15)
    with b.part('north tower roof'):
        k = [(4.72, 4.07, 439.4), (3.9, 3.4, 440.05), (0.1, 0.1, 448.5)]
        b.rings(
            [[(0.02 + i * u, 15.38 + j * v, z) for i, j in ((-1, -1), (1, -1), (1, 1), (-1, 1))] for u, v, z in k], TILE
        )
        b.flat(rect(-4.68, 11.33, 4.72, 19.43), 439.4, W, up=False)
        b.lathe(
            0.02, 15.38, [(0.34, 447.8), (0.14, 449.0), (0.32, 449.5), (0.08, 449.9), (0, 451.3)], CU, b.pick(6, 4, 3)
        )


# --- the portico in the west, with its dome


def portico(b):
    CX = -52.65
    H = 13.1
    T = 413.65
    with b.part('portico columns'):
        for y in (2.23, 6.15, 10.05):
            for s in (1, -1):
                b.box(CX - 0.95, s * y - 0.95, 400.4, CX + 0.95, s * y + 0.95, 401.15, W, top=b.lod == 0)
                b.column(CX, s * y, 401.15 if b.lod == 0 else 400.4, T + 0.03, 0.66, W, 'corinthian', 12)
    with b.part('portico walls'):
        B = -47.9
        a, c = (B, 11.3), (B, -11.3)
        u = lambda y: 11.3 - y
        door = [O(u(0.0), 401.0, 3.2, 7.1, 'rect', 0.35, 'door', frame=(0.75, 0.12), head='cornice')]
        sides = [
            o
            for s in (1, -1)
            for o in (
                O(u(s * 8.05), 401.0, 1.95, 4.4, 'rect', 0.3, 'door', frame=(0.3, 0.08)),
                O(u(s * 8.05), 407.6, 1.95, 2.7, 'rect', 0.3, 'glass', frame=(0.3, 0.08)),
            )
        ]
        b.wall(a, c, 400.4, T + 0.3, M, door + sides)
        if b.lod == 0:
            for y in (5.3, -5.3, 10.6, -10.6):
                b.pilaster(a, c, u(y), 1.25, 400.5, T, 0.5, M, 'corinthian')
        b.face(
            [
                (CX + 0.6, 11.35, T + 0.25),
                (B - 0.05, 11.35, T + 0.25),
                (B - 0.05, -11.35, T + 0.25),
                (CX + 0.6, -11.35, T + 0.25),
            ],
            M,
        )  # the ceiling
        for s in (1, -1):
            with b.at(mirror=False) if s < 0 else b.at(turn=180, mirror=True):  # built at the south
                ground = Z0
                p = [(-52.2, -11.3), (-52.2, -H), (-39.2, -H), (-39.2, -11.8)]
                b.wall((B, -11.3), (-52.2, -11.3), 400.4, T + 0.3, M)
                b.wall(p[0], p[1], ground, T, M)
                w = O(
                    6.5, 405.0, 2.0, 4.9, 'rect', 0.4, 'glass', frame=(0.45, 0.14), head='arched', sill=(0.7, 0.45, 0.4)
                )
                b.wall(p[1], p[2], ground, T, M, [w] if s > 0 else [])
                b.wall(p[2], p[3], ground, T, M)
                for x in (-51.5, -48.6, -42.8, -39.95) if s > 0 else (-51.5,):
                    b.pilaster(p[1], p[2], x + 52.2, 1.3, 400.5, T, 0.2, M, 'corinthian')
                b.pilaster(p[0], p[1], 0.9, 1.3, 400.5, T, 0.2, M, 'corinthian')
                b.band(p, ground, 400.5, 0.55, M, closed=False)
    with b.part('portico entablature'):
        b.face([(CX - 0.1, 10.95, T), (CX + 0.65, 10.95, T), (CX + 0.65, -10.95, T), (CX - 0.1, -10.95, T)], M)
        b.wall((CX + 0.65, -11.3), (CX + 0.65, 11.3), T, T + 0.3, M)
        path = [
            (-39.0, H + 0.1),
            (-52.65, H + 0.1),
            (-52.65, 10.95),
            (CX - 0.62, 10.95),
            (CX - 0.62, -10.95),
            (-52.65, -10.95),
            (-52.65, -H - 0.1),
            (-39.0, -H - 0.1),
        ]
        prof = (
            [
                (-0.52, T),
                (0.0, T),
                (0.03, T + 0.55),
                (0.12, T + 0.62),
                (0.05, T + 0.7),
                (0.05, T + 1.75),
                (0.35, T + 2.0),
                (1.15, T + 2.2),
                (1.35, T + 2.75),
                (0.0, T + 2.85),
            ]
            if b.lod == 0
            else [(-0.52, T), (0.0, T), (0.0, T + 1.95), (1.35, T + 2.25), (1.35, T + 2.75), (0.0, T + 2.85)]
        )
        b.sweep(path, prof, M, closed=False)
        b.wall((-39.0, -H - 0.1), (-39.0, H + 0.1), T, T + 2.8, M)
        b.sweep(
            [(-39.0, -H - 0.1), (-39.0, H + 0.1)],
            [(0, T + 2.0), (1.0, T + 2.3), (1.0, T + 2.75), (0, T + 2.85)],
            M,
            closed=False,
        )
        if b.lod == 0:  # the blocks under the cornice
            for s in (1, -1):
                for i in range(11):
                    y = s * 0.96 * (i + 0.5)
                    b.box(CX - 1.55, y - 0.2, T + 2.0, CX - 0.6, y + 0.2, T + 2.25, M, top=False, bottom=True)
    with b.part('pediment'):
        F, e, zt, t = CX - 0.5, 11.9, 422.2, 0.43
        ze = T + 2.72
        peak = lambda y: zt - t * abs(y)
        b.face([(F, -e, ze), (F, e, ze), (F, 0, zt - 0.4)][::-1], M)
        for s in (1, -1):
            g = [
                (F - 1.55, s * e, peak(e) - 0.75),
                (F - 1.55, 0, zt - 0.75),
                (F - 1.55, 0, zt),
                (F - 1.55, s * e, peak(e)),
            ]
            b.face(g[::s], M)
            b.face(
                [
                    (F - 1.55, s * e, peak(e) - 0.75),
                    (F, s * e, peak(e) - 0.75),
                    (F, 0, zt - 0.75),
                    (F - 1.55, 0, zt - 0.75),
                ][::s],
                M,
            )
            b.face([(F - 1.55, s * e, peak(e)), (F - 1.55, 0, zt), (-47.0, 0, zt), (-47.0, s * e, peak(e))][::s], OLD)
            b.face(
                [
                    (F - 1.55, s * e, peak(e) - 0.75),
                    (F - 1.55, s * e, peak(e)),
                    (-50.0, s * e, peak(e)),
                    (-50.0, s * e, peak(e) - 0.75),
                ][::s],
                M,
            )
            if b.lod == 0:
                for i in range(11):
                    y = 0.5 + 1.0 * i
                    b.box(
                        F - 1.05,
                        min(s * y, s * (y + 0.4)),
                        peak(y + 0.2) - 1.04,
                        F + 0.02,
                        max(s * y, s * (y + 0.4)),
                        peak(y + 0.2) - 0.72,
                        M,
                        top=False,
                        bottom=True,
                    )
                b.beam((F - 0.12, s * (e - 1.6), peak(e - 1.6) - 1.12), (F - 0.12, 0, zt - 1.12), 0.3, 0.2, M)
        if b.lod == 0:  # the arms
            q = [(-0.85, 420.0), (0.85, 420.0), (0.9, 418.9), (0.55, 418.0), (0, 417.4), (-0.55, 418.0), (-0.9, 418.9)]
            b.face([(F - 0.22, -y, z) for y, z in q][::1], 'bronze') if False else shield(b, F, q)
    with b.part('portico roof'):
        x0, x1, y1, z = -54.0, -38.0, 14.4, 416.4
        X = (x0 + x1) / 2
        r = 8.0
        k = 0.48
        P = [(x0, -y1, z), (x1, -y1, z), (x1, y1, z), (x0, y1, z)]
        A, B2 = (X, -y1 + r, z + r * k), (X, y1 - r, z + r * k)
        b.face([P[0], P[1], A], OLD)
        b.face([P[1], P[2], B2, A], OLD)
        b.face([P[2], P[3], B2], OLD)
        b.face([P[3], P[0], A, B2], OLD)
    with b.part('dome'):
        m = b.pick(20, 14, 10)
        C = -45.95
        se = lambda a, rx, ry, p: (
            C + rx * math.copysign(abs(math.cos(a)) ** p, math.cos(a)),
            ry * math.copysign(abs(math.sin(a)) ** p, math.sin(a)),
        )
        R = (
            [
                (3.0, 7.65, 418.5, 0.6),
                (3.0, 7.65, 422.0, 0.6),
                (3.15, 7.85, 422.1, 0.6),
                (3.15, 7.85, 422.3, 0.6),
                (2.45, 7.1, 422.45, 0.7),
                (2.4, 7.0, 423.0, 0.7),
                (2.7, 7.25, 423.1, 0.7),
                (2.7, 7.25, 423.35, 0.7),
                (2.1, 6.65, 423.45, 0.8),
                (2.1, 6.6, 423.8, 0.8),
                (2.35, 6.8, 423.9, 0.8),
                (2.35, 6.8, 424.05, 0.8),
                (2.05, 6.5, 424.1, 1.0),
            ]
            if b.lod == 0
            else [(3.0, 7.65, 418.5, 0.6), (3.0, 7.65, 422.3, 0.6), (2.3, 6.8, 422.5, 0.8), (2.05, 6.5, 424.1, 1.0)]
        )
        b.rings([[(*se(2 * math.pi * i / m, rx, ry, p), z) for i in range(m)] for rx, ry, z, p in R], LEAD, crease=30)
        D = [
            (2.05 * math.cos(t), 6.5 * math.cos(t), 424.1 + 4.3 * math.sin(t))
            for t in [math.pi / 2 * i / b.pick(7, 4, 3) for i in range(b.pick(7, 4, 3))]
        ]
        rings = [
            [(C + rx * math.cos(2 * math.pi * i / m), ry * math.sin(2 * math.pi * i / m), z) for i in range(m)]
            for rx, ry, z in D
        ]
        b.rings(rings, LEAD, crease=40)
        top = rings[-1]
        b.add([*top, (C, 0, 428.4)], [(i, (i + 1) % m, m) for i in range(m)], LEAD, 40)
    with b.part('steps'):
        b.stairs((-53.55, 10.9), (-53.55, -10.9), 399.72, 400.55, 1.75, W, 5)
        b.stairs((-56.7, 10.9), (-56.7, -10.9), 398.75, 399.72, 2.1, W, 5)
        b.box(-56.75, -10.9, 398.0, -53.5, 10.9, 399.72, W)
        b.box(-53.6, -13.6, 398.0, -47.8, 13.6, 400.55, W)
        [b.box(-55.3, min(s * 10.9, s * 13.6), 398.0, -53.5, max(s * 10.9, s * 13.6), 400.7, W) for s in (1, -1)]


def shield(b, F, q):
    """The coat of arms in the pediment's field, a raised shield."""
    p = [(F - 0.25, y, z) for y, z in q]
    b.face(p, 'bronze')
    for i in range(len(p)):
        (x, y, z), (_, v, w) = p[i], p[(i + 1) % len(p)]
        b.face([(x, y, z), (F, y, z), (F, v, w), (x, v, w)], M)


# --- the Gothic chapel of the Maccabees


def chapel(b):
    x0, x1, y0, y1 = -50.1, -30.35, -21.75, -10.75
    low = Z0
    K, L = (-34.0, y0), (x1, -18.2)
    Y = -16.5
    with b.part('chapel'):
        a, c = (x0, y0), K
        u = lambda x: x - x0
        w = [tracery(u(x), 405.95, 2.35, 8.1) for x in (-46.4, -40.75)] + [tracery(u(-35.85), 405.95, 1.35, 8.1)]
        b.wall(a, c, low, 417.4, M, w)
        P, _ = b.on_wall(a, c)
        [lights(b, P, q, k, 416.4) for q, k in zip(w, (3, 3, 2))]
        l = math.dist(K, L)
        w = [tracery(l / 2, 405.95, 1.8, 8.1)]
        b.wall(K, L, low, 417.4, M, w)
        lights(b, b.on_wall(K, L)[0], w[0], 2, 416.4)
        w = [tracery(2.3, 405.95, 1.8, 7.4)]
        b.wall(L, (x1, y1), low, 417.4, M, w)
        lights(b, b.on_wall(L, (x1, y1))[0], w[0], 2, 415.6)
        a, c = (x0, -11.0), (x0, y0)
        v = lambda y: -11.0 - y
        w = [tracery(v(-16.45), 405.4, 2.95, 8.4)]
        b.wall(a, c, low, 417.4, M, w)
        lights(b, b.on_wall(a, c)[0], w[0], 4, 416.5)
        ring = [(x0, -11.0), (x0, y0), K, L, (x1, y1)]
        b.sweep(
            ring,
            [(-0.05, 416.6), (0.12, 416.75), (0.2, 417.1), (0.42, 417.3), (0.42, 417.5), (-0.1, 417.75)],
            M,
            closed=False,
        )
        course(b, ring[1:], 405.55, 0.25, 0.4)
        # the low storey under the roof
        up = [(x0, y1), (x0, y0 + 0.15), (K[0] + 0.05, y0 + 0.15), (L[0] - 0.12, L[1] + 0.05), (x1 - 0.12, y1)]
        for i in range(5):
            a, c = up[i], up[(i + 1) % 5]
            l = math.dist(a, c)
            w = [
                O(q, 418.05, 0.55, 1.0, 'rect', 0.25) for q in ({0: [9.6], 1: [3.4, 9.1, 14.3], 2: [l / 2]}.get(i, []))
            ]
            b.wall(a, c, 417.4 if i != 4 else 413.0, 419.5, M, w, gable=None)
        b.sweep(up[1:], [(-0.05, 419.0), (0.15, 419.1), (0.6, 419.37), (0.76, 419.56), (-0.1, 419.62)], M, closed=False)
        b.sweep([up[4], up[0]], [(-0.05, 419.1), (0.3, 419.45), (0.3, 419.53), (-0.1, 419.62)], M, closed=False)
    with b.part('chapel gable'):
        g = [(-10.85, 419.5), (-10.85, 420.1), (Y, 427.95), (-22.05, 420.1), (-22.05, 419.5)]
        f, k = x0, x0 + 0.75
        P, l = b.on_wall((x0, -10.85), (x0, -22.05))
        b.wall(
            (x0, -10.85),
            (x0, -22.05),
            419.5,
            420.1,
            M,
            [O(l / 2, 420.35, 0.95, 1.5, 'rect', 0.3)],
            gable=[(l / 2, 427.95)],
        )
        b.face([(k, y, z) for y, z in g], M)
        for (y, z), (v, w) in zip(g, g[1:]):
            b.face([(f, y, z), (k, y, z), (k, v, w), (f, v, w)][::-1], M)
        b.sweep(
            [(x0, -10.75), (x0, -22.0)],
            [(-0.05, 419.0), (0.15, 419.1), (0.55, 419.4), (0.55, 419.6), (0.0, 419.7)],
            M,
            closed=False,
        )
        b.box(x0 - 0.05, Y - 0.35, 427.0, x0 + 0.65, Y + 0.35, 428.3, M)
        b.lod or b.box(x0 + 0.2, Y - 0.09, 428.3, x0 + 0.4, Y + 0.09, 429.5, W)
        b.lod or b.box(x0 + 0.2, Y - 0.42, 428.85, x0 + 0.4, Y + 0.42, 429.05, W, bottom=True)
    with b.part('chapel roof'):
        X = x0 + 0.7
        r = [(-22.35, 419.55), (-20.7, 421.0), (Y, 427.15)]
        e = [(X, -22.33), (-33.85, -22.33), (-29.85, -18.45), (-29.85, -10.45), (X, -10.45)]
        m = [(X, -20.7), (-34.6, -20.7), (-31.6, -17.7), (-31.6, -12.3), (X, -12.3)]
        T = (-36.0, Y, 427.15)
        S = (X, Y, 427.15)
        for i in range(4):
            b.face([(*e[i], 419.55), (*e[i + 1], 419.55), (*m[i + 1], 421.0), (*m[i], 421.0)], OLD)
        b.face([(*m[0], 421.0), (*m[1], 421.0), T, S], OLD)
        b.face([(*m[1], 421.0), (*m[2], 421.0), T], OLD)
        b.face([(*m[2], 421.0), (*m[3], 421.0), T], OLD)
        b.face([(*m[3], 421.0), (*m[4], 421.0), S, T], OLD)
        for x in (-45.0, -39.5):
            b.box(x - 0.72, -13.5, 419.8, x + 0.72, -11.75, 422.3, OLD)
        if b.lod == 0:
            b.beam((X, Y, 427.12), T, 0.3, 0.14, CU, caps=False)
            for i in (1, 2, 3):
                p = e[i]
                a = math.atan2(p[1] - Y, p[0] + 36.0)
                b.seam(
                    [(*p, 419.6), (*m[i], 421.03), T],
                    0.26,
                    0.08,
                    CU,
                    lambda q, a=a: (math.cos(a) * 0.7, math.sin(a) * 0.7, 0.7),
                )
    with b.part('chapel buttresses'):
        f = [(-1.75, 409.0, 409.6), (-1.55, 412.6, 412.6), (-0.95, 416.4, 417.5)]
        for x in (-49.2, -43.5, -37.9):
            with b.at(x, y0):
                steps(b, -0.65, 0.65, 0.02, low, [(-1.95, 405.4, 405.8), *f], foot=low if x < -49 else None)
                saddle(b, -0.65, 0.65, -1.72, -0.9, 412.6, 0.95)
                b.box(-0.45, -0.25, 417.6, 0.45, 0.2, 418.9, M)
        for (x, y), t in ((K, 22), (L, 68)):
            with b.at(x, y, turn=t):
                steps(b, -0.65, 0.65, 0.25, low, [(-1.95, 405.4, 405.8), *f])
                saddle(b, -0.65, 0.65, -1.72, -0.9, 412.6, 0.95)
        with b.at(x0, -20.75, turn=-90):
            steps(
                b, -0.72, 0.72, 0.02, low, [(-2.05, 405.0, 405.4), (-1.9, 412.6, 413.2), (-1.5, 416.4, 418.0)], foot=low
            )
        # the stair turret in the corner to the nave
        q = rect(-33.0, -15.0, -30.0, -11.8)
        b.box(-33.0, -15.0, 413.0, -29.95, -11.8, 420.7, M)
        X, Y2 = -31.75, -13.45
        if b.lod == 0:
            b.sweep(q, [(-0.05, 420.3), (0.15, 420.4), (0.15, 420.7), (-0.05, 420.75)], M)
            for a, c in zip(q, q[1:] + q[:1]):
                P, l = b.on_wall(a, c)
                b._bar(P, 0, l, 421.35, 421.55, 0.18, M)
                [b._bar(P, max(0, l * i / 3 - 0.1), min(l, l * i / 3 + 0.1), 420.7, 421.4, 0.16, M) for i in range(4)]
        b.lathe(
            X,
            Y2,
            [(0.95, 420.6), (0.95, 422.9), (1.12, 423.05), (0.95, 423.3), (0.07, 427.3)]
            if b.lod == 0
            else [(0.95, 420.6), (0.95, 423.1), (0, 427.3)],
            M,
            b.pick(8, 6, 4),
            1,
            phase=math.pi / 8,
        )
        b.lod or b.lathe(X, Y2, [(0.07, 427.2), (0.2, 427.5), (0, 427.95)], M, 4)


def tracery(u, z, w, h):
    return O(u, z, w, h, 'pointed', 0.65, rise=w * 0.82)


def ogee(b, P, q, top):
    """The hood of a chapel window: a raised moulding round the pointed head, drawn up to a finial at height top."""
    if b.lod:
        return
    r = q.w / 2 + 0.3
    s = q.z + q.h - q.rise
    h = q.rise + 0.35
    line = [
        (r, s - 0.3),
        (r, s),
        (r * 0.87, s + h * 0.42),
        (r * 0.54, s + h * 0.8),
        (r * 0.22, s + h * 1.06),
        (0.08, top - 0.55),
    ]
    for m in (1, -1):
        A = [
            [
                P(q.u + m * (u + d * (0.95 if i < 5 else 0.3)), z + (d * 0.35 if 1 < i < 5 else 0), o)
                for i, (u, z) in enumerate(line)
            ]
            for d, o in ((0, 0.0), (0, 0.2), (0.24, 0.2), (0.24, 0.0))
        ]
        for p, g in zip(A, A[1:]):
            for i in range(5):
                b.face([p[i], g[i], g[i + 1], p[i + 1]][::m], M)
        b.face([A[k][0] for k in (0, 3, 2, 1)][::m], M)
    x, y, _ = P(q.u, 0, 0.12)
    b.lathe(
        x,
        y,
        [(0, top - 0.8), (0.1, top - 0.7), (0.32, top - 0.4), (0.12, top - 0.2), (0, top)],
        M,
        4,
        1,
        phase=math.pi / 4,
    )


def lights(b, P, q, n=3, top=0):
    """Mullions and foils in the head of a pointed window."""
    if b.lod:
        return
    if top:
        ogee(b, P, q, top)
    k = 0.11
    w = (q.w - k * (n + 1)) / n
    s = q.z + q.h - q.rise
    holes = []
    for i in range(n):
        u = q.u - q.w / 2 + k + w / 2 + i * (w + k)
        holes.append(
            [
                (u - w / 2, q.z + 0.05),
                (u + w / 2, q.z + 0.05),
                (u + w / 2, s - 0.25),
                (u, s + 0.2),
                (u - w / 2, s - 0.25),
            ]
        )
    for u, z in ((-0.21, 0.33), (0.21, 0.33), (0, 0.66)):
        holes.append(circle(q.u + u * q.w, s + z * q.rise, 0.15 * q.w, 6))
    quilt(b, P, q, holes, -0.38)


# --- from far away


def far(b):
    """Everything as plain bodies: walls with their roofs, towers, spire, dome and the six columns."""

    def hall(ring, z0, z1, mat=M):
        b.prism(ring, z0, z1, mat, top=False)

    def shed(x0, x1, y0, y1, z0, z1, mat=OLD):
        b.face([(x0, y0, z0), (x1, y0, z0), (x1, y1, z1), (x0, y1, z1)][:: 1 if y1 > y0 else -1], mat)

    with b.part('far'):
        # nave, transept, choir
        for s in (1, -1):
            a, c = (-44.0, s * 6.6), (-5.0, s * 6.6)
            b.wall(*((a, c) if s < 0 else (c, a)), 414.0, 422.3, M)
            b.face([(-44.0, -s * 6.6, 422.3), (-1.5, -s * 6.6, 422.3), (-1.5, 0, 428.45), (-44.0, 0, 428.45)][::s], OLD)
            for t in (1, -1):
                b.face(
                    [(t * 5.45, s * 10.8, 422.2), (t * 5.45, 0, 422.2), (0, 0, 430.2), (0, s * 10.8, 430.2)][:: -s * t],
                    OLD,
                )
            for x in (5.1, -5.05):
                a, c = (x, s * 6.0), (x, s * 10.9)
                b.wall(*((a, c) if (x > 0) == (s > 0) else (c, a)), 412.5, 422.2, M)
            # aisle
            x0 = -39.3 if s > 0 else -32.45
            a, c = (x0, s * 12.15), (-7.5, s * 12.15)
            b.wall(*((a, c) if s < 0 else (c, a)), Z0, 413.0, M)
            shed(x0, -5.0, s * 12.6, s * 6.0, 413.0, 416.05)
            for x in (-22.35, -13.35):
                b.box(x - 0.75, min(s * 13.9, s * 10.4), Z0, x + 0.75, max(s * 13.9, s * 10.4), 415.8, M)
        b.wall((-32.45, -6.0), (-32.45, -11.5), 412.0, 413.5, M, gable=[(0.0, 416.05)])
        b.flat(rect(-39.3, -10.9, -32.4, -6.0), 414.8, LEAD)
        b.face(
            [(-44.0, 6.6, 418.0), (-44.0, -6.6, 418.0), (-44.0, -6.6, 422.3), (-44.0, 0, 428.45), (-44.0, 6.6, 422.3)],
            M,
        )
        line = g = [(5.0, -6.45), *offset(APSE, 0.35, False), (5.0, 6.45)]
        T = (12.9, 0, 430.2)
        for a, c in zip(line, line[1:]):
            b.wall(a, c, Z0, 422.2, M)
        for a, c in zip(g[1:-1], g[2:-1]):
            b.face([(*a, 422.2), (*c, 422.2), T], OLD)
        for s in (1, -1):
            b.face([(4.5, s * -6.45, 422.2), (g[6][0], s * -6.45, 422.2), T, (0, 0, 430.2)][::s], OLD)
        # side chapels
        for s, k in ((-1, 9.1), (1, 9.3)):
            a, c = (k, s * 20.05), (k, s * 6.0)
            b.wall(*((a, c) if s < 0 else (c, a)), Z0, 412.4, M)
            a, c = (5.0, s * 20.05), (k, s * 20.05)
            b.wall(
                *((a, c) if s < 0 else (c, a)), Z0, 412.4, M, gable=[(0.0, 415.45)] if s < 0 else [(k - 5.0, 415.45)]
            )
            b.face(
                [(k, s * 6.0, 412.4), (k, s * 20.05, 412.4), (5.0, s * 20.05, 415.45), (5.0, s * 6.0, 415.45)][::s], OLD
            )
        b.box(9.2, 6.0, Z0, 13.35, 12.35, 410.6, M)
        b.face([(13.35, 6.0, 410.6), (13.35, 12.35, 410.6), (9.25, 12.35, 412.0), (9.25, 6.0, 412.0)], OLD)
        b.face([(13.35, 12.35, 410.6), (9.25, 12.35, 410.6), (9.25, 12.35, 412.0)], M)
    with b.part('far towers'):
        # south
        b.box(-5.75, -20.1, Z0, 5.2, -10.75, 438.12, W, top=False)
        X, Y = -0.35, -15.35
        E = [(-6.55, -20.95), (5.85, -20.95), (5.85, -9.8), (-6.55, -9.8)]
        b.pyramid(E, 438.12, 446.7, OLD, at=(X, Y))
        b.flat(E, 438.1, WOOD, up=False)
        for x, y in ((-5.1, -21.0), (4.3, -21.0)):
            b.box(x - 0.7, y, Z0, x + 0.7, -20.0, 435.0, W)
        b.box(-7.75, -15.15, Z0, -5.7, -10.75, 424.3, W, top=False)
        b.face([(-7.9, -10.7, 424.4), (-7.9, -15.2, 424.4), (-5.75, -15.2, 427.0), (-5.75, -10.7, 427.0)], CU)
        # north
        b.box(-5.4, 10.65, Z0, 5.25, 20.1, 434.9, W, top=False)
        b.box(-5.9, 10.6, 434.3, 5.8, 21.1, 434.93, W, bottom=True)
        b.box(-4.25, 11.6, 434.9, 4.35, 19.15, 439.4, W, top=False)
        b.rings(
            [
                [(0.02 + i * u, 15.38 + j * v, z) for i, j in ((-1, -1), (1, -1), (1, 1), (-1, 1))]
                for u, v, z in ((4.72, 4.07, 439.4), (0.1, 0.1, 448.5))
            ],
            TILE,
        )
        b.flat(rect(-4.68, 11.33, 4.72, 19.43), 439.38, W, up=False)
        for x in (-4.85, 4.75):
            b.box(x - 0.7, 20.0, Z0, x + 0.7, 21.3, 434.4, W, top=False)
        b.box(-7.55, 10.7, Z0, -5.3, 14.9, 423.8, W, top=False)
        b.face([(-7.55, 14.9, 423.8), (-7.55, 10.7, 423.8), (-5.4, 10.7, 427.0), (-5.4, 14.9, 427.0)], W)
        b.face([(-5.4, 14.9, 423.8), (-7.55, 14.9, 423.8), (-5.4, 14.9, 427.0)], W)
        for x, y in ((-5.4, 19.8), (5.4, 19.8), (5.4, 11.5), (-5.4, 11.5)):
            b.lathe(x, y, [(0.95, 434.9), (0, 442.4)], W, 4, 1, phase=math.pi / 4)
        b.box(-7.65, 14.8, Z0, -5.3, 18.35, 410.4, W)
    with b.part('far spire'):
        b.lathe(-0.1, 0, [(4.35, 423.8), (4.1, 431.0), (2.5, 440.5), (0, 468.0)], CU, 32, 1, phase=0.0)
    with b.part('far portico'):
        T = 413.65
        b.box(-47.9, -13.1, Z0, -39.2, 13.1, 416.4, M, top=False)
        for s in (1, -1):
            b.box(-52.4, min(s * 11.3, s * 13.1), Z0, -47.8, max(s * 11.3, s * 13.1), 416.4, M, top=False)
            for y in (2.23, 6.15, 10.05):
                b.lathe(-52.65, s * y, [(0.68, 400.4), (0.62, T)], W, 3, 1, phase=0.0)
        b.box(-53.4, -13.3, T, -47.8, 13.3, 416.4, M, top=False, bottom=True)
        b.flat(rect(-54.0, -14.4, -38.0, 14.4), 416.38, M, up=False)
        b.box(-56.0, -11.5, Z0, -47.8, 11.5, 400.4, W)
        P = [(-54.0, -14.4, 416.4), (-38.0, -14.4, 416.4), (-38.0, 14.4, 416.4), (-54.0, 14.4, 416.4)]
        A, B = (-46.0, -6.4, 420.24), (-46.0, 6.4, 420.24)
        b.face([P[0], P[1], A], OLD)
        b.face([P[1], P[2], B, A], OLD)
        b.face([P[2], P[3], B], OLD)
        b.face([P[3], P[0], A, B], OLD)
        F = -54.7
        b.face([(F, -12.0, 416.4), (F, 12.0, 416.4), (F, 0, 422.2)][::-1], M)
        b.face([(F, -12.0, 416.39), (-53.9, -12.0, 416.39), (-53.9, 12.0, 416.39), (F, 12.0, 416.39)][::-1], M)
        for s in (1, -1):
            b.face([(F, s * 12.0, 416.4), (F, 0, 422.2), (-47.0, 0, 422.2), (-47.0, s * 12.0, 416.4)][::s], OLD)
        se = lambda rx, ry, z, m=8: [
            (-45.95 + rx * math.cos(2 * math.pi * i / m), ry * math.sin(2 * math.pi * i / m), z) for i in range(m)
        ]
        b.rings([se(3.0, 7.8, 418.5), se(2.9, 7.7, 422.2), se(1.5, 4.7, 427.0)], LEAD, crease=40)
        q = se(1.5, 4.7, 427.0)
        b.add([*q, (-45.95, 0, 428.3)], [(i, (i + 1) % 8, 8) for i in range(8)], LEAD, 40)
    with b.part('far chapel'):
        ring = [(-50.1, -10.75), (-50.1, -21.75), (-34.0, -21.75), (-30.35, -18.2), (-30.35, -10.75)]
        hall(ring, Z0, 419.55)
        r = [(-49.4, -22.3), (-33.85, -22.3), (-29.85, -18.45), (-29.85, -10.45), (-49.4, -10.45)]
        T, S = (-36.0, -16.5, 427.15), (-49.4, -16.5, 427.15)
        f = [(*p, 419.55) for p in r]
        b.flat(r, 419.53, M, up=False)
        b.face([f[0], f[1], T, S], OLD)
        b.face([f[1], f[2], T], OLD)
        b.face([f[2], f[3], T], OLD)
        b.face([f[3], f[4], S, T], OLD)
        g = [(-10.85, 419.5), (-16.5, 427.95), (-22.05, 419.5)]
        b.face([(-50.1, y, z) for y, z in g[::-1]], M)
        b.face([(-49.35, y, z) for y, z in g], M)
        for (y, z), (v, w) in zip(g, g[1:]):
            b.face([(-50.1, y, z), (-49.35, y, z), (-49.35, v, w), (-50.1, v, w)][::-1], M)
        for x in (-49.2, -43.5, -37.9):
            b.box(x - 0.6, -22.9, Z0, x + 0.6, -21.7, 415.8, M)
        b.box(-33.0, -15.0, 413.0, -29.95, -11.8, 420.7, M)
        b.lathe(-31.75, -13.45, [(0.9, 420.6), (0, 427.3)], M, 4, 1)
