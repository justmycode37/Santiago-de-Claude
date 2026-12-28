"""Heiliggeistkirche, Bern (Niklaus Schiltknecht, 1726-1729), the baroque church before the railway station.

Measured: swissSURFACE3D (roof, cornices, both gables, tower, dome, spire, walls and columns), swissBUILDINGS3D 3.0 (plan, posts of the balustrade). Read off photos solved
against the scan (views/heiliggeistkirche.json, south and northwest): doors, windows, scrolls, obelisks, urns, dials. The scan is the same on both long sides, and so is the model.
Own frame: on the ridge, x east (towards Bubenbergplatz's far side, Spitalgasse), y north; the tower stands at y = -15. Heights: square 542, plinth 545.45, architrave 553.2, cornice 555.15,
attic 557.6, ridge 568.45, foot of the upper tower 569.2, its cornice 576.3, lantern 583, eaves of the spire 587.15, ball 600.4."""

import math
from kit.build import Opening as O, rect
from zytglogge import ring_face, numerals, hand, star
from kaefigturm import rim

IGNORE = []
W, ROOF, CU, DARK, DOOR = 'bern', 'tile-brown', 'copper', 'dark', 'wood-dark'
G, X, S, N, C = (
    541.4,
    11.65,
    -19.2,
    20.1,
    0.5,
)  # ground, half width, south wall, north wall, the middle of the long sides
PL, AR, CO, AT = 545.45, 553.2, 555.15, 557.62  # plinth, architrave, cornice, attic
RIDGE, SLOPE = 568.45, 1.1135


def build(b):
    sides(b)
    entablature(b)
    roof(b)
    with b.at(0, S):
        front(b, True)
    with b.at(0, N, turn=180):
        front(b, False)
    with b.at(0.05, -15.0):
        tower(b)
        spire(b)


def slab(b, out, y0, y1, mat, back=True, under=True):
    """An outline (x, z), counter-clockwise seen from the front, that looks to -y at depth y0 and reaches back to y1."""
    b.face([(x, y0, z) for x, z in out], mat)
    if back:
        b.face([(x, y1, z) for x, z in out][::-1], mat)
    for (x, z), (u, w) in zip(out, out[1:] + out[:1]):
        if (x, z) != (u, w):
            b.face([(x, y0, z), (x, y1, z), (u, y1, w), (u, y0, w)], mat)


def hood(b, top, t, y0, y1, mat, blocks=0.0):
    """The raking cornice of a pediment along points (x, z) from right to left, t thick, from y0 (front) back to y1; blocks under it at that distance."""
    low = [(x * (1 - 0.02), z - t) for x, z in top]
    slab(b, top + low[::-1], y0, y1, mat, back=False)
    if not blocks or b.lod:
        return
    for (x, z), (u, w) in zip(low, low[1:]):
        l = math.dist((x, z), (u, w))
        k = max(1, int(l / blocks))
        d = ((u - x) / l, (w - z) / l)
        for i in range(k):
            m = l * (i + 0.5) / k
            c = (x + d[0] * m, z + d[1] * m)
            q = blocks * 0.24
            n = (-d[1], d[0])
            n = n if n[1] < 0 else (-n[0], -n[1])
            p = [
                (c[0] - d[0] * q, c[1] - d[1] * q),
                (c[0] + d[0] * q, c[1] + d[1] * q),
                (c[0] + d[0] * q + n[0] * 0.2, c[1] + d[1] * q + n[1] * 0.2),
                (c[0] - d[0] * q + n[0] * 0.2, c[1] - d[1] * q + n[1] * 0.2),
            ]
            a = sum(p[j][0] * p[(j + 1) % 4][1] - p[(j + 1) % 4][0] * p[j][1] for j in range(4))
            p = p if a > 0 else p[::-1]
            b.face([(x_, y0 + 0.25, z_) for x_, z_ in p], mat)
            [
                b.face(
                    [
                        (p[j][0], y0 + 0.25, p[j][1]),
                        (p[j][0], y0 + 0.75, p[j][1]),
                        (p[(j + 1) % 4][0], y0 + 0.75, p[(j + 1) % 4][1]),
                        (p[(j + 1) % 4][0], y0 + 0.25, p[(j + 1) % 4][1]),
                    ],
                    mat,
                )
                for j in range(4)
            ]


def urn(b, x, y, z, h, mat):
    p = (
        [(0.16, 0), (0.09, 0.14), (0.25, 0.48), (0.25, 0.6), (0.08, 0.78), (0.08, 0.86), (0, 1)]
        if b.lod == 0
        else [(0.16, 0), (0.25, 0.55), (0, 1)]
    )
    b.lod == 2 or b.lathe(x, y, [(r * h, z + t * h) for r, t in p], mat, 8, 40)


def plinth(b, P, spans, z=PL, d=0.32):
    for u0, u1 in spans:
        if b.lod:
            b._block(P, u0, u1, G, z, d + 0.05, W)
            continue
        b._block(P, u0, u1, G, z - 0.25, d, W)
        b._block(P, u0, u1, z - 0.27, z, d + 0.12, W)
        if b.lod == 0:
            b._block(P, u0, u1, G, 543.05, d + 0.1, W)


def sides(b):
    for s in (1, -1):
        with b.at(mirror=s < 0), b.part('long side'):
            a, c = (X, S), (X, N)
            l = N - S
            u = lambda y: y - S
            P, _ = b.on_wall(a, c)
            ops = [
                O(u(C + k * 5.03), 545.6, 1.75, 6.35, 'arch', 0.45, 'glass', frame=(0.32, 0.07))
                for k in (-3, -2, -1, 1, 2, 3)
            ]
            ops += [
                O(u(C), 549.2, 1.15, 2.75, 'arch', 0.4, 'glass', frame=(0.26, 0.07)),
                O(u(C), 542.4, 1.5, 4.05, 'arch', 0.6, DOOR, frame=(0.3, 0.1), foot=True),
            ]
            b.wall(a, c, G, AR + 0.1, W, ops if b.lod < 2 else [ops[i] for i in (0, 1, 2, 3, 4, 5)])
            if b.lod == 2:
                continue
            plinth(b, P, ((0, u(C - 1.25)), (u(C + 1.25), l)))
            for k in (-3, -2, 2, 3):
                b.pilaster(a, c, u(C + (k - math.copysign(0.5, k)) * 5.03), 0.95, PL, AR, 0.35, W, 'corinthian')
            for y in (18.95, 17.35):
                [b.pilaster(a, c, u(C + q), 0.95, PL, AR, 0.35, W, 'corinthian') for q in (y - 0.35, 0.35 - y)]
            for q in (-2.52, 2.52):
                b.box(X - 0.3, C + q - 0.72, G, X + 1.25, C + q + 0.72, PL - 0.2, W)
                b.box(X - 0.25, C + q - 0.82, PL - 0.22, X + 1.35, C + q + 0.82, PL, W, bottom=True)
                b.column(X + 0.6, C + q, PL, AR + 0.05, 0.46, W, 'corinthian', 14)
            if b.lod == 0:
                b._block(P, u(C) - 1.3, u(C) + 1.3, 547.75, 548.05, 0.35, W)
                b._block(P, u(C) - 0.95, u(C) + 0.95, 548.9, 549.12, 0.22, W)
                for k in range(3):
                    b.box(X - 0.2 - 0.05 * k, C - 1.7, G, X + 1.75 - k * 0.35, C + 1.7, 541.95 + 0.15 * k, 'granite')
        with b.at(mirror=s < 0), b.part('balustrade'):
            x = 11.62
            b.box(x - 0.35, S + 1.9, CO, x + 0.25, N - 1.9, 555.6, W)
            b.box(x - 0.3, C - 2.6, 555.5, x + 0.2, C + 2.6, 557.2, W)
            for q in (1, -1):
                p = [(x - 0.05, C + q * 2.52), (x - 0.05, C + q * 17.6)]
                b.balustrade(p[::q], 555.58, 1.66, W, closed=False, posts=5.03, w=0.4, gap=0.5)
                for k in (0.5, 1.5, 2.5):
                    b.lod or b.box(
                        x - 0.42, C + q * k * 5.03 - 0.42, 555.6, x + 0.32, C + q * k * 5.03 + 0.42, 557.34, W
                    )
                    urn(b, x - 0.05, C + q * k * 5.03, 557.3, 1.45, W)
        with b.at(mirror=s < 0), b.part('side pediment'):
            h = 3.95
            with b.at(X + 0.95, C, turn=90):
                hood(b, [(h, CO), (0, 556.68), (-h, CO)], 0.38, -0.6, 1.0, W, 0.62)
                b.face([(-h + 0.1, 0, CO - 0.1), (h - 0.1, 0, CO - 0.1), (0, 0, 556.4)], W)


def entablature(b):
    e, ys, yn = X + 0.3, S - 0.3, N + 0.4
    out = b.pick(0.66, 0.66, 0.78)
    half = [
        (0, ys),
        (2.5, ys),
        (2.5, S - 1.72),
        (5.0, S - 1.72),
        (5.0, ys),
        (e, ys),
        (e, C - 3.15),
        (e + 0.6, C - 3.15),
        (e + 0.6, C + 3.15),
        (e, C + 3.15),
        (e, yn),
        (5.1, yn),
        (5.1, N + 0.75),
        (0, N + 0.75),
    ]
    path = half[1:-1] + [(-x, y) for x, y in half[1:-1]][::-1]
    if b.lod == 2:
        path = rect(-e + 0.12, ys + 0.12, e - 0.12, yn - 0.12)
    with b.part('entablature'):
        b.sweep(path, [(-0.32, AR), (0, AR), (0.0, 553.5), (0.07, 553.55), (0.07, 553.8), (-0.05, 553.85)], W)
        if b.lod == 0:
            b.cornice(path, CO, 0.66, 1.32, W, dentils=0.95)
        else:
            b.sweep(path, [(-0.32, AR), (0, AR), (0, 554.4), (out, 554.85), (out, CO), (-0.05, CO + 0.04)], W)
        b.flat(path, CO + 0.02, 'zinc')
        if b.lod < 2:
            for s in (-1, 1):
                b.flat(
                    rect(*sorted((s * 2.5, s * 5.0))[:1], S - 1.72, *sorted((s * 2.5, s * 5.0))[1:], S), AR, W, up=False
                )
                b.flat(
                    rect(*sorted((s * X, s * (e + 0.6)))[:1], C - 3.15, *sorted((s * X, s * (e + 0.6)))[1:], C + 3.15),
                    AR,
                    W,
                    up=False,
                )
            b.flat(rect(-5.1, N, 5.1, N + 0.75), AR, W, up=False)


def roof(b):
    z = lambda x: RIDGE - SLOPE * abs(x)
    x, y0, y1 = 11.05, S + 0.6, N - 0.6
    with b.part('roof'):
        for s in (-1, 1):
            q = [(0, y0, RIDGE), (s * x, y0, z(x)), (s * x, y1, z(x)), (0, y1, RIDGE)]
            b.face(q if s > 0 else q[::-1], ROOF)
            q = [(s * x, y0, CO), (s * x, y1, CO), (s * x, y1, z(x)), (s * x, y0, z(x))]
            b.face(q if s > 0 else q[::-1], W)
        b.face([(-x, y0, CO), (x, y0, CO), (x, y0, z(x)), (0, y0, RIDGE), (-x, y0, z(x))], W)
        b.face([(-x, y1, CO), (x, y1, CO), (x, y1, z(x)), (0, y1, RIDGE), (-x, y1, z(x))][::-1], W)
    if b.lod == 2:
        return
    with b.part('lucarnes'):
        n = b.pick(8, 4)
        r = 0.8
        zc = 559.45
        for s in (-1, 1):
            for y in (C - 9.95, C, C + 9.95):
                with b.at(s * 9.25, y, turn=90 * s):  # looks to -y, the roof rises towards +y
                    back = lambda h: (RIDGE - h) / -SLOPE + 9.25 + 0.15
                    arc = [(r * math.cos(math.pi * i / n), zc + r * math.sin(math.pi * i / n)) for i in range(n + 1)]
                    o = [(-r, 558.0), (r, 558.0)] + arc
                    b.face([(x, 0, h) for x, h in o], ROOF)
                    b.face([(x * 0.8, -0.03, 558.4 + (h - 558.0) * 0.8) for x, h in o], DARK)
                    ring = [(r, 558.0)] + arc + [(-r, 558.0)]
                    for (x, h), (u, w) in zip(ring, ring[1:]):
                        b.face([(x, 0, h), (x, back(h), h), (u, back(w), w), (u, 0, w)], ROOF)


def front(b, south):
    """A front with its wall at y = 0, looking to -y."""
    near = b.lod == 0
    a, c = (-X, 0), (X, 0)
    u = lambda x: x + X
    P, l = b.on_wall(a, c)
    with b.part('south front' if south else 'north front'):
        ops = [O(u(0), 543.1, 2.35, 4.65 if south else 4.2, 'arch', 0.75, DOOR, frame=(0.28, 0.08), foot=True)]
        if south:
            ops += [
                O(u(s * 6.8), 543.1, 1.8, 3.95, 'arch', 0.6, DOOR, frame=(0.28, 0.1), foot=True) for s in (-1, 1)
            ] + [O(u(s * 6.8), 549.2, 1.6, 2.95, 'arch', 0.4, 'glass', frame=(0.28, 0.07)) for s in (-1, 1)]
        else:
            ops += [O(u(s * 6.95), 545.6, 1.9, 6.35, 'arch', 0.45, 'glass', frame=(0.32, 0.07)) for s in (-1, 1)]
        b.wall(a, c, G, AR + 0.1, W, ops)
        if b.lod < 2:
            plinth(
                b,
                P,
                ((0, u(-8.1)), (u(-5.5), u(-1.6)), (u(1.6), u(5.5)), (u(8.1), l))
                if south
                else ((0, u(-1.6)), (u(1.6), l)),
            )
            for s in (-1, 1):
                [b.pilaster(a, c, u(s * x), 0.95, PL, AR, 0.32, W, 'corinthian') for x in (9.45, 11.1)]
            y = -1.24 if south else -0.42
            d = 1.92 if south else 1.0
            for s in (-1, 1):
                x0, x1 = sorted((s * 2.35, s * 5.1))
                b.box(x0, -d, G, x1, 0.3, PL - 0.2, W)
                b.box(x0 - 0.12, -d - 0.12, PL - 0.24, x1 + 0.12, 0.25, PL, W, bottom=True)
                near and b.box(x0 - 0.12, -d - 0.12, G, x1 + 0.12, 0.2, 542.95, 'granite')
                for x in (3.05, 4.42):
                    b.column(s * x, y, PL, AR + 0.05, 0.44, 'limestone' if south else W, 'corinthian', 16)
            if near:
                for k in range(4 if south else 3):
                    q = 10.6 if south else 2.2
                    b.box(
                        -q,
                        -(2.0 if south else 1.6) + k * 0.33,
                        G,
                        q,
                        0.35 + 0.05 * k,
                        542.23 + k * 0.3 - (0 if south else 0.1),
                        'granite',
                    )
                rim(b, P, u(0), 1.95, 550.45, PL, 0.34, 0.12)  # the niche of the round window
                rim(b, P, u(0), 1.5, 546.55 if south else 546.1, 545.9, 0.34, 0.28)
                b._block(P, u(0) - 1.35, u(0) + 1.35, 548.95, 549.2, 0.25, W)
                if south:
                    for s in (-1, 1):
                        rim(b, P, u(s * 6.8), 1.22, 546.15, 545.7, 0.28, 0.22)
                        b._block(P, u(s * 6.8) - 1.1, u(s * 6.8) + 1.1, 548.95, 549.15, 0.2, W)
            n = b.pick(20, 10)
            el = lambda k, i: (0.8 * k * math.cos(math.tau * i / n), 550.75 + 1.08 * k * math.sin(math.tau * i / n))
            b.face([P(u(el(1, i)[0]), el(1, i)[1], 0.03) for i in range(n)], 'glass')
            if near:
                b.rings(
                    [
                        [P(u(el(k, i)[0]), el(k, i)[1], q) for i in range(n)]
                        for k, q in ((1.32, 0), (1.32, 0.14), (1.0, 0.14), (1.0, 0.02))
                    ],
                    W,
                )
        if south:  # the arched pediment over both pairs of columns
            m = b.pick(16, 8, 4)
            h, z0, z1 = 5.75, CO - 0.02, 557.5
            R = (h * h + (z1 - z0) ** 2) / (2 * (z1 - z0))
            a0 = math.asin(h / R)
            top = [
                (R * math.sin(a0 - 2 * a0 * i / m), z1 - R + R * math.cos(a0 - 2 * a0 * i / m)) for i in range(m + 1)
            ]
            hood(b, top, 0.5, -2.36, 0.02, W, 0.85)
            arc = lambda x: z1 - R + math.sqrt(R * R - x * x) - 0.42
            for s in (-1, 1):
                q = [(2.5, CO), (5.0, CO), (5.0, arc(5.0)), (3.75, arc(3.75)), (2.5, arc(2.5))]
                q = q if s > 0 else [(-x, z) for x, z in q][::-1]
                b.lod == 2 or slab(b, q, -1.72, 0, W, back=False)
        else:
            hood(b, [(5.95, CO), (0, 557.42), (-5.95, CO)], 0.42, -1.4, 0.02, W, 0.85)
            b.face([(-5.8, -0.8, CO - 0.1), (5.8, -0.8, CO - 0.1), (0, -0.8, 557.05)], W)
    with b.part('attic'):
        b.box(-X - 0.25, -0.12, CO, X + 0.25, 1.35, AT - 0.2, W)
        b.box(-X - 0.38, -0.28, AT - 0.25, X + 0.38, 1.5, AT, W, bottom=True)
        for s in (-1, 1):
            x0, x1 = sorted((s * 10.7, s * (X + 0.25)))
            b.box(x0, 0.5, CO, x1, 2.1, AT - 0.02, W)
            if b.lod < 2:
                q = lambda r, z: [(s * 11.35 + i * r, 0.75 + j * r, z) for i, j in ((-1, -1), (1, -1), (1, 1), (-1, 1))]
                b.rings(
                    [q(r, z) for r, z in ((0.5, AT - 0.02), (0.5, 558.15), (0.4, 558.25), (0.13, 561.2))], W, cap1=W
                )
                b.lathe(
                    s * 11.35, 0.75, [(0.1, 561.15), (0.22, 561.4), (0.2, 561.6), (0.08, 561.75), (0, 562.15)], W, 8
                )
                for x in (9.55, 10.6):
                    urn(b, s * x, 0.35, AT - 0.02, 2.0, W)
    with b.part('upper gable'):
        h = 5.1
        a, c = (-h, 0), (h, 0)
        P, _ = b.on_wall(a, c)
        d = 1.95
        b.wall(a, c, AT - 0.05, 564.7, W, [O(h, 558.85, 1.65, 3.35, 'arch', 0.5, DARK, frame=(0.3, 0.08))])
        b.face([(h, 0, AT), (h, d, AT), (h, d, 564.7), (h, 0, 564.7)], W)
        b.face([(-h, d, AT), (-h, 0, AT), (-h, 0, 564.7), (-h, d, 564.7)], W)
        b.face([(h, d, 560), (-h, d, 560), (-h, d, 566), (h, d, 566)], W)
        if near:
            rim(b, P, h, 2.05, 561.4, AT, 0.36, 0.12)
            b._block(P, h - 0.22, h + 0.22, 563.6, 564.6, 0.25, W)
        for x in (3.1, 4.55):
            [b.pilaster(a, c, h + s * x, 0.85, AT, 564.6, 0.2, W, 'corinthian') for s in (-1, 1)]
        way = [(-h - 0.1, d), (-h - 0.1, -0.2), (h + 0.1, -0.2), (h + 0.1, d)]
        if near:
            b.sweep(way, [(-0.25, 564.6), (0, 564.6), (0.06, 565.05), (-0.05, 565.1)], W, closed=False)
            b.cornice(way, 566.15, 0.75, 1.15, W, closed=False, dentils=0.7)
        else:
            b.sweep(
                way,
                [(-0.15, 564.6), (0, 564.6), (0, 565.5), (0.75, 565.9), (0.75, 566.15), (-0.05, 566.2)][
                    :: b.pick(1, 1, 1)
                ],
                W,
                closed=False,
                least=0,
            )
        t = [(5.98, 566.13), (0, 568.75), (-5.98, 566.13)]
        hood(b, t, 0.42, -1.0, 1.95, W, 0.7)
        b.face([(-5.8, -0.2, 566.0), (5.8, -0.2, 566.0), (0, -0.2, 568.4)], W)
        b.face([(x, 1.95, z) for x, z in t][::-1], W)
        if b.lod < 2:
            urn(b, 0, -0.35, 568.65, 1.6, W)
            [urn(b, s * 4.7, -0.35, 566.75, 1.55, W) for s in (-1, 1)]
        for s in (-1, 1):  # the scrolls
            q = [
                (h, AT - 0.03),
                (8.75, AT - 0.03),
                (8.98, 558.0),
                (8.7, 558.35),
                (8.68, 559.0),
                (8.35, 559.55),
                (7.75, 559.95),
                (7.1, 560.55),
                (6.5, 561.3),
                (6.0, 562.2),
                (5.65, 563.2),
                (5.55, 563.8),
                (h, 563.95),
            ]
            if b.lod:
                q = q[:2] + q[4:5] + q[7:8] + q[10:11] + q[12:] if b.lod == 1 else [q[0], q[1], q[7], q[12]]
            slab(b, q if s > 0 else [(-x, z) for x, z in q][::-1], 0.05, 1.0, W)
            if near:
                k = 26
                sp = []
                for i in range(k + 1):
                    t_ = i / k
                    r = 0.92 - 0.72 * t_
                    w = math.pi * 0.75 + math.tau * 1.45 * t_
                    sp.append((s * (7.72 - r * math.cos(w)), 0.05, 558.72 + r * math.sin(w)))
                b.tube(sp, 0.1, W, 5)
                b.tube(
                    [
                        (s * x, 0.05, z)
                        for x, z in ((5.45, 563.4), (5.62, 562.4), (6.1, 561.3), (6.75, 560.35), (7.1, 559.65))
                    ],
                    0.1,
                    W,
                    5,
                )


def tower(b):
    near = b.lod == 0
    lo, up = 3.3, 3.05
    walls = lambda r: [((r, -r), (r, r)), ((r, r), (-r, r)), ((-r, r), (-r, -r)), ((-r, -r), (r, -r))]
    with b.part('tower'):
        for i, (a, c) in enumerate(walls(lo)):
            b.wall(
                a,
                c,
                560.0,
                568.9,
                W,
                [O(lo, 566.35, 1.25, 1.25, 'round', 0.3, DARK, frame=(0.22, 0.08))] if i < 3 and b.lod < 2 else [],
            )
        b.sweep(
            rect(-lo, -lo, lo, lo),
            [(-0.05, 568.45), (0.12, 568.55), (0.2, 568.75), (0.5, 568.95), (0.55, 569.12), (-0.3, 569.3)],
            W,
            least=0.1,
        )
        for a, c in walls(up):
            b.wall(
                a,
                c,
                569.1,
                576.3,
                W,
                [O(up, 570.35, 1.3, 2.75, 'arch', 0.35, DARK, frame=(0.24, 0.08))] if b.lod < 2 else [],
            )
            P, l = b.on_wall(a, c)
            ends = (0.33, l - 0.33)
            if b.lod == 2:
                b.face(
                    [
                        P(up + 2.6 * math.cos(math.tau * i / 8), 576.35 + 2.6 * math.sin(math.tau * i / 8), 0.1)
                        for i in range(8)
                    ],
                    'black',
                )
                continue
            for u in ends:
                b.pilaster(a, c, u, 0.85, 569.75, 575.7, 0.17, W, 'corinthian')
            if near:
                for u in ends:
                    b._block(P, u - 0.5, u + 0.5, 569.1, 569.75, 0.24, W)
                b._block(P, up - 0.75, up + 0.75, 570.15, 570.35, 0.18, W)
            n = b.pick(14, 6)
            at = lambda r, d, i: P(up + r * math.cos(math.pi * i / n), 576.3 + r * math.sin(math.pi * i / n), d)
            sec = (
                [(2.2, 0.1), (2.3, 0.22), (2.52, 0.26), (2.6, 0.5), (2.82, 0.6), (2.86, 0.68)]
                if near
                else [(2.2, 0.1), (2.86, 0.68)]
            )
            for (r, d), (q, e) in zip(sec, sec[1:]):
                [b.face([at(r, d, i), at(q, e, i), at(q, e, i + 1), at(r, d, i + 1)], W) for i in range(n)]
            for i in range(n):
                b.face([at(2.86, 0.68, i), at(2.86, -1.9, i), at(2.86, -1.9, i + 1), at(2.86, 0.68, i + 1)], CU)
            z = 576.35
            ring_face(b, P, up, z, 0, 2.2, 0.12, 'black')
            if near:
                b.rings(
                    [
                        [
                            P(up + r * math.cos(math.tau * i / 40), z + r * math.sin(math.tau * i / 40), d)
                            for i in range(40)
                        ]
                        for r, d in ((2.24, 0), (2.24, 0.16), (2.12, 0.16), (2.12, 0.12))
                    ],
                    'gold',
                )
                ring_face(b, P, up, z, 1.42, 1.48, 0.14, 'gold')
                numerals(b, P, up, z, 1.56, 2.04, 0.14, 'gold')
                star(b, P, up, z, 0.24, 0.24, 'gold')
            hand(b, P, up, z, 328, -0.7, 1.85, 0.07 if near else 0.12, 0.18)
            hand(b, P, up, z, 164, -0.75, 1.15, 0.08 if near else 0.12, 0.21)
        for i in range(4):  # the cornice runs round the corners and ends at the arches over the dials
            with b.at(turn=90 * i):
                b.sweep(
                    [(up, 2.55), (up, up), (2.55, up)],
                    [
                        (-0.05, 575.7),
                        (0.2, 575.7),
                        (0.24, 575.95),
                        (0.55, 576.1),
                        (0.66, 576.2),
                        (0.68, 576.32),
                        (0, 576.4),
                    ][:: b.pick(1, 2, 3)],
                    W,
                    closed=False,
                    least=0,
                )


def spire(b):
    near = b.lod == 0
    R2 = math.sqrt(2)

    def eight(a, d, z):
        """An octagon with its sides at a (axes) and d (diagonals); d = a√2 is a square."""
        k = min(a, d * R2 - a)
        return [(x, y, z) for x, y in ((a, -k), (a, k), (k, a), (-k, a), (-a, k), (-a, -k), (-k, -a), (k, -a))]

    with b.part('dome'):
        for i in range(4):  # the skirts over the corners, between the arches of the dials
            lv = [
                (3.7, 3.7, 576.32),
                (3.5, 3.0, 576.75),
                (3.3, 2.53, 577.25),
                (3.12, 2.13, 577.75),
                (3.02, 1.74, 578.3),
                (2.96, 1.43, 579.0),
            ]
            R = []
            for a, c, z in lv[:: b.pick(1, 5, 5)]:
                e = math.sqrt(2.86**2 - (z - 576.3) ** 2) - 0.12
                o = (min(a, a + c - e), e)
                q = (a, max(c, e))
                R.append([(*o, z), (*q, z), (q[1], q[0], z), (o[1], o[0], z)])
            with b.at(turn=90 * i):
                b.rings(R, CU, 25, closed=False)
        p = [
            (2.9, 3.0, 577.0),
            (2.96, 3.1, 579.0),
            (2.85, 2.87, 579.8),
            (2.68, 2.68, 580.7),
            (2.5, 2.5, 581.5),
            (2.28, 2.28, 582.15),
            (2.0, 2.0, 582.7),
            (1.55, 1.55, 583.0),
        ]
        p = p if near else p[1::2] + p[-1:] if b.lod == 1 else [p[0], p[1], p[4], p[-1]]
        b.rings([eight(*q) for q in p], CU, 25, cap1=CU)
    ring = lambda r, z: eight(r, r, z)
    with b.part('lantern'):
        b.rings(
            [ring(r, z) for r, z in ((1.38, 582.9), (1.28, 583.1), (1.28, 583.95), (1.42, 584.05), (1.42, 584.25))][
                :: b.pick(1, 2, 4)
            ],
            CU,
            cap1=CU if b.lod < 2 else None,
        )
        if b.lod == 2:
            b.rings([ring(1.42, 584.25), ring(1.3, 586.3)], DARK)
        else:
            for i in range(8):
                t = math.pi / 8 + math.tau * i / 8
                x, y = 1.24 * math.cos(t), 1.24 * math.sin(t)
                b.rings(
                    [
                        [
                            (
                                x + 0.13 * math.cos(t + math.pi / 4 + math.pi / 2 * j) * R2,
                                y + 0.13 * math.sin(t + math.pi / 4 + math.pi / 2 * j) * R2,
                                z,
                            )
                            for j in range(4)
                        ]
                        for z in (584.2, 586.5)
                    ],
                    CU,
                )
        b.rings(
            [ring(r, z) for r, z in ((1.3, 586.3), (1.34, 586.85), (1.7, 587.05), (1.72, 587.15))][:: b.pick(1, 3, 3)],
            CU,
            cap0=CU if b.lod < 2 else None,
        )
        q = [
            (1.72, 587.15),
            (1.5, 587.35),
            (1.27, 587.75),
            (1.08, 588.3),
            (0.92, 588.9),
            (0.76, 589.7),
            (0.62, 590.8),
            (0.48, 592.2),
            (0.34, 594.2),
            (0.2, 597.0),
            (0.07, 600.2),
        ]
        b.rings(
            [ring(r, z) for r, z in (q if near else q[::2] if b.lod == 1 else [q[0], q[3], q[6], q[10]])],
            CU,
            cap1=CU if b.lod < 2 else None,
        )
        b.ball(0, 0, 600.35, 0.22, 'gold', 10)
        b.lathe(0, 0, [(0.04, 600.4), (0.03, 601.05), (0, 601.1)], 'gold', 5)
    if b.lod == 2:
        return
    for i in range(4):
        with b.at(turn=90 * i), b.part('ornament'):
            urn(b, 0, -3.4, 579.1, 1.15, W)
            if near:  # the dragons that spout the water
                b.beam((3.4, 3.4, 576.3), (4.3, 4.3, 576.42), 0.2, 0.2, CU)
                b.hull(
                    [
                        (4.2, 4.2, 576.3),
                        (4.2, 4.2, 576.75),
                        (4.35, 4.15, 576.5),
                        (4.15, 4.35, 576.5),
                        (4.62, 4.62, 576.42),
                        (4.6, 4.6, 576.6),
                    ],
                    CU,
                )
