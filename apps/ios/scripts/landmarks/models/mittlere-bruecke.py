"""Mittlere Brücke, Basel (Faesch & Werz, Alioth, 1903 – 1905): six flat stone arches over the Rhine, on the middle pier the Käppelijoch, the chapel of the old bridge.

Measured: swissSURFACE3D 2023. It sees both walls with the arches (half ellipses, to 0.4 m), all piers with their round noses in the plan, the parapet, the poles on the piers and the flagstaffs, the chapel at every height.
From photos: the arches' springing in front of the piers, the chapel's niche and door, the poles' form.
The survey gives the road three heights in all (it is up to 0.36 m higher in the scan) and the two tram tracks only their ends: between them they would run up to 1 m under the road.
Looked at, Wikimedia Commons, category "Mittlere Brücke (Basel)".
Among the surveyed buildings the chapel is one of its own (1CE42FD2, a "Kapelle" of swissBUILDINGS3D, at 90 m along the bridge): `replaces` names it, too, for the model has it.
Along the bridge: metres from the survey's end in Kleinbasel; across: to the right (down the river; the chapel stands on the other side)."""

import math
import numpy as np
from kit.bridge import Bridge

STONE = 'granite'
ARCHES = (
    (0.1, 26.3, 253.05),
    (29.4, 56.1, 253.35),
    (59.5, 86.6, 253.55),
    (93.6, 121.0, 253.5),
    (124.0, 150.7, 253.2),
    (153.9, 179.2, 252.85),
)
SPRING, WATER = 249.2, 244.8
PIERS = (27.85, 57.8, 90.1, 122.5, 152.3)
SUPPORTS = PIERS
OFF_LINE = {
    k: (0.07, 'the track lies in the road; its line is 5 cm over that of the road') for k in ('E2464736', '908B9B19')
}
IGNORE = [(-47.0, -33.3, -44.6, -30.9, 'the pantograph of a tram that stood here when the scan was flown')]
PARAPET = ((-0.4, 254.45), (28, 255.1), (57, 255.5), (90, 255.7), (122, 255.5), (152, 255.1), (181, 254.4))
FLAGS = (
    (9.3, 1),
    (18.7, 1),
    (36.7, 1),
    (48.6, 1),
    (67.1, 1),
    (79.8, 1),
    (101.2, 0),
    (113.6, 1),
    (132.3, 1),
    (144.1, 1),
    (162.1, 1),
    (171.7, 1),
)  # (along, on both sides)
POLES = (
    (265.1, 264.95),
    (265.5, 265.5),
    (None, 265.7),
    (265.55, 264.65),
    (265.05, 265.05),
)  # the contact line's poles on the piers, their tops, left and right; in the middle there is the chapel
LEFT, RIGHT = 9.6, 9.35


def parapet(s):
    return float(np.interp(s, *zip(*PARAPET)))


def build(b):
    m = Bridge('mittlere-bruecke')
    m.flat = {1: 0, 2: 0}
    z = m.z
    line = m.line
    under = lambda s: z(s) - 0.35
    wide = lambda s: LEFT + 0.35 * max(0, s - 140) / 40
    slim = lambda s: RIGHT - 0.55 * max(0, s - 140) / 40
    with b.part('deck'):
        m.deck(b, LEFT, slim, 0.4, STONE, between='paving', more=(140.0,))
    with b.part('arches'):
        m.arcade(
            b,
            [(u, v, SPRING, c) for u, v, c in ARCHES],
            0.0,
            179.6,
            LEFT,
            9.05,
            under,
            STONE,
            n=(18, 10, 5),
            shape='ellipse',
            ends=True,
        )
        m.dam(b, m.s0, 0.12, LEFT, 9.05, under, STONE)
        m.dam(b, 179.2, m.s1, LEFT, 9.05, under, STONE)
        m.run(
            b,
            m.stations(b, 139.0, 179.6),
            lambda s: [
                (slim(s) - 0.3, z(s) - 0.6),
                (9.07, z(s) - 0.6),
                (9.07, z(s) - 0.33),
                (slim(s) - 0.3, z(s) - 0.33),
            ],
            STONE,
        )  # (the ledge where the road gets narrower than the walls)
    with b.part('parapets'):
        for e in (-1, 1):
            f = (lambda s, d: -wide(s) - 0.12 + d) if e < 0 else (lambda s, d: slim(s) + 0.12 - d)
            ss = m.stations(b, 0.0, 181.0, None, [s for s, _ in PARAPET[1:-1]] + [140.0])
            sec = lambda s: [
                (f(s, 0), z(s) - 0.75),
                (f(s, 0.42), z(s) - 0.75),
                (f(s, 0.42), parapet(s) - 0.05),
                (f(s, 0), parapet(s)),
            ]
            m.run(b, ss, sec if e < 0 else (lambda s: [sec(s)[i] for i in (1, 0, 3, 2)]), STONE)
    with b.part('piers'):
        for (_, u, _), (v, _, _) in zip(ARCHES, ARCHES[1:]):
            c = (u + v) / 2
            mid = v - u > 5
            w = (v - u) / 2 + 0.05
            n = b.pick(10, 6, 3)
            t = parapet(c)
            m.shaft(
                b,
                [(WATER - 3.0, u - 0.05, v + 0.05, -LEFT, 9.05), (SPRING + 0.02, u - 0.05, v + 0.05, -LEFT, 9.05)],
                STONE,
            )
            for e, reach in ((-1, 6.0 if mid else 2.75), (1, 4.7 if mid else 2.45)):

                def ring(h, k, e=e, reach=reach):
                    return [
                        line.P(
                            c + (w + k) * math.cos(math.pi * i / n) * (1 if e > 0 else -1),
                            e * max(LEFT + 0.03 if e < 0 else 9.08, 9.0 + (reach + k) * math.sin(math.pi * i / n)),
                            h,
                        )
                        for i in range(n + 1)
                    ][::-1]

                lv = (
                    [
                        (WATER - 3.0, 0.45),
                        (WATER + 0.75, 0.4),
                        (WATER + 0.95, 0.12),
                        (z(c) - 0.1, -0.12),
                        (z(c) + 0.1, 0.02),
                        (t + (0.5 if mid else 0.12), 0.0),
                    ]
                    if b.lod < 2
                    else [(WATER - 3.0, 0.3), (t, 0.0)]
                )
                b.rings([ring(h, k) for h, k in lv], STONE, 40, cap1=STONE)
    with b.part('chapel'):
        s, o = 90.6, -13.1
        t = parapet(90) + 0.5
        q = lambda r, h: [
            line.P(s + r * math.cos(math.pi * (2 * i + 1) / 6), o + r * math.sin(math.pi * (2 * i + 1) / 6), h)
            for i in range(6)
        ][::-1]
        b.rings(
            [q(1.62, t - 0.6), q(1.62, t + 0.5), q(1.5, t + 0.6), q(1.45, 259.45), q(1.98, 259.62), q(1.98, 259.78)]
            if b.lod < 2
            else [q(1.6, t - 0.6), q(1.6, 259.7)],
            'molasse',
        )
        b.rings([q(1.98, 259.78), q(0.24, 262.75)], 'tile', cap0='tile', cap1='tile')
        if b.lod < 2:
            x, y, _ = line.P(s, o, 0)
            b.lathe(x, y, [(0.26, 262.7), (0.09, 263.1), (0.06, 263.8), (0.16, 263.9), (0.0, 264.15)], 'copper', 8)
        if b.lod == 0:
            m.shaft(
                b,
                [(t - 0.05, s - 0.55, s + 0.55, -11.95, -11.66), (t + 1.75, s - 0.55, s + 0.55, -11.95, -11.66)],
                'dark',
            )
    if b.lod == 2:
        return
    with b.part('poles'):
        for p, tops in zip(PIERS, POLES):
            for o, h in zip((-11.4, 10.6), tops):
                if h:
                    x, y, _ = line.P(p + 0.25, o, 0)
                    b.lathe(
                        x,
                        y,
                        [
                            (0.2, parapet(p)),
                            (0.17, parapet(p) + 1.5),
                            (0.11, parapet(p) + 1.7),
                            (0.07, h),
                            (0, h + 0.02),
                        ],
                        'white-metal',
                        8,
                    )
        for x in (1.2,):
            for o in (-11.4, 11.0):
                u, v, _ = line.P(x, o, 0)
                b.lathe(u, v, [(0.2, 250.0), (0.11, 256.0), (0.07, 263.7), (0, 263.72)], 'white-metal', 8)
        for x, both in FLAGS:
            for e in (-1, 1) if both else (-1,):
                m.beam(
                    b,
                    (x, -9.6 if e < 0 else slim(x) - 0.1, parapet(x) - 0.6),
                    (x + 0.1, e * 11.5, parapet(x) + 3.3),
                    0.09,
                    0.09,
                    'white-metal',
                )
