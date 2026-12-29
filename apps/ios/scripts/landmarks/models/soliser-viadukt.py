"""Soliser Viadukt (Rhätische Bahn, Thusis – Tiefencastel, Hans Studer, 1901 – 1903) over the gorge of the Albula, of stone.

Published: a main arch of 42 m, ten side arches of 8 to 10 m, 85 m high, 164 m long (de.wikipedia.org/wiki/Soliser_Viadukt).
Measured: swissSURFACE3D 2020, all piers, the main arch's underside (a circle of 22 m, its crown 2.1 m under the rails) and its back (24.8 m), the small piers on it, the pilasters of the
two great piers and their parapets, railings, masts. The rock hides the feet of the western side.
From photos: three openings on each side of the main arch, the heads of the little arches. The consoles under the trough and the coat of arms are left out.
Looked at, Wikimedia Commons: "Graubuenden-28-Soliser Viadukt-2006-gje", "Soliser Viadukt über die Albula, Alvaschein GR", "Bridges of Solis 2, aerial photography".
Along the viaduct: metres from the survey's western end (Thusis); across: to the right (the road bridge lies on the left)."""

import math
from kit.bridge import Bridge

SUPPORTS = (18.4, 31.9, 80.1, 92.75, 104.6, 116.4, 127.0, 137.5, 146.6, 156.9)
STONE, MID = 'rubble', 56.0
WEST = ((7.6, 17.45), (19.35, 29.7))
EAST = (
    (82.3, 91.8),
    (93.7, 103.65),
    (105.55, 115.5),
    (117.3, 126.15),
    (127.85, 136.7),
    (138.3, 145.85),
    (147.35, 156.15),
    (157.65, 165.2),
)
LITTLE = ((34.25, 37.75), (39.2, 42.5), (43.75, 47.05))  # and the same on the other side of the middle
LEFT, RIGHT, LEAN, TOP, CROWN = 2.1, 1.92, 0.012, 1.0, 1.6
SPRING = 5.9  # where the side arches begin, under the rails


def back(x):
    return 1.0 + 24.8 - math.sqrt(24.8**2 - x * x)  # the main arch's upper and lower edge, metres under the rails


def belly(x):
    return 2.1 + 22.0 - math.sqrt(max(0, 22.0**2 - x * x))


def build(b):
    m = Bridge('soliser-viadukt')
    z = m.z
    top = lambda s: z(s) - TOP
    Z = z(MID)
    with b.part('deck'):
        m.deck(
            b,
            2.3,
            2.15,
            1.05,
            'concrete',
            kerb=(0.0, 0.25),
            between='ballast',
            soffit=(lambda s: [(-2.3, 0.35), (-2.17, 0.5), (-2.17, 1.02), (1.99, 1.02), (1.99, 0.5), (2.15, 0.35)])
            if b.lod == 0
            else None,
        )
    wide = lambda h: (LEFT + LEAN * (h - TOP), RIGHT + LEAN * (h - TOP))
    with b.part('side arches'):
        for row, s0, s1 in ((WEST, 7.3, 31.5), (EAST, 80.5, 165.6)):
            m.arcade(
                b,
                [(u, v, z((u + v) / 2) - CROWN - 0.98 * (v - u) / 2, z((u + v) / 2) - CROWN) for u, v in row],
                s0,
                s1,
                LEFT,
                RIGHT,
                top,
                STONE,
                lean=LEAN,
                n=(12, 7, 4),
            )
            for (_, u), (v, _) in zip(row, row[1:]):
                s = (u + v) / 2
                g = m.ground(s, 0, 2.5, 5) - 2.5
                h = z(s) - SPRING + 0.9
                e = 0.012
                q = [(k, u - e * (h - k), v + e * (h - k), -wide(z(s) - k)[0], wide(z(s) - k)[1]) for k in (g, h)]
                if h - g > 0.5:
                    m.shaft(b, q, STONE)
        m.dam(b, m.s0, 7.6, LEFT, RIGHT, top, STONE, (LEAN, LEAN))
        m.dam(b, 165.2, m.s1, LEFT, RIGHT, top, STONE, (LEAN, LEAN))
    with b.part('great piers'):
        for a, c, p, q in ((29.7, 34.1, 31.0, 34.2), (77.9, 82.3, 77.8, 81.0)):
            s = (a + c) / 2
            g = m.ground(s, 0, 4, 5) - 2.5
            h = z(s) - 5.2
            n = [(k, a - 0.02 * (h - k), c + 0.02 * (h - k), -wide(z(s) - k)[0], wide(z(s) - k)[1]) for k in (g, h)]
            m.shaft(b, n, STONE)
            m.shaft(
                b,
                [(k, p - 0.004 * (z(s) - k), q + 0.004 * (z(s) - k), -2.86, 2.62) for k in (g, z(s) - 0.02)],
                STONE,
                cap=False,
            )
            for o0, o1 in ((-2.86, -2.3), (2.15, 2.62)):
                m.bar(b, p, q, o0, o1, -0.02, 1.2, STONE)
    with b.part('main arch'):
        n = b.pick(10, 6, 4)
        xs = [21.6 * math.sin(math.pi / 2 * t / n) for t in range(-n, n + 1)]
        up = [(MID + x, Z - back(x)) for x in xs]
        low = []
        for x in xs:
            low.append((MID + x * 0.995, Z - belly(x * 0.995)))
        m.rib(b, up, low, lambda h: -wide(Z - h)[0], lambda h: wide(Z - h)[1], STONE)
        for k in (-1, 1):
            m.shaft(
                b,
                [
                    (Z - 21, *sorted((MID + k * 21.6, MID + k * 21.95)), -wide(21)[0], wide(21)[1]),
                    (Z - 12, *sorted((MID + k * 19.8, MID + k * 21.95)), -wide(12)[0], wide(12)[1]),
                    (Z - 8.7, *sorted((MID + k * 18.0, MID + k * 21.95)), -wide(8.7)[0], wide(8.7)[1]),
                ],
                STONE,
            )
    with b.part('little arches'):
        for k in (-1, 1):
            row = [(u, v) if k < 0 else (2 * MID - v, 2 * MID - u) for u, v in LITTLE][::-k]
            s0, s1 = (34.0, 47.4) if k < 0 else (2 * MID - 47.4, 78.0)
            m.arcade(
                b,
                [(u, v, z((u + v) / 2) - 1.6 - (v - u) / 2, z((u + v) / 2) - 1.6) for u, v in row],
                s0,
                s1,
                LEFT,
                RIGHT,
                top,
                STONE,
                lean=LEAN,
                n=(6, 4, 2),
            )
            for (_, u), (v, _) in zip(row, row[1:]):
                s = (u + v) / 2
                f = back(abs(s - MID) + (v - u) / 2) + 0.15
                m.shaft(
                    b,
                    [(Z - f, u, v, -wide(f)[0], wide(f)[1]), (Z - 3.0, u, v, -wide(3.0)[0], wide(3.0)[1])],
                    STONE,
                    cap=False,
                )
        crown(b, m, Z)
    if b.lod == 2:
        return
    with b.part('railing'):
        for o in (-2.18, 2.03):
            for u, v in ((0.5, 31.0), (34.2, 77.8), (81.0, m.s1 - 0.5)):
                m.rail(b, u, v, o, 1.05, 2.4)
    with b.part('masts'):
        for s in (32.9, 80.1, 128.0):
            m.mast(b, s, -2.7, 9.6 if s < 40 else 9.0, 0.0, wire=4.6, base=1.0 if s < 100 else -1.5)


def crown(b, m, Z):
    """The solid walls over the middle of the main arch, from its back up to the deck."""
    n = b.pick(8, 5, 2)
    xs = [-9.0 + 18.0 * i / n for i in range(n + 1)]
    for o, k in ((-LEFT, -1), (RIGHT, 1)):
        V = [m.line.P(MID + x, o, Z - back(x) - 0.1) for x in xs] + [
            m.line.P(MID + x, o, m.z(MID + x) - TOP) for x in xs
        ]
        f = []
        for i in range(n):
            f += [(i, i + 1, n + 2 + i), (i, n + 2 + i, n + 1 + i)]
        b.add(V, f if k > 0 else [t[::-1] for t in f], STONE, 12)
