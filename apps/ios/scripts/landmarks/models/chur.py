"""Bahnhof Chur: the glass vault over the post buses, which stand on a deck above the tracks (Brosi, Obrist and Partners with Peter Rice, 1992): six pairs of
steel arches that lean apart, each held by a tie and a fan of rods; the old station of 1878 with its pediment and arched windows; the new station beside it,
two storeys under two far-reaching roofs, and the roof over the escalators on the square.

Measured: swissSURFACE3D (the vault: a circle of 41 m, its bowed western edge; the deck, the roofs of the escalators, all roofs and eaves of the houses),
swissBUILDINGS3D 3.0 (outlines), SWISSIMAGE. Windows after photos of the square; the number of the arches after the brackets in the picture from above.
Own frame: x along the tracks towards Zürich, y away from the town; the fronts to the square look to −y. Heights: square 584.9, deck 592.65, crown of the vault 607.45,
eaves of the vault 598, old station 594.1 / 597.5, new station 590.1 and 594.3.
Not known: the house with the tiled mansard roof at the end of the old station (windows assumed), the sides towards the tracks."""

import math
from kit.build import Opening as O, rect
from kit.station import slab, dial, sbb, rim, hip

W, S, M, G = 'plaster', 'limestone', 'white-metal', 584.2
R, ZC, E = 39.76, 567.67, 26.1  # the vault's circle, half its width
ARCHES = [-39 + 15.2 * i for i in range(6)]


def build(b):
    with b.at(0, 0.47, turn=-0.577):
        vault(b)  # the hall and the new station stand a little askew to the old one
    deck(b)
    old(b)
    entrance(b)
    with b.at(175, -43, turn=-0.6), b.at(-175, 43):
        new(b)


# -- the glass vault


def z(y, r=R):
    return ZC + math.sqrt(r * r - y * y)


def west(y):
    return -46.7 + 3.7 * (y / E) ** 2


def vault(b):
    with b.part('vault'):
        n = b.pick(24, 12, 6)
        ys = [-E + 2 * E * i / n for i in range(n + 1)]
        b.rings(
            [
                [(x(y), y, z(y)) for y in ys] + [(x(y), y, z(y) - 0.12) for y in ys[::-1]]
                for x in (lambda y: 44.7, west)
            ],
            'glass-roof',
            30,
            cap0=M,
            cap1=M,
        )
    with b.part('vault-frame'):
        for y in (-E, E):
            b.beam((west(y) + 0.05, y, 597.72), (44.65, y, 597.72), 0.3, 0.4, M)
        if b.lod < 2:
            for i in range(1, b.pick(17, 7)):
                y = -E + 2 * E * i / b.pick(17, 7)
                b.beam((west(y) - 0.05, y, z(y) - 0.02), (44.75, y, z(y) - 0.02), 0.16, 0.3, M)
        k = b.pick(16, 8, 4)
        for x in ARCHES:
            for s in (-1, 1):
                p = [
                    (x + s * 5 * (1 - v * v), v * (E - 0.3), z(v * (E - 0.3)) - 0.6)
                    for v in [-1 + 2 * i / k for i in range(k + 1)]
                ]
                if b.lod < 2:
                    b.tube(p, 0.17, M, n=6)
                if b.lod == 0:
                    for i in (2, 5, 8, 11, 14):
                        b.beam((x, 0, 599.3), p[i], 0.05, 0.05, M, caps=False)
            if b.lod < 2:
                b.tube([(x, -E + 0.3, 597.3), (x, 0, 599.3), (x, E - 0.3, 597.3)], 0.08, M, n=6)
            if b.lod == 0:
                b.ball(x, 0, 599.3, 0.28, M)
            for y in (-E + 0.3, E - 0.3) if b.lod < 2 or x in ARCHES[::2] else ():
                b.beam((x, y, G), (x, y, 597.6), 0.4, 0.4, M, up=(0, 1, 0), caps=False)
            for y in (-E, E) if b.lod < 2 else ():  # the frames over their feet
                for s in (-1, 1):
                    b.beam((x + s * 3.1, y, 597.8), (x + s * 0.05, y, 601.95), 0.22, 0.22, M, up=(0, 1, 0), caps=False)
                b.lod or b.beam((x - 1.6, y, 599.8), (x + 1.6, y, 599.8), 0.14, 0.14, M, caps=False)
        if b.lod < 2:  # the ladder that runs along the vault for cleaning
            k = b.pick(20, 10)
            r = R + 1.2
            p = [-E + 2 * E * i / k for i in range(k + 1)]
            for x in (-39.0, -35.8):
                b.tube([(x, y, z(y, r)) for y in p], 0.09, M, n=4)
            b.rings(
                [
                    [(x, y, z(y, r) + 0.05) for y in p] + [(x, y, z(y, r) - 0.03) for y in p[::-1]]
                    for x in (-36.6, -38.2)
                ],
                M,
                30,
                cap0=M,
                cap1=M,
            )
            for y in p[:: b.pick(2, 5)]:
                b.beam((-39.05, y, z(y, r)), (-35.75, y, z(y, r)), 0.1, 0.1, M, caps=False)
                if b.lod == 0:
                    for x in (-39.0, -35.8):
                        b.beam((x, y, z(y) - 0.05), (x, y, z(y, r)), 0.08, 0.08, M, caps=False)


# -- the deck of the post buses, the escalators down to the platforms


def deck(b):
    escalators(b)
    with b.part('deck'):
        d = [(-46.3, -25.2), (28, -25.9), (28, 25.9), (-43.8, 26.5), (-44.4, 0)]
        b.prism(d, 591.45, 592.65, 'concrete', top='paving', bottom='concrete')
        if b.lod == 2:
            return
        b.box(27.8, -26, 592.6, 28.05, -10.2, 593.7, 'concrete')
        b.box(27.8, -3.9, 592.6, 28.05, 6.9, 593.7, 'concrete')
        b.box(27.8, 12.2, 592.6, 28.05, 22.8, 593.7, 'concrete')
        for x in ARCHES[1:5]:
            for y in (-13, -1.5, 13):
                b.lathe(x, y, [(0.35, G), (0.35, 591.5)], 'concrete', b.pick(12, 6))


def escalators(b):
    with b.part('escalators'):
        for y0, y1 in ((-9.8, -4.4), (7.3, 11.8), (23.2, 25.6))[: b.pick(3, 3, 2)]:
            t = [(26.6, 596.05), (33.2, 596.05), (44.4, 590.0)]
            sec = lambda y, a, c: [(x, y, v + a) for x, v in t] + [(x, y, v + c) for x, v in t[::-1]]
            b.rings([sec(y, 0, -0.25 if b.lod < 2 else -3.5) for y in (y0, y1)], 'zinc', 0, cap0='zinc', cap1='zinc')
            if b.lod == 2:
                continue
            b.rings(
                [sec(y, -0.25, -3.0) for y in (y0 + 0.35, y1 - 0.35)],
                'glass-wall',
                0,
                cap0='glass-wall',
                cap1='glass-wall',
            )
            b.rings([sec(y, -3.0, -3.55) for y in (y0 + 0.2, y1 - 0.2)], 'steel', 0, cap0='steel', cap1='steel')


# -- the old station


def arch(b, u, w=1.45, z0=585.6, h=3.25):
    return O(u, z0, w, h, 'arch', depth=0.3, frame=(0.22, 0.06) if b.lod == 0 else None, frame_mat=S)


def door(b, u, w=1.6, top=589.15):
    return O(u, 584.75, w, top - 584.75, 'arch', depth=0.45, frame=(0.25, 0.08) if b.lod == 0 else None, frame_mat=S)


def sash(b, u, z0=591.15, h=2.05, w=1.0):
    return O(
        u,
        z0,
        w,
        h,
        depth=0.25,
        frame=(0.17, 0.06) if b.lod == 0 else None,
        frame_mat=S,
        sill=(0.12, 0.12, 0.12) if b.lod == 0 else None,
        head=(0.14, 0.18, 0.2) if b.lod == 0 else None,
    )


def row(l, step):
    n = max(1, round(l / step))
    return [l * (i + 0.5) / n for i in range(n)]


CX = 89.35  # the middle of the pediment


def old(b):
    with b.part('old-middle'):
        x0, x1, f, p, k = 80.5, 98.15, -48.35, -48.7, -34.35
        g0, g1 = CX - 5.0, CX + 5.0
        three = [5.0 + 3.2 * i for i in (-1, 0, 1)]
        for a, c in (((x0, f), (g0, f)), ((g1, f), (x1, f))):
            m = (c[0] - a[0]) / 2
            b.wall(a, c, G, 593.9, W, [arch(b, m), sash(b, m)])
        b.wall((g0, p), (g1, p), G, 594.0, W, [q for u in three for q in (door(b, u), sash(b, u))])
        for x, s in ((g0, 1), (g1, -1)):
            q = [(x, f + 0.1, G), (x, p, G), (x, p, 594.0), (x, f + 0.1, 594.0)]
            b.face(q if s > 0 else q[::-1], W)
        b.wall((x1, k), (x0, k), G, 594.0, W, [q for u in row(x1 - x0, 3.4) for q in (arch(b, u), sash(b, u))])
        for a, c in (((x1, f), (x1, k)), ((x0, k), (x0, f))):
            b.wall(a, c, G, 593.9, W, [sash(b, u, 593.0 - 1.75, 1.75) for u in row(k - f, 3.4)] if a[0] == x1 else [])
        if b.lod < 2:
            for a, c in (((g0, p), (g1, p)),):
                for u in (three[0] - 1.6, three[0] + 1.6, three[1] + 1.6, three[2] + 1.6):
                    b.block(a, c, u - 0.3, u + 0.3, G, 589.55, 0.16, S)
                b.block(a, c, 0, 10.0, 589.55, 589.95, 0.24, S)
                b.block(a, c, 0, 10.0, 590.55, 590.8, 0.16, S)
            for a, c in (((x0, f), (g0, f)), ((g1, f), (x1, f))):
                b.block(a, c, 0, c[0] - a[0], 590.55, 590.8, 0.12, S)
        ring = [(g0, f), (x0, f), (x0, k), (x1, k), (x1, f), (g1, f)][::-1]
        rim(
            b,
            [(g1, f), (x1, f), (x1, k), (x0, k), (x0, f), (g0, f)],
            b.pick(
                ((0, 593.5), (0.12, 593.55), (0.12, 593.8), (0.5, 593.95), (0.58, 594.0), (0.6, 594.2)),
                ((0, 593.6), (0.5, 593.95), (0.6, 594.2)),
                ((0, 593.8), (0.6, 594.2)),
            ),
            S,
        )
        a, c = (g0, p), (g1, p)
        tri = [(-0.55, 594.3), (10.55, 594.3), (5.0, 595.75)]
        b.face([(g0 + u, p, v) for u, v in ((0, 594.0), (10, 594.0), (10, 594.4), (5, 595.7), (0, 594.4))], W)
        b.box(g0 - 0.55, p - 0.6, 593.95, g1 + 0.55, p + 0.4, 594.28, S, bottom=True)
        for s in (-1, 1):  # the slopes of the pediment
            b.hull(
                [
                    (CX + s * u, y, v)
                    for y in (p - 0.65, p + 0.3)
                    for u, v in ((0, 595.95), (0, 595.6), (5.65, 594.5), (5.65, 594.25))
                ],
                S,
            )
        if b.lod < 2:
            dial(b, a, c, 5.0, 594.95, 0.4, 0.08, 0.0, (10, 9))
        if b.lod == 0:  # palmettes on its corners
            for x, v, h in ((CX, 595.85, 1.1), (g0 - 0.2, 594.5, 0.85), (g1 + 0.2, 594.5, 0.85)):
                b.box(x - 0.4, p - 0.55, v - 0.1, x + 0.4, p - 0.15, v + 0.15, S)
                slab(
                    b,
                    a,
                    c,
                    [
                        (
                            x - g0 + 0.42 * h * math.sin(t) * (1 - 0.25 * math.cos(t)),
                            v + 0.15 + h * 0.42 * (1 - math.cos(t)),
                        )
                        for t in [math.tau * i / 12 for i in range(12)][::-1]
                    ],
                    0.25,
                    0.45,
                    S,
                )
    with b.part('old-middle-roof'):
        hip(b, [(x0 - 0.6, f - 0.6, x1 + 0.6, k + 0.6, 594.2), (85.0, -41.45, 94.5, -41.4, 597.5)], 'slate')
        b.hull(
            [(CX + s * 5.6, y, v) for s in (-1, 1) for y, v in ((p - 0.1, 594.45), (p - 0.1, 594.3), (-47.5, 594.4))]
            + [(CX, p - 0.1, 595.93), (CX, -45.2, 595.95)],
            'slate',
        )
        b.box(85.4, -39.5, 594.5, 93.2, -34.3, 596.25, W, top='gravel')
        if b.lod == 0:
            b.box(94.6, -38.6, 595.0, 96.0, -35.9, 596.15, 'zinc')

    def low(name, wall, eaves, roof, pitch):  # a wing: walls round it, a roof on its walls' outline
        with b.part(name):
            for a, c in zip(wall, wall[1:] + wall[:1]):
                l = math.dist(a, c)
                if a[0] == c[0] and l > 3:
                    b.wall(a, c, G, 590.45, W, [arch(b, u) for u in row(l, 3.4)] if a[0] < 80 and a[1] > c[1] else [])
                    continue
                front = a[0] < c[0]
                b.wall(a, c, G, 590.45, W, [arch(b, u) for u in row(l, 3.1)] if l > 2 else [])
            rim(
                b,
                eaves,
                b.pick(
                    ((0, 590.0), (0.1, 590.05), (0.1, 590.25), (0.45, 590.4), (0.55, 590.45), (0.55, 590.6)),
                    ((0, 590.1), (0.5, 590.4), (0.55, 590.6)),
                    ((0, 590.3), (0.55, 590.6)),
                ),
                S,
            )
        with b.part(name + '-roof'):
            b.roof(roof, 590.6, pitch, 'slate')

    low(
        'west-wing',
        [(67.8, -49.4), (76.7, -49.4), (76.7, -48.35), (80.6, -48.35), (80.6, -34.5), (67.8, -34.5)],
        [(80.6, -34.5), (67.8, -34.5), (67.8, -49.4), (76.7, -49.4), (76.7, -48.35), (80.6, -48.35)],
        [(67.25, -49.95), (77.25, -49.95), (77.25, -48.9), (80.6, -48.9), (80.6, -33.95), (67.25, -33.95)],
        [24, 26, 18.5, 90, 18.5, 26],
    )
    low(
        'east-wing',
        [
            (98.1, -48.35),
            (102.0, -48.35),
            (102.0, -49.85),
            (110.8, -49.85),
            (110.8, -48.35),
            (128.4, -48.35),
            (128.4, -34.7),
            (98.1, -34.7),
        ],
        [(98.1, -48.35), (102.0, -48.35), (102.0, -49.85), (110.8, -49.85), (110.8, -48.35), (128.4, -48.35)],
        [
            (98.1, -48.9),
            (101.45, -48.9),
            (101.45, -50.4),
            (111.35, -50.4),
            (111.35, -48.9),
            (128.4, -48.9),
            (128.4, -41.35),
            (98.1, -41.35),
        ],
        [18, 24, 25, 24, 18, 90, 90, 90],
    )
    with b.part('east-wing-roof'):
        b.box(98.2, -41.4, 590.3, 128.4, -34.6, 592.78, W, top='gravel')
        for i in range(5):
            x = 104.0 + 5.3 * i
            b.lod < 2 and b.box(x - 1.3, -43.9, 591.5, x + 1.3, -41.9, 593.45, 'zinc')
        b.lod < 2 and b.box(123.7, -40.8, 592.7, 126.1, -36.9, 594.05, 'zinc')
    with b.part('flat-wing'):
        a, c = (45.6, -47.0), (67.9, -47.0)
        b.wall(a, c, G, 590.85, W, [arch(b, u) for u in row(22.3, 3.1)])
        b.wall((67.9, -34.45), (45.6, -34.45), G, 590.85, W, [arch(b, u) for u in row(22.3, 3.4)])
        b.flat([(45.6, -47.0), (67.9, -47.0), (67.9, -34.45), (45.6, -34.45)], 590.85, 'gravel')
        if b.lod < 2:
            b.block(a, c, 0, 22.3, 590.55, 590.84, 0.18, S)
        b.box(48.2, -41.0, 590.8, 56.2, -36.1, 592.2, 'zinc', top=False)
        b.hull(
            [(x, y, 592.2) for x in (48.1, 56.3) for y in (-41.1, -36.0)]
            + [(50.9, -38.55, 593.1), (53.5, -38.55, 593.1)],
            'glass-roof',
        )
        if b.lod == 0:
            for x in (61, 64.6):
                b.box(x - 0.6, -37.3, 590.8, x + 0.6, -36.1, 591.6, 'zinc')
    with b.part('mansard-house'):
        r = rect(31.35, -48.15, 45.5, -33.8)
        for a, c in zip(r, r[1:] + r[:1]):
            u = row(math.dist(a, c), 2.9)
            side = a[0] == c[0]
            b.wall(
                a,
                c,
                G,
                593.3,
                W,
                [
                    q
                    for v in u
                    for q in ([] if side and a[0] > 40 else [sash(b, v, 586.0, 2.1, 1.1)])
                    + (
                        []
                        if side and a[0] > 40 and v > 40
                        else [
                            sash(b, v, 591.2 if side and a[0] > 40 else 590.0, 1.6 if side and a[0] > 40 else 1.8, 1.0)
                        ]
                    )
                ],
            )
            if b.lod < 2:
                b.block(a, c, 0, math.dist(a, c), 589.1, 589.35, 0.08, S)
        rim(
            b,
            r,
            b.pick(
                ((0, 592.8), (0.12, 592.85), (0.12, 593.05), (0.5, 593.2), (0.6, 593.4)),
                ((0, 592.9), (0.5, 593.2), (0.6, 593.4)),
                ((0, 593.0), (0.6, 593.4)),
            ),
            S,
            closed=True,
        )
        hip(b, [(30.75, -48.75, 46.1, -33.2, 593.4), (33.7, -46.0, 42.9, -35.5, 595.7)], 'tile')
        b.box(33.7, -46.0, 595.5, 42.9, -35.5, 595.88, 'tile', top='gravel')


# -- the new station


def new(b):
    x0, x1, f, k = 129.8, 220.2, -48.3, -35.6
    n = 30
    l = x1 - x0
    m = l / n
    ups = [O(m * (i + 0.5), 590.65, 2.35, 1.85, depth=0.25) for i in range(n)]
    downs = [O(m * (i + 0.5), 585.05, 2.45, 3.4, depth=0.35) for i in range(n)]
    if b.lod:
        ups, downs = [
            [O(l * (i + 0.5) / q, z0, l / q - 0.7, h, depth=0.3) for i in range(q)]
            for q in [b.pick(0, 10, 1)]
            for z0, h in ((590.65, 1.85), (585.05, 3.4))
        ]
    with b.part('new-station'):
        for a, c in (((x0, f), (x1, f)), ((x1, k), (x0, k))):
            b.wall(a, c, G, 593.8, 'concrete', ups + downs)
        for a, c in (((x1, f), (x1, k)), ((x0, k), (x0, f))):
            b.wall(
                a,
                c,
                G,
                593.8,
                'concrete',
                [O(u, v, 2.4, h, depth=0.25) for u in row(k - f, 3.2) for v, h in ((590.65, 1.85), (585.05, 3.4))]
                if a[0] == x1 and b.lod < 2
                else [],
            )
    with b.part('new-roofs'):  # the two roofs, thin at the edge

        def plate(r, edge, under, top, q, mat):
            o = rect(*r)
            i = rect(*q)
            b.rings([[(*p, v) for p in ring] for ring, v in ((i, under), (o, edge), (o, top))], W, 0, cap0=W, cap1=mat)

        plate((127.25, -52.8, 222.45, -33.5), 593.95, 593.6, 594.32, (128.9, -51.1, 220.9, -35.1), 'gravel')
        plate((127.25, -54.35, 222.9, f + 0.2), 589.75, 589.4, 590.12, (128.9, -52.7, 221.4, f + 0.1), 'concrete')
        b.box(129.6, -49.9, 594.3, 220.4, -35.4, 594.85, W, top='gravel')
        if b.lod < 2:
            for y0, y1, x in ((-42.0, -36.6, 206.5), (-49.0, -43.2, 214.0)):
                b.box(141.0, y0, 594.8, x, y1, 594.98, 'glass')
            b.box(135.0, -45.6, 594.8, 136.6, -39.2, 595.6, 'zinc')
    with b.part('letters'):  # where the names stand on the edge of the roof
        if b.lod < 2:
            for u0, u1 in ((139.0, 143.0), (150.5, 157.0), (167.3, 173.8), (182.0, 185.3)):
                b.box(u0, -52.0, 594.3, u1, -51.85, 595.05, 'red')
        if b.lod == 0:
            sbb(b, (127.25, -52.35), (222.45, -52.35), 35.0, 595.3, 0.8, 0.12, foot=594.3)


# -- the roof over the escalators to the underpass


def entrance(b):
    o = [(152.95, -88.85), (170.35, -88.7), (167.55, -75.75), (155.25, -75.6)]
    at = lambda u, v: tuple(
        (1 - v) * ((1 - u) * o[0][i] + u * o[1][i]) + v * ((1 - u) * o[3][i] + u * o[2][i]) for i in (0, 1)
    )
    with b.part('entrance'):
        i = [at(0.12, 0.12), at(0.88, 0.12), at(0.88, 0.88), at(0.12, 0.88)]
        b.rings(
            [[(*p, v) for p in q] for q, v in ((i, 590.15), (o, 590.45), (o, 590.78))], W, 0, cap0=W, cap1='concrete'
        )
        for v in b.pick((0.2, 0.38, 0.58, 0.8), (0.2, 0.8), (0.2, 0.8)):
            for u in (0.17, 0.83):
                x, y = at(u, v)
                b.beam((x, y, G), (x, y, 590.2), 0.38, 0.38, 'steel', up=(0, 1, 0), caps=False)
            if b.lod < 2:
                b.beam((*at(0.17, v), 589.95), (*at(0.83, v), 589.95), 0.3, 0.45, 'steel')
        if b.lod < 2:
            for u in (0.17, 0.83):
                b.beam((*at(u, 0.12), 588.65), (*at(u, 0.88), 588.65), 0.5, 0.4, 'steel')
            for p, q in (
                (at(0.17, 0.2), at(0.17, 0.8)),
                (at(0.17, 0.8), at(0.83, 0.8)),
                (at(0.83, 0.8), at(0.83, 0.2)),
            ):
                b.beam((*p, 585.05), (*q, 585.05), 0.25, 0.7, 'concrete')
                b.rail([p, q], 585.4, 0.75, 'steel', step=0.5)
