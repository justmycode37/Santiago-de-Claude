"""What boats, funiculars and cabins need beside the kit: bodies by their stations, houses on decks, railings, funnels, hangers. (No vehicle of its own in here.)"""

import numpy as np
from kit import shape as S


def fewer(st, tol):
    """The stations that matter from further away: those a straight line between their neighbours would miss by more than `tol`."""
    if len(st) < 3:
        return st
    a, b = np.array(st[0], float), np.array(st[-1], float)
    q = np.array(st, float)
    t = (q[:, 0] - a[0]) / max(b[0] - a[0], 1e-6)
    off = np.abs(q - (a + t[:, None] * (b - a)))[:, 1:].max(1)
    i = int(off.argmax())
    return [st[0], st[-1]] if off[i] < tol else fewer(st[: i + 1], tol)[:-1] + fewer(st[i:], tol)


def skin(c, stations, profile, radius=0.1, n=3, main=False, colour=None, lods=(0, 1), tol=0.12, far=1, **k):
    """A body through `stations` [(x, half width, lower edge, upper edge), ...] from the rear to the front; `profile` as in `Car.body`, stretched to each. `main`: lamps and couplers find their place on it."""
    p = [tuple(q) for q in profile]
    p = ([(0, p[0][1])] if p[0][0] > 0 else []) + p
    z0, z1, w = p[0][1], p[-1][1], max(q[0] for q in p)
    for l in lods:
        prof = S.rounded(p, radius, n if l == 0 else far)
        P, F = S.loft(
            [
                (x, S.ring(prof, h / w, lo, hi, z0, z1))
                for x, h, lo, hi in (stations if l == 0 else fewer(list(stations), tol))
            ]
        )
        c._skin(P, F, l, **k) if colour is None else c.add(P, F, colour, lods=(l,))
        if main and l == 0:
            c.shell = (P, F)
    if main:
        c.nose = c.tail = True
    return c


def rounded_ends(x0, x1, half, lo, hi, front=0.5, rear=0.3, lean=0.0, back=0.0, n=5):
    """Stations of a house: seen from above its corners are round by `front` and `rear` metres, its front leans back by `lean`, its rear by `back`."""

    def end(r, le):
        r = min(r, half * 0.98)
        D = sorted({0.0, *(r * (1 - np.cos(np.linspace(0, np.pi / 2, n if r > 0.05 else 1)))), *((le,) if le else ())})
        return [
            (
                d,
                half - r + r * np.sqrt(max(0, 1 - (1 - min(d / r, 1)) ** 2)) if r > 0.05 else half,
                lo,
                lo + (hi - lo) * (min(1, 0.04 + 0.96 * d / le) if le else 1),
            )
            for d in D
        ]

    return [(x0 + d, *q) for d, *q in end(rear, back)] + [(x1 - d, *q) for d, *q in end(front, lean)][::-1]


def house(c, x0, x1, half, lo, hi, front=0.5, rear=0.3, lean=0.0, back=0.0, edge=0.06, **k):
    """A deckhouse, a deck, a canopy: whatever is flat above and upright at its sides; painted with the car's pictures or in one `colour`."""
    return skin(
        c,
        rounded_ends(x0, x1, half, lo, hi, front, rear, lean, back),
        [(half, lo), (half, hi, edge), (0, hi)],
        radius=0,
        n=1,
        far=0,
        **k,
    )


def hull(
    c,
    half,
    deck,
    bow,
    stern,
    sheer=0.6,
    rise=0.2,
    rake=0.12,
    transom=0.55,
    flare=0.86,
    both=False,
    x0=0.0,
    x1=None,
    tol=0.4,
):
    """A ship's hull from the water (z = 0) to its deck. `sheer`, `rise`: how much higher the deck is at the bow and at the stern; `both`: a bow at either end."""
    L = c.length if x1 is None else x1
    T = (0, 0.03, 0.09, 0.18, 0.32, 0.5, 0.72, 1)
    ahead = [
        (
            L - t * bow,
            half * (0.03 + 0.97 * (1 - (1 - t) ** 2.1)),
            deck * 0.8 * max(0, 1 - t / rake) ** 1.3,
            deck + sheer * (1 - t) ** 2,
        )
        for t in T
    ]
    aft = (
        [(x0 + t * bow, *q) for t, (_, *q) in zip(T, ahead)]
        if both
        else [
            (
                x0 + t * stern,
                half * (transom + (1 - transom) * np.sin(np.pi / 2 * t) ** 0.8),
                deck * 0.35 * max(0, 1 - t / 0.3),
                deck + rise * (1 - t) ** 2,
            )
            for t in T
        ]
    )
    return skin(
        c,
        aft + ahead[::-1],
        [(half * flare, 0), (half * (flare + 0.08), deck * 0.35), (half, deck), (0, deck)],
        radius=0,
        n=1,
        far=0,
        tol=tol,
        main=True,
        front_from=0.8,
    )


def stem(f, colour, top, bands=(), half=0.18, light=None):
    """Paints the hull's colours over the middle of the front's picture again, up to `top`: a bow stands higher than the windows behind it begin."""
    f.rect(-half, -1, half, top, '#f4f5f4' if light else colour)
    f.rect(-half, -1, half, light or top, colour)
    f.rect(-half, 0, half, 0.32, '#5b6267')
    for a, b, col in bands:
        f.rect(-half, a, half, b, col)


def edge(stations, inset=0.12):
    """The plan of a deck as a line, for a railing on it."""
    return [(x, max(h - inset, 0.0)) for x, h, *_ in stations]


def railing(c, plan, z, high=1.0, colour='#e4e7e8', every=2.4, bars=2, wide=0.05):
    """A railing along both sides of a `plan` [(x, y), ...]."""
    Q = np.array(plan, float)
    s = np.r_[0, np.cumsum(np.hypot(*np.diff(Q, axis=0).T))]
    m = max(1, int(s[-1] / every))
    at = np.c_[np.interp(np.linspace(0, s[-1], m + 1), s, Q[:, 0]), np.interp(np.linspace(0, s[-1], m + 1), s, Q[:, 1])]
    for k in (1, -1):
        for x, y in at:
            P, F = S.bar((x, k * y, z), (x, k * y, z + high), wide * 0.8)
            c.add(P, F, colour)
        for i in range(bars):
            for a, b in zip(Q, Q[1:]):
                P, F = S.bar(
                    (a[0], k * a[1], z + high * (1 - i / bars)), (b[0], k * b[1], z + high * (1 - i / bars)), wide
                )
                c.add(P, F, colour)
    return c


def prism(c, outline, y0, y1, colour=None, lods=(0, 1), both=True, **k):
    """A shape seen from the side, [(x, z), ...] against the clock from the right, between two distances from the middle: paddle boxes, brackets. None: painted."""
    q = np.array(outline, float)
    n = len(q)
    for s in (-1, 1) if both else (-1,):
        P = np.r_[np.c_[q[:, 0], np.full(n, s * y1), q[:, 1]], np.c_[q[:, 0], np.full(n, s * y0), q[:, 1]]]
        F = [(0, i, i + 1) for i in range(1, n - 1)] + [(n, n + i + 1, n + i) for i in range(1, n - 1)]
        for i in range(n):
            j = (i + 1) % n
            F += [(i, n + i, n + j), (i, n + j, j)]
        F = np.array(F) if s < 0 else np.array(F)[:, ::-1]
        c.painted(P, F, lods, **k) if colour is None else c.add(P, F, colour, lods=lods)
    return c


def tube(c, rings, colour, n=14, lods=(0, 1), lid=None):
    """An upright body of ovals [(x, y, z, half length, half width), ...] from below: funnels, masts, the drums of a cabin."""
    for l in lods:
        m = n if l == 0 else max(6, n // 2)
        t = np.linspace(0, 2 * np.pi, m, endpoint=False)
        P = np.concatenate([np.c_[x + a * np.cos(t), y + b * np.sin(t), np.full(m, z)] for x, y, z, a, b in rings])
        F = []
        for i in range(len(rings) - 1):
            for k in range(m):
                j = (k + 1) % m
                F += [(i * m + k, i * m + j, i * m + m + j), (i * m + k, i * m + m + j, i * m + m + k)]
        c.add(P, F, colour, lods=(l,))
        e = (len(rings) - 1) * m
        c.add(P, [(e, e + k, e + k + 1) for k in range(1, m - 1)], lid or colour, lods=(l,))
    return c


def funnel(c, x, z0, z1, r, colour, top='#2a2c2e', rake=0.25, band=0.5, wide=0.85):
    """A funnel, a little oval and leaning back, with its darker end. (A lid inside it shows its colour on the flat map, which leaves out what stands far above the roof.)"""
    lean = lambda z: x - rake * (z - z0)
    q = lambda z, k=1.0: (lean(z), 0, z, r * k, r * wide * k)
    tube(c, [q(z0), q(z1 - band)], colour)
    tube(c, [q(z1 - band, 1.03), q(z1, 1.03)], top, lid='#1a1b1c')
    if z0 < c.height + 1.1 < z1 - 0.1:
        tube(c, [q(c.height + 0.9, 0.9), q(c.height + 1.05, 0.9)], colour, lods=(0,), n=8)
    return c


def hanger(c, z, colour='#8b9094', wide=0.12, grip=0.9, x=None, side=0.0):
    """What a cabin hangs on, from its roof up to the rope at `z`, and the grip there."""
    x = c.length / 2 if x is None else x
    for a, b, w in (
        ((x, side, c.height - 0.05), (x, side, z), wide),
        ((x - grip / 2, 0, z), (x + grip / 2, 0, z), wide * 1.5),
    ):
        P, F = S.bar(a, b, w)
        c.add(P, F, colour, lods=(0, 1))
    return c


def compartments(x0, x1, n, half, lo, hi, notch=0.22, gap=0.10, ends=None):
    """Stations of a funicular's body: `n` compartments with a narrow, lower joint between them. It looks the same uphill and down, as it must: the car's front is where it is going."""
    w = (x1 - x0 - gap * (n - 1)) / n
    out = []
    for i in range(n):
        a, b = x0 + i * (w + gap), x0 + i * (w + gap) + w
        if i:
            out.append((a - gap * 0.05, half - 0.10, lo + 0.05, hi - notch))
        out += [
            (a, half - 0.03, lo, hi - 0.08),
            (a + 0.10, half, lo, hi),
            (b - 0.10, half, lo, hi),
            (b, half - 0.03, lo, hi - 0.08),
        ]
        if i < n - 1:
            out.append((b + gap * 0.05, half - 0.10, lo + 0.05, hi - notch))
    if ends:
        out = (
            [(x0 + d, half * w_, l, h) for d, w_, l, h in ends]
            + [q for q in out if x0 + ends[-1][0] < q[0] < x1 - ends[-1][0]]
            + [(x1 - d, half * w_, l, h) for d, w_, l, h in ends[::-1]]
        )
    return out
