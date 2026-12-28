"""Wettsteinbrücke, Basel: two piers of the first bridge (1877 – 1879) in the Rhine, since the 1990s under three new arches of steel with four ribs each; the road falls all the way to Kleinbasel.

Published (de.wikipedia.org/wiki/Wettsteinbrücke): the piers of Laufen limestone, a slope of 2.67 %, the bridge's history.
Measured: swissSURFACE3D: both edges of the deck (they run up to 3.6 m off the survey's middle), those of its pavements, railings, all lamp posts and poles, the piers' upstream ends with their tops, the walls on both banks.
From a photo whose camera was found by nineteen lamp posts in it: the ribs' upper and lower edges in the middle arch and in half of the first one, the columns' places, the ribs' distances, the edge of the deck (all to some 0.2 – 0.3 m).
Estimates: the third arch (like the others, between the pier and the abutment the scan has), the opening in the wall on the side of Grossbasel, the girders' depth.
Looked at, Wikimedia Commons, category "Wettsteinbrücke".
Along the bridge: metres from Grossbasel to Kleinbasel; across: to the right (up the river)."""

import math
import numpy as np
from kit.bridge import Bridge, Line

AXIS = 2  # (the height of the tram's track, which lies in the road: the survey has the road 0.1 – 0.2 m lower than the scan, the tracks within 0.08 m)
OFF_LINE = {
    k: (
        0.13,
        'in the survey the road lies up to 0.12 m under the tram\'s tracks, which lie in it in reality: the deck is at the height of the tracks',
    )
    for k in ('E9625E97', '82E8C3DD')
}
OFF_LINE |= {
    k: (
        0.26,
        'a way across to the head of the stairs: it lies as high as the pavement, which the scan has up to 0.3 m over the road; the model has both level',
    )
    for k in ('D27EE25F', '2BF47BBF')
}
STONE, WALL, STEEL, EDGE = 'limestone', 'rubble', 'steel', 'concrete'
MID = (
    (0, -4.2),
    (66, -4.36),
    (90, -3.78),
    (114, -2.9),
    (138, -2.1),
    (162, -1.5),
    (186, -0.89),
    (210, -0.79),
    (240, -0.6),
    (356, 0.0),
)  # how far right of the survey's road the bridge's middle lies
PIERS = ((105.8, 252.45), (171.8, 251.75))  # along, their tops
SUPPORTS = (105.8, 171.8, 236.0)
ARCHES = (
    (40.6, 254.0, 104.4, 253.7, 261.5),
    (107.2, 253.4, 170.4, 252.75, 260.2),
    (173.2, 252.6, 233.2, 252.0, 258.75),
)  # the ribs' lower edge: foot, foot, crown
IGNORE = [(62.1, 137.4, 64.5, 139.8, 'twigs of the trees beside the railing')]
RIBS = (-9.3, -3.9, 3.9, 9.3)
HALF = 12.03
KERB = 6.7  # the pavements' edges lie that far from the middle, on both sides and all the way (scan)
LAMPS = (
    (39.6, -16.0, 7.8),
    (55.9, -16.2, 7.5),
    (72.1, -16.3, 7.5),
    (88.6, -15.9, 8.1),
    (104.6, -15.2, 8.7),
    (120.8, -14.6, 9.4),
    (137.0, -14.1, 9.8),
    (153.2, -13.6, 10.3),
    (169.5, -13.2, 10.8),
    (185.6, -12.9, 11.0),
    (201.8, -12.6, 11.2),
    (218.0, -12.7, 11.2),
    (234.2, -12.6, 11.3),
)
POLES = (
    (38.9, -4.9),
    (61.5, -4.4),
    (84.2, -4.0),
    (106.8, -3.9),
    (129.4, -2.8),
    (151.2, -2.0),
    (173.1, -1.5),
    (194.2, -1.5),
    (214.8, -1.1),
    (236.8, -0.9),
)


def mid(s):
    return float(np.interp(s, *zip(*MID)))


def build(b):
    m = Bridge('wettsteinbruecke', AXIS)
    z = m.z
    m.ways = [m.ways[0], *m.ways[2:4]]
    q = m.aside(mid)
    q.ways = [('road', 2 * KERB, m.ways[0][2], q.line), *m.ways[1:]]
    under = lambda s: z(s) - 0.45
    with b.part('deck'):
        q.deck(b, HALF, HALF, 0.55, EDGE, kerb=(0.38, 0.32), between='paving', more=[s for s, _ in MID[1:-1]])
    with b.part('arches'):
        for u, zu, v, zv, crown in ARCHES:
            h = crown - (zu + zv) / 2
            ss = np.linspace(0, 1, b.pick(17, 9, 5))
            low = [(u + (v - u) * t, zu + (zv - zu) * t + 4 * h * t * (1 - t)) for t in ss]
            up = [(s + (0.35 - 0.7 * t), y + 0.8 + 0.3 * (2 * t - 1) ** 2) for t, (s, y) in zip(ss, low)]
            for o in RIBS:
                q.rib(b, up, low, o - 0.45, o + 0.45, STEEL)
            for t, k in enumerate(np.linspace(-1, 1, 9)):
                s = (u + v) / 2 + k * ((v - u) / 2 - 0.1)
                y = float(np.interp(s, *zip(*up)))
                y = min(y, up[0][1] + 0.2) if t == 0 else min(y, up[-1][1] + 0.2) if t == 8 else y
                if y > z(s) - 1.5 or (b.lod == 2 and t % 4):
                    continue
                for o in RIBS if b.lod < 2 else (RIBS[0], RIBS[3]):
                    q.shaft(
                        b,
                        [
                            (y - (0.6 if t in (0, 8) else 0.25), s - 0.25, s + 0.25, o - 0.3, o + 0.3),
                            (z(s) - 0.5, s - 0.25, s + 0.25, o - 0.3, o + 0.3),
                        ],
                        STEEL,
                        cap=False,
                        bottom=t in (0, 8),
                    )
    with b.part('girders'):
        for o in RIBS[1:3] if b.lod < 2 else ():
            q.bar(b, 39.4, 234.0, o - 0.24, o + 0.24, -1.95, -0.5, STEEL)
        if b.lod == 0:
            for u, _, v, _, _ in ARCHES:
                for k in np.linspace(-1, 1, 17)[1:-1]:
                    s = (u + v) / 2 + k * ((v - u) / 2 - 0.1)
                    q.bar(b, s - 0.15, s + 0.15, -9.6, 9.6, -1.35, -0.5, STEEL)
    with b.part('piers'):
        for c, t in PIERS:
            g = m.ground(c, mid(c), 4, 24) - 2.5
            n = b.pick(7, 4, 2)

            def ring(h, w, o):
                return [
                    q.line.P(c + w * math.cos(a), e * (o - w * 0.75) + w * 0.75 * math.sin(a), h)
                    for e, r in ((1, range(n + 1)), (-1, range(n, 2 * n + 1)))
                    for a in (math.pi * i / n for i in r)
                ][::-1]

            lv = [(g, 2.75, 12.3), (246.35, 2.7, 12.25), (246.4, 2.4, 11.9), (t - 0.85, 2.0, 11.35)]
            b.rings([ring(*r) for r in (lv if b.lod < 2 else (lv[0], lv[-1]))], WALL, 40)
            b.rings([ring(t - 0.87, 2.15, 11.5), ring(t, 2.15, 11.5)], STONE, 40, cap1=STONE, cap0=STONE)
            for o in RIBS:
                q.shaft(
                    b,
                    [(t - 0.02, c - 1.5, c + 1.5, o - 0.55, o + 0.55), (t + 1.6, c - 0.75, c + 0.75, o - 0.5, o + 0.5)],
                    EDGE,
                )
    with b.part('banks'):
        q.arcade(
            b,
            [(21.5, 34.5, z(28) - 10.5, z(28) - 4.0)],
            14.0,
            39.8,
            HALF - 0.45,
            HALF - 0.45,
            under,
            STONE,
            n=(12, 8, 4),
            ends=True,
        )
        q.dam(b, m.s0 + 0.1, 14.2, HALF - 0.47, HALF - 0.47, under, STONE)
        for u, v in ((14.03, 21.5), (34.5, 39.78)):
            q.shaft(
                b, [(None, u, v, -HALF + 0.47, HALF - 0.47), (z(28) - 10.45, u, v, -HALF + 0.47, HALF - 0.47)], STONE
            )
        q.shaft(b, [(None, 38.0, 42.0, -HALF + 0.9, HALF - 0.9), (253.95, 38.0, 41.6, -HALF + 0.9, HALF - 0.9)], STONE)
        q.shaft(
            b, [(None, 231.7, 238.3, -HALF + 0.9, HALF - 0.9), (251.95, 232.1, 238.0, -HALF + 0.9, HALF - 0.9)], STONE
        )
        q.dam(b, 233.9, 243.2, HALF - 0.47, HALF - 0.47, under, STONE)
        q.bar(b, 252.3, 255.2, HALF - 0.4, 13.35, -0.5, 0.24, EDGE)  # the head of the stairs
        q.dam(b, 243.1, m.s1 - 0.1, HALF - 0.45, HALF - 0.45, under, STONE, step=6.0)
    if b.lod == 2:
        return
    with b.part('railings'):
        for e in (-1, 1):  # (open where the stairs to the bank begin)
            for u, v in ((3.0, 252.3), (255.2, m.s1 - 2)):
                q.rail(b, u, v, e * (HALF - 0.18), 1.2, 3.0, STEEL, base=0.38, rows=(1.0, 0.55))
    with b.part('lamps'):
        for s, *oo in LAMPS:
            for o in oo:
                x, y, _ = q.line.P(s, max(-11.88, min(11.88, o - mid(s))), 0)
                b.lathe(
                    x,
                    y,
                    [(0.08, z(s) + 0.3), (0.05, z(s) + 4.15), (0.22, z(s) + 4.2), (0.2, z(s) + 4.35), (0, z(s) + 4.4)],
                    STEEL,
                    b.pick(6, 4),
                )
        for s, o in POLES:
            x, y, _ = m.line.P(s, o, 0)
            b.lathe(x, y, [(0.14, z(s) - 0.05), (0.09, z(s) + 10.6), (0, z(s) + 10.72)], STEEL, b.pick(8, 5))
            m.beam(b, (s, o - 3.6, z(s) + 6.55), (s, o + 3.6, z(s) + 6.55), 0.07, 0.07, STEEL)
