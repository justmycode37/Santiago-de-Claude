"""SBB single-deck coaches of 26.4 m: EW IV, the EuroCity coaches that look the same from the line, the driving car Bt IC, and the panorama coach (Apm)."""

from kit import vehicle, Nose
from .sbb_long_parts import WHITE, RED, NIGHT, ROOF, GLASSBLACK, mirror, dark_ends

W, H, Z0, LEN = 2.82, 4.05, 0.62, 26.0
PROFILE = [
    (1.24, Z0),
    (1.38, 0.95, 0.1),
    (1.41, 1.5, 0.4),
    (1.38, 2.95, 0.6),
    (1.16, 3.52, 0.35),
    (0.72, 3.92, 0.35),
    (0, H),
]
BAND = (1.92, 2.98)


def livery(c):
    s = c.side
    s.fill(WHITE)
    s.band(Z0 - 1, 1.24, NIGHT)
    s.band(3.36, 3.46, RED)
    s.band(3.46, H + 1, ROOF)
    c.roof.fill(ROOF)
    for y in (-0.8, -0.5, -0.2, 0.2, 0.5, 0.8):
        c.roof.rect(0, y - 0.015, c.length, y + 0.015, '#3f4449')


def door(c, x):
    c.door(x, 0.9, 3.05, wide=0.86, leaves=1, colour=RED, pane=(1.1, 0.22), side=0.17)


def ends(c, a=True, b=True):
    """The air conditioning's grilles, in the slope of the roof over each entrance."""
    L = c.length
    for x in ([1.0] if a else []) + ([L - 3.4] if b else []):
        c.side.rect(x, 3.5, x + 2.4, 3.86, '#2f3438', r=0.04)
        c.gear(x, x + 2.4, 1.3, 0.14, colour='#5b6166')


def second(v):
    c = v.car('b', LEN, W, H, Z0)
    L = c.length
    livery(c)
    dark_ends(c)
    s = c.side
    s.rect(-1, BAND[0], L + 1, BAND[1], GLASSBLACK)
    s.windows(2.9, L - 2.9, 2.06, 2.84, count=11, gap=0.42, frame=0.02, rim='#0a0c0e')
    for x in (0.65, L - 0.65):
        s.window(x - 0.27, 2.1, x + 0.27, 2.84, frame=0.02)
    for x in (1.7, L - 1.7):
        door(c, x)
    c.body(PROFILE, roof_from=0.8)
    ends(c)
    c.bogie(3.5, wheel=0.92)
    c.bogie(L - 3.5, wheel=0.92)
    c.under(6.4, L - 6.4, z=0.38, wide=2.3)


def driving(v):
    c = v.car('bt', LEN, W, H, Z0)
    L = c.length
    livery(c)
    dark_ends(c, front=False)
    s, f, r = c.side, c.front, c.roof
    s.rect(-1, BAND[0], L - 5.9, BAND[1], GLASSBLACK)
    s.windows(2.9, L - 7.0, 2.06, 2.84, count=9, gap=0.42, frame=0.02, rim='#0a0c0e')
    s.window(0.38, 2.1, 0.92, 2.84, frame=0.02)
    door(c, 1.7)
    s.rect(L - 6.5, BAND[0], L - 4.6, BAND[1], RED)
    door(c, L - 5.1)
    s.poly([(L - 0.32, 1.2), (L - 0.42, 2.0), (L - 0.95, 3.1), (L - 1.05, 3.48), (L + 1, 3.48), (L + 1, 1.2)], RED)
    s.poly([(L + 1, 2.2), (L - 1.95, 2.2, 0.08), (L - 1.95, 3.12, 0.08), (L + 1, 3.12)], GLASSBLACK)
    s.rect(L - 1.85, 2.3, L - 1.05, 3.04, '#1d2328', r=0.05, glass=1)
    f.fill(RED)
    f.band(Z0 - 1, 1.26, '#26292c')
    f.band(3.3, H + 1, ROOF)
    f.poly([(-1.6, 2.2), (1.6, 2.2), (1.6, 3.12), (-1.6, 3.12)], GLASSBLACK)
    f.window(-1.02, 2.24, 1.02, 3.08, r=0.1, frame=0)
    f.rect(-0.24, 3.46, 0.24, 3.64, '#25282b', r=0.03)
    for y in (-0.9, 0.9):
        f.rect(y - 0.28, 1.4, y + 0.28, 1.6, '#2a2e32', r=0.05)
    r.rect(L - 2.3, -0.4, L - 1.7, 0.4, '#25282b', r=0.04)
    c.body(
        PROFILE,
        nose=Nose(
            top=[(0, 2.0), (0.42, 2.95), (0.72, 3.38), (1.5, 3.8), (2.5, H)],
            low=[(0, 1.4), (0.15, 0.95), (0.42, Z0)],
            wide=[(0, 0.80), (0.15, 0.91), (0.42, 0.955), (1.5, 1)],
            rings=6,
        ),
        n=3,
        front_from=0.5,
        roof_from=0.8,
    )
    c.lamps([(0.9, 1.5)], bar=(0.34, 0.12))
    c.lamps([(0, 3.55)], r=0.08)
    c.buffers(out=0.45)
    ends(c, b=False)
    c.bogie(3.5, wheel=0.92)
    c.bogie(L - 3.5, wheel=0.92)
    c.under(6.4, L - 6.4, z=0.38, wide=2.3)


def panorama(v):
    c = v.car('pano', LEN, W, H, Z0)
    L = c.length
    livery(c)
    dark_ends(c)
    s = c.side
    r = c.roof
    s.rect(3.0, 1.72, L - 3.0, 3.86, '#101315', r=0.1)
    n = 9
    w = (L - 6.6) / n
    for i in range(n):
        s.window(3.3 + i * w + 0.04, 2.12, 3.3 + (i + 1) * w - 0.04, 3.82, r=0.05, frame=0, tint='#33424c')
    # (the ridge of the Alps along the foot of the glass)
    P = [(3.0 + i * (L - 6) / 26, 1.80 + (0.16 if i % 2 else 0) + 0.05 * ((i * 7) % 3)) for i in range(27)]
    s.poly([(3.0, 1.5)] + P + [(L - 3.0, 1.5)], WHITE)
    for a, b in ((-1, 3.0), (L - 3.0, L + 1)):
        s.rect(a, 1.75, b, 2.82, RED)
        s.rect(a, 2.82, b, 3.02, '#f2b705')
    for x in (1.7, L - 1.7):
        door(c, x)
    r.rect(3.0, -1.4, L - 3.0, 1.4, '#33424c', glass=0.8)
    r.rect(3.0, -0.62, L - 3.0, 0.62, '#8a9094')
    c.body(PROFILE, roof_from=0.8)
    ends(c)
    c.bogie(3.5, wheel=0.92)
    c.bogie(L - 3.5, wheel=0.92)
    c.under(6.4, L - 6.4, z=0.38, wide=2.3)


@vehicle('sbb-ew4', px=38)
def ew4(v):
    driving(v)
    second(v)
    panorama(v)
