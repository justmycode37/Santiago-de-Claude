"""Viaduc de la Jonction, Geneva (1940 – 1945): the railway La Praille – Cornavin and a footway high over the place where the Arve comes into the Rhône. Three great arches, over their feet rows of slim openings.

Measured: swissSURFACE3D 2025, from the side under the deck: the great arches' undersides and backs (circles; 56 and 64 m from pier to pier), all openings and columns beside the northern pier, the two piers' blocks in the
water, the northern abutment, the deck's edges, fences, masts, the signals' frame.
From photos: the openings' round tops, the southern arch, which vanishes in the slope, the deck's thickness. No published measures were found: Wikipedia has only its length of 236 m.
Looked at, Wikimedia Commons, search "Viaduc de la Jonction Genève".
Along the bridge: metres from the survey's southern end; across: to the right (up the Rhône)."""

import math
from kit.bridge import Bridge

STONE, LEFT, RIGHT = 'granite', 5.6, 2.35
PIERS = (24.6, 75.0, 131.25, 195.1)
SUPPORTS = (29.0, *PIERS[1:])  # in the south the arch itself goes into the slope
CROWN, FOOT, THICK = 3.3, 21.6, 1.0  # the arches' underside, metres under the rails; their thickness in the middle
OPEN = ((-14.9, -10.1), (-8.8, -3.75), (-2.45, 2.45), (3.75, 8.8), (10.1, 14.9))
MASTS = ((15.3, 6.9), (39.1, 7.1), (61.0, 7.7), (90.0, 6.9), (117.0, 6.8), (148.0, 6.9), (179.2, 8.25), (205.0, 8.2))


def circle(half, rise):
    return (half * half + rise * rise) / (2 * rise)


def build(b):
    m = Bridge('jonction-viaduc')
    z = m.z
    under = lambda s: z(s) - 1.05
    with b.part('deck'):
        m.deck(
            b,
            7.4,
            7.05,
            1.15,
            'concrete',
            kerb=(0.12, 0.25),
            between='ballast',
            soffit=(lambda s: [(-7.4, 0.55), (-7.1, 0.75), (-5.4, 1.15), (2.1, 1.15), (6.75, 0.85), (7.05, 0.65)])
            if b.lod < 2
            else None,
        )
    back = {}
    with b.part('great arches'):
        for p, q in zip(PIERS, PIERS[1:]):
            c, h = (p + q) / 2, (q - p) / 2
            r, R = circle(h - 3.65, FOOT - CROWN), circle(h, 20.7 - CROWN + THICK)
            n = b.pick(11, 6, 4)
            back[p, q] = lambda s, c=c, R=R: CROWN - THICK + R - math.sqrt(max(0.0, R * R - (s - c) ** 2))
            f, g = math.asin((h - 3.65) / r), math.asin(h / R)
            ts = [t / n for t in range(-n, n + 1)]
            up = [
                (c + R * math.sin(g * t), z(c + R * math.sin(g * t)) - (CROWN - THICK + R - R * math.cos(g * t)))
                for t in ts
            ]
            low = [
                (c + r * math.sin(f * t), z(c + r * math.sin(f * t)) - (CROWN + r - r * math.cos(f * t))) for t in ts
            ]
            m.rib(b, up, low, -LEFT - 0.06, RIGHT + 0.06, STONE)
    with b.part('walls'):
        for p, q in zip(PIERS, PIERS[1:]):  # between the openings, down to the arch's back
            e = back[p, q]
            u, v = p + 14.8, q - 14.8
            xs = m.stations(b, u, v, b.pick(4.0, 8.0, None), [(p + q) / 2])
            m.rib(b, [(s, under(s)) for s in xs], [(s, z(s) - e(s) - 0.15) for s in xs], -LEFT, RIGHT, STONE)
        m.dam(b, m.s0 + 0.08, PIERS[0] - 8.8, LEFT, RIGHT, under, STONE)
        m.dam(b, PIERS[-1] + 8.8, m.s1 - 0.08, LEFT, RIGHT, under, STONE)
    with b.part('openings'):
        for i, p in enumerate(PIERS):
            row = OPEN[1:] if i == 0 else OPEN[:4] if i == 3 else OPEN
            s0, s1 = p + row[0][0] - (0.0 if i else 0.02), p + row[-1][1] + (0.02 if i == 3 else 0.0)
            m.arcade(
                b,
                [
                    (p + u, p + v, z(p + (u + v) / 2) - 2.9 - 0.99 * (v - u) / 2, z(p + (u + v) / 2) - 2.9)
                    for u, v in row
                ],
                s0,
                s1,
                LEFT,
                RIGHT,
                under,
                STONE,
                n=(10, 6, 2),
                ends=True,
            )
            for (_, u), (v, _) in zip(row, row[1:]):
                mid = p + (u + v) / 2
                k = (PIERS[i - 1], p) if u < 0 else (p, PIERS[i + 1]) if i < 3 else None
                k = None if k not in back else k
                foot = z(mid) - back[k](p + (v if u < 0 else u)) - 0.3 if k else None
                m.shaft(
                    b,
                    [(foot, p + u, p + v, -LEFT, RIGHT), (z(mid) - 5.2, p + u, p + v, -LEFT, RIGHT)],
                    STONE,
                    cap=False,
                )
    with b.part('piers'):
        for p in PIERS[1:]:
            g = min(m.ground(p, -1.6, 6.6, 9.4) - 2.5, z(p) - 25)
            m.shaft(
                b,
                [
                    (g, p - 3.4, p + 3.4, -6.1, 2.85),
                    (z(p) - 21.7, p - 3.4, p + 3.4, -6.1, 2.85),
                    (z(p) - 20.7, p - 0.3, p + 0.3, -5.9, 2.65),
                ],
                STONE,
            )
        p = PIERS[-1]
        m.rib(
            b, [(p, z(p) - 20.7), (p + 9.2, z(p) - 15.4)], [(p, z(p) - 24), (p + 9.2, z(p) - 19)], -LEFT, RIGHT, STONE
        )
        p = PIERS[0]
        m.shaft(b, [(None, p - 3.0, p + 4.0, -LEFT, RIGHT), (z(p) - 18.5, p - 1.0, p + 1.0, -LEFT, RIGHT)], STONE)
    if b.lod == 2:
        return
    with b.part('railing'):
        for o, h, rows in ((-7.25, 1.15, (1.0, 0.55)), (3.05, 1.9, (1.0, 0.55, 0.1)), (6.93, 1.85, (1.0, 0.25))):
            m.rail(b, 9.0, 227.0, o, h, 2.5, rows=rows)
    with b.part('masts'):
        for s, h in MASTS:
            for o, to in ((3.1, 0.0), (-6.75, -3.8)):
                m.mast(b, s, o, h, to, wire=5.2)
        for o in (3.1, -6.8):
            m.beam(b, (134.0, o, z(134) - 0.4), (134.0, o, z(134) + 9.9), 0.3, 0.3, 'steel')
        for s0, s1, h0, h1 in ((132.5, 135.4, 8.3, 8.45), (133.35, 134.6, 9.55, 9.9)):
            m.bar(b, s0, s1, -6.9, 3.1, h0, h1, 'steel')
