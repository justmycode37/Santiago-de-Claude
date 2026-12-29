"""Castello di Sasso Corbaro, Bellinzona: the third castle, built in six months of 1479 on the bare rock: a square of walls with walkways, the keep in one
corner, a slim watch tower in the opposite one, and a walled ward before it.

Measured: swissBUILDINGS3D 2024 (plan of walls, towers, roofs), swissSURFACE3D 2020 (walkways, parapets, merlons one by one, roofs), SWISSIMAGE 2024.
Windows, corbels and doors read off photos with solved cameras (views/bellinzona-sasso-corbaro.json): Ealgiuas, "Three castles of Bellinzona" (CC BY-SA 4.0);
Tilman2007, "Castello di Sasso Corbaro Bellinzona 20240325 0538" (CC BY-SA 4.0); Lukas Plewnia, "Bellinzona (35642533222)" (CC BY-SA 2.0); Giampaolo Ingarsia,
"Castello di Sasso Corbaro • rear view" (CC BY-SA 4.0); Mikatu, "Sasso corbato 3" (CC BY-SA 3.0). Looked at besides: Clemensfranz, "… Turm" (CC BY 2.5);
Giampaolo Ingarsia, "… walls walkaway 1, 2", "… particular of main entrace" (CC BY-SA 4.0); Paolo Monti, "Servizio fotografico (Bellinzona, 1980) - BEIC
6339146, 6339147, 6353925, 6353926" (CC BY-SA 4.0); all on Wikimedia Commons.
Not seen: the court side of the southern wing (left without windows).
Left out: the pergola, stairs and tables of the court, gutters, loopholes in the merlons, the shutter on the keep.
Frame: north up, no turn. Court 460.9, walkways 470.15, eaves of the keep 475.2."""

import math
from functools import partial
import castle
from kit.build import Opening, offset
from castle import merlons, sheet, corbels, slope, lengths

O = Opening
W, ROOF = 'rubble', 'slate'
OVER = (0.45, 0.95)
rampart, walkway = partial(castle.rampart, mid=0.2), partial(castle.walkway, mid=0.2)


def build(b):
    ring(b)
    tower(b)
    keep(b)
    wings(b)
    chapel(b)
    ward(b)


def dark(u, z, w, h, depth=0.4, shape='rect', **k):
    return O(u, z, w, h, shape, depth=depth, glass='dark', **k)


def win(u, z, w=0.75, h=0.95, shape='rect', f=0.17):
    return O(u, z, w, h, shape, depth=0.3, glass='glass', frame=(f, 0.04), frame_mat='granite')


def batter(b, p, z0, z1, d, openings={}, closed=False):
    """Walls that lean: p the line at the top (outside on the right), d how far the foot stands out."""
    q = offset(p, d if closed else [d] * len(p), closed) if closed else offset(p, [d] * len(p), closed=False)
    n = len(p)
    for i in range(n if closed else n - 1):
        j = (i + 1) % n
        slope(
            b,
            q[i],
            q[j],
            z0,
            z1,
            (p[i][0] - q[i][0], p[i][1] - q[i][1]),
            (p[j][0] - q[j][0], p[j][1] - q[j][1]),
            W,
            openings.get(i, ()),
        )


# --- the square of walls

N0, N1, NW, SW, S0, SE, SE2 = (
    (15.6, 9.0),
    (9.55, 11.35),
    (-4.93, 16.96),
    (-13.05, -6.4),
    (-10.97, -11.31),
    (11.89, -19.54),
    (13.16, -16.11),
)


def ring(b):
    a = b.lod == 0
    tail = 'near'
    with b.part('northern wall'):
        walkway(b, [N0, N1], 3.35, 471.15, 468.8, W, 0.85, 0.5, OVER, back=True)
        walkway(b, [N1, NW], 3.35, 470.15, 468.8, W, 0.75, 0.5, OVER, back=True)
        p = [(14.37, 9.48), NW]
        merlons(b, p, 472.0, [0.55, 2.5, 4.65], 1.4, 1.5, 0.5, W, tail)
        merlons(b, p, 470.9, [6.8, 9.1, 11.25, 13.3, 15.4, 17.6, 19.95], 1.4, 1.77, 0.5, W, tail)
        corbels(b, p, 470.15, OVER, 0.78, W)
        b.wall((-3.4, 13.45), (13.6, 6.75), 459.5, 470.0, W)
    with b.part('western wall'):
        walkway(b, [NW, SW], 2.45, 470.15, 468.8, W, 0.75, 0.5, OVER, back=True)
        p = [NW, SW]
        merlons(b, p, 470.9, [0.9, 2.65, 5.15, 7.0, 9.25, 11.4, 13.4, 15.5, 17.7, 19.8, 22.0], 1.35, 1.72, 0.5, W, tail)
        corbels(b, p, 470.15, OVER, 0.78, W)
        w = lambda u: O(
            u - 0.45,
            465.24,
            1.35,
            1.6,
            'rect',
            depth=0.3,
            glass='glass',
            frame=(0.2, 0.05),
            frame_mat='granite',
            bars=(2, 1),
        )
        batter(
            b,
            offset([N0, NW, SW], [-0.45] * 3, closed=False),
            453.5,
            468.9,
            0.2,
            {
                1: [
                    w(4.22),
                    w(9.08),
                    w(14.03),
                    w(18.85),
                    O(
                        18.85,
                        460.4,
                        1.15,
                        2.4,
                        'pointed',
                        depth=0.4,
                        glass='door',
                        frame=(0.22, 0.05),
                        frame_mat='granite',
                    ),
                ]
            },
        )
    with b.part('southern wall'):
        p = [S0, SE, SE2]
        walkway(b, p, 2.8, 470.15, 468.8, W, 0.85, 0.5, back=True)
        merlons(
            b,
            p,
            471.0,
            [2.45, 4.5, 6.65, 8.7, 10.75, 12.85, 14.9, 16.95, 19.0, 21.2, 23.55, 24.95, 27.0],
            1.38,
            1.47,
            0.5,
            W,
            tail,
        )
        corner = (11.51, -19.40)
        batter(b, [(-14.5, -10.04), corner, (12.42, -16.85), (17.95, -3.2)], 454.5, 468.9, 0.2)
        b.face([(*SE, 468.8), (*corner, 468.8), (12.7, -16.1, 468.8), (*SE2, 468.8)], W)
        corbels(b, [SE, SE2], 470.15, (0.4, 1.15), 0.7, W)


# --- the watch tower


def tower(b):
    c = [(-17.07, -11.22), (-11.25, -13.56), (-9.68, -9.27), (-11.36, -8.68), (-10.73, -6.64), (-15.02, -5.51)]
    k = offset(c, -0.45)
    L = lengths([*c, c[0]])
    with b.part('watch tower'):
        if b.lod == 2:
            b.prism(k, 455, 474.35, W)
            b.prism(c, 474.35, 477.2, W, bottom=True)
            return
        slit = lambda u, z: dark(u, z, 0.3, 0.45)
        o = {
            0: [slit(2.6, 471.9)],
            1: [dark(2.2, 471.05, 0.9, 1.95), slit(2.0, 465.5)],
            4: [dark(1.2, 471.05, 0.9, 1.95)],
            5: [slit(2.1, 471.9), slit(2.9, 465.0)],
        }
        for i in range(6):
            b.wall(k[i], k[(i + 1) % 6], 455, 474.35, W, o.get(i, []))
        I = offset(c, -0.52)
        for i in range(6):
            j = (i + 1) % 6
            b.face([(*k[i], 474.35), (*k[j], 474.35), (*c[j], 474.35), (*c[i], 474.35)], W)
            b.wall(c[i], c[j], 474.35, 476.27, W)
            b.wall(I[j], I[i], 475.5, 476.27, W)
            b.face([(*c[i], 476.27), (*c[j], 476.27), (*I[j], 476.27), (*I[i], 476.27)], W)
        b.flat(I, 475.5, 'granite')
        m = {
            0: ((0.58, 1.17), (2.31, 1.12), (3.89, 1.07), (5.68, 1.19)),
            1: ((0.57, 1.13), (2.3, 1.03), (4.01, 1.1)),
            2: ((0.54, 1.08), (1.52, 0.52)),
            3: ((0.5, 1.0), (1.56, 1.15)),
            4: ((0.57, 1.14), (2.25, 1.07), (3.91, 1.05)),
            5: ((0.53, 1.07), (2.18, 0.99), (3.82, 1.05), (5.51, 1.15)),
        }
        for i, r in m.items():
            for u, w in r:
                merlons(b, [c[i], c[(i + 1) % 6]], 476.27, [u], w, 1.72, 0.52, W, 'near')
        corbels(b, c, 474.35, (0.45, 0.0), 0.8, W, drop=1.05, closed=True)
        b.prism(
            [(-13.5 + 0.8 * math.cos(t * math.pi / 4), -9.6 + 0.8 * math.sin(t * math.pi / 4)) for t in range(8)],
            475.5,
            476.5,
            'glass',
        )


# --- the keep


def keep(b):
    with b.part('keep'):
        e = [(10.28, -0.53), (22.32, -5.45), (27.36, 6.87), (15.32, 11.79)]
        k = offset(e, -0.28)
        hole = lambda u, z: dark(u, z, 0.3, 0.4, 0.3)
        z = 472.72
        batter(
            b,
            k,
            457.0,
            475.2,
            0.2,
            {
                0: [win(2.2, z), dark(5.2, 473.5, 0.4, 0.55), dark(7.55, 473.5, 0.4, 0.55), win(9.95, z)],
                1: [win(2.6, z), win(6.1, z), win(10.3, z), hole(1.75, 469.6), hole(8.25, 466.85), hole(9.85, 466.85)],
                2: [win(2.15, z), win(5.55, z), win(9.7, z), win(7.8, 466.95, 1.0, 1.85, f=0.22)],
                3: [win(5.5, z), win(8.35, z), win(11.2, z), win(8.35, 467.3, 0.8, 1.35), win(6.7, 463.6, 0.8, 1.2)],
            },
            closed=True,
        )
        q = [(*p, 475.24) for p in e]
        r, s = (18.53, 3.29, 478.84), (19.32, 2.97, 478.84)
        sheet(b, [[q[0], q[1], s, r], [q[1], q[2], s], [q[2], q[3], r, s], [q[3], q[0], r]], 0.14, ROOF)


# --- the wings round the court


def wings(b):
    with b.part('eastern wing'):
        A, B, C, D = (7.78, -14.97), (12.3, -16.85), (16.85, -5.6), (13.2, -1.1)
        court = lambda u, w=0.95, h=1.2: win(u, 471.15, w, h, f=0.2)
        P, l = b.on_wall(B, C)
        b.wall(B, C, 468.8, 473.1, W)
        b.prism([(16.5, -5.45), (17.6, -5.8), (18.4, -3.8), (17.3, -3.2)], 468.85, 472.95, W, bottom=True)
        b.face([(12.42, -16.85, 468.89), (17.95, -3.2, 468.89), (17.6, -3.1, 468.89), (12.2, -16.8, 468.89)], W)
        if b.lod == 0:  # the corbels of a parapet that is gone
            for x, y in ((0.6, 6.2), (7.8, 11.3)):
                corbels(
                    b,
                    [P(x, 0, 0.45)[:2], P(y, 0, 0.45)[:2]],
                    468.85,
                    (0.4, 0.0),
                    0.72,
                    W,
                    drop=0.85,
                    first=0.2,
                    top=True,
                )
        b.wall(D, A, 459.5, 473.1, W, [court(3.15), court(7.85), dark(1.45, 472.1, 0.3, 0.5)])
        b.wall(A, B, 469.9, 473.1, W, [dark(3.6, 470.15, 0.9, 1.9)])
        o = [(7.6, -14.9), (12.35, -16.95), (17.2, -5.2), (17.95, -3.3), (13.1, -1.3)]
        sheet(b, [[(*p, 473.18) for p in o]], 0.16, 'granite')
    with b.part('western and southern wing'):
        z0, z1 = 467.67, 470.92
        I, J = (-3.88, -5.15, z0), (-11.96, -8.92, z1)
        sheet(
            b,
            [
                [I, (2.2, 11.4, z0), (-3.6, 13.65, 470.8), (-4.05, 13.95, z1), J],
                [J, (8.34, -16.19, z1), (9.95, -9.9, z0), I],
            ],
            0.14,
            ROOF,
        )
        w = lambda u, z, h=1.6, s='rect', a=0.95: O(
            18.14 - u, z, a, h, s, depth=0.3, glass='glass', frame=(0.2, 0.05), frame_mat='granite'
        )
        b.wall(
            (-4.43, -5.44),
            (1.8, 11.6),
            459.5,
            467.75,
            W,
            [
                w(1.4, 465.6, 1.4, a=0.8),
                w(5.4, 465.4, 1.8, 'pointed'),
                w(10.7, 465.4, 1.8, 'pointed'),
                w(13.25, 465.45, 1.65),
                w(16.15, 465.45, 1.65),
                dark(12.3, 463.1, 0.9, 1.0),
                dark(9.7, 461.0, 2.5, 2.9, 0.9, 'arch'),
                dark(4.6, 462.9, 0.9, 1.0),
                dark(2.1, 461.0, 2.4, 2.6, 0.9, 'arch'),
            ],
        )
        b.wall((9.9, -10.35), (-4.43, -5.44), 459.5, 467.75, W)
        for x, y, u, v, z, t in (
            (-1.85, 3.75, 1.35, 0.9, 470.75, 70),
            (-3.65, 0.4, 0.65, 0.65, 470.45, 70),
            (4.6, -13.0, 1.45, 0.95, 471.5, -20),
        ):
            chimney(b, x, y, u, v, z, t)


def chimney(b, x, y, u, v, z, turn):
    """A plastered stack under a small gabled roof of stone slabs."""
    with b.at(x, y, 0, turn=turn):
        b.prism([(-u / 2, -v / 2), (u / 2, -v / 2), (u / 2, v / 2), (-u / 2, v / 2)], 467.8, z - 0.45, 'plaster')
        g, h = u / 2 + 0.15, v / 2 + 0.15
        sheet(
            b,
            [
                [(-g, -h, z - 0.45), (g, -h, z - 0.45), (g, 0, z), (-g, 0, z)],
                [(g, h, z - 0.45), (-g, h, z - 0.45), (-g, 0, z), (g, 0, z)],
            ],
            0.1,
            ROOF,
        )
        for s in (1, -1):
            b.face(
                [(s * u / 2, -s * v / 2, z - 0.5), (s * u / 2, s * v / 2, z - 0.5), (s * u / 2, 0, z - 0.08)], 'plaster'
            )


def chapel(b):
    with b.part('chapel'):
        sheet(
            b,
            [
                [(6.47, -5.91, 463.15), (10.9, -7.65, 463.15), (13.0, -2.1, 466.25), (8.56, -0.51, 466.25)],
                [(8.56, -0.51, 466.25), (10.6, -1.25, 466.25), (10.9, 0.25, 465.35), (9.12, 0.92, 465.35)],
            ],
            0.13,
            ROOF,
        )
        c = [(7.1, -5.65), (10.6, -7.0), (12.4, -2.3), (9.3, 0.4), (8.85, -0.75)]
        b.wall(
            c[4],
            c[0],
            460,
            463.15,
            'plaster',
            [O(2.2, 460.9, 0.95, 2.05, 'rect', depth=0.25, glass='door', frame=(0.15, 0.04), frame_mat='granite')],
            gable=[(0, 466.0)],
        )
        b.wall(c[0], c[1], 460, 463.15, 'plaster')
        b.wall(c[3], c[4], 460, 465.4, 'plaster', gable=[(0, 465.5), (1.2, 466.0)][:1])
        b.prism([(9.6, -1.1), (10.15, -1.3), (10.35, -0.75), (9.8, -0.55)], 464, 467.2, W)


# --- the ward before the castle


def ward(b):
    with b.part('ward'):
        p = [
            (-4.62, 16.05),
            (-6.2, 16.53),
            (-6.83, 16.59),
            (-7.35, 15.33),
            (-8.43, 13.86),
            (-10.48, 11.19),
            (-12.09, 9.21),
            (-17.35, 11.10),
            (-18.95, 6.3),
            (-19.95, 6.25),
            (-26.4, -8.65),
            (-18.9, -12.35),
            (-18.13, -10.36),
            (-15.9, -11.2),
        ]
        z = 461.3
        rampart(
            b,
            p,
            offset(p, [-0.6] * len(p), closed=False),
            z,
            [456, 453, 453, 453, 453, 452.5, 453, 453, 453, 453, 453.5, 453.5, 456, 457],
            W,
        )
        t = 'near'
        m = lambda i, at, w: merlons(b, p[i : i + 2], z, at, w, 1.22, 0.6, W, t)
        q = [p[2], *p[3:7]]
        merlons(b, q, z, [1.4], 2.3, 1.25, 0.6, W, False)
        merlons(b, q, z, [4.0, 7.3, 9.15], 1.7, 1.25, 0.6, W, t)
        m(0, [0.85], 1.5)
        m(6, [0.45], 0.95)
        m(6, [2.55, 4.85], 1.4)
        m(7, [0.5, 2.65, 4.4], 1.15)
        m(9, [0.35], 0.7)
        m(9, [1.9, 4.1, 6.2, 8.3, 10.4, 12.7, 15.2], 1.35)
        m(10, [0.85], 1.6)
        m(10, [2.45, 3.5, 4.55, 5.75], 0.72)
        m(10, [7.6], 1.5)
        m(11, [0.4, 1.35], 0.7)
        m(12, [0.5], 1.0)
    with b.part('gate of the ward'):
        a, c = (-2.56, 18.45), (-2.72, 15.2)
        if b.lod == 2:
            b.prism([c, a, (-3.56, 18.5), (-3.72, 15.25)], 456, 462.1, W)
        if b.lod < 2:
            u = 1.75
            k = 6
            arc = [
                (u + 1.05 * math.cos(math.pi * i / k), 460.5 + 1.05 * math.sin(math.pi * i / k)) for i in range(k + 1)
            ]
            F, l = b.on_wall(c, a)
            ring_ = [(0, 456), (u - 1.05, 456), *arc[::-1], (u + 1.05, 456), (l, 456), (l, 462.1), (0, 462.1)]
            near, back = [F(s, h, 0) for s, h in ring_], [F(s, h, -1.0) for s, h in ring_]
            b.face(near, W)
            b.face(back[::-1], W)
            for i in range(len(ring_)):
                j = (i + 1) % len(ring_)
                b.face([near[i], back[i], back[j], near[j]], W)
    with b.part('wall of the road'):
        r = [
            (9.2, 21.6),
            (6.5, 20.39),
            (4.05, 19.65),
            (0.99, 19.07),
            (-1.55, 18.79),
            (-2.7, 18.53),
            (-4.76, 18.55),
            (-5.54, 18.33),
            (-6.3, 17.76),
            (-6.71, 16.8),
        ]
        rampart(
            b,
            r,
            offset(r, [-0.65] * 10, closed=False),
            [459.6, 459.7, 459.73, 459.97, 460.1, 460.95, 460.97, 460.98, 461.03, 461.03],
            [455] * 6 + [453] * 4,
            W,
        )
