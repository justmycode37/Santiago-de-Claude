"""Rhätische Bahn: Capricorn, Allegra (three and four cars), Ge 4/4 III and II, coaches, Alvra trains, Bernina Express."""

from kit import vehicle, Nose
from .alpine_parts import *

RED, SILVER, STRIPE, LIGHT, YELLOW = '#d8141c', '#b3b8bc', '#e3e5e6', '#ccd0d3', '#f4b912'

# -- Capricorn, ABe 4/16 3111–3172: 76.4 m, four cars
CZ0, CH = 0.34, 3.66
#: Upright walls, then a sloping shoulder up to a narrow flat roof.
CAPRICORN = [
    (1.10, CZ0),
    (1.28, 0.44, 0.08),
    (1.335, 0.95, 0.2),
    (1.335, 2.92, 0.12),
    (1.25, 3.06, 0.12),
    (0.86, 3.56, 0.1),
    (0, CH),
]


def stadler(c, stripe=0.86):
    """The livery of all RhB trains of Stadler's: red, one light line low down, silver from the shoulder up."""
    s = c.side
    s.fill(RED)
    s.band(0, 0.47, DARK)
    s.band(stripe, stripe + 0.1, STRIPE)
    s.band(3.0, 9, SILVER)
    c.roof.fill('#a9aeb2')


def rows(c, *spans, z=(1.68, 2.66), first=()):
    for i, (a, b, n) in enumerate(spans):
        c.side.rect(a - 0.05, z[0] - 0.05, b + 0.05, z[1] + 0.05, BLACK, r=0.1)
        c.side.windows(a, b, *z, count=n, gap=0.07, frame=0, r=0.06)
        if i in first:
            c.side.rect(a - 0.05, z[1] + 0.1, b + 0.05, z[1] + 0.2, YELLOW)


def cab(c):
    """Capricorn's cab, which the driving trailers of the Alvra trains have, too."""
    s, L = c.side, c.length
    # The cab: red over its shoulder, a narrow door, and the side window with its slanting front edge.
    s.poly([(L - 2.5, 2.9), (L + 1, 2.9), (L + 1, 4), (L - 2.0, 4)], RED)
    c.roof.rect(L - 2.2, -2, L + 1, 2, RED)
    s.window(L - 3.2, 1.45, L - 2.88, 2.66, r=0.06)
    s.poly(
        [
            (L - 2.51, 1.43, 0.1),
            (L - 1.02, 1.24, 0.1),
            (L - 0.67, 1.6, 0.1),
            (L - 1.27, 2.79, 0.1),
            (L - 2.51, 2.79, 0.1),
        ],
        BLACK,
    )
    s.poly(
        [
            (L - 2.45, 1.5, 0.08),
            (L - 1.05, 1.32, 0.08),
            (L - 0.74, 1.62, 0.08),
            (L - 1.32, 2.72, 0.08),
            (L - 2.45, 2.72, 0.08),
        ],
        '#1d2328',
        glass=1,
    )
    f = c.front
    f.fill(RED)
    f.band(0, 0.5, DARK)
    f.band(0.86, 0.96, STRIPE)
    f.poly(
        [
            (0, 1.2, 0.1),
            (0.62, 1.34, 0.1),
            (1.02, 1.36, 0.08),
            (1.02, 1.66, 0.1),
            (1.08, 2.5, 0.2),
            (0.74, 3.5, 0.18),
            (-0.74, 3.5, 0.18),
            (-1.08, 2.5, 0.2),
            (-1.02, 1.66, 0.1),
            (-1.02, 1.36, 0.08),
            (-0.62, 1.34, 0.1),
        ],
        BLACK,
    )
    f.poly(
        [
            (-0.92, 1.66, 0.1),
            (0.92, 1.66, 0.1),
            (0.98, 2.45, 0.1),
            (0.84, 2.88, 0.1),
            (-0.84, 2.88, 0.1),
            (-0.98, 2.45, 0.1),
        ],
        '#1d2328',
        glass=1,
    )
    f.rect(-0.4, 3.08, 0.4, 3.24, '#f2a63a', r=0.02)
    c.body(
        CAPRICORN,
        nose=Nose(
            top=[(0, 1.2), (0.1, 1.5), (0.78, 2.85), (1.12, 3.4), (1.6, CH)],
            low=[(0, 0.5), (0.45, CZ0)],
            wide=[(0, 0.74), (0.12, 0.79), (0.75, 0.95), (1.4, 1)],
        ),
        roof_from=0.8,
        front_from=0.5,
        n=3,
    )
    c.lamps([(0.80, 1.46)], bar=(0.32, 0.11))
    c.coupler(0.72, out=0.4)
    c.under(L - 1.5, L - 0.2, wide=2.0, z=0.14)


def capricorn_mid(v, name, door):
    c = v.car(name, 17.75, 2.67, CH, CZ0)
    stadler(c)
    hoops(c, RED, 0.28)
    rows(c, (1.1, door - 1.1, 3), (door + 1.1, 16.6, 4))
    doors(c, (door,), 0.42, 2.62, 1.35, LIGHT, pane=(0.75, 0.2), side=0.2)
    c.body(CAPRICORN)
    bogies(c, 2.46, 15.29)
    c.under(4.2, 13.6, z=0.3)
    hatches(c, [(3.2, 5.6), (8.0, 10.4), (12.6, 15.0)])
    c.gear(8.1, 10.3, 1.2, 0.1, z=CH - 0.03)


def capricorn_end(v, name, motor):
    c = v.car(name, 18.75, 2.67, CH, CZ0)
    L = c.length
    stadler(c)
    s = c.side
    hoops(c, RED, 0.28, ends=(True, False))
    d = 8.5 if motor else 7.7
    rows(c, (1.1, d - 1.1, 3), (d + 1.1, 14.7, 3), first=() if motor else (0, 1))
    doors(c, (d,), 0.42, 2.62, 1.35, LIGHT, pane=(0.75, 0.2), side=0.2)
    cab(c)
    bogies(c, 2.7, 15.5, base=2.0, wheel=0.8)
    c.under(4.4, 13.7, z=0.3)
    if motor:
        c.gear(1.6, 6.4, 1.5, 0.12, z=CH - 0.03)
        c.gear(7.4, 11.4, 1.5, 0.12, z=CH - 0.03)
        c.pantograph(13.2, z=CH + 0.12, reach=WIRE)
    else:
        hatches(c, [(2.6, 5.0), (7.0, 9.4), (11.6, 14.0)])


@vehicle('rhb-capricorn', px=39)
def capricorn(v):
    capricorn_end(v, 'end', False)
    capricorn_end(v, 'motor', True)
    capricorn_mid(v, 'mid1', 8.2)
    capricorn_mid(v, 'mid2', 9.6)


# -- Alvra: six coaches of 17.8 m and a driving trailer, with a Ge 4/4 III (Chur–St. Moritz)
def alvra_coach(v, name, first=False, small=True, end=False):
    c = v.car(name, 17.4, 2.67, CH, CZ0)
    stadler(c, 0.98)
    hoops(c, RED, 0.28)
    s = c.side
    if small:
        s.window(1.3, 1.75, 2.4, 2.7, r=0.1)
    rows(
        c,
        (3.6 if small else 1.1, 10.4, 5 if small else 6),
        (13.5, 16.4, 2),
        z=(1.62, 2.7),
        first=(0, 1) if first else (),
    )
    doors(c, (12.0,), 0.42, 2.62, 1.35, LIGHT, pane=(0.75, 0.2), side=0.2)
    if end:
        gangway(c, RED)
    c.body(CAPRICORN)
    bogies(c, 2.3, 15.1)
    c.under(4.2, 13.2, z=0.32)
    hatches(c, [(2.2, 4.4), (12.2, 14.4)])
    c.gear(6.6, 9.4, 1.2, 0.1, z=CH - 0.03)


@vehicle('rhb-alvra', px=39)
def alvra(v):
    alvra_coach(v, 'a', True, False, True)
    alvra_coach(v, 'b')
    alvra_coach(v, 'c', small=False)
    c = v.car('at', 18.3, 2.67, CH, CZ0)
    stadler(c, 0.98)
    hoops(c, RED, 0.28, ends=(True, False))
    gangway(c, RED)
    s = c.side
    s.rect(0.7, 1.3, 1.6, 2.9, '#c01119', r=0.12)
    rows(c, (2.0, 9.0, 3), (9.4, 10.3, 1), (12.9, 14.9, 2), z=(1.62, 2.7), first=(0, 1, 2))
    doors(c, (11.6,), 0.42, 2.62, 1.35, LIGHT, pane=(0.75, 0.2), side=0.2)
    cab(c)
    bogies(c, 2.5, 15.2)
    c.under(4.4, 13.3, z=0.32)
    hatches(c, [(11.4, 14.0)])


# -- Allegra, ABe 8/12 3501–3515 (49.5 m, also over the Bernina, with coaches) and ABe 4/16 3101–3105 (74.8 m)
AH = 3.68
ALLEGRA = [
    (1.10, CZ0, 0),
    (1.27, 0.44, 0),
    (1.325, 0.95, 0.2),
    (1.325, 2.95, 0.12),
    (1.24, 3.1, 0.12),
    (0.84, 3.58, 0.1),
    (0, AH),
]
ROOF = '#969ca1'


def allegra_end(v, name, length, first, up):
    c = v.car(name, length, 2.65, AH, CZ0)
    L = length
    stadler(c)
    s = c.side
    s.band(3.04, 9, SILVER)
    hoops(c, RED, 0.25, ends=(True, False))
    k = L - 16.0
    d = 5.9 + k * 0.5
    rows(
        c,
        (0.9, d - 0.95, 2 if k < 1 else 3),
        (d + 0.95, L - 4.25, 2 if k < 1 else 3),
        z=(1.72, 2.72),
        first=(1,) if first else (),
    )
    doors(c, (d,), 0.42, 2.66, 0.95 if k < 1 else 1.35, LIGHT, leaves=1 if k < 1 else 2, pane=(1.0, 0.25), side=0.24)
    # The side window is a quarter of an arch before the red pillar; the silver roof comes down to the display.
    s.window(L - 3.62, 1.3, L - 3.05, 2.75, r=0.08)
    s.poly(
        bent(
            (L - 2.75, 1.32),
            (L - 0.62, 1.42),
            ((L - 0.62, 1.42), (L - 0.85, 2.1), (L - 1.4, 2.78), (L - 2.35, 2.82)),
            (L - 2.75, 2.82),
        ),
        BLACK,
    )
    s.poly(
        bent(
            (L - 2.68, 1.5),
            (L - 0.8, 1.52),
            ((L - 0.8, 1.52), (L - 1.0, 2.15), (L - 1.5, 2.7), (L - 2.35, 2.75)),
            (L - 2.68, 2.75),
        ),
        '#1d2328',
        glass=1,
    )
    c.roof.fill(ROOF)
    hoops(c, RED, 0.25, ends=(True, False))
    c.roof.rect(L - 2.4, -2, L + 1, 2, SILVER)
    f = c.front
    f.fill(RED)
    f.band(0, 0.5, '#565c61')
    f.band(0.86, 0.96, STRIPE)
    f.rect(-2, 3.0, 2, 4, SILVER)
    f.poly(
        [
            (-0.80, 1.55, 0.18),
            (0.80, 1.55, 0.18),
            (1.06, 2.95, 0.12),
            (0.92, 3.22, 0.12),
            (-0.92, 3.22, 0.12),
            (-1.06, 2.95, 0.12),
        ],
        BLACK,
    )
    f.poly([(-0.74, 1.66, 0.14), (0.74, 1.66, 0.14), (0.93, 2.78, 0.06), (-0.93, 2.78, 0.06)], '#1d2328', glass=1)
    f.rect(-0.55, 2.9, 0.55, 3.08, '#a9b83a', r=0.02)
    f.rect(-0.3, 3.32, 0.3, 3.52, '#4a5055', r=0.04)
    for q in (-1, 1):
        f.rect(q * 0.72 - 0.17, 1.14, q * 0.72 + 0.17, 1.36, BLACK, r=0.08)
    c.body(
        ALLEGRA,
        nose=Nose(
            top=[(0, 1.3), (0.12, 1.6), (0.72, 2.8), (1.05, 3.25), (1.7, AH)],
            low=[(0, 0.5), (0.4, CZ0)],
            wide=[(0, 0.70), (0.12, 0.79), (0.72, 0.94), (1.7, 1)],
        ),
        roof_from=0.82,
        front_from=0.5,
        n=3,
    )
    c.lamps([(0.72, 1.25)], r=0.075)
    c.lamps([(0, 3.42)], r=0.07)
    c.coupler(0.72, out=0.4, size=0.42)
    c.under(L - 1.4, L - 0.1, wide=2.3, z=0.12, colour='#565c61')
    bogies(c, 2.35, L - 3.05, base=2.0, wheel=0.8)
    c.under(4.2, L - 5.0, z=0.3)
    # Resistors and converters stand in the open on its roof.
    c.gear(1.2, 3.6, 1.45, 0.16, z=AH - 0.03, colour='#81878c')
    c.gear(4.0, 6.8, 1.45, 0.16, z=AH - 0.03, colour='#a4aaae')
    c.gear(7.2, 9.0 + k * 0.6, 1.45, 0.16, z=AH - 0.03, colour='#81878c')
    c.pantograph(L - 4.6, up=up, z=AH + 0.12, reach=WIRE)


def allegra_mid(v, name, length, door):
    c = v.car(name, length, 2.65, AH, CZ0)
    stadler(c)
    c.side.band(3.04, 9, SILVER)
    c.roof.fill(ROOF)
    hoops(c, RED, 0.25)
    rows(c, (0.9, door - 1.05, 2), (door + 1.05, length - 0.9, 4), z=(1.72, 2.72))
    doors(c, (door,), 0.42, 2.66, 1.35, LIGHT, pane=(0.75, 0.2), side=0.2)
    c.body(ALLEGRA)
    bogies(c, 2.3, length - 2.3)
    c.under(4.0, length - 4.0, z=0.3)
    c.gear(1.6, 5.4, 1.45, 0.14, z=AH - 0.03, colour='#a4aaae')
    c.gear(6.6, 11.2, 1.45, 0.14, z=AH - 0.03, colour='#81878c')


@vehicle('rhb-allegra', px=40)
def allegra(v):
    allegra_end(v, 'a', 16.0, True, True)
    allegra_end(v, 'b', 16.0, False, False)
    allegra_mid(v, 'mid', 15.1, 4.6)


@vehicle('rhb-allegra4', px=39)
def allegra4(v):
    allegra_end(v, 'a', 18.2, True, True)
    allegra_end(v, 'b', 18.2, False, False)
    allegra_mid(v, 'mid', 17.4, 7.0)


# -- Locomotives
def loco_front(f, fill, skirt, screens, mask=None, low=0.95):
    f.fill(fill)
    f.band(0, low, skirt)
    if mask:
        f.poly(mask, BLACK)
    for p in screens:
        f.poly(p, '#1d2328', glass=1)


@vehicle('rhb-ge43', px=44)
def ge43(v):
    """Ge 4/4 III 641–652: 16 m over its buffers; the windscreen leans back, the front below it leans in."""
    H, Z = 3.72, 0.5
    c = v.car('loco', 15.2, 2.80, H, Z)
    L = c.length
    s = c.side
    s.fill(RED)
    s.band(0, 0.95, '#5a6065')
    s.band(3.06, 9, SILVER)
    c.roof.fill('#a3a9ad')
    for a in (0, 1):
        X = (lambda x: x) if a else (lambda x: L - x)
        s.poly(
            [
                (X(L - 0.62), 1.95, 0.05),
                (X(L - 1.95), 1.95, 0.05),
                (X(L - 1.95), 2.85, 0.05),
                (X(L - 1.08), 2.85, 0.05),
            ],
            BLACK,
        )
        s.poly(
            [(X(L - 0.78), 2.0, 0.04), (X(L - 1.9), 2.0, 0.04), (X(L - 1.9), 2.8, 0.04), (X(L - 1.13), 2.8, 0.04)],
            '#1d2328',
            glass=1,
        )
        x = sorted((X(L - 2.45), X(L - 2.95)))
        s.window(x[0], 1.35, x[1], 2.78, r=0.1)
        c.roof.rect(*sorted((X(L - 1.5), X(L + 1)))[:1], -2, sorted((X(L - 1.5), X(L + 1)))[1], 2, SILVER)
    # A row of air intakes in both sloping edges of the roof.
    for i in range(8):
        s.rect(3.0 + i * 1.17, 3.14, 4.05 + i * 1.17, 3.44, '#3c4145', r=0.02)
    for f in (c.front, c.rear):
        loco_front(
            f,
            RED,
            BLACK,
            [[(-1.12, 1.98, 0.06), (1.12, 1.98, 0.06), (1.03, 2.95, 0.06), (-1.03, 2.95, 0.06)]],
            [(-1.18, 1.92, 0.08), (1.18, 1.92, 0.08), (1.08, 3.0, 0.08), (-1.08, 3.0, 0.08)],
            low=1.02,
        )
        f.rect(-0.2, 3.1, 0.2, 3.28, '#33383c', r=0.03)
    n = Nose(
        top=[(0, 1.78), (0.1, 1.95), (0.62, 3.05), (0.85, 3.36), (1.5, H)],
        low=[(0, 1.55), (0.1, 1.1), (0.62, Z)],
        wide=[(0, 0.93), (0.1, 0.95), (0.85, 1)],
        rings=5,
    )
    c.body(
        [(1.2, Z, 0), (1.38, 0.62, 0), (1.40, 1.0, 0), (1.40, 2.98, 0.1), (1.16, 3.48, 0), (0.9, 3.62, 0), (0, H)],
        nose=n,
        tail=n,
        n=2,
        roof_from=0.86,
        front_from=0.5,
    )
    for f in (True, False):
        c.lamps([(0.86, 0.86)], bar=(0.3, 0.16), front=f)
        c.lamps([(0, 3.19)], r=0.07, front=f)
        c.coupler(0.68, out=0.5, front=f, size=0.36)
    bogies(c, 3.5, L - 3.5, base=2.4, wheel=1.07)
    c.under(5.6, L - 5.6, z=0.3)
    c.under(0.4, 1.3, wide=2.3, z=0.14)
    c.under(L - 1.3, L - 0.4, wide=2.3, z=0.14)
    c.gear(4.6, 7.2, 1.2, 0.18, z=H - 0.04, colour='#8b9196')
    c.gear(8.0, 10.4, 1.2, 0.18, z=H - 0.04, colour='#8b9196')
    c.pantograph(3.2, ahead=True, z=H + 0.14, reach=WIRE)
    c.pantograph(L - 3.0, up=False, ahead=False, z=H + 0.14)


@vehicle('rhb-ge42', px=46)
def ge42(v):
    """Ge 4/4 II 611–633: 12.96 m, an upright front with two panes and glass round its corners."""
    H, Z = 3.62, 0.5
    c = v.car('loco', 12.1, 2.65, H, Z)
    L = c.length
    s = c.side
    s.fill(RED)
    s.band(0, 1.0, '#54595e')
    s.band(1.0, 1.07, STRIPE)
    s.band(3.0, 9, '#b9bdc0')
    c.roof.fill('#a3a9ad')
    for X in (lambda x: x, lambda x: L - x):
        a, b = sorted((X(0.22), X(0.72)))
        s.window(a, 1.95, b, 2.86, r=0.12)
        a, b = sorted((X(1.15), X(1.85)))
        s.window(a, 1.95, b, 2.8, r=0.05, frame=0.05, rim='#c5c9cc')
    for x in (4.2, 6.1, 8.0):
        s.window(x - 0.45, 2.2, x + 0.45, 2.75, r=0.06, frame=0.04, rim='#c5c9cc')
    for i in range(7):
        s.rect(2.4 + i * 1.06, 3.1, 3.36 + i * 1.06, 3.36, '#4a5054', r=0.02)
    for f in (c.front, c.rear):
        loco_front(f, RED, '#54595e', [], low=1.0)
        f.band(1.0, 1.07, STRIPE)
        f.rect(-2, 2.98, 2, 4, '#b9bdc0')
        [f.window(a, 1.92, b, 2.84, r=0.12, frame=0.04) for a, b in ((-0.98, -0.1), (0.1, 0.98))]
        [f.rect(q * 0.84 - 0.2, 1.26, q * 0.84 + 0.2, 1.46, '#2b2f33', r=0.04) for q in (-1, 1)]
    n = Nose(
        top=[(0, 2.6), (0.08, 2.95), (0.3, 3.3), (0.9, H)],
        low=[(0, 0.6), (0.2, Z)],
        wide=[(0, 0.80), (0.1, 0.92), (0.4, 1)],
        rings=6,
    )
    c.body(
        [(1.15, Z, 0), (1.325, 0.6, 0), (1.325, 2.94, 0.15), (1.16, 3.28, 0.15), (0.8, 3.52, 0), (0, H)],
        nose=n,
        tail=n,
        n=2,
        roof_from=0.8,
    )
    for f in (True, False):
        c.lamps([(0.84, 1.36)], bar=(0.3, 0.14), front=f)
        c.lamps([(0, 3.06)], r=0.1, front=f)
        c.coupler(0.72, out=0.4, front=f, size=0.3)
    bogies(c, 3.0, L - 3.0, base=2.3, wheel=1.07)
    c.under(0.4, 1.4, wide=2.3, z=0.15, colour='#54595e')
    c.under(L - 1.4, L - 0.4, wide=2.3, z=0.15, colour='#54595e')
    c.under(4.8, L - 4.8, z=0.3)
    c.gear(4.4, 7.7, 1.3, 0.2, z=H - 0.05, colour='#8b9196')
    c.pantograph(2.5, up=False, ahead=False, z=H + 0.14)
    c.pantograph(L - 2.6, ahead=False, z=H + 0.14, reach=WIRE)


# -- Coaches: Einheitswagen (18.4 m; 14.9 m for the Bernina), and what is panoramic
def coach(v, name, length, panes, first=False, pitch=1.62):
    H, Z = 3.48, 0.5
    c = v.car(name, length, 2.65, H, Z)
    L = length
    s = c.side
    s.fill(RED)
    s.band(0, 0.62, DARK)
    s.band(1.5, 1.57, STRIPE)
    s.band(3.02, 9, '#b0b5b9')
    c.roof.fill('#a8adb1')
    a = (L - panes * pitch) / 2
    for i in range(panes):
        s.window(a + i * pitch + 0.16, 1.78, a + (i + 1) * pitch - 0.16, 2.68, r=0.09, frame=0.05, rim='#c5c9cc')
    if first:
        s.rect(a, 2.82, L - a, 2.91, YELLOW)
    doors(c, (0.75, L - 0.75), 0.55, 2.75, 0.8, LIGHT, leaves=1, pane=(1.15, 0.25), side=0.17)
    gangway(c, RED, True, True)
    c.body([(1.2, Z), (1.325, 0.6, 0.06), (1.325, 2.88, 0.25), (1.12, 3.24, 0.25), (0.6, 3.44, 0.2), (0, H)], n=3)
    bogies(c, 2.5, L - 2.5, base=1.8)
    c.under(4.4, L - 4.4, z=0.42, wide=1.9)
    for x in range(int(L // 3)):
        c.gear(1.6 + x * 3.0, 2.0 + x * 3.0, 0.45, 0.1, z=H - 0.03, colour='#969ca0')


@vehicle('rhb-ew', px=40)
def ew(v):
    coach(v, 'a', 17.7, 9, True, 1.72)
    coach(v, 'b', 17.7, 10, pitch=1.55)
    coach(v, 'short', 14.2, 7, pitch=1.68)


@vehicle('rhb-bex', px=42)
def bex(v):
    """The Bernina Express's panoramic coaches: 16.45 m, glass up into the round of the roof."""
    for name, first in (('a', True), ('b', False)):
        H, Z = 3.52, 0.42
        c = v.car(name, 15.7, 2.65, H, Z)
        L = c.length
        s = c.side
        s.fill(RED)
        s.band(1.34, 1.45, STRIPE)
        s.band(3.12, 9, SILVER)
        c.roof.fill('#b9bec1')
        n, a, p = (6, 3.4, 1.62) if first else (7, 1.9, 1.66)
        for i in range(n):
            s.window(a + i * p + 0.07, 1.6, a + (i + 1) * p - 0.07, 3.3, r=0.16, frame=0.04)
        s.rect(a, 3.36, a + n * p, 3.44, YELLOW) if first else None
        for x in (1.0,) if first else ():
            s.window(x + 0.5, 1.8, x + 1.3, 2.75, r=0.1)
        s.window(L - 1.75, 1.8, L - 1.3, 2.75, r=0.1)
        hoops(c, RED, 0.12, z=3.1)
        doors(c, (0.72,) if not first else (L - 0.72,), 0.5, 2.85, 0.86, LIGHT, leaves=1, pane=(1.2, 0.3), side=0.18)
        gangway(c, RED, True, True)
        c.body(
            [(1.18, Z), (1.325, 0.55, 0.06), (1.325, 2.72, 0.4), (1.12, 3.28, 0.35), (0.7, 3.48, 0.2), (0, H)],
            roof_from=0.86,
            n=5,
        )
        bogies(c, 2.4, L - 2.4, base=1.8, wheel=0.69)
        c.under(4.4, L - 4.4, z=0.3, colour='#a5121a', wide=2.5)
        c.gear(L / 2 - 2.2, L / 2 + 2.2, 1.3, 0.17, z=H - 0.03, colour='#a59f8f')
        hatches(c, [(0.9, 2.1), (L - 2.1, L - 0.9)], wide=1.1, light=SILVER)
