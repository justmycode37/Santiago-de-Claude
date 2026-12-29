"""Zytglogge, Bern (gate tower of about 1220, raised after 1405, its present dress by Niklaus Hebler, 1770/71).

Measured: swissSURFACE3D (roof, lantern, spire, ledge, walls), swissBUILDINGS3D 3.0 (plan of the stair turret, the passage). Read off photos solved
against the scan (views/zytglogge.json): dials, windows, lattice, figure play, arch.
Own frame: centre of the spire, x east (towards Kramgasse), y north. Heights: street 540.4, string 546.3, ledge 551.3, eaves 564.2, floor of the bell 573.6,
eaves of the spire 576.5, ball 589.7, tip 591.6 (51 m over the street)."""

import math
from kit.build import Opening as O, rect, offset, circle, ngon

IGNORE = [
    (-9, -9, 9, -5.3, 'roof of the house that stands against the south wall, 552 to 557 m'),
    (-9, -5.3, -5.55, -0.7, 'turret roof of the same house before the west wall, 549 to 552 m'),
    (-10, 1, -5.6, 5.1, 'roof of a stall before the western arch, 543 m'),
]
W, P1, ROOF, CU, TIMBER = 'bern', 'plaster', 'tile-brown', 'copper', 'wood-dark'
G = 540.0
XL, YL, XU, YU = 5.3, 5.0, 5.2, 5.03  # half widths: the lower part, the shaft over the ledge
BELL = [
    (7.0, 564.12),
    (6.55, 564.75),
    (5.8, 565.25),
    (5.1, 565.75),
    (4.55, 566.25),
    (4.1, 566.75),
    (3.67, 567.25),
    (3.0, 568.25),
    (2.42, 569.25),
    (2.0, 570.25),
    (1.65, 571.25),
    (1.5, 571.85),
]


def build(b):
    foot(b)
    shaft(b)
    roof(b)
    lantern(b)
    turret(b)
    if b.lod < 2:
        dials(b)


def sides(x, y):
    """The four walls of a rectangle about the axis: east, north, west, south, each from right to left as x, y run counter-clockwise."""
    return [((x, -y), (x, y)), ((x, y), (-x, y)), ((-x, y), (-x, -y)), ((-x, -y), (x, -y))]


def foot(b):
    E, N, Wt, S = sides(XL, YL)
    p = rect(-XL, -YL, XL, YL)
    with b.part('gate'):
        way = lambda far: O(
            YL, G, 3.2, 5.2, 'arch', 2 * XL - 0.02 if not far else 0.0, None if b.lod == 0 else 'dark', foot=True
        )
        b.wall(*E, G, 550.0, W, [way(False)])
        b.wall(*Wt, G, 550.0, W, [way(True)])
        b.wall(*N, G, 550.0, P1, [O(XL, G, 2.6, 4.2, 'arch', 0.7, 'dark', foot=True)])
        b.wall(*S, G, 550.0, W)
        for a, c in (E, N, Wt):  # corner piers with their panels, plinth, the arch's rim
            l = math.dist(a, c)
            P, _ = b.on_wall(a, c)
            for s in (0, 1):
                w = 2.0 if a[0] == c[0] else 1.9
                u0, u1 = (-0.2, w) if s == 0 else (l - w, l + 0.2)
                if a == E[0] and s == 0:
                    continue  # (the stair turret stands there)
                b._block(P, u0, u1, G, 549.9, 0.2, W)
                b.lod or (b._block(P, u0 - 0.1, u1 + 0.1, G, 541.6, 0.32, W))
            if b.lod == 0:
                r, z, n = (1.3, 542.9, 8) if a == N[0] else (1.6, 543.6, 12)
                m = l / 2
                for i in range(n):
                    t0, t1 = math.pi * i / n, math.pi * (i + 1) / n
                    q = [
                        (r * math.cos(t0), z + r * math.sin(t0)),
                        ((r + 0.42) * math.cos(t0), z + (r + 0.42) * math.sin(t0)),
                        ((r + 0.42) * math.cos(t1), z + (r + 0.42) * math.sin(t1)),
                        (r * math.cos(t1), z + r * math.sin(t1)),
                    ]
                    b.face([P(m + u, v, 0.1) for u, v in q], W)
                    b.face([P(m + u, v, d) for (u, v), d in ((q[1], 0), (q[2], 0), (q[2], 0.1), (q[1], 0.1))], W)
                    b.face([P(m + u, v, d) for (u, v), d in ((q[3], 0), (q[0], 0), (q[0], 0.1), (q[3], 0.1))], W)
                for s in (-1, 1):
                    b._block(P, m + s * (r + 0.21) - 0.21, m + s * (r + 0.21) + 0.21, G, z, 0.1, W)
                b._block(P, m - 0.22, m + 0.22, z + r - 0.05, 546.1, 0.28, W)
        b.sweep(
            p,
            [(-0.05, 545.85), (0.24, 545.95), (0.3, 546.15), (0.3, 546.3), (0.05, 546.45), (-0.05, 546.45)],
            W,
            least=0.1,
        )
        b.sweep(
            p,
            [
                (-0.05, 549.75),
                (0.25, 549.85),
                (0.3, 550.1),
                (0.22, 550.15),
                (0.22, 550.55),
                (0.4, 550.65),
                (0.62, 550.95),
                (0.92, 551.15),
                (0.95, 551.3),
                (0.3, 551.75),
                (-0.15, 552.2),
            ],
            W,
        )
        b.box(-XL + 0.2, -YL + 0.1, 549.9, XL - 0.2, YL - 0.1, 551.9, W, top=False)
        if b.lod == 0:  # lead on the ledge
            b.sweep(p, [(0.97, 551.33), (0.32, 551.79), (-0.08, 552.2)], 'zinc')
            P, l = b.on_wall(*Wt)
            b._block(P, l / 2 - 1.35, l / 2 + 1.2, 547.6, 549.7, 0.12, W)
            b._block(P, l / 2 - 1.45, l / 2 + 1.3, 549.55, 549.8, 0.35, W)
            b.face(
                [P(l / 2 + u, z, 0.14) for u, z in ((-1.1, 547.85), (0.95, 547.85), (0.95, 549.4), (-1.1, 549.4))],
                'black',
            )


def lattice(b, P, u0, u1, z0, z1, d):
    """Pierced boards under the eaves."""
    b.face([P(u0, z0, d), P(u1, z0, d), P(u1, z1, d), P(u0, z1, d)], 'dark')


def shaft(b):
    E, N, Wt, S = sides(XU, YU)
    p = rect(-XU, -YU, XU, YU)
    top = 563.95
    with b.part('shaft'):
        win = lambda u, z, w=0.62, h=0.8: O(u, z, w, h, depth=0.35, glass='dark', frame=(0.1, 0.04), bars=(1, 1))
        for (a, c), ops, m in (
            (E, [win(YU - 1.35, 561.05), win(YU + 1.15, 561.05)], P1),
            (N, [win(XU + 0.9, 559.95, 0.8, 0.95), win(XU - 3.0, 552.5, 0.8, 1.0)], P1),
            (Wt, [], P1),
            (S, [], P1),
        ):
            b.wall(a, c, 551.6, top, m, ops)
            P, l = b.on_wall(a, c)
            for s in (0, 1):  # the lesenes at the corners with their raised blocks
                u0, u1 = (-0.08, 1.85) if s == 0 else (l - 1.85, l + 0.08)
                b._block(P, u0, u1, 551.6, 562.2, 0.12, W)
            if b.lod == 0 and m and a == N[0]:  # its shutters
                for s in (-1, 1):
                    b._block(
                        P, XU + 0.9 + s * 0.68 - 0.22, XU + 0.9 + s * 0.68 + 0.22, 559.9, 560.95, 0.08, 'window-frame'
                    )
        b.sweep(
            p,
            [
                (-0.05, 561.95),
                (0.12, 562.0),
                (0.16, 562.25),
                (0.3, 562.35),
                (0.36, 562.6),
                (0.48, 562.7),
                (0.5, 562.9),
                (0.1, 562.95),
            ],
            W,
        )
        for sx in (-1, 1):  # the eight-sided corners under the eaves
            for sy in (-1, 1):
                x, y = sx * (XU - 0.42), sy * (YU - 0.42)
                q = ngon(x, y, 2.02)
                prof = [
                    (0.55, 561.55),
                    (0.72, 562.0),
                    (0.78, 562.25),
                    (0.95, 562.35),
                    (1.0, 562.6),
                    (1.14, 562.7),
                    (1.16, 562.9),
                    (1.0, 562.95),
                    (1.0, top),
                ]
                if b.lod < 2:
                    b.rings(
                        [
                            [(x + (u - x) * s, y + (v - y) * s, z) for u, v in q]
                            for s, z in (prof if b.lod == 0 else [prof[0], prof[5], prof[7], prof[8]])
                        ],
                        W,
                        cap0=W,
                    )
                if b.lod == 0:
                    for i in range(8):
                        a, c = q[i], q[(i + 1) % 8]
                        mx, my = (a[0] + c[0]) / 2, (a[1] + c[1]) / 2
                        if abs(mx) > XU + 0.05 or abs(my) > YU + 0.05:
                            P, l = b.on_wall(a, c)
                            lattice(b, P, 0.1, l - 0.1, 563.05, 563.85, 0.02)
        if b.lod < 2:
            for a, c in (E, N, Wt, S):
                P, l = b.on_wall(a, c)
                [lattice(b, P, l / 2 + u - 0.62, l / 2 + u + 0.62, 563.05, 563.85, 0.03) for u in (-2.35, 0, 2.35)]
        b.lod == 2 or b.rings(
            [
                [(x, y, z) for x, y in rect(-r, -s, r, s)]
                for r, s, z in ((XU - 0.1, YU - 0.1, 563.86), (6.95, 6.93, 564.0))
            ],
            'wood',
        )


def roof(b):
    with b.part('roof'):
        e = [(6.95, 6.93, 564.0), (7.02, 7.0, 564.02), (7.02, 7.0, 564.16)]
        b.rings([[(x, y, z) for x, y in rect(-r, -s, r, s)] for r, s, z in e], CU)
        prof = BELL if b.lod == 0 else BELL[::2] + BELL[-1:] if b.lod == 1 else [BELL[0], BELL[3], BELL[7], BELL[-1]]
        b.rings([[(x, y, z) for x, y in rect(-r, -r, r, r)] for r, z in prof], ROOF, 35)
        if b.lod == 2:
            b.face([(x, y, 564.0) for x, y in rect(-6.95, -6.93, 6.95, 6.93)][::-1], 'wood')
    if b.lod == 2:
        return
    with b.part('dormers'):  # east and west: white stone, a curved gable, an urn
        for t in (90, -90):
            with b.at(turn=t):
                y = -5.2
                g = [
                    (1.0, 567.95),
                    (0.72, 568.3),
                    (0.35, 568.5),
                    (0, 568.55),
                    (-0.35, 568.5),
                    (-0.72, 568.3),
                    (-1.0, 567.95),
                ]
                b.wall(
                    (-0.8, y),
                    (0.8, y),
                    565.4,
                    567.75,
                    'limestone',
                    [O(0.8, 566.0, 0.95, 1.75, 'arch', 0.3, 'dark', sill=(0.1, 0.12, 0.12))],
                    [(0.8 + u * 0.8, z - 0.12) for u, z in g],
                )
                for s in (-1, 1):
                    q = [(s * 0.8, y, 565.4), (s * 0.8, -3.0, 565.4), (s * 0.8, -3.0, 567.8), (s * 0.8, y, 567.8)]
                    b.face(q if s > 0 else q[::-1], 'limestone')
                f = [(u * 1.15, z) for u, z in g]
                for (u, z), (v, w) in zip(f, f[1:]):
                    b.face([(u, y - 0.18, z), (u, -2.6, z), (v, -2.6, w), (v, y - 0.18, w)], 'zinc')
                    b.face(
                        [(u, y - 0.18, z - 0.2), (u, y - 0.18, z), (v, y - 0.18, w), (v, y - 0.18, w - 0.2)],
                        'limestone',
                    )
                    b.face(
                        [(u, y - 0.18, z - 0.2), (v, y - 0.18, w - 0.2), (v, -3.0, w - 0.2), (u, -3.0, z - 0.2)],
                        'limestone',
                    )
                for s in (-1, 1):
                    q = [
                        (s * 1.15, y - 0.18, 567.75),
                        (s * 1.15, -3.0, 567.75),
                        (s * 1.15, -3.0, 567.95),
                        (s * 1.15, y - 0.18, 567.95),
                    ]
                    b.face(q if s > 0 else q[::-1], 'limestone')
                    b.box(s * 0.98 - 0.2, y - 0.1, 565.4, s * 0.98 + 0.2, y + 0.5, 566.35, 'limestone')
                    b.box(s * 0.92 - 0.24, y - 0.16, 567.55, s * 0.92 + 0.24, y + 0.4, 567.8, 'limestone', bottom=True)
                if b.lod == 0:
                    b.box(-0.22, -4.75, 568.3, 0.22, -4.3, 568.75, 'limestone')
                    b.urn(0, -4.52, 568.7, 0.95, 'copper')


def lantern(b):
    R8 = lambda r, z: [
        (
            r * math.cos(math.pi / 8 + math.tau * i / 8) / math.cos(math.pi / 8),
            r * math.sin(math.pi / 8 + math.tau * i / 8) / math.cos(math.pi / 8),
            z,
        )
        for i in range(8)
    ]
    sq = lambda r, z: [(x, y, z) for x, y in rect(-r, -r, r, r)]
    with b.part('lantern'):
        b.rings(
            [sq(r, z) for r, z in ((1.6, 571.7), (1.5, 572.0), (1.4, 572.5), (1.4, 572.75))][:: b.pick(1, 3, 3)],
            CU,
            cap1=CU,
        )
        b.rings(
            [sq(r, z) for r, z in ((1.47, 572.7), (1.47, 573.45), (1.55, 573.5), (1.55, 573.62))][:: b.pick(1, 3, 3)],
            TIMBER,
            cap0=TIMBER,
            cap1=TIMBER,
        )
        if b.lod == 2:
            b.box(-1.4, -1.4, 573.5, 1.4, 1.4, 576.3, 'dark')
        else:
            for sx in (-1, 1):
                for sy in (-1, 1):
                    b.box(sx * 1.22 - 0.17, sy * 1.22 - 0.17, 573.5, sx * 1.22 + 0.17, sy * 1.22 + 0.17, 575.7, TIMBER)
            for a, c in sides(1.39, 1.39):
                P, l = b.on_wall(a, c)
                b.lod or [
                    b.beam(P(l / 2 + s * 1.05, 574.9, -0.18), P(l / 2 + s * 0.42, 575.6, -0.18), 0.12, 0.14, TIMBER)
                    for s in (-1, 1)
                ]
        b.rings([sq(1.46, 575.6), sq(1.5, 576.4)], TIMBER, cap0=TIMBER)
        b.rings([sq(1.5, 576.38), sq(1.66, 576.42), sq(1.66, 576.5)], CU, cap0=None)
        # the skirt from square to eight sides, then the needle
        o = R8(1.26, 577.15)
        c = [(1.66, 1.66), (-1.66, 1.66), (-1.66, -1.66), (1.66, -1.66)]
        for i in range(4):  # corner i stands at 45 + 90 i degrees
            k = (*c[i], 576.5)
            n = (*c[(i + 1) % 4], 576.5)
            p, q, r = o[(2 * i) % 8], o[(2 * i + 1) % 8], o[(2 * i + 2) % 8]
            b.face([k, q, p], CU)
            b.face([k, n, r, q], CU)
        prof = [
            (1.26, 577.15),
            (1.13, 577.9),
            (1.0, 579.0),
            (0.82, 580.3),
            (0.6, 582.1),
            (0.4, 583.9),
            (0.24, 585.7),
            (0.13, 587.6),
            (0.07, 589.5),
        ]
        b.rings(
            [R8(r, z) for r, z in (prof if b.lod == 0 else prof[::4] if b.lod == 1 else [prof[0], prof[4], prof[8]])],
            CU,
            cap1=CU,
        )
        b.ball(0, 0, 589.68, 0.24, 'gold', 10)
        b.lathe(0, 0, [(0.05, 589.7), (0.03, 591.3), (0, 591.62)], 'gold', 6)
        if b.lod == 0:
            b.hull(
                [(0.05, y, z) for y in (-0.02, 0.02) for z in (590.75, 591.2)]
                + [(-0.55, y, z) for y in (-0.02, 0.02) for z in (590.85, 591.1)],
                'gold',
            )
            b.hull(
                [
                    (x, y, z)
                    for y in (-0.02, 0.02)
                    for x, z in ((0.05, 590.8), (0.05, 591.15), (0.9, 590.85), (0.75, 591.1))
                ],
                'gold',
            )
    if b.lod:
        return
    with b.part('bell'):  # the hours' bell and Hans von Thann, who strikes it
        b.lathe(
            0.15,
            0.25,
            [(0.78, 574.25), (0.7, 574.4), (0.56, 574.8), (0.48, 575.2), (0.3, 575.36), (0, 575.4)],
            'copper',
            20,
        )
        b.lathe(0.15, 0.25, [(0, 574.4), (0.72, 574.25), (0.78, 574.25)], 'dark', 20)
        b.box(0.0, 0.1, 575.35, 0.3, 0.4, 575.7, TIMBER)
        b.statue(0.75, -0.75, 573.6, 1.75, 'gold', 60, arms=1)
        b.beam((0.85, -0.55, 575.0), (0.8, 0.1, 574.85), 0.07, 0.07, 'gold')
        b.ball(0.8, 0.12, 574.85, 0.13, 'gold', 8)


def turret(b):
    x, y, n = 6.85, -3.05, 8
    ring = lambda r, z: [(x + u, y + v, z) for u, v in circle(0, 0, r, n, math.pi / 8)]
    with b.part('stair turret'):
        prof = [
            (1.42, G),
            (1.42, 541.4),
            (1.36, 541.5),
            (1.36, 549.75),
            (1.5, 549.9),
            (1.5, 550.05),
            (1.42, 550.1),
            (1.42, 551.05),
            (1.6, 551.25),
            (1.64, 551.38),
        ]
        b.rings([ring(r, z) for r, z in (prof if b.lod == 0 else [prof[0], prof[-1]])], W)
        cap = [(1.64, 551.38), (1.2, 551.75), (0.85, 552.1), (0.5, 552.6), (0.24, 553.2), (0.12, 553.8)]
        b.rings([ring(r, z) for r, z in (cap if b.lod == 0 else [cap[0], cap[2], cap[-1]])], 'slate', cap1='slate')
        b.lod or b.finial(x, y, 553.75, 0.9, 'copper', 0.1)
        if b.lod < 2:
            p = circle(x, y, 1.42, n, math.pi / 8)
            q = circle(x, y, 1.36, n, math.pi / 8)
            for i in range(n):
                if (p[i][0] + p[(i + 1) % n][0]) / 2 < x - 0.6:
                    continue
                P, l = b.on_wall(p[i], p[(i + 1) % n])
                b.face(
                    [P(l / 2 + u, z, 0.02) for u, z in ((-0.17, 550.2), (0.17, 550.2), (0.17, 551.0), (-0.17, 551.0))],
                    'dark',
                )
                if i in (0, 7) and b.lod == 0:
                    P, l = b.on_wall(q[i], q[(i + 1) % n])
                    [
                        b.face(
                            [
                                P(l / 2 + u, z, 0.02)
                                for u, z in ((-0.13, z0), (0.13, z0), (0.13, z0 + 1.05), (-0.13, z0 + 1.05))
                            ],
                            'dark',
                        )
                        for z0 in ((543.9,) if i else (546.0,))
                    ]


def ring_face(b, P, u, z, r0, r1, d, mat, n=36, tone=None):
    """A flat ring (or disc, r0 = 0) on a wall."""
    n = b.pick(n, 16)
    at = lambda r, i: P(u + r * math.cos(math.tau * i / n), z + r * math.sin(math.tau * i / n), d)
    if r0 == 0:
        b.face([at(r1, i) for i in range(n)], mat, tone=tone)
    else:
        [b.face([at(r0, i), at(r1, i), at(r1, i + 1), at(r0, i + 1)], mat, tone=tone) for i in range(n)]


NUMBERS = {
    1: 'I',
    2: 'II',
    3: 'III',
    4: 'IIII',
    5: 'V',
    6: 'VI',
    7: 'VII',
    8: 'VIII',
    9: 'IX',
    10: 'X',
    11: 'XI',
    12: 'XII',
}


def numerals(b, P, u, z, r0, r1, d, mat, hours=12):
    """Roman numerals standing on a ring, their feet to the middle."""
    k = r1 - r0
    names = NUMBERS if hours == 12 else {i: NUMBERS[(i - 1) % 12 + 1] for i in range(1, 25)}
    for h, s in names.items():
        a = math.tau * h / hours + (0 if hours == 12 else math.pi)
        up = (math.sin(a), math.cos(a))
        right = (up[1], -up[0])
        widths = {'I': 0.2, 'V': 0.5, 'X': 0.5}
        total = sum(widths[c] for c in s) * k
        x = -total / 2

        def bar(x0, t0, x1, t1, w):
            q = [(x0 - w, t0), (x0 + w, t0), (x1 + w, t1), (x1 - w, t1)]
            b.face(
                [
                    P(u + right[0] * p * 1 + up[0] * (r0 + t * k), z + right[1] * p + up[1] * (r0 + t * k), d)
                    for p, t in q
                ],
                mat,
            )

        for c in s:
            w = widths[c] * k
            m = x + w / 2
            e = 0.055 * k
            if c == 'I':
                bar(m, 0, m, 1, e)
            elif c == 'V':
                bar(m, 0, m - w * 0.36, 1, e)
                bar(m, 0, m + w * 0.36, 1, e)
            else:
                bar(m - w * 0.36, 0, m + w * 0.36, 1, e)
                bar(m + w * 0.36, 0, m - w * 0.36, 1, e)
            x += w


def hand(b, P, u, z, angle, r0, r1, w, d, mat='gold', head=None):
    a = math.radians(angle)
    up = (math.sin(a), math.cos(a))
    t = (up[1], -up[0])
    at = lambda r, s: P(u + up[0] * r + t[0] * s, z + up[1] * r + t[1] * s, d)
    b.face([at(r0, -w), at(r1, -w * 0.6), at(r1, w * 0.6), at(r0, w)][::-1], mat)
    if head and b.lod == 0:  # a sun or a moon, a star in the middle
        c, r, n = head
        b.face(
            [
                P(
                    u + up[0] * c + (r if i % 2 == 0 else r * 0.6) * math.cos(math.tau * i / (2 * n)),
                    z + up[1] * c + (r if i % 2 == 0 else r * 0.6) * math.sin(math.tau * i / (2 * n)),
                    d + 0.03,
                )
                for i in range(2 * n)
            ],
            mat,
        )


def dials(b):
    E, N, Wt, S = sides(XU, YU)
    near = b.lod == 0
    with b.part('dials'):
        P, l = b.on_wall(*E)
        u, z = l / 2, 557.1  # the east dial: black, gold rings and numerals
        ring_face(b, P, u, z, 0, 3.1, 0.1, 'black')
        ring_face(b, P, u, z, 3.03, 3.14, 0.13, 'gold')
        if near:
            ring_face(b, P, u, z, 2.36, 2.43, 0.12, 'gold')
            numerals(b, P, u, z, 2.5, 2.96, 0.13, 'gold')
            hand(b, P, u, z, 155, -2.3, 2.5, 0.05, 0.2, head=(1.75, 0.5, 10))
            hand(b, P, u, z, 335, 1.7, 2.3, 0.14, 0.2)
            hand(b, P, u, z, 97, -1.9, 1.95, 0.05, 0.24)
        else:
            hand(b, P, u, z, 155, -2.3, 2.5, 0.12, 0.2)
            hand(b, P, u, z, 97, -1.9, 1.95, 0.1, 0.24)
        if near:
            ring_face(b, P, u, z, 0, 0.3, 0.28, 'gold', 12)
            star(b, P, u, z, 0.52, 0.26, 'gold')
        if near:  # garland and the head in its cartouche
            for s in (-1, 1):
                path = [(2.65, 554.55), (2.35, 553.75), (1.75, 553.25), (1.1, 553.45), (0.45, 554.05)]
                b.tube([P(u + s * p, q, 0.08) for p, q in path], 0.17, W, 7)
                b.beam(P(u + s * 2.72, 554.8, 0.1), P(u + s * 2.72, 552.65, 0.1), 0.26, 0.24, W)
                b._block(P, u + s * 2.3 - 0.42, u + s * 2.3 + 0.42, 560.0, 560.5, 0.12, W)
            ring_face(b, P, u, 552.98, 0, 0.62, 0.22, W, 14)
            ring_face(b, P, u, 552.98, 0, 0.42, 0.27, W, 12, -22)
            b.ball(XU + 0.3, 0, 553.0, 0.24, W, 8)
        P, l = b.on_wall(*Wt)
        u, z = l / 2, 557.2  # the west dial, painted: a dark ring round an ochre field
        ring_face(b, P, u, z, 0, 3.05, 0.03, 'black', tone=40)
        ring_face(b, P, u, z, 0, 2.25, 0.05, 'molasse', tone=-30)
        if near:
            numerals(b, P, u, z, 2.38, 2.95, 0.05, P1)
            star(b, P, u, z, 0.55, 0.26, 'gold')
            hand(b, P, u, z, 17, -1.9, 2.3, 0.06, 0.18, head=(1.6, 0.48, 10))
            hand(b, P, u, z, 197, 1.6, 2.25, 0.16, 0.18)
            hand(b, P, u, z, 150, -1.6, 1.6, 0.05, 0.22)
        else:
            hand(b, P, u, z, 17, -1.9, 2.3, 0.12, 0.18)
        # the astronomical dial over the arch, and beside it the figures that play before each hour
        P, l = b.on_wall((XL, -YL), (XL, YL))
        u, z = l / 2 + 0.1, 548.15
        b._block(P, u - 1.85, u + 1.85, 546.4, 549.9, 0.08, P1, tone=-25)
        ring_face(b, P, u, z, 0, 1.76, 0.14, 'black')
        ring_face(b, P, u, z, 0, 1.36, 0.17, 'brick')
        if near:
            ring_face(b, P, u, z, 1.72, 1.79, 0.18, 'gold')
            ring_face(b, P, u, z, 1.35, 1.41, 0.18, 'gold')
            numerals(b, P, u, z, 1.43, 1.7, 0.16, 'gold', 24)
            ring_face(b, P, u - 0.05, z + 0.1, 0.62, 0.98, 0.2, 'slate')
            ring_face(b, P, u - 0.05, z + 0.1, 0.95, 1.0, 0.22, 'gold')
            ring_face(b, P, u + 0.1, z - 0.02, 0, 0.6, 0.21, 'slate', 20, 25)
            ring_face(b, P, u + 0.1, z - 0.02, 0.55, 0.62, 0.23, 'gold')
            hand(b, P, u, z, 40, -0.9, 1.55, 0.04, 0.27, head=(1.1, 0.2, 8))
            hand(b, P, u, z, 75, -0.4, 1.0, 0.035, 0.29)
    with b.part('figure play'):
        y0 = 2.68
        oct_ = lambda k, w: [
            (XL + 0.02, y0 - w),
            (XL + 0.02 + k, y0 - w * 0.6),
            (XL + 0.02 + k, y0 + w * 0.6),
            (XL + 0.02, y0 + w),
        ]
        lv = [(0.15, 0.12, 546.55), (0.3, 0.3, 546.85), (0.75, 0.72, 547.3), (0.75, 0.72, 547.5)]
        b.rings([[(*q, z) for q in oct_(k, w)] for k, w, z in lv], W, closed=False, cap0=W, cap1=W)
        b.rings(
            [
                [(*q, z) for q in oct_(k, w)]
                for k, w, z in ((0.75, 0.72, 549.2), (0.85, 0.8, 549.35), (0.5, 0.62, 549.8), (0.42, 0.5, 550.35))
            ][:: b.pick(1, 3)],
            W,
            closed=False,
            cap0=W,
            cap1=W,
        )
        b.rings([[(*q, z) for q in oct_(0.4, 0.55)] for z in (547.45, 549.25)], 'dark', closed=False)
        if near:
            for q in oct_(0.72, 0.68)[1:3]:
                b.box(q[0] - 0.08, q[1] - 0.08, 547.4, q[0] + 0.08, q[1] + 0.08, 549.3, W)
            b.box(XL, y0 - 0.55, 548.35, XL + 0.62, y0 + 0.55, 548.42, W, bottom=True)
            for i, (dy, z, h, m) in enumerate(
                (
                    (-0.32, 547.5, 0.5, 'gold'),
                    (0, 547.5, 0.55, 'red'),
                    (0.32, 547.5, 0.5, 'gold'),
                    (0.02, 548.42, 0.75, 'gold'),
                )
            ):
                b.lathe(
                    XL + 0.58,
                    y0 + dy,
                    [
                        (0.11, z),
                        (0.08, z + h * 0.45),
                        (0.12, z + h * 0.72),
                        (0.05, z + h * 0.8),
                        (0.08, z + h * 0.9),
                        (0, z + h),
                    ],
                    m,
                    7,
                )


def star(b, P, u, z, r, d, mat):
    b.face(
        [
            P(
                u + (r if i % 2 == 0 else r * 0.42) * math.cos(math.tau * i / 16),
                z + (r if i % 2 == 0 else r * 0.42) * math.sin(math.tau * i / 16),
                d,
            )
            for i in range(16)
        ],
        mat,
    )
