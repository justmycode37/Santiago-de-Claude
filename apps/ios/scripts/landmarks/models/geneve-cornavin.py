"""Gare de Genève-Cornavin (Julien Flegenheimer, 1929–1931): the high hall with its clock between two broad shoulders, the long wings with their raised
bays, the black canopy along the square, the hall roof behind the eastern wing and the glazed bridge building over the passage in the east.

Measured: swissSURFACE3D (roofs, steps, cornices, canopy, passage), swissBUILDINGS3D 3.0, SWISSIMAGE. The front of the hall was read off a photo laid flat
on its wall; the windows of the wings are counted in photos along the square.
Own frame: x along the front towards the north-east, y away from the square; x 0 is the middle of the hall. Heights: square 384.6 in the west, 383.4 in the
east, canopy 390, eaves of the wings 399.1, their flat roofs 402, cornice of the hall 402.3, its roof 405.1.
Not known: the walls towards the tracks (above the platform roofs they are left plain), the bridge building's glazing in detail."""

import math
from shapely.geometry import Polygon
from kit.build import Opening as O, rect, offset
from kit.station import slab, dial, sbb, rim

S, G = 'molasse', 382.6
Y, YR, YF = 0.55, 0.3, 5.65  # wall of the wings, of the raised bays, foot of the flat roof's step
WINGS = ((-64.2, -46.0, 5), (-33.0, -13.2, 6), (13.2, 33.7, 6), (45.4, 78.4, 10), (90.4, 109.4, 6))
BAYS = ((-46.0, -33.0), (33.7, 45.4), (78.4, 90.4))
YB = {-1: 6.0, 1: 8.35}  # how far back the shoulders reach
IGNORE = [(-1.6, -0.6, 1.3, 2.3, 'an antenna, and the thin flagpole of which the scan has only the foot')]
DOORS = {(45.4, 3), (45.4, 6), (-33.0, 2), (13.2, 2), (90.4, 3)}


def build(b):
    wings(b)
    bays(b)
    roofs(b)
    hall(b)
    bridge(b)
    canopy(b)


def windows(b, u):
    f = (0.24, 0.05) if b.lod == 0 else None
    return [O(u, 395.4, 1.45, 1.85, depth=0.3, frame=f), O(u, 391.0, 1.45, 2.85, depth=0.3, frame=f)]


def shop(u, w=2.2, door=False):
    return O(
        u,
        G if door else 385.75,
        w + (0.5 if door else 0),
        (388.95 - G) if door else 3.1,
        depth=0.9 if door else 0.4,
        glass='dark' if door else 'glass',
        foot=door,
    )


# -- the wings


def wings(b):
    with b.part('wings'):
        for x0, x1, n in WINGS:
            s = (x1 - x0) / n
            b.wall(
                (x0, Y),
                (x1, Y),
                G,
                399.0,
                S,
                [q for i in range(n) for q in windows(b, s * (i + 0.5)) + [shop(s * (i + 0.5), door=(x0, i) in DOORS)]],
            )
        side = lambda n, s, l: [q for i in range(n) for q in windows(b, s + l * i) + [shop(s + l * i)]]
        b.wall((-64.2, 25.4), (-64.2, Y), G, 399.0, S, side(6, 2.8, 3.85))
        b.wall((109.4, Y), (109.4, 14.1), G, 399.0, S, side(3, 2.9, 3.9))
        back = lambda x0, x1, y, n: b.wall(
            (x1, y),
            (x0, y),
            G,
            401.95,
            S,
            [O((x1 - x0) * (i + 0.5) / n, z, 1.4, 2.0, depth=0.25) for i in range(n) for z in (391.6, 395.9)],
        )
        back(-53.9, -8.8, 19.2, 13)
        b.wall((-53.9, 25.4), (-64.2, 25.4), G, 399.0, S)
        b.wall((-53.9, 19.2), (-53.9, 25.4), G, 401.95, S)
        b.wall((-53.9, 25.4), (-60.0, 25.4), 398.8, 401.95, S)
    with b.part('court'):  # the low roofs between the western wing and the tracks
        b.prism(rect(-53.95, 19.0, -45.0, 25.4), G, 389.5, S, top='gravel')
        b.prism(rect(-45.0, 19.0, -8.6, 25.4), G, 389.9, S, top='glass-roof')


def bays(b):
    """The raised bays: three windows between flat pilasters, a relief above them."""
    with b.part('bays'):
        for x0, x1 in BAYS:
            l = x1 - x0
            m = l / 2
            a, c = (x0, YR), (x1, YR)
            p = 2.95
            b.wall(a, c, G, 400.7, S, [q for i in (-1, 0, 1) for q in windows(b, m + i * p) + [shop(m + i * p)]])
            for x, s in ((x0, -1), (x1, 1)):
                q = [(x, YR, G), (x, YF + 0.1, G), (x, YF + 0.1, 400.7), (x, YR, 400.7)]
                b.face(q if s > 0 else q[::-1], S)
            if b.lod < 2:
                for i in (-1, 1):
                    b.block(a, c, m + i * p / 2 - 0.42, m + i * p / 2 + 0.42, 389.9, 397.95, 0.16, S)
                    b.lod == 0 and b.block(a, c, m + i * p / 2 - 0.48, m + i * p / 2 + 0.48, 397.95, 398.15, 0.22, S)
            if b.lod == 0:  # the flying figures, as low flat shapes
                w = lambda t: 0.5 * math.sin(math.pi * t) ** 0.7
                for u0, u1, z, h, d in ((-3.7, 0.6, 398.85, 1.0, 0.1), (-1.2, 3.8, 399.45, 1.15, 0.14)):
                    k = 9
                    mid = lambda t: z + 0.55 * t + 0.16 * math.sin(math.tau * t)
                    sh = [(m + u0 + (u1 - u0) * i / k, mid(i / k) - h * w(i / k)) for i in range(k + 1)] + [
                        (m + u0 + (u1 - u0) * i / k, mid(i / k) + h * w(i / k)) for i in range(k - 1, 0, -1)
                    ]
                    slab(b, a, c, sh, 0.0, d, S, back=False)
            r = [(x0, YF + 0.1), (x0, YR), (x1, YR), (x1, YF + 0.1)]
            rim(b, r, ((0, 400.35), (0.14, 400.4), (0.14, 400.6), (0.75, 400.72), (0.75, 401.0), (-0.3, 401.04)), S)
            rim(b, r, ((-0.3, 401.04), (-0.32, 401.6), (-0.4, 401.68)), 'copper-brown')
            b.rings(
                [
                    [(x0 + 0.4, YR + 0.4, 401.68), (x1 - 0.4, YR + 0.4, 401.68)],
                    [(x0 + 0.4, YF + 0.1, 401.84), (x1 - 0.4, YF + 0.1, 401.84)],
                ],
                'copper-brown',
                closed=False,
            )
            for x, s in ((x0 + 0.4, -1), (x1 - 0.4, 1)):
                q = [(x, YR + 0.4, 401.68), (x, YF + 0.1, 401.68), (x, YF + 0.1, 401.84)]
                b.face(q if s > 0 else q[::-1], 'copper-brown')


def roofs(b):
    """The sloping edge along the square, the step behind it and the flat roofs."""
    with b.part('wing-roofs'):
        for x0, x1, _ in WINGS:
            west = x0 < 0
            mat = 'copper' if west else 'copper-brown'
            top = 400.75 if west else 400.92
            e0 = x0 - (0 if x0 == -64.2 else 0.05)
            e1 = x1 + (0 if x1 == 109.4 else 0.05)
            p = [(e0, Y), (e1, Y)]
            q = [(e0, YF + 0.05), (e1, YF + 0.05)]
            if x0 == -64.2:
                p = [(x0, 25.4)] + p
                q = [(-59.95, 25.4), (-59.95, YF + 0.05), q[1]]
            if x1 == 109.4:
                p = p + [(x1, 14.1)]
                q = [q[0], (104.95, YF + 0.05), (104.95, 14.1)]
            rim(b, p, ((0, 398.35), (0.12, 398.4), (0.12, 398.6), (0.6, 398.75), (0.6, 399.05), (-0.1, 399.08)), S)
            R = [
                [(*v, z) for v in offset(p, d, closed=False)]
                for d, z in ((-0.1, 399.08), (-0.15, 399.8 if west else 399.95))
            ] + [[(*v, top) for v in q]]
            b.rings(R, mat, closed=False)
            if x0 == -64.2:
                b.face(
                    [
                        (-59.95, 25.4, 398.3),
                        (-64.2, 25.4, 398.3),
                        (-64.32, 25.4, 398.6),
                        (-64.8, 25.4, 398.75),
                        (-64.8, 25.4, 399.05),
                        *[r[0] for r in R],
                    ],
                    S,
                )
        w = [(-8.8, 19.2), (-53.9, 19.2), (-53.9, 25.4), (-60.0, 25.4), (-60.0, YF), (-8.8, YF)]
        b.rings([[(*v, z) for v in w[3:]] for z in (400.5, 402.13)], 'copper', closed=False)
        b.rings(
            [
                [(*v, z) for v in o]
                for o, z in (
                    (w[3:], 402.13),
                    (offset(w[3:], -0.7, closed=False), 402.15),
                    (offset(w[3:], -0.75, closed=False), 401.93),
                )
            ],
            'copper',
            closed=False,
        )
        b.flat(w[::-1], 401.93, 'gravel')
        b.rings(
            [[(*v, z) for v in ((8.7, YF), (104.9, YF), (104.9, 10.8))] for z in (400.5, 402.1)],
            'copper-brown',
            closed=False,
        )
        b.flat(rect(8.7, YF, 104.9, 16.85), 402.1, 'gravel')
        if b.lod < 2:
            for x0, x1 in ((17.2, 34.5), (37.5, 54.0), (57.0, 73.5), (76.5, 93.0)):
                b.box(x0, 12.6, 402.1, x1, 14.9, 403.45, 'aluminium')
        if b.lod < 2:
            b.box(42.0, 7.2, 402.1, 44.4, 8.6, 404.35, 'aluminium')
            b.box(95.9, 15.6, 402.1, 98.3, 17.4, 404.45, 'aluminium')
            b.box(-57.2, 16.3, 401.9, -55.7, 17.9, 403.95, 'aluminium')
        if b.lod == 0:
            for x, y in ((8.95, 12.6), (-8.85, 7.0)):
                b.box(x - 0.5, y - 0.35, 402.0, x + 0.5, y + 0.35, 406.2, 'zinc')
            for i in range(9):
                b.box(19 + 9 * i, 7.4, 402.1, 21.4 + 9 * i, 9.6, 402.75, 'zinc', top='glass-roof')
    with b.part('hall-roof'):  # over the galleries behind the eastern wing
        P = [
            [
                (x, y, z)
                for y, z in ((25.4, G), (25.4, 404.25), (20.3, 404.18), (17.1, 404.12), (16.8, 404.1), (16.8, 402.0))
            ]
            for x in (8.7, 104.9)
        ]
        for i, m in enumerate((S, 'zinc', 'glass-roof', 'zinc', 'zinc')):
            b.face([P[0][i], P[0][i + 1], P[1][i + 1], P[1][i]], m)
        for q in (P[1], P[0][::-1]):
            b.face(q, S)


# -- the high hall


def hall(b):
    X, W, B = 13.5, 7.9, 8.65
    f = -0.2
    with b.part('hall'):
        big = [O(W + x, 390.6, w, 8.55, depth=0.6, tone=-4) for x, w in ((-6.45, 1.95), (0, 6.35), (6.45, 1.95))]
        small = [O(W + s * 4.33, 391.2, 0.18, 7.7, depth=0.25, glass=S) for s in (-1, 1)] if b.lod == 0 else []
        b.wall(
            (-W, 0),
            (W, 0),
            G,
            401.4,
            S,
            big
            + small
            + [O(W - 0.3, G, 6.9, 388.6 - G, depth=1.4, glass='dark', foot=True)]
            + [O(W + s * 6.5, G, 2.0, 388.6 - G, depth=1.2, glass='dark', foot=True) for s in (-1, 1)],
        )
        for s in (-1, 1):
            x0, x1 = (W, X) if s > 0 else (-X, -W)
            u = 2.95 if s > 0 else x1 - x0 - 2.95
            b.wall(
                (x0, f),
                (x1, f),
                G,
                401.4,
                S,
                [O(u, 391.0, 0.78, 8.3, depth=0.5, tone=-4), O(u + s * 0.4, 385.5, 1.75, 3.0, depth=0.5)],
            )
            q = [(s * X, f, G), (s * X, 8.4, G), (s * X, 8.4, 401.4), (s * X, f, 401.4)]
            b.face(q if s > 0 else q[::-1], S)
            q = [(s * W, f, G), (s * W, 0, G), (s * W, 0, 401.4), (s * W, f, 401.4)]
            b.face(q[::-1] if s > 0 else q, S)
            t = YB[s]
            x0, x1 = min(s * 13.4, s * (B - 0.3)), max(s * 13.4, s * (B - 0.3))
            b.prism(rect(x0, -0.45, x1, t), 402.2, 403.66, 'zinc')
        if b.lod < 2:
            b.block((-W, 0), (W, 0), 0.05, 2 * W - 0.05, 399.75, 399.98, 0.1, S)
        if b.lod == 0:  # capitals of the piers between the windows
            for s in (-1, 1):
                for x in (3.71, 4.95):
                    b.block((-W, 0), (W, 0), W + s * x - 0.55, W + s * x + 0.55, 398.88, 399.15, 0.08, S)
        path = [(-X, YB[-1]), (-X, f), (-W, f), (-W, 0), (W, 0), (W, f), (X, f), (X, YB[1])]
        lv = (
            (0, 400.9),
            (0.1, 400.95),
            (0.1, 401.2),
            (0.3, 401.3),
            (0.3, 401.88),
            (1.0, 401.95),
            (1.2, 402.02),
            (1.2, 402.26),
            (-0.3, 402.3),
        )
        rim(b, path, b.pick(lv, (lv[0], lv[4], lv[6], lv[7], lv[8]), (lv[0], lv[6], lv[8])), S)
        if b.lod == 0:  # its brackets
            for x in [(i - 5) * 1.45 for i in range(11)]:
                b.box(x - 0.36, -0.9, 401.5, x + 0.36, -0.25, 401.94, S, top=False, bottom=True)
            for s in (-1, 1):
                for x in (8.6, 10.0, 11.4, 12.8):
                    b.box(s * x - 0.34, f - 0.9, 401.5, s * x + 0.34, f - 0.25, 401.94, S, top=False, bottom=True)
                for i in range(6 if s > 0 else 4):
                    y = 0.5 + 1.4 * i
                    b.box(
                        min(s * (X + 0.25), s * (X + 0.95)),
                        y - 0.34,
                        401.5,
                        max(s * (X + 0.25), s * (X + 0.95)),
                        y + 0.34,
                        401.94,
                        S,
                        top=False,
                        bottom=True,
                    )
    with b.part('hall-top'):
        ring = rect(-B, -0.25, B, 25.4)
        b.rings(
            [
                [(*q, z) for q in offset(ring, d)]
                for d, z in ((0, 402.2), (0, 404.75), (0.12, 404.8), (0.12, 405.02), (0, 405.08))
            ],
            S,
        )
        for s in (-1, 1):
            q = [(s * B, 0.9, 385.5), (s * B, 25.4, 385.5), (s * B, 25.4, 402.25), (s * B, 0.9, 402.25)]
            b.face(q if s > 0 else q[::-1], S)
        for s in (-1, 1):
            v = [(s * B, -0.25, 405.08), (s * B, 25.4, 405.08), (0, 25.4, 405.36), (0, -0.25, 405.36)]
            b.face(v if s > 0 else v[::-1], 'zinc')
        b.face([(-B, -0.25, 405.08), (B, -0.25, 405.08), (0, -0.25, 405.36)], S)
        b.face([(B, 25.4, 405.08), (-B, 25.4, 405.08), (0, 25.4, 405.36)], S)
        if b.lod < 2:
            b.lathe(-0.2, 1.6, [(0.09, 405.2), (0.05, 411.5)], 'white-metal', 6, 60)
        b.wall((B, 25.4), (-B - 0.04, 25.4), G, 402.25, S)
    with b.part('link'):  # the skylight between the hall and the first platform roof
        b.rings(
            [
                [(x, y, z) for y, z in ((25.35, 396.4), (29.2, 396.4), (29.2, 397.75), (25.35, 399.5))]
                for x in (-4.7, 4.7)
            ],
            'zinc',
            cap0='zinc',
            cap1='zinc',
        )
    with b.part('clock'):
        a, c = (-W, 0), (W, 0)
        if b.lod < 2:
            b._block(b.on_wall(a, c)[0], W - 1.42, W + 1.42, 394.23, 397.07, -0.2, 'dark', back=-0.62)
        dial(b, a, c, W, 395.65, 1.27, 0.0 if b.lod == 2 else -0.02, 0.3, (10, 9), 'gold')


# -- the building over the passage


def bridge(b):
    X0, X1, Y0, Y1, Z0, Z1 = 109.4, 136.5, 14.1, 25.0, 390.0, 402.63
    with b.part('bridge'):
        b.curtain((X0, Y0), (X1, Y0), Z0, Z1, 4, 2.7, band=0.8, slab='aluminium')
        b.curtain((X1, Y0), (X1, Y1), Z0, Z1, 4, 2.7, band=0.8, slab='aluminium')
        b.wall((X1, Y1), (104.9, Y1), Z0, Z1, 'aluminium')
        b.flat(rect(X0, Y0, X1, Y1), Z0, 'aluminium', up=False)
        b.wall((104.9, 10.8), (108.8, 10.8), 400.0, Z1, 'aluminium')
        b.wall((108.8, 10.8), (108.8, Y0), 399.4, Z1, 'aluminium')
        b.wall((108.8, Y0), (X0, Y0), 398.6, Z1, 'aluminium')
        b.wall((104.9, 16.8), (104.9, 10.8), 402.0, Z1, 'aluminium')
        b.flat([(104.9, 10.8), (108.8, 10.8), (108.8, Y0), (X1, Y0), (X1, Y1), (104.9, Y1)], Z1, 'gravel')
        b.box(134.2, Y0 + 0.1, G, X1 - 0.05, Y1 - 0.1, Z0 + 0.1, 'concrete', top=False)
        b.wall((X0, Y0), (X0, Y1), G, Z0, S)
        b.wall((X0, Y1), (104.9, Y1), G, Z0, S)
        if b.lod < 2:
            for x0, x1, z in ((109.6, 117.0, 404.7), (119.0, 124.6, 404.6), (126.3, 133.6, 404.8)):
                b.box(x0, 20.2, Z1, x1, 23.8, z, 'aluminium')
            b.box(118.2, 16.4, Z1, 122.4, 19.6, 403.8, 'aluminium')
            for x, y, z in ((112.8, 22.4, 405.4), (120.6, 22.2, 405.4), (128.3, 22.6, 405.35)):
                b.box(x - 0.45, y - 0.45, Z1 + 1, x + 0.45, y + 0.45, z, 'aluminium')


# -- the canopy along the square


def canopy(b):
    with b.part('canopy'):
        for x0, x1, y0, y1, z in (
            (-64.4, -14.6, -4.2, Y, 389.98),
            (-14.6, 14.2, -6.2, 0.0, 390.18),
            (14.2, 109.6, -4.2, Y, 389.98),
        ):
            P = [
                [
                    (x, y, q)
                    for y, q in (
                        (y1 - 0.05, z - 0.3),
                        (y1 - 0.05, z - 0.18),
                        (y0 + 0.12, z - 0.02),
                        (y0 + 0.12, z - 0.14),
                    )
                ]
                for x in (x0 + 0.07, x1 - 0.07)
            ]
            b.rings(P, 'glass-roof', cap0='glass-roof', cap1='glass-roof')
            b.box(x0, y0, z - 0.42, x1, y0 + 0.14, z + 0.03, 'steel', bottom=True)
            for x, s in ((x0, 1), (x1, -1)) if b.lod < 2 else ():
                b.box(
                    min(x, x + s * 0.14),
                    y0 + 0.14,
                    z - 0.42,
                    max(x, x + s * 0.14),
                    y1 - 0.02,
                    z + 0.02,
                    'steel',
                    bottom=True,
                )
            if b.lod == 0:
                n = round((x1 - x0) / 4.9)
                for i in range(1, n):
                    x = x0 + (x1 - x0) * i / n
                    b.hull(
                        [
                            (x + d, y, q)
                            for d in (-0.13, 0.13)
                            for y, q in (
                                (y1 - 0.01, z - 1.15),
                                (y1 - 0.01, z - 0.35),
                                (y1 - 0.9, z - 1.05),
                                (y0 + 0.1, z - 0.38),
                                (y0 + 0.1, z - 0.2),
                            )
                        ],
                        'steel',
                    )
    with b.part('signs'):
        sbb(b, (-6.2, -5.7), (14, -5.7), 0.0, 390.45, 1.0, 0.12)
        sbb(b, (61.5, -3.8), (80, -3.8), 0.0, 390.25, 1.0, 0.12)
        if b.lod == 0:
            for x0, x1, y, z in ((-6.0, 5.0, -5.75, 390.1), (61.7, 72.6, -3.85, 389.9)):
                for i in range(6):
                    x = x0 + (x1 - x0) * i / 5
                    b.box(x - 0.05, y + 0.1, z, x + 0.05, y + 0.2, z + 0.6, 'steel')
