"""Spreuerbrücke, Luzern (1408, this one since 1566): the covered wooden bridge with a bend at the mills' island and a red chapel on the pier in the Reuss.

Published (de.wikipedia.org/wiki/Spreuerbrücke): a truss bridge, 81 m long, roofed since the 16th century; the chapel of 1568 on the middle pier.
Measured: swissSURFACE3D 2020: ridge, slopes and eaves of both roofs every 3 m and how they meet at the bend, the way from the quay with its railing, the chapel's place, its roof from the eaves to 444 m, the ledge behind it.
From photos: posts, boards and what is open between them, the timber arch over the mills' canal, the piers' width and the places of the two that the scan does not see (some 0.7 m), the struts under the deck.
Not here: the paintings, the willow on the island, the pictures on the chapel, the weirs.
Looked at, Wikimedia Commons: "00 703 Luzern, Spreuerbrücke", "00 704a Luzern, Spreuerbrücke", "Aerial view of Spreuerbrücke Luzern", "20110510 Spreuerbrücke-und-Nadelwehr".
Along the bridge: metres from the quay on the northern bank; across: to the right, downstream."""

import copy
import numpy as np
from kit.bridge import Bridge, Line

SUPPORTS = (19.6, 23.6, 51.0, 66.5, 86.1, 104.0)
BOARD, TIMBER, TILE, STONE = 'wood', 'wood-dark', 'tile-brown', 'rubble'
HEAD, KNEE, END = 17.9, 52.78, 105.6  # where the roof begins, where the bridge bends, the museum's wall
EAST = (
    (17.9, -0.12, 441.22),
    (23, -0.05, 441.39),
    (30, 0.12, 441.43),
    (38, 0.35, 441.63),
    (44, 0.47, 441.96),
    (50, 0.65, 442.18),
    (53.6, 0.72, 442.30),
)  # the ridges: along, across, height
WEST = (
    (50.4, 0.78, 440.80),
    (56, 0.78, 440.80),
    (59.5, 0.78, 440.97),
    (65, 0.78, 441.17),
    (80, 0.75, 441.16),
    (92, 0.68, 441.13),
    (END, 0.72, 441.19),
)
CHAPEL = (86.0, -1.9)
INSIDE = -90  # the floor under the roofs lies in the dark


def build(b):
    m = Bridge('spreuerbruecke')
    k = int(np.argmin(abs(m.line.s - KNEE)))
    a, w = copy.copy(m), copy.copy(m)
    a.line = Line(m.line.p[: k + 1])
    a.line.s = a.line.s + m.line.s[0]
    w.line = Line(m.line.p[k:])
    w.line.s = w.line.s + m.line.s[k]
    across = lambda R: lambda s: float(np.interp(s, [r[0] for r in R], [r[1] for r in R]))
    east, west = across(EAST), across(WEST)
    z = lambda s: (
        max(m.z(s), 435.62) if s > 80 else m.z(s)
    )  # (the boards go on level where the way goes down to the museum's hall)
    bodies = ((a, east, 2.6, HEAD, KNEE), (w, west, 1.9, KNEE, END - 0.1))
    with b.part('roof'):
        for q, R, half, drop in (
            (a, EAST, ((2.9, 2.86), (3.65, 3.28)), 0.14),
            (w, WEST, ((1.5, 1.5), (2.6, 2.5)), 0.12),
        ):
            rings = []
            R = [r for i, r in enumerate(R) if b.lod == 0 or i in (0, len(R) - 1) or b.lod == 1 and i % 2 == 0]
            (c, d), (e, f) = half
            for i, (s, o, h) in enumerate(R):
                p = [
                    (-e, h - f - drop),
                    (-c, h - d - drop - 0.03),
                    (0, h - 0.2),
                    (c, h - d - drop - 0.03),
                    (e, h - f - drop),
                    (e, h - f),
                    (c, h - d),
                    (0, h),
                    (-c, h - d),
                    (-e, h - f),
                ]
                rings.append(
                    [q.line.P(s + (1.2 * (1 - max(0, x) / e) if q is w and i == 0 else 0), o + x, y) for x, y in p]
                )  # (the lower roof runs in under the higher one)
            b.rings(
                [r[::-1] for r in rings], TILE, 10, cap0=TIMBER, cap1=TIMBER
            )  # (a tone each for the slope and for its flatter eaves)
    with b.part('deck'):
        m.deck(b, 1.95, 1.75, 0.42, 'steel', kerb=(0.1, 0.08), s1=HEAD - 0.02)
        m.deck(
            b,
            lambda s: 2.6 - east(s),
            lambda s: 2.6 + east(s),
            0.6,
            TIMBER,
            between=BOARD,
            s0=HEAD,
            s1=KNEE,
            shade=INSIDE,
        )
        m.deck(b, lambda s: 1.9 - west(s), lambda s: 1.9 + west(s), 0.6, TIMBER, between=BOARD, s0=KNEE, shade=INSIDE)
    with b.part('walls'):
        for q, o, half, s0, s1 in bodies:
            for e in (-1, 1):
                u, v = (s0, s1 + (0.95 if e > 0 else -0.05)) if q is a else (s0 + (-2.25 if e > 0 else 1.55), s1)
                side = lambda s: o(s) + e * half
                top = b.pick(1.28, 1.28, 2.95)
                n = b.pick(6, 3, 2)
                ss = sorted(
                    {
                        u,
                        v,
                        *(u + (v - u) * i / n for i in range(1, n) if b.lod == 0),
                        *(s for s in m.line.s if u + 0.3 < s < v - 0.3),
                    }
                )
                q.run(
                    b,
                    ss,
                    lambda s: [
                        (side(s) - 0.07, min(z(s) - 0.76, m.z(s) - 0.7)),
                        (side(s) + 0.07, min(z(s) - 0.76, m.z(s) - 0.7)),
                        (side(s) + 0.07, z(s) + top),
                        (side(s) - 0.07, z(s) + top),
                    ],
                    BOARD if b.lod < 2 else TIMBER,
                )
                if b.lod == 0:
                    q.run(
                        b,
                        ss,
                        lambda s: [
                            (side(s) - 0.13, z(s) + 1.28),
                            (side(s) + 0.13, z(s) + 1.28),
                            (side(s) + 0.13, z(s) + 1.36),
                            (side(s) - 0.13, z(s) + 1.36),
                        ],
                        TIMBER,
                    )
                if b.lod == 2:
                    continue
                R = WEST if q is w else EAST
                under = lambda s: float(np.interp(s, [r[0] for r in R], [r[2] for r in R])) - half - 0.17
                n = round((v - u) / b.pick(4.0, 8.0))
                at = [u + 0.15 + (v - u - 0.3) * i / n for i in range(n + 1)]
                for s in at:
                    q.shaft(
                        b,
                        [
                            (z(s) + 1.2, s - 0.13, s + 0.13, side(s) - 0.12, side(s) + 0.12),
                            (under(s), s - 0.13, s + 0.13, side(s) - 0.12, side(s) + 0.12),
                        ],
                        TIMBER,
                        cap=False,
                    )
                q.run(
                    b,
                    [u, *at[1:-1:2], v],
                    lambda s: [
                        (side(s) - 0.11, under(s) - 0.3),
                        (side(s) + 0.11, under(s) - 0.3),
                        (side(s) + 0.11, under(s) - 0.02),
                        (side(s) - 0.11, under(s) - 0.02),
                    ],
                    TIMBER,
                )
                if b.lod == 0:
                    for s in at[1:-1]:
                        for d in (-1, 1):
                            q.stick(
                                b,
                                (s, side(s) + e * 0.03, under(s) - 1.05),
                                (s + d * 0.85, side(s) + e * 0.03, under(s) - 0.2),
                                0.16,
                                (0, e, 0),
                                0.1,
                                TIMBER,
                            )
    with b.part('piers'):
        m.shaft(b, [(None, 17.7, 21.5, -2.65, 2.45), (m.z(19) - 0.63, 17.7, 21.4, -2.55, 2.35)], STONE)
        m.shaft(b, [(None, 22.9, 24.3, -2.5, 2.45), (m.z(23) - 0.57, 23.0, 24.2, -2.4, 2.35)], STONE)
        m.dam(b, 41.5, 61.4, 0.9, 2.4, lambda s: m.z(s) - 0.67, STONE)
        m.shaft(
            b,
            [
                (None, 65.2, 67.8, -1.9, 3.5),
                (434.75, 65.4, 67.6, -1.75, 3.3),
                (434.76, 65.25, 67.75, -1.9, 3.45),
                (435.2, 65.25, 67.75, -1.9, 3.45),
            ],
            STONE,
        )
        m.shaft(b, [(None, 84.4, 87.7, -3.9, 4.5), (435.1, 84.7, 87.4, -3.5, 4.25)], STONE)
        m.shaft(b, [(434.95, 84.55, 87.55, -3.65, -1.3), (435.4, 84.55, 87.55, -3.65, -1.3)], STONE, bottom=True)
        m.shaft(b, [(434.9, 84.9, 87.25, 2.65, 4.2), (436.22, 84.9, 87.25, 2.65, 4.2)], STONE, bottom=True)
        m.shaft(b, [(None, 103.1, END - 0.2, -1.5, 3.0), (434.1, 103.1, END - 0.2, -1.5, 3.0)], STONE)
    chapel(b, m)
    if b.lod == 2:
        return
    with b.part('railing'):
        for o in (-1.88, 1.68):
            if b.lod:
                m.bar(b, 0.2, HEAD - 0.2, o - 0.05, o + 0.05, 1.12, 1.26, 'steel')
            else:
                m.rail(b, 0.2, HEAD - 0.2, o, 1.26, 1.8)
    with b.part('gable'):
        s, o, h = EAST[0]
        a.run(b, [s + 0.55, s + 0.7], lambda _: [(o - 2.55, h - 2.72), (o + 2.55, h - 2.72), (o, h - 0.17)], BOARD)
    if b.lod:
        return
    with b.part('arch'):  # the timber arch on both sides over the mills' canal
        for e in (-1, 1):
            rise = lambda s: 435.4 + 2.75 * (1 - abs((s - 34.0) / 11.0) ** 2.4)
            ss = np.linspace(23.4, 44.6, 11)
            a.run(
                b,
                ss.tolist(),
                lambda s: [
                    (east(s) + e * 2.36 - 0.1, rise(s) - 0.16),
                    (east(s) + e * 2.36 + 0.1, rise(s) - 0.16),
                    (east(s) + e * 2.36 + 0.1, rise(s) + 0.16),
                    (east(s) + e * 2.36 - 0.1, rise(s) + 0.16),
                ],
                TIMBER,
            )
    with b.part('struts'):
        for s in (66.5, 86.05):
            for o in (-0.75, 2.2):
                for d in (-1, 1):
                    m.stick(
                        b,
                        (s + d * 1.05, o, 433.6),
                        (s + d * 3.3, o, 435.08),
                        0.28,
                        (0, 1 if o > 0 else -1, 0),
                        0.25,
                        TIMBER,
                    )


def chapel(b, m):
    x, y, _ = m.line.P(*CHAPEL, 0)
    turn = np.radians(m.line.turn(CHAPEL[0]) + 22.5)
    with b.part('chapel'):
        b.lathe(x, y, [(1.36, 435.3), (1.36, 439.2)], 'red', b.pick(8, 16, 24), 0, phase=turn)
        b.lathe(
            x,
            y,
            [
                (1.3, 439.0),
                (1.78, 439.12),
                (1.78, 439.22),
                (1.06, 439.56),
                (0.8, 440.15),
                (0.55, 440.75),
                (0.36, 441.3),
                (0.2, 442.0),
                (0.1, 443.1),
                (0, 444.25),
            ]
            if b.lod < 2
            else [(1.3, 439.0), (1.78, 439.15), (0.8, 440.15), (0.3, 441.6), (0, 444.25)],
            'red',
            b.pick(8, 16, 24),
            20,
            phase=turn,
        )
        if b.lod == 0:
            b.lathe(x, y, [(0, 444.12), (0.17, 444.3), (0, 444.48)], 'gold', 6)
            b.beam((x, y, 444.4), (x, y, 445.4), 0.04, 0.04, 'steel')
