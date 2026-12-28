"""Lausanne's rails (tl): the Stadler Tramlink of line 5 (45 m), the m1's light railcars (30 m, mostly two together) and the m2's rubber-tyred trains (30.7 m, no driver, no wire)."""

from kit import vehicle, Nose, mix, shade
from kit import shape as S
from ._tram_west import section, glass, door, bogie, cover, busy, GLASS, BLACK, GEAR

WHITE, BLUE = '#f3f4f4', '#2c3fc6'


def pane(s, a, b, z0, z1, count=1, r=0.08):
    """One dark window for itself in the white wall."""
    s.rect(a, z0, b, z1, BLACK, r=r)
    s.windows(a + 0.06, b - 0.06, z0 + 0.06, z1 - 0.06, count=count, gap=0.06, r=0.05, frame=0, tint=GLASS)


# -- Tramlink: seven parts, round blue ends in which windscreen, sign and side windows are one black visor; blue doors
TH, TZ = 3.56, 0.28
TRAM = section(1.325, TH, TZ, cove=2.94, top=3.30, draw=0.14)
VISOR = Nose(
    top=[(0, 0.80), (0.10, 1.04), (0.30, 1.32), (0.82, 2.8), (1.12, 3.28), (1.9, TH)],
    low=[(0, 0.42), (0.30, TZ)],
    wide=[(0, 0.60), (0.10, 0.73), (0.30, 0.84), (0.82, 0.95), (1.9, 1)],
)


def link(v, name, L, doors=(), wheels=None, cab=False, blue=False):
    c = v.car(name, L, 2.65, TH, TZ, join=(2.34, 0.36, 3.36))
    s = c.side
    s.fill(BLUE if blue else WHITE)
    c.roof.fill('#a7acb0')
    c.roof.rect(0.15, -0.86, L - 0.15, 0.86, '#8f959a', r=0.05)
    if blue:
        pane(s, 0.45, L - 0.45, 1.36, 2.74, 2)
    elif cab:
        s.rect(L - 3.72, -1, L + 1, 4, BLUE)
        pane(s, 0.35, L - 4.05, 1.36, 2.74, 2)
        c.roof.rect(L - 2.0, -2, L + 1, 2, '#23272b')
        # The diamonds that fade from the blue front over green into the white.
        n = 19
        for i in range(n):
            for k in range(4):
                x, z, t = L - 3.80 - 0.165 * i - 0.08 * (k % 2), 2.90 + 0.115 * k, i / n
                r = 0.080 * (1 - 0.65 * t) * (1 if (i * 5 + k * 3) % 7 else 0.6)
                s.poly(
                    [(x - r, z), (x, z + r * 0.72), (x + r, z), (x, z - r * 0.72)],
                    mix(BLUE, '#35a86b', min(1, t * 2.1)) if t < 0.5 else mix('#35a86b', '#a9d8bd', t * 2 - 1),
                )
        s.poly(
            [
                (L - 2.32, 1.30, 0.06),
                (L + 0.5, 1.30),
                (L + 0.5, 4),
                (L - 1.62, 4),
                (L - 1.75, 2.92),
                (L - 2.32, 2.86, 0.06),
            ],
            BLACK,
        )
        s.poly(
            [(L - 2.22, 1.38, 0.05), (L - 0.78, 1.38, 0.08), (L - 1.12, 2.78, 0.08), (L - 2.22, 2.78, 0.05)],
            GLASS,
            glass=1,
        )
    elif len(doors) == 2:
        pane(s, doors[0] + 0.84, doors[1] - 0.84, 1.36, 2.74)
        pane(s, 0.10, doors[0] - 0.84, 1.36, 2.74)
        pane(s, doors[1] + 0.84, L - 0.10, 1.36, 2.74)
    for d in doors:
        door(c, d, 0.36, 2.80, wide=1.40, frame=BLUE, rim=0.11)
    if wheels:
        cover(s, wheels, z1=0.84)
        bogie(c, wheels, base=1.85, wheel=0.64, gauge=1.435)
    if not cab:
        c.body(TRAM, end=0.05)
        return c
    f = c.front
    f.fill(BLUE)
    f.poly([(-1.4, 1.36), (-0.9, 1.29), (0, 1.27), (0.9, 1.29), (1.4, 1.36), (1.4, 4), (-1.4, 4)], BLACK)
    f.poly(
        [(-1.08, 1.42, 0.08), (0, 1.35, 0.3), (1.08, 1.42, 0.08), (1.02, 2.76, 0.1), (-1.02, 2.76, 0.1)], GLASS, glass=1
    )
    f.rect(-0.74, 2.84, 0.74, 3.10, '#0c0d0e', r=0.03)
    f.rect(-0.64, 2.89, -0.44, 3.05, '#f58a2c', r=0.02)
    f.rect(-0.30, 2.90, 0.60, 3.04, '#f58a2c', r=0.02)
    f.line([(-1.3, 0.80), (-0.5, 0.70), (0.5, 0.70), (1.3, 0.80)], 0.018, '#00000040', smooth=True)
    for k in (-1, 1):
        f.poly(
            [(k * 0.56, 0.90, 0.02), (k * 1.10, 1.02, 0.02), (k * 1.10, 1.17, 0.02), (k * 0.62, 1.08, 0.02)], '#15171a'
        )
    c.body(TRAM, nose=VISOR, front_from=0.5, roof_from=0.80, end=0.05)
    c.lamps([(0.74, 1.01)], bar=(0.17, 0.075))
    return c


@vehicle('tl-tramlink', px=48)
def tram(v):
    c = link(v, 'end', 7.6, (4.55,), 2.15, True)
    busy(c, 0.3, 5.0, w=0.95)
    c = link(v, 'mid', 5.95, (1.55, 4.40))
    busy(c, 0.3, 5.65, w=0.95)
    c.under(0.2, 5.75, wide=2.0, z=0.16)
    c = link(v, 'bogie', 3.6, (), 1.8, blue=True)
    busy(c, 0.3, 3.3, w=0.95)
    c = link(v, 'pan', 3.6, (), 1.8, blue=True)
    c.gear(0.25, 1.0, 1.6, 0.26, colour='#7d8388')
    c.pantograph(2.2, z=TH + 0.12, reach=5.5, colour='#3b3f42', wide=1.6)


# -- m1: a square railcar in two halves; a high floor, white with blue corners and a blue cap over the cab
MH, MZ = 3.42, 0.46
RAIL = [
    (1.20, MZ),
    (1.29, 0.62, 0.06),
    (1.325, 1.02, 0.2),
    (1.325, 2.95, 0.3),
    (1.25, 3.18, 0.12),
    (1.0, 3.36, 0.12),
    (0, MH),
]
SQUARE = Nose(
    top=[(0, 1.02), (0.05, 1.30), (0.32, 3.08), (0.46, 3.30), (0.9, MH)],
    low=[(0, 0.62), (0.22, MZ)],
    wide=[(0, 0.90), (0.05, 0.93), (0.32, 0.965), (0.9, 1)],
    straight=True,
)
NAVY = '#27409f'


@vehicle('tl-m1', px=42)
def m1(v):
    for name in ('end', 'pan'):
        # (the joint between the halves is drawn here: the app would join two coupled trains as well)
        c = v.car(name, 14.45, 2.65, MH, MZ, join=False)
        L = 14.45
        doors = [L - 6.82, L - 11.85]
        c.roof.fill('#c9cdcf')
        c.roof.rect(L - 3.5, -2, L + 1, 2, NAVY)
        for s, right in ((c.side, True), (c.left, False)):
            s.fill(WHITE)
            s.rect(L - 3.5, 3.14, L + 1, 4, NAVY)
            s.rect(-1, 0.94, L + 1, 0.965, '#5c6166')
            x = L - 1.60
            cab = L - 2.15
            for a, b, n in (
                (0.35, L - 11.85 - 0.80, 1),
                (L - 11.85 + 0.80, L - 6.82 - 0.80, 2),
                (L - 6.82 + 0.80, L - 2.75, 2),
            ):
                s.windows(a, b, 1.72, 2.86, count=n, gap=0.16, r=0.08, frame=0.045, tint=GLASS, rim=BLACK)
            s.poly([(x, 1.42, 0.08), (L - 0.42, 1.42, 0.12), (L - 0.60, 2.92, 0.12), (x, 2.92, 0.08)], BLACK)
            s.poly(
                [(x + 0.07, 1.49, 0.06), (L - 0.51, 1.49, 0.1), (L - 0.67, 2.85, 0.1), (x + 0.07, 2.85, 0.06)],
                GLASS,
                glass=1,
            )
            s.rect(L - 0.95, 1.06, L + 1, 1.30 if right else 1.56, NAVY)
            s.rect(L - 4.95, 1.10, L - 4.45, 1.52, NAVY, r=0.02)
        for d in doors:
            door(c, d, 0.99, 2.94, wide=1.36, frame='#e6e9ea', panel='#e6e9ea', sill=0.62, rim=0.10)
        door(c, cab, 0.99, 2.94, wide=0.80, leaves=1, frame='#e6e9ea', panel='#e6e9ea', sill=0.72, rim=0.11)
        f = c.front
        f.fill(WHITE)
        f.rect(-2, 3.16, 2, 4, NAVY)
        f.rect(-1.16, 1.50, 1.16, 3.10, BLACK, r=0.07)
        f.window(-1.10, 1.56, 1.10, 2.72, r=0.06, frame=0)
        f.rect(-0.80, 2.80, 0.80, 3.03, '#0c0d0e', r=0.02)
        f.rect(-0.62, 2.85, 0.40, 2.98, '#e8b04a', r=0.02)
        f.rect(-2, 1.06, -0.92, 1.30, NAVY)
        f.rect(1.02, 1.06, 2, 1.56, NAVY)
        f.rect(-2, 0.93, 2, 0.96, '#5c6166')
        for k in (-1, 1):
            f.circle(k * 1.0, 0.76, 0.125, '#8b9094')
        c.body(RAIL, nose=SQUARE, front_from=0.6, end=0.03)
        c.lamps([(1.0, 0.76)], r=0.095)
        c.coupler(z=0.66, out=0.42, size=0.26)
        bogie(c, -0.55, base=2.1, wheel=0.74, gauge=1.435)
        bogie(c, L - 4.0, base=2.1, wheel=0.74, gauge=1.435)
        c.under(L - 10.8, L - 5.8, wide=2.2, z=0.24)
        c.gear(-0.56, 0.02, 2.30, 2.66, z=0.60, colour='#4b4f52', bevel=0.08)
        c.gear(6.6, 9.4, 1.7, 0.26, colour='#aeb3b6')
        c.gear(L - 3.3, L - 1.9, 1.5, 0.20, colour=shade(NAVY, 0.9))
        if name == 'pan':
            c.pantograph(2.2, z=MH + 0.14, reach=5.5, colour='#4a4e52', wide=1.6)
            c.gear(3.6, 5.2, 1.4, 0.24, colour=GEAR)
        else:
            c.gear(1.0, 4.2, 1.6, 0.26, colour=GEAR)


# -- m2: two short, narrow cars that stand high on rubber tyres
NH, NZ = 3.40, 1.02
METRO = [
    (1.13, NZ),
    (1.21, 1.14, 0.05),
    (1.225, 1.5, 0.3),
    (1.225, 2.78, 0.3),
    (1.14, 3.12, 0.15),
    (0.92, 3.31, 0.12),
    (0, NH),
]
SLOPE = Nose(
    top=[(0, 1.44), (0.05, 1.78), (0.62, 3.0), (0.85, 3.24), (1.4, NH)],
    low=[(0, 1.10), (0.2, NZ)],
    wide=[(0, 0.86), (0.05, 0.89), (0.62, 0.955), (1.4, 1)],
    straight=True,
)


@vehicle('tl-m2', px=46)
def m2(v):
    c = v.car('end', 15.04, 2.45, NH, NZ, join=(1.5, 1.06, 3.1))
    L = 15.04
    doors = (L - 3.75, L - 7.95, L - 12.15)
    c.roof.fill('#b4b9bc')
    c.roof.rect(L - 2.7, -2, L + 1, 2, NAVY)
    for s, right in ((c.side, True), (c.left, False)):
        s.fill(WHITE)
        s.rect(L - 2.7, 3.0, L + 1, 4, NAVY)
        for a, b in ((0.30, doors[2] - 0.86), (doors[2] + 0.86, doors[1] - 0.86), (doors[1] + 0.86, doors[0] - 0.86)):
            s.windows(a, b, 1.86, 2.90, count=1, r=0.08, frame=0.05, tint=GLASS, rim=BLACK)
        s.poly([(L - 2.75, 1.86, 0.08), (L - 0.42, 1.86, 0.1), (L - 0.84, 2.92, 0.1), (L - 2.75, 2.92, 0.08)], BLACK)
        s.poly(
            [(L - 2.69, 1.92, 0.06), (L - 0.52, 1.92, 0.08), (L - 0.88, 2.86, 0.08), (L - 2.69, 2.86, 0.06)],
            GLASS,
            glass=1,
        )
        s.rect(L - 0.75, 1.24, L + 1, 1.46 if right else 1.60, NAVY)
    for d in doors:
        door(c, d, 1.08, 2.98, wide=1.46, frame='#e2e5e6', panel='#e2e5e6', sill=0.72, rim=0.12)
    f = c.front
    f.fill(WHITE)
    f.rect(-2, 3.08, 2, 4, NAVY)
    f.poly([(-1.0, 1.80, 0.08), (1.0, 1.80, 0.08), (0.98, 3.06, 0.08), (-0.98, 3.06, 0.08)], BLACK)
    f.window(-0.93, 1.87, 0.93, 2.98, r=0.08, frame=0)
    f.rect(-0.80, 1.50, 0.80, 1.72, '#121416', r=0.04)
    f.rect(-2, 1.44, -0.86, 1.60, NAVY)
    f.rect(0.86, 1.24, 2, 1.62, NAVY)
    f.rect(-2, 1.40, 0.86, 1.43, '#7d8388')
    c.body(METRO, nose=SLOPE, front_from=0.55, end=0.04)
    c.lamps([(0.66, 1.61), (0.44, 1.61)], r=0.065)
    c.coupler(z=0.72, out=0.10, size=0.30)
    for x in (2.6, L - 2.75):
        # Tyres, each with a steel wheel beside it.
        for dx in (-1.0, 1.0):
            for k in (-1, 1):
                P, F = S.disc((x + dx, k * 1.02, 0.49), 0.49, 'y', k, 18, 0.26)
                c.add(P, F, '#25272a')
                P, F = S.disc((x + dx, k * 1.035, 0.49), 0.29, 'y', k, 14)
                c.add(P, F, '#83888c')
        c.under(x - 0.75, x + 0.75, wide=1.5, z=0.30)
        P, F = S.box(x - 1.45, x + 1.45, -0.98, 0.98, 0.1, 1.0)
        c.add(P, F, '#25272a', lods=(1,))
    c.under(4.6, L - 5.0, wide=2.0, z=0.42)
    c.under(L - 2.0, L - 0.12, wide=1.2, z=0.55)
    c.gear(L - 2.6, L - 1.5, 1.3, 0.22, colour=NAVY)
    c.gear(0.3, 2.2, 1.5, 0.26, colour=NAVY)
    c.gear(4.0, 9.6, 1.45, 0.18, colour='#8b9094')
    c.gear(10.2, 11.8, 1.3, 0.2, colour=GEAR)
