"""Pont Chauderon, Lausanne (Monod, Laverrière, Melan, 1904/05): six arches of concrete, two rings side by side, on tall piers of stone; pylons at both ends.

Published (de.wikipedia.org/wiki/Pont_Chauderon): 1905, six arches of concrete (system Melan) of 28.75 m between piers of masonry, a pair of pylons of stone at both ends.
Measured: swissSURFACE3D: the rings' upper and lower edges on both sides (all six arches are alike, to 0.15 m), piers, walls, kerbs, railings, pylons and lamp posts at every height.
From photos: the openings over the rings (three on each side of a pier), the two rings' width (5.4 m, from the lines of one photo), the pylons' form, the piers' cap.
Not here: the car park and the depot under the arches, which came later.
Looked at, Wikimedia Commons, category "Pont Chauderon".
Along the bridge: metres from the survey's first end (Place Chauderon) southwards; across: to the right."""

import math
import numpy as np
from kit.bridge import Bridge
from kit.bridge import PAINT

CONC, STONE, IRON = 'concrete', 'rubble', 'steel'
PIERS = tuple(14.62 + 32.14 * i for i in range(7))
SUPPORTS = PIERS[1:6]
LEFT, RIGHT, RING = 9.25, 7.72, 5.4
FOOT, CROWN, SPRING = (
    1.7,
    1.42,
    7.7,
)  # a ring's foot from the pier's middle; its lower edge under the road: in the middle, at its feet
UPPER = (
    (1.7, 5.05),
    (2.0, 4.8),
    (4.0, 3.52),
    (6.0, 2.62),
    (7.9, 2.08),
    (10.0, 1.6),
    (12.5, 1.25),
    (16.07, 1.05),
)  # its upper edge: metres from the pier's middle, metres under the road
HOLES = (
    (1.95, 3.15, 2.0),
    (3.65, 4.8, 2.0),
    (5.3, 6.35, 2.0),
)  # the openings over it: from – to, from where they are round
PYLONS = ((11.65, -10.75, 0.0), (11.25, 7.95, 0.0), (210.4, -9.95, 0.4), (210.4, 8.9, 0.4))
LAMPS = (
    (46.5, 7.38, 7.38),
    (78.6, 7.4, 7.4),
    (111.1, 7.45, 6.74),
    (143.3, 7.5, 6.85),
    (175.5, 6.96, 7.6),
)  # along, their tops on the left and on the right
WIRES = 'the contact lines of the trolleybuses hang over the road'
IGNORE = [(12.6, 13.7, 17.0, 22.0, 'the poles of a trolleybus that drove here when the scan was flown')]
IGNORE += [
    (x - 2.2, y - 2.2, x + 2.2, y + 2.2, why)
    for x, y, why in (
        (10.1, 38.1, 'a road sign on a post, 4 m high'),
        (14.9, 8.7, 'a road sign on a post, 4 m high'),
        (-0.3, 17.4, 'a road sign on a post, 4 m high'),
    )
]
IGNORE += [
    ([(40.9, 53.3), (-19.0, -69.9), (-42.4, -58.5), (17.5, 64.7)], 470, 481.3, 'the car park under the arches'),
    ([(-19.0, -69.9), (-32.6, -97.8), (-56.0, -86.4), (-42.4, -58.5)], 470, 482.7, 'the depot under the arches'),
]


def build(b):
    m = Bridge('pont-chauderon')
    z = m.z
    line = m.line
    under = lambda s: z(s) - 0.74
    bodies = ((-LEFT, -LEFT + RING), (RIGHT - RING, RIGHT))
    lap = lambda s: float(np.interp(s, (20, 90, 200), (10.2, 10.0, 9.8)))
    rap = lambda s: float(np.interp(s, (30, 90, 200), (8.35, 8.53, 8.72)))
    with b.part('deck'):
        m.deck(
            b,
            lap,
            rap,
            0.75,
            CONC,
            kerb=(0.12, 3.45),
            between=('road', PAINT),
            edge='paving',
            more=(20, 90),
            soffit=lambda s: [(-lap(s), 0.32), (-LEFT - 0.12, 0.75), (RIGHT + 0.12, 0.75), (rap(s), 0.32)],
        )
        if b.lod == 0:
            for p in PIERS[:-1]:
                for i in range(9):
                    s = p + 3.0 + i * 3.26
                    m.bar(b, s - 0.15, s + 0.15, -LEFT + RING - 0.1, RIGHT - RING + 0.1, -1.2, -0.73, CONC)
    with b.part('rings'):
        n = b.pick(16, 10, 5)
        for p, q in zip(PIERS, PIERS[1:]):
            c = (p + q) / 2
            a = c - p - FOOT
            tt = [-math.cos(math.pi * i / n) for i in range(n + 1)]
            low = [(c + a * t, z(c + a * t) - (SPRING - (SPRING - CROWN) * math.sqrt(max(0.0, 1 - t * t)))) for t in tt]
            up = (
                [(s, max(y + 0.3, z(s) - float(np.interp(c - p - abs(s - c), *zip(*UPPER))))) for s, y in low]
                if b.lod == 0
                else [(s, under(s)) for s, _ in low]
            )
            for o0, o1 in bodies:
                m.rib(
                    b,
                    up,
                    low,
                    o0 - (0.1 if o0 < 0 and b.lod == 0 else 0),
                    o1 + (0.1 if o0 > 0 and b.lod == 0 else 0),
                    CONC,
                    ends=b.lod == 0,
                )
    with b.part('spandrels'):
        for p, q in zip(PIERS, PIERS[1:]) if b.lod < 2 else ():
            for e, x in ((1, p), (-1, q)):
                low = lambda d: z(x + e * d) - float(np.interp(d, *zip(*UPPER))) - 0.12
                row = lambda f, t: (f, t) if e > 0 else (f[::-1], t[::-1])
                if b.lod == 1:  # (further away the openings are only darker places on the outer faces)
                    for u, v, k in HOLES:
                        for o in (-LEFT - 0.03, RIGHT + 0.03):
                            f, w = sorted((x + e * u, x + e * v)), (v - u) / 2
                            r = [
                                line.P(s, o, h)
                                for s, h in (
                                    (f[0], low(u if e > 0 else v) + 0.12),
                                    (f[1], low(v if e > 0 else u) + 0.12),
                                    (f[1], z(f[1]) - k),
                                    (f[0] + w, z(f[0] + w) - k + w),
                                    (f[0], z(f[0]) - k),
                                )
                            ]
                            b.face(r if o > 0 else r[::-1], 'dark')
                    continue
                for o0, o1 in bodies:
                    rows = [
                        (u, v, z(x + e * (u + v) / 2) - k, z(x + e * (u + v) / 2) - k + (v - u) / 2)
                        for u, v, k in HOLES
                    ]
                    rows = [(x + e * u, x + e * v, h, t) if e > 0 else (x - v, x - u, h, t) for u, v, h, t in rows][::e]
                    s0, s1 = sorted((x + e * FOOT, x + e * 8.0))
                    m.arcade(b, rows, s0, s1, -o0, o1, under, CONC, n=(5, 3, 3), ends=True)
                    for u, v in (
                        (FOOT, HOLES[0][0]),
                        (HOLES[0][1], HOLES[1][0]),
                        (HOLES[1][1], HOLES[2][0]),
                        (HOLES[2][1], 8.0),
                    ):
                        f, t = row(
                            [(x + e * u, low(u)), (x + e * v, low(v))],
                            [(x + e * u, z(x + e * u) - 1.99), (x + e * v, z(x + e * v) - 1.99)],
                        )
                        m.rib(b, t, f, o0, o1, CONC)
                    ss = [7.98, 10.0, 12.5, 16.08]
                    f, t = row(
                        [(x + e * d, min(low(d), z(x + e * d) - 1.15)) for d in ss],
                        [(x + e * d, under(x + e * d)) for d in ss],
                    )
                    m.rib(b, t, f, o0, o1, CONC)
    with b.part('piers'):
        for p in PIERS[1:6]:
            for o0, o1 in bodies:
                k = -1 if o0 < 0 else 1
                g = min(m.ground(p, o, 4, 1) for o in (o0, o1)) - 2.5
                h = z(p) - SPRING
                w = 0.02 * (h - g)
                m.shaft(
                    b,
                    [
                        (g, p - 1.73 - w, p + 1.73 + w, o0 - w * (k < 0), o1 + w * (k > 0)),
                        (h + 0.02, p - 1.73, p + 1.73, o0, o1),
                    ],
                    STONE,
                )
                m.shaft(
                    b,
                    [
                        (h, p - FOOT - 0.005, p + FOOT + 0.005, o0, o1),
                        (under(p), p - FOOT - 0.005, p + FOOT + 0.005, o0, o1),
                    ],
                    CONC,
                )
                if b.lod == 2:
                    continue
                f = o0 if k < 0 else o1
                lo, hi = (
                    lambda x: min(f - 0.04 * k, f + k * x),
                    lambda x: max(f - 0.04 * k, f + k * x),
                )  # (the strip of stone on its face, with a cap)
                m.shaft(
                    b,
                    [
                        (g, p - 0.8 - w, p + 0.8 + w, lo(0.35 + w), hi(0.35 + w)),
                        (h + 0.2, p - 0.8, p + 0.8, lo(0.35), hi(0.35)),
                        (h + 1.3, p - 0.62, p + 0.62, lo(0.2), hi(0.2)),
                        (z(p) - 0.69, p - 0.62, p + 0.62, lo(0.2), hi(0.2)),
                    ],
                    STONE,
                )
    with b.part('ends'):
        for s0, s1 in ((m.s0 + 0.05, PIERS[0] + FOOT + 0.04), (PIERS[6] - FOOT - 0.04, m.s1 - 0.05)):
            m.dam(b, s0, s1, LEFT + 0.03, RIGHT + 0.03, lambda s: z(s) - 0.7, STONE)
        for s, o, t in PYLONS:
            lo, hi = o - 1.75, o + 1.75
            m.shaft(b, [(None, s - 2.0, s + 2.0, lo - 0.1, hi + 0.1), (z(s) - 0.6, s - 1.8, s + 1.8, lo, hi)], STONE)
            m.shaft(
                b,
                [
                    (z(s) - 0.84, s - 2.0, s + 2.0, lo - 0.2, hi + 0.2),
                    (z(s) - 0.3, s - 2.0, s + 2.0, lo - 0.2, hi + 0.2),
                ],
                'limestone',
                bottom=True,
            )
    with b.part('pylons'):
        for s, o, t in PYLONS:

            def ring(h, r):
                return [line.P(s + x * r, o + y * r, z(s) + h) for x, y in ((-1, -1), (-1, 1), (1, 1), (1, -1))]

            b.rings(
                [ring(-0.31, 1.65), ring(1.5 + t, 1.6), ring(2.2 + t, 1.15), ring(3.9 + t, 1.0)],
                'limestone',
                cap1='limestone',
            )
            if b.lod < 2:
                for x in (-1, 1):
                    for y in (-1, 1):
                        m.shaft(
                            b,
                            [
                                (
                                    z(s) + 3.85 + t,
                                    s + x * 0.64 - 0.34,
                                    s + x * 0.64 + 0.34,
                                    o + y * 0.64 - 0.34,
                                    o + y * 0.64 + 0.34,
                                ),
                                (
                                    z(s) + 6.35 + t,
                                    s + x * 0.6 - 0.3,
                                    s + x * 0.6 + 0.3,
                                    o + y * 0.6 - 0.3,
                                    o + y * 0.6 + 0.3,
                                ),
                            ],
                            'limestone',
                        )
            else:
                b.rings([ring(3.8 + t, 1.0), ring(6.4 + t, 0.9)], 'limestone')
                b.rings([ring(6.38 + t, 1.0), ring(7.5 + t, 0.7)], 'limestone', cap1='limestone')
                continue
            b.rings([ring(6.3 + t, 1.2), ring(6.7 + t, 1.2)], 'limestone', cap0='limestone', cap1='limestone')
            b.rings(
                [ring(6.68 + t, 0.85), ring(7.2 + t, 0.85), ring(7.5 + t, 0.68), ring(7.7 + t, 0.3)],
                'limestone',
                cap1='limestone',
            )
    if b.lod == 2:
        return
    with b.part('railings'):
        for e, f in ((-1, lambda s: -lap(s) + 0.3), (1, lambda s: rap(s) - 0.3)):
            stops = [
                m.s0 + 1.0,
                *(s for s, o, _ in PYLONS if o * e > 0 and s < 100),
                *(s for s, *_ in LAMPS),
                *(s for s, o, _ in PYLONS if o * e > 0 and s > 100),
                m.s1 - 0.6,
            ]
            half = lambda s: 1.65 if s in [q[0] for q in PYLONS] else 0.75 if s in [q[0] for q in LAMPS] else 0
            for u, v in zip(stops, stops[1:]):
                if v - half(v) - u - half(u) > 0.6:
                    m.rail(b, u + half(u), v - half(v), f, 1.05, 1.5, IRON, base=0.12, rows=(1.0, 0.12))
    with b.part('lamps'):
        for s, *hh in LAMPS:
            for o, h in zip((-lap(s) + 0.3, rap(s) - 0.3), hh):
                m.shaft(
                    b,
                    [
                        (z(s) + 0.1, s - 0.75, s + 0.75, o - 0.28, o + 0.28),
                        (z(s) + 1.3, s - 0.75, s + 0.75, o - 0.28, o + 0.28),
                    ],
                    'limestone',
                )
                x, y, _ = line.P(s, o, 0)
                k = 1 if o < 0 else -1
                b.lathe(
                    x,
                    y,
                    [
                        (0.3, z(s) + 1.29),
                        (0.14, z(s) + 2.2),
                        (0.12, z(s) + 3.4),
                        (0.4, z(s) + 3.6),
                        (0.4, z(s) + 4.0),
                        (0.1, z(s) + 4.2),
                        (0.07, z(s) + h),
                        (0, z(s) + h + 0.02),
                    ],
                    IRON,
                    b.pick(5, 4),
                )
                if b.lod == 0:
                    m.beam(b, (s, o, z(s) + 6.4), (s, o + k * 1.2, z(s) + 6.5), 0.08, 0.12, IRON)
                    x, y, _ = line.P(s, o + k * 1.2, 0)
                    b.lathe(
                        x, y, [(0, z(s) + 5.59), (0.3, z(s) + 5.6), (0.12, z(s) + 5.95), (0.05, z(s) + 6.45)], IRON, 5
                    )
