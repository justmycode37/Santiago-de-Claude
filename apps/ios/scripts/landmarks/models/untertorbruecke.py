"""Untertorbrücke, Bern (1461 – 1489), the oldest bridge over the Aare: three round arches of sandstone on two piers whose cutwaters go up to the road.

Measured: swissSURFACE3D 2023, the undersides of all three arches (parts of circles, to 0.4 m), the walls, both piers with their cutwaters in the plan, the road's edges. The oldest bridge has no published measures here.
From photos: the cutwaters' blunt noses, the iron railing that runs straight on past them.
Looked at, Wikimedia Commons: "Altenberg Ost, Bern, Switzerland", "Bern Untertorbrücke 03", "Bern 2005, das Hochwasser (Untertorbrücke)".
Along the bridge: metres from the survey's eastern end; across: to the right (north) of the road's middle line."""

from kit.bridge import Bridge

STONE, LEFT, RIGHT = 'molasse', 3.82, 3.6
ARCHES = ((5.2, 20.6, 502.95), (24.65, 40.95, 502.55), (44.85, 59.35, 502.75))
WATER = 497.2  # where the arches' feet were measured
SUPPORTS = (22.6, 42.9)
CUTS = (
    ((20.0, 3.5), (21.2, 6.0), (22.7, 6.45), (23.5, 5.7), (25.3, 3.5)),
    ((20.3, -3.7), (21.7, -6.9), (23.5, -7.0), (24.9, -3.7)),
    ((41.0, 3.5), (42.1, 5.9), (43.2, 6.0), (45.2, 3.5)),
    ((40.5, -3.7), (41.7, -6.2), (43.3, -6.4), (44.5, -3.7)),
)


def build(b):
    m = Bridge('untertorbruecke')
    z = m.z
    top = lambda s: z(s) - 0.3
    line = m.line
    with b.part('deck'):
        m.deck(
            b,
            4.1,
            3.9,
            0.52,
            STONE,
            kerb=(0.08, 0.3),
            between='paving',
            soffit=(lambda s: [(-4.1, 0.22), (-3.78, 0.4), (-3.78, 0.52), (3.56, 0.52), (3.56, 0.4), (3.9, 0.22)])
            if b.lod < 2
            else None,
        )
    with b.part('arches'):
        m.arcade(
            b,
            [(u, v, WATER, c) for u, v, c in ARCHES],
            ARCHES[0][0] - 0.3,
            ARCHES[-1][1] + 0.3,
            LEFT,
            RIGHT,
            top,
            STONE,
            n=(16, 8, 5),
            ends=True,
        )
        m.dam(b, m.s0, ARCHES[0][0], LEFT, RIGHT, top, STONE)
        m.dam(b, ARCHES[-1][1], m.s1, LEFT, RIGHT, top, STONE)
    with b.part('piers'):
        for (_, u, _), (v, _, _) in zip(ARCHES, ARCHES[1:]):
            m.shaft(b, [(q, u - 0.1, v + 0.1, -LEFT, RIGHT) for q in (WATER - 3.2, WATER + 0.02)], STONE)
        for cut in CUTS:
            c = cut if cut[0][1] > 0 else cut[::-1]
            t = z(cut[1][0])
            f = lambda h: [line.P(s, o, h) for s, o in c]
            b.rings([f(WATER - 3.2), f(t - 0.12)], STONE, cap1=STONE)
    if b.lod == 2:
        return
    with b.part('railing'):
        for o in (-3.88, 3.68):
            m.rail(b, 0.6, m.s1 - 0.6, o, 1.1, 2.2, base=0.08, rows=(1.0, 0.55, 0.15))
