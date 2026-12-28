"""Holzbrücke Bad Säckingen (the first of 1272, this one since 1700): Europe's longest covered wooden bridge, over the Rhine to Stein, in a flat S on six piers of stone.

Published (de.wikipedia.org/wiki/Holzbrücke_Bad_Säckingen): 203.7 m long, 206.5 m with the roofs before its gates, spans of 29.10, 31.10, 26.21, 26.61, 21.19, 23.14 and 28.06 m, hanging trusses, 3.4 to 5.0 m wide; piers of 1960 – 1963.
Measured: swissSURFACE3D 2026: ridge, both slopes and eaves every 4 m, the step in the roof, the roofs of the three bays over two piers, the walls' places, the piers with their pointed heads and tops.
From photos: which part of the walls is open and how high (their places to some 1.5 m, the northern ones between the town and the third pier are taken to be like the southern ones), the lower edge of the boards by the piers, the bays' timber, the gates.
Not here: the flowers, the struts under the deck, the painted signs.
Looked at, Wikimedia Commons, category "Holzbrücke Bad Säckingen"; most of all "Baden-Württemberg Bad Säckingen Holzbrücke 01" and "02", "Gedeckte Holzbrücke Stein - Bad Säckingen", "Bad Saeckingen-10-Holzbruecke-2006-gje", "Bad Säckingen - Holzbrücke", "Holzbrücke Bad Säckingen 01".
Along the bridge: metres from the town's gate to the one in Stein; across: to the right, upstream."""

import math
import numpy as np
from kit.bridge import Bridge

AXIS = '0+1'
BOARD, TIMBER, TILE, STONE, WHITE = 'wood', 'wood-dark', 'tile-brown', 'rubble', 'plaster'
# The roof: along, the ridge's place across and its height, how steep it is to the left and to the right, how far the eaves are from the ridge on both sides.
WEST = (
    (0.0, -0.20, 295.02, 0.955, 0.950, 3.30, 3.28),
    (16.5, -0.27, 294.99, 0.960, 0.957, 3.27, 3.27),
    (28.5, -0.34, 295.00, 0.955, 0.957, 3.27, 3.23),
    (32.5, -0.38, 294.94, 1.004, 0.985, 3.22, 3.22),
    (40.5, -0.25, 294.94, 1.080, 0.928, 3.11, 3.33),
    (52.5, -0.14, 295.10, 1.038, 0.980, 3.17, 3.21),
    (63.7, 0.12, 295.33, 1.005, 1.005, 3.25, 3.21),
    (72.5, 0.27, 295.38, 0.982, 1.025, 3.32, 3.21),
    (92.5, 0.29, 295.26, 0.996, 1.006, 3.31, 3.27),
    (118.9, 0.15, 295.30, 0.993, 1.016, 3.26, 3.28),
)
EAST = (
    (118.9, 0.18, 295.68, 0.950, 0.940, 3.38, 3.38),
    (124.5, 0.16, 295.72, 0.915, 0.880, 3.55, 3.60),
    (132.5, 0.12, 295.79, 0.861, 0.755, 3.85, 4.06),
    (140.5, 0.07, 295.78, 0.760, 0.677, 4.30, 4.54),
    (147.0, -0.06, 295.78, 0.697, 0.668, 4.62, 4.66),
    (152.5, -0.06, 295.78, 0.724, 0.693, 4.47, 4.54),
    (160.5, -0.07, 295.87, 0.843, 0.773, 3.98, 4.14),
    (168.5, -0.04, 295.89, 0.926, 0.875, 3.63, 3.71),
    (174.5, 0.0, 295.97, 0.990, 0.980, 3.44, 3.42),
    (184.5, 0.04, 296.06, 0.975, 1.025, 3.42, 3.35),
    (193.0, 0.10, 296.17, 0.945, 1.062, 3.49, 3.27),
    (204.85, -0.04, 296.68, 0.992, 1.031, 3.44, 3.30),
)
IN = 0.96  # so far the walls stand inside the eaves
# The piers: their middle, how far they reach to the left and to the right at the water and at their tops, how high those are on both sides.
PIERS = (
    (29.75, (5.5, 5.1), (4.75, 4.45), (288.66, 288.67)),
    (63.75, (5.45, 5.1), (5.65, 5.45), (289.2, 289.2)),
    (93.35, (5.0, 4.5), (5.55, 5.15), (288.87, 288.89)),
    (121.65, (5.55, 5.2), (5.5, 5.2), (288.96, 288.61)),
    (146.65, (5.8, 5.45), (5.95, 5.7), (288.5, 288.52)),
    (173.5, (5.05, 4.7), (5.3, 4.95), (288.97, 289.06)),
)
SUPPORTS = tuple(p[0] for p in PIERS)
LOW = (
    (0, 288.1),
    (22, 288.05),
    (38, 288.45),
    (74, 288.5),
    (98, 288.35),
    (134, 288.2),
    (158, 288.4),
    (170, 288.6),
    (182, 289.1),
    (204.6, 289.4),
)  # the boards' lower edge between the piers; by those they go down a little
CLOSED = [BOARD, BOARD, (BOARD, -60), BOARD]  # (their upper edge, under the eaves)
SILL = 1.15  # up to here over the deck the walls are closed
# What is open in the walls over that: middle, how long at the sill and above, how high (0: up to the eaves). Small ones hang under the eaves.
RIGHT = (
    (14.0, 17.0, 17.0, 0),
    (45.5, 11.0, 4.0, 0.95),
    (75.0, 11.0, 4.0, 0.95),
    (104.5, 10.5, 5.0, 1.05),
    (131.5, 5.6, 4.0, 1.15),
    (157.5, 9.6, 8.4, 1.15),
    (186.0, 6.0, 4.6, 1.1),
)
LEFT = (
    (14.0, 11.0, 5.0, 1.0),
    (46.5, 11.0, 4.0, 0.95),
    (80.0, 12.0, 5.0, 0.95),
    (108.5, 11.0, 5.0, 1.05),
    (133.0, 6.0, 4.4, 1.1),
    (157.5, 8.0, 6.5, 1.1),
    (185.0, 6.0, 4.6, 1.1),
)
SMALL = ((1, 120.9, 1.2), (-1, 176.0, 1.3))
END = 204.6
IN0, IN1, INSIDE = 1.5, 202.9, -90  # from here to there the floor lies in the dark of the roof


FAR = (
    0.0,
    40.5,
    72.5,
    92.5,
    118.9,
    132.5,
    147.0,
    160.5,
    174.5,
    204.85,
)  # further away the roof and the walls have only these places
MIDDLE = tuple((a + c) / 2 for a, c in zip(WEST[-1], EAST[0]))
near = True


def few(R):
    return R if near else [r for r in R if r[0] in FAR]


def among(R, s):
    R = few(R)
    return [float(np.interp(s, [r[0] for r in R], c)) for c in list(zip(*R))[1:]]


def roof(s):
    return among(WEST if s < 118.9 else EAST, s)


def wall(s, e):
    r = among((*WEST[:-1], MIDDLE, *EAST[1:]), s)
    return r[0] + e * (r[4 if e < 0 else 5] - IN)  # where one stands: they go on straight where the roof has its step


def under(s, e):
    r = roof(s)
    return r[1] - r[2 if e < 0 else 3] * abs(wall(s, e) - r[0]) - (0.16 if near else 0.45)


def low(s):
    d = min(abs(s - p) for p in SUPPORTS)
    h = float(np.interp(s, *zip(*LOW)))
    return min(h, 287.98) if d < 4.3 else min(h, 288.22) if d < 6.2 else h


def build(b):
    global near
    near = b.lod == 0
    m = Bridge('holzbruecke-saeckingen', AXIS)
    z = m.z
    m.ways = [(*m.ways[0][:3], m.line)]
    turns = [s for s in m.line.corners(0.1) if 1 < s < END - 1]
    bend = sorted({r[0] for r in (*few(WEST), *few(EAST))} - {0.0, 204.85} | {118.87, *turns})
    ends = (
        [0.05, END - 0.05, *(s for c, l, u, h in RIGHT + LEFT for s in (c - l / 2, c + l / 2))]
        if b.lod < 2
        else [0.05, 60, END - 0.05]
    )
    places = [s for s in bend if min(abs(s - e) for e in ends) > 0.2]
    places = sorted(
        {*(s for i, s in enumerate(places) if i == 0 or s == 118.9 or s - places[i - 1] > 0.5), *ends}
    )  # (deck and walls bend at the same places, so neither comes through the other)
    with b.part('roof'):
        for R in (WEST, EAST):
            rings = []
            for s in sorted({*(r[0] for r in few(R)), *(s for s in turns if R[0][0] < s < R[-1][0])}):
                o, h, a, c, l, r = among(R, s)
                q = [(o - l, h - a * l), (o, h), (o + r, h - c * r)]
                rings.append([m.line.P(s, x, y) for x, y in (*q, *((x, y - 0.18) for x, y in q[::-1]))])
            # (the underside is split along the same diagonals as the tiles, else the two would cross where the slope twists)
            V = np.array(rings).reshape(-1, 3)
            n = range(0, len(V) - 6, 6)
            up = lambda a, c: [f for i in n for f in ((i + a, i + c, i + c + 6), (i + a, i + c + 6, i + a + 6))]
            b.add(V, up(0, 1) + up(1, 2) + up(2, 3) + up(5, 0), TILE, 20)
            b.add(V, [f[::-1] for f in up(5, 4) + up(4, 3)], TIMBER, 20)
            b.face(rings[0][::-1], TIMBER)
            b.face(rings[-1], TIMBER)
    with b.part('passage'):
        side = lambda e: lambda s: e * wall(s, e) - b.pick(0.0, 0.3, 0.8)
        for s0, s1, shade in ((0.0, IN0, 0), (IN0, IN1, INSIDE), (IN1, END, 0)):
            m.deck(b, side(-1), side(1), 0.45, TIMBER, between=BOARD, s0=s0, s1=s1, more=places, shade=shade)
    with b.part('walls'):
        for e in (-1, 1):
            boards(b, m, e, places)
        _, o, h, a, c, *_ = EAST[0]
        k = [(o - 2.4, h - 2.4 * a - 0.12), (o, h - 0.12), (o + 2.4, h - 2.4 * c - 0.12)]
        m.run(
            b, [118.94, 119.02], lambda s: [*((x, y - 0.75) for x, y in k), *k[::-1]], BOARD
        )  # (what the step in the roof leaves open)
    with b.part('piers'):
        for p in PIERS:
            pier(b, m, *p)
        for s0, s1 in ((-0.4, 0.5), (END - 0.6, END + 0.4)):  # (the banks' walls, on which it lies)
            m.shaft(
                b,
                [
                    (None, s0, s1, wall(max(0, s0), -1) + 0.2, wall(max(0, s0), 1) - 0.2),
                    (z(min(max(s0, 0), END)) - 0.4, s0, s1, wall(max(0, s0), -1) + 0.2, wall(max(0, s0), 1) - 0.2),
                ],
                STONE,
            )
    bays(b, m)
    gates(b, m)


def boards(b, m, e, places):
    z = m.z
    thin = 0.05
    box = lambda f0, f1, d=0.0: (
        lambda s: [
            (wall(s, e) + e * d - thin, f0(s)),
            (wall(s, e) + e * d + thin, f0(s)),
            (wall(s, e) + e * d + thin, f1(s)),
            (wall(s, e) + e * d - thin, f1(s)),
        ]
    )
    top = lambda s: under(s, e)
    sill = lambda s: z(s) + SILL

    def at(s0, s1, more=()):
        return sorted({s0, s1, *(s for s in (*places, *more) if s0 + 0.2 < s < s1 - 0.2)})

    if b.lod == 2:
        m.run(b, at(0.05, END - 0.05), box(low, top), BOARD)
        return
    steps = sorted({s for p in SUPPORTS for d in (4.3, 6.2) for s in (p - d, p + d)})
    cut = [0.05, *steps, END - 0.05]
    if b.lod:
        m.run(b, at(0.05, END - 0.05), box(lambda s: float(np.interp(s, *zip(*LOW))) - 0.1, sill), CLOSED)
    else:
        for s0, s1 in zip(cut, cut[1:]):
            h = lambda s, c=(s0 + s1) / 2: low(s) if min(abs(c - p) for p in SUPPORTS) >= 6.2 else low(c)
            m.run(b, at(s0, s1), box(h, sill), CLOSED)
    if b.lod == 0:
        places = sorted({*places, *(s for s in steps if min(abs(s - q) for q in places) > 0.2)})
    lap = lambda s: sill(s) - 0.04  # (the boards above begin a little lower, so nothing shines through between)
    here = 0.05
    holes = sorted(
        [
            *((c, l, u, h, False) for c, l, u, h in (RIGHT if e > 0 else LEFT)),
            *((c, w, w, 0.8, True) for q, c, w in SMALL if q == e and b.lod == 0),
        ]
    )
    for c, l, u, h, small in holes:
        s0, s1 = c - l / 2, c + l / 2
        m.run(b, at(here, s0), box(lap, top), BOARD)
        here = s1
        if small:
            m.run(b, [s0, s1], box(sill, lambda s: top(s) - 0.85), BOARD)
            m.run(b, [s0, s1], box(lambda s: top(s) - 0.12, top), BOARD)
            continue
        if h:
            a = [s0, c - u / 2, *(s for s in places if c - u / 2 + 0.2 < s < c + u / 2 - 0.2), c + u / 2, s1]
            m.run(
                b,
                a,
                box(
                    lambda s: min(
                        top(s) - 0.05,
                        z(s) + SILL + h * min(1, max(0.04, (l / 2 - abs(s - c)) / max(0.01, (l - u) / 2))),
                    ),
                    top,
                ),
                BOARD,
            )
        # (behind an opening one sees the posts of the truss, and two that cross in its middle)
        n = round(l / b.pick(2.7, 5.5))
        i = lambda s: wall(s, e) - e * 0.2
        for k in range(1, n):
            s = s0 + l * k / n
            m.shaft(
                b,
                [
                    (z(s), s - 0.11, s + 0.11, i(s) - 0.1, i(s) + 0.1),
                    (top(s) - 0.02, s - 0.11, s + 0.11, i(s) - 0.1, i(s) + 0.1),
                ],
                TIMBER,
                cap=False,
            )
        if b.lod == 0:
            for d in (-1, 1):
                m.stick(
                    b,
                    (c - d * 1.1, i(c), z(c) + SILL - 0.1),
                    (c + d * 1.1, i(c), top(c) - 0.1),
                    0.18,
                    (0, e, 0),
                    0.1,
                    TIMBER,
                    caps=True,
                )
    m.run(b, at(here, END - 0.05), box(lap, top), BOARD)


def pier(b, m, s, left, right, tops):
    """Long sides across the river's bridge, a nose of two faces at both ends; it leans in by a fiftieth."""
    g = m.ground(s, 0, 4, 9) - 2.5
    rings = []
    for h, w, l, r in ((g, 2.72, left[0], right[0]), (282.2, 2.66, left[0], right[0]), (None, 2.48, left[1], right[1])):
        q = [
            (-w, -(l - 2.3)),
            (-0.45, -l),
            (0.45, -l),
            (w, -(l - 2.3)),
            (w, r - 2.3),
            (0.45, r),
            (-0.45, r),
            (-w, r - 2.3),
        ]
        rings.append([m.line.P(s + d, o, h if h else tops[0] if o < 0 else tops[1]) for d, o in q])
    b.rings([r[::-1] for r in rings], STONE, 20, cap1=STONE)


def bays(b, m):
    """The chapel of 1570 – 1590's place on the second pier with its counterpart, and a smaller one on the fourth: little houses beside the bridge, on the piers' heads."""
    #        side, from, to, wall, foot, eaves' height, how far they stand over, where the ridge ends, its height, timber to be seen
    for e, s0, s1, o, foot, eaves, over, tip, h, framed in (
        (1, 61.75, 65.75, 5.88, 289.15, 292.25, 0.75, 4.25, 295.0, True),
        (-1, 61.9, 65.6, 4.92, 289.15, 292.4, 0.72, 4.15, 294.05, False),
        (-1, 120.15, 123.15, 4.27, 289.0, 292.5, 0.8, 3.75, 293.15, True),
    ):
        c = (s0 + s1) / 2
        back = lambda s: wall(s, e) - e * 0.03
        P = lambda s, x, y: m.line.P(s, e * x, y)
        with b.part('bays'):
            q = [(s1, e * back(s1)), (s1, o), (s0, o), (s0, e * back(s0))]
            ring = lambda y: [P(s, x, y) for s, x in (q if e < 0 else q[::-1])]
            b.rings([ring(foot), ring(eaves + 0.05)], WHITE, closed=False, cap0=TIMBER, cap1=TIMBER)
            r = roof(c)
            a, lift = r[2 if e < 0 else 3], 0.02
            into = lambda y: e * r[0] + (r[1] - y) / a - 0.1  # (where the bridge's own roof is as high)
            u0, u1 = s0 - 0.5, s1 + 0.5
            A, B, C, D = (
                P(u0, into(eaves), eaves),
                P(u0, o + over, eaves),
                P(u1, o + over, eaves),
                P(u1, into(eaves), eaves),
            )
            E, F = P(c, into(h), h), P(c, tip, h)
            for f, mat in (((A, B, F, E), TILE), ((B, C, F), TILE), ((C, D, E, F), TILE), ((D, C, B, A), TIMBER)):
                b.face(f if e > 0 else f[::-1], mat)
        if b.lod:
            continue
        with b.part('bays'):
            for s in (s0 + 0.04, s1 - 0.04, *((s0 + (s1 - s0) * k / 3 for k in (1, 2)) if framed else ())):
                u, v = sorted((e * (o - 0.04), e * (o + 0.05)))
                m.shaft(
                    b,
                    [(foot - 0.04, s - 0.08, s + 0.08, u, v), (eaves, s - 0.08, s + 0.08, u, v)],
                    TIMBER,
                    cap=False,
                    bottom=True,
                )
            for y in (foot + 0.13, *((foot + 1.25,) if framed else ()), eaves - 0.08):
                m.beam(b, (s0, e * (o + 0.02), y), (s1, e * (o + 0.02), y), 0.08, 0.16, TIMBER, caps=False)
            m.beam(
                b, (c - 0.35, e * (o + 0.03), foot + 2.05), (c + 0.35, e * (o + 0.03), foot + 2.05), 0.06, 1.0, 'glass'
            )


def gates(b, m):
    z = m.z
    with b.part('gates'):
        # Bad Säckingen: a boarded gable and a narrow roof under it, out over the street
        r = roof(0)
        m.run(b, [0.12, 0.24], lambda _: [(r[0] - 2.3, 292.95), (r[0] + 2.3, 292.95), (r[0], r[1] - 0.2)], BOARD)
        u, v = r[0] - 3.0, r[0] + 3.0
        P = m.line.P
        T = [P(0.05, u, 293.1), P(0.05, v, 293.1), P(-1.45, v + 0.2, 292.6), P(-1.45, u - 0.2, 292.6)]
        skirt(b, T)
        for e in (-1, 1):
            m.shaft(
                b,
                [
                    (z(0) - 0.6, -0.03, 0.5, wall(0, e) - 0.2, wall(0, e) + 0.2),
                    (292.6, -0.03, 0.5, wall(0, e) - 0.2, wall(0, e) + 0.2),
                ],
                TIMBER,
            )  # (before the deck's end, whose corner else shows beside them)
        # Stein: two pillars of red sandstone, a boarded gable behind the roof's edge
        r = roof(END)
        m.run(
            b,
            [END - 1.0, END - 0.86],
            lambda s: [(r[0] - 2.55, r[1] - 2.85), (r[0] + 2.55, r[1] - 2.85), (r[0], r[1] - 0.2)],
            BOARD,
        )
        for e in (-1, 1):
            o = wall(END, e)
            m.shaft(
                b,
                [
                    (None, END - 2.0, END - 0.3, min(o + e * 0.1, o - e * 0.5), max(o + e * 0.1, o - e * 0.5)),
                    (r[1] - 2.75, END - 2.0, END - 0.3, min(o + e * 0.1, o - e * 0.5), max(o + e * 0.1, o - e * 0.5)),
                ],
                'red-stone',
            )


def skirt(b, T):
    d = [(x, y, h - 0.16) for x, y, h in T]
    b.face(T[::-1], TILE)
    b.face(d, TIMBER)
    for i in range(4):
        j = (i + 1) % 4
        b.face([T[i], T[j], d[j], d[i]], TIMBER)
