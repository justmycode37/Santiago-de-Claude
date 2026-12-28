"""Felsenauviadukt, Bern (Christian Menn, 1972 – 1974): the motorway in one wide box of prestressed concrete, 60 m over the Aare.

Published (de.wikipedia.org/wiki/Felsenauviadukt): 1,116 m; spans of 38, 5 × 48, 94, 144, 144, 94, 6 × 48 and 38 m, between the four large ones three piers of two walls 12 m apart; box 3.0 to 8.0 m deep; deck 26.2 m wide.
Measured: swissSURFACE3D 2023: the deck's edges, parapets, the wall between the lanes, where the noise walls stand, how high they are and how they lean.
The cadastral survey (Amtliche Vermessung, canton Bern): the piers, their places, 7.5 m wide and 1.8 or 2.4 m thick.
From photos: that the box is as wide as the piers; its underside's curve; the glass over the parapets.
Usual, not measured: what the road lies on before the viaduct, a piece of the survey that goes on at the northern end in others: the slope behind a wall.
Looked at, Wikimedia Commons: "Felsenauviadukt", "Bern Felsenauviadukt DSC06186", "… DSC06194", "Felsenauviadukt 16", "Felsenaubrücke 01".
Along the bridge: metres from the northern end of the survey's piece southwards; across: to the right of the eastern lanes' middle."""

import numpy as np
from kit.bridge import Bridge, PAINT

CONC, GLASS, ASPHALT = 'concrete', 'glass', ('road', PAINT)
A, E, O = 83.4, 1202.1, -4.95  # the viaduct's ends, its middle line
SINGLE = (
    121.4,
    169.7,
    218.0,
    266.3,
    314.6,
    362.8,
    411.2,
    924.7,
    972.6,
    1020.6,
    1068.4,
    1116.3,
    1164.1,
)  # the piers' middles
TWIN = (511.8, 668.3, 824.7)
SUPPORTS = tuple(SINGLE) + tuple(s + e for s in TWIN for e in (-6.1, 6.1))
HALF = 3.75  # half as wide as the piers and the box are
# walls against the noise that lean outwards: across at their foot and at their top, their height over the lanes' middle along the bridge
NOISE = (
    (-18.0, -18.4, ((76, 3.07), (105, 3.0), (145, 2.85), (195, 2.67), (265, 2.6), (300, 2.53))),
    (-17.85, -18.55, ((905, 3.3), (915, 3.5), (935, 4.5), (1000, 4.74), (1199, 4.8))),
    (7.7, 8.4, ((46, 3.25), (75, 3.5), (95, 3.75), (125, 3.93), (205, 4.0), (300, 3.9))),
    (8.0, 8.5, ((905, 3.0), (1000, 3.03), (1199, 2.83))),
)
OFF_LINE = {
    'FD11A0FB': (
        0.36,
        'the end of a slip road: its line crosses the western lanes to their middle and begins 0.3 m under them',
    )
}
IGNORE = [
    ([(226.4, 123.2), (215.8, 124.7), (216.3, 128.4), (226.9, 127.0)], 549.5, 556.1, 'a tree that leans over the wall'),
    (391, 99, 407, 121, 'a gantry with signs over the lanes'),
    (393, 119, 405, 134, 'the same one'),
    (170, 156, 175.5, 162, 'a mast with a camera'),
    (27, 150, 31.5, 154.5, 'a lorry or a sign on the eastern lanes'),
    (-53, 136, -44, 143, 'a lorry on the eastern lanes'),
    (-268, 66.5, -263, 71, 'a lorry on the eastern lanes'),
    (-450, -17, -444, -11, 'signs over the eastern lanes'),
    (-605, -113.5, -599, -108.5, 'a sign behind the wall'),
    (-617, -118.5, -611.5, -113.5, 'a sign behind the wall'),
]


def deep(s):
    """The box's depth: 8 m at the double piers, a parabola to 3 m half a large span away."""
    d = min(max(0, abs(s - p) - 7) for p in TWIN)
    return 3.0 + 5.0 * max(0.0, 1 - d / 71) ** 2


def build(b):
    m = Bridge('felsenauviadukt')
    z = m.z
    end = m.ends(0)
    tail = end[1] + 0.3
    first = max(m.s0, end[0])
    if b.lod:
        m.bends = lambda *a: []  # (both lines bend at nearly the same places)
    lower = lambda s: max(
        0.0, z(s) - m.ways[1][3].cross(*m.line.at(s))[1]
    )  # (the western lanes lie up to half a metre under the eastern ones: so does the slab there)
    low = lambda s: [
        (-18.35, 0.3 + lower(s)),
        (O - HALF - 0.1, 0.75 + lower(s) / 2),
        (O - HALF, deep(s)),
        (O + HALF, deep(s)),
        (O + HALF + 0.1, 0.75),
        (8.25, 0.3),
    ]
    more = sorted(
        {
            A,
            E,
            *(p + e * d for p in TWIN for e in (-1, 1) for d in b.pick((7, 17, 29, 45, 78), (7, 22, 45, 78), (7, 45))),
        }
    )
    wall = (1.05, 0.4) if b.lod < 2 else (0.0, 0.0)
    with b.part('deck'):
        m.deck(
            b,
            18.35,
            8.25,
            0.9,
            CONC,
            kerb=wall,
            soffit=low,
            more=more,
            only=(0, 1),
            between=ASPHALT,
            s0=A - 0.3,
            s1=E - 0.6,
        )
        m.deck(b, 5.1, 8.25, 1.2, CONC, kerb=((0.0, 0.0), wall), only=(0,), between=ASPHALT, s0=first, s1=A - 0.3)
        west = m.ends(1)[0]
        m.deck(b, 18.35, -5.1, 1.2, CONC, kerb=(wall, (0.0, 0.0)), only=(1,), between=ASPHALT, s0=west, s1=A - 0.3)
        m.deck(b, 18.35, 8.25, 1.2, CONC, kerb=wall, only=(0, 1), between=ASPHALT, s0=E - 0.6, s1=tail)
    with b.part('barrier'):
        if b.lod < 2:
            m.bar(b, first, end[1], O - 0.2, O + 0.2, -0.2, 0.75, CONC)
    with b.part('piers'):
        for s in SINGLE:
            m.shaft(
                b,
                [
                    (None, s - 0.9, s + 0.9, O - HALF + 0.03, O + HALF - 0.03),
                    (z(s) - 2.95, s - 0.9, s + 0.9, O - HALF + 0.03, O + HALF - 0.03),
                ],
                CONC,
            )
        for p in TWIN:
            for s in (p - 6.1, p + 6.1):
                m.shaft(
                    b,
                    [
                        (None, s - 1.2, s + 1.2, O - HALF + 0.03, O + HALF - 0.03),
                        (z(s) - 7.9, s - 1.2, s + 1.2, O - HALF + 0.03, O + HALF - 0.03),
                    ],
                    CONC,
                )
    with b.part('ends'):
        m.dam(b, first, A - 1.9, 4.9, 8.1, lambda s: z(s) - 1.1, CONC, step=8.0)
        m.dam(
            b, west, A - 1.9, 18.2, -5.0, lambda s: z(s) - 1.1 - lower(s), CONC, step=8.0
        )  # (before the viaduct the road lies on the slope, behind a wall)
        m.shaft(b, [(None, A - 2.0, A + 0.6, -17.0, 7.2), (z(A) - 0.9, A - 2.0, A + 0.6, -17.0, 7.2)], CONC)
        m.shaft(b, [(None, E - 1.6, end[1] - 0.05, -17.0, 7.2), (z(E) - 0.9, E - 1.6, end[1] - 0.05, -17.0, 7.2)], CONC)
    if b.lod == 2:
        return
    with b.part('walls'):
        for u, v, h in NOISE:
            under = lower if u < 0 else (lambda s: 0.0)
            f = lambda s: z(s) + float(np.interp(s, *zip(*h)))
            k = 0.12 if u > 0 else -0.12
            m.run(
                b,
                m.stations(b, h[0][0], h[-1][0], more=[s for s, _ in h[1:-1]]),
                lambda s: [
                    (o, y)
                    for o, y in ((u, z(s) + 0.7 - under(s)), (u + k, z(s) + 0.7 - under(s)), (v + k, f(s)), (v, f(s)))
                ][:: 1 if k > 0 else -1],
                GLASS,
            )
    if b.lod:
        return
    with b.part('fence'):
        for o, s0, s1 in ((-18.15, 300, 905), (8.05, 300, 905)):
            m.rail(b, s0, s1, o, 0.75, 8.0, base=1.0 if o > 0 else 0.6, rows=(1.0,), w=0.08)
