"""Schwarzwaldbrücke, Basel (1970 – 1973): four box girders of prestressed concrete side by side, the motorway in the middle, a street on either side of it, and the four carriageways that lead up to it from Grossbasel.

Published (de.wikipedia.org/wiki/Schwarzwaldbrücke_(Basel)): prestressed concrete, 233.5 m long, 47.7 m wide, ten lanes, two rows of four piers, spans of 55.2 m (Grossbasel), 119 m and 59.5 m (Kleinbasel).
Measured: the cadastral survey of Basel-Stadt: every pier in the river and every column on land, its place, its length and its width. swissSURFACE3D: the edges of the deck and of every carriageway, their heights, the walls, the lamps, the wall along the upstream edge.
From a photo ("Schwarzwaldbruecke Basel.JPG", Wikimedia Commons), placed by the 17 lamps in it that the scan has, too (they fit to 4 pixels in 1,920): how much narrower the piers are at the water, how deep the girders are.
Usual, not measured: how thick the slabs of the carriageways are, the girders' inner faces, that the wall upstream is of glass.
Along the bridge: metres from where the motorway leaves the ground in Grossbasel; across: to the right, up the river."""

import numpy as np
from kit.bridge import PAINT, Bridge

CONC, ROAD, WALK, STEEL = 'concrete', 'road', 'paving', 'steel'
AXIS = '0+6'
A0, P0, P1, A1 = 225.9, 281.07, 400.02, 459.5
SKEW = -0.0656  # the piers stand so much further along for each metre across
BOX, W, FOOT = (
    (-23.2, -11.2, 1.4, 13.4),
    3.25,
    2.5,
)  # the four girders: their middles, half as wide as they are; the piers' feet at the water
ROWS = (107.0, 124.0, 141.0, 158.0, 175.1, 192.1, 209.1)
# the columns on land, 0.6 m along and 1.6 m (or as said) across: the ways they carry, how thick the slab on them is, where they stand
COLUMNS = (
    ((0,), 1.3, ((29.2, 0.12),)),
    (
        (2, 0),
        1.3,
        (
            (53.7, 0.03),
            (60.1, -9.03),
            (83.45, -9.16),
            (83.45, -0.15),
            *((s, o) for s in ROWS for o in (-7.69 if s == 192.1 else -9.25, -0.3)),
        ),
    ),
    (
        (3,),
        1.1,
        (
            (73.4, -27.34),
            (89.6, -30.16),
            (107.1, -32.0),
            (123.9, -32.7),
            (141.1, -32.6),
            (158.0, -31.7),
            (175.2, -30.4),
            (192.1, -28.9),
            (209.5, -27.2),
        ),
    ),
    (
        (1,),
        1.1,
        (
            (43.6, 14.1),
            (71.5, 16.4),
            (90.1, 17.5),
            (107.0, 18.4),
            (124.1, 19.1),
            (141.0, 19.4),
            (158.2, 19.6),
            (175.0, 19.2),
            (192.2, 18.4),
            (208.9, 17.2),
        ),
    ),
    (
        (10,),
        0.9,
        (
            (124.0, -25.1),
            (124.0, -17.35),
            (141.0, -25.1),
            (141.0, -17.35),
            (158.0, -25.1),
            (158.0, -17.35),
            (175.0, -23.6),
            (175.0, -17.4),
            (192.0, -22.06),
            (209.4, -20.4),
        ),
    ),
    ((11,), 0.9, tuple((s, 8.45, 1.98) for s in ROWS[1:])),
)
SUPPORTS = (
    29.2,
    43.6,
    53.7,
    60.1,
    71.5,
    73.4,
    83.45,
    89.9,
    *ROWS,
    116.0,
    A0 - 0.8,
    P0,
    P1,
)  # (at 116 m the ramps' solid part ends)
# lamps on the walls of the two outer ramps and on the upstream edge: where along the bridge, how high over the line
LAMPS3 = ((60.3, 11.0), (86.1, 11.1), (113.1, 11.1), (137.0, 11.0), (163.2, 10.6), (191.1, 10.2), (216.0, 10.1))
LAMPS1 = ((60.0, 11.1), (87.5, 11.4), (111.6, 11.4), (137.6, 11.3), (163.4, 10.9), (190.8, 10.3), (212.6, 10.2))
LAMPSR = (240.2, 268.3, 296.2, 323.7, 354.1, 382.1, 410.3, 438.2)
SCREEN = (
    (295.0, 395.5, 396.5, 432, 444, 456, 459.3),
    (2.5, 2.5, 2.95, 2.95, 2.85, 2.7, 2.7),
)  # the top of the wall along the upstream edge, over the line
SIGN, LORRY = 'signs over the lanes, not modelled', 'a lorry or a van on the bridge'
QUEUE = 'lorries that stood on the motorway when the scan was flown'
IGNORE = [
    ([(29.2, -49.8), (28.0, -47.0), (31.2, -45.7), (32.4, -48.4)], 264.6, 269.3, SIGN),
    ([(32.4, -113.2), (26.9, -99.2), (29.9, -98.0), (35.5, -112.0)], 261.3, 265.3, LORRY),
    (
        [
            (58.4, -135.1),
            (55.6, -127.5),
            (39.3, -86.5),
            (30.2, -64.3),
            (14.5, -27.3),
            (2.8, -1.2),
            (-12.0, 32.6),
            (-8.2, 34.4),
            (6.6, 0.5),
            (18.4, -25.6),
            (34.1, -62.7),
            (43.2, -84.9),
            (59.5, -126.0),
            (62.3, -133.7),
        ],
        260.6,
        265.3,
        QUEUE,
    ),
    (
        [
            (-12.0, 32.6),
            (-29.2, 71.4),
            (-42.2, 98.9),
            (-60.2, 138.8),
            (-78.7, 180.8),
            (-87.8, 201.4),
            (-84.0, 203.1),
            (-74.9, 182.5),
            (-56.4, 140.5),
            (-38.3, 100.7),
            (-25.4, 73.1),
            (-8.2, 34.4),
        ],
        260.6,
        264.3,
        QUEUE,
    ),
    (
        [
            (36.2, -111.7),
            (28.0, -91.1),
            (19.0, -69.0),
            (3.3, -32.2),
            (-8.4, -6.2),
            (-23.2, 27.6),
            (-19.0, 29.5),
            (-4.2, -4.3),
            (7.5, -30.3),
            (23.2, -67.2),
            (32.3, -89.3),
            (40.5, -110.0),
        ],
        260.6,
        265.2,
        QUEUE,
    ),
    (
        [
            (-23.2, 27.6),
            (-40.3, 66.3),
            (-53.2, 93.8),
            (-71.4, 133.8),
            (-82.8, 159.9),
            (-78.6, 161.7),
            (-67.1, 135.7),
            (-49.1, 95.7),
            (-36.1, 68.2),
            (-19.0, 29.5),
        ],
        260.7,
        264.3,
        QUEUE,
    ),
    ([(53.9, -138.3), (52.6, -134.7), (62.9, -130.9), (64.2, -134.4)], 262.4, 269.9, SIGN),
    ([(-65.0, 136.5), (-66.6, 140.3), (-55.9, 144.9), (-54.4, 141.4)], 261.6, 269.3, SIGN),
    ([(29.1, -49.8), (27.9, -47.1), (29.8, -46.3), (30.9, -49.0)], 261.6, 269.1, SIGN),
    ([(18.1, -112.4), (16.1, -107.3), (28.6, -102.3), (30.6, -107.4)], 261.7, 265.8, LORRY),
    ([(55.5, -136.8), (62.6, -134.2), (61.6, -131.8), (54.6, -134.4)], 262.4, 269.9, SIGN),
    ([(13.1, -60.4), (23.7, -55.9), (22.5, -53.2), (11.9, -57.7)], 261.6, 269.1, SIGN),
    ([(25.4, -51.0), (29.5, -49.2), (28.5, -46.8), (24.3, -48.6)], 261.6, 269.1, SIGN),
    ([(-32.1, 9.2), (0.9, 23.6), (-0.7, 27.2), (-33.7, 12.8)], 261.5, 268.7, SIGN),
    ([(-17.7, 70.6), (-11.7, 73.2), (-12.7, 75.4), (-18.7, 72.8)], 261.6, 267.8, SIGN),
    ([(-53.3, 85.6), (-40.7, 91.5), (-41.7, 93.8), (-54.4, 87.8)], 261.7, 267.9, SIGN),
    ([(-61.6, 138.7), (-56.5, 140.9), (-57.6, 143.2), (-62.6, 141.0)], 261.6, 268.8, SIGN),
    ([(-61.7, 145.2), (-43.8, 153.1), (-45.2, 156.3), (-63.2, 148.4)], 263.0, 269.3, SIGN),
    ([(75.7, -200.7), (79.0, -199.5), (78.0, -196.7), (74.7, -197.9)], 261.8, 266.2, SIGN),
    ([(20.1, -114.8), (30.8, -110.6), (26.8, -100.4), (16.1, -104.6)], 261.7, 265.7, LORRY),
    ([(-86.6, 138.5), (-83.4, 139.9), (-86.7, 147.3), (-89.9, 145.9)], 260.8, 264.8, LORRY),
    ([(-76.3, 195.6), (-72.6, 197.2), (-79.1, 211.8), (-82.8, 210.2)], 260.7, 264.7, LORRY),
    ([(-19.9, -24.6), (-17.2, -23.4), (-20.4, -16.1), (-23.2, -17.3)], 260.7, 264.7, LORRY),
    ([(97.6, -203.8), (100.4, -202.8), (97.7, -195.3), (94.9, -196.3)], 261.0, 266.0, LORRY),
    ([(70.7, -187.0), (74.0, -185.8), (72.0, -180.2), (68.7, -181.4)], 261.6, 265.4, LORRY),
]
OFF_LINE = {
    'F37FFCD4': (
        0.3,
        'a lane whose line begins on the motorway’s and crosses over to its own place within two metres, 0.3 m down: the deck has no such step',
    ),
    '5C66E135': (0.12, 'a crossing on the street: its line lies up to 10 cm off that of the street'),
    '1D03AEEC': (0.08, 'the footbridge from the west: its first metres lie on the street'),
}
MID = -4.65  # the wall between the two carriageways of the motorway
GORE, JOIN = 48.5, 212.0  # where the ramps leave the motorway in the south, and where all of them have come together
STORE = 117.0  # from here on there is a storey under the two ramps between them
# edges, as the scan has them
LEFT = (
    (212, 216, 224, 228, 231, 238, 245, 252, 266, 301, 336, 364, 406, 420, 434, 462),
    (-30.6, -32.6, -31.7, -31.7, -31.7, -30.6, -30.1, -29.7, -29.5, -29.1, -28.75, -28.5, -28.35, -28.9, -29.6, -31.0),
)
RIGHT = (
    (212, 219, 224, 231, 238, 245, 252, 280, 336, 364, 406, 420, 434, 441, 448, 455, 462),
    (20.1, 19.6, 21.8, 21.3, 20.4, 19.6, 19.0, 18.9, 19.2, 19.5, 19.6, 19.8, 20.4, 20.8, 21.8, 22.6, 24.0),
)
WAY3 = (
    (44, 56, 70, 84, 98, 112, 126, 140, 154, 168, 182, 196, 210, 225),
    (-24.0, -26.3, -29.7, -32.0, -34.4, -35.3, -35.8, -36.0, -35.4, -34.3, -33.1, -31.9, -30.6, -29.0),
    (-17.3, -20.3, -23.8, -26.2, -28.3, -29.5, -29.8, -29.9, -28.9, -28.1, -26.8, -25.7, -24.4, -23.0),
)
WAY1 = (
    (20, 28, 42, 56, 70, 84, 98, 112, 126, 140, 154, 168, 182, 196, 210, 225),
    (6.6, 9.3, 10.8, 12.4, 13.2, 14.1, 14.8, 15.3, 16.3, 16.3, 16.3, 16.1, 15.8, 15.2, 14.5, 13.9),
    (14.9, 15.7, 16.9, 18.4, 19.2, 20.4, 21.1, 21.5, 22.4, 22.4, 22.7, 22.6, 22.2, 21.3, 20.2, 21.4),
)
RAMP = ((75, 98, 112, 126, 133, 140, 168, 176, 182), (13.4, 14.3, 14.8, 14.1, 13.0, 12.9, 12.8, 15.4, 15.7))
SIDE = (
    (0, 0.04, 0.41, 0.71, 0.89, 1),
    (1.4, 1.5, 2.9, 4.25, 4.95, 5.3),
)  # how deep the girders are in the two outer spans, from the bank to the pier


def deep(s):
    if P0 < s < P1:
        return 2.15 + 3.15 * abs((s - (P0 + P1) / 2) / ((P1 - P0) / 2)) ** 1.65
    return float(np.interp((s - A0) / (P0 - A0) if s <= P0 else (A1 - s) / (A1 - P1), *SIDE))


def build(b):
    m = Bridge('schwarzwaldbruecke', AXIS)
    ways = m.ways
    near, far = b.lod == 0, b.lod == 2
    y = m.z
    at = lambda k, s: ways[k][3].cross(*m.line.at(s))
    f = lambda *t: lambda s: float(np.interp(s, *t))
    left, right = f(*LEFT), f(*RIGHT)
    kerb = f((236, 246), (0.05, 0.16))
    BIG, LANE = ('motorway', PAINT), (ROAD, PAINT)

    def high(s, on):
        c = sorted(at(k, s) for k in on)
        return lambda o: float(np.interp(o, [p for p, _ in c], [z for _, z in c]))

    def low(s, o):
        return min(float(m.land(*m.line.P(u, v, 0)[:2])) for u in (s - 3, s, s + 3) for v in (o - 1, o + 1)) - 1.5

    def street(s0, s1, on, l, r, foot, wall=(0, 0), walk=(None, None), more=(), paint=None):
        """A piece of street with its body. on: the ways on it, whose heights it has; the motorway's two are painted as the survey has them; l, r: its edges; foot(s, o): how far down its sides go; wall: how high a wall stands on each edge; walk: how wide a raised footway runs there."""
        F = lambda v: v if callable(v) else (lambda s: v)
        l, r = F(l), F(r)
        mid = (s0 + s1) / 2
        marks, strips = [(at(k, mid)[0], k, 0.0) for k in on], []
        for k in (0, 2, 6, 7) if paint is None and not far else ():
            if k not in on:
                continue
            c, w = at(k, mid)[0], ways[k][1]
            add = lambda p, q, mat, n: (
                strips.append((c + p, c + q, mat, n)),
                marks.extend([(c + p, k, p), (c + q, k, q)]),
            )
            add(-w / 2, w / 2, BIG, 1)
            if near:
                add(-w / 2 - 0.06, -w / 2 + 0.06, 'motorway-edge', 2)
                add(w / 2 - 0.06, w / 2 + 0.06, 'motorway-edge', 2)
        rest = paint or LANE
        marks.sort()
        mats = [
            max([q for q in strips if q[0] <= (p[0] + n[0]) / 2 <= q[1]], key=lambda q: q[3], default=(0, 0, rest))[2]
            for p, n in zip(marks, marks[1:])
        ]
        a, c = (0.3 if h else 0.0 for h in wall) if not far else (0.0, 0.0)
        u, v = (q or 0.0 for q in walk) if not far else (0.0, 0.0)

        def section(s):
            h, p, q = high(s, on), l(s), r(s)
            o = np.maximum.accumulate(
                np.clip([at(k, s)[0] + d for _, k, d in marks], p + max(a, u) + 0.01, q - max(c, v) - 0.01)
            )
            top = [(float(x), h(x)) for x in o]
            hl, hr = h(p), h(q)
            out = [(p, foot(s, p)), (q, foot(s, q))]
            if far:
                return out + [(q, hr)] + top[::-1] + [(p, hl)]
            e, g = (wall[1], c) if c else (kerb(s), v) if v else (0.0, 0.01)
            out += [(q, hr + e), (q - g, hr + e), (q - g, hr)] + top[::-1]
            e, g = (wall[0], a) if a else (kerb(s), u) if u else (0.0, 0.01)
            return out + [(p + g, hl), (p + g, hl + e), (p, hl + e)]

        side = (
            [CONC, CONC, rest, *mats[::-1], rest, CONC]
            if far
            else [CONC, CONC, WALK if v else CONC, CONC, rest, *mats[::-1], rest, CONC, WALK if u else CONC, CONC]
        )
        own = m.line.corners(b.pick(0.03, 0.3, 0.6))
        bend = [
            float(x)
            for k in on
            for x in m.line.to(
                *np.array([ways[k][3].P(t, 0, 0) for t in ways[k][3].corners(b.pick(0.04, 0.6, 1.5))])[:, :2].T
            )[0]
            if s0 + 0.6 < x < s1 - 0.6 and min(abs(x - c) for c in own) > 1.2
        ]
        ss = m.stations(b, s0, s1, more=[*bend, *(x for x in more if s0 + 0.3 < x < s1 - 0.3)])
        near_by = {q for p, q in zip(own, own[1:]) if q - p < 1.2}
        ss = [x for i, x in enumerate(ss) if i in (0, len(ss) - 1) or x not in near_by]
        m.run(b, ss, section, side)  # (cross-sections too close to each other in a bend would meet at the deck's edge)

    slab = lambda on, d: lambda s, o: high(s, on)(o) - d
    every = lambda t: t[0][:: b.pick(1, 3, 7)]
    with b.part('approach'):
        street(m.s0, 20.0, (0, 1), MID, f((-2, 14, 20), (15.2, 14.6, 14.9)), low, wall=(0.8, 0.9))
        street(20.0, 28.0, (0,), MID, 4.5, low, wall=(0.8, 0.9))
        street(28.0, 44.55, (0,), MID, 4.5, slab((0,), 1.3), wall=(0.8, 0.9))
        street(44.55, GORE, (3, 2, 0), f(WAY3[0], WAY3[1]), 4.5, slab((3, 2, 0), 1.3), wall=(0.9, 0.9))
        street(GORE, JOIN, (2, 0), -13.75, 4.5, slab((2, 0), 1.3), wall=(0.9, 0.9))
        street(
            GORE,
            JOIN,
            (3,),
            f(WAY3[0], WAY3[1]),
            f(WAY3[0], WAY3[2]),
            slab((3,), 1.1),
            wall=(0.9, 0.9),
            more=every(WAY3),
            paint=BIG,
        )
        street(
            20.0,
            JOIN,
            (1,),
            f(WAY1[0], WAY1[1]),
            f(WAY1[0], WAY1[2]),
            slab((1,), 1.1),
            wall=(0.9, 0.9),
            more=every(WAY1),
            paint=BIG,
        )
        side = lambda on: lambda s, o: low(s, o) if s < STORE else high(s, on)(o) - 0.9
        inner = lambda s: f(WAY3[0], WAY3[2])(s) + 0.1
        street(76.65, STORE - 0.01, (10,), inner, -13.85, side((10,)), more=every(WAY3), paint=LANE)
        street(STORE, JOIN, (10,), inner, -13.85, side((10,)), more=every(WAY3), paint=LANE)
        edge = lambda s: min(f(*RAMP)(s), f(WAY1[0], WAY1[1])(s) - 0.1)
        street(75.3, 93.3, (12,), 4.6, edge, side((12,)), paint=LANE)
        street(93.3, STORE - 0.01, (11,), 4.6, edge, side((11,)), more=every(RAMP), paint=LANE)
        street(STORE, JOIN, (11,), 4.6, edge, side((11,)), more=every(RAMP), paint=LANE)
        if not far:
            m.bar(b, 44.6, JOIN, MID - 0.15, MID + 0.15, -0.12, 0.85, CONC, ends=False)
        for on, d, row in COLUMNS:
            for s, o, *w in row if near or not far and on[0] < 10 else ():
                k = (w or [1.6])[0] / 2
                m.shaft(
                    b,
                    [
                        (None, s - 0.3, s + 0.3, o - k, o + k),
                        (min(high(s, on)(o - k), high(s, on)(o + k)) - d + 0.05, s - 0.3, s + 0.3, o - k, o + k),
                    ],
                    CONC,
                    cap=False,
                )
    with b.part('deck'):
        for s0, s1, on in (
            (JOIN, 224.56, (3, 10, 2, 0, 11, 1)),
            (224.56, 227.41, (3, 10, 2, 0, 4)),
            (227.41, 236.27, (13, 2, 0, 4)),
            (236.27, 442.9, (5, 2, 0, 4)),
            (442.9, 448.67, (9, 7, 0, 4)),
            (448.67, m.s1, (9, 7, 6, 8)),
        ):
            street(
                s0,
                s1,
                on,
                left,
                right,
                slab(on, 0.5 if s0 > 227 else 1.1),
                walk=(2.3, 3.2),
                more=(*LEFT[0], *RIGHT[0]) if near else (238, 252, 434) if not far else (),
            )
        if not far:
            m.bar(b, JOIN, A1, MID - 0.15, MID + 0.15, -0.12, 0.85, CONC)
    with b.part('girders'):
        on = lambda s: (
            (3, 10, 2, 0, 11, 1)
            if s < 224.56
            else (3, 10, 2, 0, 4)
            if s < 227.41
            else (13, 2, 0, 4)
            if s < 236.27
            else (5, 2, 0, 4)
            if s < 442.9
            else (9, 7, 0, 4)
            if s < 448.67
            else (9, 7, 6, 8)
        )

        def under(s):
            h, l, r = high(s, on(s)), left(s) + b.pick(0.3, 0.8, 2.2), right(s) - b.pick(0.3, 0.8, 2.2)
            out = [(l, h(l) - 0.85)]
            for c in BOX:
                z = h(c)
                out += [
                    (c - W, z - 0.95),
                    (c - W, z - deep(s - SKEW * c)),
                    (c + W, z - deep(s - SKEW * c)),
                    (c + W, z - 0.95),
                ]
            return [*out, (r, h(r) - 0.85), (r, h(r) - 0.4), (l, h(l) - 0.4)]

        ss = sorted(
            {
                A0,
                P0,
                P1,
                A1,
                *np.linspace(A0, P0, b.pick(9, 4, 2)),
                *np.linspace(P0, P1, b.pick(19, 7, 5)),
                *np.linspace(P1, A1, b.pick(9, 4, 2)),
            }
        )
        m.run(b, ss, under, [CONC] * 18 + [None, CONC], crease=20, ends=CONC)
        m.shaft(
            b,
            [
                (None, A0 - 1.6, A0, left(A0) + 0.6, right(A0) - 0.6),
                (y(A0) - 0.7, A0 - 1.6, A0, left(A0) + 0.6, right(A0) - 0.6),
            ],
            CONC,
            cap=False,
        )
        m.shaft(
            b,
            [
                (None, A1 - 1.0, m.s1 - 0.1, left(A1) + 0.3, right(A1) - 0.3),
                (y(A1) - 1.0, A1 - 1.0, m.s1 - 0.1, left(A1) + 0.3, right(A1) - 0.3),
            ],
            CONC,
            cap=False,
        )
    with b.part('footbridge'):
        q = m.along(15)
        t0 = next(
            t
            for t in np.arange(0, 12, 0.1)
            if at(15, 228)[0] is not None and m.line.to(*q.line.P(t, 0, 0)[:2])[1][0] < left(228) + 0.05
        )
        q.bar(b, t0, q.s1 + 0.02, -1.4, 1.4, -0.4, 0.0, CONC)
        if not far:
            [q.rail(b, t0 + 0.1, q.s1 - 0.1, o, 1.1, 3.0, rows=(1.0, 0.17)) for o in (-1.3, 1.3)]
    with b.part('piers'):
        for p in (P0, P1):
            for i, c in enumerate(BOX):
                s = p + SKEW * c
                h = high(s, (5, 2, 0, 4))(c)
                top, foot = h - 5.05, m.ground(s, c, 3, 6) - 2.5
                lean = (W - FOOT) / 7.6
                w = lambda z: W - (top - z) * lean
                out = 0.35 if i == 0 else 0.0
                m.shaft(
                    b,
                    [
                        (foot, s - 0.8, s + 0.8, c - w(foot) - out, c + w(foot)),
                        (top, s - 0.8, s + 0.8, c - W - out, c + W),
                    ],
                    CONC,
                    cap=False,
                )
                if i == 0 and not far:
                    m.shaft(
                        b,
                        [
                            (top, s - 0.8, s + 0.8, c - W - out, c - W + 0.1),
                            (h - 0.9, s - 0.8, s + 0.8, c - W - out, c - W + 0.1),
                        ],
                        CONC,
                        cap=False,
                    )
    if far:
        return
    J = (5, 2, 0, 4)
    g = lambda o: lambda s: high(s, on(s))(o(s) if callable(o) else o)
    with b.part('railings'):
        falls = b.pick(sorted({*np.arange(JOIN + 6, A1, 12), 374.22, 444.46, 445.34}), (), ())
        l, r = (lambda s: left(s) + 0.35), (lambda s: right(s) - 0.35)
        m.rail(b, JOIN + 0.2, A1 - 0.2, l, 1.1, 4.0, base=0.13, rows=(1.0, 0.17), z=g(l), more=falls)
        m.rail(b, JOIN + 0.2, SCREEN[0][0] - 0.1, r, 1.1, 4.0, base=0.13, rows=(1.0, 0.17), z=g(r), more=falls)
        for o in (-13.85, 4.62):
            m.rail(b, JOIN + 0.2, A1 - 0.2, o, 0.75, 6.0, rows=(1.0,), w=0.16, z=g(o))
    with b.part('screen'):
        top = f(*SCREEN)
        q = lambda s: g(r)(s) + 0.1
        ss = sorted({*m.stations(b, SCREEN[0][0], SCREEN[0][-1], more=RIGHT[0]), *SCREEN[0][1:3]})
        m.run(
            b,
            ss,
            lambda s: [
                (r(s) - 0.06, q(s)),
                (r(s) + 0.06, q(s)),
                (r(s) + 0.06, y(s) + top(s)),
                (r(s) - 0.06, y(s) + top(s)),
            ],
            'glass',
        )
        if near:
            [
                m.mast(b, s, r(s) - 0.12, top(s) + 0.04, None, r=0.07, base=0.2)
                for s in np.arange(SCREEN[0][0] + 0.2, SCREEN[0][-1], 4.0)
            ]
    with b.part('lamps'):

        def post(s, o, h, ways=None, up=0.05):
            z = high(s, ways or on(s))(o) + up
            if near and z - y(s) < -0.34:
                m.beam(
                    b, (s, o, z - 0.1), (s, o, y(s) - 0.2), 0.26, 0.26, STEEL, caps=False
                )  # (its deck lies lower than the line)
            if near:
                m.mast(b, s, o, h, None, r=0.13, base=max(z - y(s), -0.34))
                a = 0.95 if o < MID - 1 or o > MID + 1 else 0.0
                a and m.beam(b, (s, o - a, y(s) + h - 0.1), (s, o + a, y(s) + h - 0.1), 0.22, 0.12, STEEL)  # (its arm)
            else:
                m.stick(b, (s, o, z), (s, o, y(s) + h), 0.2, (0, 1, 0), 0.17)

        for i in range(8):
            s = 243.3 + 28.35 * i
            post(s, left(s) + 0.75, 9.7)
        for s in (112.3, 136.0, 166.8, 190.1, 214.3, 241.8, 269.9, 297.8, 325.9, 355.9, 383.9, 411.9, 439.9):
            post(s, MID, 10.65, None, 0.8)
        for s in LAMPSR:
            post(s, right(s) - 0.75, 9.7)
        for row, way, edge, k in ((LAMPS3, 3, WAY3[2], WAY3[0]), (LAMPS1, 1, WAY1[1], WAY1[0])):
            for s, h in row:
                o = f(k, edge)(s) + (0.15 if way == 1 else -0.15)
                post(s, o, h, (way,) if s < JOIN else on(s), 0.8 if s < JOIN else 0.05)
