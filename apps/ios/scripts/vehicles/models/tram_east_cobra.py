"""Zurich's "Cobra" (Be 5/6 3001-3088, 36.0 m, 2.40 m): five parts on single pairs of wheels at the tram's ends and under its joints; and the 19 of them in the Glattalbahn's livery."""

from kit import vehicle, Nose
from ._tram_east import *

W, H, Z0, END, MID = 2.40, 3.55, 0.24, 8.15, 5.93  # joints of 0.5
BLUE, WHITE = '#2b72b8', '#f0f2f2'
PROFILE = [
    (1.12, Z0),
    (1.19, 0.38, 0.08),
    (1.20, 1.2, 0.4),
    (1.18, 2.75, 0.6),
    (1.06, 3.32, 0.25),
    (0.90, 3.50, 0.1),
    (0, H),
]
NOSE = Nose(
    top=[(0, 0.72), (0.10, 1.00), (0.42, 1.45), (0.86, 2.75), (1.08, 3.22), (1.40, 3.46), (1.9, H)],
    low=[(0, 0.40), (0.45, Z0)],
    wide=[(0, 0.60), (0.10, 0.74), (0.35, 0.87), (0.9, 0.965), (1.7, 1)],
    rings=9,
)
SILL, TOP = 1.32, 2.72


def wall(s, L, doors, kind, look):
    look['wall'](s, L)
    if kind == 'end':
        panes(s, [(0.22, 1.36, 1), (1.56, 2.70, 1), (2.90, 4.18, 1)], SILL, TOP, r=0.12, frame=0.03)
        if doors:
            leaf(s, 5.10)
        else:
            panes(s, [(4.45, 5.75, 1)], SILL, TOP, r=0.12, frame=0.03)
        # The cab: black from the driver's window round to the windscreen and down to the lamps.
        s.poly(
            [
                (6.02, 1.22, 0.06),
                (6.75, 1.12, 0.3),
                (7.35, 0.93, 0.1),
                (L + 1, 0.93),
                (L + 1, 2.86),
                (6.02, 2.86, 0.06),
            ],
            BLACK,
        )
        s.poly([(6.12, 1.38, 0.08), (7.02, 1.38, 0.15), (6.86, 2.72, 0.12), (6.12, 2.72, 0.08)], GLASS, glass=1)
    elif kind == 'two':
        if doors:
            [leaf(s, x) for x in (1.05, L - 1.05)]
            panes(s, [(2.02, L - 2.02, 1)], SILL, TOP, r=0.12, frame=0.03)
        else:
            panes(s, [(0.28, L - 0.28, 3)], SILL, TOP, gap=0.24, r=0.12, frame=0.03)
    else:
        panes(s, [(0.28, 1.95, 1), (L - 1.95, L - 0.28, 1)], SILL, TOP, r=0.12, frame=0.03)
        if doors:
            leaf(s, L / 2)
        else:
            panes(s, [(2.2, L - 2.2, 1)], SILL, TOP, r=0.12, frame=0.03)


def leaf(s, x):
    door(s, x, 0.30, 2.76, frame='#2b2e31', leaf='#2b2e31', edge=0.03)


def end(c, first, look):
    f = c.front
    look['front'](f)
    f.poly(
        [
            (-1.3, 0.93),
            (-0.62, 0.86, 0.2),
            (0.62, 0.86, 0.2),
            (1.3, 0.93),
            (1.3, 2.86),
            (0.98, 2.86, 0.05),
            (-0.98, 2.86, 0.05),
            (-1.3, 2.86),
        ],
        BLACK,
    )
    f.window(-0.98, 1.32, 0.98, 2.70, r=0.14, frame=0, tint=GLASS)
    f.rect(-0.93, 2.94, 0.93, 3.23, '#0d0e10', r=0.06)
    f.rect(-0.82, 2.99, -0.56, 3.18, '#e9eef0', r=0.02)
    f.rect(-0.36, 3.03, 0.62, 3.14, '#d2c04a', r=0.02)
    f.rect(-0.28, 0.48, 0.28, 0.66, shade(look['low'], 0.72), r=0.04)
    for k in (-1, 1):
        f.poly(
            [(k * 0.62, 0.92, 0.03), (k * 1.02, 0.96, 0.04), (k * 1.05, 1.08, 0.04), (k * 0.70, 1.02, 0.04)], '#c9d0d4'
        )
    c.body(PROFILE, nose=NOSE, roof_from=0.86, end=0.03)
    c.lamps([(0.76, 0.97)], r=0.065, n=8)
    c.lamps([(0.92, 1.01)], r=0.05, n=8)
    if first:
        mirror(c, -1, END - 1.25, z=2.85, drop=0.62, colour='#e4e7e8')
        mirror(c, 1, END - 1.25, z=2.85, drop=0.62, colour='#e4e7e8')


def cobra(v, look):
    for name, L, kind in (('a', END, 'end'), ('z', END, 'end'), ('two', MID, 'two'), ('one', MID, 'one')):
        c = v.car(name, L, W, H, Z0, join=(W - 0.3, 0.32, H - 0.25))
        sides(c, lambda s, side: wall(s, L, (side == 'right') != (name == 'z'), kind, look))
        c.doors = {'end': [5.10], 'two': [1.05, L - 1.05], 'one': [L / 2]}[kind]
        if kind == 'end':
            end(c, name == 'a', look)
            axle(c, L - 2.6)
        else:
            c.body(PROFILE, end=0.03)
            axle(c, L - 0.35)
        axle(c, 0.35)
        c.under(0.8, L - (1.2 if kind == 'end' else 0.8), z=0.18, wide=1.9)
        roof(
            c,
            '#aab1b5',
            edge=look['edge'],
            wide=0.78,
            boxes={
                'a': [(0.4, 1.3, 1.5, 0.17), (3.7, 5.6, 1.5, 0.17)],
                'z': [(0.4, 2.8, 1.5, 0.17), (3.4, 5.4, 1.4, 0.15)],
                'two': [(0.5, 2.6, 1.55, 0.18), (3.2, 5.4, 1.55, 0.18)],
                'one': [(0.8, 5.0, 1.55, 0.18)],
            }[name],
        )
        if kind == 'end':
            look['brow'](c)
        if name == 'a':
            wire(c, 2.5, ahead=False)


def axle(c, x):
    """One pair of wheels; only its foot is seen."""
    from kit import shape as S

    for s in (-1, 1):
        P, F = S.disc((x, s * 0.62, 0.28), 0.28, 'y', s, 14, 0.12)
        c.add(P, F, '#5d6165')


def zh_wall(s, L):
    s.fill(WHITE)
    s.rect(-1, 0, L + 1, 1.18, BLUE)
    s.band(2.86, 3.08, BLUE)
    s.band(3.34, 3.345, '#00000018')


def zh_front(f):
    f.fill(BLUE)
    f.poly([(-1.3, 0.80), (-0.7, 0.70, 0.2), (0.7, 0.70, 0.2), (1.3, 0.80), (1.3, 1.1), (-1.3, 1.1)], WHITE)
    # A white frame holds the windscreen and its sign; above it the blue brow.
    f.rect(-1.3, 1.0, 1.3, 3.30, WHITE, r=0.2)


def zh_brow(c):
    """The blue forehead: from the sign back over the roof's round, and the white pillar behind the cab under it."""
    c.roof.rect(END - 2.35, -2, END + 1, 2, BLUE)
    for s in (c.side, c.left):
        s.poly([(END - 2.45, 3.6), (END - 2.2, 2.86), (END + 1, 2.86), (END + 1, 3.7)], BLUE)
        s.poly(
            [(6.9, 0.80), (END + 1, 0.74), (END + 1, 0.93), (7.3, 0.93), (6.6, 1.15), (6.0, 1.20), (6.0, 1.10)], WHITE
        )


@vehicle('vbz-cobra', px=50)
def zurich(v):
    cobra(v, dict(wall=zh_wall, front=zh_front, brow=zh_brow, edge='#eef0f0', low=BLUE))


# -- Glattalbahn: all light grey but for one blue line under the windows, which runs down to the lamps
PALE, LINE = '#e4e7e8', '#2f5fc0'


def vbg_wall(s, L):
    s.fill(PALE)
    s.band(1.06, 1.20, LINE)
    s.band(2.98, 2.99, '#00000022')
    s.band(3.34, 3.345, '#00000018')


def vbg_front(f):
    f.fill(PALE)
    f.poly([(-1.3, 0.88), (-0.62, 0.80, 0.2), (0.62, 0.80, 0.2), (1.3, 0.88), (1.3, 1.1), (-1.3, 1.1)], LINE)


def vbg_brow(c):
    for s in (c.side, c.left):
        s.poly(
            [
                (6.0, 1.06),
                (6.7, 1.02),
                (7.35, 0.86),
                (END + 1, 0.84),
                (END + 1, 0.93),
                (7.3, 0.93),
                (6.7, 1.13),
                (6.0, 1.20),
            ],
            LINE,
        )


@vehicle('vbg-cobra', px=50)
def glattal(v):
    cobra(v, dict(wall=vbg_wall, front=vbg_front, brow=vbg_brow, edge=PALE, low=PALE))
