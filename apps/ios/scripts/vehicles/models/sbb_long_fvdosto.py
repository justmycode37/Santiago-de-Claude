"""SBB RABe / RABDe 502 "FV-Dosto" (Alstom Twindexx): IC200 and IR200 with eight cars (200.6 m), IR100 with four (101 m)."""

from kit import vehicle, Nose
from .sbb_long_parts import WHITE, RED, NIGHT, ROOF, GLASSBLACK, dark_ends, mirror, on_both

W, H, Z0 = 2.80, 4.59, 0.30
#: The walls lean in from the upper windows on; the dark of the roof comes down to 3.98 m.
PROFILE = [
    (1.16, Z0),
    (1.36, 0.48, 0.1),
    (1.40, 1.0, 0.3),
    (1.40, 2.9, 0.6),
    (1.23, 3.98, 0.3),
    (0.86, 4.45, 0.3),
    (0, H),
]
LOW, HIGH, EDGE = (1.0, 1.86), (2.98, 3.90), 1.17


def livery(c):
    s = c.side
    s.fill(WHITE)
    s.band(Z0 - 1, EDGE, NIGHT)
    s.band(4.0, H + 1, ROOF)
    c.roof.fill(ROOF)
    for y in (-0.62, 0.62):
        c.roof.rect(0, y - 0.02, c.length, y + 0.02, '#3d4246')


def upper(c, a, b, n):
    c.side.windows(a, b, *HIGH, count=n, gap=0.36, r=0.14)


def door(c, x):
    c.door(x, 0.52, 2.58, wide=1.02, leaves=1, colour=RED, pane=(0.75, 0.3), side=0.3)
    c.side.rect(x - 0.5, 2.4, x + 0.5, 2.56, '#2c4a8c')


def middle(v, name, pantograph=False):
    c = v.car(name, 24.55, W, H, Z0)
    livery(c)
    dark_ends(c)
    upper(c, 0.75, 23.8, 15)
    for x in (6.2, 18.35):
        door(c, x)
    c.side.windows(7.5, 17.05, *LOW, count=6, gap=0.62, r=0.14)
    c.side.window(4.15, 1.95, 4.75, 2.6)
    c.side.grille(20.0, 1.5, 20.9, 2.5, '#d5d6d5', lines=7)
    c.side.window(21.3, 1.95, 21.9, 2.6)
    c.body(PROFILE, roof_from=0.8)
    c.bogie(2.85)
    c.bogie(21.7)
    c.under(5.0, 19.5, z=0.2)
    c.gear(6.2, 9.4, 1.5, 0.17, colour='#7d8388')
    c.gear(15.2, 18.4, 1.5, 0.17, colour='#7d8388')
    if pantograph:
        c.pantograph(2.9, z=H + 0.08)
        c.gear(10.6, 13.4, 1.3, 0.2, colour='#8f959a')


def end(v):
    c = v.car('end', 25.4, W, H, Z0)
    L = c.length
    livery(c)
    dark_ends(c, front=False)
    s, f, r = c.side, c.front, c.roof
    upper(c, 0.75, 16.6, 10)
    for x in (6.1, 15.3):
        door(c, x)
    s.windows(9.6, 14.1, *LOW, count=3, gap=0.62, r=0.14)
    s.rect(17.4, 1.35, 18.2, 3.0, '#e0e0de', r=0.05)
    s.grille(17.5, 1.45, 18.1, 2.0, '#cfd0cf', lines=5)
    s.window(16.35, 1.95, 16.8, 2.6)
    s.window(4.0, 1.95, 4.6, 2.6)
    # Behind the red hoop round the front a black wedge with the cab's side window, its point at the front's foot.
    s.poly([(L - 1.7, EDGE), (L - 5.35, 3.35), (L - 5.75, 4.02), (L + 1, 4.02), (L + 1, EDGE)], '#22272b')
    s.poly(
        [
            (L - 1.45, Z0 - 1),
            (L - 1.75, 0.9),
            (L - 1.95, 1.5),
            (L - 2.55, 2.4),
            (L - 3.2, 3.2),
            (L - 3.9, 3.7),
            (L - 5.9, 3.98),
            (L - 5.9, 4.32),
            (L + 1, 4.32),
            (L + 1, Z0 - 1),
        ],
        RED,
    )
    s.poly(
        [(L - 4.75, 3.32, 0.12), (L - 4.0, 2.42, 0.1), (L - 3.1, 2.42, 0.12), (L - 3.75, 3.32, 0.12)],
        '#1d2328',
        glass=1,
    )
    s.rect(L - 2.6, Z0 - 1, L + 1, 0.72, '#1b1e21')
    f.fill(RED)
    f.band(Z0 - 1, 0.86, '#1b1e21')
    f.poly(mirror([(1.13, 4.05), (1.10, 3.7, 0.2), (0.96, 2.0, 0.3), (0.76, 1.12, 0.22)]), '#e9eaea')
    f.poly(mirror([(1.02, 4.05), (1.0, 3.7, 0.2), (0.86, 2.0, 0.3), (0.62, 1.36, 0.18)]), GLASSBLACK)
    f.rect(-1.02, 3.75, 1.02, H + 1, ROOF)
    f.poly(mirror([(0.90, 3.74, 0.15), (0.74, 2.28, 0.16)]), '#1d2328', glass=1)
    f.rect(-0.55, 3.52, 0.55, 3.68, '#f2a63a', r=0.02)
    on_both(f, [(0.86, 2.14, 0.04), (0.42, 1.93, 0.04), (0.62, 1.78, 0.04), (0.80, 1.80, 0.04)], '#c9ced2')
    on_both(r, [(L - 6.3, 1.5), (L - 5.7, 1.0), (L, 0.98), (L, 1.5)], RED)
    r.rect(L - 4.4, -0.5, L - 3.5, 0.5, '#2b2f33', r=0.05)
    c.body(
        PROFILE,
        nose=Nose(
            top=[(0, 1.2), (0.13, 1.75), (0.8, 2.75), (1.55, 3.72), (2.35, 4.24), (3.8, H)],
            low=[(0, 0.5), (0.8, Z0)],
            wide=[(0, 0.68), (0.13, 0.79), (0.8, 0.92), (1.55, 0.97), (3.8, 1)],
            rings=8,
        ),
        n=3,
        front_from=0.5,
        roof_from=0.8,
    )
    c.lamps([(0.68, 1.95)], r=0.10)
    c.lamps([(0, 3.98)], r=0.07)
    c.bogie(2.85)
    c.bogie(19.8)
    c.under(5.0, 17.6, z=0.2)
    c.under(L - 2.6, L - 0.8, wide=2.0, z=0.16)
    c.gear(5.5, 9.2, 1.5, 0.17, colour='#7d8388')
    c.gear(12.6, 16.2, 1.5, 0.17, colour='#7d8388')
    c.pantograph(L - 6.9, z=H + 0.08, up=False)


@vehicle('sbb-rabe502', px=38)
def fvdosto(v):
    end(v)
    middle(v, 'mid')
    middle(v, 'pan', pantograph=True)
