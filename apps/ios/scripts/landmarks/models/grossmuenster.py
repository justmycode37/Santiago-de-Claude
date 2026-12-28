"""Grossmünster, Zürich: Romanesque minster of the 12th and early 13th century, its towers with the late Gothic belfries of 1487 and the neo-Gothic octagons
and domes of 1787, the red ridge turret over the choir.

Measured: swissSURFACE3D 2024 (roofs, cornices, domes, turret to about 5 cm), swissBUILDINGS3D 3.0, SWISSIMAGE 2025. Windows, lesenes and arches were read off
photos straightened onto the walls (views/grossmuenster.json has their addresses, authors and licences). Not seen: the clerestory on the north side of the choir,
the north aisle east of x = 30, where the school of 1850 stands against it. The whirls of the tower parapets are plain round panels.
Frame: x = 0 the west front, x along the nave to the choir, y = 0 its ridge, y towards Zwingliplatz (north)."""

import math
import numpy as np
from shapely.geometry import LineString, Polygon
from kit.build import Opening as O, ngon, offset, rect

S, R = 'molasse', 'tile-brown'
FOOT, STRING, SECOND, BELFRY, UPPER, TOP = 413.0, 424.65, 432.0, 440.95, 449.6, 456.0
XE, XC, XG = 34.9, 45.6, 54.55  # east ends of the aisles, the nave and the choir
TX, TY, H = 3.77, 8.95, 3.78  # the towers: middle, half their width


IGNORE = [(29.0, 9.0, 40.5, 25.5, 'the school of 1850 with its own roof, built against the north aisle')]


def build(b):
    for s in (-1, 1):
        tower(b, s)
        aisle(b, s)
        nave(b, s)
    west(b)
    choir(b)
    chapel(b)
    portal(b)
    turret(b)


def deep(u, z, w, h, iw, shape='arch', foot=0.25, glass='glass', depth=0.5):
    """A window in a splayed reveal: a deep niche with the narrower pane in its back."""
    d = (w - iw) / 2
    return O(
        u,
        z,
        w,
        h,
        shape,
        depth,
        glass,
        sill=None,
        lights=[O(u, z + foot, iw, h - foot - d * (1.0 if shape == 'arch' else 1.3), shape, 0.12, glass)],
        plate=depth - 0.12,
    )


def frieze(b, a, c, u0, u1, z, pitch=0.85, h=0.95, out=0.17):
    """A row of little blind arches hanging under a string course whose foot is at z."""
    if b.lod:
        return
    P, l = b.on_wall(a, c)
    n = max(2, round((u1 - u0) / pitch))
    s = (u1 - u0) / n
    r = s / 2 - 0.09
    zc = z - h
    foot = z - h
    pts = [(u0, foot)]
    for i in range(n):
        m = u0 + (i + 0.5) * s
        arc = [(m - r * math.cos(math.pi * k / 4), zc + r * math.sin(math.pi * k / 4)) for k in range(5)]
        pts += arc
    pts += [(u1, foot)]
    b.face([P(u, q, out) for u, q in pts] + [P(u1, z, out), P(u0, z, out)], S)
    for (u, q), (v, w) in zip(pts, pts[1:]):
        b.face([P(u, q, 0), P(v, w, 0), P(v, w, out), P(u, q, out)], S)


def string(b, path, z, closed=False, out=0.32, h=0.42):
    b.sweep(
        path,
        [(-0.05, z - h), (0.1, z - h), (out * 0.75, z - h * 0.45), (out, z - 0.1), (out, z - 0.05), (-0.05, z + 0.03)],
        S,
        closed=closed,
        least=0.3,
    )


# --- the towers


def tower(b, s):
    with b.at(TX, s * TY), b.part('tower'):
        q = rect(-H + 0.2, -H + 0.2, H - 0.2, H - 0.2)
        full = rect(-H, -H, H, H)
        sides = [(q[i], q[(i + 1) % 4]) for i in range(4)]
        l = 2 * H - 0.4
        m = l / 2
        # which sides are free: 0 south, 1 east, 2 north, 3 west (the inner one is hidden by the nave's west bay below 441)
        out = 0 if s < 0 else 2
        slit = lambda z, h=1.7: O(m, z, 0.42, h, 'arch', 0.4)
        for i, (a, c) in enumerate(sides):
            ops = []
            if i == 3:
                ops = [deep(m, 421.4, 1.15, 2.6, 0.5), slit(428.2), slit(434.4)]
            if i == out:
                ops = [deep(m, 420.4, 1.3, 3.3, 0.6), slit(427.6, 1.9)] + (
                    [slit(433.4, 1.8)] if s < 0 else [slit(434.4)]
                )
            big = [deep(m, 441.95, 3.5, 6.0, 1.75, 'pointed', 0.1, 'dark', 0.75)]
            small = [deep(m, 450.75, 2.6, 4.15, 1.45, 'pointed', 0.1, 'glass', 0.6)]
            b.wall(a, c, FOOT, BELFRY - 0.3, S, ops if b.lod < 2 else [])
            if b.lod == 2:
                if i != (0 if s > 0 else 2):
                    P, _ = b.on_wall(a, c)
                    [
                        b.face([P(m - w, z0, 0.35), P(m + w, z0, 0.35), P(m + w, z1, 0.35), P(m - w, z1, 0.35)], 'dark')
                        for w, z0, z1 in ((0.95, 442, 447.4), (0.8, 450.8, 454.4))
                    ]
                continue
            b.wall(a, c, BELFRY - 0.3, UPPER - 0.3, S, big)
            b.wall(a, c, UPPER - 0.3, TOP - 0.2, S, small)
            if b.lod == 0:  # tracery: a middle post and two pointed lights under a cross of ribs
                P, _ = b.on_wall(a, c)
                for z0, zs, w in ((442.1, 445.1, 1.75), (450.9, 452.6, 1.45)):
                    d = -0.72 if w > 1.5 else -0.57
                    b._block(lambda u, z, o=0.0, P=P, d=d: P(u, z, o + d), m - 0.08, m + 0.08, z0, zs + 0.9, 0.12, S)
                    for k in (-1, 1):
                        for (u, z), (v, y) in (
                            ((k * w * 0.5, zs), (k * w * 0.25, zs + 0.62)),
                            ((k * w * 0.25, zs + 0.62), (0, zs)),
                        ):
                            b.beam(P(m + u, z, d + 0.06), P(m + v, y, d + 0.06), 0.1, 0.12, S, caps=False)
            if b.lod < 2:
                b.block(a, c, m - 1.95, m + 1.95, BELFRY - 0.05, BELFRY + 0.98, 0.3, S)
                b.block(a, c, m - 1.45, m + 1.45, UPPER - 0.05, UPPER + 0.95, 0.3, S)
                for u in (0.0, l - 1.0):  # corner lesenes; above them the ribbed corner piers with their ogee gables
                    b.block(a, c, u, u + 1.0, FOOT, BELFRY - 0.4, 0.2, S)
                    for z0, z1 in ((BELFRY, 448.35), (UPPER, 454.9)):
                        b.block(a, c, u, u + 1.0, z0, z1 + 0.6, 0.13, S)
                        P, _ = b.on_wall(a, c)
                        if b.lod == 0:
                            for d in (0.02, 0.41, 0.8):
                                b.block(a, c, u + d, u + d + 0.18, z0, z1 - 0.3, 0.27, S)
                            b.hull(
                                [
                                    P(u + e, z, o)
                                    for o in (0.1, 0.42)
                                    for e, z in (
                                        (-0.05, z1 - 0.35),
                                        (1.05, z1 - 0.35),
                                        (0.72, z1 - 0.05),
                                        (0.28, z1 - 0.05),
                                        (0.5, z1 + 0.5),
                                    )
                                ],
                                S,
                            )
                            if s < 0 and z0 == BELFRY:
                                b.block(a, c, u - 0.05, u + 1.05, 444.35, 444.65, 0.42, S)
            for z, p in ((STRING, 0.9), (SECOND, 0.9), (BELFRY, 0.9), (UPPER, 0.8), (TOP, 0.8)):
                if z <= SECOND and i == (2 if s < 0 else 0):
                    continue
                frieze(
                    b, a, c, 1.02, l - 1.02, z - (0.42 if z < BELFRY else 0.5), p, 0.85 if z <= BELFRY else 0.6, 0.18
                )
        for z in (STRING, SECOND)[: b.pick(2, 2, 0)]:
            string(b, full, z, True)
        for z, o in ((BELFRY, 0.42), (UPPER, 0.5), (TOP, 0.48)) if b.lod < 2 else ():
            b.sweep(
                full,
                [
                    (-0.25, z - 0.52),
                    (0.05, z - 0.5),
                    (0.12, z - 0.35),
                    (o * 0.75, z - 0.2),
                    (o, z - 0.14),
                    (o, z - 0.04),
                    (-0.25, z + 0.06),
                ],
                S,
                least=0.12,
            )
        if b.lod == 2:
            b.prism(offset(full, 0.1), BELFRY - 0.4, TOP, S, bottom=True)
            b.prism(offset(full, 0.45), TOP - 0.5, TOP, S, bottom=True)
        parapet(b, full)
        crown(b)
        if s < 0:
            charlemagne(b)


def parapet(b, full):
    z0, z1 = TOP, 458.0
    p = offset(full, 0.02)
    q = offset(full, -0.3)
    if b.lod == 2:
        b.prism(p, z0 - 0.1, z1 - 0.6, S)
        return
    b.flat(q, 456.62, 'gravel')
    if b.lod == 1:
        b.prism(Polygon(p).difference(Polygon(q)), z0 - 0.05, z1, S)
        return
    for i in range(4):
        a, c = p[i], p[(i + 1) % 4]
        l = math.dist(a, c)
        k = (l - 1.9) / 5
        rings = [O(0.95 + k * (j + 0.5), z0 + 0.5, 1.0, 1.0, 'round', 0.14, S) for j in range(5)] if b.lod == 0 else []
        b.wall(a, c, z0 - 0.05, z1 - 0.15, S, rings)
        b.wall(q[(i + 1) % 4], q[i], z0 + 0.5, z1 - 0.15, S)
        x, y = a
        b.box(
            x - (0.09 if x < 0 else 0.76),
            y - (0.09 if y < 0 else 0.76),
            z0,
            x + (0.76 if x < 0 else 0.09),
            y + (0.76 if y < 0 else 0.09),
            z1 + 0.05,
            S,
        )
        x, y = (v - math.copysign(0.33, v) for v in a)
        b.hull([(x + d, y + e, z1 + 0.04) for d in (-0.46, 0.46) for e in (-0.46, 0.46)] + [(x, y, z1 + 0.28)], S)
    b.sweep(p, [(0.0, z1 - 0.2), (0.09, z1 - 0.18), (0.09, z1), (-0.41, z1), (-0.41, z1 - 0.18), (-0.3, z1 - 0.2)], S)


def crown(b):
    """The octagon with its ogee gables, the dome, and the gilt crown at its tip."""
    p = ngon(0, 0, 5.45, 8)
    W = 'limestone'
    rr = 2.95
    if b.lod == 2:
        b.rings([[(x * k, y * k, z) for x, y in p] for k, z in ((1.06, 456), (1.06, 464.6), (0.98, 467.5))], W, 30)
        b.rings(
            [[(x * k, y * k, z) for x, y in p] for k, z in ((0.94, 467.5), (0.8, 470.0), (0.06, 472.6))], 'zinc', 30
        )
        return
    for i in range(8):
        a, c = p[i], p[(i + 1) % 8]
        l = math.dist(a, c)
        u = l / 2
        P, _ = b.on_wall(a, c)
        b.wall(a, c, 456.5, 467.45, W, [O(u, 456.7, 1.62, 8.3, 'pointed', 0.42, W)])
        if b.lod == 0:
            b.face(
                [
                    P(u - 0.48, 461.5, -0.38),
                    P(u + 0.48, 461.5, -0.38),
                    P(u + 0.48, 463.6, -0.38),
                    P(u - 0.48, 463.6, -0.38),
                ],
                'aluminium',
            )
            for k in (-1, 1):  # the ogee over the arch
                pts = [(k * 1.0, 462.6), (k * 0.93, 463.7), (k * 0.6, 464.75), (k * 0.2, 465.6), (0, 466.35)]
                for (u0, z0), (u1, z1) in zip(pts, pts[1:]):
                    b.beam(P(u + u0, z0, 0.14), P(u + u1, z1, 0.14), 0.42, 0.28, W, caps=False)
                b.beam(P(u + k * 0.98, 466.75, 0.02), P(u - k * 0.98, 467.2, 0.02), 0.12, 0.1, W, caps=False)
            b.block(a, c, 0, l, 466.45, 466.65, 0.1, W)
        x, y = a
        k = 1.045
        b.lathe(x * k, y * k, [(0.33, 456.5), (0.33, 463.4), (0.3, 464.2), (0.0, 465.7)], W, 6, 30)
        b.hull(
            [
                (x * k + d * y * 0.05 + 0, y * k - d * x * 0.05, z)
                for d in (-1, 1)
                for k, z in ((1.0, 463.6), (1.12, 463.6), (1.0, 467.3), (1.04, 467.3))
            ],
            W,
        )
    b.flat(p, 467.44, W)
    b.sweep(p, [(-0.05, 467.3), (0.1, 467.32), (0.16, 467.5), (0.16, 467.6), (-0.4, 467.68)], W)
    prof = [
        (2.5, 467.62),
        (2.5, 468.35),
        (2.42, 469.2),
        (2.2, 470.1),
        (1.8, 470.95),
        (1.32, 471.6),
        (0.75, 472.1),
        (0.34, 472.4),
        (0.2, 472.8),
        (0.13, 473.6),
    ]
    prof = prof if b.lod == 0 else prof[::2] + prof[-1:]
    b.rings([[(x / 2.725 * r, y / 2.725 * r, z) for x, y in p] for r, z in prof], 'zinc', 20)
    if b.lod == 0:
        b.lathe(
            0,
            0,
            [(0.1, 473.5), (0.09, 474.4), (0.24, 474.55), (0.24, 474.75), (0.08, 474.9), (0.06, 475.45), (0, 475.5)],
            'gold',
            8,
        )
        for i in range(8):
            t = math.tau * (i + 0.5) / 8
            x, y = math.cos(t), math.sin(t)
            b.hull(
                [
                    (x * r + e * y, y * r - e * x, z)
                    for e in (-0.09, 0.09)
                    for r, z in ((0.5, 473.6), (0.56, 473.6), (0.62, 474.1), (0.56, 474.75), (0.5, 474.4))
                ],
                'gold',
            )
            b.beam((0, 0, 473.75), (x * 0.52, y * 0.52, 473.75), 0.06, 0.06, 'gold', caps=False)


def charlemagne(b):
    """Karl the Great, seated on a bracket on the south side of the south tower, under a canopy."""
    if b.lod == 2:
        return
    y = -H
    b.hull(
        [
            (x, yy, z)
            for x, yy, z in (
                (-1.0, y, 437.12),
                (1.0, y, 437.12),
                (-1.0, y - 1.35, 437.12),
                (1.0, y - 1.35, 437.12),
                (-1.0, y - 1.35, 436.8),
                (1.0, y - 1.35, 436.8),
                (-0.3, y, 435.7),
                (0.3, y, 435.7),
            )
        ],
        S,
    )
    b.statue(0, y - 0.45, 437.1, 2.9, 'bronze', 180, seated=True)
    b.box(-0.95, y - 0.85, 440.4, 0.95, y, 441.95, S, bottom=True)


# --- west front between the towers


def west(b):
    x, y = 0.15, TY - H
    a, c = (x, y + 0.1), (x, -y - 0.1)
    l = 2 * y + 0.2
    m = l / 2
    big = O(m, 428.35, 3.9, 7.1, 'arch', 0.7, sill=None, lights=[O(m, 428.55, 3.0, 6.4, 'arch', 0.3)], plate=0.35)
    with b.part('west front'):
        b.wall(a, c, FOOT, 436.9, S, [big] + [deep(m + d, 420.1, 1.75, 3.55, 1.05) for d in (-2.35, 2.35)])
        for v0, v1 in ((0, m - 2.15), (m + 2.15, l)):
            P, _ = b.on_wall(a, c)
            string(b, [P(v0, 0)[:2], P(v1, 0)[:2]], SECOND)
            frieze(b, a, c, v0 + 0.3, v1 - 0.1, SECOND - 0.42)
        string(b, [a, c], STRING)
        frieze(b, a, c, 0.3, l - 0.3, STRING - 0.42)
        frieze(b, a, c, 0.3, l - 0.3, 436.6)
        if b.lod == 0:
            P, _ = b.on_wall(a, c)
            g = Polygon(O(m, 428.55, 3.0, 6.4, 'arch').outline(0, 12))  # the lattice of the great window
            for k in range(-9, 16):
                for s in (-1, 1):
                    q = LineString([(m - 3 * s, 426 + k * 0.98), (m + 3 * s, 426 + k * 0.98 + 5.6)]).intersection(g)
                    if not q.is_empty and q.length > 0.2:
                        (u0, z0), (u1, z1) = q.coords[0], q.coords[-1]
                        b.beam(P(u0, z0, -0.5), P(u1, z1, -0.5), 0.17, 0.22, S, caps=False)
            for d in (-2.35, 2.35):
                b.block(a, c, m + d - 0.35, m + d + 0.35, 430.75, 431.05, 0.5, S)
                b.statue(x - 0.3, -d, 431.05, 1.75, S, 270)
        b.hull(
            [
                (-0.72, -y - 0.05, 437.0),
                (-0.72, y + 0.05, 437.0),
                (-0.72, -y - 0.05, 437.22),
                (-0.72, y + 0.05, 437.22),
                (7.9, -y - 0.05, 437.0),
                (7.9, y + 0.05, 437.0),
                (7.9, -y - 0.05, 441.0),
                (7.9, y + 0.05, 441.0),
            ],
            R,
        )
        b.wall((7.65, 3.7), (7.65, -3.7), 440.4, 440.41, 'slate', [], gable=[(7.4, 440.41), (3.7, 444.15)])
        if b.lod == 0:
            b.box(7.5, -0.35, 441.8, 7.7, 0.35, 443.2, 'dark')


# --- aisles

STRIPS = {
    -1: [(12.1, 14.0), (17.6, 18.9), (22.9, 24.3), (28.2, 29.6), (33.7, 34.9)],
    1: [(12.5, 13.7), (17.8, 19.0), (22.8, 24.0), (28.0, 29.2)],
}


def aisle(b, s):
    x0, x1, w = 2 * H - 0.1, XE if s < 0 else 34.5, 12.47
    y = s * w
    a, c = ((x0, y), (x1, y)) if s < 0 else ((x1, y), (x0, y))
    u = lambda x: abs(x - a[0])
    e = 429.35
    st = STRIPS[s]
    with b.part('aisle'):
        up = [10.2, 15.8, 21.1, 26.2, 31.5] if s < 0 else [10.2, 15.4, 20.5, 25.4, 30.4]
        ops = [deep(u(x), 425.95, 1.5, 3.0, 0.9) for x in up]
        dz = 0 if s < 0 else 0.8
        ops += [
            deep(u(x), 420.2 + dz, 1.55, 3.6 - dz * 0.4, 0.95)
            for x in (up if s < 0 else up[3:])
            if not (s < 0 and x == 15.8)
        ]
        if s < 0:
            ops += [
                O(
                    u(15.8),
                    421.85,
                    1.55,
                    1.55,
                    'round',
                    0.5,
                    lights=[O(u(15.8), 422.1, 0.95, 0.95, 'round', 0.12)],
                    plate=0.35,
                ),
                O(
                    u(15.8),
                    414.9,
                    3.0,
                    6.1,
                    'arch',
                    0.9,
                    foot=True,
                    lights=[O(u(15.8), 415.0, 1.7, 3.6, 'rect', 0.2, 'dark')],
                    plate=0.6,
                ),
            ]
        b.wall(a, c, FOOT, e + 0.11, S, ops)
        string(b, [a, c], STRING)
        d = sorted(tuple(sorted((u(p), u(q)))) for p, q in st)
        edges = [0.3] + [v for t in d for v in t] + [u(c[0])]
        for v0, v1 in zip(edges[::2], edges[1::2]):
            if v1 - v0 > 1:
                frieze(b, a, c, v0 + 0.02, v1 - 0.02, STRING - 0.42)
        if b.lod < 2:
            for v0, v1 in d:
                b.block(a, c, v0, v1, FOOT, e - 0.15, 0.24, S)
            if s < 0:
                b.block(a, c, u(15.8) - 1.75, u(15.8) + 1.75, 421.35, 421.6, 0.2, S)
        string(b, [a, c], e - 0.1, h=0.35, out=0.36)
        prof = [(s * 6.0, 432.02), (s * 13.3, 429.42), (s * 13.3, 429.22), (s * 6.0, 431.6)]
        x1 += 0.25 if s < 0 else 0.08
        roof(b, x0 - 0.05, x1, prof, s)
        if s < 0:
            b.face([(XE, -12.47, 424.0), (XE, -5.9, 427.5), (XE, -5.9, 431.9), (XE, -12.47, 429.5)], S)
        else:
            b.face([(34.5, 5.9, FOOT), (34.5, 12.47, FOOT), (34.5, 12.47, 429.5), (34.5, 5.9, 431.9)], S)


def roof(b, x0, x1, prof, s, mat=R):
    """A sloping slab of cross-section [(y, z)] between x0 and x1."""
    q = prof if s > 0 else prof[::-1]
    n = len(q)  # clockwise seen from the east
    for i in range(n):
        (y, z), (v, w) = q[i], q[(i + 1) % n]
        b.face([(x0, y, z), (x1, y, z), (x1, v, w), (x0, v, w)], mat)
    b.face([(x1, y, z) for y, z in q[::-1]], mat)
    b.face([(x0, y, z) for y, z in q], mat)


# --- nave and choir


def nave(b, s):
    y = s * 6.07
    x0, x1 = 2 * H - 0.1, XC
    a, c = ((x0, y), (x1, y)) if s < 0 else ((x1, y), (x0, y))
    u = lambda x: abs(x - a[0])
    e = 437.35
    with b.part('nave'):
        b.wall(
            a,
            c,
            427.0 if s < 0 else FOOT,
            e + 0.56,
            S,
            [deep(u(x), 431.9, 1.75, 3.65, 1.15) for x in (16.8, 19.2, 28.3, 30.5)]
            + [deep(u(39.3), 431.3 if s < 0 else 433.4, 1.5, 3.9 if s < 0 else 1.9, 0.9)],
        )
        st = [(12.8, 13.9), (23.1, 24.1), (34.1, 35.1), (44.5, XC)]
        d = sorted(tuple(sorted((u(p), u(q)))) for p, q in st)
        edges = [0.05] + [v for t in d for v in t] + [u(c[0])]
        if b.lod < 2:
            [b.block(a, c, v0, v1, 427.5, e - 0.6, 0.14, S) for v0, v1 in d]
        for v0, v1 in zip(edges[::2], edges[1::2]):
            if v1 - v0 > 1:
                frieze(b, a, c, v0 + 0.02, v1 - 0.02, e - 0.65, 0.8)
        string(b, [a, c], e - 0.25)
        roof(
            b,
            x0 - 0.05,
            XC + 0.3,
            [(0, 444.27), (s * 5.4, 438.78), (s * 7.25, 437.45), (s * 7.25, 437.2), (s * 5.3, 438.4), (0, 443.7)],
            s,
        )
        for x in (14.6, 26.2, 38.3) if s > 0 else (18.2, 28.3):  # the flat dormers
            if b.lod < 2:
                b.hull(
                    [
                        (x + d, s * yy, z)
                        for d in (-0.95, 0.95)
                        for yy, z in ((5.75, 438.0), (5.75, 439.62), (2.9, 441.25), (2.9, 440.5))
                    ],
                    R,
                )
                b.box(x - 0.75, s * 5.7, 438.75, x + 0.75, s * 5.82, 439.4, 'dark')
        if s < 0:
            b.face([(XC, -6.07, 427), (XC, -4.9, 427), (XC, -4.9, 438.9), (XC, -6.07, 438.0)], S)
        else:
            b.face([(XC, 5.05, FOOT), (XC, 6.07, FOOT), (XC, 6.07, 438.0), (XC, 5.05, 438.9)], S)


def choir(b):
    y0, y1 = -4.95, 5.1
    x0 = XC - 0.1
    g = lambda y: 444.38 - 1.009 * abs(y)
    m = 0.05
    with b.part('choir'):
        b.wall((x0, y0), (XG, y0), FOOT, g(y0) - 0.15, S, [deep(52.6 - x0, 417.0, 1.1, 2.0, 0.5)])
        b.wall((XG, y1), (x0, y1), FOOT, g(y1) - 0.15, S)
        a, c = (XG, y0), (XG, y1)
        u = lambda y: y - y0
        l = y1 - y0
        ops = [
            deep(u(-2.25), 423.15, 1.35, 9.1, 0.9),
            O(u(m), 423.15, 2.25, 10.0, 'arch', 0.6, lights=[O(u(m), 423.3, 1.4, 9.2, 'arch', 0.12)], plate=0.45),
            deep(u(2.4), 423.15, 1.35, 9.1, 0.9),
        ]
        ops += [deep(u(v), 417.1, 1.3, 1.95, 0.6) for v in (-2.4, 0.3)] + [
            O(u(0.15), 437.9, 0.75, 2.3, 'rect', 0.35, 'dark'),
            O(u(m), 441.95, 0.24, 1.15, 'rect', 0.25, 'dark'),
        ]
        b.wall(a, c, FOOT, g(y0) - 0.05, S, ops, gable=[(l, g(y1) - 0.05), (u(0), g(0) - 0.05)])
        if b.lod == 0:
            b.box(XG - 0.05, m - 0.55, 442.45, XG + 0.02, m + 0.55, 442.7, 'dark')
        for z, v0, v1 in ((423.1, 1.15, l - 1.0), (436.25, 1.0, l - 0.35)):
            P, _ = b.on_wall(a, c)
            string(b, [P(v0, 0)[:2], P(v1, 0)[:2]], z, out=0.24, h=0.32)
            frieze(b, a, c, v0, v1, z - 0.32, 0.85, 0.85)
        if b.lod < 2:
            for v0, v1 in ((0, 1.15), (l - 1.0, l)):
                b.block(a, c, v0, v1, FOOT, 435.9, 0.12, S)
            for v in (3.9, 6.75):
                b.block(a, c, v - 0.12, v + 0.12, 417, 422.3, 0.16, S)
        for s in (-1, 1):
            roof(b, XC, XG + 0.35, [(0, 444.4), (s * 5.72, 438.62), (s * 5.72, 438.4), (0, 443.95)], s)


# --- the chapel south of the choir with its apse


def chapel(b):
    x0, x1, y = XE - 0.05, 49.1, -12.47
    a, c = (x0, y), (x1, y)
    f = lambda yy: 424.62 + (yy + 13.3) * 0.533
    with b.part('chapel of the apostles'):
        b.wall(
            a,
            c,
            FOOT,
            424.82,
            S,
            [deep(36.6 - x0, 419.0, 1.7, 4.4, 1.05, 'pointed')]
            + [deep(x - x0, 421.1, 0.95, 1.5, 0.55, 'rect') for x in (41.6, 46.2)],
        )
        if b.lod < 2:
            [b.block(a, c, p - x0, q - x0, FOOT, 424.3, 0.22, S) for p, q in ((38.3, 39.6), (43.3, 44.4), (47.9, x1))]
        for p, q in ((XE + 0.1, 38.3), (39.6, 43.3), (44.4, 47.9)):
            frieze(b, a, c, p - x0, q - x0, 423.85, 0.75)
        string(b, [a, c], 424.35)
        b.face([(x1, y, FOOT), (x1, -4.9, FOOT), (x1, -4.9, f(-4.9) - 0.05), (x1, y, f(y) - 0.05)], S)
        roof(b, x0, x1 + 0.35, [(-4.9, f(-4.9)), (-13.3, f(-13.3)), (-13.3, f(-13.3) - 0.2), (-4.9, f(-4.9) - 0.4)], -1)
        r = 3.2
        cy = -8.6
        L = math.pi * r
        P = b.bow(
            x1, cy, r, -90, 90, FOOT, 421.95, S, [deep(L / 2, 417.4, 0.95, 2.9, 0.42)] if b.lod < 2 else [], step=0.9
        )
        if b.lod == 0:  # its arches
            n = 13
            for i in range(n):
                m = (i + 0.5) * L / n
                q = [(m - 0.29 * math.cos(math.pi * k / 4), 421.0 + 0.29 * math.sin(math.pi * k / 4)) for k in range(5)]
                w = L / n / 2
                b.face(
                    [
                        P(m - w, 420.8, 0.14),
                        P(m - 0.29, 420.8, 0.14),
                        *[P(u, z, 0.14) for u, z in q],
                        P(m + 0.29, 420.8, 0.14),
                        P(m + w, 420.8, 0.14),
                        P(m + w, 421.75, 0.14),
                        P(m - w, 421.75, 0.14),
                    ],
                    S,
                )
                pts = [(m - w, 420.8), (m - 0.29, 420.8), *q, (m + 0.29, 420.8), (m + w, 420.8)]
                for (u, z), (v, zz) in zip(pts, pts[1:]):
                    b.face([P(u, z, 0), P(v, zz, 0), P(v, zz, 0.14), P(u, z, 0.14)], S)
        k = b.pick(16, 8, 5)
        ring = lambda q, z: [
            (x1 - 0.02 + q * math.sin(math.pi * i / k), cy - q * math.cos(math.pi * i / k), z) for i in range(k + 1)
        ]
        e, i = ring(3.52, 422.12), ring(3.52, 421.9)
        apex = (x1 - 0.02, cy, 424.95)
        for j in range(k):
            b.face([e[j], e[j + 1], apex], R)
            b.face([i[j], i[j + 1], e[j + 1], e[j]], R)
            b.face([(x1 - 0.02, cy, 421.9), i[j + 1], i[j]], R)
        if b.lod == 0:
            b.bow(x1, cy, r + 0.18, -90, 90, FOOT, 416.1, S, [], step=0.9)
            [
                b.face(
                    [
                        P(L * j / 12, 416.1, 0.18),
                        P(L * (j + 1) / 12, 416.1, 0.18),
                        P(L * (j + 1) / 12, 416.3, 0),
                        P(L * j / 12, 416.3, 0),
                    ],
                    S,
                )
                for j in range(12)
            ]


# --- the north portal


def portal(b):
    x0, x1, y0, y = 9.6, 21.55, 12.4, 14.35
    m = 15.75
    with b.part('north portal'):
        a, c = (x1, y), (x0, y)
        u = x1 - m
        if b.lod == 2:
            b.box(x0, y0, FOOT, x1, y, 425.4, S)
            [b.box(p, y, FOOT, p + 1.5, 14.9, 425.4, S) for p in (x0, x1 - 1.5)]
            P, _ = b.on_wall(a, c)
            b.face(
                [
                    P(u - 1.9, FOOT, 0.02),
                    P(u + 1.9, FOOT, 0.02),
                    P(u + 1.9, 422, 0.02),
                    P(u, 424.2, 0.02),
                    P(u - 1.9, 422, 0.02),
                ],
                'dark',
            )
            return
        b.wall(
            a,
            c,
            FOOT,
            425.0,
            S,
            [
                O(
                    u,
                    417.6,
                    4.7,
                    6.8,
                    'arch',
                    0.9,
                    S,
                    foot=True,
                    lights=[O(u, 417.6, 3.6, 6.2, 'arch', 0.5, S)],
                    plate=0.35,
                )
            ],
        )
        if b.lod == 0:
            b.box(m - 1.35, y - 0.95, 417.4, m + 1.35, y - 0.72, 421.95, 'dark')
            b.box(m - 1.75, y - 0.9, 421.9, m + 1.75, y - 0.6, 422.3, S, bottom=True)
            b.face(
                [
                    (m + 1.25 * math.cos(math.pi * i / 10), y - 0.76, 422.4 + 1.25 * math.sin(math.pi * i / 10))
                    for i in range(11)
                ][::-1],
                'glass',
            )
            for s in (-1, 1):
                for d, e in ((1.98, 0.62), (2.5, 0.2)):
                    b.column(m + s * d, y - e, 417.5, 422.1, 0.15, S, 'corinthian', 8)
        for p, q in ((x0, x0 + 1.5), (x1 - 1.5, x1)):
            b.box(p, y0, FOOT, q, 14.9, 425.0, S)

        path = [
            (x1, y0),
            (x1, 14.9),
            (x1 - 1.5, 14.9),
            (x1 - 1.5, y),
            (x0 + 1.5, y),
            (x0 + 1.5, 14.9),
            (x0, 14.9),
            (x0, y0),
        ]

        b.sweep(
            path,
            [(-0.05, 424.95), (0.06, 424.95), (0.14, 425.2), (0.28, 425.3), (0.28, 425.45), (-0.05, 425.5)],
            S,
            closed=False,
        )
        b.flat(path, 425.47, S)
        if b.lod < 2:
            b.box(x0 + 0.02, y0, FOOT, x0 + 0.5, y, 425.0, S)
            b.box(x1 - 0.5, y0, FOOT, x1 - 0.02, y, 425.0, S)
        if b.lod == 0:
            for q in (-1, 1):
                v0, v1 = sorted((m + q * 2.75, x1 - 1.5 if q > 0 else x0 + 1.5))
                b.box(v0, y - 0.1, 422.0, v1, y + 0.18, 422.5, S, bottom=True)
            for p, q in ((x0, x0 + 1.5), (x1 - 1.5, x1)):
                b.band(rect(p, y0, q, 14.9), 422.0, 422.5, 0.14, S)


# --- the ridge turret


def turret(b):
    x, y = 46.7, 0.12
    red = 'red'
    hexa = lambda r, z, k=6, p=0.0: [
        (x + r * math.cos(math.tau * i / k + p), y + r * math.sin(math.tau * i / k + p), z) for i in range(k)
    ]
    with b.part('ridge turret'):
        if b.lod == 2:
            b.rings([hexa(1.45, 442.4), hexa(1.45, 447.6)], red)
            b.rings([hexa(1.7, 447.6), hexa(0.95, 449.8), hexa(0.05, 467.2)], red)
            return
        b.rings([hexa(1.38, 442.4), hexa(1.38, 445.55)], red)
        b.rings([hexa(1.62, 445.55), hexa(1.62, 445.95)], 'wood', cap0='wood', cap1='wood')

        for i in range(6):
            p, q = hexa(1.5, 445.9)[i], hexa(1.5, 445.9)[(i + 1) % 6]
            b.beam(p, (*p[:2], 447.65), 0.24, 0.24, 'wood', caps=False)
            b.beam((*p[:2], 446.75), (*q[:2], 446.75), 0.12, 0.1, 'wood', caps=False)
            if b.lod == 0:
                [
                    b.beam(
                        tuple(np.array(p) + (np.array(q) - p) * t),
                        tuple(np.array(p) + (np.array(q) - p) * t + [0, 0, 0.8]),
                        0.06,
                        0.06,
                        'wood',
                        caps=False,
                    )
                    for t in (0.2, 0.4, 0.6, 0.8)
                ]
        if b.lod == 0:
            b.lathe(x, y, [(0, 446.5), (0.42, 446.5), (0.3, 446.9), (0.2, 447.2), (0, 447.25)], 'bronze', 10)
            b.beam((x - 1.4, y, 447.3), (x + 1.4, y, 447.3), 0.14, 0.14, 'wood')
        b.rings(
            [
                hexa(1.8, 447.55),
                hexa(1.86, 447.75),
                hexa(1.22, 448.7),
                hexa(0.98, 449.8),
                hexa(0.88, 451.0),
                hexa(0.09, 466.2),
            ],
            red,
            20,
            cap0='wood',
        )
        for i in range(6):  # little gables, and gilt knobs on red posts between them
            t = math.tau * (i + 0.5) / 6
            cx, cy = math.cos(t), math.sin(t)
            b.hull(
                [
                    (x + cx * r - cy * e, y + cy * r + cx * e, z)
                    for r, e, z in (
                        (1.6, -0.75, 447.7),
                        (1.6, 0.75, 447.7),
                        (1.5, 0, 449.6),
                        (0.7, 0, 449.6),
                        (0.8, -0.5, 447.9),
                        (0.8, 0.5, 447.9),
                    )
                ],
                'wood',
            )
            px, py, _ = hexa(1.42, 0)[i]
            b.beam((px, py, 448.0), (px, py, 450.2), 0.13, 0.13, red, caps=False)
            b.lod or b.ball(px, py, 450.4, 0.2, 'gold')
            if b.lod == 0:
                px, py, _ = hexa(1.95, 0)[i]
                b.hull(
                    [
                        (px + d, py + e, z)
                        for d, e, z in (
                            (-0.1, -0.1, 447.7),
                            (0.1, 0.1, 447.7),
                            (0.1, -0.1, 447.9),
                            (-0.1, 0.1, 448.0),
                            (px * 0 + 0.12 * math.cos(math.tau * i / 6), 0.12 * math.sin(math.tau * i / 6), 448.4),
                        )
                    ],
                    'gold',
                )
        b.lathe(
            x,
            y,
            [(0.08, 466.1), (0.24, 466.4), (0.08, 466.65), (0.05, 467.2), (0.11, 467.4), (0.03, 467.6), (0, 468.6)],
            'gold',
            8,
        )
