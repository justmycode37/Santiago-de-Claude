"""The S-Bahn Zürich's older double-deckers: DTZ RABe 514 (Siemens, four cars, 100 m) and DPZ (Re 450, a low-floor coach, two older coaches, the last with a cab: 100 m)."""

from kit import vehicle, Nose
from .sbb_regional import WHITE, RED, BLUE, PANEL, SCREEN, both, pair, tub, along

FLOOR = 0.86

# ---- DTZ
W, H, Z0, GREY = 2.78, 4.6, 0.3, '#7d8387'
DTZ = [(1.39, FLOOR, 0), (1.39, 3.0, 0.5), (1.22, 4.05, 0.35), (0.82, 4.46, 0.35), (0, H)]


def dtz_side(c, a, b, high):
    """`a`, `b`: the doors; `high`: the small windows over the bogies."""
    s, r = c.side, c.roof
    s.fill(WHITE)
    s.band(Z0 - 1, 1.36, BLUE)
    s.band(2.5, 2.66, BLUE)
    s.band(4.02, H + 1, GREY)
    r.fill(GREY)
    for y in (-0.62, 0.62):
        r.rect(0, y - 0.025, c.length, y + 0.025, '#6a7074')
    s.windows(a - 0.4, b + 0.4, 3.08, 3.86, count=7, gap=0.34, r=0.1)
    s.windows(a + 1.25, b - 1.25, 1.12, 1.92, count=4, gap=0.42, r=0.08)
    for x in high:
        s.window(x, 1.9, x + 0.62, 2.62, r=0.06)
    for x in (a, b):
        c.door(x, 0.42, 2.5, wide=1.4, colour=RED, pane=(0.68, 0.28), side=0.2, r=0.03)
        s.rect(x - 0.7, 0.42, x + 0.7, 0.6, '#e8e8e6')


def dtz_mid(v):
    c = v.car('mid', 24.3, W, H, Z0)
    dtz_side(c, 7.4, 16.9, (1.5, 2.45, 3.4, 20.3, 21.25, 22.2))
    c.body(DTZ, n=3, roof_from=0.6)
    tub(c, 4.6, 19.7, FLOOR)
    c.bogie(2.8)
    c.bogie(21.5)
    c.gear(0.7, 4.2, 1.8, 0.14, colour='#8b9194')
    c.gear(20.1, 23.6, 1.8, 0.14, colour='#8b9194')
    c.gear(9.0, 15.3, 1.1, 0.08, colour='#888e92')


def dtz_end(v):
    c = v.car('end', 25.0, W, H, Z0)
    L = c.length
    s, f, r = c.side, c.front, c.roof
    dtz_side(c, 7.4, 16.6, (3.2, 4.1))
    s.rect(1.0, 1.6, 1.9, 2.3, '#9da2a5')
    s.rect(1.0, 2.9, 1.9, 3.5, '#9da2a5')
    s.rect(L - 6.6, 3.3, L - 5.9, 3.62, '#33393e')
    s.rect(17.7, 2.45, L + 1, 2.72, WHITE)
    s.band(4.02, H + 1, GREY)
    s.rect(L - 4.3, 1.36, L - 4.27, 2.95, '#c9cccb')
    s.rect(L - 5.2, 1.36, L - 5.17, 2.95, '#c9cccb')
    # The cab's window: a quarter of a circle behind the wide red hoop.
    s.poly(
        [(L - 3.3, 2.0, 0.05), (L - 1.3, 2.0, 0.08), (L - 1.6, 2.6, 0.3), (L - 2.3, 3.06, 0.5), (L - 3.3, 3.18, 0.1)],
        SCREEN,
        glass=1,
    )
    s.rect(L - 2.62, 2.0, L - 2.55, 3.1, PANEL)
    along(c, [(-0.1, 1.0), (0.1, 1.5), (0.42, 2.25), (1.0, 3.2), (1.6, 3.85), (2.3, 4.2)], 0.42, RED)
    s.rect(L - 0.8, Z0 - 1, L + 1, 1.34, BLUE)
    f.fill(RED)
    f.poly(both([(1.06, H + 1), (1.12, 3.95, 0.1), (1.1, 2.1, 0.14)]), PANEL)
    f.window(-0.92, 2.2, 0.92, 3.42, r=0.12, frame=0)
    f.rect(-0.62, 3.55, 0.62, 3.8, '#0f1113', r=0.03)
    f.rect(-0.45, 3.6, 0.45, 3.75, '#a9d23c', r=0.02)
    pair(f, [(1.22, 1.72, 0.05), (1.22, 1.46, 0.05), (0.7, 1.46, 0.05), (0.7, 1.72, 0.05)], PANEL)
    f.band(Z0 - 1, 1.32, '#24282c')
    [f.grille(y - 0.3, 0.72, y + 0.3, 1.28, '#3b4146', lines=5) for y in (-0.98, 0.98)]
    c.body(
        DTZ,
        nose=Nose(
            top=[(0, 1.36), (0.12, 1.6), (0.5, 2.3), (1.1, 3.25), (1.75, 3.98), (2.6, 4.42), (3.6, H)],
            low=[(0, 0.62), (1.7, 0.6), (2.3, FLOOR)],
            wide=[(0, 0.8), (0.12, 0.88), (0.5, 0.94), (1.4, 1)],
            rings=7,
        ),
        n=3,
        roof_from=0.8,
    )
    c.lamps([(1.08, 1.59), (0.84, 1.59)], r=0.08)
    c.lamps([(0, 4.05)], r=0.06)
    c.coupler(0.95, out=0.3)
    tub(c, 4.6, 19.3, FLOOR)
    c.bogie(2.8)
    c.bogie(L - 4.0)
    c.under(L - 1.9, L - 0.3, wide=2.1, z=0.18, top=0.65)
    c.gear(0.5, 1.2, 1.5, 0.12, colour='#8b9194')
    c.gear(5.6, 9.2, 1.8, 0.14, colour='#8b9194')
    c.gear(15.6, 19.8, 1.8, 0.14, colour='#8b9194')
    c.pantograph(2.9, z=H + 0.02, ahead=False)


@vehicle('sbb-rabe514', px=38)
def dtz(v):
    dtz_end(v)
    dtz_mid(v)


# ---- DPZ
NAVY, SAND = '#24407f', '#8b8980'
DW, DH = 2.78, 4.6
DPZ = [(1.39, FLOOR, 0), (1.39, 3.0, 0.4), (1.2, 4.1, 0.4), (0.75, 4.5, 0.4), (0, DH)]
CAB = Nose(
    top=[(0, 1.62), (0.08, 1.78), (0.75, 2.95), (1.42, 4.12), (1.62, 4.4), (1.95, 4.55), (2.3, DH)],
    low=[(0, 0.62), (1.6, 0.62), (2.0, FLOOR)],
    wide=[(0, 0.92), (0.1, 0.96), (0.3, 1)],
    rings=5,
)


def dpz_front(c):
    """The same red mask on the engine and on the cab coach: a broad hoop, a window that leans back, lamps in the corners of a black skirt."""
    s, f, L = c.side, c.front, c.length
    s.poly([(L - 0.5, -1), (L - 0.5, 1.7), (L - 1.95, 4.25), (L - 1.95, DH + 1), (L + 1, DH + 1), (L + 1, -1)], RED)
    c.roof.rect(L - 1.95, -2, L + 1, 2, RED)
    f.fill(RED)
    f.poly(both([(0.86, 3.98, 0.16), (1.1, 2.6, 0.12), (1.1, 2.3, 0.14)]), PANEL)
    f.window(-0.92, 2.42, 0.92, 3.36, r=0.1, frame=0)
    f.rect(-0.72, 3.5, 0.72, 3.82, '#0f1113', r=0.04)
    f.rect(-0.6, 3.55, 0.6, 3.77, '#a9d23c', r=0.03)
    f.poly(both([(1.12, 1.5, 0.06), (1.12, 1.16, 0.04), (0.9, 1.1), (0.9, -1)]), '#202326')
    f.band(-1, 0.74, '#54585b')
    [f.rect(y - 0.17, 0.86, y + 0.17, 1.14, '#3c4043', r=0.03) for y in (-0.92, 0.92)]


def dpz_cab(c):
    c.lamps([(1.0, 1.36), (0.8, 1.36)], r=0.075)
    c.lamps([(0, 4.2)], r=0.06)
    c.coupler(1.02, out=0.32)
    c.under(c.length - 1.9, c.length - 0.25, wide=2.2, z=0.2, top=0.7, colour='#4a4e51')


def dpz_coach(v, name, low=False, cab=False):
    """`low`: the coach of 2012 with doors at the platform's height between the bogies; the others have theirs over the bogies."""
    c = v.car(name, 26.3, DW, DH, 0.34)
    s, r, L = c.side, c.roof, c.length
    s.fill(WHITE)
    s.band(-1, 1.84, NAVY)
    s.band(2.96, DH + 1, NAVY)
    s.band(4.18, DH + 1, SAND)
    r.fill(SAND)
    for y in (-0.5, 0.5):
        r.rect(0, y - 0.03, L, y + 0.03, '#7a786f')
    if low:
        s.glazing(5.2, L - 5.2, 3.1, 3.86, posts=[5.2 + 1.77 * i for i in range(1, 9)], r=0.1, post='#3a4553')
        for a in (1.2, 2.2, 3.2, L - 3.85, L - 2.85, L - 1.85):
            s.window(a, 1.98, a + 0.68, 2.74, r=0.06)
        s.windows(9.0, L - 9.0, 1.0, 1.72, count=5, gap=0.35)
        for x in (7.7, L - 7.7):
            c.door(x, 0.44, 2.6, wide=1.4, colour=RED, pane=(0.75, 0.3), side=0.19, r=0.03)
        for x in (1.0, L - 4.0):
            c.gear(x, x + 3.0, 1.7, 0.16, colour='#9c9a92')
    else:
        b = L - (6.0 if cab else 3.1)
        s.glazing(
            4.6,
            L - (7.6 if cab else 4.6),
            3.1,
            3.86,
            posts=[4.6 + 1.7 * i for i in range(1, 9 if cab else 10)],
            r=0.1,
            post='#3a4553',
        )
        s.windows(5.4, L - (7.9 if cab else 5.4), 1.05, 1.78, count=7 if cab else 8, gap=0.35)
        s.rect(-1, 1.84, 1.1, 2.96, NAVY)
        s.window(1.25, 1.98, 1.95, 2.8, r=0.06)
        s.rect(L - 1.1, 1.84, L + 1, 2.96, NAVY)
        if not cab:
            s.window(L - 1.95, 1.98, L - 1.25, 2.8, r=0.06)
        for x in (3.1, b):
            c.door(x, 0.82, 2.86, wide=1.35, colour=RED, pane=(0.75, 0.3), side=0.18, r=0.03)
        for x in (8.0, 15.0):
            c.gear(x, x + 3.4, 1.5, 0.12, colour='#9c9a92')
    if cab:
        s.rect(L - 4.7, 1.0, L + 1, 4.18, NAVY)
        s.window(L - 3.0, 2.05, L - 2.0, 2.85, r=0.06)
        s.rect(L - 4.3, 0.95, L - 3.5, 2.95, '#1d3368')
        s.window(L - 4.12, 2.1, L - 3.68, 2.75, r=0.05)
        dpz_front(c)
    c.body(DPZ, nose=CAB if cab else None, n=3, roof_from=0.78 if cab else 0.62)
    tub(c, 5.4, L - 5.4, FLOOR)
    c.bogie(3.4)
    c.bogie(L - (4.3 if cab else 3.4))
    if cab:
        dpz_cab(c)


def re450(v):
    c = v.car('re450', 18.1, DW, 4.5, 0.5)
    s, r, L = c.side, c.roof, c.length
    s.fill(NAVY)
    s.band(-1, 0.92, '#2c3036')
    r.fill(SAND)
    for i in range(9):
        s.rect(2.6, 1.32 + i * 0.2, L - 4.2, 1.345 + i * 0.2, '#4a659f')
    for i in range(6):
        s.poly(
            [
                (2.9 + i * 1.85, 3.5, 0.04),
                (4.55 + i * 1.85, 3.5, 0.04),
                (4.55 + i * 1.85, 3.98, 0.04),
                (2.9 + i * 1.85, 3.98, 0.04),
            ],
            '#a7a396',
        )
    s.band(4.16, 9, SAND)
    s.rect(0.7, 1.0, 1.4, 3.0, '#1d3368')
    s.window(0.82, 2.2, 1.28, 2.85, r=0.05)
    s.rect(L - 3.85, 1.0, L - 3.15, 3.1, '#1d3368')
    s.window(L - 3.72, 2.2, L - 3.28, 2.95, r=0.05)
    s.window(L - 2.85, 2.2, L - 1.75, 3.0, r=0.06)
    s.rect(L - 2.33, 2.2, L - 2.27, 3.0, '#0f1214')
    dpz_front(c)
    p = [(1.39, 0.5, 0.05), (1.39, 3.2, 0.2), (1.08, 4.16, 0.25), (0.7, 4.42, 0.3), (0, 4.5)]
    c.body(
        p,
        n=3,
        nose=Nose(top=[(d, z * 4.5 / DH) for d, z in CAB.top], low=[(0, 0.62), (0.5, 0.5)], wide=CAB.wide, rings=5),
        roof_from=0.78,
    )
    dpz_cab(c)
    c.bogie(3.7, base=2.8, wheel=1.1)
    c.bogie(L - 3.9, base=2.8, wheel=1.1)
    c.under(6.0, 12.0, z=0.3)
    c.gear(6.6, 9.4, 1.5, 0.12, colour='#9c9a92')
    c.gear(10.2, 14.6, 1.7, 0.1, colour='#7f7d75')
    c.pantograph(4.4, ahead=False)


@vehicle('sbb-dpz', px=36)
def dpz(v):
    re450(v)
    dpz_coach(v, 'ndw', low=True)
    dpz_coach(v, 'b')
    dpz_coach(v, 'bt', cab=True)


# ---- Re 420 LION: one at each end of the six older coaches of the rush hour
@vehicle('sbb-lion', px=50)
def lion(v):
    L, w, h, grey, dark = 14.1, 2.95, 3.9, '#5b6063', '#33383b'
    c = v.car('re420', L, w, h, 0.9)
    s, r = c.side, c.roof
    s.fill('#d9252a')
    s.band(-1, 1.42, '#4a4f52')
    s.band(3.3, 9, grey)
    r.fill(grey)
    for x in (4.3, 6.6, 8.9):
        s.window(x, 2.2, x + 1.0, 3.0, r=0.08)
    for a, d in ((0, 1), (L, -1)):
        # (both ends are the same: dark round the big panes, which go on round the corner, and the driver's door behind)
        s.rect(a - d, 2.2, a + d * 1.75, 3.3, dark)
        p, q = sorted((a + d * 0.12, a + d * 0.62))
        s.window(p, 2.28, q, 3.14, r=0.06, frame=0)
        p, q = sorted((a + d * 1.0, a + d * 1.6))
        s.rect(p, 1.42, q, 3.24, '#b81d22')
        s.window(p + 0.12, 2.3, q - 0.12, 3.05, r=0.05)
    for f in (c.front, c.rear):
        f.fill('#d9252a')
        f.band(2.2, 3.3, dark)
        f.band(3.3, 9, grey)
        f.band(-1, 1.36, '#4a4f52')
        [
            f.window(min(y * 0.17, y * 1.24), 2.28, max(y * 0.17, y * 1.24), 3.16, r=0.1, frame=0.025, rim='#c9cdd0')
            for y in (-1, 1)
        ]
        [f.rect(y * 1.0 - 0.24, 1.48, y * 1.0 + 0.24, 1.74, '#8e1a1e', r=0.05) for y in (-1, 1)]
    n = dict(
        top=[(0, 2.15), (0.02, 2.2), (0.32, 3.3), (0.5, 3.6), (0.85, h)],
        low=[(0, 0.9)],
        wide=[(0, 0.86), (0.06, 0.93), (0.25, 1)],
        rings=4,
        straight=True,
    )
    c.body(
        [(1.475, 0.9, 0), (1.475, 3.0, 0.3), (1.36, 3.42, 0.2), (0.95, 3.75, 0.3), (0, h)],
        nose=Nose(**n),
        tail=Nose(**n),
        n=3,
        front_from=0.6,
        roof_from=0.75,
    )
    for e in (True, False):
        c.lamps([(1.0, 1.61)], r=0.1, front=e, n=7)
        c.lamps([(0, 3.05)], r=0.08, front=e, n=6)
        c.buffers(1.06, front=e, out=0.55)
    c.under(-0.1, 0.8, wide=2.3, z=0.2, top=1.0, colour='#4a4e51', lods=(0,))
    c.under(L - 0.8, L + 0.1, wide=2.3, z=0.2, top=1.0, colour='#4a4e51', lods=(0,))
    c.bogie(3.2, base=2.8, wheel=1.2)
    c.bogie(L - 3.2, base=2.8, wheel=1.2)
    c.under(5.4, L - 5.4, z=0.35, top=1.0, lods=(0,))
    c.gear(4.6, 9.5, 1.5, 0.16, colour='#6f7578', lods=(0,))
    c.pantograph(2.9, ahead=False)
    c.pantograph(L - 2.9, up=False)
