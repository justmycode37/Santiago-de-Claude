"""Regional trains across the Rhine and the Lake of Constance: DB Regio in the state's white, yellow and black (Mireo, Desiro HC, BR 612, Regio-Shuttle), SBB GmbH's FLIRT, and the Württembergische Eisenbahn."""

from kit import vehicle
from kit.paint import shade
from .international import wrap, both, nose, lamps, hull, face, cabwindow

WHITE, YELLOW, GREY, BLACK, ROOF = '#f0f1f0', '#fbcb0a', '#4a5056', '#24272a', '#7d8387'
GEAR = '#5d6368'


def bwegt(c, panes, doors, z=(1.52, 2.62), foot=0.98, edge=0.24, door=(0.66, 2.80), top=None, posts=1.8):
    """White over a black foot, the windows in a dark grey band, yellow doors and a yellow line at the roof's edge."""
    s = c.side
    H = c.height
    top = top or H - 0.42
    s.fill(WHITE)
    s.band(0, foot, BLACK)
    s.band(top - edge, top, YELLOW)
    s.band(top, H, ROOF)
    c.roof.fill(ROOF)
    for a, b in panes:
        s.rect(a - 0.25, z[0] - 0.16, b + 0.25, z[1] + 0.1, GREY)
        s.windows(a, b, *z, wide=posts, gap=0.12, r=0.06, frame=0.015)
    for x in doors:
        c.door(x, *door, wide=1.35, colour=YELLOW, pane=(0.75, 0.2), side=0.13)


WM, HM = 2.82, 3.85
PM = [(1.28, 0.42), (1.38, 0.7, 0.1), (1.41, 1.2, 0.4), (1.41, 2.5, 0.6), (1.22, 3.42, 0.4), (0.80, 3.76, 0.3), (0, HM)]


@vehicle('db-mireo', px=40)
def mireo(v):
    c = v.car('end', 26.0, WM, HM, 0.42)
    L = c.length
    s = c.side
    bwegt(c, [(1.2, 6.6), (8.6, 13.6), (15.4, 19.4)], (14.5,))
    s.rect(19.8, 0, L + 1, 5, WHITE)
    s.rect(19.8, 0, L + 1, 0.86, BLACK)
    s.rect(18.5, HM - 0.66, 21, HM - 0.42, YELLOW)
    s.rect(18.5, HM - 0.42, 21, HM, ROOF)
    s.rect(21.2, 1.86, 21.9, 2.86, '#1d2328', r=0.06, glass=1)
    s.rect(21.0, 0.95, 21.95, 3.0, '#9a9fa3', r=0.08, width=0.025)
    hull(
        c,
        PM,
        nose=nose(
            [
                (0, 1.28, 0.64, 0.66),
                (0.10, 1.62, 0.52, 0.80),
                (0.45, 1.96, 0.45, 0.91),
                (1.2, 2.42, 0.42, 0.97),
                (2.3, 3.22, 0.42, 1),
                (3.2, 3.70, 0.42, 1),
                (4.6, HM, 0.42, 1),
            ],
            rings=6,
        ),
    )
    # The yellow runs from the roof's edge down round the windscreen.
    wrap(c, both([(0, 1.80), (0.92, 1.92, 0.1), (1.18, 2.30, 0.3), (1.16, 2.9), (0.95, 3.44), (0, 3.84)]), YELLOW)
    s.poly(
        [
            (20.5, HM - 0.66),
            (L - 3.6, 2.92),
            (L - 2.2, 2.30),
            (L - 1.0, 1.98),
            (L - 0.4, 2.1),
            (L - 2.4, 3.2),
            (L - 3.8, 3.7),
            (20.5, HM - 0.42),
        ],
        YELLOW,
    )
    cabwindow(c, 22.0, 23.2, 1.98, 2.80, 0.7)
    c.front.band(0, 0.80, BLACK)
    c.front.poly([(-0.66, 1.62, 0.15), (0.66, 1.62, 0.15), (0.60, 0.5), (-0.60, 0.5)], '#17191b')
    wrap(c, both([(0, 2.02), (0.78, 2.06, 0.1), (1.06, 2.5, 0.4), (0.92, 3.3), (0.6, 3.80), (0, 3.84)]), '#4b5157')
    wrap(c, both([(0, 2.10), (0.70, 2.14, 0.1), (0.90, 2.5, 0.3), (0.74, 3.22, 0.15), (0, 3.30)]), '#1d2328', glass=1)
    for y in (-1, 1):
        wrap(c, [(y * 0.82, 1.74), (y * 1.16, 1.86), (y * 1.22, 1.96), (y * 0.86, 1.86)], '#2a2f33')
    lamps(c, [(0.95, 1.83), (1.09, 1.89)], 0.06, 0.04)
    c.coupler(1.0)
    c.bogie(-0.18)
    c.bogie(L - 5.2)
    c.under(2.0, 18.0, z=0.28)
    c.gear(2.0, 7.0, 1.8, 0.34, colour=GEAR)
    c.gear(9.0, 13.0, 1.8, 0.30, colour=GEAR)
    c.gear(15.0, 19.6, 1.8, 0.34, colour=GEAR)
    c = v.car('mid', 17.0, WM, HM, 0.42)
    bwegt(c, [(0.9, 3.4), (5.4, 11.6), (13.6, 16.1)], (4.4, 12.6))
    c.body(PM, n=3)
    c.bogie(-0.18)
    c.under(2.2, 14.8, z=0.28)
    c.gear(6.2, 9.2, 1.8, 0.32, colour=GEAR)
    c.gear(10.4, 14.8, 1.8, 0.32, colour=GEAR)
    c.pantograph(3.6, z=HM + 0.12)


# -- Desiro HC: single-deck ends, double-deck middles
HE, HX = 4.20, 4.63
PE = [(1.28, 0.42), (1.38, 0.7, 0.1), (1.41, 1.2, 0.4), (1.41, 2.7, 0.6), (1.22, 3.72, 0.4), (0.80, 4.10, 0.3), (0, HE)]
PX = [(1.28, 0.30), (1.38, 0.6, 0.1), (1.41, 1.0, 0.4), (1.41, 3.1, 0.6), (1.16, 4.16, 0.4), (0.74, 4.54, 0.3), (0, HX)]


@vehicle('db-desirohc', px=38)
def desiro_hc(v):
    c = v.car('end', 26.2, WM, HE, 0.42)
    L = c.length
    s = c.side
    bwegt(
        c,
        [(1.0, 4.6), (6.7, 13.0), (16.6, 18.6)],
        (5.7, 15.0),
        z=(1.60, 2.72),
        edge=0.52,
        door=(0.80, 2.95),
        top=HE - 0.18,
    )
    s.rect(20.2, 0, L + 1, 3.3, WHITE)
    s.rect(20.2, 0, L + 1, 0.9, BLACK)
    s.poly(
        [(L - 0.1, 1.70), (L + 1, 1.70), (L + 1, HE + 1), (L - 3.0, HE + 1), (L - 2.4, 3.60, 0.4), (L - 1.0, 2.7, 0.6)],
        YELLOW,
    )
    cabwindow(c, 22.7, 24.4, 1.95, 3.0, 0.4)
    hull(
        c,
        PE,
        nose=nose(
            [
                (0, 1.60, 0.56, 0.80),
                (0.10, 1.95, 0.48, 0.88),
                (0.55, 2.75, 0.42, 0.96),
                (1.1, 3.45, 0.42, 1),
                (1.8, 3.92, 0.42, 1),
                (3.0, HE, 0.42, 1),
            ],
            rings=6,
        ),
    )
    face(
        c,
        WHITE,
        [(0.86, BLACK)],
        (0.98, 1.06, 0.86, 1.86, 4.02),
        (2.0, 3.12),
        frame=(YELLOW, 0.24),
        dest=(3.24, 3.46),
        mouth=True,
    )
    [wrap(c, [(y * 0.72, 1.62), (y * 1.22, 1.72), (y * 1.22, 1.88), (y * 0.72, 1.80)], '#22272b') for y in (-1, 1)]
    lamps(c, [(0.88, 1.72), (1.08, 1.77)], 0.065, 0.05)
    c.coupler(1.0)
    c.bogie(3.4)
    c.bogie(L - 4.9)
    c.under(5.6, 18.6, z=0.28)
    [s.grille(q, 3.62, q + 0.7, 3.92, '#5a5f36') for q in (17.6, 18.6, 21.0)]
    c.gear(2, 9, 1.7, 0.26, colour=GEAR)
    c.gear(11, 16, 1.7, 0.22, colour=GEAR)
    c.pantograph(18.2, z=HE + 0.1)
    c = v.car('deck', 25.2, WM, HX, 0.30)
    s = c.side
    s.fill(WHITE)
    s.band(0, 0.72, BLACK)
    s.band(4.02, 4.36, YELLOW)
    s.band(4.36, HX, '#c9cdd0')
    c.roof.fill('#b9bec1')
    s.rect(4.4, 0.96, 20.8, 1.94, GREY)
    s.windows(7.9, 17.3, 1.06, 1.84, wide=1.7, gap=0.2, r=0.06)
    s.rect(1.0, 2.90, 24.2, 3.72, GREY)
    s.windows(1.3, 23.9, 2.98, 3.64, wide=1.7, gap=0.2, r=0.06)
    s.windows(1.2, 4.6, 1.75, 2.5, count=2, gap=0.3)
    s.windows(20.6, 24.0, 1.75, 2.5, count=2, gap=0.3)
    for x in (6.4, 18.8):
        c.door(x, 0.62, 2.70, wide=1.35, colour=YELLOW, pane=(0.8, 0.2))
    c.body(PX, n=3)
    c.bogie(3.2)
    c.bogie(22.0)
    c.under(5.4, 19.8, z=0.22)
    c.gear(10.6, 14.6, 1.4, 0.08, colour='#a4a9ac')


@vehicle('db-br612', px=40)
def br612(v):
    """Tilting diesel railcar of two cars, both with a cab."""
    H = 4.0
    P = [
        (1.18, 0.45),
        (1.36, 0.85, 0.2),
        (1.426, 1.6, 0.5),
        (1.38, 2.4, 0.6),
        (1.14, 3.42, 0.5),
        (0.76, 3.88, 0.3),
        (0, H),
    ]
    c = v.car('end', 25.55, 2.852, H, 0.45)
    L = c.length
    s = c.side
    bwegt(c, [(3.2, 16.6)], (1.6, 18.3), z=(1.85, 2.72), foot=1.02, edge=0.14, door=(0.95, 3.0), top=H - 0.38)
    s.rect(19.3, 0, L + 1, 5, WHITE)
    s.rect(19.3, 0, L + 1, 0.98, BLACK)
    s.rect(18.9, H - 0.38, 23.0, H, ROOF)
    s.poly([(19.6, 1.0), (20.6, 1.0), (22.0, 3.6), (21.0, 3.6)], '#a2a7ab')
    s.poly(
        [
            (L - 0.12, 1.02),
            (L + 1, 1.02),
            (L + 1, H + 1),
            (L - 3.5, H + 1),
            (L - 3.1, 3.42, 0.5),
            (L - 1.35, 2.7, 0.8),
            (L - 0.6, 1.7, 0.5),
        ],
        YELLOW,
    )
    cabwindow(c, 22.2, 23.9, 1.72, 2.92, 0.9)
    hull(
        c,
        P,
        nose=nose(
            [
                (0, 1.60, 0.62, 0.80),
                (0.10, 1.95, 0.52, 0.88),
                (0.45, 2.45, 0.45, 0.94),
                (1.2, 3.35, 0.45, 0.99),
                (1.9, 3.82, 0.45, 1),
                (3.2, H, 0.45, 1),
            ],
            rings=6,
        ),
    )
    face(
        c,
        YELLOW,
        [(1.06, BLACK)],
        (0.94, 1.02, 0.82, 1.84, 3.92),
        (2.12, 3.14),
        frame=None,
        dest=(3.26, 3.46),
        mouth=False,
    )
    c.front.rect(-0.66, 0.62, 0.66, 1.22, '#1b1d1f', r=0.05)
    lamps(c, [(0.74, 1.48), (0.98, 1.50)], 0.085)
    c.coupler(0.95)
    c.bogie(4.2)
    c.bogie(L - 4.6)
    c.under(6.4, 18.6, z=0.3)
    c.gear(3.0, 8.0, 1.6, 0.26, colour=GEAR)
    c.gear(10.5, 15.5, 1.6, 0.22, colour=GEAR)


def shuttle(v, body, foot, front, door, roof, block=None, gear=None):
    """Regio-Shuttle RS1: one low car with a cab at both ends, posts of its frame that lean between the windows."""
    H = 3.60
    c = v.car('car', 24.9, 2.90, H, 0.35)
    L = c.length
    s = c.side
    s.fill(body)
    s.band(0, 0.92, foot)
    s.band(H - 0.34, H, roof)
    c.roof.fill(roof)
    P = [
        (1.26, 0.35),
        (1.40, 0.7, 0.1),
        (1.45, 1.2, 0.4),
        (1.45, 2.4, 0.6),
        (1.28, 3.20, 0.4),
        (0.85, 3.52, 0.3),
        (0, H),
    ]
    if block:
        [s.poly([(x - 1.9, 0), (x + 1.9, 0), (x + 1.3, H), (x - 1.3, H)], block) for x in (7.2, L - 7.2)]
    for a, b in ((3.0, 6.3), (8.1, L - 8.1), (L - 6.3, L - 3.0)):
        s.glazing(a, b, 1.50, 2.50, r=0.08)
        n = max(1, int((b - a) / 1.6))
        [
            s.poly(
                [
                    (a + (i + 0.35) * (b - a) / n, 1.5),
                    (a + (i + 0.45) * (b - a) / n, 1.5),
                    (a + (i + 0.45 + 0.28 * (-1) ** i) * (b - a) / n, 2.5),
                    (a + (i + 0.35 + 0.28 * (-1) ** i) * (b - a) / n, 2.5),
                ],
                '#101315',
            )
            for i in range(n)
        ]
    for x in (7.2, L - 7.2):
        c.door(x, 0.62, 2.78, wide=1.4, colour=door, pane=(0.45, 0.25), side=0.14)
    for a, d in ((L - 2.55, 1), (2.55, -1)):
        s.poly(
            [(a, 1.80, 0.05), (a + d * 0.95, 1.80, 0.08), (a + d * 0.35, 2.75, 0.1), (a, 2.75, 0.05)],
            '#1d2328',
            glass=1,
        )
    for m in (lambda x: L - x, lambda x: x):
        s.poly(
            [
                (m(-1), 0.92),
                (m(0.32), 0.92),
                (m(0.72), 2.0),
                (m(1.25), 2.86),
                (m(2.1), H - 0.34),
                (m(2.1), H + 1),
                (m(-1), H + 1),
            ],
            front,
        )
    N = nose(
        [
            (0, 1.45, 0.60, 0.82),
            (0.10, 1.80, 0.48, 0.89),
            (0.40, 2.50, 0.38, 0.95),
            (0.85, 3.10, 0.35, 0.99),
            (1.5, 3.44, 0.35, 1),
            (2.6, H, 0.35, 1),
        ],
        rings=4,
    )
    hull(c, P, nose=N, tail=N, front_from=0.36)
    for q in (True, False):
        f = c.front if q else c.rear
        f.fill(front)
        f.band(0, 0.92, foot)
        wrap(
            c, both([(0, 1.62), (1.06, 1.66, 0.12), (1.16, 2.3, 0.3), (0.98, 3.12, 0.2), (0, 3.34)]), '#23282c', front=q
        )
        wrap(
            c,
            both([(0, 1.72), (0.96, 1.76, 0.1), (1.02, 2.3, 0.3), (0.90, 2.84, 0.1), (0, 2.90)]),
            '#1d2328',
            glass=1,
            front=q,
        )
        wrap(c, [(-0.5, 2.96), (0.5, 2.96), (0.5, 3.12), (-0.5, 3.12)], '#e79a34', front=q)
        lamps(c, [(0.98, 1.36)], 0.10, front=q)
        c.coupler(0.85, front=q)
    c.bogie(4.0, 1.8, 0.77)
    c.bogie(L - 4.0, 1.8, 0.77)
    c.under(5.6, L - 5.6, z=0.25)
    c.gear(4.6, 9.4, 1.9, 0.36, colour=gear or roof)
    c.gear(L - 9.4, L - 4.6, 1.9, 0.36, colour=gear or roof)


@vehicle('db-rs1', px=40)
def rs1(v):
    shuttle(v, WHITE, BLACK, YELLOW, YELLOW, YELLOW)


@vehicle('weg-rs1', px=40)
def weg(v):
    shuttle(v, WHITE, '#2c4b9b', WHITE, '#f39a1f', '#c9cdd0', block='#2c4b9b', gear='#b4b9bc')


@vehicle('weg-nexio', px=44)
def nexio(v):
    """The Schönbuchbahn's electric trains of three short cars."""
    H, W, RED = 3.60, 2.80, '#c8202f'
    P = [
        (1.26, 0.35),
        (1.36, 0.7, 0.1),
        (1.40, 1.2, 0.4),
        (1.40, 2.4, 0.6),
        (1.24, 3.20, 0.4),
        (0.82, 3.52, 0.3),
        (0, H),
    ]

    def side(c, panes, doors):
        s = c.side
        s.fill('#eceeee')
        s.band(1.30, 1.40, RED)
        s.band(2.72, 2.84, RED)
        s.band(2.84, H, YELLOW)
        c.roof.fill('#8b9094')
        s.band(0, 0.5, '#a9aeb1')
        [
            s.glazing(a, b, 1.46, 2.62, posts=[a + 1.6 * i for i in range(1, int((b - a) / 1.6))], r=0.05)
            for a, b in panes
        ]
        [c.door(x, 0.55, 2.68, wide=1.35, colour=YELLOW, pane=(0.3, 0.2)) for x in doors]

    c = v.car('end', 16.2, W, H, 0.35)
    L = c.length
    side(c, [(0.5, 4.6), (6.6, 11.2)], (5.6,))
    c.side.rect(12.6, 0, L + 1, H, '#eceeee')
    c.side.poly([(12.0, 1.46), (L - 1.3, 1.46, 0.3), (L - 1.9, 2.4, 0.4), (12.0, 2.62)], '#1d2328', glass=1)
    c.side.poly([(12.0, 2.72), (L - 1.7, 2.60, 0.5), (L - 0.4, 0.8), (L + 1, 0.8), (L + 1, H + 1), (12.0, H + 1)], RED)
    c.side.poly(
        [(12.0, 2.84), (L - 1.5, 2.74, 0.5), (L - 0.25, 0.8), (L + 1, 0.8), (L + 1, H + 1), (12.0, H + 1)], YELLOW
    )
    hull(
        c,
        P,
        nose=nose(
            [
                (0, 1.45, 0.60, 0.80),
                (0.10, 1.75, 0.48, 0.88),
                (0.45, 2.45, 0.38, 0.95),
                (1.0, 3.10, 0.35, 0.99),
                (1.6, 3.42, 0.35, 1),
                (2.6, H, 0.35, 1),
            ],
            rings=6,
        ),
    )
    c.front.fill(YELLOW)
    wrap(c, both([(0, 0.62), (0.94, 0.62), (1.02, 1.5), (0.98, 2.6), (0.82, 3.34), (0, 3.46)]), '#3a3f44')
    wrap(c, both([(0, 1.72), (0.88, 1.72, 0.08), (0.80, 2.72, 0.1), (0, 2.76)]), '#1d2328', glass=1)
    wrap(c, [(-0.6, 2.86), (0.6, 2.86), (0.6, 3.08), (-0.6, 3.08)], '#e79a34')
    lamps(c, [(1.04, 1.30), (1.06, 1.52)], 0.08)
    c.coupler(0.85)
    c.bogie(-0.18, 2.0, 0.7)
    c.bogie(L - 4.0, 2.0, 0.7)
    c.under(1.6, 10.2, z=0.22)
    c.gear(2.0, 6.0, 1.6, 0.26, colour=GEAR)
    c.gear(8.0, 11.0, 1.6, 0.24, colour=GEAR)
    c = v.car('mid', 11.4, W, H, 0.35)
    side(c, [(0.5, 4.9), (6.5, 10.9)], (5.7,))
    c.body(P, n=3)
    c.bogie(-0.18, 2.0, 0.7)
    c.under(1.6, 9.8, z=0.22)
    c.pantograph(3.2, z=H + 0.1)
    c.gear(5.6, 9.6, 1.6, 0.26, colour=GEAR)


@vehicle('sbbd-flirt', px=42)
def flirt(v):
    """RABe 521 (FLIRT 1) of the Seehas and the Wiesental line: SBB's white and red on a dark grey foot, four cars on shared bogies."""
    H, W, RED, FOOT = 3.90, 2.88, '#d3142a', '#5b6166'
    P = [
        (1.28, 0.40),
        (1.40, 0.7, 0.1),
        (1.44, 1.2, 0.4),
        (1.44, 2.6, 0.6),
        (1.24, 3.50, 0.4),
        (0.82, 3.82, 0.3),
        (0, H),
    ]

    def side(c, panes, doors):
        s = c.side
        s.fill('#f2f3f3')
        s.band(0, 0.98, FOOT)
        s.band(3.18, 3.46, RED)
        s.band(3.46, H, '#4f555a')
        c.roof.fill('#596066')
        for a, b in panes:
            s.rect(a - 0.12, 1.48, b + 0.12, 2.72, '#2a2f34', r=0.08)
            s.windows(a, b, 1.56, 2.64, wide=1.35, gap=0.14, r=0.06, frame=0)
        for x in doors:
            c.door(x, 0.62, 2.82, wide=1.35, colour=RED, pane=(0.75, 0.2))

    c = v.car('end', 20.6, W, H, 0.40)
    L = c.length
    side(c, [(0.7, 6.8), (8.9, 12.0)], (7.9,))
    s = c.side
    s.rect(12.6, 1.48, 13.8, 2.72, '#1d2328', r=0.08, glass=1)
    s.rect(15.6, 1.0, L + 1, 3.18, '#f2f3f3')
    s.poly(
        [
            (L - 3.7, 1.72, 0.06),
            (L - 1.45, 1.72, 0.1),
            (L - 1.75, 2.35, 0.2),
            (L - 2.7, 2.86, 0.2),
            (L - 3.7, 2.86, 0.06),
        ],
        '#1d2328',
        glass=1,
    )
    hull(
        c,
        P,
        nose=nose(
            [
                (0, 1.45, 0.66, 0.70),
                (0.10, 1.78, 0.54, 0.82),
                (0.45, 2.25, 0.45, 0.91),
                (1.2, 3.05, 0.40, 0.97),
                (1.9, 3.58, 0.40, 1),
                (3.2, H, 0.40, 1),
            ],
            rings=6,
        ),
    )
    face(
        c,
        '#f2f3f3',
        [(0.84, '#6c7277')],
        (0.70, 1.02, 0.80, 1.36, 3.80),
        (1.96, 3.02),
        frame=(RED, 0.12),
        dest=(3.16, 3.38),
        mouth=False,
    )
    wrap(c, both([(0, 1.36), (0.70, 1.36, 0.1), (0.92, 1.88), (0, 1.82)]), RED)
    lamps(c, [(0.88, 1.58), (0, 3.56)], 0.10, 0.07)
    c.front.rect(-0.45, 0.62, 0.45, 1.16, '#1b1d1f', r=0.06)
    c.coupler(0.95)
    c.buffers(1.05, out=0.35)
    c.bogie(-0.18, 2.7, 0.75)
    c.bogie(L - 4.6, 2.7)
    c.under(1.9, 13.2, z=0.26)
    c.gear(1.5, 6.0, 1.7, 0.30, colour='#4a5055')
    c.gear(8.0, 12.5, 1.7, 0.30, colour='#4a5055')
    for name, pan in (('mid', 0), ('pan', 1)):
        c = v.car(name, 15.9, W, H, 0.40)
        side(c, [(0.8, 3.0), (5.0, 11.0), (13.0, 15.1)], (4.0, 12.0))
        c.body(P, n=3)
        c.bogie(-0.18, 2.7, 0.75)
        c.under(2.0, 13.9, z=0.26)
        c.gear(8.6, 13.6, 1.7, 0.30, colour='#4a5055')
        if pan:
            c.pantograph(4.2, z=H + 0.12)
        else:
            c.gear(2.0, 6.5, 1.7, 0.28, colour='#4a5055')
