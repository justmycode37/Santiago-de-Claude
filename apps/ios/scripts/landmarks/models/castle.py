"""Walls with battlements, for the castles of Bellinzona."""

import math


def rampart(b, outer, inner, top, foot, mat, section=None, caps=(True, True), mid=0.0):
    """A free-standing wall between two lines of equally many points (x, y); walking along them the outer one is on the right. top: the height of
    the wall at each point (or one for all), foot: how far down it goes. section: its top across as [(part of the width 0 to 1, height over top)].
    From afar only the bends of more than 0.8 m stay, at the middle level those of more than `mid`."""
    n = len(outer)
    T = top if isinstance(top, (list, tuple)) else [top] * n
    F = foot if isinstance(foot, (list, tuple)) else [foot] * n
    S = section or [(0, 0), (1, 0)]
    if b.lod == 2 or b.lod and mid:
        k = bends([(*outer[i], T[i]) for i in range(n)], b.pick(0, mid, 0.8))
        outer, inner, T, F = ([q[i] for i in k] for q in (outer, inner, T, F))
        n = len(k)
    R = [
        [(*outer[i], F[i])]
        + [
            (outer[i][0] + (inner[i][0] - outer[i][0]) * t, outer[i][1] + (inner[i][1] - outer[i][1]) * t, T[i] + h)
            for t, h in S
        ]
        + [(*inner[i], F[i])]
        for i in range(n)
    ]
    for p, q in zip(R, R[1:]):
        for j in range(len(p) - 1):
            b.add([p[j], q[j], q[j + 1], p[j + 1]], [(0, 1, 2), (0, 2, 3)], mat)
    if caps[0]:
        b.face(R[0], mat)
    if caps[1]:
        b.face(R[-1][::-1], mat)


def bends(p, tol):
    """Which points of a line in space matter: the ends and those farther than tol from what is left without them."""

    def far(i, j):
        d = [p[j][k] - p[i][k] for k in range(3)]
        q = sum(v * v for v in d)
        best = (tol, None)
        for m in range(i + 1, j):
            w = [p[m][k] - p[i][k] for k in range(3)]
            t = max(0, min(1, sum(a * c for a, c in zip(w, d)) / q)) if q else 0
            best = max(best, (math.dist(w, [t * v for v in d]), m), key=lambda e: e[0])
        m = best[1]
        return [i, j] if m is None else far(i, m)[:-1] + far(m, j)

    return far(0, len(p) - 1)


def lengths(path):
    s = [0]
    for p, q in zip(path, path[1:]):
        s.append(s[-1] + math.hypot(q[0] - p[0], q[1] - p[1]))
    return s


def merlons(b, path, top, places, w, h, t, mat, tail=True, back=0.0):
    """Merlons on a line of points (the wall's outer edge, outside on the right): the middles of them in metres along it, or (first, step, last).
    tail: with the swallow's tail ('near': at the near level only, 'plain': there with two straight edges). back: how far behind the edge. From afar
    there are none."""
    if b.lod == 2:
        return
    L = lengths(path)
    T = top if isinstance(top, (list, tuple)) else [top] * len(path)
    if isinstance(places, tuple):
        a, d, e = places
        places = [a + d * i for i in range(int((e - a) / d + 1e-6) + 1)]
    for m in places:
        i = max(k for k in range(len(L) - 1) if L[k] <= m + 1e-6)
        P, l = b.on_wall(path[i], path[i + 1])
        z = lambda s: T[i] + (T[i + 1] - T[i]) * (s - L[i]) / (L[i + 1] - L[i])
        u = m - L[i]
        g = w / 2
        top_ = (
            [(g, h), (-g, h)]
            if not tail or (b.lod and tail != True)
            else [(g, h), (0, h - 0.5), (-g, h)]
            if tail == 'plain'
            else b.pick(
                [
                    (g, h),
                    (0.3 * w, h - 0.08),
                    (0.12 * w, h - 0.28),
                    (0, h - 0.52),
                    (-0.12 * w, h - 0.28),
                    (-0.3 * w, h - 0.08),
                    (-g, h),
                ],
                [(g, h), (0, h - 0.5), (-g, h)],
            )
        )
        o = [(u - g, z(m - g)), (u + g, z(m + g))] + [(u + s, z(m) + q) for s, q in top_]
        b.face([P(s, q, -back) for s, q in o], mat)
        b.face([P(s, q, -back - t) for s, q in o][::-1], mat)
        for (s, q), (s1, q1) in zip(o[1:], o[2:] + o[:1]):
            b.face([P(s, q, -back), P(s, q, -back - t), P(s1, q1, -back - t), P(s1, q1, -back)], mat)


def slab(b, eave, z, thick, wall, mat, under):
    """The edge of a roof that stands out over a wall: its rim and what is seen from below. eave, wall: counter-clockwise, equally many points."""
    n = len(eave)
    Z = z if isinstance(z, (list, tuple)) else [z] * n
    for i in range(n):
        j = (i + 1) % n
        a, c, p, q = eave[i], eave[j], wall[i], wall[j]
        b.face([(*a, Z[i] - thick), (*c, Z[j] - thick), (*c, Z[j]), (*a, Z[i])], mat)
        b.face([(*a, Z[i] - thick), (*p, Z[i] - thick), (*q, Z[j] - thick), (*c, Z[j] - thick)], under)


def slope(b, a, c, z0, z1, da, dc, mat, openings=()):
    """A battered wall: from a to c at z0, its upper corners moved by da and dc (x, y) at z1. Openings are set out like those of a wall, on the slope."""
    a, c = (*a, z0), (*c, z0)
    A, C = (a[0] + da[0], a[1] + da[1], z1), (c[0] + dc[0], c[1] + dc[1], z1)
    l = math.dist(a, c)
    m = lambda p, q, t: [p[k] + (q[k] - p[k]) * t for k in range(3)]
    e = [(c[k] - a[k]) / l for k in range(3)]
    up = [A[k] - a[k] for k in range(3)]
    n = [e[1] * up[2] - e[2] * up[1], e[2] * up[0] - e[0] * up[2], e[0] * up[1] - e[1] * up[0]]
    q = math.hypot(*n)
    n = [v / q for v in n]

    def P(s, z, d=0.0):
        t = (z - z0) / (z1 - z0)
        p = m(m(a, c, s / l), m(A, C, s / l), t)
        return tuple(p[k] + n[k] * d for k in range(3))

    b._wall(P, l, z0, z1, mat, openings)
    return P


def sheet(b, faces, t, mat, under=None):
    """A roof of some thickness: polygons [(x, y, z)], counter-clockwise from above, with a rim along their common border and, seen from near, an
    underside. A polygon that is not flat is folded along the lines from its first point."""
    r = lambda p: tuple(round(v, 3) for v in p)
    E = {}
    for f in faces:
        k = [(0, i, i + 1) for i in range(1, len(f) - 1)]
        b.add(f, k, mat)
        if b.lod < 2:
            b.add([(x, y, z - t) for x, y, z in f], [q[::-1] for q in k], under or mat)
        for p, q in zip(f, [*f[1:], f[0]]):
            E[r(p), r(q)] = (p, q)
    for (p, q), (P, Q) in E.items():
        if (q, p) not in E:
            b.face([(*P[:2], P[2] - t), (*Q[:2], Q[2] - t), Q, P], mat)


def across(outer, inner, W, prof):
    """The ring of points of a wall's section at each point of its path: prof is [(share of the way from the outer to the inner line, height over the walkway or None, 'foot' or a height)]."""
    return [
        [(o[0] + (i[0] - o[0]) * t, o[1] + (i[1] - o[1]) * t, z(k) if callable(z) else W[k] + z) for t, z in prof]
        for k, (o, i) in enumerate(zip(outer, inner))
    ]


def walkway(
    b,
    outer,
    width,
    walk,
    foot,
    mat,
    sill=0.95,
    thick=0.55,
    over=None,
    back=False,
    inner=True,
    caps=(True, True),
    closed=False,
    mid=0.0,
):
    """A wall with a walkway behind a parapet, along its outer edge (x, y), outside on the right. walk: height of the walkway at each point (or one);
    sill: the parapet over it; over: (how far the parapet stands out over the wall below, how far under the walkway that begins); back: a parapet
    on the inner side too; inner=False leaves the inner face to a wall with openings."""
    from kit.build import offset

    n = len(outer)
    W = list(walk) if isinstance(walk, (list, tuple)) else [walk] * n
    F = list(foot) if isinstance(foot, (list, tuple)) else [foot] * n
    if (b.lod == 2 or b.lod and mid) and not closed:
        k = bends([(*outer[i], W[i]) for i in range(n)], b.pick(0, mid, 0.8))
        outer, W, F = ([q[i] for i in k] for q in (outer, W, F))
        n = len(k)
    I = offset(outer, -width) if closed else offset(outer, [-width] * n, closed=False)
    t = thick / width
    f = lambda k: F[k]
    if b.lod == 2:
        p = [(0, f), (0, sill + 0.5), (t, sill + 0.5), (1, 0), (1, f)]
    else:
        p = [(0, f)] if not over else [(over[0] / width, f), (over[0] / width, -over[1]), (0, -over[1])]
        p += (
            [(0, sill), (t, sill), (t, 0)]
            + ([(1 - t, 0), (1 - t, sill), (1, sill)] if back else [(1, 0)])
            + ([(1, f)] if inner else [])
        )
    R = across(outer, I, W, p)
    R += R[:1] if closed else []
    for p, q in zip(R, R[1:]):
        for j in range(len(p) - 1):
            b.add([p[j], q[j], q[j + 1], p[j + 1]], [(0, 1, 2), (0, 2, 3)], mat)
    if closed:
        return I
    if caps[0]:
        b.face(R[0] + ([] if inner else [(*I[0], F[0])]), mat)
    if caps[1]:
        b.face((R[-1] + ([] if inner else [(*I[-1], F[-1])]))[::-1], mat)
    return I


def corbels(b, path, walk, over, pitch, mat, drop=0.95, w=0.3, first=0.4, closed=False, top=False):
    """The stones that carry a parapet standing out: one every `pitch` metres, seen from near only; top: nothing lies on them."""
    if b.lod:
        return
    out, under = over
    p = [*path, path[0]] if closed else path
    L = lengths(p)
    W = (
        [*walk, walk[0]]
        if closed and isinstance(walk, (list, tuple))
        else walk
        if isinstance(walk, (list, tuple))
        else [walk] * len(p)
    )
    k = max(1, round((L[-1] - 2 * first) / pitch))
    h = [(-out, 0), (-0.04, 0), (-0.04, -0.3 * drop), (-0.45 * out, -0.68 * drop), (-out, -drop)]
    for m in range(k + 1):
        s = first + (L[-1] - 2 * first) * m / k
        i = max(j for j in range(len(L) - 1) if L[j] <= s + 1e-6)
        P, l = b.on_wall(p[i], p[i + 1])
        u = s - L[i]
        z = W[i] + (W[i + 1] - W[i]) * u / l - under
        A, C = ([P(u + e * w / 2, z + q, d) for d, q in h] for e in (-1, 1))
        b.face(A[::-1], mat)
        b.face(C, mat)
        for j in range(1, 4):
            b.face([A[j], A[j + 1], C[j + 1], C[j]], mat)
        if top:
            b.face([A[0], A[1], C[1], C[0]], mat)
            b.face([A[4], A[0], C[0], C[4]], mat)


def terrace(b, q, walk, foot, mat, sill=0.95, thick=0.55, over=None, n=3, w=1.2, h=1.45, tail=True, pitch=0.8):
    """A tower open on top: walls round the corners q (counter-clockwise), the floor, a parapet and n merlons on each side (or [n, …]);
    unless tail is True the middle level has half their height on the parapet instead."""
    if b.lod == 2:
        b.prism(q, foot, walk + sill, mat)
        return
    plain = b.lod and tail != True
    I = walkway(
        b,
        q,
        thick * 1.02,
        walk,
        foot,
        mat,
        sill + (h / 2 if plain else 0),
        thick,
        None if plain else over,
        closed=True,
        inner=not plain,
    )
    b.face([(*p, walk) for p in I], mat)
    if plain:
        return
    for i in range(len(q)):
        a, c = q[i], q[(i + 1) % len(q)]
        l = math.dist(a, c)
        k = n[i] if isinstance(n, (list, tuple)) else n
        if k:
            merlons(
                b,
                [a, c],
                walk + sill,
                [l * (j + 0.5) / k if k < 2 else 0.62 * w + (l - 1.24 * w) * j / (k - 1) for j in range(k)],
                w,
                h,
                thick,
                mat,
                tail,
            )
    if over:
        corbels(b, q, walk, over, pitch, mat, closed=True)
