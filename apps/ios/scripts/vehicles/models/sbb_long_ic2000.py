"""SBB IC2000, double-deck coaches of 26.8 m as after their renewal (2019-2024), with the driving car Bt; a Re 460 is at the other end."""

from kit import vehicle, Nose
from .sbb_long_parts import WHITE, RED, NIGHT, ROOF, GLASSBLACK, mirror, dark_ends, on_both, grid

W, H, Z0, LEN = 2.78, 4.60, 0.36, 26.4
PROFILE = [
    (1.18, Z0),
    (1.36, 0.6, 0.1),
    (1.39, 1.1, 0.3),
    (1.39, 2.7, 0.9),
    (1.18, 3.98, 0.4),
    (0.78, 4.48, 0.35),
    (0, H),
]
LOW, HIGH = (1.05, 1.85), (2.95, 3.72)


def livery(c):
    s = c.side
    s.fill(WHITE)
    s.band(Z0 - 1, 0.98, NIGHT)
    s.band(3.96, 4.05, RED)
    s.band(4.05, H + 1, ROOF)
    c.roof.fill(ROOF)
    for y in (-0.72, -0.36, 0.36, 0.72):
        c.roof.rect(0, y - 0.015, c.length, y + 0.015, '#3f4449')


def door(c, x):
    c.door(x, 0.55, 2.62, wide=1.2, leaves=1, colour=RED, pane=(0.75, 0.32), side=0.26)
    c.side.rect(x - 0.58, 2.42, x + 0.58, 2.6, '#2c4a8c')


def row(c, a, b, n, z, wall=GLASSBLACK):
    """Panes in a panel that joins them."""
    c.side.rect(a - 0.12, z[0] - 0.06, b + 0.12, z[1] + 0.06, wall, r=0.12)
    c.side.windows(a, b, *z, count=n, gap=0.3, r=0.14, frame=0.02, rim='#0c0e10')


def coach(v, name, doors=(7.1, 19.4), wall=GLASSBLACK, luggage=False):
    """`wall`: the colour between the windows, red for the restaurant. `luggage`: the first class car beside the engine, with a big door for bicycles and parcels."""
    c = v.car(name, LEN, W, H, Z0)
    livery(c)
    dark_ends(c)
    s = c.side
    row(c, 1.0, 18.9 if luggage else 25.4, 10 if luggage else 14, HIGH, wall)
    row(c, 8.4, 16.9 if luggage else 18.1, 5, LOW, wall)
    for x in doors:
        door(c, x)
    if luggage:
        s.rect(20.7, 1.0, 22.3, 2.95, '#e6e6e3', r=0.05)
        s.rect(20.7, 1.0, 22.3, 2.95, '#8c9195', r=0.05, width=0.04)
        s.window(21.0, 1.9, 21.95, 2.65)
        s.window(24.2, 1.95, 24.95, 2.75)
    else:
        s.rect(24.0, 1.4, 24.6, 2.1, '#cfd0ce', r=0.03)
    s.window(3.4, 1.95, 3.85, 2.65, r=0.1)
    s.rect(1.6, 1.4, 2.2, 2.1, '#cfd0ce', r=0.03)
    c.body(PROFILE, roof_from=0.8)
    c.bogie(3.2)
    c.bogie(23.2)
    c.under(5.6, 20.8, z=0.3)
    c.gear(3.0, 6.0, 1.6, 0.16, colour='#61676c')
    c.gear(20.4, 23.4, 1.6, 0.16, colour='#61676c')


def driving(v):
    c = v.car('bt', LEN, W, H, Z0)
    L = c.length
    livery(c)
    dark_ends(c, front=False)
    s, f, r = c.side, c.front, c.roof
    row(c, 1.0, 20.7, 11, HIGH)
    row(c, 8.4, 18.4, 5, LOW)
    for x in (7.1, 21.2):
        door(c, x)
    s.window(3.4, 1.95, 3.85, 2.65, r=0.1)
    s.rect(1.6, 1.4, 2.2, 2.1, '#cfd0ce', r=0.03)
    s.poly(
        [
            (L - 0.3, 1.15),
            (L - 0.42, 2.0),
            (L - 0.95, 2.95),
            (L - 1.6, 3.8),
            (L - 2.3, 4.05),
            (L - 3.2, 4.05),
            (L - 3.2, 4.3),
            (L + 1, 4.3),
            (L + 1, 1.15),
        ],
        RED,
    )
    s.poly(
        [(L - 2.75, 2.25, 0.08), (L - 1.05, 2.25, 0.08), (L - 1.35, 3.15, 0.1), (L - 2.75, 3.15, 0.1)],
        '#1d2328',
        glass=1,
    )
    s.rect(L - 2.02, 2.25, L - 1.95, 3.15, '#0f1214')
    f.fill(RED)
    f.band(Z0 - 1, 1.2, '#24282b')
    f.poly(mirror([(1.02, H + 1), (1.02, 3.95), (1.2, 2.3, 0.1), (0.55, 2.05), (0, 2.0)]), '#1f2327')
    f.poly(mirror([(0.92, 3.22, 0.12), (1.06, 2.36, 0.1), (0.5, 2.2, 0.2)]), '#1d2328', glass=1)
    f.rect(-0.2, 3.66, 0.2, 3.86, '#4a4f54', r=0.03)
    for y in (-0.86, 0.86):
        f.rect(y - 0.3, 1.38, y + 0.3, 1.6, '#2a2e32', r=0.05)
    r.poly([(L - 3.0, -1.0), (L - 3.0, 1.0), (L, 1.05), (L, -1.05)], '#1f2327')
    on_both(r, [(L - 3.2, 1.5), (L - 2.9, 1.0), (L, 1.04), (L, 1.5)], RED)
    grid(r, L - 6.4, -0.8, L - 4.2, 0.8, 5)
    c.body(
        PROFILE,
        nose=Nose(
            top=[(0, 1.95), (0.5, 2.82), (1.05, 3.62), (1.75, 4.22), (2.9, H)],
            low=[(0, 1.4), (0.15, 0.85), (0.5, Z0)],
            wide=[(0, 0.80), (0.15, 0.90), (0.5, 0.96), (1.75, 1)],
            rings=6,
        ),
        n=3,
        front_from=0.5,
        roof_from=0.8,
    )
    c.lamps([(0.86, 1.49)], bar=(0.36, 0.13))
    c.lamps([(0, 3.76)], r=0.08)
    c.buffers(out=0.45)
    c.bogie(3.2)
    c.bogie(L - 4.4)
    c.under(5.6, 19.4, z=0.3)
    c.gear(3.0, 6.0, 1.6, 0.16, colour='#61676c')


@vehicle('sbb-ic2000', px=38)
def ic2000(v):
    driving(v)
    coach(v, 'b')
    coach(v, 'ad', doors=(7.1,), luggage=True)
    coach(v, 'wr', doors=(7.1,), wall='#d0101f')
