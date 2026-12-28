"""Bahnhof Brig: a long house of three storeys under a hipped roof, its middle carried up by one storey, a forebuilding with the clock in a round
gable over the entrance, dormers, the old low wing in the west and beside it the hall of glass.

Measured: swissSURFACE3D (roofs, dormers, decks, clock gable, canopy), swissBUILDINGS3D (walls), SWISSIMAGE.
After photos on Wikimedia Commons: openings, cornices, pilasters, clock (several authors, CC BY-SA).
Not known: the side towards the tracks under the platform roof (windows in the rhythm of the front), the back of the low wing."""

import math
from shapely.geometry import Polygon
from kit.build import Opening as O, rect
from kit.station import dial, hip, rim, sbb, slab

W, S, L, T, Z, D = 'plaster', 'limestone', 'granite', 'slate', 'zinc', 'steel'
G = 671.3
X, F, K, P, PX = 38.1, -6.35, 8.75, -10.25, 19.5  # the house: ±X, front, back; the forebuilding: its front and ±PX
IGNORE = [
    ([(-90, 9.75), (90, 9.75), (90, 80), (-90, 80)], 500, 800, 'platforms, their roofs and wires'),
    ([(-90, 8.3), (-38.7, 8.3), (-38.7, 20), (-90, 20)], 500, 800, 'platform roof'),
    ([(39.2, -80), (90, -80), (90, 80), (39.2, 80)], 500, 800, 'the houses next door'),
    ([(-90, -90), (90, -90), (90, -14.2), (-90, -14.2)], 500, 800, 'the square'),
    ([(19.8, -15), (39.3, -15), (39.3, -6.6), (19.8, -6.6)], 672.4, 679, 'parasols'),
    ([(-90, -15), (-6.6, -15), (-6.6, -10.9), (-90, -10.9)], 672.4, 679, 'stalls, signs, people'),
    ([(-90, -15), (-52, -15), (-52, -9.25), (-90, -9.25)], 672.4, 679, 'parasols'),
    ([(-90, -15), (-73.9, -15), (-73.9, 12), (-90, 12)], 500, 800, 'trees'),
    ([(1.5, 1), (2.6, 1), (2.6, 2.5), (1.5, 2.5)], 693.7, 700, 'aerial'),
]
WING = (21.9, 25.35, 28.7, 32.1, 35.65)


def build(b):
    house(b)
    front(b)
    clock(b)
    entrance(b)
    roof(b)
    dormers(b)
    low(b)
    glass(b)


def key(b, a, c, u, z):
    if b.lod == 0:
        b.block(a, c, u - 0.13, u + 0.13, z - 0.12, z + 0.52, 0.24, S)


def first(b, a, c, us, dress=True):
    """Tall round-headed windows of the first floor, with their panels."""
    for u in us:
        key(b, a, c, u, 682.1)
        if b.lod == 0 and dress:
            b.block(a, c, u - 0.98, u + 0.98, 677.95, 678.6, 0.08, S)
    return [
        O(
            u,
            679.0,
            1.4,
            3.1,
            'arch',
            depth=0.28,
            frame=(0.32, 0.09) if b.lod == 0 else None,
            frame_mat=S,
            bars=(2, 3) if b.lod == 0 else None,
        )
        for u in us
    ]


def upper(b, us, z=684.95, h=1.8, head='cornice'):
    return [
        O(
            u,
            z,
            0.95,
            h,
            depth=0.22,
            frame=(0.2, 0.06) if b.lod == 0 else None,
            frame_mat=S,
            head=head if b.lod == 0 else None,
            bars=(2, 2) if b.lod == 0 else None,
        )
        for u in us
    ]


def ground(b, us):
    return [
        O(u, 673.4, 1.45, 2.95, 'segment', depth=0.35, bars=(2, 2) if b.lod == 0 else None, bar_mat='wood') for u in us
    ]


def tier(b, a, c, us, top=688.0, z1=676.9, low=True, up=True):
    """A piece of front: ground floor in grey stone, first floor with round heads, second floor."""
    b.wall(a, c, G, 677.4, L, ground(b, us) if low else [])
    b.wall(a, c, 677.4, top, W, first(b, a, c, us) + (upper(b, us) if up else []))


def bands(b, path, closed=False, top=True):
    rim(b, path, ((0, 677.3), (0.12, 677.36), (0.18, 677.7), (0, 677.82)), S, closed)
    if b.lod == 0 and top:
        rim(b, path, ((0, 683.4), (0.1, 683.45), (0.2, 683.85), (0, 683.95)), S, closed)


def pilaster(b, a, c, u, z0=677.8, z1=683.4, w=0.7, d=0.12):
    if b.lod < 2:
        b.block(a, c, u - w / 2, u + w / 2, z0, z1, d, S)


def house(b):
    with b.part('wings'):
        for s in (-1, 1):
            a, c = ((-X, F), (-PX, F)) if s < 0 else ((PX, F), (X, F))
            us = [X - x for x in WING][::-1] if s < 0 else [x - PX for x in WING]
            tier(b, a, c, us if s > 0 else [X - x for x in WING], 687.9)
            pilaster(b, a, c, 0.4 if s < 0 else X - PX - 0.4)
        a, c = (X, F), (X, K)
        v = (2.3, 5.6, 10.0, 12.7)
        tier(b, a, c, v, 687.9)
        for u in (0.4, 7.8, 14.7):
            pilaster(b, a, c, u)
        a, c = (-X, K), (-X, F)
        b.wall(a, c, G, 687.9, W, upper(b, (2.6, 5.2, 9.4, 12.6)))
        a, c = (X, K), (-X, K)
        us = [
            X - x
            for x in (*WING[::-1], 18, 14.4, 10.8, 7.2, 3.6, 0, -3.6, -7.2, -10.8, -14.4, -18, *[-x for x in WING])
        ]
        b.wall(a, c, G, 687.9, W, first(b, a, c, us, False) + upper(b, us))
        bands(b, [(PX, F), (X, F), (X, K)])
        bands(b, [(-X, F), (-PX, F)])
    with b.part('attic'):  # the raised middle
        x = 13.3
        a, c = (-x, F), (x, F)
        us = [x + q for q in (-11.45, -8.0, -4.55, -0.72, 0.72, 4.35, 7.95, 11.4)]
        b.wall(a, c, 683.9, 691.05, W, upper(b, us) + upper(b, us, 688.4, 1.5, None))
        b.wall((-PX, F), a, 683.9, 687.9, W, upper(b, (1.9, 4.2)))
        b.wall(c, (PX, F), 683.9, 687.9, W, upper(b, (2.0, 4.3)))
        b.wall(c, (x, 1.2), 687.5, 691.05, W)
        b.wall((-x, 1.2), a, 687.5, 691.05, W)
        if b.lod < 2:
            for u in (0.3, 2 * x - 0.3):
                b.block(a, c, u - 0.3, u + 0.3, 683.95, 690.8, 0.07, S)
        e = [(-x - 0.42, 1.3), (-x - 0.42, F - 0.42), (x + 0.42, F - 0.42), (x + 0.42, 1.3)]
        inner = [(-x, 1.3), (-x, F), (x, F), (x, 1.3)]
        b.rings([[(*q, z) for q in p] for p, z in ((inner, 690.75), (e, 691.0), (e, 691.22))], S, closed=False)
        b.face([(*e[1], 691.22), (*e[2], 691.22), (e[2][0], -2.1, 691.47), (e[1][0], -2.1, 691.47)], Z)
        b.face([(e[1][0], -2.1, 691.47), (e[2][0], -2.1, 691.47), (e[2][0], 1.3, 691.5), (e[1][0], 1.3, 691.5)], Z)
        s = [(F - 0.42, 691.22), (1.3, 691.22), (1.3, 691.5), (-2.1, 691.47)]
        b.face([(x + 0.42, *q) for q in s], S)
        b.face([(-x - 0.42, *q) for q in s[::-1]], S)


def front(b):
    with b.part('forebuilding'):
        a, c = (-PX, P), (PX, P)
        u = lambda x: x + PX
        xs = (4.35, 8.0, 11.5, 15.5)
        side = [u(s * x) for s in (-1, 1) for x in xs] + [u(-17.9), u(17.9)]
        doors = [
            O(
                u(x),
                G,
                w,
                5.0,
                'arch',
                depth=0.9,
                glass='dark',
                foot=True,
                frame=(0.3, 0.12) if b.lod == 0 else None,
                frame_mat=L,
            )
            for x, w in ((-4.3, 2.0), (0, 2.4), (4.3, 2.0))
        ]
        b.wall(a, c, G, 677.4, L, ground(b, [u(s * x) for s in (-1, 1) for x in (*xs[1:], 17.9)]) + doors)
        b.wall(a, c, 677.4, 683.9, W, first(b, a, c, sorted(side)) + first(b, a, c, (u(-0.86), u(0.86))))
        for s in (-1, 1):
            p, q = ((-PX, F), a) if s < 0 else (c, (PX, F))
            b.wall(p, q, G, 677.4, L)
            b.wall(p, q, 677.4, 683.9, W, first(b, p, q, (1.95,)))
            pilaster(b, a, c, u(s * 13.5))
            pilaster(b, a, c, u(s * 19.1))
            pilaster(b, a, c, u(s * 2.6), 681.2, 683.4, 0.55, 0.2)
        bands(b, [(-PX, F), a, c, (PX, F)], top=False)
        lv = b.pick(
            ((0, 683.1), (0.15, 683.2), (0.2, 683.5), (0.55, 683.62), (0.6, 683.86), (-0.15, 683.99)),
            ((0, 683.1), (0.2, 683.5), (0.6, 683.86), (-0.15, 683.99)),
            ((0, 683.4), (0.6, 683.86), (-0.15, 683.99)),
        )
        rim(b, [(-PX, F), a, (-1.5, P)], lv, S)
        rim(b, [(1.5, P), c, (PX, F)], lv, S)
        b.flat(rect(-PX + 0.1, P + 0.1, PX - 0.1, F), 683.97, 'gravel')
        if b.lod == 0:
            for s in (-1, 1):
                b.rail([(s * 2.6, P - 0.1), (s * 19.4, P - 0.1), (s * 19.4, F)], 683.95, 0.95, step=1.2)
        if b.lod < 2:
            for s in (-1, 1):
                for x in (2.6, 13.5, 19.35):
                    b.box(s * x - 0.28, P - 0.4, 683.85, s * x + 0.28, P + 0.16, 684.85, S)


def clock(b):
    with b.part('clock'):
        a, c = (-2.0, P), (2.0, P)
        n = b.pick(20, 10, 6)
        R = lambda r: [
            (2 + r * math.cos(math.pi * i / n), 683.85 + r * math.sin(math.pi * i / n)) for i in range(n + 1)
        ]
        slab(b, a, c, R(1.66) + [(0.34, 683.2), (3.66, 683.2)], -0.85, 0.12, W)
        if b.lod < 2:
            slab(
                b,
                a,
                c,
                Polygon(R(1.74) + [(0.26, 683.12), (0.66, 683.12)] + R(1.34)[::-1] + [(3.34, 683.12), (3.74, 683.12)]),
                -0.95,
                0.45,
                S,
            )
        dial(b, a, c, 2.0, 683.9, 0.64, 0.24, time=(7, 35), ring=D)


def entrance(b):
    with b.part('canopy'):  # the glass roof over the doors
        a, b0, z0, z1 = -13.85, P - 0.02, 676.62, 677.42
        x0, x1 = -6.1, 6.2
        b.rings(
            [[(x, y, z) for y, z in ((b0, z1), (a, z0), (a, z0 - 0.1), (b0, z1 - 0.1))] for x in (x0, x1)],
            'glass-roof',
            0,
            cap0=D,
            cap1=D,
        )
        if b.lod < 2:
            b.box(x0 - 0.06, a - 0.08, z0 - 0.22, x1 + 0.06, a + 0.06, z0 + 0.05, D, bottom=True)
            for x in (x0 + 0.06, -2.15, 2.15, x1 - 0.06):
                b.beam((x, b0 + 0.05, z1 - 0.2), (x, a + 0.05, z0 - 0.14), 0.1, 0.16, D, caps=False)
                b.beam((x, b0 + 0.05, 674.9), (x, a + 0.7, z0 - 0.08), 0.1, 0.1, D, caps=False)
            for x in (-5.85, -2.15, 2.15, 5.85):
                b.block((-PX, P), (PX, P), x + PX - 0.28, x + PX + 0.28, G, 676.5, 0.16, L)
        sbb(b, (0.0, a - 0.1), (8.0, a - 0.1), 1.6, 676.75, 0.52, 0.12, foot=676.55)


# -- the roof


def roof(b):
    with b.part('roof'):
        e = (-38.98, -7.12, 38.98, 9.62)
        w = (-X, F, X, K)
        i = lambda d, z: (e[0] + d, e[1] + d, e[2] - d, e[3] - d, z)
        lv = (
            [
                (*w, 687.35),
                (-X - 0.25, F - 0.25, X + 0.25, K + 0.25, 687.6),
                i(0.05, 687.75),
                i(0, 687.98),
                i(0.02, 688.1),
            ]
            if b.lod < 2
            else [(*w, 687.6), i(0, 688.1)]
        )
        b.rings([[(x0, y0, z), (x1, y0, z), (x1, y1, z), (x0, y1, z)] for x0, y0, x1, y1, z in lv], S)
        hip(b, [i(0.02, 688.1), (-30.35, 1.31, 30.4, 1.35, 693.5)], T, 20)
        if b.lod == 0:  # modillions
            for x0, x1 in ((-X, -PX), (-PX, -13.8), (13.8, PX), (PX, X)):
                n = round((x1 - x0) / 0.75)
                for k in range(n):
                    x = x0 + (x1 - x0) * (k + 0.5) / n
                    b.box(x - 0.1, F - 0.62, 687.5, x + 0.1, F - 0.15, 687.72, S, bottom=True)
            for k in range(20):
                y = F + (K - F) * (k + 0.5) / 20
                b.box(X + 0.15, y - 0.1, 687.5, X + 0.72, y + 0.1, 687.72, S, bottom=True)
    with b.part('roof-things'):
        f = lambda y: 688.1 + (y - e[1]) * (693.5 - 688.1) / (1.33 - e[1]) + 0.07
        if b.lod < 2:
            for x0, x1 in ((-23.0, -20.2), (20.6, 23.4)):
                q = [(x0, -1.2), (x1, -1.2), (x1, 1.0), (x0, 1.0)]
                b.rings([[(x, y, f(y) - 0.12) for x, y in q], [(x, y, f(y)) for x, y in q]], D)
                b.face([(x, y, f(y)) for x, y in q], 'glass-roof')
            b.box(20.6, 3.7, 691.0, 21.4, 4.4, 692.8, W)


def dormers(b):
    k = dict(pitch=30, over=0.18, bars=(2, 2))
    with b.part('dormers'):
        for x in [s * v for s in (-1, 1) for v in (21.9, 25.3, 28.65, 32.05)]:
            b.dormer(x, -6.4, 180, 688.45, 1.45, 2.22, 4.1, W, Z, 'gable', win=(0.8, 1.35), **k)
        for y in (0.05, 3.8):
            b.dormer(-38.25, y, 270, 688.45, 1.45, 2.22, 4.4, W, Z, 'gable', win=(0.8, 1.35), **k)
        for x in (-14.95, -8.1, 8.2, 14.85):
            b.dormer(x, 8.75, 0, 688.45, 1.5, 2.2, 4.0, W, Z, 'gable', win=(0.8, 1.35), **k)
        b.dormer(0.05, 8.8, 0, 688.45, 3.1, 1.8, 4.0, W, Z, 'round', win=(2.0, 1.9), bars=(3, 2), over=0.15)
    with b.part('back-dormers'):  # the long ones towards the tracks
        for x0, x1 in ((-32.75, -16.3), (-13.3, -9.75), (-6.35, -2.25), (3.15, 6.65), (10.3, 13.35), (16.7, 33.25)):
            p = [
                (8.5, 688.3),
                (8.5, 690.3),
                (8.72, 690.32),
                (8.72, 690.42),
                (5.75, 690.68),
                (4.6, 690.68),
                (4.6, 688.3),
            ]
            m = [W, Z, Z, Z, Z]
            for j, mat in enumerate(m):
                (y0, z0), (y1, z1) = p[j], p[j + 1]
                b.face([(x0, y0, z0), (x0, y1, z1), (x1, y1, z1), (x1, y0, z0)], mat) if j else None
            a, c = (x1, 8.5), (x0, 8.5)
            l = x1 - x0
            n = max(1, round(l / 1.65))
            b.wall(
                a,
                c,
                688.3,
                690.32,
                W,
                [
                    O(l * (q + 0.5) / n, 688.85, 1.0, 1.1, depth=0.15, bars=(2, 1) if b.lod == 0 else None)
                    for q in range(n)
                ],
            )
            for x in (x0, x1):
                r = [(x, y, z) for y, z in p]
                b.face(r if x == x1 else r[::-1], W)


# -- the low wing and the hall of glass


def low(b):
    with b.part('low-wing'):
        x0, x1, y0, y1 = -52.3, -37.6, -9.4, 8.7
        a, c = (x0, y0), (x1, y0)
        us = (2.3, 5.65, 9.0, 12.35)
        tier(b, a, c, us, 683.4, up=False)
        b.wall(c, (x1, F), G, 677.4, L)
        b.wall(c, (x1, F), 677.4, 683.4, W)
        b.wall((-52.0, 0.1), a, G, 683.4, W)
        b.wall(
            (x1 - 0.5, y1),
            (-72.2, y1),
            G,
            683.6,
            W,
            [O(u, 679.0, 1.4, 3.0, depth=0.25) for u in [2.4 + 3.3 * i for i in range(10)]],
        )
        b.wall((-72.2, y1), (-72.2, 0.1), G, 683.6, W)
        for u in (0.45, x1 - x0 - 0.45):
            pilaster(b, a, c, u, 677.8, 683.3, 0.85, 0.1)
        bands(b, [a, c, (x1, F)], top=False)
        lv = b.pick(
            ((0, 683.05), (0.12, 683.15), (0.18, 683.45), (0.45, 683.55), (0.5, 683.82), (-0.15, 683.94)),
            ((0, 683.05), (0.18, 683.45), (0.5, 683.82), (-0.15, 683.94)),
            ((0, 683.3), (0.5, 683.82), (-0.15, 683.94)),
        )
        rim(b, [(x0, 0.1), a, c, (x1, F)], lv, S)
        b.flat(
            [
                (x0 + 0.1, y0 + 0.1),
                (x1 - 0.1, y0 + 0.1),
                (x1 - 0.1, F),
                (-37.9, F),
                (-37.9, y1),
                (-72.3, y1),
                (-72.3, 0.15),
                (x0 + 0.1, 0.15),
            ],
            683.92,
            'gravel',
        )
        if b.lod < 2:
            rim(
                b,
                [(x1 - 0.4, y1), (-72.2, y1), (-72.2, 0.1)],
                ((0, 683.6), (0.15, 683.65), (0.15, 683.93), (-0.05, 683.95)),
                Z,
            )
        b.hull(
            [
                (x, y, z)
                for x, z in ((-42.1, 683.9), (-42.1, 684.62), (-38.15, 683.9), (-38.15, 685.15))
                for y in (-5.7, 5.2)
            ],
            Z,
        )
        if b.lod < 2:
            b.box(-67.0, 0.9, 683.9, -65.6, 6.2, 685.1, Z)
            b.box(-53.0, 5.5, 683.9, -51.2, 7.6, 685.3, Z) if b.lod == 0 else None
            b.box(-58.6, 1.8, 683.9, -57.4, 3.4, 685.4, Z)


def glass(b):
    with b.part('glass-hall'):
        x0, x1, y0, y1 = -73.7, -52.2, -9.15, 0.2
        q = rect(x0 + 0.35, y0 + 0.35, x1 - 0.1, y1)
        b.prism(q, G, 684.7, 'glass-wall', top=False)
        s = [(y0, 684.75), (y1, 684.55), (y1, 685.15), (y0, 685.47)]
        b.rings([[(x, y, z) for y, z in s] for x in (x0, x1)], Z, 0, cap0=Z, cap1=Z)
        if b.lod == 0:  # posts at the corners, the band over the doors
            b.box(x0 + 0.25, y0 + 0.25, G, x0 + 0.75, y0 + 0.75, 684.8, D, top=False)
            b.box(x1 - 0.55, y0 + 0.25, G, x1 - 0.05, y0 + 0.75, 684.8, D, top=False)
