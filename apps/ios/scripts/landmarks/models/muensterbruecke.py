"""Münsterbrücke, Zürich (Alois Negrelli, 1836 – 1838): four flat arches of stone over the Limmat between the Fraumünster and the Grossmünster.

Published (de.wikipedia.org/wiki/Münsterbrücke_(Zürich)): arches 14.7 m wide with 2.1 m rise, three piers 2.4 m thick, a vault 0.75 m thick at its crown, cornices of granite, cast-iron railings.
Measured: swissSURFACE3D: both walls with the arches' edges, the piers' round noses with their vaulted caps, the cornice, the railings, the blocks over the piers and the eight lanterns.
From photos: the noses' step at the water, the lanterns' form.
The fifth, small arch over the old canal on the Fraumünster's side lies behind the survey's end and is not here.
Looked at, Wikimedia Commons, a search for "Münsterbrücke Zürich Limmat".
Along the bridge: metres from the survey's first end; across: to the right."""

import math
import numpy as np
from kit.bridge import Bridge

STONE, IRON = 'granite', 'steel'
PIERS = (18.82, 35.82, 52.95)
ARCHES = ((2.92, 17.62), (20.02, 34.62), (37.02, 51.75), (54.15, 69.0))
SUPPORTS = PIERS
CROWN, SPRING = 1.0, 3.1  # metres under the deck
LEFT, RIGHT = 5.12, 4.77
BLOCKS = (
    (1.5, 2.9, 1.27, (-1,)),
    (18.82, 2.6, 1.33, (-1, 1)),
    (35.82, 2.6, 1.44, (-1, 1)),
    (52.95, 2.6, 1.49, (-1, 1)),
    (70.2, 2.2, 1.22, (-1,)),
)  # over the piers: along, how long, how high, on which side
NOSES = (
    (1.45, 1.75, 1.95, (-1,)),
    (18.82, 1.3, 1.5, (-1, 1)),
    (35.82, 1.3, 1.5, (-1, 1)),
    (52.95, 1.3, 1.5, (-1, 1)),
    (70.75, 1.75, 1.95, (-1,)),
)  # along, half as wide, how far out


def build(b):
    m = Bridge('muensterbruecke')
    z = m.z
    line = m.line
    under = lambda s: z(s) - 0.35
    with b.part('deck'):
        m.deck(b, 5.5, 5.15, 0.42, STONE, between='paving')
    with b.part('arches'):
        m.arcade(
            b,
            [(u, v, z((u + v) / 2) - SPRING, z((u + v) / 2) - CROWN) for u, v in ARCHES],
            m.s0 + 0.05,
            m.s1 - 0.05,
            LEFT,
            RIGHT,
            under,
            STONE,
            n=(16, 10, 5),
            ends=True,
        )
        for s0, s1 in ((m.s0 + 0.07, 2.92), (69.0, m.s1 - 0.07)):
            m.dam(
                b, s0, s1, LEFT - 0.02, RIGHT - 0.02, lambda s: z(s) - SPRING + 0.05, STONE
            )  # (what stands under the outer arches' feet)
    with b.part('piers'):
        for c, w, out, sides in NOSES:
            t = z(c)
            g = m.ground(c, 0, 3, 14) - 2.5 if len(sides) == 2 else t - 7.2
            n = b.pick(10, 6, 3)
            if len(sides) == 2:
                m.shaft(
                    b,
                    [(g, c - 1.24, c + 1.24, -LEFT, RIGHT), (t - SPRING + 0.03, c - 1.24, c + 1.24, -LEFT, RIGHT)],
                    STONE,
                )
            for e in sides:

                def ring(h, k, e=e):
                    return [
                        line.P(
                            c + max(0.05, w + k) * math.cos(math.pi * i / n) * (1 if e > 0 else -1),
                            e * ((LEFT if e < 0 else RIGHT) - 0.04 + max(0.05, out + k) * math.sin(math.pi * i / n)),
                            h,
                        )
                        for i in range(n + 1)
                    ][::-1]

                b.rings(
                    [
                        ring(t - d, k)
                        for d, k in (
                            (
                                (t - g, 0.42),
                                (4.2, 0.35),
                                (4.15, 0.08),
                                (3.4, 0.0),
                                (3.12, -0.2),
                                (2.92, -0.55),
                                (2.78, -1.05),
                            )
                            if b.lod < 2
                            else ((t - g, 0.2), (3.2, 0.0), (2.85, -0.6))
                        )
                    ],
                    STONE,
                    40,
                    cap1=STONE,
                )
    with b.part('blocks'):
        for c, l, h, sides in BLOCKS:
            for e in sides:
                o = -5.0 if e < 0 else 4.67
                m.shaft(
                    b,
                    [
                        (z(c) - 0.1, c - l / 2 + 0.06, c + l / 2 - 0.06, o - 0.22, o + 0.22),
                        (z(c) + h - 0.2, c - l / 2 + 0.06, c + l / 2 - 0.06, o - 0.22, o + 0.22),
                    ]
                    + ([(z(c) + h - 0.19, c - l / 2, c + l / 2, o - 0.28, o + 0.28)] if b.lod < 2 else [])
                    + [(z(c) + h, c - l / 2, c + l / 2, o - 0.28, o + 0.28)],
                    STONE,
                )
    if b.lod == 2:
        return
    with b.part('railings'):
        for e, o in ((-1, -5.0), (1, 4.67)):
            ends = [(c - l / 2, c + l / 2) for c, l, _, sides in BLOCKS if e in sides]
            gaps = (
                list(zip([v for _, v in ends], [u for u, _ in ends][1:]))
                if e < 0
                else [(2.6, ends[0][0]), *zip([v for _, v in ends], [u for u, _ in ends][1:]), (ends[-1][1], 69.0)]
            )
            for u, v in gaps:
                m.rail(b, u, v, o, 1.13, 0.75, IRON, rows=(1.0, 0.75, 0.12))
    with b.part('lanterns'):
        for c, _, h, sides in BLOCKS:
            for e in sides:
                x, y, _ = line.P({1.5: 2.3, 70.2: 69.35}.get(c, c + 0.04), -5.0 if e < 0 else 4.67, 0)
                t = z(c) + h
                b.lathe(
                    x,
                    y,
                    [
                        (0.2, t - 0.02),
                        (0.13, t + 0.25),
                        (0.06, t + 0.4),
                        (0.045, z(c) + 3.55),
                        (0.1, z(c) + 3.6),
                        (0.2, z(c) + 4.1),
                        (0.24, z(c) + 4.14),
                        (0.05, z(c) + 4.4),
                        (0, z(c) + 4.5),
                    ]
                    if b.lod == 0
                    else [(0.12, t - 0.02), (0.06, z(c) + 3.6), (0.2, z(c) + 4.1), (0, z(c) + 4.5)],
                    IRON,
                    b.pick(8, 5),
                )
