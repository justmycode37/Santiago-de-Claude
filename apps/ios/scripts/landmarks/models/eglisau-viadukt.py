"""Rheinviadukt Eglisau (Schweizerische Nordostbahn, 1895 – 1897): arches of limestone and over the Rhine a truss of iron.

Published: 457 m long, 50 m over the Rhine, the truss 90 m long with posts and double diagonals, twelve arches on the right bank and nine on the left one, 15 m each (de.wikipedia.org/wiki/Eisenbahnbrücke_Eglisau).
Measured: swissSURFACE3D 2024, every pier, the broad ones with their pilasters, the arches (half circles, 1.45 m under the rails; the last two on the right bank are narrower: 11.7 and 11 m), the truss's posts
every 4.5 m, its diagonals over two fields each, its lower edge 7.7 m under the rails, the seats on the river piers, masts. The twelfth arch on the right bank is buried in the dam and left out.
Along the viaduct: metres from the survey's southern end (Bülach); across: to the right, which is upstream."""

from kit.bridge import Bridge

SUPPORTS = (
    22.75,
    40.15,
    59.0,
    77.45,
    95.1,
    113.8,
    132.3,
    149.95,
    168.6,
    260.6,
    279.25,
    296.7,
    315.3,
    333.7,
    351.15,
    369.4,
    388.15,
    405.4,
    424.0,
    439.05,
)
STONE, IRON, HALF, TOP, CROWN = 'rubble', 'steel', 2.52, 0.8, 1.45
SOUTH = (
    (6.3, 21.35),
    (24.15, 38.8),
    (41.5, 56.65),
    (61.35, 76.2),
    (78.7, 93.8),
    (96.4, 111.45),
    (116.15, 131.05),
    (133.55, 148.7),
    (151.2, 166.1),
)
NORTH = (
    (262.9, 278.05),
    (280.45, 295.55),
    (297.85, 312.95),
    (317.65, 332.5),
    (334.9, 350.05),
    (352.25, 367.05),
    (371.75, 386.95),
    (389.35, 404.15),
    (406.65, 421.7),
    (426.3, 437.9),
    (440.2, 451.2),
)
BROAD = {
    59.0: (57.5, 60.2),
    113.8: (112.4, 115.6),
    315.3: (313.8, 316.8),
    369.4: (368.0, 371.0),
    424.0: (422.4, 425.6),
}  # the pilasters of the broad piers
MASTS = (
    (22.9, -3.0, 10.0),
    (40.0, -3.1, 8.1),
    (58.8, -3.55, 10.0),
    (77.7, -3.1, 8.05),
    (95.0, -2.95, 10.0),
    (113.8, -3.8, 8.15),
    (132.4, -3.1, 10.25),
    (150.3, -3.25, 8.25),
    (168.1, -4.5, 10.25),
    (214.8, -3.2, 10.1),
    (261.2, -4.4, 10.0),
    (315.2, -3.45, 9.9),
    (351.2, -3.2, 10.1),
    (385.7, -3.2, 10.0),
    (421.7, -3.3, 10.0),
    (426.7, -2.6, 10.9),
    (454.8, -3.0, 7.15),
)  # along, across, how high
A, FIELD = 169.8, 4.5  # the truss: its southern end, one field
OFF = (
    (0, -0.21),
    (100, -0.18),
    (150, -0.1),
    (175, 0.0),
    (440, 0.03),
)  # where the bridge's own middle lies beside the survey's line
UP, LOW, W = 0.35, 7.4, 2.8  # its chords under the rails, half the distance between its walls


def off(s):
    return next((u + (v - u) * (s - p) / (q - p) for (p, u), (q, v) in zip(OFF, OFF[1:]) if s < q), OFF[-1][1])


def build(b):
    m = Bridge('eglisau-viadukt').aside(off)
    z = m.z
    top = lambda s: z(s) - TOP
    with b.part('deck'):
        for s0, s1 in ((m.s0, A - 0.2), (A + 90.2, m.s1)):
            m.deck(
                b,
                2.8,
                2.8,
                0.85,
                'concrete',
                s0=s0,
                s1=s1,
                kerb=(0.0, 0.25),
                between='ballast',
                soffit=(lambda s: [(-2.8, 0.35), (-2.54, 0.5), (-2.54, 0.85), (2.54, 0.85), (2.54, 0.5), (2.8, 0.35)])
                if b.lod == 0
                else None,
            )
        m.deck(b, 3.1, 3.1, 0.3, IRON, s0=A - 0.26, s1=A + 90.26, kerb=(0.0, 0.7), between='ballast')
    half = lambda d: HALF + 0.012 * min(d, 8) + 0.02 * max(0, d - 8)  # metres under the rails -> half a pier's breadth
    for part, row in (('south', SOUTH), ('north', NORTH)):
        s0, s1 = (row[0][0] - 0.3, 166.1 + 1.6) if part == 'south' else (262.9 - 1.6, row[-1][1] + 0.3)
        with b.part(part):
            m.arcade(
                b,
                [(u, v, z((u + v) / 2) - CROWN - 0.99 * (v - u) / 2, z((u + v) / 2) - CROWN) for u, v in row],
                s0,
                s1,
                HALF,
                HALF,
                top,
                STONE,
                lean=0.012,
                n=(10, 6, 2),
            )
        with b.part('piers'):
            for (p, u), (v, q) in zip(row, row[1:]):
                s = (u + v) / 2
                g = m.ground(s, 0, v - u + 1, 6) - 2.5
                h = z(s) - CROWN - 0.99 * min(u - p, q - v) / 2 + 0.1
                e = 0.027
                m.shaft(
                    b, [(k, u - e * (h - k), v + e * (h - k), -half(z(s) - k), half(z(s) - k)) for k in (g, h)], STONE
                )
                w = next((w for c, w in BROAD.items() if u < c < v), None) if b.lod < 2 else None
                if w:
                    r = lambda d: 3.0 + 0.026 * d
                    m.shaft(
                        b,
                        [
                            (k, w[0] - 0.02 * (z(s) - k), w[1] + 0.02 * (z(s) - k), -r(z(s) - k), r(z(s) - k))
                            for k in (g, z(s) - 0.3)
                        ],
                        STONE,
                    )
    with b.part('ends'):
        m.dam(b, m.s0 + 0.05, SOUTH[0][0], HALF, HALF, top, STONE)
        m.dam(b, NORTH[-1][1], m.s1 - 0.05, HALF, HALF, top, STONE)
    with b.part('river piers'):
        for back, seat, d, k in ((166.1, 171.05, 8.4, 1), (262.9, 257.95, 9.5, -1)):
            s = (back + seat) / 2
            t = z(s) - d
            g = m.ground(s, 0, 6, 10) - 2.5
            f = lambda h: 3.75 + 0.035 * (t - h)
            m.shaft(
                b,
                [(h, *sorted((back - k * 0.027 * (t - h), seat + k * 0.027 * (t - h))), -f(h), f(h)) for h in (g, t)],
                STONE,
            )
            m.shaft(
                b,
                [
                    (t - 0.7, *sorted((back - k * 0.1, seat + k * 0.35)), -4.1, 4.1),
                    (t - 0.1, *sorted((back - k * 0.1, seat + k * 0.35)), -4.1, 4.1),
                ],
                STONE,
                bottom=True,
            )
            m.shaft(
                b,
                [
                    (t - 0.2, *sorted((back, A - 0.35 if k > 0 else A + 90.35)), -3.45, 3.45),
                    (z(s) - 0.03, *sorted((back, A - 0.35 if k > 0 else A + 90.35)), -3.3, 3.3),
                ],
                STONE,
            )
            for o0, o1 in ((-3.3, -2.83), (2.83, 3.3)):
                m.bar(b, *sorted((back, A - 0.35 if k > 0 else A + 90.35)), o0, o1, -0.05, 1.05, STONE)
    truss(b, m)
    if b.lod == 2:
        return
    with b.part('railing'):
        for o in (-2.62, 2.62):
            for u, v in ((0.5, 166.1), (262.9, m.s1 - 0.5)):
                m.rail(b, u, v, o, 1.05, 3.0)
        for o in (-3.0, 3.0):
            m.rail(b, A, A + 90, o, 1.1, 2.25)
    with b.part('masts'):
        for s, o, h in MASTS:
            m.mast(b, s, o, h, 0.0, base=-2.6 if s < 450 else -1)


def truss(b, m):
    z = m.z
    ss = [A + FIELD * i for i in range(21)]
    up, low = (lambda s: z(s) - UP), (lambda s: z(s) - LOW)
    with b.part('truss'):
        for e in (-1, 1):
            o0, o1 = e * W - 0.28, e * W + 0.28
            for f in (up, low):
                m.rib(
                    b,
                    [(s, f(s) + 0.22) for s in (ss[0] - 0.3, ss[-1] + 0.3)],
                    [(s, f(s) - 0.28) for s in (ss[0] - 0.3, ss[-1] + 0.3)],
                    o0,
                    o1,
                    IRON,
                )
            if b.lod == 2:
                for i in range(0, 20, 4):
                    m.stick(
                        b,
                        (ss[i], e * W, up(ss[i]) if i < 10 else low(ss[i])),
                        (
                            ss[i + 4 if i < 16 else 20],
                            e * W,
                            low(ss[min(20, i + 4)]) if i < 10 else up(ss[min(20, i + 4)]),
                        ),
                        0.7,
                        (0, e, 0),
                        0.4,
                        IRON,
                    )
                continue
            for s in ss:
                m.beam(b, (s, e * W, low(s)), (s, e * W, up(s)), 0.42, 0.26, IRON, caps=False)
            for i in range(19):  # down towards the middle, two fields each; in the middle both ways
                if i < 11:
                    m.beam(
                        b,
                        (ss[i], e * W, up(ss[i])),
                        (ss[min(i + 2, 20)], e * W, low(ss[i + 2])),
                        0.34,
                        0.2,
                        IRON,
                        caps=False,
                    )
                if i > 7:
                    m.beam(
                        b, (ss[i], e * W, low(ss[i])), (ss[i + 2], e * W, up(ss[i + 2])), 0.34, 0.2, IRON, caps=False
                    )
            for u, v in ((0, 1), (20, 19)):
                m.beam(
                    b,
                    (ss[u], e * W, (up(ss[u]) + low(ss[u])) / 2),
                    (ss[v], e * W, low(ss[v])),
                    0.34,
                    0.2,
                    IRON,
                    caps=False,
                )
        if b.lod == 2:
            return
        for i, s in enumerate(ss):
            m.beam(b, (s, -W, low(s)), (s, W, low(s)), 0.28, 0.34, IRON, caps=False)
            m.beam(b, (s, -W, up(s) - 0.1), (s, W, up(s) - 0.1), 0.3, 0.5, IRON, caps=False)
            if b.lod == 0:
                for e in (-1, 1):
                    m.beam(b, (s, -e * W, low(s)), (s, e * W, up(s) - 0.3), 0.18, 0.18, IRON, caps=False)
                if i:
                    m.beam(
                        b,
                        (ss[i - 1], -W if i % 2 else W, low(ss[i - 1])),
                        (s, W if i % 2 else -W, low(s)),
                        0.2,
                        0.16,
                        IRON,
                        caps=False,
                    )
