"""Pont du Mont-Blanc, Genève (1862, wider since 1965): the wide road over the Rhône where the lake ends, twelve low spans, along both sides a flag that leans out over the water at every pier.

Published (fr.wikipedia.org/wiki/Pont_du_Mont-Blanc): 252 m; widened in 1965 to 26.8 m, two pavements of 3 m along the road; its flags.
Measured: swissSURFACE3D 2025: the deck's edges with their railings, which open out at both ends, the kerbs, lamps, the flags' poles from the railing to their tips, a pair of each every 21.2 m: twelve spans of that length are the published 252 m.
From photos: the girders' haunches, the piers' plinths with their height over the water, which side the flags hang to; how many girders there are is an estimate.
The survey has the deck some 17 cm higher than the scan; the model lies on the survey's lines, as all bridges do.
Looked at, Wikimedia Commons: "Genève - Rhône et Pont du Mont-Blanc (2026)", "Geneva (Switzerland) (54314604435)", "Hollande, 1204 Genève, Switzerland".
Along the bridge: metres from the northern bank; across: to the right, down the river."""

import numpy as np
from kit.bridge import Bridge, PAINT

STEEL, STONE, SLAB, ASPHALT = 'steel', 'granite', 'concrete', ('road', PAINT)
PIERS = tuple(23.9 + 21.21 * i for i in range(11))
SUPPORTS = PIERS
LEFT = (
    (2.4, 23.5),
    (5, 21.7),
    (7, 19.9),
    (9, 18.1),
    (11, 16.9),
    (13, 16.0),
    (15, 15.5),
    (19, 14.9),
    (26, 14.35),
    (50, 14.1),
    (74, 13.85),
    (100, 13.6),
    (200, 13.7),
    (252, 13.85),
    (259, 14.4),
    (261, 14.8),
)  # the deck's edges
RIGHT = (
    (-1.6, 19.4),
    (0, 18.0),
    (2, 16.9),
    (5, 15.4),
    (7, 14.5),
    (9, 13.9),
    (11, 13.1),
    (15, 12.9),
    (20, 12.75),
    (26, 12.95),
    (50, 13.15),
    (74, 13.35),
    (100, 13.65),
    (200, 13.5),
    (250, 13.55),
    (256, 14.1),
    (259, 15.3),
    (261, 15.5),
)
KERB_L = (
    (0, 18.6),
    (2.4, 18.4),
    (5, 16.8),
    (9, 13.3),
    (13, 11.4),
    (19, 10.6),
    (24, 10.3),
    (45, 9.7),
    (66, 9.4),
    (87, 9.0),
    (261, 8.95),
)  # between pavement and road
KERB_R = ((-1.6, 14.4), (2, 12.4), (7, 10.6), (14, 9.0), (26, 9.2), (60, 9.7), (90, 9.95), (261, 9.95))
PLINTH, GIRDERS = 372.75, (-8.0, -2.7, 2.7, 8.4)


def along(rows):
    x, y = zip(*rows)
    return lambda s: float(np.interp(s, x, y))


def build(b):
    m = Bridge('pont-du-mont-blanc')
    z = m.z
    left, right, kl, kr = map(along, (LEFT, RIGHT, KERB_L, KERB_R))
    knots = lambda *rows: (
        [s for r in rows for s, _ in r if b.lod == 0 or s < 20 or s > 245 or b.lod == 1 and s in (50, 100, 200)]
        if b.lod < 2
        else [9, 19, 252]
    )
    (r0, r1), (a0, a1), (c0, c1) = (m.ends(i) for i in range(3))
    k, _, j, l = m.ways[0]
    m.ways[0] = (k, 17.6, j, l)  # (from kerb to kerb; the survey says 8 m)
    with b.part('deck'):
        m.deck(
            b,
            kl,
            kr,
            0.7,
            SLAB,
            only=(0,),
            between=ASPHALT,
            s0=r0,
            s1=r1,
            more=knots(KERB_L, KERB_R),
            step=b.pick(None, None, 130),
        )
        m.deck(
            b,
            left,
            lambda s: -kl(s),
            0.5,
            SLAB,
            kerb=((0.12, 0.3), (0, 0)),
            only=(1,),
            between='paving',
            s0=a0,
            s1=a1,
            more=knots(LEFT, KERB_L),
            soffit=lambda s: [(-left(s), 0.5), (-kl(s), 0.95)],
        )
        m.deck(
            b,
            lambda s: -kr(s),
            right,
            0.5,
            SLAB,
            kerb=((0, 0), (0.12, 0.3)),
            only=(2,),
            between='paving',
            s0=c0,
            s1=c1,
            more=knots(RIGHT, KERB_R),
            soffit=lambda s: [(kr(s), 0.95), (right(s), 0.5)],
        )
    with b.part('girders'):
        shape = b.pick(
            ((0.9, 372.7), (2.2, 2.0), (4.2, 1.4), (6.6, 1.1)),
            ((0.9, 372.7), (3.0, 1.75), (6.6, 1.1)),
            ((1.0, 372.7), (6.6, 1.1)),
        )
        low = (
            [(4.0, z(4) - 1.0)]
            + [
                (p + e * d, t if t > 100 else z(p + e * d) - t)
                for p in PIERS
                for e, q in ((-1, shape[::-1]), (1, shape))
                for d, t in q
            ]
            + [(257.5, z(257.5) - 1.0)]
        )
        for o in b.pick(GIRDERS, (GIRDERS[0], GIRDERS[-1]), ()):
            m.rib(b, [(s, z(s) - 0.62) for s, _ in low], low, o - 0.28, o + 0.28, STEEL)
        if b.lod == 2:
            m.rib(b, [(s, z(s) - 0.62) for s, _ in low], low, GIRDERS[0], GIRDERS[-1], STEEL)
    with b.part('piers'):
        for p in PIERS:
            m.shaft(b, [(None, p - 1.75, p + 1.75, -9.6, 9.8), (PLINTH, p - 1.6, p + 1.6, -9.5, 9.7)], STONE)
    with b.part('ends'):
        m.shaft(b, [(None, r0 - 0.1, 4.2, -17.5, 9.5), (z(2) - 0.6, r0 - 0.1, 4.2, -17.5, 9.5)], STONE)
        m.shaft(b, [(None, 255.6, r1 - 0.05, -13.4, 13.3), (z(258) - 0.6, 255.6, r1 - 0.05, -13.4, 13.3)], STONE)
    if b.lod == 2:
        return
    with b.part('railings'):
        m.rail(b, a0 + 0.1, a1 - 0.2, lambda s: -left(s) + 0.15, 0.86, 2.65, STEEL, rows=(1.0, 0.55), base=0.0)
        m.rail(b, c0 + 0.1, c1 - 0.2, lambda s: right(s) - 0.15, 0.86, 2.65, STEEL, rows=(1.0, 0.55))
    with b.part('lamps'):
        for p in (2.7, *PIERS):
            for k, side, to in ((-1, lambda s: -kl(s) - 1.3, 1.75), (1, lambda s: kr(s) + 0.15, -1.9)):
                o = side(p)
                x, y, _ = m.line.P(p, o, 0)
                h = z(p)
                b.lathe(x, y, [(0.13, h - 0.3), (0.07, h + 10.7), (0, h + 10.72)], STEEL, b.pick(6, 12), 60)
                if b.lod == 0:
                    m.stick(b, (p, o, h + 10.6), (p, o + to, h + 11.3), 0.09, (0, 0, 1), 0.08, STEEL)
                    q = o + to
                    m.beam(
                        b,
                        (p, q - 0.1 * np.sign(to), h + 11.27),
                        (p, q + 0.55 * np.sign(to), h + 11.3),
                        0.28,
                        0.1,
                        'white-metal',
                    )
    with b.part('flags'):
        for i, p in enumerate(PIERS):
            for k, edge in ((-1, left), (1, right)):
                e = edge(p)
                h = z(p)
                at = lambda t: (p, k * (e + 0.35 + 4.8 * t), h - 1.0 + 7.2 * t)
                m.stick(b, at(0), at(1), b.pick(0.13, 0.18), (0, 0, -1), 0.12, 'white-metal', caps='q')
                if b.lod == 0:
                    m.beam(
                        b, (p, k * (e - 0.15), h - 0.3), (p, k * (e + 0.85), h - 0.3), 0.12, 0.12, STEEL
                    )  # (it is held by the deck's edge)
                o, u = at(1)[1:]
                v, w = at(0.6)[1:]
                c = [
                    (p + 0.1, o, u - 0.1),
                    (p + 0.55, o + 0.7 * k, u - 1.5),
                    (p + 0.35, o - 0.2 * k, u - 3.4),
                    (p + 0.1, v, w),
                ]
                P = [m.line.P(*q) for q in c]
                n = np.array([*m.line.way(p), 0.0]) * 0.03
                V = np.array([*P, *(np.array(q) + n for q in P)])
                mat = ('red', 'plaster', 'red')[i % 3]
                f = [
                    (0, 1, 2),
                    (0, 2, 3),
                    (4, 6, 5),
                    (4, 7, 6),
                    *(t for i in range(4) for u in [(i + 1) % 4] for t in ((i, i + 4, u + 4), (i, u + 4, u))),
                ]
                b.add(V, f if k < 0 else [q[::-1] for q in f], mat)
