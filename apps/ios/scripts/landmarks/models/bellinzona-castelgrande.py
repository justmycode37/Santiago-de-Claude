"""Castelgrande, Bellinzona: the castle on its rock in the middle of the town, with the Torre Bianca (east) and the Torre Nera (west) of the 13th and
14th centuries, the wings and walls of the dukes of Milan, made over by Aurelio Galfetti between 1981 and 1991.

Measured: swissBUILDINGS3D 2024 (plan of walls, towers and roofs), swissSURFACE3D 2020 (battlements, walkways, batter of the walls), SWISSIMAGE. Windows,
gate and arches read off photos with solved cameras (views/bellinzona-castelgrande.json): Zairon, "Bellinzona Castello Grande 08" and "… Hof 1"
(CC BY-SA 3.0); Lukas Plewnia, "Bellinzona (35812042035)" (CC BY-SA 2.0); Clemensfranz, "Bellinzona Castelgrande innen" (CC BY 2.5); "Bellinzona Burg
Castelgrande 2" (CC BY-SA 3.0); dconvertini, "Bellinzona, Ticino, Switzerland - 2021 11" (CC BY-SA 2.0); Christian David, "Castelgrande, former arsenal, tree
and art installation, Bellinzona, Ticino" (CC BY-SA 4.0). Only looked at: Zairon, "Bellinzona Castello Grande 02, 13, 14, 16, Hof 3, 4, 5" (CC BY-SA 3.0);
JoachimKohler-HB, "Bellinzona - Blick vom Castello di Montebello zum Castelgrande (2015)" (CC BY-SA 4.0); Eduardo Manchon, "Bellinzona - panoramio (7)"
(CC BY-SA 3.0); Christian David, "Castelgrande, Torre Nera and Torre Bianca" (CC BY-SA 4.0); all on Wikimedia Commons.
Not seen: the northern side of the eastern house, the middle of the southern wing towards the court (its windows repeat the ones seen beside it), the
windows of the western wing behind the tree (spaced like the others).
Left out: the sculptures, the restaurant's sunshades, down-pipes, lightning rods, the holes of the scaffolding. The outer ring with the Murata stays as surveyed.
Frame: north up, no turn. Court 276.3, wall between the towers 286.6, Torre Bianca 309.2, Torre Nera 306.3."""

import math
from kit.build import Opening
from kit import build as kit
from castle import rampart, merlons, sheet, slope, lengths
from plate import plate

O = Opening
offset = lambda path, d, closed=False: kit.offset(path, [*d, 0], closed)  # one distance per piece
WALL, PLASTER, ROOF = 'rubble', 'plaster', 'slate'


def build(b):
    towers(b)
    walls(b)
    keep(b)
    south_east(b)
    hall(b)
    block(b)
    wing(b)
    gate(b)
    terraces(b)


def dark(u, z, w, h, depth=0.5, shape='rect', **k):
    return O(u, z, w, h, shape, depth=depth, glass='dark', **k)


def win(u, z, w, h, depth=0.35, shape='rect', **k):
    return O(u, z, w, h, shape, depth=depth, **k)


def blind(u, z, w, h, depth=0.18):
    return O(u, z, w, h, depth=depth, glass=PLASTER)


# --- the two towers


def towers(b):
    def tower(q, z0, z1, eave, ze, top, ops, dormer):
        n = len(q)
        for i in range(n):
            b.wall(q[i], q[(i + 1) % n], z0, z1, WALL, ops[i])
        f = [
            [(*eave[0], ze), (*eave[1], ze), *top[0]],
            [(*eave[1], ze), (*eave[2], ze), *top[1]],
            [(*eave[2], ze), (*eave[3], ze), *top[2]],
            [(*eave[3], ze), (*eave[0], ze), *top[3]],
        ]
        sheet(b, f, 0.16, ROOF)
        if b.lod == 0:
            x, y, z = dormer
            b.dormer(x, y, 180, z, 0.8, 0.6, 0.9, wall=WALL, roof=ROOF, pitch=35, over=0.14, win=(0.5, 0.45), bars=None)

    crown = lambda us, z, h, w=1.22: [dark(u, z, w, h, 0.7) for u in us]
    with b.part('Torre Nera'):  # south, east, north, west; the openings under the roof are the crenels of old
        q = [(-27.85, -10.86), (-17.86, -9.93), (-18.52, -2.72), (-28.5, -3.68)]
        A, C = (-24.19, -6.81, 306.3), (-22.23, -6.63, 306.3)
        tower(
            q,
            273.0,
            303.56,
            [(-28.04, -11.01), (-17.66, -10.02), (-18.37, -2.56), (-28.75, -3.54)],
            303.64,
            [[C, A], [C], [A, C], [A]],
            [
                crown((2.15, 4.95, 7.75), 302.35, 1.13)
                + [
                    dark(5.2, 294.6, 0.9, 1.0),
                    dark(6.85, 291.0, 0.95, 1.05),
                    dark(6.95, 287.6, 0.95, 1.0),
                    dark(6.95, 284.4, 0.95, 1.6),
                    O(4.9, 278.1, 0.95, 1.95, depth=0.4, glass='door'),
                ],
                crown((1.95, 5.0), 302.35, 1.13)
                + [O(5.3, 286.3, 0.85, 1.5, depth=0.4, glass='door'), dark(1.0, 279.2, 0.5, 0.65)],
                crown((2.25, 5.05, 7.85), 302.35, 1.13),
                crown((2.1, 5.15), 302.35, 1.13, 1.35)
                + [
                    dark(3.15, 294.5, 0.16, 1.3),
                    dark(3.35, 289.9, 0.16, 1.1),
                    dark(3.55, 285.9, 0.16, 1.2),
                    dark(3.25, 278.2, 0.8, 0.75),
                ],
            ],
            (-23.3, -8.85, 305.25),
        )
    with b.part('Torre Bianca'):
        q = [(16.1, 0.0), (22.12, -0.58), (22.45, 5.38), (16.57, 5.78)]
        A = (19.35, 2.6, 309.14)
        tower(
            q,
            275.5,
            307.1,
            [(15.86, -0.2), (22.32, -0.82), (22.68, 5.58), (16.38, 6.02)],
            307.11,
            [[A]] * 4,
            [
                crown((1.75, 4.15), 305.9, 1.14)
                + [dark(2.95, 300.2, 0.55, 0.8), dark(3.2, 293.9, 0.85, 1.0), dark(3.0, 290.7, 0.7, 1.15)],
                crown((1.75, 4.15), 305.9, 1.14),
                crown((1.75, 4.15), 305.9, 1.14),
                crown((1.7, 4.1), 305.9, 1.14)
                + [
                    dark(2.75, 297.0, 0.2, 1.0),
                    dark(2.75, 297.4, 0.65, 0.18),
                    dark(3.2, 293.9, 0.16, 0.9),
                    dark(2.7, 290.75, 0.8, 1.05),
                ],
            ],
            (18.8, 0.3, 307.6),
        )


# --- the walls round the court


def walls(b):
    with b.part('northern wall'):
        o, i = [(10.78, 3.22), (-18.6, -4.4)], [(10.71, 1.48), (-18.3, -6.19)]
        rampart(
            b,
            o,
            i,
            286.65,
            274.8,
            WALL,
            [(0, 0), (0.29, 0), (0.29, -0.85), (0.78, -0.85), (0.78, 0), (1, 0)] if b.lod < 2 else None,
        )
        merlons(b, o, 286.65, (1.15, 2.24, 29.9), 1.08, 1.4, 0.5, WALL)
        plate(
            b,
            10.7,
            2.03,
            0,
            -4.5,
            [
                (-0.3, 282.0),
                (1.4, 283.9),
                (2.2, 284.8),
                (3.3, 285.4),
                (4.6, 285.65),
                (6.0, 285.6),
                (6.0, 287.6),
                (1.95, 287.6),
                (-0.3, 286.2),
            ],
            1.6,
            WALL,
        )
    with b.part('inner walls'):
        if b.lod < 2:
            rampart(b, [(-24.53, -14.55), (-23.1, -10.0)], [(-25.36, -14.28), (-24.0, -10.0)], 280.45, 275.3, WALL)
            rampart(b, [(-27.3, -22.4), (-25.7, -17.66)], [(-28.0, -22.0), (-26.48, -17.4)], 280.45, 274.8, WALL)
        rampart(b, [(-25.3, -3.2), (-31.77, 5.53)], [(-26.3, -3.2), (-32.46, 5.06)], [280.3, 280.0], 273.5, WALL)
        rampart(
            b,
            [
                (16.42, -53.31),
                (29.92, -31.39),
                (40.98, -13.37),
                (41.63, -13.22),
                (40.79, -8.97),
                (40.03, -9.18),
                (31.6, -3.8),
            ],
            [
                (15.98, -53.04),
                (29.48, -31.12),
                (40.6, -12.95),
                (41.03, -12.84),
                (40.4, -9.6),
                (39.95, -9.73),
                (31.2, -4.15),
            ],
            277.24,
            [273.4, 270.0, 268.5, 267.5, 267.5, 268.0, 275.0],
            WALL,
        )


def keep(b):
    """The square round the Torre Bianca."""
    with b.part('keep'):
        o, i = (
            [(31.46, 0.85), (29.25, 19.91), (6.12, 17.21), (9.7, 2.3)],
            [(30.64, 1.61), (28.59, 19.07), (7.05, 16.57), (10.5, 2.3)],
        )
        rampart(b, o, i, 284.05, [275.5, 271.5, 273.2, 275.2], WALL)
        merlons(b, o[:2], 284.05, (2.45, 2.32, 17), 1.15, 1.05, 0.5, WALL, tail=False)
        merlons(b, o[1:3], 284.05, (3.6, 2.32, 21), 1.15, 1.05, 0.5, WALL, tail=False)
        merlons(b, o[1:3], 284.05, [0.75, 22.4], 1.5, 1.05, 0.5, WALL, tail=False)
        merlons(b, o[2:], 284.05, [1.75], 1.5, 1.05, 0.5, WALL, tail=False)
        rampart(
            b,
            [(10.71, 1.7), (13.92, -6.44), (15.75, -6.83)],
            [(11.3, 1.7), (14.46, -5.77), (15.75, -6.04)],
            283.38,
            275.5,
            WALL,
        )
        P, l = b.on_wall((13.92, -6.44), (15.64, -6.83))
        b.face([P(0.72, 278.42, 0.04), P(1.7, 278.42, 0.04), P(1.7, 280.7, 0.04), P(0.72, 280.7, 0.04)], 'dark')
        b.prism([(12.55, -8.1), (15.7, -8.35), (15.7, -6.5), (13.7, -6.3)], 275.5, 278.4, WALL)


def south_east(b):
    """The house at the foot of the Torre Bianca."""
    q = [(15.62, -8.3), (22.33, -7.42), (31.92, -4.03), (31.2, 1.65), (22.1, -1.65), (15.55, -2.5)]
    W, M, E = (15.43, -5.0, 288.72), (22.6, -4.33, 288.82), (31.73, -0.95, 288.86)
    with b.part('eastern house'):
        w = lambda us, z, wi=0.68, h=0.94: [win(u, z, wi, h) for u in us]
        b.wall(
            q[0],
            q[1],
            275.3,
            286.4,
            PLASTER,
            w((1.68, 4.22), 284.3)
            + w((1.68, 4.22), 281.9)
            + w((6.05,), 284.67, 0.25, 0.46)
            + w((6.05,), 282.26, 0.25, 0.46)
            + w((2.32, 4.21), 279.57, 0.36, 0.72)
            + w((6.05,), 279.73, 0.24, 0.45),
        )
        b.wall(
            q[1],
            q[2],
            275.3,
            286.4,
            PLASTER,
            w((2.3, 5.2, 7.1, 8.93), 284.43)
            + w((2.28, 5.17, 7.06, 8.9), 282.03)
            + w((2.23,), 279.48)
            + [win(7.1, 279.1, 1.05, 1.38), O(7.1, 276.1, 1.4, 2.05, depth=0.6, glass='door')],
        )
        b.wall(q[2], q[3], 274.8, 286.35, WALL, gable=[(3.0, 288.7)])
        b.wall(q[3], q[4], 275.3, 286.5, WALL)
        b.wall(q[4], q[5], 275.3, 286.55, WALL)
        b.wall(q[5], q[0], 275.3, 286.35, WALL, gable=[(2.57, 288.55)])
        e = [
            (15.52, -8.53, 286.32),
            (22.38, -7.62, 286.42),
            (32.07, -4.19, 286.42),
            (31.37, 1.87, 286.38),
            (22.19, -1.43, 286.55),
            (15.35, -2.3, 286.45),
        ]
        sheet(b, [[e[0], e[1], M, W], [e[1], e[2], E, M], [e[3], e[4], M, E], [e[4], e[5], W, M]], 0.14, ROOF)
        b.chimney(24.65, -1.5, 286.5, 288.92, 1.15, 0.9, WALL)


# --- the wings


def tiers(b, path, z, mat, moved, skip=()):
    """A wall in tiers: path at the top and [(height, [offset of each piece])] from above downwards; moved(i, j) gives the openings of piece i in tier j."""
    up, zu = path, z[0][0]
    for j, (zl, d) in enumerate(z[1:]):
        lo = offset(path, d, closed=False)
        for i in range(len(path) - 1):
            if i in skip:
                continue
            a, c, A, C = lo[i], lo[i + 1], up[i], up[i + 1]
            l = math.dist(a, c)
            s = ((A[0] - a[0]) * (c[0] - a[0]) + (A[1] - a[1]) * (c[1] - a[1])) / l
            slope(b, a, c, zl, zu, (A[0] - a[0], A[1] - a[1]), (C[0] - c[0], C[1] - c[1]), mat, moved(i, j, s))
        up, zu = lo, zl


def shifted(ops, s):
    for q in ops:
        q.u += s
    return ops


NW, NE, V0, V1, V2 = (-27.1, -20.5), (-19.35, -23.2), (-47.2, -78.8), (-39.35, -80.45), (-21.25, -79.96)


def hall(b):
    """The long western wing, the arsenal of old, white towards the court."""
    A, C = (-41.54, -75.82, 289.36), (-23.3, -21.68, 289.36)
    SE = (-35.5, -70.4)
    with b.part('western wing'):
        b.wall(NW, V0, 268.0, 286.3, WALL)
        b.wall(NE, NW, 274.8, 286.3, WALL, [dark(5.6, 281.0, 0.25, 1.2, 0.3)], gable=[(4.05, 289.2)])
        T = 286.3
        ops = []
        for k in range(9):
            u = 49.95 - (6.0 + 4.56 * k)
            ops += [
                win(u, 284.0, 1.08, 1.2, frame=(0.1, 0.03), bars=(2, 2)),
                win(u, 280.15, 1.08, 3.45, frame=(0.1, 0.03), sill=(0.1, 0.12, 0.14), bars=(2, 1)),
            ]
        ops += [dark(49.95 - u, 276.45, 0.28, 2.45, 0.4) for u in (8.5, 15.8, 23.1, 30.3, 37.5)] + [
            O(49.95 - 17.7, 276.35, 0.95, 2.1, depth=0.5, glass='dark'),
            O(49.95 - 41.6, 276.35, 1.1, 2.4, depth=0.5, glass='dark'),
        ]
        b.wall(SE, NE, 274.8, T, PLASTER, ops)
        sheet(
            b,
            [
                [(-27.53, -20.21, 286.22), (-47.8, -79.02, 286.22), A, C],
                [(-47.8, -79.02, 286.22), (-38.93, -81.15, 286.22), A],
                [A, (-38.6, -77.5, 288.72), (-35.4, -70.9, 286.22), (-19.15, -23.11, 286.22), C],
                [(-38.93, -81.15, 286.22), (-38.6, -77.5, 288.72), A],
            ],
            0.16,
            ROOF,
        )
        e = math.hypot(NE[0] - SE[0], NE[1] - SE[1])
        P, l = b.on_wall(SE, NE)
        if b.lod < 2:
            b._block(P, l - 5.55, l + 0.02, 274.9, 286.0, 0.06, WALL)
        b.chimney(-21.95, -26.8, 287.0, 289.25, 0.7, 0.45, WALL, 18)


def block(b):
    """The high house at the corner, with its walls spreading towards the rock."""
    with b.part('high house'):

        def ops(i, j, s):
            if i == 1:
                r = [
                    [win(1.9, 281.15, 0.75, 1.7), win(5.6, 281.15, 0.75, 1.7)],
                    [win(1.7, 277.75, 0.7, 1.7), win(5.4, 277.6, 0.7, 1.8)],
                    [],
                ]
            else:
                r = [[], [win(u, 277.6, 1.15, 2.5, 0.5, 'pointed') for u in (4.35, 9.7, 14.95)], []]
            return shifted(r[j] if j < 2 else [], s)

        path = [(-35.0, -43.4), V0, V1, V2, (-20.9, -73.0)]
        t = [(281.0, 0), (277.0, [0, 0.8, 0.8, 0]), (272.0, [0, 2.3, 2.3, 0]), (267.0, [0, 4.4, 4.4, 0])]
        tiers(b, path, t, WALL, lambda i, j, s: ops(i, j + 1, s), skip=(0, 3))
        b.wall(V0, V1, 281.0, 286.3, WALL, ops(1, 0, 0))
        b.wall(
            V1,
            V2,
            281.0,
            290.62,
            WALL,
            [
                win(u, z, 0.85, h, 0.35, 'pointed', sill=(0.15, 0.1, 0.12))
                for u in (4.45, 9.8, 15.0)
                for z, h in ((281.6, 2.05), (285.3, 1.85))
            ]
            + [win(u, 288.85, 0.5, 1.15) for u in (4.45, 9.8, 15.0)]
            + [win(u, 288.75, 0.85, 1.4, 0.16, glass=WALL) for u in (0.8, 2.7, 6.2, 8.0, 11.65, 13.35, 16.7)],
        )
        E = [V2, (-20.75, -70.95)]
        b.wall(
            *E,
            270.0,
            286.1,
            WALL,
            [win(1.45, z, 1.2, 2.15, 0.2, 'pointed', glass=WALL, sill=(0.15, 0.1, 0.12)) for z in (281.3, 285.2)]
            + [O(0.95, 273.4, 1.2, 2.1, depth=0.4, glass='dark')],
            gable=[(3.97, 290.05), (2.97, 291.3), (1.0, 291.5), (0, 290.6)],
        )
        rampart(
            b,
            [(-21.2, -78.96), (-21.09, -76.99), (-21.03, -75.99), (-20.75, -70.95)],
            [(-22.0, -78.96), (-22.0, -76.99), (-22.0, -76.0), (-22.0, -70.95)],
            [291.5, 291.3, 290.05, 286.1],
            [285.0, 285.0, 285.0, 283.0],
            WALL,
        )
        k = [offset(path, [0, d, d, 0]) for d in (4.4, 2.3, 0.8)]
        b.face([(*V0, 267.0), (*k[0][1], 267.0), (*k[1][1], 272.0), (*k[2][1], 277.0), (*V0, 281.0)], WALL)
        lo = k[0]
        b.face(
            [
                (*lo[3], 267.0),
                (V2[0] + 0.01, V2[1], 267.0),
                (V2[0] + 0.01, V2[1], 281.0),
                (*offset(path, [0, 0.8, 0.8, 0], closed=False)[3], 277.0),
                (*offset(path, [0, 2.3, 2.3, 0], closed=False)[3], 272.0),
            ],
            WALL,
        )
        b.wall((-35.9, -70.0), V1, 280.0, 290.5, WALL, gable=[(9.7, 291.5), (0, 284.9)])
        b.wall(
            (-20.75, -70.95),
            (-35.3, -69.98),
            274.8,
            285.0,
            PLASTER,
            [O(8.25, 276.0, 3.2, 3.95, depth=0.9, glass='dark', frame=(0.12, 0.05), frame_mat='steel')],
        )
        if b.lod < 2:
            P, l = b.on_wall((-20.75, -70.95), (-35.3, -69.98))
            b._block(P, 6.1, 11.3, 280.15, 280.32, 1.7, 'steel')
        W, r0, r1, r2, e = (
            (-36.2, -69.7, 284.95),
            (-39.35, -78.95, 291.66),
            (-21.95, -78.95, 291.66),
            (-20.88, -78.95, 291.66),
            (-21.95, -70.67, 284.85),
        )
        sheet(b, [[(-39.95, -80.67, 290.62), (-20.85, -80.35, 290.72), r2, r1, r0], [W, r0, r1, e]], 0.14, ROOF)
        b.chimney(-21.42, -76.45, 288.0, 292.36, 1.1, 0.95, WALL)
        b.chimney(-38.05, -77.45, 288.0, 292.3, 1.2, 1.1, WALL)


def wing(b):
    """The southern wing, bent twice."""
    a = [(-20.95, -76.95), (-5.7, -77.17), (9.2, -72.75), (19.08, -62.62)]
    c = [(13.62, -58.75), (5.2, -66.5), (-7.3, -71.0), (-20.8, -71.0)]
    with b.part('southern wing'):
        up = [
            [win(u, 284.2, 0.68, 1.2) for u in (2.0, 5.5, 7.9, 12.5)]
            + [win(u, 281.08, 0.72, 1.45) for u in (1.95, 5.6, 8.0)]
            + [blind(11.35, 281.08, 0.72, 1.3)],
            [win(u, 284.25, 0.66, 1.2) for u in (2.97, 7.77, 12.53)]
            + [blind(3.13, 281.1, 0.78, 1.45), blind(8.35, 281.1, 0.78, 1.0)],
            [win(u, 284.3, 0.75, 1.22) for u in (4.75, 9.25)] + [win(u, 281.08, 0.92, 1.25) for u in (4.45, 9.3)],
        ]
        low = [
            [win(1.7, 277.75, 0.5, 1.1), win(7.55, 278.2, 0.5, 0.67)],
            [blind(2.4, 277.2, 1.5, 1.72), win(6.35, 277.1, 1.45, 1.85)],
            [win(4.2, 277.35, 1.45, 1.63, 0.45), win(9.4, 277.3, 1.45, 1.63, 0.45), dark(2.93, 279.0, 0.25, 0.6)],
        ]
        for i in range(3):
            b.wall(a[i], a[i + 1], 281.0, 286.2, PLASTER, up[i])
        path = a + [c[0]]
        tiers(
            b,
            path,
            [(281.0, 0), (277.0, [0.5, 0.5, 0.5, 0]), (268.0, [2.9, 2.9, 2.9, 0])],
            PLASTER,
            lambda i, j, s: shifted(low[i], s) if j == 0 else [],
            skip=(3,),
        )
        m, n = offset(path, [0.5, 0.5, 0.5, 0], closed=False)[3], offset(path, [2.9, 2.9, 2.9, 0], closed=False)[3]
        l = math.dist(a[3], c[0])
        b.wall(a[3], c[0], 268.0, 286.15, WALL, gable=[(3.45, 288.7)])
        e = lambda p, z: (*p, z)
        b.face([e(n, 268.0), e(a[3], 268.0), e(a[3], 281.0), e(m, 277.0)], WALL)
        w = lambda us: (
            [win(u, 280.25, 0.85, 1.75, sill=(0.12, 0.1, 0.12)) for u in us] + [win(u, 277.35, 0.45, 0.95) for u in us]
        )
        b.wall(c[0], c[1], 274.0, 286.2, PLASTER, w((3.2, 8.2)))
        b.wall(c[1], c[2], 275.0, 286.2, PLASTER, w((3.0, 9.0)))
        b.wall(c[2], c[3], 275.0, 286.2, PLASTER, w((4.2, 10.2)))
        R = [(-20.9, -74.05, 288.68), (-6.54, -74.15, 288.92), (7.44, -69.6, 288.9), (16.5, -60.54, 288.84)]
        A = [(-20.9, -77.12, 286.24), (-5.66, -77.42, 286.24), (9.33, -72.99, 286.24), (19.35, -62.73, 286.24)]
        C = [(-20.9, -70.82, 286.24), (-7.34, -70.82, 286.24), (5.13, -66.31, 286.24), (13.78, -58.42, 286.24)]
        sheet(
            b,
            [[A[i], A[i + 1], R[i + 1], R[i]] for i in range(3)] + [[C[i + 1], C[i], R[i], R[i + 1]] for i in range(3)],
            0.14,
            ROOF,
        )
        for x, y, z, w, d in (
            (-6.4, -73.8, 289.75, 0.55, 0.95),
            (7.6, -69.55, 289.85, 0.9, 0.5),
            (16.2, -60.7, 289.5, 0.5, 0.5),
            (1.7, -69.65, 288.46, 0.6, 0.45),
        ):
            b.chimney(x, y, 287.0, z, w, d, WALL)


def gate(b):
    """The gatehouse between the southern wing and the eastern wall."""
    B0, B1, I0, I1 = (20.57, -55.35), (16.2, -61.03), (18.77, -54.0), (14.4, -59.68)
    with b.part('gatehouse'):
        b.wall(
            I0,
            I1,
            273.0,
            283.4,
            WALL,
            [
                O(2.1, 274.0, 1.75, 5.2, 'arch', depth=0.8, glass=WALL),
                O(4.7, 274.0, 1.75, 5.2, 'arch', depth=0.8, glass=WALL),
                dark(3.4, 281.2, 3.4, 1.55, 0.6),
            ],
        )
        # the outer side looks south-east: walked from the wing to the wall
        L = math.dist(B0, B1)
        b.wall(
            B1,
            B0,
            269.0,
            284.0,
            WALL,
            [
                O(L - 2.0, 273.0, 2.15, 3.35, 'arch', depth=0.9, glass='door', frame=(0.3, 0.04)),
                dark(L - 4.75, 282.4, 1.25, 1.45),
            ],
        )
        b.wall(B0, I0, 269.0, 283.4, WALL, gable=[(0.5, 284.7), (0, 284.0)])
        r0, r1 = (20.13, -55.02, 284.82), (15.75, -60.72, 284.82)
        sheet(
            b,
            [
                [(18.52, -53.7, 283.49), (14.3, -59.45, 283.49), r1, r0],
                [(16.5, -61.2, 284.0), (20.8, -55.55, 284.0), r0, r1],
            ],
            0.12,
            ROOF,
        )
        P, l = b.on_wall(B1, B0)
        b._block(P, l - 3.3, l + 0.08, 280.55, 283.45, 0.78, WALL)
        P2 = lambda u, z, d=0.0: P(l - u, z, 0.78 + d)
        b.face(
            [P(l - 1.85, 282.42, 0.81), P(l - 0.87, 282.42, 0.81), P(l - 0.87, 283.4, 0.81), P(l - 1.85, 283.4, 0.81)],
            'dark',
        )
        sheet(
            b,
            [[P(l - 3.45, 283.5, 0.95), P(l + 0.2, 283.5, 0.95), P(l + 0.2, 284.0, 0.1), P(l - 3.45, 284.0, 0.1)]],
            0.1,
            ROOF,
        )
        if b.lod < 2:
            for u in (0.15, 1.15, 2.15, 3.1):
                b._block(P, l - u - 0.15, l - u + 0.15, 279.95, 280.56, 0.6, WALL)


# --- the walls below


def terraces(b):
    with b.part('eastern wall'):
        o = [
            (22.03, -53.84),
            (25.52, -49.22),
            (27.87, -46.59),
            (34.6, -40.61),
            (37.45, -37.05),
            (39.69, -34.42),
            (41.2, -31.65),
            (44.52, -23.41),
            (47.36, -16.23),
            (48.94, -12.12),
            (50.78, -10.01),
            (52.38, -5.31),
            (53.33, -3.24),
            (54.56, 0.3),
            (49.91, 2.44),
            (42.67, -0.09),
            (31.97, -3.52),
        ]
        i = [
            (21.49, -53.43),
            (25.0, -48.79),
            (27.39, -46.11),
            (34.1, -40.14),
            (36.92, -36.62),
            (39.13, -34.03),
            (40.59, -31.36),
            (43.89, -23.15),
            (46.73, -15.98),
            (48.34, -11.77),
            (50.27, -9.56),
            (51.74, -4.99),
            (52.66, -2.97),
            (53.7, 0.05),
            (49.89, 1.92),
            (42.82, -0.54),
            (32.03, -3.98),
        ]
        L = lengths(o)
        T = [277.35 - 0.078 * s for s in L[:11]] + [273.08, 273.08, 273.1, 274.1, 276.5, 280.05]
        F = [
            267.8,
            270.5,
            270.0,
            268.5,
            267.5,
            266.3,
            263.3,
            264.5,
            265.0,
            264.1,
            264.3,
            265.3,
            265.3,
            265.5,
            267.9,
            270.3,
            275.0,
        ]
        rampart(b, o, i, T, F, WALL)
        merlons(b, o, T, (1.0, 2.86, 53.2), 1.15, 1.62, 0.5, WALL)
        rampart(b, [(20.57, -55.35), (22.03, -53.84)], [(19.7, -54.6), (21.49, -53.43)], [277.4, 277.35], 268.0, WALL)
    with b.part('southern wall'):
        o = [
            (-0.16, -90.58),
            (2.9, -87.06),
            (4.42, -85.23),
            (7.12, -82.3),
            (11.84, -79.94),
            (13.74, -76.88),
            (20.5, -68.71),
            (21.54, -67.35),
            (26.06, -58.17),
            (20.75, -54.5),
        ]
        i = [
            (-0.62, -90.18),
            (2.44, -86.67),
            (3.96, -84.83),
            (6.75, -81.8),
            (11.42, -79.48),
            (13.25, -76.52),
            (20.02, -68.34),
            (21.02, -67.03),
            (25.29, -58.37),
            (20.4, -55.0),
        ]
        T = [269.25, 269.28, 269.75, 270.3, 271.2, 271.65, 272.75, 272.95, 273.75, 273.8]
        rampart(b, o, i, T, [264.7, 265.3, 265.3, 265.5, 265.5, 266.6, 266.7, 267.0, 265.5, 270.0], WALL)
        merlons(b, o, T, (22.0, 2.42, 41.5), 1.1, 1.5, 0.45, WALL)
        merlons(b, o, T, [43.3, 45.6, 47.6], 1.1, 1.45, 0.45, WALL)
    with b.part('terrace of the restaurant'):
        o = [
            (-19.5, -82.92),
            (-20.1, -87.77),
            (-11.77, -88.81),
            (-7.01, -88.46),
            (-4.01, -87.47),
            (-0.67, -85.99),
            (0.16, -85.32),
            (5.86, -79.01),
            (4.87, -77.62),
        ]
        i = [
            (-18.78, -83.01),
            (-19.28, -87.14),
            (-11.75, -88.07),
            (-7.16, -87.74),
            (-4.27, -86.79),
            (-1.05, -85.36),
            (-0.34, -84.78),
            (4.92, -78.95),
            (4.27, -78.04),
        ]
        rampart(b, o, i, 273.04, [270.5, 266.0, 265.3, 265.3, 265.3, 265.6, 266.0, 268.2, 269.2], WALL)
        rampart(b, [(4.89, -77.61), (2.77, -74.51)], [(4.16, -78.11), (2.04, -75.01)], 274.0, 269.0, WALL)
    with b.part('pergola'), b.at(-14.0, -87.3, 0, 16.9):
        if b.lod < 2:
            for y, x in ((0.1, -1.1), (4.95, -3.4)):
                b.box(x, y - 0.07, 274.88, 16.4, y + 0.07, 275.04, 'dark', bottom=True)
            for k in range(8):
                x = -0.9 + 2.44 * k
                b.box(x - 0.06, -0.2, 275.04, x + 0.06, 5.2, 275.16, 'dark', bottom=True)
                for y in b.pick((0.1, 4.95), (0.1,)):
                    b.box(x - 0.06, y - 0.06, 271.5, x + 0.06, y + 0.06, 274.88, 'dark')
    if b.lod == 2:
        return
    with b.part('stairs to the vineyard'):
        rampart(
            b,
            [(14.79, -102.55), (9.38, -98.02), (0.14, -90.23)],
            [(14.52, -102.87), (9.11, -98.34), (-0.13, -90.54)],
            [261.03, 263.83, 268.03],
            [256.6, 260.2, 264.7],
            WALL,
        )
        rampart(
            b,
            [(13.08, -105.05), (6.58, -99.3), (0.7, -93.95), (-1.89, -91.73)],
            [(12.76, -105.41), (6.26, -99.66), (0.38, -94.32), (-2.28, -92.21)],
            [261.42, 264.32, 267.46, 268.6],
            [256.6, 260.4, 262.8, 264.8],
            WALL,
        )
        rampart(
            b,
            [(-1.89, -91.73), (-2.44, -91.27), (-3.22, -89.99), (-3.95, -87.2)],
            [(-2.28, -92.21), (-2.92, -91.68), (-3.79, -90.24), (-4.6, -87.35)],
            [269.2, 269.2, 269.0, 268.6],
            265.0,
            WALL,
        )
        rampart(
            b,
            [
                (14.51, -102.31),
                (16.31, -97.7),
                (19.18, -90.27),
                (21.06, -83.43),
                (19.1, -82.07),
                (16.93, -80.25),
                (14.47, -78.3),
            ],
            [
                (14.09, -101.97),
                (15.83, -97.52),
                (18.6, -90.4),
                (20.44, -83.62),
                (18.79, -82.48),
                (16.6, -80.64),
                (14.16, -78.7),
            ],
            [259.9, 260.71, 261.4, 263.69, 264.66, 265.6, 266.49],
            [256.5, 256.8, 257.4, 258.6, 260.8, 260.3, 265.0],
            WALL,
        )
