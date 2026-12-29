"""Stazione di Bellinzona (Gotthardbahn, 1874; the southern wing new in 2016): the square house of three storeys with two corner risalits and three high arches
between them, a low wing on either side with arched windows under a row of paired small ones, and the long roof along the first platform.

Measured: swissSURFACE3D (eaves, ridges, walls, the valley roof along the platform, the canopy of the shops), swissBUILDINGS3D 3.0 (outlines), SWISSIMAGE.
Windows, arches and mouldings after photos of the square and of the platform, their spacing worked out along the measured walls.
Own frame: x along the square towards the south-east, y towards the tracks; x -1 is the middle of the house. Heights: square 240-241, eaves of the wings 249.2,
eaves of the house 255.65, its ridge 259.85, platform roof 246.5.
Not known: the front beyond x 55 (openings in the rhythm of the photographed ones), the ground floor towards the platform."""

import math
from kit.build import Opening as O, rect
from kit.station import slab, dial, rim, hip

W, S, B, T, Z, G = 'plaster', 'limestone', 'granite', 'tile-brown', 'zinc', 239.3
IGNORE = [
    ([(13, -10), (36, -10), (36, -5.9), (13, -5.9)], 241.5, 246, 'the sunshades of the cafe'),
    (
        [(-81, -9), (-47.3, -9), (-47.3, 8.2), (-81, 8.2)],
        246.3,
        256,
        'the roof of the neighbouring house over the edge of the platform roof',
    ),
]
X0, X1, YF, YM, YN = (
    -15.15,
    12.85,
    -8.4,
    -7.15,
    9.5,
)  # the house: its sides, the risalits, the middle, the wall to the platform
XA, XB = -8.2, 6.4  # inner edges of the risalits
LW, NEW, LE, YS = -35.4, 33.25, 115.2, -5.4  # the wings: ends, where the new part begins, front
E, H = 249.15, 255.65  # eaves


def build(b):
    house(b)
    wings(b)
    platform(b)


def fr(b, w=0.2, d=0.07):
    return (w, d) if b.lod == 0 else None


def arched(b, u, w, z0, top, depth=0.4, foot=False, glass='glass'):
    return O(u, z0, w, top - z0, 'arch', depth=depth, glass=glass, frame=fr(b, 0.3, 0.09), frame_mat=S, foot=foot)


def keys(b, a, c, us, top, h=0.75):
    if b.lod:
        return
    P, _ = b.on_wall(a, c)
    for u in us:
        b.hull(
            [
                P(u + x, z, o)
                for x, z in ((-0.16, top - 0.04), (0.16, top - 0.04), (-0.27, top + h), (0.27, top + h))
                for o in (-0.05, 0.24)
            ],
            S,
        )


def pair(b, u, n=2):
    """The small windows under the eaves, two or three beside each other with pillars between them."""
    if b.lod == 2:
        return []
    if b.lod:
        return [O(u, 246.3, n * 0.92 - 0.35, 1.35, depth=0.3)]
    return [O(u + 0.92 * (i - (n - 1) / 2), 246.3, 0.56, 1.35, depth=0.3) for i in range(n)]


def panels(b, a, c, us):
    """The raised frames between the pairs."""
    if b.lod:
        return
    for p, q in zip(us, us[1:]):
        lo, hi = sorted((p, q))
        lo += 1.0
        hi -= 1.0
        if hi - lo > 0.8:
            b.block(a, c, lo, hi, 246.32, 247.62, 0.07, S)
            b.block(a, c, lo + 0.16, hi - 0.16, 246.48, 247.46, 0.09, W)


def bands(b, path, closed=False, eaves=True):
    """Plinth-to-eaves mouldings of the wings; the house has the same up to its first floor."""
    rim(
        b,
        path,
        b.pick(
            ((0, 245.85), (0.14, 245.95), (0.14, 246.18), (0, 246.24)),
            ((0, 245.85), (0.14, 245.98), (0, 246.24)),
            ((0, 245.85), (0.14, 246.05), (0, 246.24)),
        ),
        S,
        closed,
    ) if b.lod < 2 else None
    if eaves:
        rim(
            b,
            path,
            b.pick(
                (
                    (0, 247.85),
                    (0.07, 247.88),
                    (0.07, 248.05),
                    (0.04, 248.1),
                    (0.04, 248.55),
                    (0.18, 248.7),
                    (0.4, 248.8),
                    (0.45, 248.86),
                    (0.45, E),
                ),
                ((0, 248.5), (0.4, 248.8), (0.45, E)),
                ((0, 248.5), (0.45, 248.8), (0.45, E)),
            ),
            S,
            closed,
        )
    else:
        rim(
            b,
            path,
            b.pick(
                ((0, 248.6), (0.1, 248.65), (0.1, 248.85), (0.3, 249.0), (0.3, 249.2), (0, 249.28)),
                ((0, 248.6), (0.3, 249.0), (0, 249.28)),
                ((0, 248.6), (0.3, 249.0), (0, 249.28)),
            ),
            S,
            closed,
        )


# -- the house


def upper(b, u, w=1.15, head='flat', two=False):
    """A window of the first floor with its hood."""
    if two and b.lod == 0:
        return [O(u + s * 0.62, 249.95, 1.0, 2.15, depth=0.25, frame=(0.12, 0.06), frame_mat=S) for s in (-1, 1)]
    return [O(u, 249.95, 2.3 if two else w, 2.15, depth=0.25, frame=fr(b, 0.22, 0.09), frame_mat=S)]


def hood(b, a, c, u, w=1.15, curved=False):
    if b.lod == 2:
        return
    h = w / 2 + 0.4
    b.block(a, c, u - h, u + h, 252.6, 252.85, 0.34, S)
    if b.lod == 0:
        for s in (-1, 1):
            b.block(a, c, u + s * (h - 0.13) - 0.1, u + s * (h - 0.13) + 0.1, 252.1, 252.62, 0.24, S)
        b.block(a, c, u - w / 2 - 0.3, u + w / 2 + 0.3, 249.62, 249.86, 0.16, S)
    if curved:
        slab(
            b,
            a,
            c,
            [
                (u + h * math.cos(math.pi * i / 8), 252.8 + 0.5 * math.sin(math.pi * i / 8))
                for i in range(0, 9, b.pick(1, 2))
            ],
            0.0,
            0.3,
            S,
            back=False,
        )


def house(b):
    ring = [(X0, YF), (XA, YF), (XA, YM), (XB, YM), (XB, YF), (X1, YF), (X1, YN), (X0, YN)]
    mid = (XA + XB) / 2 - XA
    with b.part('house'):
        for a, c in ((ring[0], ring[1]), (ring[4], ring[5])):  # the risalits
            u = (c[0] - a[0]) / 2
            b.wall(
                a, c, G, 254.9, W, [arched(b, u, 1.35, 240.5, 244.0, 0.5, True, 'dark')] + pair(b, u, 3) + upper(b, u)
            )
            keys(b, a, c, [u], 244.0)
            hood(b, a, c, u, curved=True)
        a, c = ring[2], ring[3]
        us = [mid + 4.5 * k for k in (-1, 0, 1)]  # three high arches between them
        b.wall(
            a,
            c,
            G,
            254.9,
            W,
            [arched(b, u, 2.7, 240.7, 245.3, 0.9, True, 'dark') for u in us] + [o for u in us for o in upper(b, u)],
        )
        keys(b, a, c, us, 245.3, 0.5)
        for u in us:
            hood(b, a, c, u, curved=True)
        if b.lod < 2:
            for u in (mid - 6.75, mid - 2.25, mid + 2.25, mid + 6.75):
                b.block(a, c, max(u - 0.75, 0.02), min(u + 0.75, 2 * mid - 0.02), 243.75, 244.0, 0.16, S)
                b.lod or b.block(a, c, max(u - 0.6, 0.02), min(u + 0.6, 2 * mid - 0.02), G, 243.8, 0.08, S)
        for a, c in ((ring[1], ring[2]), (ring[3], ring[4])):
            b.wall(a, c, G, 254.9, W)
        for a, c, s in ((ring[5], ring[6], 1), (ring[7], ring[0], -1)):  # over the wings
            l = YN - YF
            at = [u if s > 0 else l - u for u in (5.1, 9.3, 13.4)]
            b.wall(a, c, G, 254.9, W, [o for i, u in enumerate(at) for o in upper(b, u, two=i == 1)])
            for i, u in enumerate(at):
                hood(b, a, c, u, 2.3 if i == 1 else 1.15)
            if s > 0:
                dial(b, a, c, 1.5, 251.2, 0.78, 0.1, 0.0, (10, 9))
        a, c = ring[6], ring[7]
        us = [X1 - X0 - (14.0 + 3.4 * (k - 3.5)) for k in range(8)]
        b.wall(
            a,
            c,
            G,
            254.9,
            W,
            [o for u in us for o in upper(b, u) + pair(b, u) + [O(u, 241.2, 1.4, 3.0, depth=0.35, glass='dark')]],
        )
        for u in us:
            hood(b, a, c, u)
        bands(b, ring, True, eaves=False)
        rim(
            b,
            ring,
            b.pick(
                (
                    (0, 254.0),
                    (0.1, 254.05),
                    (0.1, 254.2),
                    (0.02, 254.25),
                    (0.02, 254.8),
                    (0.25, 255.0),
                    (0.72, 255.1),
                    (0.85, 255.25),
                    (0.85, H),
                ),
                ((0, 254.3), (0.72, 255.1), (0.85, 255.25), (0.85, H)),
                ((0, 254.5), (0.85, 255.2), (0.85, H)),
            ),
            S,
            True,
        )
        if b.lod == 0:  # the brackets of the cornice
            for a, c in zip(ring, ring[1:] + ring[:1]):
                l = math.dist(a, c)
                n = round(l / 0.8)
                for i in range(n if l > 2 else 0):
                    u = l * (i + 0.5) / n
                    b.block(a, c, u - 0.13, u + 0.13, 254.45, 255.08, 0.55, S)
        if b.lod < 2:
            rim(b, [(X0, YS - 0.1), (X0, YF), (XA, YF), (XA, YM)], ((0.1, G), (0.1, 240.72), (0, 240.78)), B)
            rim(b, [(XB, YM), (XB, YF), (X1, YF), (X1, YS - 0.1)], ((0.1, G), (0.1, 240.72), (0, 240.78)), B)
    with b.part('house-roof'):
        o = 0.85
        b.roof(
            [
                (X0 - o, YF - o),
                (XA + o, YF - o),
                (XA + o, YM - o),
                (XB - o, YM - o),
                (XB - o, YF - o),
                (X1 + o, YF - o),
                (X1 + o, YN + 0.9),
                (X0 - o, YN + 0.9),
            ],
            H,
            24.35,
            T,
        )
        if b.lod == 0:
            k = 0.4526
            n = lambda y: H + (YN + 0.9 - y) * k + 0.05
            e = lambda x: H + (X1 + o - x) * k + 0.05
            b.face([(8.9, 7.0, n(7.0)), (8.9, 9.2, n(9.2)), (7.3, 9.2, n(9.2)), (7.3, 7.0, n(7.0))], 'glass-roof')
            b.face([(8.5, 1.1, e(8.5)), (10.2, 1.1, e(10.2)), (10.2, 3.6, e(10.2)), (8.5, 3.6, e(8.5))], 'glass-roof')


# -- the wings


def plinth(b, a, c, us, w):
    """The stone foot and the string at the springing of the arches."""
    if b.lod == 2:
        return
    l = math.dist(a, c)
    b.block(a, c, 0.02, l - 0.02, G, 240.75, 0.1, B)
    if b.lod == 0:
        ed = [0.02] + [v for u in us for v in (u - w / 2 - 0.02, u + w / 2 + 0.02)] + [l - 0.02]
        for p, q in zip(ed[::2], ed[1::2]):
            q - p > 0.1 and b.block(a, c, p, q, 243.72, 243.98, 0.12, S)


def old(b, a, c, back=False):
    """The front of a wing of 1874: six arched windows under six pairs."""
    l = math.dist(a, c)
    us = [l * (i + 0.5) / 6 for i in range(6)]
    if back:
        ops = [O(u, 241.2, 1.4, 3.0, depth=0.35, glass='dark') for u in us]
    else:
        ops = [arched(b, u, 1.45, 241.6, 244.7) for u in us]
    b.wall(a, c, G, 248.9, W, ops + [o for u in us for o in pair(b, u)])
    panels(b, a, c, [-1.0] + us + [l + 1.0])
    if not back:
        keys(b, a, c, us, 244.7)
        plinth(b, a, c, us, 1.45)


def wings(b):
    with b.part('west-wing'):
        old(b, (LW, YS), (X0, YS))
        old(b, (X0, YN), (LW, YN), True)
        a, c = (LW, YN), (LW, YS)
        m = (YN - YS) / 2
        us = [m + 2.7 * k for k in (-1, 0, 1)]
        b.wall(
            a,
            c,
            G,
            248.9,
            W,
            [arched(b, u, 1.6, 240.9, 244.6, glass='dark') for u in us] + [o for u in us for o in pair(b, u)],
        )
        keys(b, a, c, us, 244.6)
        panels(b, a, c, us)
        if b.lod < 2:
            b.block(a, c, m - 4.6, m + 4.6, 243.45, 243.75, 1.5, 'steel')
        path = [(X0, YN), (LW, YN), (LW, YS), (X0, YS)]
        bands(b, path)
        hip(
            b,
            [
                (LW - 0.45, YS - 0.45, X0 + 0.1, YN + 0.45, E),
                (LW + 0.25, YS + 0.3, X0 + 0.1, YN - 0.3, 249.38),
                (-28.0, 2.05, X0 + 0.1, 2.07, 249.94),
            ],
            Z,
        )
    with b.part('east-wing'):
        old(b, (X1, YS), (NEW, YS))
        old(b, (NEW, YN), (X1, YN), True)
        d = 3.63
        n = int((LE - NEW - 2.9) / d) + 1
        us = [1.35 + d * i for i in range(n)]
        a, c = (NEW, YS), (LE, YS)
        doors = [
            O(
                u,
                240.9 if u < 38 else 241.3,
                2.35 if i else 1.4,
                (244.1 if i else 243.8) - (240.9 if u < 38 else 241.3),
                depth=0.7,
                glass='dark',
                foot=True,
            )
            for i, u in enumerate(us)
        ]
        twin = lambda u: (
            [O(u + s * 0.62, 246.35, 0.9, 1.75, depth=0.22) for s in (-1, 1)]
            if b.lod == 0
            else [O(u, 246.35, 2.1, 1.75, depth=0.22)]
            if b.lod == 1
            else []
        )
        b.wall(a, c, G, 248.9, W, doors + [o for u in us for o in twin(u)])
        b.wall((LE, YS), (LE, YN), G, 248.9, W, [o for k in (-1, 0, 1) for o in twin(7.45 + 4 * k)])
        w = LE - NEW
        b.wall(
            (LE, YN),
            (NEW, YN),
            G,
            248.9,
            W,
            [o for u in us for o in twin(w - u)]
            + [O(w - u, 241.3, 2.0, 2.8, depth=0.35, glass='dark') for u in us[:: b.pick(1, 2, 3)]],
        )
        bands(b, [(X1, YS), (LE, YS), (LE, YN), (X1, YN)])
        dial(b, a, c, us[4], 245.15, 0.6, 0.12, 0.0, (10, 9))
        hip(
            b,
            [
                (X1 - 0.1, YS - 0.45, LE + 0.45, YN + 0.45, E),
                (X1 - 0.1, YS + 0.3, LE - 0.3, YN - 0.3, 249.38),
                (X1 - 0.1, 2.05, 111.3, 2.07, 249.94),
            ],
            Z,
        )
        if b.lod == 0:
            for y0, y1 in ((-4.6, -2.0), (4.6, 7.2)):
                z = lambda y: 249.38 + 0.56 * (1 - abs(y - 2.06) / 7.2) + 0.05
                b.face([(74.5, y0, z(y0)), (75.7, y0, z(y0)), (75.7, y1, z(y1)), (74.5, y1, z(y1))], 'glass-roof')
    with b.part('canopy'):  # over the shops at the southern end
        b.box(73.2, -8.05, 245.6, 115.6, YS + 0.05, 245.93, 'steel', top=Z, bottom=True)


# -- the roof along the first platform: a gable and a valley, on one row of posts


def platform(b):
    with b.part('platform-roof'):
        sec = lambda x, d: [
            (x, y, z + d + t)
            for t, r in ((0, 1), (-0.2, -1))
            for y, z in ((9.33, 245.7), (12.2, 246.52), (15.0, 245.8), (17.95, 246.68))[::r]
        ]
        b.rings(
            [sec(x, d) for x, d in ((122.8, 0.17), (45, 0.17), (0, 0.0), (-75.4, -0.08))],
            'copper-brown',
            0,
            cap0='copper-brown',
            cap1='copper-brown',
        )
        b.rings(
            [
                [(x, y, z) for y, z in ((7.0, 245.02), (9.4, 245.62), (9.4, 245.4), (7.0, 244.82))]
                for x in (-47.3, -75.4)
            ],
            'copper-brown',
            0,
            cap0='copper-brown',
            cap1='copper-brown',
        )
        n = 26
        for i in range(0, n + 1, b.pick(1, 2, 5)):
            x = -73.5 + 194.5 * i / n
            d = -0.08 + min(max(x + 75, 0), 120) / 120 * 0.25
            b.beam((x, 15.0, 240.4), (x, 15.0, 245.75 + d), 0.2, 0.2, 'steel', up=(0, 1, 0), caps=False)
            if b.lod == 0:
                for q in (
                    [(15.0, 244.0), (14.4, 244.75), (13.4, 245.45), (12.2, 245.9)],
                    [(15.0, 244.0), (15.6, 244.8), (16.4, 245.4), (17.6, 246.1)],
                ):
                    for p, r in zip(q, q[1:]):
                        b.beam((x, p[0], p[1] + d), (x, r[0], r[1] + d), 0.12, 0.14, 'steel', caps=False)
        if b.lod < 2:
            b.beam((-75.2, 15.0, 245.55), (122.6, 15.0, 245.7), 0.2, 0.3, 'steel')
