"""Wiesener Viadukt, Davos Wiesen (Rhätische Bahn, Hans Studer, 1906 – 1909), of stone.

Published: a main arch of 55 m, two side arches of 20 m to the west and four to the east, 88 m over the Landwasser, 204 – 210 m long (portacultura.gr.ch; Wikipedia).
Measured: swissSURFACE3D 2020. It sees the main arch's back (crown - 0.02094 x² - 7.63e-6 x⁴, to 0.2 m), all piers and how much they widen downwards, the walls on the arch, the crowns of the
side arches (1.65 m under the rails), the masts, railings, and the footbridge that hangs on the southern side.
From photos: the ring's thickness (it goes through the few points the scan has of its underside), the heads of the little arches, the blocks over the main piers.
Looked at, Wikimedia Commons: "ETH-BIB-Wiesener Viadukt vom linken Ufer abwärts", "…, von westl. ob Station Landwasser aufwärts" (Leo Wehrli), "Davos-Filisur Railway Line - Wiesener Viadukt", "Fussweg am Wiesener Viadukt".
Along the bridge: metres from the survey's western end of the track; across: to the right of it, which is where the footbridge is."""

import math
from kit.bridge import Bridge

SUPPORTS = (24.55, 49.45, 110.3, 134.8, 158.6, 181.8)
STONE, MID, WIDE, LEAN = 'rubble', 79.8, 1.87, 0.036
SIDE = ((2.6, 22.6), (26.5, 46.5), (113.4, 133.1), (136.5, 156.9), (160.2, 180.2), (183.4, 203.4))
LITTLE = ((52.4, 56.2), (57.9, 61.7), (63.1, 67.1), (68.6, 72.4))  # and the same on the other side of the middle
MAIN = ((49.45, 5.9), (110.3, 6.25))
IGNORE = [
    (x - 1, y - 1, x + 1, y + 1, 'single points of the overhead wires, between the masts')
    for x, y in ((37.9, 29.0), (-3.2, 8.8), (-71.1, -29.2))
]
TOP = 1.45  # the walls' upper edge, under the rails


def back(x):
    return 1191.2 - 0.02094 * x * x - 7.63e-6 * x**4


def build(b):
    m = Bridge('wiesener-viadukt')
    z = m.z
    top = lambda s: z(s) - TOP
    with b.part('deck'):
        m.deck(
            b,
            2.25,
            2.25,
            1.5,
            STONE,
            only=(0,),
            soffit=(lambda s: [(-2.25, 0.32), (-1.9, 0.42), (-1.9, 1.5), (1.9, 1.5), (1.9, 0.42), (2.25, 0.32)])
            if b.lod == 0
            else None,
        )
    with b.part('side arches'):
        for part, s0, s1 in ((SIDE[:2], 0.0, 46.7), (SIDE[2:], 113.2, 205.0)):
            m.arcade(
                b,
                [(u, v, z((u + v) / 2) - 1.65 - 0.99 * (v - u) / 2, z((u + v) / 2) - 1.65) for u, v in part],
                s0,
                s1,
                WIDE,
                WIDE,
                top,
                STONE,
                lean=LEAN,
                n=(14, 8, 4),
                ends=True,
            )
        for (_, u), (v, _) in ((SIDE[0], SIDE[1]), *zip(SIDE[2:], SIDE[3:])):
            s = (u + v) / 2
            h = 11.05
            m.pier(b, s, z(s) - h, v - u, 2 * (WIDE + LEAN * (h - TOP)), STONE, lean=(0.02, LEAN))
    with b.part('main piers'):
        for s, a in MAIN:
            h = z(s) - 0.35
            m.pier(b, s, h, a, 2 * 2.12, STONE, lean=(0.012, LEAN + 0.002))
    with b.part('main arch'):
        n = b.pick(14, 8, 4)
        up, low = [], []
        for x in [27.6 * math.sin(math.pi / 2 * t / n) for t in range(-n, n + 1)]:
            k = 0.04188 * x + 3.052e-5 * x**3
            l = math.hypot(1, k)
            t = 2.0 + 0.6 * abs(x) / 27.6
            up.append((MID + x, back(x)))
            low.append((MID + x - t * k / l, back(x) - t / l))
        if b.lod < 2:
            up = [(MID - 29.5, 1165), (MID - 29.5, 1169)] + up + [(MID + 29.5, 1169), (MID + 29.5, 1165)]
            low = [(MID - 27.4, 1165), (MID - 26.3, 1168.4)] + low + [(MID + 26.3, 1168.4), (MID + 27.4, 1165)]
        w = lambda h: 1.95 + LEAN * (1190.4 - h)
        m.rib(b, up, low, lambda h: -w(h), w, STONE)
    with b.part('little arches'):
        for k in (-1, 1):
            row = [(u, v) if k < 0 else (2 * MID - v, 2 * MID - u) for u, v in LITTLE][::-k]
            s0, s1 = (52.2, 72.5) if k < 0 else (2 * MID - 72.5, 107.3)
            m.arcade(
                b,
                [(u, v, z((u + v) / 2) - 3.35, z((u + v) / 2) - 1.6) for u, v in row],
                s0,
                s1,
                WIDE,
                WIDE,
                top,
                STONE,
                lean=LEAN,
                n=(6, 4, 2),
                ends=True,
            )
            for (_, u), (v, _) in zip(row, row[1:]):
                s = (u + v) / 2
                x = abs(s - MID)
                foot = back(x + (v - u) / 2) - 0.15
                h = 3.2
                m.tower(
                    b,
                    s,
                    [
                        (foot, v - u + 0.1, 2 * (WIDE + LEAN * (z(s) - TOP - foot))),
                        (z(s) - h, v - u, 2 * (WIDE + LEAN * (h - TOP))),
                    ],
                    STONE,
                    cap=False,
                )
    if b.lod == 2:
        return
    with b.part('footbridge'):
        p = m.ways[1][3]
        at = lambda s: p.cross(*m.line.at(s))
        m.run(
            b,
            m.stations(b, m.s0, m.s1, more=[8]),
            lambda s: [
                (at(s)[0] - 0.45, at(s)[1] - 0.12),
                (at(s)[0] + 0.55, at(s)[1] - 0.12),
                (at(s)[0] + 0.55, at(s)[1]),
                (at(s)[0] - 0.45, at(s)[1]),
            ],
            'paving',
        )
        if b.lod == 0:
            for i in range(41):
                s = 2.0 + i * 5.05
                o, h = at(s)
                m.beam(b, (s, 1.85, h - 0.75), (s, o + 0.5, h - 0.2), 0.12, 0.14, 'steel')
        m.rail(b, 0.5, 205, lambda s: at(s)[0] + 0.55, 1.15, 2.5, z=lambda s: at(s)[1])
    with b.part('railing'):
        for o in (-2.08, 2.12):
            m.rail(b, 0.5, 205, o, 1.15, 2.5)
        for s, _ in MAIN:
            for o0, o1 in ((-2.25, -1.93), (1.93, 2.25)):
                m.bar(b, s - 2.4, s + 2.0, o0, o1, -0.1, 1.25, STONE)
    with b.part('masts'):
        for s, o in ((7.6, -2.3), (26.0, -2.45), (46.7, -2.35), (113.0, -2.35), (159.0, -2.35)):
            m.mast(b, s, o, 10.1, 0.0)
