"""Kreisviadukt von Brusio (Berninabahn, 1907 – 1908), the open spiral: nine arches of stone on which the line climbs 7 % and crosses over itself.

Published: nine openings of 10 m, 110 m long without its dam, 4.88 m wide and since 2011 0.23 m more on each side, radius 70 m, 7 % (de.wikipedia.org/wiki/Kreisviadukt_von_Brusio; Rhätische Bahn).
Measured: swissSURFACE3D 2020, every pier (12 m apart) and how its two sides lean, the arches' undersides (crown 1.7 m under the rails), the edge of the trough of 2011, railings, masts.
From photos: the masts stand on the outer side at every second pier, on brackets, and the wall that goes on at the upper end. The small consoles under the trough are left out.
Looked at, Wikimedia Commons: "Kreisviadukt von Brusio. 2021-02-28 16-03-35", "Kreisviuadukt der Räthischen Bahn in Brusio 09", "RhB ABe 4-4 III Kreisviadukt Brusio".
Along the viaduct: metres from the survey's lower end; across: to the right, which is outwards."""

from kit.bridge import Bridge

SUPPORTS = (22.9, 34.6, 46.55, 58.55, 70.5, 82.8, 94.85, 106.7)
STONE, ENDS = 'rubble', (11.9, 117.7)
LEFT, RIGHT, LEAN = 1.75, 1.95, (0.012, 0.05)
TOP, CROWN = 0.75, 1.68  # under the rails: the walls' upper edge, the arches' crowns
HALF = 1.0  # half of a pier, where the arches begin


def build(b):
    m = Bridge('kreisviadukt-brusio')
    z = m.z
    top = lambda s: z(s) - TOP
    with b.part('deck'):
        m.deck(
            b,
            2.55,
            2.6,
            0.8,
            'concrete',
            kerb=(0.0, 0.3),
            between='ballast',
            step=b.pick(3, 6, None),
            soffit=(lambda s: [(-2.55, 0.38), (-1.7, 0.5), (-1.7, 0.8), (1.9, 0.8), (1.9, 0.5), (2.6, 0.38)])
            if b.lod == 0
            else None,
        )
    edges = [ENDS[0], *(s + k * HALF for s in SUPPORTS for k in (-1, 1)), ENDS[1]]
    arches = list(zip(edges[::2], edges[1::2]))
    with b.part('arches'):
        m.arcade(
            b,
            [(u, v, z((u + v) / 2) - CROWN - 0.98 * (v - u) / 2, z((u + v) / 2) - CROWN) for u, v in arches],
            ENDS[0] - 0.3,
            ENDS[1] + 0.3,
            LEFT,
            RIGHT,
            top,
            STONE,
            lean=LEAN,
            n=(14, 8, 4),
            ends=True,
        )
    with b.part('piers'):
        for i, s in enumerate(SUPPORTS):
            h = max(z((u + v) / 2) - CROWN - 0.98 * (v - u) / 2 for u, v in arches[i : i + 2]) + 0.02
            g = m.ground(s, 0, 2 * HALF, 5) - 2.5
            t = top(s)
            e = 0.022
            m.shaft(
                b,
                [
                    (
                        q,
                        s - HALF - e * (h - q),
                        s + HALF + e * (h - q),
                        -LEFT - LEAN[0] * (t - q),
                        RIGHT + LEAN[1] * (t - q),
                    )
                    for q in (g, h)
                ],
                STONE,
            )
    with b.part('ends'):
        m.dam(b, m.s0, ENDS[0], LEFT, RIGHT, top, STONE, LEAN)
        m.dam(b, ENDS[1], m.s1, LEFT, RIGHT, top, STONE, LEAN)
    if b.lod == 2:
        return
    with b.part('railing'):
        for o in (-2.4, 2.42):
            m.rail(b, 0.5, m.s1 - 0.5, o, 1.05, 2.0)
    with b.part('masts'):
        for s in (10.3, 34.4, 58.5, 82.8, 106.7):
            m.mast(b, s, 3.75, 6.2, 0.0, wire=4.6, base=-2.7)
            if b.lod == 0:
                for h in (-1.0, -2.5):
                    m.beam(b, (s, 1.9, z(s) + h), (s, 3.85, z(s) + h), 0.12, 0.12, 'steel')
