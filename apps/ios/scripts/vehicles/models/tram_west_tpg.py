"""Geneva's trams (tpg): Stadler Tango Be 6/10 (44.0 m), Bombardier Flexity Outlook Be 6/8 (42.0 m), Duewag-Vevey Be 4/6 and Be 4/8 (21 and 30 m). Metre gauge, 2.30 m wide.
White with a dark blue skirt; the last nine Tangos came in orange and white."""

from kit import vehicle, Nose, shade
from ._tram_west import section, glass, door, bogie, cover, GLASS, BLACK, GEAR

WHITE, BLUE, ORANGE, AMBER = '#f4f5f4', '#27388c', '#f2601c', '#f58a2c'
W = 2.30


def sign(f, z0, z1, half=0.72):
    f.rect(-half, z0, half, z1, '#0e0f10', r=0.03)
    f.rect(-half + 0.10, z0 + 0.05, -half + 0.34, z1 - 0.05, '#7a5fc0', r=0.02)
    f.rect(-half + 0.48, z0 + 0.07, half - 0.14, z1 - 0.07, AMBER, r=0.02)


# -- Tango: six parts on five bogies, the one in the middle under a joint; a tall windscreen shaped like a U over a blue bow
TH, TZ = 3.44, 0.30
TANGO = section(1.15, TH, TZ, cove=2.86, top=3.18, draw=0.10)
BOW = Nose(
    top=[(0, 0.58), (0.16, 0.84), (0.38, 1.12), (0.86, 2.7), (1.02, 3.18), (1.35, TH)],
    low=[(0, 0.36), (0.38, TZ)],
    wide=[(0, 0.64), (0.16, 0.77), (0.38, 0.86), (0.86, 0.945), (1.35, 1)],
    rings=8,
)


def tango(v, name, L, doors=(), wheels=None, cab=False, orange=False, white=False):
    """`orange`: the livery of 1833-1841, `white`: one of its two white parts."""
    c = v.car(name, L, W, TH, TZ, join=(2.0, 0.40, 3.22))
    s = c.side
    main = WHITE if not orange or white else ORANGE
    s.fill(main)
    c.roof.fill(WHITE)
    if orange and not white:
        for k in (-1, 1):
            c.roof.rect(-1, k * 0.86, L + 1, k * 1.3, ORANGE)
    if not orange:
        s.band(0, 0.95, BLUE)
    if orange and cab:
        s.poly([(L - 3.5, 0), (L + 1, 0), (L + 1, 4), (L - 1.9, 4), (L - 2.35, 2.86), (L - 2.35, 1.3)], WHITE)
        c.roof.rect(L - 1.95, -2, L + 1, 2, WHITE)
    glass(s, -0.3, L - 2.3 if cab else L + 0.3, 1.36, 2.80, doors, half=0.70, band=BLACK)
    for d in doors:
        door(c, d, 0.38, 2.78, wide=1.32, frame=WHITE)
    if wheels is not None:
        cover(s, wheels, z1=0.86)
        bogie(c, wheels, base=1.75, wheel=0.66, **({'both': False} if wheels < 0 else {}))
    if not cab:
        c.body(TANGO, end=0.05)
        return c
    # The cab: its side window runs down to a point behind the windscreen, a white post between them.
    s.poly(
        [
            (L - 2.34, 1.36, 0.04),
            (L - 1.0, 1.30, 0.25),
            (L - 1.30, 2.0),
            (L - 1.62, 2.80, 0.08),
            (L - 2.34, 2.80, 0.04),
        ],
        BLACK,
    )
    s.poly(
        [
            (L - 2.26, 1.42, 0.04),
            (L - 1.16, 1.38, 0.2),
            (L - 1.40, 2.0),
            (L - 1.68, 2.74, 0.06),
            (L - 2.26, 2.74, 0.04),
        ],
        GLASS,
        glass=1,
    )
    for i in range(4):
        s.rect(L - 2.75 + 0.06 * i, 2.98 + 0.075 * i, L - 1.75 + 0.03 * i, 3.015 + 0.075 * i, '#5c6166', r=0.01)
    f = c.front
    f.fill(WHITE)
    if not orange:
        f.band(0, 0.86, BLUE)
    else:
        f.band(0, 0.46, '#d9dbdb')
    screen = [
        (-1.0, 3.6),
        (-0.99, 2.6),
        (-0.93, 2.0),
        (-0.72, 1.45),
        (-0.38, 1.17),
        (0, 1.09),
        (0.38, 1.17),
        (0.72, 1.45),
        (0.93, 2.0),
        (0.99, 2.6),
        (1.0, 3.6),
    ]
    f.poly(screen, BLACK, smooth=True)
    f.poly([(x * 0.92, 2.82 if z > 2.8 else 1.17 + (z - 1.09) * 0.98) for x, z in screen], GLASS, glass=1)
    sign(f, 2.92, 3.24, 0.80)
    for k in (-1, 1):
        f.poly(
            [(k * 0.70, 1.02, 0.05), (k * 1.02, 1.10, 0.05), (k * 1.06, 1.24, 0.05), (k * 0.80, 1.18, 0.05)], '#1b1d1f'
        )
    c.body(TANGO, nose=BOW, front_from=0.5, roof_from=0.84, end=0.05)
    c.lamps([(0.82, 1.12)], r=0.075)
    c.under(4.6 if L > 9 else 1, L - 4.8, wide=1.8, z=0.18)
    return c


def tangos(v, orange=False):
    k = {'orange': orange}
    # (the two ends are not alike: one has two doors, the other one, and more seats)
    c = tango(v, 'front', 9.8, (1.25, 4.3), 6.55, True, **k)
    c.gear(0.3, 5.6, 1.75, 0.24, z=TH - 0.13, colour='#fafafa', bevel=0.10)
    c.pantograph(7.25, z=TH + 0.10, reach=5.4, colour='#33373a', wide=1.5, ahead=False)
    c = tango(v, 'end', 9.95, (4.1,), 6.7, True, **k)
    c.gear(0.3, 7.6, 1.75, 0.24, z=TH - 0.13, colour='#fafafa', bevel=0.10)
    c = tango(v, 'bogie', 3.76, (), 1.88, **k)
    c.gear(0.2, 3.56, 1.75, 0.22, z=TH - 0.13, colour='#fafafa', bevel=0.10)
    if orange:
        c = tango(v, 'bogie-w', 3.76, (), 1.88, white=True, **k)
        c.gear(0.2, 3.56, 1.75, 0.22, z=TH - 0.13, colour='#fafafa', bevel=0.10)
    c = tango(v, 'two', 7.0, (1.7, 4.65), -0.3, **k)
    c.gear(0.3, 6.7, 1.75, 0.24, z=TH - 0.13, colour='#fafafa', bevel=0.10)
    c.under(1.4, 6.8, wide=1.8, z=0.18)
    c = tango(v, 'one', 6.9, (5.75,), -0.3, white=orange, **k)
    c.gear(0.3, 6.6, 1.75, 0.24, z=TH - 0.13, colour='#fafafa', bevel=0.10)
    c.under(1.6, 6.7, wide=1.8, z=0.18)


@vehicle('tpg-tango', px=46)
def tango_blue(v):
    tangos(v)


@vehicle('tpg-tango-orange', px=44)
def tango_orange(v):
    tangos(v, True)


# -- Flexity Outlook ("Cityrunner"): seven parts, the doors in the three that hang between the others; a round head
FH, FZ = 3.36, 0.28
FLEXITY = section(1.15, FH, FZ, cove=2.72, top=3.06, draw=0.16)
HEAD = Nose(
    top=[(0, 0.66), (0.08, 0.90), (0.20, 1.10), (0.66, 2.55), (0.88, 3.0), (1.25, 3.26), (1.9, FH)],
    low=[(0, 0.40), (0.20, FZ)],
    wide=[(0, 0.66), (0.08, 0.76), (0.20, 0.83), (0.66, 0.935), (1.25, 1)],
    rings=9,
)


def flexity(v, name, L, doors=(), wheels=None, cab=False):
    c = v.car(name, L, W, FH, FZ, join=(2.0, 0.36, 3.16))
    c.roof.fill('#e9ebeb')
    c.roof.rect(0.1, -0.72, L - (1.9 if cab else 0.1), 0.72, '#c3c7c9', r=0.05)
    for s, right in ((c.side, True), (c.left, False)):
        s.fill(WHITE)
        s.band(0, 0.84, BLUE)
        if cab:
            # The driver's own door is on the right only.
            own = [(L - 2.35, 0.50)] if right else []
            glass(s, -0.3, L - 1.75, 1.32, 2.74, own, band='#23282e')
            s.poly(
                [(L - 1.80, 1.32, 0.04), (L - 0.62, 1.32, 0.12), (L - 1.06, 2.74, 0.12), (L - 1.80, 2.74, 0.04)], BLACK
            )
            s.poly(
                [(L - 1.72, 1.39, 0.04), (L - 0.76, 1.39, 0.1), (L - 1.12, 2.67, 0.1), (L - 1.72, 2.67, 0.04)],
                GLASS,
                glass=1,
            )
        elif wheels:
            glass(s, 0.42, L - 0.42, 1.32, 2.52, band='#23282e', wide=1.2)
        else:
            glass(s, -0.3, L + 0.3, 1.32, 2.78, doors, half=0.72, band='#23282e')
        if wheels:
            cover(s, wheels, half=1.12, z1=0.80, colour='#0d1540')
    for d in doors:
        door(c, d, 0.36, 2.74, wide=1.36, frame='#eef0f0')
    if wheels:
        bogie(c, wheels, base=1.80, wheel=0.62)
    if not cab:
        c.body(FLEXITY, end=0.05)
        return c
    door(c, L - 2.35, 0.36, 2.72, wide=0.86, leaves=1, frame='#eef0f0', both=False)
    f = c.front
    f.fill(WHITE)
    f.band(0, 0.80, BLUE)
    f.poly(
        [(-0.90, 1.26, 0.2), (0.90, 1.26, 0.2), (0.93, 2.6), (0.86, 3.12, 0.25), (-0.86, 3.12, 0.25), (-0.93, 2.6)],
        BLACK,
    )
    f.window(-0.80, 1.36, 0.80, 2.60, r=0.14, frame=0)
    sign(f, 2.68, 2.98, 0.70)
    for k in (-1, 1):
        for a, z in ((0.60, 1.10), (0.73, 1.12), (0.60, 0.97), (0.73, 0.99)):
            f.circle(k * a, z, 0.055, '#2c2f32')
    c.body(FLEXITY, nose=HEAD, front_from=0.5, roof_from=0.84, end=0.05)
    c.lamps([(0.60, 0.97), (0.73, 0.99)], r=0.05)
    return c


@vehicle('tpg-flexity', px=48)
def cityrunner(v):
    c = flexity(v, 'end', 5.70, (), 1.60, True)
    c.gear(0.4, 2.8, 1.35, 0.20, colour=GEAR)
    c.mirrors(x=4.95, z=2.15, out=0.22, ahead=0.16, drop=0.5)
    c = flexity(v, 'mid', 7.07, (1.2, 5.87))
    c.gear(0.8, 2.1, 1.4, 0.2, colour=GEAR)
    c.gear(2.6, 5.0, 1.55, 0.26, colour='#c9cccd')
    c.gear(5.4, 6.4, 1.3, 0.2, colour=GEAR)
    c.under(0.2, 6.87, wide=1.8, z=0.16)
    c = flexity(v, 'bogie', 2.90, (), 1.45)
    c.gear(0.4, 2.5, 1.35, 0.20, colour=GEAR)
    c = flexity(v, 'pan', 2.90, (), 1.45)
    c.pantograph(1.45, z=FH + 0.12, reach=5.4, colour='#33373a', wide=1.5)


# -- Duewag-Vevey: square and high, coupled in pairs on line 12; doors on the right only
DH, DZ = 3.20, 0.36
DAV = [
    (1.02, DZ),
    (1.13, 0.50, 0.06),
    (1.15, 1.1, 0.3),
    (1.15, 2.80, 0.3),
    (1.07, 3.02, 0.10),
    (0.84, 3.17, 0.10),
    (0, DH),
]
FLAT = Nose(
    top=[(0, 1.10), (0.05, 1.28), (0.36, 2.86), (0.55, 3.0), (1.2, DH)],
    low=[(0, 0.46), (0.25, DZ)],
    wide=[(0, 0.80), (0.05, 0.85), (0.95, 1)],
    straight=True,
)


def dav(v, name, L, doors, bogies, end=0):
    # (what joins two parts is drawn here: the app would join the two coupled trams as well)
    c = v.car(name, L, W, DH, DZ, join=False)
    X = (lambda x: x) if end >= 0 else (lambda x: L - x)
    c.roof.fill('#cfd3d4')
    for s, at in ((c.side, doors), (c.left, ())):
        s.fill(WHITE)
        s.band(0, 0.78, BLUE)
        a, b = sorted((X(-0.3), X(L - (1.75 if end else -0.3))))
        glass(s, a, b, 1.42, 2.70, at, half=0.68, band='#23282e', wide=1.5, post=0.10)
        if end:
            p = [(L - 1.52, 1.36, 0.1), (L - 0.40, 1.36, 0.1), (L - 0.62, 2.70, 0.1), (L - 1.52, 2.70, 0.1)]
            s.poly([(X(x), z, r) for x, z, r in p], GLASS, glass=1)
            s.poly([(X(x), z) for x, z, _ in p], BLACK, width=0.05)
    for d in doors:
        door(c, d, 0.44, 2.68, wide=1.30, frame='#e4e7e8', both=False)
    for x, w in bogies:
        bogie(c, x, base=1.8 if w > 0.5 else 1.4, wheel=w)
    for a, b in (((L - 0.02, L + 0.47),) if end <= 0 else ()) + (((-0.47, 0.02),) if end >= 0 else ()):
        c.gear(a, b, 2.02, 2.55, z=0.46, colour='#4b4f52', bevel=0.06)
    if not end:
        c.body(DAV, end=0.03)
        return c
    f = c.front if end > 0 else c.rear
    f.fill(WHITE)
    f.band(0, 0.78, BLUE)
    f.poly([(-0.92, 1.32, 0.08), (0.92, 1.32, 0.08), (0.90, 2.84, 0.08), (-0.90, 2.84, 0.08)], BLACK)
    f.window(-0.84, 1.40, 0.84, 2.78, r=0.08, frame=0)
    if end > 0:
        f.rect(-0.62, 2.52, 0.62, 2.74, '#0e0f10', r=0.02)
        f.rect(-0.54, 2.56, -0.34, 2.70, AMBER, r=0.02)
        f.rect(-0.2, 2.57, 0.5, 2.69, AMBER, r=0.02)
    for k in (-1, 1):
        f.rect(k * 0.52, 0.90, k * 0.80, 1.06, '#33373a', r=0.02)
    c.body(DAV, nose=FLAT if end > 0 else None, tail=FLAT if end < 0 else None, front_from=0.6, end=0.03)
    c.lamps([(0.66, 0.98)], bar=(0.20, 0.11)) if end > 0 else [
        f.rect(k * 0.55, 0.92, k * 0.77, 1.04, '#c4161c', r=0.02) for k in (-1, 1)
    ]
    c.coupler(z=0.60, out=0.42, front=end > 0, size=0.28)
    return c


@vehicle('tpg-dav', px=42)
def duewag(v):
    c = dav(v, 'front', 9.9, (2.25, 5.15), [(7.3, 0.65)], 1)
    c.gear(0.4, 1.3, 1.3, 0.22)
    c.gear(4.2, 5.6, 1.5, 0.36, colour='#b9bdbf')
    c.gear(8.0, 9.0, 1.2, 0.26, colour='#8b9094')
    c.pantograph(7.0, z=DH + 0.16, reach=5.4, colour='#4a4e52', wide=1.5)
    c.mirrors(x=9.55, z=2.1, out=0.2, ahead=0.14, drop=0.45)
    c.under(1.0, 6.0, wide=1.8, z=0.24)
    c = dav(v, 'rear', 10.0, (4.85, 7.77), [(2.64, 0.65), (9.05, 0.42)], -1)
    c.gear(1.3, 2.4, 1.4, 0.3, colour='#8b9094')
    c.gear(3.4, 6.6, 1.5, 0.30, colour='#b9bdbf')
    c.gear(8.3, 9.0, 1.2, 0.2)
    c.under(4.0, 8.0, wide=1.8, z=0.24)
    c = dav(v, 'mid', 8.0, (2.2, 5.3), [(7.05, 0.42)])
    c.gear(2.0, 5.0, 1.5, 0.28, colour='#b9bdbf')
    c.under(0.4, 6.0, wide=1.8, z=0.24)
