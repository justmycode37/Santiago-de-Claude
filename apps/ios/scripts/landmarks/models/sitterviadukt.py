"""Sitterviadukt der Südostbahn, St. Gallen – Herisau (1908 – 1910), 99 m over the Sitter: stone arches and between them a truss of steel.

Published, drawing of the bridge as built (Wikimedia Commons "Sitterviadukt realisiertes Projekt"): the truss 120 m between its supports, its lower chord a parabola; arches of 25 m on both sides
and smaller ones at the southern end; the slope of 16 ‰.
Measured: swissSURFACE3D, dense enough that every member can be told: the truss's posts (fourteen fields) and its crossing diagonals, both chords, the walk inside, the piers at every height with
their ledges, every arch, the masts, the railings. How thick the members are: from the points across them, to 5 cm.
Along the bridge: metres from the survey's end at Haggen; across: to the right of the track's middle."""

import math
from kit.bridge import Bridge

STONE, IRON = 'rubble', 'steel'
SMALL = ((16.9, 28.2), (31.0, 42.3), (45.0, 56.4), (59.2, 71.0))
LEFT = ((75.3, 99.5), (104.5, 128.4))
RIGHT = ((256.6, 281.3), (285.8, 310.3), (314.7, 339.5), (343.8, 368.2))
SUPPORTS = (43.7, 57.8, 73.2, 101.9, 133.8, 250.7, 283.55, 312.5, 341.6)
A, E = 132.0, 252.2  # the truss's ends
POSTS = (132.4, 140.1, 148.2, 156.8, 165.3, 174.1, 183.2, 192.4, 201.7, 210.5, 219.2, 228.3, 236.9, 244.9, 251.8)
W = 2.5  # its two planes, from the middle


def low(s):
    x = s - 192.2
    return 673.25 + 0.00238 * x * x - 0.0075 * x


def upp(z, s):
    return z(s) - 1.75


def build(b):
    m = Bridge('sitterviadukt')
    z = m.z
    with b.part('deck'):
        for s0, s1, w, side in ((m.s0, A, 2.68, 0), (E, m.s1, 2.62, 0)):
            m.deck(
                b,
                w,
                w,
                0.95,
                STONE,
                s0=s0,
                s1=s1,
                kerb=(0, 0),
                between='ballast',
                soffit=(lambda s, w=w: [(-w, 0.35), (-2.4, 0.5), (-2.4, 1.0), (2.4, 1.0), (2.4, 0.5), (w, 0.35)])
                if b.lod == 0
                else None,
            )
        m.deck(
            b,
            3.02,
            3.02,
            1.35,
            IRON,
            s0=A - 0.06,
            s1=E + 0.06,
            kerb=(-0.72, 0.52),
            between='ballast',
            soffit=(lambda s: [(-3.02, 0.85), (-2.2, 1.0), (2.2, 1.0), (3.02, 0.85)]) if b.lod < 2 else None,
        )
    with b.part('arches'):
        n = (14, 8, 4)
        top = lambda s: z(s) - 0.95
        for row, s0, s1, d, r in (
            (SMALL, 13.0, 71.4, 1.95, 5.7),
            (LEFT, 71.2, 128.6, 2.3, 12.1),
            (RIGHT, 256.4, 372.0, 2.3, 12.2),
        ):
            m.arcade(
                b,
                [(u, v, z((u + v) / 2) - d - r, z((u + v) / 2) - d) for u, v in row],
                s0,
                s1,
                2.4,
                2.4,
                top,
                STONE,
                lean=0.028,
                n=n if r > 9 else (8, 5, 2),
                ends=True,
            )
    with b.part('piers'):
        for (_, u), (v, _), d in (
            (SMALL[0], SMALL[1], 7.4),
            (SMALL[1], SMALL[2], 7.4),
            (SMALL[2], SMALL[3], 7.4),
            ((0, 71.0), LEFT[0], 14.1),
        ):
            s = (u + v) / 2
            m.pier(b, s, z(s) - d, v - u, 2 * (2.4 + 0.028 * (d - 0.95)), STONE, lean=(0.012, 0.028))
        for s, a, cap, bands in (
            (101.95, 5.0, 671.1, (665.95, 660.95, 655.9, 650.9, 645.9)),
            (283.55, 4.6, 670.3, ()),
            (312.5, 4.5, 670.0, ()),
            (341.6, 4.3, 0, ()),
        ):
            t = z(s) - 14.0
            w = 2 * (2.4 + 0.028 * 13)
            g = m.ground(s, 0, 7, 9) - 2.5
            f = lambda h: (a + 0.35 + 0.032 * (cap - h), w + 0.45 + 0.06 * (cap - h))
            if not cap:
                m.pier(b, s, t, a, w, STONE, lean=(0.02, 0.028))
                continue
            m.tower(b, s, [(cap - 0.1, a, w + 0.1), (t, a, w)], STONE, cap=False)
            m.tower(b, s, [(g, *f(g)), (cap, *f(cap))], STONE)
            for h in bands if b.lod == 0 else ():
                p, q = f(h)
                m.tower(b, s, [(h - 0.5, p + 0.5, q + 0.5), (h, p + 0.5, q + 0.5)], STONE, bottom=True)
    with b.part('great piers'):  # the truss's: upright to the arches, leaning to the river
        for up, ledge, seat, zt, k in ((128.6, 124.9, 137.0, 674.8, 1), (256.45, 260.2, 248.35, 672.9, -1)):
            g = min(m.ground(up + k * x, o) for x in (0, 5, 10) for o in (-6, 0, 6)) - 2.5
            edge = lambda h: seat + k * 0.048 * (zt - h)
            half = lambda h: 3.95 + (zt - h) * 0.028 + max(0, 645 - h) * 0.012
            hs = [g, 645.0, zt] if b.lod < 2 else [g, zt]
            m.shaft(b, [(h, *sorted((up, edge(h))), -half(h), half(h)) for h in hs], STONE)
            m.shaft(
                b,
                [
                    (zt - 0.2, *sorted((up, seat - k * 0.6)), -3.65, 3.65),
                    (zt + 3.8, *sorted((up, seat - k * 0.6)), -3.65, 3.65),
                ],
                STONE,
            )
            m.shaft(
                b,
                [
                    (zt + 3.65, *sorted((ledge, seat - k * 0.8)), -4.3, 4.3),
                    (zt + 5.1, *sorted((ledge, seat - k * 0.8)), -4.3, 4.3),
                ],
                STONE,
                bottom=True,
            )
            m.shaft(
                b,
                [
                    (zt + 5.0, *sorted((up - k * 0.1, up + k * 3.45)), -3.55, 3.55),
                    (z(up) - 0.1, *sorted((up - k * 0.1, up + k * 3.45)), -3.55, 3.55),
                ],
                STONE,
            )
    truss(b, m)
    if b.lod == 2:
        return
    with b.part('railing'):
        for o in (-2.52, 2.52):
            m.rail(b, 0.5, m.s1 - 3, o, 1.08, 2.6)
    with b.part('masts'):
        for s, o, h in (
            (27.7, 3.0, 10.9),
            (59.7, 3.0, 10.7),
            (91.2, 3.0, 10.9),
            (126.3, 3.3, 11.5),
            (212.6, 2.9, 10.9),
            (257.1, 3.2, 11.5),
            (311.6, -3.0, 11.3),
        ):
            m.mast(b, s, o, h, 0.0, base=-1.0)


def truss(b, m):
    z = m.z
    with b.part('truss'):
        ss = POSTS if b.lod < 2 else POSTS[::2]
        for e in (-1, 1):
            o0, o1 = e * W - 0.34, e * W + 0.34
            cs = [ss[0] - 0.35, *ss[1:-1], ss[-1] + 0.35]
            m.rib(b, [(s, low(s) + 0.3) for s in cs], [(s, low(s) - 0.35) for s in cs], o0, o1, IRON)
            m.rib(b, [(s, upp(z, s) + 0.75) for s in (A, E)], [(s, upp(z, s) - 0.3) for s in (A, E)], o0, o1, IRON)
        if b.lod == 2:
            for e in (-1, 1):
                for i, (p, q) in enumerate(zip(ss, ss[1:])):
                    m.stick(b, (p, e * W, low(p)), (q, e * W, upp(z, q)), 0.6, (0, e, 0), 0.4, IRON)
                    m.stick(b, (p, e * W, upp(z, p)), (q, e * W, low(q)), 0.6, (0, e, 0), 0.4, IRON)
            return
        for e in (-1, 1):
            for s in POSTS:
                m.beam(b, (s, e * W, low(s) + 0.2), (s, e * W, upp(z, s)), 0.46, 0.3, IRON, caps=False)
            for p, q in zip(POSTS, POSTS[1:]):
                for u, v in ((p, q), (q, p)):
                    m.beam(b, (u, e * W, low(u)), (v, e * W, upp(z, v)), 0.42, 0.34, IRON, caps=False)
                c = (p + q) / 2
                if b.lod == 0:
                    h = (low(c) + upp(z, c)) / 2
                    m.beam(b, (c, e * W, h), (c, e * W, upp(z, c)), 0.3, 0.24, IRON, caps=False)
        for i, s in enumerate(POSTS):
            m.beam(b, (s, -W, low(s) + 0.0), (s, W, low(s) + 0.0), 0.3, 0.42, IRON, caps=False)
            m.beam(b, (s, -W, upp(z, s) + 0.1), (s, W, upp(z, s) + 0.1), 0.32, 0.55, IRON, caps=False)
            if b.lod == 0:
                for e in (-1, 1):
                    m.beam(b, (s, -e * W, low(s)), (s, e * W, upp(z, s)), 0.2, 0.2, IRON, caps=False)
                if i:
                    p = POSTS[i - 1]
                    m.beam(
                        b, (p, -W if i % 2 else W, low(p)), (s, W if i % 2 else -W, low(s)), 0.24, 0.2, IRON, caps=False
                    )
        if b.lod == 0:
            m.run(
                b,
                POSTS[1:-1],
                lambda s: [
                    (-0.65, low(s) + 0.28),
                    (0.65, low(s) + 0.28),
                    (0.65, low(s) + 0.36),
                    (-0.65, low(s) + 0.36),
                ],
                IRON,
            )
