"""Bahnhof Winterthur (Karl August Hiller, 1860; Heinrich Gmelin, 1896): an arcade along the square, over it the middle building between two domed towers
with the clock in a curved gable, long low wings and a hipped pavilion at each end.

Measured: swissSURFACE3D (roofs, domes, balconies, canopies), swissBUILDINGS3D 3.0, SWISSIMAGE. The middle front was read off a photo laid flat on its walls;
bays of the wings and pavilions are counted in photos along the square.
Own frame: x along the front towards the north-east, y away from the square; x 0 is the middle; the building is the same on both sides of it. Heights:
square 438.9, terrace 445.6, eaves of the wings 450.7, of the middle 455.5, of the towers 459.1, domes 462.7.
Not known: the side towards the tracks (windows repeated there)."""

import math
from kit.build import Opening as O, rect
from kit.station import slab, dial, sbb, rim, hip

S, P, D, G = 'molasse', 'plaster', 'slate', 438.0
Y0, Y1, YB = 0.15, 5.7, 20.2  # arcade, upper wall of the wings, side of the tracks
PAV = (44.3, 57.6, -2.5, 20.3)
HALF = [
    (6.95, -2.7),
    (6.95, -1.4),
    (12.45, -1.4),
    (12.45, Y0),
    (25.6, Y0),
    (25.6, -0.6),
    (30.2, -0.6),
    (30.2, Y0),
    (44.4, Y0),
]
PATH = [(-x, y) for x, y in HALF[::-1]] + HALF


def build(b):
    arcade(b)
    terrace(b)
    wings(b)
    middle(b)
    towers(b)
    gable(b)
    pavilions(b)
    extras(b)


def arch(u, w=2.5, top=443.65, foot=None, depth=0.55, glass='glass'):
    z = foot or 440.0
    return O(u, z, w, top - z, 'arch', depth=depth, glass=glass, foot=foot is not None)


def window(b, u, z, w, h, head='cornice', depth=0.28):
    return O(
        u,
        z,
        w,
        h,
        depth=depth,
        frame=(0.2, 0.06) if b.lod == 0 else None,
        frame_mat=S,
        head=head if b.lod == 0 else None,
    )


def pair(u, z, w, h, gap=0.3, **k):
    return [O(u - (w + gap) / 2, z, w, h, depth=0.28, **k), O(u + (w + gap) / 2, z, w, h, depth=0.28, **k)]


IGNORE = [
    (-62, -1, -57.0, 22, 'the eaves of the glass hall next door'),
    (-130, 2, -57.0, 20.8, 'the glass hall next door'),
    (-123, 24, -120, 27, 'a mast of the overhead line'),
    ([(71, 18), (76.5, 18), (76.5, 32), (71, 32)], 446.7, 470, 'a mast of the overhead line and the roof beside it'),
    ([(-130, 19), (-76, 19), (-76, 32), (-130, 32)], 446.9, 470, 'the glass hall next door over the platform roof'),
    ([(-62, -4), (-56.7, -4), (-56.7, -1), (-62, -1)], 451, 470, 'the eaves of the glass hall next door'),
    (-11.5, 0.4, -10.5, 1.4, 'one stray point over the arcade'),
]


# -- the arcade and what stands on it


def arcade(b):
    with b.part('arcade'):
        for a, c in zip(PATH, PATH[1:]):
            l = math.dist(a, c)
            if abs(a[0] - c[0]) < 0.01:
                b.wall(a, c, G, 445.0, S)
                continue
            if l > 13.5 and a[1] < -2:
                ops = [arch(l / 2 + k * 4.0, 2.65, 443.7, G + 0.6, 0.9, 'dark') for k in (-1, 0, 1)]
            elif l < 6:
                ops = [arch(l / 2, 2.45, 443.6, G + 0.6, 0.8, 'dark')]
            else:
                ops = [arch(l * (i + 0.5) / 4, 2.25, 443.5) for i in range(4)]
            b.wall(a, c, G, 445.0, S, ops)
            if b.lod == 0:  # imposts, keystones and plinth
                if ops[0].z < 439:
                    ed = [0] + [v for o in ops for v in (o.u - o.w / 2, o.u + o.w / 2)] + [l]
                else:
                    ed = [0] + [v for o in ops for v in (o.u - o.w / 2, o.u + o.w / 2)] + [l]
                    b.block(a, c, 0, l, G, 439.7, 0.1, S)
                for p, q in zip(ed[::2], ed[1::2]):
                    b.block(
                        a,
                        c,
                        p + 0.002,
                        q - 0.002,
                        ops[0].z + ops[0].h - ops[0].w / 2 - 0.2,
                        ops[0].z + ops[0].h - ops[0].w / 2,
                        0.1,
                        S,
                    )
                for o in ops:
                    b.block(a, c, o.u - 0.24, o.u + 0.24, o.z + o.h + 0.03, 444.55, 0.2, S)
        lv = ((0, 444.6), (0.1, 444.65), (0.1, 444.85), (0.36, 445.05), (0.4, 445.1), (0.4, 445.38), (0, 445.45))
        rim(b, PATH, b.pick(lv, (lv[0], lv[2], lv[4], lv[5], lv[6]), (lv[0], lv[4], lv[6])), S)


def terrace(b):
    with b.part('terrace'):
        for s in (-1, 1):
            for x0, x1 in ((12.45, 25.6), (30.2, 44.4)):
                q = [
                    (s * x0, Y0, 445.45),
                    (s * x1, Y0, 445.45),
                    (s * x1, Y0 + 0.02, 445.68),
                    (s * x0, Y0 + 0.02, 445.68),
                ]
                b.face(q if s > 0 else q[::-1], 'zinc')
                q = [
                    (s * x0, Y0 + 0.02, 445.68),
                    (s * x1, Y0 + 0.02, 445.68),
                    (s * x1, Y1, 446.02),
                    (s * x0, Y1, 446.02),
                ]
                b.face(q if s > 0 else q[::-1], 'zinc')
            b.prism(
                rect(min(s * 25.6, s * 30.2), -0.6, max(s * 25.6, s * 30.2), Y1 + 0.05), 445.44, 445.62, S, top='gravel'
            )
        b.prism(
            [
                (-12.45, Y1 + 0.05),
                (-12.45, -1.4),
                (-6.95, -1.4),
                (-6.95, -2.7),
                (6.95, -2.7),
                (6.95, -1.4),
                (12.45, -1.4),
                (12.45, Y1 + 0.05),
            ],
            445.44,
            445.62,
            S,
            top='gravel',
        )
    with b.part('balustrades'):
        for p in (
            [
                (-12.05, 5.5),
                (-12.05, -1.15),
                (-6.7, -1.15),
                (-6.7, -2.45),
                (6.7, -2.45),
                (6.7, -1.15),
                (12.05, -1.15),
                (12.05, 5.5),
            ],
            [(-29.95, 5.5), (-29.95, -0.2), (-25.85, -0.2), (-25.85, 5.5)],
            [(25.85, 5.5), (25.85, -0.2), (29.95, -0.2), (29.95, 5.5)],
        ):
            if b.lod < 2:
                b.balustrade(p, 445.66, 0.86, S, closed=False, posts=3.4)


# -- the wings


def wings(b):
    with b.part('wings'):
        for s in (-1, 1):
            a, c = ((11.62, Y1), (44.4, Y1)) if s > 0 else ((-44.4, Y1), (-11.62, Y1))
            u = lambda x: x - 11.62 if s > 0 else x + 44.4
            xs = (
                [12.3 + 13.3 * (i + 0.5) / 4 for i in range(4)]
                + [27.9]
                + [30.2 + 14.2 * (i + 0.5) / 4 for i in range(4)]
            )
            b.wall(
                a,
                c,
                445.4,
                450.55,
                P,
                [
                    window(
                        b,
                        u(s * x),
                        446.85 if x != 27.9 else 445.9,
                        1.15,
                        2.1 if x != 27.9 else 3.05,
                        'cornice' if x != 27.9 else 'pediment',
                    )
                    for x in xs
                ],
            )
            a, c = ((44.4, YB), (11.62, YB)) if s > 0 else ((-11.62, YB), (-44.4, YB))
            b.wall(
                a,
                c,
                G,
                450.55,
                P,
                [
                    q
                    for i in range(9)
                    for q in (
                        arch(1.8 + 3.6 * i, 2.1, 443.2, G + 1.2, 0.5),
                        window(b, 1.8 + 3.6 * i, 446.85, 1.15, 2.1),
                    )
                ],
            )
            if b.lod == 0:
                a, c = ((11.62, Y1), (44.4, Y1)) if s > 0 else ((-44.4, Y1), (-11.62, Y1))
                b.block(a, c, 0, 32.78, 449.75, 449.95, 0.08, S)
                for i in range(33):
                    x = 0.5 + i * 0.98
                    b.block(a, c, x - 0.1, x + 0.1, 450.0, 450.4, 0.4, S)
    with b.part('wing-roofs'):
        sec = [
            (20.9, 450.62),
            (20.9, 450.8),
            (16.15, 452.42),
            (16.1, 452.74),
            (12.9, 452.98),
            (10.0, 452.74),
            (9.95, 452.42),
            (5.05, 450.82),
            (5.05, 450.62),
            (5.7, 450.38),
            (20.2, 450.38),
        ]
        if b.lod == 2:
            sec = [sec[i] for i in (0, 2, 4, 6, 8)]
        n = len(sec)
        mat = {2: 'zinc', 3: 'zinc', 4: 'zinc', 5: 'zinc', 7: S, 8: S, 9: S, 10: S} if b.lod < 2 else {4: S}
        for x0, x1 in ((-44.45, -11.58), (11.58, 44.45)):
            for i in range(n):
                (y0, z0), (y1, z1) = sec[i], sec[(i + 1) % n]
                b.face([(x0, y0, z0), (x0, y1, z1), (x1, y1, z1), (x1, y0, z0)], mat.get(i, D))
            b.face([(x1, y, z) for y, z in sec], D)
            b.face([(x0, y, z) for y, z in sec][::-1], D)
    with b.part('roof-lights'):
        for s in (-1, 1):
            if b.lod == 2:
                continue
            m = s * 27.9
            k = b.pick(10, 4)
            t = [
                (m + 2.15 * math.cos(math.pi * i / k), 450.75 + 0.8 * math.sin(math.pi * i / k)) for i in range(k + 1)
            ]  # the curved gable over the balcony door
            a, c = (m - 5, Y1), (m + 5, Y1)
            slab(b, a, c, [(x - m + 5, z) for x, z in t], 0.0, 0.1, S, back=False)
            o = [(m + 2.4 * math.cos(math.pi * i / k), 450.78 + 0.95 * math.sin(math.pi * i / k)) for i in range(k + 1)]
            slab(b, a, c, [(x - m + 5, z) for x, z in o + t[::-1]], -3.4, 0.62, S)
            x0, x1 = sorted((s * 19.4, s * 25.6))
            g = [(9.6, 452.4), (12.7, 452.4), (12.7, 453.25), (11.15, 453.75), (9.6, 453.25)]
            e = [[(x, y, z) for y, z in g] for x in (x0, x1)]
            b.rings(e, 'glass-roof', cap0='zinc', cap1='zinc')
            x0, x1 = sorted((s * 38.0, s * 41.6))
            b.box(x0, 9.4, 452.4, x1, 12.4, 453.65, 'zinc')


# -- the middle building


def middle(b):
    X, F = 11.62, 4.72
    body = [(-X, Y1), (-7.3, Y1), (-7.3, F), (7.3, F), (7.3, Y1), (X, Y1), (X, YB), (-X, YB)]
    with b.part('middle'):

        def front(u, dz=0.0, w=1.2):
            return [
                window(b, u, 446.2, w, 2.55, 'pediment'),
                window(b, u, 450.0 + dz, w, 2.1),
                *pair(u, 453.25 + dz * 0.5, 0.76, 1.42),
            ]

        up = lambda a, c, ops: (
            b.wall(a, c, 445.4, 453.0, S, [o for o in ops if o.z < 453]),
            b.wall(a, c, 453.0, 454.75, P, [o for o in ops if o.z >= 453]),
        )
        up((-7.3, F), (7.3, F), [q for k in (-1, 0, 1) for q in front(7.3 + 3.87 * k)])
        for s in (-1, 1):
            a, c = ((7.3, Y1), (X, Y1)) if s > 0 else ((-X, Y1), (-7.3, Y1))
            m = 1.95 if s > 0 else 2.37
            up(a, c, front(m, -0.1, 1.1))
            p = [(s * 7.3, F, 445.4), (s * 7.3, Y1, 445.4), (s * 7.3, Y1, 454.75), (s * 7.3, F, 454.75)]
            b.face(p if s > 0 else p[::-1], S)
            e = ((X, Y1), (X, YB)) if s > 0 else ((-X, YB), (-X, Y1))
            l = YB - Y1
            at = lambda y: y - Y1 if s > 0 else YB - y
            b.wall(*e, 445.4, 454.75, P, [q for y in (8.2, 12.9, 17.6) for q in pair(at(y), 453.2, 0.8, 1.42)])
            if b.lod < 2:
                b.block(*e, *((0, 0.95) if s > 0 else (l - 0.95, l)), 450.3, 454.6, 0.1, S)
                b.block(*e, 0, l, 452.85, 453.1, 0.09, S)
                b.pilaster(a, c, 0.45 if s < 0 else 4.32 - 0.45, 0.9, 445.65, 454.6, 0.14, S)
                b.block(a, c, 0, 4.32, 452.85, 453.1, 0.09, S)
        b.wall(
            (X, YB),
            (-X, YB),
            G,
            454.75,
            P,
            [
                q
                for i in range(7)
                for q in [
                    arch(1.66 + 3.32 * i, 2.1, 443.2, G + 1.2, 0.5),
                    window(b, 1.66 + 3.32 * i, 446.6, 1.15, 2.1),
                    window(b, 1.66 + 3.32 * i, 450.0, 1.15, 1.9),
                    *pair(1.66 + 3.32 * i, 453.2, 0.76, 1.4),
                ]
            ],
        )
        a, c = (-7.3, F), (7.3, F)
        if b.lod < 2:
            b.block(a, c, 0, 14.6, 452.85, 453.1, 0.09, S)
            for x, w in ((-6.25, 1.9), (-1.95, 1.0), (1.95, 1.0), (6.25, 1.9)):
                b.block(a, c, 7.3 + x - w / 2, 7.3 + x + w / 2, 445.65, 454.6, 0.16, S)
                if w > 1.5:
                    b.pilaster(a, c, 7.3 + x, 1.15, 445.65, 454.6, 0.34, S, 'ionic')
                elif b.lod == 0:
                    b.block(a, c, 7.3 + x - 0.6, 7.3 + x + 0.6, 453.95, 454.6, 0.3, S)
        lv = (
            (0, 454.55),
            (0.1, 454.6),
            (0.1, 454.85),
            (0.3, 454.95),
            (0.6, 455.12),
            (0.72, 455.16),
            (0.72, 455.42),
            (0.3, 455.5),
        )
        rim(b, body, b.pick(lv, (lv[0], lv[2], lv[5], lv[6], lv[7]), (lv[0], lv[5], lv[7])), S, closed=True)
        if b.lod == 0:  # brackets under the cornice
            for x in (-6.6, -5.9, -2.2, -1.7, 1.7, 2.2, 5.9, 6.6):
                b.box(x - 0.13, F - 0.66, 454.55, x + 0.13, F - 0.08, 455.08, S, top=False, bottom=True)
    with b.part('middle-roof'):
        hip(b, [(-11.95, 5.35, 11.95, 20.55, 455.5), (-4.4, 12.65, 4.4, 12.7, 458.45)], D)
        b.flat(rect(-7.6, 4.42, 7.6, 5.36), 455.5, 'zinc')


def towers(b):
    for s in (-1, 1):
        with b.part('towers'):
            x0, x1 = sorted((s * 6.45, s * 11.5))
            y0, y1 = 5.78, 10.83
            ring = rect(x0, y0, x1, y1)
            for a, c in zip(ring, ring[1:] + ring[:1]):
                l = math.dist(a, c)
                u = l / 2
                b.wall(
                    a, c, 455.2, 458.45, S, [O(u + k * 1.06, 456.05, 0.8, 1.72, 'arch', depth=0.35) for k in (-1, 0, 1)]
                )
                if b.lod < 2:
                    for p, q in ((0.0, 0.75), (l - 0.75, l)):
                        b.block(a, c, p, q, 455.55, 458.3, 0.1, S)
                if b.lod == 0:
                    b.block(a, c, u - 1.65, u + 1.65, 455.75, 455.95, 0.12, S)
                    for k in (-1, 0, 1):  # their round frames
                        r = [
                            (u + k * 1.06 + q * math.cos(math.pi * i / 8), 457.37 + q * math.sin(math.pi * i / 8))
                            for q, i in [(0.54, i) for i in range(9)] + [(0.405, i) for i in range(8, -1, -1)]
                        ]
                        slab(b, a, c, r, 0.0, 0.08, S, back=False)
                    for i in range(7):
                        v = 0.35 + (l - 0.7) * i / 6
                        b.block(a, c, v - 0.1, v + 0.1, 458.42, 458.78, 0.5, S)
            lv = ((0, 458.35), (0.08, 458.4), (0.08, 458.7), (0.68, 458.8), (0.71, 459.06), (-0.2, 459.2))
            rim(b, ring, b.pick(lv, (lv[0], lv[3], lv[4], lv[5]), (lv[0], lv[4], lv[5])), S, closed=True)
            m = (x0 + x1) / 2
            n = (y0 + y1) / 2
            f = [
                (2.62, 459.05),
                (2.62, 459.4),
                (2.45, 459.45),
                (2.3, 460.3),
                (2.12, 461.0),
                (1.85, 461.55),
                (1.45, 462.05),
                (0.9, 462.45),
                (0.2, 462.68),
            ]
            f = b.pick(f, f[:1] + f[3::2] + f[-1:], [f[0], f[4], f[-1]])
            b.rings(
                [[(m + dx * d, n + dy * d, z) for dx, dy in ((-1, -1), (1, -1), (1, 1), (-1, 1))] for d, z in f],
                D,
                32,
                cap1=D,
            )
            if b.lod < 2:
                b.lathe(
                    m,
                    n,
                    [(0.22, 462.6), (0.1, 462.85), (0.17, 463.1), (0.15, 463.25), (0.04, 463.4), (0.01, 464.2)],
                    D,
                    b.pick(8, 5),
                    50,
                )


def gable(b):
    """The curved gable with the clock."""
    a, c = (-7.3, 4.72), (7.3, 4.72)
    U = 7.3
    k = b.pick(10, 5, 2)
    with b.part('gable'):
        side = (
            [(7.2, 455.5)]
            + [
                (2.15 + 5.05 * (1 - math.sin(math.pi / 2 * i / k)), 455.75 + 2.2 * (1 - math.cos(math.pi / 2 * i / k)))
                for i in range(k + 1)
            ]
            + [(2.15, 458.15)]
        )
        slab(b, a, c, [(U + x, z) for x, z in side] + [(U - x, z) for x, z in side[::-1]], -0.45, 0.0, S)
        top = [
            (2.2 * math.cos(math.pi * i / (2 * k)), 458.1 + 0.98 * math.sin(math.pi * i / (2 * k)))
            for i in range(2 * k + 1)
        ]
        slab(b, a, c, [(U + x, z) for x, z in top], -0.4, 0.12, S)
        if b.lod < 2:
            o = [(x * 1.12, 458.1 + (z - 458.1) * 1.2) for x, z in top]
            slab(b, a, c, [(U + x, z) for x, z in o + top[::-1]], -0.5, 0.5, S)
            for s in (-1, 1):
                b.box(s * 2.12 - 0.42, 4.22, 457.82, s * 2.12 + 0.42, 5.22, 458.13, S, bottom=True)
                b.block(a, c, U + s * 1.8 - 0.28, U + s * 1.8 + 0.28, 455.7, 457.84, 0.2, S)
            b.block(a, c, U - 1.05, U + 1.05, 455.7, 458.0, 0.12, S)
        if b.lod == 0:
            slab(
                b,
                a,
                c,
                [(U + x, z) for x, z in ((-1.2, 457.95), (1.2, 457.95), (0.7, 458.3), (0, 458.42), (-0.7, 458.3))],
                0.0,
                0.3,
                S,
                back=False,
            )
            b.hull(
                [
                    (x, y, z)
                    for x, y, z in (
                        (-0.4, 4.5, 459.1),
                        (0.4, 4.45, 459.1),
                        (-0.28, 4.5, 458.4),
                        (0.28, 4.5, 458.4),
                        (0, 4.45, 458.1),
                        (-0.35, 4.9, 459.2),
                        (0.35, 4.9, 459.2),
                        (0, 4.9, 458.1),
                    )
                ],
                S,
            )
        dial(b, a, c, U, 457.1, 0.62, 0.24, 0.0, (3, 14), S)
        if b.lod == 2:
            return
        g = [(-2.6, 456.2), (2.6, 456.2), (2.6, 457.45), (1.5, 457.75), (0, 458.15), (-1.5, 457.75), (-2.6, 457.45)]
        b.rings([[(x, y, z) for x, z in g[::-1]] for y in (11.4, 5.35)][::-1], D, cap0=D, cap1=D)
        if b.lod < 2:
            b.lathe(0, 5.7, [(0.1, 458.0), (0.05, 464.3)], 'white-metal', 6, 60)


# -- the pavilions at the ends


def pavilions(b):
    x0, x1, y0, y1 = PAV
    for s in (-1, 1):
        with b.part('pavilions'):
            ring = rect(min(s * x0, s * x1), y0, max(s * x0, s * x1), y1)
            for a, c in zip(ring, ring[1:] + ring[:1]):
                l = math.dist(a, c)
                n = 3 if l < 15 else 5
                e = l / n
                us = [e * (i + 0.5) + (0 if n > 3 else (1 - i) * 0.5) for i in range(n)]
                b.wall(
                    a,
                    c,
                    G,
                    445.1,
                    S,
                    [
                        O(
                            u,
                            440.3,
                            1.35,
                            2.75,
                            depth=0.35,
                            frame=(0.24, 0.08) if b.lod == 0 else None,
                            head='arched' if b.lod == 0 else None,
                        )
                        for u in us
                    ],
                )
                b.wall(
                    a,
                    c,
                    445.1,
                    451.6,
                    P,
                    [q for u in us for q in [window(b, u, 446.6, 1.2, 2.35, 'pediment'), *pair(u, 450.25, 0.7, 1.05)]],
                )
                if b.lod < 2:
                    for p, q in ((0, 0.8), (l - 0.8, l)):
                        b.block(a, c, p, q, 445.6, 451.45, 0.1, S)
                    b.block(a, c, 0, l, 449.6, 449.85, 0.12, S)
                if b.lod == 0:
                    b.block(a, c, 0, l, G, 439.7, 0.1, S)
                    for i in range(round(l / 1.1) + 1):
                        v = 0.12 + (l - 0.24) * i / round(l / 1.1)
                        b.block(a, c, v - 0.1, v + 0.1, 451.45, 451.85, 0.6, S)
            if b.lod < 2:
                rim(
                    b,
                    ring,
                    b.pick(
                        ((0, 444.75), (0.1, 444.8), (0.35, 445.1), (0.35, 445.35), (0, 445.45)),
                        ((0, 444.75), (0.35, 445.1), (0, 445.45)),
                        ((0, 444.75), (0.35, 445.1), (0, 445.45)),
                    ),
                    S,
                    closed=True,
                )
            rim(
                b,
                ring,
                b.pick(
                    ((0, 451.4), (0.08, 451.45), (0.08, 451.7), (0.95, 451.8), (0.98, 452.0)),
                    ((0, 451.5), (0.95, 451.8), (0.98, 452.0)),
                    ((0, 451.5), (0.98, 452.0)),
                ),
                S,
                closed=True,
            )
            m = s * 51.02
            X0, Y0_, X1, Y1_ = ring[0][0] - 0.98, y0 - 0.98, ring[1][0] + 0.98, y1 + 0.98
            hip(b, [(X0, Y0_, X1, Y1_, 452.0), (m - 0.03, 4.7, m + 0.03, 13.3, 455.1)], D)
            if b.lod == 0:
                for y in (4.7, 13.3):
                    b.lathe(m, y, [(0.16, 455.0), (0.08, 455.3), (0.15, 455.55), (0.02, 456.1)], D, 6, 50)


def extras(b):
    with b.part('platform-roof'):  # along the first track, up to the car deck over the platforms
        b.rings(
            [
                [
                    (x, y, z)
                    for y, z in (
                        (YB - 0.05, 445.7),
                        (23.65, 445.05),
                        (25.0, 445.4),
                        (25.0, 445.72),
                        (23.8, 445.7),
                        (23.6, 445.36),
                        (YB - 0.05, 446.05),
                    )
                ]
                for x in (-121.4, 74.6)
            ],
            'zinc',
            cap0='zinc',
            cap1='zinc',
        )
        for i in range(17) if b.lod == 0 else ():
            x = -119 + 12 * i
            b.box(x - 0.13, 23.55, G, x + 0.13, 23.85, 445.2, 'steel')
        if b.lod == 0:
            b.lathe(-14.7, 20.9, [(0.09, 445.7), (0.05, 467.0)], 'steel', 5, 60)
        if b.lod < 2:
            b.box(25.3, 18.15, 451.4, 25.9, 19.4, 455.5, 'zinc')
            for x in (30.9, 34.3):
                b.box(x, 15.4, 451.3, x + 1.95, 18.95, 452.78, 'zinc')
    with b.part('canopies'):
        for x, y, w, o in (
            ()
            if b.lod == 2
            else [(4.0 * k, -2.7, 1.72, 1.75) for k in (-1, 0, 1)] + [(27.9 * k, -0.6, 1.5, 1.55) for k in (-1, 1)]
        ):
            e = [
                [(q, yy, z) for yy, z in ((y - 0.02, 442.72), (y - 0.02, 442.8), (y - o, 442.88), (y - o, 442.8))]
                for q in (x - w, x + w)
            ]
            b.rings(e, 'glass-roof', cap0='steel', cap1='steel')
            if b.lod < 2:
                b.box(x - w - 0.03, y - o - 0.09, 442.7, x + w + 0.03, y - o + 0.02, 442.92, 'steel', bottom=True)
            if b.lod == 0:
                for q in (x - w, x + w):
                    b.beam((q, y + 0.02, 442.25), (q, y - o + 0.05, 442.76), 0.09, 0.14, 'steel')
        if b.lod < 2:
            b.box(-6.9, -3.5, G, 6.9, -2.68, 439.05, S)
            b.box(-6.9, -3.1, G, 6.9, -2.66, 439.2, S)
    with b.part('signs'):
        sbb(b, (13.2, 0.3), (30, 0.3), 0.0, 445.95, 0.75, 0.1)
        sbb(b, (-24.2, 0.3), (-12, 0.3), 1.2, 445.95, 0.75, 0.1)
        if b.lod == 0:
            for x0 in (13.4, -22.8):
                for i in range(4):
                    b.box(x0 + 2.4 * i, 0.3, 445.6, x0 + 0.08 + 2.4 * i, 0.38, 446.0, 'steel')
