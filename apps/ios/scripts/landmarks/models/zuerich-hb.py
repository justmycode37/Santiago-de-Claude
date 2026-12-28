"""Zürich Hauptbahnhof: Wanner's hall of 1871 with its triumphal arch towards Bahnhofstrasse, the cross hall and the train shed of 1933 (Fietz & Leuthold),
the north wing of 1990 (Schneebeli) and the roofs beside the tracks of 1997 (Meili Peter, Knapkiewicz & Fickert).

Measured: swissSURFACE3D 2024 (every roof, cornice and top to about 5 cm), swissBUILDINGS3D 3.0, SWISSIMAGE 2025. Arches, windows and columns were read off
photos straightened onto the walls (views/zuerich-hb.json has their addresses, authors and licences). Not seen by any of these, so plain: the hall's west
wall over the cross hall, the west side of the south wing, how the shed's columns stand on the platforms.
Frame: the middle of the hall; x along it towards the Limmat (east), y towards the Landesmuseum. The triumphal arch stands on x = 0, the hall's bays are 18 m."""

import math
import numpy as np
from shapely.geometry import Polygon
from kit.build import Opening as O, offset, rect

S, Z, C = 'molasse', 'zinc', 'concrete'
FOOT = 406.5
W, E, Y = -65.6, 64.9, 22.45  # the hall's walls
VALLEY, SLOPE, BOW = (
    429.65,
    0.411,
    0.0058,
)  # its roof: valley at y = 0, rise to the ridge, fall towards the eaves (BOW · y²)
IGNORE = [
    (
        [(x - 0.35, y - 0.35), (x + 0.35, y - 0.35), (x + 0.35, y + 0.35), (x - 0.35, y + 0.35)],
        433.7,
        441,
        'a flagpole: too thin for the scan, which has only its foot',
    )
    for x, y in ((63.1, 22.75), (63.05, -22.7))
] + [
    (
        rect(-1.6, -63.4, 1.6, -60.7),
        428.6,
        438,
        'the flagpole behind Helvetia is too thin for the scan; she herself stands 430.9 high in it and in the model',
    ),
    (rect(5.0, -63.2, 7.2, -61.2), 427.6, 436, 'a flagpole on the arch, too thin for the scan'),
    (rect(-7.2, -63.2, -5.0, -61.2), 427.6, 436, 'a flagpole on the arch, too thin for the scan'),
    (
        rect(-375.6, -3.2, -371.7, 1.0),
        412.6,
        418,
        'the open boarding of a lift shaft that was being built against the west end of the shed',
    ),
]
GUTTERS = [-54.45, -36.25, -18.5, -0.95, 16.75, 34.15, 51.75]  # the glazed gutters of the shed


def build(b):
    if b.lod == 2:
        far(b)
        return
    hall(b)
    portico(b)
    east_wings(b)
    south(b)
    lifts(b)
    north(b)
    cross_hall(b)
    shed(b)
    side_roofs(b)


def far(b):
    """The far level: the same masses, each as simple as can be."""
    with b.part('hall'):
        b.prism(rect(W, -Y, E, Y), FOOT, 426.6, S)
        half = [(-5.5, 418.6), (5.5, 418.6), (3.6, 422.8), (0, 424.1), (-3.6, 422.8)]
        for y in (-8.75, 8.75):
            b.face([(E + 0.05, y + d, z) for d, z in half], 'glass')
        for s in (-1, 1):
            y0, y1 = sorted((s * 20.6, s * 24.65))
            b.box(60.75, y0, FOOT, 65.15, y1, 427.2, S)
            y0, y1 = sorted((s * 21.1, s * 24.2))
            b.box(61.4, y0, 427.2, 64.7, y1, 433.3, S)
            f = lambda x: z_roof(x, 21.95) - 0.02
            xs = [W] + [9 * k for k in range(-7, 7)] + [61.4]
            b.face(
                ([(W, s * 21.95, 426.5), (61.4, s * 21.95, 426.5)] + [(x, s * 21.95, f(x)) for x in xs[::-1]])[::-s], S
            )
        slab(
            b,
            [(-21.2, 426.6), (21.2, 426.6), (21.2, 428.7), (12, 429.85), (0, 430.7), (-12, 429.85), (-21.2, 428.7)],
            62.9,
            64.9,
            S,
        )
        b.box(63.1, -1.6, 428, 65.0, 1.6, 433.0, S)
        ys = [-21.95, 0, 21.95]
        zr = lambda x, y: z_roof(x, y) - (0 if y else 0.35)
        xs = [W - 0.1] + [9 * k for k in range(-7, 8)]
        n = len(ys)
        b.face([(W, y, zr(W, y) - 0.02) for y in ys] + [(W, 21.95, 426.5), (W, -21.95, 426.5)], S)
        for x, u in zip(xs, xs[1:]):
            v = [(p, y, zr(p, y)) for y in ys for p in (x, u)]
            b.add(
                v,
                [t for i in range(n - 1) for t in ((2 * i, 2 * i + 1, 2 * i + 3), (2 * i, 2 * i + 3, 2 * i + 2))],
                'slate',
                30,
            )
    with b.part('portico'):
        b.box(64.8, -31.2, FOOT, 72.6, 31.2, 416.9, S)
        for v, w, h in ARCHES:
            b.face(
                [
                    (72.65, v - w / 2, 407),
                    (72.65, v + w / 2, 407),
                    (72.65, v + w / 2, 414.1),
                    (72.65, v - w / 2, 414.1),
                ],
                'dark',
            )
        b.box(47.6, -30.8, FOOT, 64.9, -Y, 417.1, S, top=Z)
        b.box(40.5, -41.5, FOOT, 47.7, -30.8, 416.7, S, top=Z)
        b.box(46.8, Y, FOOT, 64.9, 30.8, 417.0, S, top=Z)
        b.box(46.8, 30.8, FOOT, 52.5, 51.3, 416.5, S, top=Z)
    with b.part('south wing'):
        for s in (-1, 1):
            x0, x1 = sorted((s * 12.0, s * 40.9))
            b.face([(x0, -59.1, FOOT), (x1, -59.1, FOOT), (x1, -59.1, 420.7), (x0, -59.1, 420.7)], S)
            b.face([(x0, -59.1, 420.7), (x1, -59.1, 420.7), (x1, -52.4, 422.6), (x0, -52.4, 422.6)], Z)
            b.face([(x0, -52.4, 422.6), (x1, -52.4, 422.6), (x1, -46.7, 422.3), (x0, -46.7, 422.3)], Z)
            x0, x1 = sorted((s * 11.6, s * 41.45))
            b.box(x0, -46.75, FOOT, x1, -27.4, 424.3, 'glass', top='green-roof')
            x0, x1 = sorted((s * 40.75, s * 56.85))
            u0, u1 = sorted((s * 47.35, s * 50.95))
            b.prism(rect(x0, -62.7, x1, -41.4), FOOT, 422.9, S, top=False)
            b.hull(
                [(x, y, 422.9) for x in (x0, x1) for y in (-62.7, -41.4)]
                + [(x, y, 425.3) for x in (u0, u1) for y in (-57.1, -46.9)],
                Z,
            )
        b.box(-11.7, -46.8, FOOT, 11.7, -26.1, 425.03, 'steel', top='green-roof')
        b.box(-41.4, -27.4, FOOT, 41.4, -Y, 416.95, S, top=Z)
        b.box(-12.3, -63.4, FOOT, 12.3, -46.8, 423.4, S)
        b.hull([(x, y, 423.4) for x in (-11.4, 11.4) for y in (-62.4, -42)] + [(0, -62.4, 427), (0, -51.7, 427)], Z)
        b.box(-7.3, -63.9, 423.4, 7.3, -57.9, 427.4, S)
        b.hull([(x, y, 427.4) for x in (-3, 3) for y in (-63, -61.9)] + [(0, -62.6, 430.9)], S)
        b.face(
            [
                (x, -63.45, z)
                for x, z in (
                    (-3.6, 407),
                    (3.6, 407),
                    (3.6, 416.2),
                    (2.5, 418.8),
                    (0, 419.85),
                    (-2.5, 418.8),
                    (-3.6, 416.2),
                )
            ],
            'dark',
        )
        b.box(-63.6, -44.2, FOOT, -60.15, -36.3, 432.8, 'white-metal', top=Z)
        b.box(-65.8, -44, FOOT, -41.4, -Y, 417.0, S, top=Z)
    with b.part('north wing'):
        x0, x1 = -67.4, 47.45
        roof = [WAVE[i] for i in (0, 4, 7, 9, 12)]
        along(b, x0, x1, [(58.7, 423.1), *roof[::-1], (23.35, 419.0)], Z)
        for x, k in ((x1, 1), (x0, -1)):
            b.face([(x, 23.35, FOOT), (x, 58.7, FOOT), *[(x, y, z) for y, z in roof[::-1]]][::k], C)
        b.face([(x1, 58.65, FOOT), (x0, 58.65, FOOT), (x0, 58.65, 423.2), (x1, 58.65, 423.2)], 'glass')
        b.face([(x0, 23.35, FOOT), (x1, 23.35, FOOT), (x1, 23.35, 419.0), (x0, 23.35, 419.0)], C)

    with b.part('cross hall'):
        across(
            b,
            -54.8,
            52.7,
            [
                (-89.6, FOOT),
                (-89.6, 416.6),
                (-85.3, 420.03),
                (-81.9, 420.3),
                (-78.05, 422.65),
                (-74.3, 420.3),
                (-70.6, 420.05),
                (-67.1, 417.6),
                (-67.1, FOOT),
            ],
            ['steel', 'gravel', 'gravel', 'glass-roof', 'glass-roof', 'gravel', Z, 'steel'],
            caps='glass',
        )
        b.flat(rect(-67.2, -46.4, -65.6, 52.0), 417.6, Z)
    with b.part('train shed'):
        x0, x1, low = -371.9, -89.5, 412.5
        edge = [-55.45] + [g + d for g in GUTTERS for d in (-2.2, 2.2)][1:-1] + [52.0]
        for i, (y, v) in enumerate(zip(edge, edge[1:])):
            if i % 2 == 0:
                b.flat(rect(x0, y, x1, v), 415.95, 'glass-roof')
                continue
            m = (y + v) / 2
            b.face([(x0, y, 415.95), (x1, y, 415.95), (x1, m, 416.7), (x0, m, 416.7)], 'gravel')
            b.face([(x0, m, 416.7), (x1, m, 416.7), (x1, v, 415.95), (x0, v, 415.95)], 'gravel')
            b.face([(x1, y, 415.95), (x1, v, 415.95), (x1, m, 416.7)], 'steel')
            b.face([(x0, v, 415.95), (x0, y, 415.95), (x0, m, 416.7)], 'steel')
        b.prism(rect(x0, -55.45, x1, 52.0), low, 415.95, 'steel', top=False, bottom=True)
        along(
            b,
            -304.8,
            -67.45,
            [(52.0, low), (61.1, low), (67.6, 414.9), (61.1, 416.45), (52.0, 415.95)],
            Z,
            caps=Z,
            closed=False,
        )
        along(b, -304.8, -67.45, [(60.95, 416.0), (70.3, 417.4), (60.95, 418.17)], Z, caps=Z)
        along(
            b,
            -333.6,
            -66.9,
            [(-55.45, 415.95), (-64.6, 416.88), (-67.6, 414.9), (-61.1, low), (-55.45, low)],
            Z,
            caps=Z,
        )
        along(b, -286.7, -66.9, [(-74.35, 418.1), (-64.45, 416.6), (-64.45, 418.78)], Z, caps=Z)
        b.box(-333.2, -92.25, 418.1, -286.15, -64.45, 419.1, Z, bottom=True)


# --- helpers


def along(b, x0, x1, prof, mat, caps=None, tone=None, closed=True):
    """A cross-section [(y, z)] (counter-clockwise seen from the east) drawn from x0 to x1."""
    n = len(prof)
    for i in range(n if closed else n - 1):
        (y, z), (v, w) = prof[i], prof[(i + 1) % n]
        b.face([(x0, y, z), (x1, y, z), (x1, v, w), (x0, v, w)][::-1], mat, tone=tone)
    if caps:
        b.face([(x1, y, z) for y, z in prof], caps, tone=tone)
        b.face([(x0, y, z) for y, z in prof[::-1]], caps, tone=tone)


def across(b, y0, y1, prof, mats, caps=None):
    """The same with a cross-section [(x, z)] from west to east, open below, drawn from y0 to y1."""
    for i, ((x, z), (u, w)) in enumerate(zip(prof, prof[1:])):
        b.face([(x, y0, z), (u, y0, w), (u, y1, w), (x, y1, z)], mats[i] if isinstance(mats, (list, tuple)) else mats)
    if caps:
        for y, k in ((y0, 1), (y1, -1)):
            b.face([(prof[0][0], y, FOOT), (prof[-1][0], y, FOOT), *[(x, y, z) for x, z in prof[::-1]]][::k], caps)


def tube(b, x0, x1, y0, y1, z0, z1, mat):
    """A box between two others, without its ends."""
    along(b, x0, x1, [(y0, z0), (y1, z0), (y1, z1), (y0, z1)], mat)


def arcade(b, a, c, z0, z1, ops, thick, mat=S):
    """A wall of open arches with its inner side (from the middle level on the openings are dark panes)."""
    if b.lod:
        b.wall(a, c, z0, z1, mat, [O(u, z, w, h, sh, 0.3, 'dark') for u, z, w, h, sh in ops])
        return
    P, l = b.on_wall(a, c)
    b.wall(a, c, z0, z1, mat, [O(u, z, w, h, sh, thick, None, frame=(0.32, 0.08), foot=True) for u, z, w, h, sh in ops])
    b.wall(
        P(l, 0, -thick),
        P(0, 0, -thick),
        z0,
        z1,
        mat,
        [O(l - u, z, w, h, sh, 0, None, foot=True) for u, z, w, h, sh in ops],
    )


# --- the hall of 1871

EAST = [
    (60.75, -24.65),
    (65.15, -24.65),
    (65.15, -20.5),
    (64.6, -20.5),
    (64.6, -16.2),
    (E, -16.2),
    (E, -2.2),
    (65.15, -2.2),
    (65.15, 2.2),
    (E, 2.2),
    (E, 16.2),
    (64.6, 16.2),
    (64.6, 20.5),
    (65.15, 20.5),
    (65.15, 24.65),
    (60.75, 24.65),
]
BIG, SMALL = (
    dict(z=418.6, w=11.0, h=5.5, shape='arch', depth=0.7, frame=(0.75, 0.12)),
    dict(z=418.5, w=2.5, h=5.4, shape='arch', depth=0.6, frame=(0.45, 0.1)),
)
SLIT = [dict(z=z, w=0.5, h=1.35, shape='arch', depth=0.35) for z in (420.5, 423.05)]


def z_roof(x, y):
    d = abs((x + 9) % 18 - 9)
    return VALLEY + SLOPE * (9 - d) - BOW * y * y


def hall(b):
    ring = [(W, -Y), (60.75, -Y), *EAST, (60.75, Y), (W, Y)]
    with b.part('hall'):
        for a, c in zip(ring, ring[1:] + ring[:1]):
            l = math.dist(a, c)
            ops = []
            if a[0] == c[0] and a[0] > 0:  # the front to the Limmat
                at = lambda y, k: O(y - a[1], **k)
                if l > 13:
                    ops = [at(math.copysign(8.75, a[1] + c[1]), BIG)]
                elif abs(a[1] + c[1]) < 0.1:
                    ops = [at(0, SMALL)]
                elif a[0] == 64.6:
                    ops = [at(math.copysign(18.5, a[1]), SMALL)]
                elif l > 4:
                    ops = [at(math.copysign(22.65, a[1]), q) for q in SLIT]
            elif abs(a[1]) == 24.65 and l > 4:
                ops = [O(l / 2, **q) for q in SLIT]
            elif l > 60:
                u = (lambda x: x - a[0]) if c[0] > a[0] else (lambda x: a[0] - x)
                ops = [O(u(18 * k), **BIG) for k in range(-3, 4)] + [
                    O(u(18 * k + 9), 418.9, 1.8, 4.6, 'arch', 0.5, frame=(0.35, 0.08)) for k in range(-3, 3)
                ]
            b.wall(a, c, FOOT, 425.6, S, ops)
            if l > 60 and b.lod < 2:
                for k in range(-3, 3):
                    for d in (-2.0, 2.0):
                        b.block(a, c, u(18 * k + 9 + d) - 0.5, u(18 * k + 9 + d) + 0.5, 416.5, 425.7, 0.35, S)
        if b.lod == 0:  # the posts of the great windows
            for y in (-8.75, 8.75):
                for d in (-1.75, 1.75):
                    b.box(64.26, y + d - 0.14, 418.6, 64.55, y + d + 0.14, 423.7, 'steel')
            for y in (-Y + 0.55, Y - 0.55):
                for k in range(-3, 4):
                    for d in (-1.75, 1.75):
                        b.box(18 * k + d - 0.14, y - 0.17, 418.6, 18 * k + d + 0.14, y + 0.17, 423.7, 'steel')
            for y in (-14.35, -3.3, 3.3, 14.35):
                b.add(*disc(64.97, y, 424.05, 0.6, 0.16), S, 50)
        b.sweep(
            ring,
            [
                (-0.05, 425.3),
                (0.15, 425.3),
                (0.18, 425.6),
                (0.3, 425.65),
                (0.38, 426.15),
                (0.85, 426.2),
                (0.95, 426.6),
                (-0.05, 426.64),
            ],
            S,
            least=0.3,
        )
        if b.lod == 0:
            top = ring[1:-1]
            for path, closed in ((ring, True),):
                for a, c in zip(path, path[1:] + path[:1]):
                    P, l = b.on_wall(a, c)
                    n = int(l / 1.2)
                    if a[0] == W and c[0] == W:
                        continue
                    for i in range(n):
                        u = (i + 0.5) * l / n
                        b._block(P, u - 0.17, u + 0.17, 425.68, 426.18, 0.78, S)
        b.flat(ring, 426.6, S)
        b.box(-65.9, -Y - 0.05, 426.6, W + 0.5, Y + 0.05, 427.7, S)
        front = [(61.0, -25.05), (65.6, -25.05), (65.6, 25.05), (61.0, 25.05)]
        b.balustrade(front, 426.6, 1.08, S, closed=False, posts=3.6)
        if b.lod == 1:
            b.sweep(front, [(-0.3, 426.6), (0, 426.6), (0, 427.65), (-0.3, 427.65), (-0.3, 426.6)], S, closed=False)
    hall_roof(b)
    gables(b)
    front_attic(b)


def disc(x, y, z, r, d, n=10):
    """A shallow boss on a wall that looks east."""
    v = (
        [(x, y + r * math.cos(math.tau * i / n), z + r * math.sin(math.tau * i / n)) for i in range(n)]
        + [
            (x + d, y + r * 0.6 * math.cos(math.tau * i / n), z + r * 0.6 * math.sin(math.tau * i / n))
            for i in range(n)
        ]
        + [(x + d, y, z)]
    )
    return v, [
        t for i in range(n) for j in ((i + 1) % n,) for t in ((i, j, n + j), (i, n + j, n + i), (n + i, n + j, 2 * n))
    ]


def hall_roof(b):
    ys = np.linspace(-21.95, 21.95, b.pick(15, 7, 5))
    xs = [-65.63] + [v for k in range(-4, 4) for v in (18 * k + 9, 18 * k + 18)][:-1] + [63.6]
    xs = sorted(x for x in xs if -65.8 < x < 63.7)
    with b.part('roof of the hall'):
        b.face([(-65.62, y, z_roof(-65.62, y)) for y in ys] + [(-65.62, 21.95, 427.5), (-65.62, -21.95, 427.5)], S)
        for x, u in zip(xs, xs[1:]):
            v = [(p, y, z_roof(p, y)) for y in ys for p in (x, u)]
            n = len(ys)
            b.add(
                v,
                [t for i in range(n - 1) for t in ((2 * i, 2 * i + 1, 2 * i + 3), (2 * i, 2 * i + 3, 2 * i + 2))],
                'slate',
                30,
            )
        ym = np.linspace(-16, 16, b.pick(11, 5, 3))
        n = len(ym)
        for k in range(-3, 4):  # the raised lights along the ridges, dark under their eaves
            x = 18 * k
            h = 3.1
            top = lambda d, y: z_roof(x + d, y) + (0.5 if abs(d) > 1 else 0.68)
            m = b.pick(2.75, 3.1, 3.1)
            v = [(x + d, y, top(d, y)) for y in ym for d in (-h, 0, h)]
            b.add(
                v,
                [
                    t
                    for i in range(n - 1)
                    for j in (0, 1)
                    for t in ((3 * i + j, 3 * i + j + 1, 3 * i + j + 4), (3 * i + j, 3 * i + j + 4, 3 * i + j + 3))
                ],
                'slate',
                30,
            )
            for s in (-1, 1):
                if b.lod == 0:
                    v = [(x + s * h, y, top(h, y) - q) for y in ym for q in (0.16, 0)]
                    f = [
                        t for i in range(n - 1) for t in ((2 * i, 2 * i + 2, 2 * i + 3), (2 * i, 2 * i + 3, 2 * i + 1))
                    ]
                    b.add(v, f if s > 0 else [t[::-1] for t in f], 'slate', 30)
                    v = [(x + s * d, y, top(h, y) - 0.16) for y in ym for d in (m, h)]
                    f = [
                        t for i in range(n - 1) for t in ((2 * i, 2 * i + 2, 2 * i + 3), (2 * i, 2 * i + 3, 2 * i + 1))
                    ]
                    b.add(v, f if s > 0 else [t[::-1] for t in f], 'dark', 30)
                v = [
                    (x + s * m, y, z)
                    for y in ym
                    for z in (z_roof(x + m, y) - 0.1, top(m, y) - (0.1 if b.lod == 0 else 0))
                ]
                f = [t for i in range(n - 1) for t in ((2 * i, 2 * i + 2, 2 * i + 3), (2 * i, 2 * i + 3, 2 * i + 1))]
                b.add(v, f if s > 0 else [t[::-1] for t in f], 'dark', 30)
                y = 16 * s
                p = [
                    (x - h, y, z_roof(x - h, y) - 0.1),
                    (x, y, z_roof(x, y) - 0.1),
                    (x + h, y, z_roof(x + h, y) - 0.1),
                    (x + h, y, top(h, y)),
                    (x, y, top(0, y)),
                    (x - h, y, top(-h, y)),
                ]
                b.face(p if s < 0 else p[::-1], 'slate')


def gables(b):
    """The little gables over the bays, each with a round window, and the pieces of balustrade between them."""
    with b.part('gables'):
        for s in (-1, 1):
            y = 21.9
            f = lambda x: z_roof(x, y) - 0.12
            for k in range(-3, 4):
                x0, x1 = max(-65.6, 18 * k - 9), min(60.9 if k == 3 else 99, 18 * k + 9)
                x = 18 * k
                a, c = ((x0, -y), (x1, -y)) if s < 0 else ((x1, y), (x0, y))
                u = abs(x - a[0])
                l = x1 - x0
                b.wall(a, c, 426.55, min(f(x0 + 1e-6), f(x1 - 1e-6)) - 0.02, S)
                zb = min(f(x0 + 1e-6), f(x1 - 1e-6)) - 0.02
                b.wall(
                    a,
                    c,
                    zb,
                    zb + 0.02,
                    S,
                    [O(u, 427.75, 1.5, 1.5, 'round', 0.45, frame=(0.28, 0.1))] if b.lod < 2 else [],
                    gable=[(l, f(c[0] - 1e-6 * (c[0] - a[0]))), (u, f(x)), (0, f(a[0] + 1e-6 * (c[0] - a[0])))],
                )
                if b.lod < 2:  # raking cornices
                    for q in (x0, x1):
                        m = [
                            (p, s * (y + d), f(p) + h)
                            for p in (q + (1e-6 if q == x0 else -1e-6), x)
                            for d in (-0.15, 0.55)
                            for h in (-0.26, 0.2)
                        ]
                        b.hull(m, S)
            for k in range(-4, 3):
                x = 18 * k + 9
                x0 = max(x, W + 2.2)
                if k > -4 and b.lod < 2:
                    for d in (-2.3, 2.3):
                        b.box(x + d - 0.3, s * 22.95 - 0.35, 426.55, x + d + 0.3, s * 22.95 + 0.35, 427.85, S)
                    b.balustrade([(x - 2.0, s * 23.0), (x + 2.0, s * 23.0)], 426.6, 1.08, S, closed=False, posts=9)


def slab(b, prof, x0, x1, mat):
    """An upright plate of outline [(y, z)] (counter-clockwise seen from the east) between x0 and x1."""
    along(b, x0, x1, prof, mat, caps=mat)


def front_attic(b):
    with b.part('front to the Limmat'):
        arc = [(15.7, 429.3), (12, 429.85), (8, 430.28), (4.5, 430.55), (1.9, 430.66)]
        arc = arc if b.lod == 0 else [arc[0], arc[2], arc[4]]
        prof = [(1.5, 426.5), (21.2, 426.5), (21.2, 428.7), (16.2, 428.7), (16.2, 429.25), *arc[:-1], (1.5, 430.68)]
        slab(b, prof, 62.9, 64.2, S)
        slab(b, [(-y, z) for y, z in prof[::-1]], 62.9, 64.2, S)
        if b.lod < 2:
            for s in (-1, 1):
                for (y, z), (v, w) in zip(arc, arc[1:]):
                    b.hull(
                        [(x, s * p, q + h) for x in (62.8, 64.5) for p, q in ((y, z), (v, w)) for h in (-0.22, 0.06)], S
                    )
                b.box(62.9, s * 15.7 - 0.85, 429.05, 64.65, s * 15.7 + 0.85, 429.45, S, bottom=True)
                b.statue(63.8, s * 15.5, 429.45, 1.7, S, 90 - s * 40, seated=True)
        # the bell gable in the middle
        b.box(63.1, -1.55, 426.6, 64.75, 1.55, 427.7, S)
        lantern(b, 63.1, -1.55, 64.75, 1.55, 427.7, 432.3, 1.6, 3.8, ends=True)
        if b.lod == 0:
            b.face(
                [(63.62, -0.95, 427.75), (63.62, 0.95, 427.75), (63.62, 0.95, 429.93), (63.62, -0.95, 429.93)], S
            )  # what one sees through the arch: the gable of the hall's roof
            for z, r in ((428.4, 0.62), (430.0, 0.45)):
                b.lathe(
                    63.9,
                    0,
                    [(0, z), (r, z), (r * 0.72, z + r * 0.8), (r * 0.45, z + r * 1.5), (0, z + r * 1.65)],
                    'bronze',
                    12,
                )
            for z in (429.4, 430.7):
                b.box(63.8, -0.8, z, 64.0, 0.8, z + 0.15, 'steel', bottom=True)
        b.hull(
            [
                (x, y, z)
                for x in (62.8, 65.1)
                for y, z in ((-2.0, 432.3), (2.0, 432.3), (-2.0, 432.68), (2.0, 432.68), (0, 433.4))
            ],
            S,
        )
        for s in (-1, 1):  # the towers
            y0, y1 = sorted((s * 21.2, s * 24.15))
            b.box(61.5, y0, 426.6, 64.6, y1, 429.1, S)
            lantern(b, 61.5, y0, 64.6, y1, 429.1, 432.2, 1.05, 2.25)
            t = rect(61.45, y0 - 0.05, 64.65, y1 + 0.05)
            b.cornice(t, 432.6, 0.42, 0.5, S)
            b.prism(offset(t, 0.12), 432.3, 433.3, S, bottom=True)
            b.lathe(63.1, s * 22.7, [(0.11, 433.1), (0.06, 440.3)], 'white-metal', 6)


def lantern(b, x0, y0, x1, y1, z0, z1, w, h, ends=False):
    """An open little house of four piers and round arches (ends: open only to the east and west)."""
    p = rect(x0, y0, x1, y1)
    t = 0.55
    q = offset(p, -t)
    sill = z0 + 0.12
    for i in range(4):
        a, c = p[i], p[(i + 1) % 4]
        l = math.dist(a, c)
        shut = ends and a[0] != c[0]
        op = (
            []
            if shut
            else [
                O(
                    l / 2,
                    sill,
                    w,
                    h,
                    'arch',
                    t if b.lod == 0 else 0.3,
                    None if b.lod == 0 else 'dark',
                    frame=(0.2, 0.06),
                )
            ]
        )
        b.wall(a, c, z0, z1, S, op)
        if b.lod == 0:
            a, c = q[(i + 1) % 4], q[i]
            l = math.dist(a, c)
            b.wall(a, c, z0, z1, S, [] if shut else [O(l / 2, sill, w, h, 'arch', 0, None)])
    if b.lod == 0:
        b.flat(q, sill, S)
        b.flat(q, sill + h + 0.15, S, up=False)


# --- the portico to the Limmat and the low wings

ARCHES = (
    [(0, 3.0, 6.7)]
    + [(s * y, 2.66, 6.5) for y in (4.55, 8.35, 12.15) for s in (-1, 1)]
    + [(s * 18.4, 3.45, 6.75) for s in (-1, 1)]
    + [(s * y, 2.6, 6.5) for y in (24.4, 28.15) for s in (-1, 1)]
)


def portico(b):
    x, y = 72.3, 30.95
    z = 407.9
    e, k = x - 0.6, 22.3  # its ends stand back a little
    with b.part('portico'):
        path = [(E, -y), (e, -y), (e, -k), (x, -k), (x, k), (e, k), (e, y), (E, y)]
        inner = [(E, -y + 0.05), (e - 0.05, -y + 0.05), (e - 0.05, y - 0.05), (E, y - 0.05)]
        for s in (-1, 1):
            v, w = sorted((s * 24.6, s * 30.6))
            b.face([(E, v, FOOT), (E, w, FOOT), (E, w, 416.72), (E, v, 416.72)], S)
            v, w = sorted((s * 30.6, s * y))
            b.face([(E, w, FOOT), (E, v, FOOT), (E, v, 416.72), (E, w, 416.72)], S)
        arcade(b, path[0], path[1], FOOT, 416.0, [(3.8, z, 3.4, 6.7, 'arch')], 1.1)
        arcade(b, path[6], path[7], FOOT, 416.0, [(e - E - 3.8, z, 3.4, 6.7, 'arch')], 1.1)
        for i in (1, 3, 5):
            p, q = path[i], path[i + 1]
            arcade(
                b,
                p,
                q,
                FOOT,
                416.0,
                [(v - p[1], z, w, h, 'arch') for v, w, h in sorted(ARCHES) if p[1] < v < q[1]],
                1.1,
            )
        for i in (2, 4):
            b.wall(path[i], path[i + 1], FOOT, 416.0, S)
        if b.lod == 0:
            b.flat(rect(E, -y + 0.05, e - 0.05, y - 0.05), z + 0.02, 'paving')
            b.flat(rect(e - 0.05, -k + 0.05, x - 0.05, k - 0.05), z + 0.02, 'paving')
            b.flat(rect(E, -y + 0.5, x - 0.5, y - 0.5), 415.4, S, up=False)
            for v, w in ((0, 3.2), (-8.75, 3.0), (8.75, 3.0), (-17.5, 2.4), (17.5, 2.4)):
                b.face(
                    [
                        (E + 0.32, v - w / 2, z),
                        (E + 0.32, v + w / 2, z),
                        (E + 0.32, v + w / 2, 412.6),
                        (E + 0.32, v - w / 2, 412.6),
                    ],
                    'glass',
                )
        for v, p, q in ((-30.0, 1, 2), (-21.4, 3, 4), (-15.0, 3, 4), (15.0, 3, 4), (21.4, 3, 4), (30.0, 5, 6)):
            b.block(path[p], path[q], v - path[p][1] - 0.75, v - path[p][1] + 0.75, FOOT, 415.5, 0.22, S)
        b.sweep(
            path,
            [(-0.05, 415.35), (0.24, 415.4), (0.28, 415.75), (0.72, 415.8), (0.8, 416.18), (-0.3, 416.2)],
            S,
            closed=False,
        )
        r = [
            (px, py + (0.45 if py > 0 else -0.45)) if px == E else (px + 0.45, py + (0.45 if py > 0 else -0.45))
            for px, py in path
        ]
        up = lambda px: 416.75 - 0.33 * (px - E) / (x + 0.45 - E)
        b.face([(px, py, up(px)) for px, py in r], Z)
        [b.face([(*p, 416.15), (*q, 416.15), (*q, up(q[0])), (*p, up(p[0]))], Z) for p, q in zip(r, r[1:])]
        rail = [
            (66.6, -y - 0.1),
            (e + 0.2, -y - 0.1),
            (e + 0.2, -k - 0.1),
            (x + 0.2, -k - 0.1),
            (x + 0.2, k + 0.1),
            (e + 0.2, k + 0.1),
            (e + 0.2, y + 0.1),
            (66.6, y + 0.1),
        ]
        b.balustrade(rail, 416.18, 1.0, S, closed=False, posts=3.8)
        if b.lod == 1:
            b.sweep(rail, [(-0.3, 416.2), (0, 416.2), (0, 417.18), (-0.3, 417.18), (-0.3, 416.2)], S, closed=False)
        if b.lod < 2:
            for v in (-30.6, -21.9, -15.65, 15.65, 21.9, 30.6):
                d = e if abs(v) > k else x
                b.box(d - 0.15, v - 0.4, 416.2, d + 0.6, v + 0.4, 417.9, S)
    with b.part('clock of the portico'):
        if b.lod < 2:
            b.box(x - 0.2, -2.7, 416.2, x + 0.55, 2.7, 417.45, S)
            b.hull(
                [
                    (px, r * math.cos(t), 417.5 + r * math.sin(t))
                    for px in (x - 0.2, x + 0.6)
                    for r in (1.15,)
                    for t in np.linspace(0, math.pi, 9)
                ]
                + [(px, py, 416.3) for px in (x - 0.2, x + 0.6) for py in (-1.15, 1.15)],
                S,
            )
            b.clock((x + 0.6, -5), (x + 0.6, 5), 5, 417.35, 0.72)
            for s in (-1, 1):
                b.statue(x + 0.2, s * 1.35, 417.9, 1.75, 'bronze', 90 + s * 25, seated=True)
            b.lathe(
                x + 0.1,
                0,
                [(0.35, 418.5), (0.3, 419.0), (0.16, 419.2), (0.2, 420.0), (0.3, 420.6), (0, 420.75)],
                'gold',
                10,
            )


def east_wings(b):
    """The low wings beside the portico: towards the square, and the gatehouse towards the bridge."""
    pair = lambda u, z=413.0: [O(u + d, z, 0.8, 1.7, 'rect', 0.25, frame=(0.14, 0.05)) for d in (-0.6, 0.6)]
    low = lambda u, w=1.35, h=3.4: O(u, 408.2, w, h, 'arch', 0.35, frame=(0.2, 0.06))
    with b.part('wing towards the square'):
        b.wall((47.6, -30.6), (E, -30.6), FOOT, 415.7, S, [low(u, 1.6, 4.7) for u in (2.2, 5.3, 8.4, 11.5, 14.6)])
        b.wall((47.6, -41.5), (47.6, -30.6), FOOT, 415.7, S, [low(u, 2.1, 5.3) for u in (3.6, 7.4)])
        b.cornice([(47.6, -41.5), (47.6, -30.6), (E, -30.6)], 416.2, 0.4, 0.5, S, closed=False)
        b.face([(47.55, -30.95, 416.24), (E, -30.95, 416.24), (E, -Y, 418.0), (47.55, -Y, 418.0)], Z)
        b.face([(E, -30.95, 416.0), (E, -Y, 416.0), (E, -Y, 418.0), (E, -30.95, 416.24)], S)
        b.face([(40.5, -41.5, 417.0), (47.55, -41.5, 416.24), (47.55, -30.95, 416.24), (40.5, -30.95, 417.0)], Z)
        b.face([(40.5, -30.95, 417.0), (47.55, -30.95, 416.24), (47.55, -Y, 418.0), (40.5, -Y, 418.0)], Z)
    with b.part('gatehouse to the bridge'):
        x, y0, y1 = 52.3, 30.6, 51.2
        b.wall(
            (E, y0),
            (x, y0),
            FOOT,
            415.7,
            S,
            [low(u) for u in (3.0, 6.6, 10.2)] + [q for u in (3.0, 6.6, 10.2) for q in pair(u)],
        )
        b.wall(
            (x, y0),
            (x, y1),
            FOOT,
            415.7,
            S,
            [low(2.0), low(5.4), low(18.6)]
            + pair(2.0)
            + pair(5.4)
            + pair(18.6)
            + [O(12.6, 407.9, 3.6, 6.1, 'arch', 0.8, 'dark', frame=(0.4, 0.1))],
        )
        b.wall((x, y1), (46.7, y1), FOOT, 415.7, S)
        b.cornice([(E, y0), (x, y0), (x, y1), (46.7, y1)], 416.2, 0.45, 0.6, S, closed=False)
        b.flat(rect(46.8, 24.4, x, y1), 416.15, Z)
        b.face([(E, y0 + 0.35, 416.3), (x, y0 + 0.35, 416.3), (x, Y, 417.75), (E, Y, 417.75)], Z)
        b.face([(E, Y, 416.0), (E, y0 + 0.35, 416.0), (E, y0 + 0.35, 416.3), (E, Y, 417.75)], S)
        b.face([(x, y0 + 0.35, 416.25), (46.8, y0 + 0.35, 416.25), (46.8, Y, 417.75), (x, Y, 417.75)], Z)
        b.block((x, y0), (x, y1), 8.4, 16.8, FOOT, 415.2, 0.18, S) if b.lod == 2 else [
            b.block((x, y0), (x, y1), u, u + 1.0, FOOT, 415.4, 0.2, S) for u in (8.4, 15.8)
        ]
        b.box(x - 1.0, 38.9, 416.1, x + 0.35, 47.5, 417.0, S)
        for v in (40.3, 46.1):
            b.urn(x - 0.2, v, 417.0, 0.9, S)


# --- the south wing with the triumphal arch


def south(b):
    portal(b)
    f = 415.8
    for s in (-1, 1):
        wing(b, s)
        pavilion(b, s)
    with b.part('blocks behind the south wing'):
        for s in (-1, 1):
            x0, x1 = sorted((s * 11.6, s * 41.45))
            p = Polygon(rect(x0, -46.75, x1, -27.35))
            c0, c1 = sorted((s * 15.0, s * 21.05))
            hole = Polygon(rect(c0, -39.2, c1, -33.1))
            q = Polygon(rect(x0 + 0.15, -46.6, x1 - 0.15, -27.5))
            well = hole.buffer(0.06, join_style=2)
            b.prism(q.difference(well), FOOT, 424.0, 'glass')
            b.prism(p.difference(hole) if b.lod < 2 else p, 423.75, 424.3, 'steel', top='green-roof', bottom=True)
            if b.lod < 2:
                b.prism(Polygon(offset(rect(c0, -39.2, c1, -33.1), 0.8)).difference(hole), 424.2, 424.65, 'steel')
                b.flat(well, 420.35, 'glass-roof')
            b.box(x0, -52.5, 416, x1, -50.4, 421.0, 'steel', top=Z)
            b.box(x0, -50.45, 416, x1, -46.7, 423.65, 'steel', top=Z)
        b.box(-11.8, -40.5, FOOT, 11.8, -26.1, 425.03, 'steel', top='green-roof')
        b.box(-41.4, -27.4, FOOT, 41.4, -Y, 416.95, S, top=Z)
        if b.lod == 0:
            b.box(-1.4, -37.6, 425, 0.6, -34.5, 427.1, 'aluminium')
            for x, y in ((39.45, -31.0), (39.35, -35.0), (-39.75, -34.1), (-39.7, -37.6)):
                b.lathe(x, y, [(0.8, 424.2), (0.8, 426.1), (0.5, 426.4), (0, 426.45)], 'aluminium', 12, 30)
            b.box(-34.0, -46.0, 424.2, -33.2, -44.4, 425.9, 'aluminium')


def window(u, z=416.9, w=1.45, h=2.3):
    return O(u, z, w, h, 'rect', 0.35, frame=(0.26, 0.1), head='cornice')


def wing(b, s):
    x0, x1 = sorted((s * 12.1, s * 40.8))
    y = -59.0
    m = s * 26.3
    bays = [m + d for d in (-12.7, -9.7, -6.5, -3.3, 0, 3.3, 6.5, 9.7, 12.7)]
    with b.part('south wing'):
        b.wall(
            (x0, y),
            (x1, y),
            FOOT,
            419.9,
            S,
            [
                O(x - x0, 408.2, 2.8 if x == m else 2.05, 6.4 if x == m else 6.1, 'arch', 0.45, frame=(0.3, 0.08))
                for x in bays
            ]
            + [O(x - x0, 416.5, 1.6 if x == m else 1.35, 2.4, 'rect', 0.3, frame=(0.2, 0.08)) for x in bays],
        )
        b.band([(x0, y), (x1, y)], 415.75, 416.05, 0.2, S, closed=False)
        b.cornice([(x0, y), (x1, y)], 420.68, 0.6, 1.0, S, closed=False)
        b.face([(x0, -59.35, 420.66), (x1, -59.35, 420.66), (x1, -52.4, 422.7), (x0, -52.4, 422.7)], Z)
        b.face([(x1, -52.4, 422.7), (x1, -52.4, 420.9), (x0, -52.4, 420.9), (x0, -52.4, 422.7)], Z)
        if b.lod == 0:
            for d in (-14.2, -11.2, -8.1, -4.9, 4.9, 8.1, 11.2, 14.2):
                b.box(m + d - 0.3, -59.4, 420.6, m + d + 0.3, -58.95, 421.4, S)
            b.hull(
                [
                    (m + d, yy, z)
                    for yy in (-59.45, -59.0)
                    for d, z in ((-2.6, 420.6), (2.6, 420.6), (-2.2, 421.2), (2.2, 421.2), (0, 421.9))
                ],
                S,
            )


def pavilion(b, s):
    """The two-storey corner houses at both ends of the front to the square."""
    x0, x1 = sorted((s * 40.75, s * 56.85))
    y0, y1 = -62.7, -41.4
    p = rect(x0, y0, x1, y1)
    with b.part('corner pavilion'):
        for i in range(4):
            a, c = p[i], p[(i + 1) % 4]
            l = math.dist(a, c)
            us = [l / 2 + d for d in ((-4.5, 0, 4.5) if l < 17 else (-8.0, -3.7, 0, 3.7, 8.0))]
            b.wall(
                a,
                c,
                FOOT,
                421.0,
                S,
                [O(u, 408.2, 2.35, 6.0, 'arch', 0.45, frame=(0.3, 0.08)) for u in us]
                + [window(u) for u in us]
                + [O(u, 420.3, 1.3, 0.55, 'rect', 0.2) for u in us],
            )
        b.band(p, 415.75, 416.05, 0.2, S)
        b.cornice(p, 422.0, 0.7, 1.1, S, dentils=0.9)
        b.flat(offset(p, 0.1), 421.98, S)
        q = offset(p, 0.05)
        b.rings([[(x, y, z) for x, y in q] for z in (421.95, 422.92)], S)
        u0, u1 = sorted((s * 47.35, s * 50.95))
        t = rect(u0, -57.1, u1, -46.9)
        r = offset(p, -0.35)
        b.flat(Polygon(q).difference(Polygon(r)), 422.92, S)
        b.rings([[(x, y, 422.8) for x, y in r], [(x, y, 425.1) for x, y in t]], Z)
        b.prism(offset(t, 0.08), 424.95, 425.4, Z, top='glass-roof')
        for i in range(4):
            a, c = q[i], q[(i + 1) % 4]
            P, l = b.on_wall(r[i], r[(i + 1) % 4])
            b.face([P(l, 422.75), P(0, 422.75), P(0, 422.92), P(l, 422.92)], S)


def portal(b):
    w, y, f = 12.2, -63.3, -63.55
    front = [
        (-w, y),
        (-7.55, y),
        (-7.55, f - 0.5),
        (-3.95, f - 0.5),
        (-3.95, f),
        (3.95, f),
        (3.95, f - 0.5),
        (7.55, f - 0.5),
        (7.55, y),
        (w, y),
    ]
    body = [(-w, -41.0), (-w, y), (w, y), (w, -41.0)]
    with b.part('triumphal arch'):
        door = lambda u: [
            O(u, 408.1, 2.9, 6.6, 'arch', 1.2, 'dark', frame=(0.35, 0.1)),
            window(u),
            O(u, 420.62, 1.4, 0.55, 'rect', 0.2),
        ]
        b.wall((-w, y), (-7.55, y), FOOT, 421.5, S, door(w - 9.45))
        b.wall((7.55, y), (w, y), FOOT, 421.5, S, door(9.45 - 7.55))
        b.wall(
            (-7.55, f),
            (7.55, f),
            FOOT,
            421.5,
            S,
            [O(7.55, 408.1, 7.2, 11.75, 'arch', 2.6, 'dark', frame=(0.7, 0.16), foot=True)],
        )
        for s in (-1, 1):
            b.wall((s * w, y if s > 0 else -41.0), (s * w, -41.0 if s > 0 else y), FOOT, 421.5, S)
            b.wall((s * 7.55, f if s > 0 else y), (s * 7.55, y if s > 0 else f), FOOT, 421.5, S)
        if b.lod == 0:  # a glazed screen deep in the arch
            for x in (-1.8, 0, 1.8):
                b.box(x - 0.1, f + 2.3, 408.1, x + 0.1, f + 2.7, 419.0, 'steel')
            b.box(-3.66, f + 2.25, 415.9, 3.66, f + 2.7, 416.3, 'steel')
            b.hull(
                [
                    (x, yy, z)
                    for yy in (f - 0.35, f)
                    for x, z in ((-0.35, 419.75), (0.35, 419.75), (-0.5, 420.7), (0.5, 420.7))
                ],
                S,
            )
        for s in (-1, 1):
            b.band([(-w, y), (-7.55, y)] if s < 0 else [(7.55, y), (w, y)], 415.75, 416.05, 0.2, S, closed=False)
            b.box(min(s * 4.0, s * 7.5), f - 1.05, FOOT, max(s * 4.0, s * 7.5), f, 411.5, S)
            for x in (4.98, 6.5):
                b.column(s * x, f - 0.52, 411.5, 420.55, 0.47, S, 'corinthian', 14)
            if b.lod < 2:
                b.box(min(s * 4.0, s * 7.5), f - 0.95, 420.5, max(s * 4.0, s * 7.5), f, 421.65, S, bottom=True)
        b.face(
            [(w, -41.0, FOOT), (-w, -41.0, FOOT), (-w, -41.0, 422.7), (w, -41.0, 422.7)], S
        )  # (the back, over and beside the link)
        path = [body[0], *front, body[3]]
        b.sweep(
            path,
            [
                (-0.05, 420.55),
                (0.1, 420.55),
                (0.12, 421.55),
                (0.3, 421.7),
                (0.35, 422.15),
                (0.8, 422.25),
                (0.92, 422.72),
                (-0.05, 422.76),
            ],
            S,
            closed=False,
        )
        if b.lod == 0:
            for a, c in zip(path, path[1:]):
                P, l = b.on_wall(a, c)
                n = int(l / 0.85)
                for i in range(n):
                    u = (i + 0.5) * l / n
                    b._block(P, u - 0.16, u + 0.16, 421.82, 422.24, 0.68, S)
        b.flat(Polygon([body[0], *front, body[3]]), 422.72, S)
        q = [(-11.7, -41.3), (-11.7, -62.9), (11.7, -62.9), (11.7, -41.3)]
        b.rings([[(*v, z) for v in q] for z in (422.7, 423.5)], S)
        r = 11.35
        b.flat(Polygon(q).difference(Polygon(rect(-r, -62.5, r, -41.7))), 423.5, S)
        b.hull(
            [
                (-r, -62.5, 423.5),
                (r, -62.5, 423.5),
                (-r, -41.7, 423.5),
                (r, -41.7, 423.5),
                (0, -62.4, 426.98),
                (0, -51.7, 426.98),
            ],
            Z,
        )
        for s in (-1, 1):
            b.statue(s * 11.2, -62.6, 423.5, 1.45, S, 180, seated=True)
    with b.part('attic of the arch'):
        p = rect(-7.1, -63.3, 7.1, -57.9)
        b.prism(p, 422.7, 426.4, S)
        b.cornice(p, 426.85, 0.42, 0.55, S, dentils=0.8)
        b.flat(p, 426.86, S)
        if b.lod < 2:
            b.box(-3.6, -63.75, 422.7, 3.6, -63.2, 423.9, S)
            for s in (-1, 1):
                b.box(min(s * 4.1, s * 7.4), -64.35, 422.7, max(s * 4.1, s * 7.4), -63.2, 423.9, S)
        b.box(-2.0, -63.92, 423.0, 2.6, -63.7, 423.75, 'aluminium')
        b.lod == 2 or b.box(-3.35, -63.93, 423.0, -2.0, -63.7, 423.75, 'red')
        b.clock((-7.1, -63.42), (7.1, -63.42), 7.1, 425.15, 0.82, proud=0.1)
        for s in (-1, 1):
            for x in (4.95, 6.5):
                b.statue(s * x, -63.8, 423.9, 2.45, S, 180)
            b.balustrade(
                [(s * 3.2, -63.1), (s * 7.05, -63.1), (s * 7.05, -58.2)][::s], 426.86, 0.98, S, closed=False, posts=2.0
            )
            if b.lod == 1:
                b.box(min(s * 3.2, s * 7.1), -63.25, 426.8, max(s * 3.2, s * 7.1), -63.0, 427.8, S)
            for x in (4.7, 6.05):
                b.urn(s * x, -63.1, 427.75, 0.85, S)
            b.lod or b.lathe(s * 6.05, -62.4, [(0.1, 426.8), (0.05, 435.2)], 'white-metal', 6)
        b.box(-3.15, -63.3, 426.8, 3.15, -61.9, 427.75, S)
        b.box(-0.85, -63.2, 427.7, 0.85, -62.0, 428.35, S)
        b.statue(0, -62.6, 428.3, 2.58, S, 180, seated=True)
        [b.statue(s * 1.85, -62.6, 427.7, 1.75, S, 180 - s * 30, seated=True) for s in (-1, 1)]
        b.lod or b.lathe(0, -61.6, [(0.11, 426.8), (0.05, 437.4)], 'white-metal', 6)
        if b.lod == 2:
            b.hull(
                [
                    (-3, -62.9, 427.7),
                    (3, -62.9, 427.7),
                    (-3, -62.2, 427.7),
                    (3, -62.2, 427.7),
                    (-0.6, -62.6, 430.9),
                    (0.6, -62.6, 430.9),
                ],
                S,
            )


def lifts(b):
    """The west end of the south wing: the tower of the lifts, and the low roofs up to the cross hall."""
    with b.part('west end of the south wing'):
        b.box(-63.6, -44.2, FOOT, -60.15, -36.3, 432.8, 'white-metal', top=Z)
        b.box(-65.8, -46.4, FOOT, -56.9, -31.0, 416.1, S, top=Z)
        b.box(-63.4, -36.4, 416, -60.3, -31.1, 418.05, 'aluminium')
        b.box(-65.76, -31.1, FOOT, -57.05, -Y + 0.05, 418.75, 'aluminium', top=Z)
        b.face([(-57.1, -31.0, 416.25), (-41.4, -31.0, 416.25), (-41.4, -Y, 418.1), (-57.1, -Y, 418.1)], Z)
        b.box(-57.0, -41.4, FOOT, -41.4, -30.95, 416.6, S, top=Z)
        b.hull(
            [(x, y, 416.5) for x in (-56.5, -46.4) for y in (-41.2, -31.3)]
            + [(x, y, 417.8) for x in (-54, -48.9) for y in (-37.9, -34.7)],
            'glass-roof',
        )


# --- the north wing

WAVE = [
    (23.35, 419.52),
    (25.5, 419.78),
    (28, 420.3),
    (31, 421.35),
    (34, 422.45),
    (37, 423.52),
    (40, 424.42),
    (43, 425.0),
    (46, 425.28),
    (48.5, 425.34),
    (51.5, 425.12),
    (54.5, 424.66),
    (58.7, 423.6),
]


def north(b):
    if b.lod < 2:
        with b.part('mast'):
            b.lathe(-62.2, 42.45, [(0.3, 424.7), (0.24, 437.5), (0.1, 438.2), (0.08, 440.2), (0, 440.2)], 'steel', 6)
            b.lod or [
                b.lathe(
                    -62.2 + d, 42.45 + e, [(0, z), (0.45, z + 0.1), (0.45, z + 0.45), (0, z + 0.5)], 'white-metal', 8
                )
                for d, e, z in ((0.4, 0.35, 436.9), (-0.35, -0.4, 435.4))
            ]
    x0, x1 = -67.4, 47.45
    roof = WAVE if b.lod == 0 else WAVE[::2] if b.lod == 1 else [WAVE[i] for i in (0, 3, 6, 9, 12)]
    t = 0.5
    with b.part('north wing'):
        v = [(x, y, z) for y, z in roof for x in (x0, x1)]
        n = len(roof)
        f = [q for i in range(n - 1) for q in ((2 * i, 2 * i + 1, 2 * i + 3), (2 * i, 2 * i + 3, 2 * i + 2))]
        b.add(v, f, Z, 30)
        b.add([(x, y, z - t) for x, y, z in v], [q[::-1] for q in f], Z, 30)
        b.face([(x1, y, z - t) for y, z in roof] + [(x1, y, z) for y, z in roof[::-1]], Z)
        b.face(([(x0, y, z - t) for y, z in roof] + [(x0, y, z) for y, z in roof[::-1]])[::-1], Z)
        (y, z) = roof[0]
        b.face([(x0, y, z - t), (x1, y, z - t), (x1, y, z), (x0, y, z)], Z)
        (y, z) = roof[-1]
        b.face([(x1, y, z - t), (x0, y, z - t), (x0, y, z), (x1, y, z)], Z)
        cut = [(y, z) for y, z in roof if y < 57] + [(57.6, 423.9)]
        w0, w1 = x0 + 0.5, x1 - 0.65
        for x, k in ((w1, 1), (w0, -1)):  # the walls at the ends stop short of the roof: a strip of glass
            b.face(
                [
                    (x, 23.3, FOOT),
                    (x, 57.6, FOOT),
                    *[(x, y, z - t - (0.75 if b.lod == 0 else 0)) for y, z in cut[::-1]],
                ][::k],
                C,
            )
            if b.lod == 0:
                g = x - 0.35 * k
                b.face(
                    ([(g, y, z - t - 1.2) for y, z in cut] + [(g, y, z - t + 0.02) for y, z in cut[::-1]])[::k], 'glass'
                )
                top = [(x, y, z - t - 0.75) for y, z in cut]
                for p, q in zip(top, top[1:]):
                    b.face([p, q, (g, *q[1:]), (g, *p[1:])][::k], C)
        b.box(w0, 50.4, FOOT, w1, 51.0, 411.5, C)
        b.face([(w1, 57.6, 421.4), (w0, 57.6, 421.4), (w0, 57.6, 423.45), (w1, 57.6, 423.45)], 'glass')
        b.face([(w0, 51, 411.3), (w0, 56, 411.3), (w1, 56, 411.3), (w1, 51, 411.3)], C)
        b.face([(-65.0, 57.6, FOOT), (w0, 57.6, FOOT), (w0, 57.6, 421.5), (-65.0, 57.6, 421.5)], C)
        ps = [18 * k + 9 for k in range(-4, 3)]
        for x in ps:
            b.box(x - 1.95, 53.5, FOOT, x + 1.95, 60.7, 421.95, C)
        for x, u in zip(
            ps, ps[1:]
        ):  # between the pylons: a glazed box hung over the street, a lattice of steel over it
            a, c = x + 1.95, u - 1.95
            tube(b, a, c, 56.0, 59.0, 411.3, 418.3, 'glass')
            b.face([(c, 58.3, 418.2), (a, 58.3, 418.2), (a, 58.3, 421.8), (c, 58.3, 421.8)], 'glass')
            tube(b, a, c, 56, 59.3, 421.55, 421.95, C)
            if b.lod == 0:
                m = 5
                d = (c - a) / m
                tube(b, a, c, 58.4, 59.4, 418.15, 418.55, 'steel')
                tube(b, a, c, 59.35, 60.5, 418.2, 418.5, 'steel')
                tube(b, a, c, 59.25, 60.5, 421.6, 421.9, 'steel')
                for i in range(m):
                    b.beam((a + i * d, 60.32, 418.4), (a + (i + 1) * d, 60.32, 421.7), 0.2, 0.2, 'steel', caps=False)
                    b.beam((a + i * d, 60.15, 421.7), (a + (i + 1) * d, 60.15, 418.4), 0.2, 0.2, 'steel', caps=False)
                for i in range(1, 2 * m):
                    b.box(a + i * d / 2 - 0.1, 58.9, 411.0, a + i * d / 2 + 0.1, 59.55, 418.4, 'steel', bottom=True)


# --- the cross hall and the train shed


def cross_hall(b):
    prof = [
        (-89.6, 412.4),
        (-89.6, 416.6),
        (-89.1, 417.05),
        (-85.3, 420.03),
        (-81.95, 420.1),
        (-81.9, 420.4),
        (-78.05, 422.65),
        (-74.3, 420.4),
        (-74.25, 420.1),
        (-70.6, 420.05),
        (-67.1, 417.6),
        (-67.1, FOOT),
    ]
    mats = [
        'steel',
        'gravel',
        'glass-roof',
        'gravel',
        'steel',
        'glass-roof',
        'glass-roof',
        'steel',
        'gravel',
        Z,
        'steel',
    ]
    with b.part('cross hall'):
        across(b, -54.8, 52.7, prof, mats)
        up = prof[1:-1]
        for y, k in ((-54.8, 1), (52.7, -1)):
            b.face([(-89.6, y, FOOT), (-67.1, y, FOOT), *[(x, y, z) for x, z in up[::-1]]][::k], 'glass')
            y += 0.12 * k
            b.face([(-89.6, y, FOOT), (-67.1, y, FOOT), (-67.1, y, 412.5), (-89.6, y, 412.5)][::-k], 'glass')
        b.face([(-89.6, -54.8, 412.4), (-89.6, 52.7, 412.4), (-67.1, 52.7, 412.4), (-67.1, -54.8, 412.4)], 'steel')
        b.box(-67.2, -46.4, FOOT, -65.6, 52.0, 417.65, S, top=Z)
        for y in (-54.62, 52.52):
            b.box(-85.1, y - 0.12, 419.9, -70.6, y + 0.12, 421.15, 'steel', bottom=True)
        if b.lod == 0:
            b.box(-71.86, 14, 421.5, -71.64, 50.5, 421.72, 'steel', bottom=True)
            b.box(-72.1, 51.75, 419.9, -71.6, 53.0, 421.76, 'steel', bottom=True)
            for y in (42.75, -45.45):
                b.hull(
                    [
                        (x, y + d, z)
                        for d in (-0.12, 0.12)
                        for x, z in ((-85.6, 419.7), (-85.6, 420.87), (-85.95, 420.87), (-88.4, 418.95), (-88.4, 417.5))
                    ],
                    'steel',
                )  # frames at the edge of the deck
            for i in range(9):
                b.box(-71.83, 14.1 + 4.53 * i, 419.9, -71.67, 14.26 + 4.53 * i, 421.6, 'steel')


def shed(b):
    x0, x1 = -371.9, -89.5
    lights = [(-354.9, -300.1), (-294.1, -192.8), (-187.0, -96.2)]
    low = 412.5
    with b.part('train shed'):
        prof = [(-55.45, 415.95)]
        tents = []
        for i, g in enumerate(GUTTERS):
            if i:
                m = (GUTTERS[i - 1] + g) / 2
                tents.append(m)
                prof += [(m, 416.12)]
            prof += (
                [
                    (g - 2.4, 415.9),
                    (g - 2.35, 414.95),
                    (g - 0.45, 413.24),
                    (g + 0.45, 413.24),
                    (g + 2.35, 414.75),
                    (g + 2.4, 415.9),
                ]
                if 0 < i < 6
                else [(g - 0.45, 413.24), (g + 0.45, 413.24), (g + 2.35, 414.75), (g + 2.4, 415.9)]
                if i == 0
                else [(g - 2.4, 415.9), (g - 2.35, 414.95), (g - 0.45, 413.24), (min(g + 0.45, 51.9), 413.24)]
            )
        prof += [(52.0, 415.9)]
        glass = {(414.95, 413.24), (413.24, 414.75)}
        for (y, z), (v, w) in zip(prof, prof[1:]):
            b.face(
                [(x0, y, z), (x1, y, z), (x1, v, w), (x0, v, w)],
                'glass-roof' if (z, w) in glass else 'gravel' if min(z, w) > 415 or z == w else 'steel',
            )
        end = [(-55.45, low), (52.0, low), *prof[::-1]]
        for x, k in ((x1, 1), (x0, -1)):
            b.face([(x, y, z) for y, z in end][::k], 'steel')
        for y, z, k in ((-55.45, 415.95, 1), (52.0, 415.9, -1)):
            b.face([(x0, y, low), (x1, y, low), (x1, y, z), (x0, y, z)][::k], 'steel')
        b.face([(x0, 52.0, low), (x1, 52.0, low), (x1, -55.45, low), (x0, -55.45, low)], 'steel')
        for m in tents:
            for a, c in lights:
                b.hull(
                    [
                        (x, m + d, z)
                        for x in (a, c)
                        for d, z in ((-1.95, 416.0), (1.95, 416.0), (-1.75, 416.42), (1.75, 416.42), (0, 417.13))
                    ],
                    'glass-roof',
                )
        xs = np.linspace(x0 + 3, x1 - 3, 22)
        if b.lod == 0:
            for x in xs:
                for g in GUTTERS[1:-1]:
                    b.box(x - 0.16, g - 2.4, 414.9, x + 0.16, g + 2.4, 415.72, 'steel', bottom=True)
        if b.lod < 2:
            for x in xs[:: b.pick(2, 4)]:
                for g in GUTTERS:
                    b.box(x - 0.25, g - 0.25, 407.0, x + 0.25, g + 0.25, 413.22, 'steel')
    if b.lod == 0:
        with b.part('gangways over the gutters'):
            for x in (-95.6, -260.9, -355.2):
                for g in GUTTERS:
                    for k in (-1, 1):
                        if -55 < g + 2.45 * k < 52:
                            b.beam((x, g + 2.45 * k, 415.7), (x, g + 2.45 * k, 416.85), 0.18, 0.18, 'steel')
                            b.beam((x, g + 2.45 * k, 416.85), (x, g + 1.5 * k, 415.6), 0.18, 0.18, 'steel')
                            b.beam((x, g + 1.5 * k, 415.6), (x, g + 1.5 * k, 413.9), 0.18, 0.18, 'steel')
    with b.part('vents of the shed'):
        if b.lod < 2:
            for x, u, y, v, z in (
                (-169.7, -168.0, 50.8, 52.6, 419.5),
                (-176.8, -170.4, 32.7, 35.8, 419.45),
                (-271.2, -264.9, -19.7, -17.6, 423.0),
                (-270.9, -265.8, -37.4, -35.5, 419.2),
                (-270.8, -265.7, -55.2, -53.3, 420.88),
            ):
                b.box(x, y, 413, u, v, z, 'aluminium')


def side_roofs(b):
    """The roofs beside the tracks: a deck, and over the pavement a wide wing on leaning pillars, split along its length."""
    low = 412.5
    with b.part('narrow roofs beside the shed'):
        b.prism(
            [(-371.9, 51.95), (-305, 51.95), (-305, 55.45), (-346, 55.45), (-371.9, 53.1)],
            413.4,
            413.68,
            Z,
            bottom=True,
        )
        b.prism(rect(-371.9, -58.55, -332.95, -55.4), 413.5, 413.8, Z, bottom=True)
    with b.part('north roof'):
        x0, x1 = -304.8, -67.45
        deck = [(52.0, low), (61.1, low), (67.6, 414.75), (67.6, 415.0), (61.1, 416.45), (52.0, 415.9)]
        along(b, x0, x1, deck, Z, caps=Z, closed=False)
        along(b, x0, x1, [(60.95, 416.0), (70.3, 417.35), (70.3, 417.64), (60.95, 418.17)], Z, caps=Z)
        if b.lod == 0:
            for x, u in ((-181, -171.6), (-163, -153.6), (-145.8, -135), (-128, -117), (-110, -99.2)):
                b.box(x, 53.5, 415.7, u, 55.55, 417.8 if x < -150 else 418.7, 'aluminium')
            b.box(-181, 58.0, 415.9, -95, 60.2, 417.2, 'aluminium')
            b.box(-90, 53.7, 415.7, -70, 54.95, 417.7, 'aluminium')
            b.box(-91, 55.7, 415.8, -70, 57.3, 417.35, 'aluminium')
            b.box(-179.8, 58.1, 416, -178.2, 60.3, 419.5, 'aluminium')
    with b.part('south roof'):
        x0, x1 = -286.7, -66.9
        b.face([(x1, -55.45, low), (-89.5, -55.45, low), (-89.5, -55.45, 415.95), (x1, -55.45, 415.95)], Z)
        along(
            b,
            -333.6,
            x1,
            [(-55.45, 415.95), (-64.6, 416.88), (-64.6, 415.0), (-61.1, low), (-55.45, low)],
            Z,
            caps=Z,
            closed=False,
        )
        along(b, x0, x1, [(-74.35, 417.95), (-64.45, 416.6), (-64.45, 418.78), (-74.35, 418.24)], Z, caps=Z)
        along(b, x0, x1, [(-67.6, 414.75), (-64.4, 413.6), (-64.4, 416.0), (-67.6, 415.0)], Z, caps=Z)
        b.prism(rect(-333.2, -92.25, -286.15, -64.45), 418.1, 418.85, 'aluminium', bottom=True, top=Z)
        q = rect(-333.2, -92.25, -286.15, -64.45)
        r = offset(q, -8.0)
        b.rings([[(x, y, 418.85) for x, y in q], [(x, y, 419.7) for x, y in r]], Z, cap1=Z)
        if b.lod == 0:
            for x, u in ((-323.8, -319.9), (-317.9, -313.9), (-311.1, -307.9), (-305.4, -301.6)):
                b.box(x, -63.9, 416.3, u, -61.55, 418.35, 'aluminium')
            for x, y, z0, z in ((-289.2, -64.55, 418.6, 420.2), (-91.6, -64.55, 418.5, 419.8)):
                b.lathe(x, y, [(0.04, z0), (0.03, z), (0, z)], 'steel', 4)
            for i in range(9):
                for y in (-81.2, -87.0)[:0] or (-80.6, -76.0):
                    x = -324.0 + 3.6 * i
                    b.hull(
                        [
                            (x + d, y + e, z)
                            for d, e, z in (
                                (0, -1.9, 418.8),
                                (2.2, -1.9, 418.8),
                                (0, 1.9, 418.8),
                                (2.2, 1.9, 418.8),
                                (0.2, -1.9, 419.85),
                                (0.2, 1.9, 419.85),
                            )
                        ],
                        'aluminium',
                    )
            for x in (-331, -310, -289):
                for y in (-90.5, -73):
                    b.lathe(x, y, [(0.4, 407.0), (0.4, 418.3)], C, 10)
    if b.lod < 2:
        with b.part('pillars'):
            for i in range(8):
                x = -72.0 - 32.6 * i
                b.hull(
                    [
                        (x + d, y, z)
                        for d in (-0.55, 0.55)
                        for y, z in ((67.2, 407), (68.6, 407), (64.7, 414.4), (66.1, 414.8))
                    ],
                    C,
                )
                if x > -286:
                    b.hull(
                        [
                            (x + d, -y, z)
                            for d in (-0.55, 0.55)
                            for y, z in ((70.2, 407), (71.6, 407), (65.6, 414.4), (67.0, 414.8))
                        ],
                        C,
                    )
