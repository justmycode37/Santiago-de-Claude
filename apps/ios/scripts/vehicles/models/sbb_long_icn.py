"""SBB RABDe 500 "ICN" (tilting, Bombardier / Alstom): seven cars, 188.7 m, in the red and white of today."""

from kit import vehicle, Nose
from .sbb_long_parts import WHITE, RED, NIGHT, ROOF, GLASSBLACK, dark_ends, flush, mirror, on_both

W, H, Z0 = 2.83, 3.95, 0.36
#: Narrower to the top, so that it may lean in the curves.
PROFILE = [
    (1.16, Z0),
    (1.34, 0.62, 0.15),
    (1.415, 1.35, 0.5),
    (1.38, 2.3, 0.7),
    (1.13, 3.38, 0.5),
    (0.68, 3.84, 0.4),
    (0, H),
]
BAND = (1.88, 2.74)


def livery(c, band=GLASSBLACK):
    s = c.side
    s.fill(WHITE)
    s.band(Z0 - 1, 1.06, NIGHT)
    s.band(3.4, 3.5, RED)
    s.band(3.5, H + 1, ROOF)
    c.roof.fill(ROOF)


def windows(c, a, b, n, band=GLASSBLACK):
    s = c.side
    s.rect(a, BAND[0], b, BAND[1], band, r=0.06)
    s.windows(a + 0.2, b - 0.2, BAND[0] + 0.07, BAND[1] - 0.07, count=n, gap=0.16, r=0.1, frame=0, tint='#262d33')


def door(c, x, red):
    """White, with a dark pane; the red is on the wall beside it, on the side of `red` (+1 towards the front)."""
    a, b = sorted((x + red * 0.45, x + red * 1.05))
    c.side.rect(a, BAND[0], b, BAND[1], RED)
    c.door(x, 0.92, 3.0, wide=0.86, leaves=1, colour='#ececea', pane=(0.92, 0.22), side=0.16)


def middle(v, name, band=GLASSBLACK, pantograph=False):
    c = v.car(name, 26.4, W, H, Z0)
    livery(c)
    dark_ends(c)
    windows(c, 2.1, 24.3, 13, band)
    door(c, 1.0, 1)
    door(c, 25.4, -1)
    c.body(PROFILE, roof_from=0.8)
    c.bogie(3.75)
    c.bogie(22.65)
    c.under(6.2, 20.2, z=0.24)
    c.gear(1.4, 4.6, 1.3, 0.16, colour='#6a7075')
    c.gear(21.8, 25.0, 1.3, 0.16, colour='#6a7075')
    if pantograph:
        c.pantograph(8.4, z=H + 0.12)
        c.gear(11.0, 13.6, 1.2, 0.2, colour='#8f959a')
    else:
        c.gear(11.4, 15.0, 1.3, 0.16, colour='#6a7075')


def end(v):
    c = v.car('end', 27.0, W, H, Z0)
    L = c.length
    livery(c)
    dark_ends(c, front=False)
    s, f, r = c.side, c.front, c.roof
    windows(c, 2.1, L - 7.6, 10)
    door(c, 1.0, 1)
    door(c, L - 6.5, -1)
    s.poly(
        [
            (L - 0.35, 1.36),
            (L - 0.9, 1.75),
            (L - 1.8, 2.5),
            (L - 2.9, 3.14),
            (L - 4.3, 3.40),
            (L - 6.4, 3.42),
            (L - 6.4, 3.52),
            (L + 1, 3.52),
            (L + 1, 1.36),
        ],
        RED,
    )
    s.poly(
        [(L - 4.35, 1.86, 0.06), (L - 2.55, 1.86, 0.06), (L - 3.95, 2.92, 0.15), (L - 4.35, 2.86, 0.06)],
        '#1d2328',
        glass=1,
    )
    f.fill(WHITE)
    f.band(Z0 - 1, 1.02, NIGHT)
    f.poly(mirror([(1.6, H + 1), (1.6, 1.5), (1.05, 1.3, 0.1)]), RED)
    f.poly(mirror([(0.86, H + 1), (0.92, 2.9), (0.84, 2.2, 0.5), (0.3, 1.86, 0.3)]), '#1d2125')
    f.poly(mirror([(0.74, 3.16, 0.14), (0.72, 2.32, 0.22)]), '#1d2328', glass=1)
    on_both(f, [(0.88, 2.12, 0.08), (1.10, 2.06, 0.08), (1.06, 1.64, 0.08), (0.86, 1.62, 0.08)], '#22262a')
    r.poly([(L - 5.0, -0.86), (L - 5.0, 0.86), (L, 0.88), (L, -0.88)], '#1d2125')
    on_both(r, [(L - 6.4, 1.3), (L - 5.4, 1.05), (L - 4.7, 0.86), (L, 0.87), (L, 1.5)], RED)
    c.body(
        PROFILE,
        nose=Nose(
            top=[(0, 1.25), (0.16, 1.62), (0.8, 2.2), (1.9, 3.02), (3.2, 3.62), (4.8, H)],
            low=[(0, 0.55), (0.8, Z0)],
            wide=[(0, 0.70), (0.16, 0.80), (0.8, 0.905), (1.9, 0.965), (3.2, 1)],
            rings=8,
        ),
        n=3,
        front_from=0.4,
        roof_from=0.9,
    )
    flush(c, [(0.98, 1.96), (0.965, 1.75)], 0.085, 0.07)
    flush(c, [(0, 3.42)], 0.09, 0.04)
    c.bogie(3.75)
    c.bogie(L - 5.0)
    c.under(6.2, L - 7.4, z=0.24)
    c.under(L - 2.6, L - 1.0, wide=2.0, z=0.2)
    c.gear(1.4, 4.6, 1.3, 0.16, colour='#6a7075')
    c.gear(L - 10.6, L - 7.4, 1.3, 0.16, colour='#6a7075')


@vehicle('sbb-rabde500', px=38)
def icn(v):
    end(v)
    middle(v, 'mid', pantograph=True)
    middle(v, 'b')
    middle(v, 'wr', band=RED)
