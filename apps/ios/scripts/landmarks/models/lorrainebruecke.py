"""Lorrainebrücke, Bern (Robert Maillart and Hans Klauser, 1928 – 1930), of concrete, closed walls over one great arch.

Published: 178 m long, 37.5 m over the Aare, the arch an ellipse of 82 m between its feet and 31 m high (de.wikipedia.org/wiki/Lorrainebrücke).
Measured: swissSURFACE3D 2023: the carriageway (15 m), the pavements, parapets and ledges, the two broad piers with their step 19.7 m down, the walls over the arch 2.3 m behind them, the side arches, the lamps over the road.
From photos: the ring that stands out a little from the walls (its thickness is an estimate), the ledge under the parapet. The brackets under the pavements are left out.
Looked at, Wikimedia Commons: "Bern Canton - panoramio (315)", "… (334)", "Blutturm Bern 01 11".
Along the bridge: metres from the survey's southern end (the old town); across: to the right, which is upstream."""

import math
import numpy as np
from kit.bridge import Bridge

WIRES = 'the contact lines of the trolleybuses hang over the road'
SUPPORTS = (42.3, 138.7)
IGNORE = [
    (x - 1.2, y - 1.2, x + 1.2, y + 1.2, 'the poles of a trolleybus that drove here when the scan was flown')
    for x, y in ((-56.4, -48.4),)
]
STONE, MID, A, RISE, CROWN = 'concrete', 90.5, 41.0, 31.0, 3.6
PIERS = ((36.1, 48.4), (132.6, 144.9))
SIDE = ((21.1, 36.1), (144.9, 159.9))  # half circles, 4.7 m under the road
OUT, IN = (-10.3, 9.85), (-7.95, 7.6)  # the faces of piers and ends; of the walls over the arch


def build(b):
    m = Bridge('lorrainebruecke')
    z = m.z
    Z = z(MID)
    k, _, j, line = m.ways[0]
    m.ways[0] = (k, 14.9, j, line)
    with b.part('deck'):
        m.deck(
            b,
            11.0,
            10.55,
            1.3,
            STONE,
            kerb=(0.0, 0.5),
            between='paving',
            edge=STONE,
            soffit=(lambda s: [(-11.0, 0.45), (-10.35, 0.85), (-8.0, 1.5), (7.65, 1.5), (9.9, 0.85), (10.55, 0.45)])
            if b.lod < 2
            else None,
        )
        for o0, o1 in ((-10.42, -9.95), (9.55, 10.02)):
            m.bar(b, m.s0, m.s1, o0, o1, -0.02, 1.2, STONE)
    with b.part('piers'):
        for s0, s1 in PIERS:
            s = (s0 + s1) / 2
            g = min(m.ground(p, o) for p in (s0, s, s1) for o in (-10, 0, 10)) - 2.5
            h = z(s) - 19.7
            m.shaft(
                b,
                [(k, s0, s1, OUT[0] - 0.02 * (z(s) - k), OUT[1] + 0.02 * (z(s) - k)) for k in (h - 0.1, z(s) - 0.8)],
                STONE,
            )
            m.shaft(b, [(k, s0 - 0.25, s1 + 0.25, OUT[0] - 0.65, OUT[1] + 0.45) for k in (g, h)], STONE)
    with b.part('ends'):
        top = lambda s: z(s) - 0.8
        for (u, v), s0, s1 in ((SIDE[0], 19.9, 36.4), (SIDE[1], 144.6, 161.1)):
            c = (u + v) / 2
            m.arcade(
                b, [(u, v, z(c) - 12.2, z(c) - 4.7)], s0, s1, -OUT[0], OUT[1], top, STONE, n=(16, 10, 5), ends=True
            )
            for p, q in ((s0, u),) if s0 < 50 else ((v, s1),):
                g = m.ground((p + q) / 2, 0, 2, 20) - 2.5
                m.shaft(b, [(g, p, q, *OUT), (z(c) - 12.1, p, q, *OUT)], STONE)
        m.dam(b, m.s0, 20.0, -OUT[0], OUT[1], top, STONE, step=5)
        m.dam(b, 161.0, m.s1, -OUT[0], OUT[1], top, STONE, step=5)
    with b.part('arch'):
        n = b.pick(18, 10, 5)
        t = lambda i: math.pi * i / n
        low = [(MID - A * math.cos(t(i)), Z - CROWN - RISE + RISE * math.sin(t(i))) for i in range(n + 1)]
        up = []
        for i in range(n + 1):
            d = 1.8 + 0.7 * abs(math.cos(t(i)))
            x, y = -math.cos(t(i)) / A, math.sin(t(i)) / RISE
            l = math.hypot(x, y)
            up.append((low[i][0] + d * x / l, low[i][1] + d * y / l))
        m.rib(b, up, low, IN[0] - 0.22, IN[1] + 0.22, STONE, ends=False)
        V = [q for q in up if 48.3 < q[0] < 132.7]
        at = lambda s: float(np.interp(s, *zip(*up)))
        V = [(48.3, at(48.3))] + V + [(132.7, at(132.7))]
        for o, e in ((IN[0], -1), (IN[1], 1)):
            k = len(V)
            P = [m.line.P(s, o, h - 0.3) for s, h in V] + [m.line.P(s, o, z(s) - 1.2) for s, _ in V]
            f = [t for i in range(k - 1) for t in ((i, i + 1, k + i + 1), (i, k + i + 1, k + i))]
            b.add(P, f if e > 0 else [q[::-1] for q in f], STONE, 12)
        for s, h in (
            V[0],
            V[-1],
        ):  # (the walls end inside the piers: closed there, so that the room between them is a body)
            q = [
                m.line.P(s, o, k)
                for o, k in ((IN[0], h - 0.3), (IN[0], z(s) - 1.2), (IN[1], z(s) - 1.2), (IN[1], h - 0.3))
            ]
            b.face(q[::-1] if s < MID else q, STONE)
    if b.lod == 2:
        return
    with b.part('masts'):
        for s, o in (
            (10.8, -10.7),
            (65.2, -10.4),
            (65.3, 9.8),
            (91.1, -10.4),
            (117.9, 9.8),
            (143.9, 10.4),
            (169.8, -11.0),
            (169.9, 10.3),
        ):
            e = 1 if o > 0 else -1
            m.mast(b, s, o, 8.5, None, base=0.0)
            if b.lod == 0:
                m.beam(b, (s, o, z(s) + 8.3), (s, e * 3.9, z(s) + 8.8), 0.1, 0.1, 'steel')  # (the lamp on its long arm)
