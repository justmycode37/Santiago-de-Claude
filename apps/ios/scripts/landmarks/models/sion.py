"""Gare de Sion (around 1960): a high hall with a glazed front of five bays and the clock, low wings on both sides under hipped roofs with wide eaves,
and one concrete canopy that runs round the whole house, over the platform as over the square.

Measured: swissSURFACE3D (roofs, eaves, canopy, dormer, chimneys), swissBUILDINGS3D 3.0 (it has the building only as loose roofs), SWISSIMAGE.
After photos on Wikimedia Commons ("SBB Historic - F 122 01006 002 … 008 - Sion Bahnhofgebaeude", CC BY-SA 4.0): walls, bays, windows, clock, letters.
Own frame: x along the front from the east to the west, front to the Place de la Gare at -y, tracks at +y. Heights: square and platform 490.7, canopy 495.07, eaves of the wings 498.36, of the hall 502.4.
Not known: the shop fronts of the ground floor as they are today, the open passage beside the hall behind its columns."""

from kit.build import Opening as O
from kit.station import dial, sbb, hip

P, C, L, T, G = 'plaster', 'concrete', 'limestone', 'tile-brown', 489.9
CAN = 495.07  # the canopy's top
HALL = (-9.6, 10.4, -7.8, 7.85)
EAST = [(-9.5, 7.45), (-40.75, 7.25), (-40.7, -6.3), (-9.5, -6.05)][
    ::-1
]  # the walls of the wings, counter-clockwise from the front at the hall … seen from above
WEST = [(10.3, -5.85), (62.95, -3.7), (62.5, 7.75), (10.3, 5.55)]
IGNORE = [
    ([(-90, -90), (90, -90), (90, -11), (-90, -11)], 480, 530, 'the square and its neighbours'),
    ([(-90, 12.1), (90, 12.1), (90, 90), (-90, 90)], 480, 530, 'the tracks'),
    (-12, 6.3, -9.2, 8, 'the aerial mast'),
    (-0.6, -0.4, 0.8, 0.8, 'a rod on the ridge'),
    ([(53.9, 0.6), (54.9, 0.6), (54.9, 1.6), (53.9, 1.6)], 502.3, 530, 'a rod on the ridge'),
    ([(-90, -90), (90, -90), (90, 90), (-90, 90)], 480, 494.4, 'people, cars and kiosks under the canopy'),
    ([(66.5, -90), (90, -90), (90, 90), (66.5, 90)], 480, 530, 'the terrace in the west'),
    ([(52, -30), (90, -30), (90, -7), (52, -7)], 480, 530, 'the roof of the bus station'),
]


def build(b):
    hall(b)
    wings(b)
    canopy(b)
    roofs(b)
    things(b)


def fr(b, w=0.12, d=0.06):
    return (w, d) if b.lod == 0 else None


def hall(b):
    x0, x1, y0, y1 = HALL
    a, c = (x0, y0), (x1, y0)
    q, r = (x1, y1), (x0, y1)
    top = 502.1
    bays = [(2.95, 1.4), (6.05, 3.1), (10.0, 3.1), (13.95, 3.1), (17.05, 1.4)]  # middle and width
    with b.part('hall'):
        n = lambda w: 2 if w < 2 else 5
        b.wall(
            a,
            c,
            G,
            top,
            L,
            [
                o
                for u, w in bays
                for o in (
                    (
                        O(u, 495.5, w, 5.6, depth=0.45, bars=(n(w), 1) if b.lod == 0 else None),
                        O(u, 490.75, w, 3.5, depth=0.45, foot=True, bars=(n(w) - 1, 2) if b.lod == 0 else None),
                    )
                    if b.lod < 2
                    else (O(u, 495.5, w, 5.6, depth=0.2),)
                )
            ],
        )
        us = [1.55 + 2.11 * i for i in range(9)]
        b.wall(
            q,
            r,
            G,
            top,
            P,
            [
                o
                for u in us
                for o in (
                    O(u, 495.75, 1.15, 1.7, depth=0.3, frame=fr(b)),
                    O(u, 499.15, 1.15, 2.1, depth=0.3, frame=fr(b)),
                )
            ]
            + [
                O(u, 490.75, 3.0, 3.1, depth=0.4, foot=True, bars=(3, 1) if b.lod == 0 else None)
                for u in (3.2, 8.0, 12.8, 17.0)
            ]
            if b.lod < 2
            else [],
        )
        for p, s in (((x1, y0), (x1, y1)), ((x0, y1), (x0, y0))):
            b.wall(p, s, G, top, L)
        if b.lod < 2:
            for u in (1.88, 4.075, 8.025, 11.975, 15.925, 18.12):
                b.block(a, c, u - 0.2, u + 0.2, 495.1, 501.45, 0.16, C)  # the frame of the great window
            b.block(a, c, 1.68, 18.32, 501.1, 501.45, 0.17, C)
            for u, w in bays:
                b.box(x0 + u - w / 2, y0 + 0.2, 498.05, x0 + u + w / 2, y0 + 0.47, 498.45, 'white-metal')
        if b.lod == 0:
            for i in range(10):
                u = us[0] - 1.055 + 2.11 * i
                b.block(q, r, u - 0.07, u + 0.07, 495.1, 501.9, 0.1, C)
        dial(b, a, c, 10.0, 499.55, 0.98, b.pick(0.12, 0.3), 0.35, (4, 24))


def side(b, a, c, n, z=495.75, h=1.7, w=0.98, bay=2.9, open_to=None, low=True, margin=1.0):
    """A wall of a wing: a row of small windows above the canopy, wide openings between piers below it."""
    from math import dist

    l = dist(a, c)
    if b.lod == 2:
        b.wall(a, c, 494.8, 498.0, P)
        b.wall(a, c, G, 494.8, C)
        return
    up = [
        O(
            margin + (l - 2 * margin) * (i + 0.5) / n,
            z,
            w,
            h,
            depth=0.25,
            frame=fr(b),
            frame_mat=C,
            bars=(2, 1) if b.lod == 0 else None,
        )
        for i in range(n)
    ]
    b.wall(a, c, 494.8, 498.0, P, up)
    u0, u1 = open_to or (0.0, 0.0)
    lo = []
    for s, e in ((0.0, u0), (u1, l)) if open_to else ((0.0, l),):
        if e - s < 1.5:
            continue
        k = max(1, round((e - s - 1.0) / bay))
        g = (e - s - 1.0) / k
        pts = [s + 0.5 + g * (i + 0.5) for i in range(k)]
        p, q = at(a, c, s / l), at(a, c, e / l)
        b.wall(
            p,
            q,
            G,
            494.8,
            C,
            [
                O(
                    u - s,
                    491.55 if i % 4 != 1 else 490.75,
                    g - 0.62,
                    2.8 if i % 4 != 1 else 3.6,
                    depth=0.3,
                    bars=(2, 1) if b.lod == 0 else None,
                    foot=i % 4 == 1,
                )
                for i, u in enumerate(pts)
            ]
            if low
            else [],
        )


def at(a, c, t):
    return (a[0] + (c[0] - a[0]) * t, a[1] + (c[1] - a[1]) * t)


def wings(b):
    with b.part('east-wing'):
        p, q, r, s = (-40.7, -6.3), (-9.5, -6.05), (-9.5, 7.45), (-40.75, 7.25)
        side(b, p, q, 18)
        side(b, r, s, 18)
        side(b, s, p, 6, w=1.35, bay=3.6)
    with b.part('west-wing'):
        p, q, r, s = WEST
        hole = (0.0, 18.0)  # the open passage beside the hall
        side(b, p, q, 30, open_to=hole)
        side(b, r, s, 30, open_to=(52.2 - 18.0, 52.25))
        side(b, q, r, 5, w=1.35, bay=3.6)
        if b.lod < 2:
            a0, a1, c0, c1 = p, at(p, q, 18.0 / 52.7), s, at(s, r, 18.0 / 52.25)
            i0, i1, j0, j1 = (a0[0], a0[1] + 2.6), (a1[0], a1[1] + 2.6), (c0[0], c0[1] - 2.6), (c1[0], c1[1] - 2.6)
            b.wall(
                i0, i1, G, 494.75, C, [O(1.5 + 3.0 * i + 0.7, 490.75, 2.4, 3.3, depth=0.2, foot=True) for i in range(5)]
            )
            b.wall(
                j1, j0, G, 494.75, C, [O(1.5 + 3.0 * i + 0.7, 490.75, 2.4, 3.3, depth=0.2, foot=True) for i in range(5)]
            )
            b.wall(i1, a1, G, 494.75, C)
            b.wall(c1, j1, G, 494.75, C)  # (its ends)
            b.face([(*a0, 494.8), (*i0, 494.8), (*i1, 494.8), (*a1, 494.8)], C)
            b.face([(*j0, 494.8), (*c0, 494.8), (*c1, 494.8), (*j1, 494.8)], C)
            for i in range(4):
                for u, v, o in ((a0, a1, 0.3), (c0, c1, -0.3)):
                    X, Y = at(u, v, (i + 0.95) / 4.3)
                    b.lathe(X, Y + o, [(0.24, G), (0.24, 494.85)], C, b.pick(12, 6), 60)


def canopy(b):
    with b.part('canopy'):
        p = [
            (-44.1, -9.3),
            (-12.7, -9.12),
            (-12.6, -10.78),
            (13.4, -10.6),
            (13.32, -9.0),
            (66.2, -6.8),
            (65.5, 12.0),
            (-44.1, 11.82),
        ]
        if b.lod == 2:
            b.prism(p, 494.7, CAN, C, top=C, bottom=C)
            return
        from kit.build import offset

        i = offset(p, -0.05, closed=True)
        b.rings(
            [
                [(*q, z) for q in r]
                for r, z in (
                    (offset(p, -1.6, closed=True), 494.5),
                    (p, 494.8),
                    (p, CAN + 0.06),
                    (i, CAN + 0.06),
                    (i, CAN),
                )
            ],
            C,
            cap0=C,
            cap1='gravel',
        )


def roofs(b):
    def eaves(walls, edge, low, top, inner, ridge, z):
        f = lambda r, h: [(*q, h) for q in r]
        rows = [f(walls, low), f(edge, top - 0.2)]
        b.rings(rows, 'wood-dark')
        b.rings([f(edge, top - 0.2), f(edge, top)], 'zinc')
        b.rings([f(edge, top), f(inner, top + 0.03)], 'zinc')
        b.rings([f(inner, top + 0.03), f(ridge, z)], T, cap1=T)

    with b.part('east-roof'):
        eaves(
            [(-40.7, -6.3), (-9.5, -6.05), (-9.5, 7.45), (-40.75, 7.25)],
            [(-41.65, -7.2), (-9.5, -6.9), (-9.5, 8.45), (-41.7, 8.15)],
            497.9,
            498.36,
            [(-40.9, -6.35), (-9.5, -6.1), (-9.5, 7.6), (-40.95, 7.35)],
            [(-34.35, 0.62), (-9.5, 0.7), (-9.5, 0.75), (-34.35, 0.67)],
            501.58,
        )
    with b.part('west-roof'):
        eaves(
            WEST,
            [(10.3, -6.72), (63.85, -4.62), (63.35, 8.65), (10.3, 6.38)],
            497.9,
            498.36,
            [(10.3, -5.85), (63.05, -3.75), (62.6, 7.85), (10.3, 5.55)],
            [(10.3, -0.2), (56.9, 1.75), (56.9, 1.8), (10.3, -0.15)],
            501.6,
        )
        if b.lod < 2:  # the long flat dormer towards the tracks
            a, c = (53.6, 6.6), (40.2, 6.05)
            n = 8
            b.wall(
                a,
                c,
                498.6,
                500.3,
                P,
                [
                    O(1.0 + 1.63 * i, 499.05, 0.95, 1.0, depth=0.2, bars=(2, 1) if b.lod == 0 else None)
                    for i in range(n)
                ],
            )
            q, r = (53.45, 3.0), (40.05, 2.45)
            b.wall(q, a, 498.6, 500.3, P)
            b.wall(c, r, 498.6, 500.3, P)
            b.prism([(40.0, 2.5), (53.4, 3.05), (53.8, 6.95), (40.0, 6.4)], 500.28, 500.52, 'zinc', bottom=True)
    with b.part('hall-roof'):
        x0, x1, y0, y1 = HALL
        f = lambda d: (x0 - d, y0 - d, x1 + d, y1 + d)
        hip(b, [(*f(0.0), 501.95), (*f(0.9), 502.2)], C)
        hip(b, [(*f(0.9), 502.2), (*f(0.9), 502.36), (*f(0.12), 502.42)], 'zinc')
        hip(b, [(*f(0.12), 502.42), (-2.1, -0.4, 2.7, -0.3, 503.24)], T)


def things(b):
    with b.part('chimneys'):
        if b.lod == 2:
            return
        for x, y, w, h in (
            (43.7, -0.6, 0.35, 1.0),
            (47.2, -2.4, 0.3, 1.0),
            (51.8, -2.3, 0.45, 1.2),
            (56.6, -2.3, 0.3, 1.0),
        ):
            b.box(x - w, y - w, 498.9, x + w, y + w, 499.9 + h, 'granite', bottom=False)
    with b.part('sign'):
        a, c = (-12.6, -10.75), (13.4, -10.57)
        sbb(b, a, c, 17.6, 495.25, 0.7, 0.12, 1.7, ('CFF',), -0.1, foot=494.95)
