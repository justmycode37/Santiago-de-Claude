"""Staumauer Contra in the Valle Verzasca (Giovanni Lombardi, 1961 to 1965): an arch of concrete bent both ways, 220 m high and 380 m long along its crest, with six
overflows on either side.

Measured: swissSURFACE3D 2020. Everything lies round one axis: the crest is an arc of 219 m radius. The downstream face is a surface fitted to 2,156 places of the scan (0.08 m),
the crest, the overflows' chutes, their walls and noses are read off sections every half metre. SWISSIMAGE 2024 for the ends of the crest.
The upstream face is measured down to the lake (455.4 m on that day); below it stands on the thickness known of the dam: 7 m at the crest, 25 m at the foot.
Photos (Wikimedia Commons), only looked at: Martin Abegglen, "Embankment dam (2840437848)" (CC BY-SA 2.0); Sergey Norin, "Contra dam" (CC BY 2.0); Wladyslaw, "Contra-Staumauer" (CC BY-SA 3.0);
GabrielleMerk, "ContraDamVerzasca" (CC BY-SA 4.0); Freigut, "Lago-di-Vogorno-empty-old-road-and-bridge" (CC BY-SA 4.0: the upstream side with the lake empty); Killarnee, "Dam on Lago Maggiore" (CC BY-SA 4.0).
Left out: the jumping platform, the bars of the railing, joints of the concrete, the supports and gutters below the overflows' noses, the way at the foot.
Frame: north up; polar round AXIS, angles counter-clockwise from east."""

import math

AXIS = (-41.3, -221.5)
LAKE = 455.4
at = lambda a, r, z=None: (
    AXIS[0] + r * math.cos(math.radians(a)),
    AXIS[1] + r * math.sin(math.radians(a)),
    *([] if z is None else [z]),
)
_ring = lambda r0, r1, a0, a1: (
    [at(a0 + (a1 - a0) * i / 24, r1)[:2] for i in range(25)] + [at(a1 + (a0 - a1) * i / 24, r0)[:2] for i in range(25)]
)
IGNORE = [
    (_ring(222.0, 260.0, 36, 130), 440, 457.0, 'the water of the lake over the upstream face'),
    (
        _ring(212.5, 222.5, 82.6, 87.2),
        473.9,
        482,
        'jumping platform and its trailer: a light scaffold, not part of the dam',
    ),
]

RD, FACE = (
    473.5,
    [
        (0, 0, 223.536),
        (0, 1, -0.768),
        (0, 2, -7.974),
        (0, 3, 2.841),
        (0, 4, 1.591),
        (0, 5, -3.608),
        (1, 0, -2.86),
        (1, 1, 5.827),
        (1, 2, -5.998),
        (1, 3, 4.445),
        (1, 4, -1.72),
        (1, 5, 0.459),
        (2, 0, -24.573),
        (2, 1, 50.902),
        (2, 2, -61.989),
        (2, 3, 55.77),
        (2, 4, -19.723),
        (3, 0, 0.105),
        (3, 1, 0.784),
        (3, 2, -1.055),
        (3, 3, 0.149),
        (4, 0, 0.056),
        (4, 1, 4.695),
        (4, 2, -5.015),
    ],
)


def along(table):
    """Values between the places of a table [(angle, value)]."""

    def f(a):
        for (a0, v0), (a1, v1) in zip(table, table[1:]):
            if a <= a1:
                return v0 + (v1 - v0) * max(0.0, (a - a0) / (a1 - a0))
        return table[-1][1]

    return f


LOW = along(
    [
        (53, 408),
        (55, 402),
        (60, 386),
        (64, 370),
        (68, 357),
        (72, 343),
        (76, 327),
        (78, 290),
        (79, 268),
        (88, 268),
        (90, 288),
        (91, 307),
        (93, 330),
        (96, 346),
        (100, 353),
        (104, 367),
        (108, 383),
        (111, 402),
        (113, 408),
    ]
)  # the rock at the face's foot
EDGE = along(
    [
        (39, 216.6),
        (42, 216.35),
        (46, 215.9),
        (50, 215.45),
        (54, 215.1),
        (58, 214.95),
        (64, 214.7),
        (92, 214.7),
        (100, 214.95),
        (106, 215.2),
        (110, 215.5),
        (114, 215.95),
        (118, 216.5),
        (122, 217.0),
        (126, 217.0),
    ]
)  # the railing over the valley
WALL = along(
    [
        (39, 223.4),
        (42, 223.35),
        (54, 223.5),
        (60, 223.35),
        (66, 223.15),
        (78, 223.15),
        (92, 223.25),
        (104, 223.6),
        (112, 223.9),
        (118, 224.2),
        (126, 224.6),
    ]
)  # the parapet over the lake
BRIDGE = along(
    [
        (39, 222.0),
        (42, 221.7),
        (46, 221.0),
        (50, 220.75),
        (54, 220.65),
        (112, 220.75),
        (116, 221.25),
        (120, 221.8),
        (124, 222.6),
        (126, 223.0),
    ]
)  # and that beside the overflows


def face(a, z):
    """The radius of the downstream face; under the rock it goes on as it is there."""
    z = max(z, LOW(a) - 2)
    x, y = (a - 84) / 28, (z - 370) / 100
    return sum(v * x**i * y**j for i, j, v in FACE)


def back(a, z):
    a = min(111.0, max(55.0, a))
    t = 7.2 + 0.05 * (472 - z) if z > 466 else 7.5 + 0.11 * (466 - z) if z > 456 else 8.6 + 0.0815 * (456 - z)
    return face(a, max(z, LOW(a))) + t


EAST = [
    53.35,
    51.1,
    48.85,
    46.6,
    44.35,
    42.1,
    39.95,
]  # the walls between the overflows, from the middle of the dam outwards
WEST = [112.2, 114.5, 116.8, 119.05, 121.3, 123.55, 125.8]
CHUTES = {
    'e': [
        [(214.5, 462.2), (202.5, 416.4), (201.0, 414.1), (197.0, 411.1), (192.5, 410.1), (187.6, 410.8)],
        [
            (214.5, 462.0),
            (205.5, 427.2),
            (204.5, 425.1),
            (202.5, 422.7),
            (199.5, 420.9),
            (195.5, 420.2),
            (190.9, 421.0),
        ],
        [(214.5, 461.6), (206.0, 434.6), (204.0, 432.2), (201.5, 430.9), (198.5, 430.3), (194.5, 430.9)],
        [(214.5, 460.8), (209.0, 444.9), (207.5, 442.0), (204.0, 439.7), (201.5, 439.5), (197.9, 440.2)],
        [(214.5, 460.2), (211.5, 452.8), (209.5, 450.4), (206.0, 449.0), (201.8, 449.8)],
        [(214.5, 460.1), (213.0, 458.4), (211.0, 457.3), (208.5, 457.1), (205.6, 457.9)],
    ],
    'w': [
        [(214.5, 462.1), (202.0, 414.2), (200.5, 411.6), (196.5, 408.9), (193.0, 408.2), (188.0, 408.8)],
        [(214.5, 461.4), (205.0, 425.6), (202.0, 421.5), (199.5, 420.0), (195.5, 419.1), (190.6, 420.0)],
        [
            (214.5, 461.1),
            (208.0, 438.9),
            (205.5, 433.6),
            (203.0, 431.5),
            (200.5, 430.5),
            (197.5, 430.2),
            (193.4, 430.8),
        ],
        [
            (214.5, 460.0),
            (210.0, 446.7),
            (208.0, 443.5),
            (206.0, 441.9),
            (203.0, 440.8),
            (200.0, 440.8),
            (196.4, 442.0),
        ],
        [(214.5, 459.5), (211.5, 452.4), (209.0, 450.1), (206.5, 449.0), (204.0, 448.7), (199.4, 449.9)],
        [(214.5, 459.5), (212.5, 455.7), (210.0, 453.7), (206.5, 452.9), (202.4, 453.9)],
    ],
}
WALLS = {
    'e': [
        [(214.5, 468.2), (201.0, 418.3), (195.0, 412.5), (187.6, 412.5)],
        [(214.5, 467.5), (205.0, 432.0), (203.5, 428.0), (198.5, 422.6), (190.7, 422.5)],
        [(214.5, 466.5), (205.5, 437.7), (202.0, 433.2), (200.5, 432.5), (194.5, 432.5)],
        [(214.5, 465.8), (207.0, 444.6), (205.0, 442.4), (203.5, 442.0), (197.9, 442.0)],
        [(214.5, 464.3), (211.5, 456.4), (209.5, 452.8), (208.0, 451.6), (201.4, 451.5)],
        [(214.5, 463.8), (212.5, 460.3), (211.5, 459.5), (204.4, 459.5)],
        [(214.5, 462.6), (205.4, 462.5)],
    ],
    'w': [
        [(214.5, 467.6), (208.0, 444.4), (201.0, 417.2), (195.0, 410.5), (187.9, 410.5)],
        [(214.5, 467.0), (210.0, 451.0), (204.0, 427.8), (198.0, 421.5), (190.5, 421.5)],
        [(214.5, 466.0), (209.0, 447.8), (205.5, 437.6), (200.5, 432.6), (193.3, 432.5)],
        [(214.5, 464.9), (208.0, 446.7), (205.0, 443.8), (196.3, 443.5)],
        [(214.5, 463.8), (211.5, 456.2), (208.5, 452.2), (205.5, 451.5), (199.3, 451.5)],
        [(214.5, 463.2), (212.5, 457.7), (209.5, 455.5), (202.3, 455.5)],
        [(214.5, 460.8), (212.5, 458.5), (202.4, 458.5)],
    ],
}
ROCK, SHORE = (
    211.8,
    [
        (54, 409.8),
        (56, 402.2),
        (58, 394.4),
        (60, 386.2),
        (62, 377.5),
        (64, 368.7),
        (66, 359.9),
        (68, 351.2),
        (70, 342.5),
        (72, 333.6),
        (74, 321.8),
        (76, 298.7),
        (77, 278.0),
        (78, 268.4),
        (79, 268.8),
        (81, 269.8),
        (83, 269.2),
        (85, 269.1),
        (87, 263.6),
        (88, 274.3),
        (89, 289.0),
        (90, 300.9),
        (92, 319.6),
        (94, 333.8),
        (96, 344.4),
        (98, 353.7),
        (100, 362.9),
        (102, 372.0),
        (104, 381.2),
        (106, 390.3),
        (108, 398.5),
        (110, 406.0),
        (111.5, 411.7),
    ],
)  # the radius where the land drawn by the app ends before the arch, and (angle, height) of the rock there
FOOT = [384, 394, 404, 414, 426, 436, 444]  # how far down their walls go into the rock


def build(b):
    dam(b)
    rock(b)
    crest(b)
    for side, angles in (('e', EAST), ('w', WEST)):
        overflow(b, side, angles)
    ends(b)


def steps(a0, a1, d):
    n = max(1, math.ceil(abs(a1 - a0) / d - 1e-6))
    return [a0 + (a1 - a0) * i / n for i in range(n + 1)]


def skin(b, rows, mat='concrete', crease=40):
    """A bent surface over rows of points (r, z) for each angle: rows = [(angle, [(r, z), …]), …], seen from the axis when the points rise and the angles fall."""
    n = len(rows[0][1])
    v = [at(a, r, z) for a, p in rows for r, z in p]
    b.add(
        v,
        [
            t
            for i in range(len(rows) - 1)
            for j in range(n - 1)
            for t in (
                (i * n + j, (i + 1) * n + j, (i + 1) * n + j + 1),
                (i * n + j, (i + 1) * n + j + 1, i * n + j + 1),
            )
        ],
        mat,
        crease,
    )


def rock(b):
    """The rock at the arch's foot, up to the concrete: the land drawn by the app ends there (`ground` in landmarks.json: it would stand as a rough cliff before the face, which leans out over it)."""
    if b.lod == 2:
        return
    with b.part('rock'):
        rows = [
            (a, [(face(a, z - 2.5) + 0.3, z - 2.5), (ROCK, z - 2.5), (ROCK, z), (face(a, z) + 0.3, z)])
            for a, z in SHORE[::-1]
            if face(a, z) > ROCK - 0.4
        ]
        rows = rows if b.lod == 0 else rows[:1] + rows[1:-1][::2] + rows[-1:]
        skin(b, rows, 'rubble', 60)
        for (a, p), s in ((rows[0], -1), (rows[-1], 1)):
            b.face([at(a, r, z) for r, z in p][::s], 'rubble')


def body(b):
    return b.pick([405, 415, 425, 435, 445, 455, 460, 466, 468.6], [405, 430, 455, 468.6], [405, 468.6])


def dam(b):
    with b.part('dam'):
        ground = along(SHORE)
        n = b.pick(22, 10, 3)
        f = lambda i: (i / n) ** 0.85
        rows = []
        arch = steps(WEST[0], EAST[0], b.pick(1.5, 3.5, 7.4))
        for a in arch:
            z0 = min(LOW(a), *(ground(a + d) for d in (-2, 0, 2))) - 14
            rows.append(
                (
                    a,
                    [(back(a, 405), 405)]
                    + [(face(a, z), z) for z in (z0 + (472.75 - z0) * f(i) for i in range(n + 1))],
                )
            )  # (closed below, in the rock)
        skin(b, rows)
        k = b.pick(1, 1, 2)
        o = b.pick(0.1, 0.1, 0)
        half = lambda q: q if b.lod else [q[0], *(v for x, y in zip(q, q[1:]) for v in ((x + y) / 2, y))]
        skin(
            b,
            [
                (a, [(back(a, z), z) for z in body(b)])
                for a in [EAST[-1] - o, *half(EAST[::-k])[1:], *arch[::-1][1:-1], *half(WEST[::k])[:-1], WEST[-1] + o]
            ],
        )  # (its strips end at the overflows' walls)
        skin(b, [(a, [(back(a, 468.6), 468.6), (WALL(a) - 0.6, 472.3), (WALL(a) + 0.33, 472.95)]) for a in arch[::-1]])
        k = b.pick(0.1, 0.1, 0)
        for a, s in ((EAST[0] + k, 1), (WEST[0] - k, -1)):
            b.face(
                [at(a, r, z) for r, z in ((back(a, 468.6), 468.0), (224.4, 472.6), (216.6, 472.6), (216.6, 468.0))][
                    ::s
                ],
                'concrete',
            )
    with b.part('intake tower'):
        b.prism(
            [at(a, r)[:2] for a, r in ((73.65, 227.75), (75.3, 227.75), (75.3, 222.7), (73.65, 222.7))],
            b.pick(468.8, 468.8, 462),
            475.2,
            'concrete',
            bottom=True,
        )
        if b.lod < 2:
            b.prism(
                [at(a, r)[:2] for a, r in ((73.85, 226.9), (75.1, 226.9), (75.1, 222.7), (73.85, 222.7))],
                453,
                469,
                'concrete',
                bottom=True,
            )


def crest(b):
    """Road and footways, the parapet over the lake, the slab standing out over the valley; beside the overflows a bridge."""
    with b.part('crest'):
        E = lambda a: EDGE(a) - 0.25

        def middle(a):
            e, w = E(a), WALL(a)
            far = [
                (face(a, 472.6) + 0.1, 472.5),
                (e, 472.8),
                (e, RD + 0.15),
                (w - 0.1, RD + 0.15),
                (w - 0.1, 474.9),
                (w + 0.35, 474.9),
                (w + 0.35, 472.7),
            ]
            return (
                [far[0], far[2], (w + 0.35, RD + 0.15), far[-1]]
                if b.lod == 2
                else far[:2]
                + [
                    (e, 473.72),
                    (e + 1.35, 473.72),
                    (e + 1.35, RD),
                    (w - 2.3, RD + 0.02),
                    (w - 2.3, 473.8),
                    (w - 0.1, 473.8),
                ]
                + far[4:]
            )

        def bridge(a):
            e, w = E(a), BRIDGE(a)
            far = [
                (w + 0.3, 472.4),
                (e, 472.4),
                (e, RD + 0.1),
                (w - 0.25, RD + 0.1),
                (w - 0.25, 475.0),
                (w + 0.3, 475.0),
                (w + 0.3, 472.4),
            ]
            return (
                [far[0], far[1], (e, RD + 0.1), (w + 0.3, RD + 0.1), far[0]]
                if b.lod == 2
                else far[:2] + [(e, 473.7), (e + 1.0, 473.7), (e + 1.0, RD), (w - 0.25, RD)] + far[4:]
            )

        d = b.pick(1.5, 3.5, 7.4)
        m = steps(WEST[0], EAST[0], d)
        skin(b, [(a, middle(a)) for a in m], crease=20)
        for a0, a1 in ((EAST[0], EAST[-1]), (WEST[-1], WEST[0])):
            skin(b, [(a, bridge(a)) for a in (steps(a0, a1, b.pick(1.2, 2.3, 6.8)))], crease=20)
        for a, s in ((WEST[0], -1), (EAST[0], 1)) if b.lod < 2 else ():  # where the wide crest ends
            w = WALL(a)
            b.face(
                [
                    at(a, r, z)
                    for r, z in (
                        (BRIDGE(a) - 0.1, 472.2),
                        (w + 0.35, 472.2),
                        (w + 0.35, 474.9),
                        (BRIDGE(a) - 0.1, 474.9),
                    )
                ][::s],
                'concrete',
            )
            b.face(
                [
                    at(a + 0.12 * s, r, z)
                    for r, z in (
                        (BRIDGE(a) - 0.1, 473.4),
                        (w + 0.35, 473.4),
                        (w + 0.35, 474.9),
                        (BRIDGE(a) - 0.1, 474.9),
                    )
                ][::-s],
                'concrete',
            )
            c = [
                at(a, BRIDGE(a) - 0.1, 474.9),
                at(a, w + 0.35, 474.9),
                at(a + 0.12 * s, w + 0.35, 474.9),
                at(a + 0.12 * s, BRIDGE(a) - 0.1, 474.9),
            ]
            b.face(c[::s], 'concrete')
        b.rail(
            [at(a, EDGE(a) - 0.05)[:2] for a in steps(WEST[-1], EAST[-1], 1.0)],
            473.72,
            1.1,
            'steel',
            step=1.95,
            r=0.045,
        )


def overflow(b, side, angles):
    s = 1 if side == 'e' else -1
    half = lambda r: math.degrees(0.45 / r)
    sill = [
        (223.0, 468.0),
        (224.3, 468.0),
        (224.3, 469.0),
        (222.6, 469.5),
        (220.6, 469.8),
        (218.8, 469.3),
        (217.2, 467.4),
        (215.8, 464.6),
    ]
    with b.part('overflows'):
        low = lambda a: (
            [(216, 386)] * (a == angles[0])
            + [(back(a, z) - 0.04, z) for z in body(b)[:-1]]
            + [(back(a, 468.6) - 0.04, 468.3)]
        )  # (each ends below in the rock, on the back of the dam)
        if b.lod == 2:  # from afar each side is one stair of chutes
            for i in (0, 2, 4):
                a0, a1 = angles[i], angles[i + 2]
                q = lambda a: (
                    [(back(a, 405), 405), (CHUTES[side][i][-1][0], FOOT[i])]
                    + [
                        (back(a, 468.6), 468.0),
                        (224.3, 468.0),
                        (220.6, 469.8),
                        (215.0, 463.0),
                        CHUTES[side][i + 1][1],
                        CHUTES[side][i][-1],
                    ][::-1]
                )
                skin(b, [(a, q(a)) for a in ((a0, a1) if s > 0 else (a1, a0))], crease=0)
                for a, k in ((a0, s), (a1, -s)):
                    b.face([at(a, r, z) for r, z in q(a)][::k], 'concrete')
            plate(
                b,
                [
                    (225.7, 474.9),
                    (215.6, 473.0),
                    (214.5, 468.0),
                    (201.0, 417.8),
                    (195.0, 412.0),
                    (187.9, 412.0),
                    (187.9, 384.0),
                    *low(angles[0]),
                ],
                angles[0],
                half,
                'concrete',
            )
            return
        for i in range(6):
            a0, a1 = angles[i], angles[i + 1]
            p = CHUTES[side][i]
            q = [*sill, *(p if b.lod == 0 else [p[0], p[1 if i < 5 else 2], p[-1]])]
            e = q[-1]
            skin(
                b,
                [
                    (a, [(back(a, 405), 405), (e[0], FOOT[i])] + q[::-1])
                    for a in (steps(a0, a1, b.pick(1.2, 2.3)) if s > 0 else steps(a1, a0, b.pick(1.2, 2.3)))
                ],
                crease=25,
            )
        for i, a in enumerate(angles):
            w = WALLS[side][i]
            w = w if b.lod == 0 else [w[0], w[1] if i < 5 else w[-1], *([w[-2]] if i < 5 else []), w[-1]]
            p = [
                (225.7, 474.0),
                (225.7, 474.9),
                (221.0, 474.9 if i in (0, 6) else 474.1),
                (220.0, 472.7),
                (215.7, 472.7),
                *w,
            ]
            if i:
                r = CHUTES[side][i - 1][-1]
                p += (
                    [(w[-1][0], r[1] + 4.6 if i < 4 else r[1] - 0.4), (r[0], r[1] + 4.6 if i < 4 else r[1] - 0.4)]
                    if r[0] < w[-1][0] - 0.3
                    else []
                )
            p += [(p[-1][0], FOOT[max(0, i - 1)]), *low(a), (224.7, 467.9)]
            p = [k for j, k in enumerate(p) if not j or k != p[j - 1]]
            plate(b, p, a, half, 'concrete')


def plate(b, p, a, half, mat):
    """An upright wall along a ray from the axis: its outline (r, z), 0.9 m thick."""
    L, Q = [[at(a + t * half(r), r, z) for r, z in p] for t in (1, -1)]
    area = sum(p[i - 1][0] * p[i][1] - p[i][0] * p[i - 1][1] for i in range(len(p)))
    if area < 0:
        L, Q = L[::-1], Q[::-1]  # (counter-clockwise in r and z is seen from the smaller angle)
    b.face(Q, mat)
    b.face(L[::-1], mat)
    n = len(p)
    for i in range(n):
        j = (i + 1) % n
        b.face([Q[i], L[i], L[j], Q[j]], mat)


def ends(b):
    """The road on its walls at either end of the crest."""
    e, w = EAST[-1], WEST[-1]
    east = [
        at(e, EDGE(e) - 0.25),
        (124.9, -85.0),
        (127.5, -93.6),
        (128.6, -105.7),
        (129.4, -120.0),
        (130.7, -131.4),
        (133.6, -140.7),
        (136.0, -147.4),
        (144.8, -146.8),
        (141.4, -139.3),
        (138.2, -127.9),
        (136.8, -112.9),
        (135.7, -100.2),
        (142.9, -98.6),
        (144.6, -90.0),
        (132.6, -77.6),
        at(e, 225.8),
    ]
    west = [
        at(w, 226.6),
        (-195.6, -52.1),
        (-193.1, -60.0),
        (-184.9, -55.7),
        (-191.7, -66.8),
        (-184.2, -70.0),
        (-177.4, -60.0),
        at(w, EDGE(w) - 0.25),
    ]
    with b.part('road'):
        for p, far in ((east, (0, 2, 4, 7, 8, 10, 12, 14, 15, 16)), (west, (0, 1, 2, 5, 6, 7))):
            b.prism(
                [q[:2] for q in (p if b.lod < 2 else [p[i] for i in far])],
                436,
                RD,
                'concrete',
                top='paving',
                bottom=True,
            )
        b.rail([q[:2] for q in east[:8]], RD, 1.1, 'steel', step=1.95, r=0.045)
        b.rail([q[:2] for q in west[:4:-1]], RD, 1.1, 'steel', step=1.95, r=0.045)
