"""Luogelkin- or Lüegilchi-Viadukt, Hohtenn (Lötschberg, southern ramp, 1911 – 1913; the second track's half 1982/83), of stone and of concrete faced with stone.

Published: five equal arches, two bridges side by side joined into one, 127 m long (de.wikipedia.org/wiki/Luogelkinviadukt). The 27.7 m it gives for one arch do not agree with the scan.
Measured: swissSURFACE3D 2022, piers 23.65 m from middle to middle and how they widen downwards, the arches' undersides (half circles of 9.9 m, 2.1 m under the rails), both edges of the deck, railings, masts.
The scan sees no gap between the two halves; they are one body here. The iron profiles at the arches' feet are left out.
Along the viaduct: metres from the survey's lower (western) end of the older track; across: to the right, which is the side of the second track."""

from kit.bridge import Bridge

SUPPORTS = (33.2, 56.8, 80.43, 104.17)
STONE, LEFT, RIGHT, TOP, CROWN, R = 'rubble', 1.75, 6.2, 1.0, 2.1, 9.9
ENDS = (11.4, 125.95)
SIDES = (
    (11.0, 1.78, 6.27),
    (20.0, 2.05, 6.5),
    (30.0, 2.66, 6.92),
)  # metres under the rails: how far out the piers' faces are, left and right; below that 0.07 and 0.05 more for each metre


def build(b):
    m = Bridge('luogelkin-viadukt')
    z = m.z
    top = lambda s: z(s) - TOP
    with b.part('deck'):
        m.deck(
            b,
            2.8,
            6.85,
            1.05,
            'concrete',
            kerb=(0.0, 0.3),
            between='ballast',
            soffit=(lambda s: [(-2.8, 0.35), (-1.9, 0.6), (-1.9, 1.05), (6.3, 1.05), (6.3, 0.6), (6.85, 0.35)])
            if b.lod == 0
            else None,
        )
    edges = [ENDS[0], *(s + k * 1.92 for s in SUPPORTS for k in (-1, 1)), ENDS[1]]
    arches = list(zip(edges[::2], edges[1::2]))
    with b.part('arches'):
        m.arcade(
            b,
            [(u, v, z((u + v) / 2) - CROWN - R, z((u + v) / 2) - CROWN) for u, v in arches],
            ENDS[0] - 0.2,
            ENDS[1] + 0.2,
            LEFT,
            RIGHT,
            top,
            STONE,
            lean=0.004,
            n=(18, 10, 5),
        )
    with b.part('piers'):
        for s in SUPPORTS:
            t = z(s)
            g = m.ground(s, 2.2, 6, 11) - 2.5
            e = 0.03
            h0 = t - 11.6
            lv = [(g, SIDES[-1][1] + 0.07 * (t - 30 - g), SIDES[-1][2] + 0.05 * (t - 30 - g))] + [
                (t - d, l, r) for d, l, r in (SIDES[::-1] if b.lod < 2 else SIDES[::-2]) if t - d > g + 1
            ]
            m.shaft(b, [(h, s - 1.92 - e * (h0 - h), s + 1.92 + e * (h0 - h), -l, r) for h, l, r in lv], STONE)
    with b.part('ends'):
        m.dam(b, m.s0, ENDS[0], LEFT, RIGHT, top, STONE, (0.03, 0.03))
        m.dam(b, ENDS[1], m.s1, LEFT, RIGHT, top, STONE, (0.03, 0.03))
    if b.lod == 2:
        return
    with b.part('railing'):
        for o in (-2.7, 6.75):
            m.rail(b, 0.5, m.s1 - 0.5, o, 1.1, 2.5)
    with b.part('masts'):
        for s in (11.3, 34.6, 58.3, 82.1, 105.8, 129.3):
            m.mast(b, s, -3.1, 11.8 if s < 40 else 12.2, 0.0, base=-1.2)
            m.mast(b, s, 7.0, 10.55 if 120 < s else 10.0, 3.6, base=-1.2)
