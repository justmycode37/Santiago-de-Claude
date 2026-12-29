"""Bahnhof Biel/Bienne (Moser & Schürch, 1923): a portico of six columns under a pediment with the clock, long wings of thirteen bays on both sides, and the roof
over the first platform behind.

Measured: swissSURFACE3D (roofs, eaves, dormers, platform roof), swissBUILDINGS3D 3.0 (outlines), SWISSIMAGE. Columns, windows and mouldings after a frontal
photo set to the measured eaves and ridge.
Own frame: x along the square, y towards the tracks; x 0 is the middle of the portico. Heights: square 433.9, platforms 436.8, eaves of the wings 444.0,
their ridge 451.3, eaves of the hall 446.4, its ridge 453.35, platform roof 442.25.
Not known: the side towards the tracks (windows in the rhythm of its dormers)."""

import math

IGNORE = [
    ([(-130, 27), (130, 27), (130, 36), (-130, 36)], 443.2, 455, 'masts of the overhead line on the platform roof'),
    ([(-3, -3), (3, -3), (3, 3), (-3, 3)], 453.7, 465, 'the flag'),
    ([(11.8, 16), (12.8, 16), (12.8, 17), (11.8, 17)], 451, 453, 'a thin pipe'),
    ([(-43, 13), (-42, 13), (-42, 14.5), (-43, 14.5)], 451.4, 453, 'a single point'),
]
from kit.build import Opening as O, rect
from kit.station import slab, dial, sbb, rim, hip

S, T, Z, G = 'molasse', 'tile-brown', 'zinc', 433.0
XW, YF, YB = 56.6, 6.8, 21.9  # the wings' walls
XH, YE, YH = 12.45, -1.6, 1.7  # hall: side walls, face of the entablature, wall behind the columns
BAYS = [14.8 + 3.27 * k for k in range(13)]
COLS = [4.72 * (k - 2.5) for k in range(6)]


def build(b):
    portico(b)
    pediment(b)
    wings(b)
    wing_roofs(b)
    platform_roof(b)


def win(b, u, z, w, h, depth=0.28):
    return O(u, z, w, h, depth=depth, frame=(0.16, 0.05) if b.lod == 0 else None, frame_mat=S)


# -- the hall with its columns


def portico(b):
    a, c = (-XH, YH), (XH, YH)
    q = lambda x: x + XH
    with b.part('hall'):
        ops = (
            [O(q(4.72 * k), 437.0, 2.35, 5.1, depth=0.4, bars=(2, 3) if b.lod == 0 else None) for k in (-1, 0, 1)]
            + [O(q(4.72 * k), 433.8, 2.35, 2.6, depth=0.6, glass='dark') for k in (-1, 0, 1)]
            + [O(q(9.44 * s), 434.6, 2.35, 7.5, depth=0.4, bars=(2, 4) if b.lod == 0 else None) for s in (-1, 1)]
        )
        b.wall(a, c, G, 443.6, S, ops)
        if b.lod < 2:
            for k in (-1, 0, 1):
                b.block(a, c, q(4.72 * k) - 1.55, q(4.72 * k) + 1.55, 436.5, 436.8, 1.15, S)
        for s in (-1, 1):
            a, c = ((XH, 0.4), (XH, YF + 0.05)) if s > 0 else ((-XH, YF + 0.05), (-XH, 0.4))
            b.wall(a, c, G, 445.75, S)  # its sides before and over the wings
            a, c = ((XH, YF), (XH, YB)) if s > 0 else ((-XH, YB), (-XH, YF))
            b.wall(a, c, 443.8, 446.0, S)
            p = [(s * XH, 0.4, G), (s * (XH - 1.0), 0.4, G), (s * (XH - 1.0), 0.4, 443.6), (s * XH, 0.4, 443.6)]
            b.face(p[::1] if s < 0 else p[::-1], S)
            p = [
                (s * (XH - 1.0), 0.4, G),
                (s * (XH - 1.0), YH, G),
                (s * (XH - 1.0), YH, 443.6),
                (s * (XH - 1.0), 0.4, 443.6),
            ]
            b.face(p[::-1] if s > 0 else p, S)
        b.wall(
            (XH, YB),
            (-XH, YB),
            G,
            446.0,
            S,
            [
                w
                for k in (-2, -1, 0, 1, 2)
                for w in (
                    win(b, XH - 4.7 * k, 441.3, 2.2, 3.4),
                    O(XH - 4.7 * k, 436.8, 2.4, 3.2, depth=0.4, glass='dark'),
                )
            ],
            gable=[(XH, 452.7)],
        )
    with b.part('columns'):
        for x in COLS:
            y = -0.8
            n = b.pick(18, 8, 4)
            b.lathe(
                x,
                y,
                b.pick(
                    [
                        (0.8, G),
                        (0.8, 436.5),
                        (0.76, 439.5),
                        (0.68, 442.1),
                        (0.74, 442.2),
                        (0.95, 442.65),
                        (0.95, 442.7),
                    ],
                    [(0.8, G), (0.76, 438.5), (0.68, 442.1), (0.95, 442.7)],
                    [(0.9, G), (0.75, 443.3)],
                ),
                S,
                n,
                40,
            )
            if b.lod < 2:
                b.box(x - 0.98, y - 0.98, 442.7, x + 0.98, y + 0.98, 443.32, S, bottom=True)
    with b.part('entablature'):
        b.prism([(-XH - 0.15, YE), (XH + 0.15, YE), (XH + 0.15, 0.5), (-XH - 0.15, 0.5)], 443.3, 445.9, S, bottom=S)
        b.flat([(-XH + 0.9, 0.4), (XH - 0.9, 0.4), (XH - 0.9, YH + 0.1), (-XH + 0.9, YH + 0.1)], 443.55, S, up=False)
        for s in (-1, 1):
            b.box(
                min(s * 11.9, s * (XH + 0.15)),
                0.45,
                443.3,
                max(s * 11.9, s * (XH + 0.15)),
                YF + 0.05,
                445.9,
                S,
                bottom=True,
            )
        path = [(-XH - 0.15, YF), (-XH - 0.15, YE), (XH + 0.15, YE), (XH + 0.15, YF)]
        lv = (
            (0, 445.35),
            (0.12, 445.4),
            (0.12, 445.68),
            (0.7, 445.75),
            (0.72, 446.05),
            (0.95, 446.2),
            (0.98, 446.4),
            (-0.35, 446.5),
        )
        rim(b, path, b.pick(lv, (lv[0], lv[2], lv[3], lv[6], lv[7]), (lv[0], lv[6], lv[7])), S)
        if b.lod == 0:
            rim(b, path, ((0, 444.02), (0.1, 444.06), (0.1, 444.22), (0, 444.26)), S)
            for i in range(29):
                x = -12.05 + 24.1 * i / 28
                b.box(x - 0.17, YE - 0.62, 445.45, x + 0.17, YE - 0.08, 445.8, S, bottom=True, top=False)
        a, c = (-13, YE), (13, YE)
        sbb(b, a, c, 8.0, 444.32, 0.92, 0.18, box=3.2, order=('SBB', 'CFF', 'FFS'), back=0.05)


def pediment(b):
    a, c = (-13.4, YE + 0.15), (13.4, YE + 0.15)
    sl = 6.9 / 13.2
    top = lambda x: 453.35 - sl * abs(x)
    with b.part('pediment'):
        b.wall(a, c, 446.38, 446.42, S, gable=[(13.4, 452.75)])
        for s in (-1, 1):  # the raking cornice
            sec = (
                [(YE - 0.95, -0.05), (YE - 0.95, -0.42), (YE - 0.55, -0.62), (YE + 0.2, -0.95), (YE + 0.2, -0.05)]
                if b.lod < 2
                else [(YE - 0.95, -0.05), (YE - 0.95, -0.42), (YE + 0.2, -0.75), (YE + 0.2, -0.05)]
            )
            P = [[(s * x, y, top(x) + d) for y, d in sec] for x in (0, 13.4)]
            b.rings(P if s > 0 else P[::-1], S, cap0=S, cap1=S)
            if b.lod == 0:
                for i in range(1, 15):
                    x = 0.85 * i + 0.1
                    b.hull(
                        [
                            (s * (x + e), y, top(x + e) + d)
                            for e in (-0.17, 0.17)
                            for y in (YE - 0.5, YE + 0.17)
                            for d in (-0.55, -0.86)
                        ],
                        S,
                    )
        dial(b, a, c, 13.4, 448.6, 0.86, 0.2, 0.05, (8, 2), S)
        if b.lod < 2:
            b.block(a, c, 13.4 - 2.7, 13.4 + 2.7, 446.95, 447.2, 0.55, S)
            for s in (-1, 1):  # two seated figures beside the clock
                y = YE + 0.1
                b.hull(
                    [
                        (s * x, y - d, z)
                        for x, d, z in (
                            (1.0, 0, 447.2),
                            (2.35, 0, 447.2),
                            (2.4, 0.4, 447.2),
                            (1.1, 0.4, 447.2),
                            (2.3, 0.45, 447.75),
                            (1.3, 0.4, 447.9),
                            (2.2, 0, 447.8),
                            (1.25, 0, 448.0),
                        )
                    ],
                    S,
                )
                b.hull(
                    [
                        (s * x, y - d, z)
                        for x, d, z in (
                            (1.15, 0, 447.7),
                            (1.75, 0, 447.7),
                            (1.75, 0.35, 447.7),
                            (1.2, 0.35, 447.7),
                            (1.0, 0.3, 448.95),
                            (1.6, 0.3, 449.0),
                            (1.0, 0, 448.95),
                            (1.6, 0, 449.0),
                        )
                    ],
                    S,
                )
                b.ball(s * 1.35, y - 0.2, 449.3, 0.26, S, 8 if b.lod == 0 else 5)
    with b.part('hall-roof'):
        for s in (-1, 1):
            p = [(0, YE - 0.98, 453.36), (0, 22.75, 453.36), (s * 13.2, 22.75, 446.45), (s * 13.2, YE - 0.98, 446.45)]
            b.face(p[::s][::-1], T)
            b.face([(x, y, z - 0.32) for x, y, z in p[::s]], S)
        for s in (-1, 1):
            b.face(
                [
                    (s * 13.2, YE - 0.98, 446.13),
                    (s * 13.2, 22.75, 446.13),
                    (s * 13.2, 22.75, 446.45),
                    (s * 13.2, YE - 0.98, 446.45),
                ][::s],
                Z,
            )
            b.face(
                [(0, 22.75, 453.04), (s * 13.2, 22.75, 446.13), (s * 13.2, 22.75, 446.45), (0, 22.75, 453.36)][::-s], Z
            )
        for s in (-1, 1):
            b.face(
                [
                    (0, YE - 0.98, 453.04),
                    (s * 13.2, YE - 0.98, 446.13),
                    (s * 13.2, YE - 0.98, 446.45),
                    (0, YE - 0.98, 453.36),
                ][::s],
                Z,
            )
        if b.lod == 0:
            b.lathe(0, 0.0, [(0.07, 453.1), (0.04, 459.0)], 'white-metal', 6, 60)


# -- the wings


def wings(b):
    with b.part('wings'):
        for s in (-1, 1):
            up = lambda u: [win(b, u, 440.5, 1.3, 1.75), win(b, u, 437.15, 1.3, 1.95), win(b, u, 434.7, 1.2, 1.3)]
            a, c = ((XH, YF), (XW, YF)) if s > 0 else ((-XW, YF), (-XH, YF))
            u = lambda x: x - XH if s > 0 else XW - x
            b.wall(a, c, G, 443.3, S, [w for x in BAYS for w in up(u(x))])
            if b.lod < 2:
                b.block(a, c, 0, XW - XH, 436.35, 436.55, 0.08, S)
            a, c = ((XW, YF), (XW, YB)) if s > 0 else ((-XW, YB), (-XW, YF))
            l = YB - YF
            b.wall(a, c, G, 443.3, S, [w for i in range(3) for w in up(2.6 + (l - 5.2) * i / 2)])
            if b.lod < 2:
                b.block(a, c, 0, l, 436.35, 436.55, 0.08, S)
            a, c = ((XW, YB), (XH, YB)) if s > 0 else ((-XH, YB), (-XW, YB))
            u = lambda x: XW - x if s > 0 else x - XH
            b.wall(
                a,
                c,
                G,
                443.3,
                S,
                [w for x in BAYS for w in (win(b, u(x), 441.2, 1.3, 1.6), O(u(x), 437.6, 1.4, 2.3, depth=0.28))],
            )
            p = [(XH, YF), (XW, YF), (XW, YB), (XH, YB)] if s > 0 else [(-XH, YB), (-XW, YB), (-XW, YF), (-XH, YF)]
            lv = (
                (0, 442.95),
                (0.1, 443.0),
                (0.1, 443.3),
                (0.42, 443.38),
                (0.5, 443.6),
                (0.85, 443.72),
                (0.9, 444.04),
                (-0.05, 443.95),
            )
            rim(b, p, b.pick(lv, (lv[0], lv[2], lv[5], lv[6], lv[7]), (lv[0], lv[6], lv[7])), S)
            if b.lod == 0:
                for a, c in zip(p[:3], p[1:]):
                    l = math.dist(a, c)
                    n = round(l / 0.55)
                    [
                        b.block(a, c, (i + 0.5) * l / n - 0.12, (i + 0.5) * l / n + 0.12, 443.05, 443.34, 0.34, S)
                        for i in range(n)
                    ]


def wing_roofs(b):
    with b.part('wing-roofs'):
        for s in (-1, 1):
            lv = [(0.9, 444.05), (-0.6, 445.2), (-7.55, 451.3)] if b.lod < 2 else [(0.9, 444.05), (-7.55, 451.3)]
            R = [
                [
                    (s * (XH - 0.6 if d > -7 else 2.0), YF - d if d > -7 else 14.35, z),
                    (s * (XW + d if d > -7 else 49.2), YF - d if d > -7 else 14.35, z),
                    (s * (XW + d if d > -7 else 49.2), YB + d if d > -7 else 14.36, z),
                    (s * (XH - 0.6 if d > -7 else 2.0), YB + d if d > -7 else 14.36, z),
                ]
                for d, z in lv
            ]
            b.rings([r if s > 0 else r[::-1] for r in R], T, 5, closed=False)
    with b.part('skylights'):
        if b.lod == 2:
            return
        f = lambda y: 445.2 + (y - 7.4) * 6.1 / 6.95 + 0.06
        for s in (-1, 1):
            for x0, x1 in ((14.4, 27.6), (39.2, 53.6)):
                y0, y1 = 7.6, 9.0
                x1 = min(x1, 53.8)
                p = [(s * x0, y0, f(y0)), (s * x1, y0, f(y0)), (s * x1, y1, f(y1)), (s * x0, y1, f(y1))]
                b.face(p[::s], 'glass-roof')
            p = [(s * (56.6 - 0.8), y, f(7.6)) for y in (9.0, 19.7)] + [
                (s * (56.6 - 2.2), y, f(9.0)) for y in (19.4, 9.6)
            ]
            b.face(p[::s], 'glass-roof')
            x0, x1 = sorted((s * 28.4, s * 38.6))
            P = [(x0, 6.95), (x1, 6.95), (x1, 10.0), (x0, 10.0)]  # the wide dormer
            for a, c in zip(P, P[1:]):
                l = math.dist(a, c)
                b.wall(
                    a,
                    c,
                    444.0,
                    446.75,
                    S,
                    [win(b, l / 2 + 3.2 * k, 444.75, 1.2, 1.5) for k in (-1, 0, 1)]
                    if l > 5 and a[1] < 7 and c[1] < 7
                    else [],
                )
            b.hull(
                [
                    (x + e, y + g, z)
                    for x, e in ((x0, -0.35), (x1, 0.35))
                    for y, g in ((6.95, -0.35), (10.4, 0))
                    for z in (446.72, 446.98)
                ]
                + [(x0 + 1.4, 8.6, 447.4), (x1 - 1.4, 8.6, 447.4), (x0 + 1.4, 10.4, 447.4), (x1 - 1.4, 10.4, 447.4)],
                Z,
            )
    with b.part('dormers'):
        for s in (-1, 1):
            for x in BAYS[:-1]:  # small gables along the tracks
                m = s * x
                w, y, z0, z1 = 1.05, YB + 0.55, 444.1, 447.1
                b.face(
                    [(m + w, y, z0), (m - w, y, z0), (m - w, y, 445.9), (m, y, z1), (m + w, y, 445.9)], S
                ) if b.lod < 2 else b.face([(m + w, y, z0), (m - w, y, z0), (m, y, z1)], S)
                if b.lod < 2:
                    b.face(
                        [
                            (m + 0.6, y + 0.04, 444.5),
                            (m - 0.6, y + 0.04, 444.5),
                            (m - 0.6, y + 0.04, 445.9),
                            (m + 0.6, y + 0.04, 445.9),
                        ],
                        'glass',
                    )
                for t in (-1, 1):
                    e = 445.9 if b.lod < 2 else z0
                    p = [(m, y, z1), (m + t * w, y, e), (m + t * w, 19.0, e), (m, 19.0, z1)]
                    b.face(p[::-t], T)
                    if b.lod < 2:
                        q = [(m + t * w, y, z0), (m + t * w, 19.6, z0), (m + t * w, 19.6, 445.9), (m + t * w, y, 445.9)]
                        b.face(q[::-t], S)


# -- along the tracks


def platform_roof(b):
    with b.part('platform-roof'):
        b.rings(
            [
                [(x, y, z) for y, z in ((YB - 0.05, 440.7), (26.9, 440.25), (26.9, 440.45), (YB - 0.05, 440.98))]
                for x in (-54.1, 54.1)
            ],
            'glass-roof',
            cap0=Z,
            cap1=Z,
        )
        x0, x1 = -78.8, 107.6
        b.box(x0, 25.75, 441.85, x1, 33.55, 442.27, 'gravel', bottom=True)
        n = 21
        for i in range(0, n, b.pick(1, 2, 5)):
            x = x0 + 3.2 + 9 * i
            r = b.pick(0.14, 0.14, 0.2)
            b.box(x - r, 29.5 - r, 436.0, x + r, 29.5 + r, 441.9, 'steel')
            if b.lod == 0:
                b.beam((x, 26.0, 441.72), (x, 33.3, 441.72), 0.2, 0.3, 'steel')
        if b.lod < 2:
            b.box(-54.0, 26.6, 440.3, 54.0, 26.85, 441.9, 'glass')
