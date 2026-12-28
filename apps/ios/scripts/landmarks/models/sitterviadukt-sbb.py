"""Sitterviadukt der SBB, St. Gallen Bruggen (1924 – 1925): five arches of 30 m of concrete, faced with stone, 63 m over the Sitter.

Published: five arches of 30 m, a sixth of 17 m inside the abutment, 207.86 m long, faced with Nagelfluh; the public walk of concrete beside it widened in 2022 – 2023 (de.wikipedia.org/wiki/Sitterviadukt_(SBB)).
Measured: swissSURFACE3D 2024. Pier 3 stands free of trees and is measured from its footing to the deck: a ledge 21 m under the rails, an arch that is a half ellipse from there (29.8 × 18 m), its sides' lean;
piers 2 and 4 agree with it, and the masts, which stand on the piers, give the other three. The deck's and the walk's edges, their railings.
The walk lies at the rails' height in the scan, 0.2 – 0.4 m over the survey's line of it, which is from before the rebuilding.
Not seen in any photo or scan: the undersides beside the walls (drawn sloping) and the arch in the abutment, whose place follows from the published length.
Looked at, Wikimedia Commons: "Belastungsprobe Sitterviadukt", "ETH-BIB-Bruggen, St. Gallen, Sitterbrücke-LBS H1-011805" (Werner Friedli).
Along the bridge: metres from the survey's eastern end of the southern track; across: to the right of it, where the walk is."""

from kit.bridge import Bridge

SUPPORTS = (22.6, 56.6, 90.7, 124.6, 158.7, 192.8)
OFF_LINE = {
    '1C110C85': (
        0.4,
        'the walk was rebuilt in 2022 – 2023; the scan of 2024 has it up to 0.4 m higher at its ends than the line has',
    )
}
STONE, BAR = 'rubble', 'concrete'
LEFT, RIGHT, LEAN = 4.95, 2.25, 0.0305  # the walls at their upper edge
SPRING, CROWN, TOP = 628.8, 646.9, 647.9
LAST = (194.9, 211.9)  # the arch in the abutment


def build(b):
    m = Bridge('sitterviadukt-sbb')
    z = m.z
    n = (18, 10, 6)
    with b.part('deck'):
        m.deck(
            b,
            6.5,
            2.95,
            1.7,
            BAR,
            kerb=((0.0, 0.8), (0.0, 0.3)),
            only=(0, 1),
            between='ballast',
            soffit=(lambda s: [(-6.5, 0.35), (-4.9, 1.1), (-4.9, 1.7), (2.2, 1.7), (2.2, 1.3), (2.95, 1.2)])
            if b.lod < 2
            else None,
        )
        m.run(
            b,
            m.stations(b, 11.0, 219.5),
            lambda s: [(2.95, z(s) - 1.15), (7.3, z(s) - 0.4), (7.3, z(s)), (2.95, z(s))],
            [BAR, BAR, 'paving', BAR],
        )
    with b.part('arches'):
        half = 2.1
        row = [(u + half, v - half, SPRING, CROWN) for u, v in zip(SUPPORTS, SUPPORTS[1:])]
        m.arcade(
            b,
            row,
            SUPPORTS[0] - 2,
            SUPPORTS[-1] + 2,
            LEFT,
            RIGHT,
            lambda s: TOP,
            STONE,
            lean=LEAN,
            n=n,
            shape='ellipse',
            ends=True,
        )
        m.arcade(
            b,
            [(*LAST, CROWN - 8.4, CROWN)],
            LAST[0] - 0.3,
            LAST[1] + 0.3,
            LEFT,
            RIGHT,
            lambda s: TOP,
            STONE,
            lean=LEAN,
            n=(12, 8, 4),
        )
    with b.part('piers'):
        for i, s in enumerate(SUPPORTS):
            g = m.ground(s, 0, 7, 11) - 2.5
            h = SPRING + 0.02
            if g > h - 0.5:
                continue
            side = lambda q, k=0.0: (-LEFT - LEAN * (TOP - q) - k, RIGHT + LEAN * (TOP - q) + k)
            e = 0.036
            m.shaft(b, [(q, s - 2.2 - e * (h - q), s + 2.2 + e * (h - q), *side(q, 0.1)) for q in (g, h - 0.3)], STONE)
            m.shaft(b, [(q, s - 2.4, s + 2.4, *side(q, 0.25)) for q in (h - 0.7, h + 0.05)], STONE, bottom=True)
        m.shaft(b, [(None, 86.6, 94.6, -10.7, 7.8), (590.7, 86.8, 94.4, -10.6, 7.7)], BAR)
    with b.part('ends'):
        m.dam(b, m.s0 + 0.05, SUPPORTS[0] + 2.05, LEFT, RIGHT, lambda s: TOP, STONE, (LEAN, LEAN))
        m.dam(b, LAST[1], m.s1 - 0.05, LEFT, RIGHT, lambda s: TOP, STONE, (LEAN, LEAN))
        s = SUPPORTS[-1]
        m.shaft(
            b,
            [
                (None, s - 2.1, s + 2.1, -LEFT - 0.6, RIGHT + 0.6),
                (CROWN - 8.0, s - 2.1, s + 2.1, -LEFT - 0.3, RIGHT + 0.3),
            ],
            STONE,
        )
    if b.lod == 2:
        return
    with b.part('railing'):
        m.rail(b, 1, m.s1 - 1, -6.35, 1.1, 2.7)
        m.rail(b, 11.5, 219, 2.88, 1.25, 2.7)
        m.rail(b, 11.5, 219, 7.15, 3.05, 2.7, rows=(1.0, 0.42))
    with b.part('masts'):
        for s, h in zip((*SUPPORTS[:-1], 193.1, 224.4), (8.35, 7.25, 7.25, 7.0, 8.35, 8.15, 8.9)):
            m.mast(b, s, -6.72, 7.1, -4.0, base=-1.0)
            m.mast(b, s, 3.08, h, 0.0, base=-1.0)
