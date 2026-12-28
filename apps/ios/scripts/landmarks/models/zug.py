"""Bahnhof Zug (Hornberger, 2003): a wedge between the two curved lines, a high glass front between two concrete walls, three storeys of long windows with
ledges towards the platforms, a hall under saw-toothed skylights, a flat pavilion in the point of the wedge and the platform roofs on both sides.

Measured: swissSURFACE3D (roofs, skylights, ledges, the slab of glass over the front), swissBUILDINGS3D 3.0 (outlines), SWISSIMAGE. Front after photos of the
square (2004-2022), ledges and the ends of the walls after a photo from the platform.
Own frame: x along the front towards the east, y into the building; x 0 is the middle of the front. Heights: square 421.3, platforms 425.2, platform roofs 430,
roof 440.35, skylights 443.35.
Not known: the northern wall, the walls of the pavilion (windows in the storeys measured), the shop fronts under the platform roofs."""

from kit.station import dial, sbb

C, S, Z, G, W = 'concrete', 'steel', 'zinc', 'glass', 'glass-wall'
FOOT = 420.6
WEST = [
    (-28.2, 2.7),
    (-27.0, 6.0),
    (-23.0, 17.1),
    (-18.6, 31.9),
    (-15.1, 46.4),
    (-12.5, 61.2),
]  # the two long sides, from the front to the north
EAST = [(28.3, 1.9), (27.1, 5.8), (22.95, 19.6), (18.65, 33.8), (14.4, 47.9), (10.4, 61.2)]
IGNORE = [
    (
        [(-45, -40), (45, -40), (45, 190), (-45, 190)],
        421.4,
        429.3,
        'trains, posts and wires under and beside the platform roofs',
    ),
    ([(-45, -40), (45, -40), (45, 190), (-45, 190)], 430.25, 432.4, 'wires and masts over the platform roofs'),
    (-14, 100, -11, 103.5, 'a mast of the overhead line'),
    ([(-7, 58.8), (-5.8, 58.8), (-5.8, 60), (-7, 60)], 443.8, 450, 'an aerial'),
]


def build(b):
    walls(b)
    front(b)
    roof(b)
    pavilion(b)
    platforms(b)


def line(P, y):
    """x of a side at y."""
    for p, q in zip(P, P[1:]):
        if y <= q[1]:
            return p[0] + (q[0] - p[0]) * (y - p[1]) / (q[1] - p[1])
    return P[-1][0]


def body(b, d=0.0, y0=None, end=99.0):
    """The outline without the front, `d` metres inside the long sides (or outside: d < 0); y0: where it begins."""
    W, E = (WEST, EAST) if b.lod < 2 else ([WEST[i] for i in (0, 1, 3, 5)], [EAST[i] for i in (0, 1, 5)])
    y0 = y0 or 5.0
    w = [(line(WEST, y0) + d, y0)] + [(x + d, y) for x, y in W if y > y0 + 0.5]
    e = [(line(EAST, y0) - d, y0)] + [(x - d, y) for x, y in E if y > y0 + 0.5]
    return [(x, min(y, end)) for x, y in e + w[::-1]]


def walls(b):
    with b.part('walls'):
        if b.lod == 2:
            b.prism(body(b), FOOT, 440.75, C, top=False)
            for z in (433.15, 436.65):
                b.prism(body(b, -1.3, 5.6), z - 0.2, z, C, bottom=True)
        else:
            b.prism(body(b), FOOT, 425.3, C, top=C)
            b.prism(body(b, 0.35, None, 60.85), 425.2, 429.0, G, top=False)  # shops at the platforms
            b.prism(body(b), 428.9, 430.5, C, top=C, bottom=C)
            for z0, z1 in ((430.4, 432.75), (433.1, 436.2), (436.6, 439.9)):
                b.prism(body(b, 0.9, 5.6, 60.85), z0, z1, G, top=False)
            for z in (433.15, 436.65):
                b.prism(body(b), z - 0.5, z - 0.18, C, bottom=C, top=False)
                b.prism(body(b, -1.3, 5.6), z - 0.2, z, C, bottom=True)
            b.prism(body(b), 439.8, 440.75, C, bottom=C, top=False)
            b.box(line(WEST, 61) + 0.05, 60.9, 430, line(EAST, 61) - 0.05, 61.26, 440.7, C, top=False)
            if b.lod == 0:  # piers between the windows, set back with the glass
                for P, s in ((WEST, 1), (EAST, -1)):
                    for i in range(14):
                        y = 8.6 + 3.75 * i
                        x = line(P, y) + s * 0.75
                        b.box(x - 0.16, y - 0.16, 430.4, x + 0.16, y + 0.16, 439.9, S, top=False)
        for s, h in (
            (-1, [(-17.6, -1.5), (-17.0, 0.6), (-15.3, 5.2), (-26.9, 6.0), (-28.2, 2.7)]),
            (1, [(17.5, -1.0), (28.3, 1.9), (27.1, 5.6), (15.3, 5.2), (16.8, 0.6)]),
        ):
            h = h if s > 0 else h[::-1]
            b.prism(h, FOOT, 440.8, C)  # the two ends of the walls beside the front
        rim = 0.42
        a, i = body(b, 0, 5.0), body(b, rim, 5.05)
        i = [(x, min(y, 60.8)) for x, y in i]
        if b.lod < 2:  # the parapet: its top and its inner side
            for k in range(len(a) - 1):
                b.face([(*a[k], 440.75), (*a[k + 1], 440.75), (*i[k + 1], 440.75), (*i[k], 440.75)], C)
                b.face([(*i[k], 440.75), (*i[k + 1], 440.75), (*i[k + 1], 440.3), (*i[k], 440.3)], C)
        b.flat(i if b.lod < 2 else a, 440.35 if b.lod < 2 else 440.72, 'green-roof')


def front(b):
    with b.part('front'):
        x0, x1 = -17.1, 16.85
        if b.lod == 2:
            b.box(x0, 0, 428.8, x1, 5.1, 441.6, W, top='glass-roof', bottom=True)
            b.wall((-15.6, 4.6), (15.6, 4.6), FOOT, 428.9, W)
            return
        b.box(x0, 0.12, 428.8, x1, 5.08, 440.34, W, top='gravel', bottom=C)
        for z in (428.7, 439.9):
            b.box(x0 - 0.05, 0.0, z, x1 + 0.05, 0.3, z + 0.35, S, bottom=True)
        b.box(x0, 0.02, 440.25, x1, 0.12, 441.75, W)
        b.rings(
            [[(x, 0.0, 441.86), (x, 0.0, 441.74), (x, 3.7, 441.24), (x, 3.7, 441.36)] for x in (-16.7, 16.6)],
            'glass-roof',
            0,
            cap0=S,
            cap1=S,
        )
        if b.lod == 0:
            for k in range(19):
                x = -16.4 + 32.7 * k / 18
                b.hull(
                    [
                        (x + d, y, z)
                        for d in (-0.05, 0.05)
                        for y, z in ((0.1, 441.76), (0.1, 440.3), (0.25, 440.3), (3.6, 441.27), (3.6, 441.1))
                    ],
                    S,
                )
        # the hall behind its row of pillars
        b.wall((-15.6, 4.6), (15.6, 4.6), FOOT, 428.9, W)
        for k in range(-2, 3):
            b.box(k * 5.2 - 0.24, 3.75, FOOT, k * 5.2 + 0.24, 4.25, 428.8, C, top=False)
        if b.lod == 0:
            for k in range(-3, 3):
                b.box(k * 5.2 + 1.6, 4.35, FOOT, k * 5.2 + 3.6, 4.7, 424.0, 'dark', top=S)
        dial(b, (-8.2, 2.4), (-6.2, 2.4), 1.0, 427.45, 0.75, 0.2, 0.9, (10, 9))
        b.lod or b.beam((-7.2, 2.5, 428.1), (-7.2, 2.5, 428.85), 0.08, 0.08, S)
        sbb(b, (10.3, 0.0), (15.4, 0.0), 0.1, 428.8, 0.55, 0.12, 4.6)


LEFT, RIGHT = (
    [(0, -16.4), (5, -14.7), (13, -12.1), (25, -9.0), (53, -3.2)],
    [(0, 16.4), (5, 15.2), (13, 12.8), (25, 9.9), (37, 6.3), (53, 1.8)],
)


def width(y):
    return tuple(line([(x, v) for v, x in P], y) for P in (LEFT, RIGHT))


def roof(b):
    with b.part('skylights'):
        base = 440.3
        n = 13
        low = lambda i: 3.7 + 3.745 * i if i == 0 else 3.55 + 3.745 * i
        if b.lod == 2:  # four teeth for the thirteen
            for i in range(4):
                teeth(b, 3.7 + 12.35 * i, 3.7 + 12.35 * i + 9.5, 3.7 + 12.35 * (i + 1), base)
        else:
            for i in range(n):
                r = 6.65 + 3.745 * i
                teeth(b, low(i), r, low(i + 1) if i < n - 1 else r + 1.5, base)
        for p in (
            [(-15.0, 30.4), (-9.2, 29.2), (-3.1, 58.4), (-8.8, 59.6)],
            [(10.1, 29.1), (15.4, 30.8), (11.15, 44.65), (5.8, 43.35)],
            [(3.65, 49.65), (9.05, 51.3), (6.2, 60.3), (0.9, 58.6)],
        ):
            b.prism(p, 440.3, 443.45, C, top='gravel')
        for p, q in (((11.15, 44.6), (9.05, 51.35)), ((5.85, 43.3), (3.65, 49.7))):
            b.beam((*p, 441.8), (*q, 441.8), 0.25, 3.2, C, caps=False)  # walls round the yard between two of them
        if b.lod < 2:
            for x, y in ((-4.45, 53.6), (-4.55, 54.7), (-4.85, 55.7), (2.35, 56.1), (2.65, 55.1), (2.95, 54.1)):
                b.lathe(x, y, [(0.42, 443.2), (0.42, 445.0), (0, 445.0)], Z, b.pick(12, 6), 40)


def teeth(b, a, r, e, base):
    """One of the skylights: a slope up to its ridge at r, glass down to the next one at e."""
    (l0, r0), (l1, r1), (l2, r2) = width(a), width(r), width(e)
    v, t = 441.3, 443.36
    b.face([(l0, a, v), (r0, a, v), (r1, r, t), (l1, r, t)], Z)
    b.face([(r2, e, v), (l2, e, v), (l1, r, t), (r1, r, t)], 'glass-roof')
    b.face([(l0, a, v), (l1, r, t), (l2, e, v), (l2, e, base), (l0, a, base)], Z)
    b.face([(r2, e, v), (r1, r, t), (r0, a, v), (r0, a, base), (r2, e, base)], Z)
    if e > 50:
        b.face([(r2, e, base), (l2, e, base), (l2, e, v), (r2, e, v)], Z)
    if a < 4:
        b.face([(l0, a, base), (r0, a, base), (r0, a, v), (l0, a, v)], Z)


def pavilion(b):
    w = [
        (-11.9, 64.7),
        (9.1, 65.2),
        (7.3, 70.1),
        (-2.2, 100.8),
        (-3.3, 102.3),
        (-5.2, 102.9),
        (-7.3, 102.2),
        (-8.4, 100.4),
        (-9.6, 75.7),
        (-11.2, 66.5),
    ]
    o = [
        (-12.4, 64.4),
        (9.5, 64.9),
        (7.8, 70.3),
        (-1.0, 98.6),
        (-2.3, 102.0),
        (-3.7, 103.2),
        (-6.1, 103.6),
        (-8.2, 102.6),
        (-9.2, 100.8),
        (-10.2, 75.7),
    ]
    if b.lod == 2:
        w, o = [w[i] for i in (0, 1, 3, 5, 7)], [o[i] for i in (0, 1, 4, 6, 8)]
    with b.part('pavilion'):
        if b.lod == 2:
            b.prism(w, FOOT, 432.6, C, top=False)
        else:
            g = [(x * 0.96 - 0.1, 65.0 if y < 65.5 else y - 0.4 if y > 100 else y) for x, y in w]
            b.prism(w, FOOT, 425.3, C, top=C)
            b.prism(g, 425.2, 429.0, G, top=False)
            b.prism(w, 428.9, 430.6, C, top=C, bottom=C)
            b.prism(g, 430.5, 432.2, G, top=False)
            b.prism(w, 432.1, 432.65, C, top=False, bottom=C)
        b.prism(o, 432.55, 432.8, 'copper-brown', top=False, bottom=True)
        ridge = [(-1.5, 71.0, 433.12), (-4.3, 96.5, 433.12)]
        near = lambda p: ridge[0] if p[1] < 85 else ridge[1]
        for p, q in zip(o, o[1:] + o[:1]):
            A, B = near(p), near(q)
            b.face([(*p, 432.8), (*q, 432.8), B] if A == B else [(*p, 432.8), (*q, 432.8), B, A], 'copper-brown')
        if b.lod == 0:
            for y in (77.4, 80.9):
                b.box(-4.7, y - 0.65, 432.9, -3.4, y + 0.65, 433.3, 'white-metal', top='glass-roof')
        b.prism([(-11.3, 61.05), (-5.6, 61.05), (-5.5, 64.8), (-10.9, 64.8)], FOOT, 428.95, C, top='gravel')


def platforms(b):
    """The roofs along the two lines: outer edge, a shallow valley, the edge at the building."""
    w = [
        (-15.3, -42.6 + 2.2, -37.4),
        (3.0, -35.8, -29.4),
        (20.0, -29.35, -22.1),
        (34.0, -25.0, -18.05),
        (48.3, -22.2, -14.75),
        (61.0, -19.7, -12.55),
        (69.5, -18.45, -11.45),
        (81.0, -17.3, -9.95),
        (101.9, -16.8, -8.55),
        (124.7, -17.8, -10.0),
        (140.0, -19.8, -13.4),
        (166.4, -24.0, -19.9),
        (181.5, -27.0, -23.4),
    ]
    e = [
        (-9.6, 38.2, 33.0),
        (2.0, 35.1, 29.5),
        (24.7, 28.4, 22.25),
        (39.6, 24.0, 17.7),
        (61.1, 17.4, 10.45),
        (70.0, 14.65, 7.4),
        (84.9, 10.1, 2.85),
        (101.0, 5.3, -2.15),
        (124.7, -1.8, -10.0),
        (140.0, -6.4, -13.4),
        (166.4, -14.2, -19.9),
        (181.5, -18.9, -23.4),
    ]
    if b.lod:
        w = [w[i] for i in ((0, 1, 2, 4, 6, 7, 8, 9, 10, 12) if b.lod == 1 else (0, 2, 5, 8, 9, 12))]
        e = [e[i] for i in ((0, 3, 4, 6, 7, 8, 11) if b.lod == 1 else (0, 7, 11))]
    for n, P, s in (('west', w, 1), ('east', e, -1)):
        with b.part('platform-roof-' + n):
            R = []
            for y, o, i in P:
                m = o + (i - o) * 0.62
                k = min(1, max(0, (y - 62) / 20))
                zi, zm = 429.66 + 0.3 * k, 429.8 + 0.11 * k
                q = [(o, y, 430.04), (m, y, zm), (i, y, zi), (i, y, 429.35), (m, y, 429.35), (o, y, 429.88)]
                if b.lod == 2:
                    q = [q[0], q[2], q[3], q[5]]
                q = [(x - s * 0.06 if x == i else x, y, z) for x, y, z in q]
                R.append(q if s > 0 else q[::-1])
            b.rings(R, S, 20, cap0=S, cap1=S)
            y = P[0][0] + 3
            while y < P[-1][0] and b.lod < 2:
                p, q = next((p, q) for p, q in zip(P, P[1:]) if y <= q[0])
                t = (y - p[0]) / (q[0] - p[0])
                o, i = (p[j] + (q[j] - p[j]) * t for j in (1, 2))
                x = o + (i - o) * 0.62
                b.beam((x, y, 424.6), (x, y, 429.5), 0.28, 0.28, S, up=(0, 1, 0), caps=False)
                y += b.pick(7.5, 15.0)
