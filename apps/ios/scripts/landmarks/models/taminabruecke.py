"""Taminabrücke, Pfäfers – Valens (Leonhardt, Andrä und Partner; Canton of St. Gallen, 2013 – 2017): the widest arch of a road bridge in Switzerland.

Published (V. Angelmaier, 28. Dresdner Brückenbausymposium, 2018): arch of some 260 m, 4.0 m deep at its springings and 2.2 m at the crown, where it grows into the deck; three slim walls that stand square on the arch; a leg on
each springing, part of a frame with the deck; deck: a box 5.00 m wide and 2.75 m deep, 4.30 – 5.00 m at the legs, 2.73 m of slab on both sides of it with the parapet.
Measured: swissSURFACE3D: the arch's back (to 3 cm) and undersides' edges, its width, both legs and the three walls with their slopes, both abutments, the walls under the ramps, parapets: at Valens both go on for 13 m over the survey's next piece, at Pfäfers the left one as a wall beside the road that swings out, while the right one ends.
Estimate: how the deck's depth goes from the legs to its middle: by the drawing in that paper.
Looked at, Wikimedia Commons, category "Taminabrücke".
Along the bridge: metres from the joint at Valens (the deck begins 13 m before it) towards Pfäfers; across: to the right (up the valley)."""

import numpy as np
from kit.bridge import PAINT, Bridge

AXIS = '3+1+0+2+4+5'
SUPPORTS = (32.5, 95.0, 358.0, 446.0)
STONE, ASPHALT = 'concrete', ('road', PAINT)
at = lambda row, s: float(np.interp(s, *zip(*row)))
BACK = (
    -0.4485,
    1.9167,
    -0.3575,
    -3.3997,
    -33.0551,
    -15.0248,
    799.2115,
)  # the arch's back: metres above sea by (s − 228) / 130
THICK = (
    (94, 3.1),
    (106, 3.0),
    (114, 2.95),
    (122, 2.78),
    (130, 2.6),
    (138, 2.38),
    (150, 2.08),
    (205, 2.0),
    (255, 2.05),
    (272, 2.32),
    (290, 2.76),
    (308, 3.2),
    (326, 3.68),
    (344, 4.25),
    (358, 4.65),
)  # upright
WIDE = (
    (94, 3.62, 3.5),
    (106, 3.42, 3.27),
    (118, 3.2, 3.1),
    (130, 3.02, 2.96),
    (142, 2.8, 2.78),
    (152, 2.7, 2.68),
    (180, 2.53, 2.53),
    (240, 2.53, 2.53),
    (262, 2.75, 2.69),
    (278, 2.78, 2.8),
    (294, 2.95, 3.05),
    (310, 3.27, 3.3),
    (326, 3.72, 3.52),
    (342, 4.18, 4.0),
    (358, 4.68, 4.52),
)  # to its left and to its right face
DEPTH = ((34, 2.75), (82.5, 4.3), (87.1, 4.5), (112, 2.75), (352, 2.75), (383.5, 5.0), (388.9, 4.75), (441, 2.75))
SWING = ((475, 5.25), (480.7, 5.45), (482, 6.1), (484, 6.7), (486.5, 7.6), (499, 7.6))
OPEN = 475.3  # the deck's left edge at Pfäfers; from where it has no parapet to its right
WALLS = (
    (136.1, 0.28, (2.6, 2.58), (0.012, 0.01), 12.7),
    (283.45, -0.40, (2.55, 2.55), (0.015, 0.02), 13.0),
    (332.35, -0.525, (2.58, 2.48), (0.023, 0.018), 27.6),
)  # begins at the deck's underside, how far it goes on for each metre down, half widths there, wider for each metre down, how far down it goes
LEGS = (
    (82.55, 87.06, 4.3, 0.475, 0.365, (2.6, 2.4), (0.024, 0.028), 34.0),
    (383.55, 388.85, 4.9, -0.593, -0.667, (2.62, 2.42), (0.0255, 0.0265), 53.0),
)  # from – to at the deck's underside, its depth, how far both go on for each metre down, …


def deep(s):
    """The box's underside: straight in the middle, a little hollow where it goes down to the legs."""
    i = next((i for i in range(1, len(DEPTH)) if s <= DEPTH[i][0]), None)
    if i is None or s < DEPTH[0][0]:
        return 2.75
    (a, p), (c, q) = DEPTH[i - 1 : i + 1]
    t = (s - a) / (c - a)
    return p + (q - p) * (t if c - a < 6 else t**1.4 if q > p else 1 - (1 - t) ** 1.4)


def build(b):
    m = Bridge('taminabruecke', AXIS)
    z = m.z
    m.ways = [(*m.ways[0][:3], m.line)]
    back = lambda s: float(np.polyval(BACK, (s - 228) / 130))
    A, E = 33.0, 445.0
    half = lambda s, k: float(np.interp(s, [w[0] for w in WIDE], [w[k] for w in WIDE]))
    with b.part('deck'):
        box = lambda s: deep(s) if A < s < E else 0.7
        soffit = lambda s: [(-5.25, 0.3), (-2.5, 0.6), (-2.5, box(s)), (2.5, box(s)), (2.5, 0.6), (5.25, 0.3)]
        more = [A, A + 0.02, E - 0.02, E, 82.5, 87.1, 112, 352, 383.5, 388.9] + (
            b.pick(
                [45, 55, 63, 70, 76.5, 92, 98, 105, 359, 366, 372, 378, 398, 408, 420, 430],
                [58, 72, 98, 366, 376, 405, 422],
                [66, 370, 410],
            )
        )
        wall = (1.22, 0.48) if b.lod < 2 else (1.22, 0.6)
        m.deck(b, 5.25, 5.25, 0.6, STONE, kerb=wall, soffit=soffit, more=more, between=ASPHALT, s1=OPEN)
        left = lambda s: at(SWING, s)
        m.deck(
            b,
            left,
            5.25,
            0.6,
            STONE,
            kerb=(wall, (0.0, 0.0)),
            soffit=lambda s: [(-left(s), 3.2 - (s - OPEN) * 0.04), (5.25, 1.2)],
            more=[s for s, _ in SWING[1:-1]],
            between=ASPHALT,
            s0=OPEN,
        )
    with b.part('arch'):
        top = lambda s: min(back(s), z(s) - 2.7) if 170 < s < 250 else back(s)
        ss = sorted({*np.linspace(91, 364, b.pick(34, 18, 13)).tolist(), *b.pick((191.5, 226), (191.5, 226), ())})
        m.run(
            b,
            ss,
            lambda s: [
                (-half(s, 1), back(s) - at(THICK, s)),
                (half(s, 2), back(s) - at(THICK, s)),
                (half(s, 2), top(s)),
                (-half(s, 1), top(s)),
            ],
            STONE,
        )
    with b.part('legs'):
        for a, c, d, p, q, (l, r), (u, v), end in LEGS:
            h = end - d
            y = z((a + c) / 2)
            m.shaft(b, [(y - end, a + p * h, c + q * h, -l - u * h, r + v * h), (y - d + 0.06, a, c, -l, r)], STONE)
    with b.part('walls'):
        for a, p, (l, r), (u, v), end in WALLS:
            h = end - 2.75
            y = z(a)
            m.shaft(
                b, [(y - end, a + p * h, a + 1.25 + p * h, -l - u * h, r + v * h), (y - 2.6, a, a + 1.25, -l, r)], STONE
            )
    with b.part('abutments'):
        for s0, s1 in (
            (29.0, (33.25, 0.31)),
            ((444.4, -0.22), 450.0),
        ):  # (upright towards its ramp, leaning towards the valley)
            g = m.ground(31.5 if s0 == 29.0 else 447.0, 0, 7, 10) - 2.5
            ends = [(s, s) if isinstance(s, float) else (s[0], s[0] + s[1] * (z(s[0]) - g)) for s in (s0, s1)]
            m.rib(b, [(u, z(u) - 0.2) for u, _ in ends], [(v, g) for _, v in ends], -4.91, 4.69, STONE)
        under = lambda s: z(s) - 0.55
        m.dam(b, m.s0 + 0.4, 29.3, 3.6, 3.6, under, STONE)
        m.dam(b, 449.7, OPEN + 0.1, 3.55, 3.6, under, STONE)
    if b.lod:
        return
    with b.part('fence'):
        for o in (-5.0, 5.0):
            m.rail(b, 35.0, 443.0, o, 1.45, 4.0, base=1.2, rows=(1.0,), w=0.06)
