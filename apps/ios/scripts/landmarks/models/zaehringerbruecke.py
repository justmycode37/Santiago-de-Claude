"""Zähringerbrücke, Freiburg (1922 – 1924), in the place of the great suspension bridge of 1834: seven round arches of concrete, and low between their piers the little Bernbrücke over the Saane.

Published: seven openings of 30 m clear, piers 4.0 m thick at their heads, 246 m long, 11.5 m of roadway and pavements, the lower bridge 3.5 m wide with three flat arches (de.wikipedia.org/wiki/Zähringerbrücke).
Measured: swissSURFACE3D 2024, dense: every pier (34 m apart) at all heights with its step at 554 m, the arches, how the walls lean, the cornice, the parapet with its coping, the pavements, the masts of the
trolley wire, the lower bridge, the breakwater of the pier in the river. Pier 6 stood in a scaffold; it is drawn as the others are.
Left out: the safety nets beside the arches (2.7 m below the road, seen in the scan), the little openings in the parapet, the trolley wires.
Looked at, Wikimedia Commons: "20170809 076 fribourg", "2013-04-04 Fribourg 0531" (parapet, masts), "Fribourg - Pont de Zaehringen", "Blick von der Pont de Berne auf Pont de Zaehringen".
Along the bridge: metres from the survey's western end of the road's middle line; across: to the right of it. The bridge's own middle lies half a metre to the right."""

from kit.bridge import Bridge

PIERS = (32.05, 66.05, 100.05, 134.0, 168.0, 202.0)
SUPPORTS = PIERS
WIRES = 'the contact lines of the trolleybuses hang over the road'
IGNORE = [
    (
        [(-0.6, 17.5), (27.7, 42.9), (45.7, 22.9), (17.5, -2.6)],
        540,
        551.5,
        'the open hall far under the bridge, a surveyed building (4D0854C9), and what stands beside it',
    )
]
STONE, C = 'concrete', 0.48  # its middle
HALF, LEAN, TOP = (
    5.33,
    0.0215,
    1.9,
)  # the walls: half their width at the upper edge, how much wider for each metre down, how far that edge lies under the road
CROWN, R = 577.9, 15.0


def build(b):
    m = Bridge('zaehringerbruecke')
    z = m.z
    top = lambda s: (
        z(s) - (TOP if b.lod == 0 else 1.28)
    )  # (further away the walls go up to the slab: else one looks in through the slit under it)
    with b.part('deck'):
        m.deck(
            b,
            5.8,
            6.72,
            TOP + 0.1,
            STONE,
            kerb=(1.2, 0.5),
            only=(0,),
            between='paving',
            soffit=(
                lambda s: [
                    (-5.8, 0.35),
                    (-5.3, 0.95),
                    (-4.8, 1.3),
                    (-4.8, 2.0),
                    (5.75, 2.0),
                    (5.75, 1.3),
                    (6.25, 0.95),
                    (6.72, 0.35),
                ]
            )
            if b.lod == 0
            else (lambda s: [(-5.8, 0.35), (-4.8, 1.3), (-4.8, 2.0), (5.75, 2.0), (5.75, 1.3), (6.72, 0.35)])
            if b.lod == 1
            else None,
        )
    row = [(u + 2.0, v - 2.0, CROWN - R, CROWN) for u, v in zip((-2.0, *PIERS), (*PIERS, 236.0))]
    with b.part('arches'):
        m.arcade(b, row, -0.2, 234.5, HALF - C, HALF + C, top, STONE, lean=LEAN, n=(20, 10, 6))
    with b.part('piers'):
        for s in PIERS:
            w = lambda h: HALF + LEAN * (578.9 - h)
            g = m.ground(s, C, 5.4, 13) - 2.5
            h = CROWN - R + 0.02
            lv = [(g, 2.75), (554.1, 2.45), (554.4, 2.2), (h, 2.0)]
            if b.lod == 2:
                lv = [lv[0], lv[-1]]
            m.shaft(b, [(q, s - a, s + a, C - w(q), C + w(q)) for q, a in lv], STONE)
        s = PIERS[1]
        m.shaft(
            b,
            [
                (None, s - 3.0, s + 3.0, -8.25, 9.0),
                (536.8, s - 3.0, s + 3.0, -8.15, 8.9),
                (538.2, s - 2.85, s + 2.85, C - 6.3, C + 6.3),
            ],
            STONE,
        )
    with b.part('ends'):
        m.dam(b, m.s0, 0.1, HALF - C, HALF + C, top, STONE, (LEAN, LEAN))
        m.dam(b, 234.0, m.s1, HALF - C, HALF + C, top, STONE, (LEAN, LEAN))
    low = m.along(2, 1)
    a, e = low.s0, low.s1
    at = lambda s: float(low.line.to(*m.line.P(s, 0, 0)[:2])[0][0])
    y = low.z
    with b.part('lower bridge'):
        low.run(
            b,
            low.stations(b, a, e),
            lambda s: [(-1.75, y(s) - 0.55), (1.75, y(s) - 0.55), (1.75, y(s)), (-1.75, y(s))],
            [STONE, STONE, 'paving', STONE],
        )
        q = [at(PIERS[0] + 2.4), *(at(s + k * 2.4) for s in PIERS[1:3] for k in (-1, 1)), min(e, at(131.6))]
        low.arcade(
            b,
            [(u, v, 539.4, 542.35) for u, v in zip(q[::2], q[1::2])],
            a,
            e,
            1.6,
            1.6,
            lambda s: y(s) - 0.5,
            STONE,
            n=(10, 6, 3),
            ends=True,
        )
    if b.lod == 2:
        return
    with b.part('lower bridge'):
        for o in (-1.62, 1.62):
            low.rail(b, a + 0.3, e - 0.3, o, 1.0, 2.0)
    with b.part('masts'):
        lamps = (
            (5.1, 7.5),
            (35.6, 7.35),
            (69.7, 7.5),
            (103.7, 7.75),
            (137.7, 7.7),
            (171.7, 7.65),
            (205.7, 7.5),
            (241.0, 7.35),
        )
        for s, h in lamps:
            for o in (-5.1, 5.8):
                m.mast(b, s, o, h - 0.1, None, r=0.13, base=-0.1)
        if b.lod == 0:  # the lamps on their arms, over the pavement and the road
            for s, h in lamps:
                m.beam(b, (s - 0.1, -6.2, h - 0.3 + z(s)), (s + 0.2, -4.0, h + z(s)), 0.1, 0.1, 'steel')
                m.beam(b, (s + 0.1, 7.1, h - 0.7 + z(s)), (s - 0.1, 3.8, h - 0.42 + z(s)), 0.1, 0.1, 'steel')
