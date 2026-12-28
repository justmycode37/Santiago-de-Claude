"""More funiculars and cabins of the valleys: Lucerne, Montreux and Vevey, Le Châtelard, Lauterbrunnen, Zug, Saint-Imier, Beatenberg, Seelisberg, Bürgenstock, Braunwald, Lugano and the Entlebuch."""

from contextlib import contextmanager
import numpy as np
import skia
from kit import vehicle, shade, shape as S
from .others_parts import skin, railing
from .others_cabins import tramcar, cabin

BLACK, GLASS, DARK, STEEL = '#191c1f', '#1d2328', '#2e3235', '#8d9296'


class Slope:
    """A car made for a slope of K (metres up for each along the track): what is put on it through this stands upright there. x counts along the track at the car's foot. Shapes go through it as through a `Car`."""

    def __init__(self, c, K):
        self.c, self.K, self.height = c, K, c.height

    def up(self, P):
        P = np.array(P, float)
        P[:, 0] += self.K * (P[:, 2] - self.c.z0)
        return P

    def _skin(self, P, F, l, **k):
        self.c._skin(self.up(P), F, l, **k)

    def painted(self, P, F, lods=(0, 1), **k):
        self.c.painted(self.up(P), F, lods, **k)

    def add(self, P, F, colour, lods=(0, 1), **k):
        self.c.add(self.up(P), F, colour, lods=lods, **k)

    def body(self, stations, profile, **k):
        skin(self, stations, profile, main=True, **k)
        P, F = self.shell
        self.c.shell = (self.up(P), F)
        self.c.nose = self.c.tail = True

    @contextmanager
    def paint(self, by=None, s=None):
        """What is painted on the side meanwhile stands upright, too. Its lower and upper edges run along the track or, with `by`, level, at the height they have at x = `by`."""
        s = s or self.c.side
        K, z = self.K, self.c.z0
        both = [q.getCanvas() for q in (s.colour, s.mask)]
        k = 1 / (1 + K * K)
        m = (
            skia.Matrix.MakeAll(1, K, -K * z, 0, 1, 0, 0, 0, 1)
            if by is None
            else skia.Matrix.MakeAll(k, K, K * K * k * by - K * z, -K * k, 1, K * k * by, 0, 0, 1)
        )
        for q in both:
            q.save()
            q.concat(m)
        yield s
        for q in both:
            q.restore()

    def door(self, x, z0, z1, by=None, **k):
        self.c.doors.append(round(x + self.K * (1.6 - self.c.z0), 2))
        with self.paint(by) as s:
            s.door(x, z0, z1, **k)


def tip(z0, H, crease=1.2, back=0.4, chin=0.3, wide=0.92, bow=0.8):
    """An end as seen from the side: foremost at the height `crease`; from there the windscreen leans back by `back` up to the roof (`bow` below 1: bulging), and the chin by `chin` down to the foot. `wide`: its width there."""
    return [
        (
            d,
            wide + (1 - wide) * min(1, d / max(back, 0.12)) ** 0.6,
            z0 + (crease - 0.05 - z0) * max(0, 1 - d / chin),
            H if d > back else crease + 0.05 + (H - 0.13 - crease) * (d / back) ** bow,
        )
        for d in sorted({0.0, chin * 0.5, chin, back * 0.2, back * 0.55, back, back + 0.18})
    ]


def sloping(
    v,
    name,
    base,
    K,
    W,
    H,
    z0,
    colour,
    roof,
    ends=None,
    x0=0.0,
    x1=None,
    profile=None,
    low=0.92,
    edge=0.25,
    inset=1.6,
    px=None,
    axles=1.3,
    gauge=1.0,
    wheel=0.62,
    **k,
):
    """A car `base` metres long at its foot, upright on the slope K, with what it runs on. `ends`: as from `tip`, one for both or (downhill, uphill); x0, x1: where the closed body is, if not all along."""
    c = v.car(name, base + K * (H - z0), W, H, z0, px)
    u = Slope(c, K)
    w = W / 2
    x1 = x1 or base
    ends = ends or [(0, 0.965, z0 + 0.03, H - 0.07), (0.06, 1, z0, H)]
    rear, front = ends if isinstance(ends, tuple) else (ends, ends)
    for s in (c.side, c.front, c.rear):
        s.fill(colour)
    c.roof.fill(roof)
    u.body(
        [(x0 + d, w * q, lo, hi) for d, q, lo, hi in rear] + [(x1 - d, w * q, lo, hi) for d, q, lo, hi in front[::-1]],
        profile or [(w * low, z0), (w, z0 + 0.25, 0.1), (w, H - edge * 1.6, edge), (w * 0.8, H - 0.07, 0.15), (0, H)],
        **k,
    )
    foot = lambda e: 0.25 + next(d for d, _, lo, _ in e if lo < z0 + 0.04)
    c.under(0.3 if x0 else foot(rear), x1 - foot(front), wide=1.5, z=0.3)
    for x in dict.fromkeys((inset, round(x1 - inset, 3))):
        c.bogie(x, base=axles, wheel=wheel, gauge=gauge, outside=False)
    return c, u


def lights(c, y, z, r=0.09, bar=None, at=(True, False)):
    """Lamps as `Car.lamps` has them, but lying on the wall however it leans. `at`: which ends, uphill and downhill."""
    for front in at:
        d = 1 if front else -1
        for s in (1, -1) if y else (1,):
            if bar:
                a, b = bar[0] / 2, bar[1] / 2
                P, F = (
                    np.array(
                        [(0, s * y - a, z - b), (0, s * y + a, z - b), (0, s * y + a, z + b), (0, s * y - a, z + b)]
                    ),
                    np.array([(0, 1, 2), (0, 2, 3)] if front else [(0, 2, 1), (0, 3, 2)]),
                )
            else:
                P, F = S.disc((0, s * y, z), r, 'x', d, 10)
            P[:, 0] = [c.on(a, b, front) + 0.025 * d for _, a, b in P]
            c.add(P, F, '#ffffff', gloss=0.5, lods=(0, 1), mat=2 if front else 3)


def collector(u, x, y=0.45, wide=0.5):
    """The small thing on the roof that takes the current for light and doors."""
    H = u.height
    P, F = S.box(x, x + 0.55, y - wide / 2, y + wide / 2, H - 0.05, H + 0.1, foot=False)
    u.add(P, F, DARK)
    for k in (0.12, 0.42):
        P, F = S.bar((x + k, y - wide * 0.6, H + 0.2), (x + k, y + wide * 0.6, H + 0.2), 0.05)
        u.add(P, F, STEEL, lods=(0,))


# -- Lucerne
@vehicle('others-guetsch', px=140)
def guetsch(v):
    """The two lifts on rails up to the Gütsch: a dark metal box each, whose large window looks down on the town over a panel the colour of champagne."""
    METAL, PALE, W = '#3b3834', '#b9a894', 1.95
    w = W / 2
    c, u = sloping(
        v,
        'car',
        2.2,
        0.55,
        W,
        3.3,
        0.42,
        METAL,
        '#6f6866',
        profile=[(w * 0.96, 0.42), (w, 0.5), (w, 3.27, 0.02), (0, 3.3)],
        inset=1.1,
        axles=0.95,
        gauge=1.2,
        wheel=0.5,
    )
    u.door(1.1, 1.05, 2.95, by=1.1, wide=0.95, colour='#302d2a', pane=None, r=0.02)
    q = c.rear
    q.fill(PALE)
    q.rect(-w - 1, 0.62, w + 1, 0.98, '#3a3d42')
    q.window(-w + 0.05, 2.02, w - 0.05, 3.2, r=0.02, frame=0.03)
    c.front.window(-w + 0.2, 2.05, w - 0.2, 3.02, r=0.02, frame=0.03)
    for y in (-0.33, 0.33):
        c.roof.rect(0, y - 0.008, 9, y + 0.008, '#00000038')


# -- Montreux and Vevey
@vehicle('others-mvr', px=64)
def mvr(v):
    """The funiculars of the MVR: Territet–Glion in gold over white, the wooden red cars up to Sonloup, and the stepped red ones to Mont-Pèlerin."""
    GOLD, WHITE = '#a5853f', '#e9ebe6'
    W, H, Z, B = 2.2, 3.1, 0.55, 5.4
    w = W / 2
    c, u = sloping(v, 'territet', B, 0.57, W, H, Z, GOLD, '#c9ab6a', inset=1.3)
    for s in (c.side, c.front, c.rear):
        s.band(0, 1.62, WHITE)
        s.band(1.6, 1.64, '#d9c58c')
        [s.band(z, z + 0.015, '#a5853f90') for z in (0.86, 1.05, 1.24, 1.43)]
    with u.paint() as s:
        s.windows(0.32, 2.05, 1.76, 2.7, count=2, gap=0.14, r=0.05)
        s.windows(3.35, B - 0.32, 1.76, 2.7, count=2, gap=0.14, r=0.05)
    u.door(2.7, 0.7, 2.78, wide=1.05, pane=(1.06, 0.08), side=0.05, r=0.03)
    for q in (c.front, c.rear):
        q.window(-0.96, 1.78, -0.36, 2.66, r=0.05)
        q.window(-0.2, 1.78, 0.96, 2.66, r=0.05)
        q.rect(-1.03, 0.66, -0.28, 2.76, '#1a1d20', r=0.04, width=0.03, alpha=0.7)
    lights(c, 0, 2.84, 0.1)
    collector(u, 4.1, 0.5)

    # (behind the cabin, at its lower end, an open deck for goods)
    RED, GREY = '#cf2229', '#5f676c'
    W, H, Z, B, D = 2.2, 3.2, 0.55, 8.2, 2.3
    w = W / 2
    c, u = sloping(
        v,
        'sonloup',
        B,
        0.545,
        W,
        H,
        Z,
        RED,
        RED,
        x0=D,
        ends=[(0, 0.97, Z + 0.02, 2.88), (0.05, 1, Z, 2.88)],
        profile=[(w * 0.98, Z), (w, Z + 0.1), (w, 2.86), (0, 2.88)],
    )
    with u.paint() as s:
        for x in np.arange(D, B, 0.22):
            s.line([(x, 0.4), (x, 3)], 0.014, '#00000030')
        s.windows(D + 0.2, 4.35, 1.62, 2.6, count=3, gap=0.13, r=0.04)
        s.windows(4.62, 5.78, 1.62, 2.6, count=2, gap=0.16, r=0.04)
        s.window(6.0, 1.62, 7.12, 2.6, r=0.12)
        s.window(7.3, 1.62, B - 0.25, 2.6, r=0.04)
        s.rect(4.45, 0.7, 5.95, 2.74, '#00000070', width=0.025)
    c.doors = [5.75]
    q = c.front
    [q.window(a, 1.62, b, 2.6, r=0.04) for a, b in ((-0.92, -0.36), (-0.2, 0.36), (0.5, 0.96))]
    q.rect(-1.02, 0.62, -0.28, 2.7, '#00000070', width=0.025)
    q = c.rear
    [q.window(a, 1.62, b, 2.6, r=0.04) for a, b in ((-0.98, -0.56), (-0.46, 0.46), (0.56, 0.98))]
    for k in (-1, 1):
        P, F = S.box(4.45, 5.95, min(k * w, k * (w + 0.07)), max(k * w, k * (w + 0.07)), 0.7, 2.78, 0.02, foot=True)
        u.painted(P, F, roof_from=2, front_from=2)
    for l, n in ((0, 3), (1, 1)):
        P, F = S.loft(
            [
                (
                    x,
                    S.ring(
                        S.rounded([(0, 2.82), (w * 1.07, 2.82), (w * 1.07, 2.9), (w * 0.62, 3.13, 0.3), (0, H)], 0, n),
                        1,
                        2.82,
                        H,
                        2.82,
                        H,
                    ),
                )
                for x in (D - 0.12, B + 0.28)
            ]
        )
        u.add(P, F, '#d3d6d8', lods=(l,))
    for q in ((D - 0.12, D - 0.07), (B + 0.24, B + 0.285)):
        P, F = S.box(*q, -w * 1.08, w * 1.08, 2.79, 2.86, foot=True)
        u.add(P, F, RED, lods=(0,))
    for a, b, y0, y1, z0, z1, col in ((0, D, -w, w, 0.6, 0.76, '#4b5256'), (0, 0.08, -w, w, 0.62, 1.6, GREY)):
        P, F = S.box(a, b, y0, y1, z0, z1, 0, foot=True)
        u.add(P, F, col)
    railing(u, [(0.08, w - 0.04), (D, w - 0.04)], 0.76, 0.95, '#6b7276', every=0.8)
    lights(c, 0, 0.98, 0.13, at=(True,))
    P, F = S.disc((-0.03, 0, 1.2), 0.13, 'x', -1, 10)
    u.add(P, F, '#ffffff', gloss=0.5, mat=3)
    collector(u, 4.4)

    # (its floors are level where the line climbs by 29 in 100)
    W, H, Z, B = 2.4, 3.1, 0.5, 12.0
    w = W / 2
    c, u = sloping(
        v,
        'pelerin',
        B,
        0.29,
        W,
        H,
        Z,
        '#d2232a',
        '#8e8f90',
        ends=(tip(Z, H, 1.25, 0.24, 0.3, 0.95), tip(Z, H, 1.25, 0.14, 0.3, 0.95)),
        profile=[(w * 0.95, Z), (w, 0.8, 0.1), (w, 2.9, 0.1), (w * 0.88, 3.04, 0.08), (0, H)],
        roof_from=0.85,
        inset=2.0,
    )
    with u.paint(9.7) as s:
        s.rect(8.46, 0.95, 10.86, 2.72, '#00000070', r=0.03, width=0.025)
    for a, b, n, z0, z1 in (
        (0.46, 1.12, 1, 1.82, 2.72),
        (1.27, 3.48, 2, 1.52, 2.58),
        (3.68, 5.86, 2, 1.55, 2.62),
        (6.05, 8.24, 2, 1.56, 2.63),
        (8.6, 10.76, 2, 1.57, 2.64),
        (10.96, 11.6, 1, 1.98, 2.8),
    ):
        with u.paint((a + b) / 2) as s:
            s.windows(a, b, z0, z1, count=n, gap=0.1, r=0.08, frame=0.025)
    c.doors = [round(x + 0.3, 2) for x in (4.2, 9.1)]
    for q in (c.front, c.rear):
        q.window(-1.03, 1.72, 1.03, 2.96, r=0.16, frame=0.04)
        q.rect(-2, 1.23, 2, 1.26, '#00000050')
        [q.circle(k * 0.94, 0.78, 0.115, '#b4b8ba') for k in (-1, 1)]
    lights(c, 0, 0.98, 0.07)
    collector(u, 8.6)


# -- Le Châtelard, Zug, Beatenberg: glass all round, square to the track
def panorama(
    v,
    name,
    L,
    W,
    H,
    z0,
    base,
    roof,
    sill,
    top,
    doors,
    *,
    back=0.7,
    crease=1.2,
    chin=0.4,
    corner=1.0,
    high=None,
    post=BLACK,
    thick=0.07,
    frame=None,
    px=None,
    x1=None,
    low=0.86,
    panes=1.25,
    wide=1.3,
):
    """A closed car with one band of glass from `sill` up to `top`, full doors in it and a large windscreen at either end. `high`: the sill at the two corners, `corner` metres long; `frame`: the colour round the ends; `x1`: where the body ends, if not at L."""
    X = x1 or L
    w = W / 2
    c, u = sloping(
        v,
        name,
        L,
        0,
        W,
        H,
        z0,
        base,
        roof,
        ends=tip(z0, H, crease, back, chin, 0.93),
        x1=X,
        profile=[(w * low, z0), (w, z0 + 0.32, 0.12), (w, H - 0.42, 0.3), (w * 0.8, H - 0.07, 0.2), (0, H)],
        roof_from=0.85,
        front_from=0.5,
        inset=2.1,
    )
    s = c.side
    s.rect(-1, sill, X + 1, top, BLACK)
    x = corner + 0.1
    for a, b in ((0.1, corner), (X - corner, X - 0.1)):
        s.rect(a - 0.2, 0, b + 0.2, high or sill, base)
        s.window(a, (high or sill) + 0.06, b, top - 0.06, r=0.05, frame=0)
    for d in (*doors, X - corner - 0.1 + wide / 2):
        if (b := d - wide / 2) - x > 0.2:
            s.windows(
                x,
                b,
                sill + 0.06,
                top - 0.06,
                count=max(1, round((b - x) / panes)),
                gap=thick,
                r=0.04,
                frame=0,
                rim=post,
            )
            n = max(1, round((b - x) / panes))
            [
                s.rect(x + (b - x + thick) * i / n - thick, sill, x + (b - x + thick) * i / n, top, post)
                for i in range(n + 1)
            ]
        x = d + wide / 2
    for d in doors:
        c.door(d, z0 + 0.14, top, wide=wide, colour=post, pane=(0.12, 0.08), side=0.07, r=0.03)
    if frame:
        E = tip(z0, H, crease, back, chin)
        p = [
            (-1, 0),
            (chin + 0.14, 0),
            *[(d + 0.14, lo) for d, _, lo, _ in E[::-1] if d <= chin],
            *[(d + 0.14, hi) for d, _, _, hi in E if d <= back],
            (back + 0.14, H + 1),
            (-1, H + 1),
        ]
        s.poly(p, frame)
        s.poly([(X - a, b) for a, b in p], frame)
    return c, u


@vehicle('others-verticalp', px=72)
def verticalp(v):
    """Up to the Château d'Eau: silver, white round its ends, wide posts between the windows."""
    SILVER, WHITE = '#b9b7b0', '#e2e5e6'
    c, u = panorama(
        v,
        'car',
        13.2,
        2.25,
        3.05,
        0.5,
        SILVER,
        '#d3d6d7',
        1.42,
        2.76,
        (3.75, 6.95, 10.1),
        back=0.75,
        crease=1.2,
        chin=0.5,
        corner=1.75,
        post='#a9a8a2',
        thick=0.1,
        frame=WHITE,
        panes=1.05,
        wide=1.15,
    )
    c.side.band(0, 0.66, '#d3d6d7')
    for q in (c.front, c.rear):
        q.band(2.9, 9, WHITE)
        q.rect(-0.98, 1.3, 0.98, 2.92, BLACK, r=0.08)
        q.window(-0.92, 1.36, 0.92, 2.66, r=0.06, frame=0)
        q.window(-0.92, 2.71, 0.92, 2.88, r=0.03, frame=0)
        [q.rect(k * 1.0, 1.1, k * 2, 9, WHITE) for k in (-1, 1)]
        [q.circle(k * 0.62, 0.68, 0.11, DARK) for k in (-1, 1)]
    lights(c, 0.72, 0.98, 0.065)


@vehicle('others-zugerberg', px=74)
def zugerberg(v):
    """Aluminium, and between its roof and its sill nothing but glass and black posts."""
    ALU = '#b6babd'
    c, u = panorama(
        v,
        'car',
        12.6,
        2.4,
        3.3,
        0.5,
        ALU,
        '#c0c4c6',
        0.74,
        2.9,
        (2.55, 5.05, 7.55, 10.05),
        back=0.55,
        crease=1.3,
        chin=0.55,
        corner=1.45,
        high=1.42,
        wide=1.35,
        panes=1.1,
    )
    for q in (c.front, c.rear):
        q.rect(-2, 1.42, 2, 2.98, BLACK)
        q.window(-1.06, 1.5, 1.06, 2.9, r=0.06, frame=0)
        [q.circle(k * 0.42, 0.72, 0.12, BLACK) for k in (-1, 1)]
    lights(c, 0.86, 1.0, 0.08)
    collector(u, 5.6)


@vehicle('others-beatenberg', px=68)
def beatenberg(v):
    """Silver over a blue edge, its dark glass jagged below, and a small deck for goods before its upper end."""
    SILVER, BLUE, X, W, H, Z = '#c9cbc9', '#1f6fbf', 12.6, 2.45, 3.3, 0.5
    c, u = panorama(
        v,
        'car',
        13.8,
        W,
        H,
        Z,
        SILVER,
        '#8f9599',
        1.42,
        2.95,
        (2.7, 5.1, 7.5, 9.9),
        back=1.05,
        crease=1.25,
        chin=0.55,
        corner=1.6,
        x1=X,
        wide=1.3,
        frame=SILVER,
        panes=1.15,
    )
    s = c.side
    w = W / 2
    # (each door brings its glass down a step; between them the silver rises in teeth)
    for a, b in ((0.95, 2.05), *((d + 0.65, d + 1.75) for d in (2.7, 5.1, 7.5, 9.9))):
        s.poly([(a, 0.9), (b, 0.9), (b, 1.95), (a, 1.36)], SILVER)
    s.band(0, 0.74, BLUE)
    [
        s.poly(
            [
                (X / 2 + k * (X / 2 + 0.2), 1.42),
                (X / 2 + k * (X / 2 - 0.06), 1.42),
                (X / 2 + k * (X / 2 - 0.62), 0.74),
                (X / 2 + k * (X / 2 + 0.2), 0.4),
            ],
            BLUE,
        )
        for k in (-1, 1)
    ]
    for q in (c.front, c.rear):
        q.rect(-1.1, 1.42, 1.1, 3.02, BLACK, r=0.1)
        q.window(-1.03, 1.5, 1.03, 2.95, r=0.1, frame=0)
        [q.circle(k * 0.5, 0.74, 0.11, STEEL) for k in (-1, 1)]
    lights(c, 0.86, 0.98, 0.08)
    P, F = S.box(X - 0.25, 13.8, -1.05, 1.05, 1.02, 1.12, foot=True)
    c.add(P, F, '#dfe2e2', lods=(0, 1))
    railing(c, [(X + 0.15, 1.0), (13.75, 1.0), (13.75, 0)], 1.12, 0.75, '#dfe3e4', every=0.6)
    for k in (-1, 1):
        P, F = S.bar((X - 0.5, k * 0.7, 0.62), (13.6, k * 0.7, 1.02), 0.09)
        c.add(P, F, STEEL)


# -- Saint-Imier
@vehicle('others-stimier', px=76)
def stimier(v):
    """One silver car with dark glass, and a colour at each of its doors: blue, yellow, red, green and purple."""
    SILVER, BLUE, GREEN, RED, YELLOW, PURPLE = '#c9cdcf', '#1f9ae0', '#5fbf3a', '#e5482d', '#f4b71e', '#b0358f'
    W, H, Z, B = 2.3, 3.3, 0.55, 9.4
    w = W / 2
    c, u = sloping(
        v,
        'car',
        B,
        0.55,
        W,
        H,
        Z,
        SILVER,
        '#c3c7c9',
        ends=tip(Z, H, 1.35, 0.12, 0.3, 0.95),
        profile=[(w * 0.9, Z), (w, 0.85, 0.1), (w, 2.98, 0.1), (w * 0.93, 3.24, 0.06), (0, H)],
        inset=1.9,
    )
    c.left.fill(SILVER)
    # the platform's side: doors down to the sill
    with u.paint() as s:
        s.rect(0.2, 0.92, B - 0.3, 2.95, BLACK)
        [
            s.window(a, 0.98, b, 2.89, r=0.03, frame=0)
            for a, b in (
                (0.3, 1.5),
                (1.95, 2.95),
                (3.35, 4.0),
                (4.2, 5.45),
                (6.05, 6.6),
                (7.15, 7.75),
                (8.05, B - 0.37),
            )
        ]
        for a, b, col in (
            (1.62, 1.78, BLUE),
            (3.05, 3.17, YELLOW),
            (4.03, 4.15, YELLOW),
            (5.6, 5.78, RED),
            (6.68, 6.8, GREEN),
            (7.85, 7.97, PURPLE),
        ):
            s.rect(a, 0.7, b, 2.95, col)
        s.rect(3.05, 2.84, 4.15, 2.95, YELLOW)
        s.poly([(6.8, 0.7), (7.1, 0.7), (7.1, 1.35), (6.8, 1.5)], GREEN)
        s.poly([(5.78, 0.7), (6.0, 0.7), (6.0, 1.1), (5.78, 1.3)], RED)
    c.doors = [round(x + 0.55, 2) for x in (2.4, 3.6, 6.2)]
    with u.paint(s=c.left) as s:
        s.rect(0.2, 1.4, B - 0.25, 2.95, BLACK)
        s.windows(0.28, B - 0.33, 1.46, 2.89, count=8, gap=0.06, r=0.03, frame=0)
        for a, b, col in ((8.2, B - 0.25, BLUE), (6.3, 6.95, GREEN), (4.45, 4.85, RED), (2.3, 2.9, YELLOW)):
            s.rect(a, 0.66, b, 1.4, col)
    for q in (c.front, c.rear):
        q.rect(-1.08, 1.52, 1.08, 3.16, BLACK, r=0.03)
        q.window(-1.03, 1.57, 1.03, 3.11, r=0.03, frame=0)
        [
            q.rect(a, 1.36, b, 1.49, col)
            for a, b, col in (
                (-1.08, -0.45, YELLOW),
                (-0.22, -0.12, RED),
                (-0.12, 0.45, GREEN),
                (0.45, 0.7, PURPLE),
                (0.7, 1.08, '#2f62c0'),
            )
        ]
        q.band(0, 0.86, BLACK)
    lights(c, 0.36, 0.72, 0.07)
    collector(u, 3.4)


# -- Seelisberg, Bürgenstock
@vehicle('others-treib', px=76)
def treib(v):
    """Red under a rounded cream roof, a white, turquoise and yellow line that climbs in steps."""
    RED, W, H, Z, B, K = '#d0211f', 2.3, 3.2, 0.55, 9.4, 0.38
    w = W / 2
    c, u = sloping(
        v,
        'car',
        B,
        K,
        W,
        H,
        Z,
        RED,
        '#dcd8d0',
        ends=[(0, 0.93, Z + 0.06, 2.72), (0.05, 0.965, Z, 2.98), (0.2, 0.99, Z, 3.14), (0.5, 1, Z, H)],
        profile=[(w * 0.93, Z), (w, 0.95, 0.3), (w, 2.74, 0.1), (w * 0.8, 3.06, 0.35), (0, H)],
        roof_from=0.35,
        inset=1.9,
    )
    with u.paint() as s:
        s.windows(0.25, B - 0.25, 1.72, 2.62, count=8, gap=0.12, r=0.05, frame=0.025)
        [s.rect(x - 0.012, 0.6, x + 0.012, 2.66, '#00000060') for x in (1.32, 3.57, 4.72, 5.86, 8.1)]
        for i, col in enumerate(('#eceeee', '#25a3a8', '#eceeee', '#e8c33a')):
            z = 1.5 - i * 0.075
            p = [(0.3, z)]
            for x in (2.45, 4.75, 7.05):
                p += [(x + i * 0.05, z - 0.4), (x + 0.14 + i * 0.05, z)]
            s.line([*p, (B - 0.25, z - 0.4)], 0.07, col)
        for a, b in ((1.3, 3.6), (5.8, 8.1)):
            s.rect(a, 2.7, b, 2.78, shade(RED, 0.82))
    c.side.band(2.8, 9, '#dcd8d0')
    c.doors = [round(x + K * 1.05, 2) for x in (1.9, 4.2, 6.4)]
    for q in (c.front, c.rear):
        q.window(-0.98, 1.72, -0.06, 2.64, r=0.04)
        q.window(0.06, 1.72, 0.98, 2.64, r=0.04)
        q.band(2.8, 9, '#dcd8d0')
        for k in (-1, 1):
            [
                q.line([(k * 0.82, z), (k * 0.62, z), (k * 0.5, z - 0.2), (k * 0.36, z - 0.2)], 0.05, col)
                for z, col in ((1.44, '#eceeee'), (1.385, '#25a3a8'), (1.33, '#e8c33a'))
            ]
        [q.circle(k * 0.9, 0.78, 0.1, '#e2e4e4') for k in (-1, 1)]
    lights(c, 0, 2.94, 0.11)
    collector(u, 4.4, 0)


@vehicle('others-buergenstock', px=96)
def buergenstock(v):
    """The cars in the old style: red, four doors a side under arches, a platform behind a high red wall at either end, one arched roof over them."""
    RED, W, H, Z, B, K, I = '#c4202a', 2.0, 3.15, 0.5, 7.4, 0.5, 0.75
    w = W / 2
    c, u = sloping(
        v,
        'car',
        B,
        K,
        W,
        H,
        Z,
        RED,
        RED,
        ends=[(0, 0.98, Z, 1.72), (0.03, 1, Z, 1.72)],
        profile=[(w, Z), (w, 1.72), (0, 1.72)],
        radius=0,
        n=1,
        inset=1.5,
    )
    step = (B - 2 * I) / 4
    with u.paint() as s:
        for i in range(4):
            x = I + i * step
            s.path(
                f'M{x + 0.2} 1.5 L{x + step - 0.16} 1.5 L{x + step - 0.16} 2.3 Q{x + step - 0.2} 2.66 {x + step / 2} 2.68 Q{x + 0.24} 2.66 {x + 0.2} 2.3 Z',
                GLASS,
                glass=1.0,
            )
            s.rect(x + 0.2, 1.44, x + step - 0.16, 1.5, '#e4ddd4')
            s.rect(x + 0.2, 0.78, x + step - 0.16, 1.44, '#00000060', width=0.02)
            s.rect(x - 0.012, 0.6, x + 0.012, 2.8, '#00000055')
    c.doors = [round(I + (i + 0.5) * step + K * 1.1, 2) for i in range(4)]
    for q in (c.front, c.rear):
        q.windows(-0.86, 0.86, 1.82, 2.68, count=3, gap=0.08, r=0.02, frame=0.02, rim=shade(RED, 0.75))
        q.rect(-0.9, 2.3, 0.9, 2.35, RED)
        q.rect(-2, 1.69, 2, 1.72, '#e6cfc0')
    for s in (c.side, c.front, c.rear):
        s.band(0, 0.68, '#474d53')
    P, F = S.box(I, B - I, -w * 0.97, w * 0.97, 1.7, 2.84)
    u.painted(P, F, roof_from=2)
    for a, b in ((0.04, I), (B - I, B - 0.04)):
        P, F = S.box(a, b, -w + 0.05, w - 0.05, 1.7, 1.725)
        u.add(P, F, '#6d2227')
    for l, n in ((0, 3), (1, 1)):
        P, F = S.loft(
            [
                (
                    x,
                    S.ring(
                        S.rounded([(0, 2.8), (w * 1.13, 2.74), (w * 1.13, 2.8), (w * 0.6, 3.06, 0.35), (0, H)], 0, n),
                        1,
                        2.74,
                        H,
                        2.74,
                        H,
                    ),
                )
                for x in (0.12, B - 0.12)
            ]
        )
        u.add(P, F, '#5f6467', lods=(l,))
    lights(c, 0.42, 1.36, 0.07)


# -- Braunwald, Lugano
@vehicle('others-braunwald', px=62)
def braunwald(v):
    """Red ends and a red roof, white between them; the white goes round the windscreen and across a corner of the front."""
    RED, WHITE, FOOT = '#cf201f', '#eceeee', '#3c4247'
    W, H, Z, B = 2.5, 3.3, 0.55, 12.4
    w = W / 2
    c, u = sloping(
        v,
        'car',
        B,
        0.6,
        W,
        H,
        Z,
        WHITE,
        RED,
        ends=tip(Z, H, 1.3, 0.16, 0.25, 0.94),
        profile=[(w * 0.95, Z), (w, 0.85, 0.1), (w, 2.92, 0.12), (w * 0.86, 3.16, 0.12), (0, H)],
        roof_from=0.8,
        inset=2.2,
    )
    with u.paint() as s:
        [s.rect(a, 0, b, 9, RED) for a, b in ((-2, 2.0), (B - 2.0, B + 3))]
        s.band(2.9, 9, RED)
        s.windows(0.3, B - 0.3, 1.42, 2.8, count=10, gap=0.13, r=0.04, frame=0.02)
        s.rect(-9, 0, 30, 0.82, FOOT)
        for i in (2, 5, 7):
            x = 0.235 + 1.193 * i
            c.doors.append(round(x + 1.2, 2))
            [s.rect(q - 0.022, 0.86, q + 0.022, 2.88, BLACK) for q in (x, x + 1.193)]
    for q in (c.front, c.rear):
        q.fill(RED)
        q.rect(-2, 2.86, 2, 9, WHITE)
        [q.poly([(a, 2.9), (a + 0.1, 2.9), (a + 0.3, 3.2), (a + 0.2, 3.2)], RED) for a in np.arange(-0.95, 0.35, 0.2)]
        [q.rect(k * 1.08, 1.7, k * 2, 9, WHITE) for k in (-1, 1)]
        q.poly([(-0.15, 1.55), (2, 1.55), (2, 0.82), (0.45, 0.82)], WHITE)
        q.rect(1.08, 1.4, 2, 3, WHITE)
        q.window(-1.05, 1.55, 1.05, 2.86, r=0.05, frame=0.03)
        q.band(0, 0.82, FOOT)
    lights(c, 0.72, 0.7, bar=(0.26, 0.11))


@vehicle('others-salvatore', px=80)
def salvatore(v):
    """The cars of 2024: red edges round black glass, and a roof of glass."""
    RED = '#d0232b'
    W, H, Z, B, K = 2.15, 3.2, 0.55, 8.4, 0.5
    w = W / 2
    c, u = sloping(
        v,
        'car',
        B,
        K,
        W,
        H,
        Z,
        RED,
        RED,
        ends=tip(Z, H, 1.2, 0.14, 0.12, 0.95),
        profile=[(w * 0.96, Z), (w, 0.75, 0.08), (w, 3.02, 0.08), (w * 0.95, 3.17, 0.05), (0, H)],
        roof_from=0.8,
        inset=1.7,
    )
    step = (B - 1.52) / 7
    with u.paint() as s:
        s.rect(0.14, 1.32, B - 0.14, 3.0, BLACK)
        s.window(0.22, 1.4, 0.8, 2.92, r=0.03, frame=0)
        s.window(B - 0.62, 1.4, B - 0.22, 2.92, r=0.03, frame=0)
    for i in range(7):
        x = 0.86 + i * step
        with u.paint(x + step / 2) as s:
            s.rect(x, 0.98, x + step - 0.06, 2.72, BLACK)
            s.rect(x + step - 0.075, 0.8, x + step - 0.03, 2.9, '#3a3f43')
        with u.paint(x + step / 2) as s:
            s.window(x + 0.07, 1.08, x + step - 0.14, 2.64, r=0.02, frame=0)
        if i % 2:
            c.doors.append(round(x + step / 2 + K * 1.1, 2))
    for q in (c.front, c.rear):
        q.rect(-0.99, 1.02, 0.99, 3.12, BLACK, r=0.03)
        q.window(-0.94, 1.42, 0.94, 2.78, r=0.03, frame=0)
        [q.circle(k * 0.55, 0.78, 0.12, '#8d9093') for k in (-1, 1)]
    r = c.roof
    r.rect(K * 2.65 + 0.12, -0.96, B + K * 2.65 - 0.12, 0.96, '#59605f', glass=0.8)
    [r.rect(x - 0.015, -0.96, x + 0.015, 0.96, '#2f3433') for x in np.arange(K * 2.65 + 1.5, B + 1, 1.35)]
    lights(c, 0.6, 1.2, bar=(0.28, 0.1))
    collector(u, 3.6, 0.3)


# -- cabins: Lauterbrunnen, the Entlebuch
@vehicle('others-gruetschalp', px=84)
def gruetschalp(v):
    """The large cabin of 2026 from Lauterbrunnen up to Grütschalp: light blue-grey, and towards its doors yellow, amber and orange, in a black rubber all round. (The deck for goods that hangs below it is left out: here z = 0 is on the ground.)"""
    PALE, YELLOW, AMBER, ORANGE = '#bcc7ce', '#f2d21b', '#f7a81b', '#f07f1a'
    L, W, H = 8.3, 3.6, 3.1
    w = W / 2
    c = v.car('cabin', L, W, H, 0.0)
    s = c.side
    end = [
        (0, 0.90, 0.95, 1.75),
        (0.08, 0.925, 0.55, 2.25),
        (0.25, 0.95, 0.24, 2.62),
        (0.55, 0.975, 0.05, 2.9),
        (0.95, 0.99, 0, 3.04),
        (1.3, 1, 0, H),
    ]
    skin(
        c,
        [(x, w * q, a, b) for x, q, a, b in end] + [(L - x, w * q, a, b) for x, q, a, b in end[::-1]],
        [(w * 0.84, 0), (w * 0.985, 0.28, 0.25), (w, 1.5), (w * 0.97, 2.7, 0.35), (w * 0.8, 3.02, 0.2), (0, H)],
        main=True,
        roof_from=0.8,
        front_from=0.5,
        tol=0.16,
    )
    s.fill(PALE)
    m = L / 2
    blocks = ((3.3, YELLOW), (2.15, AMBER), (1.2, ORANGE))
    [s.poly([(m - a, 0), (m + a, 0), (m + a - 0.35, H), (m - a + 0.35, H)], col) for a, col in blocks]
    s.poly([(0.3, 1.02, 0.35), (L - 0.3, 1.02, 0.35), (L - 0.52, 2.62, 0.3), (0.52, 2.62, 0.3)], BLACK)
    X = (0.42, 1.72, 2.92, m - 0.06, L - 2.92, L - 1.72, L - 0.42)
    for i, (a, b) in enumerate(zip(X, X[1:])):
        a, b = a + (0.05 if i else 0), b - (0.05 if i < 5 else 0)
        s.poly(
            [
                (a, 1.08, 0.3 if not i else 0.03),
                (b, 1.08, 0.3 if i == 5 else 0.03),
                (b - (0.2 if i == 5 else 0), 2.56, 0.2 if i == 5 else 0.03),
                (a + (0.2 if not i else 0), 2.56, 0.2 if not i else 0.03),
            ],
            GLASS,
            glass=1.0,
        )
    for x, col in (
        (1.72, PALE),
        (2.92, YELLOW),
        (m - 0.1, ORANGE),
        (m + 0.1, ORANGE),
        (L - 2.92, YELLOW),
        (L - 1.72, PALE),
    ):
        s.rect(x - 0.05, 1.02, x + 0.05, 2.62, col)
    for x in (m, 2.84, L - 2.84):
        s.rect(x - 0.025, 0.4, x + 0.025, 2.62, BLACK)
    s.poly([(0.17, 0.32, 0.55), (L - 0.17, 0.32, 0.55), (L - 0.17, 2.86, 0.75), (0.17, 2.86, 0.75)], BLACK, width=0.11)
    s.band(-1, 0.36, '#23282c')
    c.doors = [round(m, 2)]
    for q in (c.front, c.rear):
        q.fill('#d7dad8')
        q.rect(-w * 0.93, 1.02, w * 0.93, 2.68, BLACK, r=0.2)
        q.windows(-w * 0.89, w * 0.89, 1.09, 2.6, count=2, gap=0.09, r=0.16, frame=0)
        q.rect(-0.05, 1.02, 0.05, 2.68, '#d7dad8')
    r = c.roof
    r.fill('#c2c8cb')
    r.rect(m - 1.2, -0.8, m + 1.2, 0.8, '#9aa2a5', r=0.1)
    [r.rect(x - 0.012, -2, x + 0.012, 2, '#00000028') for x in (1.6, L - 1.6)]
    # the arm, a little bent, and the long carriage on its ropes
    ARM = '#b9c2bd'
    P, F = S.box(m - 1.25, m + 1.25, -0.55, 0.55, H - 0.06, H + 0.24, 0.1)
    c.add(P, F, ARM, lods=(0, 1))
    at = [(m + 0.25, 0, H + 0.1), (m + 0.02, 0, H + 1.9), (m - 0.12, 0, 8.0)]
    for a, b in zip(at, at[1:]):
        P, F = S.bar(a, b, 0.55, 0.85)
        c.add(P, F, ARM, lods=(0, 1))
    for y in (-0.95, 0.95):
        P, F = S.box(m - 3.4, m + 3.2, y - 0.16, y + 0.16, 7.72, 8.06, 0.06, foot=True)
        c.add(P, F, '#8b9498', lods=(0, 1))
    P, F = S.box(m - 0.6, m + 0.4, -0.95, 0.95, 7.76, 8.0, foot=True)
    c.add(P, F, '#8b9498', lods=(0, 1))


@vehicle('others-entlebuch', px=84)
def entlebuch(v):
    """The large red cabin of 2023 up to the Brienzer Rothorn, Sörenberg's silver and black gondolas to Rossweid, and the small white ones up to the Marbachegg."""
    RED = '#dc222a'
    c = tramcar(
        v,
        'rothorn',
        6.45,
        3.35,
        3.42,
        RED,
        RED,
        band=(1.12, 2.84),
        roof='#d32028',
        z=8.0,
        panes=4,
        sill='#4a2224',
        long_=2.4,
        slant=0.45,
    )
    [c.side.rect(x - 0.07, 1.1, x + 0.07, 2.86, RED) for x in (1.72, 4.73)]
    [q.rect(-0.07, 1.1, 0.07, 2.86, RED) for q in (c.front, c.rear)]
    c = cabin(v, 'rossweid', 2.1, 1.95, 2.15, '#b9bec2', '#c3c8cb', roof='#b3b8bb', panes=2, bulge=0.42)
    for q in (c.front, c.rear):
        q.fill('#1f2225')
        q.window(-0.74, 0.92, 0.74, 1.9, r=0.16, frame=0)
        [q.rect(k * 0.83, 0, k * 2, 3, '#b9bec2') for k in (-1, 1)]
    c = cabin(
        v, 'marbachegg', 1.75, 1.65, 2.0, '#eceeed', '#f0f2f1', roof='#dfe2e2', panes=2, band=(0.72, 1.78), bulge=0.5
    )
    for q in (c.front, c.rear):
        q.fill('#eceeed')
        q.window(-0.66, 0.74, 0.66, 1.74, r=0.18)
        q.rect(-0.6, 0.5, 0.6, 0.58, BLACK, r=0.03)
