"""Bahnhof Thun (1923): a tall entrance hall with six pilasters, three latticed windows and a pediment with the clock, long wings with round arches, shutters
and dormers on both sides, and the terrace of the Bahnhofbuffet round the southern end.

Measured: swissSURFACE3D (every roof, eaves, dormer, the terrace, the canopies), swissBUILDINGS3D 3.0 (outlines), SWISSIMAGE. Pilasters, windows, arches and
shutters after frontal photos of the square, set to the measured eaves and dormers.
Own frame: x along the square, y towards the tracks; x 0 is the middle of the hall. Heights: square 560.1, eaves of the hall 570.4, its ridge 580.85, eaves of
the wings 568.9 towards the square and 571.9 towards the tracks, their ridges 577.85 and 575.85, terrace 565.2.
Not known: the side towards the tracks (windows in the rhythm of the front). The glass canopies over the platform behind are not in here."""

import math
from kit.build import Opening as O, rect
from kit.station import dial, rim, sbb

W, S, H, T, Z = 'plaster', 'limestone', 'molasse', 'tile', 'zinc'
G = 559.4
XH, YH = 10.6, -1.5  # the hall's walls
YF, YO, YB = 1.2, 1.8, 16.1  # front of the wings, of their outer parts; the back
X1, X2 = 35.5, 48.9
ARCH = [12.5 + 3.37 * i for i in range(7)]
OUT = [37.3, 40.25, 43.2, 46.2]
IGNORE = [
    (
        [(-70, 16.95), (70, 16.95), (70, 45), (-70, 45)],
        556,
        590,
        'platform roofs and the glass canopies behind the building',
    ),
    ([(-1.5, -2.5), (2, -2.5), (2, 1), (-1.5, 1)], 574.3, 581, 'the flag'),
    ([(-36, -3), (-29, -3), (-29, 1.1), (-36, 1.1)], 550, 559.7, 'stairs into the ground'),
    ([(-60, -12), (60, -12), (60, -1.7), (-60, -1.7)], 560.6, 564.9, 'lamps, signs and people on the square'),
    ([(48.95, -12), (70, -12), (70, 45), (48.95, 45)], 550, 568, 'cars and sheds beside the building'),
]


def build(b):
    hall(b)
    hall_roof(b)
    wings(b)
    wing_roofs(b)
    dormers(b)
    terrace(b)
    canopies(b)


# -- the entrance hall


def hall(b):
    r = 0.55
    k = b.pick(5, 2, 1)
    q = lambda x, y, a0: [
        (x + r * math.cos(math.radians(a0 + 90 * i / k)), y + r * math.sin(math.radians(a0 + 90 * i / k)))
        for i in range(k + 1)
    ]
    path = [(-XH, 9.0), *q(-XH + r, YH + r, 180), *q(XH - r, YH + r, 270), (XH, 9.0)]
    with b.part('hall'):
        a, c = (-XH + r, YH), (XH - r, YH)
        X = lambda x: x + XH - r
        small = lambda u: [O(u, z, 0.6, 1.05, depth=0.25) for z in (561.4, 563.9, 566.45)]
        ops = [
            O(
                X(x),
                563.55,
                2.0,
                4.3,
                depth=0.35,
                bars=(4, 5) if b.lod == 0 else None,
                frame=(0.14, 0.05) if b.lod == 0 else None,
                frame_mat=H,
            )
            for x in (-3.55, 0, 3.55)
        ]
        ops += (
            [O(X(x), 560.15, 2.0, 2.65, depth=0.7, glass='door') for x in (-3.55, 3.55)]
            + [O(X(0), 561.0, 2.0, 1.8, depth=0.7)]
            + [w for x in (-8.4, 8.4) for w in small(X(x))]
        )
        b.wall(a, c, G, 569.95, H, ops, gable=[(X(6.75), 569.96), (X(0), 573.56), (X(-6.75), 569.96)])
        b.rings([[(*p, z) for p in q(-XH + r, YH + r, 180)] for z in (G, 569.95)], H, 60, closed=False)
        b.rings([[(*p, z) for p in q(XH - r, YH + r, 270)] for z in (G, 569.95)], H, 60, closed=False)
        for a1, c1, f in (
            ((XH, YH + r), (XH, 9.0), lambda d: d),
            ((-XH, 9.0), (-XH, YH + r), lambda d: 9.0 - YH - r - d),
        ):
            b.wall(a1, c1, G, 569.95, H, small(f(1.1)))
        if b.lod < 2:
            for x in (-6.45, -5.35, -1.78, 1.78, 5.35, 6.45):
                b.block(a, c, X(x) - 0.43, X(x) + 0.43, 561.1, 567.75, 0.22, H)
                b.block(a, c, X(x) - 0.52, X(x) + 0.52, G, 561.12, 0.26, H)
                b.block(a, c, X(x) - 0.56, X(x) + 0.56, 567.72, 568.2, 0.34, H)
            for x in (-3.55, 0, 3.55):
                b.block(a, c, X(x) - 1.3, X(x) + 1.3, 562.95, 563.4, 0.5, H)
            for x0, x1 in ((-9.95, -4.6), (-2.5, 2.5), (4.6, 9.95)):
                b.block(a, c, X(x0), X(x1), G, 561.0, 0.1, H)
            rim(b, path, ((0, 568.2), (0.3, 568.24), (0.3, 568.42), (0.02, 568.5)), H)
        rim(b, path, ((0, 569.3), (0.12, 569.36), (0.3, 569.62), (0.32, 569.8), (0, 569.86)), H)
        if b.lod == 0:
            for i in range(38):
                x = -9.8 + 19.6 * i / 37
                b.box(x - 0.11, YH - 0.24, 569.34, x + 0.11, YH - 0.02, 569.58, H, bottom=True)
        sbb(b, a, c, X(-3.2), 568.62, 0.52, 0.42, box=3.4, back=-0.02)
        dial(b, a, c, X(0), 571.15, 0.66, 0.24, time=(4, 53), ring=H)
        if b.lod == 0:  # the wreath round the clock
            P, _ = b.on_wall(a, c)
            for i in range(14):
                t = math.tau * i / 14
                b.ball(
                    X(0) - XH + r + 0.92 * math.sin(t), YH - 0.06, 571.15 + 0.92 * math.cos(t), 0.2 if i else 0.34, H, 6
                )


def hall_roof(b):
    with b.part('hall-roof'):
        for s in (-1, 1):  # the eaves on both sides of the pediment
            p = [(12.0, 5.0), (12.0, -2.95), (6.3, -2.95)]
            w = [(10.5, 5.0), (10.5, -1.45), (6.3, -1.45)]
            R = [[(s * x, y, z) for x, y in u] for u, z in ((w, 569.95), (p, 570.1), (p, 570.43))]
            b.rings([r[::-s] for r in R], Z, closed=False)
        k, e = 571.25, 570.43
        F = [
            [(-12, -2.95, e), (-6.3, -2.95, e), (-4.8, -1.0, k), (-10.2, -1.0, k)],
            [(6.3, -2.95, e), (12, -2.95, e), (10.2, -1.0, k), (4.8, -1.0, k)],
            [(-10.2, -1.0, k), (10.2, -1.0, k), (2.8, 7.6, 580.85), (-2.8, 7.6, 580.85)],
            [(8.0, 13.2, 574.6), (-8.0, 13.2, 574.6), (-2.8, 7.6, 580.85), (2.8, 7.6, 580.85)],
        ]
        for f in F:
            b.face(f, T)
        for s in (-1, 1):
            for f in (
                [(12, -2.95, e), (12, 5, e), (10.2, 5, k), (10.2, -1.0, k)],
                [(10.2, -1.0, k), (10.2, 5, k), (10.2, 13.2, k), (8.0, 13.2, 574.6), (2.8, 7.6, 580.85)],
            ):
                b.face([(s * x, y, z) for x, y, z in f][::s], T)
    with b.part('pediment-roof'):
        chevron(b, 6.5, 573.82, 570.42, -3.05, 1.6, 0.34)
        if b.lod == 0:
            for s in (-1, 1):
                for i in range(1, 15):
                    x = s * i * 0.42
                    z = 573.4 - 0.523 * abs(x)
                    b.box(x - 0.09, YH - 0.4, z - 0.3, x + 0.09, YH - 0.02, z + 0.02, H, bottom=True)
        if b.lod < 2:
            for x in (-2.75, 2.75):
                b.finial(x, 7.6, 580.7, 2.0, Z) if hasattr(b, 'finial') else None


def chevron(b, w, top, low, y0, y1, t):
    """A gable roof as one bent plate: ridge along y from y0 to y1."""
    sec = [(0, top), (-w, low), (-w, low - t), (0, top - t), (w, low - t), (w, low)][::-1]
    b.rings([[(x, y, z) for x, z in sec] for y in (y0, y1)], T, 1, cap0=Z, cap1=Z)


# -- the wings


def arch(b, u, z=561.4, h=2.75, w=1.75):
    return O(
        u,
        z,
        w,
        h,
        'arch',
        depth=0.4,
        bars=(2, 3) if b.lod == 0 else None,
        frame=(0.28, 0.05) if b.lod == 0 else None,
        frame_mat=S,
    )


def upper(b, a, c, u, z, w, h):
    """A window with its shutters."""
    if b.lod == 0:
        for s in (-1, 1):
            m = u + s * (w / 2 + 0.36)
            b.block(a, c, m - 0.32, m + 0.32, z - 0.04, z + h + 0.04, 0.07, 'wood')
    return O(u, z, w, h, depth=0.25, bars=(2, 2) if b.lod == 0 else None)


def wings(b):
    for s in (-1, 1):
        with b.part('wing-' + 'WE'[s > 0]):

            def side(p, q, z0, z1, mat, us, make, **k):  # a wall given on the right side; us are places along it from p
                l = math.dist(p, q)
                a, c = (p, q) if s > 0 else ((-q[0], q[1]), (-p[0], p[1]))
                f = lambda u: u if s > 0 else l - u
                b.wall(a, c, z0, z1, mat, [o for u in us for o in make(a, c, f(u))], **k)
                return a, c, f, l

            front = lambda a, c, u: [arch(b, u), upper(b, a, c, u, 566.1, 1.1, 1.45)]
            a, c, f, l = side((XH - 0.2, YF), (X1, YF), G, 568.6, W, [x - XH + 0.2 for x in ARCH], front)
            a2, c2, f2, l2 = side((X1, YO), (X2, YO), G, 568.6, W, [x - X1 for x in OUT], front)
            a3, c3, f3, l3 = side((X2, YO), (X2, YB), G, 568.6, W, [2.6, 5.7, 8.8, 11.9], front)
            side((X1, YF), (X1, YO), G, 568.6, S, [], front)
            back = lambda a, c, u: (
                [O(u, 560.6, 1.7, 2.9, 'arch', depth=0.35), O(u, 566.7, 1.1, 1.5, depth=0.25)]
                + ([O(u, 569.6, 1.1, 1.3, depth=0.25)] if u is not None else [])
            )
            side((32.4, YB), (0, YB), G, 571.75, W, [3.2 + 3.37 * i for i in range(9)], back)
            side((X2, YB), (32.4, YB), G, 568.7, W, [2.6, 5.6, 8.6, 11.6, 14.4], lambda a, c, u: back(a, c, u)[:2])
            side((32.4, 11.5), (32.4, YB), 566, 571.75, W, [], back)
            if b.lod < 2:  # plinth, string over the arches' springing, rough strips at the ends
                for a, c, l in ((a, c, l), (a2, c2, l2), (a3, c3, l3)):
                    b.block(a, c, 0, l, G, 561.2, 0.1, S)
                    b.block(a, c, 0, l, 568.15, 568.5, 0.12, S)
                for a, c, f, u, v in (
                    (a, c, f, l - 1.4, l),
                    (a2, c2, f2, l2 - 1.5, l2),
                    (a3, c3, f3, 0, 1.3),
                    (a3, c3, f3, l3 - 1.3, l3),
                ):
                    b.block(a, c, *sorted((f(u), f(v))), 561.15, 568.2, 0.08, S)
    with b.part('back-gable'):
        b.wall(
            (6.4, YB + 0.25),
            (-6.4, YB + 0.25),
            570.5,
            571.8,
            W,
            [O(6.4, 571.9, 1.6, 1.7, 'arch', depth=0.2)],
            gable=[(6.4, 575.4)],
        )
        chevron(b, 6.7, 575.78, 572.0, 11.6, 16.95, 0.3)


def wing_roofs(b):
    with b.part('wing-roofs'):
        e, k, r = 568.9, 570.12, 577.85
        for s in (-1, 1):
            m = lambda p: b.face([(s * x, y, z) for x, y, z in p][::s], T)
            m([(9, -0.4, e), (36.5, -0.4, e), (34.45, 2.2, k), (9, 2.2, k)])
            m([(9, 2.2, k), (34.45, 2.2, k), (27.0, 10, r), (4, 10, r), (9, 5.5, 573.4)])
            m([(32.75, 16.65, 571.9), (0, 16.65, 571.9), (0, 10, r), (27.0, 10, r)])
            m([(36.5, -0.4, e), (36.5, 2.2, e), (34.45, 2.2, k)])
            m([(34.45, 2.2, k), (32.75, 16.65, 571.9), (27.0, 10, r)])
            eaves(b, s, [(10.3, -0.4), (36.5, -0.4), (36.5, 1.3)], [(10.3, 1.25), (35.45, 1.25), (35.45, 1.3)], e)
            eaves(b, s, [(32.75, 12.0), (32.75, 16.65), (0, 16.65)], [(32.35, 12.0), (32.35, 16.05), (0, 16.05)], 571.9)
            # the outer parts
            o, h = 568.93, 575.85
            m([(31, 0.6, o), (50.05, 0.6, o), (47.6, 2.75, 570.12), (31, 2.75, 570.12)])
            m([(31, 2.75, 570.12), (47.6, 2.75, 570.12), (42.1, 8.6, h), (28.5, 8.6, h)])
            m([(50.05, 0.6, o), (50.05, 16.95, o), (47.6, 14.6, 570.12), (47.6, 2.75, 570.12)])
            m([(47.6, 2.75, 570.12), (47.6, 14.6, 570.12), (42.1, 8.6, h)])
            m([(50.05, 16.95, o), (31, 16.95, o), (31, 14.6, 570.12), (47.6, 14.6, 570.12)])
            m([(47.6, 14.6, 570.12), (31, 14.6, 570.12), (28.5, 8.6, h), (42.1, 8.6, h)])
            eaves(
                b,
                s,
                [(36.4, 0.6), (50.05, 0.6), (50.05, 16.95), (32.7, 16.95)],
                [(36.4, 1.85), (48.85, 1.85), (48.85, 16.05), (32.7, 16.05)],
                o,
            )
        if b.lod < 2:
            for x, y, z, w in (
                (-26.1, 10.6, 578.6, 0.8),
                (-14.6, 10.6, 578.7, 0.8),
                (10.0, 12.0, 578.5, 0.9),
                (20.9, 10.6, 578.5, 0.7),
                (27.6, 10.4, 578.6, 0.6),
                (23.7, 4.7, 575.2, 0.55),
                (41.5, 9.9, 575.9, 0.7),
            ):
                b.chimney(x, y, z - 3.4, z, w, w * 0.9, S, cap=False)
            for x, z in ((-27, 577.7), (27, 577.7), (-42.1, 575.7), (42.1, 575.7)):
                b.lathe(
                    x,
                    10 if abs(x) < 30 else 8.6,
                    [(0.13, z), (0.06, z + 0.6), (0.16, z + 0.75), (0.02, z + 1.5)],
                    Z,
                    6,
                    60,
                )


def eaves(b, s, out, wall, z):
    R = [[(s * x, y, h) for x, y in u] for u, h in ((wall, z - 0.42), (out, z - 0.3), (out, z))]
    b.rings([r[::s] for r in R], Z, closed=False)


def dormers(b):
    with b.part('dormers'):
        for s in (-1, 1):
            for i in range(5):  # five gables between the hall and the outer part
                x = s * (15.9 + 3.35 * i)
                y, z0, zt = 1.35, 569.6, 571.85
                b.wall(
                    (x - 0.95, y),
                    (x + 0.95, y),
                    z0,
                    zt,
                    W,
                    [O(0.95, 570.35, 0.95, 1.55, 'segment', depth=0.12, bars=(2, 2) if b.lod == 0 else None)]
                    if b.lod < 2
                    else [],
                    gable=[(0.95, 572.6)],
                )
                b.rings(
                    [
                        [
                            (x + u, v, z)
                            for u, z in (
                                (1.35, 571.72),
                                (1.35, 571.6),
                                (0, 572.8),
                                (-1.35, 571.6),
                                (-1.35, 571.72),
                                (0, 572.98),
                            )
                        ]
                        for v in (0.95, 5.2)
                    ],
                    T,
                    1,
                    cap0=Z,
                    cap1=Z,
                ) if b.lod < 2 else b.hull(
                    [
                        (x - 1.35, 0.95, 571.7),
                        (x + 1.35, 0.95, 571.7),
                        (x, 0.95, 572.98),
                        (x, 5.2, 572.98),
                        (x - 1.35, 4, 571.7),
                        (x + 1.35, 4, 571.7),
                    ],
                    T,
                )
                if b.lod < 2:
                    for t in (-1, 1):
                        p = [
                            (x + t * 0.95, y, z0),
                            (x + t * 0.95, 4.3, z0),
                            (x + t * 0.95, 4.3, 571.9),
                            (x + t * 0.95, y, 571.9),
                        ]
                        b.face(p[::t], W)
                if b.lod == 0:
                    [
                        b.box(x + t * 0.87 - 0.3, y - 0.07, 570.35, x + t * 0.87 + 0.3, y, 571.65, 'wood')
                        for t in (-1, 1)
                    ]
            for i in range(3):  # three with hipped roofs on the outer part
                x = s * (37.2 + 2.98 * i)
                y = 2.2
                b.wall(
                    (x - 0.95, y),
                    (x + 0.95, y),
                    569.6,
                    571.6,
                    W,
                    [O(0.95, 570.35, 1.0, 1.1, depth=0.12, bars=(2, 2) if b.lod == 0 else None)] if b.lod < 2 else [],
                )
                if b.lod < 2:
                    for t in (-1, 1):
                        p = [
                            (x + t * 0.95, y, 569.6),
                            (x + t * 0.95, 4.6, 569.6),
                            (x + t * 0.95, 4.6, 571.6),
                            (x + t * 0.95, y, 571.6),
                        ]
                        b.face(p[::t], W)
                b.hull(
                    [
                        (x - 1.3, 1.75, 571.45),
                        (x + 1.3, 1.75, 571.45),
                        (x - 1.3, 4.3, 571.45),
                        (x + 1.3, 4.3, 571.45),
                        (x, 3.4, 572.85),
                        (x, 5.9, 572.85),
                    ],
                    T,
                )
            x0, x1 = s * 48.95, s * 43  # the broad one over the end
            a, c = ((48.3, 5.6), (48.3, 11.9)) if s > 0 else ((-48.3, 11.9), (-48.3, 5.6))
            b.wall(
                a,
                c,
                569.4,
                571.6,
                W,
                [
                    O(u, 570.1, 1.0, 1.25, depth=0.12, bars=(2, 2) if b.lod == 0 else None)
                    for u in (0.95, 2.45, 3.85, 5.35)
                ]
                if b.lod < 2
                else [],
            )
            for t, y in ((-1, 5.6), (1, 11.9)):
                p = [(s * 48.3, y, 569.4), (s * 44.5, y, 569.4), (s * 44.5, y, 571.6), (s * 48.3, y, 571.6)]
                b.face(p[:: s * t], W)
            b.hull(
                [
                    (s * 49.2, 4.9, 571.35),
                    (s * 49.2, 12.55, 571.35),
                    (s * 44.5, 4.9, 571.35),
                    (s * 44.5, 12.55, 571.35),
                    (s * 46.35, 8.6, 574.0),
                    (s * 43.0, 8.6, 574.0),
                ],
                T,
            )
            a, c = (
                ((45.2, 15.75), (33.0, 15.75)) if s > 0 else ((-33.0, 15.75), (-45.2, 15.75))
            )  # the long one towards the tracks
            b.wall(
                a,
                c,
                569.1,
                571.5,
                W,
                [O(1.2 + 1.96 * i, 569.75, 1.0, 1.3, depth=0.12) for i in range(6)] if b.lod < 2 else [],
            )
            q = [
                (42.7, 9.6, 575.25),
                (32.0, 9.6, 575.25),
                (32.0, 15.95, 571.62),
                (45.3, 15.95, 571.62),
                (45.3, 14.2, 572.62),
            ]
            plate(b, [(s * x, y, z) for x, y, z in q][::s], 0.2)
            p = [
                (s * 45.15, 15.75, 569.1),
                (s * 45.15, 13.6, 569.1),
                (s * 45.15, 13.6, 572.8),
                (s * 45.15, 15.75, 571.55),
            ]
            b.face(p[::-s], W)
            for x in (14.7, 24.6) if b.lod < 2 else ():  # two on the back of the main part
                a, c = (s * x + 1.45, 15.0), (s * x - 1.45, 15.0)
                b.wall(
                    a,
                    c,
                    572.6,
                    574.1,
                    W,
                    [O(1.45, 572.95, 2.2, 0.95, depth=0.12, bars=(3, 1) if b.lod == 0 else None)] if b.lod < 2 else [],
                )
                plate(
                    b,
                    [
                        (s * x + 1.6, 11.7, 575.98),
                        (s * x - 1.6, 11.7, 575.98),
                        (s * x - 1.6, 15.2, 574.12),
                        (s * x + 1.6, 15.2, 574.12),
                    ],
                    0.14,
                )
                for t in (-1, 1):
                    p = [
                        (s * x + t * 1.45, 15.0, 572.6),
                        (s * x + t * 1.45, 12.2, 572.6),
                        (s * x + t * 1.45, 12.2, 575.6),
                        (s * x + t * 1.45, 15.0, 574.1),
                    ]
                    b.face(p[::-t], W)


def plate(b, p, t):
    p = p[::-1]
    q = [(x, y, z - t) for x, y, z in p]
    b.face(p, T)
    if b.lod < 2:
        b.face(q[::-1], Z)
    for i in range(len(p)):
        j = (i + 1) % len(p)
        b.face([q[i], q[j], p[j], p[i]], Z)


def terrace(b):
    x0, x1, y0, y1 = -55.25, -34.5, -2.35, 16.2
    with b.part('terrace'):
        b.wall((x0, y0), (x1, y0), G, 565.4, W, [arch(b, 2.0 + 3.36 * i, 561.0, 3.3, 1.95) for i in range(6)])
        b.wall((x1, y0), (x1, 2.0), G, 565.4, W)
        b.wall((-49.0, y1), (x0, y1), G, 565.4, W)
        b.wall(
            (x0, y1),
            (x0, y0),
            G,
            565.4,
            W,
            [arch(b, y1 - y, 561.0, 3.3, 1.95) for y in (0.8, 4.6, 8.4)] + [arch(b, y1 - 12.2, 560.2, 4.1, 1.95)],
        )
        P = [(-48.8, y1), (x0, y1), (x0, y0), (x1, y0), (x1, 2.0)]
        if b.lod < 2:
            rim(b, P, ((0, 565.05), (0.16, 565.1), (0.16, 565.42), (-0.28, 565.42), (-0.28, 565.15)), S)
            rim(b, P, ((0.1, G), (0.1, 560.9), (0, 561.0)), S)
        b.flat(
            [
                (x0 + 0.1, y0 + 0.1),
                (x1 - 0.1, y0 + 0.1),
                (x1 - 0.1, 2),
                (-48.8, 2),
                (-48.8, y1 - 0.1),
                (x0 + 0.1, y1 - 0.1),
            ],
            565.18 if b.lod < 2 else 565.4,
            'paving',
        )
        if b.lod < 2:
            for x, y in [(x0 + 0.05, y0 + 0.05), (x1 - 0.05, y0 + 0.05), (x0 + 0.05, y1 - 0.05)]:
                b.box(x - 0.55, y - 0.55, G, x + 0.55, y + 0.55, 566.15, S)
        b.rail([(x1 - 0.5, y0 + 0.15), (x0 + 0.5, y0 + 0.15)], 565.4, 0.72, step=3.36)
        b.rail([(x0 + 0.15, y0 + 0.5), (x0 + 0.15, y1 - 0.5)], 565.4, 0.72, step=3.36)


def canopies(b):
    with b.part('canopies'):
        for x0, x1 in ((-32.0, -14.3), (14.3, 31.3)):
            y0, y1, z = -1.6, 1.25, 563.4
            b.box(x0, y0, z - 0.1, x1, y1, z, 'glass-roof', bottom=True)
            if b.lod < 2:
                b.box(x0 - 0.05, y0 - 0.1, z - 0.2, x1 + 0.05, y0 + 0.02, z + 0.06, 'steel', bottom=True)
                n = 7
                for i in range(n):
                    x = x0 + 0.3 + (x1 - x0 - 0.6) * i / (n - 1)
                    b.beam((x, y0, z - 0.17), (x, y1, z - 0.17), 0.08, 0.16, 'steel', caps=False)
