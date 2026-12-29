"""Gare de Lausanne (Monod, Laverrière, Taillens & Dubois, 1911–1916): the high middle hall with its clock, wings with mansards and glazed ridges, a pavilion
in the east and two in the west, the green canopies along the square; and behind it the great hall over the tracks.

Measured: swissSURFACE3D (roofs, lanterns, canopies, the hall and its bend), swissBUILDINGS3D 3.0, SWISSIMAGE. The fronts of the middle hall and the eastern
pavilion were read off two photos whose standpoints were solved; wings and western pavilions from photos along the square.
Own frame: x along the front towards the east, y towards the square; x 0 is the middle of the high hall. Heights: square 447.6, canopies 452.2 and 454.9,
eaves of the wings 459.1, of the high hall 470.1, its ridge 480.4, ridge of the platform hall 464.1.
Not known: the windows towards the tracks (the front's are repeated there)."""

import math
from shapely.geometry import Polygon, box
from kit.build import Opening as O, rect
from kit.station import slab, arc, dial, sbb

IGNORE = [
    (-108, -89, 90, -41, 'trains, masts and wires under and over the platform hall'),
    (-108, -36, 109, -28.4, 'the roof of platform 1, which belongs to the platforms'),
]
S, T = 'molasse', 'tile-brown'
YN, YS, G = -6.3, -28.2, 446.8
WEST, EAST = ((-95.0, 7.35), (-71.6, 7.25)), (78.95, 9.45)  # pavilions: middle, half their width


def build(b):
    wings(b)
    middle(b)
    pavilions(b)
    canopies(b)
    hall(b)


def hip(b, rects, mat, crease=0.0):
    """A roof through level rectangles (x0, y0, x1, y1, z), the last one perhaps a mere ridge."""
    b.rings([[(x0, y0, z), (x1, y0, z), (x1, y1, z), (x0, y1, z)] for x0, y0, x1, y1, z in rects], mat, crease)
    x0, y0, x1, y1, z = rects[-1]
    if x1 > x0 and y1 > y0:
        b.flat(rect(x0, y0, x1, y1), z, mat)


def eaves(b, x0, y0, x1, y1, out, z, h=0.32, step=0.0, mat='plaster', far=None):
    """A light cornice board far out over the walls; step: beams under it, as far apart; far: how far out at the far level, where the roof begins."""
    if b.lod == 2:
        out = far or out
    b.rings(
        [
            [(*p, q) for p in rect(x0 - d, y0 - d, x1 + d, y1 + d)]
            for d, q in b.pick(
                *[((0, z - h * 1.4), (out - 0.1, z - h), (out, z - h), (out, z), (0, z + 0.02))] * 2,
                ((0, z - h * 1.4), (out, z)),
            )
        ],
        mat,
    )
    if step and b.lod == 0:
        for x in [x0 + step * (i + 0.5) for i in range(int((x1 - x0) / step))]:
            for y, s in ((y1, 1), (y0, -1)):
                b.box(
                    x - 0.13,
                    min(y - s * 0.05, y + s * (out - 0.35)),
                    z - h * 1.4 - 0.42,
                    x + 0.13,
                    max(y - s * 0.05, y + s * (out - 0.35)),
                    z - h,
                    mat,
                    top=False,
                    bottom=True,
                )
        for y in [y0 + step * (i + 0.5) for i in range(int((y1 - y0) / step))]:
            for x, s in ((x1, 1), (x0, -1)):
                b.box(
                    min(x - s * 0.05, x + s * (out - 0.35)),
                    y - 0.13,
                    z - h * 1.4 - 0.42,
                    max(x - s * 0.05, x + s * (out - 0.35)),
                    y + 0.13,
                    z - h,
                    mat,
                    top=False,
                    bottom=True,
                )


def pair(u, z, w, h, gap=0.34, depth=0.28, **k):
    return [O(u - (w + gap) / 2, z, w, h, depth=depth, **k), O(u + (w + gap) / 2, z, w, h, depth=depth, **k)]


# -- the wings


def wings(b):
    with b.part('wings'):
        for x0, x1, front in (
            (-107.2, -102.35, 0),
            (-87.65, -78.85, 1),
            (-64.35, -16.9, 1),
            (16.9, 69.5, 1),
            (88.4, 108.0, 1),
        ):
            l = x1 - x0
            n = max(1, round(l / 4.75))
            s = l / n
            ops = []
            for i in range(n) if l > 5 else ():
                u = s * (i + 0.5)
                x = x1 - u
                if 16 < abs(x) < 21.5:
                    continue
                ops += (
                    [O(u, G + 0.9, s - 1.3, 3.3, depth=0.5)]
                    + pair(u, 453.2, 1.25, 1.35, 0.5)
                    + pair(u, 456.75, 0.95, 1.6)
                )
            b.wall((x1, YN), (x0, YN), G, 459.1, S, ops)
        for x0, x1 in ((-107.2, -16.9), (16.9, 108.0)):
            l = x1 - x0
            n = round(l / 5.2)
            s = l / n
            b.wall(
                (x0, YS),
                (x1, YS),
                G,
                459.1,
                S,
                [
                    q
                    for i in range(n)
                    for q in [O(s * (i + 0.5), G + 1.0, 2.6, 3.0, depth=0.35)] + pair(s * (i + 0.5), 456.6, 0.95, 1.7)
                ],
            )
        for a, c in (((108.0, YS), (108.0, YN)), ((-107.2, YN), (-107.2, YS))):
            b.wall(
                a,
                c,
                G,
                459.1,
                S,
                [
                    q
                    for i in range(4)
                    for q in [O(2.8 + 5.4 * i, G + 1.0, 2.2, 3.0, depth=0.35)]
                    + pair(2.8 + 5.4 * i, 453.2, 1.1, 1.4)
                    + pair(2.8 + 5.4 * i, 456.6, 0.95, 1.7)
                ],
            )
        if b.lod == 0:
            for x0, x1 in ((-64.3, -20.6), (20.6, 69.4), (88.5, 108.1), (-87.6, -78.9)):
                b.box(x0, YN - 0.1, 455.75, x1, YN + 0.14, 455.95, S, bottom=True)
    with b.part('wing-roofs'):
        up = [
            (-5.25, 459.15, 0),
            (-6.2, 459.65, 0.85),
            (-7.15, 461.8, 1.6),
            (-10.3, 464.12, 5.1),
            (-17.2, 465.55, 10.9),
            (-23.8, 464.12, 5.1),
            (-27.6, 461.8, 1.6),
            (-28.6, 459.65, 0.85),
            (-29.35, 459.15, 0),
        ]
        sec = [(-29.35, 458.83, 0), (YS, 458.7, 1.15), (YN, 458.7, 1.15), (-5.25, 458.83, 0)] + b.pick(
            up, up[:1] + up[2:-2] + up[-1:], [up[0], up[2], up[4], up[6], up[8]]
        )
        run = lambda z: (
            3.2 if z > 463 else 0.3 if z > 461 else 0.0
        )  # (the ridge runs into the roofs of the pavilions, the eaves stop at their walls)
        for x0, x1, w, e in (
            (-108.35, -102.3, 1, 0),
            (-87.7, -78.8, 0, 0),
            (-64.4, -16.5, 0, 0),
            (16.5, 69.55, 0, 0),
            (88.35, 109.15, 0, 1),
        ):
            ends = [
                [(x + s * (d if hip_ else -run(z)), y, z) for y, z, d in sec]
                for x, s, hip_ in ((x0, 1, w), (x1, -1, e))
            ]
            ends[0] = [(min(p[0], q[0]), *p[1:]) for p, q in zip(ends[0], ends[1])]
            b.rings(ends, T)
            for q, s in ((ends[0], -1), (ends[1], 1)):
                ring = q[3:] + q[:1]
                f = [[ring[i], ring[i + 1], ring[-2 - i], ring[-1 - i]] for i in range(len(ring) // 2)] + [q[:4]]
                for g in f:
                    b.face(g if s > 0 else g[::-1], T)
        base = lambda y: 465.55 - 0.207 * abs(y + 17.2)
        for x0, x1 in (
            (-90.2, -77.6),
            (-59.8, -52.0),
            (-46.9, -37.0),
            (-34.0, -23.1),
            (20.1, 26.8),
            (32.2, 41.1),
            (46.1, 54.9),
            (60.1, 68.0),
            (92.1, 97.9),
        ):  # glazed ridges
            if b.lod == 2:
                continue
            w = 4.0 if x0 > 0 else 4.4
            e = base(-17.2 + w)
            g = [
                (-17.2 - w, e - 0.1),
                (-17.2 + w, e - 0.1),
                (-17.2 + w, e + 0.95),
                (-17.2, 466.75),
                (-17.2 - w, e + 0.95),
            ]
            P = [[(x, y, z) for y, z in g] for x in (x0, x1)]
            b.face(P[0][::-1], 'zinc')
            b.face(P[1], 'zinc')
            b.rings([q[2:] for q in P], 'glass-roof', closed=False)
            for i, j in ((1, 2), (4, 0)):
                b.face([P[1][i], P[0][i], P[0][j], P[1][j]], 'zinc')
        if b.lod == 0:  # round eyes in the mansard
            for x0, x1 in ((-62.0, -20.0), (20.0, 66.5), (91.0, 105.0)):
                n = round((x1 - x0) / 4.7)
                for i in range(n):
                    b.dormer(
                        x0 + (x1 - x0) * (i + 0.5) / n, -6.45, 0, 460.0, 1.15, 1.2, 1.0, 'slate', T, 'eye', over=0.08
                    )


# -- the high hall in the middle


def middle(b):
    X, y0, y1 = 17.0, -27.9, -0.9
    L = 2 * X
    with b.part('middle'):
        bay = [(i - 4.5) * 1.97 for i in range(10)]
        up = [x for x in bay if abs(x) > 1.5]
        big = [O(X - x, 458.0, 1.05, 6.05, depth=0.55, tone=-3) for x in bay]
        small = [O(X - x + d, 464.95, 0.46, 2.25, depth=0.45, tone=-3) for x in up for d in (-0.33, 0.33)]
        doors = [
            O(X - x, 447.0, 6.1, 5.85, 'segment', rise=2.35, depth=3.2, glass='dark', tone=20, foot=True)
            for x in (-7, 0, 7)
        ]
        side = [O(X - s * 15.0, z, 1.7, h, depth=0.35) for s in (-1, 1) for z, h in ((448.9, 2.0), (451.9, 1.8))]
        b.wall((X, y1), (-X, y1), G, 469.6, S, big + small + doors + side)
        b.wall((-X, y0), (X, y0), G, 469.6, S, big + small)
        for s in (-1, 1):
            a, c = ((X, y0), (X, y1)) if s > 0 else ((-X, y1), (-X, y0))
            b.wall(a, c, G, 469.6, S)
            if b.lod == 0:
                b.block(a, c, 4.0, 10.0, 460.2, 467.6, 0.12, S)
                b.block(a, c, 17.0, 23.0, 460.2, 467.6, 0.12, S)
        a, c = (X, y1), (-X, y1)
        if b.lod < 2:
            b.block(a, c, 0, L, 457.45, 457.75, 0.2, S)
            b.block(a, c, 0, L, 468.25, 468.9, 0.22, S)
            b.block((-X, y0), (X, y0), 0, L, 468.25, 468.9, 0.22, S)
            for s in (-1, 1):
                b.block(a, c, X - s * 13.3 - 1.15, X - s * 13.3 + 1.15, 457.75, 467.9, 0.16, S)
                b.block(a, c, X - s * 10.75 - 0.35, X - s * 10.75 + 0.35, 457.75, 468.25, 0.32, S)
                b.block(a, c, X - s * 15.6 - 0.3, X - s * 15.6 + 0.3, 457.75, 468.25, 0.22, S)
        if b.lod == 0:
            for i in range(11):
                x = (i - 5) * 1.97
                top = 464.35 if abs(x) < 0.5 else 467.9
                b.block(a, c, X - x - 0.22, X - x + 0.22, 457.75, top, 0.24, S)
                b.block((-X, y0), (X, y0), X - x - 0.22, X - x + 0.22, 457.75, 467.9, 0.24, S)
            b.block(a, c, X - 1.75, X + 1.75, 464.4, 468.1, 0.3, S)
            b.block(a, c, X - 1.95, X + 1.95, 464.25, 464.55, 0.5, S)
        dial(b, a, c, X, 466.3, 1.35, 0.42, -0.25, (10, 9))
        if b.lod == 0:
            for x in (-7, 0, 7):  # the arch stones and the brackets under the canopy
                o = O(X - x, 447.0, 6.1, 5.85, 'segment', rise=2.35)
                r = (3.05**2 + 2.35**2) / 4.7
                t = math.asin(3.05 / r)
                z = 452.85 - r
                p = [
                    (X - x + q * math.sin(t - 2 * t * i / 12), z + q * math.cos(t - 2 * t * i / 12))
                    for q in (r + 0.65,)
                    for i in range(13)
                ] + [
                    (X - x + r * math.sin(-t + 2 * t * i / 12), z + r * math.cos(-t + 2 * t * i / 12))
                    for i in range(13)
                ]
                slab(b, a, c, p, -0.1, 0.1, S, back=False)
            for x in (-10.5, -3.5, 3.5, 10.5):
                b.block(a, c, X - x - 0.55, X - x + 0.55, 452.9, 454.0, 0.75, S)
    with b.part('middle-roof'):
        eaves(b, -X, y0 - 0.75, X, y1 + 0.6, 1.62, 470.1, 0.4, 1.42, far=1.55)
        for a, c, d in (((X, y1), (-X, y1), 0.65), ((-X, y0), (X, y0), 0.8)) if b.lod < 2 else ():
            b.block(a, c, 0, L, 469.0, 469.7, d, S)
        e = [
            (-18.55, -30.2, 18.55, 1.25, 470.1),
            (-17.2, -28.9, 17.2, 0.5, 470.75),
            (-16.25, -27.7, 16.25, -0.75, 472.3),
            (-16.1, -27.75, 16.1, -0.7, 473.05),
            (-10.7, -23.1, 10.7, -6.0, 478.3),
            (-3.4, -14.7, 3.4, -14.6, 480.45),
        ]
        hip(b, b.pick(e, e[:1] + e[2:3] + e[4:], e[:1] + e[2:3] + e[4:]), T)
        b.lod == 0 and b.lathe(-2.5, -14.6, [(0.06, 480.3), (0.03, 486.0)], 'steel', 5, 60)
    with b.part('annexes'):  # the low rounded corners beside it
        for s in (-1, 1):
            q = lambda d: (
                [(s * 16.9, YN - 0.3)]
                + (
                    [(s * (20.65 - d), YN - 0.3)]
                    + [
                        (
                            s * (18.0 + (2.65 - d) * math.cos(math.pi / 2 * i / n)),
                            -4.0 + (2.65 - d) * math.sin(math.pi / 2 * i / n),
                        )
                        for i in range(n + 1)
                    ]
                )
                + [(s * 16.9, -1.35 - d)]
            )
            n = b.pick(6, 3, 1)
            b.prism(q(0), G, 456.35, S)
            b.lod < 2 and b.prism(q(0.35), 456.3, 458.05, S)
            if b.lod == 0:
                for k in (0.32,):
                    b.prism(q(-0.1), 456.1, 456.36, S, bottom=True)


# -- the pavilions


def pavilions(b):
    with b.part('west-pavilions'):
        for m, h in WEST:
            a, c = (m + h, YN + 0.35), (m - h, YN + 0.35)
            bay = [(i - 2) * 1.75 for i in range(5)]
            b.wall(
                a,
                c,
                G,
                461.75,
                S,
                [O(h - x, 456.4, 1.0, 4.4, depth=0.45, tone=-3) for x in bay]
                + [O(h - x, 453.9, 1.0, 1.3, depth=0.3) for x in bay]
                + [O(h, G + 0.4, 6.4, 4.2, 'segment', rise=1.4, depth=1.2, glass='dark', tone=20, foot=True)],
            )
            b.wall(
                (m - h, YS - 0.1),
                (m + h, YS - 0.1),
                G,
                461.75,
                S,
                [O(h - x, 456.4, 1.0, 4.4, depth=0.45, tone=-3) for x in bay],
            )
            for x, s in ((m + h, 1), (m - h, -1)):
                q = [(x, YS - 0.1, G), (x, YN + 0.35, G), (x, YN + 0.35, 461.75), (x, YS - 0.1, 461.75)]
                b.face(q if s > 0 else q[::-1], S)
            if b.lod == 0:
                for i in range(6):
                    x = (i - 2.5) * 1.75
                    b.block(a, c, h - x - 0.2, h - x + 0.2, 455.6, 461.0, 0.2, S)
                b.block(a, c, 0, 2 * h, 461.0, 461.35, 0.22, S)
                b.block(a, c, 0, 2 * h, 455.45, 455.75, 0.2, S)
            eaves(b, m - h, YS - 0.1, m + h, YN + 0.35, 0.95 if m < -80 else 0.9, 462.1, 0.34, 1.25, far=0.58)
            e = [
                (m - h - 0.6, -28.95, m + h + 0.6, -5.3, 462.1),
                (m - 6.7, -28.3, m + 6.7, -6.6, 462.65),
                (m - 5.95, -28.0, m + 5.95, -6.95, 464.2),
                (m - 0.05, -22.3, m + 0.05, -12.5, 468.65),
            ]
            hip(b, b.pick(e, e[:1] + e[2:], e[:1] + e[2:]), T)
    with b.part('east-pavilion'):
        (m, h), y1 = EAST, -3.0
        a, c = (m + h, y1), (m - h, y1)
        bay = [(i - 2.5) * 1.75 for i in range(6)]
        b.wall(
            a,
            c,
            G,
            461.75,
            S,
            [O(h - x, 454.0, 1.05, 4.6, depth=0.55, tone=-3) for x in bay]
            + [O(h - x, 459.2, 1.05, 1.5, depth=0.45, tone=-3) for x in bay]
            + [O(h, 447.0, 10.0, 5.75, 'segment', rise=2.9, depth=3.0, glass='dark', tone=20, foot=True)]
            + [O(h - s * 7.6, 454.4, 0.9, 1.3, depth=0.3) for s in (-1, 1)],
        )
        b.wall(
            (m - h, YS - 0.1),
            (m + h, YS - 0.1),
            G,
            461.75,
            S,
            [O(h - x, 455.5, 1.05, 5.0, depth=0.45, tone=-3) for x in bay],
        )
        for x, s in ((m + h, 1), (m - h, -1)):
            q = [(x, YS - 0.1, G), (x, y1, G), (x, y1, 461.75), (x, YS - 0.1, 461.75)]
            b.face(q if s > 0 else q[::-1], S)
        if b.lod == 0:
            for i in range(7):
                x = (i - 3) * 1.75
                b.block(a, c, h - x - 0.2, h - x + 0.2, 453.9, 461.0, 0.24, S)
            for s in (-1, 1):
                b.block(a, c, h - s * 7.55 - 1.0, h - s * 7.55 + 1.0, 456.2, 461.0, 0.14, S)
            b.block(a, c, 0, 2 * h, 461.05, 461.4, 0.24, S)
        eaves(b, m - h, YS - 0.1, m + h, y1, 1.35, 462.15, 0.36, 1.35, far=1.1)
        e = [
            (68.35, -29.5, 89.6, -1.7, 462.15),
            (69.3, -28.6, 88.6, -2.9, 462.8),
            (69.75, -28.2, 88.35, -3.3, 464.85),
            (74.0, -23.1, 84.4, -7.0, 469.05),
            (78.4, -16.2, 79.5, -14.0, 470.35),
        ]
        hip(b, b.pick(e, e[:1] + e[2:], e[:1] + e[2:]), T)


# -- the canopies along the square


def canopies(b):
    n = b.pick(12, 6, 2)

    def strip(x1, x0, y, z, humps=()):  # from the east to the west, u = x1 − x
        t = [(0, z)]
        for m, r, h in humps:
            t += [
                (x1 - m - r * math.cos(math.pi * i / n), z + h * math.sin(math.pi * i / n) ** 0.9) for i in range(n + 1)
            ]
        t += [(x1 - x0, z)]
        a, c = (x1, YN), (x0, YN)
        d = y - YN
        slab(
            b,
            a,
            c,
            t[::-1] + [(u, q - 0.16) for u, q in t],
            -0.05,
            d - 0.2 if b.lod < 2 else d,
            'glass-roof',
            back=False,
        )
        b.lod < 2 and slab(
            b, a, c, [(u, q + 0.04) for u, q in t[::-1]] + [(u, q - 0.62) for u, q in t], d - 0.25, d, 'copper'
        )
        if b.lod == 0:  # its girders
            for i in range(1, max(2, round((x1 - x0) / 4.75))):
                u = (x1 - x0) * i / round((x1 - x0) / 4.75)
                q = max(z, *(z + h * max(0, 1 - ((x1 - u - m) / r) ** 2) ** 0.5 for m, r, h in humps)) if humps else z
                b.beam((x1 - u, YN + 0.05, q - 0.42), (x1 - u, y - 0.3, q - 0.36), 0.14, 0.36, 'steel', caps=False)

    with b.part('canopies'):
        strip(-20.7, -107.3, -0.15, 452.2, ((-71.6, 5.0, 1.35), (-95.0, 5.0, 1.3)))
        strip(62.6, 20.7, -0.1, 452.15)
        strip(108.2, 92.5, -0.15, 452.1)
        strip(92.45, 62.65, 4.0, 452.35, ((79.2, 5.9, 1.55),))
        o = [(15.3, -0.95), (14.7, 1.6), (13.4, 3.7), (11.3, 4.95)]
        o = o if b.lod < 2 else [o[0], o[3]]
        o = o + [(-x, y) for x, y in o[::-1]]
        b.prism(o, 454.05, 454.9, 'copper', bottom=True, top='glass-roof')
        for x in (-7, 0, 7) if b.lod < 2 else ():
            k = b.pick(16, 8)
            b.rings(
                [
                    [
                        (x + r * 1.25 * math.cos(math.tau * i / k), 2.15 + r * math.sin(math.tau * i / k), z)
                        for i in range(k)
                    ]
                    for r, z in ((2.45, 454.88), (2.2, 455.35), (1.4, 455.85), (0.5, 456.12))
                ],
                'glass-roof',
                35,
                cap1='glass-roof',
            )
    with b.part('signs'):
        sbb(b, (-20.7, -0.33), (-60, -0.33), 2.6, 452.75, 0.8, 0.12, foot=452.1)
        sbb(b, (62.0, -0.28), (20, -0.28), 24.0, 452.75, 0.8, 0.12, foot=452.1)


# -- the hall over the tracks

XS = (-107.8, -91.7, -74.3, -46.3, -21.7, 34.0, 89.4)
RIDGE, NORTH, SOUTH = (
    (-62.9, -64.5, -65.3, -65.8, -65.9, -65.8, -65.6),
    (-41.25, -42.6, -43.2, -43.45, -43.5, -43.4, -43.0),
    (-84.5, -86.6, -87.9, -88.5, -88.65, -88.5, -88.3),
)
K, E = 0.3315, 455.05  # the slope, the eaves


def at(row, x):
    for a, c, u, v in zip(XS, XS[1:], row, row[1:]):
        if x <= c:
            return u + (v - u) * (x - a) / (c - a)
    return row[-1]


def hall(b):
    with b.part('platform-hall'):
        z = lambda y, r: 462.72 - 0.342 * abs(y - r)
        st = b.pick(XS, XS, (XS[0], XS[2], XS[-1]))

        def skin(x0, x1, sec, mat, ends=True):
            xs = [x0] + [x for x in st if x0 < x < x1] + [x1]
            q = [[(x, y, h) for y, h in sec(x)] for x in xs]
            b.rings(q, mat, cap0=mat if ends else None, cap1=mat if ends else None)

        def body(x):
            r, n, s = at(RIDGE, x), at(NORTH, x), at(SOUTH, x)
            return [(s, E - 0.3), (r, 462.45), (n, E - 0.3), (n, E + 0.05), (r, 462.75), (s, E + 0.05)]

        skin(XS[0], XS[-1], body, 'zinc')

        def light(d0, d1, up):
            return lambda x: [
                (at(RIDGE, x) + d0, z(d0, 0) - 0.1),
                (at(RIDGE, x) + d1, z(d1, 0) - 0.1),
                (at(RIDGE, x) + d1, z(d1, 0) + up),
                (at(RIDGE, x) + d0, z(d0, 0) + up),
            ]

        if b.lod < 2:
            skin(-91.7, 73.6, light(2.6, 7.2, 0.42), 'glass-roof')
            skin(-91.7, 73.6, light(-7.4, -2.6, 0.42), 'glass-roof')
        skin(
            -91.7,
            73.6,
            lambda x: [
                (at(RIDGE, x) - 2.8, 461.8),
                (at(RIDGE, x) + 2.8, 461.8),
                (at(RIDGE, x) + 2.8, 463.25),
                (at(RIDGE, x), 464.15),
                (at(RIDGE, x) - 2.8, 463.25),
            ],
            'zinc',
        )
        if b.lod == 2:
            return
        for i in range(16):  # frames of steel: a post on each side and an arched girder between them
            if b.lod == 1 and i % 3:
                continue
            x = -106.6 + i * 12.98
            r, n, s = at(RIDGE, x), at(NORTH, x) - 1.6, at(SOUTH, x) + 1.6
            k = b.pick(8, 3)
            for y in (n, s):
                b.box(x - 0.22, y - 0.35, 446.6, x + 0.22, y + 0.35, 455.4, 'steel', top=False)
            low = lambda t: 453.2 + (460.4 - 453.2) * math.sin(math.pi * t) ** 0.7
            pt = [(s + (n - s) * j / (2 * k), low(j / (2 * k))) for j in range(2 * k + 1)]
            for (y0, z0), (y1, z1) in zip(pt, pt[1:]):
                b.beam((x, y0, z0), (x, y1, z1), 0.22, 0.32, 'steel', caps=False)
