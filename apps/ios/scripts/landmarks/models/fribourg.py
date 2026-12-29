"""Gare de Fribourg (1928): between the platforms and a square five metres lower a stone arcade with a terrace, behind it the white building with the clock in its gable, to the
left the tower house with its steep hipped roof and dormers, to the right a smaller pavilion; the glass vaults over the square's bus stops; the roof along
the first platform on its wall.

Measured: swissSURFACE3D (roofs, terrace, vaults, platform roof), swissBUILDINGS3D 3.0 (outlines), SWISSIMAGE. Windows and arches after a photo from the square.
Own frame: x along the square, y towards the tracks; x 0 is the middle of the arcade. Heights: square 624, terrace 629.75, platforms 629, eaves 636.4, ridge 640.6,
right pavilion 644.8, tower house 646.05, platform roof 633.8, vaults 628.75.
Not known: the side towards the tracks and the wall under the platform roof beyond the house."""

import math

IGNORE = [
    ([(-85, 5), (-60, 5), (-60, 14.2), (-85, 14.2)], 634.2, 660, 'the round building next door'),
    ([(-3, 9), (4, 9), (4, 13), (-3, 13)], 643, 652, 'a beam of the overhead line'),
]
from kit.build import Opening as O, rect
from kit.station import slab, dial, sbb, rim, hip

W, S, T, Z, G = 'plaster', 'limestone', 'tile', 'zinc', 622.4
EAVE = [(-41.2, -5.05), (-22.6, -5.05), (-19.5, -1.8), (-19.5, 10.06), (-45.3, 10.06), (-45.3, -1.4)]
KICK = [(-40.6, -3.5), (-23.4, -3.5), (-21.7, -1.5), (-21.7, 7.7), (-42.8, 7.7), (-42.8, -1.2)]
TOWER = [
    (-40.9, -4.3),
    (-22.9, -4.3),
    (-20.22, -1.5),
    (-20.22, 14.2),
    (-26.6, 14.2),
    (-26.6, 10.0),
    (-37.3, 10.0),
    (-37.3, 14.3),
    (-44.55, 14.3),
    (-44.55, -1.1),
]
RIGHT = rect(20.75, -0.6, 32.75, 14.0)
YA, YC, YB = 0.4, 7.7, 14.0  # arcade; front and back of the middle building


def build(b):
    arcade(b)
    middle(b)
    tower(b)
    right(b)
    vaults(b)
    platform(b)


def win(b, u, z, w=1.15, h=1.75):
    return O(
        u,
        z,
        w,
        h,
        depth=0.24,
        frame=(0.17, 0.05) if b.lod == 0 else None,
        frame_mat=S,
        sill=(0.08, 0.1, 0.12) if b.lod == 0 else None,
    )


def cornice(b, path, z=636.35, out=0.72, closed=False):
    rim(
        b,
        path,
        b.pick(
            (
                (0, z - 0.75),
                (0.08, z - 0.7),
                (0.08, z - 0.45),
                (out - 0.1, z - 0.2),
                (out, z - 0.12),
                (out, z + 0.08),
                (-0.1, z + 0.1),
            ),
            ((0, z - 0.6), (out, z - 0.12), (out, z + 0.08), (-0.1, z + 0.1)),
            ((0, z - 0.4), (out, z + 0.08)),
        ),
        W,
        closed=closed,
    )


def arcade(b):
    with b.part('arcade'):
        a, c = (-20.35, YA), (20.8, YA)
        q = lambda x: x + 20.35
        ar = lambda x: O(q(x), 624.6, 2.2, 3.75, 'arch', depth=0.45)
        b.wall(
            a,
            c,
            G,
            629.95,
            S,
            [ar(s * (11.6 + 3.3 * k)) for s in (-1, 1) for k in range(3)]
            + [O(q(3.5 * k), 623.7, 2.9, 4.0, depth=0.5, glass='dark') for k in range(-2, 3)],
        )
        b.rings(
            [[(x, YA, 629.95), (x, YA + 0.45, 629.95), (x, YA + 0.45, 629.7)] for x in (20.8, -20.35)], S, closed=False
        )
        b.flat(rect(-20.35, YA + 0.4, 20.8, YC + 0.05), 629.76, 'gravel')
        b.rings(
            [
                [
                    (x, y, z)
                    for y, z in (
                        (1.3, 629.7),
                        (1.3, 630.05),
                        (2.6, 630.75),
                        (4.0, 630.97),
                        (5.4, 630.75),
                        (6.7, 630.05),
                        (6.7, 629.7),
                    )
                ]
                for x in (9.5, -9.5)
            ],
            'glass-roof',
            25,
            cap0=Z,
            cap1=Z,
        )
    with b.part('portal'):
        b.box(-9.9, -4.65, 630.35, 9.9, 0.9, 630.95, S, bottom=True)
        if b.lod < 2:
            b.box(-9.5, -4.25, 629.75, 9.5, 0.6, 630.4, S, bottom=True)
        for k in range(6):
            x = -8.6 + 3.44 * k
            if b.lod < 2:
                b.box(x - 0.24, -4.0, G, x + 0.24, -3.5, 629.8, S)
            if b.lod == 0:
                b.lathe(
                    x,
                    -0.35,
                    [
                        (0.24, 630.9),
                        (0.24, 631.1),
                        (0.1, 631.2),
                        (0.3, 631.5),
                        (0.33, 631.75),
                        (0.12, 631.95),
                        (0.06, 632.1),
                        (0.0, 632.15),
                    ],
                    S,
                    10,
                    45,
                )
        a, c = (-20.35, YA), (20.8, YA)
        sbb(b, a, c, 31.35, 629.05, 0.75, 0.16, box=2.6, order=('SBB', 'CFF', 'FFS'), back=0.05)


def middle(b):
    a, c = (-20.4, YC), (20.8, YC)
    xs = [3.15 * k for k in range(-6, 7)]
    q = lambda x: x + 20.4
    with b.part('middle'):
        b.wall(a, c, 629.6, 635.9, W, [w for x in xs for w in (win(b, q(x), 633.3), win(b, q(x), 630.45, 1.15, 1.4))])
        b.wall(
            (20.8, YB),
            (-26.6, YB),
            G,
            635.9,
            W,
            [
                w
                for x in [3.15 * k for k in range(-8, 7)]
                for w in (win(b, 20.8 - x, 634.1, 1.15, 1.4), O(20.8 - x, 629.1, 1.5, 2.8, depth=0.24, glass='dark'))
            ],
        )
        cornice(b, [(-20.4, YC), (-7.1, YC)])
        cornice(b, [(7.1, YC), (20.8, YC)])
        cornice(b, [(20.8, YB), (-26.6, YB)], out=0.8)
        a, c = (-7.1, YC - 0.12), (7.1, YC - 0.12)
        b.wall(a, c, 635.2, 636.45, W, gable=[(7.1, 639.15)])  # the gable with the clock
        for s in (-1, 1):
            top = lambda x: 639.62 - 0.415 * abs(x)
            P = [
                [
                    (s * x, y, top(x) + d)
                    for y, d in ((YC - 0.95, 0.0), (YC - 0.95, -0.22), (YC - 0.1, -0.5), (YC - 0.1, 0.0))
                ]
                for x in (0, 7.75)
            ]
            b.rings(P if s > 0 else P[::-1], S, cap0=S, cap1=S)
        dial(b, a, c, 7.1, 637.55, 0.72, 0.16, 0.05, (10, 9), S)
        if b.lod == 0:  # its carved frame
            for s in (-1, 1):
                slab(
                    b,
                    a,
                    c,
                    [
                        (7.1 + s * x, z)
                        for x, z in (
                            (0.8, 636.7),
                            (2.3, 636.7),
                            (2.0, 637.1),
                            (1.45, 637.45),
                            (1.2, 638.1),
                            (0.75, 638.25),
                        )
                    ],
                    0.0,
                    0.1,
                    S,
                    back=False,
                )
            b.block(a, c, 7.1 - 2.4, 7.1 + 2.4, 636.55, 636.7, 0.2, S)
    with b.part('middle-roof'):
        hip(b, [(-27.35, YC - 0.75, 24, 14.8, 636.42), (-23.4, 10.75, 26, 10.8, 640.62)], T)
        for s in (-1, 1):
            p = [(0, YC - 0.12, 639.6), (s * 7.75, YC - 0.12, 636.38), (s * 7.75, YC - 0.1, 636.38), (0, 10.0, 639.6)]
            b.face(p[::s], T)
        if b.lod < 2:
            b.box(-17.6, 10.8, 638.0, -16.0, 11.45, 641.55, W)


def small_dormer(b, x, y, z, face, w=1.15, h=1.0, d=1.7):
    if b.lod == 2:
        return
    b.dormer(x, y, face, z, w, h, d, W, T, 'gable') if b.lod == 0 else b.hull(
        turned(
            x,
            y,
            face,
            [
                (-w / 2 - 0.15, 0, z),
                (w / 2 + 0.15, 0, z),
                (-w / 2 - 0.15, 0, z + h),
                (w / 2 + 0.15, 0, z + h),
                (0, 0, z + h + 0.55),
                (0, -d, z + h + 0.55),
                (-w / 2, -d, z + h),
                (w / 2, -d, z + h),
            ],
        ),
        T,
    )


def turned(x, y, face, P):
    """Points of a dormer (across, out, z) at a place, looking to 0 = +y, 180 = −y, 270 = −x, 90 = +x."""
    t = math.radians(-face)
    return [(x + u * math.cos(t) - o * math.sin(t), y + u * math.sin(t) + o * math.cos(t), z) for u, o, z in P]


def tower(b):
    with b.part('tower'):
        for i, (a, c) in enumerate(zip(TOWER, TOWER[1:] + TOWER[:1])):
            l = math.dist(a, c)
            n = {0: 5, 1: 1, 2: 5, 8: 4, 9: 1}.get(i, 1 if l < 5 else 3)
            us = [l * (k + 0.5) / n for k in range(n)]
            us = us if i != 2 else [2.0, 5.2, 8.0]
            ops = [w for u in us for w in (win(b, u, 633.3), win(b, u, 630.0, 1.15, 1.85))] + (
                [O(u, 624.3, 1.9, 3.5, 'arch', depth=0.4) for u in us] if i in (0, 1, 8, 9) else []
            )
            b.wall(a, c, 628.2, 636.42 if i in (4, 5, 6) else 635.9, W, [o for o in ops if o.z > 628.2])
            b.wall(a, c, G, 628.2, S, [o for o in ops if o.z < 628.2])
            if b.lod < 2 and i in (0, 1, 8, 9):
                b.block(a, c, 0, l, 628.1, 628.45, 0.1, S)
        cornice(b, TOWER[7:] + TOWER[:5])
    with b.part('tower-roof'):
        a, c = (-36.8, 2.38, 646.05), (-27.3, 2.38, 646.05)
        b.rings(
            [[(*p, 636.43) for p in EAVE], [(*p, 638.4) for p in KICK], [a, c, c, c, a, a]]
            if b.lod < 2
            else [[(*p, 636.43) for p in EAVE], [a, c, c, c, a, a]],
            T,
            5,
        )
        hip(b, [(-45.3, 4.0, -36.6, 15.0, 636.44), (-40.95, 6.4, -40.9, 11.1, 640.75)], T)
        b.flat(rect(-37.3, 9.95, -26.6, 14.9), 633.32, 'gravel')
        for x in (-38.4, -35.15, -31.9, -28.65, -25.4):
            small_dormer(b, x, -4.05, 637.45, 180)
        small_dormer(b, -21.9, -2.6, 637.35, 136)
        small_dormer(b, -42.6, -2.55, 637.35, 222)
        small_dormer(b, -20.9, 3.2, 637.3, 90)
        if b.lod < 2:
            b.box(-30.6, 2.9, 643.0, -29.8, 3.6, 647.1, W)
            b.box(-25.7, 11.1, 637.0, -25.0, 11.8, 641.4, W)
        if b.lod == 0:
            for x in (-36.8, -27.3):
                b.lathe(x, 2.38, [(0.16, 645.9), (0.08, 646.2), (0.02, 646.5)], Z, 6, 50)


def right(b):
    with b.part('right'):
        for i, (a, c) in enumerate(zip(RIGHT, RIGHT[1:] + RIGHT[:1])):
            l = math.dist(a, c)
            n = {0: 3, 1: 4, 2: 3, 3: 4}[i]
            us = [l * (k + 0.5) / n for k in range(n)]
            b.wall(a, c, 628.7, 635.9, W, [w for u in us for w in (win(b, u, 633.3), win(b, u, 630.2, 1.15, 1.75))])
            b.wall(a, c, G, 628.7, S, [O(u, 624.5, 2.0, 3.45, 'arch', depth=0.45) for u in us] if i < 2 else [])
            if b.lod < 2 and i < 2:
                b.block(a, c, 0, l, 628.6, 628.95, 0.1, S)
        cornice(b, RIGHT, closed=True)
    with b.part('right-roof'):
        hip(b, [(20.0, -1.35, 33.5, 14.75, 636.43), (26.68, 5.4, 26.72, 7.9, 644.76)], T)
        for x in (24.6, 28.9):
            small_dormer(b, x, -0.35, 637.25, 180)
        for y in (2.3, 5.3, 8.3, 11.3):
            small_dormer(b, 32.5, y, 637.25, 90)
        small_dormer(b, 21.0, 3.2, 637.25, 270)
        if b.lod == 0:
            b.lathe(26.7, 6.6, [(0.5, 643.6), (0.5, 644.8), (0.1, 645.1), (0.02, 645.4)], Z, 8, 50)


def vaults(b):
    """The seven glass vaults over the bus stops."""
    with b.part('vaults'):
        r = 1.86
        end = (-15.6, -18.4, -19.6, -21.6, -23.4, -24.8, -17.2)
        n = b.pick(10, 6, 3)
        for k, y1 in enumerate(end):
            x = -7.8 + 3.76 * k
            y0 = -5.2 if k < 6 else -9.6
            arc = [(x + r * math.cos(math.pi * i / n), 626.88 + r * math.sin(math.pi * i / n)) for i in range(n + 1)]
            P = [
                [(u, y, z) for u, z in arc]
                + [
                    (u, y, z)
                    for u, z in [
                        (x + (r - 0.07) * math.cos(math.pi * i / n), 626.88 + (r - 0.07) * math.sin(math.pi * i / n))
                        for i in range(n, -1, -1)
                    ]
                ]
                for y in (y0, y1)
            ]
            b.rings(
                P if b.lod < 2 else [[(u, y, z) for u, z in arc] for y in (y0, y1)],
                'glass-roof',
                30,
                cap0='glass-roof',
                cap1='glass-roof',
            )
        if b.lod < 2:
            for k in range(8):
                x = -9.68 + 3.76 * k
                y1 = end[min(k, 6)] if k in (0, 7) else min(end[k - 1], end[min(k, 6)])
                y0 = -5.2 if k < 7 else -9.6
                b.box(x - 0.1, y1, 626.55, x + 0.1, y0, 626.9, 'steel', bottom=True)
                [
                    b.box(x - 0.11, y - 0.11, G + 0.4, x + 0.11, y + 0.11, 626.6, 'steel')
                    for y in (
                        [y0 - 0.6 + (y1 - y0 + 1.2) * i / 2 for i in range(3)] if b.lod == 0 else [y0 - 0.6, y1 + 0.6]
                    )
                ]


def platform(b):
    with b.part('platform-roof'):
        sec = [(12.3, 633.12), (18.95, 633.12), (18.95, 633.42), (16.0, 633.78), (12.3, 633.46)]
        b.rings([[(x, y, z) for y, z in sec] for x in (-79.9, 74.2)], 'copper-brown', cap0=Z, cap1=Z)
        for i in range(0, 16, b.pick(1, 2, 5)):
            x = -77 + 10 * i
            b.box(x - 0.16, 15.8, 628.3, x + 0.16, 16.12, 633.2, 'steel')
        if b.lod < 2:
            b.box(28.0, 14.8, 633.3, 31.5, 18.0, 634.55, Z)
    with b.part('platform-wall'):
        for x0, x1 in ((-79.9, -44.5), (32.7, 111.5)):
            b.box(x0, 13.35, G - 0.6, x1, 13.65, 629.9, 'concrete')
        b.box(32.7, 13.6, 627.6, 111.5, 18.6, 628.72, 'concrete')
