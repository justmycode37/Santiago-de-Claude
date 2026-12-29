"""What the neighbours' trains share: marks that go round a nose, and the parts of French and German main line trains. No vehicle of its own."""

import numpy as np
from kit import shape as S
from kit import Nose
from kit.paint import GLASS, shade


def outline(points, step=0.09, smooth=False):
    """A closed line of corners (y, z[, r]) as many close points."""
    P = [tuple(map(float, p)) for p in points]
    n = len(P)
    Q = []
    if smooth:
        for i in range(n):
            a, b, c, d = (np.array(P[(i + k) % n][:2]) for k in (-1, 0, 1, 2))
            m = max(2, int(np.linalg.norm(c - b) / step) + 1)
            for t in np.arange(m) / m:
                Q.append(
                    0.5 * (2 * b + (c - a) * t + (2 * a - 5 * b + 4 * c - d) * t * t + (3 * b - a - 3 * c + d) * t**3)
                )
        return np.array(Q)
    mid = tuple((np.array(P[-1][:2]) + np.array(P[0][:2])) / 2)
    R = S.rounded([mid, *P, mid], 0.0, 4)
    for a, b in zip(R, R[1:]):
        m = max(1, int(np.linalg.norm(b - a) / step))
        Q += [a + (b - a) * t for t in np.arange(m) / m]
    return np.array(Q)


def meets(c, y, z, front=True):
    """Where a line along the car at (y, z) meets the body's end, None where it misses it (`Car.on` gives the car's length for both a miss and the flat tip)."""
    P, F = c.shell
    A, B, C = P[F[:, 0]], P[F[:, 1]], P[F[:, 2]]
    u, v = (B - A)[:, 1:], (C - A)[:, 1:]
    q = np.array([y, z]) - A[:, 1:]
    d = u[:, 0] * v[:, 1] - v[:, 0] * u[:, 1]
    ok = np.abs(d) > 1e-9
    d = np.where(ok, d, 1)
    s, t = (q[:, 0] * v[:, 1] - v[:, 0] * q[:, 1]) / d, (u[:, 0] * q[:, 1] - q[:, 0] * u[:, 1]) / d
    ok &= (s >= -1e-6) & (t >= -1e-6) & (s + t <= 1 + 1e-6)
    x = (A[:, 0] + s * (B - A)[:, 0] + t * (C - A)[:, 0])[ok]
    return None if not len(x) else float(x.max() if front else x.min())


def onto(c, y, z, front=True):
    """The place on the nose (or the tail) at (y, z), drawn in to the middle where it would miss the body."""
    for k in (1, 0.98, 0.95, 0.91, 0.86, 0.8, 0.7, 0.5, 0.2, 0):
        x = meets(c, y * k, z, front)
        if x is not None:
            return x, y * k
    return (c.length if front else 0.0), 0.0


def wrap(c, points, colour, glass=0.0, smooth=False, front=True, **k):
    """A mark seen from the front, (y, z), painted on all pictures the nose takes: front, roof and sides. After `body`. A windscreen that lies flat needs it."""
    Q = outline(points, smooth=smooth)
    T = [(*onto(c, y, z, front), z) for y, z in Q]
    (c.front if front else c.rear).poly([(y, z) for _, y, z in T], colour, glass, **k)
    c.roof.poly([(x, y) for x, y, _ in T], colour, glass, **k)
    i = next((i for i, t in enumerate(T) if t[1] <= 0 and T[i - 1][1] > 0), 0)
    T = T[i:] + T[:i]
    right = [(x, z) for x, y, z in T if y <= 0.001]
    if len(right) > 2:
        # (back along the middle, which is the nose's outline from the side)
        a, b = right[-1][1], right[0][1]
        right += [(c.on(0, z, front), z) for z in np.linspace(a, b, 12)] if any(abs(y) < 0.05 for _, y, _ in T) else []
        c.side.poly(right, colour, glass, **k)
    return c


def screen(c, points, smooth=False, tint=GLASS, front=True):
    """A windscreen of any lean."""
    return wrap(c, points, tint, glass=1.0, smooth=smooth, front=front)


def nose(rows, rings=8, **k):
    """Rows of (metres behind the tip, the line of front and windscreen, the lower edge, share of the width): the same depths for all keep the triangles few."""
    return Nose(
        top=[(d, t) for d, t, _, _ in rows],
        low=[(d, l) for d, _, l, _ in rows],
        wide=[(d, w) for d, _, _, w in rows],
        rings=rings,
        **k,
    )


def hull(c, profile, nose=None, tail=None, n=2, keep=(0, 2, 3, 4, 5, 7, 9), front_from=0.34, roof_from=0.75):
    """`Car.body` for leaning noses, and a plainer middle shape than its own: no rounded corners, only the rings `keep` of an end."""
    c.body(profile, nose=nose, tail=tail, n=n, front_from=front_from, roof_from=roof_from)
    c.mesh[1].parts.clear()
    p = [tuple(q) for q in profile]
    p = [(0, p[0][1]), *p]
    z0, z1 = p[0][1], p[-1][1]
    prof = np.array([q[:2] for q in p], float)

    def rings(e, at):
        if e is None:
            return [(at(0), S.ring(prof, 1, z0, z1, z0, z1))]
        D = {round(d, 3): (d, w, l, t) for d, w, l, t in e.rings(z0, z1, 0)}
        rows = sorted(k[0] for k in e.top)
        rows = [d for i, d in enumerate(rows) if i in keep or i == len(rows) - 1]
        return [
            (at(d), S.ring(prof, w, l, t, z0, z1)) for d, w, l, t in (D[min(D, key=lambda q: abs(q - r))] for r in rows)
        ]

    P, F = S.loft(rings(tail, lambda d: d) + rings(nose, lambda d: c.length - d)[::-1])
    c._skin(P, F, 1, front_from, roof_from)
    return c


def lamps(c, places, r=0.08, high=None, front=True, n=8, sides=True):
    """Lamps that lie in a leaning nose, at (y, z) on both sides; `high`: half their height as seen from the front, less than `r` where the nose is flat."""
    h = high or r
    d = 1 if front else -1
    for y, z in places:
        for s in (1, -1) if y and sides else (1,):
            Q = [(s * y, z)] + [
                (s * y + r * np.cos(t), z + h * np.sin(t)) for t in np.linspace(0, 2 * np.pi, n, endpoint=False)
            ]
            P = np.array([(onto(c, a, b, front)[0] + 0.02 * d, a, b + 0.012) for a, b in Q])
            F = [(0, 1 + i, 1 + (i + 1) % n) for i in range(n)]
            c.add(
                P,
                F if front else [(a, e, b) for a, b, e in F],
                '#ffffff',
                gloss=0.5,
                lods=(0, 1),
                mat=2 if front else 3,
            )
    return c


def hood(c, a, b, wide, high, slope=0.7, colour='#c9cdd0'):
    """A fairing on the roof in the roof's colours; further away a box."""
    z = c.height - 0.15
    w = wide / 2
    prof = S.rounded(
        [(0, z), (w, z), (w * 0.94, z + high * 0.6), (w * 0.7, z + high + 0.15), (0, z + high + 0.15)], 0.08, 1
    )
    h = high + 0.15
    P, F = S.loft(
        [
            (x, S.ring(prof, k, z, z + h * q, z, z + h))
            for x, k, q in ((a, 0.9, 0.05), (a + slope, 1, 1), (b - slope, 1, 1), (b, 0.9, 0.05))
        ]
    )
    c.painted(P, F, lods=(0,), roof_from=0.35, front_from=0.95)
    P, F = S.box(a + slope / 2, b - slope / 2, -w * 0.8, w * 0.8, z, z + h, 0)
    return c.add(P, F, colour, lods=(1,))


def both(points):
    """The right half of a mark, from its foot in the middle to its top: with the left one."""
    return [*points, *[(-p[0], *p[1:]) for p in points[::-1] if abs(p[0]) > 1e-6]]


def loco_gear(c, x0, x1, wide, high, pans, z=None, up=0, reach=5.6):
    """What stands on an engine's roof between its cabs: a low deck and a pantograph near each end, one of them up."""
    z = z or c.height - 0.08
    c.gear(x0, x1, wide, high, z=z - 0.1, colour='#6f757a', bevel=0.1)
    for i, x in enumerate(pans):
        c.pantograph(x, up=i == up, ahead=i == 1, z=c.height + 0.12, reach=reach)
    return c


def face(
    c, base, foot, mask, glass, black='#22272b', frame=None, dest=None, places=(), mouth=True, lamp=0.085, share=0.86
):
    """A railcar's front. `foot`: [(up to this height, colour)]; `mask`: (half width at the foot, in the middle, at the top, lowest z, highest z) of the dark field, `glass`: from which z to
    which its pane goes; `frame`: a coloured line round the mask, (colour, how wide); `dest`: the lit line's name; `places`: lamps."""
    f = c.front
    f.fill(base)
    [f.band(0, z, q) for z, q in sorted(foot, reverse=True)]
    a, b, t, z0, z1 = mask
    m = z0 + (z1 - z0) * 0.5
    field = lambda g: both([(0, z0 - g), (a + g, z0 - g, 0.14), (b + g, m, 0.5), (t + g, z1 - 0.12), (0, z1)])
    if mouth:
        f.poly([(-0.62, 1.50, 0.1), (0.62, 1.50, 0.1), (0.55, 0.58, 0.1), (-0.55, 0.58, 0.1)], '#17191b')
    if frame:
        wrap(c, field(frame[1]), frame[0])
    wrap(c, field(0), black)
    g0, g1 = glass
    w = lambda z: share * float(np.interp(z, (z0, m, z1), (a, b, t)))
    screen(c, both([(0, g0), (w(g0), g0, 0.08), (w(g1), g1, 0.1), (0, g1)]))
    if dest:
        wrap(c, [(-0.52, dest[0]), (0.52, dest[0]), (0.52, dest[1]), (-0.52, dest[1])], '#e79a34')
    return lamps(c, places, lamp, lamp * 0.8)


def cabwindow(c, a, b, z0, z1, slant=0.5):
    """The side window of a cab, falling forward."""
    c.side.poly(
        [(a, z0, 0.06), (b, z0, 0.1), (b - 0.05, z0 + 0.25, 0.1), (b - slant, z1, 0.15), (a, z1, 0.08)], GLASS, glass=1
    )
    return c


def corail(c, body, roof='#8b9094', ribs=True):
    """A UIC coach's roof: grey, with its long ribs."""
    c.roof.fill(roof)
    if ribs:
        [c.roof.rect(0, y - 0.03, c.length, y + 0.03, shade(roof, 0.86)) for y in (-0.9, -0.6, -0.3, 0, 0.3, 0.6, 0.9)]
    return c
