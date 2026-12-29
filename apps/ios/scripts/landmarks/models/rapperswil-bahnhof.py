"""Bahnhof Rapperswil (1895, Karl August Hiller): a high middle with scrolled gables to the town and to the tracks, the round stair tower with its bell-shaped helm and lantern beside it,
two low wings with stepped gablets and a gabled block at each end.

Measured: swissSURFACE3D (roofs, eaves, every gable's steps, the helm), swissBUILDINGS3D 3.0 (outline), SWISSIMAGE.
After photos on Wikimedia Commons ("Rapperswil - Bahnhof IMG 1311", "1313", "1436", "2933", "8973", "8976", Roland Zumbühl; "SBB Historic - F 122 00822 001" and "007"; CC BY-SA): openings, clock, scrolls, dormers.
Own frame: x along the house towards the west, front to the square at -y, tracks at +y. Heights: square 408.7, platform 409.1, eaves of the wings 414.1 and of the middle 418.1.
Not known: the ground floor under the platform roof. Left out: the platform roof, weather vanes, the little roof terraces beside the middle."""

import math
from kit.build import Opening as O
from kit.station import slab, dial, rim, sbb

W, S, T, Z, G = 'molasse', 'limestone', 'tile-brown', 'zinc', 408.3
F, K = -8.3, 6.95  # front and back of the middle, 11.4 m wide
FW, KW = -6.35, 6.7  # of the wings
M, H, C = 5.7, 3.6, 26.55  # half the middle, half an end block, its middle
TX, TY, TR = 5.48, -8.17, 1.95  # the tower
IGNORE = [
    ([(-90, -90), (90, -90), (90, -7.0), (-90, -7.0)], 390, 411.6, 'the square, people, cars, shelters'),
    ([(-90, 7.0), (90, 7.0), (90, 90), (-90, 90)], 390, 414.0, 'the platforms and their roofs'),
    ([(-90, -90), (-30.75, -90), (-30.75, 90), (-90, 90)], 390, 430, 'the hall beside it'),
    ([(30.7, -90), (90, -90), (90, 90), (30.7, 90)], 390, 430, 'the terrace in the west'),
    ([(6.0, -3.5), (8.8, -3.5), (8.8, 2.6), (6.0, 2.6)], 417.7, 419.6, 'railing and plants of a little roof terrace'),
    (
        [(-8.9, -3.5), (-6.0, -3.5), (-6.0, 2.6), (-8.9, 2.6)],
        417.7,
        419.6,
        'railing and plants of a little roof terrace',
    ),
]


def build(b):
    middle(b)
    tower(b)
    wings(b)
    ends(b)
    annexe(b)


def fr(b, w=0.16, d=0.06):
    return (w, d) if b.lod == 0 else None


def bars(b, n, m):
    return (n, m) if b.lod == 0 else None


def both(half, m):
    """A gable's top from its half (out from the middle, z), right to left."""
    r = [(m + t, z) for t, z in half]
    l = [(m - t, z) for t, z in half][::-1]
    return r + l


def ext(b, along, poly, t0, t1, mat):
    """A section (p, z) drawn out along x or y."""
    A = sum(p * w - q * z for (p, z), (q, w) in zip(poly, poly[1:] + poly[:1]))
    poly = poly if (A > 0) == (along == 'x') else poly[::-1]
    b.rings([[(t, p, z) if along == 'x' else (p, t, z) for p, z in poly] for t in (t0, t1)], mat, 0, cap0=mat, cap1=mat)


def gabled(b, a, c, z0, z1, top, ops, thick, mat=W):
    """A wall with a gable that stands free above the roof behind it."""
    b.wall(a, c, z0, z1, mat, ops, gable=top)
    back(b, a, c, [(top[0][0], z1 - 0.6), *top, (top[-1][0], z1 - 0.6)], thick, mat)


def back(b, a, c, line, thick, mat=W):
    """The top and the back of a gable that stands free."""
    P, _ = b.on_wall(a, c)
    b.face([P(u, z, -thick) for u, z in line][::-1], mat)
    for (u, z), (v, w) in zip(line, line[1:]):
        b.add([P(u, z, 0), P(u, z, -thick), P(v, w, -thick), P(v, w, 0)], [(0, 1, 2), (0, 2, 3)], mat)


def cap(b, a, c, u0, u1, z0, z1, out, thick):
    slab(b, a, c, [(u0, z0), (u1, z0), (u1, z1), (u0, z1)], -thick - 0.05, out, S)


def balls(b, a, c, us, z, r=0.2):
    if b.lod:
        return
    P, _ = b.on_wall(a, c)
    for u in us:
        x, y, _ = P(u, 0, -0.2)
        b.lathe(
            x,
            y,
            [
                (0.09, z - 0.05),
                (0.07, z + 0.1),
                (r, z + 0.12 + r),
                (r * 0.7, z + 0.12 + r * 1.7),
                (0.0, z + 0.12 + r * 2),
            ],
            S,
            8,
            60,
        )


# -- the middle


def middle(b):
    top = b.pick(
        [
            (M, 419.75),
            (M - 0.12, 420.05),
            (M - 0.55, 420.1),
            (M - 0.8, 419.75),
            (M - 0.95, 419.45),
            (2.5, 421.7),
            (2.5, 422.75),
            (1.62, 422.75),
            (1.55, 422.5),
            (0.95, 423.05),
            (0.6, 423.8),
            (0.5, 424.1),
            (0.5, 424.9),
            (0.3, 425.2),
        ],
        [
            (M, 420.0),
            (M - 0.7, 420.0),
            (M - 0.85, 419.45),
            (2.5, 421.7),
            (2.5, 422.75),
            (1.6, 422.75),
            (0.5, 424.0),
            (0.5, 425.1),
        ],
        [(M, 419.6), (0.5, 424.1), (0.4, 425.1)],
    )
    tw = lambda u, z, w, h, k: O(M + u, z, w, h, 'arch', depth=0.22, bars=bars(b, 2, 2), frame=fr(b), frame_mat=S)
    with b.part('middle'):
        a, c = (-M, F), (M, F)
        upper = lambda s: (
            [O(M, 414.45, 3.2, 2.3, depth=0.3, bars=bars(b, 3, (0.7,)), bar_mat=S, frame=fr(b, 0.2), frame_mat=S)]
            + [
                O(M + e * 3.45, 414.45, 1.05, 2.3, depth=0.3, bars=bars(b, 2, (0.7,)), frame=fr(b), frame_mat=S)
                for e in s
            ]
            + [tw(e * 0.62, 418.45, 0.95, 1.75, 1) for e in (-1, 1)]
            + [O(M + e * 3.4, 418.45, 0.6, 1.2, depth=0.2, frame=fr(b, 0.12), frame_mat=S) for e in s]
        )
        gabled(
            b,
            a,
            c,
            G,
            418.3,
            both(top, M),
            [
                O(
                    M + e * 1.95,
                    409.2,
                    2.3,
                    3.7,
                    'arch',
                    depth=0.6,
                    bars=bars(b, 3, (0.35, 0.68)),
                    frame=fr(b, 0.28, 0.08),
                    frame_mat=S,
                    foot=True,
                )
                for e in (-1, 1)
            ]
            + upper((-1,)),
            0.42,
        )
        a, c = (M, K), (-M, K)
        gabled(
            b,
            a,
            c,
            G,
            418.3,
            both(top, M),
            [
                O(M + e * 2.6, 409.1, 1.9, 3.3, 'arch', depth=0.4, frame=fr(b), frame_mat=S, foot=True)
                for e in (-1, 0, 1)
            ]
            + upper((-1, 1))
            + [O(M, 421.0, 0.55, 0.75, 'round', depth=0.2, frame=fr(b, 0.12), frame_mat=S)],
            0.42,
        )
        b.wall((M, F), (M, K), G, 418.3, W)
        b.wall((-M, K), (-M, F), G, 418.3, W)
    with b.part('middle-roof'):
        i, j = F + 0.38, K - 0.38
        if b.lod == 2:
            ext(b, 'y', [(-M - 0.42, 417.95), (M + 0.42, 417.95), (0, 423.76)], i, j, T)
            return
        ext(b, 'y', [(-M, 418.0), (M, 418.0), (M, 418.3), (0, 423.76), (-M, 418.3)], i, j, T)
        for s in (-1, 1):
            for y0, y1 in ((i, -2.45), (1.0, j)):
                ext(
                    b,
                    'y',
                    [
                        (s * (M - 0.2), 418.46),
                        (s * (M + 0.42), 418.05),
                        (s * (M + 0.42), 417.87),
                        (s * (M - 0.2), 417.87),
                    ],
                    y0,
                    y1,
                    T,
                )
        if b.lod < 2:
            b.box(-1.3, 0.5, 422.0, 0.85, 2.1, 424.32, Z)
            b.box(-2.1, -2.15, 421.0, -1.0, -1.4, 424.32, W)
    if b.lod == 2:
        return
    with b.part('middle-dormers'):  # bell-shaped, on both long sides
        m = -0.72
        q = b.pick(
            [
                (1.6, 418.9),
                (1.45, 419.4),
                (1.15, 420.1),
                (0.85, 420.9),
                (0.62, 421.7),
                (0.5, 422.4),
                (0.62, 422.45),
                (0.62, 422.72),
            ],
            [(1.6, 418.9), (1.15, 420.1), (0.55, 422.0), (0.55, 422.7)],
        )
        for s in (-1, 1):
            x = s * (M + 0.02)
            a, c = ((x, m - 1.6), (x, m + 1.6)) if s > 0 else ((x, m + 1.6), (x, m - 1.6))
            gabled(
                b,
                a,
                c,
                417.3,
                418.7,
                both(q, 1.6),
                [O(1.6, 417.75, 1.1, 2.45, 'arch', depth=0.2, bars=bars(b, 2, 2), frame=fr(b), frame_mat=S)],
                0.32,
            )
            ext(
                b,
                'x',
                [(m - 1.3, 419.3), (m + 1.3, 419.3), (m + 0.95, 420.45), (m, 421.92), (m - 0.95, 420.45)],
                *sorted((s * 1.9, s * (M - 0.25))),
                T,
            )
    with b.part('middle-trim'):
        for y, s in ((F, 1), (K, -1)):
            a, c = ((-M, y), (M, y)) if s > 0 else ((M, y), (-M, y))
            l = 2 * M
            r = l - 2.0 if s > 0 else l + 0.12
            for z0, z1, o in ((418.08, 418.34, 0.26), (414.0, 414.2, 0.14)):
                slab(b, a, c, [(-0.12, z0), (r, z0), (r, z1), (-0.12, z1)], -0.3, o, S)
            for e in (-1, 1):
                b.block(a, c, M + e * 2.05 - 0.2, M + e * 2.05 + 0.2, 418.34, 422.45, 0.12, S)
                cap(b, a, c, M + e * 2.05 - 0.5, M + e * 2.05 + 0.5, 422.55, 422.8, 0.14, 0.42)
            if b.lod == 0:
                cap(b, a, c, M - 0.62, M + 0.62, 424.74, 424.92, 0.12, 0.42)
                b.block(a, c, 0.0, 0.62, 408.4, 418.08, 0.1, S)
                balls(b, a, c, (0.35, l - 0.35), 420.05)
                balls(b, a, c, (M,), 425.15, 0.24)
                if s < 0:
                    b.block(a, c, l - 0.62, l, 408.4, 418.08, 0.1, S)
                P, _ = b.on_wall(a, c)
                b.hull(
                    [P(M + u, z, d) for u, z in ((-0.62, 422.1), (0.62, 422.1), (0, 422.6)) for d in (-0.02, 0.2)], S
                )
            if s > 0:
                dial(b, a, c, M, 421.4, 0.42, 0.14, 0.05)
        a, c = (-M, F), (M, F)
        for i in range(3):
            b.box(-4.0 + 0.3 * i, F - 1.3 + 0.35 * i, 408.4, 3.55 - 0.02 * i, F + 0.05, 408.87 + 0.165 * i, 'granite')
        for e in (-1, 1):
            u = M + e * 1.95
            b.block(a, c, u - 1.2, u + 1.2, 411.86, 411.98, 0.9, 'steel')
            sbb(b, a, c, u - 1.05, 412.03, 0.2, 0.86, 2.6, back=0.76)


# -- the stair tower


def octo(r, z):
    k = r / math.cos(math.pi / 8)
    return [
        (TX + k * math.cos(math.pi / 8 + math.pi / 4 * i), TY + k * math.sin(math.pi / 8 + math.pi / 4 * i), z)
        for i in range(8)
    ]


def tower(b):
    with b.part('tower'):
        u = lambda deg: math.radians(deg - 180) * TR
        ops = [
            O(u(270), 408.75, 1.25, 2.5, depth=0.3, glass='wood-dark', frame=fr(b, 0.2, 0.1), frame_mat=S, foot=True),
            O(u(270), 412.65, 1.1, 1.85, depth=0.25, bars=bars(b, 2, (0.65,)), frame=fr(b, 0.2, 0.1), frame_mat=S),
            O(u(270), 416.4, 0.95, 0.95, 'round', depth=0.2, frame=fr(b), frame_mat=S),
            O(u(330), 413.6, 0.95, 1.7, 'arch', depth=0.22, bars=bars(b, 2, 2), frame=fr(b), frame_mat=S),
        ]
        if b.lod == 2:
            b.rings([octo(TR, G), octo(TR, 421.6), octo(2.61, 421.74)], W)
            b.rings([octo(*p) for p in ((2.61, 421.74), (1.15, 423.2), (0.6, 425.1), (0.65, 426.7), (0.004, 430.0))], T)
            return
        b.bow(TX, TY, TR, 180, 450, G, 418.0, W, ops, step=0.6)
        if b.lod < 2:
            ring = lambda q, m=S: b.lathe(TX, TY, q, m, b.pick(28, 12), 30)
            for z in (412.05, 414.1):
                ring([(TR - 0.05, z - 0.06), (TR + 0.1, z), (TR + 0.1, z + 0.14), (TR - 0.05, z + 0.2)])
            if b.lod == 0:
                P = b.on_bow(TX, TY, TR, 180, 450)[0]
                v = u(270)
                for z in (411.45, 414.72):
                    b.hull(
                        [
                            P(v + t, w, d)
                            for t, w in ((-0.95, z), (0.95, z), (-0.95, z + 0.12), (0.95, z + 0.12), (0, z + 0.62))
                            for d in (-0.25, 0.24)
                        ],
                        S,
                    )
        b.rings(
            [
                octo(TR - 0.06, 417.75),
                octo(TR + 0.06, 417.95),
                octo(TR + 0.36, 418.2),
                octo(TR + 0.36, 418.36),
                octo(TR + 0.02, 418.56),
            ],
            S,
        )
        P = octo(TR, 0)
        for i in range(8):
            a, c = P[i][:2], P[(i + 1) % 8][:2]
            l = math.dist(a, c)
            b.wall(
                a,
                c,
                418.4,
                421.6,
                W,
                [O(l / 2, 418.95, 0.9, 2.0, depth=0.22, bars=bars(b, 2, (0.62,)), frame=fr(b, 0.14), frame_mat=S)]
                if i in (4, 5, 6, 7)
                else [],
            )
        b.rings(
            [
                octo(TR - 0.04, 421.1),
                octo(TR + 0.1, 421.2),
                octo(TR + 0.2, 421.6),
                octo(TR + 0.62, 421.68),
                octo(TR + 0.66, 421.76),
            ],
            S,
        )
    with b.part('helm'):
        q = b.pick(
            [
                (2.61, 421.76),
                (2.2, 422.02),
                (1.8, 422.36),
                (1.45, 422.74),
                (1.15, 423.2),
                (0.92, 423.75),
                (0.76, 424.4),
                (0.66, 425.05),
            ],
            [(2.61, 421.76), (1.8, 422.36), (1.15, 423.2), (0.66, 425.05)],
        )
        b.rings([octo(*p) for p in q], T)
        q = b.pick(
            [
                (0.66, 425.05),
                (0.7, 425.12),
                (0.7, 425.22),
                (0.5, 425.3),
                (0.5, 426.35),
                (0.56, 426.45),
                (0.8, 426.62),
                (0.74, 426.72),
                (0.42, 426.95),
                (0.46, 427.2),
                (0.44, 427.45),
                (0.28, 427.75),
                (0.13, 428.1),
                (0.08, 428.5),
                (0.17, 428.66),
                (0.17, 428.78),
                (0.06, 428.95),
                (0.12, 429.15),
                (0.04, 429.35),
                (0.0, 430.3),
            ],
            [
                (0.66, 425.05),
                (0.5, 425.3),
                (0.5, 426.4),
                (0.8, 426.62),
                (0.42, 426.95),
                (0.44, 427.45),
                (0.1, 428.2),
                (0.0, 430.3),
            ],
        )
        b.rings([octo(*p) for p in q[:-1]] + [octo(0.004, q[-1][1])], Z)
        if b.lod == 0:
            P = octo(0.5, 0)
            for i in range(8):
                b.block(P[i][:2], P[(i + 1) % 8][:2], 0.11, 0.3, 425.42, 426.22, 0.015, 'dark')


# -- the wings: low, with a stepped gablet on each side and two little dormers to the tracks

STEPS = [(1.6, 415.85), (1.15, 415.85), (1.15, 416.65), (0.7, 416.65), (0.7, 417.4), (0.3, 417.4), (0.3, 417.8)]
SIDE = [(2.28, 415.78), (1.72, 415.78), (1.72, 416.6), (1.15, 416.6), (1.15, 417.42), (0.55, 417.42), (0.55, 418.2)]


def wings(b):
    for s in (-1, 1):
        n = 'west' if s > 0 else 'east'
        x0, x1 = (M - 0.1, C - H + 0.1) if s > 0 else (H - C - 0.1, 0.1 - M)
        g = s * 14.25
        dz = 0.0 if s > 0 else -0.1
        us = (8.75, 10.15, 11.55, 17.9, 19.4, 20.9) if s > 0 else (-20.9, -19.4, -17.9, -10.3, -8.65, -7.0)
        with b.part(n + '-wing'):
            one = lambda u: O(
                u, 410.1, 1.05, 2.45, 'arch', depth=0.28, bars=bars(b, 2, (0.35, 0.68)), frame=fr(b, 0.18), frame_mat=S
            )
            b.wall((x0, FW), (x1, FW), G, 414.0, W, [one(x - x0) for x in us])
            b.wall((x1, KW), (x0, KW), G, 414.0, W, [one(x1 - x) for x in us if not (s < 0 and x > -14)])
            e = [
                O(1.6, 409.2, 1.15, 2.3, depth=0.25, glass='wood-dark', frame=fr(b), frame_mat=S, foot=True),
                O(1.6, 413.75, 1.0, 1.95, 'arch', depth=0.2, glass='wood-dark', frame=fr(b), frame_mat=S),
            ]
            top = STEPS if b.lod < 2 else [(1.6, 415.2), (0, 417.7)]
            gabled(
                b,
                (g - 1.6, FW - 0.33),
                (g + 1.6, FW - 0.33),
                G,
                415.0,
                both(top, 1.6)[: None if b.lod < 2 else -1],
                e,
                0.4,
            )
            for x, t in ((g - 1.6, -1), (g + 1.6, 1)):
                p, q = (x, FW - 0.33), (x, FW + 0.1)
                b.wall(*((q, p) if t < 0 else (p, q)), G, 415.0, W)
            a, c = (g + 1.6, KW + 0.04), (g - 1.6, KW + 0.04)
            gabled(
                b,
                a,
                c,
                412.6,
                415.0,
                both(top, 1.6)[: None if b.lod < 2 else -1],
                [
                    O(1.6 + k * 0.45, 414.75, 0.6, 1.35, 'arch', depth=0.2, frame=fr(b, 0.1), frame_mat=S)
                    for k in (-1, 1)
                ],
                0.4,
            )
            if b.lod == 0:
                for y0, y1 in ((FW, -1), (KW, 1)):
                    for p, q in ((x0, g - 1.6), (g + 1.6, x1)) if y1 < 0 else ((x0, x1),):
                        a, c = ((p, FW), (q, FW)) if y1 < 0 else ((q, KW), (p, KW))
                        b.block(a, c, 0, q - p, 409.72, 409.86, 0.1, S)
                        b.block(a, c, 0, q - p, 413.55, 413.98, 0.12, S)
                for a, c in (
                    ((g - 1.6, FW - 0.33), (g + 1.6, FW - 0.33)),
                    ((g + 1.6, KW + 0.04), (g - 1.6, KW + 0.04)),
                ):
                    for t, z in ((1.375, 415.85), (0.925, 416.65), (0.5, 417.4)):
                        for k in (-1, 1):
                            slab(
                                b,
                                a,
                                c,
                                [
                                    (1.6 + k * t - 0.29, z),
                                    (1.6 + k * t + 0.29, z),
                                    (1.6 + k * t + 0.29, z + 0.1),
                                    (1.6 + k * t - 0.29, z + 0.1),
                                ],
                                -0.45,
                                0.07,
                                S,
                            )
        with b.part(n + '-wing-roof'):
            z = 417.36 + dz
            if b.lod == 2:
                ext(
                    b,
                    'x',
                    [(FW - 0.3, 414.0), (KW + 0.3, 414.0), (3.66, z), (0, z + 0.2), (-3.62, z)],
                    *sorted((s * (M - 0.05), s * (C - 0.2))),
                    T,
                )
                continue
            p, q = sorted((s * (M - 0.05), s * (C - 0.2)))
            ext(b, 'x', [(FW, 413.9), (KW, 413.9), (KW, 414.52), (3.66, z), (-3.62, z), (FW, 414.45)], p, q, T)
            for u, v in (
                ((p, g - 1.6), (g + 1.6, s * (C - H) if s > 0 else -(M - 0.05)))
                if s > 0
                else ((-(C - H), g - 1.6), (g + 1.6, q))
            ):
                ext(b, 'x', [(FW + 0.2, 414.64), (FW + 0.2, 413.95), (FW - 0.3, 413.95), (FW - 0.3, 414.13)], u, v, T)
            u, v = (M, C - H) if s > 0 else (H - C, -M)
            ext(b, 'x', [(KW - 0.2, 414.7), (KW - 0.2, 413.98), (KW + 0.3, 413.98), (KW + 0.3, 414.16)], u, v, T)
            ext(b, 'x', [(-3.7, z - 0.1), (3.74, z - 0.1), (3.74, z + 0.03), (0, z + 0.22), (-3.7, z + 0.03)], p, q, Z)
            if b.lod < 2:
                for y0, y1 in ((FW - 0.2, -3.5), (3.5, KW - 0.2)):
                    ext(
                        b,
                        'y',
                        [(g - 1.5, 414.6), (g + 1.5, 414.6), (g + 1.5, 415.35), (g, 417.12), (g - 1.5, 415.35)],
                        y0,
                        y1,
                        T,
                    )
                for x in (9.4, 19.55):
                    b.dormer(s * x, 5.95, 0, 414.95, 1.5, 1.3, 2.2, W, T, pitch=48, over=0.14, bars=bars(b, 2, 1))


# -- the blocks at the ends: scrolled gables to front and back, a stepped one to the side


def ends(b):
    top = b.pick(
        [
            (H, 415.2),
            (H - 0.1, 415.5),
            (H - 0.42, 415.62),
            (H - 0.75, 415.5),
            (H - 0.95, 415.35),
            (2.2, 415.75),
            (1.75, 416.4),
            (1.75, 417.12),
            (1.22, 417.12),
            (1.15, 417.0),
            (0.75, 417.4),
            (0.48, 417.9),
            (0.42, 418.4),
            (0.25, 418.6),
        ],
        [(H, 415.55), (H - 0.75, 415.5), (1.75, 416.4), (1.75, 417.12), (1.2, 417.12), (0.45, 417.8), (0.42, 418.55)],
        [(H, 415.0), (0.4, 418.3)],
    )
    for s in (-1, 1):
        n = 'west' if s > 0 else 'east'
        y0, y1, m = (-6.8, 7.4, 0.42) if s > 0 else (-7.42, 6.88, -0.5)
        x0, x1 = s * C - H, s * C + H
        with b.part(n + '-end'):
            big = lambda u, foot=False: O(
                u,
                409.15 if foot else 410.1,
                1.4,
                3.75 if foot else 2.8,
                'arch',
                depth=0.3,
                bars=bars(b, 2, (0.35, 0.68)),
                frame=fr(b, 0.2),
                frame_mat=S,
                foot=foot,
            )
            att = lambda u: O(u, 414.95, 0.8, 1.5, 'arch', depth=0.22, bars=bars(b, 2, 2), frame=fr(b), frame_mat=S)
            for a, c in (((x0, y0), (x1, y0)), ((x1, y1), (x0, y1))):
                gabled(b, a, c, G, 414.6, both(top, H), [big(H - 1.4), big(H + 1.4), att(H)], 0.38)
            l = y1 - y0
            k = m - y0
            steps = SIDE if b.lod < 2 else [(2.0, 415.6), (0.4, 418.1)]
            a, c = ((x1, y0), (x1, y1)) if s > 0 else ((x0, y1), (x0, y0))
            k = k if s > 0 else l - k
            g = both(steps, k)
            ops = [big(k + e, i == 0 and s > 0) for i, e in enumerate((-3.85, -1.27, 1.27, 3.85))] + [
                O(k + e * 0.42, 414.85, 0.62, 1.5, 'arch', depth=0.2, glass='wood-dark', frame=fr(b, 0.1), frame_mat=S)
                for e in (-1, 1)
            ]
            b.wall(a, c, G, 414.3, W, ops, gable=[(k + 2.28, 414.3), *g, (k - 2.28, 414.3)])
            back(b, a, c, [(g[0][0], 414.2), *g, (g[-1][0], 414.2)], 0.4)
            a, c = ((x0, y1), (x0, y0)) if s > 0 else ((x1, y0), (x1, y1))
            b.wall(a, c, G, 414.6, W)  # (the wing hides most of this side)
            if b.lod == 0:
                for a, c in (((x0, y0), (x1, y0)), ((x1, y1), (x0, y1))):
                    for z0, z1, o in ((409.72, 409.86, 0.1), (413.85, 414.1, 0.16)):
                        slab(b, a, c, [(-0.1, z0), (2 * H + 0.1, z0), (2 * H + 0.1, z1), (-0.1, z1)], -0.3, o, S)
                    for u in (0.3, 2 * H - 0.3):
                        b.block(a, c, u - 0.3, u + 0.3, 409.86, 413.85, 0.08, S)
                    balls(b, a, c, (0.35, 2 * H - 0.35), 415.5, 0.18)
                    cap(b, a, c, H - 0.55, H + 0.55, 418.14, 418.3, 0.1, 0.38)
                a, c = (
                    ((s * C + s * H, y0), (s * C + s * H, y1)) if s > 0 else ((s * C + s * H, y1), (s * C + s * H, y0))
                )
                b.block(a, c, 0, l, 409.72, 409.86, 0.1, S)
                for t, z in ((2.0, 415.78), (1.435, 416.6), (0.85, 417.42)):
                    for e in (-1, 1):
                        slab(
                            b,
                            a,
                            c,
                            [
                                (k + e * t - 0.36, z),
                                (k + e * t + 0.36, z),
                                (k + e * t + 0.36, z + 0.12),
                                (k + e * t - 0.36, z + 0.12),
                            ],
                            -0.45,
                            0.08,
                            S,
                        )
                slab(
                    b,
                    a,
                    c,
                    [(k - 0.63, 418.2), (k + 0.63, 418.2), (k + 0.63, 418.32), (k - 0.63, 418.32)],
                    -0.45,
                    0.08,
                    S,
                )
        with b.part(n + '-end-roof'):
            i, j = y0 + 0.34, y1 - 0.34
            X = lambda t: s * (C + t)
            if b.lod == 2:
                ext(b, 'y', [(X(-H - 0.4), 414.0), (X(H + 0.4), 414.0), (X(0), 417.77)], i, j, T)
                continue
            ext(
                b,
                'y',
                [(X(-H), 414.0), (X(H - 0.02), 414.0), (X(H - 0.02), 414.42), (X(0), 417.77), (X(-H), 414.42)],
                i,
                j,
                T,
            )
            for p, q, o in ((i, m - 2.28, 1), (m + 2.28, j, 1), (i, FW - 0.28, -1), (KW + 0.28, j, -1)):
                if q - p < 0.05:
                    continue
                ext(
                    b,
                    'y',
                    [
                        (X(o * (H - 0.2)), 414.6),
                        (X(o * (H + 0.45)), 414.08),
                        (X(o * (H + 0.45)), 413.92),
                        (X(o * (H - 0.2)), 413.92),
                    ],
                    p,
                    q,
                    T,
                )
            if b.lod < 2:
                ext(
                    b,
                    'x',
                    [(m - 2.1, 414.6), (m + 2.1, 414.6), (m + 2.1, 415.3), (m, 417.42), (m - 2.1, 415.3)],
                    *sorted((X(H - 0.3), X(0.3))),
                    T,
                )


def annexe(b):
    """The shops under the platform roof, seen only from below it."""
    with b.part('annexe'):
        x0, x1, y1 = -13.6, 4.8, 11.75
        b.wall(
            (x1, y1),
            (x0, y1),
            G,
            412.5,
            'plaster',
            [O(1.7 + 3.0 * i, 409.1, 2.2, 2.6, depth=0.2, foot=True) for i in range(6)],
        )
        ext(b, 'x', [(K - 0.3, 412.3), (y1 + 0.1, 412.3), (y1 + 0.1, 412.52), (K - 0.3, 412.95)], x0 - 0.1, x1 + 0.1, Z)
        b.wall((x0, y1), (x0, KW - 0.1), G, 412.4, 'plaster')
        b.wall((x1, KW - 0.1), (x1, y1), G, 412.4, 'plaster')
