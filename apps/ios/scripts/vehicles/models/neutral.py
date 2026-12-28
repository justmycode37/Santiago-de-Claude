"""Vehicles of nobody: whites and light greys, for operators that are not known. One file for each kind, so that the app only opens what it shows."""

from kit import vehicle, Nose, shade, shape as S
from ._bus import Look, bus
from .others_parts import skin, house, hull, railing, edge, rounded_ends, hanger, compartments, tube, stem

WHITE, LIGHT, MID, DARK, BLACK, ROOF = '#f1f2f2', '#d7dadc', '#aeb4b8', '#5b6267', '#191c1f', '#c4c8ca'
INNER = '#e3e6e7'  # doors: a little darker than the wall


def walls(c, low=1.0, high=None, line=True):
    """White, light grey below, a fine line between them."""
    s = c.side
    H = c.height
    s.fill(WHITE)
    s.band(c.z0 - 0.1, low, LIGHT)
    if line:
        s.band(low, low + 0.06, MID)
    s.fade(high or H - 0.7, H, WHITE, ROOF)
    c.roof.fill(ROOF)
    for x in range(3, int(c.length), 3):
        c.roof.rect(x - 0.012, -1.1, x + 0.012, 1.1, '#00000020')


# -- trains
FW, FH, FZ = 2.88, 4.15, 0.38
FLAT = [
    (1.22, FZ),
    (1.40, 0.55, 0.1),
    (1.44, 1.1, 0.3),
    (1.44, 3.0, 0.5),
    (1.30, 3.72, 0.35),
    (0.85, 4.07, 0.3),
    (0, FH),
]


def regional_end(v):
    c = v.car('end', 20.6, FW, FH, FZ)
    L = c.length
    walls(c)
    s = c.side
    s.glazing(0.7, 15.9, 1.95, 2.95, posts=(2.6, 4.5, 7.6, 9.5, 11.4, 13.3))
    for x in (6.1, 14.6):
        c.door(x, 0.55, 2.75, wide=1.3, colour=INNER, pane=(0.9, 0.2))
    s.poly([(18.0, 1.98, 0.08), (19.35, 1.98, 0.12), (18.55, 2.95, 0.1), (18.0, 2.95, 0.08)], '#1d2328', glass=1)
    s.poly([(18.9, 0.3), (L + 1, 0.3), (L + 1, 1.3), (19.9, 1.3)], MID)
    f = c.front
    f.fill(WHITE)
    f.band(0, 0.75, DARK)
    f.band(0.75, 1.3, MID)
    f.poly(
        [(-1.12, 1.72, 0.2), (1.12, 1.72, 0.2), (1.2, 2.9, 0.3), (0.9, 3.78, 0.3), (-0.9, 3.78, 0.3), (-1.2, 2.9, 0.3)],
        BLACK,
    )
    f.window(-1.0, 1.9, 1.0, 3.12, r=0.2, frame=0)
    f.rect(-0.5, 3.3, 0.5, 3.5, '#d9a441', r=0.03)
    c.body(
        FLAT,
        nose=Nose(
            top=[(0, 1.3), (0.14, 1.75), (1.0, 3.2), (1.6, 3.8), (2.5, FH)],
            low=[(0, 0.5), (0.6, FZ)],
            wide=[(0, 0.74), (0.18, 0.84), (0.7, 0.94), (1.6, 1)],
        ),
        roof_from=0.86,
    )
    c.lamps([(0.84, 1.42)], r=0.11)
    c.lamps([(0, 3.65)], r=0.07)
    c.coupler(0.9)
    c.bogie(17.0, base=2.7)
    c.bogie(-0.15, base=2.7)
    c.under(2.6, 14.6, z=0.3)
    c.gear(3.0, 7.4, 1.9, 0.24)
    c.gear(13.4, 17.0, 1.8, 0.26)


def regional_mid(v, name, pantograph):
    c = v.car(name, 16.4, FW, FH, FZ)
    walls(c)
    c.side.glazing(0.6, 15.8, 1.95, 2.95, posts=(2.5, 6.4, 8.2, 10.0, 13.9))
    for x in (4.4, 12.0):
        c.door(x, 0.55, 2.75, wide=1.3, colour=INNER, pane=(0.9, 0.2))
    c.body(FLAT)
    c.bogie(-0.15, base=2.7)
    c.under(2.6, 13.8, z=0.3)
    c.gear(6.4, 9.8, 1.9, 0.24)
    if pantograph:
        c.pantograph(2.6, z=FH + 0.1)
        c.gear(11.4, 14.4, 1.7, 0.2)
    else:
        c.gear(2.0, 4.6, 1.7, 0.2)
        c.gear(11.4, 14.0, 1.7, 0.2)


@vehicle('neutral-regional', px=40)
def regional(v):
    regional_end(v)
    regional_mid(v, 'mid', False)
    regional_mid(v, 'pan', True)


LW, LH, LZ = 2.86, 4.05, 0.42
LONG = [
    (1.2, LZ),
    (1.40, 0.62, 0.12),
    (1.43, 1.2, 0.3),
    (1.41, 2.9, 0.5),
    (1.24, 3.62, 0.35),
    (0.8, 3.98, 0.3),
    (0, LH),
]


def fern(v, name, end=False, pantograph=False):
    c = v.car(name, 25.8 if end else 24.8, LW, LH, LZ)
    L = c.length
    walls(c, 0.95)
    s = c.side
    b = 17.6 if end else 21.9
    s.glazing(3.0, b, 1.88, 2.78, posts=[3.0 + 1.86 * i for i in range(1, int((b - 3.0) / 1.86))])
    for x in (1.7, 18.9) if end else (1.7, 23.1):
        c.door(x, 0.7, 2.85, wide=0.95, leaves=1, colour=INNER, pane=(1.1, 0.2), side=0.16)
    if end:
        s.poly([(20.9, 1.9, 0.08), (23.4, 1.9, 0.1), (22.1, 2.75, 0.1), (20.9, 2.75, 0.08)], '#1d2328', glass=1)
        s.poly([(21.6, 0.3), (L + 1, 0.3), (L + 1, 1.25), (23.4, 1.25)], MID)
        f = c.front
        f.fill(WHITE)
        f.band(0, 0.7, DARK)
        f.band(0.7, 1.25, MID)
        f.poly(
            [
                (-0.95, 1.72, 0.25),
                (0.95, 1.72, 0.25),
                (0.98, 2.6, 0.3),
                (0.80, 3.16, 0.2),
                (-0.80, 3.16, 0.2),
                (-0.98, 2.6, 0.3),
            ],
            BLACK,
        )
        f.window(-0.82, 1.9, 0.82, 3.0, r=0.25, frame=0)
        c.body(
            LONG,
            nose=Nose(
                top=[(0, 1.15), (0.25, 1.5), (0.95, 2.05), (2.5, 3.2), (3.7, 3.78), (5.0, LH)],
                low=[(0, 0.6), (0.9, LZ)],
                wide=[(0, 0.5), (0.25, 0.66), (1.0, 0.83), (2.5, 0.95), (3.7, 1)],
            ),
            front_from=0.48,
            roof_from=0.85,
        )
        c.lamps([(0.72, 1.36)], r=0.11)
        c.bogie(3.4)
        c.bogie(20.2)
        c.under(5.6, 17.6, z=0.3)
        c.gear(9.4, 14.6, 1.8, 0.16, bevel=0)
    else:
        c.body(LONG)
        c.bogie(3.0)
        c.bogie(L - 3.0)
        c.under(5.2, L - 5.2, z=0.3)
        c.gear(9.4, 14.6, 1.8, 0.16)
    if pantograph:
        c.pantograph(4.0, z=LH + 0.1)
        c.gear(17.2, 20.6, 1.6, 0.2)


@vehicle('neutral-fern', px=40)
def long_distance(v):
    fern(v, 'end', end=True)
    fern(v, 'mid')
    fern(v, 'pan', pantograph=True)


NW, NH, NZ = 2.65, 3.72, 0.42
NARROW = [
    (1.1, NZ),
    (1.29, 0.6, 0.1),
    (1.325, 1.1, 0.3),
    (1.315, 2.7, 0.4),
    (1.16, 3.35, 0.3),
    (0.75, 3.66, 0.3),
    (0, NH),
]


def narrow(v, name, end):
    c = v.car(name, 18.6 if end else 17.2, NW, NH, NZ)
    L = c.length
    walls(c, 0.95)
    s = c.side
    b = 15.7 if end else L - 0.7
    s.glazing(0.7, b, 1.7, 2.65, posts=[0.7 + 1.75 * i for i in range(1, int((b - 0.7) / 1.75))])
    doors = (4.4, 13.0) if end else (4.3, 12.9)
    for x in doors:
        c.door(x, 0.55, 2.65, wide=1.25, colour=INNER, pane=(0.95, 0.15))
    if end:
        s.poly([(16.5, 1.75, 0.08), (17.75, 1.75, 0.1), (17.4, 2.65, 0.1), (16.5, 2.65, 0.08)], '#1d2328', glass=1)
        s.poly([(17.0, 0.3), (L + 1, 0.3), (L + 1, 1.2), (17.7, 1.2)], MID)
        f = c.front
        f.fill(WHITE)
        f.band(0, 0.7, DARK)
        f.band(0.7, 1.2, MID)
        f.poly(
            [
                (-1.08, 1.52, 0.18),
                (1.08, 1.52, 0.18),
                (1.12, 2.7, 0.25),
                (0.85, 3.4, 0.25),
                (-0.85, 3.4, 0.25),
                (-1.12, 2.7, 0.25),
            ],
            BLACK,
        )
        f.window(-0.98, 1.66, 0.98, 2.78, r=0.16, frame=0)
        f.rect(-0.42, 2.98, 0.42, 3.17, '#d9a441', r=0.03)
        c.body(
            NARROW,
            nose=Nose(
                top=[(0, 1.4), (0.08, 1.75), (0.5, 2.85), (0.9, 3.4), (1.6, NH)],
                low=[(0, 0.55), (0.4, NZ)],
                wide=[(0, 0.80), (0.12, 0.89), (0.5, 0.96), (1.1, 1)],
            ),
            roof_from=0.86,
        )
        c.lamps([(0.85, 1.3)], r=0.1)
        c.coupler(0.75, size=0.28)
        c.bogie(3.2, base=2.0, wheel=0.75, gauge=1.0)
        c.bogie(14.9, base=2.0, wheel=0.75, gauge=1.0)
        c.under(5.0, 13.0, z=0.3)
        c.gear(6.6, 10.6, 1.7, 0.22)
        c.pantograph(2.4, z=NH + 0.1, reach=5.2)
    else:
        c.body(NARROW)
        c.bogie(3.0, base=2.0, wheel=0.75, gauge=1.0)
        c.bogie(L - 3.0, base=2.0, wheel=0.75, gauge=1.0)
        c.under(4.8, L - 4.8, z=0.3)
        c.gear(6.6, 10.6, 1.7, 0.2)


@vehicle('neutral-narrow', px=46)
def narrow_gauge(v):
    narrow(v, 'end', True)
    narrow(v, 'mid', False)


# -- in towns
TW, TH, TZ = 2.4, 3.45, 0.24
TRAM = [(1.08, TZ), (1.18, 0.4, 0.08), (1.2, 0.9, 0.3), (1.2, 2.55, 0.4), (1.08, 3.12, 0.25), (0.8, 3.4, 0.2), (0, TH)]


def tram_part(v, name, L, doors=(), bogie=None, cab=False):
    c = v.car(name, L, TW, TH, TZ, join=(2.1, 0.4, 3.2))
    s = c.side
    s.fill(WHITE)
    s.band(0, 0.62, LIGHT)
    s.band(0.62, 0.67, MID)
    s.fade(3.0, TH, WHITE, ROOF)
    c.roof.fill(ROOF)
    a, b = 0.15, L - (2.0 if cab else 0.15)
    s.rect(a, 1.05, b, 2.78, BLACK, r=0.08)
    x = a + 0.05
    for p, q in [(d - 0.68, d + 0.68) for d in doors] + [(b - 0.05, b)]:
        if p - x > 0.4:
            s.windows(x + 0.03, p - 0.03, 1.12, 2.70, count=max(1, round((p - x) / 1.6)), gap=0.07, r=0.06, frame=0)
        x = q
    for d in doors:
        c.door(d, 0.34, 2.72, wide=1.3, colour=BLACK, pane=(0.18, 0.12), side=0.08)
    if cab:
        s.rect(L - 1.95, 1.0, L + 1, 2.78, BLACK)
        s.poly(
            [(L - 1.8, 1.15, 0.05), (L - 0.6, 1.15, 0.12), (L - 0.98, 2.68, 0.12), (L - 1.8, 2.68, 0.05)],
            '#1d2328',
            glass=1,
        )
        f = c.front
        f.fill(WHITE)
        f.band(0, 0.45, DARK)
        f.band(0.45, 0.66, LIGHT)
        f.poly(
            [
                (-1.12, 1.0, 0.2),
                (1.12, 1.0, 0.2),
                (1.12, 2.7, 0.2),
                (0.85, 3.2, 0.2),
                (-0.85, 3.2, 0.2),
                (-1.12, 2.7, 0.2),
            ],
            BLACK,
        )
        f.window(-1.0, 1.1, 1.0, 2.66, r=0.18, frame=0)
        f.rect(-0.5, 2.8, 0.5, 3.02, '#d9a441', r=0.03)
        c.body(
            TRAM,
            nose=Nose(
                top=[(0, 0.95), (0.12, 1.25), (0.62, 2.6), (0.95, 3.15), (1.5, TH)],
                low=[(0, 0.34), (0.4, TZ)],
                wide=[(0, 0.68), (0.12, 0.81), (0.5, 0.93), (1.2, 1)],
            ),
            roof_from=0.86,
        )
        c.lamps([(0.74, 0.8)], r=0.09)
        c.gear(1.2, L - 2.6, 1.7, 0.26)
    else:
        c.body(TRAM)
        c.gear(0.7, L - 0.7, 1.7, 0.24)
    if bogie:
        s.band(0, 0.30, DARK, alpha=0.5)
        c.bogie(bogie, base=1.8, wheel=0.62, gauge=1.0, outside=False)
    c.under(0.3, L - (1.0 if cab else 0.3), wide=1.9, z=0.18)
    return c


@vehicle('neutral-tram', px=56)
def tram(v):
    tram_part(v, 'end', 8.3, doors=(1.1, 5.4), bogie=3.3, cab=True)
    tram_part(v, 'link', 5.2, doors=(2.6,))
    tram_part(v, 'mid', 4.0, bogie=2.0).pantograph(2.0, z=TH + 0.2, reach=5.0)


MW, MH, MZ = 2.65, 3.55, 0.75
METRO = [
    (1.2, MZ),
    (1.31, 0.95, 0.1),
    (1.325, 1.5, 0.3),
    (1.30, 2.75, 0.4),
    (1.14, 3.25, 0.25),
    (0.75, 3.5, 0.2),
    (0, MH),
]


def metro_car(v, name, end):
    c = v.car(name, 18.4 if end else 17.6, MW, MH, MZ)
    L = c.length
    s = c.side
    s.fill(WHITE)
    s.band(0, 1.05, MID)
    s.fade(3.05, MH, WHITE, ROOF)
    c.roof.fill(ROOF)
    D = (2.6, 7.2, 11.8) if end else (3.1, 8.8, 14.5)
    D = D + (15.6,) if end else D
    x = 0.4
    for d in D + (L + 0.35 if not end else 17.4,):
        if d - 0.85 - x > 0.5:
            s.windows(x, d - 0.85, 1.7, 2.75, count=max(1, round((d - 0.85 - x) / 1.7)), gap=0.1)
        x = d + 0.85
    for d in D:
        c.door(d, 1.0, 2.95, wide=1.4, colour=MID, pane=(0.75, 0.15))
    if end:
        f = c.front
        f.fill(WHITE)
        f.band(0, 1.05, DARK)
        f.poly([(-1.12, 1.55, 0.2), (1.12, 1.55, 0.2), (1.05, 3.0, 0.3), (-1.05, 3.0, 0.3)], BLACK)
        f.window(-1.0, 1.66, 1.0, 2.72, r=0.18, frame=0)
        f.rect(-0.4, 2.78, 0.4, 2.92, '#d9a441', r=0.02)
        c.body(
            METRO,
            nose=Nose(
                top=[(0, 1.5), (0.1, 1.9), (0.42, 2.85), (0.8, 3.3), (1.3, MH)],
                low=[(0, 0.85), (0.3, MZ)],
                wide=[(0, 0.78), (0.12, 0.88), (0.45, 0.96), (0.9, 1)],
            ),
            roof_from=0.86,
        )
        c.lamps([(0.88, 1.32)], r=0.09)
        c.coupler(0.95, size=0.28)
    else:
        c.body(METRO)
    for x in (3.0, L - 3.4 if end else L - 3.0):
        c.bogie(x, base=2.1, wheel=0.76)
    c.under(5.0, L - 5.4, z=0.35)
    c.gear(4.0, 7.6, 1.6, 0.14)
    c.gear(10.4, 14.0, 1.6, 0.14)


@vehicle('neutral-metro', px=48)
def metro(v):
    metro_car(v, 'end', True)
    metro_car(v, 'mid', False)


@vehicle('neutral-bus', px=44)
def buses(v):
    look = Look(
        base=WHITE,
        paint=lambda s, T, side: (s.band(0, 0.82, LIGHT), s.band(0.82, 0.87, MID)),
        rear=lambda f: f.band(0, 0.82, LIGHT),
        front=lambda f: f.band(0, 0.66, LIGHT),
        roof='#e2e5e6',
    )
    bus(v, 'solo', look)
    bus(v, 'artic', look)


@vehicle('neutral-small', px=70)
def small(v):
    """A van with a high roof and large panes, as call buses are."""
    c = v.car('van', 6.9, 2.04, 2.78, 0.30)
    L = c.length
    H = c.height
    for s, side in ((c.side, 1), (c.left, 0)):
        s.fill(WHITE)
        s.band(0, 0.62, LIGHT)
        s.band(0.62, 0.65, MID)
        s.rect(0.35, 1.30, 4.55, 2.22, BLACK, r=0.1)
        s.windows(0.42, 3.02 if side else 4.5, 1.36, 2.16, count=2 if side else 3, gap=0.07, frame=0)
        s.poly([(4.72, 1.30, 0.06), (5.86, 1.30, 0.06), (5.24, 2.22, 0.12), (4.72, 2.22, 0.06)], '#1d2328', glass=1)
        s.line([(4.62, 0.4), (4.62, 2.3)], 0.02, '#00000060')
        s.line([(5.75, 0.45), (5.75, 1.25)], 0.02, '#00000050')
        if side:
            s.rect(3.1, 0.42, 4.55, 2.26, WHITE, r=0.06)
            s.rect(3.1, 0.42, 4.55, 2.26, '#1a1d20', r=0.06, width=0.025, alpha=0.7)
            s.window(3.22, 1.15, 4.43, 2.16, r=0.08, frame=0)
    c.doors = [3.8]
    f = c.front
    f.fill(WHITE)
    f.band(0, 0.55, DARK)
    f.rect(-0.55, 0.68, 0.55, 0.98, '#3a3e41', r=0.08)
    f.poly([(-0.92, 1.38, 0.08), (0.92, 1.38, 0.08), (0.80, 2.28, 0.15), (-0.80, 2.28, 0.15)], '#1d2328', glass=1)
    r = c.rear
    r.fill(WHITE)
    r.band(0, 0.55, MID)
    r.window(-0.72, 1.36, -0.05, 2.14, frame=0)
    r.window(0.05, 1.36, 0.72, 2.14, frame=0)
    r.line([(0, 0.55), (0, 2.5)], 0.02, '#00000060')
    c.roof.fill('#e6e8e9')
    c.roof.poly([(5.95, -0.72, 0.1), (L, -0.62, 0.1), (L, 0.62, 0.1), (5.95, 0.72, 0.1)], WHITE)
    c.body(
        [(0.95, 0.30), (1.02, 0.6, 0.1), (1.02, 1.2, 0), (0.90, 2.35, 0.3), (0.66, 2.74, 0.15), (0, H)],
        nose=Nose(
            top=[(0, 0.95), (0.08, 1.05), (0.85, 1.32), (0.95, 1.38), (1.78, 2.30), (2.6, H)],
            low=[(0, 0.36), (0.3, 0.30)],
            wide=[(0, 0.72), (0.1, 0.85), (0.4, 0.96), (0.9, 1)],
        ),
        tail=Nose(
            top=[(0, 2.45), (0.1, 2.66), (0.3, H)],
            low=[(0, 0.4), (0.2, 0.3)],
            wide=[(0, 0.88), (0.08, 0.95), (0.25, 1)],
            rings=4,
        ),
        roof_from=0.8,
    )
    c.arches((1.35, 5.75), r=0.40, z=0.36)
    c.wheels((1.35, 5.75), r=0.35, out=-0.01)
    c.under(0.4, 6.3, wide=1.7, z=0.2)
    c.lamps([(0.68, 0.84)], r=0.085, n=8)
    c.lamps([(0.80, 1.05)], bar=(0.09, 0.36), front=False)
    c.gear(1.2, 2.8, 1.2, 0.14, z=H - 0.03, colour='#d9dcdd', lods=(0,))


# -- on slopes and ropes
@vehicle('neutral-funicular', px=70)
def funicular(v):
    c = v.car('car', 12.6, 2.4, 3.35, 0.62)
    s = c.side
    L, H = c.length, c.height
    s.fill(WHITE)
    s.band(0, 1.12, LIGHT)
    s.band(1.12, 1.17, MID)
    s.fade(3.0, H, WHITE, ROOF)
    c.roof.fill(ROOF)
    n = 4
    w = (L - 0.3) / n
    for i in range(n):
        a = i * (w + 0.1)
        s.window(a + (0.5 if i == 0 else 0.22), 1.55, a + w - (0.5 if i == n - 1 else 0.22), 2.78, r=0.12)
    for a in (-1, L - 0.42):
        s.rect(a, 1.42, a + 1.42, 2.92, BLACK)  # (the black goes round the corner)
    for i in (0, 1, 2, 3):
        c.door(i * (w + 0.1) + w / 2, 0.75, 2.85, wide=1.2, colour=INNER, pane=(0.75, 0.12))
    for f in (c.front, c.rear):
        f.fill(WHITE)
        f.band(0, 1.12, LIGHT)
        f.rect(-1.0, 1.42, 1.0, 2.92, BLACK, r=0.15)
        f.window(-0.92, 1.5, 0.92, 2.84, r=0.12, frame=0)
    e = [(0, 0.86, 0.75, 1.3), (0.06, 0.92, 0.66, 1.7), (0.34, 0.975, 0.62, 3.02), (0.62, 1, 0.62, H)]
    skin(
        c,
        compartments(0, L, n, 1.2, 0.62, H, ends=e),
        [(1.1, 0.62), (1.2, 0.8, 0.08), (1.2, 2.75, 0.3), (1.05, 3.2, 0.2), (0, H)],
        main=True,
        roof_from=0.8,
        tol=0.24,
    )
    c.lamps([(0.75, 1.25)], r=0.08)
    c.lamps([(0.75, 1.25)], r=0.08, front=False)
    for x in (2.2, L - 2.2):
        c.bogie(x, base=1.4, wheel=0.6, gauge=1.0, outside=False)
    c.under(0.8, L - 0.8, wide=1.7, z=0.34)


ROPE = '#8b9094'


@vehicle('neutral-gondola', px=110)
def gondola(v):
    """A cabin for ten, as they go round on a rope."""
    c = v.car('cabin', 2.2, 2.05, 2.25, 0.0)
    H = c.height
    for s in (c.side, c.front, c.rear):
        s.fill(LIGHT)
        s.band(0, 0.30, DARK)
        s.rect(s.x0 + 0.1, 0.82, s.x1 - 0.1, 1.98, BLACK, r=0.2)
        s.windows(s.x0 + 0.14, s.x1 - 0.14, 0.88, 1.92, count=2, gap=0.05, r=0.15, frame=0)
        s.band(2.06, 3, WHITE)
    c.side.line([(1.1, 0.25), (1.1, 2.05)], 0.03, '#15181b')
    c.doors = [1.1]
    c.roof.fill(WHITE)
    e = [
        (0, 0.72, 0.42, 1.55),
        (0.05, 0.80, 0.22, 1.85),
        (0.18, 0.91, 0.06, 2.06),
        (0.42, 0.98, 0, 2.2),
        (0.8, 1.025, 0, H),
    ]
    skin(
        c,
        e + [(2.2 - x, *q) for x, *q in e[::-1]],
        [(0.72, 0), (0.93, 0.18, 0.1), (1.025, 0.85, 0.3), (0.96, 1.75, 0.3), (0.72, 2.14, 0.15), (0, H)],
        main=True,
    )
    hanger(c, 4.7)
    P, F = S.box(0.75, 1.45, -0.2, 0.2, H - 0.05, H + 0.14, 0.05)
    c.add(P, F, ROPE)
    P, F = S.box(0.3, 1.9, -1.14, -1.02, 0.55, 0.95, 0.02, foot=True)
    c.add(P, F, '#6d7377')


@vehicle('neutral-cablecar', px=90)
def cablecar(v):
    """The large cabin of an aerial tramway, on its carriage."""
    c = v.car('cabin', 4.6, 2.6, 2.6, 0.0)
    H = c.height
    for s in (c.side, c.front, c.rear):
        n = 4 if s is c.side else 2
        s.fill(WHITE)
        s.band(0, 0.22, DARK)
        s.band(0.22, 0.75, LIGHT)
        s.rect(s.x0 + 0.1, 0.95, s.x1 - 0.1, 2.2, BLACK, r=0.15)
        s.windows(s.x0 + 0.15, s.x1 - 0.15, 1.0, 2.14, count=n, gap=0.07, r=0.1, frame=0)
    c.door(2.3, 0.15, 2.3, wide=1.4, colour=LIGHT, pane=(0.85, 0.16))
    c.roof.fill(ROOF)
    c.roof.rect(1.5, -0.6, 3.1, 0.6, MID, r=0.1)
    skin(
        c,
        rounded_ends(0, 4.6, 1.3, 0, H, 0.35, 0.35, n=4),
        [(1.2, 0), (1.3, 0.2, 0.1), (1.3, 2.25, 0.2), (1.1, H, 0.15), (0, H)],
        main=True,
    )
    z = 6.2
    for x in (1.7, 2.9):
        P, F = S.bar((x, 0, H - 0.05), (2.3 + (x - 2.3) * 0.3, 0, z - 0.25), 0.14)
        c.add(P, F, ROPE, lods=(0, 1))
    P, F = S.box(0.5, 4.1, -0.35, 0.35, z - 0.3, z, 0.08, foot=True)
    c.add(P, F, DARK, lods=(0, 1))


@vehicle('neutral-chair', px=60)
def chair(v):
    """A chair for four, looking where it goes."""
    c = v.car('chair', 1.2, 2.3, 1.35, 0.0)
    c.nose, c.tail = True, None
    for s in (c.side, c.front, c.rear, c.roof):
        s.fill('#6d7377')
    for a, b, col, l in (
        ((0.35, 0.95, -1.05, 1.05, 0.38, 0.52), 0.04, '#4b5054', (0, 1)),
        ((0.22, 0.36, -1.05, 1.05, 0.48, 1.12), 0.04, '#4b5054', (0, 1)),
        ((0.98, 1.05, -1.0, 1.0, 0.0, 0.07), 0, ROPE, (0,)),
    ):
        x0, x1, y0, y1, z0, z1 = a
        P, F = S.box(x0, x1, y0, y1, z0, z1, b, foot=True)
        c.add(P, F, col, lods=l)
    for k in (-1, 1):
        for a, b, w in (
            ((0.25, k * 1.1, 0.45), (0.25, k * 1.1, 1.3), 0.07),
            ((0.25, k * 1.1, 0.45), (0.95, k * 1.1, 0.45), 0.07),
            ((0.95, k * 0.7, 0.45), (1.02, k * 0.7, 0.03), 0.05),
            ((0.3, k * 1.12, 0.95), (0.95, k * 1.12, 0.92), 0.05),
        ):
            P, F = S.bar(a, b, w)
            c.add(P, F, ROPE)
    for a, b in (
        ((0.25, -1.13, 1.3), (0.25, 1.13, 1.3)),
        ((0.25, 0, 1.3), (0.6, 0, 3.4)),
        ((0.3, 0, 3.4), (0.9, 0, 3.4)),
        ((0.95, -1.0, 0.92), (0.95, 1.0, 0.92)),
    ):
        P, F = S.bar(a, b, 0.09)
        c.add(P, F, ROPE, lods=(0, 1))


@vehicle('neutral-lift', px=90)
def lift(v):
    c = v.car('cabin', 1.8, 1.8, 2.4, 0.0)
    c.roof.fill(MID)
    for s in (c.side, c.front, c.rear):
        s.fill(LIGHT)
        s.windows(s.x0 + 0.12, s.x1 - 0.12, 0.35, 2.15, count=2, gap=0.06, r=0.05)
    house(c, 0, 1.8, 0.9, 0, 2.4, 0.1, 0.1, main=True)


# -- on the water
@vehicle('neutral-boat', px=28)
def boat(v):
    """A motor ship: a saloon, a deck above it half under a canopy, the bridge ahead."""
    c = v.car('ship', 34, 7.2, 6.6, 0.0)
    s, f, r, t = c.side, c.front, c.rear, c.roof
    L, H = 34, c.height
    for q in (s, f, r):
        q.fill(WHITE)
        q.band(0, 0.32, DARK)
        q.band(1.42, 1.54, MID)
    s.windows(5.2, 26.2, 1.95, 3.05, wide=1.5, gap=0.22, r=0.1)
    s.windows(21.6, 25.6, 4.6, 5.6, count=3, gap=0.12, r=0.08)
    s.rect(8.4, 1.62, 9.5, 3.35, INNER)
    s.rect(8.4, 1.62, 9.5, 3.35, '#1a1d20', width=0.04, alpha=0.6)
    c.doors = [8.95]
    f.windows(-2.4, 2.4, 1.95, 3.05, count=4, gap=0.15)
    f.windows(-1.6, 1.6, 4.6, 5.6, count=3, gap=0.1)
    r.windows(-2.2, 2.2, 1.95, 3.05, count=3)
    stem(f, WHITE, 2.5, ((1.42, 1.54, MID),))
    t.fill('#cfcac0')
    t.rect(3.6, -3.1, 27.6, 3.1, '#d5d1c8', r=1.2)
    t.rect(6.2, -2.6, 20.4, 2.6, WHITE, r=0.3)
    t.rect(21, -2, 26.4, 2, WHITE, r=0.4)
    for x in range(7, 20, 2):
        t.rect(x - 0.02, -2.6, x + 0.02, 2.6, '#00000025')
    hull(c, 3.55, 1.6, 11, 4, sheer=0.7, transom=0.7)
    house(c, 4.2, 27.4, 3.0, 1.5, 3.45, 2.0, 0.8, lean=0.5, tol=0.3)
    house(c, 3.4, 27.8, 3.25, 3.4, 3.55, 2.2, 0.9, tol=0.4)
    house(c, 21.2, 26.0, 1.95, 3.5, 5.95, 0.8, 0.2, lean=0.6, tol=0.3)
    house(c, 6.4, 20.6, 2.7, 5.75, 5.88, 0.3, 0.3)
    tube(c, [(22.6, 0, 5.9, 0.07, 0.07), (22.4, 0, 8.4, 0.05, 0.05)], LIGHT, n=6)
    for x in (6.8, 11.2, 15.8, 20.2):
        for k in (-1, 1):
            P, F = S.bar((x, k * 2.55, 3.5), (x, k * 2.55, 5.78), 0.09)
            c.add(P, F, WHITE)
    for x in (8, 10, 12, 14, 16, 18):
        P, F = S.box(x, x + 0.5, -1.9, 1.9, 3.5, 3.98, 0.03)
        c.add(P, F, '#a88f6e')
    railing(c, [(3.6, 2.6), (4.3, 3.1), (21.0, 3.1)], 3.52)
    railing(c, [(27.6, 3.1), (30.6, 1.9), (33.2, 0.35)], 1.85, 0.9)


@vehicle('neutral-ferry', px=20)
def ferry(v):
    """A car ferry that goes both ways: a long open deck between two walls, the bridge across it."""
    c = v.car('ship', 50, 12.6, 9.0, 0.0)
    s, t = c.side, c.roof
    for q in (s, c.front, c.rear):
        q.fill(WHITE)
        q.band(0, 0.35, DARK)
        q.band(1.5, 1.66, MID)
    s.windows(11.5, 38.5, 4.5, 5.6, wide=1.7, gap=0.25)
    s.windows(23, 27, 7.2, 8.3, count=3, gap=0.12)
    for x in (12, 16.5, 21, 25.5, 30, 34.5):
        s.rect(x, 2.3, x + 3.4, 3.5, '#4c5256', r=0.3)
    for q in (c.front, c.rear):
        q.rect(-4.3, 1.7, 4.3, 3.9, '#4c5256')
        q.windows(-5.4, 5.4, 4.5, 5.6, count=8, gap=0.2)
        q.windows(-2.2, 2.2, 7.2, 8.3, count=4, gap=0.12)
    t.fill('#8c9194')
    [t.rect(-1, y - 0.06, 51, y + 0.06, '#e8eaea') for y in (-2.1, 2.1)]
    t.rect(9.5, -6.2, 40.5, 6.2, '#d5d1c8', r=0.5)
    t.rect(20.5, -3.2, 29.5, 3.2, WHITE, r=0.4)
    for x in (12, 14, 16, 18, 31, 33, 35, 37):
        t.rect(x, -4.5, x + 0.6, 4.5, '#a88f6e')
    skin(
        c,
        [
            (0, 3.6, 1.25, 1.75),
            (1.2, 4.6, 0.7, 1.75),
            (5, 5.8, 0, 1.75),
            (10, 6.2, 0, 1.75),
            (40, 6.2, 0, 1.75),
            (45, 5.8, 0, 1.75),
            (48.8, 4.6, 0.7, 1.75),
            (50, 3.6, 1.25, 1.75),
        ],
        [(5.7, 0), (6.2, 1.2), (6.2, 1.75), (0, 1.75)],
        radius=0,
        n=1,
        main=True,
    )
    for k in (-1, 1):
        P, F = S.box(9, 41, min(k * 4.6, k * 6.2), max(k * 4.6, k * 6.2), 1.7, 4.0, 0.0)
        c.painted(P, F)
    house(c, 10, 40, 6.25, 3.9, 5.9, 0.8, 0.8)
    house(c, 21.5, 28.5, 2.8, 5.85, 8.6, 0.7, 0.7)
    house(c, 20.8, 29.2, 3.2, 8.55, 8.72, 0.7, 0.7)
    tube(c, [(25, 0, 8.7, 0.1, 0.1), (25, 0, 11.4, 0.06, 0.06)], LIGHT, n=6)
    railing(c, [(10.4, 6.05), (39.6, 6.05)], 5.88, every=3.2)
