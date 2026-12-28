"""Teufelsbrücken, Schöllenen: the third (1955 – 1956, on the Gotthard road) and the second (1820 – 1830, now a footpath), two arches of granite over the Reuss.

Published (de.wikipedia.org/wiki/Schöllenen, .../Teufelsbrücke_(Schöllenen)): the second built 1820 – 1830, the third 1958 opened; the first fell in 1888.
Measured: swissSURFACE3D 2019: both decks with their edges, pavements and parapets, the walls of both at every depth, the back of the third one's arch (a part of a circle of 74.1 m, its middle at 41.1 m), the
second one's round arch, the pier and the old road's passage at the southern end; behind it the footpath's way under the road, both its mouths and how high the western one is (swisstopo's map has it, too; photos of 2016 do not yet).
From photos: the ring of cut stone, the passage's arch and height, the window beside the tunnel, the ledge under the second one's northern pier. Taken as usual: the inside of the footpath's passage, which follows the survey's line, and the height of its eastern mouth.
Not here: the two small arches and the long wall by which the footpath goes on: the survey's piece ends before them, they are the land's.
Looked at, Wikimedia Commons: "2.und3.Brücke", "Dritte Teufelsbrücke Reuss Andermatt UR 20130607-jag9889", "Schöllenen Brücken", "Teufelsbruecken Schoellenen 02 11", "Teufelsbrücke (Devil's Bridge) high in the Swiss Alps".
Along the bridge: metres from the tunnel (Göschenen's side) southwards on the third one, whose middle line is the road's; the second one along its own path, from the rock."""

import math
import numpy as np
from kit.bridge import Bridge, PAINT

CUT, STONE = 'granite', 'rubble'
SUPPORTS = (1.5, 36.0, 60.0, 71.0)
LEFT, RIGHT = 4.75, 4.2  # the third one's walls
MID, ROUND, CROWN, FEET = 41.1, 74.1, 1403.42, (2.9, 67.2)  # its arch: a part of a circle
DOOR = (74.2, 77.5, 1402.7, 1404.35)  # the old road's passage: from – to, where it is round from, its top
# The footpath's way under the road, bent like the path: across, from – to along the bridge, what lies under the path, its ceiling. First the eastern mouth, last the western one.
PATH = ((-LEFT, 78.2, 81.5, 1405.05, 1408.1), (1.29, 81.1, 84.4, 1405.35, 1408.35), (RIGHT, 84.0, 87.6, 1405.6, 1408.5))
WALL = 93.3  # so far the western wall goes on beside that path
IGNORE = [
    (
        [(-2.6, -44.7), (-1.2, -44.7), (-1.2, -43.3), (-2.6, -43.3)],
        1411.4,
        1413.5,
        'the board on the railing at the car park',
    )
]
arch = lambda s: CROWN - ROUND + math.sqrt(ROUND * ROUND - (s - MID) ** 2)
INSIDE = -60  # it is dark in there
OLD = (4.6, 22.0, 1384.1, 1392.8)  # the second one's arch, along the path


def build(b):
    m = Bridge('teufelsbruecke')
    z = m.z
    under = lambda s: z(s) - 0.5
    end = m.ends(0)
    near = b.lod == 0
    on = lambda s: z(s) if s < end[1] else z(end[1]) + 0.05 * (s - end[1])
    with b.part('deck'):
        m.deck(
            b,
            LEFT + 0.2,
            RIGHT + 0.25,
            0.55,
            CUT,
            kerb=((0.35, 1.65), (0.16, 1.1)),
            only=(0,),
            between=('road', PAINT),
            edge='paving',
            s0=end[0],
            s1=end[1],
            soffit=lambda s: [(-LEFT - 0.2, 0.3), (-LEFT + 0.1, 0.55), (RIGHT - 0.1, 0.55), (RIGHT + 0.25, 0.3)],
        )
    with b.part('arch'):
        a, c = FEET
        n = b.pick(30, 14, 8)
        ss = [a + (c - a) * i / n for i in range(n + 1)]
        m.rib(b, [(s, under(s) + 0.02) for s in ss], [(s, arch(s)) for s in ss], -LEFT, RIGHT, CUT)
        if b.lod < 2:
            for o0, o1 in ((-LEFT - 0.1, -LEFT + 0.3), (RIGHT - 0.3, RIGHT + 0.1)):
                m.rib(
                    b,
                    [(s, min(arch(s) + 1.05, under(s) - 0.2)) for s in ss],
                    [(s, arch(s) - 0.03) for s in ss],
                    o0,
                    o1,
                    CUT,
                )
            r = [m.line.P(s, -LEFT - 0.03, z(5.6) + h) for s, h in ((5.0, -6.0), (5.0, -4.2), (6.2, -4.2), (6.2, -6.0))]
            b.face(r[::-1], 'dark')
    with b.part('ends'):
        m.dam(b, end[0] + 0.05, FEET[0] + 0.05, LEFT, RIGHT, lambda s: under(s) + 0.02, CUT, deep=4)
        m.dam(b, FEET[1] - 0.05, DOOR[0], LEFT, RIGHT, lambda s: under(s) + 0.02, CUT)
        m.arcade(
            b,
            [DOOR],
            DOOR[0] - 0.1,
            DOOR[1] + 0.1,
            LEFT,
            RIGHT,
            lambda s: under(s) + 0.02,
            CUT,
            n=(10, 6, 4),
            ends=True,
        )
        if b.lod == 2:
            m.dam(b, DOOR[1], end[1] - 0.05, LEFT, RIGHT, lambda s: under(s) + 0.02, CUT)
        else:
            pierced(b, m, DOOR[1], end[1] - 0.05, lambda s: under(s) + 0.02)
            m.run(
                b,
                [end[1] - 0.06, 91.6, WALL],
                lambda s: [
                    (3.4, 1404.6),
                    (RIGHT, 1404.6),
                    (RIGHT, on(s) - 0.55),
                    (RIGHT + 0.25, on(s) - 0.3),
                    (RIGHT + 0.25, on(s) + 0.15),
                    (3.4, on(s) + 0.15),
                ],
                [CUT] * 5 + ['paving'],
                ends=CUT,
            )  # (the wall goes on beside the footpath, which comes up there, with the pavement on it)
    q = m.along(1)
    y = q.z
    low = lambda s: y(s) - 0.4
    s0, s1 = q.s0, q.s1
    with b.part('old deck'):
        q.deck(b, 3.55, 3.0, 0.45, STONE, kerb=(0.8, 0.45), only=(1,), between='paving')
    with b.part('old arch'):
        a, c, spring, crown = OLD
        q.arcade(
            b,
            [OLD],
            a - 1.6,
            c + 0.3,
            3.45,
            2.9,
            lambda s: low(s) + 0.02,
            STONE,
            n=(18, 10, 6),
            shape='ellipse',
            ends=True,
        )
        q.dam(b, s0 + 0.05, a - 1.5, 3.45, 2.9, lambda s: low(s) + 0.02, STONE)
        h = y(a) - 6.2
        q.shaft(b, [(None, 0.4, a + 0.6, -5.5, 5.2), (h, 0.8, a, -4.7, 4.5)], STONE)
        q.shaft(b, [(h - 0.1, 1.0, a, -3.45, 2.9), (spring + 0.05, 1.0, a, -3.45, 2.9)], STONE)
        q.dam(b, c, s1 - 0.05, 3.6, 3.05, lambda s: low(s) + 0.01, STONE, lean=(0.16, 0.15), step=b.pick(3, 1.5, 3))
    if b.lod == 2:
        return
    with b.part('railings'):
        for o, h, to in ((-4.55, 0.35, end[1] - 0.4), (4.22, 0.14, WALL - 0.1)):
            m.rail(b, 1.0, to, o, 0.95 if o < 0 else 1.05, 1.5, 'steel', base=h, rows=(1.0, 0.14), w=0.05, z=on)


def pierced(b, m, s0, s1, top):
    """The solid end of the third one with the footpath's way through it."""
    P = m.line.P
    foot = lambda s, o: min(top(s) - 0.5, m.ground(s, o, 1.5, 0.5) - 1.5)
    sides = []
    for e, o, (_, u, v, low, high) in ((-1, -LEFT, PATH[0]), (1, RIGHT, PATH[-1])):
        ss = sorted({s0, u, v, s1, (v + s1) / 2, *([(s0 + u) / 2] if u - s0 > 3 else [])})
        sides.append((o, foot(s0, o), foot(s1, o)))
        for a, c in zip(ss, ss[1:]):
            is_mouth = u <= a < v
            for (p, q), (r, t) in (
                (((foot(a, o), foot(c, o)), (low, low)), ((high, high), (top(a), top(c))))
                if is_mouth
                else (((foot(a, o), foot(c, o)), (top(a), top(c))),)
            ):
                f = [P(a, o, p), P(c, o, q), P(c, o, t), P(a, o, r)]
                b.face(f if e > 0 else f[::-1], CUT)
    (l, l0, l1), (r, r0, r1) = sides
    b.face([P(s0, l, l0), P(s0, r, r0), P(s0, r, top(s0)), P(s0, l, top(s0))], CUT)
    b.face([P(s1, r, r1), P(s1, l, l1), P(s1, l, top(s1)), P(s1, r, top(s1))], CUT)
    for (o, a, c, h, k), (p, d, f, i, n) in zip(
        PATH, PATH[1:]
    ):  # (from the east to the west: its two walls, what lies under the path, its ceiling)
        b.face([P(a, o, h), P(d, p, i), P(d, p, n), P(a, o, k)][::-1], CUT, tone=INSIDE)
        b.face([P(c, o, h), P(f, p, i), P(f, p, n), P(c, o, k)], CUT, tone=INSIDE)
        b.face([P(a, o, h), P(d, p, i), P(f, p, i), P(c, o, h)], 'paving', tone=INSIDE)
        b.face([P(a, o, k), P(c, o, k), P(f, p, n), P(d, p, n)], CUT, tone=INSIDE)
