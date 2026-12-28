"""Viaduc de Chillon, Veytaux (1966 – 1969): the motorway above the castle, two bridges side by side, each a box of prestressed concrete that is haunched over 22 pairs of walls.

Published (structurae.net/structures/chillon-viaduct, fr.wikipedia.org/wiki/Viaduc_de_Chillon): 2,150 m; spans of 92, 98 and 104 m; box 2.20 to 5.64 m deep; walls 0.80 m thick, piers of 3 to 45 m.
Measured: swissSURFACE3D: the decks' edges (13.9 m, the upper one up to 14.7 m) and how they lean in the bends; the walls: 5.0 m wide, 8.0 m from the one to the other, where 36 of the 44 pairs stand;
which pairs are closed by a web, and from which height; where the guard rails stand and how high they are.
Assumed: the places of the pairs the forest hides from the scan (three below, five above: after the published spans, a few metres either way); the web of the fourth one above is not drawn as nothing shows it.
From photos: the box as wide as the walls; its underside's curve; that the webs between the walls are cut out like a V.
Looked at, Wikimedia Commons: "Chillon-Castle-aerial-1" to "-3", "Chillon Viaduct", "Bridge Above Montreux", "Chillon from the lake", "Montreux-Autoroute A9 (1)" to "(6)".
Along each bridge: metres in the direction in which one drives on it, from where its line begins: the lower one from the tunnel of Glion down, the upper one up to it. Across: from the middle of its deck."""

import numpy as np
from kit.bridge import Bridge, PAINT

CONC, ASPHALT = 'concrete', ('road', PAINT)
BELOW = (
    47.6,
    142.5,
    246.6,
    350.8,
    448.4,
    540.5,
    632.5,
    724.2,
    816.2,
    913.8,
    1017.2,
    1115.7,
    1207.8,
    1300.2,
    1397.3,
    1495.5,
    1593.5,
    1691.5,
    1784.0,
    1876.0,
    1968.0,
    2060.2,
)
ABOVE = (
    76.7,
    168.7,
    260.6,
    352.6,
    444.6,
    542.6,
    646.6,
    749.5,
    848.2,
    939.9,
    1038.2,
    1142.2,
    1240.4,
    1332.2,
    1424.2,
    1516.2,
    1607.9,
    1699.5,
    1798.8,
    1902.8,
    2006.6,
    2104.5,
)
AXIS = 0
SEEN = (
    28.4,
    124.7,
    227.1,
    330.4,
    430.2,
    523.1,
    616.8,
    709.9,
    803.6,
    897.1,
    996.5,
    1100.8,
    1198.0,
    1288.5,
    1385.8,
    1487.8,
    1587.0,
    1688.0,
    1777.5,
    1872.2,
    1963.6,
    2055.3,
)  # the piers of the upper one, measured along the lower
SUPPORTS = tuple(p + e for p in BELOW + SEEN for e in (-4.0, 4.0))
# for each: its piers; the middle of its deck to the right of the survey's line; half its width; how its road leans (metres down for each to the right); its first and last support; the webs {pier: (where the V begins, where it ends: metres under the road)}; a plinth {pier: its top}
WAYS = (
    (
        BELOW,
        (
            (50, 0.9),
            (150, 1.15),
            (350, 1.3),
            (550, 1.15),
            (650, 1.0),
            (850, 1.15),
            (950, 1.05),
            (1050, 0.75),
            (1150, 0.65),
            (1550, 0.65),
            (1750, 0.75),
            (1950, 0.95),
            (2050, 0.75),
        ),
        ((0, 6.95),),
        (
            (0, 0.029),
            (250, 0.028),
            (350, -0.006),
            (450, -0.047),
            (550, -0.058),
            (850, -0.057),
            (950, -0.045),
            (1050, -0.002),
            (1150, 0.039),
            (1250, 0.048),
            (1450, 0.030),
            (2127, 0.018),
        ),
        3.0,
        2118.0,
        {913.8: (10.0, 19.8), 1017.2: (31.0, 41.4), 1115.7: (34.5, 45.5)},
        {},
    ),
    (
        ABOVE,
        (
            (50, 1.45),
            (250, 1.55),
            (350, 1.5),
            (550, 1.3),
            (850, 1.1),
            (950, 0.65),
            (1250, 0.55),
            (1350, 0.65),
            (1550, 1.0),
            (1850, 1.05),
            (1950, 1.2),
            (2050, 1.45),
        ),
        ((0, 7.4), (350, 7.1), (650, 6.95), (1900, 6.95), (2050, 7.25)),
        (
            (0, -0.020),
            (550, -0.021),
            (650, -0.024),
            (750, -0.039),
            (950, -0.045),
            (1050, -0.014),
            (1150, 0.032),
            (1250, 0.058),
            (1650, 0.056),
            (1750, 0.027),
            (1850, -0.013),
            (1950, -0.031),
            (2150, -0.027),
        ),
        14.0,
        2146.0,
        {939.9: (31.0, 39.2), 1240.4: (8.5, 18.5)},
        {2006.6: 19.4},
    ),
)

SIGN = 'signs over the lanes, not modelled'
IGNORE = [
    ([(-74.1, 884.5), (-74.5, 882.0), (-77.4, 882.4), (-77.1, 884.9)], 484.1, 488.6, SIGN),
    ([(-82.0, 847.3), (-82.4, 844.8), (-84.9, 845.2), (-84.5, 847.7)], 483.0, 487.5, SIGN),
    ([(-110.2, 784.6), (-110.8, 782.0), (-112.8, 782.4), (-112.2, 785.1)], 482.2, 483.8, SIGN),
    ([(118.9, -284.9), (119.7, -287.8), (116.9, -288.6), (116.1, -285.7)], 458.3, 463.4, SIGN),
    ([(105.2, -288.7), (106.0, -291.6), (103.0, -292.4), (102.2, -289.5)], 458.2, 463.4, SIGN),
    ([(137.1, -424.3), (137.6, -427.0), (135.2, -427.4), (134.7, -424.8)], 454.8, 456.5, SIGN),
    ([(196.2, -815.8), (196.2, -818.8), (193.5, -818.9), (193.4, -815.9)], 443.8, 446.9, SIGN),
    ([(197.4, -853.7), (197.4, -856.7), (194.3, -856.7), (194.3, -853.8)], 442.8, 445.8, SIGN),
    ([(-103.7, 119.6), (-101.9, 116.1), (-105.0, 114.5), (-106.8, 118.0)], 468.1, 474.0, SIGN),
    ([(-66.5, 1029.0), (-56.5, 1029.0), (-56.5, 1040.0), (-66.5, 1040.0)], 489.0, 497.0, SIGN),
    ([(-89.4, 925.7), (-108.8, 927.8), (-109.4, 922.3), (-90.0, 920.2)], 485.4, 492.6, SIGN),
    ([(-119.4, 698.0), (-138.2, 703.1), (-139.8, 697.3), (-120.9, 692.2)], 480.7, 487.9, SIGN),
    ([(-176.4, 505.9), (-179.7, 506.3), (-180.0, 503.0), (-176.8, 502.7)], 476.0, 483.7, SIGN),
    ([(-165.2, 408.7), (-183.6, 407.6), (-183.2, 401.2), (-164.8, 402.2)], 474.4, 481.6, SIGN),
    ([(-90.6, 126.9), (-107.5, 118.3), (-104.8, 113.0), (-87.9, 121.6)], 468.4, 475.6, SIGN),
]


def plain(line, tol):
    """The places where a road needs a cross-section: its height counts, a decimetre to the side does not."""
    p = line.p * np.array([0.3, 0.3, 1.0])

    def dp(i, j):
        if j <= i + 1:
            return []
        t = ((line.s[i + 1 : j] - line.s[i]) / (line.s[j] - line.s[i]))[:, None]
        e = np.linalg.norm(p[i + 1 : j] - (p[i] + (p[j] - p[i]) * t), axis=1)
        k = int(np.argmax(e))
        return dp(i, i + 1 + k) + [i + 1 + k] + dp(i + 1 + k, j) if e[k] > tol else []

    return [float(line.s[i]) for i in [0, *dp(0, len(p) - 1), len(p) - 1]]


def one(b, m, way, piers, middle, half, lean, first, last, webs, plinths):
    end = m.ends(way)[1]
    begin = m.ends(way)[0]
    of = lambda t: lambda s: float(np.interp(s, *zip(*t)))
    c, H, k = of(middle), of(half), of(lean)
    m = m.aside(c, 0, 0)
    z = m.z
    at = np.array(piers)
    mid = np.r_[-1e9, (at[1:] + at[:-1]) / 2, 1e9]
    h = lambda s, o: z(s) - k(s) * (o + c(s))  # (the survey's line has its height, the road leans about it)

    def deep(s):
        i = int(np.argmin(abs(at - s)))
        d = abs(s - at[i])
        far = (mid[i + 1] if s > at[i] else at[i] - (mid[i] - at[i])) - at[i]
        far = min(52.0, abs(far))
        return 2.2 + 3.44 * max(0.0, min(1.0, 1 - (d - 4.4) / (far - 4.4))) ** 2

    points, mats = m.top(b, (way,), ASPHALT)
    ss = [begin, *(s for s in plain(m.line, b.pick(0.03, 0.12, 1.0)) if begin + 1 < s < end - 1), end]
    T = 0.45
    if b.lod == 0:
        n = len(mats) // 2
        mats = (
            mats[: n + 1] + mats[n:]
        )  # (where the road begins to lean the other way its middle keeps to the survey's line)

    def section(s):
        p = [o for o, _ in points(s)]
        p = [(o, h(s, o)) for o in (p[: len(p) // 2] + [-c(s)] + p[len(p) // 2 :] if b.lod == 0 else p)]
        w = H(s)
        return [(-w, h(s, -w) - T), (w, h(s, w) - T), (w, h(s, w))] + p[::-1] + [(-w, h(s, -w))]

    with b.part('deck'):
        m.run(b, ss, section, [CONC, CONC, ASPHALT, *mats[::-1], ASPHALT, CONC], ends=CONC)
    cuts = {first, last}
    for i, p in enumerate(piers):
        cuts |= {p - 4.4, p + 4.4} if b.lod == 0 else {p}
        for lo, hi in ((mid[i], p - 4.4), (p + 4.4, mid[i + 1])):
            if abs(lo) > 1e8 or abs(hi) > 1e8:
                a = p - 4.4 if lo < -1e8 else p + 4.4
                e = first if lo < -1e8 else last
                cuts |= {a + (e - a) * f for f in b.pick((0.3, 0.62), (0.5, 0.85), ())}
            else:
                near, far = (hi, lo) if hi < p else (lo, hi)
                cuts |= {near + (far - near) * f for f in b.pick((0.3, 0.62, 1.0), (0.5, 1.0), (1.0,))}
    cuts = sorted(cuts)
    cuts = [s for i, s in enumerate(cuts) if first <= s <= last and (i == 0 or s - cuts[i - 1] > 0.02)]
    with b.part('box'):
        m.run(
            b,
            cuts,
            lambda s: [(-2.5, z(s) - 0.28), (-2.5, z(s) - deep(s)), (2.5, z(s) - deep(s)), (2.5, z(s) - 0.28)],
            CONC,
            closed=False,
            ends=False,
        )
    with b.part('piers'):
        for p in piers:
            for s, t in ((p - 4.0, 0.42), (p + 4.0, 0.42)) if b.lod < 2 else ((p, 1.2),):
                m.shaft(
                    b,
                    [(None, s - t, s + t, -2.5, 2.5), (z(s) - b.pick(5.5, 4.6, 4.6), s - t, s + t, -2.5, 2.5)],
                    CONC,
                    cap=False,
                )
            if b.lod == 2:
                continue
            low = m.ground(p, 0, 7, 0.6) - 2.0
            if p in webs:
                a, e = webs[p]
                q = z(p)
                m.rib(
                    b,
                    [(p - 3.6, q - a), (p, q - e), (p + 3.6, q - a)],
                    [(p - 3.6, low), (p, low), (p + 3.6, low)],
                    -0.25,
                    0.25,
                    CONC,
                    ends=False,
                )
            if p in plinths:
                m.shaft(
                    b, [(None, p - 4.5, p + 4.5, -2.6, 2.6), (z(p) - plinths[p], p - 4.5, p + 4.5, -2.6, 2.6)], CONC
                )
    if b.lod == 2:
        return
    with b.part('ends'):
        for s0, s1 in ((begin + 0.05, first + 0.8), (last - 0.8, end - 0.05)):
            s = (s0 + s1) / 2
            w = H(s) - 0.4
            m.shaft(
                b, [(None, s0, s1, -w, w), (min(h(u, o) for u in (s0, s1) for o in (-w, w)) - 0.2, s0, s1, -w, w)], CONC
            )
    with b.part('guard rails'):
        for e in (-1, 1):
            f = lambda s: e * (H(s) - 0.7)
            g = lambda s: h(s, f(s))
            w = 0.07
            m.run(
                b,
                ss if b.lod == 0 else [begin, *(s for s in plain(m.line, 0.2) if begin + 1 < s < end - 1), end],
                lambda s: [(f(s) - w, g(s) + 0.6), (f(s) + w, g(s) + 0.6), (f(s), g(s) + 1.1)],
                'steel',
                ends=False,
            )
            if b.lod:
                continue
            n = round((end - begin) / 12)
            for i in range(1, n):
                s = begin + (end - begin) * i / n
                if way == 0 and e < 0 and s > 2035:
                    continue  # (here the other deck reaches over this one's edge)
                j = np.searchsorted(ss, s)
                u, v = ss[j - 1], ss[j]
                t = (s - u) / (v - u)
                o = f(u) + (f(v) - f(u)) * t
                y = g(u) + (g(v) - g(u)) * t
                for side in (-1, 1):
                    q = [
                        m.line.P(s - side * 0.06, o + side * 0.0005, y - 0.03),
                        m.line.P(s + side * 0.06, o + side * 0.0005, y - 0.03),
                        m.line.P(s + side * 0.06, o + side * 0.0005, y + 0.64),
                        m.line.P(s - side * 0.06, o + side * 0.0005, y + 0.64),
                    ]
                    b.add(q, [(0, 1, 2), (0, 2, 3)], 'steel', 0)


def build(b):
    m = Bridge('viaduc-de-chillon', AXIS)
    one(b, m, 0, *WAYS[0])
    one(b, m.along(1), 1, *WAYS[1])
