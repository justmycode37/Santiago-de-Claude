#!/usr/bin/env python3
"""Trains as the tour's film needs them (docs/tour.md), a few metres before the camera: film.py <folder> writes <folder>/<id>.svm. The app's own files stay as they are.

A page has about 40 pixels a metre and each of its triangles takes the picture of the side it looks to: right for the map, ragged from fifteen metres away. Here the nose has no
picture at all. It is one smooth shape of small triangles, and what is painted on it are areas with exact borders: the triangles are cut along them. The sides behind it have as many
pixels as fit on a page."""

import sys
from pathlib import Path
import numpy as np

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from kit import Vehicle, REGISTRY, shape as S, svm
from kit.shape import curve, hexed

#: Metres a corner may be from its neighbour, along the nose and round it.
STEP = 0.045


def outline(profile, radius=0.12):
    """The cross-section with soft corners, its points at most `STEP` apart."""
    p = [tuple(q) for q in profile]
    p = ([(0, p[0][1])] if p[0][0] > 0 else []) + p
    q = S.rounded(p, radius, 10)
    out = [q[0]]
    for a, b in zip(q, q[1:]):
        n = max(
            1, int(np.ceil(np.linalg.norm(b - a) / (STEP if a[1] > p[0][1] + 1e-6 or b[1] > p[0][1] + 1e-6 else 0.4)))
        )
        out += [a + (b - a) * i / n for i in range(1, n + 1)]
    return np.array(out)


class Paint:
    """Triangles with normals and a colour each; every area painted cuts them along its border."""

    def __init__(self, P, N, F):
        self.P, self.N, self.of = P[F], N[F], np.zeros(len(F), int)
        self.colours = [None]

    def finer(self, near, times):
        """Each triangle where `near(p)` is above 0 becomes four, so many times: for what is thinner than a triangle."""
        for _ in range(times):
            on = near(self.P.mean(1)) > 0
            P, N, of = self.P[on], self.N[on], self.of[on]
            q, m = (P + np.roll(P, -1, 1)) / 2, N + np.roll(N, -1, 1)
            m /= np.linalg.norm(m, axis=2, keepdims=True)
            s = lambda *v: np.stack(v, 1)
            cut = lambda a, b: np.concatenate(
                [s(a[:, 0], b[:, 0], b[:, 2]), s(b[:, 0], a[:, 1], b[:, 1]), s(b[:, 2], b[:, 1], a[:, 2]), b]
            )
            self.P, self.N, self.of = (
                np.concatenate([self.P[~on], cut(P, q)]),
                np.concatenate([self.N[~on], cut(N, m)]),
                np.concatenate([self.of[~on], np.tile(of, 4)]),
            )
        return self

    def area(self, inside, colour):
        """`inside(p)`: above 0 where it is painted, metres or so, smooth near its border."""
        self.colours.append(colour)
        new = len(self.colours) - 1
        g = inside(self.P.reshape(-1, 3)).reshape(-1, 3)
        up = g > 0
        n = up.sum(1)
        self.of[n == 3] = new
        cut = (n == 1) | (n == 2)
        if not cut.any():
            return self
        P, N, g, of, up = self.P[cut], self.N[cut], g[cut], self.of[cut], up[cut]
        alone = np.where(up.sum(1) == 1, up.argmax(1), (~up).argmax(1))
        turn = (alone[:, None] + np.arange(3)) % 3
        row = np.arange(len(P))[:, None]
        P, N, g = P[row, turn], N[row, turn], g[row, turn]
        isIn = g[:, 0] > 0

        def between(k):
            # (a few steps towards where the border really is, not only where a straight line would have it)
            lo, hi, a, b = np.zeros(len(P)), np.ones(len(P)), g[:, 0], g[:, k]
            for _ in range(12):
                t = (lo + hi) / 2
                v = inside(P[:, 0] + t[:, None] * (P[:, k] - P[:, 0]))
                same = (v > 0) == (a > 0)
                lo, hi = np.where(same, t, lo), np.where(same, hi, t)
            t = ((lo + hi) / 2)[:, None]
            m = N[:, 0] + t * (N[:, k] - N[:, 0])
            return P[:, 0] + t * (P[:, k] - P[:, 0]), m / np.linalg.norm(m, axis=1, keepdims=True)

        (Q, M), (R, O) = between(1), between(2)
        s = lambda *v: np.stack(v, 1)
        one, two = np.where(isIn, new, of), np.where(isIn, of, new)
        self.P = np.concatenate([self.P[~cut], s(P[:, 0], Q, R), s(Q, P[:, 1], P[:, 2]), s(Q, P[:, 2], R)])
        self.N = np.concatenate([self.N[~cut], s(N[:, 0], M, O), s(M, N[:, 1], N[:, 2]), s(M, N[:, 2], O)])
        self.of = np.concatenate([self.of[~cut], one, two, two])
        return self


def polygon(points, r):
    """How deep (y, z) is in a shape with corners rounded by `r`; its right half is given, from top to bottom."""
    A = np.array([*points, *[(-y, z) for y, z in reversed(points)]], float)
    B = np.roll(A, -1, 0)
    area = (A[:, 0] * B[:, 1] - B[:, 0] * A[:, 1]).sum()
    turn = 1 if area > 0 else -1
    e = B - A
    e /= np.linalg.norm(e, axis=1, keepdims=True)
    n = np.c_[-e[:, 1], e[:, 0]] * turn
    # (moved inwards by r, then the distance to it: that rounds its corners)
    C = []
    for i in range(len(A)):
        m = np.array([n[i - 1], n[i]])
        C.append(
            np.linalg.solve(m, [n[i - 1] @ A[i] + r, n[i] @ A[i] + r])
            if abs(np.linalg.det(m)) > 1e-3
            else A[i] + n[i] * r
        )
    C = np.array(C)
    D = np.roll(C, -1, 0)

    def inside(p):
        q = p[:, 1:]
        best, within = np.full(len(q), 1e9), np.zeros(len(q), bool)
        for a, b in zip(C, D):
            v = b - a
            t = np.clip(((q - a) @ v) / (v @ v), 0, 1)[:, None]
            best = np.minimum(best, np.linalg.norm(q - a - t * v, axis=1))
            over = (a[1] > q[:, 1]) != (b[1] > q[:, 1])
            within ^= over & (q[:, 0] < (b[0] - a[0]) * (q[:, 1] - a[1]) / (b[1] - a[1] if b[1] != a[1] else 1) + a[0])
        return np.where(within, best, -best) + r

    return inside


def stroke(a, b, r):
    """A line from `a` to `b`, `r` metres to each side of it."""
    a, v = np.array(a, float), np.array(b, float) - a
    return lambda p: r - np.linalg.norm(p[:, 1:] - a - np.clip((p[:, 1:] - a) @ v / (v @ v), 0, 1)[:, None] * v, axis=1)


def oval(y, z, ry, rz):
    """An oval on both halves, as one sees it from ahead; only on what looks ahead."""
    return lambda p: (1 - np.hypot((np.abs(p[:, 1]) - y) / ry, (p[:, 2] - z) / rz)) * min(ry, rz)


def nose(c, profile, top, low, wide, depth, tip=0.2, rim=0.26):
    """The front `depth` metres of the car: rings behind each other, closed by a face whose rim is round, `rim` metres wide and `tip` deep. -> `Paint`"""
    prof = outline(profile)
    z0, z1 = prof[0][1], prof[-1][1]
    T, B, W = curve(top), curve(low), curve(wide)
    D = np.r_[
        tip * (1 - np.cos(np.linspace(0, np.pi / 2, 12))),
        np.linspace(tip, depth, int(np.ceil((depth - tip) / STEP)) + 1)[1:],
    ]
    q = rim * (1 - np.sqrt(np.clip(1 - (1 - np.minimum(D / tip, 1)) ** 2, 0, 1)))

    def ring(d, e):
        # (towards its tip the cross-section goes over into an oval: a flat face with four corners has creases)
        o = S.ring(prof, float(W(d)) - e / (c.width / 2), float(B(d)) + e, float(T(d)) - e, z0, z1)
        lo, hi = o.min(0), o.max(0)
        half = (hi - lo) / 2
        m = (o - (lo + hi) / 2) / half
        far = (np.abs(m) ** 3).sum(1) ** (1 / 3)
        share = np.cos(min(d / 1.6, 1) * np.pi / 2) ** 2
        return (lo + hi) / 2 + m * (1 + share * (1 / np.maximum(far, 1e-9) - 1))[:, None] * half

    R = [(c.length - d, ring(d, e)) for d, e in zip(D, q)][::-1]
    P, F = S.loft(R, caps=(False, True))
    n = np.cross(P[F[:, 1]] - P[F[:, 0]], P[F[:, 2]] - P[F[:, 0]])
    ok = np.linalg.norm(n, axis=1) > 1e-10
    F, n = F[ok], n[ok]
    N = np.zeros_like(P)
    # (one normal a corner, over all triangles there: nothing on it is a hard edge)
    for k in range(3):
        np.add.at(N, F[:, k], n)
    # (where it meets the straight part it looks as that does: square to the way)
    l = len(prof) * 2 - 2
    N[:l, 0] = 0
    return Paint(P, N / np.maximum(np.linalg.norm(N, axis=1, keepdims=True), 1e-12), F), R[0], prof


def body(c, prof, front):
    """The straight part behind it, as `Car.body` has it, on the page."""
    z0, z1, e = prof[0][1], prof[-1][1], 0.04
    R = [(0, S.ring(prof, 1 - e / c.width * 2, z0 + e, z1 - e, z0, z1)), (e, S.ring(prof, 1, z0, z1, z0, z1)), front]
    P, F = S.loft(R, caps=(True, False))
    kept = c.mesh[0].parts
    c.mesh[0].parts = []
    c._skin(P, F, 0, 0.36, 0.93)
    kept[0] = c.mesh[0].parts[0]
    c.mesh[0].parts = kept


def giruno(v):
    from models import sbb_long_giruno as G
    from models.sbb_long_parts import WHITE, RED, NIGHT, flush

    # (lamps are part of the nose here; from afar it is the app's own shape)
    G.flush = lambda *a, **k: flush(*a, **{**k, 'lods': (1,)})
    v.px = 59
    REGISTRY['sbb-rabe501'][0](v)
    c = v.cars[0]
    L = c.length
    deep = 5.85
    ahead = lambda p: L - p[:, 0]
    # (softer below, and a roof without a ridge)
    shape = [
        (1.20, G.Z0),
        (1.38, 0.55, 0.5),
        (1.45, 1.15, 1.2),
        G.PROFILE[3],
        (1.27, 3.56, 1.0),
        (0.84, 4.04, 0.6),
        (0.42, G.H, 0.6),
        (0, G.H),
    ]
    p, ring, prof = nose(
        c,
        shape,
        [(0, 1.42), (0.2, 1.75), (0.9, 2.05), (1.8, 2.45), (3.1, 3.38), (4.3, 3.92), (5.8, G.H)],
        [(0, 0.75), (0.9, 0.42), (1.8, G.Z0)],
        [(0, 0.56), (0.2, 0.71), (0.9, 0.87), (1.8, 0.945), (3.1, 0.985), (4.3, 1)],
        deep,
    )
    body(c, prof, ring)
    p.colours[0] = WHITE
    foot, red = (
        curve([(0, 0.5), (1.2, 0.56), (3.0, 0.82), (5.6, 1.0), (6.2, 1.0)]),
        curve([(0, 1.40), (0.2, 1.50), (0.9, 1.72), (2.0, 2.12), (3.3, 2.78), (4.6, 3.28), (6.2, 3.42)]),
    )
    p.area(lambda q: foot(ahead(q)) - q[:, 2], NIGHT)
    p.area(lambda q: q[:, 2] - red(ahead(q)), RED)
    # Round the windscreen, up into the roof: seen from ahead one line for the front, the sides and the roof.
    # (over the root of the height: flat in the middle of its lower edge)
    wall = lambda z: float(np.interp(z, prof[:, 1], prof[:, 0]))
    line = curve(
        [
            (np.sqrt(z - 2.14), y)
            for z, y in [
                (2.14, 0),
                (2.16, 0.42),
                (2.22, 0.74),
                (2.36, 0.93),
                (2.65, 1.03),
                (3.0, 1.10),
                (3.42, wall(3.42) - 0.06),
                (3.565, wall(3.565)),
                (3.7, wall(3.7) + 0.25),
                (4.3, 1.9),
            ]
        ]
    )
    half = lambda z: line(np.sqrt(np.maximum(z - 2.14, 0))) - 3 * np.maximum(2.14 - z, 0)
    p.area(lambda q: half(q[:, 2]) - np.abs(q[:, 1]), '#24282c')
    p.area(polygon([(0.98, 3.58), (0.96, 2.88), (0.80, 2.42)], 0.14), 'glass')
    # The wiper, parked across the pane: an arm and its blade.
    pivot, tip = (0.10, 2.38), (-0.46, 3.02)
    blade = stroke((-0.20, 2.60), (-0.66, 3.34), 0.045)
    arm = stroke(pivot, tip, 0.045)
    p.finer(lambda q: np.maximum(arm(q), blade(q)), 2)
    p.area(stroke(pivot, tip, 0.011), '#07090a')
    p.area(stroke((-0.20, 2.60), (-0.66, 3.34), 0.014), '#07090a')
    # The hatch before the coupling: its seam, and the one between its two halves (cut out twice, a seam's width apart).
    hatch = polygon([(0.62, 1.31), (0.70, 0.66)], 0.10)
    front = lambda q: 1.5 - ahead(q)
    seam = lambda q: hatch(q) - 0.009
    p.area(lambda q: np.minimum(hatch(q), front(q)), '#a9acad')
    p.area(lambda q: np.minimum(np.minimum(seam(q), front(q)), q[:, 1] - 0.0045), WHITE)
    p.area(lambda q: np.minimum(np.minimum(seam(q), front(q)), -q[:, 1] - 0.0045), WHITE)
    p.area(oval(0.98, 1.88, 0.19, 0.11), '#1f2327')
    p.area(oval(0.98, 1.875, 0.115, 0.052), 'lamp')
    p.area(oval(0, 3.72, 0.08, 0.04), 'lamp')
    # (the picture behind goes on where the areas end)
    t = np.linspace(5.0, 6.2, 25)
    c.side.poly([(L - 6.4, 3.2), (L - 5, 3.2), (L - 5, 3.5), (L - 6.4, 3.5)], WHITE)
    c.side.poly([*[(L - d, float(red(d))) for d in t], (L - 6.5, 3.42), (L - 6.5, 3.56), (L - 5, 3.56)], RED)
    m = c.mesh[0]
    for i, colour in enumerate(p.colours):
        on = p.of == i
        n = int(on.sum()) * 3
        if not n:
            continue
        P, N = p.P[on].reshape(-1, 3), p.N[on].reshape(-1, 3)
        # (materials 4 and 5 of `ModelShader`: the pane mirrors, the paint shines)
        if colour == 'glass':
            m.parts.append(
                (P, N, np.tile([20, 24, 27, 0], (n, 1)), 'rgba', np.full(n, 4), np.clip((P[:, 2] - 2.42) / 1.16, 0, 1))
            )
        else:
            m.parts.append(
                (
                    P,
                    N,
                    np.tile(
                        [
                            *(np.array(hexed('#ffffff' if colour == 'lamp' else colour)) * 255),
                            128 if colour == 'lamp' else 0,
                        ],
                        (n, 1),
                    ),
                    'rgba',
                    np.full(n, 2 if colour == 'lamp' else 5),
                    np.where(P[:, 2] < c.z0 + 0.02, 0.55, 1.0),
                )
            )
    # (the pane is all that takes the front's picture: nothing but pane may be there)
    c.front.poly([(-1.45, 2.2), (1.45, 2.2), (1.45, 3.8), (-1.45, 3.8)], '#1d2328', glass=1)
    return p


ALL = {'sbb-rabe501': giruno}


def make(id):
    import models  # noqa: F401 (a folder)
    import importlib

    importlib.import_module('models.sbb_long_giruno')
    v = Vehicle(id, **REGISTRY[id][1])
    p = ALL[id](v)
    return v, p


if __name__ == '__main__':
    out = Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    # (from straight above, for the flat map, the rough shape will do)
    whole = svm.top.picture
    svm.top.picture = lambda c, mesh, *a: whole(c, c.mesh[1], *a)
    for id in ALL:
        v, _ = make(id)
        part = out / f'{id}.part'
        pages, note = svm.write(v, part)
        part.rename(out / f'{id}.svm')
        print(id, len(pages), 'pages', (out / f'{id}.svm').stat().st_size // 1024, 'kB', note)
