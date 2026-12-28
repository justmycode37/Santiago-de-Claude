"""Nydeggbrücke, Bern (Karl Emanuel Müller, 1840 – 1844): a great round arch of stone over the Aare and a smaller one on each side, where the bridge is wider.

Published: the great arch nearly 46 m, the side arches 16.5 m, 124.3 m between the customs houses, 12.2 m wide over the river and 15.6 m over the side arches (de.wikipedia.org/wiki/Nydeggbrücke).
Measured: swissSURFACE3D 2023, the underside of the great arch up to 3 m under its crown (crown 517.6 m, from the curve), of the side arches (circles of the published width), the walls and the steps where the bridge
gets wider, cornice, parapets with the blocks where it gets wider, masts. The bridge stands a little askew to the survey's line; so does the model.
Left out: the customs houses (they are surveyed buildings), the lighter stones round the arches, the consoles under the cornice, the stairs to the bear park.
Looked at, Wikimedia Commons: "Bern - Aare und Nydeggbrücke mit Zollhäuschen", "Bern Canton - panoramio (395)", "Auf der Nydeggbrücke (Bern, 2019)".
Along the bridge: metres from where the survey's two pieces meet, westwards positive; across: to the right (north) of the road's middle line."""

from kit.bridge import Bridge

STONE = 'molasse'
SUPPORTS = (-20.0, 4.8, 63.5, 90.8)
WEST, EAST, SIDE = -10.0, 78.6, 8.25  # the side arches' middles, and half of their width
MAIN = (33.95, 22.75, 495.0, 517.6)  # the great arch: its middle, half of its width, foot, crown
STEP = (6.3, 61.5)  # where the bridge gets wider
NARROW, WIDE, TOP = 6.07, 8.0, 0.95


def build(b):
    m = Bridge('nydeggbruecke').along(1, 0, at=-29.4)
    z = m.z
    y = m.aside(lambda s: -0.3 + 0.0068 * (s - 5))
    top = lambda s: z(s) - TOP
    n = (20, 10, 6)
    with b.part('deck'):
        for s0, s1, w, i in (
            (m.s0, 0.0, WIDE + 0.12, 1),
            (0.0, STEP[0], WIDE + 0.12, 0),
            (STEP[0], STEP[1], NARROW + 0.12, 0),
            (STEP[1], m.s1, WIDE + 0.12, 0),
        ):  # (the road is two pieces in the survey)
            y.deck(b, w, w, 1.0, STONE, kerb=(1.0, 0.62), between='paving', s0=s0, s1=s1, only=(i,))
            for e in (-1, 1):
                o0, o1 = sorted((e * (w - 0.1), e * (w + 0.62)))
                f = lambda s, o0=o0, o1=o1, e=e: [
                    (o0, z(s) - (0.42 if e < 0 else 0.95)),
                    (o1, z(s) - (0.95 if e < 0 else 0.42)),
                    (o1, z(s) - 0.02),
                    (o0, z(s) - 0.02),
                ]
                y.run(b, y.stations(b, s0 - (0.62 if s0 > 50 else 0), s1 + (0.62 if 0 < s1 < 10 else 0)), f, STONE)
        for s0, s1 in (
            (4.2, STEP[0]),
            (STEP[1], 63.8),
        ):  # (where the bridge gets wider its parapet goes across, as a broad block; the masts stand beside it)
            for e in (-1, 1):
                y.bar(b, s0, s1, *sorted((e * 5.6, e * 8.0)), -0.03, 1.07, STONE)
    with b.part('arches'):
        c, a, foot, crown = MAIN
        y.arcade(
            b,
            [(c - a, c + a, foot, crown)],
            STEP[0] - 0.5,
            STEP[1] + 0.5,
            NARROW,
            NARROW,
            top,
            STONE,
            n=(30, 14, 8),
            shape='ellipse',
            ends=True,
        )
        for c, s0, s1 in ((WEST, WEST - SIDE - 0.4, STEP[0]), (EAST, STEP[1], EAST + SIDE + 0.4)):
            y.arcade(b, [(c - SIDE, c + SIDE, 517.3 - SIDE, 517.3)], s0, s1, WIDE, WIDE, top, STONE, n=n, ends=True)
    with b.part('piers'):
        for p, q in ((WEST + SIDE, STEP[0]), (STEP[1], EAST - SIDE)):
            y.shaft(b, [(None, p, q, -WIDE, WIDE), (517.32 - SIDE, p, q, -WIDE, WIDE)], STONE)
    with b.part('ends'):
        y.dam(b, m.s0, WEST - SIDE, WIDE, WIDE, top, STONE)
        y.dam(b, EAST + SIDE, m.s1, WIDE, WIDE, top, STONE)
    if b.lod == 2:
        return
    with b.part('masts'):
        for s in (-23.7, 3.8, 33.0, 64.1):
            m.mast(b, s, -7.1 if s < 5 or s > 61 else -5.6, 7.2, None, r=0.14, base=-0.1)
            m.mast(b, s, 7.0 if s < 5 or s > 61 else 5.6, 7.2, None, r=0.14, base=-0.1)
