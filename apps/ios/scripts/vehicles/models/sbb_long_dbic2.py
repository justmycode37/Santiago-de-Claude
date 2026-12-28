"""DB "Intercity 2" on SBB's line Zurich - Schaffhausen - Stuttgart: a class 147.5 engine, double-deck coaches and their driving car."""

from kit import vehicle, Nose
from .sbb_long_parts import GLASSBLACK, dark_ends, mirror

WHITE, RED, ROOF = '#eceeee', '#ec0016', '#858b91'
W, H, Z0 = 2.78, 4.63, 0.36
PROFILE = [
    (1.18, Z0),
    (1.35, 0.6, 0.1),
    (1.39, 1.1, 0.3),
    (1.39, 2.9, 0.7),
    (1.20, 4.02, 0.4),
    (0.80, 4.5, 0.35),
    (0, H),
]
STRIPE, LOW, HIGH = (1.98, 2.26), (1.0, 1.84), (3.12, 3.92)


def livery(c):
    s = c.side
    s.fill(WHITE)
    s.band(Z0 - 1, 0.5, '#6d7276')
    s.band(*STRIPE, RED)
    s.band(4.04, H + 1, ROOF)
    c.roof.fill(ROOF)


def saloon(c, a, b, n, doors):
    s = c.side
    s.windows(a, b, *HIGH, count=n, gap=0.24, r=0.14)
    s.windows(doors[0] + 1.35, doors[1] - 1.35, *LOW, count=7, gap=0.22, r=0.14)
    for x in doors:
        c.door(x, 0.55, 2.75, wide=1.6, colour='#e4e6e6', pane=(0.45, 0.35), side=0.17, r=0.2)
        s.rect(x - 0.06, *(STRIPE[0], x + 0.06, STRIPE[1]), RED)


def coach(v):
    c = v.car('b', 26.4, W, H, Z0)
    livery(c)
    dark_ends(c)
    saloon(c, 0.8, 25.6, 15, (6.0, 20.4))
    c.side.window(3.3, 2.32, 4.0, 2.95)
    c.side.window(22.4, 2.32, 23.1, 2.95)
    c.body(PROFILE, roof_from=0.8)
    c.bogie(3.2)
    c.bogie(23.2)
    c.under(5.4, 21.0, z=0.28)
    c.gear(1.6, 5.2, 1.6, 0.17, colour='#9ba1a6')
    c.gear(21.2, 24.8, 1.6, 0.17, colour='#9ba1a6')


def driving(v):
    c = v.car('bt', 26.8, W, H, Z0)
    L = c.length
    livery(c)
    dark_ends(c, front=False)
    s, f = c.side, c.front
    s.rect(L - 5.2, STRIPE[0] - 0.1, L + 1, STRIPE[1] + 0.1, WHITE)
    s.poly(
        [
            (L - 5.4, 2.26),
            (L - 3.6, 2.2),
            (L - 2.4, 1.86),
            (L - 1.2, 1.46),
            (L + 1, 1.1),
            (L + 1, 0.98),
            (L - 1.2, 1.3),
            (L - 2.4, 1.62),
            (L - 3.6, 1.93),
            (L - 5.4, 1.98),
        ],
        RED,
    )
    saloon(c, 0.8, L - 6.4, 12, (6.0, L - 7.35))
    s.window(3.3, 2.32, 4.0, 2.95)
    s.window(L - 5.1, 2.2, L - 4.25, 3.05)
    s.grille(L - 3.4, 3.35, L - 2.75, 3.95, '#c9cccc')
    s.poly(
        [
            (L - 2.42, 3.02, 0.05),
            (L - 1.9, 3.0, 0.3),
            (L - 1.25, 2.2, 0.4),
            (L - 1.05, 1.5, 0.06),
            (L - 2.3, 1.82, 0.2),
        ],
        '#1d2328',
        glass=1,
    )
    f.fill(WHITE)
    f.band(Z0 - 1, 0.72, '#5b6064')
    f.band(0.98, 1.12, RED)
    f.band(4.08, H + 1, ROOF)
    f.poly(mirror([(0.84, 4.02, 0.2), (1.08, 2.1, 0.3), (0.5, 1.82, 0.2)]), GLASSBLACK)
    f.poly(mirror([(0.74, 3.4, 0.12), (0.92, 2.2, 0.16)]), '#1d2328', glass=1)
    f.rect(-0.6, 3.52, 0.6, 3.78, '#0f1113', r=0.04)
    f.rect(-0.45, 3.58, 0.45, 3.72, '#f2a63a', r=0.02)
    for y in (-0.86, 0.86):
        f.rect(y - 0.25, 1.34, y + 0.25, 1.58, '#c4c9cc', r=0.1)
    c.body(
        PROFILE,
        nose=Nose(
            top=[(0, 1.6), (0.15, 2.3), (0.45, 3.1), (1.0, 3.86), (1.7, 4.38), (2.5, H)],
            low=[(0, 0.75), (0.45, Z0)],
            wide=[(0, 0.80), (0.15, 0.885), (0.45, 0.945), (1.7, 1)],
            rings=6,
        ),
        n=3,
        front_from=0.5,
        roof_from=0.8,
    )
    c.lamps([(0.9, 1.46)], r=0.09)
    c.lamps([(0, 3.92)], r=0.07)
    c.buffers(out=0.4)
    c.bogie(3.2)
    c.bogie(L - 4.1)
    c.under(5.4, L - 6.6, z=0.28)
    c.gear(1.6, 5.2, 1.6, 0.17, colour='#9ba1a6')
    c.gear(L - 6.2, L - 3.0, 1.6, 0.17, colour='#9ba1a6')


def engine(v):
    w, h, z0 = 2.97, 4.10, 0.5
    c = v.car('loco', 18.1, w, h, z0)
    L = c.length
    s, r = c.side, c.roof
    s.fill(WHITE)
    s.band(z0 - 1, 1.1, '#5b6064')
    s.band(1.98, 2.24, RED)
    s.band(3.55, h + 1, ROOF)
    r.fill(ROOF)
    for x in (4.2, 6.6, 9.05, 11.5, 13.9):
        s.rect(x - 0.015, 1.1, x + 0.015, 3.55, '#b9bdbf')
    for d in (lambda x: x, lambda x: L - x):
        a, b = sorted((d(1.0), d(1.65)))
        s.window(a, 2.35, b, 3.05)
        a, b = sorted((d(1.9), d(2.6)))
        s.rect(a, 1.2, b, 3.2, '#a9aeb1', r=0.05, width=0.035)
        s.window(a + 0.12, 2.35, b - 0.12, 3.05)
    for f in (c.front, c.rear):
        f.fill(WHITE)
        f.band(z0 - 1, 1.12, '#5b6064')
        f.band(1.98, 2.2, RED)
        f.rect(-0.5, 1.5, 0.5, 2.24, WHITE)
        f.band(3.7, h + 1, ROOF)
        f.poly(mirror([(1.08, 3.62, 0.1), (1.16, 2.36, 0.12)]), GLASSBLACK)
        f.window(-0.98, 2.62, 0.98, 3.52, r=0.08, frame=0)
        for y in (-1.02, 1.02):
            f.circle(y, 1.6, 0.17, '#5b6064')
    n = lambda: Nose(
        top=[(0, 1.9), (0.45, 2.7), (0.85, 3.5), (1.1, 3.8), (2.2, h)],
        low=[(0, 1.1), (0.45, z0)],
        wide=[(0, 0.86), (0.15, 0.93), (0.45, 0.97), (1.1, 1)],
        rings=5,
    )
    c.body(
        [(1.36, z0), (1.485, 1.0, 0.1), (1.485, 3.2, 0.3), (1.12, 3.86, 0.25), (0, h)],
        nose=n(),
        tail=n(),
        n=2,
        front_from=0.5,
        roof_from=0.8,
    )
    for front in (True, False):
        c.lamps([(1.02, 1.6)], r=0.12, front=front, n=8)
        c.lamps([(0, 2.5)], r=0.07, front=front, n=6)
        c.buffers(front=front, out=0.4)
    c.bogie(3.7, base=2.6, wheel=1.25)
    c.bogie(L - 3.7, base=2.6, wheel=1.25)
    c.under(6.0, L - 6.0, z=0.24)
    c.pantograph(3.6, z=h + 0.15, ahead=False)
    c.pantograph(L - 3.6, z=h + 0.15, up=False)
    c.gear(6.4, 11.7, 1.7, 0.22, colour='#9ba1a6', bevel=0)


@vehicle('sbb-db-ic2', px=38)
def ic2(v):
    engine(v)
    driving(v)
    coach(v)
