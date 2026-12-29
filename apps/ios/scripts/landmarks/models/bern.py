"""Bahnhof Bern: the glass building on the Bahnhofplatz (rebuilt by Atelier 5, 2003), the low hall and the row of 1970 along the Bollwerk, the canopy.

Measured: swissSURFACE3D 2023 (roofs, soffit, terrace, floors in the court, sheds of its glass roof), swissBUILDINGS3D 3.0, SWISSIMAGE. The front to the
square was read off a photo that looks straight at it (35 pixels a metre): floors, clock, sign, terrace, entrance.
Own frame: the middle of the glass building, y towards the north; the square lies south of it, the Bollwerk east.
Heights: square 540.9, slab over the ground floor 545.25, underside of the glass box 549.1, its floors 550.2 / 553.8 / 557.5 / 561.05, glass edge 562.7.
The low houses of the row: dark glass and dark metal, from a photo over the northern one (Upside to the city, Commons). Not known: the windows of the
tower (no open photo from near); its floors are those the scan shows (3.3 m)."""

import math
from kit.build import Opening as O, rect, offset

IGNORE = [
    (-30.5, -46, 29, -40.7, 'umbrellas on the square'),
    (-22.5, 22.8, 22.5, 27, 'fans of the cooling plant: the model has them as plain boxes'),
    (62.5, 139, 73.5, 143.5, 'something thin 15 m above the footway, gone in the photo of 2024'),
    (69.5, 132.5, 71, 134, 'a lamp on the footway'),
    (64.8, 110, 67, 111.5, 'something man-high standing on the footway'),
    (58.4, 142.4, 60.4, 145.2, 'something man-high standing on the footway'),
    (45.4, 79.2, 48, 82, 'single points over the edge of the tower roof'),
    (39.2, 81.2, 42.4, 83.2, 'single points over the edge of the tower roof'),
    (-9.4, -2.8, -8.4, -1.8, 'one stray point in the court'),
    (16, 68.5, 19, 71.5, 'a lamp on the car park'),
    (71.4, 131.4, 74.2, 134.4, 'something thin beside the footway'),
    (55, 140.2, 57.6, 143.2, 'something thin beside the footway'),
    (50, 129, 53.5, 132.5, 'the side of the car park'),
    (53, 134.5, 55.5, 137.5, 'the wall towards the tracks'),
]
X, YS, YN = 29.5, -37.8, 37.8  # the glass skin
BOT, TOP = 549.1, 562.7
FLOORS = (550.2, 553.8, 557.5, 561.05)


def build(b):
    skin(b)
    lower(b)
    roof(b)
    court(b)
    signs(b)
    hall(b)
    row(b)
    canopy(b)


def rounded(x0, y0, x1, y1, r, n):
    out = []
    for cx, cy, a in ((x1 - r, y0 + r, -90), (x1 - r, y1 - r, 0), (x0 + r, y1 - r, 90), (x0 + r, y0 + r, 180)):
        out += [
            (cx + r * math.cos(math.radians(a + 90 * i / n)), cy + r * math.sin(math.radians(a + 90 * i / n)))
            for i in range(n + 1)
        ]
    return out


def skin(b):
    """The box of glass that hangs over the square: three storeys between the edges of its floors, the panes going on over the edge of the roof."""
    p = rounded(-X, YS, X, YN, 0.9, b.pick(4, 1, 1))
    g = offset(p, -0.22)
    with b.part('glass'):
        b.flat(p, BOT, 'concrete', up=False, tone=-14)
        b.prism(p, BOT, FLOORS[0], 'aluminium', top=False)
        if b.lod == 2:
            b.prism(p, FLOORS[0], FLOORS[3], 'glass-wall', top=False)
            b.prism(p, FLOORS[3], TOP, 'aluminium', top=False)
            b.flat(p, TOP - 0.02, 'green-roof')
            return
        b.prism(g, FLOORS[0] - 0.1, FLOORS[3] + 0.1, 'glass-wall', top=False)
        for z0, z1 in ((FLOORS[0] - 0.02, FLOORS[0] + 0.14), (FLOORS[3] - 0.14, 561.75)):
            b.rings([[(x, y, z) for x, y in q] for q, z in ((g, z0), (p, z0), (p, z1), (g, z1))], 'aluminium')
        i = offset(p, -0.12)
        b.prism(offset(p, -0.03), 561.7, TOP, 'glass-roof', top=False)
        b.rings(
            [
                [(x, y, TOP) for x, y in offset(p, -0.03)],
                [(x, y, TOP - 0.02) for x, y in i],
                [(x, y, 561.2) for x, y in offset(p, -1.0)],
            ],
            'glass-roof',
        )
        b.rings(
            [
                [(x, y, TOP - 0.16) for x, y in p],
                [(x, y, TOP) for x, y in p],
                [(x, y, TOP) for x, y in i],
                [(x, y, TOP - 0.03) for x, y in i],
            ],
            'aluminium',
        )


def shop(b, a, c, z0, z1, bay=2.3, mat='black', kick=0.25, head=0.55, tone=None, skip=(), depth=0.12):
    """Shop windows between dark posts."""
    l = math.dist(a, c)
    n = max(1, round(l / bay))
    s = l / n
    b.wall(
        a,
        c,
        z0,
        z1,
        mat,
        [
            O(s * (i + 0.5), z0 + kick, s - 0.32, z1 - z0 - kick - head, depth=depth, tone=tone or 0)
            for i in range(n)
            if i not in skip
        ],
    )


WE, WW, WS = 26.6, -26.9, -35.9  # the shops, set back under the box
E0, E1 = -6.8, 7.4  # the open entrance between them


def lower(b):
    with b.part('shops'):
        in_ = [
            (WW, WS),
            (E0, WS),
            (E0, -20.0),
            (E1, -20.0),
            (E1, WS),
            (WE, WS),
            (WE, 33.7),
            (WE, YN - 1.3),
            (WW, YN - 1.3),
        ]
        if b.lod == 2:
            for a, c in zip(in_, in_[1:] + in_[:1]):
                b.face([(*a, 538), (*c, 538), (*c, BOT), (*a, BOT)], 'black', tone=24)
            b.box(E1 - 0.2, -40.5, 544.5, 28.2, WS, 545.3, 'concrete', bottom=True)
            b.box(WE - 0.2, -27, 544.5, 30.5, 19, 545.25, 'concrete', bottom=True)
            return
        side = (
            (in_[0], in_[1]),
            (in_[1], in_[2]),
            (in_[3], in_[4]),
            (in_[4], in_[5]),
            (in_[5], in_[7]),
            (in_[7], in_[8]),
            (in_[8], in_[0]),
        )
        for i, (a, c) in enumerate(side):
            shop(
                b,
                a,
                c,
                540.75 if i < 4 else 539.6,
                544.6,
                2.3 if i < 4 else 3.4,
                skip=() if i < 4 else (3, 7, 8, 12, 16) if i == 4 else (1, 3, 5, 8, 12, 14),
            )
            shop(
                b,
                a,
                c,
                545.2,
                BOT + 0.05,
                2.3 if i < 4 else 3.4,
                kick=0.13,
                head=0.6,
                skip=() if i < 4 else (2, 5, 9, 10, 15),
            )
        b.prism(in_, 538, 540.76, 'black', top=False)
        b.prism(offset(in_, 0.02), 544.5, 545.3, 'black', top=False)
        # the way in: dark at the back, a gallery half way up, two columns
        b.wall(
            (E0, -20.12),
            (E1, -20.12),
            540.5,
            BOT + 0.05,
            'dark',
            [
                O(2.6, 540.9, 3.6, 3.0, depth=0.3, glass='glass', tone=20),
                O(11.6, 540.9, 3.6, 3.0, depth=0.3, glass='glass', tone=20),
            ],
        )
        b.box(E0, -33.4, 544.55, E1, -20, 545.25, 'concrete', bottom=True)
        b.flat(rect(E0, -37.4, E1, -20), 540.98, 'paving')
        for y in (-36.6, -27.5):
            b.box(-0.15, y - 0.35, 540, 0.45, y + 0.35, BOT, 'granite', top=False)
        b.rail([(E0, -33.3), (E1, -33.3)], 545.25, 1.05)
        b.lod or b.box(E0 + 0.1, -33.36, 545.3, E1 - 0.1, -33.32, 546.15, 'glass-roof', bottom=True)
    with b.part('terrace'):
        S = 'concrete'
        b.box(WW - 0.4, -37.1, 544.55, E0 + 0.45, WS + 0.3, 545.25, S, bottom=True)  # over the shops on the left
        b.box(WE - 0.1, -26.6, 544.55, 30.5, 19.0, 545.25, S, bottom=True)  # along the Bollwerk
    with b.part('restaurant terrace'):
        b.prism(
            [(E1 - 0.5, WS + 0.3), (E1 - 0.5, -40.5), (28.3, -40.5), (28.3, WS + 0.3)],
            544.75,
            545.3,
            'concrete',
            bottom=True,
        )
        b.prism(
            [
                (E1 - 0.4, -36.3),
                (E1 - 0.4, -40.42),
                (28.2, -40.42),
                (28.2, -36.3),
                (28.12, -36.3),
                (28.12, -40.34),
                (E1 - 0.32, -40.34),
                (E1 - 0.32, -36.3),
            ],
            545.28,
            546.35,
            'glass-roof',
        )
        for i in range(12) if b.lod == 0 else ():
            x = E1 - 0.36 + i * 1.88
            b.box(x - 0.04, -40.47, 545.28, x + 0.04, -40.38, 546.38, 'steel')
        for i in range(3):  # its awnings
            x0 = E1 - 0.2 + i * 7.0
            b.hull(
                [
                    (x, y, z)
                    for x in (x0, x0 + 6.85)
                    for y, z in ((-36.6, 549.15), (-36.6, 549.0), (-40.0, 547.5), (-40.0, 547.38))
                ],
                'white-metal',
            )


R0 = (-21.6, -29.75, 21.75, 22.65)  # the raised ring round the court
C0 = (-15.95, -23.95, 15.95, 16.95)  # the court


def roof(b):
    from shapely.geometry import box

    G = 'green-roof'
    with b.part('roof'):
        if b.lod < 2:
            b.flat(
                box(-X + 0.95, YS + 0.95, X - 0.95, 29.35).difference(
                    box(*[q + (0.3 if i < 2 else -0.3) for i, q in enumerate(R0)])
                ),
                561.3,
                G,
            )
            b.wall((-X + 0.4, 29.35), (X - 0.4, 29.35), 561.2, 562.0, 'aluminium')
        ring = box(*R0).difference(box(*C0))
        b.prism(ring, 561.05, 564.3, 'aluminium', top=False)
        b.flat(ring, 564.3, G)
        if b.lod == 0:
            grow = lambda q, d: box(q[0] - d, q[1] - d, q[2] + d, q[3] + d)
            for g in (grow(R0, 0.12).difference(grow(R0, -0.3)), grow(C0, 0.3).difference(grow(C0, -0.05))):
                b.prism(g, 564.15, 564.5, 'aluminium', bottom=True)
            for x, y, h in ((18.8, 19.8, 567.6), (4.6, -27.6, 567.5), (-18.0, 19.4, 567.5)):
                b.lathe(x, y, [(0.06, 564.28), (0.06, h)], 'steel', 5, 40)
        # the glass over the northern hall
        z = lambda y: 562.02 + (y - 29.3) * 0.0835
        b.face(
            [
                (-X + 0.35, 29.3, z(29.3)),
                (X - 0.35, 29.3, z(29.3)),
                (X - 0.35, YN - 0.1, z(YN - 0.1)),
                (-X + 0.35, YN - 0.1, z(YN - 0.1)),
            ],
            'glass-roof',
            tone=-12,
        )
        # plant
        if b.lod == 2:
            b.box(-21, 23.5, 561.3, 23, 26.3, 564.0, 'aluminium')
            return
        for x0, x1 in ((-21.0, -11.2), (-10.6, -0.4), (1.6, 11.6), (12.6, 23.0)):
            b.box(x0, 23.6, 561.2, x1, 26.2, 563.9, 'aluminium', tone=-10)
            n = 6
            for i in range(n) if b.lod == 0 else ():
                u = x0 + (x1 - x0) * (i + 0.5) / n
                b.lathe(u, 24.9, [(0.66, 563.85), (0.66, 564.05), (0.5, 564.05), (0.0, 563.98)], 'steel', 8, 30)
        for q in (
            (22.1, 5.1, 25.7, 14.8, 564.55),
            (22.1, 14.8, 25.2, 22.0, 563.68),
            (-26.1, -21.0, -22.2, -10.9, 564.55),
            (-25.6, -28.8, -21.8, -21.0, 563.7),
            (-24.4, 3.2, -22.0, 11.4, 563.0),
            (12.0, 19.2, 14.8, 22.3, 566.2),
            (-21.4, -7.0, -19.3, -3.5, 566.0),
            (22.5, -9.0, 23.6, 0.8, 562.6),
            (-28.0, 26.7, -26.2, 28.6, 563.9),
        ):
            b.box(q[0], q[1], 561.2, q[2], q[3], q[4], 'aluminium')


def court(b):
    """The court: three glazed storeys round it, and the sheds of glass over the great hall."""
    x0, y0, x1, y1 = C0
    with b.part('court'):
        for a, c in (
            ((x1, y0), (x0, y0)),
            ((x0, y0), (x0, y1)),
            ((x0, y1), (x1, y1)),
            ((x1, y1), (x1, y0)),
        ):  # (their outside is the court)
            if b.lod == 2:
                b.face([(*a, 550.5), (*c, 550.5), (*c, 561.1), (*a, 561.1)], 'glass-wall')
                continue
            b.curtain(a, c, 550.4, 561.05, 3, 1.83 if b.lod == 0 else 4, 'glass-wall', 'aluminium', 0.55, 0.12)
        z0, z1, n = 550.75, 551.35, b.pick(20, 20, 1)
        ys = [-22.6 + 36.6 * i / 20 for i in range(21)]
        b.face([(x0, y0, 551.4), (x1, y0, 551.4), (x1, ys[0], z0), (x0, ys[0], z0)], 'glass-roof')
        b.face([(x0, 14.0, 550.9), (x1, 14.0, 550.9), (x1, y1, 550.9), (x0, y1, 550.9)], 'aluminium')
        if b.lod == 2:
            b.face([(x0, ys[0], z0), (x1, ys[0], z0), (x1, 14.0, 551), (x0, 14.0, 551)], 'glass-roof', tone=-12)
            return
        for i in range(20):
            a, c = ys[i], ys[i + 1]
            b.face([(x0, a, z0), (x1, a, z0), (x1, a + 0.25, z1), (x0, a + 0.25, z1)], 'glass-roof', tone=-30)
            b.face([(x0, a + 0.25, z1), (x1, a + 0.25, z1), (x1, c, z0), (x0, c, z0)], 'glass-roof', tone=-6)
        b.face([(x0, 14.0, z0), (x1, 14.0, z0), (x1, 14.0, 550.9), (x0, 14.0, 550.9)], 'aluminium')


def signs(b):
    a, c = (-X, YS), (X, YS)
    with b.part('signs'):
        P, _ = b.on_wall(a, c)
        u, z, r = 4.2, 559.05, 1.3
        if b.lod < 2:
            n = b.pick(28, 14)
            b.rings(
                [
                    [
                        P(u + r * 1.04 * math.cos(2 * math.pi * i / n), z + r * 1.04 * math.sin(2 * math.pi * i / n), d)
                        for i in range(n)
                    ][::-1]
                    for d in (0.42, 0.0)
                ],
                'white-metal',
                40,
            )
            b.clock(a, c, u, z, r, ring='white-metal', time=(10, 9), proud=0.38)
        else:
            b.clock(a, c, u, z, 1.3, proud=0.1)
        if b.lod == 2:
            return
        b.block(a, c, 51.7, 54.05, 549.95, 550.72, 0.3, 'red')
        s = 54.3
        for w in ('SBB', 'CFF', 'FFS') if b.lod == 0 else ():  # the lettering, as plain strokes
            for ch in w:
                letter(b, P, ch, s, 550.02, 0.42, 0.6)
                s += 0.5
            s += 0.14


STROKES = {
    'S': ((0, 0, 1, 0.2), (0, 0.4, 1, 0.6), (0, 0.8, 1, 1), (0, 0.6, 0.22, 0.8), (0.78, 0.2, 1, 0.4)),
    'B': (
        (0, 0, 0.22, 1),
        (0.22, 0, 1, 0.2),
        (0.22, 0.4, 1, 0.6),
        (0.22, 0.8, 1, 1),
        (0.8, 0.2, 1, 0.4),
        (0.8, 0.6, 1, 0.8),
    ),
    'C': ((0, 0, 1, 0.2), (0, 0.8, 1, 1), (0, 0.2, 0.22, 0.8)),
    'F': ((0, 0, 0.22, 1), (0.22, 0.8, 1, 1), (0.22, 0.4, 0.9, 0.6)),
}


def letter(b, P, ch, u, z, w, h):
    for x0, y0, x1, y1 in STROKES[ch]:
        b._block(P, u + w * x0, u + w * x1, z + h * y0, z + h * y1, 0.2, 'white-metal')


HALL = [
    (-15.0, 37.2),
    (-13.5, 38.3),
    (-7.1, 43.6),
    (0.7, 50.7),
    (7.5, 57.8),
    (13.4, 64.6),
    (18.8, 71.4),
    (26.2, 82.4),
    (27.6, 83.7),
    (31.0, 89.0),
    (31.2, 92.6),
    (36, 92.6),
    (36, 45),
    (27.3, 40.2),
    (27.3, 37.2),
]


def hall(b):
    """The low roof behind the glass building, its edge bent along the car park."""
    with b.part('hall'):
        b.prism(HALL, 537, 549.9, 'concrete', top='gravel')
        if b.lod == 2:
            return
        for p, q in zip(HALL[:11], HALL[1:11]):
            (P, l) = b.on_wall(q, p)
            b._bar(lambda s, z, d=0.0: P(s, z, d - 0.15), 0, l, 549.7, 550.35, 0.3, 'concrete')
        b.box(-3.3, 38.4, 549.8, 2.4, 42.2, 553.55, 'concrete')


DECK = [
    (27.0, 33.7),
    (42.8, 33.7),
    (51.0, 59.5),
    (55.3, 71.7),
    (60.2, 85.5),
    (65.8, 105),
    (69.6, 117.5),
    (74.2, 132.6),
    (69.3, 134.1),
    (71.1, 139.9),
    (64.3, 142.0),
    (67.8, 152.6),
    (61.3, 154.3),
    (50.6, 126.6),
    (39.5, 127.0),
    (39.5, 100),
    (27.0, 60),
]


def block(b, x0, y0, w, d, z0, z1, floors, bay, foot, band=0.7, mat='black'):
    """One house of the row: glass all over, so plain walls between dark edges, a flat green roof. (x0, y0): its south-west corner."""
    with b.at(x0, y0, turn=-3.0):
        r = rect(0, 0, w, d)
        fh = (z1 - z0) / floors
        b.prism(r, foot, z0, 'concrete', top=False, bottom=True)
        for a, c in zip(r, r[1:] + r[:1]):
            b.curtain(a, c, z0, z1, floors, bay, 'glass-wall', mat, band, 0.15)
        e = offset(r, 0.35)
        b.prism(e, z1 - 0.1, z1 + 0.42, 'black', top=False, bottom=True)
        if b.lod == 2:
            b.flat(e, z1 + 0.42, 'green-roof')
            return
        i = offset(r, -0.15)
        b.rings(
            [[(x, y, z1 + 0.42) for x, y in e], [(x, y, z1 + 0.42) for x, y in i], [(x, y, z1 - 0.04) for x, y in i]],
            'aluminium',
        )
        b.flat(i, z1 - 0.04, 'green-roof')


def row(b):
    with b.part('deck'):
        # the footway one storey up, and the shops under it, set back from the street
        b.prism(DECK, 544.4, 545.35, 'concrete', top='paving', bottom=True)
        back = [
            (27, 34.5),
            (37.5, 34.5),
            (49.6, 76.6),
            (61.6, 126.3),
            (66.5, 140),
            (62.5, 141),
            (64.5, 151.5),
            (61.6, 152.5),
            (51.6, 126),
            (39.8, 126),
            (39.8, 100),
            (27.2, 60),
        ]
        if b.lod == 2:
            b.prism(back, 537, 544.5, 'black', top=False, tone=24)
        else:
            for a, c in zip(back, back[1:4]):
                shop(b, a, c, 539.0 if a[1] < 70 else 537.9, 544.45, 2.4)
            b.prism(
                [
                    (27, 34.95),
                    (37.1, 34.95),
                    (49.1, 76.7),
                    (61.1, 126.2),
                    (65.9, 139.7),
                    (62.4, 140.9),
                    (64.4, 151.4),
                    (61.7, 152.4),
                    (51.7, 125.9),
                    (39.8, 125.9),
                    (39.8, 100),
                    (27.2, 60),
                ],
                536.5,
                544.45,
                'black',
                top=False,
            )
            edge = [
                (27.1, 33.85),
                (42.65, 33.85),
                (50.85, 59.55),
                (55.15, 71.75),
                (60.05, 85.55),
                (65.65, 105.05),
                (69.45, 117.55),
                (74.0, 132.55),
            ]
            for p, q in zip(edge, edge[1:]):
                P, l = b.on_wall(p, q)
                b._bar(P, 0, l, 545.3, 545.75, 0.25, 'concrete')
            b.rail(edge, 545.7, 0.75)
    with b.part('row'):
        block(b, 18.25, 40.15, 21.6, 21.8, 545.43, 552.9, 2, 1.8, 545.0)
        block(b, 31.95, 83.4, 21.75, 21.7, 545.43, 552.85, 2, 1.8, 545.0)
        block(b, 39.0, 105.0, 21.75, 21.6, 545.43, 552.85, 2, 1.8, 545.0)
    with b.part('tower'):
        block(b, 25.45, 62.35, 21.35, 21.3, 547.55, 573.95, 8, 1.8, 545.0, 0.95, 'steel')
        with b.at(36.65, 72.2, turn=-3.0):
            b.box(-5.5, -5.5, 573.7, 5.5, 5.5, 576.25, 'aluminium', top='gravel')
            b.lod or b.box(-6.1, -6.3, 573.7, -5.0, 1.0, 575.7, 'steel')
        if b.lod == 0:
            for x, y, h in (
                (30.6, 72.4, 580.1),
                (34.2, 66.8, 578.9),
                (41.2, 65.9, 578.8),
                (30.2, 67.2, 578.7),
                (42.5, 77.2, 578.6),
            ):
                b.lathe(x, y, [(0.09, 573.6), (0.09, h)], 'steel', 6, 40)
        if b.lod < 2:
            with b.at(25.45, 62.35, turn=-3.0):
                b.rail([(-0.1, -0.1), (21.45, -0.1), (21.45, 21.4), (-0.1, 21.4), (-0.1, -0.1)], 574.3, 0.5)
    with b.part('row'):
        if b.lod < 2:
            with b.at(25.15, 49.8, turn=-3.0):
                b.box(-2.85, -2.85, 552.7, 2.85, 2.85, 554.3, 'aluminium', top='gravel')
            b.lod or b.lathe(30.1, 54.4, [(0.35, 552.7), (0.35, 553.9), (0.06, 554.0), (0.06, 556.4)], 'steel', 8, 40)
            with b.at(47, 111.4, turn=-3):
                b.box(-1.2, -1.1, 552.7, 1.2, 1.1, 554.1, 'aluminium')


def canopy(b):
    """The roof between the glass building and the post bus station: 17 by 9 cushions on a steel grid."""
    x0, y0, x1, y1, z = -64.65, 24.25, -30.0, 42.35, 554.05
    with b.part('canopy'):
        b.box(x0, y0, z - 0.25, x1, y1, z, 'white-metal', bottom=True)
        for x in (-61.5, -48.5, -35.5) if b.lod else (-61.5, -55, -48.5, -42, -35.5):
            for y in (27.5, 39):
                b.lod == 2 or b.lathe(x, y, [(0.2, 536), (0.2, z - 0.2)], 'steel', 10)
                b.lod or b.box(
                    x - 0.6, y - 0.6, 539.5, x + 0.6, y + 0.6, 540.09 if (x, y) != (-35.5, 39) else 540.6, 'concrete'
                )
        if b.lod == 2:
            for x in (-61.5, -35.5):
                for y in (27.5, 39):
                    b.box(x - 0.25, y - 0.25, 536, x + 0.25, y + 0.25, z - 0.2, 'steel')
        if b.lod:
            return
        nx, ny = 17, 9
        dx, dy = (x1 - x0) / nx, (y1 - y0) / ny
        for i in range(nx):
            for j in range(ny):
                u, v = x0 + dx * i, y0 + dy * j
                q = [(u, v, z + 0.01), (u + dx, v, z + 0.01), (u + dx, v + dy, z + 0.01), (u, v + dy, z + 0.01)]
                m = (u + dx / 2, v + dy / 2, z + 0.28)
                b.add([*q, m], [(0, 1, 4), (1, 2, 4), (2, 3, 4), (3, 0, 4)], 'white-metal', 60)
