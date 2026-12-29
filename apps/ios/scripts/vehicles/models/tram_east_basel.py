"""Basel's older trams, all green with a white line: Siemens Combino (Be 6/8 301-328, 42.9 m) and the "Cornichon" (Be 4/4 477-502, 14 m) with its trailer (B4S, a low middle)."""

from kit import vehicle, Nose
from ._tram_east import *

GREEN, MINT, WHITE = '#13894a', '#17a06a', '#f0f2f1'  # (the Combino's green is the lighter one)

# -- Combino: the parts are as long as the Flexity's, the front is steep and has two big mirrors
W, H, Z0, END, LONG, SHORT = 2.30, 3.56, 0.27, 6.55, 5.95, 4.15
PROFILE = [
    (1.06, Z0),
    (1.13, 0.40, 0.08),
    (1.15, 1.2, 0.3),
    (1.15, 2.80, 0.5),
    (1.04, 3.34, 0.25),
    (0.84, 3.52, 0.12),
    (0, H),
]
NOSE = Nose(
    top=[(0, 0.82), (0.05, 1.12), (0.42, 2.80), (0.55, 3.38), (1.0, H)],
    low=[(0, 0.38), (0.42, Z0)],
    wide=[(0, 0.72), (0.05, 0.80), (0.42, 0.905), (1.0, 0.97), (1.6, 1)],
    rings=8,
)
SILL, TOP = 1.34, 2.72


def combino_wall(s, L, doors, kind):
    s.fill(MINT)
    s.band(1.20, 1.28, WHITE)
    s.band(0.62, 0.632, '#00000030')
    s.band(2.98, 2.99, '#00000030')
    white = dict(frame=WHITE, leaf='#2a2e31', edge=0.07, z0=0.34, z1=2.72)
    if kind == 'end':
        panes(s, [(0.2, 3.55, 3)], SILL, TOP, gap=0.05, frame=0.04)
        if doors:
            door(s, 4.12, wide=0.80, leaves=1, **white)
        s.poly(
            [(4.72, 1.12, 0.03), (6.05, 1.12, 0.1), (5.72, 2.84, 0.06), (5.22, 2.84, 0.05)]
            if doors
            else [(4.0, 1.12, 0.03), (6.05, 1.12, 0.1), (5.72, 2.84, 0.06), (4.7, 2.84, 0.05)],
            BLACK,
        )
        s.poly(
            [(4.92, 1.24, 0.03), (5.92, 1.24, 0.06), (5.64, 2.74, 0.05), (5.32, 2.74, 0.05)]
            if doors
            else [(4.22, 1.24, 0.03), (5.92, 1.24, 0.06), (5.64, 2.74, 0.05), (4.80, 2.74, 0.05)],
            GLASS,
            glass=1,
        )
        s.poly([(6.02, 1.20), (L + 1, 1.05), (L + 1, 1.0), (L + 1, 1.28), (6.0, 1.28)], MINT)
    elif kind == 'long':
        if doors:
            panes(s, [(2.18, 3.77, 1), (0.14, 0.55, 1), (5.40, 5.81, 1)], SILL, TOP, frame=0.04)
            for x in (1.35, 4.60):
                door(s, x, **white)
        else:
            panes(s, [(0.2, L - 0.2, 4)], SILL, TOP, gap=0.05, frame=0.04)
    else:
        panes(s, [(0.2, L - 0.2, 2)], SILL, TOP, gap=0.05, frame=0.04)
    if kind != 'long':
        x = 1.75 if kind == 'end' else L / 2
        s.rect(x - 1.3, Z0, x + 1.3, Z0 + 0.09, '#1c1e20', r=0.04)


def combino_end(c, first):
    f = c.front
    f.fill(MINT)
    f.poly(
        [
            (-0.88, 2.9, 0.05),
            (-0.92, 1.27, 0.32),
            (-0.35, 1.10, 0.4),
            (0.35, 1.10, 0.4),
            (0.92, 1.27, 0.32),
            (0.88, 2.9, 0.05),
        ],
        BLACK,
    )
    f.poly(
        [
            (-0.84, 2.80, 0.05),
            (-0.87, 1.32, 0.3),
            (-0.33, 1.15, 0.4),
            (0.33, 1.15, 0.4),
            (0.87, 1.32, 0.3),
            (0.84, 2.80, 0.05),
        ],
        GLASS,
        glass=1,
    )
    f.rect(-0.96, 2.84, 0.96, 3.34, '#101213', r=0.07)
    display(f, 2.92, 3.24, 0.84, colour='#d8b23a')
    f.rect(-0.36, 0.72, 0.36, 0.86, '#191b1d', r=0.03)
    [f.circle(k * 0.80, 0.98, 0.115, '#2a2e30') for k in (-1, 1)]
    [f.circle(k * 0.60, 0.84, 0.08, '#8e1b1e') for k in (-1, 1)]
    c.body(PROFILE, nose=NOSE, roof_from=0.82, end=0.03)
    c.lamps([(0.80, 0.98)], r=0.085, n=8)
    c.lamps([(0.60, 0.84)], r=0.055, n=6)
    if first:
        [mirror(c, k, END - 0.85, z=2.72 + 0.35, drop=0.72, out=0.3, ahead=0.5) for k in (1, -1)]


@vehicle('bvb-combino', px=52)
def combino(v):
    for name, L, kind in (('a', END, 'end'), ('z', END, 'end'), ('d', LONG, 'long'), ('b', SHORT, 'short')):
        c = v.car(name, L, W, H, Z0, join=(W - 0.25, 0.35, H - 0.22))
        sides(c, lambda s, side: combino_wall(s, L, (side == 'right') != (name == 'z'), kind))
        c.doors = {'end': [4.12], 'long': [1.35, 4.60], 'short': []}[kind]
        if kind == 'end':
            combino_end(c, name == 'a')
            bogie(c, 1.75)
        else:
            c.body(PROFILE, end=0.03)
        if kind == 'short':
            bogie(c, L / 2)
        else:
            c.under(0.3 if kind == 'long' else 3.3, L - (0.3 if kind == 'long' else 1.0), z=0.2, wide=1.85)
        roof(
            c,
            '#7d8588',
            edge=MINT,
            wide=0.72,
            boxes={
                'a': [(0.4, 2.0, 1.3, 0.18, '#8d9498')],
                'z': [(0.5, 2.5, 1.35, 0.18, '#8d9498'), (3.0, 4.8, 1.2, 0.14, '#8d9498')],
                'd': [(0.5, 2.7, 1.35, 0.2, '#8d9498'), (3.2, 5.4, 1.35, 0.2, '#8d9498')],
                'b': [(0.6, 3.5, 1.35, 0.17, '#8d9498')],
            }[name],
        )
        if name == 'a':
            wire(c, 3.5, ahead=False)


# -- Cornichon: a short old tram, its front narrow and upright, a green box on its roof
OW, OH, OZ = 2.20, 3.36, 0.62
OLD = [(1.03, OZ), (1.10, 0.76, 0.08), (1.10, 1.6, 0.4), (1.08, 2.95, 0.4), (0.98, 3.24, 0.14), (0, OH)]
OLD_NOSE = Nose(
    top=[(0, 1.55), (0.12, 3.24), (0.35, OH)],
    low=[(0, 0.74), (0.35, OZ)],
    wide=[(0, 0.70), (0.06, 0.74), (0.35, 0.79), (2.0, 1)],
    rings=5,
    straight=True,
)
LINE = 1.58


def old_wall(s, L, spans, doors):
    s.fill(GREEN)
    s.band(LINE, LINE + 0.06, WHITE)
    panes(s, spans, 1.76, 2.86, gap=0.14, r=0.08, frame=0.03)
    for a, b, n in spans:
        w = (b - a + 0.14) / n
        for i in range(n):
            s.rect(a + i * w, 2.50, a + (i + 1) * w - 0.14, 2.54, '#8d9599')  # (the hinged upper pane)
    for x, wide in doors:
        s.rect(x - wide / 2 - 0.06, 0.60, x + wide / 2 + 0.06, 3.02, WHITE, r=0.03)
        s.rect(x - wide / 2, 0.60, x + wide / 2, 2.97, GREEN)
        n = 4 if wide > 1 else 2
        for i in range(n):
            a = x - wide / 2 + i * wide / n
            s.window(a + 0.045, 1.02, a + wide / n - 0.045, 2.84, r=0.07, frame=0)


@vehicle('bvb-cornichon', px=50)
def cornichon(v):
    L = 13.35
    c = v.car('motor', L, OW, OH, OZ, join=False)
    doors = [(1.35, 1.22), (6.55, 1.22), (10.75, 0.9)]
    sides(
        c,
        lambda s, side: old_wall(
            s,
            L,
            [(2.25, 5.65, 3), (7.45, 10.0, 2), (0.2, 0.55, 1)]
            + ([] if side == 'right' else [(0.8, 2.0, 1), (5.9, 7.2, 1), (10.25, 11.1, 1)]),
            doors if side == 'right' else (),
        ),
    )
    for s in (c.side, c.left):
        s.window(11.5, 1.72, 12.95, 2.92, r=0.1)
        s.grille(3.0, 0.98, 3.7, 1.34, GREEN)
        s.grille(8.2, 0.98, 8.9, 1.34, GREEN)
    f = c.front
    f.fill(GREEN)
    f.band(LINE, LINE + 0.06, WHITE)
    f.window(-0.68, 1.72, 0.68, 2.90, r=0.08)
    f.rect(-0.7, 2.96, 0.7, 3.32, '#121415', r=0.05)
    f.rect(-0.42, 3.06, 0.42, 3.27, '#e2e4e2', r=0.02)
    f.rect(-0.42, 2.99, 0.42, 3.04, '#c8cac8')
    f.rect(-0.72, 0.96, 0.72, 1.0, GREEN)
    f.rect(-0.2, 1.12, 0.2, 1.34, GREEN, r=0.02)
    r = c.rear
    r.fill(GREEN)
    r.band(LINE, LINE + 0.06, WHITE)
    r.window(-0.62, 1.76, 0.62, 2.86, r=0.08)
    r.rect(-0.3, 2.98, 0.3, 3.22, '#121415', r=0.03)
    c.body(
        OLD,
        nose=OLD_NOSE,
        tail=Nose(top=[(0, 3.24), (0.2, OH)], wide=[(0, 0.87), (0.7, 1)], rings=2, straight=True),
        roof_from=0.8,
        radius=0.08,
    )
    c.lamps([(0, 1.23)], bar=(0.30, 0.14))
    c.lamps([(0.55, 1.23)], r=0.08, front=False)
    c.coupler(0.70, out=0.4, size=0.32)
    c.coupler(0.70, out=0.3, size=0.28, front=False)
    bogie(c, 3.05, base=1.75, wheel=0.66)
    bogie(c, 9.75, base=1.75, wheel=0.66)
    c.under(4.6, 8.2, z=0.42, wide=1.9)
    c.doors = [d[0] for d in doors]
    roof(c, '#9aa19f', edge=GREEN, wide=0.80, boxes=[(3.6, 6.2, 1.3, 0.2)])
    c.gear(L - 1.95, L - 0.3, 1.35, 0.36, z=OH - 0.08, colour=GREEN, bevel=0.1)
    wire(c, 9.4)
    mirror(c, -1, L - 0.6, z=2.7, drop=0.42), mirror(c, 1, L - 0.6, z=2.7, drop=0.42)
    # The trailer: some twenty years older, rounder, its middle low.
    T = 13.5
    t = v.car('trailer', T, OW, 3.20, 0.60, join=False)
    doors = [(2.0, 1.0), (6.75, 1.25), (11.5, 1.0)]
    shape = [(1.0, 0.60), (1.10, 0.8, 0.1), (1.10, 1.6, 0.4), (1.06, 2.75, 0.4), (0.86, 3.08, 0.25), (0, 3.20)]

    def side(s, which):
        old_wall(
            s,
            T,
            [(0.35, 1.25, 1), (2.75, 5.9, 3), (7.6, 10.75, 3), (12.25, 13.15, 1)]
            + ([] if which == 'right' else [(1.5, 2.5, 1), (6.15, 7.35, 1), (11.0, 12.0, 1)]),
            doors if which == 'right' else (),
        )
        s.band(3.02, 4, '#b9bfbe')

    sides(t, side)
    for q in (t.front, t.rear):
        q.fill(GREEN)
        q.band(LINE, LINE + 0.06, WHITE)
        q.window(-0.5, 1.76, 0.5, 2.80, r=0.12)
        q.band(3.02, 4, '#b9bfbe')
        [q.window(k * 0.60, 1.76, k * 0.92, 2.80, r=0.08) for k in (1,)]
        q.window(-0.92, 1.76, -0.60, 2.80, r=0.08)
    e = Nose(
        top=[(0, 2.85), (0.10, 3.02), (0.5, 3.20)],
        low=[(0, 0.70), (0.2, 0.60)],
        wide=[(0, 0.72), (0.05, 0.80), (0.25, 0.90), (0.9, 1)],
        rings=6,
    )
    t.body(shape, nose=e, tail=e, roof_from=0.75, radius=0.08)
    t.lamps([(0.62, 1.2)], r=0.08, front=False)
    t.under(4.9, 8.6, z=0.28, wide=1.9)
    bogie(t, 3.1, wheel=0.66)
    bogie(t, 10.4, wheel=0.66)
    t.doors = [d[0] for d in doors]
    t.coupler(0.70, out=0.3, size=0.28)
    t.coupler(0.70, out=0.3, size=0.28, front=False)
    roof(t, '#b9bfbe', boxes=[(4.6, 8.8, 0.9, 0.14, '#aab1b0')])
