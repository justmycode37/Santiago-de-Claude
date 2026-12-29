"""Landesmuseum Zürich: Gustav Gull's museum of 1898, a castle of many wings round a court, and the folded concrete extension of 2016 (Christ & Gantenbein).

Measured: swissSURFACE3D 2024 (roofs, towers, wall lines, finials to about 5 cm), swissBUILDINGS3D 3.0, SWISSIMAGE. Windows, storeys, arches and the underside of the
extension were read off photos from solved standpoints (views/landesmuseum.json has addresses, authors, licences), most of them to 0.2 m, the slopes under the
extension to about 1 m. Left out: painted friezes and mosaics, stone joints, joints of the concrete, the coloured pattern of the tower's tiles.
Frame: x along Museumstrasse (east-south-east), y towards the Platzspitz (north-north-east); the court lies round (-15, 0)."""

import math
import numpy as np
from shapely.geometry import LineString, Polygon
from shapely.geometry.polygon import orient
from shapely.ops import unary_union
from kit.build import Opening, circle, offset, rect

IGNORE = []
S, SW, R, C, K, Z = 'limestone-rustic', 'limestone', 'tile-brown', 'copper', 'concrete', 'zinc'
FOOT = 405.0
WING = [
    (0, 426.5),
    (4.85, 421.2),
    (7.25, 419.3),
]  # the common roof: ridge, break, eaves (distance from the ridge, height)
LINK = [(0, 425.8), (5.15, 421.2), (7.7, 419.3)]


class O(Opening):
    """The kit's opening with fewer pieces in its arch: this house has three hundred windows."""

    def outline(s, grow=0.0, n=None, drop=None):
        return super().outline(
            grow,
            2
            if n
            else 6
            if s.shape == 'round'
            else 3
            if s.w < 1.35 and s.shape != 'round'
            else 4
            if s.w < 1.7
            else 6
            if s.w < 3
            else 8,
            drop,
        )


def build(b):
    west(b)
    chapel(b)
    links(b)
    hall(b)
    transept(b)
    east(b)
    gate(b)
    northwest(b)
    pavilion(b)
    northeast(b)
    entrance(b)
    school(b)
    towers(b)
    extension(b)
    if b.lod == 0:
        finials(b)


# --- pieces used by all wings


def ridge(b, p, q, levels, e0='open', e1='open', mat=R, edge=0.22, cap=None, l2=None):
    """A roof along the ridge p→q (plan): levels [(distance, height)] from the ridge down; its ends hipped, or open (they run into something), or
    closed with a face of `cap`. l2: other levels for the left side."""
    l = math.dist(p, q)
    u = ((q[0] - p[0]) / l, (q[1] - p[1]) / l)
    l2 = l2 or levels
    if b.lod == 2:
        levels, l2, edge = [levels[0], levels[-1]], [l2[0], l2[-1]], 0
    cap = cap or (R if b.lod < 2 else None)
    P = lambda s, t, z: (p[0] + u[0] * s - u[1] * t, p[1] + u[1] * s + u[0] * t, z)
    s0 = lambda d: -d if e0 == 'hip' else 0
    s1 = lambda d: l + d if e1 == 'hip' else l
    for (d, z), (e, w), (d2, z2), (e2, w2) in zip(levels, levels[1:], l2, l2[1:]):
        b.face([P(s0(e), -e, w), P(s1(e), -e, w), P(s1(d), -d, z), P(s0(d), -d, z)], mat)
        b.face([P(s1(e), e2, w2), P(s0(e), e2, w2), P(s0(d), d2, z2), P(s1(d), d2, z2)], mat)
        if e0 == 'hip':
            b.face([P(-e, e2, w2), P(-e, -e, w), P(-d, -d, z), P(-d, d2, z2)], mat)
        if e1 == 'hip':
            b.face([P(l + e, -e, w), P(l + e, e2, w2), P(l + d, d2, z2), P(l + d, -d, z)], mat)
    (e, w), (e2, w2) = levels[-1], l2[-1]
    ring = [P(s0(e), -e, w), P(s1(e), -e, w), P(s1(e), e2, w2), P(s0(e), e2, w2)]
    low = [(x, y, z - edge) for x, y, z in ring]
    sides = [(0, 1), (2, 3)] + ([(1, 2)] if e1 == 'hip' else []) + ([(3, 0)] if e0 == 'hip' else [])
    for i, j in sides if b.lod < 2 else ():
        b.face([low[i], low[j], ring[j], ring[i]], mat)
    b.face(low[::-1], mat)
    if cap:
        for s, k, on in ((0, 1, e0 == 'open'), (l, -1, e1 == 'open')):
            if on:
                g = (
                    [P(s, -levels[-1][0], levels[-1][1] - edge)]
                    + [P(s, -d, z) for d, z in levels[::-1]]
                    + [P(s, d, z) for d, z in l2[1:]]
                    + [P(s, l2[-1][0], l2[-1][1] - edge)]
                )
                b.face(g[::k], cap)


class Stone(O):
    """A window with posts and a crossbar of stone standing in it: `posts` their places from the middle, `bar` the crossbar's height."""

    def __init__(s, *a, posts=(), bar=None, back=0.0, thick=0.16, foot_z=None, **k):
        super().__init__(*a, **k)
        s.posts, s.crossbar, s.back, s.thick, s.foot_z = posts, bar, back, thick, foot_z


def wall(b, a, c, z0, z1, mat, ops=(), **k):
    """The builder's wall, with the posts and crossbars of its `Stone` windows."""
    b.wall(a, c, z0, z1, mat, ops, **k)
    P, _ = b.on_wall(a, c)
    if b.lod:
        return
    for q in ops:
        if not isinstance(q, Stone):
            continue
        t = q.thick / 2
        g = Polygon((q.lights[0] if q.lights else q).outline())
        lo = q.foot_z or q.z
        d0, d1 = -q.back - q.depth * 0.35, -q.depth
        if q.lights:
            d0 = -q.plate - 0.03
        for x in q.posts:
            x += q.u
            top = min(g.intersection(LineString([(x + e, 0), (x + e, 999)])).bounds[3] for e in (-t, t))
            b.face([P(x - t, lo, d0), P(x + t, lo, d0), P(x + t, top, d0), P(x - t, top, d0)], SW)
            for e in (-1, 1):
                v = [P(x + e * t, lo, d0), P(x + e * t, lo, d1), P(x + e * t, top, d1), P(x + e * t, top, d0)]
                b.face(v if e > 0 else v[::-1], SW)
        if q.crossbar:
            z = q.crossbar
            m = g.intersection(LineString([(-999, z), (999, z)])).bounds
            u0, u1, d2 = m[0], m[2], d0 - 0.03
            b.face([P(u0, z - t, d2), P(u1, z - t, d2), P(u1, z + t, d2), P(u0, z + t, d2)], SW)
            b.face([P(u0, z + t, d2), P(u1, z + t, d2), P(u1, z + t, d1), P(u0, z + t, d1)], SW)
            b.face([P(u0, z - t, d1), P(u1, z - t, d1), P(u1, z - t, d2), P(u0, z - t, d2)], SW)


def between(w, n):
    return [w * (i / n - 0.5) for i in range(1, n)]


def cross(b, u, z, w, h, n=2, k=0.62, depth=0.42):
    """A window with a stone cross: n lights side by side, the lower ones `k` of the height."""
    return Stone(u, z, w, h, 'rect', depth, posts=between(w, n), bar=z + h * k)


def low(b, u, w=1.95, z=409.7, h=3.45, shape='arch'):
    return O(u, z, w, h, shape, 0.45)


def broad(b, u, w=3.1, z=415.25, h=3.2, n=3):
    """The broad flat-arched windows round the court, on their little columns."""
    return Stone(u, z, w, h, 'segment', 0.5, rise=0.8, posts=between(w, n), bar=z + 1.95)


def walls(b, path, z1, ops=None, z0=FOOT, mat=S, closed=False, bands=(414.95,), quoins=True):
    """Walls along a path (outside on its right); ops: openings per side as (x or y read along the side from its first point)."""
    n = len(path) - (0 if closed else 1)
    for i in range(n):
        wall(b, path[i], path[(i + 1) % len(path)], z0, z1, mat, (ops or {}).get(i, ()))
    if b.lod == 0:
        for z in bands:
            b.band(path, z - 0.12, z + 0.12, 0.12, SW, closed=closed)
        b.band(path, 408.35, 408.65, 0.1, SW, closed=closed)


def small(b, x, y, face, top, ridge_z, slope, w=1.5, h=1.0, mat='wood-dark', pitch=45, over=0.4, win=None):
    """A gabled dormer over a ridge line through (x, y): peak at `top`, looking to `face`."""
    if b.lod == 2:
        return
    z = top - h - math.tan(math.radians(pitch)) * w / 2 - 0.06
    d = (ridge_z - z) / slope - 0.1
    f = math.radians(face)
    X, Y, deep = x + d * math.sin(f), y + d * math.cos(f), min(d - 0.2, (top - z) / slope + 0.3)
    if w > 1.6:
        b.dormer(
            X,
            Y,
            face,
            z,
            w,
            h,
            deep,
            wall=mat,
            roof=R,
            pitch=pitch,
            over=over if b.lod == 0 else 0.0,
            win=win or (w * 0.6, h * 0.62),
            bars=None,
        )
        return
    over = over if b.lod == 0 else 0
    with b.at(X, Y, z, turn=180 - face):  # the little ones of wood: front, pane, cheeks, roof with its edge
        g, e, t = w / 2, w / 2 + over, math.tan(math.radians(pitch))
        up = 0.06 if b.lod == 0 else 0
        p, zr, ze = w * 0.3, h + t * g + up, h - t * over + up
        b.face([(-g, 0, 0), (g, 0, 0), (g, 0, h), (0, 0, h + t * g), (-g, 0, h)], mat)
        b.face([(-p, -0.04, h * 0.12), (p, -0.04, h * 0.12), (p, -0.04, h * 0.8), (-p, -0.04, h * 0.8)], 'glass')
        for k in (-1, 1):
            for q, m in (
                ([(k * g, 0, 0), (k * g, h / slope, h), (k * g, 0, h)], mat),
                ([(k * e, -over, ze), (k * e, deep, ze), (0, deep, zr), (0, -over, zr)], R),
                *(
                    [
                        ([(k * e, -over, ze - 0.14), (k * e, -over, ze), (0, -over, zr), (0, -over, zr - 0.14)], R),
                        (
                            [
                                (k * e, -over, ze - 0.14),
                                (0, -over, zr - 0.14),
                                (0, 0, zr - 0.14),
                                (k * e, 0, ze - 0.14),
                            ],
                            R,
                        ),
                        ([(k * e, -over, ze - 0.14), (k * e, 0, ze - 0.14), (k * e, 0, ze), (k * e, -over, ze)], R),
                        ([(k * e, 0, ze), (k * g, 0, h), (k * g, h / slope, h), (k * e, ze / slope, ze)], R),
                    ]
                    if b.lod == 0
                    else []
                ),
            ):
                b.face(q if k > 0 else q[::-1], m)


def big(b, x, y, face, top, ridge_z, slope, w=2.9):
    small(b, x, y, face, top, ridge_z, slope, w, 1.95, S, 45, 0.35, (w * 0.66, 1.6))


def slab(b, a, c, poly, t, mat):
    """An upright slab on the line a→c (its face there, `t` thick behind it), its outline counter-clockwise in (u, z)."""
    P, _ = b.on_wall(a, c)
    n = len(poly)
    b.face([P(u, z, 0) for u, z in poly], mat)
    b.face([P(u, z, -t) for u, z in poly[::-1]], mat)
    for i in range(n):
        (u, z), (v, w) = poly[i], poly[(i + 1) % n]
        b.face([P(u, z, 0), P(u, z, -t), P(v, w, -t), P(v, w, 0)], mat)


def far_gable(b, a, c, z0, z1, poly):
    """From far: a gable wall without thickness, seen from both sides; poly its top from right to left."""
    P, l = b.on_wall(a, c)
    b.wall(a, c, z0, z1, S, gable=poly)
    b.face([P(u, z, -0.012) for u, z in [(l, max(z0, z1 - 3)), (l, z1), *poly, (0, z1), (0, max(z0, z1 - 3))][::-1]], S)


def steps(m, half, foot):
    """The outline of a stepped gable round its middle m: half [(half width, top)] from the top down."""
    right = []
    prev = None
    for w, z in half[::-1]:
        right += [(m + w, prev if prev is not None else foot), (m + w, z)]
        prev = z
    return right + [(2 * m - u, z) for u, z in right[::-1]]


# --- the wings round the court


def west(b):
    x0, x1, yc = -68.65, -55.95, -39.35
    with b.part('west wing'):
        s = [cross(b, 12.7 - u, 415.25, 2.1, 2.85) for u in (3.6, 8.7)] + [low(b, 12.7 - u) for u in (3.6, 8.7)]
        walls(
            b,
            [(-70.95, -25.0), (x0, -25.0), (x0, yc), (x1, yc), (x1, -34.0)],
            419.4,
            {
                1: [cross(b, u, 415.25, 1.85, 2.85) for u in (4.4, 8.0, 11.7)]
                + [low(b, u, 1.85) for u in (4.4, 8.0, 11.7)],
                2: s,
            },
        )
        walls(
            b,
            [(x1, -21.3), (x1, -8.7)],
            419.4,
            {
                0: [broad(b, v + 21.3, 3.2) for v in (-19.55, -15.45, -11.35)]
                + [cross(b, v + 21.3, 410.0, 2.6, 3.0, 3) for v in (-19.55, -15.45, -11.35)]
            },
        )
        walls(
            b,
            [(x1, 0.8), (x1, 13.5)],
            419.4,
            {
                0: [broad(b, v - 0.8, 3.2) for v in (3.15, 7.1, 11.0)]
                + [cross(b, v - 0.8, 410.1, 2.7, 3.0, 3) for v in (3.15, 7.1, 11.0)]
            },
        )
        # the outer side: an annexe by the round tower, and north of the west gable
        wall(b, (-71.0, -8.8), (-71.0, -18.4), FOOT, 418.0, S, [low(b, u, 1.5, 409.9, 2.8) for u in (2.6, 6.4)])
        wall(
            b,
            (-69.35, 13.5),
            (-69.35, 0.9),
            FOOT,
            418.2,
            S,
            [cross(b, u, 414.6, 1.7, 2.5) for u in (2.4, 6.3, 10.2)]
            + [low(b, u, 1.6, 409.7, 3.0) for u in (2.4, 6.3, 10.2)],
        )
        ridge(b, (-62.3, -33.4), (-62.3, 18.6), WING, 'hip', 'open')
        gable_dormer(b, -62.3, 424.0 if b.lod else 425.5)
        if b.lod == 2:
            [
                b.face([(X, v1, z), (X, v0, z), (-67.2, v0, 421.1), (-67.2, v1, 421.1)], R)
                for X, z, v0, v1 in ((-71.5, 417.95, -18.2, -9.7), (-70.4, 418.1, 1.9, 13))
            ]
        else:
            lean(b)
        for v in (-19.2, -15.1, -10.9, 3.1, 7.2, 11.2):
            small(b, -62.3, v, 90, 423.75, 426.5, 1.093)
        for v in (-32.2, -28.3):
            small(b, -62.3, v, 270, 423.7, 426.5, 1.093)
        for v in (-16.6, -13.8, -10.9):
            small(b, -62.3, v, 270, 421.95, 426.5, 1.0, 1.2, 0.7)
        if b.lod < 2:
            [b.chimney(-56.4, v, 421, z, 0.9, 0.9, 'brick') for v, z in ((-29.9, 429.0), (-28.1, 428.8))]


def lean(b):
    """The lean-to roofs on the outer side of the west wing."""
    b.hull(
        [
            (-71.5, -18.2, 417.95),
            (-71.5, -9.7, 417.95),
            (-71.5, -18.2, 417.7),
            (-71.5, -9.7, 417.7),
            (-67.3, -18.2, 421.05),
            (-67.3, -9.7, 421.05),
            (-67.3, -18.2, 418),
            (-67.3, -9.7, 418),
        ],
        R,
    )
    b.hull(
        [
            (-70.4, 1.9, 418.1),
            (-70.4, 13, 418.1),
            (-70.4, 1.9, 417.85),
            (-70.4, 13, 417.85),
            (-68.5, 1.9, 419.35),
            (-68.5, 13, 419.35),
            (-67.1, 1.9, 421.1),
            (-67.1, 13, 421.1),
            (-67.1, 1.9, 418),
            (-67.1, 13, 418),
        ],
        R,
    )


def gable_dormer(b, x, top):
    """The stepped gable over the street front of the two corner wings."""
    if b.lod == 2:
        return
    a, c = (x - 6.3, -39.5), (x + 6.3, -39.5)
    m = 6.3
    h = [(0.55, 425.5), (1.2, 424.25), (1.85, 422.9), (2.35, 421.5)]
    slab(b, a, c, [(m - 2.35, 419.2), (m + 2.35, 419.2)] + steps(m, h, 419.2)[1:-1], 0.55, S)
    b.box(x - 1.2, -39.2, 419.3, x + 1.2, -36.5, 421.9, S)
    b.hull([(x + d, v, z) for v in (-39.0, -35.0) for d, z in ((-1.6, 421.8), (1.6, 421.8), (0, 424.0))], R)
    P, _ = b.on_wall(a, c)
    o = O(m, 420.4, 1.15, 2.1, 'arch')
    b.face([P(u, z, 0.05) for u, z in o.outline(0.22)], SW)
    b.face([P(u, z, 0.09) for u, z in o.outline()], 'glass')


def links(b):
    """The two lower wings between the great hall and the corner wings, each the other's mirror."""
    for s in (1, -1):
        X = (lambda x: x) if s > 0 else (lambda x: -34.0 - x)
        f = lambda lo, hi: (X(lo), X(hi)) if s > 0 else (X(hi), X(lo))
        with b.part('link'):
            x0, x1 = f(5.6, 22.0)
            u = [X(v) - x0 for v in (11.6, 14.9, 18.2)]
            n = [x1 - X(v) for v in (11.7, 15.5, 19.3)]
            wall(
                b,
                (x0, -34.85),
                (x1, -34.85),
                FOOT,
                419.4,
                S,
                [broad(b, v, 2.9) for v in u] + [cross(b, v, 409.8, 2.1, 3.1) for v in u],
            )
            wall(
                b,
                (x1, -21.25),
                (x0, -21.25),
                FOOT,
                419.4,
                S,
                [broad(b, v, 3.2) for v in n] + [cross(b, v, 410.05, 2.3, 3.2) for v in (n[:2] if s > 0 else n)],
            )
            if b.lod == 0:
                b.band([(x0, -34.85), (x1, -34.85)], 414.83, 415.07, 0.12, SW, closed=False)
                b.band([(x1, -21.25), (x0, -21.25)], 414.83, 415.07, 0.12, SW, closed=False)
                b.band([(x0, -34.85), (x1, -34.85)], 408.35, 408.65, 0.1, SW, closed=False)
            a, c = f(8.0, 27.6)
            ridge(b, (a, -28.25), (c, -28.25), LINK)
            for v in (11.7, 15.8, 19.9):
                small(b, X(v), -28.25, 180, 423.55, 425.8, 0.893)
                small(b, X(v), -28.25, 0, 423.55, 425.8, 0.893)


def hall(b):
    """The hall of arms: high arched windows in deep niches, a steep roof with half-round ends."""
    ys, yn = -35.6, -20.75
    m = -17.0
    mir = lambda q: [(2 * m - x, y) for x, y in q[::-1]]
    with b.part('great hall'):
        e = [(5.2, ys), (9.4, -31.6), (9.4, -25.3), (5.2, yn)]
        w = mir(e)
        z = 426.45
        ops = [arch(b, x + 39.2, w_, True) for x, w_ in ((-36.35, 4.1), (-30.45, 4.1), (-3.55, 4.1), (2.35, 4.3))]
        wall(
            b,
            (-39.2, ys),
            (5.2, ys),
            FOOT,
            z,
            S,
            ops + [pair(b, x + 39.2, 409.3) for x in (-36.35, -30.45, -3.55, 2.35)],
        )
        wall(
            b,
            (5.2, yn),
            (-39.2, yn),
            FOOT,
            z,
            S,
            [arch(b, 5.2 - x, w_, True) for x, w_ in ((-36.35, 4.3), (-30.45, 4.1), (-3.3, 3.7), (1.9, 4.3))]
            + [pair(b, 5.2 - x, 409.9) for x in (-36.35, -30.45, -3.3, 1.9)],
        )
        for q in (e, w):
            [wall(b, q[i], q[i + 1], FOOT, z, S) for i in range(3)]
        if b.lod == 0:
            for a, c in (((-39.2, ys), (5.2, ys)), ((5.2, yn), (-39.2, yn))):
                b.sweep([a, c], [(-0.05, 414.06), (0.12, 414.06), (0.2, 414.25), (-0.05, 414.4)], SW, closed=False)
                b.sweep([a, c], [(-0.05, 424.4), (0.1, 424.4), (0.16, 424.6), (-0.05, 424.7)], SW, closed=False)
                b.band([a, c], 408.3, 408.6, 0.12, SW, closed=False)
        up = [(4.5, -33.45), (7.5, -30.5), (7.5, -26.2), (4.7, -22.85)]
        lo = [(5.1, -36.6), (10.4, -32.0), (10.4, -24.9), (5.3, -19.75)]
        U, L = up + mir(up), lo + mir(lo)
        t = [(2.4, -28.35), (2 * m - 2.4, -28.35)]
        n = len(U)
        f = lambda p, z: (*p, z)
        for i in range(n):
            j = (i + 1) % n
            b.face([f(L[i], 426.6), f(L[j], 426.6), f(U[j], 429.2), f(U[i], 429.2)], R) if b.lod < 2 else None
            q = L if b.lod == 2 else U
            zq = 426.6 if b.lod == 2 else 429.2
            tip = t[0] if i < 3 else t[1]
            b.face([f(q[i], zq), f(q[j], zq), f(t[1], 436.9), f(t[0], 436.9)], R) if i == 3 else b.face(
                [f(q[i], zq), f(q[j], zq), f(t[0], 436.9), f(t[1], 436.9)], R
            ) if i == 7 else b.face([f(q[i], zq), f(q[j], zq), f(tip, 436.9)], R)
        if b.lod < 2:
            b.rings([[f(p, 426.4) for p in L], [f(p, 426.6) for p in L]], R)
        b.face([f(p, 426.4 if b.lod < 2 else 426.6) for p in L[::-1]], R)


def arch(b, u, w=4.5, niche=False):
    """One of the hall's great arches: the niche from the sill course up, a blind panel at its foot, the window of stone lights above."""
    z, top = 414.6, 423.65
    h = top - z
    if b.lod:
        return O(u, 416.85, w - 0.6, top - 416.85, 'arch', 0.5)
    W = w - 0.7
    return Stone(
        u,
        z,
        w,
        h,
        'arch',
        1.05,
        lights=[O(u, 416.95, W, top - 0.35 - 416.95, 'arch')],
        plate=0.72,
        posts=between(W, 4 if w > 4.0 else 3),
        bar=420.1,
        foot_z=416.95,
    )


def pair(b, u, z, w=4.0, h=4.1):
    if b.lod == 2:
        return None
    if b.lod:
        return O(u, z, 3.4, 3.7, 'rect', 0.4)
    return O(
        u, z, w, h, 'rect', 0.55, lights=[O(u + d, z + 0.02, 1.65, 3.8, 'arch', 0.2) for d in (-0.98, 0.98)], plate=0.12
    )


def transept(b):
    """The cross-roof of the hall with its two show gables: three great arches, a gallery, lancets, a copper spirelet."""
    m, ys, yn, hw = -17.0, -38.55, -17.7, 10.3
    with b.part('transept'):
        ridge(
            b,
            (m, ys + 0.1),
            (m, yn - 0.1),
            [(0, 439.5), (7.75, 429.2), (11.2, 426.4)] if b.lod < 2 else [(0, 439.5), (10.25, 426.4)],
        )
        for x, a, c in ((m - hw, yn, ys), (m + hw, ys, yn)):
            wall(b, (x, a), (x, c), FOOT, 426.4, S)
        for a, c in (((m - hw, ys), (m + hw, ys)), ((m + hw, yn), (m - hw, yn))):
            ops = [arch(b, hw + d, 4.5) for d in (-6.0, 0, 6.0)] + [pair(b, hw + d, 409.4) for d in (-6.0, 0, 6.0)]
            if b.lod < 2:
                ops += [
                    O(hw + d, 430.7, 0.95, 437.6 - 430.7 if d == 0 else 4.9, 'pointed', 0.4, rise=1.0)
                    for d in (-1.35, 0, 1.35)
                ]
            if b.lod == 0:
                ops += [
                    O(hw + d + k, 424.95, 1.05, 2.15, 'arch', 0.22, SW)
                    for d in (-6.0, 0, 6.0)
                    for k in (-1.95, -0.65, 0.65, 1.95)
                ]
            g = [(2 * hw - 0.35, 428.0), (hw, 441.1), (0.35, 428.0)]
            wall(b, a, c, FOOT, 427.6, SW, ops, gable=g)
            P, l = b.on_wall(a, c)
            t = 0.75 if b.lod < 2 else 0.012
            b.face(
                [
                    P(l, 426.0, -t),
                    P(0, 426.0, -t),
                    P(0, 427.6, -t),
                    P(0.35, 428.0, -t),
                    P(hw, 441.1, -t),
                    P(l - 0.35, 428.0, -t),
                    P(l, 427.6, -t),
                ],
                S,
            )
            for (u, z), (v, w) in (
                ()
                if b.lod == 2
                else zip([(l, 426.0), (l, 427.6)] + g + [(0, 427.6)], [(l, 427.6)] + g + [(0, 427.6), (0, 426.0)])
            ):
                b.face([P(u, z, 0), P(u, z, -0.75), P(v, w, -0.75), P(v, w, 0)], S)
            if b.lod == 2:
                b.pyramid(
                    [
                        P(hw - 0.9, 440.5, 0.1)[:2],
                        P(hw + 0.9, 440.5, 0.1)[:2],
                        P(hw + 0.9, 440.5, -1.6)[:2],
                        P(hw - 0.9, 440.5, -1.6)[:2],
                    ],
                    440,
                    448.8,
                    C,
                )
                continue
            for z in (424.35, 427.35):
                b.sweep(
                    [a, c],
                    [(-0.05, z - 0.2), (0.1, z - 0.2), (0.28, z + 0.05), (0.28, z + 0.15), (-0.05, z + 0.25)],
                    SW,
                    closed=False,
                )
            if b.lod == 0:
                b.sweep([a, c], [(-0.05, 414.06), (0.15, 414.06), (0.25, 414.25), (-0.05, 414.45)], SW, closed=False)
                b.band([a, c], 408.3, 408.6, 0.12, SW, closed=False)
                for d in (-3.0, 3.0):
                    b.block(a, c, hw + d - 0.28, hw + d + 0.28, 427.5, 437.0, 0.22, SW)
            for d in (-3.0, 3.0):
                x, y, _ = P(hw + d, 0, -0.35)
                pinnacle(b, x, y, 435.6, 440.9, 0.36)
            for d in (-9.7, 9.7):
                x, y, _ = P(hw + d, 0, -0.3)
                pinnacle(b, x, y, 427.4, 432.7, 0.48)
            x, y, _ = P(hw, 0, -0.42 if a[1] < c[1] or a[1] == ys else -0.55)
            spirelet(b, x, y)
            for d in (-10.6, 10.6):  # the slanting buttresses at the corners
                x, y, _ = P(hw + d, 0, 0.35)
                q = rect(-0.75, -0.95, 0.75, 0.95)
                with b.at(x, y, turn=45 if (d < 0) == (a[1] == ys) else -45):
                    b.prism(q, FOOT, 414.2, S, top=SW)
                    b.box(-0.55, -0.7, 414.0, 0.55, 0.7, 417.4, S)
                    b.hull([(i * 0.55, j * 0.7, 417.33) for i in (-1, 1) for j in (-1, 1)] + [(0, 0, 418.5)], SW)


def pinnacle(b, x, y, z0, z1, r):
    b.box(x - r, y - r, z0, x + r, y + r, z0 + (z1 - z0) * 0.42, SW, top=SW)
    h = z0 + (z1 - z0) * 0.4
    b.hull([(x + i * r * 1.15, y + j * r * 1.15, h) for i in (-1, 1) for j in (-1, 1)] + [(x, y, z1 - 0.35)], SW)
    if b.lod == 0:
        b.box(x - 0.17, y - 0.17, z1 - 0.62, x + 0.17, y + 0.17, z1 - 0.3, SW, bottom=True)
        b.box(x - 0.07, y - 0.07, z1 - 0.4, x + 0.07, y + 0.07, z1, SW)


def spirelet(b, x, y):
    n = b.pick(8, 6)
    b.lathe(x, y, [(0.95, 438.6), (0.95, 441.7), (1.15, 442.0), (1.15, 442.25), (0, 442.25)], SW, n, 20)
    b.lathe(
        x,
        y,
        [
            (0.62, 442.2),
            (0.42, 443.6),
            (0.27, 445.2),
            (0.1, 447.3),
            (0.26, 447.5),
            (0.1, 447.7),
            (0.07, 448.8),
            (0, 448.8),
        ]
        if b.lod == 0
        else [(0.7, 442.2), (0.3, 445), (0, 448.8)],
        C,
        n,
        20,
    )
    if b.lod == 0:
        for i in range(8):
            t = math.tau * (i + 0.5) / 8
            p, q = x + 1.0 * math.cos(t), y + 1.0 * math.sin(t)
            b.hull([(p + dx, q + dy, 442.2) for dx in (-0.1, 0.1) for dy in (-0.1, 0.1)] + [(p, q, 444.0)], C)


def chapel(b):
    y0, y1, ym = -8.9, 1.0, -3.95
    with b.part('chapel'):
        a = [(-56.0, y0), (-52.3, y0), (-49.45, -6.0), (-49.45, -1.9), (-52.3, y1), (-56.0, y1)]

        def lancet(u):
            return [
                Stone(u, z, 1.55, h, 'pointed', 0.45, rise=1.05, posts=(0,), bar=z + h - 1.15)
                for z, h in ((410.9, 3.2), (416.55, 3.6))
            ]

        for i in range(5):
            l = math.dist(a[i], a[i + 1])
            wall(b, a[i], a[i + 1], FOOT, 420.9, S, lancet(l / 2) if 0 < i < 4 else [])
        if b.lod == 0:
            for z in (408.5, 415.5):
                b.band(a, z - 0.12, z + 0.12, 0.14, SW, closed=False)
        if b.lod < 2:
            for x, y, t in ((-52.3, y0, -67.5), (-49.45, -6.0, -22.5), (-49.45, -1.9, 22.5), (-52.3, y1, 67.5)):
                with b.at(x, y, turn=t):
                    b.box(-0.3, -0.42, FOOT, 1.05, 0.42, 414.6, SW)
                    b.hull(
                        [
                            (p, q, z)
                            for q in (-0.38, 0.38)
                            for p, z in ((-0.3, 414.5), (0.8, 414.5), (0.8, 417.9), (-0.3, 419.9))
                        ],
                        SW,
                    )
        t0, t1 = (-54.3, ym - 0.1, 429.85), (-65.9, ym - 0.1, 429.85)
        u = [(-62.2, -8.0), (-52.6, -8.0), (-50.3, -5.7), (-50.3, -2.4), (-52.5, -0.05), (-62.2, -0.05)]
        e = [(-62.2, -10.1), (-51.8, -10.1), (-48.3, -6.65), (-48.3, -1.45), (-51.6, 2.1), (-62.2, 2.1)]
        f = lambda p, z: (*p, z)
        for i in range(5):
            tip = [t0] if 0 < i < 4 else [t0, t1] if i == 0 else [t1, t0]
            if i == 0:
                tip = [t0, (-62.2, ym - 0.1, 429.85)]
            if i == 4:
                tip = [(-62.2, ym - 0.1, 429.85), t0]
            if b.lod == 2:
                b.face([f(e[i], 420.85), f(e[i + 1], 420.85), *tip], R)
                continue
            b.face([f(u[i], 422.8), f(u[i + 1], 422.8), *tip], R)
            b.face([f(e[i], 420.85), f(e[i + 1], 420.85), f(u[i + 1], 422.8), f(u[i], 422.8)], R)
            b.face([f(e[i], 420.65), f(e[i + 1], 420.65), f(e[i + 1], 420.85), f(e[i], 420.85)], R)
        if b.lod < 2:
            b.face([f(p, 420.65) for p in e[::-1]], R)
        ridge(b, (-68.3, ym - 0.1), (-59.0, ym - 0.1), [(0, 429.85), (2.45, 425.5)], cap=S)  # over the wing's ridge
    with b.part('west gable'):
        x = -79.1
        a = [(-69.2, 1.0), (x, 1.0), (x, -8.9), (-70.8, -8.9)]
        wall(
            b,
            a[0],
            a[1],
            FOOT,
            418.1,
            S,
            [cross(b, u, 414.4, 1.9, 2.5) for u in (3.0, 7.0)] + [low(b, u, 1.6, 409.8, 2.9) for u in (3.0, 7.0)],
        )
        wall(
            b,
            a[2],
            a[3],
            FOOT,
            418.0,
            S,
            [cross(b, u, 414.4, 1.9, 2.5) for u in (2.2, 6.0)] + [low(b, u, 1.6, 409.8, 2.9) for u in (2.2, 6.0)],
        )
        st = steps(4.95, [(0.6, 425.8), (1.75, 424.4), (2.95, 423.05), (4.1, 421.7), (5.05, 420.3)], 418.0)
        if b.lod == 2:
            far_gable(b, a[1], a[2], FOOT, 418.0, [(9.9, 419.6), (4.95, 425.3), (0, 419.6)])
        else:
            wall(
                b,
                a[1],
                a[2],
                FOOT,
                418.0,
                S,
                [cross(b, u, 414.4, 1.8, 2.5) for u in (2.0, 7.9)] + [low(b, u, 1.6, 409.8, 2.9) for u in (2.0, 7.9)],
            )
            slab(b, a[1], a[2], [(-0.1, 417.95), (10.0, 417.95), *st], 0.6, S)
        if b.lod < 2:
            b.box(-80.1, -5.65, FOOT, -79.0, -2.25, 413.2, S)
            b.hull(
                [
                    (X, y, z)
                    for y in (-5.75, -2.15)
                    for X, z in ((-80.3, 413.1), (-80.3, 413.25), (-79.05, 413.1), (-79.05, 414.0))
                ],
                R,
            )
        ridge(
            b,
            (-78.7 if b.lod < 2 else -79.05, -4.05),
            (-66.0, -4.05),
            [(0, 424.5), (5.0, 419.0), (5.95, 418.0)] if b.lod < 2 else [(0, 424.5), (5.07, 418.05)],
        )
    if b.lod < 2:
        with b.part('turret of the chapel'):
            x, y = -56.8, -4.0
            b.box(x - 0.5, y - 0.5, 428.5, x + 0.5, y + 0.5, 430.7, 'wood-dark')
            if b.lod == 0:
                [
                    b.beam(
                        (x + i * 0.4, y + j * 0.4, 430.6), (x + i * 0.4, y + j * 0.4, 432.1), 0.13, 0.13, 'wood-dark'
                    )
                    for i in (-1, 1)
                    for j in (-1, 1)
                ]
                b.lathe(x, y, [(0.3, 430.75), (0.27, 431.3), (0.12, 431.7), (0, 431.7)], 'bronze', 8)
            b.lathe(
                x,
                y,
                [(0, 432.0), (0.95, 432.0), (0.6, 432.55), (0.34, 433.6), (0.17, 436.2), (0.06, 438.6), (0, 438.6)],
                C,
                b.pick(8, 5),
                30,
            )
            b.lod or b.cross(x, y, 438.5, 1.8, 0.9, 0.08, 'steel', 90)


def east(b):
    x0, x1, ys = 21.9, 34.5, -39.4
    with b.part('east wing'):
        ax = (-37.0, -32.5, -28.1, -23.65, -19.2, -14.75, -10.8)
        e = [v - ys for v in ax]
        s = [cross(b, u, 415.25, 2.1, 2.85) for u in (3.6, 8.7)] + [low(b, u) for u in (3.6, 8.7)]
        walls(
            b,
            [(x0, -34.2), (x0, ys), (x1, ys), (x1, -9.0)],
            419.4,
            {1: s, 2: [cross(b, u, 415.4, 1.75, 2.8) for u in e] + [low(b, u, 1.75, 409.9, 3.5) for u in e]},
        )
        wall(b, (20.85, -10.5), (20.85, -21.4), FOOT, 419.2, S, [broad(b, u, 2.1, 415.9, 2.7, 2) for u in (2.4, 7.5)])
        ridge(b, (28.3, -33.3), (28.3, -9.0), WING, 'hip', 'open', l2=[(0, 426.5), (4.85, 421.2), (7.7, 419.05)])
        gable_dormer(b, 28.3, 425.5)
        wall(
            b,
            (17.35, -9.6),
            (17.35, -21.2),
            FOOT,
            411.75,
            S,
            [O(u, 409.95, 0.95, 1.5, 'rect', 0.25) for u in (2.6, 4.2, 5.8, 7.4, 9.0)] if b.lod < 2 else [],
        )
        wall(b, (20.9, -9.6), (17.35, -9.6), FOOT, 411.75, S, gable=[(0, 414.4)])
        b.face([(17.0, -9.59, 411.6), (17.0, -21.25, 411.6), (20.9, -21.25, 414.5), (20.9, -9.59, 414.5)], R)
        for v in (-32.5, -28.2, -23.8, -19.8, -15.6, -11.6):
            small(b, 28.3, v, 90, 423.55, 426.5, 1.093)
        for v in (-19.5, -15.4):
            small(b, 28.3, v, 270, 423.55, 426.5, 1.093)
        b.lod == 2 or b.chimney(22.3, -31.1, 420, 428.7, 0.9, 0.9, 'brick')
    with b.part('east wing, north part'):
        L = [(0, 426.3), (5.75, 420.25), (7.2, 419.1)]
        w = (4.2, 7.6, 11.0)
        wall(
            b,
            (34.2, 2.3),
            (34.2, 13.8),
            FOOT,
            419.2,
            S,
            [cross(b, u, 415.3, 2.1, 2.85) for u in (3.4, 8.4)] + [low(b, 3.4, 2.1)],
        )
        wall(
            b,
            (22.2, 13.8),
            (22.2, 2.4),
            FOOT,
            419.2,
            S,
            [cross(b, u, 415.3, 2.1, 2.85) for u in (2.6, 5.9, 9.2)] + [low(b, u) for u in (2.6, 5.9, 9.2)],
        )
        ridge(b, (28.1, 2.3), (28.1, 19.3), L)
        [big(b, 28.1, v, 90, 424.75, 426.3, 1.052) for v in (5.9, 11.1)]
        [small(b, 28.1, v, 270, 422.85, 426.3, 1.052) for v in (5.2, 9.9)]


def gate(b):
    """The gate tower with its corbelled top storey, coloured roof and bell turret, and the battlemented front of the gateway to the court."""
    x0, y0, x1, y1 = 25.85, -9.1, 36.0, 2.45
    q = rect(x0, y0, x1, y1)
    mx, my = 30.72, -3.42
    with b.part('gate tower'):
        loops = lambda l: [O(l / 2 + d, 445.55, 0.75, 1.15, 'rect', 0.25, 'dark') for d in (-3.3, 0, 3.3)]
        tri = lambda u: [O(u + d, 437.95, 1.3, 3.0, 'arch', 0.5) for d in (-1.8, 0, 1.8)]
        sq = lambda u, z, w=1.0, h=1.45: O(u, z, w, h, 'rect', 0.3)
        tw = lambda u, z=427.65, w=2.3, h=3.6: Stone(u, z, w, h, 'arch', 0.5, posts=(0,), bar=z + 2.4)
        lx, ly = x1 - x0, y1 - y0
        m = ly / 2
        ops = {
            0: [sq(3.4, 440.2, 0.6, 1.5), sq(2.2, 436.2), sq(2.2, 431.8), sq(7.6, 433.8)],
            1: tri(m)
            + [
                sq(m - 1.95, 420.9, 1.15, 1.6),
                sq(m + 1.95, 420.9, 1.15, 1.6),
                O(m, 406.3, 5.3, 12.6, 'arch', 3.0, 'dark', frame=(0.75, 0.12), frame_mat=SW, foot=True),
            ],
            2: [sq(6.7, 440.2, 0.6, 1.5), sq(7.6, 435.2), sq(2.4, 431.8)],
            3: tri(m) + [sq(m, 433.55), tw(m)],
        }
        for i in range(4):
            wall(b, q[i], q[(i + 1) % 4], FOOT, 443.2 if b.lod < 2 else 447.0, S, ops[i] if b.lod < 2 else ops[i][:3])
        Q = rect(25.45, -9.5, 36.4, 2.85)
        lod = b.lod
        for i in range(4) if lod < 2 else ():
            wall(b, Q[i], Q[(i + 1) % 4], 444.1, 446.85, S, loops(math.dist(Q[i], Q[(i + 1) % 4])))
        lod < 2 and b.rings([[(*p, 443.2) for p in q], [(*p, 444.1) for p in Q]], S)
        if lod == 0:
            for i in range(4):
                a, c = q[i], q[(i + 1) % 4]
                l = math.dist(a, c)
                n = int(l / 1.25)
                for k in range(n + 1):
                    u = 0.18 + (l - 0.36) * k / n
                    b.block(a, c, u - 0.18, u + 0.18, 443.0, 444.05, 0.4, SW)
            b.hull(
                [(35.85, my + d, z) for d, z in ((-1.7, 422.0), (1.7, 422.0), (-1.7, 422.5), (1.7, 422.5))]
                + [(36.6, my + d, z) for d, z in ((-1.5, 422.35), (1.5, 422.35), (-1.5, 422.5), (1.5, 422.5))],
                SW,
            )
            b.box(35.9, my - 1.35, 422.45, 36.35, my + 1.35, 424.3, SW)
            b.hull(
                [
                    (X, my + d, z)
                    for X, z in ((35.9, 424.3), (36.8, 424.3), (36.8, 424.42), (35.9, 424.95))
                    for d in (-1.75, 1.75)
                ],
                SW,
            )
            for d in (-0.85, 0, 0.85):
                b.lathe(
                    36.36,
                    my + d,
                    [(0.3, 422.5), (0.2, 423.45), (0.27, 423.75), (0.08, 423.85), (0.13, 424.0), (0, 424.13)],
                    SW,
                    6,
                    70,
                )
        e = rect(25.0, -10.0, 36.42, 3.15)
        f = rect(26.8, -8.1, 34.6, 1.2)
        r = lambda p, z: [(*v, z) for v in p]
        t = [(mx, -6.0, 456.25), (mx, -0.95, 456.25)]
        b.rings([r(e, 446.72), r(e, 446.92), r(f, 448.75)] if lod < 2 else [r(e, 446.9), r(f, 448.75)], 'tile')
        lod < 2 and b.face(r(e, 446.72)[::-1], 'wood-dark')
        lod == 2 and b.face(r(e, 446.9)[::-1], 'wood-dark')
        g = r(f, 448.75)
        b.face([g[0], g[1], t[0]], 'tile')
        b.face([g[1], g[2], t[1], t[0]], 'tile')
        b.face([g[2], g[3], t[1]], 'tile')
        b.face([g[3], g[0], t[0], t[1]], 'tile')
        n = b.pick(6, 6, 4)
        if lod == 2:
            b.pyramid(circle(mx, -3.4, 1.05, 4), 454.5, 470, C)
        else:
            b.lathe(mx, -3.4, [(1.0, 454.6), (0.85, 456.4), (0.85, 457.6), (0, 457.6)], C, n, 20)
            for i in range(n):
                t_ = math.tau * i / n
                b.beam(
                    (mx + 0.72 * math.cos(t_), -3.4 + 0.72 * math.sin(t_), 457.5),
                    (mx + 0.72 * math.cos(t_), -3.4 + 0.72 * math.sin(t_), 460.1),
                    0.17,
                    0.17,
                    C,
                )
            b.lathe(
                mx,
                -3.4,
                [(0.42, 458.2), (0.36, 459.0), (0.15, 459.5), (0.06, 459.55), (0.06, 459.97), (0, 459.97)],
                'bronze',
                b.pick(8, 5),
            )
            b.lathe(
                mx,
                -3.4,
                [
                    (0, 460.0),
                    (1.15, 460.0),
                    (1.15, 460.15),
                    (0.72, 460.8),
                    (0.48, 462.2),
                    (0.25, 464.8),
                    (0.08, 467.4),
                    (0.22, 467.7),
                    (0.08, 468.0),
                    (0.05, 470.2),
                    (0, 470.2),
                ],
                C,
                n,
                20,
            )
        if lod < 2:
            for y, s in ((2.45, 1), (-9.1, -1)):  # the oriels on its flanks
                n = b.pick(8, 6)
                y += s * 0.35
                b.lathe(
                    mx,
                    y,
                    [
                        (0.15, 441.2),
                        (0.55, 442.4),
                        (1.05, 443.6),
                        (1.05, 448.6),
                        (1.3, 448.7),
                        (1.3, 448.85),
                        (0.8, 449.7),
                        (0.45, 451.6),
                        (0.12, 455.2),
                        (0.2, 455.4),
                        (0.05, 455.7),
                        (0.04, 456.85),
                        (0, 456.85),
                    ][:4],
                    SW,
                    n,
                    20,
                )
                b.lathe(
                    mx,
                    y,
                    [
                        (0, 448.6),
                        (1.32, 448.6),
                        (1.32, 448.75),
                        (0.8, 449.6),
                        (0.45, 451.5),
                        (0.12, 455.2),
                        (0.2, 455.4),
                        (0.05, 455.7),
                        (0.04, 456.85),
                        (0, 456.85),
                    ],
                    C,
                    n,
                    20,
                )
                if lod == 0:
                    for k in (-1, 0, 1):
                        t_ = math.pi / 2 * s + k * math.tau / 8
                        b.box(
                            mx + 1.02 * math.cos(t_) - 0.22,
                            y + 1.02 * math.sin(t_) - 0.12,
                            446.4,
                            mx + 1.02 * math.cos(t_) + 0.22,
                            y + 1.02 * math.sin(t_) + 0.12,
                            447.6,
                            'dark',
                        )
    with b.part('gateway to the court'):
        if b.lod == 2:
            b.box(21.15, -11.0, FOOT, 25.9, 2.45, 424.2, S)
            b.face(
                [
                    (21.1, -3.17 - d, z)
                    for d, z in (
                        (-2.7, 407),
                        (2.7, 407),
                        (2.7, 414.4),
                        (1.6, 416.6),
                        (0, 417.1),
                        (-1.6, 416.6),
                        (-2.7, 414.4),
                    )
                ],
                'dark',
            )
            b.lathe(20.95, -9.25, [(2.3, FOOT), (2.3, 425)], S, 4)
            b.lathe(20.95, -9.25, [(2.8, 424.9), (0, 432.5)], R, 4)
            return
        x = 21.5
        ya, yb = 2.45, -11.0
        g = O(5.62, 406.3, 5.4, 10.75, 'arch', 1.3, 'dark', frame=(0.7, 0.12), frame_mat=SW, foot=True)
        wall(b, (x, ya), (x, yb), FOOT, 419.0, S, [g])
        q = [(25.9, ya), (x - 0.35, ya), (x - 0.35, yb), (25.9, yb)]
        wall(b, (25.9, ya), (x, ya), FOOT, 419.0, S)
        wall(b, (x, yb), (25.9, yb), 411, 419.0, S)
        for i in range(3):
            wall(
                b,
                q[i],
                q[i + 1],
                419.7,
                424.35,
                S,
                [O(6.05 + (k - 2.5) * 0.98, 420.6, 0.72, 1.7, 'rect', 0.25) for k in range(6)]
                if i == 1 and b.lod < 2
                else [],
            )
        p = [(25.9, ya), (x, ya), (x, yb), (25.9, yb)]
        b.rings([[(*v, 419.0) for v in p], [(*v, 419.7) for v in q]], SW, closed=False)
        b.flat(rect(x - 0.35, yb, 25.9, ya), 423.5, 'gravel')
        if b.lod < 2:
            i_ = [(25.9, ya - 0.4), (x + 0.05, ya - 0.4), (x + 0.05, yb + 0.4), (25.9, yb + 0.4)]
            [
                b.face([(*q[k], 424.35), (*q[k + 1], 424.35), (*i_[k + 1], 424.35), (*i_[k], 424.35)], SW)
                for k in range(3)
            ]
            [
                b.face([(*i_[k + 1], 423.5), (*i_[k], 423.5), (*i_[k], 424.35), (*i_[k + 1], 424.35)], S)
                for k in range(3)
            ]
            for y in (2.05, -0.4, -2.85, -5.3):
                b.box(x - 0.36, y - 0.62, 424.3, x + 0.11, y + 0.41, 425.45, SW)
            for X in (23.4,):
                b.box(X - 0.6, ya - 0.46, 424.3, X + 0.6, ya + 0.01, 425.45, SW)
            if b.lod == 0:
                for k in range(9):
                    y = 2.0 - k * 1.05
                    b.box(x - 0.3, y - 0.14, 418.75, x + 0.05, y + 0.14, 419.65, SW, bottom=True)
        n = b.pick(14, 8, 4)
        X, Y = 20.95, -9.25
        b.lathe(
            X,
            Y,
            [(2.1, FOOT), (2.1, 418.6), (2.35, 419.4), (2.35, 424.9)] if b.lod < 2 else [(2.3, FOOT), (2.3, 425)],
            S,
            n,
        )
        b.lathe(
            X,
            Y,
            [
                (2.3, 424.7),
                (2.95, 424.75),
                (2.95, 424.95),
                (2.35, 426.0),
                (1.52, 427.0),
                (1.15, 428.2),
                (0.69, 430.1),
                (0.25, 432.1),
                (0.08, 433.2),
                (0.16, 433.4),
                (0.04, 433.6),
                (0, 434.4),
            ]
            if b.lod < 2
            else [(2.8, 424.9), (0, 432.5)],
            R,
            n,
            40,
        )


def northwest(b):
    with b.part('north-west wing'):
        L = [(0, 425.8), (4.75, 421.2), (6.55, 419.3)]
        xs = (-59.4, -55.6, -51.4, -47.9, -44.6)
        wall(
            b,
            (-42.6, 25.6),
            (-61.8, 25.6),
            FOOT,
            419.4,
            S,
            [cross(b, -42.6 - x, 415.4, 1.9, 2.7) for x in xs] + [low(b, -42.6 - x, 1.8, 409.7, 3.3) for x in xs],
        )
        xs = (-53.6, -49.6, -45.6)
        wall(
            b,
            (-55.95, 13.4),
            (-42.6, 13.4),
            FOOT,
            419.4,
            S,
            [broad(b, x + 55.95, 3.2) for x in xs] + [cross(b, x + 55.95, 410.1, 2.7, 3.0, 3) for x in xs],
        )
        if b.lod == 0:
            b.band([(-55.95, 13.4), (-42.6, 13.4)], 414.83, 415.07, 0.12, SW, closed=False)
            b.band([(-42.6, 25.6), (-61.8, 25.6)], 414.83, 415.07, 0.12, SW, closed=False)
        ridge(b, (-65.55, 19.5), (-42.0, 19.5), L)
        [small(b, x, 19.5, 180, 423.5, 425.8, 0.97) for x in (-53.5, -49.4, -45.3)]
        [small(b, x, 19.5, 0, 422.85, 425.8, 0.97, 1.3, 0.9) for x in (-58.3, -54.3, -50.3, -46.3)]
    with b.part('north-west gable house'):
        x0, x1, y1 = -69.35, -61.8, 26.0
        m = 7.55 - (-65.5 - x0)
        l = x1 - x0
        w = -65.55
        wall(
            b,
            (x1, y1),
            (x0, y1),
            FOOT,
            420.0,
            S,
            [cross(b, u, 415.4, 1.9, 2.7) for u in (2.1, 5.6)]
            + [low(b, u, 1.8, 409.7, 3.3) for u in (2.1, 5.6)]
            + ([O(3.8, 420.4, 1.5, 2.2, 'arch', 0.3)] if b.lod < 2 else []),
            gable=[(3.75, 426.3)],
        )
        wall(b, (x1, 25.4), (x1, y1), FOOT, 419.4, S)
        wall(b, (x0, y1), (x0, 20.1), FOOT, 420.0, S, [cross(b, 3.0, 415.4, 1.9, 2.7), low(b, 3.0, 1.8, 409.7, 3.3)])
        wall(b, (x0, 20.1), (-71.1, 20.1), FOOT, 419.4, S)
        wall(
            b,
            (-71.1, 20.1),
            (-71.1, 13.4),
            FOOT,
            419.4,
            S,
            [cross(b, 3.35, 415.4, 2.4, 2.7, 3), low(b, 3.35, 2.0, 409.7, 3.3)],
            gable=[(3.35, 423.3)],
        )
        wall(b, (-71.1, 13.4), (-69.3, 13.4), FOOT, 419.4, S)
        ridge(b, (w, 18.4), (w, 27.0), [(0, 426.6), (3.1, 421.1), (4.6, 419.4)], cap=S)
        ridge(b, (-71.6, 16.7), (-64.3, 16.7), [(0, 423.85), (2.4, 421.1), (4.1, 419.3)], cap=S)


def pavilion(b):
    """The tall square house at the end of the west range, four oriels with copper spires at its corners."""
    x0, y0, x1, y1 = -42.6, 12.45, -31.8, 26.5
    q = rect(x0, y0, x1, y1)
    with b.part('pavilion'):

        def tw(u):
            return Stone(u, 415.65, 2.1, 3.1, 'arch', 0.5, posts=(0,), bar=417.75)

        for i in range(4):
            a, c = q[i], q[(i + 1) % 4]
            l = math.dist(a, c)
            us = [l / 2 - 4.0, l / 2, l / 2 + 4.0] if l > 12 else [l / 2 - 2.35, l / 2 + 2.35]
            ops = (
                [low(b, u, 1.7, 410.75, 3.0) for u in us]
                + [tw(u) for u in us]
                + [
                    cross(
                        b,
                        u,
                        421.05,
                        2.25 if (len(us) == 3 and k == 1) else 1.5,
                        1.85,
                        3 if (len(us) == 3 and k == 1) else 2,
                        1.0 if b.lod else 0.6,
                    )
                    for k, u in enumerate(us)
                ]
            )
            if b.lod < 2:
                ops += [O(l / 2 + (k - 2) * (l - 4) / 4.3, 425.85, 0.72, 1.05, 'rect', 0.25, 'dark') for k in range(5)]
            if b.lod == 0:
                ops += [O(u, 408.1, 1.0, 1.5, 'rect', 0.25, 'dark') for u in us]
            wall(b, a, c, FOOT, 427.0, S, ops)
        if b.lod == 0:
            b.band(q, 408.85, 409.15, 0.14, SW)
            for z in (415.45, 420.55, 424.65):
                b.sweep(q, [(-0.05, z - 0.15), (0.08, z - 0.15), (0.2, z), (0.2, z + 0.08), (-0.05, z + 0.2)], SW)
        r = lambda p, z: [(*v, z) for v in p]
        e, f = rect(-43.3, 11.75, -31.1, 27.05), rect(-40.95, 14.0, -33.6, 24.7)
        t = [(-37.2, 17.7, 433.75), (-37.2, 21.0, 433.75)]
        if b.lod == 2:
            f, h = e, 426.5
        else:
            h = 428.65
            b.rings([r(e, 426.35), r(e, 426.55), r(f, h)], R)
        b.lod < 2 and b.face(r(e, 426.35)[::-1], 'wood-dark')
        g = r(f, h)
        b.face([g[0], g[1], t[0]], R)
        b.face([g[1], g[2], t[1], t[0]], R)
        b.face([g[2], g[3], t[1]], R)
        b.face([g[3], g[0], t[0], t[1]], R)
    with b.part('oriels of the pavilion'):
        for x, y in ((-42.5, 12.5), (-32.0, 12.45), (-32.0, 26.5), (-42.5, 26.55)):
            if b.lod == 2:
                continue
            n = b.pick(8, 6)
            b.lathe(x, y, [(0.12, 421.9), (0.5, 422.7), (0.92, 423.7), (0.92, 427.2)], SW, n, 20)
            b.lathe(
                x,
                y,
                [
                    (0, 427.2),
                    (1.15, 427.2),
                    (1.15, 427.35),
                    (0.5, 428.1),
                    (0.27, 429.3),
                    (0.1, 430.35),
                    (0.17, 430.5),
                    (0.04, 430.7),
                    (0.03, 431.3),
                    (0, 431.3),
                ]
                if b.lod == 0
                else [(0, 427.2), (1.15, 427.25), (0.45, 428.3), (0, 431)],
                C,
                n,
                20,
            )
            if b.lod == 0:
                for k in range(8):
                    t_ = math.tau * (k + 0.5) / 8
                    if (math.cos(t_) > 0) == (x > -37) or (math.sin(t_) > 0) == (y > 19):
                        p = [
                            (
                                x + 0.92 * math.cos(t_) - s * 0.2 * math.sin(t_),
                                y + 0.92 * math.sin(t_) + s * 0.2 * math.cos(t_),
                            )
                            for s in (-1, 1)
                        ]
                        b.face([(*p[0], 425.7), (*p[1], 425.7), (*p[1], 426.9), (*p[0], 426.9)], 'glass')


def northeast(b):
    with b.part('north-east gable house'):
        x0, x1, y0, y1 = -2.0, 11.2, 12.45, 26.45
        m = 6.75
        h = [(0.95, 429.0), (2.05, 427.5), (3.15, 426.05), (4.3, 424.6), (5.45, 423.1), (6.65, 421.7)]
        ops = lambda M: (
            [cross(b, M + d, 415.3, 2.1, 2.9) for d in (-3.9, 0.0, 3.9)]
            + [low(b, M + d, 1.9, 409.5, 3.4) for d in (-3.9, 0.0, 3.9)]
        )
        for a, c, M in (((x0, y0), (x1, y0), 6.75), ((x1, y1), (x0, y1), 6.45)):
            if b.lod == 2:
                far_gable(b, a, c, FOOT, 419.6, [(13.2, 421), (M, 429), (0, 421)])
                continue
            wall(b, a, c, FOOT, 419.6, S, ops(M))
            g = steps(M, h, 419.6)
            slab(b, a, c, g, 0.6, S)
            P, _ = b.on_wall(a, c)
            if b.lod == 0:
                for d, z, w, hh in ((-2.0, 420.7, 1.7, 2.1), (2.0, 420.7, 1.7, 2.1), (0, 424.3, 1.3, 1.7)):
                    b.block(a, c, M + d - w / 2 - 0.2, M + d + w / 2 + 0.2, z - 0.2, z + hh + 0.2, 0.07, SW)
                    b.face(
                        [
                            P(M + d + k, v, 0.09)
                            for k, v in ((-w / 2, z), (w / 2, z), (w / 2, z + hh), (-w / 2, z + hh))
                        ],
                        'glass',
                    )
                b.band([a, c], 419.45, 419.75, 0.15, SW, closed=False)
        W = [y1 - v for v in (23.6, 19.35, 15.1)]
        wall(
            b,
            (x0, y1),
            (x0, y0),
            FOOT,
            419.5,
            S,
            [cross(b, u, 414.5, 2.0, 3.0) for u in W] + [low(b, u, 1.9, 409.5, 3.4) for u in W],
        )
        wall(b, (x1, y0), (x1, y1), FOOT, 419.5, S)
        if b.lod == 0:
            b.band([(x0, y1), (x0, y0)], 414.05, 414.3, 0.12, SW, closed=False)
        g_ = 0.4 if b.lod < 2 else 0.02
        ridge(b, (4.78, y0 + g_), (4.78, y1 - g_), [(0, 427.7), (6.0, 420.3), (7.5, 419.1)])
        big(b, 4.78, 19.5, 270, 424.85, 427.7, 1.233, 2.6)
        [small(b, 4.78, v, 270, 422.6, 427.7, 1.233) for v in (23.4, 15.5)]
    with b.part('north-east wing'):
        L = [(0, 426.3), (5.5, 420.25), (6.8, 419.15)]
        xs = (13.1, 16.7, 20.4, 24.3, 27.9, 31.4)
        wall(
            b,
            (33.8, 25.15),
            (11.2, 25.15),
            FOOT,
            419.3,
            S,
            [cross(b, 33.8 - x, 415.3, 2.2, 2.9) for x in xs] + [low(b, 33.8 - x, 1.9, 409.5, 3.4) for x in xs],
        )
        xs = (13.4, 16.8, 20.2)
        wall(
            b,
            (11.2, 13.75),
            (22.2, 13.75),
            FOOT,
            419.3,
            S,
            [cross(b, x - 11.2, 415.3, 2.1, 2.9) for x in xs] + [low(b, x - 11.2, 1.9, 409.5, 3.4) for x in xs],
        )
        if b.lod == 0:
            b.band([(33.8, 25.15), (11.2, 25.15)], 414.6, 414.85, 0.12, SW, closed=False)
        ridge(b, (5.0, 19.3), (39.5, 19.3), L)
        [big(b, x, 19.3, 0, 425.1, 426.3, 1.1) for x in (14.8, 22.3, 29.9)]
        [small(b, x, 19.3, 180, 422.65, 426.3, 1.1) for x in (13.1, 16.7, 20.2)]
        b.lod == 2 or b.chimney(33.7, 18.9, 424, 429.5, 1.1, 0.9, 'brick')


# --- entrance, school wing


def entrance(b):
    x, y = 36.95, 26.05
    with b.part('entrance'):
        a0, a1, r = -98.0, -38.0, 12.45
        l = r * math.radians(a1 - a0)
        m = r * math.radians(-65.0 - a0)
        arches = [O(m + d, 415.15, 1.95, 3.2, 'arch', 0.45) for d in (-2.75, 0, 2.75)] + [
            O(m + d, 415.6, 1.1, 2.0, 'rect', 0.25) for d in (-4.9, 4.9)
        ]
        wall(b, (34.2, 13.8), (35.3, 13.7), 410, 420.2, S)
        P = b.bow(x, y, r, a0, a1, 410, 420.2 if b.lod < 2 else 419.8, S, arches if b.lod < 2 else [])
        with b.at(x, y, turn=-65.0):  # the stepped gable, straight across the bow
            a, c = (r + 0.05, -4.7), (r + 0.05, 4.7)
            h = [(0.42, 428.2), (1.0, 427.3), (2.15, 425.6), (3.2, 423.9), (4.1, 422.6), (4.7, 421.4)]
            Q, _ = b.on_wall(a, c)
            far_gable(b, a, c, 418.5, 421.4, [(4.7, 428)]) if b.lod == 2 else slab(
                b, a, c, steps(4.7, h, 419.3), 0.55, S
            )
            b.lod == 2 or b.flat(
                [(r - 0.5, -4.7), (r + 0.05, -4.7), (r + 0.05, 4.7), (r - 0.5, 4.7)], 419.3, S, up=False
            )
            if b.lod < 2:
                b.block(a, c, 4.7 - 1.45, 4.7 + 1.45, 419.75, 422.95, 0.06, SW)
                [
                    b.face(
                        [Q(4.7 + d + k, v, 0.09) for k, v in ((-0.36, z), (0.36, z), (0.36, z + g), (-0.36, z + g))],
                        'glass',
                    )
                    for d in (-0.86, 0, 0.86)
                    for z, g in ((419.95, 1.6), (421.7, 1.05))
                ]
        n = b.pick(8, 5, 2)
        T = [
            (x + (r + 0.7) * math.cos(t), y + (r + 0.7) * math.sin(t), 419.9)
            for t in np.radians(np.linspace(a0 - 2, a1 + 4, n + 1))
        ]
        U = [(36.5 + 9.7 * i / n, 19.3 + 5.5 * (i / n) ** 2, 426.2) for i in range(n + 1)]
        for i in range(n):
            b.face([T[i], T[i + 1], U[i + 1], U[i]], R)
        b.face(U + [(44.4, 27.0, 426.2), (39.0, 27.0, 426.2)], Z)
        b.face([(44.4, 27.0, 422), (39.0, 27.0, 422), (39.0, 27.0, 426.2), (44.4, 27.0, 426.2)], Z)
        b.face([T[n], (44.4, 27.0, 419.9), U[n]], R)
        b.face([(44.4, 27.0, 419.9), (44.4, 27.0, 426.2), U[n]], R)
        R_ = 17.6
        A0, A1 = -96.5, -43.5
        L = R_ * math.radians(A1 - A0)
        M = R_ * math.radians(-65.3 - A0)
        P = b.bow(
            x,
            y,
            R_,
            A0,
            A1,
            FOOT,
            414.5,
            S,
            [
                O(
                    M + d,
                    408.0,
                    2.75,
                    4.85,
                    'arch',
                    0.55,
                    'door' if b.lod == 0 else 'glass',
                    frame=(0.35, 0.12),
                    frame_mat=SW,
                )
                for d in (-3.42, 0, 3.42)
            ]
            + [O(M + d, 409.6, 1.0, 1.9, 'rect', 0.25) for d in (-6.4, 6.4)]
            if b.lod < 2
            else [],
            2.2,
        )
        N = 8
        q = [P(L * i / N, 0)[:2] for i in range(N + 1)]
        w = [
            (x + 12.4 * math.cos(t), y + 12.4 * math.sin(t))
            for t in np.radians(np.linspace(a1 - 1, a0 + 1, b.pick(7, 7, 3)))
        ]
        b.flat(q + w, 413.75, 'paving')
        if b.lod < 2:
            b.face([(*p, 414.5) for p in q] + [P(L * (8 - i) / 8, 414.5, -0.3) for i in range(9)], SW)
            [
                b.face(
                    [
                        P(L * (i + 1) / 8, 413.7, -0.3),
                        P(L * i / 8, 413.7, -0.3),
                        P(L * i / 8, 414.5, -0.3),
                        P(L * (i + 1) / 8, 414.5, -0.3),
                    ],
                    SW,
                )
                for i in range(8)
            ]
        if b.lod == 0:
            for k, (h, d) in enumerate(((407.95, 0.6), (407.75, 1.0), (407.55, 1.4))):
                c0, c1 = M - 5.6 - 0.35 * k, M + 5.6 + 0.35 * k
                p = [P(c0 + (c1 - c0) * i / 7, 0, d)[:2] for i in range(8)]
                b.prism(p + [P(c1 - (c1 - c0) * i / 7, 0, -0.1)[:2] for i in range(8)], 406.5, h, 'paving')
            b.sweep(
                [P(L * i / 8, 0)[:2] for i in range(9)],
                [(-0.05, 413.35), (0.12, 413.35), (0.25, 413.6), (0.25, 413.7), (-0.05, 413.8)],
                SW,
                closed=False,
            )


def school(b):
    """The slanting wing towards the Limmat, once the school of arts and crafts: a high part by the entrance, a low one behind a terrace."""
    with b.at(54.15, 23.6, turn=-50.4):
        with b.part('school, high part'):
            x0, x1, y0, y1 = -12.0, 12.55, -8.4, 8.55
            N = [x1 - v for v in (10.2, 6.8, 3.4, 0.0, -3.4, -6.8, -10.0)]
            g = [O(u, 419.9, 2.1, 2.55, 'segment', 0.35, rise=0.4) for u in N]
            wall(
                b,
                (x1, y1),
                (x0, y1),
                FOOT,
                423.35,
                S,
                [low(b, u, 1.9, 409.7, 3.4) for u in N] + [cross(b, u, 415.3, 2.2, 2.85) for u in N] + g,
            )
            wall(b, (x0, y1), (x0, y0 + 6), FOOT, 423.35, S)
            wall(
                b,
                (x0, 2.2),
                (x0, y0),
                FOOT,
                423.35,
                S,
                [O(u, 419.9, 1.15, 2.3, 'arch', 0.3) for u in (2.2, 3.6, 5.0, 6.4)]
                + [cross(b, 3.0, 415.3, 2.2, 2.8), cross(b, 6.4, 415.3, 2.2, 2.8)]
                if b.lod < 2
                else [],
            )
            wall(b, (x0, y0), (x1 - 8.7, y0), FOOT, 421.7, S)
            wall(
                b,
                (x1 - 8.7, y0),
                (x1, y0),
                FOOT,
                421.7,
                S,
                [low(b, u, 1.5, 409.7, 3.6) for u in (4.3, 6.35)]
                + [
                    O(1.55, 412.2, 1.45, 3.6, 'arch', 0.35),
                    cross(b, 2.1, 415.6, 1.35, 2.7),
                    cross(b, 5.55, 415.3, 3.5, 2.9, 4),
                ]
                + (
                    [O(5.55 + d, 419.35, 0.72, 1.2, 'rect', 0.25) for d in (-1.3, -0.43, 0.43, 1.3)]
                    + [O(2.1 + d, 419.35, 0.62, 1.2, 'rect', 0.25) for d in (-0.4, 0.4)]
                    if b.lod == 0
                    else []
                ),
            )
            wall(
                b,
                (x1, y0),
                (x1, y1),
                FOOT,
                421.9,
                S,
                [cross(b, 3.0, 415.3, 1.5, 2.8)],
                gable=[(y1 - y0, 423.2), (4.0, 422.6)],
            )
            if b.lod == 0:
                b.band([(x1 - 8.7, y0), (x1, y0), (x1, -2.6)], 414.7, 414.95, 0.12, SW, closed=False)
                b.band([(x1, y1), (x0, y1)], 414.7, 414.95, 0.12, SW, closed=False)
                b.band([(x1, y1), (x0, y1)], 419.0, 419.25, 0.12, SW, closed=False)
            u = [(-7.95, -4.45, 427.3), (8.05, -4.45, 427.3), (8.05, 5.2, 427.3), (-7.95, 5.2, 427.3)]
            e = [(-12.95, -9.55, 422.6), (13.5, -9.55, 421.55), (13.5, 9.7, 423.2), (-13.0, 9.7, 423.2)]
            t = [(-3.4, 0, 432.6), (3.4, 0, 432.6)]
            for i in range(4):
                j = (i + 1) % 4
                b.face([e[i], e[j], u[j]], R)
                b.face([e[i], u[j], u[i]], R)
                lo = [(*e[k][:2], e[k][2] - 0.22) for k in (i, j)]
                b.lod == 2 or b.face([lo[0], lo[1], e[j], e[i]], R)
            ed = 0.22 if b.lod < 2 else 0
            b.face([(*p[:2], p[2] - ed) for p in (e[2], e[1], e[0])], R)
            b.face([(*p[:2], p[2] - ed) for p in (e[3], e[2], e[0])], R)
            b.face([u[0], u[1], t[1], t[0]], R)
            b.face([u[1], u[2], t[1]], R)
            b.face([u[2], u[3], t[0], t[1]], R)
            b.face([u[3], u[0], t[0]], R)
        with b.part('school, low part'):
            y0, xs = -2.6, [13.8, 15.85, 17.9, 19.95, 22.0, 24.05, 26.1]
            wall(b, (12.5, y0), (28.1, y0), 413, 419.3, S, [O(x - 12.5, 415.1, 1.7, 2.75, 'arch', 0.4) for x in xs])
            N = [35.85 - v for v in (33.6, 29.6, 25.6, 21.6, 17.6, 14.4)]
            wall(
                b,
                (35.85, 8.5),
                (12.5, 8.5),
                FOOT,
                419.3,
                S,
                [low(b, u, 1.9, 409.7, 3.4) for u in N] + [cross(b, u, 415.0, 2.3, 2.85) for u in N],
            )
            ridge(
                b,
                (8.0, 3.15),
                (33.0, 3.15),
                [(0, 426.4), (4.75, 420.45), (6.6, 419.2)],
                l2=[(0, 426.4), (4.6, 420.45), (6.45, 419.2)],
            )
            for x in (16.3, 20.6, 24.8):
                small(b, x, 3.15, 180, 422.65, 426.4, 1.253)
            for x in (15.6, 24.0, 31.2):
                big(b, x, 3.15, 0, 425.15, 426.4, 1.29)
            for x, v, z in (
                (8.7, -4.8, 430.5),
                (15.1, -3.0, 428.6),
                (14.6, 1.1, 429.0),
                (19.45, 1.2, 429.1),
                (22.0, 3.0, 428.8),
                (11.9, 1.65, 428.95),
                (11.9, -3.05, 428.6),
            ):
                b.chimney(x, v, 419, z, 1.0, 1.15, 'brick')
        with b.part('school, house at the end'):
            q = [(27.95, -2.4), (27.95, -8.5), (35.95, -8.5), (35.95, 8.5)]
            e = [cross(b, u, 415.0, 3.5, 2.8, 4) for u in (4.95, 12.3)] + [
                low(b, u, 1.95, 409.6, 3.45) for u in (4.95, 12.3)
            ]
            walls(b, q, 419.3, {1: [cross(b, 4.0, 415.0, 2.3, 2.8), low(b, 4.0)], 2: e})
            wall(b, (35.95, 8.5), (35.8, 8.5), FOOT, 419.3, S)
            w = [(0, 426.5), (3.9, 420.5), (5.25, 419.2)]
            t0, t1 = -3.15, 3.2
            P = lambda X, Y, z: (X, Y, z)
            lv = [
                ((32.15, 32.15), (t0, t1), 426.5),
                ((28.3, 36.0), (-7.85, 7.8), 420.5),
                ((26.95, 37.35), (-9.6, 9.6), 419.2),
            ]
            lv = lv if b.lod < 2 else [lv[0], lv[2]]
            rr = lambda v: [
                (v[0][0], v[1][0], v[2]),
                (v[0][1], v[1][0], v[2]),
                (v[0][1], v[1][1], v[2]),
                (v[0][0], v[1][1], v[2]),
            ]
            b.rings([rr(v) for v in lv[::-1]], R)
            lo = rr(lv[-1])
            b.lod < 2 and b.rings([[(*p[:2], p[2] - 0.22) for p in lo], lo], R)
            b.face([(*p[:2], p[2] - (0.22 if b.lod < 2 else 0)) for p in lo[::-1]], R)
            for v in (-3.9, 3.7):
                big(b, 32.15, v, 90, 424.85, 426.5, 1.54, 3.0)
            with b.at(32.15, -3.15):
                big(b, 0, 0, 180, 424.85, 426.5, 1.276, 2.6)
        with b.part('terrace'):
            xs = [13.55, 15.7, 17.9, 20.05, 22.2, 24.35, 26.5]
            wall(
                b,
                (12.5, -8.55),
                (28.0, -8.55),
                FOOT,
                414.6,
                S,
                [O(x - 12.5, 409.6, 1.6, 3.65, 'arch', 0.4) for x in xs],
            )
            b.flat(rect(12.5, -8.55, 28.0, -2.6), 413.75 if b.lod < 2 else 414.6, 'paving')
            b.lod == 2 or (
                b.flat(rect(12.5, -8.55, 28.0, -8.2), 414.6, SW),
                b.wall((28.0, -8.2), (12.5, -8.2), 413.7, 414.6, SW),
                b.wall((12.5, -8.2), (12.5, -8.55), 406, 414.6, S),
                b.wall((28.0, -8.55), (28.0, -8.2), 406, 414.6, S),
            )


# --- the round towers


def towers(b):
    with b.part('stair towers'):
        for x, y in ((-41.35, -36.42), (-41.35, -19.55), (7.35, -36.42), (7.35, -19.7)):
            n = b.pick(14, 7, 4)
            b.lathe(
                x,
                y,
                [(2.05, FOOT), (2.05, 413.5), (1.9, 413.95), (1.9, 426.75)]
                if b.lod == 0
                else [(1.95, FOOT), (1.95, 426.75)],
                S,
                n,
                40,
            )
            b.lathe(
                x,
                y,
                [
                    (1.85, 426.55),
                    (2.65, 426.6),
                    (2.65, 426.8),
                    (2.22, 428.1),
                    (1.42, 429.2),
                    (1.08, 430.5),
                    (0.2, 437.4),
                ]
                if b.lod == 0
                else [(1.85, 426.7), (2.65, 426.7), (1.3, 429.4), (0.2, 437.4)]
                if b.lod == 1
                else [(2.6, 426.6), (0, 437.5)],
                R,
                n,
                40,
            )
            if b.lod < 2:
                b.lathe(
                    x,
                    y,
                    [(0.2, 437.35), (0.07, 438.9), (0.17, 439.15), (0, 440.6 if (x, y) == (-41.35, -36.42) else 440.0)]
                    if b.lod == 0
                    else [(0.2, 437.35), (0, 440)],
                    C,
                    b.pick(8, 5),
                    40,
                )
            if b.lod == 0:
                s = 1 if y > -28 else -1
                e = 1 if x > -17 else -1
                for z, t in (
                    (410.2, 90 * s),
                    (416.8, 90 * s - s * e * 40),
                    (421.5, 90 * s + s * e * 30),
                    (425.0, 90 * s),
                ):
                    t = math.radians(t)
                    u, v = math.cos(t), math.sin(t)
                    p = [(x + 1.93 * u - k * 0.27 * v, y + 1.93 * v + k * 0.27 * u) for k in (-1, 1)]
                    b.block(p[0], p[1], 0, 0.54, z - 0.1, z + 1.25, 0.14, 'dark')
    with b.part('round tower in the west'):
        if b.lod == 2:
            b.lathe(-70.95, -22.0, [(4.05, FOOT), (4.05, 432.7)], S, 5, 40)
            b.lathe(-70.95, -22.0, [(4.9, 432.6), (2.9, 435.4), (0, 448)], R, 5, 40)
        else:
            west_tower(b)
    with b.part('round tower by the entrance'):
        if b.lod == 2:
            b.lathe(37.42, 25.0, [(4.1, FOOT), (4.1, 426.3)], S, 5, 40)
            b.lathe(37.42, 25.0, [(5.2, 426.2), (3.0, 430.4), (0, 441.5)], R, 5, 40)
            return
        x, y = 37.42, 25.0
        at = lambda deg: math.radians(deg - 10) * 3.95
        three = (
            [O(at(d), 415.0, 1.25, 2.9, 'arch', 0.35) for d in (62, 82, 102, 122)]
            + [O(at(d), 409.8, 1.25, 3.0, 'arch', 0.35) for d in (62, 82, 102, 122)]
            + [O(at(d), 420.6, 1.0, 1.6, 'rect', 0.3) for d in (70, 114)]
        )
        b.bow(x, y, 3.95, 10, 190, FOOT, 426.2, S, three if b.lod < 2 else [], 1.1)
        b.bow(x, y, 3.95, 190, 370, 418, 426.2, S, [], 1.5)
        if b.lod == 0:
            [
                b.lathe(x, y, [(3.9, z - 0.15), (4.1, z - 0.1), (4.1, z + 0.1), (3.9, z + 0.15)], SW, n, 40)
                for z in (414.3, 419.0)
            ]
        b.lathe(
            x,
            y,
            [
                (3.9, 426.05),
                (5.3, 426.1),
                (5.35, 426.45),
                (4.78, 428.2),
                (3.8, 429.2),
                (3.1, 430.2),
                (2.5, 432.2),
                (2.0, 434.2),
                (1.41, 436.2),
                (0.25, 440.2),
            ]
            if b.lod < 2
            else [(5.3, 426.2), (3.1, 430.2), (0, 441.5)],
            R,
            n,
            40,
        )
        if b.lod < 2:
            b.lathe(
                x,
                y,
                [(0.25, 440.1), (0.08, 443.3), (0.22, 443.55), (0.05, 443.8), (0.04, 445.8), (0, 445.8)],
                C,
                b.pick(8, 5),
                40,
            )


def west_tower(b):
    x, y = -70.95, -22.0
    n = b.pick(20, 10, 6)
    win = lambda u, z, w, h: O(u, z, w, h, 'rect', 0.35)
    P, l = b.on_bow(x, y, 3.85, 100, 285)
    at = lambda deg: math.radians(deg - 100) * 3.85
    ops = (
        [win(at(d), 414.35, 2.3, 3.2) for d in (225,)]
        + [win(at(d), 420.5, 0.85, 1.6) for d in (165, 205, 245)]
        + [win(at(d), 424.6, 1.15, 1.6) for d in (150, 195, 240)]
        + [win(at(d), 409.9, 1.2, 2.2) for d in (200,)]
    )
    b.bow(x, y, 3.85, 100, 285, FOOT, 428.3, S, ops if b.lod < 2 else [], 1.1)
    b.bow(x, y, 3.85, -75, 100, 416, 428.3, S, [], 1.1)
    top = [O(4.2 * math.radians(d), 430.6, 1.1, 1.45, 'rect', 0.3) for d in range(15, 360, 30)]
    b.bow(x, y, 4.2, 0, 360, 429.2, 432.7, S, top if b.lod < 2 else [], 1.1)
    b.lathe(x, y, [(3.9, 428.2), (4.2, 429.25)], S, b.pick(20, 20), 40)
    if b.lod == 0:
        for i in range(18):
            t = math.tau * i / 18
            b.box(
                x + 4.0 * math.cos(t) - 0.16,
                y + 4.0 * math.sin(t) - 0.16,
                427.7,
                x + 4.0 * math.cos(t) + 0.16,
                y + 4.0 * math.sin(t) + 0.16,
                429.1,
                SW,
                bottom=True,
            )
        b.lathe(x, y, [(3.8, 414.0), (4.02, 414.05), (4.02, 414.25), (3.8, 414.35)], SW, n, 40)
    b.lathe(
        x,
        y,
        [
            (4.1, 432.55),
            (5.05, 432.6),
            (5.05, 432.8),
            (3.75, 434.1),
            (3.05, 435.2),
            (2.65, 436.2),
            (1.73, 440.1),
            (0.78, 444.1),
            (0.2, 446.8),
        ]
        if b.lod < 2
        else [(5.0, 432.7), (3.0, 435.2), (0, 448)],
        R,
        n,
        40,
    )
    if b.lod < 2:
        b.lathe(
            x,
            y,
            [(0.22, 446.7), (0.08, 449.1), (0.24, 449.4), (0.05, 449.65), (0.04, 450.9), (0, 450.9)],
            C,
            b.pick(8, 5),
            40,
        )


def finials(b):
    """Balls and rods on the ends of the ridges, each at the scan's place and height."""
    with b.part('finials'):
        for x, y, z0, z in (
            (30.72, -5.95, 456.1, 457.5),
            (30.75, -0.95, 456.1, 457.3),
            (-36.25, -28.3, 436.7, 438.5),
            (2.4, -28.3, 436.7, 438.3),
            (-37.35, 21.1, 433.6, 436.4),
            (-37.2, 17.85, 433.6, 436.3),
            (52.0, 26.15, 432.4, 434.6),
            (56.5, 20.75, 432.4, 434.6),
            (-62.3, -33.25, 426.3, 427.8),
            (28.45, -33.15, 426.3, 427.8),
            (77.1, 0.95, 426.3, 428.0),
            (72.2, 6.7, 426.2, 428.3),
            (-65.9, -4.05, 429.7, 430.8),
            (-65.6, 24.4, 426.4, 427.9),
            (-61.9, 20.0, 425.6, 428.2),
        ):
            b.lathe(x, y, [(0.1, z0), (0.05, z - 0.45), (0.16, z - 0.28), (0, z)], C, 5, 40)


# --- the extension of 2016

E = dict(
    A=(-41.4, 26.6, 419.6),
    B=(-32.3, 26.6, 419.8),
    C=(-27.0, 34.2, 420.5),
    D=(-7.3, 29.5, 430.0),
    E=(26.3, 55.3, 423.5),
    N=(40.2, 42.8, 428.1),
    F=(48.9, 34.9, 421.5),
    Q=(50.6, 36.3, 420.5),
    G=(52.6, 38.0, 419.4),
    H=(55.1, 53.9, 419.5),
    I=(45.6, 54.3, 425.6),
    J=(36.9, 79.1, 426.2),
    K=(23.5, 80.0, 430.2),
    L=(17.5, 73.8, 424.0),
    M=(-5.4, 49.8, 428.6),
    W=(-35.4, 49.9, 423.6),
)
RING = 'ABCDENFQGHIJKLMW'
P1 = lambda x, y: (
    -0.3356 * x - 0.336 * y + 436.53
)  # the slopes over the great passage, over the small one by the pavilion
P2 = lambda x, y: 0.5422 * x + 0.2439 * y + 405.89
_p3 = np.linalg.solve(
    np.array([(-32.3, 26.6, 1), (-41.0, 28.0, 1), (-38.0, 39.8, 1)]), np.array([413.35, 411.45, 408.25])
)
P3 = lambda x, y: float(_p3 @ (x, y, 1))


def extension(b):
    G = 405.2
    V = {k: E[k][:2] for k in E}
    ring = [V[k] for k in RING]
    body = Polygon(ring)
    big_ = Polygon([(-300, -300), (300, -300), (300, 300), (-300, 300)])

    def half(f):  # where a slope lies above the ground
        g = [(x, y) for x, y in ((-300, -300), (300, -300), (300, 300), (-300, 300))]
        out = []
        for p, q in zip(g, g[1:] + g[:1]):
            a, c = f(*p) - G, f(*q) - G
            if a >= 0:
                out.append(p)
            if (a >= 0) != (c >= 0):
                t = a / (a - c)
                out.append((p[0] + t * (q[0] - p[0]), p[1] + t * (q[1] - p[1])))
        return Polygon(out)

    pass1 = body.intersection(half(P1)).intersection(half(P2))
    small_ = Polygon([V['A'], V['B'], V['C'], (-38.0, 39.8)])
    over = half(lambda x, y: P2(x, y) - P1(x, y) + G)  # there P1 is the lower of the two

    def foot(x, y, a=None):
        z = G
        if pass1.buffer(0.02).contains(Polygon([(x - 1e-3, y), (x + 1e-3, y), (x, y + 1e-3)])):
            z = max(z, min(P1(x, y), P2(x, y)))
        if b.lod < 2 and small_.buffer(0.02).contains(Polygon([(x - 1e-3, y), (x + 1e-3, y), (x, y + 1e-3)])):
            z = max(z, P3(x, y))
        return z

    round_ = lambda u, z, w=1.1: O(u, z - w / 2, w, w, 'round', 0.5)
    ops = {
        'WA': [round_(5.35 + 1.47 * i, 410.65 - 1.45 * j) for i in range(3) for j in range(3)]
        + [round_(14.6, 415.2), round_(16.15, 415.2), O(20.2, 413.6, 4.1, 3.85, 'rect', 0.2, 'bronze')],
        'CD': [round_(13.65 + 1.4 * i, 414.35) for i in range(4)],
        'GH': [round_(2.55 + 1.54 * i, z) for i in range(3) for z in (415.75, 414.2)],
        'HI': [round_(4.7, z) for z in (413.3, 411.7)],
        'IJ': [O(6.6, 416.0, 12.6, 2.05, 'rect', 0.5, 'dark'), O(19.6, 416.0, 12.0, 2.05, 'rect', 0.5, 'dark')],
        'JK': [O(7.0, 416.0, 12.3, 2.05, 'rect', 0.5, 'dark')]
        + [round_(u, 421.05) for u in (3.86, 5.3, 6.75)]
        + [round_(3.96 + 1.52 * i, 406.75) for i in range(5)],
        'KL': [round_(u, 409.8) for u in (4.2, 5.7, 7.2)],
        'LM': [round_(19.0 + 1.37 * i, 421.0) for i in range(5)] + [round_(7.7, z) for z in (414.5, 412.9)],
        'MW': [round_(u, z) for u in (13.0, 14.6) for z in (424.85, 423.3)],
    }
    with b.part('extension'):
        n = len(RING)
        for i in range(n):
            a, c = RING[i], RING[(i + 1) % n]
            p, q = V[a], V[c]
            l = math.dist(p, q)
            at = lambda u: (p[0] + (q[0] - p[0]) * u / l, p[1] + (q[1] - p[1]) * u / l)
            k = max(2, int(l / 0.1))
            s = np.linspace(0, l, k + 1)
            z = [foot(*at(u)) for u in s]
            pts = [(s[0], z[0])]
            for j in range(1, k):  # the bends of the foot line only
                if abs((z[j + 1] - z[j]) - (z[j] - z[j - 1])) > 0.004:
                    pts.append((s[j], z[j]))
            pts.append((l, z[k]))
            face = Polygon(pts + [(l, E[c][2]), (0, E[a][2])]).buffer(0)
            P, _ = b.on_wall(p, q)
            o = ops.get(a + c, []) if b.lod < 2 else []
            holes = unary_union([Polygon(x.outline()) for x in o]) if b.lod == 0 and o else None
            f = face.difference(holes) if holes else face
            for g in f.geoms if hasattr(f, 'geoms') else [f]:
                if g.geom_type == 'Polygon' and g.area > 1e-3:
                    g = g.simplify((0, 0.01, 1.0)[b.lod]) if b.lod else g
                    g = orient(g)
                    b.face(
                        [P(u, v) for u, v in list(g.exterior.coords)[:-1]],
                        K,
                        [[P(u, v) for u, v in list(h.coords)[:-1]] for h in g.interiors],
                    )
            for x in o:
                b._opening(x, P, K, G, None) if b.lod == 0 else b.face(
                    [P(u, v, 0.06) for u, v in x.outline(n=4)], x.glass
                )
        lid = lambda g, f, m=K: [
            b.face([(x, y, f(x, y)) for x, y in list(orient(h).exterior.coords)[:-1]][::-1], m)
            for h in (g.geoms if hasattr(g, 'geoms') else [g])
            if h.geom_type == 'Polygon' and h.area > 0.05
        ]
        lid(pass1.intersection(over), P1)
        lid(pass1.difference(over), P2)
        b.lod == 2 or lid(small_, P3)
        w0, w1 = (-38.0, 39.8), V['C']
        f0, f1 = (-38.0, 39.82), V['C']
        b.lod == 2 or b.face([(*w0, P3(*w0)), (*w1, P3(*w1)), (*f1, G), (*f0, G)][::-1], K)
        for t in ('KJIN', 'DEM', 'MEL', 'WDM', 'KNL', 'ACW', 'CDW', 'IHGQ', 'FNIQ', 'LNE', 'ABC'):
            q = [E[k] for k in t]
            q = q if Polygon([p[:2] for p in q]).exterior.is_ccw else q[::-1]
            b.face(q, Z) if len(q) == 3 else [b.face([q[0], q[1], q[2]], Z), b.face([q[0], q[2], q[3]], Z)]
