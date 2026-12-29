"""Hardturmviadukt, Zürich (1969): the railway from the station Hardbrücke, and a second line from Altstetten, on one long box of prestressed concrete over the Hardturm quarter and the Limmat to the Käferberg tunnel.

Published (de.wikipedia.org/wiki/Hardturmviadukt): 1,126 m; box girders at most 2.21 m deep that run on over seven spans each and are parted on broad piers; 33 m from pier to pier, 43 m over the Limmat; piers up to 24 m high.
Measured: the cadastral survey (Amtliche Vermessung, canton Zürich): every pier, its place, how long and how wide; the edges of the decks, the place where they part, the abutments and the solid ramp at the station's end.
swissSURFACE3D: the walks beside the ballast, the platform, the walls against noise by the river, every mast and signal with its height.
From photos: that the columns stand in pairs under the edges of the box, single ones under the western line that grow narrower towards the top; their cut corners; that the broad piers are solid.
Assumed: the beam between the two columns that stand beside the box; how far the broad piers grow narrower towards the top (a tenth); that the box is 2.2 m deep all along.
Looked at, Wikimedia Commons: "Hardturmviadukt 2 DJB", "Hardturmviadukt 190517", "Hardturmviadukt & Höngg", "SBB RABe 514 DTZ Hardturmviadukt", "SBB Re 6-6 Hardturmviadukt", "Hardturm Eisenbahnbrücke über die Limmat", ETH library "Com F67-11339" and "-11340".
Along the bridge: metres on the left one of the two tracks from the station Hardbrücke to the Käferberg; along the western line: metres from its abutment to where it comes to the other. Across: to the right."""

import numpy as np
from kit.bridge import Bridge

CONC, W = 'concrete', 0.85  # W: the walk beside the ballast
AXIS = '0+1+2+3+4'
SPLIT, JOINT, END = (
    884.7,
    932.0,
    966.2,
)  # where the two decks become one; where the rails of the second line come to the first one's, and where they are one
RIGHT = (
    (0, 12.6),
    (79.7, 11.7),
    (107.5, 10.2),
    (143.4, 8.4),
    (156, 7.9),
    (167, 7.6),
    (178, 7.4),
    (190, 7.2),
    (200, 7.1),
    (640, 7.15),
    (900, 7.0),
    (1290, 6.95),
    (1342, 6.8),
    (1409.6, 6.7),
)
LEFT = (
    (0, 3.3),
    (884.69, 3.3),
    (884.7, 9.95),
    (897, 8.15),
    (910, 6.6),
    (922, 5.4),
    (933.5, 4.6),
    (943.6, 4.2),
    (954.7, 3.65),
    (960, 3.4),
    (980, 3.25),
    (1290, 3.3),
    (1330, 3.5),
    (1409.6, 3.65),
)
BOX = (
    (0, -1.25),
    (884.69, -1.25),
    (884.7, -7.6),
    (898.9, -6.2),
    (929.3, -2.85),
    (959.8, -1.45),
    (990, -1.25),
    (1409.6, -1.25),
)  # its left side; the right one is at 4.95
PAIRS = (
    263.0,
    299.1,
    455.9,
    528.3,
    564.5,
    600.7,
    633.8,
    698.1,
    733.4,
    768.4,
    806.9,
    837.9,
    868.7,
    959.7,
    990.3,
    1020.8,
    1054.1,
    1087.6,
    1154.4,
    1187.9,
    1222.9,
    1259.9,
    1299.9,
    1342.6,
)
OTHER = (
    (336.4, ((-2.06, 1.0, 1.8), (7.11, 1.0, 1.8))),
    (377.5, ((1.8, 2.8, 2.8),)),
    (418.7, ((1.8, 2.8, 2.8),)),
    (929.2, ((-1.94, 1.0, 1.8), (3.96, 1.0, 1.8))),
)  # along, (across, how long, how wide)
BROAD = ((492.0, 1.79, 3.55, 8.0), (667.5, 1.77, 3.5, 8.0), (898.9, -0.58, 5.2, 13.1), (1121.0, 1.83, 3.5, 8.0))
WEST = (
    (24.5, 0.2, 1.1, 1.6),
    (51.4, 0.25, 1.1, 1.6),
    (85.2, 0.1, 1.1, 1.6),
    (119.1, 0.0, 1.1, 1.6),
    (152.9, 0.05, 1.1, 1.6),
    (184.2, 0.15, 1.0, 1.8),
    (213.4, 0.2, 3.5, 4.05),
    (243.0, 0.6, 1.0, 2.5),
    (274.0, 0.45, 1.0, 2.5),
    (304.9, 0.55, 1.0, 2.5),
    (335.9, 0.45, 1.0, 2.5),
    (366.9, 0.55, 1.0, 2.5),
    (397.9, 0.35, 1.0, 2.55),
    (428.9, 0.15, 3.5, 4.05),
    (459.9, 0.5, 1.0, 2.6),
    (490.9, 0.55, 1.0, 2.5),
    (522.0, 0.45, 1.0, 2.55),
    (560.0, 0.35, 1.0, 2.45),
    (590.8, 0.5, 1.0, 2.5),
    (621.6, 0.45, 1.1, 2.55),
)
MASTS = (
    (105.2, 8.2, 8.2),
    (152.2, 9.2, 9.4),
    (169.0, 8.2, 8.9),
    (200.1, 8.3, 8.4),
    (238.3, 7.5, 7.6),
    (268.4, 7.2, 7.5),
    (296.3, 7.5, 7.4),
    (324.2, 7.6, 7.5),
    (352.1, 7.7, 7.6),
    (379.9, 7.7, 7.8),
    (407.9, 7.7, 7.9),
    (435.8, 7.8, 7.9),
    (463.4, 7.9, 8.2),
    (491.2, 8.1, 8.1),
    (519.3, 7.9, 8.0),
    (547.2, 7.8, 7.9),
    (575.0, 7.9, 7.7),
    (602.8, 7.8, 7.7),
    (630.6, 7.6, 7.6),
    (658.3, 7.5, 7.6),
    (686.6, 7.9, 7.9),
    (716.7, 7.7, 7.9),
    (746.8, 7.9, 7.9),
    (776.8, 7.9, 7.9),
    (807.2, 8.2, 8.2),
    (838.0, 9.5, 9.1),
    (868.6, 8.3, 8.3),
    (913.5, 11.5, 8.5),
    (959.8, 10.6, 9.9),
    (1008.3, 11.2, 8.2),
    (1054.3, 11.1, 8.2),
    (1094.3, 8.5, 8.5),
    (1136.6, 11.1, 8.5),
    (1178.9, 10.9, 8.3),
    (1222.9, 10.9, 7.8),
    (1259.9, 10.9, 7.8),
    (1299.9, 10.9, 7.6),
    (1342.8, 7.6, 7.5),
    (1388.3, 7.1, 7.4),
)  # their height on the left and on the right
WEST_MASTS = (257.9, 289.0, 319.8, 350.9, 381.8, 413.0, 444.1, 475.1, 506.0, 537.2, 567.6, 599.1, 632.1)
LAMPS = ((82.9, 4.3, 5.9), (97.8, 3.9, 5.9), (112.9, 3.0, 5.9), (126.0, 3.5, 6.1))  # on the platform
SIGNALS = (
    (123.0, -3.1, 6.5),
    (125.6, -2.5, 6.5),
    (410.6, -2.7, 6.0),
    (420.5, 7.0, 6.1),
    (421.5, -2.2, 6.2),
    (790.8, -2.9, 5.45),
    (790.8, 6.9, 5.3),
    (812.4, -2.95, 5.3),
    (812.4, 6.75, 7.0),
    (1360.5, -2.8, 5.2),
)
BEAMS = {
    105.2: 8.1,
    807.2: 7.9,
    838.0: 7.6,
    868.6: 8.1,
    913.5: 7.9,
    959.8: 8.0,
    1008.3: 8.1,
    1054.3: 8.1,
    1094.3: 8.4,
    1136.6: 8.0,
    1178.9: 7.9,
    1222.9: 7.65,
    1259.9: 7.6,
    1299.9: 7.65,
    1342.8: 7.6,
    1388.3: 7.1,
}  # where a beam goes across over the tracks, its upper edge
WEST_SIGNALS = ((562.8, -2.95, 5.0), (563.4, 2.75, 5.7))
WALLS = (1177.6, 1386.4)
WEST_AT = (
    677.6,
    686.2,
    706.9,
    718.8,
    755.2,
    778.4,
    810.6,
)  # where the piers of the western line that stand apart lie along the bridge
SUPPORTS = tuple(sorted([*PAIRS, *(s for s, _ in OTHER), *(s for s, *_ in BROAD), *WEST_AT]))
BESIDE = 'a portal over the tracks beside the viaduct'
OVER, TOWER = (
    'the Hardbrücke and the roofs of its station stand over the tracks: the app draws them by themselves',
    'a mast 26 m high beside the tracks, no part of the viaduct',
)
IGNORE = [
    ([(379.9, -519.1), (376.2, -517.6), (378.2, -512.6), (381.9, -514.1)], 411.1, 416.6, BESIDE),
    ([(350.5, -488.9), (346.8, -487.5), (348.2, -483.8), (351.9, -485.3)], 409.7, 416.7, BESIDE),
    ([(433.8, -540.7), (429.6, -539.0), (431.7, -533.8), (435.8, -535.5)], 409.2, 413.3, BESIDE),
    (
        [(392.8, -512.1), (390.8, -511.3), (391.6, -509.2), (393.7, -510.0)],
        409.6,
        414.8,
        'the lamp here, whose head the scan counts as a wire',
    ),
    ([(166.3, 345.9), (166.9, 347.6), (168.3, 347.0), (167.7, 345.3)], 417.0, 418.2, 'a sign on the wall'),
    ([(495.8, -560.6), (455.9, -544.6), (462.6, -527.8), (502.5, -543.8)], 406.3, 424.8, OVER),
    (
        [
            (455.9, -544.6),
            (434.8, -536.2),
            (423.9, -531.9),
            (417.8, -529.5),
            (424.5, -512.7),
            (430.6, -515.1),
            (441.5, -519.4),
            (462.6, -527.8),
        ],
        407.9,
        426.0,
        OVER,
    ),
    ([(410.1, -526.9), (399.9, -522.9), (406.6, -506.1), (416.8, -510.2)], 410.1, 438.3, TOWER),
]


def build(b):
    m = Bridge('hardturmviadukt', AXIS)
    near, far = b.lod == 0, b.lod == 2
    of = lambda t: lambda s: float(np.interp(s, *zip(*t)))
    R, L, X = of(RIGHT), of(LEFT), of(BOX)
    q = m.along(7)
    last = 638.4
    second = lambda s: next(i for i, a in ((5, 64.48), (6, 924.3), (8, 1279.77), (9, 1e9)) if s <= a)
    at = lambda s, i: m.ways[i][3].cross(*m.line.at(s))
    G = b.pick((-0.7625, -0.6725, 0.6725, 0.7625), (), ())

    def deck(m, s0, s1, tracks, l, r, box, more=(), ends=False):
        """A deck from s0 to s1: the ballast at the height of its tracks, a lower walk along both edges, and its body. tracks(s): [(across, height, the rails' places)]; box(s): the sides of the girder below it, None: a slab."""

        def section(s):
            t = tracks(s)
            a, c = -l(s), r(s)
            top = [(o + d, h) for o, h, g in t for d in g]
            hl, hr = t[0][1], t[-1][1]
            top = [(a + W, hl), *(top if near else []), (c - W, hr)]
            z = m.z(s)
            x = box and box(s)
            low = (
                [(a, hl - 0.6), (c, hr - 0.6)]
                if not x
                else [(a, hl - 0.6), (x[0], z - 2.2), (x[1], z - 2.2), (c, hr - 0.6)]
                if far
                else [
                    (a, hl - 0.6),
                    (x[0], z - 0.85),
                    (x[0], z - 2.2),
                    (x[1], z - 2.2),
                    (x[1], z - 0.85),
                    (c, hr - 0.6),
                ]
            )
            walk = lambda o, e, h: [(o, h - 0.25), (e, h - 0.25)] if near else [(o, h - 0.25)]
            return low + walk(c, c - W, hr) + top[::-1] + walk(a, a + W, hl)[::-1]

        n = len(section((s0 + s1) / 2))
        k = len(tracks((s0 + s1) / 2))
        lows = 2 if not box else 4 if far else 6
        tops = n - lows - (4 if near else 2) - 1
        walk = 2 if near else 1
        mats = (
            [CONC] * (lows - 1)
            + [CONC]
            + [CONC] * walk
            + (['ballast', *['rail', 'ballast'] * (tops // 2)] if near else ['ballast'] * tops)
            + [CONC] * walk
        )
        mats += [CONC] * (n - len(mats))
        m.run(b, m.stations(b, s0, s1, more=[s for s in more if s0 < s < s1]), section, mats, ends=ends)

    z = m.z
    mine = lambda s: (0.0, z(s), G)
    two = lambda s: [mine(s), (*at(s, second(s)), G)]
    west = lambda s: (*at(s, 7), G)
    girder = lambda s: (X(s), 4.95)

    def joining(s):
        o, h = at(s, 7)
        return [(min(o, -0.05), h, G[:2]), *two(s)]  # (its right rail ends at the other track's left one)

    bends = [
        float(s)
        for w in b.pick((5, 6, 8, 9), (5,), ())
        for s in m.line.to(
            *np.array([m.ways[w][3].P(s, 0, 0)[:2] for s in m.ways[w][3].corners(b.pick(0.03, 0.15, 0.6))]).T
        )[0]
    ]
    cuts = b.pick(
        [s for s, _ in RIGHT[1:9]] + [s for s, _ in LEFT[3:]], [79.7, 143.4, 200, 910, 933.5, 960], [143.4, 922, 960]
    )
    with b.part('deck'):
        deck(m, m.s0, 231.5, two, L, R, None, [*bends, *cuts], ends=CONC)
        deck(m, 231.5, SPLIT, two, L, R, girder, [*bends, *cuts])
        deck(m, SPLIT, JOINT, lambda s: [west(s), *two(s)], L, R, girder, [*bends, *cuts], ends=CONC)
        deck(m, JOINT, END, joining, L, R, girder, [*bends, *cuts])
        deck(m, END, 1382.9, two, L, R, girder, [*bends, *cuts])
        deck(m, 1382.9, m.s1, two, L, R, None, ends=CONC)
        c = of([(s, o) for s, o, *_ in WEST])
        deck(
            q,
            q.s0,
            last,
            lambda s: [(0.0, q.z(s), G)],
            lambda s: 3.25,
            lambda s: 3.25,
            lambda s: (c(s) - 1.4, c(s) + 1.4),
            ends=CONC,
        )
        if not far:
            o1 = lambda s: at(s, second(s))[0] - 1.65
            m.run(
                b,
                m.stations(b, m.s0 + 0.05, 126.5, more=[s for s in bends if 1 < s < 126]),
                lambda s: [(1.65, z(s) - 0.1), (o1(s), z(s) - 0.1), (o1(s), z(s) + 0.72), (1.65, z(s) + 0.72)],
                [None, CONC, 'paving', CONC],
                ends=False,
            )
            v = m.s0 + 0.05
            b.face(
                [
                    m.line.P(v, 1.65, z(v) - 0.1),
                    m.line.P(v, o1(v), z(v) - 0.1),
                    m.line.P(v, o1(v), z(v) + 0.72),
                    m.line.P(v, 1.65, z(v) + 0.72),
                ],
                CONC,
            )
            b.face(
                [
                    m.line.P(126.5, 1.65, z(126.5) - 0.1),
                    m.line.P(126.5, 1.65, z(126.5) + 0.72),
                    m.line.P(126.5, o1(126.5), z(126.5) + 0.72),
                    m.line.P(126.5, o1(126.5), z(126.5) - 0.1),
                ],
                CONC,
            )

    def solid(m, s0, s1, l, r, step=9.0):
        """Between walls, filled: a ramp or an abutment."""
        low = lambda s, o: min(m.ground(u, o, 0, 0.5) for u in np.clip([s - step / 2, s, s + step / 2], s0, s1)) - 1.5

        def section(s):
            t = m.z(s) - b.pick(0.4, 0.45, 0.5)
            u = at(s, second(s))[1] - m.z(s) + t if m is not q else t
            a, c = -l(s), r(s)
            return [
                (a, min(t - 0.3, low(s, a))),
                (c, min(u - 0.3, low(s, c))),
                (c, u),
                (a, t),
            ]  # (the second track lies a little higher or lower)

        m.run(b, m.stations(b, s0, s1, b.pick(step, 2 * step, None)), section, [None, CONC, None, CONC], ends=False)
        for s in (s0, s1):
            v = [m.line.P(s, *p) for p in section(s)]
            b.face(v if s == s0 else v[::-1], CONC)

    k = lambda v: lambda s: v
    with b.part('ends'):
        solid(m, m.s0, 107.5, k(3.05), lambda s: R(s) - 0.25)
        solid(
            m,
            107.5,
            224.6,
            k(1.15),
            of(((107.5, 8.1), (120.5, 7.3), (143.3, 6.3), (155, 6.0), (170, 5.4), (181, 5.2), (193, 5.0), (225, 4.95))),
        )
        solid(m, 224.6, 231.5, k(2.25), k(5.95))
        solid(m, 1376.4, m.s1, k(2.45), k(5.6))
        solid(q, q.s0, 4.9, k(2.95), k(2.95))

    def column(m, s, o, t, w, top, w1=None, cut=0.22, cap=None):
        """A column with its corners cut, from the land up."""
        g = m.ground(s, o, t, w) - 2.5
        w1 = w1 or w

        def ring(z, w):
            a, c = t / 2, w / 2
            e = cut
            p = (
                [(-a, -c + e), (-a, c - e), (-a + e, c), (a - e, c), (a, c - e), (a, -c + e), (a - e, -c), (-a + e, -c)]
                if near and cut
                else [(-a, -c), (-a, c), (a, c), (a, -c)]
            )
            return [m.line.P(s + x, o + y, z) for x, y in p]

        b.rings([ring(g, w), ring(top, w1)], CONC, cap1=cap, cap0=None)

    with b.part('piers'):
        for s in PAIRS:
            if far:
                column(m, s, 1.85, 1.0, 6.2, z(s) - 2.1)
            else:
                for o in (-0.35, 4.05):
                    column(m, s, o, 1.0, 1.8, z(s) - 2.1)
        for s, cs in OTHER:
            for o, t, w in cs:
                column(m, s, o, t, w, z(s) - 2.1, cut=0.8 if t > 2 else 0.22)
            if s == 336.4:
                m.shaft(
                    b,
                    [(z(s) - 2.25, s - 0.55, s + 0.55, -3.0, 8.05), (z(s) - 1.2, s - 0.55, s + 0.55, -3.0, 8.05)],
                    CONC,
                    bottom=True,
                )  # (they stand beside the box, on both sides of a road: a beam carries it)
        for s, o, t, w in BROAD:
            column(
                m, s, o, t, w, z(s) - 2.1, w * 0.9 if s != 898.9 else 11.6, cut=0, cap=CONC
            )  # (they are wider than the box)
        for s, o, t, w in WEST:
            column(
                q,
                s,
                o,
                t,
                w,
                q.z(s) - 2.1,
                w if w < 2 else w * 0.9 if w > 4 else w * 0.78,
                cut=0.35 if w == 1.6 else 0 if w > 4 else 0.22,
                cap=CONC if w > 4 else None,
            )
    if far:
        return
    left, right = lambda s: 0.12 - L(s), lambda s: R(s) - 0.12
    inner = b.pick(0.0, 0.2, 0.2)
    with b.part('railings'):
        for r, s0, s1, o in (
            (m, 79.7, 868.0, left),
            (m, SPLIT + 0.3, WALLS[0], left),
            (m, 79.7, WALLS[0], right),
            (q, 5.0, last, lambda s: -3.13),
            (q, 5.0, 619.0, lambda s: 3.13),
        ):
            r.rail(b, s0, s1, o, 1.0, 16.0, base=-0.25, w=0.08)
    with b.part('noise walls'):
        for f, k in ((left, -1), (right, 1)):
            m.run(
                b,
                m.stations(b, *WALLS, more=[1290, 1330, 1342]),
                lambda s: [
                    (f(s) - k * inner + e, z(s) + h)
                    for e, h in ((-0.08, -0.3), (0.08, -0.3), (0.08, 2.2), (-0.08, 2.2))
                ],
                'aluminium',
                ends=True,
            )

    def mast(m, s, o, h, to, w=0.24):
        y = m.z(s)
        c, r = np.array(m.line.P(s, o, 0))[:2], np.array(m.line.at(s)[1])[:2]
        t = np.array(m.line.way(s))[:2]  # (straight, also beside a bend of the line)
        ring = lambda z, e: [(*(c + t * i * e + r * j * e), z) for i, j in ((-1, -1), (-1, 1), (1, 1), (1, -1))]
        b.rings([ring(y - 0.27, w / 2), ring(y + h, w * 0.35)], 'steel', cap1='steel', cap0=None) if near else m.stick(
            b, (s, o, y - 0.25), (s, o, y + h), w, (0, 1 if o > 0 else -1, 0), w
        )
        if near and to is not None:
            m.stick(b, (s, o, y + 6.5), (s, to, y + 6.3), 0.09, (1, 0, 0), 0.09)
            m.stick(b, (s, o, y + 5.6), (s, o + (to - o) * 0.75, y + 6.3), 0.07, (1, 0, 0), 0.07)

    with b.part('masts'):
        for s, hl, hr in MASTS:
            l, r = (
                -L(s) + (0.4 if near or not WALLS[0] < s < WALLS[1] else 0.6) if s > 200 else -2.95,
                R(s) - (0.35 if near or not WALLS[0] < s < WALLS[1] else 0.6),
            )
            over = BEAMS.get(s)
            mast(m, s, l, hl, None if over else 0.0)
            mast(m, s, r, hr, None if over else at(s, second(s))[0])
            if over:
                m.beam(b, (s, l, z(s) + over - 0.2), (s, r, z(s) + over - 0.2), 0.3, 0.4, 'steel', caps=not near)
        for s, o, h0, h1 in ((913.5, -0.4, 7.8, 10.9),):
            m.stick(b, (s, o, z(s) + h0), (s, o, z(s) + h1), 0.2, (0, 1, 0), 0.2)
        for s in WEST_MASTS:
            mast(q, s, 2.8, 11.15, 0.0)
        for s, o, h in WEST_SIGNALS:
            mast(q, s, o, h, None, 0.16)
        for s, o, h in LAMPS + SIGNALS:
            mast(m, s, o, h, None, 0.16)
        for s, o, h in SIGNALS[2:]:
            e = b.pick(0.4, 0.4)
            m.shaft(
                b,
                [(z(s) + h - 1.9, s - 0.2, s + 0.2, o - e, o + e), (z(s) + h - 0.1, s - 0.2, s + 0.2, o - e, o + e)],
                'steel',
                bottom=True,
            )
        m.shaft(
            b,
            [(z(870.4) - 0.3, 869.0, 871.8, -6.5, -3.7), (z(870.4) + 2.42, 869.0, 871.8, -6.5, -3.7)],
            CONC,
            bottom=True,
        )
