"""Quaibrücke, Zürich (first bridge 1880 – 1884, superstructure new in 1982 – 1984): five spans of haunched steel girders where the Limmat leaves the lake, on four low piers.

Published (de.wikipedia.org/wiki/Quaibrücke): 121 m long, 30.5 m wide, spans of 22.6 and 24.8 m, piers 26 m long and 2 m wide.
Measured: swissSURFACE3D: both edges of the deck, kerbs, railings, the lamp posts, the faces of both banks. The lamp posts stand over the piers (as in the photos), so they give the piers' places.
From photos (their scale by the piers and by the deck's height over the water, to some 0.3 m): the girders' lower edge over the piers, in the middle and at the banks, their stiffeners, the plinths' height over the water.
Estimates: how many girders there are, and how far the outer ones stand back behind the edge.
Looked at, Wikimedia Commons, category "Quaibrücke (Zürich)".
Along the bridge: metres from Bürkliplatz to Bellevue; across: to the right (the lake)."""

import math
import numpy as np
from kit.bridge import Bridge, PAINT

CONC, STONE, STEEL, IRON = 'concrete', 'granite', 'steel', 'steel'
PIERS = (24.9, 50.1, 75.2, 100.4)
SUPPORTS = PIERS
WIRES = 'the trams\' contact lines and what holds them'
OFF_LINE = {
    '9687A6B2': (
        0.14,
        'the lane between and on the trams\' tracks: the deck is at the height of the tracks, up to 0.12 m from this line towards Bellevue',
    )
}
LEFT, RIGHT = 22.35, 9.7
GIRDERS = tuple(-18.6 + 24.6 * i / 7 for i in range(8))
FOOT, SEAT = 407.0, 406.5  # the girders' lower edge over the piers, and the plinths' tops
FAR = 123.2  # the bank at Bellevue
LAMPS = (3.3, 24.8, 50.0, 75.25, 100.5, 122.0)


def bank(o):
    return 1.65 + 0.13 * o  # the one at Bürkliplatz stands askew


def build(b):
    m = Bridge('quaibruecke')
    z = m.z
    m.ways = [('foot', *w[1:]) if w[0] == 'lane' else w for w in m.ways]
    under = lambda s: z(s) - 0.5
    e0, e1 = m.ends(0)  # (the cycle lane lies on the pavement)
    with b.part('deck'):
        m.deck(b, LEFT, RIGHT, 0.5, CONC, kerb=((0.12, 6.7), (0.03, 2.5)), between=('road', PAINT), edge='paving')
    ends = (0.0, *PIERS, FAR)

    def lower(o):
        """The lower edge of a girder from bank to bank: an arch in every span, flat for a metre over the piers."""
        a = max(e0 + 0.1, bank(o) - 0.4)
        row = []
        for i, (u, v) in enumerate(zip(ends, ends[1:])):
            u, v = (a if i == 0 else u + 0.5), (FAR + 0.3 if i == 4 else v - 0.5)
            c = v - 11.3 if i == 0 else u + 10.6 if i == 4 else (u + v) / 2
            top = z(c) + 0.1 - 1.8
            n = b.pick(10, 7, 4)
            y0, y1 = 407.35 if i == 0 else FOOT, 407.35 if i == 4 else FOOT
            for s in np.unique(np.r_[np.linspace(u, c, n // 2 + 1), np.linspace(c, v, n // 2 + 1)]):
                t = (s - c) / ((c - u) if s < c else (v - c))
                row.append((float(s), top - (top - (y0 if s < c else y1)) * t * t))
        return row

    with b.part('girders'):
        for o0, o1 in (
            [(o - 0.16, o + 0.16) for o in GIRDERS] if b.lod == 0 else [(GIRDERS[0] - 0.16, GIRDERS[-1] + 0.16)]
        ):
            low = lower((o0 + o1) / 2)
            m.rib(b, [(s, under(s) + 0.04) for s, _ in low], low, o0, o1, STEEL)
        if b.lod == 0:
            for o, e in ((GIRDERS[0], -1), (GIRDERS[-1], 1)):
                low = lower(o)
                f = lambda s: float(np.interp(s, *zip(*low)))
                for u, v in zip(ends, ends[1:]):
                    n = round((v - u) / 1.6)
                    for i in range(1 if u else 2, n):
                        s = u + (v - u) * i / n
                        m.beam(
                            b,
                            (s, o + e * 0.2, f(s) + 0.03),
                            (s, o + e * 0.2, under(s) + 0.03),
                            0.12,
                            0.22,
                            STEEL,
                            caps=False,
                        )
                for s in PIERS:
                    m.beam(
                        b,
                        (s, o + e * 0.24, FOOT + 0.02),
                        (s, o + e * 0.24, under(s) + 0.03),
                        0.5,
                        0.3,
                        STEEL,
                        caps=False,
                    )
            for s in (*PIERS, *((u + v) / 2 for u, v in zip(PIERS, PIERS[1:]))):
                m.bar(b, s - 0.12, s + 0.12, GIRDERS[0], GIRDERS[-1], -1.45, -0.46, STEEL)
    with b.part('piers'):
        for c in PIERS:
            g = m.ground(c, -6.3, 2, 24) - 2.5
            n = b.pick(8, 4, 2)

            def ring(h, w):
                return [
                    m.line.P(c + w * math.cos(a), -6.3 + e * 12.0 + w * math.sin(a), h)
                    for e, r in ((1, range(n + 1)), (-1, range(n, 2 * n + 1)))
                    for a in (math.pi * i / n for i in r)
                ][::-1]

            b.rings(
                [ring(g, 1.15), ring(SEAT - 0.12, 1.05), ring(SEAT, 0.92)]
                if b.lod < 2
                else [ring(g, 1.15), ring(SEAT, 1.0)],
                STONE,
                40,
                cap1=STONE,
            )
            for o in GIRDERS if b.lod == 0 else ():
                m.shaft(
                    b,
                    [
                        (SEAT - 0.03, c - 0.4, c + 0.4, o - 0.35, o + 0.35),
                        (FOOT - 0.12, c - 0.22, c + 0.22, o - 0.24, o + 0.24),
                        (FOOT + 0.03, c - 0.22, c + 0.22, o - 0.24, o + 0.24),
                    ],
                    IRON,
                )
            if b.lod:
                m.shaft(
                    b,
                    [
                        (SEAT - 0.03, c - 0.3, c + 0.3, GIRDERS[0], GIRDERS[-1]),
                        (FOOT + 0.03, c - 0.3, c + 0.3, GIRDERS[0], GIRDERS[-1]),
                    ],
                    IRON,
                )
    with b.part('banks'):
        l, r = -LEFT + 0.25, RIGHT - 0.25
        g = m.ground(0, -6, 4, 28) - 2.5
        f = lambda h: [
            m.line.P(*q, h) for q in ((e0 + 0.06, l), (e0 + 0.06, r), (bank(r), r), (max(e0 + 0.3, bank(l)), l))
        ]
        b.rings([f(min(g, 403.2)), f(under(1.5) + 0.25)], STONE, cap1=STONE)
        m.shaft(b, [(403.2, FAR, e1 - 0.06, l, r), (under(e1) + 0.25, FAR, e1 - 0.06, l, r)], STONE)
    if b.lod == 2:
        return
    with b.part('railings'):
        for o in (-LEFT + 0.15, RIGHT - 0.15):
            m.rail(b, e0 + 2.4, FAR, o, 1.0, 2.1, IRON, base=0.12, rows=(1.0, 0.65, 0.3))
    with b.part('lamps'):
        for s in LAMPS:
            for o, k in ((-LEFT + 0.42, 1), (RIGHT - 0.85, -1)):
                x, y, _ = m.line.P(s, o, 0)
                h = z(s)
                b.lathe(x, y, [(0.13, h + 0.05), (0.09, h + 9.9), (0, h + 10.0)], IRON, b.pick(8, 5))
                m.beam(b, (s, o - k * 0.05, h + 10.15), (s, o + k * 1.0, h + 9.85), 0.3, 0.2, IRON)
                if b.lod:
                    continue
                for d in (-0.62, 0.62):
                    x, y, _ = m.line.P(s + d, o, 0)
                    b.ball(x, y, h + 4.25, 0.24, IRON, 8)
                m.beam(b, (s - 0.62, o, h + 3.98), (s + 0.62, o, h + 3.98), 0.07, 0.07, IRON)
