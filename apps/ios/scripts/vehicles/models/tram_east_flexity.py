"""Bombardier/Alstom Flexity 2 of Zurich (Be 6/8 4001…, 42.86 m, 2.40 m) and Basel (Be 6/8 5001…, 42.9 m, and Be 4/6 6001…, 31.6 m, 2.30 m).
Ends and short parts stand on a bogie each, the long ones hang between them and have the double doors. Ends 6.55, long 5.95, short 4.15 m, joints of 0.6."""

from kit import vehicle, Nose
from ._tram_east import *

END, LONG, SHORT = 6.55, 5.95, 4.15
Z0 = 0.27
#: What is where, from the joint to the nose, or along the part: panes (from, to, how many), double doors, the bogie.
DOORS = (1.35, 4.60)


def cars(v, W, H, profile, wall, end, top, wire_on):
    """The five cars of a Flexity: `wall(s, L, right, kind)`, `end(c)` its front's picture and body, `top(c, kind)` the roof."""
    join = (W - 0.22, 0.35, H - 0.32)
    for name, L in (('a', END), ('z', END), ('d', LONG), ('b', SHORT), ('p', SHORT)):
        if name == 'p' and wire_on != 'p':
            continue
        c = v.car(name, L, W, H, Z0, join=join)
        own = -1 if name == 'z' else 1
        sides(
            c,
            lambda s, side: wall(
                s, L, (side == 'right') == (own == 1), 'end' if name in 'az' else 'long' if name == 'd' else 'short'
            ),
        )
        if name in 'az':
            c.doors = [3.42]
            end(c, name == 'a')
            bogie(c, 1.72)
        else:
            c.body(profile, end=0.03)
            c.doors = list(DOORS) if name == 'd' else []
        if name in 'bp':
            bogie(c, L / 2)
        else:
            c.under(0.3 if name == 'd' else 3.2, L - (0.3 if name == 'd' else 1.0), z=0.2, wide=W * 0.8)
        top(c, name)
        if name == wire_on:
            wire(c, L / 2 if name == 'p' else 2.6, ahead=False)


# -- Zurich
BLUE, WHITE = '#2a78b4', '#f0f2f2'
ZH = [
    (1.10, Z0),
    (1.18, 0.40, 0.08),
    (1.20, 1.2, 0.3),
    (1.20, 2.75, 0.5),
    (1.10, 3.45, 0.25),
    (0.92, 3.58, 0.1),
    (0, 3.60),
]
ZH_NOSE = Nose(
    top=[(0, 0.95), (0.06, 1.22), (0.30, 2.74), (0.46, 3.45), (0.62, 3.56), (1.0, 3.60)],
    low=[(0, 0.36), (0.4, Z0)],
    wide=[(0, 0.60), (0.07, 0.72), (0.22, 0.84), (0.55, 0.945), (1.15, 1)],
    rings=9,
)


def zh_wall(s, L, doors, kind):
    s.fill(BLUE)
    s.band(1.20, 1.28, WHITE)
    s.band(1.28, 2.76, BLACK)
    s.band(2.76, 3.8, WHITE)
    s.band(3.12, 3.135, '#00000022')
    if kind == 'end':
        panes(s, [(0.22, 2.78, 2)], 1.42, 2.62, gap=0.12)
        cover(s, 1.72, 1.42, Z0, 0.98)
        if doors:
            door(s, 3.42, 0.34, 2.70, wide=0.86, leaves=1, frame='#d5dadd')
        else:
            panes(s, [(3.05, 3.80, 1)], 1.42, 2.62)
        s.window(4.10, 1.26, L + 1, 2.70, r=0.08, frame=0, tint=GLASS)
        s.rect(5.28, 1.26, 5.36, 2.70, '#0f1113')
        s.poly([(4.1, 1.20), (5.9, 1.12), (L + 1, 1.12), (L + 1, 1.25), (4.1, 1.28)], WHITE)
        # (the white field of the lamps goes a little round the corner)
        s.rect(L - 0.62, 0.86, L + 1, 1.09, WHITE, r=0.1)
    elif kind == 'long':
        if doors:
            panes(s, [(2.22, 3.73, 1)], 1.42, 2.62)
            panes(s, [(0.14, 0.52, 1), (5.43, 5.81, 1)], 1.42, 2.62)
            for x in DOORS:
                door(s, x, 0.34, 2.70, frame='#aeb5ba')
        else:
            panes(s, [(0.24, L - 0.24, 3)], 1.42, 2.62, gap=0.14)
    else:
        panes(s, [(0.24, L - 0.24, 2)], 1.42, 2.62, gap=0.14)
        cover(s, L / 2, 1.42, Z0, 0.98)


def zh_end(c, first):
    f = c.front
    f.fill(BLUE)
    f.band(1.12, 1.24, WHITE)
    f.band(1.24, 2.76, BLACK)
    f.band(2.76, 3.8, WHITE)
    f.window(-1.3, 1.24, 1.3, 2.70, r=0, frame=0, tint=GLASS)
    f.rect(-0.90, 2.80, 0.90, 3.47, '#0d0f11', r=0.09)
    f.rect(-0.18, 3.13, 0.18, 3.42, '#3f62d8', r=0.02)
    f.rect(-0.5, 2.90, 0.5, 3.03, '#9fb4e8', r=0.02) if first else None
    for k in (-1, 1):
        f.rect(k * 0.34, 0.85, k * 1.3, 1.08, WHITE, r=0.11)
    f.band(0.735, 0.75, '#00000045')
    c.body(ZH, nose=ZH_NOSE, roof_from=0.8, end=0.03)
    c.lamps([(0.52, 0.965), (0.70, 0.965)], r=0.062, n=8)
    c.lamps([(0.86, 0.965)], r=0.055, n=8)


def zh_roof(c, name):
    boxes = {
        'a': [(0.5, 2.9, 1.5, 0.16), (3.4, 4.8, 1.3, 0.12)],
        'z': [(0.5, 2.6, 1.5, 0.16), (3.0, 4.6, 1.3, 0.12)],
        'd': [(0.5, 2.6, 1.55, 0.16), (3.2, 5.4, 1.55, 0.16)],
        'b': [(0.6, 3.5, 1.5, 0.14)],
        'p': [],
    }[name]
    roof(c, '#b9bfc3', edge='#e6e9ea', wide=0.80, boxes=boxes)


@vehicle('vbz-flexity', px=52)
def zurich(v):
    cars(v, 2.40, 3.60, ZH, zh_wall, zh_end, zh_roof, 'p')


# -- Basel
GREEN, DEEP = '#13894a', '#0f7a41'
BS = [
    (1.05, Z0),
    (1.13, 0.40, 0.08),
    (1.15, 1.2, 0.3),
    (1.15, 2.75, 0.5),
    (1.02, 3.40, 0.3),
    (0.80, 3.58, 0.15),
    (0, 3.62),
]
BS_NOSE = Nose(
    top=[(0, 0.80), (0.10, 1.05), (0.50, 2.05), (0.92, 2.95), (1.22, 3.38), (1.75, 3.62)],
    low=[(0, 0.42), (0.5, Z0)],
    wide=[(0, 0.56), (0.10, 0.70), (0.38, 0.85), (0.95, 0.955), (1.75, 1)],
    rings=9,
)


def bs_wall(s, L, doors, kind):
    s.fill(GREEN)
    s.band(2.86, 2.875, '#00000030')
    if kind == 'end':
        s.rect(-1, 1.30, 4.02, 2.74, BLACK)
        s.band(1.22, 1.29, WHITE, alpha=1)
        panes(s, [(0.2, 2.85, 2)], 1.42, 2.62)
        cover(s, 1.72, 1.45, Z0, 0.95)
        if doors:
            door(s, 3.42, 0.34, 2.68, wide=0.86, leaves=1, frame='#23272a')
        # The driver's window: its front edge follows the windscreen's, with a green pillar between them; the white line dips down to the bumper.
        s.poly([(4.02, 1.30, 0.02), (5.72, 1.30, 0.12), (5.30, 2.40, 0.3), (4.9, 2.74, 0.1), (4.02, 2.74, 0.02)], BLACK)
        s.poly(
            [(4.12, 1.40, 0.05), (5.55, 1.40, 0.1), (5.2, 2.3, 0.3), (4.85, 2.64, 0.1), (4.12, 2.64, 0.05)],
            GLASS,
            glass=1,
        )
        s.rect(5.35, 1.18, L + 1, 1.32, GREEN)
        s.line([(5.2, 1.255), (5.65, 1.20), (6.0, 1.05), (6.4, 0.94), (6.9, 0.92)], 0.08, WHITE, smooth=True)
    else:
        s.band(1.30, 2.74, BLACK)
        s.band(1.22, 1.29, WHITE)
        if kind == 'short':
            panes(s, [(0.2, L - 0.2, 2)], 1.42, 2.62)
            cover(s, L / 2, 1.45, Z0, 0.95)
        elif doors:
            panes(s, [(2.18, 3.77, 1), (0.14, 0.52, 1), (5.43, 5.81, 1)], 1.42, 2.62)
            for x in DOORS:
                door(s, x, 0.34, 2.68, frame='#3b4144')
        else:
            panes(s, [(0.2, L - 0.2, 3)], 1.42, 2.62)


def bs_end(c, first):
    f = c.front
    f.fill(GREEN)
    f.poly(
        [
            (-1.3, 1.34),
            (-0.98, 1.10, 0.2),
            (-0.72, 0.86, 0.25),
            (0.72, 0.86, 0.25),
            (0.98, 1.10, 0.2),
            (1.3, 1.34),
            (1.3, 1.20),
            (1.02, 0.98, 0.2),
            (0.76, 0.77, 0.25),
            (-0.76, 0.77, 0.25),
            (-1.02, 0.98, 0.2),
            (-1.3, 1.20),
        ],
        WHITE,
    )
    f.poly(
        [
            (-0.72, 0.87, 0.25),
            (0.72, 0.87, 0.25),
            (0.97, 1.16, 0.2),
            (0.93, 3.16, 0.18),
            (-0.93, 3.16, 0.18),
            (-0.97, 1.16, 0.2),
        ],
        '#14171a',
    )
    f.poly(
        [
            (-0.70, 1.12, 0.12),
            (0.70, 1.12, 0.12),
            (0.88, 1.30, 0.1),
            (0.84, 2.80, 0.1),
            (-0.84, 2.80, 0.1),
            (-0.88, 1.30, 0.1),
        ],
        GLASS,
        glass=1,
    )
    display(f, 2.84, 3.08, 0.78, number=first) if first else f.rect(-0.7, 2.86, 0.7, 3.08, '#0d0e0f', r=0.04)
    for k in (-1, 1):
        f.poly(
            [(k * 0.45, 0.93, 0.03), (k * 0.70, 0.96, 0.05), (k * 0.86, 1.18, 0.05), (k * 0.62, 1.05, 0.05)], '#3a4146'
        )
    c.body(BS, nose=BS_NOSE, roof_from=0.86, end=0.03)
    c.lamps([(0.64, 1.01)], r=0.055, n=8)
    c.lamps([(0.74, 0.62)], r=0.06, n=8)
    c.lamps([(0, 3.30)], r=0.06, n=6)
    if first:
        (
            mirror(c, 1, END - 1.7, z=2.95, drop=0.22, out=0.18, ahead=0.12, colour=GREEN),
            mirror(c, -1, END - 1.7, z=2.95, drop=0.22, out=0.18, ahead=0.12, colour=GREEN),
        )


def bs_roof(c, name):
    boxes = {
        'a': [(0.4, 1.4, 1.4, 0.16), (3.6, 4.7, 1.25, 0.13)],
        'z': [(0.5, 2.6, 1.4, 0.16), (3.0, 4.6, 1.2, 0.12)],
        'd': [(0.4, 2.7, 1.45, 0.17), (3.1, 5.5, 1.45, 0.17)],
        'b': [(0.5, 3.6, 1.4, 0.15)],
    }[name]
    roof(c, '#8f979a', edge=DEEP, wide=0.74, boxes=boxes)


@vehicle('bvb-flexity', px=52)
def basel(v):
    cars(v, 2.30, 3.62, BS, bs_wall, bs_end, bs_roof, 'a')
