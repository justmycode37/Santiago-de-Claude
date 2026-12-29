"""SBB RABe 501 "Giruno" (Stadler SMILE): eleven short cars over shared bogies, 202 m."""

from kit import vehicle, Nose
from .sbb_long_parts import WHITE, RED, NIGHT, GLASSBLACK, dark_ends, flush, mirror, on_both

W, H, Z0, ROOF = 2.90, 4.20, 0.34, '#3a3f44'
PROFILE = [
    (1.20, Z0),
    (1.38, 0.55, 0.12),
    (1.45, 1.15, 0.4),
    (1.45, 2.75, 0.8),
    (1.27, 3.56, 0.4),
    (0.84, 4.04, 0.4),
    (0, H),
]
BAND = (1.70, 2.72)


def livery(c):
    s = c.side
    s.fill(WHITE)
    s.band(Z0 - 1, 1.0, NIGHT)
    s.band(3.42, 3.56, RED)
    s.band(3.56, H + 1, ROOF)
    c.roof.fill(ROOF)


def glass(c, a, b, posts):
    c.side.rect(a, BAND[0], b, BAND[1], GLASSBLACK, r=0.05)
    c.side.windows(
        a + 0.15, b - 0.15, BAND[0] + 0.1, BAND[1] - 0.12, count=posts, gap=0.3, r=0.08, frame=0, tint='#262d33'
    )


def door(c, x):
    c.door(x, 0.62, 2.95, wide=1.0, leaves=1, colour=RED, pane=(1.1, 0.35), side=0.26)
    c.side.rect(x - 0.48, 2.76, x + 0.48, 2.93, '#2c4a8c')


def gear(c, a, b):
    """The flat hoods over the air conditioning, with their dark slats."""
    c.gear(a, b, 1.5, 0.15, colour='#555b60')


def middle(v, name, restaurant=False, pantograph=False):
    """It rests on the bogies it shares with the cars behind and before it."""
    c = v.car(name, 17.1, W, H, Z0)
    livery(c)
    dark_ends(c)
    if restaurant:
        c.side.rect(-1, 1.0, 20, 3.42, RED)
        glass(c, 1.2, 15.9, 8)
    else:
        glass(c, 0.75, 7.95, 4)
        glass(c, 9.15, 16.35, 4)
        door(c, 8.55)
    c.body(PROFILE, roof_from=0.8)
    c.bogie(-0.2, base=2.7)
    c.under(2.2, 14.9, z=0.22)
    if pantograph:
        c.pantograph(4.4, z=H + 0.1)
        c.gear(7.4, 9.8, 1.2, 0.2, colour='#8f959a')
        gear(c, 11.2, 15.6)
    else:
        gear(c, 1.4, 6.0)
        gear(c, 11.1, 15.7)


def end(v):
    c = v.car('end', 22.05, W, H, Z0)
    L = c.length
    livery(c)
    dark_ends(c, front=False)
    s, f, r = c.side, c.front, c.roof
    glass(c, 0.75, 4.5, 2)
    glass(c, 5.7, 12.3, 4)
    door(c, 5.1)
    s.rect(13.2, 1.15, 14.0, 3.0, '#e6e6e3', r=0.05)
    s.rect(13.2, 1.15, 14.0, 3.0, '#9a9fa2', r=0.05, width=0.035)
    s.window(L - 6.6, 2.35, L - 5.95, 3.05)
    s.poly([(L - 5.6, 1.0), (L - 3.0, 0.82), (L - 1.2, 0.56), (L + 1, 0.5), (L + 1, 1.2), (L - 5.6, 1.2)], WHITE)
    # The hood: red from the chin up both sides of the windscreen into the line under the roof.
    s.poly(
        [
            (L - 0.05, 1.5),
            (L - 0.9, 1.72),
            (L - 2.0, 2.12),
            (L - 3.3, 2.78),
            (L - 4.6, 3.28),
            (L - 6.2, 3.42),
            (L - 6.2, 3.57),
            (L + 1, 3.57),
            (L + 1, 1.5),
        ],
        RED,
    )
    s.poly(
        [
            (L - 1.9, 2.42),
            (L - 3.2, 3.05),
            (L - 4.5, 3.47),
            (L - 6.2, 3.57),
            (L - 6.2, H + 1),
            (L + 1, H + 1),
            (L + 1, 2.42),
        ],
        '#24282c',
    )
    f.fill(WHITE)
    f.band(Z0 - 1, 0.5, NIGHT)
    f.poly(mirror([(1.6, H + 1), (1.6, 2.0), (0.95, 1.62, 0.1), (0.7, 1.36, 0.15)]), RED)
    f.poly(mirror([(1.12, H + 1), (1.12, 3.0), (0.92, 2.34, 0.15), (0.3, 2.14, 0.1)]), '#1d2125')
    f.poly(mirror([(0.98, 3.58, 0.2), (0.96, 2.88, 0.1), (0.8, 2.42, 0.12)]), '#1d2328', glass=1)
    r.rect(L - 6.0, -1.1, L - 2.0, 1.1, '#24282c')
    r.rect(L - 2.0, -1.6, L + 1, 1.6, RED)
    on_both(r, [(L - 3.6, 1.5), (L - 3.2, 1.15), (L, 1.1), (L, 1.5)], RED)
    c.body(
        PROFILE,
        nose=Nose(
            top=[(0, 1.42), (0.2, 1.75), (0.9, 2.05), (1.8, 2.45), (3.1, 3.38), (4.3, 3.92), (5.8, H)],
            low=[(0, 0.75), (0.9, 0.42), (1.8, Z0)],
            wide=[(0, 0.56), (0.2, 0.71), (0.9, 0.87), (1.8, 0.945), (3.1, 0.985), (4.3, 1)],
            rings=8,
        ),
        n=3,
        front_from=0.36,
        roof_from=0.93,
    )
    flush(c, [(1.0, 1.88)], 0.19, 0.11, '#1f2327', lamp=False)
    flush(c, [(1.0, 1.87)], 0.11, 0.05, out=0.05)
    flush(c, [(0, 3.72)], 0.08, 0.04)
    c.bogie(-0.2, base=2.7)
    c.bogie(L - 6.6, base=2.7)
    c.under(2.2, L - 8.8, z=0.22)
    gear(c, 1.4, 6.0)
    gear(c, 9.4, 14.0)


@vehicle('sbb-rabe501', px=40)
def giruno(v):
    end(v)
    middle(v, 'mid')
    middle(v, 'pan', pantograph=True)
    middle(v, 'wr', restaurant=True)
