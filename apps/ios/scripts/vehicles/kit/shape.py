"""Shapes, in metres: x forward (0 is the car's rear, its length the front), y to the LEFT, z up from the rail or the road."""

import numpy as np


def rounded(points, radius=0.0, n=4):
    """An open line of points (y, z[, radius]) with its corners rounded; each corner becomes n + 1 points, so that all stations and levels fit each other."""
    P = [np.array(p[:2], float) for p in points]
    R = [p[2] if len(p) > 2 else radius for p in points]
    out = [P[0]]
    for i in range(1, len(P) - 1):
        a, b, c = P[i - 1], P[i], P[i + 1]
        u, v = a - b, c - b
        lu, lv = np.linalg.norm(u), np.linalg.norm(v)
        if R[i] <= 0 or lu < 1e-6 or lv < 1e-6:
            out.append(b)
            continue
        u, v = u / lu, v / lv
        half = np.arccos(np.clip(u @ v, -1, 1)) / 2
        back = min(R[i] / max(np.tan(half), 1e-6), lu * 0.48, lv * 0.48)
        if n < 1:
            out.append(b)
            continue
        p, q = b + u * back, b + v * back
        for t in np.linspace(0, 1, n + 1):
            out.append((1 - t) ** 2 * p + 2 * t * (1 - t) * b + t * t * q)
    out.append(P[-1])
    return np.array(out)


def curve(knots):
    """A smooth line through (at, value) that never overshoots (Fritsch and Carlson)."""
    K = np.array(sorted(knots), float)
    x, y = K[:, 0], K[:, 1]
    if len(x) == 1:
        return lambda t: np.full_like(np.asarray(t, float), y[0])
    h = np.diff(x)
    d = np.diff(y) / h
    m = np.zeros(len(x))
    m[0], m[-1] = d[0], d[-1]
    for i in range(1, len(x) - 1):
        if d[i - 1] * d[i] > 0:
            w1, w2 = 2 * h[i] + h[i - 1], h[i] + 2 * h[i - 1]
            m[i] = (w1 + w2) / (w1 / d[i - 1] + w2 / d[i])

    def at(t):
        t = np.clip(np.asarray(t, float), x[0], x[-1])
        i = np.clip(np.searchsorted(x, t, 'right') - 1, 0, len(h) - 1)
        s = (t - x[i]) / h[i]
        return (
            (1 + 2 * s) * (1 - s) ** 2 * y[i]
            + s * (1 - s) ** 2 * h[i] * m[i]
            + s * s * (3 - 2 * s) * y[i + 1]
            + s * s * (s - 1) * h[i] * m[i + 1]
        )

    return at


class Nose:
    """How a body closes at an end, by the depth behind its tip (metres), as one reads it off a side view and a plan.

    top:  [(depth, z), ...]  the line of the front and the windscreen in the side view, up to the roof
    low:  [(depth, z), ...]  the lower edge
    wide: [(depth, share), ...]  half the width there, as a share of the body's
    The tip itself (depth 0) is a flat piece between low and top; `straight` keeps corners between the knots instead of a smooth curve."""

    def __init__(self, top, low=None, wide=None, rings=9, straight=False):
        self.top, self.low, self.wide, self.count, self.straight = (
            top,
            low,
            wide or [(0, 0.86), (0.12, 0.95), (0.35, 1)],
            rings,
            straight,
        )
        self.depth = max(k[0] for l in (top, low or [], self.wide) for k in l)

    def rings(self, z0, z1, lod):
        low = self.low or [(0, z0)]
        f = (
            (lambda K: lambda t, K=np.array(sorted(K), float): np.interp(t, K[:, 0], K[:, 1]))
            if self.straight
            else curve
        )
        t, l, w = f(self.top), f(low), f(self.wide)
        knots = sorted({k[0] for c in (self.top, low, self.wide) for k in c} | {0.0, self.depth})
        n = self.count if lod == 0 else max(4, self.count // 2)
        # (closer where the shape bends most, which is at the tip)
        D = sorted(
            set(
                np.round(
                    np.r_[knots if lod == 0 else knots[::2] + knots[-1:], self.depth * np.linspace(0, 1, n) ** 1.7], 3
                )
            )
        )
        keep = [D[0]]
        for d in D[1:]:
            if d - keep[-1] >= (0.02 if lod == 0 else 0.06) or d == D[-1]:
                keep.append(d)
        return [(d, float(w(d)), float(l(d)), float(t(d))) for d in keep]


class Mesh:
    """Triangles with what the app needs of each corner. `mat`: 0 the painted picture, 1 one plain colour, 2 and 3 lamps at the front and at the rear."""

    #: Which parts turn about an axle to stay level: {number of the part: which axle, from 1}
    def __init__(self):
        self.parts, self.turns = [], {}

    def add(self, P, F, mat, uv=None, colour=None, gloss=0.0, shade=None, crease=38, N=None):
        P, F = np.asarray(P, float), np.asarray(F, int).reshape(-1, 3)
        a, b, c = P[F[:, 0]], P[F[:, 1]], P[F[:, 2]]
        n = np.cross(b - a, c - a)
        area = np.linalg.norm(n, axis=1)
        ok = area > 1e-9
        F, n, area = F[ok], n[ok], area[ok]
        if not len(F):
            return
        if N is None:
            N = corner_normals(P, F, n, crease)
        if uv is None:
            C = np.array(colour if not isinstance(colour, str) else hexed(colour), float)
            code = np.array([*(C[:3] * 255), gloss * 255])
            uv = np.tile(code, (len(F) * 3, 1))
            kind = 'rgba'
        else:
            uv = np.asarray(uv, float).reshape(-1, 2)
            uv = uv[np.repeat(ok, 3)] if len(uv) == len(ok) * 3 else uv
            kind = 'uv'
        S = (
            np.ones(len(F) * 3)
            if shade is None
            else np.asarray(shade, float)[F.ravel()]
            if np.ndim(shade)
            else np.full(len(F) * 3, float(shade))
        )
        self.parts.append((P[F.ravel()], N, uv, kind, np.full(len(F) * 3, mat), S))

    @property
    def triangles(self):
        return sum(len(p[0]) for p in self.parts) // 3


def hexed(s):
    s = s.lstrip('#')
    return tuple(int(s[i : i + 2], 16) / 255 for i in (0, 2, 4))


def corner_normals(P, F, n, crease):
    """Smooth over what bends less than `crease` degrees, by the place of the corners, not their numbers."""
    unit = n / np.linalg.norm(n, axis=1, keepdims=True)
    key = np.round(P * 2000).astype(np.int64)
    _, at = np.unique(key, axis=0, return_inverse=True)
    at = at.ravel()
    corners = at[F].ravel()
    face = np.repeat(np.arange(len(F)), 3)
    order = np.argsort(corners, kind='stable')
    starts = np.r_[0, np.flatnonzero(np.diff(corners[order])) + 1, len(order)]
    out = np.zeros((len(corners), 3))
    c = np.cos(np.radians(crease))
    for s, e in zip(starts, starts[1:]):
        idx = order[s:e]
        f = face[idx]
        U = unit[f]
        W = (U @ U.T) >= c
        N = W @ n[f]
        out[idx] = N
    l = np.linalg.norm(out, axis=1, keepdims=True)
    return np.where(l > 1e-12, out / np.maximum(l, 1e-12), unit[face])


def ring(profile, w, lo, hi, z0, z1):
    """The outline of the body (right side from the middle of the floor to the middle of the roof, then the left one back) at one station."""
    y, z = profile[:, 0] * w, lo + (profile[:, 1] - z0) * (hi - lo) / max(z1 - z0, 1e-6)
    return np.r_[np.c_[-y, z], np.c_[y, z][-2:0:-1]]


def loft(rings, caps=(True, True)):
    """rings: [(x, outline), ...] from the rear to the front, outlines against the clock seen from the rear (right side up, left side down)."""
    n = len(rings[0][1])
    P = np.concatenate([np.c_[np.full(n, x), r] for x, r in rings])
    F = []
    for i in range(len(rings) - 1):
        a, b = i * n, (i + 1) * n
        for k in range(n):
            j = (k + 1) % n
            F += [(a + k, b + k, b + j), (a + k, b + j, a + j)]
    for cap, i in ((caps[0], 0), (caps[1], len(rings) - 1)):
        if not cap:
            continue
        s = i * n
        # (strips between the two halves: every corner of the outline is used, and nothing overlaps in a hollow)
        for k in range(1, n // 2):
            a, b, c, d = s + k - 1 if k > 1 else s, s + k, s + (n - k) % n, s + (n - k + 1) % n
            quad = [(d, c, b), (d, b, a)] if i else [(a, b, c), (a, c, d)]
            F += quad
        m = n // 2
        F += [(s + m + 1, s + m, s + m - 1)] if i else [(s + m - 1, s + m, s + m + 1)]
    return P, np.array(F)


def box(x0, x1, y0, y1, z0, z1, bevel=0.0, foot=False):
    """A box, its upper edges cut off by `bevel`; without the face below unless `foot`."""
    b = min(bevel, (x1 - x0) / 2.01, (y1 - y0) / 2.01, z1 - z0) if bevel else 0
    low = [(x0, y0), (x1, y0), (x1, y1), (x0, y1)]
    high = [(x0 + b, y0 + b), (x1 - b, y0 + b), (x1 - b, y1 - b), (x0 + b, y1 - b)]
    levels = [(low, z0), (low, z1 - b)] + ([(high, z1)] if b else [])
    P = np.array([(x, y, z) for l, z in levels for x, y in l])
    F = []
    for i in range(len(levels) - 1):
        for k in range(4):
            j = (k + 1) % 4
            a, c = i * 4, i * 4 + 4
            F += [(a + k, a + j, c + j), (a + k, c + j, c + k)]
    t = (len(levels) - 1) * 4
    F += [(t, t + 1, t + 2), (t, t + 2, t + 3)]
    if foot:
        F += [(0, 2, 1), (0, 3, 2)]
    return P, np.array(F)


def disc(c, r, axis='y', side=1, n=12, thick=0.0):
    """A round lid round `c`, looking along `axis` to `side`; with `thick` its rim behind it, too."""
    t = np.linspace(0, 2 * np.pi, n, endpoint=False)
    u, v, w = {
        'y': ((1, 0, 0), (0, 0, 1), (0, 1, 0)),
        'x': ((0, 1, 0), (0, 0, 1), (1, 0, 0)),
        'z': ((1, 0, 0), (0, 1, 0), (0, 0, 1)),
    }[axis]
    u, v, w = map(np.array, (u, v, w))
    c = np.array(c, float)
    R = c + r * (np.cos(t)[:, None] * u + np.sin(t)[:, None] * v)
    P = np.r_[R, [c]]
    F = [(k, (k + 1) % n, n) for k in range(n)]
    if np.cross(u, v) @ w * side < 0:
        F = [(a, c_, b) for a, b, c_ in F]
    if thick:
        P = np.r_[P, R - w * side * thick]
        for k in range(n):
            j = (k + 1) % n
            q = [(k, n + 1 + k, n + 1 + j), (k, n + 1 + j, j)]
            F += q if np.cross(u, v) @ w * side > 0 else [(a, c_, b) for a, b, c_ in q]
    return P, np.array(F)


def bar(a, b, w, h=None):
    """A straight bar from a to b, `w` wide and `h` high."""
    a, b = np.array(a, float), np.array(b, float)
    h = h or w
    d = b - a
    d /= max(np.linalg.norm(d), 1e-9)
    up = np.array([0, 0, 1.0]) if abs(d[2]) < 0.95 else np.array([1.0, 0, 0])
    s = np.cross(d, up)
    s /= np.linalg.norm(s)
    t = np.cross(s, d)
    c = [(-w / 2, -h / 2), (w / 2, -h / 2), (w / 2, h / 2), (-w / 2, h / 2)]
    P = np.array([e + s * p + t * q for e in (a, b) for p, q in c])
    F = []
    for k in range(4):
        j = (k + 1) % 4
        F += [(k, j, 4 + j), (k, 4 + j, 4 + k)]
    F += [(0, 2, 1), (0, 3, 2), (4, 5, 6), (4, 6, 7)]
    F = np.array(F)
    q = P[F]
    n = np.cross(q[:, 1] - q[:, 0], q[:, 2] - q[:, 0])
    m = q.mean(1) - P.mean(0)
    if (n * m).sum() < 0:
        F = F[:, ::-1]
    return P, F
