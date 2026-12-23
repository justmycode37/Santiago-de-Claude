"""Walls with battlements, for the castles of Bellinzona."""
import math


def rampart(b, outer, inner, top, foot, mat, section=None, caps=(True, True)):
    """A free-standing wall between two lines of equally many points (x, y); walking along them the outer one is on the right. top: the height of
    the wall at each point (or one for all), foot: how far down it goes. section: its top across as [(part of the width 0 to 1, height over top)].
    From afar only the bends of more than 0.8 m stay."""
    n = len(outer); T = top if isinstance(top, (list, tuple)) else [top] * n; F = foot if isinstance(foot, (list, tuple)) else [foot] * n; S = section or [(0, 0), (1, 0)]
    if b.lod == 2: k = bends([(*outer[i], T[i]) for i in range(n)], 0.8); outer, inner, T, F = ([q[i] for i in k] for q in (outer, inner, T, F)); n = len(k)
    R = [[(*outer[i], F[i])] + [(outer[i][0] + (inner[i][0] - outer[i][0]) * t, outer[i][1] + (inner[i][1] - outer[i][1]) * t, T[i] + h) for t, h in S] + [(*inner[i], F[i])] for i in range(n)]
    for p, q in zip(R, R[1:]):
        for j in range(len(p) - 1): b.add([p[j], q[j], q[j + 1], p[j + 1]], [(0, 1, 2), (0, 2, 3)], mat)
    if caps[0]: b.face(R[0], mat)
    if caps[1]: b.face(R[-1][::-1], mat)


def bends(p, tol):
    """Which points of a line in space matter: the ends and those farther than tol from what is left without them."""
    def far(i, j):
        d = [p[j][k] - p[i][k] for k in range(3)]; q = sum(v * v for v in d); best = (tol, None)
        for m in range(i + 1, j):
            w = [p[m][k] - p[i][k] for k in range(3)]; t = max(0, min(1, sum(a * c for a, c in zip(w, d)) / q)) if q else 0; best = max(best, (math.dist(w, [t * v for v in d]), m), key=lambda e: e[0])
        m = best[1]; return [i, j] if m is None else far(i, m)[:-1] + far(m, j)
    return far(0, len(p) - 1)


def lengths(path):
    s = [0]
    for p, q in zip(path, path[1:]): s.append(s[-1] + math.hypot(q[0] - p[0], q[1] - p[1]))
    return s


def merlons(b, path, top, places, w, h, t, mat, tail=True, back=0.0):
    """Merlons on a line of points (the wall's outer edge, outside on the right): the middles of them in metres along it, or (first, step, last).
    tail: with the swallow's tail. back: how far behind the edge. From afar there are none."""
    if b.lod == 2: return
    L = lengths(path); T = top if isinstance(top, (list, tuple)) else [top] * len(path)
    if isinstance(places, tuple): a, d, e = places; places = [a + d * i for i in range(int((e - a) / d + 1e-6) + 1)]
    for m in places:
        i = max(k for k in range(len(L) - 1) if L[k] <= m + 1e-6); P, l = b.on_wall(path[i], path[i + 1]); z = lambda s: T[i] + (T[i + 1] - T[i]) * (s - L[i]) / (L[i + 1] - L[i]); u = m - L[i]; g = w / 2
        top_ = [(g, h), (-g, h)] if not tail else b.pick([(g, h), (0.3 * w, h - 0.08), (0.12 * w, h - 0.28), (0, h - 0.52), (-0.12 * w, h - 0.28), (-0.3 * w, h - 0.08), (-g, h)], [(g, h), (0, h - 0.5), (-g, h)])
        o = [(u - g, z(m - g)), (u + g, z(m + g))] + [(u + s, z(m) + q) for s, q in top_]
        b.face([P(s, q, -back) for s, q in o], mat); b.face([P(s, q, -back - t) for s, q in o][::-1], mat)
        for (s, q), (s1, q1) in zip(o[1:], o[2:] + o[:1]): b.face([P(s, q, -back), P(s, q, -back - t), P(s1, q1, -back - t), P(s1, q1, -back)], mat)


def slab(b, eave, z, thick, wall, mat, under):
    """The edge of a roof that stands out over a wall: its rim and what is seen from below. eave, wall: counter-clockwise, equally many points."""
    n = len(eave); Z = z if isinstance(z, (list, tuple)) else [z] * n
    for i in range(n):
        j = (i + 1) % n; a, c, p, q = eave[i], eave[j], wall[i], wall[j]
        b.face([(*a, Z[i] - thick), (*c, Z[j] - thick), (*c, Z[j]), (*a, Z[i])], mat); b.face([(*a, Z[i] - thick), (*p, Z[i] - thick), (*q, Z[j] - thick), (*c, Z[j] - thick)], under)


def slope(b, a, c, z0, z1, da, dc, mat, openings=()):
    """A battered wall: from a to c at z0, its upper corners moved by da and dc (x, y) at z1. Openings are set out like those of a wall, on the slope."""
    a, c = (*a, z0), (*c, z0); A, C = (a[0] + da[0], a[1] + da[1], z1), (c[0] + dc[0], c[1] + dc[1], z1); l = math.dist(a, c); m = lambda p, q, t: [p[k] + (q[k] - p[k]) * t for k in range(3)]
    e = [(c[k] - a[k]) / l for k in range(3)]; up = [A[k] - a[k] for k in range(3)]; n = [e[1] * up[2] - e[2] * up[1], e[2] * up[0] - e[0] * up[2], e[0] * up[1] - e[1] * up[0]]; q = math.hypot(*n); n = [v / q for v in n]
    def P(s, z, d=0.0): t = (z - z0) / (z1 - z0); p = m(m(a, c, s / l), m(A, C, s / l), t); return tuple(p[k] + n[k] * d for k in range(3))
    b._wall(P, l, z0, z1, mat, openings); return P


def sheet(b, faces, t, mat, under=None):
    """A roof of some thickness: polygons [(x, y, z)], counter-clockwise from above, with a rim along their common border and, seen from near, an
    underside. A polygon that is not flat is folded along the lines from its first point."""
    r = lambda p: tuple(round(v, 3) for v in p); E = {}
    for f in faces:
        k = [(0, i, i + 1) for i in range(1, len(f) - 1)]; b.add(f, k, mat)
        if b.lod < 2: b.add([(x, y, z - t) for x, y, z in f], [q[::-1] for q in k], under or mat)
        for p, q in zip(f, [*f[1:], f[0]]): E[r(p), r(q)] = (p, q)
    for (p, q), (P, Q) in E.items():
        if (q, p) not in E: b.face([(*P[:2], P[2] - t), (*Q[:2], Q[2] - t), Q, P], mat)
