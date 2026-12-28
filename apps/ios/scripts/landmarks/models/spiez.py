"""Bahnhof Spiez (BLS, 1916): a middle part with the clock in a round gable over a balcony with columns, a long wing with a turret and a terrace in the south,
a cross wing with curved gables on three sides and its own terrace in the north.

Measured: swissSURFACE3D (roofs, dormers, gables, terraces, glass canopy), swissBUILDINGS3D 3.0 (outlines), SWISSIMAGE. The front after a frontal photo of 2017
set to the measured eaves and gable, the southern end and the side towards the tracks after photos of 1990-2010.
Own frame: x along the street, y towards the tracks; x 0 is the middle of the clock gable. Heights: street 628.1, eaves of the middle 636.35, its ridge 645.2,
of the wings 635.05 and 642.5, ridge of the cross wing 643.3, terraces 631.75 and 633.85.
Not known: the ground floor towards the tracks and the front of the northern terrace (arches as its side wall shows them)."""

import math
from kit.build import Opening as O, offset, rect
from kit.station import arc, dial, rim, sbb

W, S, R, T, Z, D = 'plaster', 'limestone', 'rubble', 'tile', 'zinc', 'steel'
G = 627.6
YB = 14.9  # the wall towards the tracks
IGNORE = [
    ([(-60, 16.35), (60, 16.35), (60, 45), (-60, 45)], 600, 660, 'platform roofs behind the building'),
    ([(-12, -3.8), (12, -3.8), (12, 0.2), (-12, 0.2)], 600, 627.8, 'stairs into the ground'),
    ([(-36, -4), (-12, -4), (-12, 1.2), (-36, 1.2)], 632.0, 634.4, 'plants on the terrace'),
    ([(14.3, -8), (21.5, -8), (21.5, 1.6), (14.3, 1.6)], 634.0, 636.2, 'things on the terrace'),
    ([(-60, -20), (60, -20), (60, -8.7), (-60, -8.7)], 628.5, 640, 'cars and signs'),
    ([(-60, -9), (13.8, -9), (13.8, -4.3), (-60, -4.3)], 628.5, 640, 'cars and signs'),
    ([(-2, 6.5), (6, 6.5), (6, 8.5), (-2, 8.5)], 645.7, 660, 'sirens'),
]


def build(b):
    middle(b)
    balcony(b)
    middle_roof(b)
    wing(b)
    wing_roofs(b)
    turret(b)
    cross(b)
    terraces(b)
    canopy(b)


def win(b, u, z, w, h, shape='rect', bars=(2, 2), depth=0.25):
    return O(
        u,
        z,
        w,
        h,
        shape,
        depth=depth,
        bars=bars if b.lod == 0 else None,
        frame=(0.16, 0.04) if b.lod == 0 else None,
        frame_mat=S,
    )


def shut(b, a, c, u, z, w, h, mat='wood-dark'):
    """A window with shutters."""
    if b.lod == 0:
        for s in (-1, 1):
            m = u + s * (w / 2 + 0.33)
            b.block(a, c, m - 0.26, m + 0.26, z - 0.03, z + h + 0.03, 0.06, mat)
    return O(u, z, w, h, depth=0.25, bars=(2, 2) if b.lod == 0 else None)


# -- the middle


def middle(b):
    a, c = (-10.0, 0.0), (10.0, 0.0)
    X = lambda x: x + 10
    with b.part('middle'):
        ops = [win(b, X(x), 629.1, 1.4, 1.95) for x in (-3.05, -1.0, 1.0, 3.05)] + [
            win(b, X(x), 633.1, 1.4, 2.05, bars=(3, 3)) for x in (-3.05, -1.0, 1.0, 3.05)
        ]
        ops += [win(b, X(x), 633.1, 2.75, 2.0, 'segment', (4, 2), 0.35) for x in (-7.25, 7.25)] + [
            O(X(x), 628.12, 3.5, 2.95, depth=0.9, bars=(3, 1) if b.lod == 0 else None) for x in (-7.35, 7.35)
        ]
        b.wall(a, c, G, 636.0, W, ops)
        b.wall((-10, 6), a, G, 636.0, W)
        b.wall(c, (10, 6), G, 636.0, W)
        b.wall(
            (10, YB),
            (-10, YB),
            G,
            636.2,
            W,
            [win(b, 10 - x, 633.1, 1.4, 2.05, bars=(3, 3)) for x in (-3.05, -1.0, 1.0, 3.05)]
            + [win(b, 10 - x, 633.1, 2.6, 2.0, 'segment', (4, 2)) for x in (-7.25, 7.25)]
            + [O(10 - x, 628.5, w, 2.6, depth=0.5) for x, w in ((-7.25, 3), (-2.4, 3.4), (2.4, 3.4), (7.25, 3))],
        )
        if b.lod < 2:
            for x0, x1 in ((-9.95, -9.2), (-5.4, -4.1), (4.1, 5.4), (9.2, 9.95)):
                b.block(a, c, X(x0), X(x1), 628.95, 635.75, 0.1, S)
            for x0, x1 in ((-10, -9.2), (-5.5, 5.5), (9.2, 10)):
                b.block(a, c, X(x0), X(x1), G, 628.95, 0.14, R)
            rim(b, [(-10, 6), a, c, (10, 6)], ((0, 635.6), (0.25, 635.72), (0.3, 635.95), (0, 636.0)), S)


def clock_gable(b, y, s, z0):
    """The round gable: wall, coping and the clock. s: -1 to the street, 1 to the tracks."""
    h, rise = 4.72, 2.2
    r = (h * h + rise * rise) / (2 * rise)
    n = b.pick(20, 10, 5)
    t = math.asin(h / r)
    P = [(r * math.sin(t - 2 * t * i / n), 639.62 + rise - r + r * math.cos(t - 2 * t * i / n)) for i in range(n + 1)]
    a, c = ((-4.6, y), (4.6, y)) if s < 0 else ((4.6, y), (-4.6, y))
    xs = (-2.95, -0.98, 0.98, 2.95)
    b.wall(
        a,
        c,
        z0,
        639.6,
        W,
        [
            O(
                4.6 + x,
                636.35 if s < 0 else 637.0,
                0.95,
                2.2 if s < 0 else 1.45,
                depth=0.3,
                bars=(2, 3) if b.lod == 0 else None,
            )
            for x in xs
        ]
        if b.lod < 2
        else [],
        gable=[(4.6 + x * 0.965, z) for x, z in P],
    )
    for t in (-1, 1):
        p = [(t * 4.6, y, z0), (t * 4.6, y - s * 4, z0), (t * 4.6, y - s * 4, 639.4), (t * 4.6, y, 639.4)]
        b.face(p[:: -s * t], W)
    if b.lod < 2:  # the coping, a bent band
        d = -s * 0.5
        Q = [
            [(x * k, yy, z + e) for x, z in P]
            for k, e, yy in (
                (0.965, -0.2, y + s * 0.02),
                (0.965, -0.2, y + s * 0.32),
                (1.02, 0.08, y + s * 0.38),
                (1.02, 0.08, y + d),
                (0.97, -0.15, y + d),
            )
        ]
        b.rings(Q if s > 0 else [q[::-1] for q in Q], S, 30, closed=False)
        b.block(a, c, -0.12, 9.32, 639.1, 639.6, 0.32, S)
    if s < 0:
        dial(b, a, c, 4.6, 640.72, 0.86, 0.12, time=(9, 14), ring=W)


def balcony(b):
    with b.part('clock-gable'):
        clock_gable(b, -0.12, -1, 635.9)
        if b.lod < 2:
            b.box(-4.95, -1.5, 635.98, 4.95, 0.1, 636.2, S, bottom=True)
            b.rail([(-4.85, -0.1), (-4.85, -1.42), (4.85, -1.42), (4.85, -0.1)], 636.2, 1.0, step=0.9)
            for x in (-4.1, -2.05, 0, 2.05, 4.1):
                b.hull(
                    [
                        (x + d, y, z)
                        for d in (-0.14, 0.14)
                        for y, z in ((0.05, 635.0), (0.05, 636.0), (-0.25, 635.05), (-1.3, 635.7), (-1.3, 636.0))
                    ],
                    S,
                )
            for x in (-4.4, -3.92, -1.96, 0, 1.96, 3.92, 4.4):
                b.lathe(
                    x,
                    -0.3,
                    [(0.2, 636.2), (0.2, 636.95), (0.17, 637.0), (0.15, 638.75), (0.21, 638.85), (0.21, 639.12)],
                    S,
                    b.pick(10, 5),
                    40,
                )
    with b.part('back-gable'):
        clock_gable(b, 14.75, 1, 636.4)


def middle_roof(b):
    e, k, r = 636.35, 638.15, 645.2
    with b.part('middle-roof'):
        E, K = (
            [(-11.8, -1.4), (11.8, -1.4), (11.8, 16.3), (-11.8, 16.3)],
            [(-8.75, 2.05), (8.75, 2.05), (8.75, 12.9), (-8.75, 12.9)],
        )
        b.rings([[(x, y, e) for x, y in E], [(x, y, k) for x, y in K]], T)
        L, Q = (-3.6, 7.5, r), (3.6, 7.5, r)
        k4 = [(x, y, k) for x, y in K]
        b.face([k4[0], k4[1], Q, L], T)
        b.face([k4[1], k4[2], Q], T)
        b.face([k4[2], k4[3], L, Q], T)
        b.face([k4[3], k4[0], L], T)
        b.rings(
            [[(x, y, z) for x, y in p] for p, z in ((offset(E, -1.75, closed=True), 635.98), (E, 636.12), (E, e))],
            S if b.lod < 2 else T,
            closed=True,
        )
        for y0, y1 in ((0.1, 6.0), (14.5, 9.0)):  # the roofs behind the two round gables
            for s in (-1, 1):
                p = [(0, y0, 641.6), (s * 4.75, y0, 639.42), (s * 4.75, y1, 639.42), (0, y1, 641.6)]
                b.face(p[:: s * (1 if y1 > y0 else -1)], T)
        for x in (-3.6, 3.6):
            b.lod < 2 and b.lathe(
                x, 7.5, [(0.14, 645.1), (0.06, 645.5), (0.17, 645.65), (0.17, 645.8), (0, 646.0)], Z, 6, 60
            )
    with b.part('small-dormers'):
        for x in (-6.85, 6.85):
            hipped(b, x, 0.45, 180, 1.0, 637.2, 638.42, 639.4, 1.4, 3.2)
            hipped(b, x, 14.35, 0, 1.0, 637.0, 638.05, 640.0, 2.4, 4.0)


def hipped(b, x, y, face, w, z0, z1, top, back, deep, mat=W, n=2, out=0.35, h=None):
    """A dormer with a hipped roof: front at (x, y) looking to `face`, half as wide as w; ridge from `back` metres behind the front to `deep`."""
    with b.at(x, y, 0, 180 - face):
        if b.lod < 2 or w > 2:
            g = (
                [
                    O(
                        w * (2 * i + 1) / n,
                        z0 + 0.35,
                        min(1.0, 1.5 * w / n),
                        h or z1 - z0 - 0.45,
                        depth=0.1,
                        bars=(2, 2) if b.lod == 0 else None,
                    )
                    for i in range(n)
                ]
                if b.lod < 2
                else []
            )
            b.wall((-w, 0), (w, 0), z0 - 0.4, z1, mat, g)
            for s in (-1, 1):
                p = [(s * w, 0, z0 - 0.4), (s * w, deep, z0 - 0.4), (s * w, deep, z1), (s * w, 0, z1)]
                b.face(p[::s], mat)
        o = w + out
        b.hull(
            [
                (-o, -out, z1 - 0.05),
                (o, -out, z1 - 0.05),
                (o, deep, z1 - 0.05),
                (-o, deep, z1 - 0.05),
                (0, back - out, top),
                (0, max(deep, back), top),
            ],
            T,
        )


# -- the long wings


def wing(b):
    with b.part('wing'):
        for a, c, us in (
            ((-33.1, 1.4), (-10, 1.4), [2.4, 5.2, 8.0, 11.2, 14.0, 16.6]),
            ((-33.1, YB), (-33.1, 1.4), [2.6, 6.75, 10.9]),
            ((10, 1.4), (22.0, 1.4), [2.0, 5.0, 8.0, 10.6]),
        ):
            b.wall(a, c, 631.0, 634.9, W, [shut(b, a, c, u, 632.3, 1.05, 1.9) for u in us])
        for x0, x1 in ((-10, -33.1), (22.0, 10)):
            a, c = (x0, YB), (x1, YB)
            l = x0 - x1
            n = round(l / 2.9)
            b.wall(
                a,
                c,
                G,
                634.9,
                W,
                [
                    w
                    for i in range(n)
                    for w in (
                        shut(b, a, c, (i + 0.5) * l / n, 633.0, 1.05, 1.3),
                        win(b, (i + 0.5) * l / n, 629.4, 1.2, 1.9),
                    )
                ],
            )
            if b.lod < 2:
                b.block(a, c, 0, l, G, 629.0, 0.12, R)
        for (x0, y0), (x1, y1) in (((-10, 1.4), (-10, 0)),):
            pass


def wing_roofs(b):
    e, r = 635.05, 642.5
    with b.part('wing-roofs'):
        E, K = (
            [(-34.1, 0.35), (-9, 0.35), (-9, 16.1), (-34.1, 16.1)],
            [(-32.0, 2.4), (-9, 2.4), (-9, 13.4), (-32.0, 13.4)],
        )
        H = (636.1, 636.1, 636.45, 636.45)
        M = (-26.2, 8.4, r)
        N = (-4, 8.4, r)
        P = [(*p, e) for p in E]
        Q = [(*p, z) for p, z in zip(K, H)]
        for f in (
            [P[0], P[1], Q[1], Q[0]],
            [Q[0], Q[1], N, M],
            [P[3], P[0], Q[0], Q[3]],
            [Q[3], Q[0], M],
            [P[2], P[3], Q[3], Q[2]],
            [Q[2], Q[3], M, N],
        ):
            b.face(f, T)
        u = [(-9, 16.1), (-34.1, 16.1), (-34.1, 0.35), (-9, 0.35)]
        w = [(-9, YB), (-33.1, YB), (-33.1, 1.4), (-9, 1.4)]
        b.rings([[(x, y, z) for x, y in p] for p, z in ((w, 634.6), (u, 634.8), (u, e))], Z, closed=False)
        p = [(9, 1.25, e), (24, 1.25, e), (24, 3.0, 636.0), (9, 3.0, 636.0)]
        b.face(p, T)
        b.face([p[3], p[2], (28.5, 8.4, r), (4, 8.4, r)], T)
        b.rings([[(9, y, z), (24, y, z)] for y, z in ((1.4, 634.6), (1.25, 634.8), (1.25, e))], Z, closed=False)
        p = [(24, 16.1, e), (9, 16.1, e), (9, 13.4, 636.45), (24, 13.4, 636.45)]
        b.face(p, T)
        b.face([p[3], p[2], (4, 8.4, r), (28.5, 8.4, r)], T)
        b.rings([[(24, y, z), (9, y, z)] for y, z in ((YB, 634.6), (16.1, 634.8), (16.1, e))], Z, closed=False)
        if b.lod < 2:
            b.box(-26.0, 6.75, 640.5, -24.6, 7.65, 643.35, Z)
            b.box(22.3, -1.15, 635.5, 23.6, -0.35, 640.15, S)
    with b.part('dormers'):
        for x in (-26.1, -21.7, -17.1):
            hipped(b, x, 1.75, 180, 1.15, 635.95, 637.75, 638.5, 1.3, 2.6, 'wood-dark', h=1.15)
        for x in (13.1, 16.9, 20.3):
            hipped(b, x, 2.85, 180, 0.85, 636.0, 637.0, 637.65, 1.0, 1.9, 'wood-dark')
        for x0, x1, u0, u1 in (
            (-28.5, -24.4, -26.9, -26.3),
            (-22.1, -13.6, -20.6, -16.3),
            (13.1, 20.4, 14.2, 18.6),
        ):  # the broad ones towards the tracks
            y = 14.55
            a, c = (x1, y), (x0, y)
            l = x1 - x0
            n = 2 if l < 5 else 4
            b.wall(
                a,
                c,
                635.5,
                637.95,
                W,
                [
                    O(l * (i + 0.5) / n, 636.25, 0.95, 1.35, depth=0.12, bars=(2, 2) if b.lod == 0 else None)
                    for i in range(n)
                ]
                if b.lod < 2
                else [],
            )
            for s, x in ((-1, x0), (1, x1)):
                p = [(x, y, 635.5), (x, 10.8, 635.5), (x, 10.8, 637.95), (x, y, 637.95)]
                b.face(p[::-s], W)
            b.hull(
                [
                    (x0 - 0.35, y + 0.35, 637.9),
                    (x1 + 0.35, y + 0.35, 637.9),
                    (x0 - 0.35, 11.0, 637.9),
                    (x1 + 0.35, 11.0, 637.9),
                    (u0, 12.0, 639.35),
                    (u1, 12.0, 639.35),
                    (u0, 10.4, 639.35),
                    (u1, 10.4, 639.35),
                ],
                T,
            )
        hipped(b, -32.85, 8.2, 270, 2.6, 636.0, 637.8, 639.5, 2.4, 5.0, n=3)


def turret(b):
    x, y = -12.3, 0.4
    n = b.pick(24, 12, 6)
    with b.part('turret'):
        P = [(-12.3 + 2.1 * math.cos(math.tau * i / n), 0.4 + 2.1 * math.sin(math.tau * i / n)) for i in range(n)]
        b.rings([[(*p, z) for p in P] for z in (631.0, 637.45)], W, 40)
        b.box(-14.4, 0.4, 631.5, -9.9, 5.6, 637.6, W, top=False)
        b.lathe(x, y, [(2.1, 637.2), (2.42, 637.45), (2.45, 637.62), (1.3, 638.75), (0.0, 639.95)], T, n, 30)
        b.lod < 2 and b.lathe(x, y, [(0.1, 639.8), (0.05, 640.2), (0.17, 640.35), (0.17, 640.5), (0, 640.65)], Z, 6, 60)
        for s in (-1, 1):
            p = [(x, 0.4, 639.1), (x, 7.5, 639.1), (x + s * 2.45, 7.5, 637.65), (x + s * 2.45, 0.4, 637.65)]
            b.face(p[::-s], T)
        if b.lod == 0:
            for t in (-118, -76):
                u, v = math.cos(math.radians(t)), math.sin(math.radians(t))
                q = (-v, u)
                f = lambda e: (x + u * 2.12 + q[0] * e, y + v * 2.12 + q[1] * e)
                b.block(f(-0.42), f(0.42), 0, 0.84, 632.7, 634.4, 0.05, 'glass')


# -- the cross wing with its curved gables

PROFILE = [(2.42, 638.12), (1.95, 638.2), (1.62, 638.45), (1.32, 638.95), (0.95, 639.35), (0.5, 639.6), (0, 639.68)]


def curved(b, x, y, face, n, gap, z0, deep):
    """A row of n curved gables, the middle of the row at (x, y), looking to `face`; the roof behind follows their line."""
    pr = b.pick(PROFILE, [PROFILE[i] for i in (0, 2, 4, 6)], [PROFILE[0], PROFILE[6]])
    k = gap / 2 / 2.42
    one = [(u * k, z) for u, z in pr] + [(-u * k, z) for u, z in pr[-2::-1]]
    top = []
    for i in range(n)[::-1]:
        top += [(gap * (i - (n - 1) / 2) + u, z) for u, z in (one if i == n - 1 else one[1:])]
    l = gap * n
    h = l / 2
    with b.at(x, y, 0, 180 - face):
        a, c = (-h, 0), (h, 0)
        b.wall(
            a,
            c,
            z0,
            638.0,
            W,
            [
                w
                for i in range(n)
                for s in (-0.72, 0.72)
                for w in [
                    shut(b, a, c, gap * (i + 0.5) + s, 636.35, 0.8, 1.3)
                    if False
                    else O(gap * (i + 0.5) + s, 636.35, 0.85, 1.35, depth=0.15, bars=(2, 2) if b.lod == 0 else None)
                ]
            ]
            if b.lod < 2
            else [],
            gable=[(u + h, z) for u, z in top],
        )
        for s in (-1, 1):
            p = [(s * h, 0, z0), (s * h, deep, z0), (s * h, deep, 638.1), (s * h, 0, 638.1)]
            b.face(p[::s], W)
        if b.lod < 2:
            sec = [(v, z + 0.12) for v, z in top] + [(v, z - 0.05) for v, z in top[::-1]]
            f = [[(v, w, z) for v, z in sec] for w in (-0.22, deep)]
            b.rings(f[::-1], T, 40, cap0=S, cap1=S)
        else:
            b.rings([[(v, w, z + 0.05) for v, z in top] for w in (deep, 0)], T, 0, closed=False)


def cross(b):
    x0, x1, y0 = 22.0, 35.2, -3.55
    with b.part('cross-wing'):
        a, c = (x0, y0), (x1, y0)
        b.wall(a, c, 633.0, 634.9, W, [])
        b.wall((x0, 2), a, 633.0, 634.9, W)
        a, c = (x1, y0), (x1, YB)
        b.wall(
            a,
            c,
            G,
            634.9,
            W,
            [
                w
                for i in range(5)
                for w in (shut(b, a, c, 2.2 + 3.5 * i, 632.9, 1.05, 1.45), win(b, 2.2 + 3.5 * i, 629.4, 1.15, 1.75))
            ],
        )
        b.lod < 2 and b.block(a, c, 0, YB - y0, G, 629.0, 0.12, R)
        a, c = (x1, YB), (x0, YB)
        b.wall(
            a,
            c,
            G,
            634.9,
            W,
            [
                w
                for i in range(4)
                for w in (shut(b, a, c, 1.8 + 3.2 * i, 633.0, 1.05, 1.3), win(b, 1.8 + 3.2 * i, 629.4, 1.2, 1.9))
            ],
        )
        b.lod < 2 and b.block(a, c, 0, x1 - x0, G, 629.0, 0.12, R)
    with b.part('cross-roof'):
        e, r = 635.05, 643.3
        E, K = (
            [(20.95, -4.6), (36.3, -4.6), (36.3, 16.1), (20.95, 16.1)],
            [(23.0, -2.6), (34.2, -2.6), (34.2, 13.6), (23.0, 13.6)],
        )
        b.rings([[(*p, e) for p in E], [(*p, 636.55) for p in K]], T)
        q = [(*p, 636.55) for p in K]
        A, B = (28.6, 1.6, r), (28.6, 9.5, r)
        b.face([q[0], q[1], A], T)
        b.face([q[1], q[2], B, A], T)
        b.face([q[2], q[3], B], T)
        b.face([q[3], q[0], A, B], T)
        b.rings(
            [[(*p, z) for p in f] for f, z in ((offset(E, -1.1, closed=True), 634.6), (E, 634.8), (E, e))],
            Z,
            closed=True,
        )
    with b.part('curved-gables'):
        curved(b, 28.65, -3.4, 180, 2, 4.9, 634.9, 5.2)
        curved(b, 28.55, 14.75, 0, 2, 4.9, 634.9, 4.6)
        curved(b, 35.15, 5.5, 90, 3, 4.75, 634.9, 4.4)
        hipped(b, 21.75, 1.35, 270, 1.5, 636.0, 638.2, 639.6, 1.6, 4.0)
        if b.lod < 2:
            hipped(b, 28.6, 12.3, 0, 0.8, 639.9, 640.95, 641.7, 0.8, 1.6, n=2)
            hipped(b, 32.35, 7.6, 90, 0.8, 639.5, 640.75, 641.4, 0.8, 1.6, n=2)
            hipped(b, 32.35, 3.4, 90, 0.8, 639.5, 640.75, 641.4, 0.8, 1.6, n=2)


# -- terraces and the glass canopy


def terraces(b):
    n = b.pick(6, 3, 1)
    q = lambda x, y, r, a0: [
        (x + r * math.cos(math.radians(a0 + 90 * i / n)), y + r * math.sin(math.radians(a0 + 90 * i / n)))
        for i in range(n + 1)
    ]

    def flat(P, z0, z1, floor, inner):
        """Walls' top edge: a rounded metal rim and the floor behind it."""
        rim(b, P, ((0, z0), (0.4, z0 + 0.1), (0.42, z1 - 0.12), (0.2, z1)), Z)
        b.flat(offset(P, 0.21) + inner, z1 - 0.02, 'paving')

    with b.part('south-terrace'):
        c = q(-35.0, -2.3, 1.7, 180)
        P = [(-36.7, YB), *c, (-10.1, -4.0), (-10.1, 0.3)]
        z = 631.5
        b.wall(
            P[0],
            P[1],
            G,
            z,
            W,
            [win(b, YB - y, 629.15, 1.3, 2.0, 'arch', (2, 3)) for y in (0.6, 2.5, 4.4, 7.2, 9.1, 11.1)],
        )
        b.rings([[(*p, h) for p in c] for h in (G, z)], W, 60, closed=False)
        b.wall(
            c[-1],
            (-10.1, -4.0),
            G,
            z,
            W,
            [win(b, x + 35.0, 629.15, 1.3, 2.0, 'arch', (2, 3)) for x in (-25.4, -22.6, -19.8, -17.0, -14.2, -11.8)]
            + [O(4.4, 628.12, 4.2, 2.75, depth=1.2, glass='dark')],
        )
        b.wall((-10.1, -4.0), (-10.1, 0.3), G, z, W)
        b.wall((-33, YB), (-36.7, YB), G, z, W)
        flat(P, 631.35, 631.78, 0, [(-10.3, 1.6), (-33.0, 1.6), (-33.0, YB)])
        if b.lod < 2:
            for i in range(len(P) - 2):
                b.block(P[i], P[i + 1], 0, math.dist(P[i], P[i + 1]), G, 628.95, 0.12, R) if i in (0,) else None
            b.block(c[-1], (-10.1, -4.0), 7.2, 24.8, G, 628.95, 0.12, R)
            b.rail([(-36.5, 14.8), (-36.5, -2.4), (-35.1, -3.8), (-10.2, -3.8), (-10.2, -0.2)], 631.78, 0.95, step=1.7)
    with b.part('north-terrace'):
        P = [(14.1, 1.6), (14.1, -8.5), (35.2, -8.5), (35.2, -3.0)]
        z = 633.55
        b.wall(
            P[0],
            P[1],
            G,
            z,
            W,
            [win(b, 4.0, 629.4, 2.5, 2.5, 'segment', (3, 3)), win(b, 7.6, 629.4, 2.5, 2.5, 'segment', (3, 3))],
        )
        b.wall(P[1], P[2], G, z, W, [win(b, 2.2 + 3.35 * i, 629.4, 2.1, 2.9, 'arch', (3, 3)) for i in range(6)])
        b.wall(P[2], P[3], G, z, W, [win(b, 2.7, 629.4, 2.1, 2.9, 'arch', (3, 3))])
        flat(P, 633.4, 633.87, 0, [(22.1, -3.3), (22.1, 1.6)])
        if b.lod < 2:
            for p, r in zip(P, P[1:]):
                b.block(p, r, 0, math.dist(p, r), G, 629.0, 0.12, R)
            b.rail([(14.3, 1.4), (14.3, -8.3), (35.0, -8.3), (35.0, -3.8)], 633.87, 0.95, step=1.7)
        c = q(11.1, -2.7, 1.1, 180)
        P = [(10.0, 0.2), *c, (14.2, -3.8)]  # the low porch between it and the middle
        b.rings([[(*p, h) for p in P] for h in (628.9, 631.4)], 'glass', 60, closed=False)
        b.rings([[(*p, h) for p in P] for h in (G, 628.92)], R, 60, closed=False)
        flat(P, 631.3, 631.74, 0, [(14.2, 1.6), (10.0, 1.6)])


def canopy(b):
    with b.part('canopy'):
        x0, x1 = -9.9, 9.75
        w, v = (0.05, 631.98), (-3.45, 631.45)
        R = [(w[0], w[1]), (v[0], v[1]), (v[0], v[1] - 0.09), (w[0], w[1] - 0.09)]
        b.rings([[(x, y, z) for y, z in R] for x in (x1, x0)], 'glass-roof', 0, cap0=D, cap1=D)
        if b.lod < 2:
            b.box(x0 - 0.05, v[0] - 0.1, v[1] - 0.18, x1 + 0.05, v[0] + 0.03, v[1] + 0.06, D, bottom=True)
            for i in range(9):
                x = x0 + 0.1 + (x1 - x0 - 0.2) * i / 8
                b.beam((x, w[0], w[1] - 0.16), (x, v[0], v[1] - 0.15), 0.08, 0.14, D, caps=False)
            if b.lod == 0:
                [
                    b.beam((x, 0.0, 633.9), (x, -3.2, 631.5), 0.05, 0.05, D, caps=False)
                    for x in (-9.5, -4.75, 0, 4.75, 9.5)
                ]
            b.block((-1.6, -3.5), (1.6, -3.5), 0, 1.3, 631.55, 632.15, 0.15, 'white-metal')
            b.block((-1.6, -3.5), (1.6, -3.5), 1.3, 3.2, 631.55, 632.15, 0.15, 'blue-roof')
