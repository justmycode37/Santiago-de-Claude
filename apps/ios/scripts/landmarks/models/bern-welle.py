"""Welle von Bern (smarch, 2004): the western way to the platforms. Six platform roofs rise in a wave of glued timber over a footbridge across the tracks and
come down again at the Schanzenbrücke; curved glass roofs between them, a concrete pillar and lifts on each platform.

Measured: swissSURFACE3D (the wave of each roof, the glass roofs, the bridge, the stairs in the north, the covered way in the west), swissBUILDINGS3D 3.0 and
SWISSIMAGE (all outlines). Timber beams, pillars, glass balustrades and stairs after photos of 2004-2018.
Own frame: x along the tracks towards the station hall, y to the north; x 97 is the crest of the wave. Heights: tracks 539.9, platforms 540.7, bridge 547.7,
flat roofs 545.25, crests 553.5 (south) to 556.95 (north). The platforms themselves are not in here.
Not known: the walls and supports of the covered way (built after 2018, no photo), the stairs on the western side."""

import math
from kit.build import rect
from kit.station import sbb

R, T, S, C = 'zinc', 'wood', 'steel', 'concrete'
FOOT, DECK = 540.6, 547.7
IGNORE = [([(-126, -52), (112, -52), (112, 52), (-126, 52)], 541.0, 544.7, 'wires and trains under the roofs')] + [
    ([(x0, y0), (x1, y0), (x1, y1), (x0, y1)], z, 600, why)
    for x0, y0, x1, y1, z, why in (
        (-47, -50, -39, 50, 547, 'masts of the overhead line'),
        (-6, -50, 1, 50, 547, 'masts of the overhead line'),
        (35, -50, 41, 50, 547.2, 'masts of the overhead line'),
        (60, 30.5, 63, 37, 546.2, 'a lamp'),
        (74.5, 35.5, 77.5, 39, 547.3, 'masts of the overhead line'),
        (76, -34, 79.5, -10.5, 547.3, 'masts of the overhead line'),
        (111.8, -38, 117, -32, 549.4, 'a lamp at the street'),
        (90, 46, 93, 49.5, 552.3, 'a lamp at the street'),
        (84, -58, 118, -48.9, 548.5, 'a tall building in the south'),
    )
]
# each roof from south to north: its upper side (x, z); its edges (x, y south, y north)
RIBS = {
    'F': (
        [
            (3.6, 545.27),
            (70, 545.22),
            (72, 545.29),
            (74, 545.52),
            (76, 545.86),
            (79, 546.67),
            (82, 547.95),
            (85, 549.68),
            (88, 551.22),
            (91, 552.39),
            (94, 553.15),
            (96, 553.41),
            (98, 553.51),
            (100, 553.42),
            (102, 553.11),
            (105, 552.14),
            (108, 550.53),
            (110, 549.07),
            (111.8, 547.85),
        ],
        [
            (3.6, -46.7, -42.1),
            (66, -47.49, -41.18),
            (72, -47.57, -41.09),
            (78, -47.92, -40.91),
            (84, -48.41, -40.72),
            (90, -48.6, -40.5),
            (103, -48.4, -41.0),
            (111.8, -47.6, -41.9),
        ],
    ),
    'E': (
        [
            (-44.7, 545.25),
            (70, 545.16),
            (74, 545.46),
            (77, 546.09),
            (79, 546.77),
            (81, 547.66),
            (83, 548.93),
            (85, 550.26),
            (87, 551.51),
            (90, 553.03),
            (92, 553.75),
            (94, 554.28),
            (96, 554.58),
            (98, 554.68),
            (100, 554.54),
            (102, 554.15),
            (104, 553.49),
            (107, 551.86),
            (111, 548.91),
            (112, 548.26),
            (113.6, 547.75),
        ],
        [
            (-44.7, -35.03, -27.92),
            (66, -33.16, -25.9),
            (72, -33.05, -25.79),
            (78, -33.3, -25.21),
            (84, -33.7, -24.69),
            (90, -34.2, -24.2),
            (103, -33.75, -23.8),
            (113.6, -32.45, -24.2),
        ],
    ),
    'D': (
        [
            (-44.7, 545.22),
            (70, 545.18),
            (73, 545.45),
            (75, 545.74),
            (77, 546.24),
            (79, 546.95),
            (81, 547.97),
            (83, 549.33),
            (85, 550.77),
            (87, 552.07),
            (90, 553.62),
            (93, 554.62),
            (95, 554.98),
            (97, 555.13),
            (99, 555.06),
            (101, 554.77),
            (103, 554.22),
            (105, 553.36),
            (107, 552.16),
            (110, 549.97),
            (112, 548.83),
            (113.3, 548.6),
        ],
        [
            (-44.7, -20.28, -15.9),
            (66, -17.77, -11.35),
            (72, -17.86, -11.1),
            (78, -18.25, -10.47),
            (84, -18.51, -9.83),
            (90, -18.85, -9.2),
            (103, -18.75, -8.7),
            (113.3, -17.93, -8.73),
        ],
    ),
    'C': (
        [
            (-45, 545.22),
            (69, 545.22),
            (71, 545.27),
            (73, 545.49),
            (75, 545.86),
            (78, 546.79),
            (80, 547.71),
            (82, 548.99),
            (85, 551.32),
            (87, 552.63),
            (89, 553.77),
            (91, 554.6),
            (94, 555.36),
            (96, 555.56),
            (98, 555.56),
            (100, 555.38),
            (102, 554.97),
            (104, 554.26),
            (106, 553.2),
            (109, 551.12),
            (111, 549.89),
            (112.9, 549.35),
        ],
        [
            (-45, -8.3, -2.73),
            (66, -3.24, 3.7),
            (72, -3.1, 4.09),
            (78, -3.46, 5.05),
            (84, -3.88, 5.89),
            (90, -4.0, 6.6),
            (103, -3.65, 7.7),
            (112.9, -2.8, 7.98),
        ],
    ),
    'B': (
        [
            (57.6, 545.23),
            (69, 545.23),
            (73, 545.61),
            (76, 546.28),
            (78, 547.01),
            (80, 548.03),
            (82, 549.49),
            (84, 551.18),
            (86, 552.73),
            (89, 554.58),
            (91, 555.33),
            (93, 555.86),
            (95, 556.11),
            (97, 556.17),
            (99, 556.04),
            (101, 555.7),
            (103, 555.1),
            (105, 554.14),
            (107, 552.86),
            (110, 550.9),
            (111, 550.48),
            (112.4, 550.2),
        ],
        [
            (57.6, 12.5, 16.3),
            (66, 12.28, 17.62),
            (72, 12.57, 18.68),
            (78, 12.29, 19.9),
            (84, 12.04, 20.73),
            (90, 12.0, 21.5),
            (103, 12.6, 22.72),
            (112.4, 13.9, 23.1),
        ],
    ),
    'A': (
        [
            (55.6, 545.31),
            (69, 545.24),
            (72, 545.58),
            (75, 546.22),
            (77, 546.9),
            (79, 547.82),
            (81, 549.22),
            (84, 551.92),
            (86, 553.58),
            (88, 554.91),
            (90, 555.86),
            (93, 556.7),
            (96, 556.96),
            (98, 556.86),
            (100, 556.6),
            (102, 556.03),
            (104, 555.13),
            (108, 552.49),
            (110, 551.55),
            (111.7, 551.2),
        ],
        [
            (55.6, 31.8, 36.02),
            (66, 31.63, 36.57),
            (72, 31.53, 37.03),
            (78, 30.96, 38.0),
            (84, 30.68, 39.07),
            (90, 30.8, 39.9),
            (103, 31.85, 41.9),
            (111.7, 32.9, 42.85),
        ],
    ),
}
# the glass roofs between them, over the bridge
GX = (89.0, 91.0, 93.0, 95.5, 98.0, 100.0, 102.4)
GLASS = {
    'FE': (551.0, 551.75, 552.5, 553.1, 553.3, 553.18, 552.65),
    'ED': (551.2, 552.27, 552.93, 553.5, 553.62, 553.45, 552.9),
    'DC': (551.6, 552.85, 553.55, 553.97, 554.08, 553.78, 553.2),
    'CB': (552.5, 553.5, 554.05, 554.46, 554.47, 554.25, 553.6),
    'BA': (553.1, 554.22, 554.8, 555.11, 554.97, 554.57, 553.95),
}
# the covered way: southern corner, northern corner, height of the ridge, underside
WAY = [
    ((-113.1, 17.4), (-111.1, 25.3), 548.8, 545.7),
    ((-95.8, 13.6), (-94.4, 21.5), 548.8, 545.7),
    ((-84.6, 11.5), (-83.2, 19.6), 548.8, 545.7),
    ((-73, 9.75), (-72.1, 17.8), 548.8, 545.7),
    ((-64.1, 8.5), (-63, 16.8), 548.8, 545.7),
    ((-50.1, 7.3), (-49.8, 15.5), 548.8, 545.7),
    ((-38.7, 6.7), (-38.9, 14.8), 548.8, 545.7),
    ((-27, 6.6), (-27, 14.3), 548.78, 545.7),
    ((-15.7, 6.9), (-15.8, 14.2), 548.82, 545.7),
    ((-2.7, 7.7), (-2.7, 14.45), 549.48, 546.25),
    ((27, 10.0), (27, 15.1), 551.08, 547.75),
    ((35.4, 10.6), (35.2, 15.5), 551.18, 547.8),
    ((43.7, 10.4), (44.4, 15.1), 551.2, 547.8),
    ((52.2, 9.1), (53, 13.85), 551.22, 547.8),
    ((60.5, 7.4), (61, 12.2), 551.22, 547.8),
    ((66.5, 6.7), (67, 11.6), 551.2, 547.8),
    ((72.3, 6.3), (72.3, 11.3), 551.2, 547.8),
    ((89.0, 6.45), (89.0, 11.3), 551.15, 547.8),
]


def build(b):
    for n in RIBS:
        roof(b, n)
    glass(b)
    bridge(b)
    way(b)


def line(P, x, k=1):
    """The value at x on a chain of points."""
    for p, q in zip(P, P[1:]):
        if x <= q[0]:
            return p[k] + (q[k] - p[k]) * max(0, x - p[0]) / (q[0] - p[0])
    return P[-1][k]


def thin(P, tol):
    """Leaves out the points of a chain that lie within `tol` of it."""
    if len(P) < 3:
        return P
    (x0, z0), (x1, z1) = P[0], P[-1]
    far, i = max((abs(z - z0 - (z1 - z0) * (x - x0) / (x1 - x0)), i) for i, (x, z) in enumerate(P))
    return [P[0], P[-1]] if far < tol else thin(P[: i + 1], tol)[:-1] + thin(P[i:], tol)


def depth(x):
    return 0.42 + 0.5 * min(1, max(0, (x - 70) / 14))  # of the timber: slender over the platforms, high in the wave


def under(n, x):
    return line(RIBS[n][0], x) - 0.12 - depth(x)


def roof(b, n):
    top, edge = RIBS[n]
    top = thin(top, b.pick(0.04, 0.14, 0.55))
    Y = lambda x: (line(edge, x, 1), line(edge, x, 2))
    with b.part('roof-' + n):
        if b.lod == 2:
            b.rings(
                [[(x, y1, z), (x, y0, z), (x, (y0 + y1) / 2, z - 0.9)] for x, z in top for y0, y1 in [Y(x)]],
                R,
                0,
                cap0=R,
                cap1=R,
            )
        else:
            xs = sorted({x for x, _ in top} | ({66, 90, 103} if b.lod == 0 else {90}))
            pts = [(x, line(top, x)) for x in xs]
            if b.lod == 0:
                b.rings(
                    [
                        [
                            (x, y1, z),
                            (x, y0, z),
                            (x, y0, z - 0.14),
                            (x, y0 + 0.4, z - 0.24),
                            (x, y1 - 0.4, z - 0.24),
                            (x, y1, z - 0.14),
                        ]
                        for x, z in pts
                        for y0, y1 in [Y(x)]
                    ],
                    R,
                    30,
                    cap0=R,
                    cap1=R,
                )
                for t in (0, 1 / 3, 2 / 3, 1):  # the glued beams that carry it
                    b.rings(
                        [
                            [
                                (x, y + 0.13, z - 0.2),
                                (x, y - 0.13, z - 0.2),
                                (x, y - 0.13, z - 0.12 - depth(x)),
                                (x, y + 0.13, z - 0.12 - depth(x)),
                            ]
                            for x, z in [(pts[0][0] + 0.1, pts[0][1])] + pts[1:-1] + [(pts[-1][0] - 0.1, pts[-1][1])]
                            for y0, y1 in [Y(x)]
                            for y in [y0 + 0.5 + (y1 - y0 - 1.0) * t]
                        ],
                        T,
                        30,
                        cap0=T,
                        cap1=T,
                    )
            else:
                b.rings(
                    [
                        [(x, y1, z), (x, y0, z), (x, y0 + 0.4, z - 0.12 - depth(x)), (x, y1 - 0.4, z - 0.12 - depth(x))]
                        for x, z in pts
                        for y0, y1 in [Y(x)]
                    ],
                    R,
                    30,
                    cap0=R,
                    cap1=R,
                )
        if b.lod < 2:  # its posts, in pairs
            x, step = 80.5, b.pick(9.0, 18.0)
            while x > top[0][0] + 1:
                y0, y1 = Y(x)
                for y in (y0 + 1.25, y1 - 1.25):
                    b.beam((x, y, FOOT - 0.9), (x, y, line(top, x) - 0.2), 0.2, 0.2, S, up=(0, 1, 0), caps=False)
                x -= step


def gaps():
    return zip('FEDCB', 'EDCBA')


def glass(b):
    with b.part('glass-roofs'):
        for s, n in gaps():
            P = list(zip(GX, GLASS[s + n]))
            P = thin(P, b.pick(0.03, 0.2, 0.9))
            f = lambda x: (line(RIBS[s][1], x, 2) - 0.45, line(RIBS[n][1], x, 1) + 0.45)
            if b.lod == 2:
                b.rings(
                    [[(x, y1, z), (x, y0, z), (x, (y0 + y1) / 2, z - 0.4)] for x, z in P for y0, y1 in [f(x)]],
                    'glass-roof',
                    30,
                    cap0='glass-roof',
                    cap1='glass-roof',
                )
                continue
            b.rings(
                [[(x, y1, z), (x, y0, z), (x, y0, z - 0.1), (x, y1, z - 0.1)] for x, z in P for y0, y1 in [f(x)]],
                'glass-roof',
                30,
                cap0=S,
                cap1=S,
            )
            if b.lod:
                continue
            w = f(95.5)
            k = max(2, round((w[1] - w[0]) / 1.7))  # the bent steel beams under the glass, a tube across their ends
            for i in range(1, k):
                b.rings(
                    [
                        [
                            (x, y + 0.05, z - 0.06),
                            (x, y - 0.05, z - 0.06),
                            (x, y - 0.05, z - 0.3),
                            (x, y + 0.05, z - 0.3),
                        ]
                        for x, z in P
                        for y0, y1 in [f(x)]
                        for y in [y0 + (y1 - y0) * i / k]
                    ],
                    S,
                    30,
                    cap0=S,
                    cap1=S,
                )
            for x, z in (P[0], P[-1]):
                x += 0.25 if x < 95 else -0.25
                y0, y1 = f(x)
                b.beam((x, y0, line(P, x) - 0.36), (x, y1, line(P, x) - 0.36), 0.16, 0.16, S)


X0, X1, YS, YN = 90.0, 102.4, -51.0, 40.6  # the bridge


def mid(n, x=97.4):
    return (line(RIBS[n][1], x, 1) + line(RIBS[n][1], x, 2)) / 2


def balustrade(b, p, q, z0, z1=None):
    """Panes of glass a metre high with a steel handrail; z0 → z1 where they go down a flight of stairs."""
    z1 = z0 if z1 is None else z1
    b.beam((*p, z0 + 0.5), (*q, z1 + 0.5), 0.04, 1.06, 'glass')
    b.lod or b.beam((*p, z0 + 1.05), (*q, z1 + 1.05), 0.11, 0.1, S)


def stairs(b, y, w, x0, x1, z0=DECK, z1=FOOT):
    """A flight between two heights along the platform, closed underneath."""
    if b.lod == 0:
        n = 24
        P = []
        for i in range(n):
            P += [
                (x0 + (x1 - x0) * i / n, z0 - (z0 - z1) * i / n),
                (x0 + (x1 - x0) * (i + 1) / n, z0 - (z0 - z1) * i / n),
            ]
        P += [(x1, z1)]
    else:
        P = [(x0, z0), (x1, z1)]
    low = [(x1, z1 - 0.05), (x1 - (x1 - x0) * 0.06, z1 - 0.05), (x0, z0 - 0.6)] if b.lod == 0 else [(x0, z0 - 0.6)]
    ring = P + low
    s = -1 if x1 > x0 else 1
    b.rings([[(x, yy, z) for x, z in ring[::s]] for yy in (y + w / 2, y - w / 2)], C, 0, cap0=C, cap1=C)


def bridge(b):
    with b.part('bridge'):
        b.box(X0, YS, DECK - 0.75, X1, YN, DECK, C, top='paving', bottom=True)
        b.box(
            X1 - 0.05, YS, DECK - 0.78, 115.6, -35.4, DECK - 0.05, C, top='paving', bottom=True
        )  # its broad end at the street in the south
        # the north: a landing at the height of the street, broad stairs beside it
        b.box(91.7, YN - 0.05, 550.9, 96.8, 50.5, 551.72, C, top='paving', bottom=True)
        b.lod < 2 and b.hull(
            [
                (x, y, z)
                for x in (101.9, 102.2)
                for y, z in (
                    (YN - 0.05, DECK - 0.7),
                    (YN - 0.05, 549.0),
                    (YN + 1, 549.0),
                    (49, 552.75),
                    (50.6, 552.75),
                    (50.6, 551.0),
                )
            ],
            C,
        )
        b.box(91.9, YN, FOOT - 0.9, 92.3, YN + 0.4, 551.0, C, top=False)
        b.box(91.9, YN - 0.3, DECK - 0.1, 96.8, YN, 551.5, C, top=C)
        n = b.pick(24, 1, 1)
        P = [(YN - 0.05, DECK)]
        for i in range(n):
            P += [(YN + 1.0 + 7.4 * i / n, DECK + 4.2 * (i + 1) / n)] if n > 1 else [(YN + 8.4, 551.9)]
            n > 1 and P.append((YN + 1.0 + 7.4 * (i + 1) / n, DECK + 4.2 * (i + 1) / n))
        ring = P + [(50.55, 551.9), (50.55, 551.1), (49.0, 551.1), (YN + 0.6, DECK - 0.7), (YN - 0.05, DECK - 0.7)]
        b.rings([[(x, y, z) for y, z in ring] for x in (101.95, 96.75)], C, 0, cap0=C, cap1=C)
        if b.lod == 2:
            for n in RIBS:
                b.box(96.8, mid(n) - 0.8, FOOT, 98.2, mid(n) + 0.8, under(n, 97.4) + 0.5, C, top=False)
            return
        for n in RIBS:  # on each platform: the pillar under the crest, a lift, stairs on both sides
            y = mid(n)
            u = under(n, 97.4)
            b.box(96.7, y - 0.8, FOOT, 98.1, y + 0.8, u - 0.35, C, top=True)
            if b.lod == 0:
                for s in (-0.45, 0.45):
                    b.beam((97.4 + s, y, u - 0.4), (97.4 + s, y, u + 0.15), 0.3, 0.3, S, up=(0, 1, 0), caps=False)
                b.beam((97.4, y - 2.6, u - 0.08), (97.4, y + 2.6, u - 0.08), 0.26, 0.26, S)
            b.box(94.4, y - 1.0, FOOT, 96.75, y + 1.0, 550.7, 'glass', top=S)
            if n != 'F':
                stairs(b, y, 2.6, X1, 113.8)
            stairs(b, y, 2.6, X0, 78.6)
            if b.lod == 0:
                for s in (-1.37, 1.37):
                    balustrade(b, (X0, y + s), (78.8, y + s), DECK, FOOT + 0.1)
                    n != 'F' and balustrade(b, (X1, y + s), (113.6, y + s), DECK, FOOT + 0.1)
                for x in (91.0, 101.3):
                    b.box(
                        x - 0.15,
                        YS + 1 if n == 'F' else y - 3.1,
                        FOOT,
                        x + 0.15,
                        (YS + 1.3) if n == 'F' else y - 2.8,
                        DECK - 0.35,
                        C,
                        top=False,
                    )
        for x, both in ((X0 + 0.06, True), (X1 - 0.06, False)):  # glass along the bridge, open at the stairs
            y = -35.4 if not both else YS + 0.1
            at = [mid(n) for n in 'FEDCBA' if both or n != 'F']
            for m in at + [None]:
                e = YN if m is None else m - 1.33
                if e - y > 0.2:
                    balustrade(b, (x, y), (x, e), DECK)
                y = e + 2.66
        sbb(b, (98.1, mid('C') - 0.8), (98.1, mid('C') + 0.8), 0.12, 551.4, 0.3, 0.12, 1.36)


def way(b):
    """The covered way from the bridge to the west, a gable over closed sides with a band of windows."""
    W = (
        WAY
        if b.lod == 0
        else [WAY[i] for i in ((0, 2, 4, 5, 7, 8, 9, 10, 12, 14, 16, 17) if b.lod == 1 else (0, 4, 8, 10, 14, 17))]
    )
    side = lambda p, q, t: (p[0] + (q[0] - p[0]) * t, p[1] + (q[1] - p[1]) * t)
    with b.part('covered-way'):
        k = 0.03
        at = lambda w, t, z: (*side(w[0], w[1], t), z)
        if b.lod == 2:
            b.rings(
                [
                    [at(w, 1, w[2] - 0.22), at(w, 0.5, w[2]), at(w, 0, w[2] - 0.22), at(w, 0, w[3]), at(w, 1, w[3])]
                    for w in W
                ],
                R,
                30,
                cap0=R,
                cap1=R,
            )
            return
        b.rings(
            [
                [
                    at(w, 1, w[2] - 0.22),
                    at(w, 0.5, w[2]),
                    at(w, 0, w[2] - 0.22),
                    at(w, 0, w[2] - 0.4),
                    at(w, 1, w[2] - 0.4),
                ]
                for w in W
            ],
            R,
            10,
            cap0=R,
            cap1=R,
        )

        def short(d):  # the same line, d shorter at both ends (no two ends in one plane)
            e = lambda p, q: (
                tuple(tuple(p[j][c] + (q[j][c] - p[j][c]) * d / math.dist(p[0], q[0]) for c in (0, 1)) for j in (0, 1))
                + tuple(p[2:])
            )
            return [e(W[0], W[1])] + W[1:-1] + [e(W[-1], W[-2])]

        b.rings(
            [
                [at(w, 1 - k, w[2] - 0.35), at(w, k, w[2] - 0.35), at(w, k, w[3]), at(w, 1 - k, w[3])]
                for w in short(0.06)
            ],
            'white-metal',
            30,
            cap0='white-metal',
            cap1='white-metal',
        )
        for t0, t1 in ((k - 0.006, k + 0.02), (1 - k - 0.02, 1 - k + 0.006)):
            b.rings(
                [
                    [at(w, t1, w[2] - 0.75), at(w, t0, w[2] - 0.75), at(w, t0, w[2] - 1.85), at(w, t1, w[2] - 1.85)]
                    for w in short(0.15)
                ],
                'glass',
                30,
                cap0='glass',
                cap1='glass',
            )
        for p, q in zip(WAY, WAY[1:]):
            n = max(1, round((q[0][0] - p[0][0]) / b.pick(12, 24)))
            for i in range(n):
                f = lambda j: tuple(p[j][c] + (q[j][c] - p[j][c]) * (i + 0.5) / n for c in (0, 1))
                z = p[3] + (q[3] - p[3]) * (i + 0.5) / n
                for t in (0.18, 0.82):
                    x, y = side(f(0), f(1), t)
                    b.beam((x, y, FOOT - 0.5), (x, y, z + 0.1), 0.3, 0.3, S, up=(0, 1, 0), caps=False)
