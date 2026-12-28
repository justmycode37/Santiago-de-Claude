"""Käfigturm, Bern (gate tower of 1641-43 on the footing of the second town gate, once the prison; lantern dated 1643), with the house joined to it on the south.

Measured: swissSURFACE3D (walls, strings, eaves, roof, dormers, lantern, spire), swissBUILDINGS3D 3.0 (roofs and plan of the house and of the oriel). Read off photos solved
against the scan (views/kaefigturm.json, west and east): dials, windows, arches, canopy, consoles. Not seen in any photo: the south side of the tower over the house, the yard side of the house.
Own frame: centre of the tower, x east (towards Marktgasse), y north. Heights: street 541.8, strings 549.2 and 556.3, cornice 563, eaves 565.3, foot of the lantern 572.7,
eaves of the spire 576.6, ball 588.8, tip of the vane 591."""

import math
from kit.build import Opening as O, rect
from zytglogge import ring_face, numerals, hand, star

IGNORE = []
W, ROOF, LEAD, CU = 'bern', 'tile-brown', 'copper-brown', 'copper'
G = 541.5
PROF = [
    (5.25, 565.35),
    (4.85, 565.75),
    (4.45, 566.25),
    (4.12, 566.75),
    (3.83, 567.25),
    (3.4, 568.25),
    (2.97, 569.25),
    (2.62, 570.25),
    (2.36, 571.25),
    (2.15, 571.75),
    (1.9, 572.25),
    (1.6, 572.75),
    (1.4, 572.85),
]


def build(b):
    tower(b)
    roof(b)
    lantern(b)
    house(b)
    oriel(b)
    if b.lod < 2:
        dials(b)


def sides(r):
    """East, north, west, south, each from right to left as x, y run counter-clockwise."""
    return [((r, -r), (r, r)), ((r, r), (-r, r)), ((-r, r), (-r, -r)), ((-r, -r), (r, -r))]


sq = lambda r, z, x=0, y=0: [(x + u, y + v, z) for u, v in rect(-r, -r, r, r)]


def rim(b, P, u, r, z, foot, w, d, n=12):
    """The raised rim of an arch with its two jambs, in one piece."""
    arc = [(math.cos(math.pi * i / n), math.sin(math.pi * i / n)) for i in range(n + 1)]
    q = [(u + r, foot)] + [(u + r * c, z + r * s) for c, s in arc] + [(u - r, foot)]
    o = [(u + r + w, foot)] + [(u + (r + w) * c, z + (r + w) * s) for c, s in arc] + [(u - r - w, foot)]
    for i in range(len(q) - 1):
        a, c, e, f = q[i], o[i], o[i + 1], q[i + 1]
        b.face([P(*p, d) for p in (a, c, e, f)], W)
        b.face([P(*c, 0), P(*e, 0), P(*e, d), P(*c, d)], W)
        b.face([P(*f, 0), P(*a, 0), P(*a, d), P(*f, d)], W)


def tower(b):
    lo, mid, up = 4.98, 4.84, 4.67
    near = b.lod == 0
    hole = None if near else 'dark'
    win = dict(depth=0.3, glass='dark', frame=(0.16, 0.05))
    pair = lambda r, z, h, w=0.55: [O(r + s * 1.9, z, w, h, **win) for s in (-1, 1)]
    slim = lambda r, z, h: [O(r + s * 1.9, z, 0.45, h, depth=0.3, glass='dark') for s in (-1, 1)]
    with b.part('tower'):
        E, N, Wt, S = sides(lo)
        b.wall(*E, G, 549.2, W, [O(lo + 0.05, G, 4.2, 6.1, 'arch', 2 * lo - 1.3, hole, foot=True)])
        b.wall(*Wt, G, 549.2, W, [O(lo, G, 4.0, 4.9, 'arch', 1.3, hole, foot=True)])
        b.wall(*N, G, 549.2, W)
        b.wall(*S, G, 549.2, W)
        if near:  # the passage narrows at its western end
            arch = lambda r, z, n: (
                [(-r, G), (r, G)]
                + [(r * math.cos(math.pi * i / n), z + r * math.sin(math.pi * i / n)) for i in range(n + 1)]
                + [(-r, G)]
            )
            big, small = arch(2.1, G + 4.0, 12)[1:-1] + [(-2.1, G)], arch(2.0, G + 2.9, 12)[1:-1] + [(-2.0, G)]
            x = -lo + 1.3
            b.face([(x, 0.05 + u, z) for u, z in big] + [(x, u, z) for u, z in small[::-1]], W)
        for (a, c), k in zip(sides(mid), 'enws'):
            b.wall(a, c, 549.2, 556.3, W, [] if k in 'ns' else pair(mid, 553.05, 1.85) + pair(mid, 549.45, 1.6))
        for (a, c), k in zip(sides(up), 'enws'):
            ops = [
                O(up + s * v, 563.35, 0.42, 1.1, depth=0.25, glass='dark', frame=(0.09, 0.04))
                for s in (-1, 1)
                for v in ((1.15, 2.3, 3.45) if k in 'ew' else (2.3,))
            ]
            if k in 'ew':
                ops += pair(up, 558.4, 1.9) + slim(up, 556.7, 0.9)
            if k == 'e':
                ops += [
                    O(
                        up + 0.1,
                        556.95,
                        1.0,
                        2.1,
                        depth=0.3,
                        glass='dark',
                        frame=(0.16, 0.05),
                        bars=(1, 1),
                        bar=0.13,
                        bar_mat=W,
                    )
                ]
            b.wall(a, c, 556.3, 565.25, W, ops)
        if b.lod:
            b.flat(rect(-lo, -lo, lo, lo), 549.2, W)
            b.flat(rect(-mid, -mid, mid, mid), 556.3, W)  # (the steps back, without their mouldings)
        b.sweep(
            rect(-mid, -mid, mid, mid),
            [(-0.02, 549.05), (0.24, 549.1), (0.26, 549.25), (0, 549.45)] if near else [(0.14, 549.2), (0, 549.3)],
            W,
        )
        b.sweep(
            rect(-up, -up, up, up),
            [(0.12, 556.12), (0.28, 556.2), (0.3, 556.32), (0, 556.5)] if near else [(0.17, 556.3), (0, 556.4)],
            W,
        )
        b.sweep(
            rect(-up, -up, up, up),
            [(-0.02, 562.45), (0.12, 562.5), (0.18, 562.7), (0.42, 562.85), (0.52, 562.95), (0.53, 563.08), (0, 563.25)]
            if b.lod < 2
            else [(0, 562.6), (0.53, 562.95), (0.53, 563.08), (0, 563.25)],
            W,
        )
        if near:
            for a, c in (sides(up)[0], sides(up)[2]):  # the consoles and the band they carry
                P, l = b.on_wall(a, c)
                for s in (-1, 1):
                    u0, u1 = sorted((up + s * 1.55, up + s * up))
                    b._block(P, u0, u1, 561.72, 561.98, 0.16, W)
                    for v in (1.9, 3.05, 4.2):
                        b._block(P, up + s * v - 0.16, up + s * v + 0.16, 561.2, 561.72, 0.14, W)
            for (a, c), u, r, z in ((E, lo + 0.05, 2.1, G + 4.0),):
                P, l = b.on_wall(a, c)
                rim(b, P, u, r, z, G, 0.62, 0.1)
    with b.part('portal'):  # west: a portal standing before the wall, over it a balcony and a canopy
        P, l = b.on_wall(*Wt)
        d = 0.32
        if b.lod == 2:
            b._block(P, lo - 4.1, lo + 4.1, G, 548.7, d, W)
        else:
            y = lambda u: lo - u
            a, c = (-lo - d, 4.05), (-lo - d, -4.05)
            b.wall(a, c, G, 548.2, W, [O(4.05, G, 4.0, 4.9, 'arch', d + 0.01, hole, foot=True)])
            b.wall((-lo + 0.02, 4.05), a, G, 548.2, W)
            b.wall(c, (-lo + 0.02, -4.05), G, 548.2, W)
            b.sweep(
                [(-lo + 0.02, 4.05), a, c, (-lo + 0.02, -4.05)],
                [(0, 548.05), (0.12, 548.15), (0.18, 548.35), (0.4, 548.5), (0.42, 548.68), (-0.3, 548.8)][
                    :: b.pick(1, 2)
                ],
                W,
                closed=False,
            )
            Q, _ = b.on_wall(a, c)
            if near:
                rim(b, Q, 4.05, 2.0, G + 2.9, G, 0.6, 0.08)
                b._block(Q, 4.05 - 0.26, 4.05 + 0.26, 546.3, 547.5, 0.2, W)
                for s in (-1, 1):
                    m = 4.05 + s * 3.2
                    b._block(Q, m - 0.45, m + 0.45, G, 547.5, 0.16, W)
                    b._block(Q, m - 0.55, m + 0.55, G, 542.5, 0.26, W)
                b._block(Q, 0.05, 8.05, 547.3, 547.55, 0.22, W)
            for s in (-1, 1):
                m = s * 3.25
                b.box(-lo - d - 0.2, m - 0.42, 548.7, -mid + 0.05, m + 0.42, 549.75, W)
                b.lod or b.box(-lo - d - 0.28, m - 0.5, 549.65, -mid + 0.05, m + 0.5, 549.85, W, bottom=True)
        x0, x1, y0, y1 = -mid, -mid - 1.55, 4.0, -3.7
        t = 0.12  # the canopy
        up_ = [(x0, y0, 552.75), (x1, y0, 551.9), (x1, y1, 551.9), (x0, y1, 552.75)]
        dn = [(x, y, z - t) for x, y, z in up_]
        b.face(up_, CU)
        b.face(dn[::-1], 'wood-dark')
        [b.face([dn[i], dn[i + 1], up_[i + 1], up_[i]], CU) for i in range(3)]
        if near:
            for v in (3.7, 1.25, -1.0, -3.4):
                b.beam((x0 + 0.02, v, 551.2), (x1 + 0.35, v, 551.87), 0.1, 0.12, 'wood-dark')
            P, l = b.on_wall(*sides(mid)[2])
            ring_face(b, P, mid - 0.05, 550.4, 0, 0.72, 0.1, W, 24)
            ring_face(b, P, mid - 0.05, 550.4, 0, 0.55, 0.13, 'red', 20)
            ring_face(b, P, mid - 0.05, 550.4, 0.55, 0.62, 0.14, 'gold', 20)
            for s in (-1, 1):
                b.hull(
                    [
                        P(mid - 0.05 + s * u, z, q)
                        for u, z in ((0.06, 550.05), (0.34, 550.2), (0.42, 550.6), (0.2, 550.8), (0.05, 550.6))
                        for q in (0.12, 0.24)
                    ],
                    'gold',
                )


def roof(b):
    with b.part('roof'):
        b.rings(
            [sq(4.6, 565.02), sq(5.2, 565.12), sq(5.28, 565.16), sq(5.28, 565.32), sq(5.25, 565.35)]
            if b.lod == 0
            else [sq(4.6, 565.05), sq(5.27, 565.15), sq(5.25, 565.35)],
            'wood-dark',
        )
        b.rings(
            [
                sq(r, z)
                for r, z in (
                    PROF
                    if b.lod == 0
                    else PROF[::3] + PROF[-1:]
                    if b.lod == 1
                    else [PROF[0], PROF[2], PROF[6], PROF[-1]]
                )
            ],
            ROOF,
            35,
        )
    with b.part('dormers'):
        for t in (0, 90, 180, 270):
            with b.at(turn=t):  # each looks along -y
                y, w, z0, z1 = -4.85, 1.03, 565.7, 568.05
                c = -3.75
                b.wall(
                    (-w, y),
                    (w, y),
                    z0,
                    z1,
                    LEAD,
                    [O(w, 566.75, 1.15, 0.95, depth=0.15, glass='dark', bars=(1, 0), bar=0.12, bar_mat=LEAD)]
                    if b.lod == 0
                    else [O(w, 566.75, 1.15, 0.95, glass='dark')]
                    if b.lod == 1
                    else [],
                )
                for s in (-1, 1):
                    q = [(s * w, y, z0), (s * w, -2.9, z0), (s * w, -2.9, z1), (s * w, y, z1)]
                    b.face(q if s > 0 else q[::-1], LEAD)
                p = [
                    (1.2, 568.0),
                    (1.2, 568.1),
                    (0.75, 568.45),
                    (0.44, 569.0),
                    (0.29, 570.0),
                    (0.15, 571.7),
                    (0.06, 573.3),
                ]
                if b.lod == 1:
                    p = [p[0], p[1], p[3], p[6]]
                elif b.lod == 2:
                    p = [p[1], p[3], p[6]]
                b.rings([sq(r, z, 0, c) for r, z in p], CU, cap0=LEAD, cap1=CU)
                if b.lod < 2:
                    b.ball(0, c, 573.45, 0.17, 'gold', 8)
                if b.lod == 0:
                    b.lathe(0, c, [(0.025, 573.5), (0.02, 574.75), (0, 574.78)], 'gold', 5)
                    pennant(b, 0, c, 574.4, 0.5, 0.28, -t)


def pennant(b, x, y, z, l, h, turn):
    """A small gilded vane; all of them turn with the same wind."""
    t = math.radians(turn)
    d = (math.cos(t), math.sin(t))
    n = (-d[1] * 0.02, d[0] * 0.02)
    b.hull(
        [
            (x + d[0] * u + s * n[0], y + d[1] * u + s * n[1], z + v)
            for u, v in ((0.02, 0), (0.02, h), (l, h * 0.85), (l, h * 0.15))
            for s in (-1, 1)
        ],
        'gold',
    )


def lantern(b):
    near = b.lod == 0
    with b.part('lantern'):
        b.rings(
            [sq(r, z) for r, z in ((1.42, 572.3), (1.42, 574.1), (1.52, 574.15), (1.52, 574.28))][:: b.pick(1, 3)],
            LEAD,
            cap1=LEAD,
        )
        if b.lod == 2:
            b.rings([sq(1.38, 574.2), sq(1.38, 576.1)], 'dark')
        else:
            for sx in (-1, 1):
                for sy in (-1, 1):
                    b.box(sx * 1.24 - 0.16, sy * 1.24 - 0.16, 574.2, sx * 1.24 + 0.16, sy * 1.24 + 0.16, 576.05, LEAD)
            if near:
                for x, y in ((1.3, 0), (0, 1.3), (-1.3, 0), (0, -1.3)):
                    b.box(x - 0.08, y - 0.08, 574.2, x + 0.08, y + 0.08, 576.05, LEAD)
        b.rings(
            [sq(1.42, 575.95), sq(1.46, 576.5), sq(1.72, 576.55), sq(1.72, 576.65)]
            if near
            else [sq(1.42, 575.95), sq(1.72, 576.6)],
            LEAD,
            cap0=LEAD,
        )
        p = [
            (1.72, 576.65),
            (1.45, 576.9),
            (1.25, 577.25),
            (1.12, 577.75),
            (0.83, 578.75),
            (0.64, 579.75),
            (0.52, 581.0),
            (0.38, 583.2),
            (0.24, 585.8),
            (0.09, 588.55),
        ]
        b.rings(
            [
                sq(r, z)
                for r, z in (p if near else [p[0], p[2], p[4], p[6], p[9]] if b.lod == 1 else [p[0], p[2], p[5], p[9]])
            ],
            CU,
            cap1=CU,
        )
        b.lathe(
            0,
            0,
            [(0.08, 588.5), (0.3, 588.62), (0.34, 588.74), (0.28, 588.88), (0.05, 588.98), (0.035, 590.9), (0, 590.95)]
            if near
            else [(0.08, 588.5), (0.34, 588.72), (0.04, 588.98), (0, 590.95)],
            'gold',
            b.pick(12, 6, 4),
        )
        if near:
            pennant(b, 0, 0, 590.15, 0.95, 0.6, 0)
    if near:
        with b.part('bell'):
            b.lathe(
                0,
                0,
                [(0.62, 574.75), (0.55, 574.9), (0.42, 575.3), (0.36, 575.6), (0.2, 575.75), (0, 575.78)],
                'copper-brown',
                16,
            )
            b.lathe(0, 0, [(0, 574.85), (0.56, 574.75), (0.62, 574.75)], 'dark', 16)
            b.box(-1.2, -0.08, 575.72, 1.2, 0.08, 575.9, 'wood-dark', bottom=True)


def dials(b):
    near = b.lod == 0
    with b.part('dials'):
        for (a, c), y in ((sides(4.67)[0], 0.05), (sides(4.67)[2], 0.1)):
            P, l = b.on_wall(a, c)
            u, z = l / 2 + (y if a[1] < 0 else -y), 560.95
            ring_face(b, P, u, z, 0, 1.45, 0.2, 'black')
            if near:  # the rim's edge, the red field, numerals and hands
                n = 36
                at = lambda i, d: P(u + 1.45 * math.cos(math.tau * i / n), z + 1.45 * math.sin(math.tau * i / n), d)
                for i in range(n):
                    b.face([at(i, 0), at(i + 1, 0), at(i + 1, 0.2), at(i, 0.2)], 'black')
                ring_face(b, P, u, z, 1.38, 1.45, 0.22, 'gold')
                ring_face(b, P, u, z, 0.9, 0.95, 0.23, 'gold')
                numerals(b, P, u, z, 0.99, 1.34, 0.22, 'gold')
            ring_face(b, P, u, z, 0, 0.92, 0.22, 'red')
            hand(b, P, u, z, 0, -0.75, 1.0, 0.045 if near else 0.09, 0.27)
            hand(b, P, u, z, 62, -0.4, 0.72, 0.05 if near else 0.09, 0.3)
            if near:
                star(b, P, u, z, 0.24, 0.27 + 0.05, 'gold')


# ---- the house on the south: a hipped front to the west, a lower wing to the east (roofs corner by corner as surveyed)
A, B, C, D, E_, F = (
    (-5.0, -4.6, 560.1),
    (-3.75, -11.4, 560.05),
    (3.0, -11.4, 560.1),
    (3.4, -10.9, 560.45),
    (4.5, -9.8, 561.15),
    (5.6, -9.1, 561.6),
)
T1, T2, H, I, J, K = (
    (0.9, -4.6, 564.0),
    (2.1, -4.6, 564.0),
    (4.6, -4.6, 562.35),
    (4.6, -4.15, 562.35),
    (8.35, -4.15, 559.95),
    (8.2, -7.3, 560.05),
)
L_, M, N_, P_ = (7.2, -8.05, 560.7), (11.1, -8.05, 560.7), (13.4, -4.95, 557.95), (13.4, -10.9, 557.95)
Q_, R, U, V = (6.3, -9.6, 562.25), (6.4, -10.9, 562.15), (12.3, -9.6, 558.95), (12.3, -6.05, 558.95)


def house(b):
    near = b.lod == 0
    fan = lambda *p: [b.face([p[0], q, r], ROOF) for q, r in zip(p[1:], p[2:])]
    a, c, e, f = (-4.62, -4.7), (-3.25, -10.9), (12.9, -10.9), (12.9, -5.55)
    g, h, k = (8.0, -5.55), (8.0, -4.45), (4.6, -4.45)
    win = lambda u, z, w, hh: O(u, z, w, hh, depth=0.22, glass='dark', frame=(0.07, 0.03))
    with b.part('house'):
        l = math.dist(a, c)
        u = lambda y: (a[1] - y) / (a[1] - c[1]) * l
        ops = [
            win(u(y), z, 0.52, hh)
            for z, hh in ((557.45, 1.15), (554.95, 1.15), (552.6, 1.1), (549.85, 1.6))
            for y in ((-6.2, -6.98, -8.0, -8.78, -9.56) if b.lod < 2 else ())
        ]
        b.wall(a, c, G, 560.1, W, ops + [O(u(-7.45), G, 3.1, 4.9, 'arch', 1.4, 'dark', foot=True)])
        b.face(
            [
                (x, -10.9, z)
                for x, z in (
                    (-3.25, G),
                    (12.9, G),
                    (12.9, 558.25),
                    (6.4, 562.15),
                    (3.4, 560.45),
                    (3.0, 560.0),
                    (-3.25, 560.0),
                )
            ],
            W,
        )
        l = math.dist(e, f)
        at = lambda y: y - e[1]
        ops = (
            [win(at(y), z, 0.72, hh) for y in (-9.75, -8.3, -6.85) for z, hh in ((551.25, 1.65), (547.95, 1.65))]
            + [win(at(y) + s * 0.4, 555.75, 0.6, 1.35) for y in (-9.4, -7.35) for s in (-1, 1)]
            if b.lod < 2
            else []
        )
        b.wall(e, f, G, 558.1, W, ops + [O(at(-7.55), G, 3.0, 4.6, 'arch', 1.4, 'dark', foot=True)])
        b.wall(f, g, G, 558.4, W)
        b.wall(g, h, G, 560.1, W)
        b.wall((8.0, -7.35), g, 557.5, 560.1, W)
        b.face([(8.0, -4.45, G), (4.6, -4.45, G), (4.6, -4.45, 562.3), (8.0, -4.45, 560.1)], W)
        if b.lod < 2:
            n = b.pick(1, 2)
            east = [e, f, g]
            for z, o in ((548.35, 0.3), (549.72, 0.12), (552.42, 0.12), (554.0, 0.14)):
                b.sweep(
                    [a, c],
                    [(0, z - 0.18), (o * 0.7, z - 0.1), (o, z + 0.05), (o, z + 0.14), (0, z + 0.22)][::n],
                    W,
                    closed=False,
                )
            for z, o in ((547.35, 0.3), (547.85, 0.1), (555.2, 0.32)):
                b.sweep(
                    east, [(0, z - 0.2), (o * 0.6, z - 0.12), (o, z), (o, z + 0.1), (0, z + 0.2)][::n], W, closed=False
                )
            if near:
                P, _ = b.on_wall(a, c)
                rim(b, P, u(-7.45), 1.55, G + 3.35, G, 0.5, 0.07)
                b._block(P, u(-7.45) - 0.22, u(-7.45) + 0.22, 546.25, 547.4, 0.2, W)
                P, _ = b.on_wall(e, f)
                rim(b, P, at(-7.55), 1.5, G + 3.1, G, 0.5, 0.07)
                b._block(P, at(-7.55) - 0.2, at(-7.55) + 0.2, 545.95, 547.1, 0.2, W)
                for y in (-9.75, -8.3, -6.85):  # the windows' cornices and sills
                    for z in (547.95, 551.25):
                        b._block(P, at(y) - 0.52, at(y) + 0.52, z + 1.85, z + 2.05, 0.2, W)
                        b._block(P, at(y) - 0.52, at(y) + 0.52, z - 0.18, z - 0.04, 0.14, W)
    with b.part('house roof'):
        fan(A, B, T1)
        fan(T1, B, C, D, E_, F, T2)
        fan(T2, F, L_, K, J, I, H)
        fan(D, R, Q_, E_)
        fan(E_, Q_, F)
        fan(F, Q_, L_)
        fan(Q_, U, M, L_)
        fan(Q_, R, P_, U)
        fan(L_, M, V, N_, (7.98, -4.95, 557.95), (7.98, -7.4, 560.12))
        fan(M, U, V)
        fan(V, U, P_, N_)
        for path in ([A, B, C], [P_, N_, (7.98, -4.95, 557.95)], [K, J, I]):  # painted boards under the eaves
            t = 0.22
            for p, q in zip(path, path[1:]):
                b.face([(p[0], p[1], p[2] - t), (q[0], q[1], q[2] - t), q, p], 'wood-dark')
        soffit = lambda *p: b.face(p[::-1], 'wood-dark')
        lo = lambda p, d=0.22: (p[0], p[1], p[2] - d)
        soffit(lo(A), lo(B), (*c, 559.85), (*a, 559.85))
        soffit(lo(B), lo(C), (3.0, -10.9, 559.88), (*c, 559.85))
        soffit(lo(P_), lo(N_), (*f, 557.75), (*e, 557.75))
        soffit(lo(N_), (7.98, -4.95, 557.73), (8.0, -5.55, 557.75), (*f, 557.75))
        soffit(lo(K), lo(J), (*h, 559.75), (8.0, -7.3, 559.85))
        soffit(lo(J), lo(I), (4.6, -4.45, 562.13), (*h, 559.75))
        b.face([(3.0, -10.9, 559.88), (3.0, -11.4, 559.88), (3.0, -11.4, 560.1), (3.4, -10.9, 560.45)], 'wood-dark')
        b.face(
            [(12.9, -10.9, 557.73), (13.4, -10.9, 557.73), (13.4, -10.9, 557.95), (12.9, -10.9, 558.25)], 'wood-dark'
        )
        b.lathe(11.0, -7.92, [(0.12, 559.5), (0.12, 562.15), (0, 562.18)], 'zinc', 6)
        b.box(1.95, -11.05, 560.0, 3.6, -10.42, b.pick(563.85, 563.85, 564.05), 'plaster')
        b.lod == 2 or b.box(1.85, -11.12, 563.8, 3.7, -10.35, 564.05, 'tile-brown', bottom=True)


def oriel(b):
    """The many-sided stair in the corner of tower and house."""
    w = [(9.35, -5.6), (9.35, -3.75), (8.35, -2.75), (4.9, -2.75)]
    near = b.lod == 0
    with b.part('oriel'):
        lit = lambda u, z, ww, h: O(u, z, ww, h, depth=0.2, glass='dark', frame=(0.09, 0.03))
        l1 = math.dist(w[1], w[2])
        b.wall(
            w[0],
            w[1],
            G,
            550.75,
            W,
            [lit(1.03 + s * 0.4, 549.0, 0.52, 0.95) for s in (-1, 1)]
            + [
                lit(1.0, 545.95, 0.5, 1.5),
                O(1.0, G, 0.95, 2.4, 'arch', 0.3, 'wood-dark', foot=True, frame=(0.12, 0.04)),
            ]
            if b.lod < 2
            else [],
        )
        b.wall(
            w[1],
            w[2],
            G,
            550.75,
            W,
            [lit(l1 / 2, 549.0, 0.5, 0.95), O(l1 / 2, 542.7, 0.4, 1.3, 'arch', 0.2, 'dark')] if b.lod < 2 else [],
        )
        b.wall(w[2], w[3], G, 550.75, W, [lit(1.7, 549.0, 0.5, 0.95)] if b.lod < 2 else [])
        if b.lod < 2:
            for z, o in ((548.65, 0.16), (544.65, 0.1)):
                b.sweep(
                    w, [(0, z - 0.12), (o, z - 0.03), (o, z + 0.07), (0, z + 0.15)][:: b.pick(1, 2)], W, closed=False
                )
        e = [(9.8, -5.6, 550.95), (9.8, -3.5, 550.95), (8.6, -2.25, 550.95), (4.9, -2.25, 550.95)]
        p1, p2, p3 = (8.2, -5.6, 552.35), (8.2, -4.4, 552.4), (4.9, -4.4, 552.4)
        b.face([e[0], e[1], p2, p1], ROOF)
        b.face([e[1], e[2], p2], ROOF)
        b.face([e[2], e[3], p3, p2], ROOF)
        d = [(x, y, z - 0.2) for x, y, z in e]
        v = [(*q, 550.72) for q in w]
        for i in range(3):
            b.face([d[i], d[i + 1], e[i + 1], e[i]], 'wood-dark')
            b.face([d[i], v[i], v[i + 1], d[i + 1]], 'wood-dark')
        if near:
            b.lathe(
                8.2,
                -4.4,
                [(0.2, 552.3), (0.12, 552.55), (0.07, 553.1), (0.14, 553.3), (0.05, 553.5), (0.02, 553.9), (0, 553.95)],
                LEAD,
                8,
            )
