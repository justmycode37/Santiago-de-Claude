"""Bahnhof St. Gallen (Alexander von Senger, 1911–1913): the main building with its curved front of coupled columns, a wavy cornice with six curved gables
before a barrel roof, corner bays and a steep hipped roof; the long wing with a terrace and a pavilion at its end; and the glass arrival hall
(Giuliani Hönger, 2018) on its columns, with Norbert Möslang's binary clock.

Measured: swissSURFACE3D (the arc: a circle of 50 m, columns every 5.75 m; cornices, roofs, dormers, the glass box), swissBUILDINGS3D 3.0, SWISSIMAGE.
Heights of the windows were read off photos of the square against the measured cornice.
Own frame: x along the square, y away from it; the arc's middle at x 35.55. Heights: square 669.2, terrace 680.2, cornice 687.85, eaves 692.1, ridge 701.3;
wing's ridge 695.6; glass hall 674…684.15.
Not known: the wing's lower storeys and the side towards the tracks (windows in the rhythm of the dormers), what stands under the glass hall."""

import math
from shapely.geometry import Polygon
from kit.build import Opening as O, rect, offset
from kit.station import slab, dial, sbb, rim, hip

S, T, G = 'molasse', 'tile-brown', 668.2
CX, CY, R, STEP = 35.55, 44.3, 50.0, 5.75  # the arc, its columns
X0, X1, W, E, F, B = (
    9.9,
    61.15,
    17.35,
    53.75,
    -2.13,
    19.75,
)  # main building; inner edges of its corner bays; front, side of the tracks
COLS = [STEP * (k - 3) for k in range(7)]
BAYS = [STEP * (k - 2.5) for k in range(6)]
AXES = [7.4 - 3.95 * k for k in range(14)]  # the wing's windows and dormers


def build(b):
    curve(b)
    vault(b)
    bays(b)
    block_roof(b)
    wing(b)
    wing_roof(b)
    glass(b)


def A(u, d=0.0):
    t = u / R
    return (CX + (R + d) * math.sin(t), CY - (R + d) * math.cos(t))


def pair(b, u, z, w, h, gap=0.7, depth=0.3):
    if b.lod:
        return [O(u, z, 2 * w, h, depth=depth)]  # (from afar one window)
    return [O(u - (w + gap) / 2, z, w, h, depth=depth), O(u + (w + gap) / 2, z, w, h, depth=depth)]


def wave(u):
    """1 at the columns, 0 between them."""
    t = abs((u + STEP * 10) % STEP - (0 if (u + STEP * 10) % STEP < STEP / 2 else STEP))
    t = min(1, max(0, (t - 0.75) / 1.1))
    return 1 - t * t * (3 - 2 * t)


def arc(b, d0=0.0, d1=0.0, end=18.75):
    n = b.pick(78, 36, 12)
    return [A(-end + 2 * end * i / n, d0 + (d1 - d0) * wave(-end + 2 * end * i / n)) for i in range(n + 1)]


# -- the curved front


def curve(b):
    with b.part('curve'):
        for u in BAYS:
            a, c = A(u - STEP / 2, -0.8), A(u + STEP / 2, -0.8)
            m = math.dist(a, c) / 2
            b.wall(
                a,
                c,
                G,
                686.9,
                S,
                [
                    O(m, G, 1.9, 672.55 - G, depth=0.7, glass='wood', foot=True),
                    *pair(b, m, 684.2, 1.0, 1.9),
                    O(
                        m,
                        673.4,
                        3.0,
                        9.35,
                        'arch',
                        depth=0.75,
                        plate=0.42,
                        lights=[O(m, 673.9, 2.2, 4.6), O(m, 679.7, 2.2, 2.4, 'arch')],
                    ),
                ],
            )
            if b.lod < 2:
                b._block(b.on_wall(a, c)[0], m - 1.6, m + 1.6, 672.75, 673.05, 0.95, S)
            if b.lod == 0:
                b.block(a, c, m - 1.35, m - 1.05, 671.9, 672.75, 0.5, S)
                b.block(a, c, m + 1.05, m + 1.35, 671.9, 672.75, 0.5, S)
                b.block(a, c, m - 0.3, m + 0.3, 682.8, 683.6, 0.16, S)
        for u in (-18.6, 18.6):  # behind the outer columns
            a, c = A(u - 1.6, -0.8), A(u + 1.6, -0.8)
            b.wall(a, c, G, 686.9, S)
        for u in COLS:
            if b.lod < 2:
                b.prism([A(u - 1.25, -0.9), A(u - 1.25, -0.25), A(u + 1.25, -0.25), A(u + 1.25, -0.9)], G, 686.9, S)
            if b.lod < 2:
                b.prism(
                    [
                        A(u - 1.5, -0.9),
                        A(u - 1.45, 0.25),
                        A(u - 0.8, 0.72),
                        A(u + 0.8, 0.72),
                        A(u + 1.45, 0.25),
                        A(u + 1.5, -0.9),
                    ],
                    G,
                    671.4,
                    S,
                )
            if b.lod == 2:
                b.lathe(*A(u, -0.12), [(0.95, 671.38), (0.95, 686.6)], S, 4, 50)
                continue
            for s in (-1, 1):
                b.lathe(
                    *A(u + 0.56 * s, -0.12),
                    b.pick(
                        [
                            (0.66, 671.38),
                            (0.66, 671.65),
                            (0.56, 671.75),
                            (0.54, 686.0),
                            (0.62, 686.1),
                            (0.62, 686.6),
                            (0.2, 686.62),
                        ],
                        [(0.56, 671.38), (0.56, 686.6)],
                        [(0.56, 671.38), (0.56, 686.6)],
                    ),
                    S,
                    b.pick(13, 6, 4),
                    50,
                )
            if b.lod == 0:
                b.hull(
                    [
                        (*A(u + x, d), z)
                        for x, d, z in (
                            (-0.28, 0.2, 686.5),
                            (0.28, 0.2, 686.5),
                            (-0.25, 0.62, 686.4),
                            (0.25, 0.62, 686.4),
                            (0, 0.6, 685.4),
                            (0, 0.1, 685.3),
                            (-0.26, 0.5, 685.9),
                            (0.26, 0.5, 685.9),
                        )
                    ],
                    S,
                )  # the masks
        if b.lod < 2:
            rim(b, arc(b, -0.8, -0.25), ((0, 683.55), (0.16, 683.62), (0.16, 683.82), (0, 683.92)), S)
        lv = (
            (-0.9, 686.55),
            (0.03, 686.55),
            (0.05, 686.6),
            (0.05, 686.9),
            (0.3, 687.05),
            (0.7, 687.3),
            (0.85, 687.4),
            (0.85, 687.8),
            (-0.35, 687.95),
        )
        rim(b, arc(b, -0.5, 0.35), b.pick(lv, (lv[0], lv[1], lv[3], lv[6], lv[7], lv[8]), (lv[0], lv[6], lv[8])), S)
        p = arc(b, 0.05, 0.05)
        q = arc(b, -1.4, -1.4)
        [b.face([(*v, 687.93) for v in (p[i], p[i + 1], q[i + 1], q[i])], S) for i in range(len(p) - 1)]
    with b.part('balustrade'):
        if b.lod < 2:
            for u in BAYS:
                b.balustrade(
                    [A(u - 1.42, -0.6), A(u + 1.42, -0.6)], 687.93, 1.65, S, closed=False, posts=8, w=0.34, gap=0.42
                )
        if b.lod == 2:
            rim(b, arc(b, -0.5, -0.1), ((0, 687.9), (0, 689.5), (-0.4, 689.5)), S)
        for u in COLS if b.lod < 2 else ():
            o = [
                (-1.5, -0.62),
                (-0.8, 0.08),
                (0.8, 0.08),
                (1.5, -0.62),
                (1.4, -0.95),
                (0.7, -0.35),
                (-0.7, -0.35),
                (-1.4, -0.95),
            ]
            p = [A(u + x, d) for x, d in o]
            b.prism(p, 687.9, 689.35, S)
            b.lod == 0 and b.prism(
                [A(u + x * 1.03, d + (0.1 if i < 4 else -0.08)) for i, (x, d) in enumerate(o)],
                689.33,
                689.68,
                S,
                bottom=True,
            )
    with b.part('gables'):
        for u in BAYS:
            a, c = A(u - 2, -1.15), A(u + 2, -1.15)
            m = math.dist(a, c) / 2
            h = [
                (1.62, 687.9),
                (1.62, 689.75),
                (1.5, 690.2),
                (1.12, 690.4),
                (0.98, 691.0),
                (0.72, 691.75),
                (0.42, 692.2),
                (0.4, 692.55),
                (0.16, 692.75),
                (0.12, 693.1),
            ]
            h = b.pick(h, [h[0], h[2], h[4], h[6], (0, 693.1)], [h[0], h[2], (0, 693.1)])
            o = [
                (m + 0.52 * math.cos(math.tau * i / k), 690.95 + 0.76 * math.sin(math.tau * i / k))
                for k in [b.pick(14, 6, 3)]
                for i in range(k)
            ]
            g = Polygon([(m + x, z) for x, z in h] + [(m - x, z) for x, z in h[::-1] if x], [o] if b.lod < 2 else [])
            if b.lod == 2:
                P, _ = b.on_wall(a, c)
                b.face([P(x, z, 0) for x, z in g.exterior.coords[:-1]], S)
                b.face(
                    [P(m + x, z, d) for x, z, d in ((1.6, 690.2, 0), (-1.6, 690.2, 0), (0, 691.5, -2.2))][::-1], 'slate'
                )
                continue
            slab(b, a, c, g, -0.35, 0.0, S, back=b.lod == 0)
            if b.lod < 2:
                P, _ = b.on_wall(a, c)
                b.face([P(x, z, -0.18) for x, z in o], 'glass')
            if b.lod == 0:
                r = [
                    (m + x * k, 690.95 + z * k)
                    for k, x, z in [
                        (1.0, 0.52 * math.cos(math.tau * i / 14), 0.76 * math.sin(math.tau * i / 14)) for i in range(14)
                    ]
                ]
                slab(
                    b,
                    a,
                    c,
                    Polygon([(m + (x - m) * 1.3, 690.95 + (z - 690.95) * 1.22) for x, z in r], [r]),
                    0.0,
                    0.1,
                    S,
                    back=False,
                )
                for s in (-1, 1):
                    slab(
                        b,
                        a,
                        c,
                        [
                            (
                                m + s * 1.25 + 0.42 * math.cos(math.tau * i / 10),
                                690.0 + 0.42 * math.sin(math.tau * i / 10),
                            )
                            for i in range(10)
                        ],
                        -0.35,
                        0.12,
                        S,
                    )
            t = [
                (-1.0, 688.0),
                (1.0, 688.0),
                (1.0, 690.3),
                (0.62, 691.4),
                (0.3, 691.95),
                (0, 692.1),
                (-0.3, 691.95),
                (-0.62, 691.4),
                (-1.0, 690.3),
            ]
            t = [(m + x, z) for x, z in (t if b.lod == 0 else [t[i] for i in (0, 1, 2, 5, 8)])]
            slab(b, a, c, t, -2.6, -0.3, 'slate', front=False)


def vault(b):
    with b.part('vault'):
        f = [
            (-0.95, 687.9),
            (-1.0, 688.8),
            (-1.15, 689.7),
            (-1.45, 690.7),
            (-1.9, 691.85),
            (-2.4, 692.65),
            (-3.0, 693.3),
            (-3.7, 693.82),
            (-4.5, 694.15),
            (-5.7, 694.35),
        ]
        f = b.pick(f, f[::2] + f[-1:], [f[0], f[3], f[6], f[9]])
        end = 18.9
        n = b.pick(26, 13, 6)
        us = [-end + 2 * end * i / n for i in range(n + 1)]
        P = [[(*A(u, d), z) for u in us] for d, z in f]
        P.append([(x, 3.7, 694.75) for x, y, z in P[-1]])
        b.rings(P, 'slate', 30, closed=False)
        for i, s in ((0, -1), (-1, 1)):
            q = [r[i] for r in P] + [(P[-1][i][0], 3.7, 687.9)]
            b.face(q[::-1] if s > 0 else q, 'slate')


# -- the corner bays, the sides, the roof


def bays(b):
    tall = lambda u, w=2.27: [
        O(u, 671.6, w, 6.5, depth=0.4),
        O(u, 679.6, w, 2.4, depth=0.4),
        *pair(b, u, 683.95, 0.95, 1.95, 0.5),
    ]
    lun = lambda u: O(u, 688.55, 1.9, 0.95, 'arch', depth=0.25)
    with b.part('corner-bays'):
        for a, c in (((X0, F), (W, F)), ((E, F), (X1, F))):
            b.wall(a, c, G, 686.95, S, tall(3.7))
            b.wall(a, c, 686.9, 690.15, S, [lun(3.7)])
        a, c = (X1, F), (X1, B)
        u = [2.6 + 4.17 * i for i in range(5)]
        b.wall(a, c, G, 686.95, S, [q for v in u for q in tall(v, 1.5)])
        b.wall(a, c, 686.9, 690.15, S, [lun(v) for v in u])
        a, c = (X1, B), (X0, B)
        u = [2.56 + 5.125 * i for i in range(10)]
        b.wall(
            a,
            c,
            G,
            686.95,
            S,
            [
                q
                for v in u
                for q in (
                    O(v, 669.2, 2.2, 3.4, depth=0.4),
                    O(v, 675.4, 2.2, 5.4, 'arch', depth=0.4),
                    O(v, 683.95, 2.2, 1.95, depth=0.3),
                )
            ],
        )
        b.wall(a, c, 686.9, 690.15, S, [lun(v) for v in u])
        b.wall((X0, B), (X0, F), G, 690.15, S)
        b.wall((W, F), (W, 3), G, 690.15, S)
        b.wall((E, 3), (E, F), G, 690.15, S)
        lv = (
            (0, 686.55),
            (0.1, 686.6),
            (0.1, 686.9),
            (0.4, 687.1),
            (0.78, 687.36),
            (0.84, 687.4),
            (0.84, 687.8),
            (0, 687.93),
        )
        lv = b.pick(lv, (lv[0], lv[2], lv[5], lv[6], lv[7]), (lv[0], lv[5], lv[7]))
        w, e = [(X0, B), (X0, F), (W, F), (W, F + 1.2)], [(E, F + 1.2), (E, F), (X1, F), (X1, B), (X0, B)]
        for p in (w, e):
            rim(b, p, lv, S)
            rim(
                b,
                p,
                b.pick(
                    ((0, 690.0), (0.16, 690.1), (0.16, 690.35), (-0.9, 690.5)),
                    ((0, 690.0), (0.16, 690.35), (-0.9, 690.5)),
                    ((0, 690.1), (-0.9, 690.5)),
                ),
                S,
            )
            if b.lod < 2:
                rim(b, p[:3] if p is w else p[1:], ((0, 683.4), (0.14, 683.45), (0.14, 683.65), (0, 683.72)), S)
        if b.lod < 2:
            for a, c in (((X0, F), (W, F)), ((E, F), (X1, F)), ((X1, F), (X1, B))):
                l = math.dist(a, c)
                b.block(a, c, 0.0, l, G, 671.35, 0.12, S)
    with b.part('signs'):
        a, c = (E, F), (X1, F)
        dial(b, a, c, 0.95, 678.8, 0.55, 0.45, -0.05, (11, 57))
        sbb(b, a, c, 2.5, 678.55, 0.5, 0.2, back=0.05)


def block_roof(b):
    with b.part('block-roof'):
        r = rect(X0 + 0.85, F + 0.85, X1 - 0.5, B - 0.6)
        b.rings(
            [[(*q, z) for q in offset(r, d)] for d, z in ((0, 690.3), (0, 691.75), (0.22, 691.85), (0.22, 692.1))], S
        )
        x0, y0, x1, y1 = r[0][0] - 0.22, r[0][1] - 0.22, r[2][0] + 0.22, r[2][1] + 0.22
        hip(b, [(x0, y0, x1, y1, 692.1), (13.5, 2.4, 57.2, 15.3, 694.0), (19.5, 8.8, 51.2, 8.84, 701.3)], T)
        if b.lod < 2:
            for x in (19.5, 51.2):
                b.lathe(
                    x,
                    8.82,
                    [
                        (0.5, 700.5),
                        (0.5, 701.0),
                        (0.32, 701.5),
                        (0.36, 702.1),
                        (0.5, 702.25),
                        (0.2, 702.6),
                        (0.05, 702.75),
                        (0.02, 703.05),
                    ],
                    'copper',
                    b.pick(10, 6),
                    40,
                )
        if b.lod == 0:
            b.box(24.1, 12.0, 696.5, 24.8, 12.7, 701.6, S)
            b.box(7.95, 9.7, 692.5, 8.45, 10.1, 696.25, S)
            b.beam((5.5, 13.9, 692.5), (5.5, 13.9, 697.6), 0.08, 0.08, 'steel')
            b.box(-28.6, 12.2, 693.0, -27.9, 13.5, 696.85, S)
        if b.lod == 0:
            b.box(10.9, 8.8, 692.5, 13.6, 10.4, 694.0, S)
            b.box(35.6, 10.8, 698.0, 36.6, 12.2, 699.6, 'slate')


# -- the wing with its terrace and the pavilion at its end

PX0, PX1, PF, UF = -61.2, -46.1, -1.16, 4.35


def wing(b):
    stack = lambda u: [q for z, h in ((670.3, 2.7), (674.9, 2.2)) for q in pair(b, u, z, 1.05, h, 0.45)]
    up = lambda u: [q for z, h in ((681.15, 2.0), (684.3, 1.85)) for q in pair(b, u, z, 1.05, h, 0.45)]
    with b.part('wing'):
        a, c = (PX1, -0.33), (X0, -0.33)
        ax = [x - PX1 for x in AXES]
        b.wall(a, c, G, 679.75, S, [q for u in ax for q in stack(u)])
        rim(b, [a, c], ((0, 679.4), (0.15, 679.5), (0.2, 679.95), (0, 680.05)), S)
        b.rings(
            [[(PX1, -0.33, z), (X0, -0.33, z)] for z in (680.0, 681.15)]
            + [[(PX1, 0.02, z), (X0, 0.02, z)] for z in (681.15, 680.1)],
            S,
            closed=False,
        )
        b.flat(rect(PX1, -0.33, X0, UF + 0.05), 680.18, 'gravel')
        a, c = (PX1, UF), (X0, UF)
        b.wall(a, c, 680.0, 687.2, S, [q for u in ax for q in up(u)])
        b.wall((PX0, PF), (PX1, PF), G, 687.2, S, [q for u in (3.6, 7.55, 11.5) for q in stack(u) + up(u)])
        b.wall((PX1, PF), (PX1, UF), G, 687.2, S)
        b.wall((PX0, B), (PX0, PF), G, 687.2, S, [q for u in (1.8, 5.65, 9.5, 13.4, 17.3) for q in stack(u) + up(u)])
        b.wall(
            (X0, B),
            (PX0, B),
            G,
            687.2,
            S,
            [
                O(X0 - x, z, 2.2, h, depth=0.4)
                for x in AXES + [-49.8, -53.7, -57.6]
                for z, h in ((670.3, 2.7), (674.9, 2.2), (681.15, 2.0), (684.3, 1.85))
            ],
        )
        p = [(PX0, B), (PX0, PF), (PX1, PF), (PX1, UF), (12.0, UF), (12.0, B)]
        rim(
            b,
            p,
            b.pick(
                ((0, 686.75), (0.1, 686.8), (0.1, 687.05), (0.6, 687.35), (0.72, 687.42), (0.75, 687.86)),
                ((0, 686.8), (0.72, 687.42), (0.75, 687.86)),
                ((0, 686.9), (0.75, 687.86)),
            ),
            S,
            closed=True,
        )
        if b.lod < 2:
            rim(b, [(PX0, B), (PX0, PF), (PX1, PF)], ((0, 679.4), (0.12, 679.5), (0.12, 679.9), (0, 680.0)), S)


def far_dormer(b, x, y, face):
    with b.at(x, y, 687.95, -face):
        w, h, t = 0.63, 1.85, 2.6
        b.face([(w, 0, 0), (-w, 0, 0), (-w, 0, h), (w, 0, h)], 'slate')
        b.face([(0.45, 0.03, 0.25), (-0.45, 0.03, 0.25), (-0.45, 0.03, 1.5), (0.45, 0.03, 1.5)], 'glass')
        b.face([(w, 0, h), (-w, 0, h), (-w, -t, h), (w, -t, h)], 'slate')
        b.face([(w, 0, 0), (w, 0, h), (w, -t, h)], 'slate')
        b.face([(-w, 0, h), (-w, 0, 0), (-w, -t, h)], 'slate')


def wing_roof(b):
    with b.part('wing-roof'):
        o = [
            (PX0 - 0.755, PF - 0.755),
            (PX1 + 0.755, PF - 0.755),
            (PX1 + 0.755, UF - 0.755),
            (24.0, UF - 0.755),
            (24.0, B + 0.755),
            (PX0 - 0.755, B + 0.755),
        ]
        i = offset(o, -1.3)
        b.rings([[(*q, 687.86) for q in o], [(*q, 688.55) for q in i]], T)
        b.roof(i, 688.55, 45.6, T)
    with b.part('dormers'):
        if b.lod == 2:
            return
        far = AXES + [-49.8, -53.7, -57.6]
        for x, y, f in (
            [(x, UF + 0.12, 180) for x in AXES]
            + [(x, PF + 0.12, 180) for x in far[-3:]]
            + [(x, B - 0.15, 0) for x in far]
            + [(PX0 + 0.12, y, 270) for y in (2.9, 6.9, 11.0, 15.1)]
        ):
            if b.lod:
                far_dormer(b, x, y, f)
                continue
            b.dormer(x, y, f, 687.95, 1.25, 1.6, 2.6, 'slate', 'slate', 'round', over=0.05, win=(0.95, 1.3), bars=None)
        if b.lod == 0:
            for x in AXES:
                b.dormer(x, 8.3, 180, 691.95, 0.85, 0.85, 1.2, 'slate', 'slate', 'eye', over=0.08)
                b.dormer(x, 15.8, 0, 691.95, 0.85, 0.85, 1.2, 'slate', 'slate', 'eye', over=0.08)


# -- the glass arrival hall


def glass(b):
    x0, x1, y0, y1, z0, z1 = 66.0, 88.42, -9.35, 16.8, 674.0, 684.12
    with b.part('glass-hall'):
        b.prism(rect(x0, y0, x1, y1), z0, z1, 'glass-wall', top='white-metal', bottom='white-metal')
        if b.lod < 2:
            b.rings(
                [
                    [(*q, z) for q in offset(rect(x0, y0, x1, y1), d)]
                    for d, z in ((-0.03, 674.02), (-0.03, 673.75), (0.12, 673.75), (0.12, 674.05), (-0.03, 674.05))
                ],
                'white-metal',
            )
        b.box(72.2, -5.6, G, 80.0, 13.0, z0 + 0.05, 'glass-wall', top=False)
        for x in (69.6, 84.6):
            for y in (-7.0, 1.0, 9.0):
                b.lathe(x, y, [(0.36, G), (0.36, z0 + 0.05)], 'steel', b.pick(12, 6, 4), 50)
        a, c = (x0, y0), (x1, y0)
        if b.lod == 0:  # the clock: circles, crosses, squares
            n = 12
            ring = lambda u, z, r, m, t=0.0: Polygon(
                [(u + r * math.cos(math.tau * i / m + t), z + r * math.sin(math.tau * i / m + t)) for i in range(m)],
                [
                    [
                        (u + 0.72 * r * math.cos(math.tau * i / m + t), z + 0.72 * r * math.sin(math.tau * i / m + t))
                        for i in range(m)
                    ]
                ],
            )
            for i in range(6):
                u = 6.2 + 1.83 * i
                if i:
                    slab(b, a, c, ring(u, 681.4, 0.46, 16), 0.0, 0.05, 'blue-roof', back=False)
                slab(b, a, c, ring(u, 677.35, 0.6, 4, math.pi / 4), 0.0, 0.05, 'blue-roof', back=False)
                w, l = 0.09, 0.42
                k = [
                    (w, 0),
                    (l + w, l),
                    (l, l + w),
                    (0, w),
                    (-l, l + w),
                    (-l - w, l),
                    (-w, 0),
                    (-l - w, -l),
                    (-l, -l - w),
                    (0, -w),
                    (l, -l - w),
                    (l + w, -l),
                ]
                slab(b, a, c, [(u + x, 679.35 + z) for x, z in k], 0.0, 0.05, 'blue-roof', back=False)
        sbb(b, (80.0, -8.0), (90.0, -8.0), 0.0, 684.55, 0.6, 0.1)
        if b.lod < 2:
            for x in (80.4, 82.4, 84.4):
                b.box(x - 0.05, -8.0, z1 - 0.02, x + 0.05, -7.92, 684.8, 'steel')
