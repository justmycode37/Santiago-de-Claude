"""Opernhaus Zürich: the city theatre of 1891 by Fellner & Helmer, neo-baroque and neo-renaissance, its front to the Sechseläutenplatz.

Measured: swissSURFACE3D 2024 (roofs, cornices, wall lines, statues' places and heights, to about 5 cm), swissBUILDINGS3D 3.0, SWISSIMAGE. Storeys, windows, columns
and pilasters were read off photos from solved standpoints (views/opernhaus.json has addresses, authors, licences) to 0.1–0.3 m; the back only off one of 1891.
Left out: stone joints, reliefs, busts, inscriptions, the glazing bars, lamps and flagpoles, the ladders and vents on the roofs, the stairs of the forecourt.
Frame: y towards the Sechseläutenplatz (north-north-west), x to the city side (east); the house is the same left and right of x = 0.05, but for what stands at its west side."""

import math
from shapely.geometry import Polygon
from shapely.ops import unary_union
from kit.build import Opening, circle, offset, rect

S, SR, G, Z, L = 'limestone', 'limestone-rustic', 'granite', 'zinc', 'slate'
FOOT = 406.5
GROUND, FLOOR = 415.45, 415.9  # top of the rusticated storey, top of its cornice
# the upper walls, right half from the back round to the front (the left one mirrored)
HALF = [
    (7.45, -29.05),
    (17.45, -29.05),
    (17.45, -22.65),
    (17.65, -22.65),
    (17.65, -18.3),
    (17.45, -18.3),
    (17.45, -2.35),
    (17.65, -2.35),
    (17.65, 2.45),
    (16.55, 2.45),
    (16.55, 9.75),
    (16.95, 9.75),
    (16.95, 14.6),
    (16.55, 14.6),
    (16.55, 23.0),
    (17.3, 23.0),
    (17.3, 28.32),
    (10.8, 28.32),
    (10.8, 32.4),
    (5.6, 32.4),
]
ROW = [-10.2 + 2.76 * k for k in (-2.5, -1.5, -0.5, 0.5, 1.5, 2.5)]  # the six windows of the stage's rooms
HALL = [3.6, 6.2, 8.8, 15.5, 18.1, 20.7]  # the foyer's side windows, a wider one between them


def build(b):
    with b.at(x=0.05):
        if b.lod == 2:
            far(b)
        else:
            ground(b)
            storey(b)
            entablature(b)
        front(b)
        porch(b)
        roofs(b)
        auditorium(b)
        stage(b)
        statues(b)


def mirror(p):
    return [(-x, y) for x, y in p[::-1]]


def side(b, a, c, z0, z1, mat, ops=(), **k):
    """A wall and its mirror image; `ops` are made for places along x or y as they stand on the right side."""
    l = math.dist(a, c)
    along = 0 if abs(a[0] - c[0]) > abs(a[1] - c[1]) else 1
    at = lambda v: abs(v - a[along])
    b.wall(a, c, z0, z1, mat, [f(at(v)) for v, f in ops], **k)
    b.wall((-c[0], c[1]), (-a[0], a[1]), z0, z1, mat, [f(l - at(v)) for v, f in ops], **k)


def w(z, w_, h, shape='rect', frame=(0.2, 0.07), head=None, depth=0.3, **k):
    """A window for `side`: made where it is told the place."""

    def make(u):
        q = Opening(u, z, w_, h, shape, depth, frame=frame, head=head, **k)
        return q

    return lambda u, b=None: make(u)


ARCH = w(416.65, 1.45, 3.15, 'arch', (0.22, 0.08), depth=0.4)  # the round-headed windows of the main floor
TALL = w(416.2, 1.05, 2.45, 'rect', (0.2, 0.08), 'pediment')
SMALL = w(420.72, 0.72, 1.2, 'rect', None)
SQUARE = w(421.45, 0.85, 0.75, 'rect', (0.15, 0.06))
LOW = w(411.65, 0.95, 1.95, 'rect', None)
ARCH_LOW = w(411.6, 1.45, 2.65, 'arch', (0.28, 0.1), depth=0.4)
GATE = w(409.9, 1.5, 4.1, 'arch', (0.3, 0.1), depth=0.6, glass='door', foot=True)


def far(b):
    """The walls and the main cornice as seen from far: the outline without its small steps."""
    p = [
        (17.5, -29.1),
        (17.5, 2.45),
        (16.6, 2.45),
        (16.6, 21.9),
        (17.3, 21.9),
        (17.3, 28.35),
        (10.85, 28.35),
        (10.85, 32.45),
        (5.6, 32.45),
    ]
    t = lambda *v: [(x, q) for x in v for q in (TALL, SMALL)]
    one = lambda q, *v: [(x, q) for x in v]
    low = {
        0: one(LOW, -25.85, *ROW) + one(GATE, -20.4, 0),
        2: one(LOW, *HALL, 12.15),
        4: one(GATE, 25.65),
        5: one(ARCH_LOW, 13.1),
        7: one(ARCH_LOW, 8.3),
    }
    high = {
        0: t(-25.85, *ROW) + one(ARCH, -20.4, 0),
        2: one(ARCH, *HALL, 12.15),
        4: one(ARCH, 25.65),
        5: one(ARCH, 13.1),
        6: one(ARCH, 30.4),
        7: one(ARCH, 8.3),
    }
    with b.part('ground storey'):
        b.wall(
            (-17.5, -29.1),
            (17.5, -29.1),
            FOOT,
            FLOOR,
            SR,
            [LOW(17.5 + e * x) for x in (3.85, 9.2, 12.6, 16.0) for e in (-1, 1)],
        )
        for i, (a, c) in enumerate(zip(p, p[1:])):
            side(b, a, c, FOOT, FLOOR, SR, low.get(i, ()))
        b.wall((5.6, 32.45), (-5.6, 32.45), 410, FLOOR, SR)
    with b.part('main floor'):
        b.wall(
            (-17.5, -29.1),
            (17.5, -29.1),
            FLOOR,
            424.0,
            S,
            [q(17.5 + e * x) for x in (3.85, 9.2, 12.6, 16.0) for e in (-1, 1) for q in (TALL, SMALL)],
        )
        for i, (a, c) in enumerate(zip(p, p[1:])):
            side(b, a, c, FLOOR, 421.2 if i in (1, 2) else 424.0, S, high.get(i, ()))
        q = [(17.5, 2.45), (13.42, 2.45), (13.42, 21.9), (17.3, 21.9)]
        for a, c in zip(q, q[1:]):
            side(b, a, c, 421.0, 424.0, S)
    with b.part('cornices'):
        ring = [p[0], *q, *p[5:8]]
        b.cornice(ring + mirror(ring), 424.62, 0.62, 0.75, S)


def ground(b):
    """The rusticated storey on its plinth."""
    d = 0.1
    o = lambda x: x + d
    k = b.lod < 2
    low = lambda *v: [(x, LOW) for x in v]
    with b.part('ground storey'):
        y = -29.13
        b.wall(
            (-7.4, -29.73),
            (7.4, -29.73),
            FOOT,
            GROUND,
            SR,
            [
                LOW(7.4 - 3.85),
                w(409.4, 2.1, 4.2, 'arch', (0.35, 0.12), depth=0.6, glass='door', foot=True)(7.4),
                LOW(7.4 + 3.85),
            ],
        )
        side(b, (7.4, -29.73), (7.4, y), FOOT, GROUND, SR)
        side(b, (7.4, y), (o(17.45), y), FOOT, GROUND, SR, low(9.2, 12.6, 16.0))
        p = [
            (o(17.45), y),
            (o(17.45), -22.65 - d),
            (o(17.65), -22.65 - d),
            (o(17.65), -18.3 + d),
            (o(17.45), -18.3 + d),
            (o(17.45), -2.35 - d),
            (o(17.65), -2.35 - d),
            (o(17.65), 2.45 + d),
            (o(16.55), 2.45 + d),
            (o(16.55), 9.75 - d),
            (o(16.95), 9.75 - d),
            (o(16.95), 14.6 + d),
            (o(16.55), 14.6 + d),
            (o(16.55), 22.9),
            (17.4, 22.9),
            (17.4, 28.42),
            (10.9, 28.42),
            (10.9, 32.5),
            (6.0, 32.5),
        ]
        ops = {
            0: low(-25.85),
            2: [(-20.4, GATE)],
            4: low(*ROW[:-1]) + [(ROW[-1], w(409.9, 1.1, 3.4, 'rect', (0.2, 0.08), glass='door', foot=True))],
            6: [(0, GATE)],
            8: low(*HALL[:3]),
            10: [(12.15, w(409.9, 1.35, 4.1, 'arch', (0.3, 0.1), depth=0.6, glass='door', foot=True))],
            12: low(*HALL[3:]),
            14: [(25.65, w(410.6, 1.6, 3.85, 'arch', (0.3, 0.1), depth=0.6, glass='door', foot=True))],
        }
        for i in range(len(p) - 1):
            q = ops.get(
                i,
                [(13.1, ARCH_LOW)]
                if i == 15
                else [(8.3, ARCH_LOW)]
                if i == 17
                else [(30.4, w(410.6, 1.3, 3.5, 'arch', (0.28, 0.1), depth=0.5))]
                if i == 16
                else [],
            )
            side(b, p[i], p[i + 1], FOOT, GROUND, SR, q)
        b.wall((6.0, 32.5), (-6.0, 32.5), FOOT, GROUND, SR)
        r = [(-7.4, -29.73), (7.4, -29.73), (7.4, y)] + p[0:]
        full = r[1:] + mirror(r[1:])
        lip = [(-0.05, GROUND - 0.1), (0.08, GROUND - 0.1), (0.3, GROUND + 0.18), (0.3, GROUND + 0.3), (-0.3, FLOOR)]
        b.sweep(full, lip, S)


def storey(b):
    """The main floor and the one above it, up to the entablature."""
    top = 424.0
    T = lambda *v: [(x, TALL) for x in v] + ([(x, SMALL) for x in v])
    with b.part('main floor'):
        c = 7.45
        f = lambda u, q: q(u + c)
        b.wall((-c, -29.2), (c, -29.2), GROUND, top, S, [f(x, q) for x in (-3.85, 0, 3.85) for q in (TALL, SMALL)])
        side(b, (c, -29.2), HALF[0], GROUND, top, S)
        for i, (p, q) in enumerate(zip(HALF, HALF[1:])):
            z = 421.05 if 9 <= i <= 13 else top
            if i in (14, 15):
                continue
            ops = {
                0: T(9.2, 12.6, 16.0),
                1: T(-25.85),
                3: [(-20.4, ARCH), (-20.4, SQUARE)],
                5: T(*ROW),
                7: [(0.05, ARCH), (0.05, SQUARE)],
                9: [(v, ARCH) for v in HALL[:3]],
                11: [(12.15, ARCH)],
                13: [(v, ARCH) for v in HALL[3:]],
                16: [(13.1, ARCH)],
                17: [(30.4, ARCH), (30.4, w(421.55, 1.05, 1.05, 'round'))],
                18: [
                    (8.3, w(416.7, 1.65, 3.5, 'arch', (0.25, 0.08), depth=0.45)),
                    (8.3, w(421.5, 1.15, 1.15, 'round', (0.2, 0.08))),
                ],
            }.get(i, [])
            if i == 13:
                q = (16.55, 21.9)
            side(b, p, q, GROUND, z, S, ops)
        # the pavilions' flanks: columns in pairs before a deeper wall
        side(b, (16.55, 22.95), (17.3, 22.95), GROUND, 417.0, S)
        side(b, (17.3, 22.95), (17.3, 24.75), GROUND, 417.0, S)
        side(b, (17.3, 26.55), (17.3, 28.32), GROUND, 417.0, S)
        side(b, (17.3, 24.75), (16.7, 24.75), GROUND, 417.0, S)
        side(b, (16.7, 26.55), (17.3, 26.55), GROUND, 417.0, S)
        side(b, (16.55, 21.9), (16.7, 21.9), GROUND, 420.6, S)
        side(b, (16.7, 21.9), (16.7, 28.2), GROUND, 423.05, S, [(25.65, ARCH), (25.65, SQUARE)])
        side(b, (16.7, 28.2), (17.3, 28.2), 417.0, 423.05, S)
        side(b, (17.3, 28.2), (17.3, 28.32), 417.0, 423.05, S)
        for s in (-1, 1):
            x0, x1 = sorted((s * 16.7, s * 17.3))
            b.flat(rect(x0, 22.95, x1, 28.3), 423.05, S, up=False)
            for v, e in ((22.95, 24.75), (26.55, 28.3)):
                b.flat(rect(x0, v, x1, e), 417.0, S)
            for v in (23.4, 24.3, 27.0, 27.85):
                b.column(s * 16.98, v, 417.0, 423.05, 0.31, S, 'corinthian', 10)
        side(b, (16.7, 21.9), (16.7, 22.95), 423.05, top, S)
        side(b, (16.7, 22.95), (17.3, 22.95), 423.05, top, S)
        side(b, (17.3, 22.95), (17.3, 28.32), 423.05, top, S)
        for s in (-1, 1):
            p, q = ((s * 13.42, 21.9), (s * 16.7, 21.9))
            b.wall(p, q, 420.6, top, S) if s > 0 else b.wall(
                q, p, 420.6, top, S
            )  # behind the pavilions, over the foyer's low roof
        side(b, (13.42, 2.45), (13.42, 21.9), 420.6, top, S)
        side(b, (17.65, 2.45), (13.42, 2.45), 420.6, top, S)
        orders(b)


def orders(b):
    """Pilasters, half columns, and the strips between the foyer's windows."""
    P = lambda a, c, v, wd, z0=416.6, z1=423.05, out=0.12, order='corinthian': (
        [
            b.pilaster(p, q, abs(v - r), wd, z0, z1, out, S, order)
            for p, q, r in ((a, c, a[0] if abs(a[1] - c[1]) < 0.01 else a[1]),)
        ]
        and pair(b, a, c, v, wd, z0, z1, out, order)
    )
    for y0, y1 in ((-22.65, -18.3), (-2.35, 2.45)):
        for v in (y0 + 0.55, y1 - 0.55):
            P((17.65, y0), (17.65, y1), v, 0.75)
    for v in (11.55, 14.95):
        P((17.3, 28.32), (10.8, 28.32), v, 0.75)
    for v in (10.1, 6.35):
        P((10.8, 32.4), (5.6, 32.4), v, 1.35)
    if b.lod == 0:
        for a, c, vs in (
            ((16.55, 2.45), (16.55, 9.75), (2.75, 4.9, 7.5)),
            ((16.55, 14.6), (16.55, 21.9), (16.8, 19.4, 21.6)),
            ((16.95, 9.75), (16.95, 14.6), (10.05, 10.85, 13.5, 14.3)),
        ):
            for v in vs:
                P(a, c, v, 0.42, 416.7, 420.55, 0.1, 'plain')
    for x in (-6.75, -5.65, -1.95, 1.95, 5.65, 6.75):
        b.pilaster((-7.45, -29.2), (7.45, -29.2), 7.45 + x, 0.7, 416.95, 423.05, 0.28, S, 'corinthian')


def pair(b, a, c, v, wd, z0, z1, out, order):
    l = math.dist(a, c)
    r = a[0] if abs(a[1] - c[1]) < 0.01 else a[1]
    b.pilaster((-c[0], c[1]), (-a[0], a[1]), l - abs(v - r), wd, z0, z1, out, S, order)


def entablature(b):
    """The main cornice round the house, and the lower one with its balustrade along the foyers."""
    rear = [(7.75, -29.2), (7.75, -29.05)] + HALF[1:9] + [(13.42, 2.45)]
    fr = [(13.42, 21.9), (16.7, 21.9), (16.7, 22.95), (17.3, 23.0), (17.3, 28.32), (10.8, 28.32), (10.8, 32.4)]
    ring = rear + fr
    ring = ring + mirror(ring)
    low = [(16.55, 2.45), *HALF[10:14], (16.55, 21.9)]
    dn = 1.05 if b.lod == 0 else 0
    with b.part('cornices'):
        b.cornice(ring, 424.62, 0.62, 0.75, S, dentils=dn)
        if b.lod < 2:
            b.sweep(ring, [(-0.05, 423.05), (0.1, 423.05), (0.16, 423.25), (-0.05, 423.3)], S)
        for p in (low, mirror(low)):
            b.sweep(
                p, [(-0.05, 420.65), (0.08, 420.65), (0.34, 421.0), (0.34, 421.12), (-0.05, 421.2)], S, closed=False
            )
            m = offset(p, -0.2, False)
            b.balustrade(m, 421.1, 0.75, S, closed=False, posts=2.6, w=0.3, gap=0.9)
    if b.lod == 0:
        with b.part('palmettes'):  # the row of zinc leaves along the eaves of the rear part
            for s in (-1, 1):
                for k in range(12):
                    crest(b, s * 17.95, -28.6 + k * 2.72, 90 * s)
                for x in (9.4, 11.7, 14.0, 16.3):
                    crest(b, s * x, -29.55, 180)
                for k in range(7):
                    crest(b, s * 13.9, 4.4 + k * 2.6, 90 * s)


def crest(b, x, y, face):
    with b.at(x, y, 424.6, turn=180 - face):
        b.hull([(-0.24, 0, 0), (0.24, 0, 0), (0, 0.2, 0), (-0.26, 0.02, 0.42), (0.26, 0.02, 0.42), (0, -0.14, 0.78)], Z)


def gable(b, xm, half, y, back, z, h, out, s=1):
    """A flat pediment over a front that looks to s·y: the field, and the cornice that climbs over it."""
    f = lambda v: y + s * v
    b.hull([(xm + e * half, f(d), z) for e in (-1, 1) for d in (0, -back)] + [(xm, f(d), z + h) for d in (0, -back)], S)
    if b.lod == 2:
        return
    t = 0.3
    o = half + out * 0.9
    for e in (-1, 1):
        b.hull(
            [
                (xm + e * u, f(d), zz - k)
                for u, zz in ((0, z + h + t), (o, z + t * 0.75))
                for d in (out, -0.2)
                for k in (0, t)
            ],
            S,
        )


def front(b):
    """The loggia between the two gabled bays, and the attics over the front."""
    top = 424.0
    a, yb = 5.6, 30.1
    with b.part('loggia'):
        win = w(416.0, 1.6, 4.25, 'arch', (0.22, 0.08), depth=0.35)
        eye = w(421.5, 1.1, 1.1, 'round', (0.18, 0.07))
        b.wall(
            (a, yb),
            (-a, yb),
            FLOOR - 0.1,
            423.05,
            S,
            [q(a - x) for x in (3.35, 0, -3.35) for q in (win, eye)]
            if b.lod < 2
            else [Opening(a, 416, 9, 5, glass='glass')],
        )
        side(b, (a, 32.4), (a, yb), FLOOR - 0.1, 423.05, S)
        b.flat(rect(-a, yb, a, 32.4), 423.05, S, up=False)
        b.flat(rect(-a, yb, a, 32.4), FLOOR - 0.04, 'paving')
        b.wall((a, 32.4), (-a, 32.4), 423.05, top, S)
        for x in (-5.05, -1.67, 1.67, 5.05):
            b.column(x, 32.0, FLOOR, 423.05, 0.37, S, 'corinthian', 10)
    with b.part('attic'):
        for s in (-1, 1):
            gable(b, s * 8.25, 2.45, 32.4, 0.6, 424.6, 1.05, 0.68)
            x0, x1 = sorted((s * 5.75, s * 10.75))
            b.box(x0, 27.7, 424.5, x1, 32.2, 426.05, S)
            if b.lod < 2:
                b.box(x0 + 0.3, 28.0, 426.0, x1 - 0.3, 31.9, 426.4, S) if b.lod == 0 else None
                b.box(x0 + 0.65, 28.4, 426.35, x1 - 0.65, 31.55, 426.78, S)
            x0, x1 = sorted((s * 14.45, s * 17.2))
            b.box(x0, 22.4, 424.5, x1, 28.2, 425.86, S)
            p = [(14.45, 28.0), (10.75, 28.0)]
            p = p if s > 0 else mirror(p)
            b.balustrade(p, 424.6, 1.2, S, closed=False, posts=3.7, w=0.36, gap=0.5) if b.lod < 2 else None
        b.balustrade(
            [(5.75, 32.05), (-5.75, 32.05)], 424.6, 1.4, S, closed=False, posts=3.84, w=0.42, gap=0.5
        ) if b.lod < 2 else b.box(-5.75, 31.7, 424.5, 5.75, 32.1, 426, S)
    with b.part('back pediment'):
        gable(b, 0, 7.4, -29.2, 0.6, 424.6, 1.5, 0.75, -1)


def porch(b):
    with b.part('porch'):
        x, y = 5.75, 37.42
        b.box(-6.05, 32.4, FOOT, 6.05, y, 410.6, G, top='paving')
        b.box(-x, 32.3, 414.75, x, y, b.pick(415.74, 415.74, 415.9), S, top='paving', bottom=True)
        p = [(-x, 32.45), (-x, y), (x, y), (x, 32.45)][::-1]
        b.sweep(p, [(-0.05, 415.35), (0.06, 415.35), (0.32, 415.7), (0.32, 415.85), (-0.25, 415.92)], S, closed=False)
        q = [(5.45, 32.5), (5.45, 37.05), (-5.45, 37.05), (-5.45, 32.5)]
        b.balustrade(q, 415.7, 0.86, S, closed=False, posts=3.0, w=0.32, gap=0.45) if b.lod < 2 else None
        g = [(5.05, 32.4), (5.05, 36.75), (-5.05, 36.75), (-5.05, 32.4)]
        if b.lod == 2:
            g = [(5.5, 32.4), (5.5, 37.3), (-5.5, 37.3), (-5.5, 32.4)]
            for a, c in zip(g, g[1:]):
                b.wall(a, c, 410.6, 414.75, S, [Opening(math.dist(a, c) / 2, 410.7, math.dist(a, c) * 0.8, 4)])
            return
        for a, c in zip(g, g[1:]):
            b.wall(a, c, 410.6, 414.75, 'glass')
        for u in (5.38, 4.58, 2.07, 1.27):
            [b.column(s * u, 37.12, 410.56, 414.75, 0.27, S, 'doric', 8) for s in (-1, 1)]
        for s in (-1, 1):
            b.box(s * 5.4 - 0.27, 32.45, 410.56, s * 5.4 + 0.27, 33.0, 414.75, S)
    with b.part('doors of the porch'):
        for u in (-3.3, 0, 3.3):  # small vaults of glass before the doors
            n = b.pick(8, 4)
            arc = [
                (u + 0.97 * math.cos(math.pi * i / n), 410.5 + 0.97 * math.sin(math.pi * i / n)) for i in range(n + 1)
            ]
            o = [(u + 0.97, 407.0), *arc, (u - 0.97, 407.0)]
            y0, y1 = 37.4, 38.95
            for (p, z), (q, v) in zip(o, o[1:]):
                b.face([(p, y0, z), (p, y1, z), (q, y1, v), (q, y0, v)], 'glass')
            b.face([(p, y1 - 0.02, z) for p, z in o][::-1], 'glass')
            if b.lod == 0:
                i_ = (
                    [(u + 0.85, 407.0)]
                    + [(u + (p - u) * 0.88, 410.5 + (z - 410.5) * 0.88) for p, z in arc]
                    + [(u - 0.85, 407.0)]
                )
                for k in range(len(o) - 1):
                    b.face(
                        [
                            (o[k][0], y1 + 0.04, o[k][1]),
                            (i_[k][0], y1 + 0.04, i_[k][1]),
                            (i_[k + 1][0], y1 + 0.04, i_[k + 1][1]),
                            (o[k + 1][0], y1 + 0.04, o[k + 1][1]),
                        ],
                        'steel',
                    )


AUD = [
    (12.75, 15.25),
    (4.95, 20.85),
    (-4.95, 20.85),
    (-12.75, 15.25),
    (-12.5, -1.85),
    (-9.3, -4.7),
    (9.3, -4.7),
    (12.5, -1.85),
]  # the eaves of the auditorium's roof
EYE = [(1.75, 7.65), (0.7, 8.4), (-0.7, 8.4), (-1.75, 7.65), (-1.75, 5.2), (-0.7, 4.45), (0.7, 4.45), (1.75, 5.2)]


def roofs(b):
    with b.part('roofs'):
        rear = [(-7.3, -29.0), (7.3, -29.0), (17.4, -29.0), (17.4, 2.4), (-17.4, 2.4), (-17.4, -29.0)]
        e = [(-17.75, -29.4), (17.75, -29.4), (17.75, 2.6), (-17.75, 2.6)]
        i = [(-16.6, -28.3), (16.6, -28.3), (16.6, 1.6), (-16.6, 1.6)]
        if b.lod < 2:
            b.rings([[(*p, 424.55) for p in e], [(*p, 424.75) for p in e], [(*p, 425.36) for p in i]], Z)
            b.flat(i, 425.36, 'gravel')
        else:
            b.rings([[(*p, z) for p in e] for z in (424.5, 425.2)], Z)
            b.flat(e, 425.2, 'gravel')
        f = Polygon(
            [
                (-13.42, 2.3),
                (13.42, 2.3),
                (13.42, 21.9),
                (16.65, 21.9),
                (16.65, 23.0),
                (17.3, 23.0),
                (17.3, 28.3),
                (10.8, 28.3),
                (10.8, 32.3),
                (-10.8, 32.3),
                (-10.8, 28.3),
                (-17.3, 28.3),
                (-17.3, 23.0),
                (-16.6, 23.0),
                (-16.6, 21.9),
                (-13.42, 21.9),
            ]
        )
        b.flat(f, 424.63, 'gravel')
        q = [
            (7.1, 21.0, 425.08),
            (7.1, 27.7, 425.38),
            (5.8, 27.7, 425.38),
            (5.8, 31.8, 425.62),
            (-5.8, 31.8, 425.62),
            (-5.8, 27.7, 425.38),
            (-7.1, 27.7, 425.38),
            (-7.1, 21.0, 425.08),
        ]
        b.face([q[0], q[1], q[6], q[7]], 'gravel')
        b.face([q[2], q[3], q[4], q[5]], 'gravel')
        b.wall((5.8, 31.8), (-5.8, 31.8), 424.55, 425.62, S)
        b.wall((-7.1, 21.0), (7.1, 21.0), 424.55, 425.08, 'gravel')
        if b.lod < 2:
            for a, c in ((q[0], q[1]), (q[6], q[7])):
                b.face([(*a[:2], 424.6), (*c[:2], 424.6), c, a], 'gravel')
            for s in (-1, 1) if b.lod == 0 else ():
                x0, x1 = sorted((s * 9.25, s * 11.85))
                b.box(x0, 20.6, 424.6, x1, 23.0, 425.65, Z)
        low = [
            (13.4, 2.4),
            (16.5, 2.4),
            (16.5, 9.8),
            (16.9, 9.8),
            (16.9, 14.55),
            (16.5, 14.55),
            (16.5, 21.95),
            (13.4, 21.95),
        ]
        for p in (low, mirror(low)):
            b.flat(p, b.pick(420.9, 420.9, 421.19), 'gravel')


def auditorium(b):
    n = len(AUD)
    cx, cy = 0, 6.4
    with b.part('auditorium roof'):
        for i in range(n):
            j = (i + 1) % n
            z = lambda k: 425.05 if k not in (5, 6) else 425.6
            b.face([(*AUD[i], z(i)), (*AUD[j], z(j)), (*EYE[j], 430.05), (*EYE[i], 430.05)], L) if i not in (
                4,
                6,
            ) else (
                b.face([(*AUD[i], z(i)), (*AUD[j], z(j)), (*EYE[j], 430.05)], L),
                b.face([(*AUD[i], z(i)), (*EYE[j], 430.05), (*EYE[i], 430.05)], L),
            )
            if i in (7, 0, 1, 2, 3):
                b.face([(*AUD[i], 424.5), (*AUD[j], 424.5), (*AUD[j], 425.05), (*AUD[i], 425.05)], Z)
        b.flat(EYE, 430.05, Z)
    with b.part('lantern'):
        k = b.pick(8, 8, 4)
        ph = 22.5
        r = lambda q: q
        b.lathe(
            cx,
            cy,
            [
                (1.55, 429.7),
                (1.55, 430.3),
                (1.35, 430.4),
                (1.35, 432.2),
                (1.72, 432.35),
                (1.72, 432.55),
                (1.42, 432.65),
                (1.25, 433.1),
                (0.9, 433.5),
                (0.42, 433.8),
                (0.2, 433.95),
                (0.12, 434.3),
                (0.28, 434.5),
                (0.1, 434.75),
                (0.03, 435.2),
                (0, 435.2),
            ]
            if b.lod == 0
            else [(1.45, 429.7), (1.45, 432.2), (1.72, 432.4), (1.25, 433.1), (0.4, 433.8), (0, 435.1)]
            if b.lod == 1
            else [(1.6, 429.7), (1.6, 432.5), (0, 434.6)],
            Z,
            k,
            30,
            ph,
        )
        if b.lod == 0:
            for i in range(8):
                t = math.radians(45 * i)
                u, v = math.cos(t), math.sin(t)
                m = 1.35 * math.cos(math.pi / 8) + 0.012
                p = [(cx + m * u - s * 0.36 * v, cy + m * v + s * 0.36 * u) for s in (-1, 1)]
                b.face([(*p[0], 430.6), (*p[1], 430.6), (*p[1], 432.05), (*p[0], 432.05)], 'glass')
                t += math.pi / 8
                x, y = cx + 1.6 * math.cos(t), cy + 1.6 * math.sin(t)
                b.lathe(x, y, [(0.12, 432.5), (0, 433.15)], Z, 4, 40)


def stage(b):
    """The stage house: blind and open arcades between corner piers, a curved mansard with round windows, the low roof over its crown."""
    hx, hy, y0, d, e = 11.4, 8.19, -12.85, 0.42, 1.75
    box = Polygon([(-hx, y0 - hy), (hx, y0 - hy), (hx, y0 + hy), (-hx, y0 + hy)])
    corner = [
        Polygon(
            [
                (x - (0 if s > 0 else d), v - (0 if t > 0 else d)),
                (x + e + (d if s > 0 else 0) - (e if s > 0 else 0) * 0, v - (0 if t > 0 else d)),
                (x + e + (d if s > 0 else 0), v + e + (d if t > 0 else 0)),
                (x - (0 if s > 0 else d), v + e + (d if t > 0 else 0)),
            ]
        )
        for s, x in ((-1, -hx), (1, hx - e))
        for t, v in ((-1, y0 - hy), (1, y0 + hy - e))
    ]
    ring = list(unary_union([box, *corner]).exterior.coords)[:-1]
    ring = ring if Polygon(ring).exterior.is_ccw else ring[::-1]
    ring = [
        p
        for k, p in enumerate(ring)
        if abs(
            (p[0] - ring[k - 1][0]) * (ring[(k + 1) % len(ring)][1] - p[1])
            - (p[1] - ring[k - 1][1]) * (ring[(k + 1) % len(ring)][0] - p[0])
        )
        > 1e-6
    ]
    if b.lod == 2:
        ring = list(box.buffer(0.1, join_style=2).exterior.coords)[:-1]
        ring = ring if Polygon(ring).exterior.is_ccw else ring[::-1]
    with b.part('stage house'):
        for i, a in enumerate(ring):
            c = ring[(i + 1) % len(ring)]
            l = math.dist(a, c)
            ops = []
            if l > 10 and b.lod < 2:
                ends = abs(a[1] - c[1]) < 0.1
                mids = (-8.0 + 0.0, -4.0, 0, 4.0, 8.0) if ends else (-4.5, 0, 4.5)
                g = None if ends else 'glass'
                for m in mids:
                    ops += [
                        Opening(
                            l / 2 + m + k,
                            428.45,
                            0.95,
                            2.25,
                            'arch',
                            0.16 if ends else 0.3,
                            S if ends else 'glass',
                            frame=None if ends else (0.13, 0.06),
                        )
                        for k in (-0.68, 0.68)
                    ]
            b.wall(a, c, 424.7, 431.7, S, [q for q in ops] if b.lod == 0 else [q for q in ops if q.glass == 'glass'])
            if l > 10 and b.lod == 0:
                for m in (-6, -2, 2, 6) if abs(a[1] - c[1]) < 0.1 else (-2.25, 2.25):
                    b.block(a, c, l / 2 + m - 0.32, l / 2 + m + 0.32, 428.2, 431.3, 0.1, S)
        b.flat(ring, 432.19, S)
        b.cornice(ring, 432.22, 0.7, 0.72, S, dentils=1.3 if b.lod == 0 else 0)
        if b.lod == 0:
            b.sweep(ring, [(-0.05, 427.45), (0.1, 427.45), (0.1, 427.75), (-0.05, 427.85)], S)
    with b.part('mansard'):
        r = lambda hw, z: [
            (x, y, z)
            for x, y in ((-hw, y0 - hw + 3.23), (hw, y0 - hw + 3.23), (hw, y0 + hw - 3.23), (-hw, y0 + hw - 3.23))
        ]
        prof = [
            (11.6, 432.2),
            (11.5, 432.5),
            (11.22, 432.6),
            (11.2, 433.4),
            (11.07, 434.4),
            (10.8, 435.45),
            (10.4, 436.25),
            (9.95, 436.95),
            (9.3, 437.65),
            (8.5, 438.3),
            (7.5, 438.92),
        ]
        prof = prof if b.lod == 0 else [prof[k] for k in ((0, 2, 4, 6, 8, 10) if b.lod == 1 else (0, 5, 10))]
        b.rings([r(*p) for p in prof], L, 16)
        crown = (
            [(7.52, 438.75), (7.4, 439.3), (7.62, 439.62), (7.62, 439.78)]
            if b.lod < 2
            else [(7.55, 438.8), (7.55, 439.7)]
        )
        b.rings([r(*p) for p in crown], Z)
        k = r(*crown[-1])
        t0, t1 = (-3.4, y0 - 0.1, 441.05), (3.4, y0 - 0.1, 441.05)
        b.face([k[0], k[1], t1, t0], Z)
        b.face([k[1], k[2], t1], Z)
        b.face([k[2], k[3], t0, t1], Z)
        b.face([k[3], k[0], t0], Z)
        if b.lod < 2:
            for x in (-3.3, 3.3):
                b.lathe(
                    x,
                    y0 - 0.1,
                    [
                        (0.3, 440.9),
                        (0.13, 441.6),
                        (0.24, 441.85),
                        (0.1, 442.1),
                        (0.15, 442.45),
                        (0.04, 442.7),
                        (0.025, 443.85),
                        (0, 443.85),
                    ]
                    if b.lod == 0
                    else [(0.2, 440.9), (0.08, 442.3), (0, 443.8)],
                    Z,
                    b.pick(7, 4),
                    40,
                )
            for u, z, front_ in [(v, 436.0, 1) for v in (-5.7, 0, 5.7)] + [(v, 436.0, -1) for v in (-4.25, 4.25)]:
                oculus(b, u, y0 + front_ * 7.55, z, 0 if front_ > 0 else 180)
            for s in (-1, 1):
                oculus(b, s * 10.75, y0, 435.8, 90 * s)
    with b.part('urns'):
        for s in (-1, 1) if b.lod < 2 else ():
            for v in (y0 - 8.55, y0 + 8.55):
                x = s * 11.72
                b.box(x - 0.58, v - 0.58, 432.1, x + 0.58, v + 0.58, 433.3, S)
                b.lathe(
                    x,
                    v,
                    [
                        (0.3, 433.3),
                        (0.2, 433.5),
                        (0.42, 433.95),
                        (0.5, 434.35),
                        (0.36, 434.6),
                        (0.5, 434.85),
                        (0.3, 435.05),
                        (0, 435.05),
                    ]
                    if b.lod == 0
                    else [(0.35, 433.3), (0.48, 434.6), (0, 435.05)],
                    S,
                    b.pick(6, 4),
                    40,
                )


def oculus(b, x, y, z, face):
    """A round window in a frame of zinc standing out of the mansard."""
    n = b.pick(10, 6)
    c = lambda r, d: [
        (r * math.cos(math.tau * (i + 0.5) / n), -d, r * math.sin(math.tau * (i + 0.5) / n)) for i in range(n)
    ]
    with b.at(x, y, z, turn=180 - face):
        o, i, g, far = c(0.95, 0.35), c(0.66, 0.35), c(0.66, 0.15), c(0.95, -1.6)
        for k in range(n):
            m = (k + 1) % n
            b.face([far[k], far[m], o[m], o[k]], Z)
            if b.lod == 0:
                b.face([o[k], o[m], i[m], i[k]], Z)
                b.face([i[k], i[m], g[m], g[k]], Z)
        b.face(g, 'glass') if b.lod == 0 else (b.face(o, Z), b.face(c(0.66, 0.4), 'glass'))
        if b.lod == 0:
            b.hull(
                [(e * 0.8, y, 0.72) for e in (-1, 1) for y in (-0.45, 0.4)]
                + [(0, -0.45, 1.3), (0, 0.6, 1.3), (-0.8, -0.45, 0.6), (0.8, -0.45, 0.6)],
                Z,
            )


def sitting(b, x, y, z, h, face):
    """A seated figure whose knees stand out over the edge of its block: closed from below."""
    b.statue(x, y, z, h, S, face, seated=True)
    n = b.pick(8, 4)
    with b.at(x, y, z, turn=180 - face):
        b.flat(
            [
                (
                    0.21 * h * math.cos(math.tau * (i + 0.5) / n),
                    -0.14 * h + 0.24 * h * math.sin(math.tau * (i + 0.5) / n),
                )
                for i in range(n)
            ],
            0,
            S,
            up=False,
        )


def statues(b):
    if b.lod == 2:
        with b.part('statues'):
            for s in (-1, 1):
                b.pyramid(circle(s * 8.25, 30.3, 1.1, 3), 426.0, 430.9, S)
        return
    with b.part('statues'):
        for s in (-1, 1):
            x, y, z = s * 8.25, 30.25, 426.75
            b.hull(
                [(x + i * 1.35, y + j * 1.0, z) for i in (-1, 1) for j in (-1, 1)]
                + [(x + i * 1.0, y + j * 0.7, z + 0.75) for i in (-1, 1) for j in (-1, 1)],
                S,
            )
            b.statue(x, y, z + 0.7, 3.05, S, 0, arms=1)
            for k in (-1, 1):  # wings, and the two children at the figure's feet
                b.hull(
                    [
                        (x + k * 0.15, y - 0.25, z + 2.6),
                        (x + k * 0.15, y - 0.45, z + 3.1),
                        (x + k * 1.05, y - 1.05, z + 4.0),
                        (x + k * 1.15, y - 0.95, z + 3.6),
                        (x + k * 0.6, y - 0.5, z + 2.0),
                        (x + k * 0.4, y - 0.7, z + 3.4),
                    ],
                    S,
                )
                if b.lod == 0:
                    b.statue(x + k * 0.85, y + 0.3, z + 0.55, 1.7, S, 0, seated=True)
            x = s * 16.35
            sitting(b, x, 28.0, 425.8, 2.1, 0)
            for k in (-1, 1):
                b.hull(
                    [
                        (x + k * 0.12, 27.75, 426.9),
                        (x + k * 0.12, 27.6, 427.2),
                        (x + k * 0.8, 27.35, 427.4),
                        (x + k * 0.85, 27.45, 427.0),
                        (x + k * 0.5, 27.6, 426.5),
                    ],
                    S,
                )
            sitting(b, s * 16.75, 22.9, 425.8, 2.0, 90 * s)
