"""Zurich's Tram 2000: the Be 4/8 "Sänfte" (28.0 m, its middle part low) with a Be 2/4 "Pony" (15.4 m) behind it; 2.20 m wide. The last ones run as such trains of 45 m."""

from kit import vehicle, Nose
from ._tram_east import *

W, H, Z0 = 2.20, 3.16, 0.62
BLUE, WHITE, GREY = '#2a6db0', '#eceeed', '#c4c8c6'
PROFILE = [(1.04, Z0), (1.10, 0.75, 0.08), (1.10, 1.6, 0.4), (1.08, 2.85, 0.4), (0.98, 3.08, 0.12), (0, H)]
#: Upright, and narrower towards its end as seen from above: the walls draw in behind the first door.
NOSE = Nose(
    top=[(0, 1.55), (0.14, 3.02), (0.4, H)],
    low=[(0, 0.78), (0.4, Z0)],
    wide=[(0, 0.70), (0.06, 0.745), (0.4, 0.79), (1.9, 1)],
    rings=5,
    straight=True,
)
SILL, TOP, EDGE = 1.74, 2.82, 1.50


def wall(s, L, spans, doors, low=()):
    s.fill(WHITE)
    s.rect(-1, 0, L + 1, EDGE, BLUE)
    s.band(3.02, 3.4, BLUE)
    panes(s, spans, SILL, TOP, gap=0.22, r=0.12, frame=0.03)
    for x in doors:
        old_door(s, x)
    for a, b in low:
        s.rect(a, 0.95, b, 1.18, shade(BLUE, 0.78), r=0.03)


def old_door(s, x, wide=1.22, z0=0.66):
    """Four narrow leaves with a pane each, white above and blue below, the step folded up before them."""
    a = x - wide / 2
    s.rect(a - 0.03, z0, a + wide + 0.03, 2.92, '#3c4247', r=0.05)
    w = wide / 4
    for i in range(4):
        s.rect(a + i * w + 0.015, EDGE, a + (i + 1) * w - 0.015, 2.89, WHITE)
        s.rect(a + i * w + 0.015, z0 + 0.03, a + (i + 1) * w - 0.015, EDGE, BLUE)
        s.window(a + i * w + 0.06, 1.22, a + (i + 1) * w - 0.06, 2.76, r=0.09, frame=0, tint=GLASS)
    s.rect(a - 0.05, 0.62, a + wide + 0.05, 0.86, shade(BLUE, 0.86), r=0.03)


def nose(c, cab, tail=None):
    f = c.front
    f.fill(WHITE)
    f.rect(-2, 0, 2, EDGE, BLUE)
    f.rect(-2, 3.02, 2, 3.4, BLUE)
    f.window(-0.66, 1.70, 0.66, 2.88, r=0.1, tint=GLASS)
    f.rect(-0.7, 0.84, 0.7, 0.88, shade(BLUE, 0.7))
    c.body(PROFILE, nose=NOSE, tail=tail, roof_from=0.8, end=0.03, radius=0.08)
    c.lamps([(0.46, 1.24)], r=0.10, n=8)
    c.coupler(0.72, out=0.32, size=0.30)
    if cab:
        (
            mirror(c, -1, c.length - 0.5, z=2.75, drop=0.5, colour=BLACK),
            mirror(c, 1, c.length - 0.5, z=2.75, drop=0.5, colour=BLACK),
        )


def top(c, a, b, sign=False, boxes=()):
    """Grey roof with the grey boards along its edges (where the advertisements are), and over the cab the box with the line's number."""
    roof(c, '#a3a9ab', boxes=boxes)
    for s in (-1, 1):
        c.gear(a, b, 0.07, 0.42, z=H - 0.12, y=s * 0.95, colour=GREY, bevel=0)
    if sign:
        L = c.length
        c.gear(L - 1.75, L - 0.22, 1.50, 0.52, z=H - 0.10, colour=GREY, bevel=0.05)
        c.gear(L - 0.30, L - 0.19, 1.16, 0.40, z=H - 0.04, colour='#17191b', bevel=0.01)
        c.gear(L - 0.21, L - 0.175, 0.62, 0.17, z=H + 0.13, colour='#e9ecec', bevel=0, lods=(0,))
        c.gear(L - 0.21, L - 0.175, 0.9, 0.08, z=H + 0.02, colour='#e9ecec', bevel=0, lods=(0,))


@vehicle('vbz-tram2000', px=50)
def tram2000(v):
    # From the joint: a small pane, the second door, three windows, the first door, the cab.
    E = 10.05
    spans, gone = [(0.3, 0.95, 1), (2.75, 6.25, 3), (7.95, 9.35, 1)], [(1.25, 2.4, 1), (6.55, 7.6, 1)]
    join = (1.9, 0.75, 2.98)
    for name in 'az':
        c = v.car(name, E, W, H, Z0, join=join)
        doors = (1.82, 7.08)
        sides(
            c,
            lambda s, side: wall(
                s,
                E,
                spans + ([] if (side == 'right') == (name == 'a') else gone),
                doors if (side == 'right') == (name == 'a') else (),
                low=[(3.0, 3.7), (4.6, 5.3)],
            ),
        )
        c.doors = list(doors)
        nose(c, name == 'a')
        bogie(c, -0.30, wheel=0.66)
        bogie(c, E - 2.75, wheel=0.66)
        c.under(1.2, 5.6, z=0.42, wide=1.9)
        top(c, 0.3, E - 1.9, sign=name == 'a', boxes=[(0.6, 2.6, 1.4, 0.2)] if name == 'a' else [(2.0, 5.0, 1.4, 0.2)])
        if name == 'a':
            wire(c, 5.6, ahead=True)
    m = v.car('m', 6.0, W, H, 0.36, join=join)
    m.doors = [3.0]

    def low(s, side):
        wall(
            s,
            6.0,
            [(0.35, 1.05, 1), (1.27, 2.15, 1), (3.85, 4.75, 1), (4.97, 5.65, 1)]
            + ([] if side == 'right' else [(2.4, 3.6, 1)]),
            (),
        )
        if side == 'right':
            old_door(s, 3.0, z0=0.40)

    sides(m, low)
    m.body([(1.04, 0.36), *PROFILE[1:]], end=0.03)
    bogie(m, -0.30, wheel=0.66)
    m.under(0.5, 5.5, z=0.24, wide=1.9)
    top(m, 0.2, 5.8, boxes=[(1.0, 4.8, 1.3, 0.2)])
    # The pony: no cab, but a front of the same shape; a door at its rear, one in the middle and one before.
    P = 14.7
    c = v.car('pony', P, W, H, Z0, join=False)
    doors = (1.55, 6.75, 11.35)
    c.doors = list(doors)
    sides(
        c,
        lambda s, side: wall(
            s,
            P,
            [(2.5, 5.85, 3), (7.65, 10.45, 2), (12.4, 14.0, 1), (0.25, 0.75, 1)]
            + ([] if side == 'right' else [(1.05, 2.2, 1), (6.2, 7.3, 1), (10.8, 11.95, 1)]),
            doors if side == 'right' else (),
            low=[(2.6, 3.4), (3.8, 4.6)],
        ),
    )
    r = c.rear
    r.fill(WHITE)
    r.rect(-2, 0, 2, EDGE, BLUE)
    r.rect(-2, 3.02, 2, 3.4, BLUE)
    r.window(-0.62, SILL, 0.62, 2.80, r=0.1)
    nose(c, False, Nose(top=[(0, 3.04), (0.25, H)], wide=[(0, 0.82), (0.9, 1)], rings=2, straight=True))
    c.lamps([(0.55, 1.24)], r=0.09, front=False, n=6)
    c.coupler(0.72, out=0.3, size=0.28, front=False)
    bogie(c, 3.1, wheel=0.66)
    bogie(c, 10.9 + 0.4, wheel=0.66)
    c.under(4.6, 9.6, z=0.42, wide=1.9)
    top(c, 0.7, P - 1.9, boxes=[(3.0, 6.0, 1.4, 0.2)])
    wire(c, 10.6)
