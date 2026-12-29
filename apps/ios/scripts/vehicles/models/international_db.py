"""DB's long distance trains to Switzerland: ICE 4 (BR 412), ICE 3neo (BR 408) and ICE 3 (BR 403)."""

from kit import vehicle
from .international import wrap, screen, both, nose, lamps, hull, hood

WHITE, RED, ROOF, SKIRT, BLACK = '#eef0f0', '#e2101c', '#d5d8da', '#c3c7ca', '#191c1f'


def side(c, windows, doors, stripe=(1.56, 1.80), glass=(2.02, 2.86), foot=(1.22, 3.30), skirt=0.62, gaps=2.05):
    """White, the red line under one dark band of windows, narrow doors with tall panes."""
    s = c.side
    s.fill(WHITE)
    s.band(c.z0, skirt, SKIRT)
    s.band(*stripe, RED)
    c.roof.fill(ROOF)
    s.fade(3.35, c.height, WHITE, ROOF)
    for a, b in windows:
        s.glazing(a, b, *glass, posts=[a + gaps * i for i in range(1, int((b - a) / gaps))], r=0.1)
    for x in doors:
        c.door(x, *foot, wide=0.92, colour=WHITE, leaves=1, pane=(0.85, 0.22), side=0.27)
    for x in doors:
        s.rect(x - 0.46, stripe[0], x + 0.46, stripe[1], RED)


def nose_line(c, back, tip, wide=0.24, z=1.56):
    """The red line sinks from the side to the nose and runs round it; `back`: where it begins to sink, metres behind the tip."""
    L = c.length
    n = 14
    P = [
        (L - back * (1 - i / n), z + (tip - z) * (lambda t: t * t * (3 - 2 * t))(min(1, i / n * 1.25)))
        for i in range(n + 1)
    ]
    c.side.rect(L - back, z - 0.02, L + 1, z + wide + 0.02, WHITE)
    c.side.poly([*P, *[(x, q + wide * (1 - 0.18 * (q < z - 0.2))) for x, q in P[::-1]]], RED)
    c.front.band(tip, tip + wide * 0.82, RED)


# -- ICE 4
W4, H4 = 2.852, 4.0
P4 = [
    (1.20, 0.34),
    (1.38, 0.62, 0.2),
    (1.426, 1.3, 0.5),
    (1.426, 2.0, 0.6),
    (1.30, 3.1, 0.8),
    (0.98, 3.74, 0.6),
    (0.5, 3.96, 0.4),
    (0, H4),
]


def ice4_mid(v, name, doors=(1.55, 26.35), hoods=((8.5, 13.5), (15.0, 20.0)), pantograph=False):
    c = v.car(name, 27.9, W4, H4, 0.34)
    side(c, [(2.6, 25.3)], doors)
    c.body(P4, n=3)
    for a, b in hoods:
        hood(c, a, b, 1.9, 0.22, 0.7)
    if pantograph:
        c.roof.rect(1.2, -0.95, 6.2, 0.95, '#9a9fa3', r=0.2)
        c.pantograph(3.6, z=H4 + 0.12)
    c.bogie(4.2, 2.3, frame='#6d7275')
    c.bogie(23.7, 2.3, frame='#6d7275')
    c.under(6.4, 21.5, z=0.3)
    return c


@vehicle('db-ice4', px=36)
def ice4(v):
    c = v.car('end', 28.6, W4, H4, 0.34)
    L = c.length
    side(c, [(1.6, 19.2)], (20.75,))
    s = c.side
    # The dark window before the door runs out to a point over the line's bend.
    nose_line(c, 6.0, 1.0)
    s.poly(
        [
            (21.65, 2.02, 0.06),
            (L - 4.1, 2.02, 0.1),
            (L - 3.72, 2.18, 0.12),
            (L - 4.75, 2.80, 0.3),
            (L - 5.3, 2.86, 0.1),
            (21.65, 2.86, 0.06),
        ],
        '#1d2328',
        glass=1,
    )
    c.front.fill(WHITE)
    c.front.band(1.0, 1.2, RED)
    hull(
        c,
        P4,
        nose=nose(
            [
                (0, 1.25, 0.66, 0.46),
                (0.08, 1.48, 0.54, 0.62),
                (0.32, 1.74, 0.44, 0.78),
                (1.2, 2.32, 0.34, 0.90),
                (2.2, 2.94, 0.34, 0.95),
                (3.4, 3.58, 0.34, 0.98),
                (4.6, 3.90, 0.34, 1),
                (5.8, H4, 0.34, 1),
            ],
            rings=7,
        ),
        n=2,
        front_from=0.34,
        roof_from=0.75,
    )
    c.front.line([(-1.2, 1.66), (1.2, 1.66)], 0.03, '#9da2a5')
    wrap(c, both([(0, 2.36), (0.84, 2.40, 0.12), (0.92, 3.0, 0.3), (0.80, 3.66, 0.25), (0, 3.74)]), '#53585c')
    screen(c, both([(0, 2.50), (0.70, 2.52, 0.1), (0.66, 3.36, 0.12), (0, 3.42)]))
    for y in (-1, 1):
        wrap(
            c,
            [(y * 0.72, 1.86, 0.05), (y * 1.0, 1.86, 0.06), (y * 0.96, 2.26, 0.05), (y * 0.74, 2.26, 0.05)],
            '#a4abb0',
        )
    lamps(c, [(0.86, 1.98), (0.85, 2.16)], 0.075, 0.045)
    lamps(c, [(0, 3.60)], 0.06, 0.036)
    c.bogie(4.2, 2.3, frame='#6d7275')
    c.bogie(23.4, 2.3, frame='#6d7275')
    c.under(6.4, 21.3, z=0.3)
    hood(c, 3.0, 8.0, 1.9, 0.22, 0.7)
    ice4_mid(v, 'mid')
    ice4_mid(v, 'pan', hoods=((8.5, 19.5),), pantograph=True)


# -- ICE 3neo and ICE 3: one body, two faces
W3, H3 = 2.93, 3.92
P3 = [
    (1.15, 0.32),
    (1.38, 0.62, 0.25),
    (1.465, 1.35, 0.5),
    (1.45, 2.0, 0.6),
    (1.27, 3.05, 0.8),
    (0.92, 3.66, 0.6),
    (0.45, 3.88, 0.4),
    (0, H3),
]
G3 = dict(stripe=(1.42, 1.66), glass=(1.94, 2.78), foot=(1.18, 3.2))


def velaro_mid(v, name, hoods, tall, doors=(1.3, 23.0), pantograph=False):
    c = v.car(name, 24.2, W3, H3, 0.32)
    side(c, [(2.3, 22.0)], doors, **G3)
    c.body(P3, n=3)
    for a, b in hoods:
        hood(c, a, b, 2.1, tall, 1.0)
    if pantograph:
        c.roof.rect(5.6, -0.95, 10.4, 0.95, '#a2a7aa', r=0.2)
        c.pantograph(8.0, z=H3 + 0.12)
    c.bogie(3.5)
    c.bogie(20.7)
    c.under(5.6, 18.6, z=0.28)
    return c


@vehicle('db-ice3neo', px=38)
def neo(v):
    c = v.car('end', 25.4, W3, H3, 0.32)
    L = c.length
    side(c, [(1.6, 16.6)], (17.75,), **G3)
    s = c.side
    nose_line(c, 6.6, 0.98, z=1.42)
    s.poly(
        [(18.6, 1.92, 0.06), (L - 5.05, 1.92, 0.1), (L - 4.62, 2.42, 0.1), (L - 5.4, 2.74, 0.4), (18.6, 2.78, 0.06)],
        '#1d2328',
        glass=1,
    )
    c.front.fill(WHITE)
    c.front.band(0.98, 1.18, RED)
    hull(
        c,
        P3,
        nose=nose(
            [
                (0, 1.15, 0.84, 0.26),
                (0.08, 1.36, 0.66, 0.46),
                (0.42, 1.72, 0.45, 0.70),
                (1.3, 2.18, 0.32, 0.89),
                (2.3, 2.68, 0.32, 0.96),
                (3.4, 3.26, 0.32, 0.99),
                (4.5, 3.62, 0.32, 1),
                (5.7, 3.84, 0.32, 1),
                (7.0, H3, 0.32, 1),
            ],
            rings=7,
        ),
        n=2,
        front_from=0.34,
        roof_from=0.75,
    )
    wrap(c, both([(0, 2.42), (0.5, 2.50), (0.86, 2.86), (0.84, 3.28), (0.5, 3.60), (0, 3.68)]), '#4d5257', smooth=True)
    screen(c, both([(0, 2.50), (0.46, 2.58), (0.76, 2.88), (0.66, 3.16), (0.35, 3.24), (0, 3.26)]), smooth=True)
    for y in (-1, 1):
        wrap(
            c, [(y * 0.68, 1.92, 0.05), (y * 0.94, 2.0, 0.06), (y * 1.0, 2.42, 0.05), (y * 0.80, 2.34, 0.05)], '#b4bbc0'
        )
    lamps(c, [(0.82, 2.06), (0.88, 2.24)], 0.08, 0.048)
    lamps(c, [(0, 3.46)], 0.06, 0.036)
    c.bogie(3.5)
    c.bogie(20.2)
    c.under(5.6, 18.0, z=0.28)
    hood(c, 0.6, 5.2, 2.1, 0.42, 1.2)
    velaro_mid(v, 'mid', ((0.4, 4.6), (19.4, 23.8)), 0.42)
    velaro_mid(v, 'pan', ((0.4, 4.8), (11.6, 23.8)), 0.42, pantograph=True)


@vehicle('db-ice3', px=38)
def ice3(v):
    c = v.car('end', 25.4, W3, H3, 0.32)
    L = c.length
    side(c, [(1.6, 17.0)], (18.1,), **G3)
    s = c.side
    nose_line(c, 6.6, 0.98, z=1.42)
    s.poly(
        [(18.9, 1.92, 0.06), (L - 4.9, 1.92, 0.1), (L - 3.9, 2.22, 0.1), (L - 5.0, 2.70, 0.7), (18.9, 2.80, 0.06)],
        '#1d2328',
        glass=1,
    )
    c.front.fill(WHITE)
    c.front.band(0.98, 1.18, RED)
    hull(
        c,
        P3,
        nose=nose(
            [
                (0, 1.15, 0.84, 0.30),
                (0.08, 1.36, 0.66, 0.50),
                (0.42, 1.72, 0.45, 0.73),
                (1.2, 2.14, 0.32, 0.90),
                (2.2, 2.68, 0.32, 0.97),
                (3.2, 3.18, 0.32, 0.99),
                (4.2, 3.55, 0.32, 1),
                (5.4, 3.80, 0.32, 1),
                (7.0, H3, 0.32, 1),
            ],
            rings=7,
        ),
        n=2,
        front_from=0.34,
        roof_from=0.75,
    )
    screen(
        c,
        both([(0, 2.42), (0.5, 2.46), (0.90, 2.72), (0.96, 3.04), (0.74, 3.36), (0.35, 3.50), (0, 3.52)]),
        smooth=True,
    )
    for y in (-1, 1):
        wrap(
            c,
            [(y * 0.62, 1.70, 0.05), (y * 0.92, 1.70, 0.06), (y * 0.92, 2.06, 0.05), (y * 0.72, 2.06, 0.05)],
            '#33383c',
        )
    lamps(c, [(0.80, 1.80), (0.82, 1.96)], 0.075, 0.045)
    lamps(c, [(0, 2.26)], 0.07, 0.042)
    c.bogie(3.5)
    c.bogie(20.2)
    c.under(5.6, 18.0, z=0.28)
    hood(c, 0.8, 4.6, 1.9, 0.24, 1.2)
    velaro_mid(v, 'mid', ((8.0, 14.5),), 0.2)
    velaro_mid(v, 'pan', ((1.0, 4.4), (13.0, 19.0)), 0.22, pantograph=True)
