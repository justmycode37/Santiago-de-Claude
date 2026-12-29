"""Bahnhof Interlaken Ost: a middle house with a loggia under its hipped roof on both sides and an arcade of five arches to the square, two long low wings
with mansard roofs and three dormers a side, roofs over the platform, a covered way in the east.

Measured: swissSURFACE3D (roofs, dormers, eaves, platform roofs), swissBUILDINGS3D 3.0 (walls), SWISSIMAGE.
After photos on Wikimedia Commons: openings, loggias, arcade, clock (Bahnhof Interlaken Ost by several authors, CC BY-SA).
Not known: the ground floor towards the tracks (windows in the rhythm of the front), the posts under the eastern roof. Left out: the aerial mast on the roof, the glass way in the east."""

import math
from kit.build import Opening as O, rect
from kit.station import dial, hip, rim

W, S, T, Z, D, B = 'plaster', 'limestone', 'tile', 'zinc', 'steel', 'white-metal'
G = 566.6
X, F, K = 26.62, -6.2, 4.15  # walls of the wings: ±X, front, back
IGNORE = [
    ([(-40, 11.1), (60, 11.1), (60, 60), (-40, 60)], 500, 700, 'the platforms and their roofs'),
    ([(-60, -60), (60, -60), (60, -7.85), (-60, -7.85)], 500, 700, 'shelters, signs, cars'),
    ([(27.7, -60), (60, -60), (60, 0.75), (27.7, 0.75)], 500, 700, 'glass way in the east'),
    ([(40.95, 0), (60, 0), (60, 12), (40.95, 12)], 500, 700, 'the kiosk next door'),
    ([(-11.5, 2.2), (-9.8, 2.2), (-9.8, 4), (-11.5, 4)], 573, 700, 'aerial mast'),
]


def build(b):
    walls(b)
    arcade(b)
    wing_roofs(b)
    dormers(b)
    middle(b)
    middle_roof(b)
    platform(b)
    west(b)
    east(b)


def win(b, u, z, w, h, bars=(2, 3), shape='rect', depth=0.22, glass='glass'):
    return O(
        u,
        z,
        w,
        h,
        shape,
        depth=depth,
        glass=glass,
        bars=bars if b.lod == 0 else None,
        frame=(0.2, 0.04) if b.lod == 0 else None,
        frame_mat=S,
    )


def pair(b, u, z=568.25, h=1.8):
    return [win(b, u - 0.6, z, 0.9, h), win(b, u + 0.6, z, 0.9, h)] if b.lod == 0 else [O(u, z, 2.1, h, depth=0.22)]


def shut(b, a, c, u, z, w, h):
    if b.lod == 0:
        for s in (-1, 1):
            m = u + s * (w / 2 + 0.29)
            b.block(a, c, m - 0.24, m + 0.24, z - 0.02, z + h + 0.02, 0.06, 'red')
    return O(u, z, w, h, depth=0.2, bars=(2, 3) if b.lod == 0 else None)


def walls(b):
    with b.part('walls'):
        a, c = (-X, F), (-8.7, F)
        u = lambda x: x + X
        b.wall(
            a,
            c,
            G,
            571.2,
            W,
            [q for x in (-22.6, -18.7, -15.1) for q in pair(b, u(x))]
            + [
                O(u(-11.3), G, 1.3, 3.45, depth=0.25, bars=(2, 4) if b.lod == 0 else None, foot=True),
                win(b, u(-9.45), 568.4, 0.8, 1.55, (2, 2)),
            ],
        )
        a, c = (8.7, F), (X, F)
        u = lambda x: x - 8.7
        b.wall(
            a,
            c,
            G,
            571.2,
            W,
            (
                [win(b, u(10.6 + 1.1 * i), 568.25, 0.9, 1.8) for i in (-1, 0, 1)]
                if b.lod == 0
                else [O(u(10.6), 568.25, 3.1, 1.8, depth=0.22)]
            )
            + [O(u(15.1), G, 1.3, 3.45, depth=0.25, bars=(2, 4) if b.lod == 0 else None, foot=True)]
            + [q for x in (18.7, 22.6) for q in pair(b, u(x))],
        )
        b.wall((X, F), (X, K), G, 571.2, W, [q for u in (2.6, 7.6) for q in pair(b, u)])
        b.wall(
            (-X, K),
            (-X, F),
            G,
            571.2,
            W,
            [O(2.3, 568.0, 1.5, 2.1, depth=0.12, glass='dark'), win(b, 4.6, 568.4, 0.9, 1.6)],
        )
        b.wall(
            (X, K),
            (5.4, K),
            G,
            571.3,
            W,
            [q for x in (22.6, 18.7, 14.8, 10.9) for q in pair(b, X - x)]
            + [O(X - 7.4, G, 1.3, 3.4, depth=0.25, bars=(2, 4) if b.lod == 0 else None, foot=True)],
        )
        b.wall(
            (-5.4, K),
            (-X, K),
            G,
            571.3,
            W,
            [q for x in (-10.9, -14.8, -18.7, -22.6) for q in pair(b, -5.4 - x)]
            + [O(2.0, G, 1.3, 3.4, depth=0.25, bars=(2, 4) if b.lod == 0 else None, foot=True)],
        )
        b.wall((5.4, K), (5.4, 5.8), G, 571.38, W)
        b.wall((-5.4, 5.8), (-5.4, K), G, 571.38, W)
        b.wall(
            (5.4, 5.8),
            (-5.4, 5.8),
            G,
            571.38,
            W,
            [O(v, G, 1.6, 3.5, depth=0.3, bars=(2, 4) if b.lod == 0 else None, foot=True) for v in (3.6, 7.2)]
            + [win(b, v, 568.2, 0.9, 1.8) for v in (1.4, 9.4)],
        )


def arcade(b):
    with b.part('arcade'):
        a, c = (-8.7, -7.07), (8.7, -7.07)
        u = lambda x: x + 8.7
        k = dict(depth=0.4, glass=None) if b.lod == 0 else dict(depth=0.6, glass='dark')
        b.wall(
            a,
            c,
            G,
            571.0,
            W,
            [
                O(u(x), G, 2.4, 3.3, 'arch', foot=True, frame=(0.22, 0.04) if b.lod == 0 else None, frame_mat=S, **k)
                for x in (-6.3, 0, 6.3)
            ]
            + [
                O(u(x), 568.0, 2.4, 1.9, 'arch', frame=(0.22, 0.04) if b.lod == 0 else None, frame_mat=S, **k)
                for x in (-3.25, 3.25)
            ],
        )
        b.wall((-8.7, F), a, G, 571.0, W)
        b.wall(c, (8.7, F), G, 571.0, W)
        if b.lod == 0:  # inside
            y = -5.2
            q, r = (-8.3, y), (8.3, y)
            v = lambda x: x + 8.3
            m = -6.67
            b.wall(
                q,
                r,
                G,
                570.6,
                W,
                [O(v(x), G, 1.7, 3.1, depth=0.2, bars=(2, 4), foot=True) for x in (-6.3, 0, 6.3)]
                + [win(b, v(x), 568.2, 1.8, 1.8, (3, 3)) for x in (-3.25, 3.25)],
            )
            b.wall((-8.3, m), q, G, 570.6, W)
            b.wall(r, (8.3, m), G, 570.6, W)
            b.flat(rect(-8.3, m, 8.3, y), 570.55, W, up=False)
            for x in (-1.75, 1.75, -4.9, 4.9, -8.1, 8.1):
                for d in (-0.2, 0.2):
                    b.box(x + d - 0.09, -7.5, 570.5, x + d + 0.09, -7.05, 570.82, B, bottom=True)
        p = [(-9.65, -7.65), (9.65, -7.65), (9.65, -5.7), (-9.65, -5.7)]
        b.hull(
            [(*q, z) for q in p for z in (570.76, 570.9)]
            + [(x, y, 571.52) for x in (-8.3, 8.3) for y in (-6.15, -5.7)],
            T,
        )
        if b.lod < 2:
            x = -1.0
            b.box(x - 0.06, -7.6, 569.95, x + 0.06, -7.0, 570.05, D, bottom=True) if b.lod == 0 else None
            dial(b, (x + 0.1, -8.0), (x + 0.1, -7.0), 0.45, 570.0, 0.36, 0.06, 0.1, (11, 7))
            dial(b, (x - 0.1, -7.0), (x - 0.1, -8.0), 0.55, 570.0, 0.36, 0.06, 0.1, (11, 7))


# -- the wings: a hipped roof over a steep, bent skirt

UX, U0, U1 = 25.62, -4.97, 3.52  # edge of the upper roof


def wing_roofs(b):
    e = lambda d, z: (-UX - d, U0 - d, UX + d, U1 + d, z)
    with b.part('wing-skirt'):
        lv = b.pick(
            ((1.88, 571.16), (1.3, 571.45), (0.65, 571.86), (0.34, 572.2), (0.12, 572.75), (-0.12, 573.6)),
            ((1.88, 571.16), (0.65, 571.86), (0.12, 572.75), (-0.12, 573.6)),
            ((1.88, 571.16), (0.45, 572.0), (-0.12, 573.6)),
        )
        R = [(-X + 0.05, F + 0.05, X - 0.05, K - 0.05, 570.98), (*e(1.88, 0)[:4], 570.98), *[e(*q) for q in lv]]
        b.rings([[(x0, y0, z), (x1, y0, z), (x1, y1, z), (x0, y1, z)] for x0, y0, x1, y1, z in R], T, 20)
    with b.part('wing-roofs'):
        hip(
            b,
            [e(-0.3, 573.52), e(0, 573.52), e(0, 573.7), (-21.4, -0.74, 21.35, -0.7, 576.3)]
            if b.lod < 2
            else [e(0, 573.6), (-21.4, -0.74, 21.35, -0.7, 576.3)],
            T,
            20,
        )
    with b.part('roof-things'):
        if b.lod < 2:
            b.box(7.75, -4.1, 573.9, 8.65, -3.2, 575.95, W)
            b.box(7.65, -4.2, 575.95, 8.75, -3.1, 576.08, S, bottom=True)
            s = 0.62
            f = lambda y: 576.3 - s * (abs(y + 0.72)) + 0.07  # skylights
            for x0, x1, y0, y1 in ((-10.75, -9.85, -3.25, -2.2), (-9.65, -8.75, -3.25, -2.2), (16.4, 18.5, 0.15, 2.3)):
                q = [(x0, y0), (x1, y0), (x1, y1), (x0, y1)]
                b.rings([[(x, y, f(y) - 0.12) for x, y in q], [(x, y, f(y)) for x, y in q]], D)
                b.face([(x, y, f(y)) for x, y in q], 'glass-roof')
        if b.lod < 2:
            b.box(-26.12, -2.4, 573.0, -25.98, 0.95, 573.62, 'blue-roof', bottom=True)
            b.lod or [b.box(-26.0, y - 0.05, 573.2, -25.5, y + 0.05, 573.3, D, bottom=True) for y in (-1.9, 0.45)]


def dormers(b):
    with b.part('dormers'):
        k = dict(pitch=29.5, over=0.3, win=(1.65, 1.35), bars=(4, 2))
        for x in (-19.9, -16.3, -12.6, 11.2, 15.6, 19.95):
            b.dormer(x, -5.93, 180, 571.55, 2.2, 2.39, 2.6, W, T, 'gable', **k)
            b.dormer(x, 4.42, 0, 571.55, 2.2, 2.39, 2.5, W, T, 'gable', **k)
        b.dormer(26.62, -0.5, 90, 571.55, 1.6, 2.48, 2.4, W, T, 'gable', **{**k, 'win': (1.1, 1.35), 'bars': (2, 2)})
        for x in (-6.55, 6.55):
            b.dormer(x, -5.75, 180, 571.55, 0.95, 1.0, 1.4, Z, Z, 'round', over=0.12, win=(0.68, 1.0), bars=(2, 2))


# -- the middle: first floor, two loggias between the bent flanks of the roof

FLANK = [(4.12, 576.42), (4.35, 576.05), (4.62, 575.25), (4.95, 574.8), (5.3, 574.52), (5.95, 574.08), (6.68, 573.74)]


def middle(b):
    with b.part('middle'):
        for a, c in (((-5.2, -5.9), (5.2, -5.9)), ((5.2, 5.9), (-5.2, 5.9))):
            b.wall(
                a,
                c,
                571.0,
                573.4,
                W,
                [
                    shut(b, a, c, 2.0, 571.62, 0.95, 1.35),
                    shut(b, a, c, 5.2, 571.62, 0.95, 1.35),
                    O(8.5, 571.62, 2.0, 1.35, depth=0.2, bars=(4, 3) if b.lod == 0 else None),
                ],
            )
            a, c = (a[0] * 0.87, a[1]), (c[0] * 0.87, c[1])
            l = 2 * abs(a[0])
            b.wall(
                a,
                c,
                573.35,
                574.5,
                W,
                [shut(b, a, c, l / 2 + x, 573.75, 0.95, 1.95) for x in (-2.35, 0, 2.35)],
                gable=[(l / 2 + x, z) for x, z in ((4.1, 575.65), (3.9, 576.4), (-3.9, 576.4), (-4.1, 575.65))],
            )
        for s in (-1, 1):
            p = [(s * 5.2, -s * 5.9), (s * 5.2, s * 5.9)]
            b.wall(*p, 571.0, 573.4, W)
    with b.part('loggias'):
        for s in (-1, 1):
            y0, y1 = (-7.12, -5.8) if s < 0 else (5.8, 7.27)
            b.box(-4.6, y0, 573.2, 4.6, y1, 573.45, B, bottom=True)
            y = y0 if s < 0 else y1 - 0.1
            b.box(-4.6, y, 573.4, 4.6, y + 0.1, 574.35, B)
            b.lod or b.box(-4.45, y - 0.02, 574.42, 4.45, y + 0.12, 574.5, B, bottom=True)
            if b.lod == 0:
                for x in (-3.9, -1.95, 0, 1.95, 3.9):
                    b.box(x - 0.05, y + 0.02, 574.3, x + 0.05, y + 0.08, 574.45, B)
                for x in (-4.6, -2.3, 0, 2.3, 4.6):
                    b.box(x - 0.1, min(y0, y1) + 0.05, 573.0, x + 0.1, max(y0, y1), 573.25, B, bottom=True)
            if b.lod < 2:
                a, c = ((-1.75, y0), (1.75, y0)) if s < 0 else ((1.75, y1), (-1.75, y1))
                b.block(a, c, 0, 3.5, 573.62, 574.28, 0.1, 'blue-roof')


def middle_roof(b):
    with b.part('flanks'):
        f = b.pick(FLANK, FLANK[::2], [FLANK[0], FLANK[2], FLANK[6]])
        inner = (
            [(4.45, 573.25), (4.45, 574.5), (4.0, 575.7), (3.8, 576.42)]
            if b.lod < 2
            else [(4.45, 573.25), (3.8, 576.42)]
        )
        for s in (-1, 1):
            p = f + [(6.68, 573.6)] + inner
            Y = (-7.17, 7.32)
            q = [[(s * x, y, z) for x, z in p] for y in Y]
            n = len(f)
            o = [r[:n] for r in q]
            i = [r[n - 1 :] + r[:1] for r in q]  # tiles outside, boards inside
            for r, m in ((o, T), (i, B)):
                b.rings(r if s > 0 else r[::-1], m, 20, closed=False)
            b.face(q[0][::-1] if s > 0 else q[0], B)
            b.face(q[1] if s > 0 else q[1][::-1], B)
    with b.part('middle-roof'):
        e = (-4.27, -7.42, 4.27, 7.75)
        b.flat(rect(*e), 576.32, B, up=False)
        hip(b, [(*e, 576.32), (*e, 576.45), (-0.02, -3.0, 0.02, 3.4, 579.45)], T, 20)
        if b.lod < 2:
            for y in (-3.0, 3.4):
                b.lathe(0, y, [(0.12, 579.35), (0.1, 579.55), (0.17, 579.7), (0.12, 579.85), (0, 579.9)], D, 8, 60)


# -- the roofs over the platform, in the west and in the east


def post(b, x, y, top, d=0.8):
    if b.lod == 2:
        return
    b.box(x - 0.09, y - 0.09, G, x + 0.09, y + 0.09, top, 'wood-dark', top=False)
    if b.lod == 0:
        b.box(x - 0.16, y - 0.16, G, x + 0.16, y + 0.16, 567.7, S)
        [
            b.beam((x, y, top - d - 0.05), (x, y + s * d, top - 0.03), 0.12, 0.12, 'wood-dark', caps=False)
            for s in (-1, 1)
        ]


def platform(b):
    with b.part('platform-roof'):
        x0, x1 = -27.45, 25.05
        s = [(4.4, 571.56), (4.4, 571.36), (10.52, 570.93), (10.52, 571.11)]
        b.rings([[(x, y, z) for y, z in s] for x in (x0, x1)], Z, 0, cap0=Z, cap1=Z)
        if b.lod < 2:
            b.box(-27.0, 9.02, 570.78, 24.6, 9.18, 571.08, 'wood-dark', bottom=True)
        for i in range(12):
            post(b, -26.6 + 4.6 * i, 9.1, 570.95)


def west(b):
    with b.part('west-roof'):
        p = [(-29.65, -4.25), (-26.3, -4.25), (-26.3, 2.75), (-29.65, 2.75)]
        b.hull(
            [(*q, z) for q in p for z in (570.94, 571.1)]
            + [(x, y, z) for x, z in ((-27.9, 571.72), (-26.3, 572.0)) for y in (-2.2, 0.8)],
            Z,
        )
        if b.lod < 2:
            for y in (-3.75, 2.25):
                b.box(-29.4, y - 0.16, 567.55, -29.08, y + 0.16, 571.0, B, top=False)
                b.box(-29.48, y - 0.24, G, -29.0, y + 0.24, 567.6, S)
                b.beam((-29.2, y, 570.0), (-28.3, y, 570.95), 0.14, 0.2, B, caps=False)
                b.beam((-29.24, y, 570.0), (-29.24, y - 0.9 * (1 if y > 0 else -1), 570.95), 0.14, 0.2, B, caps=False)


def east(b):
    with b.part('east-roof'):
        x0, x1 = 25.66, 40.45
        s = [(1.12, 571.2), (1.12, 571.02), (5.45, 572.18), (10.05, 570.97), (10.05, 571.15), (5.45, 572.42)]
        b.rings([[(x, y, z) for y, z in s] for x in (x0, x1)], 'slate', 0, cap0='slate', cap1='slate')
        for y in (2.6, 8.4):
            if b.lod < 2:
                b.box(27.4, y - 0.08, 571.05, 40.4, y + 0.08, 571.5, 'wood-dark', bottom=True)
            for x in (28.6, 32.4, 36.2, 40.0):
                post(b, x, y, 571.15)
