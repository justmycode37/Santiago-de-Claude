"""Kapellbrücke und Wasserturm, Luzern: the covered wooden bridge (about 1333, rebuilt after the fire of 1993) and the octagonal tower (about 1300).

Measured: swissSURFACE3D 2020 (the ridge every 6 m, slopes, eaves, the tower's roof and walls), swissBUILDINGS3D 3.0 (plan of the two heads),
SWISSIMAGE 2024. Parapet, piles, boards, the tower's timber storey and its windows were read off photos (views/kapellbruecke.json): solved camera,
straightened onto the bridge's upstream side and three walls of the tower. The view from downstream is only looked at.
Frame: north up, metres from the origin. Heights: water 433.4, deck about 436.3, handrail 437.6, eaves 438.2, ridge 439.9 to 440.6, tower's eaves 454.9.
The flower boxes hang there from spring to autumn only and are left out."""

import math
from kit.build import Opening as O, offset, circle

# the ridge from the southern quay to the northern head, with its height; the last piece runs under the head's own roof
RIDGE = [
    (-72.0, -73.0, 439.88),
    (-73.8, -60.7, 440.0),
    (-60.27, -50.8, 440.22),
    (-43.72, -39.23, 440.3),
    (-35.6, -33.7, 440.25),
    (-31.2, -30.25, 440.2),
    (-28.2, -27.05, 440.21),
    (-14.55, -8.85, 440.3),
    (14.3, 33.75, 440.53),
    (27.9, 53.72, 440.63),
    (42.9, 75.7, 440.64),
]
LINE = [p[:2] for p in RIDGE]
HALF = 2.62  # eaves from the ridge
FALL = [
    0.81,
    0.79,
    0.83,
    0.868,
    0.84,
    0.85,
    0.87,
    0.89,
    0.893,
    0.89,
    0.855,
]  # how much the roof falls for each metre, at the same points
IGNORE = [(-49.8, -41.8, -49.4, -41.4, 'one laser point 0.9 m above the ridge, the next ones lie on it: a bird')]
WALL = 1.95  # the outer side of the parapet from the middle
DECK, RAIL, WATER = 436.3, 437.6, 432.6
T, B, D, R = 'tile-brown', 'wood', 'wood-dark', 'rubble'
TOWER, CROWN, TURN = (
    (-23.3, -38.64),
    (-23.18, -38.645),
    41.5,
)  # middle of the walls, of the roof, and where the first side looks (degrees from east)


def build(b):
    bridge(b)
    south_head(b)
    north_head(b)
    link(b)
    tower(b)


def octagon(c, a):
    """Corners k … k + 1 lie on the side that looks to TURN + 45 k + 45."""
    return circle(*c, a / math.cos(math.pi / 8), 8, math.radians(TURN + 22.5))


def bridge(b):
    side = lambda d: offset(LINE, d, closed=False)
    n = len(LINE)
    with b.part('roof'):
        for s in (1, -1):  # upstream (right of the way north), downstream
            e, q = side(s * HALF), side(s * (HALF - 0.12))
            z = lambda i, d: RIDGE[i][2] - FALL[i] * d
            for i in range(n - 1):
                up = [(*e[i], z(i, HALF)), (*e[i + 1], z(i + 1, HALF)), RIDGE[i + 1], RIDGE[i]]
                b.face(up if s > 0 else up[::-1], T)
                if b.lod == 2:
                    w = side(s * (WALL - 0.02))
                    low = [
                        (*w[i], z(i, HALF)),
                        (*w[i + 1], z(i + 1, HALF)),
                        (*e[i + 1], z(i + 1, HALF)),
                        (*e[i], z(i, HALF)),
                    ]
                    b.face(low if s > 0 else low[::-1], D)
                    continue
                rim = [
                    (*e[i], z(i, HALF) - 0.14),
                    (*e[i + 1], z(i + 1, HALF) - 0.14),
                    (*e[i + 1], z(i + 1, HALF)),
                    (*e[i], z(i, HALF)),
                ]
                b.face(rim if s > 0 else rim[::-1], T, tone=-12)
                low = [
                    (*e[i], z(i, HALF) - 0.14),
                    (*e[i + 1], z(i + 1, HALF) - 0.14),
                    (*LINE[i + 1], RIDGE[i + 1][2] - 0.16),
                    (*LINE[i], RIDGE[i][2] - 0.16),
                ]
                b.face(low[::-1] if s > 0 else low, D)
        if b.lod < 2:
            (x, y, z), e, w = RIDGE[-1], side(HALF)[-1], side(-HALF)[-1]
            d = FALL[-1] * HALF
            b.face(
                [(*e, z - d - 0.14), (*e, z - d), (x, y, z), (*w, z - d), (*w, z - d - 0.14), (x, y, z - 0.16)][::-1], D
            )
        if b.lod == 0:
            for p, q in zip(RIDGE, RIDGE[1:]):
                b.seam([p, q], 0.26, 0.08, T, lambda _: (0, 0, 1), sink=0.13)
    with b.part('walls'):
        side = lambda d: offset(LINE[:8] + LINE[-1:], d, closed=False)
        r, l = side(WALL), side(-WALL)  # (the last three pieces lie in one line)
        for i in range(n - 1):
            south = i <= 3
            k = max(1, round(math.dist(LINE[i], LINE[i + 1]) / 7.9))
            if i < 8:
                h = lambda j: RIDGE[j][2] - FALL[j] * WALL - 0.2
                e = i + 1 if i < 7 else n - 1
                m = [(j + 0.5) / k for j in range(k)]  # e: the point of the ridge it ends under
                if i == 7:
                    d = [0] + [math.dist(LINE[7], q) for q in LINE[8:]]
                    m = [
                        (p + (q - p) * (j + 0.5) / o) / d[-1]
                        for p, q in zip(d, d[1:])
                        for o in [max(1, round((q - p) / 7.9))]
                        for j in range(o)
                    ]
                for a, c, z in ((r[i], r[i + 1], (h(i), h(e))), (l[i + 1], l[i], (h(e), h(i)))):
                    parapet(b, a, c, m if a == r[i] else [1 - t for t in m[::-1]], z)
            m = k if b.lod < 2 else max(1, round(k * 0.6))
            for j in range(m):
                trestle(b, i, (j + 0.5) / m, south)
        if b.lod == 2:
            b.flat(side(WALL) + side(-WALL)[::-1], 435.7, D, up=False)
        deck = side(WALL - 0.06) + side(-WALL + 0.06)[::-1]
        if b.lod < 2:
            b.prism(deck, 435.95, DECK, D, bottom=True)


def parapet(b, a, c, k, zp):
    """Upright boards, longer at every trestle, under a handrail; above them the posts that carry the roof (zp: the top of the plate they carry)."""
    P, l = b.on_wall(a, c)
    lo, hi = 435.5, 435.92
    w = 1.15
    z0, z1 = zp if isinstance(zp, tuple) else (zp, zp)
    zp = lambda u: z0 + (z1 - z0) * u / l
    feet = (
        [l * (j + 0.5) / k for j in range(k)] if isinstance(k, int) else [l * t for t in k]
    )  # (where the trestles stand)
    if b.lod == 0:
        foot = [(0, hi)]
        for m in feet:
            foot += [(m - w - 0.45, hi), (m - w, lo), (m + w, lo), (m + w + 0.45, hi)]
        foot += [(l, hi)]
    else:
        foot = [(0, 435.7), (l, 435.7)]
    top = RAIL + (0.1 if b.lod == 2 else 0)
    b.face([P(u, z, 0) for u, z in foot] + [P(l, top, 0), P(0, top, 0)], B)
    if b.lod == 2:
        b.face([P(0, RAIL + 0.1, 0), P(l, RAIL + 0.1, 0), P(l, z1 - 0.05, 0), P(0, z0 - 0.05, 0)], 'dark', tone=40)
        return
    b.face([P(0, RAIL, -0.13), P(l, RAIL, -0.13)] + [P(u, z, -0.13) for u, z in foot[::-1]], D)
    for (u, z), (v, y) in zip(foot, foot[1:]):
        b.face([P(u, z, -0.13), P(v, y, -0.13), P(v, y, 0), P(u, z, 0)], D)
    for u, f in ((0, 1), (l, -1)):
        q = [P(u, foot[0][1], -0.13), P(u, foot[0][1], 0), P(u, RAIL, 0), P(u, RAIL, -0.13)]
        b.face(q[::f], B)
    b._bar(lambda s, z, d=0.0: P(s, z, d - 0.05), 0, l, RAIL - 0.04, RAIL + 0.09, 0.3, B)
    b.beam(P(0, z0 - 0.1, -0.1), P(l, z1 - 0.1, -0.1), 0.2, 0.2, D)  # the plate under the rafters
    m = max(1, round(l / b.pick(2.05, 5.0)))
    for j in range(m):
        u = l * (j + 0.5) / m
        b._bar(lambda s, z, d=0.0: P(s, z, d - 0.11), u - 0.11, u + 0.11, RAIL + 0.07, zp(u) - 0.1, 0.17, D)
    if b.lod == 0:  # the boards that shed the rain off the heads of the outer piles
        for m in feet:
            b.beam(P(m, 436.15, 0.05), P(m, 435.2, 0.55), 0.3, 0.07, B, up=(0, 0, 1))


def trestle(b, i, t, south):
    """Four piles under a cross beam, the outer ones leaning; struts along the bridge to a pile half way. South of the tower they stand on concrete."""
    (x0, y0), (x1, y1) = LINE[i], LINE[i + 1]
    l = math.dist((x0, y0), (x1, y1))
    u = ((x1 - x0) / l, (y1 - y0) / l)
    m = (x0 + (x1 - x0) * t, y0 + (y1 - y0) * t)
    at = lambda s, d, z: (m[0] + u[0] * s + u[1] * d, m[1] + u[1] * s - u[0] * d, z)
    if b.lod == 2:
        q = [at(-0.3, -2.0, 0)[:2], at(-0.3, 2.0, 0)[:2], at(0.3, 2.0, 0)[:2], at(0.3, -2.0, 0)[:2]]
        b.prism(q, WATER, 435.8, 'concrete' if south else B, top=False)
        return
    b.beam(at(0, -2.05, 435.72), at(0, 2.05, 435.72), 0.44, 0.45, D)
    if south:
        for d in (-1.55, 1.55):
            q = lambda a, c: [at(-a, d - c, 0)[:2], at(-a, d + c, 0)[:2], at(a, d + c, 0)[:2], at(a, d - c, 0)[:2]]
            from kit.build import ccw

            b.morph(
                [
                    (ccw(q(0.42, 0.42)), WATER),
                    (ccw(q(0.42, 0.42)), 433.75),
                    (ccw(q(0.36, 0.36)), 433.76),
                    (ccw(q(0.28, 0.28)), 435.55),
                ],
                'concrete',
            )
        return
    w = 0.34
    for d in (-1, 1):
        b.beam(at(0, d * 1.8, 435.6), at(0, d * 2.5, WATER), w, w, B, up=(*u, 0), caps=False)
        b.lod == 0 and b.beam(at(0.02, d * 0.75, 435.6), at(0.02, d * 0.95, WATER), w, w, B, up=(*u, 0), caps=False)
    if b.lod:
        return
    h = l / max(1, round(l / 7.9)) / 2
    for d in (-1.0, 1.0):
        b.beam(at(h, d, 435.95), at(h, d, WATER), w, w, B, up=(*u, 0), caps=False)
        for s in (-1, 1):
            b.beam(at(s * 0.2, d * 1.5, 435.55), at(s * (h - 0.25), d * 1.1, 433.2), 0.17, 0.2, B, caps=False)


def south_head(b):
    """The short piece to the quay ends in a hip; at the bend its western eaves reach out a little further."""
    e, w = offset(LINE, HALF, closed=False)[0], offset(LINE, -HALF, closed=False)[0]
    r = RIDGE[0]
    z = r[2] - FALL[0] * HALF
    ends = (-69.55, -74.75), (-74.6, -75.4)
    with b.part('south head'):
        E, W = (*e, z), (*w, z)
        SE, SW = (*ends[0], z), (*ends[1], z)
        b.face([SE, E, r], T)
        b.face([W, SW, r], T)
        b.face([SW, SE, r], T)
        if b.lod < 2:
            for p, q in ((SE, E), (W, SW), (SW, SE)):
                b.face([(*p[:2], z - 0.14), (*q[:2], z - 0.14), q, p], T, tone=-12)
            b.face([(*p[:2], z - 0.14) for p in (SW, W, E, SE)], D)
            ex = [(-76.35, -59.9), (-76.95, -60.2), (-76.45, -65.05), (-75.6, -65.0)]
            b.prism(ex, 438.12, 438.3, T, bottom=D)
            for p in ex[1:3]:
                b.beam((p[0] + 0.4, p[1], 434), (p[0] + 0.4, p[1], 438.2), 0.2, 0.2, D, caps=False)
        a, c = offset(LINE, WALL, closed=False)[0], offset(LINE, -WALL, closed=False)[0]
        f = lambda p: (p[0] + 0.19, p[1] - 1.3)
        if b.lod == 2:
            b.prism([f(c), f(a), a, c], 434.0, 438.0, B, top=False)
            return
        for p, q in ((f(a), a), (c, f(c))):
            parapet(b, p, q, 1, RIDGE[0][2] - FALL[0] * WALL - 0.2)
        a, c = offset(LINE, WALL - 0.06, closed=False)[0], offset(LINE, -WALL + 0.06, closed=False)[0]
        b.prism([f(c), f(a), a, c], 434.0, 435.6, 'granite')


def north_head(b):
    """The open hall at the Rathausquai with its steeper roof, half-hipped at both ends, and a little roof over the steps."""
    zc, ze = 441.4, 439.22
    S, K, N = (43.05, 76.45, 442.0), (44.5, 79.0, 442.12), (43.65, 81.25, 442.05)  # ridge
    SW, SE, NE, NW = (40.9, 77.2, ze), (45.2, 74.3, ze), (45.65, 83.5, ze), (40.8, 80.8, ze)  # eaves
    EB, WB = (47.8, 78.1, ze), (41.8, 78.5, ze)
    s1, s2, n1, n2 = (42.2, 76.3, zc), (43.4, 75.5, zc), (43.85, 82.5, zc), (42.7, 81.9, zc)
    faces = [
        ([SE, EB, K, S, s2], T),
        ([EB, NE, n1, N, K], T),
        ([NW, WB, K, N, n2], T),
        ([WB, SW, s1, S, K], T),
        ([s1, s2, S], T),
        ([n1, n2, N], T),
    ]
    with b.part('north head'):
        for f, m in faces:
            for i in range(1, len(f) - 1):
                b.face([f[0], f[i], f[i + 1]], m)
        rim = [SW, s1, s2, SE, EB, NE, n1, n2, NW, WB]
        if b.lod < 2:
            t = 0.16
            low = lambda p: (p[0], p[1], p[2] - t)
            for p, q in zip(rim, rim[1:] + rim[:1]):
                b.face([low(p), low(q), q, p], T, tone=-14)
            for f, _ in faces:
                for i in range(1, len(f) - 1):
                    b.face([low(f[0]), low(f[i + 1]), low(f[i])], D)
        body = [(45.35, 75.55), (47.15, 78.2), (45.3, 82.8), (41.35, 80.6), (42.4, 78.45), (41.75, 77.2)]
        if b.lod == 2:
            b.prism(body, WATER, 439.5, B, top=False)
            b.flat([p[:2] for p in (SW, SE, EB, NE, NW, WB)], ze, D, up=False)
            for q in ([SW, SE, s2, s1], [NE, NW, n2, n1]):
                b.face(q, B)
            for i in (0, 1, 3, 4):
                P, l = b.on_wall(body[i], body[(i + 1) % 6])
                b.face(
                    [P(0.1, 436.9, 0.03), P(l - 0.1, 436.9, 0.03), P(l - 0.1, 438.3, 0.03), P(0.1, 438.3, 0.03)],
                    'dark',
                    tone=40,
                )
            return
        # boards under the eaves, the parapet, the posts between them
        for i in range(6):
            a, c = body[i], body[(i + 1) % 6]
            P, l = b.on_wall(a, c)
            g = i in (2, 5)  # the two gables: north to the steps, south over the bridge's roof
            zt = 439.55
            if g:
                top = [(l, 439.6), (l - 1.75, 441.0), (1.75, 441.0), (0, 439.6)]
                foot = 439.15 if i == 2 else 438.9
                b.face([P(0, foot), P(l, foot)] + [P(u, z) for u, z in top], B)
                b.lod == 2 or b.face([P(l, foot, -0.12), P(0, foot, -0.12)] + [P(u, z, -0.12) for u, z in top[::-1]], D)
                for (u, z), (v, y) in zip(top, top[1:]):
                    b.lod < 2 and b.face([P(u, z, -0.12), P(v, y, -0.12), P(v, y, 0), P(u, z, 0)], D)
            else:
                n = {0: 2, 1: 2}.get(i, 1)
                for f, d in ((1, 0), (-1, -0.1)) if b.lod < 2 else ((1, 0),):
                    low = [(0, 438.3), (0.12, 438.3)] if b.lod == 2 else [(0, 437.95)]
                    for j in range(n if b.lod < 2 else 0):
                        u0, u1 = l * j / n, l * (j + 1) / n
                        low += [(u0 + 0.12, 437.95), (u0 + 0.6, 438.4), (u1 - 0.6, 438.4), (u1 - 0.12, 437.95)]
                    low += [(l, low[0][1])]
                    ring = [P(u, z, d) for u, z in low + [(l, zt), (0, zt)]]
                    b.face(ring if f > 0 else ring[::-1], B if f > 0 else D)
                if b.lod < 2:
                    for (u, z), (v, y) in zip(low, low[1:]):
                        b.face([P(u, z, -0.1), P(v, y, -0.1), P(v, y, 0), P(u, z, 0)], D)
                foot = [(0, 435.35), (l, 435.35)] if i != 1 else [(0, 435.35), (l * 0.45, 435.35), (l, 434.5)]
                for d, f in ((0, 1), (-0.13, -1)) if b.lod < 2 else ((0, 1),):
                    ring = [P(u, z, d) for u, z in foot + [(l, 436.8), (0, 436.8)]]
                    b.face(ring if f > 0 else ring[::-1], B if f > 0 else D)
                if b.lod < 2:
                    b._bar(lambda s, z, d=0.0: P(s, z, d - 0.05), 0, l, 436.78, 436.92, 0.32, B)
                    for (u, z), (v, y) in zip(foot, foot[1:]):
                        b.face([P(u, z, -0.13), P(v, y, -0.13), P(v, y, 0), P(u, z, 0)], D)
                else:
                    b.face(
                        [P(0, 436.8, -0.3), P(l, 436.8, -0.3), P(l, 438.4, -0.3), P(0, 438.4, -0.3)], 'dark', tone=40
                    )
                for j in range(1, n) if b.lod < 2 else ():
                    b._bar(
                        lambda s, z, d=0.0: P(s, z, d - 0.12),
                        l * j / n - 0.13,
                        l * j / n + 0.13,
                        436.85,
                        438.5,
                        0.24,
                        B,
                    )
        cx, cy = 44.2, 79.0
        for x, y in body:
            k = 0.17 / math.dist((x, y), (cx, cy))
            x, y = x + (cx - x) * k, y + (cy - y) * k
            b.box(x - 0.15, y - 0.15, 434.2, x + 0.15, y + 0.15, 439.7, B)
        # the small roof over the steps, on brackets
        P, l = b.on_wall(body[2], body[3])
        q = [P(-0.1, 438.42, 0.95), P(l + 0.1, 438.42, 0.95), P(l + 0.1, 439.2, 0), P(-0.1, 439.2, 0)]
        b.face(q, T)
        b.face([(x, y, z - 0.12) for x, y, z in q[::-1]], D)
        for i in (0, 1, 3):
            p, r = q[i], q[(i + 1) % 4]
            b.face([(*p[:2], p[2] - 0.12), (*r[:2], r[2] - 0.12), r, p], T, tone=-14)
        for u in (0.15, l - 0.15):
            b.beam(P(u, 437.9, 0), P(u, 438.55, 0.75), 0.14, 0.16, B)
        # floor, steps down to the quay, piles
        b.prism(
            [
                (45.3, 75.65),
                (47.05, 78.2),
                (46.3, 80.06),
                (42.05, 79.26),
                (42.5, 78.45),
                (41.89, 77.15),
                (41.24, 76.6),
                (44.35, 74.6),
            ],
            435.7,
            DECK,
            D,
            bottom=True,
        )
        for p, q in (((44.55, 74.65), body[0]), (body[5], (41.3, 76.85))):
            P, l = b.on_wall(p, q)
            b._bar(P, 0, l, 435.35, 437.15, 0.14, B)
        for i in range(b.pick(5, 2)):
            t0 = i / b.pick(5, 2)
            A, C = (46.4, 80.0), (42.0, 79.2)
            m = lambda p, q: (p[0] + (q[0] - p[0]) * t0, p[1] + (q[1] - p[1]) * t0)
            b.prism(
                [m(A, (45.25, 82.7)), (45.25, 82.7), (41.45, 80.55), m(C, (41.45, 80.55))],
                434.2,
                DECK - (DECK - 434.75) * (i + 1) / b.pick(6, 3),
                'granite',
            )
        for x, y in ((46.75, 78.2), (46.05, 77.15), (45.2, 75.95), (46.4, 79.3), (44.9, 78.6), (43.6, 77.4)):
            b.box(x - 0.21, y - 0.21, WATER, x + 0.21, y + 0.21, 435.75, B)
        for x, y, z in ((S[0] + 0.05, S[1] + 0.1, 441.95), (N[0], N[1] - 0.1, 442.0)):
            b.lathe(
                x,
                y,
                [(0.1, z), (0.05, z + 0.42), (0.13, z + 0.52), (0.13, z + 0.62), (0.03, z + 0.72), (0.0, z + 1.12)],
                D,
                8,
                60,
            )
            if b.lod == 0:
                b.box(x - 0.26, y - 0.015, z + 0.88, x - 0.01, y + 0.015, z + 1.06, 'blue-roof', bottom=True)
        if b.lod == 0:
            for p, q in ((S, K), (K, N), (EB, K)):
                m = lambda _: (0, 0, 1)
                b.seam([p, q], 0.24, 0.08, T, m, sink=0.12)


def link(b):
    """The boarded platform between the bridge and the tower: a flat roof, and a little gable over the door."""
    P = [
        (-37.7, -37.95),
        (-35.0, -41.45),
        (-28.6, -36.1),
        (-25.5, -36.0),
        (-25.45, -33.35),
        (-28.0, -30.35),
        (-31.5, -31.6),
    ]
    with b.part('link'):
        b.prism(P, 438.66, 438.84, B, bottom=D if b.lod < 2 else None)
        b.prism(offset(P, -0.2), 435.3 if b.lod < 2 else WATER, 438.7, B, top=False, bottom=D if b.lod < 2 else None)
        e, h = (0.745, 0.667), 439.62
        A, C = (-30.3, -30.1), (-26.6, -34.25)
        q = lambda p, d, z: (p[0] + e[0] * d, p[1] + e[1] * d, z)
        b.face([q(C, 1.55, 438.62), q(A, 1.55, 438.62), (*A, h), (*C, h)], T)
        b.face([q(A, -1.55, 438.62), q(C, -1.55, 438.62), (*C, h), (*A, h)], T)
        if b.lod < 2:
            b.prism(
                [q(A, -1.5, 0)[:2], q(C, -1.5, 0)[:2], q(C, 1.5, 0)[:2], q(A, 1.5, 0)[:2]], 438.45, 438.6, T, bottom=D
            )
            for x, y in (
                (-34.9, -40.9),
                (-36.9, -38.3),
                (-31.9, -38.5),
                (-33.4, -36.2),
                (-30.0, -36.4),
                (-28.2, -31.0),
                (-26.6, -32.6),
            ):
                b.box(x - 0.15, y - 0.15, WATER, x + 0.15, y + 0.15, 435.35, B, top=False)


def tower(b):
    W = octagon(TOWER, 5.66)
    w = lambda a: octagon(TOWER, a)
    with b.part('tower'):
        for k in range(8):
            a, c = W[k], W[(k + 1) % 8]
            l = math.dist(a, c)
            f = (k + 1) % 8
            q = []  # f 0 looks north-east, 1 north, 2 north-west (the stairs), 3 west …
            pair = lambda u: [
                O(u - 0.24, 448.65, 0.27, 2.2, depth=0.35, glass='dark'),
                O(u + 0.24, 448.65, 0.27, 2.2, depth=0.35, glass='dark'),
            ]
            if f == 2:
                q = [O(l * 0.52, z, 0.2, 0.95, depth=0.35, glass='dark') for z in (450.1, 447.5, 445.5, 442.6, 440.6)]
            else:
                q = pair(l / 2)
            if f in (1, 3, 4):
                q.append(O(l / 2 + 0.15, 441.45, 0.17, 2.2, depth=0.35, glass='dark'))
            b.wall(a, c, WATER, 451.5, R, q)
            if b.lod == 0:  # their frames of dressed stone
                if f != 2:
                    P, _ = b.on_wall(a, c)
                    for u0, u1, z0, z1 in (
                        (l / 2 - 0.72, l / 2 - 0.375, 448.3, 451.2),
                        (l / 2 + 0.375, l / 2 + 0.72, 448.3, 451.2),
                        (l / 2 - 0.105, l / 2 + 0.105, 448.65, 450.85),
                        (l / 2 - 0.375, l / 2 + 0.375, 448.3, 448.65),
                        (l / 2 - 0.375, l / 2 + 0.375, 450.85, 451.2),
                    ):
                        b._block(P, u0, u1, z0, z1, 0.03, 'limestone')
        # the timber storey: a leaning beam, the fall board, eaves
        b.rings(
            [
                [(x, y, z) for x, y in w(a)]
                for a, z in ((5.6, 451.35), (5.85, 451.35), (6.5, 452.3), (6.62, 452.3), (6.62, 455.2))
            ],
            B,
            tone=-6,
        )
        if b.lod == 0:
            b.band(w(6.62), 453.85, 453.97, 0.07, B)
            for k in range(8):
                a, c = w(6.62)[k], w(6.62)[(k + 1) % 8]
                P, l = b.on_wall(a, c)
    with b.part('tower roof'):
        r = lambda a, z: [(x, y, z) for x, y in octagon(CROWN, a)]
        ze, s, top = 454.92, 1.719, 467.66
        at = lambda a: top - s * a
        b.rings(
            [r(5.9, ze + 0.1), r(7.42, ze - 0.18), r(7.42, ze), r(0.2, at(0.2))], 'tile', cap1='tile'
        ) if b.lod < 2 else b.rings([r(7.42, ze), r(0.2, at(0.2))], 'tile', cap1='tile')
        if b.lod == 0:
            for (x, y, z), (u, v, _) in zip(r(7.4, ze + 0.03), r(0.35, 0)):
                b.seam(
                    [(x, y, z), (u, v, at(0.35))], 0.22, 0.09, 'tile', lambda p: (p[0] - CROWN[0], p[1] - CROWN[1], 5)
                )
        if b.lod < 2:
            for k in (1, 3, 5, 7):  # the hatches near the top
                with b.at(*CROWN, 0, TURN + 45 * k):  # x outwards
                    f, h = 1.95, 0.52
                    b.wall(
                        (f, -h),
                        (f, h),
                        at(f) - 0.25,
                        465.95,
                        'zinc',
                        [O(h, at(f) + 0.3, 0.55, 0.75, depth=0.05, glass='dark')],
                    )
                    for y in (-h, h):
                        t = [
                            (f, y, at(f) - 0.25),
                            (f, y, 465.95),
                            (0.45, y * 0.5, 466.85),
                            (0.45, y * 0.5, at(0.45) - 0.3),
                        ]
                        b.face(t if y < 0 else t[::-1], 'zinc')
                    lid = [
                        (2.3, -h - 0.14, 465.78),
                        (2.3, h + 0.14, 465.78),
                        (0.3, h * 0.6, 466.98),
                        (0.3, -h * 0.6, 466.98),
                    ]
                    b.face(lid, 'copper')
                    b.face([(x, y, z - 0.07) for x, y, z in lid[::-1]], 'copper')
                    for p, q in zip(lid[:2] + lid[3:], lid[1:3] + lid[:1]):
                        b.face([(p[0], p[1], p[2] - 0.07), (q[0], q[1], q[2] - 0.07), q, p], 'copper')
        if b.lod == 0:  # the iron basket
            for z, a in ((467.5, 0.5), (467.78, 0.62)):
                c = circle(*CROWN, a, 10)
                [b.beam((*c[i], z), (*c[(i + 1) % 10], z), 0.045, 0.045, 'steel', caps=False) for i in range(10)]
            for x, y in circle(0, 0, 1, 10):
                X, Y = CROWN
                b.beam(
                    (X + 0.3 * x, Y + 0.3 * y, 466.95),
                    (X + 0.62 * x, Y + 0.62 * y, 467.78),
                    0.05,
                    0.05,
                    'steel',
                    caps=False,
                )
                b.beam((X + 0.62 * x, Y + 0.62 * y, 467.78), (X + 0.62 * x, Y + 0.62 * y, 467.93), 0.04, 0.04, 'steel')
