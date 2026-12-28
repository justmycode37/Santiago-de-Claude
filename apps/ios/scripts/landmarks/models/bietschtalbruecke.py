"""Bietschtalbrücke, Raron (Lötschberg railway, 1911 – 1913; second track 1983): an arch of steel, a lattice girder on either side of it, abutments of stone, all in a curve of 300 m radius 78 m over the gorge.

Published: 110 m of steel, 136 m with the abutments, the arch 95 m, the girders 35 m each, 22.2 per mille (de.wikipedia.org/wiki/Bietschtalbrücke).
Measured: swissSURFACE3D, which sees the arch under the edges of the deck: its two walls are straight while the deck runs in a curve, and lean out towards the feet (10 m apart under the deck, 13.6 m at the feet);
the upper edge of both chords from foot to foot, posts and diagonals, the feet; the girders' lower chords with their ends and how far apart they are; the abutments' walls and faces, edges of the deck, railings, masts.
From photos: how thick the members are, the bracing between the walls, that posts stand on every second node of the girders.
Looked at, Wikimedia Commons: "Bietschtalbrücke", "Bietschtalviadukt".
Along the bridge: metres from the southern track's lower end (Hohtenn … Ausserberg: the survey's direction); across: to the right, which is the outer walkway. The arch has a straight line of its own, from foot to foot."""

import copy
import numpy as np
from kit.bridge import Bridge, Line

SUPPORTS = (31.0, 42.0, 137.0, 148.5)
WIRES = 'the portal frame before the tunnel and the wires'
OFF_LINE = {
    '8316CE16': (
        1.2,
        'below the forecourt its flights of stairs lie over each other; on the bridge itself the model has it within 5 cm',
    )
}
IGNORE = [
    (
        [(57.5, 21.5), (76, 21.5), (76, 27), (57.5, 27)],
        993.4,
        995.6,
        'the roof of a train that came out of the tunnel when the scan was flown',
    ),
    (
        [(-65.2, -12.6), (-62.8, -12.6), (-62.8, -10.2), (-65.2, -10.2)],
        994.6,
        1004,
        'a post 8 m high at the edge of the forecourt; only the scan shows it',
    ),
]
IRON, STONE = 'steel', 'rubble'
P = 4.09  # one panel of the arch between its top points
MID = [26.9 + P * i for i in range(11)]
LEGS = (
    (23.5, 19.6, 15.7, 11.8, 7.9, 4.0, 0.4),
    (71.6, 75.5, 79.4, 83.3, 87.2, 91.1, 94.3),
)  # posts of the legs, from the big one down to the foot
UP = ((0.4, 970.5), (26.9, 991.3), (67.8, 990.6), (94.3, 967.85))  # upper chord, its upper edge
LOW = (
    (0.2, 968.95),
    (2.3, 969.15),
    (23.5, 980.3),
    (26.9, 982.0),
    (31.0, 984.05),
    (35.1, 985.2),
    (39.2, 985.85),
    (43.3, 986.1),
    (47.35, 986.1),
    (51.4, 985.85),
    (55.5, 985.45),
    (59.6, 984.6),
    (63.7, 983.35),
    (67.8, 981.4),
    (71.6, 979.2),
    (91.5, 967.3),
    (94.5, 966.9),
)
SIDES = ((32.3, 65.6), (113.95, 147.3))
WALLS = (-5.87, 1.55)  # the girders beside the arch: from – to, and their walls
at = lambda row, u: float(np.interp(u, *zip(*row)))
LEFT = (
    (0, 6.9),
    (31, 6.9),
    (36, 6.4),
    (62, 6.4),
    (68, 6.95),
    (108, 6.95),
    (116, 6.2),
    (146, 6.1),
    (149, 6.9),
    (170, 6.9),
)
RIGHT = ((0, 6.0), (21.69, 6.0), (21.71, 3.9), (62, 3.85), (82, 4.45), (100, 4.6), (118, 4.0), (170, 3.95))


def build(b):
    m = Bridge('bietschtalbruecke')
    z = m.z
    L, R = (lambda s: at(LEFT, s)), (lambda s: at(RIGHT, s))
    end = m.ends(0)[1]
    on = None if b.lod < 2 else (0, 1)
    k, w, j, path = m.ways[2]
    i = int(np.searchsorted(path.s, 157.5))
    steps = path.p[i:]
    m.ways[2] = (
        k,
        w,
        j,
        Line(
            [
                *path.p[: i + 1],
                path.p[i] + (path.p[i] - path.p[i - 1]) / np.linalg.norm((path.p[i] - path.p[i - 1])[:2]),
            ]
        ),
    )  # (on the forecourt it turns off and goes down in flights of stairs)
    with b.part('deck'):
        for s0, s1, rim in ((-0.3, 21.7, (-0.08, 1.3)), (21.7, SIDES[0][0] - 0.02, (0.0, 0.3))):
            m.deck(
                b,
                L,
                R,
                0.6,
                'concrete',
                kerb=((0.0, 0.3), rim),
                between='ballast',
                only=on,
                s0=s0,
                s1=s1,
                soffit=lambda s: [(-L(s), 1.15), (R(s), 1.2)],
            )
        m.deck(
            b,
            L,
            R,
            0.6,
            IRON,
            kerb=(0.0, 0.3),
            between='ballast',
            only=on,
            s0=SIDES[0][0],
            s1=SIDES[1][1],
            more=(68, 90, 108) if b.lod < 2 else (),
            soffit=lambda s: [(-L(s), 0.1 if b.lod < 2 else 0.5), (R(s), 1.0 if b.lod < 2 else 1.2)],
        )
        m.deck(
            b,
            L,
            R,
            0.6,
            'concrete',
            kerb=(0.0, 0.3),
            between='ballast',
            only=on,
            s0=SIDES[1][1] + 0.02,
            s1=end,
            soffit=lambda s: [(-L(s), 1.15), (R(s), 1.2)],
        )
        if b.lod < 2:  # from the edge of the forecourt down to the path under the bridge
            u = float((5.8 - 3.6) / (6.67 - 3.6))
            steps = [steps[0] + (steps[1] - steps[0]) * u, *steps[1:]]
            for p, q in zip(steps, steps[1:]):
                g = 0.13 * np.linalg.norm(q - p) / max(0.01, np.linalg.norm((q - p)[:2]))
                (np.linalg.norm(q - p) > 0.5) and b.beam((*p[:2], p[2] - g), (*q[:2], q[2] - g), 1.2, 0.26, 'concrete')
    with b.part('abutments'):
        top = lambda s: z(s) - 0.98
        m.dam(b, 0.3, 21.8, 6.8, 5.85, top, STONE)
        m.dam(b, 21.5, SIDES[0][0] + 0.4, 6.8, 2.4, top, STONE, (0.02, 0.02))
        m.dam(b, SIDES[1][1] - 0.4, 159.0, 6.8, 2.5, top, STONE, (0.02, 0.02))
    a = copy.copy(m)
    a.line = Line([m.line.P(42, 0, 0), m.line.P(137, 0, 0)])
    line = lambda u: z(42 + u * 95 / a.line.length)  # the arch's own straight line; the rails' height over it
    half = lambda h: 5.08 - 0.109 * (h - 985)
    wall = lambda e, h, out: -5.92 + e * (half(h) + out)
    up = lambda u: (u, at(UP, u))
    low = lambda u: (u, at(LOW, u))
    top = lambda e, u, d=0.45: (u, wall(e, at(UP, u) - d, -0.3), at(UP, u) - d)
    foot = lambda e, u, d=0.4: (u, wall(e, at(LOW, u) - d, 0.2), at(LOW, u) - d)
    leg = lambda u: 0.0 if MID[0] <= u <= MID[-1] else 0.2  # (a sloping chord is thicker, measured upright)
    with b.part('feet'):
        for u0, u1, h in ((-2.6, 2.6, 968.15), (92.4, 95.0, 966.1), (95.0, 98.4, 966.85)):
            for v0, v1 in ((-14.6, -9.4 if u0 < 0 else -7.2), (-2.3, 2.7)):
                a.shaft(b, [(None, u0, u1, v0, v1), (h, u0, u1, v0, v1)], STONE)
    with b.part('arch'):
        nodes = [u for u, _ in LOW] if b.lod < 2 else [LOW[i][0] for i in (0, 2, 4, 6, 8, 10, 12, 14, 16)]
        for e in (-1, 1):
            for row, out, w, t in (
                ([up(u) for u, _ in UP], -0.3, 0.45, 0.8),
                ([low(u) for u in nodes], 0.2, 0.5, 0.75),
            ):
                a.rib(
                    b,
                    row,
                    [(u, h - t - leg(u)) for u, h in row],
                    lambda h, e=e, out=out, w=w: wall(e, h, out) - w,
                    lambda h, e=e, out=out, w=w: wall(e, h, out) + w,
                    IRON,
                )
            if b.lod == 2:
                for i, u in enumerate(MID[::2]):
                    a.stick(b, top(e, u), foot(e, MID[2 * i + 1] if i < 5 else 71.6), 0.7, (0, e, 0), 0.4, IRON)
                for u, v in ((23.5, 23.5), (71.6, 71.6), (15.7, 23.5), (79.4, 71.6), (7.9, 15.7), (87.2, 79.4)):
                    a.stick(b, top(e, u), foot(e, v), 0.7, (0, e, 0), 0.4, IRON)
                continue
            for u in MID:
                a.beam(b, foot(e, u), top(e, u), 0.42, 0.4, IRON, caps=False)
            for i in range(10):
                a.beam(b, top(e, MID[i + i % 2]), foot(e, MID[i + 1 - i % 2]), 0.4, 0.34, IRON, caps=False)
            for row, k in zip(LEGS, (1, -1)):
                for i, u in enumerate(row[:-1]):
                    a.beam(b, foot(e, u), top(e, u), 0.4 if i else 0.95, 0.4 if i else 0.7, IRON, caps=False)
                    a.beam(
                        b, top(e, u), foot(e, row[i - 1] if i else MID[0 if k > 0 else -1]), 0.36, 0.3, IRON, caps=False
                    )
                for i in (2, 4) if b.lod == 0 else ():
                    a.beam(b, top(e, row[i]), foot(e, row[i - 2]), 0.24, 0.2, IRON, caps=False)
                a.beam(b, foot(e, row[-1] + 0.1 * k, 0.6), top(e, row[-1] + 0.35 * k, 0.6), 0.6, 0.8, IRON, caps=False)
        if (
            b.lod < 2
        ):  # between the two walls: a beam at every node, above and below, and a diagonal from one to the next
            rows = [*LEGS[0][-2::-1], *MID, *LEGS[1][:-1]]
            for i, u in enumerate(rows):
                a.beam(b, foot(-1, u), foot(1, u), 0.3, 0.34, IRON, caps=False)
                if u in MID or u in (23.5, 71.6):
                    a.beam(
                        b,
                        (u, wall(-1, 990, 0.0), line(u) - 0.55),
                        (u, wall(1, 990, 0.0), line(u) - 1.35),
                        0.34,
                        0.95,
                        IRON,
                    )
                elif b.lod == 0:
                    a.beam(b, top(-1, u), top(1, u), 0.3, 0.34, IRON, caps=False)
                if b.lod == 0 and i:
                    k = 1 if i % 2 else -1
                    a.beam(b, foot(-k, rows[i - 1]), foot(k, u), 0.24, 0.2, IRON, caps=False)
            for u in (23.5, 71.6):
                h = line(u) - 1.9
                a.beam(
                    b, (u, wall(-1, h, 0.1), h), (u, wall(1, h, 0.1), h), 0.7, 0.8, IRON
                )  # carries the girders' ends
    with b.part('girders'):
        for s0, s1 in SIDES:
            n = [s0 + (s1 - s0) * k / 8 for k in range(9)]
            n[0 if s0 < 90 else 8] += -0.2 if s0 < 90 else 0.2
            hi, lo = (lambda s, o: z(s) - 0.75), (lambda s, o: z(s) - (4.85 if s < 90 else 4.72))
            for o in WALLS:
                for row, f, t in (
                    (n if b.lod < 2 else n[::4], hi, 0.55),
                    (n[1:-1] if b.lod < 2 else [n[1], n[4], n[7]], lo, 0.5),
                ):
                    m.rib(b, [(s, f(s, o)) for s in row], [(s, f(s, o) - t) for s in row], o - 0.27, o + 0.27, IRON)
                for k in range(8):
                    p, q = (
                        ((n[k], o, hi(n[k], o) - 0.27), (n[k + 1], o, lo(n[k + 1], o) - 0.25))
                        if k % 2 == 0
                        else ((n[k + 1], o, hi(n[k + 1], o) - 0.27), (n[k], o, lo(n[k], o) - 0.25))
                    )
                    if b.lod == 2:
                        m.stick(b, p, q, 0.5, (0, 1 if o > 0 else -1, 0), 0.3, IRON)
                    else:
                        m.beam(b, p, q, 0.34, 0.26, IRON, caps=False)
                if b.lod == 0:
                    for s in n[1:-1]:
                        m.beam(b, (s, o, lo(s, o) - 0.25), (s, o, hi(s, o) - 0.27), 0.3, 0.24, IRON, caps=False)
            if b.lod == 2:
                continue
            for k, s in enumerate(n[1:-1]):
                m.beam(b, (s, WALLS[0] - 0.4, z(s) - 0.58), (s, WALLS[1] + 1.6, z(s) - 1.25), 0.3, 0.95, IRON)
                if b.lod == 0:
                    m.beam(
                        b, (s, WALLS[0], lo(s, 0) - 0.25), (s, WALLS[1], lo(s, 0) - 0.25), 0.26, 0.26, IRON, caps=False
                    )
                if b.lod == 0 and k:
                    e = k % 2
                    m.beam(
                        b,
                        (n[k], WALLS[e], lo(n[k], 0) - 0.25),
                        (s, WALLS[1 - e], lo(s, 0) - 0.25),
                        0.2,
                        0.18,
                        IRON,
                        caps=False,
                    )
    if b.lod == 2:
        return
    with b.part('stringers'):
        for o, h in (
            ((-4.85, 0.25), (-3.35, 0.38), (-0.75, 0.6), (0.75, 0.75)) if b.lod == 0 else ((-4.1, 0.3), (0.0, 0.66))
        ):
            m.bar(b, SIDES[0][0] - 0.3, SIDES[1][1] + 0.3, o - 0.17, o + 0.17, -h - 0.75, -h + 0.02, IRON)
    with b.part('railings'):
        m.rail(b, 14.0, end - 6, lambda s: -L(s) + 0.1, 1.1, 3.0, base=0.45)
        m.rail(b, 22.2, 158.0, lambda s: R(s) - 0.1, 1.2, 3.0, base=-0.35)
        m.rail(b, 1.0, 21.5, lambda s: 5.9, 1.2, 3.0, base=-0.35)
    with b.part('masts'):
        for s, o, h in (
            (12.5, -7.3, 7.7),
            (35.5, -7.35, 7.2),
            (61.6, -7.35, 7.3),
            (90.0, -7.65, 8.3),
            (118.2, -7.2, 8.2),
            (144.2, -7.4, 8.0),
        ):
            m.mast(b, s, o, h, -4.1, base=-0.9)
        for s, o, h in (
            (12.5, 2.6, 7.7),
            (35.6, 2.65, 7.1),
            (61.2, 2.6, 7.2),
            (89.9, 3.7, 8.2),
            (118.6, 3.15, 7.9),
            (144.2, 2.8, 7.6),
        ):
            m.mast(b, s, o, h, 0.0, base=-0.9)
        m.beam(
            b, (144.2, -6.6, z(144.2) - 0.8), (144.2, -5.95, z(144.2) - 0.9), 0.2, 0.24, IRON
        )  # (that bracket reaches the girder)
        for s, o0, o1, h in ((12.5, -7.3, 2.6, 7.6), (90.0, -7.65, 3.7, 8.05)):
            m.beam(b, (s, o0, z(s) + h), (s, o1, z(s) + h), 0.3, 0.3, IRON)
