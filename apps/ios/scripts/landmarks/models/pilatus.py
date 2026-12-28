"""Pilatus Kulm: the old Hotel Pilatus-Kulm (1890), the round Hotel Bellevue (1963) on its ring terrace, the gallery between them (2011), and the stations of the
cable car and of the cogwheel railway, 2,067 m above the sea.

Measured: swissSURFACE3D 2019 (roofs, terraces, eaves, walls), swissBUILDINGS3D and SWISSIMAGE 2024 (outlines). Windows, bands, rings and mullions were read off four photos whose
cameras were solved against the scan (views/pilatus.json); the hotel's southern front agrees within 0.2 m between two of them.
Photos (all on Wikimedia Commons): Mattsjc, "Human structures on top of Mount Pilatus"; Punteador, "Pilatus Kulm – Hotel Bellevue and Hotel Pilatus-Kulm from the Esel", "… below
Oberhaupt at sunrise", "Esel (Pilatus) – summit above Hotel Bellevue", "Hotel Pilatus-Kulm – facade and terrace", "… facade in early morning light" (CC BY-SA 4.0); only looked at:
Bybbisch94, "20240905.Pilatusbahn.027.1" to "032" (CC BY 4.0), Pascal Niederberger, "Pilatus Cogwheel Railway" (CC BY-SA 4.0), Ttrainer, "Pilatus02" (CC BY-SA 3.0).
The covered bridge, its lift and the sloping roof east of the round hotel were built after the scan: outlines and heights are the survey's of 2024 (lifted by 0.4 m, as the scan stands over
the survey everywhere here), their fronts are read off one photo by proportion.
Not seen in any photo: the hotel's northern side, the gallery's last stretch in the north, what stands under the new sloping roof.
Left out: the glass balustrades, tables, parasols, aerials, ropes and machines of the cable car, the tracks, benches, gutters."""

import math
from kit.build import Opening as O, offset
from models.castle import rampart

IGNORE = [
    (
        [(60.6, -12.6), (52.6, -28.9), (54.9, -42.6), (59.4, -42.6), (62.0, -35.0), (57.6, -28.6), (63.2, -14.6)],
        2050,
        2069,
        'covered bridge and lift to the cogwheel station, built 2022/23; the scan is of 2019',
    ),
    (
        [(94.0, 0.2), (85.2, -12.9), (90.8, -16.6), (98.2, -5.2)],
        2066.3,
        2073,
        'sloping roof beside the round hotel, built after the scan of 2019',
    ),
    (
        [
            (7.2, 0.6),
            (24.9, 2.6),
            (35.4, 1.3),
            (35.4, 20.6),
            (28.5, 21.8),
            (12, 18.3),
            (-4, 22),
            (-4, 14.2),
            (7.2, 12.8),
        ],
        2068.0,
        2070.8,
        'parasols, people and tables on the gallery',
    ),
    (
        [(37.5, 1.3), (44.4, 1.4), (44.4, 8.2), (51.3, 8.2), (51.3, 15.6), (43.8, 16.6), (43.8, 10.2), (37.5, 10.2)],
        2068.0,
        2070.9,
        'parasols on the gallery; the large awning at its eastern end stood there in 2019 and is in no photo of 2024',
    ),
    (
        [
            (70.5, 38.2),
            (62, 33.4),
            (55, 25.6),
            (51.2, 17.5),
            (50.6, 2.8),
            (53, -5),
            (59, -14.2),
            (62.3, -12.8),
            (59.4, -4),
            (59.4, 5.8),
            (63, 12.6),
            (68, 15.6),
            (72.5, 16.4),
        ],
        2067.3,
        2070.2,
        'people, telescopes and parasols on the ring terrace',
    ),
    (
        [(51.2, 1), (60.3, 0.6), (60.3, 5), (51.2, 5)],
        2070.2,
        2083,
        'three single points in the air over the ring terrace, up to 15 m: a rope or a bird, nothing stands there in the photos',
    ),
    (
        [(-79.6, -5.4), (-78.4, -10.8), (-72.3, -7.8), (-70.9, -12.4), (-35.0, 0.2), (-34, 9), (-42, 8.1), (-77, -3.8)],
        2064.0,
        2067.2,
        'parasols, guests and lamps on the hotel terrace',
    ),
    ([(79.5, -5.9), (81.0, -5.9), (81.0, -3.8), (79.5, -3.8)], 2080.2, 2082, 'a satellite dish on the round hotel'),
    ([(81.5, 30.7), (82.7, 30.7), (82.7, 33.2), (81.5, 33.2)], 2075.2, 2078, 'aerials behind the cable car station'),
]

WALL, STONE, SHUT, ZINC, GREY = 'plaster', 'granite', 'bronze', 'zinc', 'concrete'
G = [
    (-0.39, -0.81),
    (24.92, 2.13),
    (41.79, -0.10),
    (50.53, 2.79),
]  # the gallery's southern front, its northern one, its western end
N = [(51.4, 18.13), (28.56, 22.35), (11.95, 18.78), (-10.59, 24.13)]
W = [(-11.04, 18.95), (-9.35, 12.18)]
DECK, TOP = 2067.49, 2067.87
C, R = (80.9, 8.83), 30.94  # the ring terrace
RING, RIM, SILL = 2066.95, 2067.93, 2066.33
M = (74.84, 0.97)  # the round hotel
arc = lambda r, a0, a1, n, c=C: [
    (
        c[0] + r * math.cos(math.radians(a0 + (a1 - a0) * i / n)),
        c[1] + r * math.sin(math.radians(a0 + (a1 - a0) * i / n)),
    )
    for i in range(n + 1)
]


def build(b):
    hotel(b)
    wing(b)
    terraces(b)
    gallery(b)
    ring(b)
    bellevue(b)
    cable(b)
    cogwheel(b)
    east(b)


def slant(b, top, foot, wall, roof, skip=()):
    """A body under a sloping roof: its corners (x, y, z) counter-clockwise."""
    n = len(top)
    for i in range(n):
        if i in skip:
            continue
        a, c = top[i], top[(i + 1) % n]
        b.face([(*a[:2], foot), (*c[:2], foot), c, a], wall)
    b.add(top, [(0, i, i + 1) for i in range(1, n - 1)], roof)


def plate(b, top, low, mat, under='wood-dark'):
    """A roof's plate: its corners (x, y, z) counter-clockwise, all in one plane or folded where a second list goes on; low: the level of its flat underside, or
    ('thick', t)."""
    z = (lambda q: q[2] - low[1]) if isinstance(low, tuple) else (lambda q: low)
    b.face(top, mat)
    for a, c in zip(top, top[1:] + top[:1]):
        b.face([(*a[:2], z(a)), (*c[:2], z(c)), c, a], mat)
    if b.lod < 2:
        b.face([(*q[:2], z(q)) for q in top[::-1]], under)


# --- the old hotel


def windows(b, a, c, z0, z1, ws, more=(), foot=False):
    """A wall with framed windows (u, z of the middle, width, height, leaves) and their shutters."""
    ops = [
        O(
            u,
            z - h / 2,
            w,
            h,
            depth=0.22,
            frame=(0.14, 0.04),
            frame_mat=STONE,
            sill=(0.18, 0.12, 0.14),
            bars=(n, 1) if n > 2 else None,
            bar=0.14,
            bar_mat=STONE,
        )
        for u, z, w, h, n in ws
    ]
    b.wall(a, c, z0, z1, WALL, ops + list(more))
    if b.lod:
        return
    P, _ = b.on_wall(a, c)
    for u, z, w, h, n in ws:
        for s in (-1, 1):
            m = u + s * (w / 2 + 0.38)
            b._block(P, m - 0.21, m + 0.21, z - h / 2, z + h / 2, 0.07, SHUT)


FONT = {
    'P': [(0, 0, 0, 1), (0, 1, 0.8, 1), (0.8, 1, 0.8, 0.5), (0, 0.5, 0.8, 0.5)],
    'I': [(0.4, 0, 0.4, 1)],
    'L': [(0, 0, 0, 1), (0, 0, 0.8, 0)],
    'A': [
        (0, 0, 0, 0.75),
        (0.8, 0, 0.8, 0.75),
        (0, 0.4, 0.8, 0.4),
        (0, 0.75, 0.25, 1),
        (0.25, 1, 0.55, 1),
        (0.55, 1, 0.8, 0.75),
    ],
    'T': [(0.4, 0, 0.4, 1), (0, 1, 0.8, 1)],
    'U': [(0, 0.1, 0, 1), (0.8, 0.1, 0.8, 1), (0, 0, 0.8, 0)],
    'S': [(0, 0, 0.8, 0), (0.8, 0, 0.8, 0.5), (0, 0.5, 0.8, 0.5), (0, 0.5, 0, 1), (0, 1, 0.8, 1)],
    '=': [(0.1, 0.35, 0.7, 0.35), (0.1, 0.65, 0.7, 0.65)],
    'K': [(0, 0, 0, 1), (0, 0.45, 0.75, 1), (0.2, 0.55, 0.8, 0)],
    'M': [(0, 0, 0, 1), (0.9, 0, 0.9, 1), (0, 1, 0.45, 0.45), (0.45, 0.45, 0.9, 1)],
}


def letters(b, a, c, text, u, z, step, h, mat):
    P, _ = b.on_wall(a, c)
    t = 0.075
    for i, k in enumerate(text):
        for j, (x0, z0, x1, z1) in enumerate(FONT[k]):
            p, q = (u + i * step + x0 * h * 0.8, z + z0 * h), (u + i * step + x1 * h * 0.8, z + z1 * h)
            l = math.dist(p, q)
            d = ((q[0] - p[0]) / l, (q[1] - p[1]) / l)
            n = (-d[1], d[0])
            e = t * 0.98
            b.face(
                [
                    P(v[0] + s * n[0] * t + g * d[0] * e, v[1] + s * n[1] * t + g * d[1] * e, 0.03)
                    for v, s, g in ((p, -1, -1), (q, -1, 1), (q, 1, 1), (p, 1, -1))
                ],
                mat,
            )


SIDE = (-87.3, -8.311)  # where the terrace's western wall meets the tower
ROWS = [2.05, 4.85, 7.15, 9.7, 12.3, 15.25, 17.8, 20.1, 22.85, 25.6, 28.1, 30.4, 32.95, 35.4]


def hotel(b):
    F = 2063.4
    with b.part('hotel'), b.at(-77.579, -3.010, 0, 18.753):
        L, H = 37.17, 2074.72
        S, E, NE, NW = (0, 0), (L, 0), (L + 0.1, 11.45), (0, 11.45)
        ws = [(u, z, 0.95, 1.4, 2) for z in (2073.5, 2070.72) for u in ROWS] + [
            (u, 2067.95, 0.95, 1.35, 2) for u in ROWS[:5]
        ]
        ws += (
            [(u, 2065.05, 1.05, 2.2, 2) for u in ROWS[:5]]
            + [(15.8, 2065.8, 1.1, 2.6, 2)]
            + [(u, 2065.83, 1.1, 2.6, 2) for u in (20.5, 23.45, 26.1, 28.6, 30.9, 33.4, 35.8)]
        )
        door = O(17.8, 2063.5, 1.1, 3.55, depth=0.3, glass='door', frame=(0.2, 0.05), frame_mat=STONE, foot=True)
        windows(b, S, E, F, H, ws, [door])
        ws = [
            (u, z, w, 1.4, n) for z in (2073.45, 2070.75) for u, w, n in ((2.75, 1.7, 3), (6.0, 0.95, 2), (9.2, 1.7, 3))
        ] + [(2.9, 2065.85, 1.15, 2.3, 2), (9.05, 2065.85, 1.15, 2.3, 2)]
        z = lambda w: 2075.0 + 0.0455 * (w - 0.3)
        e, n = 37.95, 12.05
        b.face([(*E, H), (*NE, H), (*NE, z(11.45) - 0.3)], WALL)
        windows(
            b,
            E,
            NE,
            F,
            H,
            ws,
            [O(6.02, 2063.5, 1.05, 3.65, depth=0.3, glass='door', frame=(0.2, 0.05), frame_mat=STONE, foot=True)],
        )
        b.wall(NE, NW, 2056, z(11.45) - 0.3, WALL)
        b.wall(NW, (0, 10.4), 2056, z(11.45) - 0.3, WALL)
        e, n, o = (e, n, -1) if b.lod < 2 else (L + 0.1, 11.45, 0)
        plate(b, [(o, -0.04, z(0)), (e, -0.04, z(0)), (e, n, z(n)), (o, n, z(n))], ('thick', 0.42), 'gravel')
        if b.lod < 2:
            b.box(0.9, -0.78, 2074.3, e + 0.02, 0.05, 2074.64, 'gravel', bottom='wood-dark')
        if b.lod < 2:
            b.band([S, E, NE, NW], 2069.12, 2069.48, 0.1, STONE, closed=False)
            for x, y, h in ((8.9, 8.6, 1.35), (26.6, 6.6, 1.2)):
                b.box(x, y, 2074.9, x + 0.75, y + 0.75, z(y) + h, WALL)
        if b.lod == 0:
            letters(b, S, E, 'PILATUS=KULM', 19.15, 2067.62, 1.105, 1.08, 'black')
            b.block(S, E, L - 0.2, L + 0.04, F, 2069.12, 0.06, STONE)
            b.block(E, NE, -0.04, 0.7, F, 2069.12, 0.06, STONE)
        if b.lod < 2:  # the ventilation behind the roof
            b.box(2.0, 11.9, 2071.5, 19.5, 14.0, 2074.3, ZINC, bottom=True)
            b.box(18.9, 11.95, 2071.5, 22.95, 15.0, 2075.0, ZINC, bottom=True)
            b.box(15.7, 12.15, 2074.2, 18.95, 14.2, 2077.45, ZINC)
            b.lathe(10.6, 12.95, [(1.05, 2074.2), (1.05, 2076.7), (1.4, 2077.8), (0, 2077.8)], ZINC, 14)
            b.lathe(14.1, 13.05, [(0.7, 2074.2), (0.7, 2076.5), (1.0, 2076.7), (0.6, 2077.4), (0, 2077.4)], ZINC, 14)
    with b.part('tower'):
        b.wall((-89.4, -9.323), SIDE, 2056, 2063.4, 'rubble')
    with b.part('tower'), b.at(-88.856, -9.061, 0, 25.728):
        ws = (
            [(u, z, 0.95, 1.35, 2) for z in (2073.45, 2070.65, 2067.98) for u in (3.55, 5.85, 7.6, 9.55, 11.75)]
            + [(0.3, z, 0.95, 1.35, 2) for z in (2073.5, 2070.72)]
            + [(0.6, 2065.6, 1.05, 2.2, 2), (11.85, 2065.0, 0.95, 1.5, 2)]
        )
        windows(b, (-1.8, 0), (13.75, 0), F, 2074.9 if b.lod == 2 else 2074.72, [(u + 1.8, *r) for u, *r in ws])
        b.wall((13.75, 0), (13.75, 1.2), F, 2074.72, WALL)
        b.wall((-2.45, 9.3), (-1.8, 0), 2056, 2074.9, WALL)
        b.wall((14.3, 11.4), (1.9, 11.4), 2056, 2074.9, WALL)
        z = lambda w: 2075.12 + 0.0375 * w
        if b.lod == 2:
            b.wall((1.9, 11.4), (-2.45, 9.3), 2056, 2074.9, WALL)
            b.flat([(-1.8, 0), (1.9, 0), (1.9, 11.4), (-2.45, 9.3)], 2074.9, 'gravel')
            b.prism(
                [(1.4, -0.3), (14.2, -0.3), (14.6, 12), (1.5, 12)], 2074.5, 2077.98, WALL, top='gravel', bottom=True
            )
            return
        plate(
            b,
            [
                (-2.25, 0, z(0)),
                (1.9, 0, z(0)),
                (1.9, 11.7, z(11.7)),
                (1.1, 11.7, z(11.7)),
                (-1.53, 9.75, z(9.75)),
                (-3.0, 9.6, z(9.6)),
            ],
            2074.7,
            'gravel',
        )
        b.wall((1.9, 11.4), (-2.45, 9.3), 2056, 2074.9, WALL)
        if b.lod < 2:
            b.box(-2.3, -0.78, 2074.3, 14.0, 0.05, 2074.66, 'gravel', bottom='wood-dark')
        w = [
            (1.7, 0.02),
            (13.8, 0.02),
            (13.9, 8.9),
            (16.1, 8.7),
            (16.3, 10.6),
            (13.9, 10.8),
            (13.9, 11.75),
            (1.8, 11.75),
        ]
        T = 2077.62
        for i in range(8):
            a, c = w[i], w[(i + 1) % 8]
            z0 = 2074.5
            q = {
                0: [(u - 1.7, 2076.25, 0.9, 1.3, 2) for u in (3.55, 5.85, 9.25, 11.65)],
                1: [(2.5, 2076.35, 0.9, 1.3, 2), (7.4, 2076.35, 0.9, 1.3, 2)],
            }.get(i, [])
            windows(b, a, c, z0, T, q) if q else b.wall(a, c, z0, T, WALL)
        h = lambda u: 2078.06 - 0.03 * abs(u - 8)
        west = [(1.08, -0.67), (8.0, -0.67), (8.0, 12.36), (1.17, 12.35)]
        rest = [
            (8.0, -0.67),
            (14.54, -0.66),
            (14.59, 8.34),
            (16.7, 8.09),
            (16.94, 11.09),
            (14.6, 11.38),
            (14.62, 12.37),
            (8.0, 12.36),
        ]
        with b.part('roof'):
            for p in (west, rest):
                b.face([(x, y, h(x)) for x, y in p], 'gravel')
                if b.lod < 2:
                    b.flat(p, 2077.5, 'wood-dark', up=False)
                for (x0, y0), (x1, y1) in zip(p, p[1:] + p[:1]):
                    if (x0, x1) != (8.0, 8.0):
                        b.face([(x0, y0, 2077.5), (x1, y1, 2077.5), (x1, y1, h(x1)), (x0, y0, h(x0))], 'gravel')
        if b.lod == 0:  # the glazed porch of the entrance
            b.box(3.9, -1.65, 2063.4, 7.4, 0.02, 2065.5, 'glass', top=False)
            plate(
                b,
                [(3.7, -1.9, 2065.5), (7.6, -1.9, 2065.5), (7.6, 0.02, 2066.35), (3.7, 0.02, 2066.35)],
                ('thick', 0.1),
                'copper',
                'copper',
            )
            for x, s in ((3.9, 1), (7.4, -1)):
                b.face([(x, -1.65, 2065.5), (x, 0, 2065.5), (x, 0, 2066.25)][::-s], 'glass')
        if b.lod < 2:
            b.flag(7.9, 1.2, 2077.95, 5.2, 2.0)


def wing(b):
    a, c = (-103.926, -18.789), (-89.10, -9.17)
    z = lambda x, y: 2069.82 + 0.0275 * ((x + 100) * -0.24 + (y + 10) * 0.97)
    with b.part('wing'):
        if b.lod == 2:
            b.prism(
                [a, c, (-94.6, -1.75), (-97.5, -3.7), (-99.2, -2.4), (-109.2, -9.0), (-109.15, -10.4)],
                2056,
                2069.75,
                WALL,
                top='gravel',
            )
            return
        ops = [
            O(
                u,
                2064.5,
                1.15,
                2.25,
                depth=0.25,
                frame=(0.14, 0.04),
                frame_mat=STONE,
                head='cornice',
                sill=(0.2, 0.12, 0.15),
            )
            for u in (2.85, 6.15, 9.3, 12.45, 15.7)
        ]
        b.wall(a, c, 2063.1, 2069.4, WALL, ops)
        P, l = b.on_wall(a, c)
        b.wall(
            P(0, 0, 0.12),
            P(l, 0, 0.12),
            2056,
            2063.2,
            'rubble',
            [O(u, 2061.8, 0.55, 0.85, depth=0.3, glass='dark') for u in (3.05, 5.9, 9.25, 12.3)],
        )
        b.face([P(0, 2063.2, 0), P(0, 2063.2, 0.12), P(l, 2063.2, 0.12), P(l, 2063.2, 0)], STONE)
        b.face([P(0, 2056, 0), P(0, 2056, 0.12), P(0, 2063.2, 0.12), P(0, 2063.2, 0)], 'rubble')
        if b.lod == 0:
            for q in ops:
                for s in (-1, 1):
                    m = q.u + s * (q.w / 2 + 0.47)
                    b._block(P, m - 0.3, m + 0.3, q.z, q.z + q.h, 0.07, SHUT)
        w = [a, (-109.15, -10.4), (-109.2, -9.0), (-99.2, -2.4), (-97.5, -3.7), (-94.6, -1.75)]
        for p, q in zip([w[5], w[4], w[3], w[2], w[1]], [w[4], w[3], w[2], w[1], w[0]]):
            b.wall(p, q, 2056, 2069.4 if q == a else 2069.6, WALL)
        r = [
            (-103.6, -19.55),
            (-89.04, -10.08),
            (-90.33, -10.0),
            (-95.35, -2.36),
            (-97.67, -3.88),
            (-99.07, -2.02),
            (-109.6, -8.75),
            (-109.42, -10.55),
        ]
        plate(b, [(x, y, z(x, y)) for x, y in r], ('thick', 0.4), 'gravel')
    with b.part('annex'):
        slant(
            b,
            [
                (-99.47, -1.49, 2072.52),
                (-97.6, -3.84, 2072.57),
                (-95.35, -2.36, 2072.94),
                (-93.13, 1.63, 2073.47),
                (-90.31, 3.46, 2073.92),
                (-91.55, 6.09, 2073.96),
                (-95.17, 4.13, 2073.40),
            ],
            2056,
            WALL,
            'gravel',
        )
        b.box(-97.75, -3.55, 2071.5, -97.1, -2.85, 2076.4, WALL)  # (its chimney is only in the scan)


# --- the terraces before it

TS = [(-70.95, -11.80), (-35.76, 0.11), (-23.85, 4.14), (-0.57, -0.66)]


def terraces(b):
    LOW = [
        (-93.59, -12.26),
        (-91.11, -16.11),
        (-87.67, -14.83),
        (-85.67, -19.11),
        (-69.14, -11.19),
        (-70.95, -11.6),
        (-72.27, -7.9),
        (-84.71, -13.9),
        (-86.46, -10.16),
    ]
    D = 2063.66
    with b.part('hotel terrace'):
        b.flat(
            [
                (-86.46, -10.16),
                (-84.71, -13.9),
                (-72.27, -7.9),
                *TS,
                (-9.35, 12.18),
                (-11.04, 18.95),
                (-28.8, 19.3),
                (-46.49, 21.1),
                (-80, 4),
                SIDE,
            ],
            D,
            'paving',
        )
        k = [
            SIDE,
            (-9.4, 12.1),
            (-11.06, 18.9),
            (-28.8, 19.26),
            (-46.45, 21.06),
            (-80, 3.98),
        ]  # its body, seen from the north only
        for p, q in zip(k[1:], k[2:] + k[:1]):
            b.wall(p, q, 2054.5, D, GREY)
        a, c = TS[0], TS[1]
        P, l = b.on_wall(a, c)  # the glazed front under it
        b.wall(P(0, 0, 0.1), P(l, 0, 0.1), 2054.5, 2058.5, 'rubble')
        b.face([P(0, 2058.5, 0), P(0, 2058.5, 0.1), P(l, 2058.5, 0.1), P(l, 2058.5, 0)], GREY)
        b.curtain(a, c, 2058.4, 2063.3, 1, l / 20, band=0.3, slab=GREY, fin=0.16, fin_w=0.14, fin_mat=GREY)
        if b.lod < 2:
            b._block(P, -0.1, l, 2063.2, D + 0.02, 0.22, GREY)
        else:
            b.face([P(0, 2063.2), P(l, 2063.2), P(l, D), P(0, D)], GREY)
        a, c = (-72.27, -7.9), TS[0]
        b.wall(a, c, 2054.5, D, GREY)
        b.wall(SIDE, (-86.46, -10.16), 2054.5, D, 'rubble')
        b.wall(
            (-84.71, -13.9),
            (-72.27, -7.9),
            2059.8,
            D,
            'rubble',
            []
            if b.lod == 2
            else [O(u, 2060.1, 2.3, 2.5, depth=0.8, glass='dark', foot=True) for u in (1.9, 5.0, 8.1, 11.2)],
        )
        b.wall((-86.46, -10.16), (-84.71, -13.9), 2059.8, D, 'rubble')
        b.rail([(-86.46, -10.16), (-84.71, -13.9), (-72.27, -7.9), TS[0], TS[1]], D, 1.15, 'steel', step=2.0, r=0.035)
        if b.lod < 2:
            rampart(b, TS[1:], offset(TS[1:], -0.32, False), 2064.5, 2062.3, GREY)
        if b.lod < 2:
            b.lathe(-81.85, -11.85, [(0.5, D - 0.1), (0.5, 2068.95), (0, 2068.95)], 'steel', 14)  # a flue
            # the concrete parapet over the lower walk
        q = offset(TS[1:], -0.6 if b.lod < 2 else 0, False)
        for p, s in zip(q, q[1:]):
            b.wall(p, s, 2054.5, 2062.5 if b.lod < 2 else D, 'rubble')
        b.wall(q[-1], (-0.4, 1.0), 2054.5, D, 'rubble')
        if b.lod < 2:
            both(b, [(-35.72, 0.13, 2054.5), (*q[0], 2054.5), (*q[0], D - 0.05), (-35.72, 0.13, D - 0.05)], 'rubble')
        if b.lod < 2:
            b.flat([*TS[1:], *q[::-1]], 2062.3, GREY, up=False)
        if b.lod < 2:
            b.prism(
                [(-35.3, -1.6), (-23.7, 2.3), (-21.4, 1.55), (-21.0, 3.45), (-23.85, 4.05), (-35.7, 0.05)],
                2054.5,
                2060.35,
                GREY,
            )
            b.stairs((-21.4, 1.55), (-21.0, 3.3), 2056.9, 2060.35, 5.2, GREY)
    with b.part('lower terrace'):
        b.flat(LOW, 2060.12, 'paving')
        b.wall(LOW[8], LOW[0], 2053.5, 2060.12, 'rubble')
        path = LOW[:5]
        q = offset(path, 0.12, False)
        for p, s in zip(path, path[1:]):
            b.wall(p, s, 2053.5, 2060.12, 'rubble')
        if b.lod < 2:
            b.band(path, 2059.7, 2060.14, 0.12, GREY, closed=False)
        b.rail(path[1:], 2060.12, 1.1, 'steel', step=2.0, r=0.035)
    with b.part('service building'):
        if b.lod < 2:
            b.prism(
                [
                    (-86.6, -16.9),
                    (-84.5, -21.61),
                    (-75.71, -17.4),
                    (-75.22, -18.42),
                    (-73.38, -17.54),
                    (-73.87, -16.52),
                    (-70.64, -14.97),
                    (-71.83, -12.62),
                ],
                2050,
                2057.4,
                GREY,
            )
    with b.part('north terrace'):
        V = [(-46.49, 21.18), (-28.82, 19.43), (-10.7, 19.05)]
        rampart(b, V, offset(V, -0.45, False), 2068.6, 2063, GREY)
        if b.lod == 0:
            b.block(V[0], V[1], 1.0, 2.4, 2063.4, 2066.3, 0.04, 'door')
            b.block(V[0], V[1], 5.6, 6.6, 2063.4, 2065.9, 0.04, 'door')
        b.prism(
            [(-46.4, 21.0), (-28.8, 19.2), (-10.9, 18.85), (-10.45, 23.9), (-28, 26.5), (-44.5, 27)],
            2054.5,
            2067.42,
            'paving',
        )
        if b.lod == 2:
            return
        s = [(-27.0, 8.6), (-9.5, 12.3)]
        rampart(b, s, offset(s, -0.3, False), [2064.35, 2068.0], 2063, GREY)
        b.face([(-27, 8.75, 2063.6), (-9.45, 12.4, 2067.2), (-10.75, 19.2, 2067.4), (-28.8, 19.5, 2063.6)], 'paving')


# --- the gallery


def front(b, path, g1, g0, l0, back, foot, posts, wall):
    """A front of the gallery along `path` (outside on the right): under the parapet a band of glass 0.5 m deep between g0 and g1, a band of concrete down to l0, and set
    back under it on the line `back` the old wall of rough stone; posts and openings of that wall for each stretch."""
    near = b.lod < 2
    back = back if near else path
    q = offset(path, -0.5, False) if near else path
    at = lambda p, z: (*p[:2], z)
    for i in range(len(path) - 1):
        a, c, d, e, j = path[i], path[i + 1], q[i], q[i + 1], i + 1
        b.face([at(d, g0[i]), at(e, g0[j]), at(e, g1[j]), at(d, g1[i])], 'glass')
        b.face([at(a, l0[i]), at(c, l0[j]), at(c, g0[j]), at(a, g0[i])], GREY)
        if near:
            b.face([at(d, g1[i]), at(e, g1[j]), at(c, g1[j]), at(a, g1[i])], GREY)
            b.face([at(a, g0[i]), at(c, g0[j]), at(e, g0[j]), at(d, g0[i])], GREY)
            b.face([at(back[i], l0[i]), at(back[j], l0[j]), at(c, l0[j]), at(a, l0[i])], GREY)
        if b.lod == 0:
            P, l = b.on_wall(d, e)
            for u in posts[i]:
                f = u / l
                b._fin(
                    P,
                    u,
                    0.14,
                    g0[i] + (g0[j] - g0[i]) * f - 0.03,
                    g1[i] + (g1[j] - g1[i]) * f + 0.03,
                    0.16,
                    'steel',
                    None,
                )
        b.wall(back[i], back[j], foot[i], max(l0[i], l0[j]) + 0.05, 'rubble', wall[i])


def gallery(b):
    hole = lambda u, z, w=1.1, h=1.15: O(u, z - h / 2, w, h, depth=0.3, frame=(0.16, 0.03), frame_mat=STONE)
    with b.part('gallery'):
        S = [W[1], *G]
        T = [*N[:3]]
        b.flat([*G, *N, *W], DECK, 'paving')
        if b.lod == 2:  # from afar the parapet and the deck are one
            for p, z in (
                (S, [2066.5, 2066.5, 2066.1, 2066.5, 2066.1]),
                ([*N, W[0]], [2065.83, 2066.5, 2066.4, 2066.4, 2066.4]),
            ):
                for a, c, k, m in zip(p, p[1:], z, z[1:]):
                    b.face([(*a, k), (*c, m), (*c, DECK), (*a, DECK)], GREY)
            b.wall(W[0], W[1], 2055.5, DECK, GREY)
        else:
            rampart(b, S, offset(S, -0.32, False), TOP, [2066.5, 2066.5, 2066.1, 2066.5, 2066.1], GREY)
            rampart(
                b, [*N, W[0]], offset([*N, W[0]], -0.32, False), TOP, [2065.83, 2066.5, 2066.4, 2063.3, 2063.3], GREY
            )
        r = [(-9.0, 12.3), (-0.4, 1.0), (24.9, 2.2), (41.85, 0.25), (50.6, 3.1)]
        low, up = 2059.8, 2062.58
        u1 = [x + 0.4 for x in (2.76, 5.28, 8.11, 11.0, 13.75, 16.45, 19.2, 21.95, 24.4)]
        front(
            b,
            S,
            [2066.5, 2066.5, 2066.1, 2066.5, 2066.1],
            [2063.65, 2064.35, 2065.0, 2064.1, 2064.9],
            [2063.35] * 5,
            r,
            [2055.5] * 5,
            [
                [2, 5.2, 8.4, 11.6],
                [1.5, 5.26, 8.93, 9.75, 13.52, 17.3, 18.0, 21.75],
                [1.2, 5.0, 8.72, 9.54, 13.35, 16.4],
                [0.6, 4.37, 4.71],
            ],
            [
                [],
                [hole(u, low) for u in u1] + [hole(u, up) for u in u1[1:]],
                [hole(u, low) for u in (0.9, 3.6, 6.8, 10.2, 13.4, 16.2)] + [hole(u, up) for u in (0.9, 3.4, 6.6)],
                [hole(u, low + 0.2) for u in (1.85, 3.9)],
            ],
        )
        front(
            b,
            T,
            [2065.83, 2066.5, 2066.4],
            [2064.57, 2063.99, 2064.1],
            [2062.94, 2063.28, 2063.3],
            offset(T, -0.35, False),
            [2052, 2052, 2052],
            [[0.75, 3.4, 5.94, 6.8, 8.62, 10.59, 14.46, 15.17, 19.02, 22.6], [0.6, 4.1, 8.1, 12.1, 16.2]],
            [[], []],
        )
        i = offset(T, -0.5, False)[0]
        b.face([(*i, 2062.9), (*N[0], 2062.9), (*N[0], 2066.4), (*i, 2066.4)][::-1], GREY)
        i = offset(S, -0.5, False)[0]
        both(b, [(*W[1], 2063.3), (*i, 2063.3), (*i, 2066.5), (*W[1], 2066.5)], GREY)
        b.wall(N[2], N[3], 2056, 2066.4, GREY)
        b.wall(N[3], W[0], 2054.5, 2066.4, GREY)
        b.wall(W[0], W[1], 2054.5, 2066.4, GREY) if b.lod < 2 else None
        i = offset(T, -0.5, False)[2]
        both(b, [(*i, 2054.5), (*N[2], 2054.5), (*N[2], 2066.4), (*i, 2066.4)], GREY)
    with b.part('kiosks'):
        shed(
            b,
            [(-3.17, 13.67, 2070.35), (-1.69, 6.70, 2070.95), (6.81, 7.50, 2071.65), (5.62, 12.32, 2071.25)],
            DECK,
            [(2, 0, 1), (1, 0.6, 1)],
        )
        shed(
            b,
            [(35.89, 13.72, 2071.1), (43.92, 10.64, 2068.7), (44.99, 16.13, 2068.65), (36.04, 17.06, 2071.3)],
            DECK,
            [(3, 0, 1)],
        )
        shed(
            b,
            [(45.13, 3.80, 2070.57), (49.93, 3.98, 2071.15), (49.75, 7.81, 2071.4), (44.9, 7.08, 2070.8)],
            DECK,
            [(1, 0, 1), (2, 0, 0.45)],
        )


def both(b, p, mat, t=0.03):
    """A thin upright panel with a front and a back."""
    a, c = p[0], p[1]
    l = math.dist(a[:2], c[:2])
    n = ((c[1] - a[1]) / l * t, (a[0] - c[0]) / l * t)
    b.face(p, mat)
    if b.lod < 2:
        q = [(x - n[0], y - n[1], z) for x, y, z in p]
        b.face(q[::-1], mat)
        [b.face([p[i], p[j], q[j], q[i]], mat) for i, j in ((3, 2), (0, 3), (2, 1))]


def shed(b, top, z, glazed):
    """A little house of zinc under one sloping roof; glazed: which sides, and from where to where of them."""
    slant(b, top, z - 0.1, ZINC, ZINC)
    if b.lod:
        return
    for i, f0, f1 in glazed:
        a, c = top[i], top[(i + 1) % len(top)]
        P, l = b.on_wall(a, c)
        h = min(a[2], c[2]) - 1.0
        b._block(P, max(0.1, f0 * l), min(l - 0.1, f1 * l), z - 0.05, z + 0.75, 0.05, 'black')
        b._block(P, max(0.1, f0 * l), min(l - 0.1, f1 * l), z + 0.7, h, 0.03, 'glass')


# --- the ring terrace and the round hotel


def ring(b):
    n = b.pick(15, 8, 3)
    m = b.pick(12, 6, 3)
    A, Z = (107.9, 162.55), (191.3, 240.9)
    north, south = arc(R, *A, n), arc(R, *Z, m)
    E = [(82.7, -26.4), (89.5, -15.4), (85.8, -12.9), (94.0, -0.3), (96.6, 7.8), (82, 30), (73.05, 30.08)]
    with b.part('ring terrace'):
        b.flat([*north, *south, (73.28, -21.7), *E], RING, 'paving')
        b.flat([(96.4, 7.4), (99.0, 10.7), (81.6, 36.2), (78, 40), (76.5, 37), (81.8, 29.7)], 2065.85, 'paving')
        b.face([(82, 30, 2065.8), (96.6, 7.8, 2065.8), (96.6, 7.8, RING), (82, 30, RING)][::-1], GREY)
        for p, q in zip(*(lambda e: (e, e[1:]))([(99.0, 10.7), (81.6, 36.2), (78, 40)])):
            b.wall(p, q, 2050, 2065.85, GREY)
        for p in (north, south) if b.lod < 2 else ():
            rampart(b, p, offset(p, -0.3, False), RIM, SILL, 'black')
        e = [south[-1], *offset([(73.28, -21.7), *E[:5], (99.0, 10.7)], -0.15, False)]
        for p, q in zip(e, e[1:]):
            b.wall(p, q, 2055, RING if q[1] < 9 else 2065.85, GREY)
        b.wall((50.45, 2.95), (51.7, 2.95), 2055.5, SILL + 0.1, GREY)
        both(b, [(*E[-1], 2055), (*north[0], 2055), (*north[0], RING - 0.02), (*E[-1], RING - 0.02)], GREY)
        steps = [
            (119, 122.6, 2062.63),
            (122.6, 128.5, 2063.0),
            (128.5, 134.5, 2063.4),
            (134.5, 140.5, 2063.7),
            (140.5, 146.5, 2064.0),
            (146.5, 152.5, 2064.3),
        ]
        r = R - 0.4
        if b.lod == 2:
            for q, z in (
                (north, 2052),
                (south, 2055),
            ):  # from afar the parapet, the windows and the wall lie in one face
                for p, e in zip(q, q[1:]):
                    b.wall(p, e, z, 2063.4, GREY)
                    b.wall(p, e, 2063.4, SILL, 'glass')
                    b.wall(p, e, SILL, RING, 'black')
            b.face([(50.53, 2.79, 2066), (51.4, 18.13, 2066), (51.4, 18.13, DECK), (50.53, 2.79, DECK)], GREY)
            return
        under(b, north, SILL, 'black')
        under(b, south, SILL, 'black')
        foot = lambda a: 2061.0 + 1.4 * (a - 116.6) / 30.4
        for k, (a0, a1, z) in enumerate(steps):  # the panorama windows on their stepped sill
            a0 = 112.9 if k == 0 else a0
            m = b.pick(2, 1)
            p, q = arc(r, a0, a1, m), arc(R - 0.05, a0, a1, m)
            s = q
            for i in range(m):
                b.face([(*p[i], z), (*p[i + 1], z), (*p[i + 1], SILL), (*p[i], SILL)], 'glass')
                f0, f1 = foot(a0 + (a1 - a0) * i / m), foot(a0 + (a1 - a0) * (i + 1) / m)
                b.face([(*s[i], f0), (*s[i + 1], f1), (*s[i + 1], z), (*s[i], z)], GREY)
                b.face([(*s[i], z), (*s[i + 1], z), (*p[i + 1], z), (*p[i], z)], GREY)
                b.face([(*p[i], f0), (*p[i + 1], f1), (*s[i + 1], f1), (*s[i], f0)], GREY)
            if k:
                b.face([(*q[0], steps[k - 1][2]), (*q[0], z), (*p[0], z), (*p[0], steps[k - 1][2])], GREY)
        if b.lod == 0:
            for k in range(13):
                a = 117 + 2.95 * k
                z = next(s[2] for s in steps if a < s[1])
                t = math.radians(a)
                e = (math.cos(t), math.sin(t))
                b.beam(
                    (C[0] + (r + 0.05) * e[0], C[1] + (r + 0.05) * e[1], z),
                    (C[0] + (r + 0.05) * e[0], C[1] + (r + 0.05) * e[1], SILL),
                    0.13,
                    0.16,
                    'steel',
                    up=(*e, 0),
                    caps=False,
                )
        b.bow(*C, r, 152.5, A[1], 2052, SILL, GREY)
        b.bow(*C, r - 0.35, 106, 154, 2050, 2062.7, 'rubble', step=2.4)
        b.wall(arc(r, A[1], 163, 1)[0], offset(N[:3], -0.35, False)[0], 2050, SILL, GREY)
        a, z = arc(r, 152.5, 153, 1)[0], arc(R - 0.05, 152.5, 153, 1)[0]
        b.face([(*z, 2062.6), (*z, 2064.3), (*a, 2064.3), (*a, 2062.6)][::-1], GREY)
        ops = [O(1.4 + 2.35 * k, 2063.35, 2.0, 2.7, depth=0.3) for k in range(9)]
        b.bow(*C, r, *Z, 2056, SILL, GREY, ops)  # the south-western windows, red columns behind them
        b.stairs((50.6, 3.4), (51.35, 17.8), RING - 0.03, DECK, 1.0, GREY, 3)
        both(
            b, [(50.53, 2.79, 2052), (51.4, 18.13, 2052), (51.4, 18.13, DECK - 0.02), (50.53, 2.79, DECK - 0.02)], GREY
        )


def under(b, path, z, mat, w=0.75):
    """The underside of what stands out over a front along an open path."""
    q = offset(path, -w, False)
    for a, c, d, e in zip(path, path[1:], q, q[1:]):
        b.face([(*d, z), (*e, z), (*c, z), (*a, z)], mat)


def bellevue(b):
    n = 64
    with b.part('round hotel'):
        prof = (
            [(12.35, 2069.68), (12.8, 2069.68), (12.8, 2071.25), (12.35, 2071.25)],
            [(12.35, 2072.39), (12.8, 2072.39), (12.8, 2074.02), (12.35, 2074.02)],
            [
                (12.35, 2075.14),
                (12.8, 2075.14),
                (12.8, 2076.41),
                (13.02, 2076.41),
                (13.02, 2077.35),
                (13.35, 2077.35),
                (13.35, 2078.24),
                (13.05, 2078.24),
                (13.05, 2078.05),
            ],
        )
        if b.lod == 2:
            b.lathe(*M, [(12.4, 2066.8), (12.4, 2069.68)], 'glass-wall', 48, phase=0)
            b.lathe(
                *M, [(12.8, 2069.68), (12.8, 2076.41), (13.2, 2077.0), (13.2, 2078.2), (0, 2078.2)], ZINC, 48, phase=0
            )
            return
        for p in prof:
            b.lathe(*M, p, ZINC, n, 30, phase=0)
        b.lathe(*M, [(13.1, 2078.1), (0, 2078.1)], 'gravel', n, phase=0)
        l = math.tau * 12.4
        g = lambda deg: math.radians(deg % 360) * 12.4
        ws = lambda z, h: [
            O(g(138 + 22.5 * k + s * 2.45), z, 0.88, h, depth=0.12, bars=None) for k in range(16) for s in (-1, 1)
        ]
        for z0, z1 in ((2071.2, 2072.45), (2073.97, 2075.2)):
            b.bow(*M, 12.4, 0, 360, z0, z1, 'white-metal', ws(z0 + 0.12, z1 - z0 - 0.24), step=l / 64)
        b.lathe(*M, [(12.4, RING + 0.55), (12.4, 2069.75)], 'glass-wall', n, 30, phase=0)
        b.lathe(*M, [(12.5, RING - 0.1), (12.5, RING + 0.55), (12.3, RING + 0.55)], ZINC, n, 30, phase=0)
        if b.lod == 0:
            for k in range(64):
                a = math.radians(360 * (k + 0.5) / 64)
                e = (math.cos(a), math.sin(a))
                if not 154 < math.degrees(a) < 168:
                    b.beam(
                        (M[0] + 12.43 * e[0], M[1] + 12.43 * e[1], RING + 0.5),
                        (M[0] + 12.43 * e[0], M[1] + 12.43 * e[1], 2069.72),
                        0.12,
                        0.16,
                        'white-metal',
                        up=(*e, 0),
                        caps=False,
                    )
        q, i = arc(13.6, 133, 170, b.pick(6, 3), M), arc(12.3, 133, 170, b.pick(6, 3), M)
        r = [*q, *i[::-1]]
        b.prism(r, 2069.62, 2070.35, 'white-metal', bottom=True)
        if b.lod == 0:
            q, i = arc(13.4, 155.5, 165.5, 2, M), arc(12.3, 155.5, 165.5, 2, M)
            b.prism([*q, *i[::-1]], RING - 0.05, 2069.65, 'glass', top=False)
    with b.part('on its roof'):
        b.prism([(73.20, -1.71), (75.11, -2.14), (75.79, 0.95), (73.88, 1.37)], 2078.0, 2079.83, 'white-metal')
        b.prism(
            [(77.07, -10.28), (78.63, -10.13), (82.25, -8.03), (80.03, -4.48), (73.44, -5.96), (75.92, -9.73)],
            2078.0,
            2079.12,
            ZINC,
        )
        b.box(78.2, -5.75, 2079.0, 79.75, -4.45, 2080.1, ZINC)


# --- the stations


def cable(b):
    """The cable car's: a hall of white metal, its northern end leaning back over the ropes."""
    with b.part('cable car'), b.at(75.40, 21.26, 0, 15.29):
        L = 8.65
        z = lambda t: 2072.13 + 0.341 * t if t < 9.12 else 2075.24 - 0.362 * (t - 9.12)
        low = lambda t: 2069.04 + 0.0137 * t
        K = 19.1
        I = K - 0.95
        roof = [(0, z(0)), (9.12, z(9.12)), (K, z(K))]
        for (t0, z0), (t1, z1) in zip(roof, roof[1:]):
            b.face([(0, t0, z0), (L, t0, z0), (L, t1, z1), (0, t1, z1)], 'white-metal')
        side = [(0, low(0)), (0, z(0)), (9.12, z(9.12)), (K, z(K)), (I, low(I))]
        b.face([(0, t, h) for t, h in side], 'white-metal')
        b.face([(L, t, h) for t, h in side[::-1]], 'white-metal')
        b.wall((0, 0), (L, 0), low(0), z(0), 'white-metal')
        m = z(K) - 1.15
        k = K - 0.95 * 1.15 / (z(K) - low(I))
        b.face(
            [(L, I, low(I)), (0, I, low(I)), (0, K, z(K)), (L, K, z(K))],
            'white-metal',
            [[(L - 0.5, I + 0.07, low(I) + 0.2), (0.5, I + 0.07, low(I) + 0.2), (0.5, k, m), (L - 0.5, k, m)][::-1]]
            if b.lod < 2
            else [],
        )
        if b.lod < 2:
            h = [(L - 0.5, I + 0.07, low(I) + 0.2), (0.5, I + 0.07, low(I) + 0.2), (0.5, k, m), (L - 0.5, k, m)]
            d = [(x, 13.5, v) for x, _, v in h]
            b.face(d, 'dark')
            for i in range(4):
                j = (i + 1) % 4
                b.face([h[i], d[i], d[j], h[j]][::-1], 'dark')
        b.face([(0, 0, low(0)), (0, I, low(I)), (L, I, low(I)), (L, 0, low(0))], 'white-metal')
        if b.lod == 2:
            for a, c in (((0.35, 13), (0.35, 0.35)), ((0.35, 0.35), (L, 0.35)), ((L, 0.35), (L, 13))):
                b.wall(a, c, 2066, 2069.4, 'glass-wall')
            b.prism([(-1.5, 13), (L, 13), (L, 17.6), (-1.5, 17.6)], 2050, 2068.9, GREY)
            return
        g = 0.35
        b.wall((L - g, 14.6), (g, 14.6), 2052, 2069.4, 'dark')
        q = [((g, 14.6), (g, g)), ((g, g), (L - g, g)), ((L - g, g), (L - g, 14.6))]  # glass below the hall
        for a, c in q:
            b.wall(a, c, 2066.0, 2069.35, 'glass-wall')
            if b.lod == 0:
                P, l = b.on_wall(a, c)
                k = round(l / 2.0)
                for i in range(k + 1):
                    b._fin(P, min(max(l * i / k, 0.07), l - 0.07), 0.13, RING - 0.1, 2069.2, 0.12, 'white-metal', None)
        b.prism([(5.9, 13.0), (8.6, 13.0), (8.6, 17.6), (5.9, 17.6)], 2050, 2068.9, GREY)
        b.wall((8.6, 0), (8.6, 13.0), 2050, RING, GREY)  # its concrete shafts, the car's bay between them
        b.prism(
            [(-1.6, 14.7), (1.0, 14.7), (1.0, 18.2), (0.2, 18.9), (-1.6, 18.9)], 2061.35, SILL + 0.2, GREY, bottom=True
        )
        b.box(-0.9, 16.0, 2050, -0.2, 16.8, 2061.4, GREY)
        b.box(1.0, 14.0, 2050, 5.9, 18.4, 2058.6, GREY)


def cogwheel(b):
    z = lambda x, y: 2067.24 + 0.147 * (x - 63.2) + 0.3401 * (y + 15.6)
    f = lambda p, o=0: [(x, y, z(x, y) + o) for x, y in p]
    with b.part('cogwheel station'):
        p = [(62.54, -15.4), (56.73, -29.16), (53.66, -36.36), (65.26, -41.26), (67.84, -34.89), (73.3, -21.9)]
        t = f(p)
        F = 2050
        for i, (a, c) in enumerate(zip(t, t[1:] + t[:1])):
            if i in (0, 1):
                P, l = b.on_wall(a, c)
                b.face([P(0, F), P(l, F), P(l, c[2]), P(0, a[2])], GREY)
            elif i == 2 and b.lod < 2:
                b.wall(
                    a,
                    c,
                    F,
                    2058.55,
                    GREY,
                    [O(u, 2053.6, 4.2, 4.3, depth=1.2, glass='dark') for u in (3.4, 9.0)] if b.lod < 2 else [],
                    gable=None,
                )
                b.face([(*a[:2], 2058.55), (*c[:2], 2058.55), c, a], GREY)
            else:
                b.face([(*a[:2], F), (*c[:2], F), c, a], GREY)
        b.add(t, [(0, i, i + 1) for i in range(1, 5)], 'white-metal')
        if b.lod == 0:  # the sloping strip of windows on the west
            P, l = b.on_wall(t[0], t[1])
            q = lambda u, d: (*P(u, 0, 0.04)[:2], t[0][2] + (t[1][2] - t[0][2]) * u / l - d)
            b.face([q(5.5, 2.3), q(l - 0.4, 2.3), q(l - 0.4, 1.2), q(5.5, 1.2)], 'glass')
        k = lambda x, y: 2066.55 + 0.0657 * ((x - 72) * 0.42 + (y + 36.5) * 0.907)
        p = [(67.81, -34.88), (75.91, -38.26), (83.16, -27.05), (82.89, -26.09), (73.59, -21.16)]
        t = [(x, y, k(x, y)) for x, y in p]
        slant(b, t, 2052, WALL, 'gravel', (0,))
        a, c = t[0], t[1]
        b.wall(a, c, 2052, 2066.2, WALL, [O(5.6, 2063.6, 2.4, 1.5, depth=0.2)] if b.lod < 2 else [])
        b.face([(*a[:2], 2066.2), (*c[:2], 2066.2), c, a], WALL)
        if b.lod < 2:
            slant(
                b,
                [
                    (50.22, -34.62, 2056.75),
                    (53.82, -36.13, 2056.75),
                    (55.02, -33.23, 2057.95),
                    (51.62, -31.79, 2057.95),
                ],
                2050,
                GREY,
                GREY,
            )
    with b.part('covered bridge'):
        T, U = 2066.5, 2062.65
        p = [
            (60.04, -13.38),
            (53.44, -29.02),
            (57.21, -38.35),
            (59.66, -38.74),
            (61.14, -35.21),
            (56.47, -28.80),
            (62.23, -15.17),
        ]
        pr = [(60.04, -13.38), (53.44, -29.02), (57.21, -38.35), (59.66, -38.74), (56.47, -28.8), (62.23, -15.17)]
        b.flat(pr, T, ZINC)
        b.flat(pr, U, ZINC, up=False)
        for i, (a, c) in enumerate(zip(pr, pr[1:] + pr[:1])):
            P, l = b.on_wall(a, c)
            long = i in (0, 1, 3, 4)
            b.wall(a, c, U, T, ZINC, [O(l / 2, 2063.95, l - 0.9, 1.6, depth=0.22)] if long else [])
            if long and b.lod == 0:
                k = max(2, round((l - 0.9) / 2.4))
                s = (l - 0.9) / k
                for j in range(k):
                    u = 0.45 + s * j
                    v = (2063.95, 2065.55) if j % 2 else (2065.55, 2063.95)
                    b.beam(
                        P(u + 0.05, v[0], -0.13), P(u + s - 0.05, v[1], -0.13), 0.14, 0.12, ZINC, caps=False
                    )  # the truss
        if b.lod < 2:
            b.prism([(54.75, -26.6), (56.9, -27.5), (57.35, -26.5), (55.2, -25.6)], 2054, U + 0.05, GREY, top=False)
        b.prism([(58.33, -41.72), (59.66, -38.74), (57.32, -37.75), (56.17, -40.82)], 2050, 2067.9, ZINC)


def east(b):
    with b.part('east building'):
        p = [(82.54, -26.64), (87.97, -30.19), (93.69, -21.21), (101.25, -8.17), (96.47, -4.77), (89.67, -15.44)]
        if b.lod == 2:
            b.prism(p, 2056, 2071.3, WALL, top='steel')
        else:
            b.prism(p, 2056, 2070.75, WALL, top=False)
            b.prism(offset(p, 0.12), 2070.7, 2071.3, 'steel', bottom=True)
            b.box(84.35, -26.75, 2071.2, 85.75, -25.75, 2072.95, ZINC)
        if b.lod == 0:
            P, l = b.on_wall(p[0], p[1])
            b._block(P, 1.6, 3.4, 2067.6, 2069.0, 0.04, 'glass')
            P, l = b.on_wall(p[5], p[0])
            b._block(P, 7.0, 9.0, 2067.6, 2069.0, 0.04, 'glass')
        slant(
            b,
            [(87.02, -30.12, 2068.93), (94.12, -34.64, 2069.63), (109.55, -10.39, 2077.70), (102.58, -5.96, 2077.02)],
            2056,
            GREY,
            GREY,
        )
        slant(
            b,
            [(94.01, -0.31, 2070.05), (85.80, -12.91, 2070.05), (90.76, -16.15, 2072.27), (97.66, -5.30, 2072.22)],
            2056,
            'aluminium',
            ZINC,
        )
        if b.lod < 2:
            b.prism([(96.67, 7.8), (98.25, 5.86), (100.78, 7.72), (99.3, 9.7)], 2056, 2068.3, GREY)
