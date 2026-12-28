"""Salginatobelbrücke, Schiers (Robert Maillart, 1929 – 1930).

Published (fact sheet of salginatobelbridge.com): span 90.04 m, rise 12.99 m, 132.30 m long, roadway 3.50 m, falling by 3 %; a hollow box with three hinges, its lower slab
0.40 × 6.00 m at the hinges at the feet and 0.20 × 3.80 m at the crown.
Measured: swissSURFACE3D 2020. It sees the lower slab's back along both sides, the two webs with their upper edges, every cross-wall, the parapets. The girder's depth, the cross-walls' edges and brackets: from photos.
Looked at, Wikimedia Commons: "Dettaglio del rinfianco del Ponte Salginatobel", "Dettaglio dell'arcata del Ponte Salginatobel" (four pictures).
Along the bridge: metres from the western end of the road's middle line; across: to the right of it. The bridge's own middle lies half a metre to the left of the survey's line."""

import numpy as np
from kit.bridge import Bridge

SUPPORTS = (
    8.6,
    98.4,
    103.9,
    109.8,
    115.6,
    121.5,
    127.4,
)  # the arch's two feet, and the cross-walls that stand on the slope
STONE, C = 'concrete', -0.52
FEET = (8.6, 98.4)
SLAB = (
    (8.6, 861.15),
    (15, 863.8),
    (21, 866.2),
    (27, 868.12),
    (33, 869.7),
    (39, 870.88),
    (45, 871.6),
    (53, 871.95),
    (61, 871.33),
    (65, 870.72),
    (69, 869.88),
    (73, 868.95),
    (77, 867.75),
    (81, 866.35),
    (85, 864.7),
    (89, 862.95),
    (93, 861.02),
    (98.4, 858.3),
)  # its back
WEB = (
    (8.6, 862.1),
    (13, 865.1),
    (17, 867.55),
    (19, 868.7),
    (23, 870.8),
    (26, 872.2),
    (81.5, 870.5),
    (85, 868.6),
    (89, 866.0),
    (95, 861.95),
    (98.4, 859.4),
)  # the webs' upper edge, where it is free
WALLS = (8.6, 14.6, 20.6, 86.3, 92.2, 98.1, *SUPPORTS[2:])
DEEP = 1.35  # the girder under the road


def line(points):
    k = np.polyfit([p[0] - 53 for p in points], [p[1] for p in points], 6)
    return lambda s: float(np.polyval(k, s - 53))


slab = line(SLAB)
web = lambda s: float(np.interp(s, *zip(*WEB)))


def build(b):
    m = Bridge('salginatobelbruecke')
    z = m.z
    low = lambda s: z(s) - DEEP
    left = lambda s: float(np.interp(s, (130, 136), (2.6, 3.1)))
    right = lambda s: float(np.interp(s, (130, 136), (1.62, 2.5)))
    with b.part('deck'):
        under = lambda s: [
            (-left(s), 0.22),
            (C - 1.5, 0.34),
            (C - 1.5, DEEP),
            (C + 1.5, DEEP),
            (C + 1.5, 0.34),
            (right(s), 0.22),
        ]
        m.deck(b, left, right, 0.5, STONE, kerb=(1.05, 0.4), soffit=under if b.lod < 2 else None, more=(130, 136))
    a, e = FEET
    ss = [
        a + (e - a) * t
        for t in (np.arange(25) / 24 if b.lod == 0 else np.arange(13) / 12 if b.lod == 1 else np.arange(7) / 6)
    ]
    with b.part('arch'):
        mid = (a + e) / 2
        half = lambda s: 1.9 + 1.1 * min(1, abs(s - mid) / (e - a) * 2) ** 2
        thin = lambda s: 0.2 + 0.2 * abs(s - mid) / (e - a) * 2
        m.run(
            b,
            ss,
            lambda s: [
                (C - half(s), slab(s) - thin(s)),
                (C + half(s), slab(s) - thin(s)),
                (C + half(s), slab(s)),
                (C - half(s), slab(s)),
            ],
            STONE,
        )
        for k in (-1, 1) if b.lod < 2 else (0,):
            o0, o1 = (C - 1.32, C + 1.32) if not k else (C - 1.32, C - 1.1) if k < 0 else (C + 1.1, C + 1.32)
            sw = sorted({*ss, *((26, 81.5) if b.lod < 2 else ())})
            up = [(s, max(slab(s) + 0.02, min(web(s), low(s) + 0.05))) for s in sw]
            m.rib(b, up, [(s, slab(s) - 0.05) for s in sw], o0, o1, STONE)
        for s, h in ((a - 0.9, slab(a) + 0.1), (e + 0.9, slab(e) + 0.1)):
            m.tower(b, s, [(None, 3.0, 6.6), (h, 2.2, 6.3)], STONE)
    with b.part('walls'):
        for s in WALLS[:: b.pick(1, 1, 1)]:
            on = a < s < e
            foot = slab(s) - 0.05 if on else (slab(min(max(s, a), e)) if abs(s - a) < 1 or abs(s - e) < 1 else None)
            top = low(s) + 0.05
            if b.lod:
                m.tower(b, s, [(foot, 0.4, 2.64), (top, 0.4, 2.64)], STONE, o=C, cap=False)
                continue
            m.tower(b, s, [(foot, 0.16, 2.3), (top, 0.16, 2.3)], STONE, o=C, cap=False)
            for k in (-1, 1):
                m.tower(b, s, [(foot, 0.42, 0.3), (top, 0.42, 0.3)], STONE, o=C + k * 1.17, cap=False)
            for k in (-1, 1):  # (the brackets under the girder)
                o0, o1 = sorted((C + k * 1.02, C + k * 1.32))
                x = [(-0.95, 0), (-0.55, 0.12), (-0.21, 0.5), (0.21, 0.5), (0.55, 0.12), (0.95, 0)]
                m.rib(
                    b,
                    [(s + p, low(s + p) + 0.04) for p, _ in x],
                    [(s + p, low(s + p) - q) for p, q in x],
                    o0,
                    o1,
                    STONE,
                    ends=False,
                )
    with b.part('abutments'):
        m.tower(b, 1.6, [(None, 3.2, 4.0), (low(1.6) + 0.3, 3.2, 3.6)], STONE, o=C)
        m.tower(b, 134.2, [(None, 6.0, 5.2), (low(134.2) + 0.9, 6.0, 5.0)], STONE, o=-0.3)
