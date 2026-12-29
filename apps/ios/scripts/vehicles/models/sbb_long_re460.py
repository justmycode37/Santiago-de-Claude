"""SBB Re 460 ("Lok 2000", 18.5 m) as after its overhaul, and the old Re 420 (14.9 m) before the Gotthard Panorama Express."""

from kit import vehicle, Nose
from .sbb_long_parts import NIGHT, GLASSBLACK, grid

RED, GREY = '#d8121f', '#767c81'


def re460(v):
    W, H, Z0 = 2.98, 4.24, 0.42
    c = v.car('loco', 17.6, W, H, Z0)
    L = c.length
    s, r = c.side, c.roof
    s.fill(RED)
    s.band(Z0 - 1, 1.18, '#3a3f44')
    s.band(3.2, H + 1, GREY)
    r.fill(GREY)
    for z in (1.62, 1.8, 1.98, 2.16, 2.34, 2.52, 2.7, 2.88):
        s.rect(4.2, z - 0.018, 13.4, z + 0.018, '#b30e19')
    for a, b in ((4.0, 8.6), (9.0, 13.6)):
        s.rect(a, 3.32, b, 3.82, '#4a4f54', r=0.03)
        [s.rect(a + 0.46 * i - 0.02, 3.32, a + 0.46 * i + 0.02, 3.82, '#6b7176') for i in range(1, 10)]
    for d in (lambda x: x, lambda x: L - x):
        # (the black of the windscreen runs round the corner to the cab's side window)
        s.poly([(d(-1), 2.22), (d(1.55), 2.22), (d(1.85), 2.32), (d(1.85), 3.06), (d(-1), 3.06)], GLASSBLACK)
        s.rect(d(0.95), 2.34, d(1.72), 2.98, '#1d2328', r=0.06, glass=1)
        s.rect(d(2.1), 1.3, d(2.13), 3.1, '#9d0c16')
        s.rect(d(2.8), 1.3, d(2.83), 3.1, '#9d0c16')
        a, b = sorted((d(2.4), d(1.5)))
        r.rect(a, -0.35, b, 0.35, '#33373b', r=0.05)
    for f in (c.front, c.rear):
        f.fill(RED)
        f.band(Z0 - 1, 1.2, '#33383d')
        f.band(3.24, H + 1, GREY)
        f.poly([(-1.6, 2.22), (1.6, 2.22), (1.6, 3.08), (-1.6, 3.08)], GLASSBLACK)
        f.window(-1.06, 2.26, 1.06, 3.04, r=0.1, frame=0)
        f.rect(-0.28, 3.42, 0.28, 3.62, '#2a2e32', r=0.03)
        for y in (-0.92, 0.92):
            f.rect(y - 0.3, 1.38, y + 0.3, 1.6, '#2a2e32', r=0.05)
    n = lambda: Nose(
        top=[(0, 2.0), (0.45, 2.95), (0.8, 3.45), (1.3, 3.8), (2.6, H)],
        low=[(0, 1.45), (0.15, 1.0), (0.45, 0.55), (0.8, Z0)],
        wide=[(0, 0.80), (0.15, 0.91), (0.45, 0.965), (1.3, 1)],
        rings=5,
    )
    c.body(
        [(1.30, Z0), (1.46, 0.8, 0.1), (1.49, 1.6, 0.4), (1.46, 3.14, 0.15), (1.08, 4.0, 0.2), (0, H)],
        nose=n(),
        tail=n(),
        n=2,
        front_from=0.5,
        roof_from=0.8,
    )
    for front in (True, False):
        c.lamps([(0.92, 1.49)], bar=(0.36, 0.13), front=front)
        c.lamps([(0, 3.52)], r=0.08, front=front)
        c.buffers(front=front, out=0.5)
    c.bogie(3.3, base=2.8, wheel=1.1)
    c.bogie(L - 3.3, base=2.8, wheel=1.1)
    c.under(5.6, L - 5.6, z=0.22)
    c.pantograph(4.3, z=H + 0.1, ahead=False)
    c.pantograph(L - 4.3, z=H + 0.1, up=False)
    c.gear(6.6, 11.0, 1.5, 0.2, colour='#8a9095')


def re420(v):
    W, H, Z0 = 2.95, 3.82, 0.62
    c = v.car('re420', 14.2, W, H, Z0)
    L = c.length
    s, r = c.side, c.roof
    red = '#b9141f'
    s.fill(red)
    s.band(Z0 - 1, 1.12, '#55595c')
    s.band(1.12, 1.2, '#d9d5c8')
    s.band(3.3, H + 1, '#8a8d8d')
    r.fill('#8a8d8d')
    for x in (4.3, 7.1, 9.9):
        s.window(x - 0.45, 2.25, x + 0.45, 2.85, rim='#c5c7c7')
    for d in (lambda x: x, lambda x: L - x):
        a, b = sorted((d(0.95), d(1.6)))
        s.window(a, 2.05, b, 2.85, rim='#c5c7c7')
        a, b = sorted((d(2.0), d(2.65)))
        s.rect(a, 1.3, b, 3.1, '#a5111b', r=0.05)
        s.window(a + 0.1, 2.15, b - 0.1, 2.85)
    for f in (c.front, c.rear):
        f.fill(red)
        f.band(Z0 - 1, 1.12, '#4c5053')
        f.band(1.12, 1.2, '#d9d5c8')
        f.band(3.32, H + 1, '#8a8d8d')
        for y in (-0.72, 0.72):
            f.window(y - 0.52, 2.1, y + 0.52, 2.92, r=0.1, rim='#c5c7c7')
        for y in (-0.95, 0.95):
            f.circle(y, 1.42, 0.17, '#3a3d40')
    n = lambda: Nose(
        top=[(0, 1.95), (0.32, 2.95), (0.6, 3.4), (1.3, 3.72), (2.0, H)],
        low=[(0, 1.1), (0.32, Z0)],
        wide=[(0, 0.90), (0.12, 0.96), (0.6, 1)],
        rings=5,
    )
    c.body(
        [(1.35, Z0), (1.47, 0.95, 0.1), (1.47, 3.1, 0.25), (1.15, 3.62, 0.25), (0, H)],
        nose=n(),
        tail=n(),
        n=2,
        front_from=0.5,
    )
    for front in (True, False):
        c.lamps([(0.95, 1.42)], r=0.12, front=front)
        c.lamps([(0, 3.3)], r=0.09, front=front)
        c.buffers(front=front, out=0.45)
    c.bogie(3.1, base=2.8, wheel=1.26)
    c.bogie(L - 3.1, base=2.8, wheel=1.26)
    c.under(5.2, L - 5.2, z=0.3)
    c.pantograph(2.9, z=H + 0.15)
    c.gear(5.0, 9.6, 1.6, 0.3, colour='#9b9e9e')
    c.gear(10.4, 12.0, 1.0, 0.25, colour='#9b9e9e')


@vehicle('sbb-re460', px=40)
def locomotives(v):
    re460(v)
    re420(v)
