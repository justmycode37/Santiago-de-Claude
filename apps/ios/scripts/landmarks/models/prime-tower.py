"""Prime Tower, Zürich (Gigon/Guyer, 2004–2011): 126 m of flush green glass, an eight-sided figure that grows wider towards the top: on four sides the upper
storeys overhang, each at a height of its own, and a wedge of three storeys stands out towards Hardbrücke.

Measured: swissSURFACE3D 2024 (roof, parapet, the walls and their setbacks to about 5 cm, where the overhangs on the north-east and south-south-west begin),
swissBUILDINGS3D 3.0, SWISSIMAGE 2025. Read off photos (views/prime-tower.json has their addresses, authors and licences), to about half a metre: the overhangs on
the north-west and south-east, the foot of the wedge, the dark band at the top, the doors. The glass is flush and its joints are left out: they would be drawn lines.
Frame: north up. Ground 404.45, parapet 529.9."""

import math
from shapely.geometry import LineString, Point, Polygon
from shapely.ops import nearest_points
from shapely.geometry.polygon import orient
from kit.build import Opening as O, offset

GLASS, METAL = 'glass-wall', 'steel'
N, NW, W, SW, S, E, IN, NE = (
    (-0.59, 32.33),
    (-13.96, 12.01),
    (-12.68, -9.48),
    (-18.0, -26.12),
    (3.02, -32.61),
    (16.25, -12.5),
    (14.91, 5.12),
    (18.59, 20.26),
)
RING = [N, NW, W, SW, S, E, IN, NE]  # the outline at the top; side i goes from corner i to the next
SIDES = dict(nw=0, w=1, wsw=2, ssw=3, se=4, e=5, ene=6, ne=7)
BACK = dict(nw=1.18, ssw=2.66, se=1.04, ne=2.48)  # how far each side stands back below its overhang …
FROM = dict(se=434.7, nw=441.6, ne=465.35, ssw=495.65)  # … and where that begins
FOOT, GROUND, BAND, TOP, ROOF = 402.5, 404.45, 526.5, 529.9, 528.3
WEDGE = (414.5, 425.87, (15.32, -0.1), (20.55, 16.1))  # foot, top, and its outer wall
IGNORE = [
    (
        -15.4,
        -17.4,
        -12.7,
        -7.8,
        'the arm of the facade cleaning crane, out over the roof on the day of the flight; folded away in the photos',
    ),
    (16.0, 7.5, 18.6, 12.6, 'the same crane, its boom hanging over the east side'),
    (
        [
            (-16.43, -23.19),
            (-12.07, -9.56),
            (-13.23, 9.88),
            (-0.78, 28.81),
            (17.29, 17.44),
            (14.3, 5.17),
            (15.51, -10.65),
            (3.25, -29.27),
        ],
        405.5,
        527.4,
        'mirror images of the neighbourhood in the glass, more than 0.6 m behind it: 89 % lie within 0.4 m of a real point when they are turned back over the wall',
    ),
]


def outline(z, wedge=False):
    """The walls' plan at a height: every side pushed back that has not begun to overhang yet."""
    lines = []
    for i, (a, c) in enumerate(zip(RING, RING[1:] + RING[:1])):
        d = next((BACK[k] for k in FROM if SIDES[k] == i and z < FROM[k]), 0.0)
        l = math.dist(a, c)
        u = ((c[0] - a[0]) / l, (c[1] - a[1]) / l)
        lines.append(((a[0] - u[1] * d, a[1] + u[0] * d), u))
    p = []
    for ((ax, ay), u), ((cx, cy), v) in zip(lines[-1:] + lines[:-1], lines):
        k = ((cx - ax) * v[1] - (cy - ay) * v[0]) / (u[0] * v[1] - u[1] * v[0])
        p.append((ax + u[0] * k, ay + u[1] * k))
    if wedge:
        p[6], p[7] = WEDGE[2:]
    return p


def build(b):
    shaft(b)
    foot(b)
    roof(b)


def shaft(b):
    levels = [
        (409.0, WEDGE[0]),
        (*WEDGE[:2], True),
        (WEDGE[1], FROM['se']),
        (FROM['se'], FROM['nw']),
        (FROM['nw'], FROM['ne']),
        (FROM['ne'], FROM['ssw']),
        (FROM['ssw'], TOP),
    ]
    below = None
    with b.part('glass'):
        for z0, z1, *w in levels:
            p = outline((z0 + z1) / 2, bool(w))
            steps = [z0, z1]
            if below:
                out = Polygon(p).difference(Polygon(below).buffer(0.001))
                inn = Polygon(below).difference(Polygon(p).buffer(0.001))
                if out.area > 1:
                    lip(b, p, z0, 1.9 if w else 0.6, below)
                    b.flat(out, z0, METAL, up=False)
                if inn.area > 1:
                    b.flat(inn, z0, GLASS)
            for i in range(8):
                a, c = p[i], p[(i + 1) % 8]
                b.face([(*a, z0), (*c, z0), (*c, min(z1, BAND)), (*a, min(z1, BAND))], GLASS)
            below = p
        b.rings([[(x, y, z) for x, y in below] for z in (BAND, TOP)], METAL)


def lip(b, p, z, h, below):
    """The dark metal edge at the foot of an overhang, on the walls that stand out there."""
    if b.lod == 2:
        return
    for i in range(8):
        a, c = p[i], p[(i + 1) % 8]
        m = LineString([a, c]).interpolate(0.5, True)
        if Polygon(below).distance(m) > 0.5:
            P, l = b.on_wall(a, c)
            b._block(P, 0.0, l, z, z + h, 0.03, METAL)


def foot(b):
    """The ground floor: glass to the pavement like the storeys above; the doors lie a little back."""
    p = outline(405)
    door = lambda u0, u1, h=2.75: O((u0 + u1) / 2, GROUND, u1 - u0, h, 'rect', 0.45, 'dark', foot=True)
    doors = {1: [door(16.3, 18.8), door(19.0, 21.0)], 2: [door(1.4, 3.4), door(11.6, 13.5)], 0: [door(18.5, 22.5)]}
    with b.part('ground floor'):
        for i in range(8):
            b.wall(p[i], p[(i + 1) % 8], FOOT, 409.0, GLASS, doors.get(i, []))


# --- the roof

DECK = [
    (-2.4, -26.8),
    (-13.3, -23.5),
    (-9.5, -11.1),
    (-9.7, -3.8),
    (-5.5, -3.7),
    (-5.9, 7.1),
    (-10.6, 6.9),
    (-10.7, 11.0),
    (-9.4, 13.3),
    (0.0, 27.4),
    (4.0, 24.7),
    (-2.6, 14.7),
    (1.6, 12.0),
    (2.1, 12.8),
    (-1.1, 14.9),
    (5.0, 24.1),
    (14.9, 17.5),
    (11.4, 4.5),
    (7.6, 4.3),
    (8.5, -8.0),
    (2.4, -8.4),
    (2.5, -9.6),
    (12.7, -8.8),
    (12.9, -12.0),
    (1.6, -28.4),
    (-1.3, -27.0),
    (2.5, -15.6),
    (-2.3, -14.0),
    (-2.7, -15.2),
    (1.1, -16.5),
]
COOLERS = [
    [(4.7, 24.3), (2.2, 25.9), (-3.7, 16.3), (-1.2, 14.95), (10.5, 14.95), (12.4, 19.1)],
    [(-2.4, -26.8), (-13.3, -23.5), (-11.0, -16.1), (0.9, -16.9)],
]
FANS = [
    ((-1.0, 18.0), (2.2, 23.2)),
    ((2.2, 18.6), (5.1, 23.3)),
    ((4.7, 16.7), (7.6, 21.5)),
    ((7.1, 15.4), (9.9, 20.0)),
    ((-12.0, -23.6), (-10.5, -18.1)),
    ((-9.3, -24.4), (-7.6, -18.9)),
    ((-6.4, -25.2), (-4.7, -19.6)),
    ((-3.5, -26.0), (-1.9, -20.4)),
]
MASTS = [(4.0, 27.3), (0.6, 26.9), (14.5, 17.4), (1.9, -27.7), (12.5, -9.1), (-10.3, 7.0), (-13.4, -23.2)]


def roof(b):
    top = outline(TOP)
    inner = offset(top, -0.45)
    with b.part('roof'):
        if b.lod == 2:
            b.flat(Polygon(top), TOP, 'gravel')
            return
        b.flat(Polygon(top).difference(Polygon(inner)), TOP, METAL)
        b.flat(Polygon(inner), ROOF, 'gravel')
        for i in range(8):
            b.face(
                [(*inner[(i + 1) % 8], ROOF), (*inner[i], ROOF), (*inner[i], TOP), (*inner[(i + 1) % 8], TOP)],
                'aluminium',
            )
        deck = Polygon(DECK).buffer(0.6, join_style=2).buffer(-0.6, join_style=2)
        low = [Polygon(c).intersection(deck) for c in COOLERS]
        parts = lambda g: [orient(q) for q in getattr(g, 'geoms', [g]) if q.area > 0.5]
        for q in parts(deck.difference(low[0].buffer(0.01)).difference(low[1].buffer(0.01))):
            b.prism(q, ROOF - 0.02, 530.0, 'steel')
        for g in low:
            for q in parts(g):
                b.prism(q, ROOF - 0.02, 529.45, 'steel')
        for (x, y), (v, w) in FANS:  # rows of coolers with their fans
            l = math.dist((x, y), (v, w))
            t = math.degrees(math.atan2(w - y, v - x))
            with b.at(x, y, turn=t):
                b.box(0, -0.75, 529.4, l, 0.75, 529.8, 'white-metal')
                if b.lod == 0:
                    [
                        b.lathe(l * (i + 0.5) / 4, 0, [(0.52, 529.78), (0.52, 529.92), (0, 529.92)], 'dark', 10)
                        for i in range(4)
                    ]
        for x0, y0, x1, y1 in ((-10.0, -3.6, -6.9, 6.7), (8.9, -7.9, 12.2, 2.7)):  # glazed smoke vents
            b.box(x0, y0, ROOF - 0.02, x1, y1, 528.9, 'white-metal')
            n = 4
            k = (y1 - y0) / n
            for i in range(n):
                b.box(x0 + 0.5, y0 + k * i + 0.35, 528.88, x1 - 0.5, y0 + k * (i + 1) - 0.35, 528.96, 'glass')
        b.box(-3.4, -0.4, 529.98, -0.6, 1.8, 532.1, 'aluminium')
        b.box(-3.5, 6.1, 529.98, -0.2, 8.3, 532.4, 'aluminium')
        b.box(-1.3, 6.3, 532.38, -0.25, 7.5, 533.1, 'aluminium')
        b.lathe(
            0.55,
            0.9,
            [(0.42, 529.98), (0.42, 535.2), (0.12, 535.25), (0.1, 536.2), (0, 536.2)],
            'steel',
            b.pick(12, 6, 4),
        )
        if b.lod == 0:
            b.beam((-0.8, -13.9, 530.42), (3.4, -14.9, 530.42), 0.9, 0.95, 'aluminium')
            b.beam((3.3, -15.3, 530.4), (3.3, -10.2, 530.4), 0.9, 0.95, 'aluminium')
            for x, y in MASTS:
                t = 535.05 if (x, y) == min(MASTS, key=lambda m: math.dist(m, (2.7, 27.7))) else 534.0
                b.lathe(
                    x, y, [(0.07, ROOF), (0.05, t - 0.1), (0.12, t - 0.05), (0.12, t + 0.15), (0, t + 0.2)], 'steel', 6
                )
            b.beam((10.6, -21.1, ROOF), (10.6, -21.1, 533.0), 0.09, 0.09, 'steel')
            x, y = nearest_points(Polygon(offset(top, -0.2)).exterior, Point(-6.6, -30.1))[0].coords[0]
            b.beam((x, y, TOP - 0.1), (x, y, 531.35), 0.09, 0.09, 'steel')
