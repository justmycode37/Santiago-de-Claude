"""BLS besides the MIKA: NINA RABe 525 (also RegionAlps'), Lötschberger RABe 535, MUTZ RABe 515, and the GoldenPass Express behind a Re 465."""

from kit import vehicle, Nose, shape as S
from models.private_flirt1 import panes, cut, roof
from models.private_flirt3 import pods, GREEN, GLASS, BLACK, BSILVER


def ends(s, L, cab):
    """The dark skirt is cut out over the shared bogies, and over the driven one below the cab."""
    cut(s, -0.2, 1.7, 0.86, 0.38)
    cut(s, cab if cab else L + 0.2, 1.95 if cab else 1.7, 0.95 if cab else 0.86, 0.42 if cab else 0.38)


# -- NINA: flat faces with edges, as if folded out of sheet: the windscreen leans back, the corners are cut off
NW, NH, NZ = 3.0, 3.95, 0.36
NPROFILE = [
    (1.34, NZ),
    (1.47, 0.66, 0.1),
    (1.5, 1.05, 0.3),
    (1.5, 2.85, 0.2),
    (1.36, 3.36, 0.12),
    (1.0, 3.84, 0.12),
    (0, NH),
]
NNOSE = Nose(
    top=[(0, 1.12), (0.12, 1.5), (0.3, 1.98), (1.0, 3.3), (1.22, 3.62), (1.75, 3.86), (2.2, NH)],
    low=[(0, 0.4), (0.8, NZ)],
    wide=[(0, 0.80), (0.3, 0.84), (1.0, 0.915), (1.5, 0.97), (2.0, 1)],
    rings=6,
    straight=True,
)


def nina_cab(v, white, band, low, face, doors, top, stripe):
    L = 16.6
    c = v.car('cab', L, NW, NH, NZ)
    s, f = c.side, c.front
    s.fill(white)
    s.band(-1, 0.6, '#54595d')
    c.roof.fill(top)
    if band:
        s.band(band[0], band[1], band[2])
    s.band(3.36, 9, stripe)
    s.band(3.56, 9, top)
    if band:
        s.rect(L - 4.0, 0.62, L + 1, 3.3, white)
    s.rect(L - 1.2, 0.62, L + 1, 1.62, low) if face == low else None
    panes(s, 0, L - 3.9, (8.35,), z=(1.62, 2.78), up=1.72, high=(9.2, 13.0), wide=1.2, gap=0.24, frame=0.02, r=0.12)
    s.poly(
        [
            (L - 2.35, 2.98, 0.14),
            (L - 1.22, 2.98, 0.14),
            (L - 0.78, 2.05, 0.1),
            (L - 0.92, 1.62, 0.12),
            (L - 2.35, 1.62, 0.14),
        ],
        BLACK,
    )
    s.poly(
        [
            (L - 2.25, 2.88, 0.12),
            (L - 1.3, 2.88, 0.12),
            (L - 0.9, 2.05, 0.1),
            (L - 1.0, 1.74, 0.1),
            (L - 2.25, 1.74, 0.12),
        ],
        GLASS,
        glass=1,
    )
    s.rect(L - 3.35, 0.75, L - 2.6, 3.05, '#00000050', r=0.1, width=0.03)
    s.window(L - 3.2, 1.9, L - 2.75, 2.85, frame=0.02)
    c.door(8.35, 0.55, 2.86, wide=1.4, colour=doors, pane=(0.62, 0.25), side=0.16)
    f.fill(face)
    f.poly([(-1.16, 1.92, 0.1), (1.16, 1.92, 0.1), (1.08, 3.3, 0.1), (-1.08, 3.3, 0.1)], BLACK)
    f.poly([(-1.05, 2.02, 0.08), (1.05, 2.02, 0.08), (0.99, 2.9, 0.08), (-0.99, 2.9, 0.08)], GLASS, glass=1)
    f.rect(-0.62, 3.0, 0.62, 3.2, '#a9c23a', r=0.02)
    if face != low:
        f.band(-1, 1.86, white)
        f.poly([(-1.25, 1.62, 0.1), (1.25, 1.62, 0.1), (1.35, 0.95, 0.1), (-1.35, 0.95, 0.1)], low)
        f.band(3.36, 9, stripe)
    f.rect(-0.62, 0.78, 0.62, 1.34, '#17191b', r=0.06)
    f.band(-1, 0.78, '#3f4448' if face != low else '#d5d8da')
    f.rect(-0.62, 0.7, 0.62, 1.3, '#17191b', r=0.06)
    f.rect(-0.2, 3.44, 0.2, 3.62, '#2a2e31', r=0.03)
    c.roof.rect(L - 1.9, -2, L + 1, 2, top if face != low else face)
    ends(s, L, L - 4.0)
    c.body(NPROFILE, nose=NNOSE, front_from=0.5, roof_from=0.86)
    c.lamps([(0.98, 1.4)], r=0.11, n=8)
    c.lamps([(0, 3.5)], r=0.07, n=6)
    c.coupler(1.02, out=0.3, size=0.36)
    c.bogie(-0.2, base=2.3, wheel=0.75)
    c.bogie(L - 4.0, base=2.3, wheel=0.75)
    c.under(1.8, L - 5.8, z=0.24)
    roof(
        c,
        ((1.2, 5.0, 1.7, 0.2), (6.0, 10.0, 1.7, 0.2), (10.8, 13.4, 1.6, 0.16)),
        trough='#8a9095',
        b=13.8,
        gear='#a7adb1',
    )


def nina_mid(v, white, band, doors, top, stripe):
    L = 13.9
    c = v.car('mid', L, NW, NH, NZ)
    s = c.side
    s.fill(white)
    s.band(-1, 0.6, '#54595d')
    c.roof.fill(top)
    if band:
        s.band(band[0], band[1], band[2])
    s.band(3.36, 9, stripe)
    s.band(3.56, 9, top)
    panes(s, 0, L, (L / 2,), z=(1.62, 2.78), wide=1.2, gap=0.24, frame=0.02, hi=L - 0.05, r=0.12)
    c.door(L / 2, 0.55, 2.86, wide=1.4, colour=doors, pane=(0.62, 0.25), side=0.16)
    ends(s, L, None)
    c.body(NPROFILE, n=3)
    c.bogie(-0.2, base=2.3, wheel=0.75)
    c.under(1.8, L - 1.8, z=0.24)
    roof(c, ((4.6, 8.4, 1.7, 0.2), (9.2, 12.8, 1.7, 0.2)), trough='#8a9095', gear='#a7adb1')
    c.pantograph(2.0, z=NH + 0.12)


@vehicle('bls-nina', px=48)
def nina(v):
    k = dict(white='#eceeec', band=None, doors=GREEN, top='#979da2', stripe='#b9d95a')
    nina_cab(v, low=GREEN, face='#d9dddb', **k)
    nina_mid(v, **k)


@vehicle('ra-nina', px=48)
def ra_nina(v):
    red = '#e3262b'
    k = dict(white='#f1f2f1', band=(1.5, 2.95, red), doors=red, top='#c3c8cb', stripe=red)
    nina_cab(v, low=red, face=red, **k)
    nina_mid(v, **k)


# -- Lötschberger: the same underneath, but round; silver with a black band like the MIKA
LW, LH, LZ = 3.0, 4.05, 0.34
LPROFILE = [
    (1.32, LZ),
    (1.46, 0.66, 0.12),
    (1.5, 1.1, 0.4),
    (1.5, 2.7, 0.5),
    (1.38, 3.36, 0.4),
    (1.04, 3.92, 0.3),
    (0, LH),
]
LNOSE = Nose(
    top=[(0, 1.55), (0.1, 1.85), (0.5, 2.7), (0.92, 3.4), (1.3, 3.8), (1.8, 3.97), (2.4, LH)],
    low=[(0, 0.42), (0.8, LZ)],
    wide=[(0, 0.80), (0.12, 0.87), (0.5, 0.935), (1.2, 0.985), (2.0, 1)],
    rings=7,
)


def loe_wall(c, a, b, doors, hi, blind=()):
    s = c.side
    s.fill(BSILVER)
    s.band(-1, 0.58, '#6d7377')
    s.band(3.34, 9, '#a6acb1')
    s.band(3.24, 3.36, GREEN)
    c.roof.fill('#8f969b')
    s.rect(a, 1.42, b, 2.84, '#1f2327', r=0.08)
    panes(s, max(a, 0), min(b, c.length), doors, z=(1.56, 2.72), wide=1.25, gap=0.22, hi=hi, r=0.1, skip=blind)
    for x in doors:
        c.door(x, 0.55, 2.88, wide=1.42, colour=GREEN, pane=(0.62, 0.22), side=0.22)


@vehicle('bls-loetschberger', px=47)
def loetschberger(v):
    L = 16.9
    c = v.car('cab', L, LW, LH, LZ)
    s, f = c.side, c.front
    loe_wall(c, -1, L - 3.9, (8.3,), L - 4.0)
    s.rect(L - 1.9, 3.2, L + 1, 3.36, BSILVER)
    s.poly(
        [
            (L - 2.5, 2.96, 0.14),
            (L - 1.4, 2.92, 0.2),
            (L - 0.85, 2.0, 0.12),
            (L - 1.0, 1.68, 0.1),
            (L - 2.5, 1.68, 0.14),
        ],
        GLASS,
        glass=1,
    )
    s.rect(L - 3.55, 0.75, L - 2.8, 3.05, '#00000050', r=0.1, width=0.03)
    s.window(L - 3.4, 1.95, L - 2.95, 2.85, frame=0.02)
    f.fill(BSILVER)
    f.poly(
        [(-1.16, 1.82, 0.1), (1.16, 1.82, 0.1), (1.2, 3.0, 0.3), (0.98, 4.6), (-0.98, 4.6), (-1.2, 3.0, 0.3)], '#1c2024'
    )
    f.poly(
        [
            (-1.04, 1.98, 0.1),
            (1.04, 1.98, 0.1),
            (1.05, 2.95, 0.2),
            (0.95, 3.2, 0.1),
            (-0.95, 3.2, 0.1),
            (-1.05, 2.95, 0.2),
        ],
        GLASS,
        glass=1,
    )
    f.rect(-0.5, 3.3, 0.5, 3.46, '#f0a63c', r=0.02)
    f.poly([(-0.86, 1.72, 0.05), (0.86, 1.72, 0.05), (0.8, 1.24, 0.05), (-0.8, 1.24, 0.05)], GREEN)
    f.rect(-0.62, 0.62, 0.62, 1.24, '#17191b', r=0.05)
    f.band(-1, 0.6, '#3f4448')
    for q in (-1, 1):
        f.poly(
            [(q * 0.84, 1.36, 0.06), (q * 1.3, 1.36, 0.08), (q * 1.3, 1.76, 0.08), (q * 0.84, 1.68, 0.06)], '#17191b'
        )
    c.roof.rect(L - 2.2, -0.98, L + 1, 0.98, '#1c2024')
    ends(s, L, L - 4.1)
    c.body(LPROFILE, nose=LNOSE, front_from=0.5, roof_from=0.87)
    c.lamps([(1.0, 1.55)], r=0.095, n=8)
    c.lamps([(0, 3.66)], r=0.07, n=6)
    c.coupler(0.95, out=0.25, size=0.36)
    pods(c, y=1.0, z=0.95, wide=0.34, high=0.3, out=0.18)
    c.bogie(-0.2, base=2.3, wheel=0.75)
    c.bogie(L - 4.1, base=2.3, wheel=0.75)
    c.under(1.8, L - 5.9, z=0.24)
    roof(
        c,
        ((1.2, 5.0, 1.7, 0.2), (6.0, 10.0, 1.7, 0.2), (10.8, 13.4, 1.6, 0.16)),
        trough='#7b8186',
        b=13.9,
        gear='#8d9397',
    )
    L = 13.95
    c = v.car('mid', L, LW, LH, LZ)
    loe_wall(c, -1, L + 1, (L / 2,), L - 0.05)
    ends(c.side, L, None)
    c.body(LPROFILE, n=3)
    c.bogie(-0.2, base=2.3, wheel=0.75)
    c.under(1.8, L - 1.8, z=0.24)
    roof(c, ((4.6, 8.4, 1.7, 0.2), (9.2, 12.8, 1.7, 0.2)), gear='#8d9397')
    c.pantograph(2.0, z=LH + 0.12)


# -- MUTZ: a KISS; between two upper decks lies a hollow for converters and pantographs
W, H, Z0, FLOOR, END = 2.80, 4.595, 0.28, 0.84, 4.14
KISS = [(1.40, FLOOR, 0), (1.40, 3.2, 0.5), (1.27, 4.10, 0.3), (0.88, 4.47, 0.3), (0, H)]
KNOSE = Nose(
    top=[(0, 1.5), (0.1, 1.85), (0.34, 2.4), (0.95, 3.41), (1.6, 4.14), (2.3, 4.47), (3.0, H)],
    low=[(0, 0.6), (1.6, 0.55), (2.3, FLOOR)],
    wide=[(0, 0.74), (0.1, 0.81), (0.34, 0.875), (0.95, 0.945), (2.3, 1)],
    rings=5,
)
KROOF = '#8a9196'


def tub(c, x0, x1):
    """The lower deck between the bogies hangs lower than the rest."""
    w = c.width / 2
    p = S.rounded([(0, Z0), (w - 0.14, Z0), (w, Z0 + 0.2), (w, FLOOR)], 0.1, 2)
    e = FLOOR - 0.03
    c.painted(
        *S.loft(
            [(x, S.ring(p, 1, l, FLOOR, Z0, FLOOR)) for x, l in ((x0, e), (x0 + 0.55, Z0), (x1 - 0.55, Z0), (x1, e))]
        )
    )


def step(x):
    return Nose(top=[(0, END), (x - 0.3, END), (x, H)], wide=[(0, 1)], straight=True)


def mutz_wall(c, doors, up):
    s, r = c.side, c.roof
    a, b = doors
    s.fill(BSILVER)
    s.band(4.2, 9, KROOF)
    s.band(4.08, 4.2, GREEN)
    r.fill(KROOF)
    s.windows(a + 1.0, b - 1.0, 1.2, 1.95, count=6, gap=0.14, r=0.1)
    s.windows(up[0], up[1], 3.22, 3.96, count=7, gap=0.18, r=0.12)
    for y in (-0.78, 0.78):
        r.rect(0, y - 0.02, c.length, y + 0.02, '#747b80')
    for x in doors:
        c.door(x, 0.52, 2.78, wide=1.5, colour=GREEN, pane=(0.68, 0.24), side=0.22, r=0.04)


@vehicle('bls-mutz', px=37)
def mutz(v):
    c = v.car('end', 25.5, W, H, Z0)
    L = c.length
    s, f, r = c.side, c.front, c.roof
    mutz_wall(c, (6.9, 16.8), (5.6, 17.4))
    s.rect(L - 3.4, 4.0, L + 1, 4.22, BSILVER)
    for x in (3.4, 19.4):
        s.window(x, 2.05, x + 0.6, 2.9, r=0.1)
    s.rect(1.0, 1.5, 1.9, 2.85, '#cdd2d5', r=0.05)
    s.rect(L - 4.6, 1.3, L - 3.8, 2.95, '#cfd4d7', r=0.05)
    s.grille(L - 6.4, 3.5, L - 5.7, 4.0, '#8f969b')
    s.poly([(L - 1.0, 2.05, 0.12), (L - 1.6, 3.0, 0.2), (L - 2.9, 3.05, 0.12), (L - 2.9, 1.95, 0.12)], GLASS, glass=1)
    s.rect(L - 2.1, 1.98, L - 2.03, 3.03, '#16191c')
    f.fill(BSILVER)
    f.poly([(-1.02, 2.12), (0, 1.86), (1.02, 2.12), (0.7, 1.25), (-0.7, 1.25)], GREEN)
    f.poly(
        [
            (-1.03, 2.2, 0.08),
            (0, 1.92, 0.1),
            (1.03, 2.2, 0.08),
            (1.06, 3.4, 0.3),
            (0.96, H + 1),
            (-0.96, H + 1),
            (-1.06, 3.4, 0.3),
        ],
        '#22272d',
    )
    f.poly([(-0.94, 2.3, 0.1), (0.94, 2.3, 0.1), (0.95, 3.35, 0.12), (-0.95, 3.35, 0.12)], GLASS, glass=1)
    f.rect(-0.66, 3.5, 0.66, 3.78, '#0f1113', r=0.03)
    f.rect(-0.5, 3.55, 0.5, 3.73, '#f2a63a', r=0.02)
    r.rect(L - 2.4, -0.94, L + 1, 0.94, '#22272d')
    for q in (-1, 1):
        f.poly([(q * 0.72, 1.4, 0.05), (q * 1.4, 1.42, 0.06), (q * 1.4, 1.72, 0.06), (q * 0.84, 1.66, 0.05)], '#17191b')
    f.rect(-0.62, 0.5, 0.62, 1.24, '#1b1d20', r=0.05)
    [f.grille(y - 0.25, 0.72, y + 0.25, 1.2, '#33393d', lines=4) for y in (-0.96, 0.96)]
    c.body(KISS, tail=step(2.9), nose=KNOSE, n=3, front_from=0.5, roof_from=0.87)
    c.tail = None
    c.lamps([(1.0, 1.56)], r=0.095, n=8)
    c.lamps([(0, 4.0)], r=0.08, n=6)
    c.coupler(0.9, out=0.3)
    pods(c, y=0.96, z=0.84, wide=0.42, high=0.42, out=0.12, colour='#2f3438')
    tub(c, 4.75, 18.85)
    c.bogie(2.9, base=2.7)
    c.bogie(20.71, base=2.7)
    c.gear(3.4, 6.4, 1.7, 0.1, colour='#9aa1a5')
    c.gear(17.4, 21.0, 1.7, 0.1, colour='#9aa1a5', lods=(0,))
    c.pantograph(1.35, z=END + 0.1, ahead=False)
    c = v.car('mid', 24.4, W, H, Z0)
    mutz_wall(c, (6.45, 17.95), (5.0, 19.4))
    s = c.side
    for x in (0.9, 2.4, 21.4, 22.9):
        s.window(x, 2.05, x + 0.6, 2.9, r=0.1)
    c.body(KISS, nose=step(2.4), tail=step(2.4), n=3, roof_from=0.6)
    c.nose = c.tail = None
    c.lean = 0.0
    tub(c, 4.3, 20.1)
    c.bogie(2.62)
    c.bogie(21.78)
    c.gear(3.2, 6.0, 1.7, 0.1, colour='#9aa1a5')
    c.gear(18.4, 21.2, 1.7, 0.1, colour='#9aa1a5')
    c.gear(22.2, 23.8, 1.9, 0.42, z=END - 0.06, colour='#858c91')
    c.gear(0.5, 2.0, 1.6, 0.3, z=END - 0.06, colour='#858c91')


# -- GoldenPass Express: midnight blue, the panoramic windows in a cream frame, coaches of the metre gauge's size; the engine pushes or pulls
BLUE, CREAM, LIME = '#1d2c5c', '#efe8cf', '#b5dc1c'
GPROFILE = [
    (1.2, 0.42),
    (1.31, 0.7, 0.1),
    (1.325, 1.2, 0.3),
    (1.325, 2.6, 0.4),
    (1.2, 3.3, 0.45),
    (0.85, 3.68, 0.25),
    (0, 3.8),
]


def gpx_coach(v, name, L, cab=False):
    c = v.car(name, L, 2.65, 3.8, 0.42)
    s, f = c.side, c.front
    s.fill(BLUE)
    s.band(-1, 0.62, '#2b2f36')
    s.band(3.42, 9, '#4a5058')
    c.roof.fill('#4a5058')
    b = L - (4.0 if cab else 2.6)
    s.rect(-1, 1.5, 2.5, 3.3, CREAM)
    if not cab:
        s.rect(b, 1.5, L + 1, 3.3, CREAM)
    s.rect(2.3, 1.5, b + 0.2, 3.3, CREAM, r=0.08)
    s.rect(2.4, 1.6, b + 0.1, 3.22, BLUE, r=0.08)
    s.windows(2.5, b, 1.68, 3.14, wide=1.6, gap=0.14, frame=0, r=0.08)
    s.band(1.18, 1.23, CREAM)
    c.door(1.35, 0.62, 2.95, wide=1.0, colour=CREAM, leaves=1, pane=(0.9, 0.25))
    if cab:
        s.poly(
            [
                (L - 3.4, 3.1, 0.1),
                (L - 1.75, 3.1, 0.35),
                (L - 1.0, 1.75, 0.2),
                (L - 1.0, 1.55, 0.1),
                (L - 3.4, 1.55, 0.1),
            ],
            CREAM,
        )
        s.poly(
            [
                (L - 3.3, 3.02, 0.1),
                (L - 1.8, 3.02, 0.35),
                (L - 1.12, 1.75, 0.2),
                (L - 1.12, 1.64, 0.1),
                (L - 3.3, 1.64, 0.1),
            ],
            GLASS,
            glass=1,
        )
        f.fill(BLUE)
        f.poly([(-0.94, 1.8, 0.1), (0.94, 1.8, 0.1), (0.8, 3.36, 0.12), (-0.8, 3.36, 0.12)], BLACK)
        f.poly([(-0.86, 1.88, 0.08), (0.86, 1.88, 0.08), (0.75, 3.0, 0.08), (-0.75, 3.0, 0.08)], GLASS, glass=1)
        f.rect(-0.5, 3.1, 0.5, 3.24, '#f0a63c', r=0.02)
        f.rect(-0.66, 0.75, 0.66, 1.3, '#17191b', r=0.06)
        f.band(-1, 0.6, '#3f4448')
        c.roof.rect(L - 2.6, -2, L + 1, 2, BLUE)
        for q in (-1, 1):
            f.poly([(q * 1.0, 1.72, 0.04), (q * 1.24, 1.75, 0.04), (q * 1.16, 2.3, 0.05)], '#17191b')
    c.body(
        GPROFILE,
        n=3,
        nose=Nose(
            top=[(0, 1.35), (0.12, 1.65), (0.6, 2.7), (1.0, 3.3), (1.5, 3.65), (2.3, 3.8)],
            low=[(0, 0.55), (0.6, 0.42)],
            wide=[(0, 0.8), (0.12, 0.87), (0.6, 0.94), (1.5, 1)],
            rings=7,
        )
        if cab
        else None,
        front_from=0.5 if cab else 0.62,
        roof_from=0.87 if cab else 0.72,
    )
    if cab:
        c.lamps([(0.9, 1.86)], r=0.08, n=8)
        c.coupler(0.98, out=0.4, size=0.36)
    c.bogie(2.4, base=2.1, wheel=0.75)
    c.bogie(L - (3.9 if cab else 2.4), base=2.1, wheel=0.75)
    c.under(4.4, L - 5.9, z=0.3)
    c.gear(1.0, 4.2, 1.2, 0.14, colour='#6b727a')


@vehicle('bls-gpx', px=46)
def gpx(v):
    gpx_coach(v, 'cab', 18.9, True)
    gpx_coach(v, 'mid', 18.5)


@vehicle('bls-re465', px=40)
def re465(v):
    W, H, Z0, G = 2.98, 4.24, 0.42, '#8b9297'
    c = v.car('loco', 17.6, W, H, Z0)
    L = c.length
    s, r = c.side, c.roof
    s.fill(LIME)
    s.band(-1, 1.18, '#3a3f44')
    s.band(3.2, 9, G)
    r.fill(G)
    for z in (1.62, 1.8, 1.98, 2.16, 2.34, 2.52, 2.7, 2.88):
        s.rect(4.2, z - 0.018, 13.4, z + 0.018, '#93b80f')
    for a, b in ((4.0, 8.6), (9.0, 13.6)):
        s.rect(a, 3.32, b, 3.82, '#5a6065', r=0.03)
        [s.rect(a + 0.46 * i - 0.02, 3.32, a + 0.46 * i + 0.02, 3.82, '#7d848a') for i in range(1, 10)]
    for d in (lambda x: x, lambda x: L - x):
        s.poly([(d(-1), 2.22), (d(1.55), 2.22), (d(1.85), 2.32), (d(1.85), 3.06), (d(-1), 3.06)], BLACK)
        s.rect(d(0.95), 2.34, d(1.72), 2.98, GLASS, r=0.06, glass=1)
        s.rect(d(2.1), 1.3, d(2.13), 3.1, '#7f9f0d')
        s.rect(d(2.8), 1.3, d(2.83), 3.1, '#7f9f0d')
    for f in (c.front, c.rear):
        f.fill(LIME)
        f.band(-1, 1.2, '#33383d')
        f.band(3.24, 9, G)
        f.poly([(-1.6, 2.22), (1.6, 2.22), (1.6, 3.08), (-1.6, 3.08)], BLACK)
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
    c.gear(6.6, 11.0, 1.5, 0.2, colour='#a0a6aa')
