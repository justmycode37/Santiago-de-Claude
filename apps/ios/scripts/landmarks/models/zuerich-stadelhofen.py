"""Bahnhof Zürich Stadelhofen: the white station house of 1894 with its two low wings, and Santiago Calatrava's station of 1990 around it: the leaning glass roof
along track 1, the promenade over track 3 with its concrete edge and the ribbed pergola, the footbridge and the two glazed mouths of the shopping level.

Measured: swissSURFACE3D of 2024 (walls, cornices, roofs; the bend of the tracks: circles round (−24.6, 410.9), the pergola's ribs every 4.1 m), swissBUILDINGS3D 3.0
(the glass roof, the mouths), SWISSIMAGE. Heights of windows and mouldings read off frontal photos against the measured cornices.
Own frame: x along the front, y towards the tracks. Heights: square 410.5, terrace 411.2, wings 416.0, house 423.05 (cornice), 424.0 (parapet), promenade 417.7.
Not known: the undersides beyond the photos; the stretch of the glass roof that stood under building work in 2024 is drawn like the rest."""

import math
from shapely.geometry import Polygon
from kit.build import Opening as O, rect, offset
from kit.station import slab, dial, sbb, rim

W, S, M = 'plaster', 'limestone', 'black'
CX, CY = -24.6, 410.9  # the middle of the tracks' bend
XW, YW, XH, YF, YB = 22.45, 6.95, 5.95, -7.3, 7.0  # wings; house


def polar(r, s):
    return (CX + r * math.sin(s / 393), CY - r * math.cos(s / 393))


ring_ = lambda r0, r1, s0, s1: (
    [polar(r1, s0 + (s1 - s0) * i / 12) for i in range(13)] + [polar(r0, s1 - (s1 - s0) * i / 12) for i in range(13)]
)
IGNORE = [
    (ring_(392.3, 404, 55, 175), 415.0, 470, 'the building site of 2024 beside and over the glass roof'),
    (ring_(384.5, 392.9, -100, 175), 411.0, 414.95, 'trains on the tracks'),
    (ring_(384.5, 388, -100, 175), 414.9, 440, 'the edge of the promenade, hidden by the creeper that hangs over it'),
    (ring_(392.2, 399, -100, 175), 409, 412.6, 'the platform under the glass roof'),
    (
        ring_(376, 387.7, -100, 175),
        418.0,
        440,
        'the creeper on the pergola, the shrubs behind it and people on the promenade',
    ),
    (
        [(20.8, -7), (22.8, -7), (22.8, -3.5), (20.8, -3.5)],
        417.2,
        425,
        'something on the corner of the terrace, a sunshade or a lamp',
    ),
    ([(-23, 5.8), (-21.4, 5.8), (-21.4, 7.4), (-23, 7.4)], 417.2, 425, 'a lamp on the corner'),
    ([(21.4, 5.8), (23, 5.8), (23, 7.4), (21.4, 7.4)], 417.2, 425, 'a lamp on the corner'),
]


def build(b):
    wings(b)
    house(b)
    canopies(b)
    mouths(b)
    glass_roof(b)
    promenade(b)
    pergola(b)
    bridge(b)


# -- the station house


def arch(u, z0, w, top, foot=False, glass='glass', b=None):
    return O(
        u,
        z0,
        w,
        top - z0,
        'arch',
        depth=0.32,
        glass=glass,
        foot=foot,
        frame=(0.24, 0.07) if b.lod == 0 else None,
        frame_mat=S,
    )


def wings(b):
    G = 409.6
    with b.part('wings'):
        for s in (-1, 1):
            i, o = s * (XH - 0.05), s * XW
            xs = [s * (8.5 + 2.87 * k) for k in range(5)]
            for y, d in ((-YW, 1), (YW, -1)):
                a, c = sorted((i, o))[::d]
                u = lambda x: abs(x - a)
                door = lambda k: d < 0 and k in (1, 3)
                b.wall(
                    (a, y),
                    (c, y),
                    G,
                    416.05,
                    W,
                    [arch(u(x), 411.2 if door(k) else 412.45, 1.25, 415.2, b=b) for k, x in enumerate(xs)],
                )
            a, c = ((o, -YW), (o, YW)) if s > 0 else ((o, YW), (o, -YW))
            b.wall(a, c, G, 416.05, W, [arch(YW + k * 3.8, 410.5, 1.45, 415.1, b=b, foot=False) for k in (-1, 0, 1)])
            p = [(i, -YW), (o, -YW), (o, YW), (i, YW)]
            p = p if s > 0 else p[::-1]
            rim(
                b,
                p,
                b.pick(
                    (
                        (0, 415.72),
                        (0.06, 415.76),
                        (0.08, 415.92),
                        (0.22, 416.02),
                        (0.22, 416.28),
                        (-0.45, 416.3),
                        (-0.46, 416.02),
                    ),
                    ((0, 415.8), (0.22, 416.02), (0.22, 416.28), (-0.45, 416.3), (-0.46, 416.02)),
                    ((0, 415.8), (0.22, 416.28), (-0.46, 416.02)),
                ),
                S,
            )
            b.flat(
                rect(min(i, o) + (0.4 if s < 0 else 0), -YW + 0.4, max(i, o) - (0.4 if s > 0 else 0), YW - 0.4),
                416.03,
                'gravel',
            )
            x0, x1 = sorted((s * 7.6, s * 20.1))
            b.rings(
                [
                    [
                        (x, y, z)
                        for y, z in ((-2.65, 416.0), (2.65, 416.0), (2.65, 416.55), (0, 416.96), (-2.65, 416.55))
                    ][::1]
                    for x in (x0, x1)
                ],
                'zinc',
                cap0='zinc',
                cap1='zinc',
            )
            if b.lod < 2:  # plinth and the band under the arches
                for p0, p1 in zip(p, p[1:]):
                    b.block(
                        p0,
                        p1,
                        0,
                        math.dist(p0, p1),
                        G,
                        411.35 if abs(p0[1] - p1[1]) < 1 and p0[1] > 0 else 411.0 if abs(p0[1] - p1[1]) < 1 else 410.46,
                        0.06,
                        S,
                    )
    with b.part('balustrades'):
        if b.lod < 2:
            for s in (-1, 1):
                q = [
                    (s * 6.3, -6.85),
                    (s * 9.95, -6.85),
                    (s * 12.8, -6.85),
                    (s * 15.7, -6.85),
                    (s * 18.55, -6.85),
                    (s * 22.3, -6.85),
                    (s * 22.3, -1.95),
                    (s * 22.3, 1.95),
                    (s * 22.3, 6.85),
                    (s * 18.55, 6.85),
                    (s * 15.7, 6.85),
                    (s * 12.8, 6.85),
                    (s * 9.95, 6.85),
                    (s * 6.3, 6.85),
                ]
                for x, y in q[1:-1]:
                    b.box(x - 0.28, y - 0.28, 416.25, x + 0.28, y + 0.28, 417.0, S)
                    b.lod or b.box(x - 0.36, y - 0.36, 417.0, x + 0.36, y + 0.36, 417.14, S, bottom=True)
                b.rail(q, 416.27, 0.72, 'black', step=0.55, r=0.025)


def house(b):
    G = 409.6
    X = (-3.85, 0.0, 3.85)
    P = (-5.55, -1.93, 1.93, 5.55)
    sides = [
        ((-XH, YF), (XH, YF), 'f'),
        ((XH, YB), (-XH, YB), 'b'),
        ((-XH, YB), (-XH, YF), 's'),
        ((XH, YF), (XH, YB), 's'),
    ]
    with b.part('house'):
        for a, c, k in sides:
            l = math.dist(a, c)
            m = l / 2
            e = 1.13 if k == 's' else 1.0
            ops = []
            for i, x in enumerate(X):
                u = m + x * e
                ops += [
                    O(
                        u,
                        417.2,
                        1.1,
                        1.85,
                        depth=0.25,
                        frame=(0.2, 0.06) if b.lod == 0 else None,
                        frame_mat=S,
                        sill=(0.12, 0.12, 0.14) if b.lod == 0 else None,
                    ),
                    O(u, 420.6, 0.98, 1.22, depth=0.22, frame=(0.18, 0.05) if b.lod == 0 else None, frame_mat=S),
                ]
                if k != 's':
                    ops.append(arch(u, 411.2, 1.65, 414.75, foot=False, b=b))
            b.wall(a, c, G, 422.45, W, ops)
            if b.lod < 2:
                b.block(a, c, 0, l, 416.15, 416.5, 0.12, S)
                for x in P:  # the giant order: base, shaft, capital
                    u = m + x * (l / 11.9 if k == 's' else 1)
                    u = min(max(u, 0.42), l - 0.42)
                    b.block(a, c, u - 0.36, u + 0.36, 417.45, 421.35, 0.12, W)
                    b.lod or (
                        b.block(a, c, u - 0.42, u + 0.42, 416.5, 417.45, 0.2, S),
                        b.block(a, c, u - 0.42, u + 0.42, 421.35, 422.0, 0.2, S),
                    )
            if b.lod == 0:  # the heads of the windows: gables, round over the middle one
                for i, x in enumerate(X):
                    u = m + x * e
                    z = 419.5
                    b.block(a, c, u - 0.85, u + 0.85, z, z + 0.12, 0.26, S)
                    top = [(u - 0.88, z + 0.1), (u + 0.88, z + 0.1)] + (
                        [
                            (u + 0.88 * math.cos(math.pi * j / 8), z + 0.16 + 0.42 * math.sin(math.pi * j / 8))
                            for j in range(9)
                        ]
                        if i == 1 and k != 's'
                        else [(u + 0.88, z + 0.18), (u, z + 0.55), (u - 0.88, z + 0.18)]
                    )
                    slab(b, a, c, top, 0.0, 0.22, S, back=False)
                    for v in (-0.68, 0.68):
                        b.block(a, c, u + v - 0.09, u + v + 0.09, 419.15, z, 0.16, S)
        p = [(-XH, YF), (XH, YF), (XH, YB), (-XH, YB)]
        rim(
            b,
            p,
            b.pick(
                (
                    (0, 422.0),
                    (0.1, 422.04),
                    (0.1, 422.4),
                    (0.16, 422.45),
                    (0.2, 422.72),
                    (0.56, 422.76),
                    (0.64, 423.04),
                    (0.05, 423.08),
                ),
                ((0, 422.05), (0.12, 422.1), (0.16, 422.7), (0.56, 422.76), (0.64, 423.04), (0.05, 423.08)),
                ((0, 422.4), (0.64, 423.04), (0.05, 423.08)),
            ),
            S,
            closed=True,
        )
        if b.lod == 0:
            for a, c, k in sides:
                l = math.dist(a, c)
                n = round(l / 0.42)
                for i in range(n):
                    b.block(a, c, (i + 0.5) * l / n - 0.09, (i + 0.5) * l / n + 0.09, 422.52, 422.75, 0.42, S)
        q = offset(p, 0.0)
        i = offset(p, -0.38)
        b.rings(
            [
                [(*v, z) for v in r]
                for r, z in (
                    (offset(p, 0.05), 423.05),
                    (offset(p, 0.05), 423.8),
                    (offset(p, 0.12), 423.84),
                    (offset(p, 0.12), 423.98),
                    (i, 423.98),
                    (i, 423.8),
                )
            ]
            if b.lod < 2
            else [[(*v, z) for v in p] for z in (423.05, 423.9)],
            S,
        )
        b.flat(i if b.lod < 2 else p, 423.82 if b.lod < 2 else 423.9, 'gravel')
        b.hull(
            [(x, y, z) for x, y in rect(-3.0, -2.6, 1.9, 2.3) for z in (423.8, 424.15)]
            + [(x, y, 425.0) for x, y in rect(-1.6, -1.2, 0.5, 0.9)],
            'zinc',
        )
        if b.lod == 0:
            b.lathe(-1.0, 0.3, [(0.07, 424.9), (0.07, 427.6)], 'white-metal', 6, 50)


def canopies(b):
    with b.part('house-canopies'):
        for y0, y1, z0, z1, x0, x1 in (
            (YF + 0.06, -12.0, 415.3, 415.4, -6.35, 5.8),
            (YB - 0.06, 12.85, 415.68, 415.98, -6.35, 5.95),
        ):
            s = 1 if y1 > y0 else -1
            sec = (
                [
                    (y0, z0 - 0.08),
                    (y0, z0),
                    (y1, z1),
                    (y1, z1 - 0.3),
                    (y1 - s * 0.12, z1 - 0.3),
                    (y1 - s * 0.12, z1 - 0.1),
                ]
                if b.lod < 2
                else [(y0, z0 - 0.1), (y0, z0), (y1, z1), (y1, z1 - 0.2)]
            )
            P = [[(x, y, z) for y, z in sec[::-s]] for x in (x0, x1)]
            b.rings(P, 'zinc', cap0='zinc', cap1='zinc')
            if b.lod == 0:
                for i in range(7):
                    x = x0 + 0.1 + (x1 - x0 - 0.2) * i / 6
                    b.beam((x, y0, z0 - 0.17), (x, y1 - s * 0.1, z1 - 0.17), 0.08, 0.18, 'steel', caps=False)
                for x in (-5.55, -1.93, 1.93, 5.55):
                    b.beam((x, y0, z0 + 1.55), (x, y1 - s * 2.0, z1 - 0.05), 0.08, 0.08, 'black') if s > 0 else b.beam(
                        (x, y0, 413.6), (x, y1 + 1.9, z1 - 0.12), 0.1, 0.14, 'black'
                    )
    with b.part('terrace'):
        for k, (y, z) in enumerate(
            ((-9.05, 411.2), (-9.75, 410.98), (-10.35, 410.76)) if b.lod < 2 else ((-9.05, 411.2),)
        ):
            b.box(-6.9, y, 409.6, 6.9, YF + 0.1, z, S)
        b.box(-10.2, YW - 0.1, 409.6, 10.2, 8.7, 411.2, S)
        for k, z in enumerate((410.98, 410.76)) if b.lod < 2 else ():
            b.box(-10.2, 8.6, 409.6, 10.2, 9.1 + 0.4 * k, z, S)
    with b.part('signs'):
        if b.lod < 2:
            a, c = (-6.35, -12.02), (5.8, -12.02)
            b.block(
                a,
                c,
                4.1,
                5.3,
                414.92,
                415.5,
                0.1,
                'red',
            )
            b.block(a, c, 5.3, 8.1, 414.92, 415.5, 0.1, 'blue-roof')
            for u0, u1, m in ((4.1, 5.3, 'red'), (5.3, 8.1, 'blue-roof')):
                P, _ = b.on_wall(a, c)
                b.face([P(u1, 414.92, 0), P(u0, 414.92, 0), P(u0, 415.5, 0), P(u1, 415.5, 0)], m)
            dial(b, (-XW, YW), (-XW, -YW), 13.2, 414.7, 0.45, 0.5, -0.05, (4, 6))


def mouths(b):
    """The two ways down to the shopping level behind the house, each under a leaning sheet of glass."""
    with b.part('mouths'):
        for s, z3 in ((-1, 413.75), (1, 413.4)):
            sec = [(13.0, 412.25), (20.7, 414.35), (21.8, z3)]
            ring = [(s * x, z) for x, z in sec] + [(s * x, z - 0.14) for x, z in sec[::-1]]
            ring = ring if s < 0 else ring[::-1]
            b.rings(
                [[(x, y, z) for x, z in ring][::1] for y in (9.0, 12.65)][::-1]
                if s > 0
                else [[(x, y, z) for x, z in ring] for y in (9.0, 12.65)][::-1],
                'glass-roof',
                cap0='glass-roof',
                cap1='glass-roof',
            )
            if b.lod == 2:
                b.box(min(s * 12.6, s * 21.4), 8.98, 409.6, max(s * 12.6, s * 21.4), 12.66, 411.55, 'concrete')
                continue
            for y0, y1 in ((8.98, 9.22), (12.42, 12.66)):
                b.box(min(s * 12.6, s * 21.4), y0, 409.6, max(s * 12.6, s * 21.4), y1, 411.55, 'concrete')
                if b.lod < 2:
                    for x, z in ((14.2, 412.5), (17.4, 413.35), (20.6, 414.2)):
                        b.box(s * x - 0.07, (y0 + y1) / 2 - 0.05, 411.5, s * x + 0.07, (y0 + y1) / 2 + 0.05, z, M)
            b.box(min(s * 12.6, s * 12.85), 9.2, 409.6, max(s * 12.6, s * 12.85), 12.45, 411.55, 'concrete')
            b.flat(rect(min(s * 12.8, s * 21.4), 9.2, max(s * 12.8, s * 21.4), 12.45), 411.0, 'dark', tone=20)


# -- Calatrava's station along the bend of the tracks


def grow(z, s):
    """The tracks fall to the north-west: heights along the bend, from the one at the station house."""
    for (a, u), (c, v) in zip(FALL, FALL[1:]):
        if s <= c:
            return z + u + (v - u) * (max(s, a) - a) / (c - a)
    return z + FALL[-1][1]


FALL = ((-93, -0.9), (-70, -0.6), (-50, -0.25), (-15, 0.0), (60, 0.08), (165, 0.2))
SPANS = ((-92.5, -33.6), (-19.4, 158.0))  # the glass roof, broken by the street's bridge


def sweep(b, sec, s0, s1, step, mat, crease=30, fall=1.0, caps=True, closed=True):
    """A section (radius, height), counter-clockwise when looking along the bend from the west, drawn along it."""
    n = max(1, round((s1 - s0) / step))
    P = []
    for i in range(n + 1):
        s = s0 + (s1 - s0) * i / n
        P.append([(*polar(r, s), z + (grow(0, s)) * fall) for r, z in sec])
    k = dict(cap0=mat, cap1=mat) if caps else {}
    b.rings(P, mat, 0, closed=closed, **k)


def glass_roof(b):
    st = b.pick(6.15, 16.4, 60)
    with b.part('glass-roof'):
        for s0, s1 in SPANS:
            sweep(
                b,
                [(398.0, 413.88), (393.2, 415.3), (393.2, 415.4), (398.0, 413.98)][::1],
                s0,
                s1,
                st,
                'glass-roof',
                fall=0.4,
            )
            if b.lod < 2:
                for r, z, h in ((393.18, 415.2, 0.24), (398.02, 413.78, 0.24)):
                    sweep(
                        b, [(r + 0.07, z), (r - 0.07, z), (r - 0.07, z + h), (r + 0.07, z + h)], s0, s1, st, M, fall=0.4
                    )
            tube = [
                (396.5 + 0.2 * math.cos(math.tau * i / 6), 413.55 + 0.2 * math.sin(math.tau * i / 6))
                for i in range(b.pick(6, 6, 3))
            ][::-1]
            if b.lod < 1:
                sweep(b, tube, s0, s1, st, M, fall=0.4)
            n = round((s1 - s0) / 2.05)
            for i in range(n + 1) if b.lod == 0 else ():  # its fins
                s = s0 + 0.1 + (s1 - s0 - 0.2) * i / n
                d = 0.4 * grow(0, s)
                w = 0.045
                b.hull(
                    [
                        (*polar(r, s + t), z + d)
                        for t in (-w, w)
                        for r, z in (
                            (396.8, 413.4),
                            (396.2, 413.4),
                            (393.35, 415.15),
                            (393.35, 415.28),
                            (397.85, 413.86),
                            (397.85, 413.74),
                        )
                    ],
                    M,
                )
            n = round((s1 - s0) / 12.3)
            for i in range(n):  # and its legs, two and two
                s = s0 + (s1 - s0) * (i + 0.5) / n
                d = 0.4 * grow(0, s)
                if b.lod == 2 and i % 3 != 1:
                    continue
                if b.lod:
                    b.beam((*polar(396.6, s), 409.4), (*polar(396.5, s), 413.5 + d), 0.45, 0.45, M, caps=False)
                    continue
                for t in (-0.75, 0.75):
                    b.hull(
                        [
                            (*polar(r, s + t + q), z + (d if z > 412 else 0))
                            for q in (-0.13, 0.13)
                            for r, z in ((396.35, 409.4), (396.75, 409.4), (396.95, 412.4), (396.45, 412.4))
                        ],
                        M,
                    )
                    b.hull(
                        [
                            (*polar(r, s + t * k + q), z + d)
                            for k, q, z in (
                                (1, -0.13, 412.35),
                                (1, 0.13, 412.35),
                                (1.0, -0.2, 413.5),
                                (1.9, 0.0, 413.5),
                            )
                            for r in (396.4, 396.9)
                        ],
                        M,
                    )


def promenade(b):
    st = b.pick(8.2, 20.5, 50)
    C = 'concrete'
    with b.part('promenade'):
        sec = [(387.0, 417.7), (387.0, 417.15), (384.4, 415.55), (381.2, 414.9), (381.2, 417.72)]
        sweep(b, sec if b.lod < 2 else [sec[0], sec[1], sec[3], sec[4]], -93, 165, st, C)
        for s0, s1 in () if b.lod == 2 else ((-88, -46), (-13, 112)):  # the wall behind it, leaning against the hill
            sweep(b, [(378.0, 417.4), (378.0, 422.0), (380.2, 421.95), (381.7, 417.4)], s0, s1, st, C, fall=0.5)
        if b.lod < 2:
            n = 21
            for i in range(n):  # the legs on the platform: knees of steel
                s = -86.5 + 12.3 * i
                d = grow(0, s)
                if b.lod:
                    b.beam((*polar(386.5, s), 409.0), (*polar(384.75, s), 412.6), 0.32, 0.45, M, caps=False)
                    b.beam((*polar(384.75, s), 412.5), (*polar(386.0, s), 416.5 + d), 0.32, 0.45, M, caps=False)
                    continue
                b.hull(
                    [
                        (*polar(r, s + q), z)
                        for q in (-0.16, 0.16)
                        for r, z in ((386.75, 409.0), (386.25, 409.0), (385.0, 412.6), (384.55, 412.6))
                    ],
                    M,
                )
                b.hull(
                    [
                        (*polar(r, s + q), z + (d if z > 414 else 0))
                        for q in (-0.16, 0.16)
                        for r, z in (
                            (385.0, 412.5),
                            (384.55, 412.5),
                            (385.7, 416.45),
                            (386.3, 416.8),
                            (386.35, 416.6),
                            (386.1, 416.3),
                        )
                    ],
                    M,
                )
    with b.part('parapet'):
        if b.lod == 0:
            sweep(
                b,
                [(385.25, 418.78), (385.15, 418.78), (385.15, 418.86), (385.25, 418.86)],
                -92.5,
                164.5,
                st,
                'wood',
                caps=False,
            )
            for i in range(125):
                s = -92.4 + 2.05 * i
                b.beam(
                    (*polar(385.45, s), 417.6 + grow(0, s)),
                    (*polar(385.2, s), 418.8 + grow(0, s)),
                    0.07,
                    0.07,
                    'wood',
                    caps=False,
                )


def pergola(b):
    """Knees of steel every 4.1 m that carry wires for the creeper from the edge of the promenade up to the hill."""
    st = b.pick(8.2, 20.5, 90)
    with b.part('pergola'):
        for s0, s1 in ((-87.7, -38.5), (-15.95, 164.4)):
            n = round((s1 - s0) / 4.1)
            for r, z in (
                ((386.4, 420.12), (383.6, 422.0), (381.2, 423.1), (379.0, 423.95))
                if b.lod == 0
                else ((386.4, 420.12), (380.4, 423.4))[: 3 - b.lod]
            ):
                w = 0.09 if r > 386 else 0.05
                w = w if b.lod < 2 else 0.12
                sweep(
                    b,
                    [(r + w, z - w), (r - w, z - w), (r - w, z + w), (r + w, z + w)]
                    if b.lod == 0
                    else [(r + w, z - w), (r - w, z - w), (r, z + w)],
                    s0,
                    s1,
                    st,
                    M,
                    caps=False,
                )
            for i in range(0, n + 1, b.pick(1, 2, 24)):
                s = s0 + 4.1 * i
                d = grow(0, s)
                w = b.pick(0.07, 0.08, 0.14)
                at = lambda pts: [(*polar(r, s + q), z + d) for q in (-w, w) for r, z in pts]
                if b.lod:
                    b.beam((*polar(385.6, s), 417.6 + d), (*polar(386.3, s), 420.1 + d), 2 * w, 0.25, M, caps=False)
                    b.beam((*polar(386.4, s), 420.1 + d), (*polar(378.6, s), 424.0 + d), 2 * w, 0.3, M, caps=False)
                    continue
                b.hull(at(((385.45, 417.6), (385.8, 417.6), (386.6, 420.1), (386.2, 420.2))), M)
                b.hull(
                    at(
                        (
                            (386.55, 420.05),
                            (386.3, 420.0),
                            (386.5, 420.25),
                            (382.4, 422.25),
                            (382.2, 422.7),
                            (384.4, 421.55),
                        )
                    ),
                    M,
                )
                b.hull(
                    at(
                        (
                            (382.6, 422.15),
                            (382.4, 422.65),
                            (380.4, 423.3),
                            (380.2, 423.55),
                            (378.4, 424.1),
                            (378.4, 424.0),
                        )
                    ),
                    M,
                )
                for t in (-0.9, 0.9):
                    b.beam(
                        (*polar(380.6, s), 423.3 + d),
                        (*polar(379.6, s + t), 421.8 + 0.5 * d),
                        0.08,
                        0.08,
                        M,
                        caps=False,
                    )


def bridge(b):
    """The footbridge from the promenade down to the square: a bent deck on a steel arch, its foot a wedge of concrete over a stair."""
    ys = [28.0, 23.0, 19.0, 15.0, 11.0, 8.0, 5.0]
    zs = [417.75, 417.6, 417.3, 416.55, 416.0, 415.7, 415.5]
    with b.part('footbridge'):
        P = [[(34.2, y, z - 0.3), (37.2, y, z - 0.3), (37.2, y, z), (34.2, y, z)] for y, z in zip(ys, zs)]
        P = P if b.lod < 2 else [P[0], P[2], P[-1]]
        b.rings(P, 'concrete', 25, cap0='concrete', cap1='concrete')
        A = [
            (28.0, 417.3, 0.5),
            (24.0, 416.9, 0.7),
            (20.0, 416.1, 0.95),
            (16.0, 414.8, 1.0),
            (12.0, 412.9, 0.95),
            (8.8, 410.0, 0.9),
        ]
        A = A if b.lod < 2 else A[::2][:2] + A[-1:]
        b.rings(
            [[(35.0, y, z - h), (36.4, y, z - h), (36.7, y, z), (34.7, y, z)] for y, z, h in A], M, 30, cap0=M, cap1=M
        )
        top = [(34.2, -4.7), (40.6, -4.7), (42.6, -1.0), (42.3, 4.0), (39.0, 8.6), (37.0, 8.9), (34.2, 6.0)]
        b.rings(
            [[(x, y, 414.95) for x, y in top], [(x, y, 415.42) for x, y in top]],
            'concrete',
            cap0='concrete',
            cap1='concrete',
        )
        b.hull(
            [(x, y, 415.0) for x, y in ((35.0, -3.6), (40.0, -3.6), (41.6, 3.6), (38.6, 7.4), (35.0, 5.0))]
            + [(x, y, 409.6) for x, y in ((36.6, 0.8), (38.6, 0.8), (39.6, 4.6), (37.4, 5.4))],
            'concrete',
        )
        b.rail(
            [(37.15, y, z) for y, z in zip(ys, zs)][:-1]
            + [(38.9, 8.4, 415.4), (42.1, 3.9, 415.4), (42.4, -1.0, 415.4), (40.5, -4.55, 415.4), (34.35, -4.55, 415.4)]
            + [(34.3, y, z) for y, z in zip(ys, zs)][::-1],
            0,
            1.0,
            M,
            step=1.0,
        )
