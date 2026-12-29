"""Chärstelenbachviadukt, Amsteg (Gotthardbahn, 1882; the girders renewed since): two spans of steel over the gorge, with small arches of stone at both ends.

Published: spans of 48 m each, 26.5 m of masonry with two arches in front of them and 11.5 m with one behind, 53 m over the stream, 26 per mille (the railway's own drawing, Wikimedia Commons, category "Chärstelenbachbrücke").
Measured: swissSURFACE3D 2020. It sees the deck, its edges and railings, the masts, all piers at every height with how they lean, the step in the middle one, and the girders' lower edge 3.8 m under the rails.
From photos: that the lattice of 1882 has given way to plain plates, four of them side by side with frames between; the arches' form, half circles. The arches' places are the drawing's, set to the measured piers.
Looked at, Wikimedia Commons: "2013-06-08 Maderaner-Valo (Foto Dietrich Michael Weidmann)" (two of them), "Amsteg".
Along the bridge: metres from the survey's northern end; across: to the right of the eastern track."""

from kit.bridge import Bridge

SUPPORTS = (16.4, 26.9, 78.1, 127.5)
STONE, IRON = 'rubble', 'steel'
LEFT, RIGHT, TOP = 7.3, 3.2, 0.75
GIRDER = (27.0, 126.9)  # from where to where the steel goes
ARCHES = ((8.9, 15.0), (17.9, 24.0))
LAST = (129.2, 135.7)
PLATES = (-6.0, -3.0, -1.15, 1.85)


def build(b):
    m = Bridge('chaerstelenbach-viadukt')
    z = m.z
    top = lambda s: z(s) - TOP
    n = (12, 7, 4)
    with b.part('deck'):
        m.deck(
            b,
            LEFT,
            RIGHT,
            TOP + 0.05,
            'concrete',
            kerb=(0.1, 0.4),
            between='ballast',
            soffit=(
                lambda s: [
                    (-LEFT, 0.35),
                    (-LEFT + 0.7, 0.6),
                    (-LEFT + 0.9, TOP + 0.05),
                    (RIGHT - 0.9, TOP + 0.05),
                    (RIGHT - 0.7, 0.6),
                    (RIGHT, 0.35),
                ]
            )
            if b.lod == 0
            else None,
        )
    with b.part('girders'):
        s0, s1 = GIRDER
        if b.lod == 2:
            m.run(
                b,
                m.stations(b, s0, s1),
                lambda s: [
                    (PLATES[0] - 0.2, z(s) - 3.8),
                    (PLATES[-1] + 0.2, z(s) - 3.8),
                    (PLATES[-1] + 0.2, z(s) - 0.6),
                    (PLATES[0] - 0.2, z(s) - 0.6),
                ],
                IRON,
            )
        else:
            for o in PLATES:
                m.bar(b, s0, s1, o - 0.12, o + 0.12, -3.7, -0.65, IRON)
                m.bar(b, s0, s1, o - 0.3, o + 0.3, -3.82, -3.66, IRON)
            k = b.pick(16, 8)
            for i in range(k + 1):
                s = s0 + 1.2 + (s1 - s0 - 2.4) * i / k
                for u, v in zip(PLATES, PLATES[1:]):
                    m.beam(b, (s, u, z(s) - 3.3), (s, v, z(s) - 3.3), 0.22, 0.22, IRON, caps=False)
                    b.lod or m.beam(b, (s, u, z(s) - 3.3), (s, v, z(s) - 0.95), 0.16, 0.16, IRON, caps=False)
    wide = lambda s, h, e: -LEFT - 0.25 - 0.034 * (z(s) - h) if e < 0 else RIGHT - 0.2 + 0.03 * (z(s) - h)
    side = lambda s, h: (wide(s, h, -1), wide(s, h, 1))
    with b.part('arches'):
        l, r = LEFT + 0.25, RIGHT - 0.2
        spring = lambda u, v: z((u + v) / 2) - 1.9 - (v - u) / 2
        m.arcade(
            b,
            [(u, v, spring(u, v), z((u + v) / 2) - 1.9) for u, v in ARCHES],
            ARCHES[0][0] - 0.3,
            26.9,
            l,
            r,
            top,
            STONE,
            n=n,
            lean=(0.034, 0.03),
            ends=True,
        )
        u, v = LAST
        m.arcade(
            b,
            [(u, v, spring(u, v), z((u + v) / 2) - 1.9)],
            127.0,
            v + 0.3,
            l,
            r,
            top,
            STONE,
            n=n,
            lean=(0.034, 0.03),
            ends=True,
        )
        for s0, s1 in (
            (m.s0 + 0.05, 26.9),
            (127.0, m.s1 - 0.05),
        ):  # (between the walls' top and the deck's edge one would look in)
            for o0, o1 in ((-LEFT - 0.33, -LEFT + 0.95), (RIGHT - 0.95, RIGHT - 0.12)):
                m.bar(b, s0, s1, o0, o1, -1.05, -0.7, STONE)
        m.dam(b, m.s0 + 0.05, ARCHES[0][0], l, r, top, STONE, (0.034, 0.03))
        m.dam(b, v, m.s1 - 0.05, l, r, top, STONE, (0.034, 0.03))
    with b.part('piers'):
        g = lambda s, w: m.ground(s, -2, w, 14) - 2.5
        s, h = 16.45, max(spring(*a) for a in ARCHES) + 0.05
        f = g(s, 3)
        m.shaft(b, [(q, s - 1.45 - 0.02 * (h - q), s + 1.45 + 0.02 * (h - q), *side(s, q)) for q in (f, h)], STONE)
        s, h = 26.9, z(26.9) - 3.9
        f = g(27.5, 8)
        k = 551.0  # (the arches' last pier and the girders' seat are one body; it leans most towards the gorge)
        m.shaft(
            b,
            [
                (q, 24.0 - 0.012 * (h - q), 29.3 + 0.03 * (h - q) + (0.9 if q < k else 0), *side(s, q))
                for q in (f, k - 0.05, k, h)
            ],
            STONE,
        )
        m.shaft(
            b,
            [(h - 0.1, 24.05, 26.95, -LEFT - 0.2, RIGHT - 0.25), (z(s) - 0.6, 24.05, 26.95, -LEFT - 0.2, RIGHT - 0.25)],
            STONE,
        )
        s, h = 78.1, z(78.1) - 3.9
        f, k = g(s, 8), 532.4  # (from its step down it is broader)
        for q0, q1, e in ((f, k, 0.75), (k - 0.1, h - 0.6, 0.0)):
            m.shaft(
                b,
                [
                    (
                        q,
                        76.65 - 0.031 * (h - q) - e,
                        79.4 + 0.031 * (h - q) + e,
                        -6.75 - 0.033 * (h - q) - e,
                        3.15 + 0.035 * (h - q) + e,
                    )
                    for q in (q0, q1)
                ],
                STONE,
            )
        m.shaft(b, [(h - 0.65, 76.35, 79.7, -7.0, 3.4), (h, 76.35, 79.7, -7.0, 3.4)], STONE, bottom=True)
        s, h = 127.5, z(127.5) - 3.9
        f = g(s, 4)
        m.shaft(b, [(q, 125.7 - 0.02 * (h - q), 129.2, *side(s, q)) for q in (f, h)], STONE)
        m.shaft(
            b,
            [
                (h - 0.1, 127.0, 129.15, -LEFT - 0.2, RIGHT - 0.25),
                (z(s) - 0.6, 127.0, 129.15, -LEFT - 0.2, RIGHT - 0.25),
            ],
            STONE,
        )
    if b.lod == 2:
        return
    with b.part('railing'):
        for o in (-LEFT + 0.35, RIGHT - 0.35):
            m.rail(b, 0.5, m.s1 - 0.5, o, 1.15, 3.0)
    with b.part('masts'):
        for s, l, r in (
            (24.3, 11.05, 12.7),
            (50.5, 11.6, 11.25),
            (78.2, 11.6, 12.75),
            (106.0, 11.6, 11.65),
            (132.5, 11.6, 11.3),
        ):
            m.mast(b, s, -LEFT - 0.25, l, -3.9, base=-0.6)
            m.mast(b, s, RIGHT + 0.25, r, 0.0, base=-0.6)
