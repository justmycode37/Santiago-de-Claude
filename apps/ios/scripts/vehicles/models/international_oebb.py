"""ÖBB: Railjet, Nightjet of the new generation and with older coaches, the Taurus before them, and the Cityjet of Vorarlberg."""

from kit import vehicle
from kit.paint import shade
from .international import wrap, screen, both, nose, lamps, hull, loco_gear, corail

RED, BRIGHT, DARK, SKIRT = '#bb182c', '#e0202c', '#3d4246', '#d3d6d8'
FACE = [
    (0, 1.95, 0.62, 0.84),
    (0.10, 2.25, 0.56, 0.92),
    (0.55, 3.08, 0.50, 0.97),
    (0.95, 3.50, 0.50, 1),
    (1.6, 3.80, 0.50, 1),
    (2.8, 3.95, 0.50, 1),
]
WT, HT = 3.0, 3.95
PT = [(1.30, 0.50), (1.46, 0.72, 0.1), (1.50, 1.2, 0.3), (1.48, 2.3, 0.6), (1.30, 3.2, 0.6), (0.90, 3.80, 0.5), (0, HT)]


def taurus_face(c, front, body, low, top):
    """The black mask of windscreen and brow, lamps low at the corners, dark apron and buffers."""
    f = c.front if front else c.rear
    f.fill(body)
    f.band(0, 1.22, low)
    wrap(
        c,
        both([(0, 2.24), (1.10, 2.24, 0.1), (1.22, 2.9, 0.3), (1.02, 3.40, 0.3), (0.72, 3.76), (0, 3.80)]),
        top,
        front=front,
    )
    screen(c, both([(0, 2.32), (1.02, 2.32, 0.1), (1.06, 2.9, 0.2), (0.92, 3.28, 0.15), (0, 3.36)]), front=front)
    for y in (-1, 1):
        f.poly(
            [(y * 0.98, 1.34, 0.04), (y * 1.32, 1.34, 0.06), (y * 1.32, 2.0, 0.05), (y * 1.08, 2.0, 0.05)], '#2a3036'
        )
    lamps(c, [(1.16, 1.50), (1.18, 1.78)], 0.09, front=front)
    lamps(c, [(0, 3.56)], 0.08, front=front)
    c.buffers(1.06, front=front, out=0.42)


def taurus(v, name, railjet):
    c = v.car(name, 18.4, WT, HT, 0.50, join=False)
    L = c.length
    s = c.side
    body = RED if railjet else '#d0142c'
    s.fill(body)
    c.roof.fill('#6b7075' if not railjet else '#7d2029')
    if railjet:
        for flip in (0, 1):
            m = (lambda x: L - x) if flip else (lambda x: x)
            s.poly(
                [(m(4.2), 1.05), (m(5.2), 1.72, 1.2), (m(8.6), 2.02, 3), (m(9.3), 2.02), (m(9.3), 0), (m(3.8), 0)],
                BRIGHT,
            )
            s.poly(
                [(m(4.9), 1.05), (m(6.0), 1.50, 1.2), (m(8.8), 1.72, 3), (m(9.3), 1.72), (m(9.3), 0), (m(4.4), 0)], DARK
            )
        s.rect(6.2, 0.50, L - 6.2, 0.98, SKIRT)
    else:
        s.band(0, 1.02, '#4a4f54')
        s.band(1.02, 1.07, '#c9ccce')
    if railjet:
        s.rect(-1, 0, 5.6, 0.92, DARK)
        s.rect(L - 5.6, 0, L + 1, 0.92, DARK)
    for x, d in ((2.15, 1), (L - 2.15, -1)):
        s.poly(
            [
                (x - d * 0.75, 2.22, 0.05),
                (x + d * 0.4, 2.22, 0.08),
                (x + d * 0.4, 3.02, 0.08),
                (x - d * 0.35, 3.05, 0.12),
            ],
            '#1d2328',
            glass=1,
        )
        s.poly(
            [
                (x + d * 0.55, 2.30, 0.05),
                (x + d * 1.5, 2.62, 0.05),
                (x + d * 1.3, 2.95, 0.05),
                (x + d * 0.55, 2.98, 0.05),
            ],
            '#23282d',
        )
    for x in (6.4, L - 6.4):
        s.rect(x - 0.33, 1.1, x + 0.33, 3.0, shade(body, 0.6), width=0.03)
    [s.rect(7.9 + i * 0.95, 3.16, 8.7 + i * 0.95, 3.56, '#4b2126' if railjet else '#5a2226', r=0.04) for i in range(3)]
    hull(c, PT, nose=nose(FACE, rings=5), tail=nose(FACE, rings=5), n=2, front_from=0.40, roof_from=0.78)
    for q in (True, False):
        taurus_face(c, q, body, '#4a4f54', '#22262a')
    for x in (4.25, L - 4.25):
        c.bogie(x, 3.0, 1.15, frame='#4a4e52')
    c.under(6.7, L - 6.7, z=0.35)
    loco_gear(c, 5.2, L - 5.2, 1.7, 0.30, (3.9, L - 3.9))
    return c


# -- the coaches of Siemens: 26.5 m, and their driving cars
WC, HV = 2.825, 4.05
PV = [
    (1.26, 0.42),
    (1.38, 0.66, 0.15),
    (1.412, 1.2, 0.4),
    (1.412, 2.4, 0.6),
    (1.24, 3.42, 0.5),
    (0.90, 3.90, 0.4),
    (0.48, 4.02, 0.3),
    (0, HV),
]


def viaggio(v, name, night, cab=False, windows=None, doors=(1.35, 24.75)):
    c = v.car(name, 26.1, WC, HV, 0.42)
    L = c.length
    s = c.side
    body, stripe, low, roof = ('#24366b', '#d9303a', '#24366b', '#c6cacd') if night else (RED, BRIGHT, DARK, '#565b60')
    s.fill(body)
    s.band(0, 0.42 + 0.54, low)
    end = L if not cab else L - 5.4
    if night:
        s.rect(-1, 1.74, end + 1, 1.86, stripe)
        s.rect(-1, 1.60, end + 1, 1.74, '#6b7078')
        s.rect(1.9, 1.98, end - 1.9, 2.92, '#1b2747', r=0.05)
        s.fade(3.5, HV, '#7d879e', roof)
    else:
        s.rect(-1, 0, end + 1, 1.60, low)
        s.rect(-1, 1.60, L + 1 if not cab else L - 5.3, 1.86, stripe)
        s.rect(1.9, 1.90, end - 1.9, 2.96, '#34393d', r=0.05)
        s.fade(3.45, HV, shade(body, 0.8), roof)
    s.rect(4.9, 0.42, L - 6.2, 0.92, SKIRT, r=0.05)
    c.roof.fill(roof)
    [
        c.roof.rect(1, y - 0.03, (L - 5 if cab else L - 1), y + 0.03, shade(roof, 0.88))
        for y in (-0.75, -0.45, 0.45, 0.75)
    ]
    if cab:  # the band falls behind the cab's door
        s.poly([(L - 5.5, 1.86), (L - 4.9, 1.80, 0.5), (L - 3.6, 1.20, 0.8), (L - 2.8, 0.42), (L - 5.5, 0.42)], stripe)
        s.poly(
            [(L - 5.5, 1.60), (L - 5.1, 1.52, 0.4), (L - 4.2, 0.95, 0.6), (L - 3.8, 0.42), (L - 5.5, 0.42)],
            '#6b7078' if night else low,
        )
    k = windows or [(2.3, end - 2.3, 1.5)]
    for a, b, w in k:
        s.windows(a, b, 2.06, 2.84, wide=w, gap=0.12 if not night or w > 1.2 else 0.5, r=0.07, frame=0.015)
    for x in (doors[0], L - 6.6) if cab else doors:
        c.door(
            x, 0.62, 2.98, wide=0.92, colour='#d5d8da' if night else '#2f3337', leaves=1, pane=(1.25, 0.3), side=0.22
        )
    if cab:
        s.poly(
            [(L - 2.35, 2.12, 0.06), (L - 1.45, 2.12, 0.08), (L - 1.6, 3.0, 0.08), (L - 2.35, 3.05, 0.1)],
            '#1d2328',
            glass=1,
        )
        s.rect(L - 3.2, 0, L + 1, 0.95, '#3b4045')
        hull(
            c,
            PV,
            nose=nose(
                [
                    (0, 1.95, 0.55, 0.90),
                    (0.10, 2.25, 0.48, 0.95),
                    (0.62, 3.16, 0.42, 0.98),
                    (1.0, 3.56, 0.42, 1),
                    (1.6, 3.86, 0.42, 1),
                    (2.8, HV, 0.42, 1),
                ],
                rings=6,
            ),
            n=2,
            front_from=0.40,
            roof_from=0.78,
        )
        night_face(c) if night else taurus_face(c, True, RED, '#3b4045', '#22262a')
        c.bogie(L - 4.2)
    else:
        c.body(PV, n=3)
        c.bogie(L - 3.5)
    c.bogie(3.5)
    c.under(5.6, L - 6.6, z=0.3)
    c.gear(2.2, 5.2, 1.7, 0.1, z=HV - 0.05, colour=shade(roof, 0.9), bevel=0.05)
    c.gear(17.4, 20.4, 1.7, 0.1, z=HV - 0.05, colour=shade(roof, 0.9), bevel=0.05)
    return c


def night_face(c):
    """Like the Vectron's: a tall windscreen, black slats below it, round lamps at the corners."""
    f = c.front
    f.fill('#24366b')
    f.band(0, 1.12, '#33383d')
    wrap(c, both([(0, 3.32), (1.0, 3.28, 0.1), (0.70, 3.90), (0, 3.96)]), '#aeb4ba')
    screen(c, both([(0, 2.24), (1.10, 2.24, 0.1), (1.0, 3.28, 0.12), (0, 3.34)]))
    f.poly([(-0.98, 1.92, 0.05), (0.98, 1.92, 0.05), (0.86, 1.22, 0.1), (-0.86, 1.22, 0.1)], '#1f2429')
    [f.rect(-0.85, z, 0.85, z + 0.03, '#3c4248') for z in (1.36, 1.52, 1.68, 1.8)]
    f.rect(-1.32, 1.28, -1.02, 1.86, '#22272c', r=0.05)
    f.rect(1.02, 1.28, 1.32, 1.86, '#22272c', r=0.05)
    lamps(c, [(1.17, 1.44), (1.17, 1.70)], 0.09)
    lamps(c, [(0, 3.52)], 0.07)
    c.buffers(1.06, out=0.42)


@vehicle('oebb-railjet', px=38)
def railjet(v):
    taurus(v, 'loco', True)
    viaggio(v, 'coach', False)
    viaggio(v, 'drive', False, cab=True)


@vehicle('oebb-nightjet', px=38)
def nightjet(v):
    """Two seat cars, three with mini cabins, two sleepers: here the seat car (it also has the cab) and one with small panes."""
    viaggio(v, 'drive', True, cab=True)
    viaggio(v, 'sleeper', True, windows=[(2.7, 23.4, 0.95)])


@vehicle('oebb-taurus', px=40)
def plain_taurus(v):
    taurus(v, 'loco', False)


@vehicle('oebb-nightcoach', px=38)
def nightcoach(v):
    """The older sleeping and couchette cars: straight walls, single windows, the same blue."""
    c = v.car('coach', 26.0, 2.825, 4.05, 0.70)
    s = c.side
    s.fill('#24366b')
    s.band(1.70, 1.82, '#d9303a')
    s.fade(3.45, 4.05, '#24366b', '#b9bec2')
    corail(c, None, '#b9bec2', ribs=False)
    s.windows(3.0, 23.0, 2.0, 2.92, count=10, gap=0.95, r=0.1, rim='#c9cdd0')
    for x in (1.2, 24.8):
        c.door(x, 0.85, 3.0, wide=0.85, colour='#c5c9cc', leaves=1, pane=(1.0, 0.3), side=0.2)
    c.body(
        [
            (1.36, 0.70),
            (1.412, 0.85, 0.05),
            (1.412, 2.7, 0.5),
            (1.30, 3.42, 0.4),
            (0.95, 3.88, 0.4),
            (0.5, 4.02, 0.3),
            (0, 4.05),
        ],
        n=3,
    )
    c.bogie(3.45)
    c.bogie(22.55)
    c.under(6, 12, z=0.4, wide=2.3)
    c.under(14, 19, z=0.4, wide=2.3)


# -- Cityjet of Vorarlberg (4748): four cars, 100 m, two doors each
WD, HD = 2.82, 3.75
PD = [(1.30, 0.40), (1.38, 0.7, 0.1), (1.41, 1.2, 0.4), (1.41, 2.6, 0.6), (1.24, 3.34, 0.4), (0.85, 3.66, 0.3), (0, HD)]
CR, CW, CG = '#e63225', '#eef0f0', '#3f4448'


def cityjet_side(c, panes, doors):
    s = c.side
    s.fill(CW)
    s.band(0, 1.92, CR)
    s.band(0, 0.72, CG)
    s.fade(3.2, HD, CW, '#9ba0a4')
    c.roof.fill('#8b9094')
    for a, b in panes:
        s.glazing(a, b, 1.42, 2.72, posts=[a + 2.0 * i for i in range(1, int((b - a) / 2.0))], r=0.08)
    for x in doors:
        c.door(x, 0.62, 2.86, wide=1.35, colour='#b9bec1', pane=(0.55, 0.2), side=0.1)


@vehicle('oebb-cityjet', px=38)
def cityjet(v):
    c = v.car('end', 25.3, WD, HD, 0.40)
    L = c.length
    cityjet_side(c, [(0.8, 5.2), (7.0, 14.6), (16.4, 18.4)], (6.1, 15.5))
    s = c.side
    s.rect(19.3, 1.5, 20.6, 2.72, '#1d2328', r=0.08, glass=1)
    s.poly(
        [
            (L - 3.0, 1.95, 0.08),
            (L - 1.9, 1.95, 0.1),
            (L - 1.75, 2.35, 0.1),
            (L - 2.1, 2.92, 0.2),
            (L - 3.0, 2.92, 0.1),
        ],
        '#1d2328',
        glass=1,
    )
    f = c.front
    f.fill(CW)
    f.band(0, 1.72, CR)
    f.band(0, 0.80, CG)
    hull(
        c,
        PD,
        nose=nose(
            [
                (0, 1.55, 0.48, 0.74),
                (0.10, 1.85, 0.42, 0.84),
                (0.55, 2.45, 0.40, 0.94),
                (1.25, 3.16, 0.40, 0.99),
                (1.9, 3.58, 0.40, 1),
                (3.0, HD, 0.40, 1),
            ],
            rings=6,
        ),
        n=2,
        front_from=0.36,
        roof_from=0.78,
    )
    wrap(c, both([(0, 1.92), (0.88, 1.92, 0.1), (0.96, 2.8, 0.3), (0.86, 3.44), (0, 3.62)]), CR)
    wrap(c, both([(0, 1.99), (0.80, 1.99, 0.08), (0.87, 2.8, 0.3), (0.78, 3.42), (0, 3.60)]), '#22272b')
    screen(c, both([(0, 2.06), (0.74, 2.06, 0.08), (0.78, 2.78, 0.1), (0, 2.80)]))
    wrap(c, [(-0.6, 2.90), (0.6, 2.90), (0.6, 3.12), (-0.6, 3.12)], '#f2a63a')
    f.poly([(-0.36, 1.28), (0.36, 1.28), (0.44, 0.62), (-0.44, 0.62)], '#1b1e21')
    [f.rect(y - 0.24, 0.62, y + 0.24, 1.12, '#24282b', r=0.03) for y in (-0.80, 0.80)]
    lamps(c, [(0.62, 1.50), (0.86, 1.52)], 0.09)
    lamps(c, [(0, 3.36)], 0.08)
    c.coupler(0.95)
    c.bogie(3.3, frame='#43474a')
    c.bogie(L - 4.6)
    c.under(5.4, 18.4, z=0.28)
    c.gear(1.6, 6.0, 1.9, 0.42, z=HD - 0.1, colour='#4c5156')
    c.gear(9.0, 14.0, 1.9, 0.42, z=HD - 0.1, colour='#595f64')
    c.gear(18.0, 21.2, 1.7, 0.32, z=HD - 0.1, colour='#4c5156')
    for name, pan in (('mid', 0), ('pan', 1)):
        c = v.car(name, 24.2, WD, HD, 0.40)
        cityjet_side(c, [(0.7, 5.0), (6.8, 17.4), (19.2, 23.5)], (5.9, 18.3))
        c.body(PD, n=3)
        c.bogie(3.0)
        c.bogie(21.2)
        c.under(5.2, 19.0, z=0.28)
        c.gear(8.5, 13.0, 1.9, 0.42, z=HD - 0.1, colour='#595f64')
        c.gear(15.0, 19.6, 1.9, 0.38, z=HD - 0.1, colour='#4c5156')
        if pan:
            c.pantograph(4.0, z=HD + 0.14)
