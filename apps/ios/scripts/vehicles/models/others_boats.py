"""Ships of the Swiss lakes. z = 0 is the water. No ship here is longer than 65 m, which is as far as a file's millimetres reach: the largest are a little short."""

import numpy as np
from kit import vehicle, shade, shape as S
from .others_parts import skin, house, hull, railing, prism, tube, funnel, stem

WHITE, BLACK, DARK, WOOD, DECK, STEEL = '#f3f4f3', '#191c1f', '#4d555a', '#a4845f', '#b89f7c', '#a9b0b4'


def bands(c, *all_):
    """Stripes round the whole hull: (from, to, colour)."""
    for q in (c.side, c.front, c.rear):
        [q.band(*b) for b in all_]


def posts(c, xs, y, z0, z1, colour=WHITE):
    for x in xs:
        for k in (-1, 1):
            P, F = S.bar((x, k * y, z0), (x, k * y, z1), 0.09)
            c.add(P, F, colour)


def benches(c, xs, half, z, colour=WOOD, deep=0.5):
    for x in xs:
        P, F = S.box(x, x + deep, -half, half, z, z + 0.45, 0.03)
        c.add(P, F, colour)


def mast(c, x, z, high, r=0.09, rake=0.0):
    return tube(
        c,
        [(x, 0, z, r, r), (x - rake * high, 0, z + high, r * 0.6, r * 0.6)],
        '#d9c39a' if rake else '#e4e7e8',
        n=6,
        lods=(0,),
    )


def flag(c, z, x=0.35, colour='#d5281e'):
    """The red one at the stern."""
    P, F = S.bar((x, 0, z), (x - 0.5, 0, z + 1.9), 0.06)
    c.add(P, F, '#e8e4d8')
    a = [(x - 0.35, 0.0, z + 1.75), (x - 0.12, 0.0, z + 0.75), (x + 0.75, 0.12, z + 0.85), (x + 0.55, 0.12, z + 1.8)]
    c.add(a, [(0, 1, 2), (0, 2, 3)], colour)
    c.add(a, [(0, 2, 1), (0, 3, 2)], colour)


def motorship(
    v,
    name,
    L,
    B,
    *,
    decks=2,
    hull_='#f3f4f3',
    stripes=(),
    roof=WHITE,
    line=None,
    bridge=0.66,
    saloon=(0.13, 0.80),
    upper=(0.24, 0.74),
    sun=(0.12, 0.60),
    bow=0.30,
    deck=1.5,
    tall=2.35,
    px=None,
    wall=WHITE,
    panes=1.55,
    rail='#e4e7e8',
    open_=True,
    keel=DARK,
    band=None,
    floor=DECK,
    stern_flag=True,
):
    """A motor ship: a saloon on the main deck, on it a second one (`decks` 3) or an open deck under a canopy (2), the bridge ahead of that. Shares are of its length from the stern."""
    z1 = deck + tall
    z2 = z1 + tall if decks > 2 else z1
    top = z2 + 2.45
    c = v.car(name, L, B, top, 0.0, px)
    s, f, r, t = c.side, c.front, c.rear, c.roof
    h = B / 2
    hh = h - 0.12
    for q in (s, f, r):
        q.fill(wall)
        q.band(-1, deck + 0.12, hull_)
        q.band(-1, 0.3, keel)
    bands(c, *stripes)
    t.fill(floor)
    a, b = saloon[0] * L, saloon[1] * L
    lo, hi = deck + 0.5, z1 - 0.35

    def glass(x0, x1, z0, z3):
        if band:
            s.rect(x0 - 0.15, z0 - 0.08, x1 + 0.15, z3 + 0.08, band, r=0.1)
        s.windows(x0, x1, z0, z3, wide=panes, gap=0.10 if band else 0.24, r=0.08, frame=0 if band else 0.03)

    glass(a + 0.9, b - 1.6, lo, hi)
    half = hh - 0.35
    f.windows(-half + 0.5, half - 0.5, lo, hi, count=6, gap=0.12)
    r.windows(-half + 0.6, half - 0.6, lo, hi, count=4, gap=0.3)
    x = a + (b - a) * 0.30
    s.rect(x - 0.65, deck + 0.1, x + 0.65, z1 - 0.25, wall)
    s.rect(x - 0.6, deck + 0.12, x + 0.6, z1 - 0.28, shade(wall, 0.9), r=0.05)
    s.window(x - 0.42, deck + 0.95, x + 0.42, z1 - 0.45, r=0.05)
    c.doors = [round(x, 2)]
    hull(c, hh, deck, bow * L, 0.12 * L, sheer=0.022 * L, rise=0.15, transom=0.72)
    house(c, a, b, half, deck - 0.05, z1 - 0.08, half * 0.75, 0.6, lean=0.5, tol=0.35)
    house(c, a - 1.4, b + 0.5, half + 0.18, z1 - 0.1, z1 + 0.05, half * 0.8, 0.8, tol=0.6)
    t.rect(a - 1.4, -half - 0.3, b + 0.5, half + 0.3, floor)
    if decks > 2:
        a2, b2 = upper[0] * L, upper[1] * L
        lo2, hi2 = z1 + 0.65, z2 - 0.35
        glass(a2 + 0.8, b2 - 1.4, lo2, hi2)
        f.windows(-half + 0.9, half - 0.9, lo2, hi2, count=5, gap=0.12)
        r.windows(-half + 1.0, half - 1.0, lo2, hi2, count=3, gap=0.3)
        house(c, a2, b2, half - 0.55, z1, z2 - 0.08, half * 0.6, 0.5, lean=0.5, tol=0.35)
        house(c, a2 - 3.2, b2 + 0.4, half - 0.2, z2 - 0.1, z2 + 0.04, half * 0.7, 0.5, tol=0.45)
        railing(
            c,
            [(a - 1.0, half * 0.8), (a - 0.4, half + 0.05), (b - half, half + 0.05), (b, half * 0.62)],
            z1 + 0.04,
            1.0,
            rail,
            every=3.4,
        )
        benches(c, np.arange(a, a2 - 0.8, 1.5), half * 0.7, z1 + 0.04)
    w = min(half - 0.9, 2.3)
    B0 = bridge * L
    back = B0 - 0.085 * L - 1.5
    s.windows(back + 0.4, B0 - 0.55, z2 + 1.05, z2 + 2.0, count=3, gap=0.1, r=0.06)
    f.windows(-w + 0.25, w - 0.25, z2 + 1.05, z2 + 2.0, count=4, gap=0.08, r=0.06)
    house(c, back, B0, w, z2, top - 0.1, 0.7, 0.2, lean=0.45, tol=0.3)
    house(c, back - 0.3, B0 + 0.15, w + 0.2, top - 0.12, top, 0.8, 0.2, tol=0.4)
    t.rect(back - 0.3, -w - 0.2, B0 + 0.2, w + 0.2, roof, r=0.4)
    a3, b3 = sun[0] * L, min(sun[1] * L, back - 0.6)
    if open_:
        y = half - (0.9 if decks > 2 else 0.35)
        house(c, a3 + 1.5, b3, y, z2 + 2.05, z2 + 2.17, 0.3, 0.3, tol=0.4)
        t.rect(a3 + 1.5, -y, b3, y, roof)
        posts(c, np.linspace(a3 + 1.8, b3 - 0.3, 5), y - 0.12, z2, z2 + 2.1)
        benches(c, np.arange(a3 + 2.2, b3 - 1, 1.9), y - 0.8, z2)
        for q in np.arange(a3 + 3.5, b3, 2.4):
            t.rect(q - 0.02, -y, q + 0.02, y, '#00000024')
    y = half - (0.35 if decks > 2 else -0.05)
    railing(c, [(a3, y), (back, y)], z2 + 0.03, 1.0, rail, every=3.2)
    if line:
        s.band(z1 - 0.1, z1 + 0.05, line)
        f.band(z1 - 0.1, z1 + 0.05, line)
        s.band(z2 - 0.1, z2 + 0.04, line)
    railing(c, [(b + 0.6, half * 0.9), (L * 0.90, half * 0.62), (L - 0.4, 0.3)], deck + 0.35, 0.85, rail, every=3)
    stem(f, hull_, hi, stripes, light=deck)
    mast(c, back + 0.8, top, 2.4)
    if stern_flag:
        flag(c, deck + 0.3)
    return c


def paddler(
    v,
    name,
    L,
    B,
    beam,
    *,
    funnel_,
    top_='#26282a',
    high=8.4,
    thick=0.95,
    sun='#e9e6dc',
    wheel=0.52,
    hull_=WHITE,
    trim='#c9a45c',
    stripes=(),
    px=None,
    white=0.0,
    saloon=0.0,
):
    """A paddle steamer: long and low, its paddle boxes amidships, a deck over the after part under an awning, the bridge before a tall funnel. `beam`: over the boxes."""
    c = v.car(name, L, beam, 7.4, 0.0, px)
    s, f, r, t = c.side, c.front, c.rear, c.roof
    h = B / 2
    X = wheel * L
    D = 1.75
    U = D + 2.4
    for q in (s, f, r):
        q.fill(WHITE)
        q.band(-1, D, hull_)
        q.band(-1, 0.28, '#8e2a22')
    bands(c, *stripes, (D - 0.10, D, trim))
    t.fill(DECK)
    s.windows(L * 0.10, X - 6.2, D + 0.75, U - 0.45, wide=1.0, gap=0.42, r=0.06)
    s.windows(X + 6.0, L * 0.72, D + 0.75, U - 0.45, wide=1.0, gap=0.42, r=0.06)
    for x in np.arange(L * 0.74, L * 0.9, 2.2):
        s.circle(x, 1.05, 0.16, '#1d2328')
    f.windows(-h + 1.1, h - 1.1, D + 0.75, U - 0.45, count=6, gap=0.3)
    hull(c, h, D, 0.34 * L, 0.22 * L, sheer=0.9, rise=0.5, rake=0.07, transom=0.30, flare=0.8)
    house(c, L * 0.07, L * 0.735, h - 0.5, D - 0.05, U - 0.06, h * 0.7, h * 0.8, tol=0.35)
    # the platforms beside the wheels, and the boxes over them with their fans
    w = beam / 2
    q = [(X - 9.5, h * 0.96), (X - 5.0, w * 0.97), (X + 5.0, w * 0.97), (X + 10.5, h * 0.96)]
    skin(c, [(x, y, D - 0.32, D) for x, y in q], [(w, D - 0.32), (w, D), (0, D)], radius=0, n=1, far=0, lods=(0,))
    s.rect(X - 4.6, D, X + 4.6, U - 0.05, WHITE)
    s.windows(X - 5.6, X - 3.7, D + 0.75, U - 0.5, count=1)
    s.windows(X + 3.7, X + 5.6, D + 0.75, U - 0.5, count=1)
    R = 3.35
    for k in range(9):
        a = np.pi * (k + 0.5) / 9
        s.poly(
            [
                (X + 1.3 * np.cos(a - 0.10), D + 0.2 + 1.3 * np.sin(a - 0.10) * 0.72),
                (X + 2.7 * np.cos(a - 0.10), D + 0.2 + 2.7 * np.sin(a - 0.10) * 0.72),
                (X + 2.7 * np.cos(a + 0.10), D + 0.2 + 2.7 * np.sin(a + 0.10) * 0.72),
                (X + 1.3 * np.cos(a + 0.10), D + 0.2 + 1.3 * np.sin(a + 0.10) * 0.72),
            ],
            '#39454c',
        )
    s.line([(X + 3.0 * np.cos(a), D + 0.15 + 3.0 * np.sin(a) * 0.72) for a in np.linspace(0, np.pi, 24)], 0.12, trim)
    for l, n in ((0, 12), (1, 5)):
        prism(
            c,
            [
                (X + R, 0.7),
                *[(X + R * np.cos(a), D + R * np.sin(a) * 0.74) for a in np.linspace(0, np.pi, n)],
                (X - R, 0.7),
            ],
            h - 0.4,
            w,
            lods=(l,),
        )
    for k in (-1, 1):
        P, F = S.box(
            X - 5.4, X + 5.4, min(k * (h - 0.6), k * (w - 0.5)), max(k * (h - 0.6), k * (w - 0.5)), D, U - 0.05, 0
        )
        c.painted(P, F)
    # the upper deck, its awning, the bridge
    skin(
        c,
        [
            (L * 0.045, h * 0.45, U - 0.1, U + 0.04),
            (L * 0.08, h * 0.85, U - 0.1, U + 0.04),
            (L * 0.16, h, U - 0.1, U + 0.04),
            (X - 7, h, U - 0.1, U + 0.04),
            (X - 5.2, w - 0.35, U - 0.1, U + 0.04),
            (X + 5.2, w - 0.35, U - 0.1, U + 0.04),
            (X + 7, h, U - 0.1, U + 0.04),
            (L * 0.70, h * 0.9, U - 0.1, U + 0.04),
            (L * 0.745, h * 0.45, U - 0.1, U + 0.04),
        ],
        [(h, U - 0.1), (h, U + 0.04), (0, U + 0.04)],
        radius=0,
        n=1,
        far=0,
        tol=0.6,
    )
    a, b = L * 0.075, X - 4.2
    t.rect(a, -h, b, h, sun)
    [t.rect(q - 0.03, -h, q + 0.03, h, '#00000020') for q in np.arange(a + 2.5, b, 2.5)]
    if saloon:
        s.windows(b - saloon * L, b - 0.6, U + 0.8, U + 1.9, wide=1.1, gap=0.3, r=0.06)
        house(c, b - saloon * L - 0.6, b, h - 1.4, U, U + 2.4, 0.4, 0.4, tol=0.4)
    house(c, a, b, h - 0.25, U + 2.35, U + 2.45, h * 0.5, h * 0.8, tol=0.5)
    posts(c, np.linspace(a + 3, b - 0.4, 6), h - 0.4, U, U + 2.36)
    benches(c, np.arange(a + 4, b - (saloon * L + 2 if saloon else 2), 2.2), h - 1.6, U)
    bx = X + 3.4
    s.windows(bx + 0.3, bx + 2.7, U + 1.65, U + 2.6, count=2, gap=0.12)
    f.windows(-1.5, 1.5, U + 1.65, U + 2.6, count=4, gap=0.1)
    house(c, bx, bx + 3.0, 1.75, U, U + 2.95, 0.9, 0.2, tol=0.3)
    house(c, bx - 0.3, bx + 3.3, 2.0, U + 2.9, U + 3.02, 1.0, 0.2, tol=1.2)
    t.rect(bx - 0.3, -2, bx + 3.3, 2, WHITE, r=0.3)
    s.rect(bx + 1.2, U + 0.2, bx + 1.7, U + 1.3, '#dfe3e4')
    P, F = S.box(bx + 0.9, bx + 1.9, -h - 0.5, h + 0.5, U + 1.25, U + 1.38)
    c.add(P, F, WHITE, lods=(0,))
    funnel(c, X - 0.9, U, U + high, thick, funnel_, top_, rake=0.09, band=high * white if white else 1.6)
    railing(
        c,
        [
            (L * 0.055, h * 0.5),
            (L * 0.16, h - 0.1),
            (X - 7, h - 0.1),
            (X - 5.2, w - 0.45),
            (X + 5.2, w - 0.45),
            (X + 7, h - 0.1),
            (L * 0.70, h * 0.85),
            (L * 0.74, h * 0.42),
        ],
        U + 0.04,
        1.0,
        every=4.5,
    )
    railing(c, [(L * 0.76, h * 0.9), (L * 0.88, h * 0.55), (L - 0.6, 0.3)], D + 0.3, 0.9, every=3)
    mast(c, L * 0.80, D, 12.5, 0.12, 0.05)
    mast(c, L * 0.27, U, 9.5, 0.10, 0.05)
    stem(f, hull_, U - 0.45, ((D - 0.10, D, trim),))
    f.rect(-0.5, 0, 0.5, 0.28, '#8e2a22')
    flag(c, D + 0.6)
    return c


def carferry(v, name, L, B, colour, *, trap=True, px=None, light=WHITE, houses=(0.27, 0.73)):
    """A car ferry for both ways: an open deck from ramp to ramp, over its middle walls that lean like an A, with the saloon across their top and the bridge on it."""
    c = v.car(name, L, B, 10.4, 0.0, px)
    s, t = c.side, c.roof
    h = B / 2
    D = 1.6
    a, b = houses[0] * L, houses[1] * L
    q = 4.4
    for e in (s, c.front, c.rear):
        e.fill(light)
        e.band(-1, 0.55, '#24292c')
    # the coloured line: along the bulwark, up the slope, across the wall
    s.line(
        [(-1, 1.25), (a - 1.2, 1.25), (a + 1.0, 3.35), (b - 1.0, 3.35), (b + 1.2, 1.25), (L + 1, 1.25)], 0.55, colour
    )
    for x in np.arange(1.5, a - 3, 2.8):
        [s.rect(e, 1.0, e + 1.1, 1.5, light) for e in (x, L - x - 1.1)]
    s.windows(a + 3.4, b - 3.4, 1.95, 2.95, wide=1.6, gap=0.5, r=0.06)
    s.windows(a + 3.6, b - 3.6, 3.95, 4.9, wide=1.7, gap=0.45, r=0.06)
    s.windows(a + 5.2, b - 5.2, 6.45, 7.5, wide=1.7, gap=0.14, r=0.06)
    s.windows(L / 2 - 2.3, L / 2 + 2.3, 9.0, 9.95, count=4, gap=0.1)
    for e in (c.front, c.rear):
        e.rect(-h + 1.9, D, h - 1.9, 5.3, '#4c5256')
        e.windows(-h + 1.4, h - 1.4, 6.45, 7.5, count=8, gap=0.14)
        e.windows(-1.8, 1.8, 9.0, 9.95, count=4, gap=0.1)
        e.band(1.0, 1.5, colour)
    t.fill('#7d8387')
    [t.rect(-1, y - 0.06, L + 1, y + 0.06, '#e8eaea') for y in (-h * 0.36, 0, h * 0.36)]
    x0, x1 = a + q, b - q
    t.rect(x0 - 1.4, -h, x1 + 1.4, h, '#c9c5ba', r=0.4)
    t.rect(L / 2 - 3.6, -2.6, L / 2 + 3.6, 2.6, light, r=0.4)
    [
        t.rect(e, k * h * 0.45 - 1.6, e + 0.5, k * h * 0.45 + 1.6, WOOD)
        for e in np.arange(x0, x1, 1.7)
        if abs(e - L / 2) > 4
        for k in (-1, 1)
    ]
    skin(
        c,
        [
            (0, h * 0.62, 1.05, D),
            (1.0, h * 0.74, 0.55, D),
            (5.5, h * 0.94, 0, D),
            (10, h, 0, D),
            (L - 10, h, 0, D),
            (L - 5.5, h * 0.94, 0, D),
            (L - 1.0, h * 0.74, 0.55, D),
            (L, h * 0.62, 1.05, D),
        ],
        [(h * 0.92, 0), (h, 0.9), (h, D), (0, D)],
        radius=0,
        n=1,
        main=True,
    )
    for k in (-1, 1):
        for g, e in (((5.5, h * 0.93), (a + 1, h * 0.99)), ((L - a - 1, h * 0.99), (L - 5.5, h * 0.93))):
            P, F = S.bar((g[0], k * g[1], D + 0.45), (e[0], k * e[1], D + 0.45), 0.12, 0.9)
            c.add(P, F, light, lods=(0, 1))
    prism(c, [(a, D - 0.05), (b, D - 0.05), (x1 + 0.6, 6.1), (x0 - 0.6, 6.1)], h - 1.75, h - 0.02, roof_from=0.85)
    house(c, x0 - 1.2, x1 + 1.2, h, 5.25, 5.75, 0.6, 0.6, tol=0.3)
    house(c, x0 + 0.4, x1 - 0.4, h - 1.0, 5.7, 7.95, 0.7, 0.7, tol=0.3)
    house(c, x0 - 0.8, x1 + 0.8, h - 0.4, 7.9, 8.08, 0.8, 0.8, tol=0.4)
    house(c, L / 2 - 2.9, L / 2 + 2.9, 2.15, 8.0, 10.25, 0.7, 0.7, tol=0.3)
    house(c, L / 2 - 3.5, L / 2 + 3.5, 2.6, 10.22, 10.4, 0.8, 0.8, tol=0.4)
    mast(c, L / 2, 10.4, 2.6)
    railing(c, [(x0 - 0.5, h - 0.55), (x1 + 0.5, h - 0.55)], 8.08, 0.95, every=3)
    [flag(c, 8.1, x) for x in (x0 + 0.4,)]
    return c


# -- Zürich
@vehicle('others-faehre', px=16)
def faehre(v):
    carferry(v, 'blue', 58, 13.4, '#1c62b5')
    carferry(v, 'yellow', 58, 13.4, '#efbe22')


@vehicle('others-faehre2', px=17)
def faehre2(v):
    carferry(v, 'green', 58, 13.4, '#1f9a57')
    carferry(v, 'red', 55, 13.0, '#cf2f2a', light='#e3e5e4')


@vehicle('others-zsg', px=19)
def zsg(v):
    """White, an orange line along each deck; the smaller ones and the large."""
    O = '#e2952c'
    motorship(v, 'small', 34, 7.2, line=O, decks=2, stripes=((1.36, 1.5, O),), rail='#e6b468')
    motorship(v, 'large', 52, 10.4, line=O, decks=3, stripes=((1.36, 1.5, O),), rail='#e6b468')


def low(
    v,
    name,
    L,
    B,
    hull_,
    wall,
    roof,
    *,
    line=None,
    top=2.55,
    deck=0.85,
    px=None,
    posts_=BLACK,
    bow=0.2,
    open_stern=0.16,
    canopy=None,
    floor='#8b7a66',
    ahead=0.80,
    keel=None,
):
    """A low boat, all windows, that has to go under bridges."""
    c = v.car(name, L, B, top, 0.0, px)
    s, f, r, t = c.side, c.front, c.rear, c.roof
    h = B / 2
    a, b = open_stern * L, ahead * L
    for q in (s, f, r):
        q.fill(wall)
        q.band(-1, deck, hull_)
        q.band(deck + 0.35, top - 0.2, posts_)
    if keel:
        bands(c, (-1, 0.18, keel))
    if line:
        bands(c, (deck - 0.14, deck + 0.02, line))
    s.windows(a + 0.1, b - 0.9, deck + 0.42, top - 0.27, wide=1.45, gap=0.08, r=0.06, frame=0)
    s.window(b - 0.82, deck + 0.42, b - 0.1, top - 0.27, r=0.06, frame=0)
    for q in (f, r):
        q.windows(-h + 0.35, h - 0.35, deck + 0.42, top - 0.27, count=3, gap=0.08, r=0.06, frame=0)
    t.fill(floor)
    t.rect(a - 0.6, -h, b + 0.4, h, roof)
    s.band(top - 0.18, top + 1, roof)
    [q.band(top - 0.18, top + 1, roof) for q in (f, r)]
    c.doors = [round(a + 0.8, 2)]
    hull(c, h - 0.05, deck, bow * L, 0.14 * L, sheer=0.35, rise=0.12, transom=0.62)
    house(c, a, b, h - 0.28, deck - 0.05, top - 0.1, 0.5, 0.2, lean=0.7, tol=0.2)
    house(c, a - 0.6, b - 0.35, h - 0.12, top - 0.14, top, 0.5, 0.3, tol=0.25)
    railing(
        c, [(0.3, h * 0.6), (a * 0.7, h * 0.88), (a, h * 0.92)], deck + 0.05, 0.8, canopy or STEEL, every=1.5, wide=0.04
    )
    stem(f, hull_, deck + 0.4, ((deck - 0.14, deck + 0.02, line),) if line else ())
    flag(c, deck + 0.1, 0.25)
    return c


@vehicle('others-limmat', px=44)
def limmat(v):
    low(
        v,
        'boat',
        20.5,
        4.0,
        WHITE,
        WHITE,
        '#dfe4e7',
        line='#1c5fa8',
        top=2.3,
        deck=0.7,
        bow=0.16,
        open_stern=0.08,
        ahead=0.88,
        keel='#1c5fa8',
    )


# -- Geneva
@vehicle('others-mouette', px=60)
def mouette(v):
    low(
        v,
        'boat',
        14.4,
        3.9,
        '#f3b61b',
        '#f3b61b',
        '#d2282c',
        line='#d2282c',
        top=2.55,
        deck=1.0,
        bow=0.3,
        open_stern=0.2,
        ahead=0.80,
        canopy='#d2282c',
        keel='#7d3a1e',
    )


YELLOW = '#e9a13b'


@vehicle('others-cgn', px=15)
def cgn(v):
    paddler(v, 'steamer', 65, 8.6, 15.2, funnel_=YELLOW, high=8.6, thick=1.0, saloon=0.0)


@vehicle('others-navibus', px=26)
def navibus(v):
    motorship(
        v,
        'boat',
        32,
        7.0,
        decks=2,
        hull_='#1d3a78',
        stripes=((1.3, 1.5, WHITE),),
        saloon=(0.12, 0.80),
        bridge=0.70,
        bow=0.26,
        tall=2.25,
        keel='#16294f',
    )


@vehicle('others-naviexpress', px=16)
def naviexpress(v):
    motorship(
        v,
        'ship',
        60,
        11.2,
        decks=3,
        hull_='#1b3768',
        stripes=((1.85, 2.05, WHITE),),
        saloon=(0.07, 0.84),
        upper=(0.20, 0.74),
        bridge=0.70,
        bow=0.24,
        deck=2.1,
        tall=2.5,
        band=BLACK,
        keel='#142a4f',
        panes=2.0,
        open_=False,
    )


# -- Lucerne, Bern, Lake Constance, Lugano
@vehicle('others-sgv', px=17)
def sgv(v):
    """Lake Lucerne: white with a blue line; the paddle steamers with a black funnel on a white foot."""
    B = '#2466a8'
    motorship(v, 'motor', 48, 9.2, decks=3, line=B, stripes=((1.36, 1.5, B),), bridge=0.68)


@vehicle('others-sgv-steamer', px=15.5)
def sgv_steamer(v):
    paddler(v, 'steamer', 62, 7.8, 14.2, funnel_=WHITE, white=0.66, high=8.2, thick=0.95, sun='#e8dcc0', trim='#2466a8')


@vehicle('others-bls', px=18)
def bls(v):
    motorship(
        v,
        'ship',
        50,
        9.6,
        decks=3,
        stripes=((1.36, 1.5, '#7fa394'),),
        line='#dfe5e2',
        bridge=0.70,
        keel='#8e2a22',
        wall='#f3f4f1',
    )


@vehicle('others-bls-steamer', px=15.5)
def bls_steamer(v):
    paddler(v, 'steamer', 61, 7.4, 13.0, funnel_='#26282a', high=7.6, trim='#c9a45c', sun='#dfe3df', hull_='#eef2ec')


@vehicle('others-bodensee', px=17)
def bodensee(v):
    motorship(
        v,
        'ship',
        57,
        10.8,
        decks=3,
        stripes=((1.36, 1.5, '#a13a33'),),
        line='#a13a33',
        bridge=0.71,
        keel='#2b3033',
        saloon=(0.10, 0.80),
        upper=(0.17, 0.75),
    )


@vehicle('others-bodensee-ferry', px=15)
def romanshorn(v):
    carferry(v, 'ship', 60, 13.4, '#2f6fae', houses=(0.20, 0.80), light='#f3f4f4')


@vehicle('others-lugano', px=26)
def lugano(v):
    R = '#c22a2c'
    motorship(
        v,
        'ship',
        32,
        6.8,
        decks=2,
        stripes=((1.3, 1.46, R),),
        line=R,
        bridge=0.76,
        saloon=(0.10, 0.68),
        sun=(0.10, 0.55),
        keel='#7a1f1f',
    )


@vehicle('others-lake', px=28)
def lake(v):
    B = '#2a6fb0'
    motorship(v, 'ship', 28, 6.2, decks=2, stripes=((1.3, 1.46, B),), line=B, bridge=0.70, bow=0.32)
