"""The regional trains of eastern France: Régiolis, AGC, Regio 2N, X 73500, and BB 26000 with Corail coaches (TER 200, Intercités)."""

from kit import vehicle
from kit.paint import mix, shade
from .international import wrap, screen, both, nose, lamps, hull, face, cabwindow, loco_gear, corail

SILVER, GREY, GEAR, FOOT = '#dfe2e3', '#565c62', '#5b6167', '#6e7479'
#: Each region's colours: wall, field round the windows, doors, roof's edge, the front's cheeks, a second colour for the shapes on the wall.
EST = dict(wall='#e4e6e6', band='#474d53', door='#2f7fb8', edge='#6b7177', cheek='#e4e6e6', mark='#1e88c4')
BFC = dict(wall='#eef0f0', band='#474d53', door='#17614a', edge='#b7cb1c', cheek='#eef0f0', mark='#a6c01f')
AURA = dict(wall='#2ba6de', band='#2ba6de', door='#eef2f4', edge='#2c4ea3', cheek='#2ba6de', mark='#eef2f4')


# -- Régiolis: a long nose under a big dark windscreen; four cars, 72 m
WR, HR = 2.85, 3.72
PR = [
    (1.26, 0.42),
    (1.38, 0.7, 0.1),
    (1.425, 1.2, 0.4),
    (1.425, 2.4, 0.6),
    (1.24, 3.28, 0.4),
    (0.82, 3.64, 0.3),
    (0, HR),
]


def regio_side(c, k, panes, doors, x1=None):
    s = c.side
    H = c.height
    x1 = x1 or c.length + 1
    s.fill(k['wall'])
    s.band(0, 0.86, FOOT)
    s.band(3.04, 3.36, k['edge'])
    s.band(3.36, H, '#676d72')
    c.roof.fill('#70767b')
    if k['band'] != k['wall']:
        s.rect(-1, 1.36, x1, 2.70, k['band'])
    for a, b in panes:
        s.windows(a, b, 1.50, 2.52, wide=1.4, gap=0.22, r=0.1, frame=0.02)
    for x in doors:
        c.door(x, 0.62, 2.78, wide=1.4, colour=k['door'], pane=(0.7, 0.2), side=0.14)


def regiolis(v, k):
    c = v.car('end', 20.4, WR, HR, 0.42)
    L = c.length
    s = c.side
    regio_side(c, k, [(0.8, 4.2), (6.4, 11.0), (13.0, 13.9)], (5.3, 12.0), 14.3)
    s.rect(14.3, 0.86, L + 1, 3.04, k['wall'])
    # The region's shape on the cheek, before and behind the cab's door.
    if k is EST:
        s.poly([(12.8, 1.5), (15.5, 1.9), (L - 1.0, 1.5), (L - 2.4, 2.5, 0.3), (12.8, 2.95)], k['mark'])
    elif k is BFC:
        [
            s.poly([(q, 1.2), (q + 0.4, 1.2), (q + 1.0, 2.1), (q + 0.4, 2.9), (q, 2.9), (q + 0.55, 2.1)], k['mark'])
            for q in (11.0, 14.6)
        ]
    if k is EST:
        for x in (12.0,):
            c.side.door(x, 0.62, 2.78, wide=1.4, colour=k['door'], pane=(0.7, 0.2), side=0.14)
    s.rect(15.2, 0.9, 15.95, 2.86, '#c3c8cb', r=0.06)
    s.rect(15.38, 1.7, 15.77, 2.66, '#1d2328', r=0.06, glass=1)
    s.poly(
        [
            (14.3, 3.04),
            (L - 3.7, 3.04, 0.6),
            (L - 1.8, 2.45),
            (L + 1, 2.45),
            (L + 1, HR + 1),
            (14.3, HR + 1),
            (14.3, 3.36),
        ],
        k['edge'],
    )
    s.rect(-1, 3.36, 15.6, HR, '#676d72')
    hull(
        c,
        PR,
        nose=nose(
            [
                (0, 1.38, 0.66, 0.70),
                (0.10, 1.68, 0.52, 0.82),
                (0.55, 2.00, 0.45, 0.91),
                (1.5, 2.52, 0.42, 0.97),
                (2.7, 3.20, 0.42, 1),
                (3.7, 3.54, 0.42, 1),
                (5.0, HR, 0.42, 1),
            ],
            rings=6,
        ),
    )
    face(
        c,
        k['cheek'],
        [(0.78, '#c9cdd0' if k is not AURA else k['wall'])],
        (0.62, 1.08, 0.86, 2.00, 3.66),
        (2.18, 3.30),
        black='#454b51',
        frame=(k['edge'], 0.09),
        share=0.88,
    )
    for y in (-1, 1):
        wrap(
            c,
            [(y * 0.74, 1.70, 0.05), (y * 1.18, 1.72, 0.05), (y * 1.24, 1.98, 0.05), (y * 0.98, 2.04, 0.05)],
            '#2a2f33',
        )
    lamps(c, [(1.03, 1.86)], 0.085, 0.07)
    c.coupler(1.0)
    c.bogie(-0.18, 2.4, 0.76)
    c.bogie(L - 4.9, 2.4)
    c.under(1.8, 13.0, z=0.27)
    c.gear(1.2, 6.0, 1.9, 0.42, colour=GEAR)
    c.gear(7.4, 12.6, 1.9, 0.38, colour='#676d72')
    c.gear(13.6, 15.4, 1.7, 0.30, colour=GEAR)
    for name, pan in (('mid', 0), ('pan', 1)):
        c = v.car(name, 15.1, WR, HR, 0.42)
        regio_side(c, k, [(0.8, 4.0), (6.2, 8.9), (11.1, 14.3)], (5.1, 10.0))
        c.body(PR, n=3)
        c.bogie(-0.18, 2.4, 0.76)
        c.under(1.8, 13.3, z=0.27)
        c.gear(8.0, 13.4, 1.9, 0.40, colour=GEAR)
        if k is AURA:
            c.side.rect(6.2, 2.62, 8.9, 3.0, k['mark'])
        if pan:
            c.pantograph(4.0, z=HR + 0.12)
        else:
            c.gear(1.6, 6.4, 1.9, 0.36, colour='#676d72')


@vehicle('sncf-regiolis-est', px=42)
def regiolis_est(v):
    regiolis(v, EST)


@vehicle('sncf-regiolis-bfc', px=42)
def regiolis_bfc(v):
    regiolis(v, BFC)


@vehicle('sncf-regiolis-aura', px=42)
def regiolis_aura(v):
    regiolis(v, AURA)


# -- AGC (B 81500, Z 27500 ...): a rounder nose, four white lamps' field low; four cars, 73 m
WA, HA = 2.95, 3.80
PA = [
    (1.28, 0.42),
    (1.42, 0.7, 0.1),
    (1.475, 1.2, 0.4),
    (1.46, 2.4, 0.6),
    (1.26, 3.32, 0.4),
    (0.84, 3.70, 0.3),
    (0, HA),
]


def agc(v, wall, band, door, edge, shell, stripe=None):
    def side(c, panes, doors):
        s = c.side
        s.fill(wall)
        s.band(0, 0.96, '#8d9397')
        s.band(3.10, 3.40, edge)
        s.band(3.40, HA, '#7b8186')
        c.roof.fill('#7f858a')
        if band != wall:
            [s.rect(a - 0.2, 1.42, b + 0.2, 2.72, band) for a, b in panes]
        if stripe:
            s.band(2.86, 2.96, stripe)
        for a, b in panes:
            s.windows(a, b, 1.62, 2.56, wide=1.5, gap=0.12, r=0.08, frame=0.02)
        for x in doors:
            c.door(x, 0.66, 2.86, wide=1.4, colour=door, pane=(0.75, 0.2), side=0.14)

    c = v.car('end', 20.8, WA, HA, 0.42)
    L = c.length
    s = c.side
    side(c, [(0.8, 6.0), (9.6, 15.2)], (7.8,))
    s.rect(16.0, 0.96, L + 1, HA + 1, wall)
    s.poly(
        [
            (16.4, 1.55, 0.3),
            (L - 2.4, 1.50, 0.5),
            (L - 0.25, 1.95),
            (L + 1, 1.95),
            (L + 1, HA + 1),
            (17.0, HA + 1),
            (16.4, 3.0),
        ],
        shell,
    )
    s.rect(16.8, 1.95, 17.5, 2.90, '#1d2328', r=0.06, glass=1)
    hull(
        c,
        PA,
        nose=nose(
            [
                (0, 1.42, 0.62, 0.74),
                (0.10, 1.75, 0.50, 0.84),
                (0.50, 2.10, 0.45, 0.92),
                (1.4, 2.82, 0.42, 0.98),
                (2.3, 3.36, 0.42, 1),
                (3.3, 3.66, 0.42, 1),
                (4.6, HA, 0.42, 1),
            ],
            rings=6,
        ),
    )
    face(
        c, wall, [(0.80, '#a4a9ad')], (0.80, 0.98, 0.76, 1.96, 3.62), (2.16, 3.20), black='#5b6268', frame=(shell, 0.16)
    )
    wrap(c, both([(0, 1.64), (1.24, 1.68, 0.05), (1.22, 1.94, 0.05), (0, 1.90)]), '#f1f3f3')
    lamps(c, [(0.62, 1.78), (1.02, 1.80)], 0.085, 0.07)
    c.coupler(1.0)
    c.bogie(-0.18, 2.6, 0.84)
    c.bogie(L - 5.0, 2.6, 0.84)
    c.under(2.0, 13.2, z=0.28)
    [c.gear(a, a + 4.6, 1.9, 0.26, colour='#6a7075') for a in (1.4, 7.0, 12.0)]
    c = v.car('mid', 15.2, WA, HA, 0.42)
    side(c, [(0.8, 6.2), (9.0, 14.4)], (7.6,))
    c.body(PA, n=3)
    c.bogie(-0.18, 2.6, 0.84)
    c.under(2.0, 13.2, z=0.28)
    c.gear(7.4, 13.4, 1.9, 0.26, colour='#6a7075')
    c.pantograph(4.0, z=HA + 0.12)


@vehicle('sncf-agc-est', px=42)
def agc_est(v):
    agc(v, '#cfd3d6', '#5e656b', '#2a62ae', '#2a62ae', '#2a62ae')


@vehicle('sncf-agc-bfc', px=42)
def agc_bfc(v):
    agc(v, '#cfd3d6', '#5e656b', '#c3c8cb', '#3a57a5', '#f2cf45', stripe='#3a57a5')


@vehicle('sncf-agc-aura', px=42)
def agc_aura(v):
    agc(v, '#2ba6de', '#2ba6de', '#eef2f4', '#2ba6de', '#2ba6de')


# -- Regio 2N: short single-deck cars with the doors between long double-deck ones; seven cars here, 94 m
@vehicle('sncf-regio2n', px=40)
def regio2n(v):
    W, H, HS, BLUE, LIGHT = 2.99, 4.32, 4.05, '#2ba6de', '#dfe3e5'
    P = lambda h: [
        (1.30, 0.36),
        (1.44, 0.7, 0.1),
        (1.495, 1.2, 0.4),
        (1.48, h - 1.7, 0.6),
        (1.24, h - 0.5, 0.4),
        (0.78, h - 0.1, 0.3),
        (0, h),
    ]

    def base(c):
        s = c.side
        s.fill(BLUE)
        s.band(0, 0.70, '#74797e')
        s.band(c.height - 0.45, c.height, '#8b9196')
        c.roof.fill('#8b9196')

    c = v.car('end', 14.7, W, H, 0.36)
    L = c.length
    base(c)
    s = c.side
    s.poly([(4.0, 0.7), (L - 2.6, 0.7), (L - 4.2, 3.8), (6.2, 3.8)], LIGHT)
    s.rect(0.5, 1.0, 5.0, 1.94, GREY)
    s.windows(0.7, 4.8, 1.08, 1.86, count=3, gap=0.18)
    s.windows(0.7, 5.8, 2.86, 3.58, count=3, gap=0.18)
    c.door(6.9, 0.62, 2.72, wide=1.5, colour=BLUE, pane=(0.7, 0.2))
    s.window(8.6, 1.86, 9.7, 2.66)
    s.rect(10.6, 0.95, 11.3, 2.95, shade(BLUE, 0.85), r=0.06)
    s.rect(10.76, 1.9, 11.14, 2.75, '#1d2328', r=0.05, glass=1)
    s.poly([(L - 2.7, 2.6), (L - 1.4, 3.0), (L - 2.0, 3.9), (L - 3.4, 3.9)], LIGHT)
    hull(
        c,
        P(H),
        nose=nose(
            [
                (0, 1.45, 0.58, 0.76),
                (0.10, 1.85, 0.46, 0.86),
                (0.50, 2.45, 0.40, 0.94),
                (1.3, 3.30, 0.36, 0.99),
                (2.1, 3.90, 0.36, 1),
                (3.4, H, 0.36, 1),
            ],
            rings=6,
        ),
    )
    face(c, BLUE, [(0.80, '#8b9196')], (1.00, 1.10, 0.86, 1.96, 4.10), (2.22, 3.28))
    [wrap(c, [(y * 0.70, 1.62), (y * 1.24, 1.92), (y * 1.26, 2.20), (y * 0.84, 1.86)], '#e6e9ea') for y in (-1, 1)]
    lamps(c, [(1.0, 1.88)], 0.08, 0.07)
    c.coupler(1.0)
    c.bogie(-0.18, 2.5)
    c.bogie(L - 4.6, 2.5)
    c.under(1.8, 7.8, z=0.24)
    c.gear(5.8, 10.4, 1.7, 0.14, colour=GEAR)
    c = v.car('deck', 14.5, W, H, 0.36)
    base(c)
    s = c.side
    s.poly([(-1, 0.7), (4, 0.7), (6.5, 3.87), (-1, 3.87)], LIGHT)
    s.rect(0.6, 1.0, L - 0.8, 1.94, GREY)
    s.windows(0.8, 13.7, 1.08, 1.86, wide=1.5, gap=0.2)
    s.windows(0.6, 13.9, 2.86, 3.58, wide=1.5, gap=0.2)
    c.body(P(H), n=3)
    c.bogie(-0.18, 2.5)
    c.under(1.8, 12.7, z=0.24)
    c = v.car('door', 9.7, W, HS, 0.36)
    base(c)
    s = c.side
    s.rect(0, 0.7, 9.7, 3.6, LIGHT)
    s.windows(0.6, 2.2, 1.66, 2.62, count=1)
    s.windows(7.5, 9.1, 1.66, 2.62, count=1)
    [c.door(x, 0.62, 2.72, wide=1.5, colour=BLUE, pane=(0.7, 0.2)) for x in (3.6, 6.1)]
    c.body(P(HS), n=3)
    c.bogie(-0.18, 2.5)
    c.under(1.8, 7.9, z=0.24)
    c.gear(1.0, 3.0, 1.9, 0.30, colour=GEAR)
    c.gear(6.4, 9.0, 1.9, 0.30, colour=GEAR)
    c.pantograph(4.8, z=HS + 0.12)


@vehicle('sncf-x73500', px=40)
def x73500(v):
    """The single diesel car of the country lines, also to La Chaux-de-Fonds: grey sides, blue ends."""
    H, W = 3.60, 2.90
    c = v.car('car', 28.3, W, H, 0.38)
    L = c.length
    s = c.side
    BLUE = '#2d57a6'
    s.fill('#ccd0d3')
    s.band(0, 0.90, '#7b8186')
    s.band(2.96, 3.22, BLUE)
    s.band(3.22, H, '#8b9196')
    c.roof.fill('#8b9196')
    P = [
        (1.26, 0.38),
        (1.40, 0.7, 0.1),
        (1.45, 1.2, 0.4),
        (1.45, 2.4, 0.6),
        (1.26, 3.18, 0.4),
        (0.85, 3.50, 0.3),
        (0, H),
    ]
    s.rect(3.6, 1.42, L - 3.6, 2.66, '#4d545a')
    s.windows(4.0, 9.6, 1.54, 2.54, wide=1.6, gap=0.14)
    s.windows(12.2, L - 12.2, 1.54, 2.54, wide=1.6, gap=0.14)
    s.windows(L - 9.6, L - 4.0, 1.54, 2.54, wide=1.6, gap=0.14)
    [c.door(x, 0.62, 2.80, wide=1.4, colour='#3b9a8f', pane=(0.7, 0.2)) for x in (10.9, L - 10.9)]
    for m, d in ((lambda x: L - x, 1), (lambda x: x, -1)):
        s.poly([(m(-1), 0.9), (m(0.9), 0.9), (m(2.9), 2.4, 1.0), (m(3.2), H + 1), (m(-1), H + 1)], BLUE)
        s.poly([(m(2.5), 1.86), (m(1.75), 1.86), (m(1.95), 2.72), (m(2.5), 2.72)], '#1d2328', glass=1)
    N = nose(
        [
            (0, 1.45, 0.60, 0.72),
            (0.10, 1.80, 0.48, 0.83),
            (0.45, 2.45, 0.40, 0.92),
            (1.1, 3.05, 0.38, 0.98),
            (1.9, 3.42, 0.38, 1),
            (3.0, H, 0.38, 1),
        ],
        rings=4,
    )
    hull(c, P, nose=N, tail=N, front_from=0.36)
    for q in (True, False):
        f = c.front if q else c.rear
        f.fill(BLUE)
        f.band(0, 0.90, '#7b8186')
        wrap(
            c, both([(0, 1.62), (0.90, 1.66, 0.12), (1.04, 2.3, 0.3), (0.86, 3.14, 0.2), (0, 3.36)]), '#2a3036', front=q
        )
        screen(c, both([(0, 1.86), (0.82, 1.88, 0.1), (0.80, 2.90, 0.12), (0, 2.96)]), front=q)
        lamps(c, [(0.78, 1.42), (1.02, 1.46)], 0.08, front=q)
        c.coupler(0.9, front=q)
    c.bogie(4.6, 2.2, 0.84)
    c.bogie(L - 4.6, 2.2, 0.84)
    c.under(6.4, L - 6.4, z=0.28)
    c.gear(6.0, 9.0, 1.7, 0.24, colour=GEAR)
    c.gear(L - 9.0, L - 6.0, 1.7, 0.24, colour=GEAR)


# -- BB 26000 "Sybic" and Corail coaches
WB, HB = 2.94, 3.85


def sybic(v, wall, rim):
    c = v.car('loco', 17.0, WB, HB, 0.62, join=False)
    L = c.length
    s = c.side
    s.fill(wall)
    s.band(0, 0.98, '#5b6166')
    c.roof.fill('#83898d')
    s.band(3.48, HB, '#83898d')
    P = [(1.40, 0.62), (1.47, 0.9, 0.05), (1.47, 2.9, 0.1), (1.30, 3.50, 0.1), (0.95, 3.82, 0.1), (0, HB)]
    for m in (lambda x: L - x, lambda x: x):
        s.poly([(m(-1), 0.98), (m(0.75), 0.98), (m(0.55), 1.9), (m(1.35), 3.6), (m(-1), 3.9)], rim)
        s.poly([(m(1.75), 2.08), (m(2.5), 2.08), (m(2.5), 2.92), (m(1.95), 2.92)], '#1d2328', glass=1)
        s.rect(m(3.0), 1.1, m(3.7), 2.98, shade(wall, 0.72), width=0.03)
    [s.rect(5.2 + i * 1.7, 2.05, 6.75 + i * 1.7, 2.95, shade(wall, 0.72)) for i in range(4)]
    # Flat planes: the front leans forward below and back above the lamps.
    N = nose(
        [
            (0, 1.95, 0.70, 0.93),
            (0.06, 2.10, 0.62, 0.95),
            (0.85, 3.45, 0.62, 0.99),
            (1.25, 3.72, 0.62, 1),
            (1.9, HB, 0.62, 1),
        ],
        rings=4,
        straight=True,
    )
    hull(c, P, nose=N, tail=N, front_from=0.40)
    for q in (True, False):
        f = c.front if q else c.rear
        f.fill(wall)
        f.band(0, 1.02, '#4a4f54')
        wrap(c, both([(0, 2.14), (1.30, 2.14), (1.18, 3.42), (0, 3.44)]), '#2d3338', front=q)
        [screen(c, [(y * 0.08, 2.24), (y * 1.18, 2.24), (y * 1.08, 3.32), (y * 0.08, 3.32)], front=q) for y in (-1, 1)]
        f.band(1.20, 1.66, '#565d63')
        lamps(c, [(0.66, 1.42), (0.92, 1.42)], 0.095, front=q)
        c.buffers(1.06, front=q, out=0.4)
    for x in (3.9, L - 3.9):
        c.bogie(x, 2.8, 1.15, frame='#4a4e52')
    c.under(6.2, L - 6.2, z=0.4)
    loco_gear(c, 4.6, L - 4.6, 1.7, 0.28, (3.3, L - 3.3))


PV = [(1.36, 0.66), (1.412, 0.85, 0.05), (1.412, 2.6, 0.5), (1.26, 3.40, 0.4), (0.90, 3.86, 0.4), (0, 4.05)]


def corail_side(c, wall, line, marks, doors, x1=23.4):
    s = c.side
    s.fill(wall)
    s.band(0, 0.86, '#5b6166')
    s.band(3.35, 4.05, '#8b9094')
    corail(c, None)
    for a, b, q in marks:
        s.rect(a, 1.22, b, 1.96, q)
    if line:
        s.band(1.02, 1.18, line)
    s.windows(2.9, x1, 2.02, 2.86, wide=1.30, gap=0.52, r=0.12)
    for x in doors:
        c.door(x, 0.92, 3.0, wide=0.9, colour=shade(wall, 0.9), leaves=1, pane=(1.0, 0.3), side=0.2)


@vehicle('sncf-ter200', px=38)
def ter200(v):
    """Grand Est's fast trains between Strasbourg and Basel: a grey engine, grey coaches with blue and green fields, the driving car's blue nose."""
    sybic(v, '#c9cdd0', '#3d444b')
    wall, BLUE, GREEN = '#c6cacc', '#2a62ae', '#a9c23a'
    c = v.car('coach', 25.8, 2.825, 4.05, 0.66)
    corail_side(c, wall, None, [(4.0, 7.8, GREEN), (9.5, 11.4, '#1e88c4')], (1.35, 24.45))
    c.body(PV, n=3)
    c.bogie(3.6)
    c.bogie(22.2)
    c.under(6.0, 12.0, z=0.4, wide=2.3)
    c.under(14.0, 19.5, z=0.4, wide=2.3)
    c = v.car('drive', 25.8, 2.825, 4.05, 0.50)
    L = c.length
    s = c.side
    corail_side(c, wall, BLUE, [], (1.35, 19.6), 18.3)
    s.rect(L - 5.0, 0.9, L + 1, 1.25, wall)
    [
        s.poly([(20.3 + i * 0.36, 1.25), (20.55 + i * 0.36, 1.25), (20.75 + i * 0.40, 3.3), (20.4 + i * 0.40, 3.3)], q)
        for i, q in enumerate(('#f0c92f', '#e98b2c', '#8fb53a', '#f0c92f'))
    ]
    s.poly([(L - 3.6, HB + 1), (L - 3.0, 3.2, 0.6), (L - 1.0, 1.7, 0.5), (L + 1, 1.5), (L + 1, HB + 1)], BLUE)
    s.rect(22.35, 2.05, 23.0, 2.95, '#1d2328', r=0.06, glass=1)
    hull(
        c,
        [
            (1.30, 0.50),
            (1.40, 0.8, 0.1),
            (1.412, 1.4, 0.3),
            (1.412, 2.6, 0.5),
            (1.26, 3.40, 0.4),
            (0.90, 3.86, 0.4),
            (0, 4.05),
        ],
        nose=nose(
            [
                (0, 1.40, 0.62, 0.78),
                (0.10, 1.72, 0.54, 0.87),
                (0.55, 2.10, 0.50, 0.94),
                (1.5, 3.00, 0.50, 0.99),
                (2.3, 3.60, 0.50, 1),
                (3.5, 4.05, 0.50, 1),
            ],
            rings=6,
        ),
    )
    f = c.front
    f.fill(BLUE)
    f.band(0, 1.0, '#8d9397')
    f.poly([(-1.4, 1.0), (1.4, 1.0), (1.4, 1.75), (0.7, 1.3), (-0.7, 1.3), (-1.4, 1.75)], '#eef0f0')
    wrap(c, both([(0, 2.02), (0.75, 2.10, 0.3), (1.02, 2.5, 0.3), (0.86, 3.5), (0, 3.72)]), '#a4a9ad')
    screen(c, both([(0, 2.30), (0.86, 2.36, 0.1), (0.78, 3.14, 0.12), (0, 3.20)]))
    lamps(c, [(0.86, 1.40), (1.08, 1.44)], 0.085)
    c.buffers(1.02, out=0.42)
    c.bogie(3.6)
    c.bogie(L - 4.6)
    c.under(6.0, 17.5, z=0.35, wide=2.3)


@vehicle('sncf-corail', px=38)
def intercites(v):
    """Intercités and the longer TER of Bourgogne and the Rhône: Corail coaches in light grey with the blue line."""
    sybic(v, '#d5d8da', '#33519c')
    c = v.car('coach', 25.8, 2.825, 4.05, 0.66)
    corail_side(c, '#d0d4d6', '#33449a', [], (1.35, 24.45))
    c.body(PV, n=3)
    c.bogie(3.6)
    c.bogie(22.2)
    c.under(6.0, 12.0, z=0.4, wide=2.3)
    c.under(14.0, 19.5, z=0.4, wide=2.3)
