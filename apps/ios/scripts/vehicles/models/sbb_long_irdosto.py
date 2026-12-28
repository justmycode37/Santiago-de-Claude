"""SBB RABe 512 "IR-Dosto" (Stadler KISS): six cars, 151.9 m."""

from kit import vehicle, Nose
from .sbb_long_parts import WHITE, RED, NIGHT, ROOF, GLASSBLACK, dark_ends, mirror, on_both

W, H, Z0 = 2.80, 4.595, 0.28
PROFILE = [
    (1.18, Z0),
    (1.36, 0.45, 0.1),
    (1.40, 1.0, 0.3),
    (1.40, 3.1, 0.5),
    (1.24, 4.12, 0.3),
    (0.84, 4.47, 0.3),
    (0, H),
]
LOW, HIGH = (1.0, 1.86), (2.98, 3.80)


def livery(c):
    s = c.side
    s.fill(WHITE)
    s.band(Z0 - 1, 0.58, NIGHT)
    s.band(4.06, 4.14, RED)
    s.band(4.14, H + 1, ROOF)
    c.roof.fill(ROOF)
    for y in (-0.6, 0.6):
        c.roof.rect(0, y - 0.02, c.length, y + 0.02, '#3d4246')


def saloon(c, doors):
    """A black panel with six or seven panes on both floors: above over the doors, below between them."""
    s = c.side
    a, b = doors
    s.glazing(a - 0.35, b + 0.45, *HIGH, posts=[a - 0.35 + 1.67 * i for i in range(1, 7)], r=0.1, post='#454b50')
    s.glazing(
        a + 1.35, b - 1.35, *LOW, posts=[a + 1.35 + (b - a - 2.7) / 5 * i for i in range(1, 5)], r=0.1, post='#454b50'
    )
    for x in doors:
        c.door(x, 0.52, 2.55, wide=1.35, colour=RED, pane=(0.75, 0.3), side=0.2)
        s.rect(x - 0.66, 2.42, x + 0.66, 2.54, '#2c4a8c')


def middle(v, name, pantograph=False):
    c = v.car(name, 24.45, W, H, Z0)
    livery(c)
    dark_ends(c)
    saloon(c, (6.7, 17.75))
    s = c.side
    for x in (3.4, 4.3, 19.6, 20.5):
        s.window(x, 1.95, x + 0.55, 2.85, r=0.12)
    c.body(PROFILE)
    c.bogie(3.0)
    c.bogie(21.45)
    c.under(5.2, 19.2, z=0.22)
    c.gear(1.6, 5.6, 1.7, 0.18, colour='#6f757a')
    c.gear(18.8, 22.8, 1.7, 0.18, colour='#6f757a')
    if pantograph:
        c.pantograph(9.0, z=H + 0.05)
        c.gear(11.5, 14.5, 1.4, 0.2, colour='#8f959a')


def end(v):
    c = v.car('end', 26.1, W, H, Z0)
    L = c.length
    livery(c)
    dark_ends(c, front=False)
    saloon(c, (6.7, 16.9))
    s, f, r = c.side, c.front, c.roof
    s.window(4.3, 1.95, 4.85, 2.85, r=0.12)
    s.window(19.2, 1.95, 19.7, 2.85, r=0.12)
    for x in (2.0, 20.4):
        s.rect(x, 3.25, x + 0.9, 3.95, '#d8d9d8', r=0.04)
    # The hoop: a red edge at the front's corner, running into the line under the roof; before it the windscreen's black.
    s.poly(
        [
            (L - 0.42, 1.72),
            (L - 0.62, 2.1),
            (L - 1.05, 2.8),
            (L - 1.75, 3.62),
            (L - 2.4, 3.96),
            (L - 3.3, 4.06),
            (L - 3.3, 4.16),
            (L + 1, 4.16),
            (L + 1, 1.72),
        ],
        RED,
    )
    s.poly(
        [
            (L - 0.42, 2.1),
            (L - 0.85, 2.82),
            (L - 1.55, 3.66),
            (L - 2.25, 4.04),
            (L - 2.7, 4.15),
            (L - 2.7, H + 1),
            (L + 1, H + 1),
            (L + 1, 2.1),
        ],
        '#22262a',
    )
    s.poly(
        [
            (L - 3.85, 3.18, 0.1),
            (L - 3.75, 2.2, 0.1),
            (L - 2.0, 2.2, 0.1),
            (L - 1.75, 2.55, 0.1),
            (L - 2.35, 3.18, 0.15),
        ],
        '#1d2328',
        glass=1,
    )
    s.rect(L - 2.95, 2.2, L - 2.88, 3.18, '#0f1214')
    f.fill(WHITE)
    f.band(Z0 - 1, 0.42, NIGHT)
    f.poly(mirror([(1.5, H + 1), (1.5, 1.72), (0.98, 1.66), (0.72, 1.22, 0.05)]), RED)
    f.poly(mirror([(1.24, H + 1), (1.24, 3.4), (1.22, 2.35, 0.15), (0.6, 1.98), (0.0, 1.9)]), GLASSBLACK)
    f.poly(mirror([(0.84, 3.62, 0.1), (1.02, 2.5, 0.12), (0.5, 2.18, 0.1)]), '#1d2328', glass=1)
    f.rect(-0.72, 3.38, 0.72, 3.58, '#0f1113', r=0.03)
    f.rect(-0.5, 3.42, 0.5, 3.54, '#f2a63a', r=0.02)
    on_both(f, [(1.28, 1.70, 0.03), (0.78, 1.52, 0.03), (0.78, 1.30, 0.03), (1.28, 1.36, 0.03)], '#22262a')
    f.rect(-0.62, 0.42, 0.62, 1.22, '#17191b', r=0.05)
    for y in (-1.0, 1.0):
        f.grille(y - 0.24, 0.62, y + 0.24, 1.12, '#33373b', lines=5)
    r.poly([(L - 2.6, -1.5), (L - 2.6, 1.5), (L, 1.5), (L, -1.5)], '#22262a')
    c.body(
        PROFILE,
        nose=Nose(
            top=[(0, 1.5), (0.1, 1.95), (0.6, 2.96), (1.25, 3.85), (2.0, 4.36), (3.0, H)],
            low=[(0, 0.42), (0.6, Z0)],
            wide=[(0, 0.80), (0.1, 0.885), (0.6, 0.965), (1.25, 1)],
            rings=6,
        ),
        n=3,
        roof_from=0.8,
    )
    c.lamps([(1.08, 1.5)], r=0.09)
    c.lamps([(0, 4.0)], r=0.07)
    c.coupler(0.85)
    c.bogie(3.0)
    c.bogie(L - 5.1)
    c.under(5.2, 18.9, z=0.22)
    c.under(L - 2.6, L - 1.2, wide=2.1, z=0.2)
    c.gear(1.6, 5.8, 1.7, 0.18, colour='#6f757a')
    c.gear(18.0, 22.0, 1.7, 0.18, colour='#6f757a')


@vehicle('sbb-rabe512', px=38)
def irdosto(v):
    end(v)
    middle(v, 'mid')
    middle(v, 'pan', pantograph=True)
