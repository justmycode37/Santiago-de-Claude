"""ETH main building, Zürich: Gottfried Semper's polytechnic (1858–64) round two courts, Gustav Gull's rotunda and arms to the Rämistrasse (1915–24).

Own frame: x to the hill (Rämistrasse), y to the Tannenstrasse, (0, 0) on the axis from the Polyterrasse through the dome. The plan is the same on both
sides of that axis; walls, eaves, roofs and the dome's profile are measured in swissSURFACE3D, window axes and storeys read off photos (views/eth.json).
Heights: Polyterrasse 450.9, south side 452.8, north 453.4, belt course 461.2, eaves 472.4, flat roofs 477.1, dome 480.1–491.1, tip 500.5."""

import math
from shapely.geometry import Polygon, box as sbox
from kit.build import Opening as O, offset, rect

IGNORE = []

W, R, T, S = 'molasse', 'molasse-rustic', 'tile-brown', 'plaster'
FOOT, BELT, EAVES, FLAT, YE = 448.5, 461.2, 472.42, 477.07, -63.35
DX, STEP = 19.1, 15  # the dome's axis; columns and windows every 15°
COURTS = [(-38.0, -42.4, -1.15, -19.8), (-38.0, 18.6, -1.15, 41.5)]
EAST_AXES = [23.3 + 3.32 * k for k in range(11)]


# -- windows, all by their middle u and in metres above sea


def cellar(u):
    return O(u, 454.5, 1.35, 1.35, 'rect', 0.3)


def low(u):
    return O(u, 457.3, 1.5, 2.9, 'arch', 0.35)


def one(u, head='cornice'):
    return O(u, 462.1, 1.3, 2.45, 'rect', 0.3, bars=(2, (0.62,)), frame=(0.2, 0.07), head=head)


def two(u):
    return O(u, 467.0, 1.35, 2.5, 'rect', 0.3, bars=(2, (0.62,)))


def tall(u):
    return O(u, 462.4, 1.75, 3.45, 'arch', 0.35, bars=(2, (0.6,)), frame=(0.22, 0.07))


def short(u):
    return O(u, 467.6, 1.35, 2.5, 'rect', 0.3, bars=(2, (0.62,)))


def gull_low(u):
    return O(u, 456.9, 1.6, 3.2, 'arch', 0.4)


def gull_tall(u):
    return O(u, 462.35, 1.95, 3.9, 'arch', 0.4, bars=(2, (0.62,)))


def gull_top(u):
    return O(u, 467.75, 1.95, 2.6, 'rect', 0.35, bars=(2, (0.62,)))


SEMPER, SGRAFFITO, GULL = (
    ((cellar, low), (one, two)),
    ((cellar, low), (tall, short)),
    ((gull_low,), (gull_tall, gull_top)),
)


def front(b, a, c, at, kind, mat=W, corners=(), no_low=(), alone=False):
    """One wall of three storeys from a to c, windows at the places `at` along it (x or y); corners: 0, 1 the ends with dressed stones; alone: not so round the corner."""
    k = 0 if abs(c[0] - a[0]) > abs(c[1] - a[1]) else 1
    us = sorted(abs(v - a[k]) for v in at)
    lower, upper = kind
    free = [u for u in us if not any(abs(abs(v - a[k]) - u) < 0.1 for v in no_low)]
    if b.lod == 2:
        b.wall(a, c, FOOT, EAVES, W, [f(u) for f in lower + upper for u in us])
        return
    b.wall(a, c, FOOT, BELT, R, [f(u) for f in lower for u in free])
    b.wall(a, c, BELT, EAVES - 0.6, mat, [f(u) for f in upper for u in us])
    l = math.dist(a, c)
    over = 0 if alone else 0.1
    for e in corners:
        u0, u1 = (-over, 1.3) if e == 0 else (l - 1.3, l + over)
        b.block(a, c, u0, u1, BELT + 0.55, EAVES - 1.2, 0.1, W)


def portal(b, x, y):
    """The door of the long fronts, in a frame of its own under a slab."""
    a, c = (x - 2.35, y - 0.75), (x + 2.35, y - 0.75)
    b.wall(a, c, FOOT, BELT - 0.5, W, [O(2.35, 453.7, 2.5, 5.5, 'arch', 0.55, 'door', frame=(0.3, 0.08))])
    b.wall(c, (x + 2.35, y + 0.2), FOOT, BELT - 0.5, W)
    b.wall((x - 2.35, y + 0.2), a, FOOT, BELT - 0.5, W)
    b.box(x - 2.75, y - 1.15, BELT - 0.5, x + 2.75, y + 0.2, BELT + 0.15, W, bottom=True)
    if b.lod == 0:
        for s in (-1.95, 1.95):
            b.pilaster(a, c, 2.35 + s, 0.62, 453.4, BELT - 0.5, 0.14, W)
        for i in range(3):
            b.box(x - 2.9, y - 1.5 - 0.35 * i, 452.0, x + 2.9, y + 0.2, 453.5 - 0.2 * i, 'granite')


def half(b, north):
    """All walls and roofs south of the axis; the north side is built mirrored with the same numbers but for the middle of its front."""
    mid = 0.7 if north else 1.5
    wx = 57.0 if b.lod < 2 else 57.6
    ex = 58.2 if b.lod < 2 else 57.6
    e, w_, m0, m1 = 18.2, -57.95, -28.4, -11.4
    ym = -63.6 - mid
    line = (
        [(-52.2, -13), (-52.2, -50.1), (w_, -50.1), (w_, -63.6)]
        + ([(m0, -63.6), (m0, ym), (m1, ym), (m1, -63.6)] if north else [])
        + [
            (e, -63.6),
            (e, -59.1),
            (31.0, -59.1),
            (31.0, -75.0),
            (52.8, -75.0),
            (52.8, YE),
            (ex, YE),
            (ex, -42.05),
            (21.0, -42.05),
            (21.0, -14),
        ]
    )
    kind, mat = (SGRAFFITO, S) if north else (SEMPER, W)
    with b.part('Semper'):
        front(b, (-52.2, -14.0), (-52.2, -50.1), [-15.85 - 3.4 * k for k in range(10)], SEMPER)
        front(b, (-52.2, -50.1), (w_, -50.1), [-55.0], SEMPER, corners=(1,))
        a, c = (w_, -50.1), (w_, -63.6)
        front(b, a, c, [-56.85 - 4.1 * s for s in (-1, 1)], SEMPER, corners=(0, 1))
        if b.lod < 2:
            P, _ = b.on_wall(a, c)
            b.block(a, c, 5.75, 7.75, 461.9, 465.2, 0.12, W)
            b.block(a, c, 6.1, 7.4, 462.1, 464.55, 0.14, 'glass')
            b.block(a, c, 6.1, 7.4, 467.0, 469.5, 0.06, 'glass')
            b.block(a, c, 6.0, 7.5, 457.3, 460.0, 0.06, 'glass')
            if b.lod == 0:
                b.face([P(5.6, 465.2, 0.4), P(7.9, 465.2, 0.4), P(6.75, 465.95, 0.4)], W)
                b.add(
                    [
                        P(5.6, 465.2, 0),
                        P(5.6, 465.2, 0.4),
                        P(6.75, 465.95, 0.4),
                        P(6.75, 465.95, 0),
                        P(7.9, 465.2, 0.4),
                        P(7.9, 465.2, 0),
                    ],
                    [(0, 1, 2), (0, 2, 3), (3, 2, 4), (3, 4, 5)],
                    W,
                )
        wings = [[-39.95 + 3.25 * k for k in range(-3, 4)], [0.15 + 3.25 * k for k in range(-3, 4)]]
        front(b, (w_, -63.6), (-51.6, -63.6), [-54.9], (SEMPER[0], (lambda u: one(u, 'pediment'), two)), corners=(0, 1))
        front(b, (-51.6, -63.6), (m0, -63.6), wings[0], kind, mat)
        front(b, (m1, -63.6), (11.8, -63.6), wings[1], kind, mat)
        front(b, (11.8, -63.6), (e, -63.6), [15.1], (SEMPER[0], (lambda u: one(u, 'pediment'), two)), corners=(0, 1))
        front(b, (e, -63.6), (e, -59.1), [-61.3], SEMPER, corners=(0,))
        front(b, (e, -59.1), (31.0, -59.1), [21.2, 24.6, 28.0], SEMPER)
        a, c, x = (m0, ym), (m1, ym), -19.9
        g = [-23.95, -15.85] if north else [-26.2, -13.6]
        if north:
            front(b, a, c, [-23.95, -19.9, -15.85], kind, mat, corners=(0, 1), no_low=[-19.9], alone=True)
            [b.wall(p, q, FOOT, EAVES - 0.6, W) for p, q in (((m0, -63.6), a), (c, (m1, -63.6)))]
        else:
            middle(b, a, c)
        b.lod == 2 or portal(b, x, ym)
    with b.part('Gull'):
        front(b, (31.0, -59.1), (31.0, -75.0), [-61.3 - 3.9 * k for k in range(4)], GULL, corners=(1,), alone=True)
        five = [41.9 + 3.95 * k for k in range(-2, 3)]
        a, c = (31.0, -75.0), (52.8, -75.0)
        front(b, a, c, five, GULL)
        for k in range(6):
            b.pilaster(a, c, 1.025 + 3.95 * k, 0.95, BELT + 0.55, EAVES - 1.3, 0.3, W)
        front(b, (52.8, -75.0), (52.8, YE), [-72.7, -69.4, -66.1], GULL, corners=(0,), alone=True)
        front(b, (52.8, YE), (wx, YE), [55.4], GULL)
        five = [-52.7 + 3.8 * k for k in range(-2, 3)]
        a, c = (57.6, YE), (57.6, -42.05)
        front(b, a, c, five, GULL)
        if b.lod < 2:  # six half columns from the first floor to the eaves
            for k in range(6):
                y = -52.7 + 3.8 * (k - 2.5)
                b.column(57.85, y, 462.2, EAVES - 1.35, 0.52, W, 'ionic', 8)
                b.box(57.0, y - 0.75, BELT, 58.55, y + 0.75, 462.2, W)
            for s in (0, 1):
                y = (YE, -42.05)[s]
                b.box(
                    56.8,
                    min(y, y + (0.75 if s == 0 else -0.75)) - 0.02 * (s == 0),
                    FOOT,
                    58.2,
                    max(y, y + (0.75 if s == 0 else -0.75)) + 0.02 * s,
                    EAVES - 1.0,
                    W,
                )
        if b.lod == 0:
            b.box(57.55, YE + 0.6, BELT, 57.95, -42.6, 461.95, W)
        front(b, (wx, -42.05), (21.0, -42.05), EAST_AXES, GULL)
        court = [-39.6 + 3.32 * k for k in range(7)]
        a, c = (21.0, -42.05), (21.0, -14.0)
        front(b, a, c, court, GULL)
        if b.lod == 0:
            for y in court[:-1]:
                b.block(a, c, y + 1.66 + 41.75, y + 1.66 + 42.35, 467.2, EAVES - 1.3, 0.12, W)
    with b.part('belt and eaves'):
        b.lod == 2 or b.sweep(
            line,
            [
                (-0.05, BELT - 0.15),
                (0.14, BELT - 0.12),
                (0.3, BELT + 0.2),
                (0.3, BELT + 0.4),
                (0.12, BELT + 0.55),
                (-0.05, BELT + 0.56),
            ],
            W,
            closed=False,
        )
        if north and b.lod == 0:
            b.sweep(
                [(w_, -63.6), (m0, -63.6), (m0, ym), (m1, ym), (m1, -63.6), (e, -63.6)],
                [(-0.05, 466.8), (0.14, 466.85), (0.14, 467.1), (-0.05, 467.15)],
                W,
                closed=False,
            )
        b.lod == 2 or b.sweep(line, [(-0.05, 453.2), (0.12, 453.2), (0.12, 454.1), (-0.05, 454.2)], R, closed=False)
        b.cornice(line, EAVES, b.pick(0.94, 1.08), 1.35, W, closed=False) if b.lod < 2 else b.sweep(
            line, [(-0.05, EAVES - 1.0), (0.8, EAVES)], W, closed=False, least=-1
        )
    with b.part('roofs of the arms'):
        b.roof(
            [(30.1, -75.35), (53.6, -75.35), (53.6, -64.3), (58.2, -64.3), (58.2, -41.25), (30.1, -41.25)]
            if b.lod < 2
            else [(30.2, -75.8), (53.6, -75.8), (53.6, -64.15), (58.4, -64.15), (58.4, -41.25), (30.2, -41.25)],
            EAVES,
            [30.9, 30.8, 31.7, 31.45, 31.6, 30.7],
            T,
        )
        b.roof(rect(8.0, -59.95, 44.0, -41.25), EAVES, [31.6, 90, 31.6, 90], T, top=4.38, flat='gravel')
    with b.part('loggias'):
        for (x0, y0, x1, y1), end in (((51.6, -42.0, 57.75, -30.9), 1), ((52.7, -74.7, 57.75, YE), -1)):
            z = 460.75
            n = 3
            l = y1 - y0
            g = (l - 1.5) / n
            arch = [O(0.75 + g * (k + 0.5), 453.8, g - 0.5, 5.9, 'arch', 1.1, 'dark') for k in range(n)]
            side = [O((x1 - x0) / 2 + 0.35 * end, 453.8, 3.0, 5.9, 'arch', 1.1, 'dark')]
            b.wall((x1, y0), (x1, y1), FOOT, z, R, arch)
            for k in (1, 2) if b.lod == 0 else ():
                b.column(x1 - 0.22, y0 + 0.75 + g * k, 453.5, 458.1, 0.29, W, 'doric', 7)
            if end > 0:
                b.wall((x1, y1), (x0, y1), FOOT, z, R, side)
                b.wall((x0, y1), (x0, y0), FOOT, z, R, [O(l / 2, 453.8, 3.4, 5.9, 'arch', 1.1, 'dark')])
                path = [(x1, y0 + 0.3), (x1, y1), (x0, y1), (x0, y0)]
            else:
                b.wall((x0, y0), (x1, y0), FOOT, z, R, side)
                path = [(x0 + 0.2, y0), (x1, y0), (x1, y1 - 0.2)]
            b.flat(rect(x0, y0, x1, y1), z + (0.06 if b.lod < 2 else 0), 'gravel')
            b.lod == 2 or b.sweep(
                path, [(-0.05, z - 0.45), (0.28, z - 0.25), (0.28, z), (-0.6, z + 0.03)], W, closed=False
            )
            b.balustrade(offset(path, -0.2, closed=False), z, 0.95, W, closed=False, posts=3.1, gap=1.0)


def middle(b, a, c):
    """The middle of the south front: a storey higher, three tall arches under five little windows."""
    x = lambda v: v + 8.5
    five = [x(v) for v in (-6.3, -2.55, 0, 2.55, 6.3)]
    top = 475.85
    b.wall(a, c, FOOT, BELT, R, [f(u) for f in (cellar, low) for u in (five[0], five[4])])
    up = (
        [one(u) for u in five]
        + [two(five[0]), two(five[4])]
        + [O(u, 467.2, 1.9, 4.45, 'arch', 0.45, bars=(2, (0.35, 0.66)), frame=(0.22, 0.08)) for u in five[1:4]]
        + [O(u, 473.3, 1.0, 1.0, 'rect', 0.3) for u in five]
    )
    b.wall(a, c, BELT, top - 0.5, W, up)
    ring = rect(a[0], a[1], c[0], -41.3)
    for p, q in ((c, (c[0], -41.3)), ((c[0], -41.3), (a[0], -41.3)), ((a[0], -41.3), a)):
        b.wall(p, q, 460 if p[1] == q[1] else FOOT, top - 0.5, W)
    if b.lod < 2:
        for s in (0, 1):
            u = 0.7 if s == 0 else 16.3
            b.block(a, c, u - 0.7, u + 0.7, BELT + 0.55, top - 1.2, 0.1, W)
        b.sweep(
            [a, c],
            [(-0.05, BELT - 0.15), (0.14, BELT - 0.12), (0.3, BELT + 0.2), (0.3, BELT + 0.4), (-0.05, BELT + 0.56)],
            W,
            closed=False,
        )
    b.cornice(ring, top + 0.12, 0.85, 1.4, W)
    b.roof(rect(-29.22, -65.6, -10.58, -40.5), top + 0.12, [32.1, 32.6, 36.4, 32.5], T)


def west(b):
    """The block to the Polyterrasse: three doors, seven windows, then the hall's three great windows between pairs of Corinthian columns, and an attic."""
    y0, y1 = 14.1, 12.85
    pairs = [s * v for s in (-1, 1) for v in (2.2, 4.85, 9.2, 11.75)]
    with b.part('west block'):
        a, c = (-57.0, y1), (-57.0, -y1)
        u = lambda y: y1 - y
        b.wall(
            a,
            c,
            FOOT,
            BELT,
            R,
            [O(u(y), 453.1, 2.6, 5.4, 'arch', 0.7, 'door', frame=(0.3, 0.08)) for y in (-7.05, 0, 7.05)]
            + [O(u(y), 454.4, 1.15, 2.5, 'arch', 0.35, bars=(2, (0.6,))) for y in (-10.6, -3.52, 3.52, 10.6)],
        )
        for p, q in (((-55.5, y1), a), (c, (-55.5, -y1))):
            b.wall(p, q, FOOT, BELT + 0.1, R)
        if b.lod == 0:
            for y in [s * v for s in (-1, 1) for v in (2.2, 4.95, 9.35, 12.1)]:
                b.pilaster(a, c, u(y), 0.95, 453.0, BELT - 0.5, 0.22, R)
        b.lod == 2 or b.sweep(
            [(-55.5, y1), a, c, (-55.5, -y1)][::1],
            [
                (-0.05, BELT - 0.6),
                (0.24, BELT - 0.55),
                (0.3, BELT - 0.1),
                (0.5, BELT + 0.05),
                (0.5, BELT + 0.2),
                (0.0, BELT + 0.24),
                (0.0, BELT + 1.05),
                (-0.95, BELT + 1.06),
            ],
            W,
            closed=False,
        )
        a, c = (-56.2, y0), (-56.2, -y0)
        u = lambda y: y0 - y
        b.wall(
            a,
            c,
            FOOT,
            477.0,
            W,
            [
                O(u(3.53 * k), 462.3, 1.3, 2.6, 'rect', 0.3, bars=(2, (0.62,)), frame=(0.2, 0.08), head='cornice')
                for k in range(-3, 4)
            ]
            + [
                O(u(y), 467.55, 2.9, 5.0, 'arch', 0.5, bars=(3, (0.24, 0.62)), frame=(0.3, 0.1))
                for y in (-6.95, 0, 6.95)
            ]
            + [O(u(y), 469.0, 1.35, 1.9, 'arch', 0.4, 'molasse') for y in (-10.5, -3.5, 3.5, 10.5)],
        )
        for p, q in (((-45.4, y0), a), (c, (-45.4, -y0)), ((-45.4, -y0), (-45.4, y0))):
            b.wall(p, q, FOOT if p[0] != q[0] else 470, 477.0, W)
        for y in pairs:
            if b.lod < 2:
                b.block(a, c, u(y) - 0.6, u(y) + 0.6, 466.5, 467.6, 1.05, W)
                b.column(-56.72, y, 467.6, 475.3, 0.44, W, 'corinthian', 8)
        if b.lod < 2:
            b.sweep(
                [(-45.4, y0), a, c, (-45.4, -y0)],
                [(-0.05, 465.9), (0.2, 465.95), (0.3, 466.4), (-0.05, 466.5)],
                W,
                closed=False,
            )
            b.block(a, c, 1.35, 2 * y0 - 1.35, 475.3, 476.4, 1.0, W)
            for v in (0.75, 2 * y0 - 0.75):
                b.block(a, c, v - 0.75, v + 0.75, BELT, 475.3, 0.12, R)
        ring = rect(-56.6, -y0, -45.4, y0)
        b.cornice(ring, 477.42, 0.95, 1.3, W, dentils=1.0)
        o = rect(-56.45, -13.95, -45.4, 13.95)
        b.prism(o, 477.3, 479.18, W, top='gravel' if b.lod == 2 else False)
        b.lod == 2 or b.flat(o, 478.62, 'gravel')
        b.lod == 2 or b.sweep(
            o, [(-0.02, 479.0), (0.14, 479.02), (0.14, 479.2), (-0.7, 479.22), (-0.7, 478.5)], W, least=-1
        )
        for y in pairs if b.lod == 0 else ():
            b.box(-56.72, y - 0.52, 477.4, -55.9, y + 0.52, 479.6, W)
        b.lathe(-54.4, 0, [(0.09, 478.6), (0.05, 484.8), (0, 484.9)], 'white-metal', 6)
    with b.part('steps'):
        if b.lod < 2:
            for x, z in ((-58.4, 453.05), (-59.3, 452.7), (-60.2, 452.35), (-61.3, 452.0)):
                b.box(x, -13.7 - (x < -61) * 0.6, 449.5, -56.5, 13.7 + (x < -61) * 0.6, z, 'granite')


def rotunda(b):
    """Gull's rotunda: a rusticated foot, twelve Ionic columns before a wall, an attic, the drum of windows, the tiled dome and its lantern."""
    P = lambda r, t: (DX + r * math.cos(math.radians(t)), r * math.sin(math.radians(t)))
    n = b.pick(48, 28, 12)
    if b.lod == 2:
        with b.part('rotunda'), b.at(DX, 0):
            b.lathe(
                0,
                0,
                [
                    (17.5, FOOT),
                    (17.7, 460.6),
                    (14.6, 460.68),
                    (14.6, 470.4),
                    (17.2, 470.35),
                    (18.1, 472.5),
                    (17.4, 473.95),
                    (13.0, 473.9),
                ],
                W,
                32,
                start=-90,
                turn=180,
            )
            b.lathe(
                0,
                0,
                [
                    (13.9, 472.5),
                    (13.9, 478.3),
                    (14.6, 479.5),
                    (13.4, 479.95),
                    (11.4, 484.85),
                    (7.0, 489.27),
                    (2.6, 491.2),
                ],
                W,
                40,
            )
            b.lathe(
                0,
                0,
                [(2.7, 490.8), (2.4, 494.6), (2.9, 495.2), (1.55, 495.9), (1.5, 497.6), (0.35, 499.2), (0, 500.5)],
                'copper',
                6,
            )
        return
    with b.part('rotunda'), b.at(DX, 0):
        r = 17.5
        a0 = -90
        u = lambda t: r * math.radians(t - a0)
        b.bow(
            0,
            0,
            r,
            a0,
            90,
            FOOT,
            460.4,
            R,
            [O(u(t), 453.4, 2.6, 5.9, 'arch', 0.7, 'door', frame=(0.45, 0.1)) for t in (-60, -30, 0, 30, 60)]
            + [
                O(u(t), 454.6, 1.55, 2.55, 'arch', 0.4, bars=(2, (0.6,)), frame=(0.3, 0.08))
                for t in (-75, -45, -15, 15, 45, 75)
            ],
            step=1.5,
        )
        b.lathe(
            0,
            0,
            [(17.45, 459.95), (17.75, 460.05), (17.95, 460.4), (17.95, 460.6), (13.6, 460.68)],
            W,
            n,
            start=-90,
            turn=180,
        )
        r2 = 14.6
        u2 = lambda t: r2 * math.radians(t - a0)
        Q = b.bow(
            0,
            0,
            r2,
            a0,
            90,
            460.5,
            470.5,
            W,
            [O(u2(t), 461.6, 1.15, 1.35, 'rect', 0.25, frame=(0.15, 0.05)) for t in range(-75, 76, 15)],
            step=1.9,
        )
        if b.lod == 0:
            for t in [7.5 + 15 * k for k in range(-6, 6)]:
                b._block(Q, u2(t) - 0.5, u2(t) + 0.5, 460.6, 470.4, 0.2, W)
        for t in [7.5 + 15 * k for k in range(-6, 6)] if b.lod < 2 else ():
            x, y = P(16.72, t)
            b.lod or b.lathe(x - DX, y, [(1.02, 460.55), (1.02, 461.62), (0, 461.62)], W, 4, phase=math.radians(t + 45))
            b.column(x - DX, y, 461.6, 470.35, 0.55, W, 'ionic', b.pick(10, 6))
        b.balustrade(
            [(P(16.95, t)[0] - DX, P(16.95, t)[1]) for t in [-82.5 + 7.5 * k for k in range(23)]],
            460.62,
            0.98,
            W,
            closed=False,
            posts=4.44,
            gap=0.95,
        ) if b.lod == 0 else b.lathe(
            0, 0, [(17.15, 460.55), (17.15, 461.58), (16.8, 461.6), (16.8, 460.6)], W, n, start=-90, turn=180
        )
        g = 17.15 if b.lod == 0 else 17.5  # (from afar the capitals stay under it)
        b.lathe(
            0,
            0,
            [
                (14.5, 470.4),
                (16.3, 470.35),
                (g, 470.35),
                (g, 471.0),
                (17.3, 471.05),
                (17.35, 471.65),
                (17.95, 471.9),
                (18.15, 472.3),
                (18.15, 472.55),
                (17.4, 472.62),
                (17.4, 473.95),
                (16.45, 473.98),
                (16.45, 472.7),
                (13.3, 472.75),
            ]
            if b.lod < 2
            else [(14.5, 470.4), (17.15, 470.35), (18.1, 472.5), (17.4, 473.95), (13.0, 473.9)],
            W,
            n,
            30,
        )
        if b.lod == 0:
            D = b.on_bow(0, 0, 17.3, 0, 360)[0]
            for k in range(-29, 30):
                b._block(
                    D, 17.3 * math.radians(k * 3) - 0.22, 17.3 * math.radians(k * 3) + 0.22, 471.35, 471.68, 0.42, W
                )
    with b.part('drum'), b.at(DX, 0):
        r = 13.9
        a0 = -187.5
        u = lambda t: r * math.radians(t - a0)
        D = b.bow(
            0,
            0,
            r,
            a0,
            172.5,
            472.5,
            478.5,
            W,
            [
                O(u(-180 + 15 * k), 473.5, 2.05, 3.35, 'arch', 0.4, bars=(2, (0.55,)), frame=(0.27, 0.08))
                for k in range(24)
            ],
            step=1.85,
        )
        if b.lod == 0:
            for k in range(24):
                v = u(-187.5 + 15 * k) + (0.5 if k == 0 else 0)
                b._block(D, v - 0.46, v + 0.46, 472.7, 478.4, 0.16, W)
        b.lathe(
            0,
            0,
            [
                (13.85, 478.3),
                (14.1, 478.35),
                (14.15, 478.75),
                (14.5, 478.95),
                (14.68, 479.3),
                (14.68, 479.6),
                (13.6, 479.95),
                (13.35, 480.1),
            ]
            if b.lod < 2
            else [(13.85, 478.3), (14.6, 479.5), (13.35, 480.1)],
            W,
            n,
            30,
        )
    with b.part('dome'), b.at(DX, 0):
        prof = [
            (13.62, 479.8),
            (13.3, 480.2),
            (12.95, 481.3),
            (12.5, 482.55),
            (12.0, 483.7),
            (11.4, 484.85),
            (10.6, 485.98),
            (9.6, 487.12),
            (8.4, 488.24),
            (7.0, 489.27),
            (5.4, 490.14),
            (3.9, 490.82),
            (2.6, 491.2),
        ]
        b.lathe(
            0,
            0,
            prof
            if b.lod == 0
            else prof[:1] + prof[1::3] + prof[-1:]
            if b.lod == 1
            else [prof[0], prof[5], prof[9], prof[-1]],
            T,
            b.pick(48, 24, 12),
            50,
        )
    with b.part('lantern'), b.at(DX, 0):
        k = b.pick(24, 12, 7)
        b.lathe(0, 0, [(2.95, 490.6), (2.95, 491.25), (2.6, 491.45), (0, 491.5)], W, k, 30)
        if b.lod < 2:
            for i in range(10):
                t = math.radians(36 * i + 18)
                x, y = 2.2 * math.cos(t), 2.2 * math.sin(t)
                b.box(x - 0.2, y - 0.2, 491.4, x + 0.2, y + 0.2, 494.45, W, top=False) if b.lod else b.column(
                    x, y, 491.4, 494.45, 0.24, W, 'doric', 6
                )
            b.lathe(0, 0, [(1.15, 491.4), (1.15, 494.5)], 'dark', b.pick(12, 8))
            b.lathe(
                0,
                0,
                [
                    (1.1, 494.45),
                    (2.5, 494.4),
                    (2.5, 494.85),
                    (2.95, 495.05),
                    (2.95, 495.3),
                    (1.75, 495.85),
                    (1.5, 495.95),
                    (1.5, 497.2),
                    (1.75, 497.35),
                    (1.75, 497.55),
                    (1.5, 497.65),
                ],
                'copper',
                k,
                30,
            )
        else:
            b.lathe(0, 0, [(2.2, 491.4), (2.4, 494.6), (2.9, 495.2), (1.55, 495.9), (1.55, 497.6)], 'copper', k)
        if b.lod == 0:
            for i in range(6):
                t = 60 * i
                c, s = math.cos(math.radians(t)), math.sin(math.radians(t))
                b.lathe(2.05 * c, 2.05 * s, [(0.3, 495.6), (0.34, 496.2), (0.2, 496.65), (0, 496.9)], 'copper', 6, 60)
        b.lathe(
            0,
            0,
            [
                (1.62, 497.45),
                (1.44, 498.05),
                (1.2, 498.55),
                (0.8, 498.95),
                (0.35, 499.2),
                (0.18, 499.5),
                (0.3, 499.8),
                (0.14, 500.1),
                (0, 500.55),
            ]
            if b.lod < 2
            else [(1.75, 497.4), (1.2, 498.55), (0.35, 499.2), (0, 500.5)],
            'copper',
            b.pick(16, 10, 5),
            60,
        )


def courts(b):
    """The flat roofs of the storeys added inside, the halls between the courts, the glass over the courts with the lecture rooms in them."""
    with b.part('roof'):
        half_ = [(-58.85, -64.4), (19.02, -64.4), (19.02, -59.95), (21.82, -59.95)]
        north = [
            (21.82, 59.95),
            (19.02, 59.95),
            (19.02, 64.4),
            (-10.6, 64.4),
            (-10.6, 65.1),
            (-29.2, 65.1),
            (-29.2, 64.4),
            (-58.85, 64.4),
            (-58.85, 49.25),
            (-53.1, 49.25),
            (-53.1, -49.25),
            (-58.85, -49.25),
        ]
        for p in b.roof(half_ + north, EAVES, 30.6, T, top=FLAT - EAVES):
            b.flat(Polygon(p).difference(sbox(*COURTS[0]).union(sbox(*COURTS[1]))), FLAT, 'gravel')
    with b.part('courts'):
        for (x0, y0, x1, y1), s in zip(COURTS, (-1, 1)):
            b.flat(rect(x0, y0, x1, y1), 466.62, 'glass-roof')
            for a, c in (((x0, y0), (x0, y1)), ((x0, y1), (x1, y1)), ((x1, y1), (x1, y0)), ((x1, y0), (x0, y0))):
                l = math.dist(a, c)
                k = int(l / 5.2)
                b.wall(
                    a,
                    c,
                    466.5,
                    FLAT,
                    S,
                    [O(l * (i + 0.5) / k, z, 2.3, 1.6, 'rect', 0.2) for i in range(k) for z in (469.0, 473.2)]
                    if b.lod < 2 and not (a[1] == c[1] and abs(a[1]) < 25)
                    else [],
                )
            out, back = (y0 - 0.3, -31.2) if s < 0 else (y1 + 0.3, 31.0)
            w = (-34.6, -5.0)
            q = [(w[0], out), (w[1], out), (-14.0, back), (-25.8, back)]
            b.prism(q if s < 0 else q[::-1], 466.5, 471.75, W, top='gravel')
            inn, r = (y1, 5.6) if s < 0 else (y0, 5.6)
            h = 11.8
            R0 = (h * h + r * r) / (2 * r)
            m = b.pick(12, 6, 3)
            t0 = math.asin(h / R0)
            arc = [
                (
                    -19.8 + R0 * math.sin(t0 * (1 - 2 * i / m)),
                    inn + s * (R0 * math.cos(t0 * (1 - 2 * i / m)) - (R0 - r)),
                )
                for i in range(m + 1)
            ]
            if b.lod < 2:
                b.prism(
                    [(-31.6, inn - s * 0.3), (-8.0, inn - s * 0.3)] + arc[:1] + arc[1:], 466.5, 475.3, W, top='gravel'
                )
    with b.part('halls'):
        for x0, y0, x1, y1, z in (
            (-41.0, -18.55, -1.6, 18.55, 478.02),
            (-26.4, -7.1, 3.4, 7.3, 482.95),
            *(
                ((-36.0, -10.2, 2.0, 9.9, 481.55),)
                if b.lod == 2
                else (
                    (-36.0, -10.2, -33.0, 9.9, 481.55),
                    (-33.0, -10.2, 2.0, -6.9, 481.55),
                    (-33.0, 7.0, 2.0, 9.9, 481.55),
                    (-42.0, -11.9, 0.5, 11.9, 478.95),
                    (-45.0, -9.5, -40.0, 9.5, 479.02),
                )
            ),
        ):
            b.box(x0, y0, FLAT - 0.6, x1, y1, z, 'aluminium', top='zinc')
        for x0, y0, x1, y1, z in (
            (
                (1.0, -3.0, 7.0, 3.0, 481.9),
                (4.6, -20.6, 8.6, -8.0, 480.65),
                (3.5, 8.0, 8.8, 14.6, 480.6),
                (-4.2, 11.5, 3.6, 14.8, 478.65),
                (9.0, 15.2, 14.5, 17.9, 478.7),
                (9.0, -17.9, 14.5, -15.5, 478.7),
                (11.4, 16.6, 14.1, 18.3, 480.15),
                (11.4, -18.3, 14.2, -16.5, 480.15),
                (-44.8, -11.5, -44.0, -10.7, 480.5),
            )
            if b.lod < 2
            else ()
        ):
            b.box(x0, y0, FLAT - 0.6, x1, y1, z, W, top='gravel')
        for x, y, z in (
            (
                (-30.6, 0.1, 483.5),
                (-30.7, -4.5, 483.15),
                (-30.8, 4.2, 483.15),
                (-41.9, 5.9, 483.1),
                (-42.1, 0, 483.1),
                (0.4, -11.7, 483.05),
            )
            if b.lod == 0
            else ()
        ):
            b.lathe(x, y, [(0.35, 478.8), (0.35, 479.12), (0.06, 479.16), (0.05, z), (0, z)], 'white-metal', 5)
        b.lod or b.box(-10.0, -49.8, 478.5, -9.3, -48.9, 479.55, 'zinc')
        for s in (-1, 1):
            b.lod == 2 or b.box(
                -34.0,
                min(s * 11.2, s * 15.2),
                477.5,
                -4.9,
                max(s * 11.2, s * 15.2),
                479.25,
                'aluminium',
                top='glass-roof',
            )
            for x0, x1 in ((-33.0, -27.9), (-11.3, -6.9)) if b.lod < 2 else ():
                b.box(x0, min(s * 47.6, s * 50.8), FLAT - 0.3, x1, max(s * 47.6, s * 50.8), 478.8, 'zinc')


def roof_lights(b):
    """The windows in the roofs, from SWISSIMAGE 2024 with its lean taken out; each slope by the line of its eaves and its pitch."""
    if b.lod:
        return

    def slope(d, eaves, pitch, at, w=0.85, l=1.0):
        t = math.tan(math.radians(pitch))
        k = math.hypot(1, t)
        s = dict(n=(0, -1), s=(0, 1), e=(-1, 0), w=(1, 0))[d]
        for x, y in at:
            z = EAVES + 0.09 + t * abs((x if d in 'ew' else y) - eaves)
            q = [
                (
                    x + s[1] * w * i / 2 + s[0] * l * j / 2 / k,
                    y - s[0] * w * i / 2 + s[1] * l * j / 2 / k,
                    z + t * l * j / 2 / k,
                )
                for i, j in ((-1, -1), (1, -1), (1, 1), (-1, 1))
            ]
            b.face(q, 'glass')

    slope(
        's',
        -75.35,
        30.9,
        [(42.5, -66.4), (39, -69.8), (42.5, -69.8), (46.1, -69.8)] + [(35.4 + 3.6 * k, -73.4) for k in range(5)],
    )
    slope(
        'w',
        30.1,
        30.7,
        [(33, -59.8), (33, -62.1), (33, -65.7), (33, -69.4), (36.9, -59.7), (34.5, 65.3), (33.2, 61.3), (40, 58.6)],
    )
    slope('e', 53.6, 30.8, [(48.2, -61.9), (51.8, -64.7), (50.7, 65.2), (47.9, 61.9)])
    slope(
        'e',
        58.2,
        31.45,
        [(52.8, y) for y in (-49.8, -51.8, -53.7, -55.8, 55.1, 51.3)]
        + [(56.6, y) for y in (-48.1, -50.1, -52.1, -54.1, -58.1)]
        + [(55.2, y) for y in (57.1, 53.1, 49.1)],
    )
    slope('n', 75.35, 30.9, [(39.3, 72.8), (42.4, 72.8), (46.4, 72.8), (42.4, 70.1), (45.7, 70.1)])
    slope('s', 41.25, 31.6, [(30.3 + 3.42 * k, 44.7) for k in range(6)], 1.4, 1.5)
    slope(
        'n', -41.25, 31.6, [(39.7 + 3.35 * k, -43.5) for k in range(5)] + [(39.9 + 3.35 * k, -46.9) for k in range(4)]
    )
    slope('w', -53.1, 30.6, [(-50.9, y) for y in (45, 38, 31, 24, -16, -23.4, -30.6, -37.9, -44.7)])
    slope('s', -64.4, 30.6, [(x, -62.3) for x in (-51.2, -35, -5.5, 1.4, 8.2)])
    slope('e', 21.75, 30.6, [(20.2, -19.3 - 3.57 * k) for k in range(6)])


def build(b):
    half(b, False)
    with b.at(turn=180, mirror=True):
        half(b, True)
    west(b)
    courts(b)
    rotunda(b)
    roof_lights(b)
