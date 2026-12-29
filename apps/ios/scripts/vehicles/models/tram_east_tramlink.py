"""Stadler Tramlink for both directions, seven parts, 44.1 m, 2.40 m wide: the Limmattalbahn's (Aargau Verkehr 8001-8008), white and dark blue, and the Waldenburgerbahn's (BLT 101-110), yellow, black and red."""

from kit import vehicle, Nose
from ._tram_east import *

# From the maker's drawing: ends 7.12, parts with doors 6.07, on bogies 3.93, joints 0.64.
W, H, Z0, END, LONG, SHORT = 2.40, 3.50, 0.28, 7.12, 6.07, 3.93
PROFILE = [
    (1.12, Z0),
    (1.19, 0.45, 0.08),
    (1.20, 1.2, 0.3),
    (1.20, 2.80, 0.5),
    (1.10, 3.30, 0.22),
    (0.90, 3.46, 0.1),
    (0, H),
]
NOSE = Nose(
    top=[(0, 0.98), (0.12, 1.20), (0.34, 1.42), (0.76, 2.96), (0.84, 3.34), (1.3, H)],
    low=[(0, 0.44), (0.4, Z0)],
    wide=[(0, 0.58), (0.10, 0.70), (0.40, 0.84), (0.9, 0.93), (1.9, 1)],
    rings=9,
)
SILL, TOP = 1.32, 2.62


def tramlink(v, look):
    for name, L, kind in (
        ('end', END, 'end'),
        ('two', LONG, 'two'),
        ('one', LONG, 'one'),
        ('b', SHORT, 'short'),
        ('p', SHORT, 'short'),
    ):
        c = v.car(name, L, W, H, Z0, join=(W - 0.25, 0.4, H - 0.12))
        s = c.side
        look['wall'](s, L, kind)
        doors = {'end': [(4.46, 0.86)], 'two': [(1.36, 1.3), (4.71, 1.3)], 'one': [(L / 2, 1.3)], 'short': []}[kind]
        c.doors = [d[0] for d in doors]
        panes(
            s,
            {
                'end': [(0.42, 3.50, 3)],
                'two': [(2.35, 3.72, 1)],
                'one': [(0.40, 1.90, 1), (4.17, 5.67, 1)],
                'short': [(0.42, 3.51, 3)],
            }[kind],
            SILL,
            TOP,
            gap=0.06,
            r=0.04,
        )
        for x, w in doors:
            door(s, x, 0.36, 2.66, wide=w, leaves=1 if w < 1 else 2, frame=look['door'], leaf=BLACK, edge=0.07)
        if kind == 'end':
            s.poly([(5.24, 1.14, 0.03), (6.90, 1.14, 0.05), (6.55, 2.98, 0.05), (5.24, 2.78, 0.03)], BLACK)
            s.poly([(5.32, 1.24, 0.03), (6.38, 1.24, 0.08), (6.16, 2.66, 0.1), (5.32, 2.66, 0.03)], GLASS, glass=1)
            s.poly([(6.40, 2.80), (L, 2.80), (L, 3.40), (6.2, 3.30)], BLACK)
            f = c.front
            look['front'](f)
            f.poly(
                [
                    (-1.3, 1.30),
                    (-0.8, 1.22, 0.1),
                    (0.8, 1.22, 0.1),
                    (1.3, 1.30),
                    (1.3, 2.90),
                    (0.98, 3.36, 0.15),
                    (-0.98, 3.36, 0.15),
                    (-1.3, 2.90),
                ],
                BLACK,
            )
            f.window(-0.92, 1.34, 0.92, 2.88, r=0.08, frame=0)
            display(f, 2.98, 3.24, 0.82, colour='#eceeee')
            look['nose'](f)
            c.body(PROFILE, nose=NOSE, roof_from=0.86, end=0.03)
            c.lamps([(0.60, 1.08), (0.76, 1.08)], r=0.06, n=8)
            bogie(c, 1.95)
            c.under(3.4, 6.2, z=0.2, wide=1.9)
            c.gear(6.02, 6.20, 0.18, 0.16, z=H - 0.03, colour=BLACK, lods=(0,))
            c.lamps([(0, 3.44)], r=0.05, n=6)
            for k in (-1, 1):
                c.add(*box(5.55, 5.85, k * 1.16, k * 1.30, 2.92, 3.10), look['camera'])
        else:
            c.body(PROFILE, end=0.03)
        if kind == 'short':
            bogie(c, L / 2)
        elif kind != 'end':
            c.under(0.3, L - 0.3, z=0.2, wide=1.9)
        x = {'end': 1.95, 'short': L / 2}.get(kind)
        if x:
            s.rect(x - 1.25, 0.1, x + 1.25, Z0 + 0.09, '#1c1e20', r=0.04)
        g = look['gear']
        roof(
            c,
            look['roof'],
            edge=look['edge'],
            wide=0.78,
            boxes={
                'end': [(0.6, 1.9, 1.5, 0.17, g), (2.4, 3.7, 1.5, 0.17, g)],
                'two': [(0.8, 3.0, 1.5, 0.18, g), (3.6, 5.2, 1.5, 0.18, g)],
                'one': [(0.5, 2.4, 1.5, 0.18, g), (3.6, 5.5, 1.5, 0.18, g)],
                'b': [(0.8, 2.6, 1.4, 0.15, g)],
                'p': [],
            }[name],
        )
        if name == 'p':
            wire(c, 2.2, ahead=False)


def box(x0, x1, y0, y1, z0, z1):
    from kit import shape as S

    y0, y1 = sorted((y0, y1))
    return S.box(x0, x1, y0, y1, z0, z1, 0.03, foot=True)


# -- Limmattalbahn
WHITE, NAVY = '#f1f3f4', '#2a2e6e'


def ava_wall(s, L, kind):
    s.fill(WHITE)
    s.band(SILL - 0.10, 2.70, NAVY)
    s.band(2.92, 3.42, NAVY)
    s.band(1.06, 1.09, NAVY)
    if kind == 'end':
        # The nose stays white up over the roof; the blue ends behind it, and is round the first door from top to bottom.
        s.poly([(5.24, -1), (END + 1, -1), (END + 1, 5), (5.24, 5)], WHITE)
        s.rect(3.92, 0, 5.24, 2.92, NAVY)
        s.rect(-1, 2.70, 3.92, 2.92, WHITE)
        s.poly([(5.24, 1.09), (END + 1, 1.16), (END + 1, 1.24), (5.24, 1.16)], NAVY)
    elif kind != 'short':
        for a, b in ((0.62, 2.10), (3.97, 5.45)) if kind == 'two' else ((2.29, 3.78),):
            s.rect(a, 0.1, b, 2.72, NAVY)


def ava_nose(f):
    f.band(0.80, 0.815, '#00000035')
    f.poly(
        [
            (-1.3, 1.24),
            (-0.8, 1.17, 0.1),
            (0.8, 1.17, 0.1),
            (1.3, 1.24),
            (1.3, 1.31),
            (0.8, 1.24, 0.1),
            (-0.8, 1.24, 0.1),
            (-1.3, 1.31),
        ],
        NAVY,
    )
    [f.circle(k * 0.90, 1.08, 0.07, '#d9502e') for k in (-1, 1)]


@vehicle('ava-tramlink', px=52)
def limmattal(v):
    tramlink(
        v,
        dict(
            wall=ava_wall,
            front=lambda f: f.fill(WHITE),
            nose=ava_nose,
            door=WHITE,
            roof='#9aa0a6',
            edge='#c9ced4',
            gear='#80868c',
            camera=WHITE,
        ),
    )


# -- Waldenburgerbahn
YELLOW, RED = '#f6cf12', '#dc2a24'


def wb_wall(s, L, kind):
    s.fill(YELLOW)
    s.band(1.16, 2.78, BLACK)
    s.band(0.94, 1.16, RED)
    if kind == 'end':
        s.poly([(5.1, 0.80), (END + 1, 0.80), (END + 1, 1.25), (5.1, 1.25)], YELLOW)
        s.poly([(4.8, 1.16), (4.8, 0.94), (6.35, 1.16)], RED)
        s.poly([(6.3, 1.0), (END + 1, 0.94), (END + 1, 1.3), (5.2, 1.3), (5.2, 1.16)], BLACK)


def wb_nose(f):
    f.poly(
        [
            (-1.3, 0.94),
            (-0.7, 0.96),
            (-0.5, 1.12, 0.05),
            (0.5, 1.12, 0.05),
            (0.7, 0.96),
            (1.3, 0.94),
            (1.3, 1.3),
            (-1.3, 1.3),
        ],
        BLACK,
    )
    f.band(0.72, 0.735, '#00000035')


@vehicle('blt-tramlink', px=52)
def waldenburg(v):
    tramlink(
        v,
        dict(
            wall=wb_wall,
            front=lambda f: f.fill(YELLOW),
            nose=wb_nose,
            door=YELLOW,
            roof='#82888b',
            edge=YELLOW,
            gear='#5b6064',
            camera=YELLOW,
        ),
    )
