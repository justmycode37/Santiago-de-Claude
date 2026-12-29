"""Bahnhof Olten: the station on its island between the tracks. The house of 1856 with the clock in its gable, the long block at the north end, the low shops
between them, the platform roof along track 4 and the platform hall, two vaults of steel 203 m long with raised skylights.

Measured: swissSURFACE3D (the hall's vaults, skylights, roofs), swissBUILDINGS3D 3.0 (outlines), SWISSIMAGE. Windows after photos of the west front and of the hall;
the hall's twenty bays are counted in photos.
Own frame: x along the island towards the south, y towards the hall; the house's west front looks to −y. The hall runs a third of a degree askew to the house.
Heights: platforms 397.0, low roofs 401.5, eaves of the house 409.75, its ridge 413.75, valley of the hall 406.2, crowns 410.4.
Not known: the shop fronts under the low roofs."""

import math

IGNORE = [
    ([(-120, 8.6), (86, 8.6), (86, 48.5), (-120, 48.5)], 411.2, 440, 'wires and birds over the hall'),
    (
        [(-125, -16), (30, -16), (30, -7.0), (-125, -7.0)],
        402.75,
        409,
        'masts of the overhead line at the edge of the platform roof',
    ),
    ([(-2, -9), (4, -9), (4, -4), (-2, -4)], 413.2, 420, 'the flag'),
]
from kit.build import Opening as O, rect
from kit.station import slab, dial, rim, hip

W, S, M, G = 'plaster', 'molasse', 'steel', 396.4
X0, X1, Y0, Y1 = -21.4, 22.5, -7.7, 7.87  # the house
GX, GW = 1.4, 5.3  # its gable: middle, half the width
WEST = [
    (8.06, 406.15),
    (8.7, 406.7),
    (9.6, 407.3),
    (10.5, 407.8),
    (11.5, 408.25),
    (12.5, 408.6),
    (13.55, 408.82),
    (14.6, 409.0),
    (16.5, 409.13),
    (18.4, 409.0),
    (19.45, 408.8),
    (20.5, 408.55),
    (21.5, 408.15),
    (22.5, 407.65),
    (23.5, 407.1),
    (24.8, 406.22),
]
EAST = [
    (24.8, 406.22),
    (25.5, 406.55),
    (26.5, 407.15),
    (27.5, 407.65),
    (28.5, 408.05),
    (29.5, 408.4),
    (30.5, 408.65),
    (31.9, 408.92),
    (33.3, 409.15),
    (34.8, 409.22),
    (36.4, 409.15),
    (37.7, 409.0),
    (38.5, 408.8),
    (39.5, 408.52),
    (40.5, 408.2),
    (41.5, 407.85),
    (42.5, 407.4),
    (43.5, 406.85),
    (44.5, 406.25),
    (45.5, 405.65),
    (46.5, 404.95),
    (48.2, 403.8),
]
SKY = [
    [(13.55, 409.55), (14.9, 409.98), (16.5, 410.38), (18.1, 409.98), (19.45, 409.5)],
    [(31.9, 409.55), (33.3, 410.03), (34.8, 410.43), (36.3, 410.03), (37.7, 409.55)],
]
H0, H1, K0, K1 = -118.6, 84.0, -110.4, 75.9  # the hall's ends, the skylights'
RIM = [
    (22.3, -13.8, -7.65),
    (-21.4, -13.55, -7.55),
    (-58.2, -13.3, -7.2),
    (-79.3, -11.75, -5.75),
    (-94.3, -9.7, -3.4),
    (-110.4, -7.1, -0.7),
    (-123.4, -4.2, 2.45),
]  # the platform roof: x, edge, wall
NORTH = [(-79.25, -5.8), (-79.1, 8.0), (-129.3, 9.0), (-129.3, 3.8), (-107.8, -1.35)]


def build(b):
    with b.at(0, 0, 0, -0.345):
        hall(b)
    house(b)
    north(b)
    shops(b)
    platform_roof(b)


# -- the hall


def thin(c, n):
    return [c[0]] + [p for i, p in enumerate(c[1:-1], 1) if i % n == 0] + [c[-1]]


def sheet(b, c, x0, x1, t, mat, under=None):
    """A vault over the curve c (y, z), t thick."""
    b.rings(
        [[(x, y, z) for y, z in c] + [(x, y, z - t) for y, z in c[::-1]] for x in (x1, x0)], mat, 24, cap0=mat, cap1=mat
    )


def hall(b):
    with b.part('hall'):
        for c, sky in ((WEST, SKY[0]), (EAST, SKY[1])):
            i, j = [y for y, z in c].index(sky[0][0]), [y for y, z in c].index(sky[-1][0])
            n = b.pick(1, 2, 4)
            for p in (c[: i + 1], c[j:]):
                sheet(b, thin(p, n), H0, H1, 0.14, 'zinc')
            for x0, x1 in ((H0, K0), (K1, H1)):
                sheet(b, thin(c[i : j + 1], b.pick(1, 2, 2)), x0, x1, 0.14, 'zinc')
            q = thin(sky, b.pick(1, 2, 2))
            (y0, z0), (y1, z1) = c[i], c[j]
            b.rings(
                [
                    [(x, y, z) for y, z in q]
                    + [(x, y1, z1 - 0.14), (x, y1 - 0.12, z1 - 0.14)]
                    + [(x, y, z - 0.12) for y, z in q[::-1]]
                    + [(x, y0 + 0.12, z0 - 0.14), (x, y0, z0 - 0.14)]
                    for x in (K1, K0)
                ],
                'glass-roof',
                24,
                cap0='zinc',
                cap1='zinc',
            )
    with b.part('hall-frame'):
        n = 20
        xs = [H0 + 0.5 + (H1 - H0 - 1) * i / n for i in range(n + 1)]
        for k, x in enumerate(xs):
            if k % b.pick(1, 2, 20):
                continue
            for y, top in ((8.75, 406.3), (24.8, 406.0), (47.5, 403.9)):
                r = 0.17 if b.lod < 2 else 0.25
                b.box(x - r, y - r, G, x + r, y + r, top, M)
                if b.lod == 0:
                    for s in (-1, 1):
                        b.beam((x, y, top - 1.6), (x + s * 1.5, y, top - 0.2), 0.1, 0.12, M, caps=False)
            if b.lod:
                continue
            for c, w in ((WEST, 0.12), (EAST, 0.12)):
                p = [q for i, q in enumerate(c) if i % 2 == 0 or i == len(c) - 1]
                b.rings(
                    [
                        [(xx, y, z - 0.1) for y, z in p] + [(xx, y, z - 0.55) for y, z in p[::-1]]
                        for xx in (x + w, x - w)
                    ],
                    M,
                    24,
                    cap0=M,
                    cap1=M,
                )
                b.beam(
                    (x, p[0][0] + 0.3, p[0][1] - 0.45), (x, p[-1][0] - 0.3, p[-1][1] - 0.45), 0.06, 0.06, M, caps=False
                )
        if b.lod < 2:
            for y, z in ((8.75, 406.1), (24.8, 405.75), (47.5, 403.8)):
                b.beam((H0 + 0.3, y, z), (H1 - 0.3, y, z), 0.2, 0.45, M)
    with b.part('hall-glass'):  # the glazed screen over the low roofs
        for x0, x1 in ((-78.8, X0 - 0.4), (X1 + 0.5, H1 - 0.6)):
            b.box(x0, 8.38, 402.75, x1, 8.5, 406.3, 'glass-wall')
            b.box(x0, 8.3, 402.3, x1, 8.58, 402.75, M, bottom=True)


# -- the house with the clock


def house(b):
    xs = [GX + 2.9 * k for k in (-1, 0, 1)]
    right = [20.2 - 2.9 * i for i in range(5)][::-1]
    left = [-18.9 + 3.2 * i for i in range(5)]
    f = (0.16, 0.05)

    def bay(b, u, near=True, low=True):
        fr = f if b.lod == 0 else None
        r = [
            O(u, 405.75, 0.95, 1.7, depth=0.2, frame=fr, frame_mat=S, sill=(0.08, 0.1, 0.1) if b.lod == 0 else None),
            O(u, 401.95, 0.95, 2.15, depth=0.2, frame=fr, frame_mat=S),
        ]
        return r + ([O(u, 397.0, 1.25, 3.3, depth=0.3, glass='dark')] if low else [])

    def shutters(b, a, c, u, w=0.95):
        if b.lod:
            return
        for z, h in ((405.75, 1.7), (401.95, 2.15)):
            for s in (-1, 1):
                m = u + s * (w / 2 + 0.17 + 0.25)
                b.block(a, c, m - 0.24, m + 0.24, z, z + h, 0.07, 'copper')

    with b.part('house'):
        P = Y0 - 0.25
        front = [((X0, Y0), (GX - GW, Y0), left), ((GX - GW, P), (GX + GW, P), xs), ((GX + GW, Y0), (X1, Y0), right)]
        for a, c, at in front:
            g = a[1] == P
            ops = [q for x in at for q in bay(b, x - a[0])]
            b.wall(a, c, G, 409.5 if g else 409.0, W, ops, gable=[(GW, 412.1)] if g else None)
            for x in at:
                shutters(b, a, c, x - a[0])
        for s in (-1, 1):
            q = [(GX + s * GW, P, G), (GX + s * GW, Y0, G), (GX + s * GW, Y0, 409.5), (GX + s * GW, P, 409.5)]
            b.face(q if s > 0 else q[::-1], W)
        l = Y1 - Y0
        for a, c, k in (((X1, Y0), (X1, Y1), 1), ((X0, Y1), (X0, Y0), -1)):
            ops = [q for u in (3.1, l - 2.8) for q in bay(b, u if k > 0 else l - u)]
            m = l / 2 + 0.2 * k
            ops += [
                O(m, 404.9, 2.2, 2.55, depth=0.2, frame=f if b.lod == 0 else None, frame_mat=S)
                if k > 0
                else O(m, 405.75, 1.0, 1.7, depth=0.2, frame=f if b.lod == 0 else None, frame_mat=S),
                O(m, 401.95, 1.9 if k > 0 else 1.0, 2.15, depth=0.2, frame=f if b.lod == 0 else None, frame_mat=S),
                O(m, 397.0, 1.6, 3.3, depth=0.3, glass='dark'),
            ]
            b.wall(a, c, G, 409.0, W, ops)
            for u in (3.1, l - 2.8):
                shutters(b, a, c, u if k > 0 else l - u)
            if k > 0 and b.lod < 2:
                b.block(a, c, m - 1.6, m + 1.6, 404.6, 404.8, 1.15, S)
                b.lod or b.rail(
                    [
                        (X1 + 0.05, Y0 + m - 1.55),
                        (X1 + 1.1, Y0 + m - 1.55),
                        (X1 + 1.1, Y0 + m + 1.55),
                        (X1 + 0.05, Y0 + m + 1.55),
                    ],
                    404.8,
                    1.0,
                    'white-metal',
                    step=0.5,
                )
        b.wall(
            (X1, Y1),
            (X0, Y1),
            G,
            409.0,
            W,
            [
                q
                for x in right + xs + left
                for q in (
                    O(X1 - x, 402.3, 0.95, 1.95, depth=0.2, frame=f if b.lod == 0 else None, frame_mat=S),
                    O(X1 - x, 397.0, 1.3, 3.0, depth=0.3, glass='dark'),
                )
            ],
        )
        if b.lod < 2:  # the ground floor is of stone
            for a, c in (((X1, Y1), (X0, Y1)),):
                b.block(a, c, 0, X1 - X0, 401.0, 401.3, 0.08, S)
        ring = [(GX + GW, Y0), (X1, Y0), (X1, Y1), (X0, Y1), (X0, Y0), (GX - GW, Y0)]
        rim(
            b,
            ring,
            b.pick(
                ((0, 408.55), (0.06, 408.6), (0.06, 409.1), (0.2, 409.2), (0.3, 409.42), (0.72, 409.5), (0.75, 409.77)),
                ((0, 408.7), (0.1, 409.1), (0.72, 409.5), (0.75, 409.77)),
                ((0, 409.0), (0.75, 409.77)),
            ),
            S,
        )
    P = Y0 - 0.25
    with b.part('house-roof'):
        x0, x1, y0, y1 = X0 - 0.75, X1 + 0.75, Y0 - 0.75, Y1 + 0.75
        z = lambda y: 409.77 + 3.95 * (y - y0) / -y0
        e, n = 409.77, P + 0.03
        for q in (
            [(x0, y0, e), (GX - 5.9, y0, e), (GX - 5.9, n, z(n)), (GX - 5.9, 0, 413.72), (-13.1, 0, 413.72)],
            [
                (GX + 5.9, y0, e),
                (x1, y0, e),
                (14.7, 0, 413.72),
                (GX + 5.9, 0, 413.72),
                (GX + 5.9, n, z(n)),
            ],  # round the gable
            [(GX - 5.9, n, z(n)), (GX + 5.9, n, z(n)), (GX + 5.9, 0, 413.72), (GX - 5.9, 0, 413.72)],
            [(x1, y0, e), (x1, y1, e), (14.7, 0, 413.72)],
            [(x1, y1, e), (x0, y1, e), (-13.1, 0, 413.72), (14.7, 0, 413.72)],
            [(x0, y1, e), (x0, y0, e), (-13.1, 0, 413.72)],
        ):
            b.face(q, 'slate')
        b.hull(
            [
                (GX - 5.75, P + 0.05, 409.75),
                (GX + 5.75, P + 0.05, 409.75),
                (GX, P + 0.05, 412.55),
                (GX, -2.3, 412.55),
                (GX - 5.75, P + 0.6, 409.75),
                (GX + 5.75, P + 0.6, 409.75),
            ],
            'slate',
        )
        for s in (-1, 1):  # the cornice of the gable
            b.hull(
                [
                    (GX + s * u, y, z)
                    for y in (P - 0.72, P + 0.11)
                    for u, z in ((0, 412.66), (0, 412.15), (6.0, 409.76), (6.0, 409.3), (5.3, 409.3))
                ],
                S,
            )
        dial(b, (GX - GW, P), (GX + GW, P), GW, 410.6, 0.72, 0.1, 0.0, (10, 9))
        if b.lod < 2:
            for x, y, w, z in ((-8.3, -1.9, 1.1, 414.3), (-4.75, 1.85, 1.1, 414.3), (21.55, 5.95, 0.5, 413.8)):
                b.box(x - w, y - w * 0.7, 410.5, x + w, y + w * 0.7, z, W)


# -- the block at the north end, the shops between, the roof along track 4


def north(b):
    with b.part('north'):
        r = NORTH
        for a, c in zip(r, r[1:] + r[:1]):
            l = math.dist(a, c)
            n = max(1, round(l / 3.6))
            us = [l * (i + 0.5) / n for i in range(n)]
            hallside = l > 40
            fr = (0.14, 0.05) if b.lod == 0 else None
            b.wall(
                a,
                c,
                G,
                407.9,
                W,
                [
                    q
                    for u in us
                    for q in (
                        O(u, 402.75, 1.0, 1.85, depth=0.2, frame=fr, frame_mat=S),
                        O(u, 405.65, 0.8, 1.2, depth=0.2, frame=fr, frame_mat=S),
                        O(u, 397.7, 1.1, 2.75, 'segment' if hallside else 'rect', depth=0.25, frame=fr, frame_mat=S),
                    )
                ][: 3 * n],
            )
            if b.lod < 2:
                b.block(a, c, 0, l, 405.05, 405.25, 0.07, S)
        e = [(-78.55, -6.55), (-78.55, 8.75), (-130.0, 9.65), (-130.0, 3.35), (-109.3, -1.75)]
        b.hull(
            [(x, y, z) for x, y in e for z in (407.85, 408.05)]
            + [(-86.0, 2.1, 409.4), (-126.3, 6.1, 409.35), (-107, 3.7, 409.4)],
            'copper-brown',
        )
        if b.lod < 2:
            b.box(-107.6, 3.0, 408.5, -106.4, 4.2, 411.5, W)


def shops(b):
    with b.part('shops'):
        o = lambda l, n, top: [
            O(l * (i + 0.5) / n, 397.0, l / n - 0.7, top - 397.0, depth=0.25, glass='dark') for i in range(n)
        ]
        for x0, x1, y0, top, n in (
            (-40.8, X0 + 0.05, -7.25, 402.6, 5),
            (-79.2, -40.8, -5.75, 401.65, 10),
        ):  # flat roofs
            b.wall((x0, y0), (x1, y0), G, top, S, o(x1 - x0, n, 400.3))
            b.wall((x1, 8.3), (x0, 8.3), G, top, S, o(x1 - x0, n, 400.3))
            b.flat([(x0, y0), (x1, y0), (x1, 8.3), (x0, 8.3)], top, 'gravel')
        b.face([(-40.8, 8.3, 401.6), (-40.8, -7.25, 401.6), (-40.8, -7.25, 402.6), (-40.8, 8.3, 402.6)], S)
        b.face([(-40.8, -7.25, G), (-40.8, -5.75, G), (-40.8, -5.75, 402.6), (-40.8, -7.25, 402.6)][::-1], S)
        if b.lod < 2:
            b.box(-38.4, 2.3, 402.5, -37.2, 4.4, 403.7, 'zinc')
            b.box(-34.6, -2.2, 402.5, -33.4, -0.6, 403.6, 'zinc')
        ring = rect(-72.0, -3.75, -46.7, 4.95)  # the dark house on top of them
        for a, c in zip(ring, ring[1:] + ring[:1]):
            l = math.dist(a, c)
            n = round(l / 3.2)
            b.wall(
                a,
                c,
                401.6,
                405.15,
                'wood-dark',
                [
                    O(l * (i + 0.5) / n, 402.6, 1.05, 1.4, depth=0.15, frame=(0.1, 0.04) if b.lod == 0 else None)
                    for i in range(n)
                ],
            )
        sec = [(-4.3, 404.98), (5.5, 404.98), (5.5, 405.12), (0.55, 406.1), (-4.3, 405.15)]
        b.rings(
            [[(x, y, z) for y, z in sec] for x in (-72.35, -46.35)],
            'copper-brown',
            cap0='copper-brown',
            cap1='copper-brown',
        )


def platform_roof(b):
    with b.part('platform-roof'):
        r = RIM if b.lod < 2 else [RIM[0], RIM[2], RIM[4], RIM[6]]
        b.rings(
            [[(x, i, 401.7), (x, o, 401.26), (x, o, 400.95), (x, i, 401.35)] for x, o, i in r[::-1]],
            'copper-brown',
            20,
            cap0=M,
            cap1=M,
        )
        if b.lod < 2:
            for k in range(0, 19, b.pick(1, 2)):
                x = 19.5 - 7.6 * k
                o = next(
                    p[1] + (q[1] - p[1]) * (p[0] - x) / (p[0] - q[0]) for p, q in zip(RIM, RIM[1:]) if q[0] <= x <= p[0]
                )
                b.box(x - 0.09, o + 1.0, 395.9, x + 0.09, o + 1.18, 401.1, M)
                if b.lod == 0:
                    for s in (-1, 1):
                        b.beam((x, o + 1.09, 400.2), (x + 1.0 * s, o + 1.09, 401.05), 0.08, 0.1, M, caps=False)
