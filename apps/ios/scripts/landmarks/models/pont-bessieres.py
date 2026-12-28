"""Pont Bessières, Lausanne (Charles Schultz, Alphonse Vautier, architect Eugène Jost, 1908 – 1910): ribs of steel between two piers of stone, four obelisks, an arch of stone at the Cité's end; since 2008 the metro m2 runs through both piers.

Published (de.wikipedia.org/wiki/Pont_Bessières): opened in 1910, 120 m long, 23 m high, obelisks of 11 m.
Measured: swissSURFACE3D: the deck's edges, kerbs and railings, the obelisks at every height, the faces of both piers (that of the northern one leans), the ground and the far wall under the stone arch, the land.
From photos: the ribs. "Cathedrale Lausanne Bessieres" was set to the obelisks' measured places (to 5 pixels): their lower edge, how thick they are, and where the posts stand (every 4.3 m, on both sides of the middle). The number of the
ribs, the metro's trough and its pier, the stone arch's crown, the obelisks' blocks and balls, too.
Looked at, Wikimedia Commons: "Cathedrale Lausanne Bessieres", "Detail Bessieres", "Lausanne pont Bessières M2".
Along the bridge: metres from the survey's first end (Rue Caroline) towards the Cité; across: to the right of the road's middle."""

import numpy as np
from kit.bridge import Bridge, PAINT

CONC, STONE, SMOOTH, IRON = 'concrete', 'rubble', 'limestone', 'steel'
LEFT, RIGHT = 7.95, 8.3
SE, NW = (7.3, 11.3), (91.9, 96.4)  # the piers under the road
MID, HALF, CROWN, RISE = 51.55, 39.5, 1.3, 7.0  # the ribs' lower edge: a parabola from pier to pier
RIBS = (-6.7, -2.3, 2.4, 6.9)
POST = 4.3
OBELISKS = ((9.25, -7.9), (9.3, 8.35), (93.65, -7.7), (93.6, 8.6))
METRO = (-4.5, 4.9)
ARCH = (96.6, 110.2, 8.3, 2.3)  # the stone one: from – to, its springing and its crown under the road
SUPPORTS = (9.3, 59.0, 91.5)
IGNORE = [
    (
        [(24.9, -47.0), (16.8, -38.4), (35.3, -21.2), (43.3, -29.9)],
        505.3,
        507.6,
        'the light roof round the foot of the southern pier (blue in the aerial picture), not a part of the bridge',
    )
]


def build(b):
    m = Bridge('pont-bessieres')
    z = m.z
    line = m.line
    under = lambda s: z(s) - 0.9
    Z = z(MID)
    near = b.lod == 0
    low = lambda s: Z - CROWN - RISE * ((s - MID) / HALF) ** 2
    high = lambda s: min(low(s) + 0.9 + 0.1 * abs(s - MID) / HALF, under(s) - 0.3)
    track = lambda s: float(np.interp(s, *TR))
    TR = np.array(sorted((float(line.to(x, y)[0][0]), h) for x, y, h in m.ways[1][3].p)).T
    end = m.ends(0)
    with b.part('deck'):
        m.deck(
            b,
            LEFT,
            RIGHT,
            0.95,
            CONC,
            kerb=((0.22, 3.45), (0.22, 3.75)),
            only=(0,),
            between=('road', PAINT),
            edge='paving',
            s0=end[0],
            s1=end[1],
            more=(20, 48, 63, 85),
            soffit=lambda s: [(-LEFT, 0.55), (-LEFT + 0.5, 0.95), (RIGHT - 0.5, 0.95), (RIGHT, 0.55)],
        )
        for o0, o1 in ((-LEFT - 0.02, -LEFT + 0.25), (RIGHT - 0.25, RIGHT + 0.02)):
            m.bar(b, end[0] + 0.02, end[1] - 0.02, o0, o1, 0.1, 0.55, CONC, more=(20, 48, 63, 85))
    with b.part('ribs'):
        n = b.pick(28, 14, 8)
        ss = [SE[1] - 0.5 + (NW[0] - 1.6 - SE[1] + 0.5) * i / n for i in range(n + 1)]
        w = 0.28 if b.lod < 2 else 0.4
        for o in RIBS if b.lod < 2 else (RIBS[0], RIBS[-1]):
            m.rib(b, [(s, high(s)) for s in ss], [(s, low(s)) for s in ss], o - w, o + w, IRON)
            m.bar(b, SE[1] - 0.1, NW[0] + 0.1, o - 0.2, o + 0.2, -1.3, -0.85, IRON)
            if b.lod == 2:
                continue
            for e in (-1, 1):
                posts = [MID + e * POST * (i + 0.5) for i in range(9)]
                for i, s in enumerate(posts):
                    if under(s) - 0.4 - high(s) < 0.35:
                        continue
                    m.beam(b, (s, o, high(s) - 0.05), (s, o, under(s) - 0.35), 0.3, 0.3, IRON, caps=False)
                    if near and i and under(posts[i - 1]) - high(posts[i - 1]) > 0.2:
                        m.beam(
                            b,
                            (posts[i - 1], o, high(posts[i - 1]) - 0.05),
                            (s, o, under(s) - 0.4),
                            0.2,
                            0.2,
                            IRON,
                            caps=False,
                        )
        if near:
            for i in range(18):
                s = MID + POST * (i - 8.5)
                m.bar(b, s - 0.12, s + 0.12, RIBS[0] - 1.0, RIBS[-1] + 1.0, -1.15, -0.88, IRON)
            for e in (-1, 1):
                for i in (4, 6, 8):
                    s = MID + e * POST * (i + 0.5)
                    for o, p in zip(RIBS, RIBS[1:]):
                        m.beam(b, (s, o, low(s) + 0.45), (s, p, low(s) + 0.45), 0.25, 0.25, IRON, caps=False)
    with b.part('piers'):
        s0, s1 = SE
        y = z(s0)
        m.shaft(b, [(y - 9.5, s0, s1 - 0.3, -8.1, 8.6), (under(s0) + 0.06, s0, s1 - 0.4, -8.1, 8.6)], STONE)
        m.shaft(b, [(None, 4.0, 13.6, -8.6, 9.0), (y - 9.5, s0 - 0.4, 12.0, -8.2, 8.7)], STONE)
        s0, s1 = NW
        y = z(s0)
        f = lambda d: s0 - 0.262 * (d - 0.8)  # (its face leans)
        m.shaft(b, [(y - 24.5, f(24.5), s1 - 0.2, -7.3, 7.6), (under(s0) + 0.06, f(0.9), s1 - 0.2, -7.3, 7.6)], STONE)
        m.shaft(b, [(y - 24.5, 89.0, 96.0, -9.3, -6.8), (y - 9.3, 90.9, 95.6, -8.5, -6.8)], STONE)
        m.shaft(b, [(y - 9.35, 91.8, 95.3, -8.2, -6.8), (under(s0) + 0.05, 92.0, 95.3, -8.2, -6.8)], STONE)
        m.shaft(b, [(y - 24.5, 86.8, 96.0, 5.2, 10.2), (y - 9.7, 87.7, 95.6, 5.2, 9.7)], STONE)
        m.shaft(b, [(y - 9.75, 91.8, 95.3, 6.6, 8.8), (under(s0) + 0.05, 92.2, 95.3, 6.6, 8.8)], STONE)
        m.dam(b, end[0] + 0.05, 3.2, LEFT - 0.1, RIGHT - 0.1, lambda s: under(s) + 0.08, CONC)
        a, c, spring, crown = ARCH
        m.arcade(
            b,
            [(a, c, z(103) - spring, z(103) - crown)],
            95.6,
            end[1] - 0.05,
            LEFT - 0.25,
            RIGHT - 0.4,
            lambda s: under(s) + 0.2,
            STONE,
            n=(18, 10, 5),
            shape='ellipse',
            ends=True,
        )
        m.dam(b, c - 0.02, end[1] - 0.1, LEFT - 0.27, RIGHT - 0.42, lambda s: z(103) - spring + 0.05, STONE)
        m.dam(b, 95.65, a + 0.02, LEFT - 0.27, RIGHT - 0.42, lambda s: z(103) - spring + 0.05, STONE)
    with b.part('metro'):
        o0, o1 = METRO
        s0, s1 = min(m.ends(1)[0], m.ends(2)[0]), max(m.ends(1)[1], m.ends(2)[1])
        m.deck(
            b,
            -o0,
            o1,
            1.0,
            CONC,
            only=(1, 2),
            between=CONC,
            s0=s0,
            s1=s1,
            soffit=lambda s: [
                (o0, z(s) - track(s) + 0.5),
                (o0 + 1.0, z(s) - track(s) + 1.0),
                (o1 - 1.0, z(s) - track(s) + 1.0),
                (o1, z(s) - track(s) + 0.5),
            ],
        )
        for u, v in ((o0 - 0.02, o0 + 0.28), (o1 - 0.28, o1 + 0.02)):
            m.bar(b, 12.0, 89.4, u, v, -0.45, 0.95, CONC, z=track)
        if b.lod < 2:
            m.bar(b, 12.0, 89.4, 0.12, 0.36, -0.5, 0.45, CONC, z=track)
        m.pier(b, 59.0, track(59.0) - 0.95, 1.1, 5.0, CONC, lean=(0.0, 0.0), o=0.2)
        for s, e, g in (
            (12.75, 1, 0.0),
            (88.0, -1, 0.262),
        ):  # where it goes through the piers: dark, a hand's breadth before the stone
            h0, h1 = track(s) - 0.02, track(s) + 4.6
            f = lambda h: (SE_FACE(h, z(7.3)) if e > 0 else NW[0] - 0.262 * (z(NW[0]) - h - 0.8)) + e * 0.05
            r = [line.P(f(h), o, h) for o, h in ((o0 + 0.3, h0), (o1 - 0.3, h0), (o1 - 0.3, h1), (o0 + 0.3, h1))]
            b.face(r if e < 0 else r[::-1], 'dark')
    with b.part('obelisks'):
        for s, o in OBELISKS:
            y = z(s)
            k = 1 if o > 0 else -1
            box = lambda h0, h1, a0, a1, mat=SMOOTH, c=0.0: m.shaft(
                b,
                [(y + h0, s - a0, s + a0, o + c - a0, o + c + a0), (y + h1, s - a1, s + a1, o + c - a1, o + c + a1)],
                mat,
                bottom=True,
            )
            box(-0.62, -0.04, 1.45, 1.55)
            box(-0.07, 1.95, 1.05, 1.0)
            box(1.93, 2.95, 0.82, 0.8)
            box(2.93, 4.9, 0.95, 0.85)
            box(4.88, 5.6, 0.95, 0.95)
            box(5.58, 10.6, 0.72, 0.56)
            box(10.58, 11.2, 0.6, 0.52)
            if b.lod < 2:
                m.shaft(
                    b,
                    [(y - 0.12, s - 2.0, s + 2.0, o - 0.62, o + 0.62), (y + 1.3, s - 2.0, s + 2.0, o - 0.57, o + 0.57)],
                    SMOOTH,
                )
            if near:
                for u in (-0.75, 0.75):
                    for v in (-0.75, 0.75):
                        x, w, _ = line.P(s + u, o + v, 0)
                        b.ball(x, w, y + 2.35, 0.3, SMOOTH, 8)
                for u in (-0.65, 0.65):
                    m.shaft(
                        b,
                        [
                            (y - 3.0, s + u - 0.3, s + u + 0.3, *sorted((o - k * 0.3, o + k * 0.35))),
                            (y - 0.6, s + u - 0.3, s + u + 0.3, *sorted((o - k * 0.3, o + k * 1.2))),
                        ],
                        SMOOTH,
                        bottom=True,
                    )
    if b.lod == 2:
        return
    with b.part('railings'):
        for e, w in ((-1, LEFT), (1, RIGHT)):
            for s0, s1 in ((11.4, 91.5), (95.8, end[1] - 0.6), (end[0] + 3.2, 7.1)):
                f = lambda h: e * (w - 0.12 - 0.3 * h)  # (it leans inwards)
                ss = m.stations(b, s0, s1, more=(20, 48, 63, 85))
                r = lambda s: [
                    (f(0.5) + 0.03, z(s) + 0.5),
                    (f(1.45) + 0.03, z(s) + 1.45),
                    (f(1.45) - 0.03, z(s) + 1.45),
                    (f(0.5) - 0.03, z(s) + 0.5),
                ]
                m.run(b, ss, (lambda s: r(s)) if e > 0 else (lambda s: r(s)), IRON)
                m.rail(b, s0, s1, f(1.9), 2.0, 99, IRON, rows=(1.0, 0.86), w=0.08)
                if near:
                    n = max(1, round((s1 - s0) / 3.2))
                    for i in range(n + 1):
                        s = s0 + (s1 - s0) * i / n
                        m.stick(
                            b,
                            (s, f(0.0) + e * 0.12, z(s) - 0.2),
                            (s, f(1.9) + e * 0.04, z(s) + 2.0),
                            0.1,
                            (0, e, 0),
                            0.1,
                            IRON,
                            caps='q',
                        )


def SE_FACE(h, top):
    """Where the front of the southern pier stands at a height."""
    d = top - h
    return 12.0 + (d - 9.5) * 1.6 / 14.0
