"""Bahnhof Luzern: Santiago Calatrava's front hall (1989), the long building of Ammann & Baumann behind it (1991), the platform hall of 1896 and the
old portal of the same year, which has stood alone on the square since the fire of 1971.

Measured: swissSURFACE3D (all roofs, the section of the front hall, vaults, sun screens), swissBUILDINGS3D 3.0, SWISSIMAGE. The portal was read off a photo
from the lake side whose standpoint was solved (45 pixels a metre); columns of the front hall, windows and corner bay from photos and an aerial picture of 1992.
Own frame: x along the front towards the east, y towards the lake; the middle of the portal is x 2.2. Heights: square 435.9, wing of the front hall 449.1,
eaves 457.9, top storey 460.9, crowns of the platform hall 449.0, raised hand of the Zeitgeist 458.9.
Not known: the walls of the inner yard behind the west corner. The front hall's opening into the ground below the square is left out."""

import math
from shapely.geometry import Polygon, box
from kit.build import Opening as O, rect, offset
from kit.station import slab, dial, sbb

IGNORE = [
    (-52, -1.7, 56, 13, 'inside the front hall: the laser goes through its glass roof'),
    ([(-42, -181), (52, -181), (52, -29), (-42, -29)], 430, 445.4, 'tie rods, wires and lamps in the platform hall'),
    (-47.2, -183, -44.6, -36.2, 'the wall of the neighbouring building'),
    (-67, -40, -53.4, -36.2, 'the neighbouring building'),
    (50.9, -39, 70, -34.6, 'the neighbouring building'),
    (50.9, -39, 55.6, -31, 'the neighbouring building'),
    (49, -184, 54, -179.5, 'the neighbouring building'),
    (
        [(49, -184), (56, -184), (56, -34), (49, -34)],
        446.5,
        475,
        'the neighbouring building stands over the edge of the hall',
    ),
    ([(-54, -41), (-46, -41), (-46, -38), (-54, -38)], 450, 470, 'the neighbouring building'),
]


def build(b):
    front(b)
    long(b)
    corners(b)
    hall(b)
    portal(b)


def west(y):
    return -51.0 - 0.115 * (y + 1.8)


def east(y):
    return 55.2 + 0.112 * (y + 1.8)


def along(b, sec, mat, tone=None):
    """A section (y, z), counter-clockwise seen from the east, drawn from end to end of the front hall, whose ends open towards the square."""
    b.rings([[(e(y), y, z) for y, z in sec] for e in (west, east)], mat, cap0=mat, cap1=mat, tone=tone)


def between(p, x):
    for (a, u), (c, v) in zip(p, p[1:]):
        if a <= x <= c:
            return u + (v - u) * (x - a) / (c - a)
    return p[0][1] if x < p[0][0] else p[-1][1]


# -- the front hall

ROOF = [(-1.7, 448.72), (4.5, 446.95), (7.3, 446.4), (8.1, 445.95), (13.3, 444.95)]
WING = [
    (13.0, 447.0),
    (13.6, 446.95),
    (15.5, 447.4),
    (17.5, 448.15),
    (19.45, 448.95),
    (19.5, 449.1),
    (17.0, 448.9),
    (14.0, 448.3),
    (13.0, 447.8),
]
COLUMN = [
    (435.7, 9.4, 10.7),
    (439.0, 9.7, 10.95),
    (442.0, 10.3, 11.75),
    (444.0, 11.1, 13.0),
    (444.9, 11.8, 13.75),
    (445.35, 12.3, 13.75),
    (446.2, 12.5, 13.6),
    (447.3, 13.05, 13.95),
]


def front(b):
    with b.part('front-glass'):
        g0, g1 = (8.9, 435.7), (10.2, 445.52)
        b.face([(east(g0[0]), *g0), (west(g0[0]), *g0), (west(g1[0]), *g1), (east(g1[0]), *g1)], 'glass-wall')
        for e in (west, east):
            q = [
                (e(y) + (0.02 if e is west else -0.02), y, z)
                for y, z in [(-1.6, 435.7), g0, g1, (8.1, 445.85), (4.5, 446.85), (-1.6, 448.6)]
            ]
            b.face(q if e is east else q[::-1], 'glass-wall')
    with b.part('front-roof'):
        r = b.pick(ROOF, ROOF[:2] + ROOF[3:], [ROOF[0], ROOF[-1]])
        along(b, [(y, z - 0.12) for y, z in r] + r[::-1], 'glass-roof')
        if b.lod < 2:
            along(b, [(13.1, 444.62), (13.5, 444.62), (13.5, 445.02), (13.1, 445.02)], 'white-metal')
        w = b.pick(WING, [WING[i] for i in (0, 1, 3, 5, 7)], [WING[i] for i in (1, 5, 7)])
        along(b, w, 'concrete')
        if b.lod == 0:  # the wing is held by rods down to the glass roof
            for i in range(46):
                x = 2.2 + 2.394 * (i - 22)
                x += 0 if west(9) < x < east(9) else 99
                x < 60 and b.beam((x, 13.4, 447.95), (x, 7.7, 446.3), 0.1, 0.14, 'white-metal', caps=False)
    with b.part('front-columns'):
        c = b.pick(COLUMN, [COLUMN[i] for i in (0, 3, 5, 7)], [COLUMN[0], COLUMN[4]])
        for i in range(16):
            x = 2.2 + 7.18 * (i - 7.5)
            t = lambda z: 0.42 if z < 444 else 0.36 if z < 445.4 else 0.27
            if b.lod == 2 and i % 3:
                continue
            b.rings(
                [
                    [(x - t(z), y0, z), (x + t(z), y0, z), (x + t(z) * 0.8, y1, z), (x - t(z) * 0.8, y1, z)]
                    for z, y0, y1 in c
                ],
                'concrete',
            )
            if b.lod == 0:
                b.lathe(x, 13.32, [(0.09, 435.7), (0.09, 444.8)], 'steel', 6, 60)
    if b.lod < 2:
        with b.part('front-signs'):
            dial(b, (3.2, 10.55), (1.2, 10.55), 1, 442.35, 0.68, 0.22, 0.9)
            sbb(b, (4.5, 10.3), (0, 10.3), 0.2, 441.0, 0.42, 0.35, 3.4, back=0.1)
            [b.box(x - 0.04, 9.55, 440.93, x + 0.04, 10.45, 441.0, 'white-metal', bottom=True) for x in (0.9, 3.9)]


# -- the long building

NORTH = [
    (-61.4, -11.6),
    (-56.7, -8.4),
    (-38.8, -6.0),
    (-25.1, -4.7),
    (-9.9, -3.8),
    (9.6, -3.7),
    (36.8, -5.3),
    (58.8, -8.0),
    (61.5, -8.6),
]  # the eaves of the top storey …
SOUTH = [
    (-59.9, -28.0),
    (-42.6, -25.3),
    (-30.6, -23.9),
    (-15, -22.7),
    (-0.4, -22.35),
    (15, -22.6),
    (29.4, -23.4),
    (47.4, -25.4),
    (64.1, -26.95),
]  # … and of the bent south front
WALL = [
    (67.75, -1.65),
    (-63.25, -1.65),
    (-63.7, -6),
    (-64.1, -9),
    (-64.5, -12.5),
    (-64.65, -17),
    (-64.65, -26.2),
    (-59.7, -26.2),
]  # stone walls, against the clock
EASTW = [(65.2, -26.6), (69.2, -26.9), (69.2, -20), (69.0, -13), (68.7, -9), (68.1, -5)]
TOP = 457.45


def long(b):
    k = 1 if b.lod < 2 else 2
    so = SOUTH[::k]
    no = NORTH[::k]
    inner = [(x, y + 1.3) for x, y in so]
    plan = WALL[:2] + WALL[2:][::k][:-1] + [WALL[-2], WALL[-1]] + inner + EASTW[::k]
    lens = so + [(65.7, -17.8), (65.5, -10.9)] + no[::-1] + [(-61.5, -18)]
    G = 'granite'
    par = 0.45 if b.lod < 2 else 0.0
    with b.part('building'):
        a, c = plan[0], plan[1]
        u = lambda x: a[0] - x
        n = b.pick(77, 1, 1)
        rows = ((451.25, 452.95), (454.6, 456.3))
        b.wall(
            a,
            c,
            435,
            TOP + par,
            G,
            [O(u(2.1), 435.05, 106.0, 14.6, depth=0.9, glass='glass-wall')]
            + [O(u(2.0), z0, 123.2, z1 - z0, depth=0.32, glass='glass', tone=-4) for z0, z1 in rows],
        )
        if b.lod == 0:
            P, _ = b.on_wall(a, c)
            for z0, z1 in rows:
                for z in (z0 - 0.1, z1 - 0.02):
                    b.block(a, c, u(63.7), u(-59.7), z, z + 0.12, 0.14, 'white-metal')
                for i in range(n + 1):
                    s = u(63.6) + i * 123.2 / n
                    x = a[0] - s
                    b.box(x - 0.24, -1.95, z0, x + 0.24, -1.53, z1, 'white-metal', top=False)
        for p, q in zip(plan[1:], plan[2:] + plan[:1]):
            glass = p in inner and q in inner
            b.face(
                [(*p, 435), (*q, 435), (*q, TOP + (0.0 if glass else par)), (*p, TOP + (0.0 if glass else par))],
                'glass-wall' if glass else G,
            )
        b.flat(plan, TOP, 'gravel')
        if b.lod < 2:  # the parapet, open towards the bent south front
            e = [p for p in EASTW] + WALL
            i = offset(e, -0.45, closed=False)
            b.rings(
                [[(*p, TOP + 0.45) for p in e], [(*p, TOP + 0.45) for p in i], [(*p, TOP) for p in i]], G, closed=False
            )
    with b.part('ledges'):
        if b.lod < 2:
            for z in (457.3, 453.95, 450.25)[: b.pick(3, 2, 0)]:
                b.prism(so + [(x, y + 0.1) for x, y in inner[::-1]], z - 0.22, z, 'concrete', bottom=True)
    with b.part('top-storey'):
        core = (
            [(x, y + 1.3) for x, y in so]
            + [(64.0, -17.5), (63.8, -12.2)]
            + [(x * 0.985, y - 1.8) for x, y in no[::-1]]
            + [(-59.8, -18)]
        )
        b.prism(core, TOP, 460.3, 'glass-wall', top=False)
        up = (
            [(x, y + 0.02) for x, y in so]
            + [(65.6, -17.8), (65.4, -10.9)]
            + [(x, y - 1.5) for x, y in no[::-1]]
            + [(-61.4, -18)]
        )
        if b.lod < 2:
            b.prism(lens, 460.15, 460.45, 'white-metal', bottom=True)
        b.prism(up, 460.4 if b.lod < 2 else 460.2, 460.8, 'white-metal', top='gravel', bottom=b.lod == 2)
        if b.lod < 2:
            b.flag(2.3, -6.25, 460.75, 8.3, 2.2, face=0)
    with b.part('roof-plant'):
        if b.lod == 2:
            return
        for x0, x1, y0, y1, h0, h1 in (
            (-57.8, -45.5, -17.0, -11.6, 462.5, 461.0),
            (62.6, 48.5, -17.5, -11.5, 462.55, 461.0),
        ):  # the lift houses, like upturned boats
            m, d = (y0 + y1) / 2, (y1 - y0) / 2
            s = 1 if x1 > x0 else -1
            e = [(x0, m - d), (x0, m + d), (x0 + s * 7, m + d * 0.75), (x1, m), (x0 + s * 7, m - d * 0.75)]
            b.hull(
                [(x, y, 460.7) for x, y in e] + [(x, y, h0 + (h1 - h0) * abs(x - x0) / abs(x1 - x0)) for x, y in e],
                'white-metal',
            )
        for q in (
            (
                (-36, -18.5, -33.4, -13.7, 463.15),
                (-40.3, -17.9, -38.1, -15.6, 463.2),
                (-27, -17, -25, -15.2, 461.6),
                (-21, -16.3, -19, -14.8, 461.6),
                (-1.6, -12.6, -0.4, -8, 462.2),
                (-0.4, -13, 5, -12, 462.2),
                (5.5, -15, 21, -13.4, 462.7),
                (8.8, -16.3, 10.6, -11.8, 463.0),
                (21.6, -14, 24, -11, 463.0),
                (25.2, -14.2, 26.6, -10.6, 463.0),
                (27.4, -14.4, 29.2, -12.6, 462.8),
                (33.6, -16.8, 35.4, -15.2, 463.2),
                (35.4, -16.8, 45, -15.2, 462.5),
                (15, -17.4, 33.6, -15.05, 461.8),
                (45.2, -19.4, 57, -17.5, 461.5),
                (-56.8, -20.8, -45.3, -17.1, 461.7),
                (30, -10.2, 32.6, -9.5, 463.2),
                (17.5, -13.4, 19.5, -12.5, 463.2),
                (-55.8, -10.6, -54.9, -9.6, 462.6),
            )
            if b.lod == 0
            else (
                (-36, -18.5, -33.4, -13.7, 463.1),
                (5.5, -16.8, 45, -13.4, 462.4),
                (21.6, -14.2, 29.2, -11, 463),
                (45.2, -19.4, 57, -17.5, 461.5),
                (-56.8, -20.8, -45.3, -17.1, 461.7),
            )
        ):
            b.box(*q[:2], 460.75, *q[2:4], q[4], 'aluminium')
        for f in (
            ((-7.7, 0.0026), (-18.0, 0.0012)) if b.lod == 0 else ()
        ):  # two rows of upright solar panels that follow the bend
            for i in range(14):
                x0, x1 = -42 + i * 6.3, -42 + i * 6.3 + 6.3
                y0, y1 = (f[0] - f[1] * (x - 1) ** 2 for x in (x0, x1))
                b.beam((x0, y0, 462.3), (x1, y1, 462.3), 0.08, 2.1, 'blue-roof')
                b.box(x0 + 3, (y0 + y1) / 2 + 0.08, 460.7, x0 + 3.1, (y0 + y1) / 2 + 0.18, 461.6, 'steel')


def corners(b):
    with b.part('bay'):  # the leaning window over the Zentralstrasse
        lo, hi = (
            [(-64.3, -25.9), (-64.3, -10), (-64.75, -10.4), (-64.9, -25.9)],
            [(-63.9, -25.9), (-63.9, -8.8), (-65.2, -8.9), (-66.3, -13), (-66.35, -25.9)],
        )
        b.hull([(x, y, 437.6) for x, y in lo] + [(x, y, 449.4) for x, y in hi], 'glass-wall')
        if b.lod < 2:
            b.prism(offset([hi[0], *hi[:0:-1]][::1], 0.08), 449.38, 449.6, 'concrete', bottom=True)
    with b.part('flues'):
        if b.lod < 2:
            for x, y, r, z0, z1 in (
                (-55.2, -33.9, 0.8, 448.9, 465.25),
                (-57.2, -33.9, 0.8, 448.9, 465.25),
                (57.9, -34.0, 0.8, 453.3, 464.6),
                (57.9, -32.0, 0.8, 453.3, 464.6),
                (-55.6, -31.0, 0.6, 448.9, 454.4),
                (-57.2, -31.0, 0.6, 448.9, 454.4),
            ):
                b.lathe(
                    x,
                    y,
                    [(r, z0), (r, z1), (r - 0.12, z1), (r - 0.12, z1 - 0.3), (0, z1 - 0.3)]
                    if b.lod == 0
                    else [(r, z0), (r, z1), (0, z1)],
                    'steel',
                    b.pick(14, 6),
                    50,
                )
            b.box(64.6, -24.9, TOP - 0.05, 66.2, -22.9, 462.5, 'aluminium')
            b.lod or b.lathe(65.5, -18.4, [(0.12, 460.3), (0.12, 462.6), (0, 462.6)], 'steel', 6, 50)
    with b.part('corners'):
        w = [
            (-53.6, -26.0),
            (-61.0, -26.0),
            (-62.5, -28.6),
            (-63.05, -32),
            (-62.95, -35),
            (-62.5, -37.2),
            (-53.6, -37.2),
        ]
        w = w if b.lod < 2 else w[:2] + w[3:4] + w[5:]
        b.prism(offset(w, -0.25), 435, 448.5, 'glass-wall', top=False)
        b.prism(w, 448.4, 448.95, 'concrete', bottom=b.lod < 2, top='gravel')
        if b.lod < 2:
            b.prism([(-64.75, -37.8), (-60, -37.8), (-60, -24), (-64.6, -24)], 439.5, 439.9, 'concrete', bottom=True)
        lo = [(55.7, -26.0), (55.7, -30.7), (67.05, -30.7), (66.0, -26.0)]
        hi = [(55.7, -30.5), (55.7, -35.6), (67.4, -35.6), (67.45, -33), (67.0, -30.5)]
        b.prism(lo, 435, 449.65, 'glass-wall', top='gravel')
        b.prism(hi, 435, 453.0, 'glass-wall', top=False)
        b.prism(offset(hi, 0.12), 452.9, 453.4, 'concrete', top='gravel', bottom=b.lod < 2)
        # the glass roof between the bent front and the platform hall
        z = lambda y: 444.5 + (y + 29.5) * 0.31
        X = b.pick([-53 + 3.6 * i for i in range(30)], [-53, -30, -10, 10, 30, 51.4], [-53, 0, 51.4])
        yn = lambda x: between([(p, q + 0.35) for p, q in SOUTH], x)
        for i, (x0, x1) in enumerate(zip(X, X[1:])):
            b.face(
                [(x0, -29.5, z(-29.5)), (x1, -29.5, z(-29.5)), (x1, yn(x1), z(yn(x1))), (x0, yn(x0), z(yn(x0)))],
                'white-metal',
            )
            b.lod < 2 and b.face(
                [
                    (x0, yn(x0), z(yn(x0)) - 0.1),
                    (x1, yn(x1), z(yn(x1)) - 0.1),
                    (x1, -29.5, z(-29.5) - 0.1),
                    (x0, -29.5, z(-29.5) - 0.1),
                ],
                'white-metal',
            )
            b.lod < 2 and b.face(
                [
                    (x0, -29.5, z(-29.5) - 0.1),
                    (x1, -29.5, z(-29.5) - 0.1),
                    (x1, -29.5, z(-29.5)),
                    (x0, -29.5, z(-29.5)),
                ],
                'white-metal',
            )
        if b.lod == 0:
            for x0, x1 in zip(X, X[1:]):
                c = [
                    (x0 + 1.0, -29.2),
                    (x1 - 1.0, -29.2),
                    (x1 - 1.0, yn(x1 - 1.0) - 0.45),
                    (x0 + 1.0, yn(x0 + 1.0) - 0.45),
                ]
                b.rings([[(x, y, z(y) + d) for x, y in c] for d in (-0.02, 0.14)], 'white-metal')
                b.face([(x, y, z(y) + 0.14) for x, y in c], 'glass-roof')
        b.box(51.2, -37, 444.9, 55.8, -26.2, 445.6, 'concrete', bottom=True)


# -- the platform hall

VALLEYS, CROWNS, CZ, VZ = (-41.5, -24.9, -6.8, 11.3, 30.3, 51.0), (-33.2, -15.75, 2.3, 20.8, 40.6), 449.0, 445.65
Y0, Y1, S0, S1 = -180.7, -29.2, -127.0, -44.0


def vault(b, x0, x1, y0, y1, crown=CZ, n=10, skylight=False):
    m, h = (x0 + x1) / 2, (x1 - x0) / 2
    r = (h * h + (crown - VZ) ** 2) / (2 * (crown - VZ))
    t = math.asin(h / r)
    at = lambda q, d=0.0: (m + (r + d) * math.sin(q), crown - r + (r + d) * math.cos(q))
    e = lambda d: [at(t - 2 * t * i / n, d) for i in range(n + 1)]  # from the east end of the arc to the west
    ring = e(-0.16)[::-1] + e(0) if b.lod < 2 else [(x0, VZ - 0.5), (x1, VZ - 0.5)] + e(0)
    b.rings([[(x, y, z) for x, z in ring] for y in (y1, y0)], 'zinc', 30, cap0='zinc', cap1='zinc')
    if skylight:
        p = (
            [(3.4, 448.54), (3.4, 448.9), (2.1, 449.42), (0, 449.76), (-2.1, 449.42), (-3.4, 448.9), (-3.4, 448.54)]
            if b.lod == 0
            else [(3.4, 448.54), (3.4, 448.9), (0, 449.8), (-3.4, 448.9), (-3.4, 448.54)]
        )
        q = [[(m + x, y, z) for x, z in p] for y in (S1, S0)]
        b.rings([q[0][1:-1], q[1][1:-1]], 'glass-roof', closed=False)
        for j in (0, -2):
            b.rings([k[j : j + 2] if j == 0 else k[-2:] for k in q], 'zinc', closed=False)
        b.face(q[0][::-1], 'zinc')
        b.face(q[1], 'zinc')


def hall(b):
    with b.part('platform-hall'):
        for x0, x1 in zip(VALLEYS, VALLEYS[1:]):
            vault(b, x0, x1, Y0, Y1, n=b.pick(12, 5, 3), skylight=b.lod < 2)
        vault(b, -53.9, -41.55, -38.3, Y1, 448.45, b.pick(8, 4, 3))
        if b.lod == 2:
            return
        b.box(-46.0, Y0, 443.3, -41.6, -38.4, 443.75, 'zinc', bottom=True)
        for x in VALLEYS:
            b.box(x - 0.22, Y0 + 0.1, 444.9, x + 0.22, Y1 - 0.1, 445.75, 'steel', bottom=True)
            for i in range(13):
                y = Y0 + 0.6 + i * 12.5
                if b.lod == 0 or i % 3 == 0:
                    b.box(x - 0.2, y - 0.2, 435.3, x + 0.2, y + 0.2, 444.95, 'steel', top=False)
                if b.lod == 0:  # the arched girders between them
                    for s in (-1, 1):
                        if Y0 < y + s * 3.4 < Y1:
                            b.beam((x, y + s * 0.15, 443.1), (x, y + s * 3.2, 444.95), 0.14, 0.25, 'steel', caps=False)


# -- the old portal


def portal(b):
    S, G = 'molasse', 'granite'
    n = b.pick(24, 8, 3)
    with b.at(2.2, 0), b.part('portal'):
        a, c = (0, 63.2), (-10, 63.2)  # u to the west (left when seen from the south: it is symmetric)
        arc = lambda r, z, m=n: [
            (r * math.cos(math.pi * i / m), z + r * math.sin(math.pi * i / m)) for i in range(m + 1)
        ]
        ring = lambda r0, z0, r1, z1, m=n: Polygon(arc(r1, z1, m) + arc(r0, z0, m)[::-1])
        body = Polygon([(8.0, 444.9)] + arc(8.0, 445.2) + [(-8.0, 444.9)]).difference(
            Polygon([(5.05, 444.0)] + arc(5.05, 444.95) + [(-5.05, 444.0)])
        )
        slab(b, a, c, body, -4.4, 0, G)
        if b.lod < 2:
            slab(b, a, c, ring(5.02, 444.96, 5.7, 444.96), -0.3, 0.14, S, back=False) if b.lod == 0 else None
            b.lod == 0 and slab(b, a, c, ring(6.95, 444.96, 7.6, 445.2), -0.2, 0.22, S, back=False)
            for d0, d1 in ((-0.2, 0.8), (-4.8, -4.2)):
                slab(b, a, c, ring(7.95, 445.2, 8.5, 445.2), d0, d1, S)
        if b.lod == 0:
            P, _ = b.on_wall(a, c)
            for i in range(19):
                t = math.pi * (0.135 + 0.73 * i / 18)
                q = lambda r, w: (r * math.cos(t) - w * math.sin(t), 445.2 + r * math.sin(t) + w * math.cos(t))
                slab(
                    b,
                    a,
                    c,
                    Polygon([q(7.05, -0.17), q(7.98, -0.2), q(7.98, 0.2), q(7.05, 0.17)]),
                    0.1,
                    0.6,
                    S,
                    back=False,
                )
        # the three arches below, on columns
        holes = [
            Polygon(
                [(m + 1.42, 440.0)] + [(m + x, z) for x, z in arc(1.42, 441.0, b.pick(12, 6, 4))] + [(m - 1.42, 440.0)]
            )
            for m in ((-3.87, 0, 3.87) if b.lod < 2 else ())
        ]
        w = box(-5.85, 440.95, 5.85, 444.05)
        for h in holes:
            w = w.difference(h)
        slab(b, a, c, w, -2.6, -0.4, S)
        slab(b, a, c, box(-5.85, 444.0, 5.85, 444.95), -2.8, -0.1, S)
        b.lod < 2 and slab(b, a, c, box(-5.85, 444.62, 5.85, 444.97), -3.1, 0.25, S)
        for m in (-5.65, -1.935, 1.935, 5.65):
            k = 0.35 if abs(m) > 5 else 0.62
            for y in (62.2, 61.05):
                b.lod < 2 and b.column(
                    m,
                    y,
                    437.0 if b.lod == 0 else 436.94,
                    440.92,
                    0.33,
                    'red-stone' if b.lod == 0 else S,
                    'corinthian' if b.lod == 0 else 'doric',
                    b.pick(14, 5),
                )
            if b.lod == 2:
                b.box(m - 0.35, 60.7, 435.6, m + 0.35, 62.5, 441, S, top=False)
                continue
            b.box(m - k, 60.5, 435.6, m + k, 62.85, 437.0, G)
        if b.lod == 0:
            for m in (-3.87, 0, 3.87):
                slab(
                    b,
                    a,
                    c,
                    Polygon(
                        [(m + x, z) for x, z in arc(1.8, 441.0, 12)]
                        + [(m + x, z) for x, z in arc(1.4, 441.0, 12)[::-1]]
                    ).intersection(box(m - 1.8, 441, m + 1.8, 443)),
                    -0.5,
                    -0.24,
                    S,
                    back=False,
                )
                b.box(m - 0.28, 62.8, 442.5, m + 0.28, 63.35, 443.6, S, bottom=True)
        # the lunette: glass, two columns and the clock
        slab(b, a, c, Polygon(arc(5.1, 444.95)), -2.1, -2.0, 'glass-roof')
        if b.lod < 2:
            for m in (-1.9, 1.9):
                b.column(m, 62.0, 445.0, 449.7, 0.27, S, 'corinthian' if b.lod == 0 else 'doric', b.pick(12, 6))
            slab(
                b, a, c, box(-2.4, 449.4, 2.4, 449.95).intersection(Polygon(arc(5.05, 444.95))), -1.6, -0.8, S
            ) if b.lod == 0 else None
            dial(b, (1, 62.4), (-1, 62.4), 1, 447.0, 0.7, 0.04, 1.25)
        for s in (-1, 1):
            with b.at(0, 0, mirror=s < 0):
                pier(b, S, G)
    with b.at(2.2, 0), b.part('zeitgeist'):
        if b.lod == 2:
            b.pyramid(rect(-1.6, 60.3, 1.6, 62.2), 453.6, 458.6, 'copper')
            return
        b.box(-2.35, 60.1, 453.3, 2.35, 62.4, 454.1, S)
        b.hull(
            [
                (x, y, z)
                for x, z in ((-2.2, 454.05), (2.2, 454.05), (-1.5, 454.75), (1.5, 454.75))
                for y in (60.4, 62.2)
            ],
            'copper',
        )
        b.hull(
            [(x, y, z) for x, z in ((-0.95, 454.7), (0.95, 454.7), (-0.8, 455.7), (0.8, 455.7)) for y in (60.7, 61.9)],
            'copper',
        )
        b.statue(0, 61.2, 455.15, 3.2, 'copper', face=0, seated=True)
        b.beam((0.42, 61.2, 457.45), (0.12, 61.35, 458.85), 0.2, 0.2, 'copper')
        for s in (-1, 1):
            b.statue(s * 1.65, 61.4, 454.3, 1.85, 'copper', face=0, seated=True)
            b.hull(
                [
                    (s * x, y, z)
                    for x, z in ((0.7, 455.6), (0.9, 456.25), (1.7, 456.5), (2.55, 455.85), (1.7, 456.2))
                    for y in (61.05, 61.2)
                ],
                'copper',
            )


def pier(b, S, G):
    """The eastern of the two towers of the portal, x from its middle."""
    R = lambda x0, x1, y0, y1, d=0.0: rect(x0 - d, y0 - d, x1 + d, y1 + d)
    if b.lod == 2:
        b.prism(R(5.85, 9.65, 58.5, 63.6), 435.5, 448.5, G)
        b.prism(R(7.1, 9.5, 59.2, 62.9), 448.4, 450.2, S)
        return
    b.prism(R(5.8, 7.2, 58.9, 63.2), 435.5, 445.0, G, top=False)
    b.prism(R(6.95, 9.65, 58.5, 63.6, 0.28), 435.5, 437.0, G)
    b.prism(R(6.95, 9.65, 58.5, 63.6), 436.9, 444.0, G, top=False)
    b.lod == 0 and b.prism(R(6.95, 9.65, 58.5, 63.6, 0.2), 440.9, 441.1, G, bottom=True)
    b.prism(R(6.95, 9.65, 58.5, 63.6, 0.06), 443.95, 444.55, S, bottom=True)
    b.prism(R(6.95, 9.65, 58.5, 63.6, 0.45), 444.5, 444.95, S, bottom=True)
    b.prism(R(7.05, 9.55, 58.6, 63.45), 444.9, 448.25, G, top=False)
    b.prism(R(7.05, 9.55, 58.6, 63.45, 0.3), 448.0, 448.35, S, bottom=True)
    b.prism(R(7.05, 9.55, 58.6, 63.45, 0.8), 448.3, 448.65, S, bottom=True)
    b.prism(R(7.15, 9.5, 59.2, 62.9), 448.6, 450.05, S)
    b.prism(R(7.15, 9.5, 59.2, 62.9, 0.18), 450.0, 450.25, S, bottom=True)
    b.box(7.45, 61.0, 450.2, 9.15, 62.5, 450.85, S)
    b.statue(8.05, 61.4, 450.85, 2.45, S, face=0, seated=True)
    b.lod == 0 and b.statue(8.85, 61.7, 450.85, 1.75, S, face=0)
    if b.lod == 0:
        b.box(7.45, 63.4, 446.0, 9.15, 63.65, 447.6, S, bottom=True)
