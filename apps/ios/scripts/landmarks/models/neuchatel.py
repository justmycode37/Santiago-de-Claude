"""Gare de Neuchâtel (1936): three wings of yellow Hauterive stone under steep tiled roofs round a glazed hall, the winged clock over the western front, the low
eastern hall with its rising concrete canopy, and the long roof along the first platform, which belongs to the same surveyed building.

Measured: swissSURFACE3D (roofs, walls, court, canopies), swissBUILDINGS3D 3.0 (outlines), SWISSIMAGE. Windows counted in photos of all three street fronts;
the southern axes fitted to a photo of 1986.
Own frame: x along the street towards the north-east, y towards the tracks; the clock looks to −x. Heights: square 479.4, middle cornice 489.0, eaves 491.4,
ridge 495.9, roof over the court 485.45, eastern hall 483.75, platform roof 483.4–483.8.
Not known: the walls towards the court and under the platform roof (windows assumed)."""

import math
from kit.build import Opening as O, rect
from kit.station import slab, dial, sbb, rim

S, L, T, Z, G = 'molasse', 'limestone-rustic', 'tile-brown', 'zinc', 478.6
XW, XE, YS, YN = -25.35, 25.45, -17.1, 15.7  # the outer walls
IW, IE, IS = -17.5, 17.4, -9.5  # those of the court
E0, R0 = 491.42, 495.93  # eaves and ridge
SM, SP = 4.85, 3.79  # southern windows: the first axis from the west, their spacing
CL = -0.7  # the axis of the clock
IGNORE = [
    (
        [(-25.4, -1.6), (-23.4, -1.6), (-23.4, 0.2), (-25.4, 0.2)],
        495.05,
        500,
        'the flagpole over the clock, of which the scan has one point',
    ),
    (
        [(-78, 13.9), (-26, 13.9), (-26, 23.5), (-78, 23.5)],
        484.6,
        500,
        'masts of the overhead line on the platform roof',
    ),
    ([(26, 13.9), (82, 13.9), (82, 23.5), (26, 23.5)], 484.6, 500, 'masts of the overhead line on the platform roof'),
    (
        [(17.7, 8.8), (22.3, 8.8), (22.3, 12.8), (17.7, 12.8)],
        494.5,
        500,
        'the ridge right beside a chimney, which the comparison of the tops takes for it',
    ),
]


def build(b):
    walls(b)
    roof(b)
    clock(b)
    court(b)
    east(b)
    platform(b)


def fr(b):
    return (0.2, 0.05) if b.lod == 0 else None


def upper(b, u, w=1.5, top=True):
    return [
        O(u, 485.55, w, 2.0, depth=0.26, frame=fr(b), frame_mat=S, sill=(0.1, 0.12, 0.15) if b.lod == 0 else None)
    ] + ([O(u, 489.2, w, 1.5, depth=0.26, frame=fr(b), frame_mat=S)] if top else [])


def tall(b, u, w=2.3, z=480.55):
    return O(u, z, w, 484.1 - z, depth=0.32, frame=fr(b), frame_mat=S)


# -- the three wings


def walls(b):
    with b.part('walls'):
        a, c = (XW, YN), (XW, YS)
        m = YN - CL
        ks = range(-4, 5)
        b.wall(
            a,
            c,
            G,
            491.0,
            S,
            [o for k in ks for o in upper(b, m + 3.3 * k, top=abs(k) < 4)]
            + [tall(b, m + 3.3 * k) for k in ks if abs(k) > 1]
            + [O(m, 483.05, 7.7, 1.0, depth=0.35), O(m, G, 7.7, 482.7 - G, depth=1.1, glass='dark', foot=True)],
        )
        if b.lod < 2:
            for s in (-1, 1):
                u = m + s * 13.2
                slab(
                    b,
                    a,
                    c,
                    [
                        (u + 0.5 * math.cos(math.tau * i / 14), 489.95 + 0.5 * math.sin(math.tau * i / 14))
                        for i in range(14)
                    ],
                    0.0,
                    0.08,
                    S,
                    back=False,
                )
            for u0, u1 in ((0, m - 3.85), (m + 3.85, 32.8)):
                b.block(a, c, u0, u1, G, 480.15, 0.08, L)
        a, c = (XW, YS), (XE, YS)
        us = [SM + SP * i for i in range(12)]
        b.wall(
            a,
            c,
            G,
            491.0,
            S,
            [o for u in us for o in upper(b, u, 1.25)]
            + [
                tall(b, u, 1.3)
                if i not in (1, 10)
                else O(u, G, 1.5, 484.1 - G, depth=0.5, foot=True, frame=fr(b), frame_mat=S)
                for i, u in enumerate(us)
            ],
        )
        if b.lod < 2:
            for u0, u1 in ((0, us[1] - 0.95), (us[1] + 0.95, us[10] - 0.95), (us[10] + 0.95, 50.8)):
                b.block(a, c, u0, u1, G, 480.15, 0.08, L)
        a, c = (XE, YS), (XE, YN)
        m = CL - YS
        b.wall(
            a,
            c,
            G,
            491.0,
            S,
            [o for k in ks for o in upper(b, m + 3.3 * k)] + [tall(b, m + 3.3 * k) for k in range(-4, -1)],
        )
        if b.lod < 2:
            b.block(a, c, 0, -2.9 - YS, G, 480.15, 0.08, L)
        b.wall((XE, YN), (XW, YN), G, 485.4, S, [O(2.1 + 3.9 * i, 479.7, 2.5, 3.1, depth=0.3) for i in range(13)])
        for x0, x1 in ((IE, XE), (XW, IW)):
            b.wall((x1, YN), (x0, YN), 485.4, 491.0, S, [o for i in (0, 1) for o in upper(b, 2.2 + 3.55 * i)])
        ys = [-3.0 + 3.3 * i for i in range(6)]
        low = lambda u: [O(u, 486.3, 1.4, 1.5, depth=0.26), O(u, 489.2, 1.4, 1.5, depth=0.26)]
        b.wall((IW, IS), (IW, YN), 485.3, 491.0, S, [o for y in ys for o in low(y - IS)])
        b.wall((IE, YN), (IE, IS), 485.3, 491.0, S, [o for y in ys for o in low(YN - y)])
        b.wall((IE, IS), (IW, IS), 488.9, 491.0, S)
    with b.part('cornices'):
        out = [(IW, YN), (XW, YN), (XW, YS), (XE, YS), (XE, YN), (IE, YN)]
        rim(
            b,
            out,
            b.pick(
                (
                    (0, 488.1),
                    (0.14, 488.16),
                    (0.14, 488.4),
                    (0.42, 488.55),
                    (0.55, 488.68),
                    (0.55, 488.95),
                    (0, 489.03),
                ),
                ((0, 488.3), (0.55, 488.65), (0.55, 488.95), (0, 489.03)),
                ((0, 488.3), (0.55, 488.8), (0, 489.03)),
            ),
            S,
        )
        for x, s in ((IW, 1), (IE, -1)):
            b.face(
                [
                    (x, YN + d, z)
                    for d, z in (
                        (-0.02, 488.1),
                        (0.14, 488.16),
                        (0.14, 488.4),
                        (0.55, 488.68),
                        (0.55, 488.95),
                        (-0.02, 489.03),
                    )
                ][::s],
                S,
            )
        rim(
            b,
            out + [(IE, IS), (IW, IS)],
            b.pick(
                ((0, 490.9), (0.12, 490.95), (0.12, 491.1), (0.42, 491.2), (0.5, 491.3), (0.5, E0 + 0.02)),
                ((0, 491.0), (0.5, 491.25), (0.5, E0 + 0.02)),
                ((0, 490.95), (0.5, E0 + 0.02)),
            ),
            S,
            closed=True,
        )
    if b.lod < 2:
        with b.part('door-roofs'):
            for i in (1, 10):
                x = XW + SM + SP * i
                b.box(x - 1.6, YS - 1.5, 482.2, x + 1.6, YS + 0.05, 482.36, 'steel', bottom=True)
        with b.part('entrance'):
            b.box(-27.45, CL - 4.7, 482.5, XW + 0.05, CL + 4.7, 483.0, 'steel', top=Z, bottom=True)
            sbb(b, (-27.2, CL + 4.7), (-27.2, CL - 4.7), 2.1, 483.12, 0.62, 0.12, foot=482.95)
            if b.lod == 0:
                for u in (-1.3, 1.3):
                    b.box(XW + 0.1, CL + u - 0.25, G, XW + 0.6, CL + u + 0.25, 482.6, 'steel')


def roof(b):
    w, e, s, n, iw, ie, i = XW - 0.5, XE + 0.5, YS - 0.5, YN + 0.5, IW + 0.5, IE - 0.5, IS + 0.5
    rw, re, rs, rn = -21.25, 21.35, -13.25, 12.2
    with b.part('roof'):
        E = lambda *p: [(*q, E0) for q in p]
        R = lambda *p: [(*q, R0) for q in p]
        b.face(E((w, n), (w, s)) + R((rw, rs), (rw, rn)), T)
        b.face(E((w, s), (e, s)) + R((re, rs), (rw, rs)), T)
        b.face(E((e, s), (e, n)) + R((re, rn), (re, rs)), T)
        b.face(E((iw, i), (iw, n)) + R((rw, rn), (rw, rs)), T)
        b.face(E((ie, n), (ie, i)) + R((re, rs), (re, rn)), T)
        b.face(E((ie, i), (iw, i)) + R((rw, rs), (re, rs)), T)
        b.face(E((iw, n), (w, n)) + R((rw, rn)), T)
        b.face(E((e, n), (ie, n)) + R((re, rn)), T)
        b.prism(rect(-14.6, -12.4, 15.0, IS - 0.05), 488.9, 494.34, S, top='gravel')  # the attic towards the court
        # the big dormer over the street, stepped, with a raised middle
        a, c = (-3.5, -16.85), (3.75, -16.85)
        b.box(-3.5, -16.85, 491.2, 3.75, -12.3, 494.36, S, top='gravel')
        b.box(-1.0, -16.95, 491.2, 1.1, -13.4, 495.15, S, top=Z)
        if b.lod < 2:
            b.box(-0.45, -13.3, 494.2, 1.45, -11.5, 496.0, S)
            b.box(2.7, -12.8, 494.2, 3.8, -11.8, 496.5, S)
            b.box(19.1, 10.2, 492.6, 20.9, 11.4, 497.45, S)
            b.box(-20.4, -5.6, 494.0, -19.5, -4.7, 496.3, S)
            b.box(-20.4, -10.7, 494.0, -19.4, -9.8, 496.2, S)
        if b.lod == 0:
            b.box(-3.6, -16.95, 494.2, 3.85, -16.6, 494.45, S, bottom=True)
            b.lathe(17.0, 10.8, [(0.07, 491.3), (0.05, 500.6)], 'steel', 6, 60)
            for z in (499.4, 500.4):
                b.box(15.9, 10.95, z, 18.2, 11.05, z + 0.12, 'steel', bottom=True)
                b.box(16.95, 10.75, z, 17.05, 11.0, z + 0.12, 'steel', bottom=True)
            k = (R0 - E0) / (rs - s)  # the small three-cornered lights

            def light(x, y, dx, dy):
                z = 492.75
                px, py = -dy, dx
                b.hull(
                    [(x + px * t, y + py * t, z) for t in (-0.5, 0.5)]
                    + [(x, y, z + 0.72), (x - dx * 0.75, y - dy * 0.75, z + 0.72)],
                    Z,
                )

            yy = s + (492.75 - E0) / k
            for x in (-19.0, -15.5, -12.0, -8.5, -5.2, 5.9, 9.4, 12.9, 16.4, 19.9):
                light(x, yy, 0, -1)
            for y in range(7):
                light(e - (492.75 - E0) / k, -10.0 + 3.4 * y, 1, 0)
                light(iw - 1.2, -10.0 + 3.4 * y, 1, 0)


def clock(b):
    a, c = (XW + 0.15, YN), (XW + 0.15, YS)
    m = YN - CL
    with b.part('clock'):
        b.box(XW + 0.15, CL - 5.5, 491.3, -23.0, CL + 5.5, 493.2, S)
        if b.lod < 2:
            b.box(XW + 0.05, CL - 5.6, 493.05, -23.4, CL + 5.6, 493.27, S, bottom=True)
        dial(b, a, c, m, 493.6, 1.32, 0.3, 2.6, (4, 18), S)
        if b.lod == 2:
            b.box(XW + 0.2, CL - 1.2, 493.1, -22.6, CL + 1.2, 494.8, S)
        else:
            b.lathe(XW + 1.0, CL, [(0.06, 494.8), (0.04, 498.7)], 'steel', 5, 60)
        if b.lod == 0:  # its wings
            for s in (-1, 1):
                for i in range(6):
                    z = 494.42 - 0.15 * i
                    r = math.sqrt(max(0.05, 1.3**2 - (z - 493.6) ** 2))
                    slab(
                        b,
                        a,
                        c,
                        [
                            (m + s * u, v)
                            for u, v in (
                                (r, z),
                                (3.05 - 0.27 * i, z + 0.05),
                                (3.05 - 0.27 * i, z + 0.13),
                                (r, z + 0.09),
                            )
                        ],
                        -0.35,
                        -0.22,
                        'copper-brown',
                    )


# -- between and beside them


def ridge(b, x0, y0, x1, y1, z0, z1, along='x', hip=0.0):
    """A small glazed saddle roof."""
    xm, ym = (x0 + x1) / 2, (y0 + y1) / 2
    top = [(x0 + hip, ym, z1), (x1 - hip, ym, z1)] if along == 'x' else [(xm, y0 + hip, z1), (xm, y1 - hip, z1)]
    b.hull([(x, y, z) for x in (x0, x1) for y in (y0, y1) for z in (z0 - 0.3, z0)] + top, 'glass-roof')


def court(b):
    with b.part('court'):
        b.prism(rect(IW, IS, IE, -5.9), 485.3, 488.93, S, top='gravel')
        b.flat(rect(IW, -5.95, IE, YN), 485.45, 'gravel')
        b.rings(
            [
                [
                    (x, y, z)
                    for y, z in (
                        (YN, 485.35),
                        (YN + 0.25, 485.4),
                        (YN + 0.25, 485.62),
                        (YN - 0.2, 485.62),
                        (YN - 0.2, 485.4),
                    )
                ]
                for x in (IW, IE)
            ],
            Z,
        )
        ridge(b, -16.9, -4.5, 16.5, 3.9, 485.9, 489.28, hip=4.9)
        if b.lod < 2:
            for x0, y0, x1, y1, z, al in (
                (-15.4, 6.6, -9.2, 9.4, 486.3, 'x'),
                (-7.6, 5.6, -5.0, 8.4, 486.2, 'y'),
                (-7.6, 9.4, -5.0, 12.4, 486.2, 'y'),
                (-4.7, 7.0, -0.3, 14.35, 486.45, 'y'),
                (0.6, 7.0, 5.0, 14.35, 486.45, 'y'),
                (7.4, 7.0, 10.1, 13.4, 486.3, 'y'),
                (13.9, 7.4, 16.2, 12.2, 486.25, 'y'),
            ):
                ridge(b, x0, y0, x1, y1, 485.62, z, al)
            for x in (-6.4, 6.2):
                b.box(x - 0.8, -0.8, 489.0, x + 0.8, 0.1, 490.0, Z)


def east(b):
    x0, x1, y0, y1 = XE, 63.3, -2.9, YN + 0.05
    with b.part('east'):
        n = 9
        w = (x1 - x0) / n
        b.wall(
            (x0, y0),
            (x1, y0),
            G,
            483.6,
            S,
            [
                O(
                    w * (i + 0.5),
                    G,
                    w - 0.55,
                    482.5 - G,
                    depth=0.4,
                    glass='dark' if i in (1, 3, 4) else 'glass',
                    foot=True,
                )
                for i in range(n)
            ],
        )
        b.wall((x1, y0), (x1, y1), G, 483.6, S, [O(4.5 + 4.7 * i, 480.6, 2.6, 2.1, depth=0.25) for i in range(3)])
        b.wall((x1, y1), (x0, y1), G, 483.6, S, [O(3 + 4.5 * i, 479.7, 2.8, 2.9, depth=0.3) for i in range(8)])
        rim(
            b,
            [(x0, y0), (x1, y0), (x1, y1), (x0, y1)],
            ((0, 483.4), (0.12, 483.42), (0.12, 483.84), (-0.25, 483.84), (-0.25, 483.72)),
            Z,
        )
        b.flat(rect(x0, y0, x1, y1), 483.74, 'gravel')
        ridge(b, 43.8, 3.0, 58.8, 10.8, 484.0, 486.8)
        ridge(b, 29.8, 3.5, 42.8, 9.7, 484.0, 486.75)
        if b.lod < 2:
            b.box(44.6, 10.95, 483.6, 51.6, 13.85, 485.3, 'aluminium')
            for q in (
                (27.8, 12.8, 29.0, 14.1, 485.2),
                (26.1, 2.6, 27.5, 4.6, 485.35),
                (26.1, 8.2, 27.4, 11.4, 484.6),
                (26.3, -1.0, 27.2, 0.2, 484.5),
            ):
                b.box(q[0], q[1], 483.6, q[2], q[3], q[4], 'aluminium')
    with b.part('canopy'):
        P = [
            [(x, y, z) for y, z in ((y0 + 0.02, 483.3), (y0 + 0.02, 483.74), (-6.45, 484.05), (-6.45, 483.82))]
            for x in (26.3, 50.2)
        ]
        b.rings(P, S, cap0=S, cap1=S)
        if b.lod == 0:  # its ribs
            for i in range(6):
                x = 27.6 + 4.25 * i
                b.hull(
                    [
                        (x + d, y, z)
                        for d in (-0.14, 0.14)
                        for y, z in ((y0, 482.75), (y0, 483.4), (-6.0, 483.7), (-6.0, 483.9))
                    ],
                    S,
                )
    with b.part('awning'):
        P = [
            [(x, y, z) for y, z in ((y0 + 0.02, 482.75), (y0 + 0.02, 482.88), (-5.5, 482.25), (-5.5, 482.12))]
            for x in (51.2, 63.2)
        ]
        b.rings(P, 'white-metal', cap0='white-metal', cap1='white-metal')
    if b.lod < 2:
        with b.part('sign'):
            sbb(b, (26.3, -6.3), (50.2, -6.3), 9.0, 484.2, 0.62, 0.12, foot=483.95)


def platform(b):
    with b.part('platform-roof'):
        P = [
            [(x, y, z) for y, z in ((YN + 0.12, 483.12), (YN + 0.12, 483.36), (21.6, 483.76), (21.6, 483.4))]
            for x in (-77.2, 81.4)
        ]
        b.rings(P[::-1], Z, cap0=Z, cap1=Z)
        if b.lod < 2:
            b.rings(
                [
                    [(x, y, z) for y, z in ((16.3, 483.3), (16.3, 483.85), (18.4, 484.2), (18.4, 483.4))]
                    for x in (63.2, 44.3)
                ],
                'glass-roof',
                cap0='glass-roof',
                cap1='glass-roof',
            )
        for i in range(0, 17, b.pick(1, 2, 8)):
            x = -76 + 9.75 * i
            b.box(x - 0.14, 18.7, G + 0.4, x + 0.14, 18.98, 483.4, 'steel')
