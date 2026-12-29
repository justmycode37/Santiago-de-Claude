"""SBB's single-deckers by Stadler: FLIRT RABe 521-524 (4 cars 74 m, 6 cars 105 m), its successor with the steeper front (RABe 523.1 "Mouette", TILO RABe 524.3), and the GTW RABe 520 of the Seetal line (53 m).
A livery is a function that paints what lies behind the red hoop; the rim is the stripe along the roof's edge."""

from kit import vehicle, Nose
from .sbb_regional import WHITE, RED, SLATE, ROOF, PANEL, SCREEN, both, pair, tub

DOORBLUE, GEAR, TROUGH = '#27408f', '#7f878c', '#5f676c'
W, H, Z0, FLOOR = 2.88, 4.15, 0.34, 0.86
BODY = [(1.44, FLOOR, 0), (1.44, 2.9, 0.6), (1.3, 3.55, 0.4), (0.95, 4.0, 0.3), (0, H)]
#: Upright up to the lamps, then one long curve into the roof; from above almost a half circle.
OLD = Nose(
    top=[(0, 1.4), (0.1, 1.72), (0.42, 2.3), (0.95, 2.98), (1.55, 3.52), (2.25, 3.92), (3.1, H)],
    low=[(0, 0.66), (0.5, 0.5), (2.5, 0.5), (3.0, FLOOR)],
    wide=[(0, 0.68), (0.12, 0.79), (0.45, 0.89), (1.1, 0.96), (2.2, 1)],
    rings=8,
)
NEW = Nose(
    top=[(0, 1.3), (0.1, 1.75), (0.42, 2.35), (0.85, 3.0), (1.3, 3.55), (1.85, 3.92), (2.7, H)],
    low=[(0, 0.55), (0.5, 0.42), (2.5, 0.42), (3.0, FLOOR)],
    wide=[(0, 0.76), (0.12, 0.87), (0.4, 0.94), (1.0, 0.985), (2.0, 1)],
    rings=8,
)
#: The hoop's rear edge: (metres behind the tip, height).
HOOP = [(0.42, 1.7), (0.62, 2.1), (1.0, 2.6), (1.55, 3.05), (2.3, 3.34), (3.3, 3.42)]


def ahead(c, line, colour):
    """All of the side that lies before a line (metres behind the tip, height)."""
    L = c.length
    c.side.poly([(L - d, z) for d, z in line] + [(L - line[-1][0], 9), (L + 1, 9), (L + 1, line[0][1])], colour)


def curve(c, line, width, colour):
    c.side.line([(c.length - d, z) for d, z in line], width, colour, smooth=True)


# -- liveries
def plain(c, cab):
    pass


TGREEN, TBLUE = '#3aa638', '#1866b4'


def tilo(c, cab):
    """Red, blue, white and green hoops, one behind the other; the green one runs on along the roof."""
    if not cab:
        return
    L = c.length
    curve(c, [(7.5, 3.55), (6.0, 3.5), (4.9, 3.2), (4.1, 2.65), (3.3, 2.0), (2.2, 1.6), (1.0, 1.42)], 0.3, TGREEN)
    c.side.poly([(L - 1.6, 1.3), (L + 1, 1.3), (L + 1, 1.5), (L - 0.6, 1.5)], WHITE)
    ahead(c, [(0.7, 1.62), (1.6, 1.68), (2.7, 2.3), (3.3, 2.95), (4.1, 3.4), (4.7, 3.64)], TBLUE)


LIGHT, MIDB = '#6fa3e0', '#2f62b8'


def leman(c, cab):
    """Two blues in arches: up round the cab's window, down again before the saloon, and once more on the next car."""
    if cab:
        curve(c, [(1.0, 0.7), (1.05, 1.5), (1.55, 2.35), (2.4, 2.98), (3.6, 3.5)], 0.3, MIDB)
        curve(c, [(1.42, 0.7), (1.45, 1.5), (1.9, 2.2), (2.75, 2.8), (4.1, 3.5)], 0.24, LIGHT)
        curve(c, [(4.5, 3.6), (5.3, 2.9), (5.95, 1.9), (6.2, 0.7)], 0.34, MIDB)
        curve(c, [(4.95, 3.6), (5.75, 2.9), (6.4, 1.9), (6.62, 0.7)], 0.24, LIGHT)
    else:
        curve(c, [(2.6, 0.8), (3.0, 2.3), (4.4, 3.35), (6.2, 3.4), (7.6, 2.4), (8.1, 0.8)], 0.34, MIDB)
        curve(c, [(3.1, 0.8), (3.45, 2.1), (4.6, 2.98), (6.0, 3.02), (7.2, 2.2), (7.65, 0.8)], 0.24, LIGHT)


# -- the cars
def wall(c, livery, rim, doors, a, b, cab, high=None):
    """White, a slate sill, a black band with the panes from a to b (from `high` on it is narrower: there the floor is over the bogie), red doors with a blue field above."""
    s, r = c.side, c.roof
    s.fill(WHITE)
    livery(c, cab)
    s.band(-1, 0.87, SLATE)
    s.band(3.42, 3.64, rim)
    s.band(3.64, 9, ROOF)
    r.fill(ROOF)
    s.rect(a, 1.42, high or b, 2.74, PANEL, r=0.04 if cab else 0)
    edges = [a] + [e for x in doors for e in (x - 0.78, x + 0.78)] + [high or b]
    for p, q in zip(edges[::2], edges[1::2]):
        if q - p > 0.7:
            s.windows(
                max(p, 0.1) + 0.12, min(q, c.length - 0.1) - 0.12, 1.52, 2.64, wide=1.25, gap=0.2, frame=0, r=0.08
            )
    if high:
        s.rect(high, 1.8, b, 2.74, PANEL, r=0.04)
        s.windows(high + 0.08, b - 0.12, 1.88, 2.64, wide=1.25, gap=0.2, frame=0, r=0.08)
    for x in doors:
        s.rect(x - 0.72, 2.7, x + 0.72, 2.92, DOORBLUE)
        c.door(x, 0.52, 2.72, wide=1.42, colour=RED, pane=(0.6, 0.2), side=0.17, r=0.05)


def roof(c, boxes, a=0.0, b=None):
    c.roof.rect(a + 0.3, -0.8, (b or c.length) - 0.3, 0.8, TROUGH, r=0.05)
    for p, q, w, h in boxes:
        c.gear(p, q, w, h, z=c.height - 0.1, colour=GEAR, bevel=0.09)


def old_front(c, k=1.0):
    """Black screen under a dark dome, red between and beside the lamps, which are black almonds on the corners."""
    f, s, L = c.front, c.side, c.length
    f.fill(WHITE)
    f.poly(both([(2 * k, 9), (2 * k, 1.82), (1.02 * k, 1.78), (0.8 * k, 1.44, 0.06)]), RED)
    f.poly(both([(0.86 * k, 9), (0.93 * k, 3.4), (1.04 * k, 2.96, 0.1), (0.84 * k, 1.95, 0.12)]), PANEL)
    f.poly(both([(0.93 * k, 2.92, 0.1), (0.76 * k, 2.05, 0.1)]), SCREEN, glass=1)
    f.poly(both([(0.84 * k, 3.36, 0.05), (0.92 * k, 3.06, 0.05)]), '#0f1113')
    f.rect(-0.62 * k, 3.12, 0.62 * k, 3.29, '#f2a63a', r=0.02)
    pair(
        f, [(0.72 * k, 1.56, 0.08), (0.98 * k, 1.82, 0.1), (1.6 * k, 1.84), (1.6 * k, 1.6), (1.0 * k, 1.5, 0.1)], PANEL
    )
    s.poly([(L - 1.02, 1.73, 0.03), (L - 0.4, 1.86, 0.1), (L + 1, 1.86), (L + 1, 1.56), (L - 0.4, 1.56, 0.1)], PANEL)
    f.band(-1, 0.93, SLATE)
    f.rect(-0.55 * k, 0.6, 0.55 * k, 1.24, '#1b1d20', r=0.06)
    return [(0.93 * k, 1.68)]


def new_front(c):
    """The hood reaches lower and is broader, the screen ends in a flat V, the lamps are slits, and ribbed buffers stand in the corners."""
    f, s, L = c.front, c.side, c.length
    f.fill(WHITE)
    f.poly(both([(2, 9), (2, 1.75), (1.12, 1.62), (0.7, 1.22, 0.05)]), RED)
    f.poly(both([(0.9, 9), (1.02, 3.4, 0.2), (1.1, 2.3, 0.12), (0.62, 2.03, 0.3)]), PANEL)
    f.poly(both([(0.93, 3.3, 0.12), (0.98, 2.4, 0.12), (0.5, 2.16, 0.3)]), SCREEN, glass=1)
    f.rect(-0.5, 3.42, 0.5, 3.58, '#f2a63a', r=0.02)
    pair(f, [(0.7, 1.4, 0.04), (0.78, 1.62, 0.05), (1.6, 1.8), (1.6, 1.52)], PANEL)
    s.poly([(L - 0.62, 1.82, 0.04), (L + 1, 1.72), (L + 1, 1.45), (L - 0.55, 1.6, 0.04)], PANEL)
    f.rect(-0.62, 0.5, 0.62, 1.18, '#1b1d20', r=0.05)
    f.band(-1, 0.5, SLATE)
    return [(0.96, 1.58)]


def end(v, livery, rim=RED, new=False, length=20.7):
    c = v.car('end', length, W, H, Z0)
    L = length
    s = c.side
    doors = (L - 15.6, L - 10.1)
    wall(c, livery, rim, doors, 0.0, L - 6.85, True, high=L - 9.4)
    # (before the cab's rear wall the hoop takes the place of the rim)
    ahead(c, HOOP if not new else [(0.36, 1.7), (0.55, 2.1), (0.95, 2.65), (1.5, 3.12), (2.2, 3.38), (3.2, 3.42)], RED)
    s.rect(-1, 3.64, L - 1.5, 9, ROOF)
    s.rect(L - 5.6, 1.35, L - 4.95, 2.3, '#00000038', r=0.08, width=0.025)
    if new:
        s.poly(
            [
                (L - 2.1, 1.92, 0.08),
                (L - 2.1, 2.95, 0.12),
                (L - 1.75, 2.92, 0.3),
                (L - 1.05, 2.12, 0.12),
                (L - 1.1, 1.92, 0.08),
            ],
            SCREEN,
            glass=1,
        )
        s.window(L - 3.1, 1.92, L - 2.24, 2.95, r=0.1, frame=0.02)
        s.rect(L - 2.6, 0.5, L + 1, 0.87, WHITE)
        s.band(-1, 0.5, SLATE)
    else:
        s.poly(
            [
                (L - 3.3, 1.72, 0.14),
                (L - 3.3, 2.92, 0.16),
                (L - 2.35, 2.9, 0.5),
                (L - 1.5, 2.36, 0.5),
                (L - 0.95, 1.74, 0.06),
            ],
            SCREEN,
            glass=1,
        )
        s.rect(L - 2.66, 1.74, L - 2.58, 2.9, PANEL)
    c.roof.rect(L - 3.0, -1.02, L + 1, 1.02, '#2b3137')
    lamps = new_front(c) if new else old_front(c)
    c.body(BODY, nose=NEW if new else OLD, front_from=0.5, roof_from=0.8)
    c.lamps(lamps, r=0.09, n=8)
    c.lamps([(0, 3.72 if new else 3.5)], r=0.075, n=6)
    c.coupler(0.92, out=0.3)
    [
        c.gear(
            L - 0.7,
            L + (0.02 if new else 0.12),
            0.44,
            0.42 if new else 0.3,
            z=0.72 if new else 0.8,
            y=y,
            colour='#373c40',
            bevel=0.05,
            lods=(0,),
        )
        for y in (-1.0, 1.0)
    ]
    roof(c, ((1.6, 5.2, 1.7, 0.2), (6.4, 10.2, 1.7, 0.2), (11.2, 13.6, 1.5, 0.12)), b=L - 5.0)
    [c.roof.rect(L - 5.2 + q, -0.62, L - 4.5 + q, 0.62, '#767e83', r=0.04) for q in (-1.0, 0, 1.0)]
    tub(c, 1.75, L - 6.5, FLOOR)
    c.bogie(-0.3, base=2.7, wheel=0.76)
    c.bogie(L - 4.7, base=2.7, wheel=0.87)
    c.under(L - 2.3, L - 0.5, wide=2.0, z=0.18, top=0.6)


def mid(v, livery, rim=RED, name='mid', length=15.2, pantograph=False):
    c = v.car(name, length, W, H, Z0)
    L = length
    wall(c, livery, rim, (4.95, 10.25), -1, L + 1, False)
    c.body(BODY, n=3, roof_from=0.8)
    roof(
        c,
        ((4.2, 7.0, 1.7, 0.2), (8.4, 12.6, 1.7, 0.2))
        if pantograph
        else ((1.4, 5.4, 1.7, 0.2), (7.0, 9.4, 1.5, 0.12), (10.4, 13.8, 1.7, 0.2)),
    )
    tub(c, 1.75, L - 1.75, FLOOR)
    c.bogie(-0.3, base=2.7, wheel=0.76)
    if pantograph:
        c.pantograph(2.1, z=H + 0.08)


def flirt(v, livery, rim=RED, **k):
    end(v, livery, rim, **k)
    mid(v, livery, rim, pantograph=True)
    mid(v, plain, rim, 'midb')


@vehicle('sbb-flirt', px=42)
def sbb(v):
    flirt(v, plain)


@vehicle('sbb-flirt-tilo', px=42)
def sbb_tilo(v):
    flirt(v, tilo, TGREEN)


@vehicle('sbb-flirt-lex', px=42)
def sbb_lex(v):
    flirt(v, leman)


@vehicle('sbb-flirt3', px=42)
def sbb_new(v):
    flirt(v, plain, new=True)


@vehicle('sbb-flirt3-tilo', px=42)
def sbb_new_tilo(v):
    flirt(v, tilo, TGREEN, new=True)


# ---- GTW RABe 520: narrower and lower; the motors stand in a short module between the cars
GW, GH = 2.65, 3.85
GBODY = [(1.325, 0.62, 0), (1.325, 2.75, 0.5), (1.2, 3.35, 0.4), (0.85, 3.72, 0.3), (0, GH)]
GNOSE = Nose(
    top=[(0, 1.4), (0.1, 1.72), (0.4, 2.35), (0.8, 2.98), (1.25, 3.42), (1.8, 3.7), (2.6, GH)],
    low=[(0, 0.6), (0.5, 0.5), (1.3, 0.5), (1.6, 0.62)],
    wide=[(0, 0.72), (0.12, 0.83), (0.45, 0.92), (1.0, 0.97), (1.9, 1)],
    rings=8,
)


def gwall(c, doors, a, b):
    s = c.side
    s.fill(WHITE)
    s.band(-1, 0.72, '#23282c')
    s.band(3.2, 3.46, RED)
    s.band(3.46, 9, ROOF)
    c.roof.fill(ROOF)
    s.rect(a, 1.12, b, 2.66, PANEL, r=0.04)
    edges = [a] + [e for x in doors for e in (x - 0.72, x + 0.72)] + [b]
    for p, q in zip(edges[::2], edges[1::2]):
        p, q = max(p, 0.1), min(q, c.length - 0.1)
        if q - p > 0.7:
            s.windows(p + 0.1, q - 0.1, 1.24, 2.56, wide=1.2, gap=0.18, frame=0, r=0.08)
    for x in doors:
        s.rect(x - 0.66, 2.62, x + 0.66, 2.86, DOORBLUE)
        c.door(x, 0.42, 2.64, wide=1.3, colour=RED, pane=(0.6, 0.2), side=0.15, r=0.05)


@vehicle('sbb-gtw', px=44)
def gtw(v):
    c = v.car('end', 16.6, GW, GH, 0.36)
    L = 16.6
    s = c.side
    gwall(c, (L - 9.4, L - 6.4), 0.0, L - 3.6)
    s.rect(L - 4.0, -1, L + 1, 0.72, '#23282c')
    ahead(c, [(0.4, 1.7), (0.58, 2.1), (0.95, 2.6), (1.45, 2.98), (2.1, 3.16), (3.0, 3.2)], RED)
    s.rect(-1, 3.46, L - 1.3, 9, ROOF)
    s.poly(
        [
            (L - 2.95, 1.6, 0.14),
            (L - 2.95, 2.72, 0.16),
            (L - 2.15, 2.7, 0.5),
            (L - 1.4, 2.26, 0.5),
            (L - 0.85, 1.62, 0.06),
        ],
        SCREEN,
        glass=1,
    )
    s.rect(L - 2.36, 1.62, L - 2.28, 2.7, PANEL)
    c.roof.rect(L - 2.4, -0.95, L + 1, 0.95, '#2b3137')
    lamps = old_front(c, 0.94)
    c.body(GBODY, nose=GNOSE, front_from=0.5, roof_from=0.8)
    c.lamps(lamps, r=0.09, n=8)
    c.lamps([(0, 3.44)], r=0.07, n=6)
    c.coupler(0.9, out=0.3)
    [c.gear(L - 0.6, L + 0.14, 0.4, 0.3, z=0.78, y=y, colour='#373c40', bevel=0.05, lods=(0,)) for y in (-0.92, 0.92)]
    roof(c, ((2.0, 5.0, 1.5, 0.2), (7.0, 10.4, 1.5, 0.22)), b=L - 3.4)
    tub(c, 0.1, L - 4.6, 0.62)
    c.bogie(L - 3.0, base=2.1, wheel=0.72)
    c.under(L - 1.5, L - 0.4, wide=1.9, z=0.18, top=0.55)
    c = v.car('mid', 14.5, GW, GH, 0.36)
    gwall(c, (4.6, 8.4), -1, 15.5)
    c.body(GBODY, n=3, roof_from=0.8)
    roof(c, ((3.0, 6.4, 1.5, 0.2), (8.4, 11.6, 1.5, 0.22)))
    tub(c, 1.5, 14.4, 0.62)
    c.bogie(-0.2, base=2.0, wheel=0.72, whole=True)
    # The motors' module: no panes but the gangway's, louvres, and the pantograph over it.
    c = v.car('power', 4.5, GW, 3.9, 0.5)
    s = c.side
    s.fill(WHITE)
    s.band(-1, 0.95, '#23282c')
    s.band(3.2, 3.46, RED)
    s.band(3.46, 9, ROOF)
    c.roof.fill(ROOF)
    [s.grille(a, 1.3, a + 1.2, 2.9, '#c9cccc', lines=12) for a in (0.35, 2.95)]
    s.window(1.85, 1.6, 2.65, 2.6)
    c.body([(1.325, 0.5, 0.1), (1.325, 2.8, 0.4), (1.2, 3.4, 0.4), (0.85, 3.77, 0.3), (0, 3.9)], n=3, roof_from=0.8)
    c.bogie(2.25, base=2.1, wheel=0.86)
    c.gear(0.3, 1.5, 1.6, 0.25, colour=GEAR)
    c.gear(3.2, 4.2, 1.6, 0.25, colour=GEAR)
    c.pantograph(2.3, z=4.0)
