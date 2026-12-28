"""Baselland Transport, yellow with a red line: Stadler Tango (Be 6/10 151-189, 45 m) and TINA (Be 8/10 4201-4225, 45.5 m), both 2.30 m wide and for one direction."""

from kit import vehicle, Nose
from ._tram_east import *

YELLOW, RED, DARK = '#f6cf12', '#dc2a24', '#3b4147'
W, Z0 = 2.30, 0.27
PROFILE = [
    (1.05, Z0),
    (1.13, 0.42, 0.08),
    (1.15, 1.2, 0.3),
    (1.15, 2.75, 0.5),
    (1.02, 3.28, 0.3),
    (0.78, 3.42, 0.15),
    (0, 3.46),
]
H = 3.46

# -- Tango: real bogies at its ends, short parts on one of their own, and one under the joint in the middle of the tram
TANGO_NOSE = Nose(
    top=[(0, 0.74), (0.10, 1.00), (0.48, 1.70), (0.95, 2.65), (1.22, 3.10), (1.75, H)],
    low=[(0, 0.42), (0.6, Z0)],
    wide=[(0, 0.52), (0.10, 0.70), (0.45, 0.87), (1.0, 0.96), (1.75, 1)],
    rings=9,
)
TANGO_TAIL = Nose(
    top=[(0, 0.95), (0.05, 1.15), (0.24, 2.80), (0.40, 3.30), (0.75, H)],
    low=[(0, 0.36), (0.3, Z0)],
    wide=[(0, 0.74), (0.08, 0.84), (0.3, 0.94), (0.75, 1)],
    rings=7,
)
LOW, TOP, STRIPE = 1.24, 2.66, (0.98, 1.13)


def tango_wall(s, spans, doors, shut):
    """Dark posts from the first to the last pane of a span (from, to, how many); yellow doors cut through the red line; `shut`: panes where the other wall has doors."""
    s.fill(YELLOW)
    s.band(*STRIPE, RED)
    s.band(2.93, 2.94, '#00000022')
    for a, b, n in spans + [(x - 0.62, x + 0.62, 1) for x in shut]:
        s.rect(a - 0.12, LOW - 0.08, b + 0.12, TOP + 0.02, DARK)
        panes(s, [(a, b, n)], LOW, TOP - 0.06, gap=0.1)
    for x in doors:
        door(s, x, 0.32, 2.66, frame=YELLOW, leaf='#d9b80e', edge=0.03, foot=0.12)


@vehicle('blt-tango', px=47)
def tango(v):
    join = (W - 0.3, 0.42, H - 0.2)

    def car(name, L, spans, doors, turned=False):
        c = v.car(name, L, W, H, Z0, join=join)
        c.doors = list(doors)
        sides(
            c,
            lambda s, side: tango_wall(
                s, spans, doors if (side == 'right') != turned else (), () if (side == 'right') != turned else doors
            ),
        )
        return c

    A, Z, S, M = 11.7, 8.6, 3.7, 6.7
    # The front part, from the joint: two doors with a pane between them, two panes over the bogie, the driver's door and window.
    a = car('a', A, [(2.18, 3.25, 1), (5.20, 8.10, 2)], (1.20, 4.22))
    f = a.front
    for s in (a.side, a.left):
        s.poly([(8.62, 1.02, 0.08), (10.75, 1.02, 0.35), (10.05, 2.72, 0.2), (8.62, 2.72, 0.08)], DARK)
        s.window(8.74, 1.14, 9.36, 2.60, frame=0)
        s.poly([(9.50, 1.18, 0.05), (10.52, 1.18, 0.2), (9.98, 2.60, 0.1), (9.50, 2.60, 0.05)], GLASS, glass=1)
        s.poly([(8.4, STRIPE[0]), (10.2, 0.92), (A + 1, 0.80), (A + 1, 0.92), (10.3, 1.04), (8.4, STRIPE[1])], RED)
        s.poly([(9.0, 3.02), (9.9, 3.02), (9.75, 3.12), (9.0, 3.12)], '#5c5620')
        cover(s, 7.35, 1.5, Z0, 0.86)
    f.fill(YELLOW)
    f.poly(
        [
            (-1.3, 0.93),
            (-0.6, 0.76, 0.3),
            (0.6, 0.76, 0.3),
            (1.3, 0.93),
            (1.3, 0.80),
            (0.62, 0.64, 0.3),
            (-0.62, 0.64, 0.3),
            (-1.3, 0.80),
        ],
        RED,
    )
    # The dark mask, round below and as wide as the roof above; the sign is in its top.
    f.poly(
        [(-0.93, 4), (-0.98, 1.9, 0.6), (-0.62, 0.92, 0.42), (0.62, 0.92, 0.42), (0.98, 1.9, 0.6), (0.93, 4)], '#363d43'
    )
    f.poly(
        [
            (-0.84, 2.74, 0.06),
            (-0.88, 1.9, 0.6),
            (-0.52, 1.08, 0.36),
            (0.52, 1.08, 0.36),
            (0.88, 1.9, 0.6),
            (0.84, 2.74, 0.06),
        ],
        GLASS,
        glass=1,
    )
    display(f, 2.80, 3.06, 0.7)
    a.body(PROFILE, nose=TANGO_NOSE, roof_from=0.86, end=0.03)
    a.roof.fill(YELLOW)
    a.lamps([(0.84, 1.03)], bar=(0.17, 0.09))
    bogie(a, 7.35, base=1.9, wheel=0.68)
    a.under(0.3, 5.6, z=0.2, wide=1.8)
    z = car('z', Z, [(2.12, 3.18, 1), (5.15, 7.25, 2)], (1.20, 4.10), turned=True)
    for s in (z.side, z.left):
        s.rect(7.62, 1.10, Z + 1, 2.66, DARK, r=0.05)
        s.window(7.70, LOW, Z + 1, TOP - 0.06, frame=0)
        s.rect(7.0, 2.98, 8.0, 3.08, '#5c5620')
        cover(s, 6.15, 1.45, Z0, 0.86)
    f = z.front
    f.fill(YELLOW)
    f.band(*STRIPE, RED)
    f.rect(-1.3, 1.20, 1.3, 2.74, DARK)
    f.window(-0.92, 1.28, 0.92, 2.62, r=0.08, frame=0)
    f.rect(-0.55, 2.80, 0.55, 3.02, '#0d0e0f', r=0.03)
    z.body(PROFILE, nose=TANGO_TAIL, roof_from=0.8, end=0.03)
    z.lamps([(0.78, 0.84)], bar=(0.20, 0.10))
    bogie(z, 6.15, base=1.9, wheel=0.68)
    z.under(0.3, 4.6, z=0.2, wide=1.8)
    b = car('s', S, [(0.30, S - 0.30, 2)], ())
    [cover(s, S / 2, 1.25, Z0, 0.80) for s in (b.side, b.left)]
    b.body(PROFILE, end=0.03)
    bogie(b, S / 2)
    # The two in the middle share a bogie, whose lid is seen under the joint: m behind it, n before it.
    for name, spans, doors, at in (
        ('m', [(2.02, 3.05, 1), (4.92, 6.42, 1)], (1.18, 3.92), M),
        ('n', [(0.28, 1.78, 1), (3.65, 4.68, 1)], (2.78, 5.52), 0),
    ):
        c = car(name, M, spans, doors)
        [s.rect(at - 1.0, 0.1, at + 1.0, 0.78, shade(YELLOW, 0.93), r=0.08) for s in (c.side, c.left)]
        c.body(PROFILE, end=0.03)
        c.under(*((0.3, 5.4) if at else (1.3, 6.4)), z=0.2, wide=1.8)
        bogie(c, M + 0.375 if at else -0.375, base=1.8, wheel=0.62, both=False)
    for c in v.cars:
        roof(
            c,
            '#8c9194',
            edge=YELLOW,
            wide=0.72,
            boxes={
                'a': [(0.5, 3.0, 1.4, 0.2, '#6d7377'), (3.6, 6.4, 1.4, 0.2, '#6d7377')],
                'z': [(0.6, 3.4, 1.4, 0.2, '#6d7377'), (4.0, 6.2, 1.3, 0.16, '#6d7377')],
                's': [(0.5, 3.2, 1.35, 0.17, '#6d7377')],
                'm': [(0.5, 2.9, 1.4, 0.2, '#6d7377'), (3.4, 6.0, 1.4, 0.2, '#6d7377')],
                'n': [(0.6, 3.2, 1.4, 0.2, '#6d7377'), (3.7, 6.2, 1.4, 0.2, '#6d7377')],
            }[c.name],
        )
    # (the windscreen reaches up into the roof: its sign is there, too)
    wire(a, 8.3, ahead=False)


# -- TINA: a black band of windows all along, both ends alike
TINA_NOSE = Nose(
    top=[(0, 0.62), (0.10, 1.00), (0.32, 1.35), (0.88, 2.95), (1.05, 3.27), (1.5, H)],
    low=[(0, 0.34), (0.4, Z0)],
    wide=[(0, 0.50), (0.10, 0.66), (0.38, 0.82), (1.1, 0.945), (2.4, 1)],
    rings=9,
)
BAND, INK = (1.18, 2.84), '#17191b'


def tina_wall(s, L, kind, doors):
    s.fill(YELLOW)
    s.band(*BAND, INK)
    s.band(0.92, 1.18, RED)
    if kind == 'end':
        for x in (1.23, 4.08):
            door(s, x, 0.32, 2.72, frame=YELLOW, leaf=INK, edge=0.06) if doors else panes(
                s, [(x - 0.6, x + 0.6, 1)], 1.42, 2.66
            )
        panes(s, [(2.22, 3.10, 1), (5.32, 6.92, 1)], 1.42, 2.66)
        if doors:
            s.rect(7.26, 0.66, 7.98, 2.76, '#0e0f10', r=0.04)
            s.window(7.34, 1.0, 7.90, 2.68, frame=0)
            s.rect(7.30, 1.0, 7.34, 2.3, '#c9cdcf')
            s.rect(7.90, 1.0, 7.94, 2.3, '#c9cdcf')
        # The driver's window, then the yellow frame of the front, which leans back with the windscreen.
        s.poly([(8.05, 1.06, 0.03), (8.86, 1.06, 0.12), (8.62, 2.74, 0.12), (8.05, 2.74, 0.03)], GLASS, glass=1)
        s.poly([(9.02, 0), (8.96, 0.92), (8.66, 2.84), (8.3, 3.05), (8.0, 4), (L + 1, 4), (L + 1, 0)], YELLOW)
        for i in range(5):
            s.rect(6.6 + i * 0.2, 2.98, 6.72 + i * 0.2, 3.14, '#6b601c')
        s.rect(-1, 2.84, 6.4, 2.86, '#00000022')
        lid(s, 6.62)
    elif kind == 'mid':
        for x in (1.23, 4.08):
            door(s, x, 0.32, 2.72, frame=YELLOW, leaf=INK, edge=0.06) if doors else panes(
                s, [(x - 0.6, x + 0.6, 1)], 1.42, 2.66
            )
        panes(s, [(2.22, 3.10, 1)], 1.42, 2.66)
    else:
        panes(s, [(0.45, L - 0.45, 1)], 1.32, 2.56)
        s.rect(1.3, 2.62, 2.5, 2.76, '#c8302a', r=0.02) if doors else None
        lid(s, L / 2)


def lid(s, x):
    cover(s, x, 1.38, Z0, 0.80)


@vehicle('blt-tina', px=48)
def tina(v):
    for name, L, kind in (('a', 9.55, 'end'), ('z', 9.55, 'end'), ('d', 5.32, 'mid'), ('s', 3.80, 'short')):
        c = v.car(name, L, W, H, Z0, join=(W - 0.3, 0.36, H - 0.14))
        sides(c, lambda s, side: tina_wall(s, L, kind, (side == 'right') != (name == 'z')))
        c.doors = [] if kind == 'short' else [1.23, 4.08]
        if kind == 'end':
            f = c.front
            f.fill(YELLOW)
            # One dark field from the lamps to the sign, all of it in a yellow frame.
            f.poly(
                [
                    (-0.66, 0.76, 0.12),
                    (0.66, 0.76, 0.12),
                    (0.92, 1.18, 0.15),
                    (0.86, 3.24, 0.22),
                    (-0.86, 3.24, 0.22),
                    (-0.92, 1.18, 0.15),
                ],
                INK,
            )
            f.poly(
                [
                    (-0.76, 1.30, 0.1),
                    (0.76, 1.30, 0.1),
                    (0.80, 1.45, 0.1),
                    (0.76, 2.76, 0.08),
                    (-0.76, 2.76, 0.08),
                    (-0.80, 1.45, 0.1),
                ],
                GLASS,
                glass=1,
            )
            display(f, 2.82, 3.05, 0.68, colour='#e9ecec')
            f.rect(-0.585, 2.86, -0.42, 3.01, '#d8322b', r=0.02)
            f.band(0.52, 0.53, '#00000030')
            c.body(PROFILE, nose=TINA_NOSE, roof_from=0.86, end=0.03)
            c.lamps([(0.64, 1.06)], bar=(0.26, 0.055))
            bogie(c, 6.62)
            c.under(0.3, 5.0, z=0.2, wide=1.8)
        else:
            c.body(PROFILE, end=0.03)
            bogie(c, L / 2) if kind == 'short' else c.under(0.3, L - 0.3, z=0.2, wide=1.8)
        g = '#5b6064'
        roof(
            c,
            '#82888b',
            edge=YELLOW,
            wide=0.74,
            boxes={
                'a': [(0.5, 3.0, 1.45, 0.17, g), (6.6, 7.7, 1.3, 0.13, g)],
                'z': [(0.6, 2.9, 1.45, 0.17, g), (3.2, 6.1, 1.45, 0.17, g)],
                'd': [(1.6, 4.5, 1.45, 0.17, g)],
                's': [(0.5, 1.7, 1.4, 0.15, g), (2.1, 3.3, 1.4, 0.15, g)],
            }[name],
        )
        if name == 'a':
            wire(c, 4.9, ahead=False)
