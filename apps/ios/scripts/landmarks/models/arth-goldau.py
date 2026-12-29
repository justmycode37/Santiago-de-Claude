"""Bahnhof Arth-Goldau (1897): a red house with rough quoins in the wedge between the Gotthard line and the line to Rapperswil. A block of four storeys and
five bays towards the square, two lower wings that bend round behind it under one tiled roof, a long ground floor with arches towards both platforms, a glazed
lantern over the passage through it, and the platform roofs that close the wedge, with a higher roof over the stairs.

Measured: swissSURFACE3D (every roof and eaves), swissBUILDINGS3D 3.0 (outlines), SWISSIMAGE. Windows, strings, clock and sign after a frontal photo of the
square set to the measured eaves, the arches after photos from the platforms.
Own frame: x along the front, y into the house and up the wedge; x 0 is the middle of the front. Heights: square 510.1, eaves of the block 525.9, of the
wings 522.75, their ridge 528.9, terrace 516.15, platform roofs 515.55, high roof 518.35.
Not known: the sides of the wings towards the platforms above the ground floor (windows in the rhythm of the arches), the back over the terrace."""

import math
from kit.build import Opening as O, offset, rect
from kit.station import dial, rim

W, S, T, Z, D = 'red-stone', 'granite', 'tile-brown', 'zinc', 'steel'
G = 509.6
BLOCK = [(-8.25, 10.0), (-8.25, 0.6), (8.25, 0.6), (8.25, 10.0)]
WING = [(8.25, 6.4), (17.3, 8.8), (14.15, 20.6)]  # front, corner, end of the wing towards the platform (and mirrored)
LOW = [(14.15, 20.6), (11.3, 32.4), (7.9, 44.9)]
EAVES = [(0, 3.65), (18.3, 8.3), (14.8, 21.35), (4.2, 19.6), (-4.2, 19.6), (-14.8, 21.35), (-18.3, 8.3)]
ROOFS = [
    (-38.1, -25.8),
    (-32.5, -10.7),
    (-27.9, 4.1),
    (-21.3, 2.2),
    (-19.1, 9.9),
    (-11.9, 41.6),
    (-8.7, 41.0),
    (-7.5, 45.0),
    (-6.4, 103.5),
    (9.1, 46.8),
    (29.8, -28.0),
    (35.2, -26.6),
    (-12.0, 144.9),
    (-21.3, 143.3),
    (-19.5, 116.4),
    (-19.3, 101.4),
    (-19.9, 84.4),
    (-21.6, 65.5),
    (-25.0, 42.4),
    (-28.8, 24.3),
    (-33.0, 8.1),
    (-36.2, -2.1),
    (-39.3, -11.4),
    (-43.9, -23.6),
]
ALL = [(-60, -45), (55, -45), (55, 160), (-60, 160)]
IGNORE = [
    (ALL, 510.7, 514.45, 'trains, posts and wires under and beside the platform roofs'),
    (
        [
            (-60, -45),
            (-19, -45),
            (-19, 10),
            (-13.5, 43),
            (-15.5, 44),
            (-10.5, 92),
            (4, 92),
            (16, 44),
            (22, 0),
            (55, -45),
            (55, 160),
            (-60, 160),
        ],
        515.85,
        530,
        'masts and wires over the platform roofs',
    ),
    ([(9.2, 13), (10, 13), (10, 14), (9.2, 14)], 529.2, 534, 'aerial'),
]


def build(b):
    house(b)
    house_roofs(b)
    low(b)
    shop(b)
    platform_roofs(b)
    high_roof(b)


def both(b, path):
    """The path on the right side (walked counter-clockwise) and mirrored on the left."""
    return (path, [(-x, y) for x, y in path[::-1]])


def win(b, u, z, w, h, shape='rect', depth=0.25, glass='glass', bars=None):
    return O(
        u,
        z,
        w,
        h,
        shape,
        depth=depth,
        glass=glass,
        frame=(0.24, 0.07) if b.lod == 0 else None,
        frame_mat=S,
        bars=bars if b.lod == 0 else None,
    )


def quoin(b, p, c, q, z0, z1, w=0.72, out=0.13):
    """Rough stones at the corner c between the walls p→c and c→q."""
    if b.lod == 2:
        return
    u = lambda s, t: ((t[0] - s[0]) / math.dist(s, t), (t[1] - s[1]) / math.dist(s, t))
    e, f = u(p, c), u(c, q)
    a, d = (c[0] - e[0] * w, c[1] - e[1] * w), (c[0] + f[0] * w, c[1] + f[1] * w)
    b.prism(offset([a, c, d], out) + offset([a, c, d], -0.1)[::-1], z0, z1, S)


def sheet(b, p, t, mat):
    """A thin plate: p from above counter-clockwise, t thick."""
    q = [(x, y, z - t) for x, y, z in p]
    b.face(p, mat)
    b.face(q[::-1], mat)
    for i in range(len(p)):
        j = (i + 1) % len(p)
        b.face([q[i], q[j], p[j], p[i]], mat)


# -- the house


def house(b):
    with b.part('block'):
        a, c = BLOCK[1], BLOCK[2]
        X = lambda x: x + 8.25
        ops = [win(b, X(x), 510.95, 1.6, 3.15, 'segment', 0.35, bars=(2, 3)) for x in (-5.3, -1.28, 1.28, 5.3)] + [
            win(b, X(x), 516.65, 1.1, 2.2, bars=(2, 2)) for x in (-5.3, -1.28, 1.28, 5.3)
        ]
        ops += [win(b, X(x), 520.5, 1.45, 1.45, bars=(2, 1)) for x in (-5.3, -1.28, 1.28, 5.3)] + [
            win(b, X(x), 523.65, 1.2, 1.25, bars=(2, 1)) for x in (-6, -3, 0, 3, 6)
        ]
        b.wall(a, c, G, 525.4, W, ops)
        for s, (a, c) in ((1, BLOCK[2:]), (-1, BLOCK[:2])):
            u = 2.9 if s > 0 else 9.4 - 2.9
            b.wall(
                a,
                c,
                G,
                525.4,
                W,
                [win(b, u, 520.5, 1.2, 1.45), win(b, u, 523.65, 1.2, 1.25), win(b, u, 516.75, 1.1, 2.1)]
                + ([win(b, u, 510.95, 1.5, 3.1, 'segment')] if s < 0 else []),
            )
        quoin(b, *BLOCK[:3], G, 525.2)
        quoin(b, *BLOCK[1:], G, 525.2)
        if b.lod < 2:
            rim(b, BLOCK, ((0.1, G), (0.1, 510.6), (0, 510.7)), S)
            rim(b, BLOCK, ((0, 522.3), (0.14, 522.4), (0.14, 522.55), (0, 522.6)), S)
            for u0, u1 in ((0.72, 7.2), (9.3, 15.78)):
                b.block(BLOCK[1], BLOCK[2], u0, u1, 515.35, 515.6, 0.14, S)
            for a, c in (BLOCK[:2], BLOCK[2:]):
                b.block(a, c, 0, 9.4, 515.35, 515.6, 0.12, S)
            b.block(BLOCK[1], BLOCK[2], 6.2, 7.25, 519.35, 520.0, 0.18, 'red')
            b.block(BLOCK[1], BLOCK[2], 7.25, 10.3, 519.35, 520.0, 0.18, 'blue-roof')
        dial(b, BLOCK[1], BLOCK[2], 8.25, 515.35, 0.66, 0.16, time=(8, 38), ring=S)
        rim(b, BLOCK, ((0, 525.2), (0.7, 525.5), (0.78, 525.9), (0.6, 525.95)), Z)
    with b.part('wings'):
        for k, P in enumerate(both(b, WING)):
            p, c, q = P if k == 0 else P
            r = k == 0
            front, side = ((p, c), (c, q)) if r else ((c, q), (p, c))
            l = math.dist(*front)
            m = math.dist(*side)
            F = lambda d: d if r else l - d  # from the block outwards
            A = lambda d: d if r else m - d  # from the corner backwards
            ops = [
                w
                for d in (1.6, 7.0)
                for w in (win(b, F(d), 516.6, 1.1, 2.0, bars=(2, 2)), win(b, F(d), 520.35, 1.35, 1.45, bars=(2, 1)))
            ] + ([win(b, F(d), 510.3, 1.5, 3.6, 'segment', 0.35) for d in (1.6, 7.0)] if not r else [])
            b.wall(*front, G, 522.4, W, ops)
            b.wall(
                *side,
                G,
                522.4,
                W,
                [
                    w
                    for d in (2.4, 6.1, 9.8)
                    for w in (
                        win(b, A(d), 516.75, 1.1, 1.9, bars=(2, 2)),
                        win(b, A(d), 520.35, 1.35, 1.45, bars=(2, 1)),
                        win(b, A(d), 511.0, 1.5, 2.9, 'segment', 0.35),
                    )
                ],
            )
            quoin(b, p, c, q, G, 522.3)
            if b.lod < 2:
                b.block(*front, F(4.3) - 0.35, F(4.3) + 0.35, G, 522.3, 0.12, S)
                for a, d in (front, side):
                    b.block(a, d, 0, math.dist(a, d), 515.35, 515.6, 0.1, S)
                    b.block(a, d, 0, math.dist(a, d), G, 510.7, 0.09, S)
        back = [WING[2], (4.2, 18.9), (-4.2, 18.9), (-WING[2][0], WING[2][1])]
        for i, (a, c) in enumerate(zip(back, back[1:])):
            l = math.dist(a, c)
            n = 3
            b.wall(
                a,
                c,
                516.0,
                522.4,
                W,
                [
                    w
                    for j in range(n)
                    for w in (win(b, l * (j + 0.5) / n, 520.35, 1.2, 1.45), win(b, l * (j + 0.5) / n, 517.0, 1.1, 1.9))
                ],
            )


def house_roofs(b):
    with b.part('block-roof'):
        e = 525.95
        x = 8.85
        a = (0, 8.6, 526.42)
        b.face([(-x, 0, e), (x, 0, e), a], T)
        for s in (-1, 1):
            p = [(s * x, 0, e), (s * x, 10.2, e), (0, 11.4, 526.42), a]
            b.face(p[::s], T)
        if b.lod < 2:
            for x in (-5.85, 5.85):
                b.box(x - 1.3, 6.75, 526.0, x + 1.3, 8.45, 526.55, Z, top='glass')
    with b.part('wing-roof'):
        rim(b, EAVES, ((-0.95, 522.35), (0, 522.5), (0, 522.78)), Z, closed=True)
        f = offset(EAVES, -2.0, closed=True)
        E = [(*p, 522.78) for p in EAVES]
        F = [(*p, 524.05) for p in f]
        r = 528.9
        R, L, M, V = (9.9, 13.1, r), (-9.9, 13.1, r), (0, 10.6, r), (0, 15.45, 524.05)
        for p in (
            [E[0], E[1], F[1], F[0]],
            [E[1], E[2], F[2], F[1]],
            [E[2], E[3], F[2]],
            [E[3], V, F[2]],
            [F[0], F[1], R, M],
            [F[1], F[2], R],
            [F[2], V, M, R],
        ):
            b.face(p, T)
            b.face([(-x, y, z) for x, y, z in p[::-1]], T)
        b.face([E[3], E[4], V], T)
    with b.part('dormers'):
        b.prism(rect(-8.3, 13.6, 8.3, 18.95), 522.9, 525.62, W, top=False)
        b.prism(rect(-8.45, 13.6, 8.45, 19.2), 525.6, 525.86, Z, bottom=Z)
        if b.lod < 2:
            for i in range(6):
                b.block((8.3, 18.95), (-8.3, 18.95), 1.5 + 2.55 * i, 2.85 + 2.55 * i, 523.75, 525.2, 0.05, 'glass')
            b.box(0.25, 14.4, 525.8, 2.5, 17.3, 526.9, Z)
        d = (EAVES[2][0] - EAVES[1][0], EAVES[2][1] - EAVES[1][1])
        l = math.hypot(*d)
        d = (d[0] / l, d[1] / l)
        P = lambda s, i: (18.3 + d[0] * s - d[1] * i, 8.3 + d[1] * s + d[0] * i)
        for s in (-1, 1):
            q = lambda s0, s1, i0, i1: [(s * x, y) for x, y in (P(s0, i0), P(s1, i0), P(s1, i1), P(s0, i1))][::s]
            b.prism(q(4.4, 7.8, 1.1, 4.4), 523.0, 525.32, Z, top=False)
            b.prism(q(4.2, 8.0, 0.85, 4.4), 525.3, 525.58, Z, bottom=Z)
            if b.lod < 2:
                b.prism(q(4.7, 7.5, 1.05, 1.2), 523.85, 525.1, 'glass')
        if b.lod < 2:
            for x, y, z in ((-3.0, 9.0, 529.2), (1.9, 8.9, 528.0), (5.95, 15.2, 527.0)):
                b.box(x - 0.35, y - 0.3, z - 2.2, x + 0.35, y + 0.3, z, S)


# -- the long ground floor behind it


def low(b):
    with b.part('low'):
        for k, P in enumerate(both(b, LOW)):
            r = k == 0
            for i, D0 in (
                (0, [(5.0, 3.5, 4.2, 'dark'), (10.0, 1.2, 2.7, 'glass')]),
                (
                    1,
                    [
                        (0.9, 1.5, 2.9, 'glass'),
                        (3.9, 1.5, 3.4, 'glass'),
                        (7.0, 1.8, 2.9, 'glass'),
                        (10.4, 2.1, 2.9, 'glass'),
                    ],
                ),
            ):
                a, c = (LOW[i], LOW[i + 1]) if r else ((-LOW[i + 1][0], LOW[i + 1][1]), (-LOW[i][0], LOW[i][1]))
                l = math.dist(a, c)
                b.wall(
                    a,
                    c,
                    G,
                    516.7 if i == 0 else 516.55,
                    W,
                    [
                        win(
                            b,
                            d if r else l - d,
                            510.3 if h > 3 else 511.1,
                            w,
                            h - (0.1 if h > 3 else 0),
                            'segment',
                            1.2 if g == 'dark' else 0.35,
                            g,
                            (2, 3) if g == 'glass' else None,
                        )
                        for d, w, h, g in D0
                    ],
                )
                if b.lod < 2 and i == 0:
                    rim(b, [a, c], ((0, 516.35), (0.16, 516.42), (0.16, 516.7), (0, 516.72)), S)
                if b.lod < 2:
                    d = [(0, 3.1), (6.9, l)] if i == 0 else [(0, 3.0), (4.8, l)]
                    for u, v in d:
                        b.block(a, c, *((u, v) if r else (l - v, l - u)), G, 510.75, 0.09, S)
        a, c = (LOW[2], (-LOW[2][0], LOW[2][1]))
        b.wall(
            a,
            c,
            G,
            516.55,
            W,
            [
                win(b, 7.9 + x, 510.3, w, 3.5 if w > 1.3 else 2.7, 'segment' if w > 1.3 else 'rect', 0.35, bars=(2, 3))
                for x, w in ((-5.2, 1.7), (-2.6, 1.0), (0, 1.7), (2.6, 1.0), (5.2, 1.7))
            ],
        )
        quoin(b, LOW[1], LOW[2], (-7.9, 44.9), G, 516.4)
        quoin(b, (7.9, 44.9), (-7.9, 44.9), (-11.3, 32.4), G, 516.4)
        if b.lod < 2:
            dial(b, a, c, 9.2, 514.0, 0.4, 0.14)
        for s in (-1, 1):  # the terrace's parapet: its top and inner side
            o, i = [(s * x, y) for x, y in LOW[:2]], [(s * (x - 0.35), y) for x, y in LOW[:2]]
            z0, z1 = 516.1, 516.72
            if b.lod < 2:
                b.face([(*o[0], z1), (*o[1], z1), (*i[1], z1), (*i[0], z1)][::s], S)
                b.face([(*i[0], z1), (*i[1], z1), (*i[1], z0), (*i[0], z0)][::s], S)
                b.face([(*o[1], z0), (*i[1], z0), (*i[1], z1), (*o[1], z1)][::-s], S)
        b.flat(
            [(4.2, 18.8), (14.0, 20.5), (11.1, 32.6), (-11.1, 32.6), (-14.0, 20.5), (-4.2, 18.8)],
            516.15 if b.lod < 2 else 516.6,
            'paving',
        )
    with b.part('low-roof'):
        A = [(-7, 31.9), (7, 31.9), (12.2, 32.9), (8.9, 45.05), (-8.9, 45.05), (-12.2, 32.9)]
        B = [(-7, 31.9), (7, 31.9), (10.2, 32.6), (6.9, 45.05), (-6.9, 45.05), (-10.2, 32.6)]
        I = offset(B, -0.35, closed=True)
        b.prism(
            [(-7, 31.95), (7, 31.95), (11.0, 32.75), (11.0, 33), (-11.0, 33), (-11.0, 32.75)],
            516.0,
            516.6,
            Z,
            top=False,
        )
        b.flat(A, 516.42, Z, up=False)
        b.rings(
            [[(x, y, z) for x, y in p] for p, z in ((A, 516.42), (A, 516.6), (B, 518.75), (I, 518.75), (I, 518.45))],
            Z,
            closed=True,
        )
        b.flat(I, 518.45, 'gravel')
        if b.lod < 2:
            for x, y, w in (
                (-0.9, 42.3, 0.45),
                (-0.9, 40.6, 0.45),
                (-3.0, 38.3, 0.7),
                (2.0, 40.6, 0.45),
                (2.0, 37.7, 0.45),
                (4.8, 39.7, 0.65),
            ):
                b.box(x - w, y - w, 518.4, x + w, y + w, 518.9, Z, top='glass')
            b.box(-3.4, 29.9, 516.1, -0.6, 31.3, 516.95, Z)
            b.box(0.2, 29.9, 516.1, 2.7, 31.3, 516.85, Z)
    with b.part('lantern'):
        x0, x1, y0, y1 = -4.0, 3.9, 21.6, 29.0
        P = rect(x0, y0, x1, y1)
        for a, c in zip(P, P[1:] + P[:1]):
            l = math.dist(a, c)
            b.wall(
                a,
                c,
                516.0,
                519.3,
                W,
                [O(l * (i + 0.5) / 5, 517.1, 0.95, 1.75, 'arch', depth=0.15) for i in range(5)]
                if b.lod < 2
                else [O(l / 2, 517.1, l - 1, 1.75)],
            )
        E = [(-4.75, 20.95), (4.6, 20.95), (4.6, 29.7), (-4.75, 29.7)]
        b.flat(E, 519.05, Z, up=False)
        b.rings([[(*p, 519.05) for p in E], [(*p, 519.32) for p in E]], Z, closed=True)
        for i in range(4):
            b.face([(*E[i], 519.32), (*E[(i + 1) % 4], 519.32), (0, 25.4, 521.85)], T)


def shop(b):
    with b.part('shop'):
        P = [(8.3, 0.1), (20.7, 0.1), (17.95, 9.68), (17.17, 9.1), (8.27, 6.5)]
        I = [(8.3, 0.5), (20.2, 0.5), (18.0, 8.4), (17.3, 8.7), (8.3, 6.4)]
        b.prism(I, G, 513.95, 'glass-wall', top=False)
        b.flat(P, 513.9, 'white-metal', up=False)
        J = offset(P, -0.2, closed=True)
        b.rings(
            [[(x, y, z) for x, y in p] for p, z in ((P, 513.9), (P, 514.9), (J, 514.9), (J, 514.7))],
            'white-metal',
            closed=True,
        )
        b.flat(J, 514.72, 'green-roof')
        p = lambda x, d, z: (x + 0.256 * d, 6.4 + 0.2652 * (x - 8.25) - 0.967 * d, z)
        sheet(
            b,
            [p(8.3, 1.75, 514.85), p(16.9, 1.75, 514.85), p(16.9, 0.02, 516.65), p(8.3, 0.02, 516.65)],
            0.1,
            'glass-roof',
        )


# -- the platform roofs


def edge(P, y):
    for p, q in zip(P, P[1:]):
        if min(p[1], q[1]) <= y <= max(p[1], q[1]):
            return p[0] + (q[0] - p[0]) * (y - p[1]) / (q[1] - p[1])


def platform_roofs(b):
    w0, w1 = (
        ROOFS[12:][::-1][:-1],
        [
            (-38.1, -25.8),
            (-32.5, -10.7),
            (-27.9, 4.1),
            (-21.3, 2.2),
            (-19.1, 9.9),
            (-11.9, 41.6),
            (-7.5, 45.0),
            (-6.4, 103.5),
        ],
    )
    e0, e1 = [(29.8, -28.0), (9.1, 46.8), (-6.4, 103.5)], [(35.2, -26.6), (-12.0, 144.9)]
    P = ROOFS if b.lod < 2 else [p for i, p in enumerate(ROOFS) if i not in (1, 6, 14, 16, 19, 21, 22)]
    with b.part('platform-roofs'):
        b.prism(P, 515.15, 515.55, Z, bottom='wood')
        if b.lod < 2:
            rows = [
                [(edge(w0[::1], y) + 2.2, y) for y in range(-20, 141, 8)],
                [(edge(w1, y) - 1.5, y) for y in range(4, 101, 8)],
                [(edge(e0, y) + 1.4, y) for y in range(-24, 101, 8)],
            ]
            for r in rows:
                for x, y in r:
                    b.box(x - 0.17, y - 0.17, 510.1, x + 0.17, y + 0.17, 514.9, D, top=False)
                if b.lod == 0:
                    for p, q in zip(r, r[1:]):
                        b.beam((*p, 514.98), (*q, 514.98), 0.3, 0.4, D, caps=False)
    with b.part('glass-strips'):
        for s, P in ((-1, w1), (1, e0)):
            wall = [(17.3, 9.6), (14.2, 20.6), (11.3, 32.4), (9.0, 41.4)]
            for (x0, y0), (x1, y1) in zip(wall, wall[1:]):
                p = [
                    (s * (x0 + 0.05), y0, 516.05),
                    (edge(P, max(y0, 9.95)) + s * 0.1, y0, 515.68),
                    (edge(P, y1) + s * 0.1, y1, 515.68),
                    (s * (x1 + 0.05), y1, 516.05),
                ]
                sheet(b, p[::s], 0.06, 'glass-roof')
                if b.lod == 0:
                    n = round((y1 - y0) / 1.45)
                    for i in range(n):
                        t = (i + 0.5) / n
                        m = [tuple(p[j][k] + (p[3 - j][k] - p[j][k]) * t for k in range(3)) for j in (0, 1)]
                        b.beam((*m[0][:2], m[0][2] + 0.1), (*m[1][:2], m[1][2] + 0.1), 0.1, 0.16, 'aluminium')


def high_roof(b):
    with b.part('high-roof'):
        Q = [((-14.9, 44.6), (-1.6, 44.55), (13.3, 44.6)), ((-10.35, 89.6), (-5.6, 90.3), (0.45, 91.1))]
        tops = [[(*w, 518.0), (*m, 518.38), (*e, 518.0)] for w, m, e in Q]
        bot = [[(x, y, z - 0.32) for x, y, z in t] for t in tops]
        (a0, a1, a2), (c0, c1, c2) = tops
        (d0, d1, d2), (f0, f1, f2) = bot
        b.face([a0, a1, c1, c0], Z)
        b.face([a1, a2, c2, c1], Z)
        b.face([d1, d0, f0, f1], 'wood')
        b.face([d2, d1, f1, f2], 'wood')
        b.face([d0, d1, d2, a2, a1, a0], Z)
        b.face([f2, f1, f0, c0, c1, c2], Z)
        b.face([f0, d0, a0, c0], Z)
        b.face([d2, f2, c2, a2], Z)
        if b.lod < 2:
            b.beam((-1.6, 44.7, 518.42), (-5.58, 90.15, 518.42), 0.55, 0.5, Z)
            for i in range(7):
                t = (i + 0.35) / 6.7
                y = 44.6 + 45.5 * t
                x0, x1 = -14.9 + 4.55 * t + 1.0, 13.3 - 12.85 * t - 1.0
                xm = -1.6 - 4 * t
                for x in (x0, x1):
                    b.box(x - 0.12, y - 0.12, 515.45, x + 0.12, y + 0.12, 517.8, D, top=False)
                if b.lod == 0:
                    [b.beam((x, y, 517.45), (xm, y, 517.85), 0.2, 0.4, D) for x in (x0, x1)]
