"""Kornhausbrücke, Bern (Theodor Bell & Cie., A. and H. von Bonstetten, P. Simons, 1895 – 1898): a great arch of steel lattice over the Aare, five smaller ones, piers of stone with obelisks.

Published: a main span of 115 m, five arches of 34 m, 382 m long, 12.6 m wide, 47.8 m over the Aare (de.wikipedia.org/wiki/Kornhausbrücke_(Bern)).
Measured: swissSURFACE3D 2023. Both chords of the great arch (parabolas in the road's own slope of 2.8 %: undersides 539.9 - 0.01038 x², backs 541.9 - 0.0086 x², to 0.3 m) and how its two planes lean out downwards,
its radial posts, the columns on it, the bands of the small arches (circles), every pier at several heights, cornices, obelisks, masts and lamps.
From photos: the crosses in the lattice, the bracing between the planes, the posts on the small arches, the girders under the road. The four openings that stand in the piers' heads are left out.
Looked at, Wikimedia Commons: "Altenbergsteg Bern 06 11", "Bern Canton - panoramio (336)", "Bern Canton - panoramio (328)".
At the Zytglogge the survey has two more short pieces over the abutment, the road's and one track's: they belong to the model. The app's land has a height every 3 m and comes up to the road there only 3 m behind the long piece's end, so the deck goes on so far.
Along the bridge: metres from the survey's northern end; across: to the right (west) of the road's middle line. The bridge's own middle lies 0.15 m to the right."""

import math
import numpy as np
from kit.bridge import Bridge, Line

STONE, IRON, C = 'limestone', 'steel', 0.15
SMALL = (
    (29.6, 1.25),
    (67.35, 1.3),
    (105.95, 1.3),
    (144.3, 1.3),
    (350.6, 1.3),
)  # the small piers: where, and half their length at the top
GREAT = (183.35, 312.15)
OFF_LINE = {
    'DEE0E08F': (
        0.17,
        'in the survey the road lies up to 16 cm over the tram tracks, which lie in it in reality: the deck is at the height of the tracks',
    ),
    '9727AB40': (0.06, 'the same road\'s last piece, up to 5 cm under its track'),
}
WIRES = 'the trams\' contact lines and what holds them'
SUPPORTS = (29.6, 67.35, 105.95, 144.3, 183.35, 312.15, 350.6)
IGNORE = [
    (x - 1.2, y - 1.2, x + 1.2, y + 1.2, 'the pantograph of a tram that stood here when the scan was flown')
    for x, y in ((1.4, 8.7),)
] + [
    (
        45.9,
        165.3,
        49.7,
        169.1,
        'something flat, 2.7 m wide and 3 m up, that stood beside the bridge\'s northern end: a sunshade or a van',
    )
]
MID, FOOT = 247.85, 60.3  # the great arch's middle, and how far from it its feet are
SPANS = ((29.6, 67.35), (67.35, 105.95), (105.95, 144.3), (144.3, 182.2), (313.3, 350.6))
COLUMNS = (196.0, 206.3, 216.9, 227.4, 268.3, 278.8, 289.1, 299.4)
LAND = 1.0  # so far beyond the short pieces at the Zytglogge the app's land has come up to the road
GIRDER = 1.75  # the underside of the girders below the road


def plane(h):
    return 4.65 + 0.072 * max(0.0, 538 - h)


def build(b):
    m = Bridge('kornhausbruecke', '0+5')
    m.flat = {0: 1}
    z = m.z
    d = z(MID)
    tilt = lambda s, h: h + z(s) - d  # (heights as if the road were level at the arch's middle)
    for i, j in (
        (0, 5),
        (1, 6),
        (2, None),
        (3, None),
        (4, None),
    ):  # (the road and one track go on over the abutment as pieces of their own; all ways go as far as the deck)
        k, w, on, l = m.ways[i]
        p = l.p if m.line.to(*l.p[:1, :2].T)[0][0] > MID else l.p[::-1]
        p = p if j is None else np.concatenate([m.ways[j][3].p[::-1], p])
        q = Line(p)
        m.ways[i] = k, w, on, Line([q.P(-LAND - 3, 0, z(m.s1) if j is None else q.z(0)), *q.p])
    l = Line([*m.line.p, m.line.P(m.s1 + LAND, 0, z(m.s1))])
    l.s = l.s + m.line.s[0]
    m.line = l
    back = lambda x: 541.9 - 0.0086 * x * x
    under = lambda x: 539.9 - 0.01038 * x * x
    with b.part('deck'):
        m.deck(
            b,
            6.45,
            6.75,
            GIRDER,
            IRON,
            kerb=(0.0, 0.25),
            between='paving',
            soffit=(lambda s: [(-6.45, 0.45), (-4.7, 0.75), (-4.7, GIRDER), (5.0, GIRDER), (5.0, 0.75), (6.75, 0.45)])
            if b.lod < 2
            else None,
            s1=m.s1 + LAND,
            only=range(5),
        )
    arch(b, m, back, under, tilt)
    with b.part('small arches'):
        n = b.pick(8, 5, 2)
        for u, v in SPANS:
            c, a = (u + v) / 2, (v - u) / 2 - 1.3
            xs = [a * math.sin(math.pi / 2 * t / n * 0.9) / math.sin(math.pi / 2 * 0.9) for t in range(-n, n + 1)]
            up = lambda x: 3.0 + 24.3 - math.sqrt(24.3**2 - x * x)
            low = lambda x: 3.65 + 21.1 - math.sqrt(21.1**2 - x * x)
            for e in (-1, 1):
                m.rib(
                    b,
                    [(c + x, z(c + x) - up(x)) for x in xs],
                    [(c + x, z(c + x) - low(x)) for x in xs],
                    C + e * 4.6 - 0.28,
                    C + e * 4.6 + 0.28,
                    IRON,
                )
                if b.lod == 0:
                    for x in (-14, -10.5, -7, 7, 10.5, 14):
                        m.beam(
                            b,
                            (c + x, C + e * 4.6, z(c + x) - up(x) - 0.1),
                            (c + x, C + e * 4.6, z(c + x) - GIRDER),
                            0.3,
                            0.3,
                            IRON,
                            caps=False,
                        )
            if b.lod == 0:
                for x in (-15, -11, -7, -2.5, 2.5, 7, 11, 15):
                    m.beam(
                        b,
                        (c + x, C - 4.4, z(c + x) - low(x) + 0.35),
                        (c + x, C + 4.4, z(c + x) - low(x) + 0.35),
                        0.22,
                        0.3,
                        IRON,
                        caps=False,
                    )
    piers(b, m)
    if b.lod == 2:
        return
    with b.part('railing'):
        for o in (-6.3, 6.6):
            m.rail(b, 1, m.s1 - 1, o, 1.12, 4.0)
    with b.part('masts'):
        for s in (33.6, 59.1, 86.6, 114.3, 139.6, 168.0, 195.9, 227.1, 258.1, 284.2, 333.0):
            for o in (-6.5, 6.8):
                m.mast(b, s, o, 8.6, None, base=-0.4)
        if b.lod == 0:
            for s in (
                14.2,
                26.1,
                39.3,
                51.8,
                64.5,
                79.4,
                94.0,
                109.0,
                121.6,
                132.6,
                146.5,
                160.0,
                175.0,
                189.1,
                204.8,
                218.5,
                235.6,
                249.5,
                266.6,
                280.0,
                294.2,
                308.0,
                325.0,
                340.0,
            ):
                [
                    m.stick(b, (s, o, z(s) - 0.4), (s, o, z(s) + 4.0), 0.12, (0, o, 0), 0.12, IRON, caps='q')
                    for o in (-6.35, 6.65)
                ]


def arch(b, m, back, under, tilt):
    """The great arch: two leaning planes of lattice, what holds them together, and the columns on it."""
    z = m.z
    k = b.pick(15, 9, 4)
    at = lambda x, h, e: (MID + x, C + e * plane(tilt(MID + x, h)), tilt(MID + x, h))

    def foot(x):  # where the arch's radius through its back at x meets its underside
        n = 0.0172 * x
        t = 1.5
        for _ in range(12):
            t += (back(x) - t - under(x - n * t)) * 0.6
        return x - n * t

    up = [FOOT * math.sin(math.pi / 2 * i / k * 0.62) / math.sin(math.pi / 2 * 0.62) for i in range(-k, k + 1)]
    low = [foot(x) for x in up]
    with b.part('great arch'):
        for e in (-1, 1):
            for xs, f, h0, h1 in ((up, back, 0.0, 0.45), (low, under, -0.45, 0.0)):
                o0, o1 = (lambda q, e=e: C + e * plane(q) - 0.24), (lambda q, e=e: C + e * plane(q) + 0.24)
                m.rib(
                    b,
                    [(MID + x, tilt(MID + x, f(x) - h0)) for x in xs],
                    [(MID + x, tilt(MID + x, f(x) - h1)) for x in xs],
                    o0,
                    o1,
                    IRON,
                )
            U, L = [at(x, back(x) - 0.22, e) for x in up], [at(x, under(x) + 0.22, e) for x in low]
            for i in range(len(up)):
                if b.lod == 0:
                    m.beam(b, U[i], L[i], 0.26, 0.26, IRON, caps=False)
                if i:
                    for p, q in ((U[i - 1], L[i]), (L[i - 1], U[i])):
                        if b.lod == 0:
                            m.beam(b, p, q, 0.24, 0.2, IRON, caps=False)
                        else:
                            m.stick(b, p, q, b.pick(0, 0.42, 0.6), (0, e, 0), 0.2, IRON)
        if b.lod < 2:
            for i in range(0, len(up), b.pick(1, 3)):
                for x, h in ((up[i], back(up[i]) - 0.25), (low[i], under(low[i]) + 0.25)):
                    m.beam(b, at(x, h, -1), at(x, h, 1), 0.24, 0.28, IRON, caps=False)
                if b.lod == 0 and i:
                    x, y, e = low[i - 1], low[i], 1 if i % 2 else -1
                    m.beam(b, at(x, under(x) + 0.25, -e), at(y, under(y) + 0.25, e), 0.2, 0.2, IRON, caps=False)
    with b.part('columns'):
        for s in COLUMNS:
            h = tilt(s, back(s - MID)) - 0.2
            t = z(s) - GIRDER + 0.05
            for e in (-1, 1):
                m.beam(b, (s, C + e * plane(h), h), (s, C + e * 4.6, t), 0.75, 0.4, IRON, caps=False)
            if b.lod < 2 and t - h > 5:
                n = max(1, round((t - h) / 8))
                q = [(h + (t - h) * i / n) for i in range(n + 1)]
                w = lambda v: 4.6 + (plane(h) - 4.6) * (t - v) / (t - h)
                for u, v in zip(q, q[1:]):
                    m.beam(b, (s, C - w(v), v - 0.3), (s, C + w(v), v - 0.3), 0.2, 0.25, IRON, caps=False)
                    if b.lod == 0:
                        m.beam(b, (s, C - w(u), u), (s, C + w(v), v), 0.18, 0.2, IRON, caps=False)
                        m.beam(b, (s, C + w(u), u), (s, C - w(v), v), 0.18, 0.2, IRON, caps=False)


def piers(b, m):
    z = m.z
    block = lambda s, h, a, w: (h, s - a, s + a, C - w, C + w)
    with b.part('piers'):
        if b.lod == 2:
            for s, a in SMALL:
                m.shaft(b, [block(s, m.ground(s, 0, 5, 16) - 2.5, a + 0.8, 7.55), block(s, z(s) - 0.4, a, 6.95)], STONE)
            for s in GREAT:
                m.shaft(b, [block(s, m.ground(s, 0, 6, 16) - 2.5, 3.3, 8.2), block(s, z(s) - 2.0, 2.45, 7.3)], STONE)
                for e in (-1, 1):
                    o = C + e * 7.05
                    m.shaft(
                        b,
                        [(z(s) + h, s - r, s + r, o - r * 0.85, o + r * 0.85) for h, r in ((-2.1, 0.95), (9.7, 0.34))],
                        STONE,
                    )
        for s, a in SMALL if b.lod < 2 else ():
            t = z(s)
            g = m.ground(s, 0, 5, 16) - 2.5
            base = min(t - 11.9, g + 9) if s > 40 else t - 12.3
            if base > g + 1:
                m.shaft(b, [block(s, g, a + 1.05, 7.75), block(s, base, a + 0.95, 7.6)], STONE)
            m.shaft(b, [block(s, max(g, base - 0.2), a + 0.45, 7.3), block(s, t - 2.3, a, 6.95)], STONE)
            m.shaft(b, [block(s, t - 2.4, a + 0.45, 7.35), block(s, t - 1.85, a + 0.45, 7.35)], STONE, bottom=True)
            m.shaft(b, [block(s, t - 1.9, a - 0.1, 6.3), block(s, t - 0.4, a - 0.1, 6.3)], STONE, cap=False)
        for s in GREAT if b.lod < 2 else ():
            t = z(s)
            g = m.ground(s, 0, 6, 16) - 2.5
            f = 516.2 if s < 200 else 512.8
            m.shaft(b, [block(s, g, 3.75, 8.7), block(s, f, 3.6, 8.5), block(s, f + 0.5, 3.0, 7.95)], STONE)
            m.shaft(b, [block(s, f, 3.0, 7.95), block(s, t - 3.4, 2.4, 7.25)], STONE)
            m.shaft(b, [block(s, t - 3.5, 2.4, 7.3), block(s, t - 2.4, 3.1, 8.0), block(s, t - 2.0, 3.1, 8.0)], STONE)
            for e in (-1, 1):  # (the obelisks on both sides)
                o = C + e * 7.05
                for h0, h1, r0, r1 in ((-2.1, 2.45, 1.0, 1.0), (2.4, 2.95, 1.2, 1.2), (2.9, 9.7, 0.62, 0.34)):
                    m.shaft(
                        b,
                        [(t + h, s - r, s + r, o - r * 0.85, o + r * 0.85) for h, r in ((h0, r0), (h1, r1))],
                        STONE,
                        bottom=h0 > 0,
                    )
                if b.lod < 2:
                    x, y, _ = m.line.P(s, o, 0)
                    b.lathe(x, y, [(0.48, t + 9.65), (0, t + 10.2)], STONE, 4, 0)
        for k, s in ((1, 189.6), (-1, 306.2)):  # the blocks on which the arch stands: their upper face square to it
            g = m.ground(s, 0, 5, 17) - 2.5
            h = 508.3 if k > 0 else 504.9
            p, q = sorted((s - k * 2.4, s + k * 2.1))
            hi, lo = (h + 3.4, h) if k > 0 else (h, h + 3.4)
            m.rib(b, [(p, hi), (q, lo)], [(p, g), (q, g)], C - 8.5, C + 8.5, STONE)
    with b.part('ends'):
        m.dam(b, m.s0 + 0.08, 27.6, 6.2, 6.5, lambda s: z(s) - 0.5, STONE)
        m.dam(b, 352.0, m.s1 + LAND - 0.08, 6.2, 6.5, lambda s: z(s) - 0.5, STONE)
