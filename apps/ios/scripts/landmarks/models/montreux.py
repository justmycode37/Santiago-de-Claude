"""Gare de Montreux (1903): a long house on the slope, its great arches to the town over a rusticated ground floor, one storey less to the tracks; in the middle a risalit
with broken gable, clock and round pediment before a square pavilion roof, mansard roofs with three dormers a side on both wings.

Measured: swissSURFACE3D (cornices, mansards, dormers, both clock gables, pavilion; the bays from the points that fell through the windows onto the sills), swissBUILDINGS3D 3.0, SWISSIMAGE.
After photos on Wikimedia Commons ("Gare de Montreux, bâtiment principal, façade", "Voies-gare-montreux" and others, CC BY-SA): arches, attic windows, clock gables, doors to the platform.
Own frame: x along the front towards the south-east, front to the Avenue des Alpes at -y, tracks at +y. Heights: street 387, platform 395.85, cornice 405.3, ridge 411.9, pavilion 416.
Not known: both ends of the house. Left out: the carving, the roof of the platform."""

import math
from kit.build import Opening as O, rect
from kit.station import slab, arc, dial, rim, hip

W, S, R, Z = 'plaster', 'limestone', 'slate', 'zinc'
C = 0.25  # the middle of the house
G, LED, STR, TOP = 386.0, 392.95, 401.65, 404.7  # below the ground, sill of the arches, string course, top of the walls
X, F, K, RF, RW = 28.95, -6.8, 6.7, -7.6, 6.25  # half length, front, back, front of the risalit and its half width
BAYS = (9.6, 15.7, 21.8)
IGNORE = [
    ([(-60, 7.95), (60, 7.95), (60, 60), (-60, 60)], 380, 430, 'the platforms and their roofs'),
    ([(-60, -60), (60, -60), (60, -8.95), (-60, -8.95)], 380, 430, 'trees, cars and the canopy in the street'),
    ([(-60, -60), (-29.95, -60), (-29.95, 60), (-60, 60)], 380, 430, 'the glass hall next door'),
    ([(30.45, -60), (60, -60), (60, 60), (30.45, 60)], 380, 430, 'trees and stairs in the south'),
    ([(-60, -60), (60, -60), (60, -7.0), (-60, -7.0)], 380, 404.5, 'trees and lamps in front of the walls'),
    ([(-8, -4), (8, -4), (8, 2.6), (-8, 2.6)], 416.25, 430, 'aerials'),
    ([(-9, -2), (-5, -2), (-5, 4), (-9, 4)], 411.7, 414, 'a hatch on the roof'),
]


def build(b):
    walls(b)
    front(b)
    trims(b)
    cornice(b)
    mansards(b)
    dormers(b)
    pavilion(b)
    clock_front(b)
    clock_back(b)


def fr(b, w, d):
    return (w, d) if b.lod == 0 else None


def great(b, u, w=3.2, crown=399.95):
    return O(
        u,
        LED,
        w,
        crown - LED,
        'arch',
        depth=0.5,
        bars=(3, 6) if b.lod == 0 else None,
        frame=fr(b, 0.45, 0.1),
        frame_mat=S,
    )


def attic(b, u, n=2, w=0.85, gap=0.55):
    return (
        [
            O(u + (i - (n - 1) / 2) * (w + gap), 401.95, w, 1.5, depth=0.22, bars=(2, 2) if b.lod == 0 else None)
            for i in range(n)
        ]
        if b.lod < 2
        else []
    )


def low(b, u, z=388.25, top=391.35, w=3.2, foot=False):
    return O(u, z, w, top - z, depth=0.45, bars=(4, 2) if b.lod == 0 else None, foot=foot)


def panel(b, x, y, w=3.2):
    """The dark band between the two storeys of a great window."""
    if b.lod < 2:
        b.box(x - w / 2 - 0.05, y + 0.24, 395.75, x + w / 2 + 0.05, y + 0.52, 396.6, 'wood-dark', bottom=True)


def walls(b):
    with b.part('front-walls'):
        for s in (-1, 1):
            xs = sorted(C + s * v for v in BAYS)
            x0, x1 = sorted((C + s * X, C + s * RW))
            a, c = (x0, F), (x1, F)
            b.wall(a, c, G, LED, 'granite', [low(b, x - x0) for x in xs])
            b.wall(a, c, LED, TOP, W, [great(b, x - x0) for x in xs] + [o for x in xs for o in attic(b, x - x0)])
            for x in xs:
                panel(b, x, F)
            e = C + s * RW
            p, q = ((e, F), (e, RF)) if s < 0 else ((e, RF), (e, F))
            b.wall(p, q, G, LED, 'granite')
            b.wall(p, q, LED, TOP, W)
    with b.part('back-wall'):
        a, c = (C + X, K), (C - X, K)
        xs = [C + s * v for v in BAYS for s in (-1, 1)] + [C]
        u = lambda x: C + X - x
        b.wall(
            a,
            c,
            G,
            TOP,
            W,
            [
                O(
                    u(x),
                    395.9,
                    2.6,
                    3.6,
                    depth=0.35,
                    bars=(4, 3) if b.lod == 0 else None,
                    frame=fr(b, 0.3, 0.06),
                    frame_mat=S,
                    foot=True,
                )
                for x in xs + [C - 4.2, C + 4.2]
            ]
            + [o for x in xs for o in attic(b, u(x))]
            + [o for x in (C - 4.2, C + 4.2) for o in attic(b, u(x), 1)],
        )
    with b.part('ends'):
        l = K - F
        b.wall((C - X, K), (C - X, F), G, LED, 'granite')
        b.wall((C - X, K), (C - X, F), LED, TOP, W, [o for v in (3.6, l - 3.6) for o in attic(b, v)])
        b.wall((C + X, F), (C + X, K), G, LED, 'granite', [low(b, 3.6)])
        b.wall((C + X, F), (C + X, K), LED, TOP, W, [great(b, 3.6)] + [o for v in (3.6, l - 3.6) for o in attic(b, v)])
        b.lod < 2 and b.box(C + X - 0.52, F + 1.95, 395.75, C + X - 0.24, F + 5.25, 396.6, 'wood-dark', bottom=True)


def front(b):
    with b.part('risalit'):
        a, c = (C - RW, RF), (C + RW, RF)
        b.wall(a, c, G, LED, 'granite', [low(b, RW, 387.1, 391.4, 3.5, True)])
        b.wall(a, c, LED, TOP, W, [great(b, RW, 3.6, 400.3)] + attic(b, RW, 3, 0.95, 0.45))
        panel(b, C, RF, 3.6)
        if b.lod == 2:
            return
        for s in (-1, 1):
            for v in (3.35, 5.0):
                b.pilaster(a, c, RW + s * v, 1.15, LED, STR - 0.25, 0.22, S)
            b.block(a, c, RW + s * 4.18 - 0.95, RW + s * 4.18 + 0.95, 402.0, 404.1, 0.18, S)  # where the cartouches are
        if b.lod == 0:
            for s in (-1, 1):  # columns under the arch
                x = C + s * 2.2
                b.lathe(x, RF - 0.1, [(0.3, LED), (0.3, 393.15), (0.23, 393.3), (0.2, 397.4), (0.3, 397.65)], S, 12)
                b.box(x - 0.36, RF - 0.45, 397.65, x + 0.36, RF + 0.05, 398.2, S, bottom=True)
            P, _ = b.on_wall(a, c)
            b.hull(
                [
                    P(RW + u, z, o)
                    for u, z in ((-0.2, 400.15), (0.2, 400.15), (-0.38, 401.35), (0.38, 401.35))
                    for o in (-0.05, 0.4)
                ],
                S,
            )
            b.block(a, c, RW - 2.6, RW + 2.6, 403.75, 404.35, 0.05, S)  # the station's name


def around(b, d=0.0):
    """The walls' outline from the back left corner round by the front, outside on the right."""
    return [(C - X, K), (C - X, F), (C - RW, F), (C - RW, RF), (C + RW, RF), (C + RW, F), (C + X, F), (C + X, K)]


def trims(b):
    with b.part('string-courses'):
        p = around(b)
        if b.lod < 2:
            rim(b, p, [(-0.05, 392.45), (0.22, 392.6), (0.22, 392.85), (-0.05, 392.95)], S, True)
            rim(b, p, [(-0.05, STR - 0.3), (0.2, STR - 0.15), (0.2, STR), (-0.05, STR + 0.05)], S, True)
        if b.lod:
            return
        for s in (-1, 1):  # imposts, piers, keystones
            x0, x1 = sorted((C + s * X, C + s * RW))
            a, c = (x0, F), (x1, F)
            e = [RW] + [q for v in BAYS for q in (v - 2.05, v + 2.05)] + [X]
            for v0, v1 in zip(e[::2], e[1::2]):
                u0, u1 = sorted((C + s * v0 - x0, C + s * v1 - x0))
                b.block(
                    a,
                    c,
                    u0 + (0.02 if v0 == RW and s > 0 else 0),
                    u1 - (0.02 if v0 == RW and s < 0 else 0),
                    398.0,
                    398.3,
                    0.16,
                    S,
                )
                m = (u0 + u1) / 2
                w = min(1.1, u1 - u0 - 0.5)
                for q in (m,) if u1 - u0 < 3 else (m - 1.4, m + 1.4):
                    b.pilaster(a, c, q, w, LED, STR - 0.25, 0.14, S)
            P, _ = b.on_wall(a, c)
            for v in BAYS:
                u = C + s * v - x0
                b.hull(
                    [
                        P(u + t, z, o)
                        for t, z in ((-0.18, 399.8), (0.18, 399.8), (-0.32, 400.85), (0.32, 400.85))
                        for o in (-0.05, 0.3)
                    ],
                    S,
                )


def cornice(b):
    with b.part('cornice'):
        p = around(b)
        rim(
            b,
            p,
            b.pick(
                [
                    (-0.05, 404.4),
                    (0.18, 404.5),
                    (0.25, 404.8),
                    (0.9, 404.95),
                    (1.12, 405.05),
                    (1.25, 405.3),
                    (0.3, 405.62),
                    (-0.35, 405.68),
                ],
                [(-0.05, 404.4), (0.25, 404.8), (1.25, 405.05), (1.25, 405.3), (-0.35, 405.68)],
                [(-0.05, 404.6), (1.25, 405.2), (-0.35, 405.68)],
            ),
            S,
            True,
        )
    if b.lod:
        return
    with b.part('modillions'):
        for a, c, n in (
            ((C - X, F), (C - RW - 1.0, F), 24),
            ((C + RW + 1.0, F), (C + X, F), 24),
            ((C - RW, RF), (C + RW, RF), 15),
        ):
            l = math.dist(a, c)
            for i in range(n):
                u = l * (i + 0.5) / n
                b.block(a, c, u - 0.15, u + 0.15, 404.62, 404.97, 0.85, S)


M0, M1 = 405.62, 410.35  # foot and head of the steep roof


def mansards(b):
    x0, x1 = C - X + 0.15, C + X - 0.15
    r = lambda d, z: (x0 + d, F + 0.12 + d, x1 - d, K - 0.05 - d, z)
    with b.part('mansard'):
        hip(
            b,
            [r(0, M0), r(0.32, 406.1), r(1.1, 407.45), r(1.75, 408.55), r(2.65, M1)]
            if b.lod == 0
            else [r(0, M0), r(0.32, 406.1), r(2.65, M1)]
            if b.lod == 1
            else [r(0.1, M0), r(2.65, M1)],
            R,
            25,
        )
    e = r(2.65, 0)
    with b.part('upper-roof'):
        q = lambda d, z: (e[0] - d, e[1] - d, e[2] + d, e[3] + d, z)
        hip(
            b,
            [q(-0.1, M1 - 0.05), q(0.16, M1 + 0.02), q(0.2, 410.75), q(-0.05, 410.95)]
            if b.lod == 0
            else [q(0, M1 - 0.05), q(0.15, 410.7), q(-0.05, 410.95)],
            Z,
        )
        hip(b, [q(-0.02, 410.94), (C - 21.9, -0.06, C + 21.9, 0.06, 411.87)], R)


def eye(b, x, y, face, drop=0.0):
    """A dormer: a wide window under a zinc lid that narrows towards the roof."""
    with b.at(x, y, 0, turn=180 - face):
        w, z0, z1 = 1.55, 405.95, 407.55 - drop
        if b.lod == 2:
            b.hull(
                [(s * 1.8, 0, z) for s in (-1, 1) for z in (z0, z1 + 0.15)]
                + [(s * 1.5, 1.75, z1 + 0.8) for s in (-1, 1)],
                Z,
            )
            return
        b.wall((-w, 0), (w, 0), z0, z1, W, [O(w, 406.35, 2.5, 0.95, depth=0.12, bars=(3, 1) if b.lod == 0 else None)])
        for s in (-1, 1):
            p = [(s * w, 0, z0), (s * w, 1.6, z0 + 2.0), (s * w, 1.6, z1), (s * w, 0, z1)]
            b.face(p if s > 0 else p[::-1], W)
        b.hull(
            [(s * 2.05, -0.32, z) for s in (-1, 1) for z in (z1, z1 + 0.18)]
            + [(s * 1.25, 1.75, z) for s in (-1, 1) for z in (z1, z1 + 0.82)],
            Z,
        )


def dormers(b):
    with b.part('dormers'):
        for s in (-1, 1):
            for v in BAYS:
                eye(b, C + s * v, F + 0.3, 180)
                eye(b, C + s * v, K - 0.2, 0, 0.2)
            eye(b, C + s * (X - 0.35), 0.03, 90 * s)


def pavilion(b):
    with b.part('pavilion-roof'):
        t = (C - 4.2, -5.5, C + 4.2, 4.8)
        r = lambda d, z: (t[0] - d, t[1] - d * 0.55, t[2] + d, t[3] + d * 0.55, z)
        hip(
            b,
            [r(2.2, 405.7), r(2.0, 407.0), r(1.35, 409.0), r(0.5, 411.4), r(0.05, 412.9)]
            if b.lod == 0
            else [r(2.2, 405.7), r(2.0, 407.0), r(0.05, 412.9)],
            R,
            25,
        )
        hip(b, [r(0.05, 412.85), r(0.12, 413.02), r(-0.1, 413.12), (C - 3.3, -5.0, C + 3.3, 1.0, 413.62)], Z)
    with b.part('platform'):
        q = (C - 3.45, -5.15, C + 3.45, 0.3)
        b.box(*q[:2], 413.1, *q[2:], 415.2, R, top=False)
        hip(
            b,
            [
                (q[0] - 0.02, q[1] - 0.02, q[2] + 0.02, q[3] + 0.02, 415.15),
                (q[0] - 0.12, q[1] - 0.12, q[2] + 0.12, q[3] + 0.12, 415.2),
                (q[0] - 0.12, q[1] - 0.12, q[2] + 0.12, q[3] + 0.12, 415.45),
                (C - 0.25, -2.55, C + 0.25, -2.3, 416.12),
            ],
            Z,
        )


def lid(b, y0, y1, r, z, h, mat, n):
    """A round pediment from y0 (front) to y1: a barrel of zinc with a face of stone."""
    p = [(C + u, v) for u, v in arc(r, z, n, 0, h)]
    b.rings([[(u, y, v) for u, v in p] for y in ((y1, y0))], Z, 40, closed=False)
    b.face([(u, y0, v) for u, v in p], mat)
    b.face([(u, y1, v) for u, v in p][::-1], mat)


def clock_front(b):
    y = -8.0
    a, c = (C - 8, y), (C + 8, y)
    n = b.pick(20, 10, 6)
    with b.part('front-gable'):
        b.box(C - 6.45, -7.85, 405.35, C + 6.45, -5.4, 407.25, Z)
        for s in (-1, 1):  # the broken gable
            p = [(8 + s * u, z) for u, z in ((2.4, 405.35), (6.75, 405.35), (6.75, 405.5), (2.4, 407.65))]
            slab(b, a, c, p, -0.2, 0.1, W)
            p = [(8 + s * u, z) for u, z in ((2.4, 407.45), (6.95, 405.12), (7.05, 405.42), (2.4, 407.95))]
            slab(b, a, c, p, -0.35, 0.8, S)
    with b.part('front-clock'):
        b.box(C - 3.25, y, 405.35, C + 3.25, -5.0, 411.1, W, top=False)
        hh = (C - 3.25, y, C + 3.25, -5.1)
        r = lambda d, z: (hh[0] - d, hh[1] - d * 1.35, hh[2] + d, hh[3], z)
        hip(
            b,
            [r(-0.02, 410.45), r(0.15, 410.55), r(0.2, 410.9), r(0.62, 411.2), r(0.62, 411.5)]
            if b.lod == 0
            else [r(-0.02, 410.5), r(0.62, 411.2), r(0.62, 411.5)],
            S,
        )
        lid(b, -8.9, -5.2, 2.68, 411.45, 1.95, S, n)
        if b.lod == 0:
            P, _ = b.on_wall(a, c)
            o = arc(2.68, 411.5, n, 8, 1.92)
            i = arc(2.2, 411.72, n, 8, 1.35)
            slab(b, a, c, o + i[::-1], 0.85, 1.05, S)
            for s in (-1, 1):
                b.pilaster(a, c, 8 + s * 2.75, 0.85, 405.6, 410.5, 0.35, S)
        if b.lod < 2:
            m = 28 if b.lod == 0 else 14
            b.rings(
                [
                    [
                        (C + q * math.cos(math.tau * i / m), yy, 408.35 + q * math.sin(math.tau * i / m))
                        for i in range(m)
                    ]
                    for q, yy in ((1.72, y + 0.02), (1.72, y - 0.3), (1.35, y - 0.38), (1.22, y - 0.12))
                ],
                S,
                40,
            )
        dial(b, a, c, 8, 408.35, 1.18, 0.16, 0.05)


def clock_back(b):
    y = 7.3
    a, c = (C + 8, y), (C - 8, y)
    n = b.pick(16, 8, 4)
    with b.part('back-gable'):
        b.box(C - 6.45, 5.7, 405.55, C + 6.45, 7.15, 407.04, W)
        b.box(C - 6.55, 5.95, 407.0, C + 6.55, 7.22, 407.18, S, bottom=True)
        b.box(C - 2.1, 5.0, 405.4, C + 2.1, y, 408.45, W, top=False)
        b.box(C - 2.7, 5.0, 408.45, C + 2.7, 7.7, 408.75, S, bottom=True)
        lid2 = [(C + u, v) for u, v in arc(1.5, 408.72, n, 0, 1.25)]
        b.rings([[(u, yy, v) for u, v in lid2] for yy in (4.9, 7.6)][::-1], Z, 40, closed=False)
        b.face([(u, 7.6, v) for u, v in lid2][::-1], S)
        dial(b, a, c, 8, 407.3, 0.85, 0.2, 0.05)
