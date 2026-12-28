"""Zentralbahn: Adler and Fink, Spatz, HGe 101 with its coaches and driving trailer, and the little railcar Meiringen–Innertkirchen."""

from kit import vehicle, Nose
from .alpine_parts import *
from .alpine_mgb import hge

RED, WHITE, SKIRT, SLATE, PANE, YELLOW, DOOR = (
    '#d81e23',
    '#eef0f0',
    '#474d52',
    '#5c666e',
    '#1d2328',
    '#f4b912',
    '#6a7278',
)


def paint(c, low=1.55, top=3.0):
    """All of them: white below, red round the windows, a white line under the slate roof."""
    s = c.side
    s.fill(SLATE)
    s.band(0, top + 0.2, WHITE)
    s.band(low, top, RED)
    s.band(0, 0.62, SKIRT)
    c.roof.fill(SLATE)


def panes(c, *spans, z=(1.62, 2.82), first=(), top=3.0):
    for i, (a, b, n) in enumerate(spans):
        c.side.rect(a - 0.05, z[0] - 0.05, b + 0.05, z[1] + 0.05, BLACK, r=0.08)
        c.side.windows(a, b, *z, count=n, gap=0.07, frame=0, r=0.05)
        if i in first:
            c.side.rect(a - 0.3, top - 0.02, b + 0.3, top + 0.09, YELLOW)


# -- Adler, ABeh 150 (126 m, seven cars) and Fink, ABeh 160/161 (54 m, three cars)
FZ, FH = 0.36, 3.86
FINK = [
    (1.12, FZ, 0),
    (1.28, 0.46, 0),
    (1.325, 0.95, 0.2),
    (1.325, 2.95, 0.2),
    (1.14, 3.44, 0.15),
    (0.82, 3.76, 0.12),
    (0, FH),
]


def skylights(c, a, b, n):
    """Panes in the round between wall and roof."""
    c.side.rect(a - 0.05, 3.27, b + 0.05, 3.67, '#2a3036', r=0.05)
    c.side.windows(a, b, 3.31, 3.63, count=n, gap=0.12, frame=0, r=0.04, tint='#55616a')


def fink_end(v, name, first):
    c = v.car(name, 18.0, 2.65, FH, FZ)
    L = c.length
    s = c.side
    paint(c)
    panes(c, (1.0, 5.0, 2), (7.5, 14.3, 4), first=(1,) if first else ())
    skylights(c, 1.2, 13.4, 6)
    doors(c, (6.25,), 0.42, 2.85, 1.4, DOOR, pane=(0.75, 0.2), side=0.18)
    # The cab: a white arch from the chin over the roof's edge, red behind it down to the red bumper, in the red a black quarter of an arch.
    s.rect(L - 2.6, 0.62, L + 1, 3.5, WHITE)
    s.poly(
        bent(
            (L - 3.2, 0.62),
            (L - 0.85, 0.62),
            ((L - 0.85, 0.62), (L - 0.72, 1.7), (L - 0.95, 2.95), (L - 2.55, 3.0)),
            (L - 3.2, 3.0),
        ),
        RED,
    )
    s.rect(L - 1.4, 0.62, L + 1, 0.88, RED)
    s.window(L - 3.1, 1.55, L - 2.75, 2.8, r=0.07)
    s.poly(
        bent(
            (L - 2.45, 1.42),
            (L - 1.0, 1.42),
            ((L - 1.0, 1.42), (L - 1.0, 2.1), (L - 1.4, 2.8), (L - 2.3, 2.88)),
            (L - 2.45, 2.88),
        ),
        BLACK,
    )
    s.poly(
        bent(
            (L - 2.37, 1.62),
            (L - 1.1, 1.62),
            ((L - 1.1, 1.62), (L - 1.12, 2.1), (L - 1.5, 2.72), (L - 2.25, 2.8)),
            (L - 2.37, 2.8),
        ),
        PANE,
        glass=1,
    )
    f = c.front
    f.fill(WHITE)
    f.band(0, 0.88, RED)
    f.band(0, 0.64, SKIRT)
    f.rect(-2, 3.62, 2, 5, SLATE)
    f.poly(
        [
            (-0.78, 1.12, 0.2),
            (0.78, 1.12, 0.2),
            (1.02, 1.5, 0.15),
            (1.1, 2.6, 0.3),
            (0.94, 3.4, 0.3),
            (0.6, 4.2),
            (-0.6, 4.2),
            (-0.94, 3.4, 0.3),
            (-1.1, 2.6, 0.3),
            (-1.02, 1.5, 0.15),
        ],
        '#4b545b',
    )
    f.poly(
        [
            (-0.92, 1.62, 0.12),
            (0.92, 1.62, 0.12),
            (0.99, 2.55, 0.1),
            (0.9, 2.95, 0.1),
            (-0.9, 2.95, 0.1),
            (-0.99, 2.55, 0.1),
        ],
        PANE,
        glass=1,
    )
    f.rect(-0.7, 3.06, 0.7, 3.36, '#23292e', r=0.1)
    f.rect(-0.45, 3.13, 0.45, 3.29, '#c3cf45', r=0.02)
    for q in (-1, 1):
        f.circle(q * 0.76, 1.36, 0.13, '#23292e')
        f.circle(q * 0.5, 1.29, 0.09, '#23292e')
    c.roof.poly([(L - 1.9, -2), (L + 1, -2), (L + 1, 2), (L - 1.9, 2)], SLATE)
    c.body(
        FINK,
        nose=Nose(
            top=[(0, 1.1), (0.06, 1.5), (0.38, 2.6), (0.75, 3.3), (1.15, 3.64), (1.9, FH)],
            low=[(0, 0.5), (0.38, FZ)],
            wide=[(0, 0.84), (0.06, 0.89), (0.38, 0.97), (0.75, 1)],
        ),
        roof_from=0.82,
        front_from=0.45,
        n=3,
    )
    c.lamps([(0.76, 1.36)], r=0.095)
    c.lamps([(0.5, 1.29)], r=0.055)
    c.lamps([(0, 3.5)], r=0.07)
    c.coupler(0.72, out=0.42, size=0.4)
    c.under(L - 1.4, L - 0.05, wide=2.3, z=0.14)
    bogies(c, 2.4, L - 3.2, base=2.2, wheel=0.8)
    c.under(4.4, L - 5.2, z=0.28)
    c.gear(2.0, 4.6, 1.3, 0.12, z=FH - 0.04, colour='#8d969c')
    c.gear(7.4, 12.0, 1.3, 0.12, z=FH - 0.04, colour='#8d969c')


@vehicle('zb-fink', px=39)
def fink(v):
    fink_end(v, 'a', True)
    fink_end(v, 'b', False)
    c = v.car('mid', 17.1, 2.65, FH, FZ)
    paint(c)
    panes(c, (1.0, 7.2, 4), (9.8, 16.1, 4))
    skylights(c, 1.2, 15.9, 8)
    doors(c, (8.5,), 0.42, 2.85, 1.4, DOOR, pane=(0.75, 0.2), side=0.18)
    c.body(FINK, roof_from=0.82)
    bogies(c, 2.4, 14.7, base=2.2, wheel=0.8)
    c.under(4.3, 12.8, z=0.28)
    c.gear(5.2, 11.0, 1.3, 0.12, z=FH - 0.04, colour='#8d969c')
    c.pantograph(14.0, z=FH + 0.12, reach=WIRE)
    c.pantograph(2.8, up=False, ahead=False, z=FH + 0.12)
    # The Adler's car in the middle, red all over: the bistro.
    c = v.car('bistro', 17.1, 2.65, FH, FZ)
    paint(c, low=0.62)
    panes(c, (1.0, 7.0, 4), (13.8, 16.1, 1))
    skylights(c, 1.2, 7.0, 4)
    skylights(c, 13.8, 16.0, 1)
    doors(c, (12.5,), 0.42, 2.85, 1.4, DOOR, pane=(0.75, 0.2), side=0.18)
    c.body(FINK, roof_from=0.82)
    bogies(c, 2.4, 14.7, base=2.2, wheel=0.8)
    c.under(4.3, 12.8, z=0.28)
    c.gear(7.6, 11.6, 1.3, 0.12, z=FH - 0.04, colour='#8d969c')


# -- Spatz, ABe 130 001–010: 51.9 m, three cars, a face like the GTW's
SZ, SH = 0.36, 3.70
SPATZ = [
    (1.10, SZ, 0),
    (1.27, 0.46, 0),
    (1.325, 0.95, 0.2),
    (1.325, 2.88, 0.2),
    (1.18, 3.26, 0.15),
    (0.84, 3.58, 0.12),
    (0, SH),
]


def spatz_front(c):
    """Also the driving trailers' that go with the HGe 101."""
    s, f, L = c.side, c.front, c.length
    s.rect(L - 2.5, 0.62, L + 1, 3.3, WHITE)
    s.poly(
        bent(
            (L - 3.4, 1.55),
            (L - 1.0, 1.55),
            ((L - 1.0, 1.55), (L - 1.3, 2.3), (L - 1.9, 2.8), (L - 2.8, 2.98)),
            (L - 3.4, 3.0),
        ),
        RED,
    )
    s.window(L - 3.25, 1.62, L - 2.85, 2.78, r=0.06)
    s.poly(
        bent(
            (L - 2.62, 1.5),
            (L - 0.98, 1.5),
            ((L - 0.98, 1.5), (L - 1.25, 2.15), (L - 1.7, 2.65), (L - 2.5, 2.8)),
            (L - 2.62, 2.8),
        ),
        BLACK,
    )
    s.poly(
        bent(
            (L - 2.55, 1.58),
            (L - 1.12, 1.58),
            ((L - 1.12, 1.58), (L - 1.35, 2.15), (L - 1.75, 2.58), (L - 2.45, 2.72)),
            (L - 2.55, 2.72),
        ),
        PANE,
        glass=1,
    )
    s.poly([(L - 2.4, 0), (L + 1, 0), (L + 1, 0.6), (L - 0.6, 0.6)], SKIRT)
    f.fill(WHITE)
    f.band(0, 0.6, SKIRT)
    f.rect(-0.34, 0.5, 0.34, 0.98, BLACK, r=0.06)
    f.poly(
        [
            (-0.6, 1.2),
            (0.6, 1.2),
            (0.84, 1.55),
            (1.0, 2.6),
            (0.9, 3.3),
            (0.8, 5),
            (-0.8, 5),
            (-0.9, 3.3),
            (-1.0, 2.6),
            (-0.84, 1.55),
        ],
        SLATE,
    )
    f.poly([(-0.56, 1.2, 0.05), (0.56, 1.2, 0.05), (0.8, 1.62), (-0.8, 1.62)], RED)
    f.poly(
        [
            (-0.78, 1.62, 0.06),
            (0.78, 1.62, 0.06),
            (0.92, 2.6, 0.1),
            (0.84, 3.02, 0.08),
            (-0.84, 3.02, 0.08),
            (-0.92, 2.6, 0.1),
        ],
        PANE,
        glass=1,
    )
    f.rect(-0.7, 3.08, 0.7, 3.32, '#23292e', r=0.05)
    f.rect(-0.45, 3.13, 0.45, 3.27, '#c3cf45', r=0.02)
    for q in (-1, 1):
        f.poly([(q * 0.6, 1.24, 0.06), (q * 1.0, 1.36, 0.06), (q * 1.06, 1.56, 0.06), (q * 0.74, 1.5, 0.06)], '#23292e')
    c.body(
        SPATZ,
        nose=Nose(
            top=[(0, 1.0), (0.12, 1.45), (0.75, 2.6), (1.3, 3.25), (2.2, SH)],
            low=[(0, 0.62), (0.75, SZ)],
            wide=[(0, 0.66), (0.12, 0.75), (0.75, 0.91), (1.3, 0.97), (2.2, 1)],
        ),
        roof_from=0.82,
        front_from=0.45,
        n=3,
    )
    c.lamps([(0.84, 1.42)], r=0.085)
    c.lamps([(0, 3.42)], r=0.07)
    c.coupler(0.76, out=0.42, size=0.38)
    c.under(L - 1.6, L - 0.15, wide=1.9, z=0.14)


@vehicle('zb-spatz', px=39)
def spatz(v):
    for name, first in (('a', True), ('b', False)):
        c = v.car(name, 17.6, 2.65, SH, SZ)
        paint(c)
        panes(c, (2.9, 6.9, 4), (9.8, 13.9, 3), z=(1.62, 2.78), first=(1,) if first else ())
        doors(c, (1.7, 8.35), 0.42, 2.82, 1.4, DOOR, pane=(0.75, 0.2), side=0.18)
        spatz_front(c)
        bogies(c, 2.2, 14.0, base=2.0, wheel=0.78)
        c.under(4.2, 12.2, z=0.28)
        c.gear(5.0, 9.4, 1.4, 0.13, z=SH - 0.04, colour='#8d969c')
        hatches(c, [(11.0, 13.0)], light='#717b83', dark='#4a5359', grille=False)
    c = v.car('mid', 15.2, 2.65, SH, SZ)
    paint(c)
    panes(c, (1.2, 14.0, 9), z=(1.62, 2.78))
    c.side.rect(1.15, 3.14, 14.05, 3.48, '#2a3036', r=0.05)
    c.side.windows(1.2, 14.0, 3.17, 3.45, count=9, gap=0.14, frame=0, r=0.04, tint='#55616a')
    c.body(SPATZ, roof_from=0.82)
    bogies(c, 2.3, 12.9, base=2.2, wheel=0.78)
    c.under(4.2, 11.0, z=0.28)
    c.gear(5.6, 11.4, 1.4, 0.16, z=SH - 0.04, colour='#8d969c')
    c.pantograph(3.2, ahead=False, z=SH + 0.12, reach=WIRE)


# -- Luzern–Engelberg: HGe 101 961–968, coaches, a driving trailer with the Spatz's face
@vehicle('zb-hge', px=44)
def hge101(v):
    hge(v, '#e02a26', lines=False, edge='#596066', low=WHITE, chin='#e02a26')


@vehicle('zb-coach', px=40)
def coaches(v):
    for name, first in (('b', False), ('a', True)):
        H, Z = 3.5, 0.5
        c = v.car(name, 17.3, 2.65, H, Z)
        L = c.length
        s = c.side
        s.fill(RED)
        s.band(0, 1.5, WHITE)
        s.band(0, 0.66, SKIRT)
        s.band(3.0, 9, '#b4b9bc')
        c.roof.fill('#b0b5b8')
        n, p = (7, 1.93) if first else (8, 1.7)
        a = (L - n * p) / 2
        for i in range(n):
            s.window(a + i * p + 0.14, 1.72, a + (i + 1) * p - 0.14, 2.7, r=0.09, frame=0.05, rim='#c5c9cc')
        if first:
            s.rect(a, 2.82, L - a, 2.91, YELLOW)
        doors(c, (0.9, L - 0.9), 0.55, 2.75, 0.95, '#d5d8da', pane=(1.0, 0.25), side=0.1)
        gangway(c, RED, True, True)
        c.body([(1.2, Z), (1.325, 0.6, 0.06), (1.325, 2.88, 0.25), (1.1, 3.26, 0.25), (0.6, 3.46, 0.2), (0, H)], n=3)
        bogies(c, 2.5, L - 2.5, base=1.8)
        c.under(4.4, L - 4.4, z=0.42, wide=1.9)
        [c.gear(q, q + 0.4, 0.45, 0.1, z=H - 0.03, colour='#969ca0') for q in (2.6, 6.6, 10.6, 14.6)]
    c = v.car('bt', 17.6, 2.65, SH, SZ)
    paint(c)
    panes(c, (2.9, 7.3, 3), (10.3, 13.9, 2), z=(1.62, 2.78), first=(1,))
    doors(c, (1.7, 8.8), 0.42, 2.82, 1.4, DOOR, pane=(0.75, 0.2), side=0.18)
    gangway(c, RED)
    spatz_front(c)
    bogies(c, 2.2, 14.0, base=1.8)
    c.under(4.2, 12.2, z=0.28)
    c.gear(5.4, 8.6, 1.4, 0.14, z=SH - 0.04, colour='#8d969c')


# -- Meiringen–Innertkirchen: one GTW (Be 125 013), two ends hung on a short car with the motors
@vehicle('zb-gtw', px=44)
def gtw(v):
    H, Z = 3.5, 0.34
    P = [
        (1.12, Z),
        (1.28, 0.44, 0.06),
        (1.325, 0.95, 0.2),
        (1.28, 2.78, 0.1),
        (1.0, 3.3, 0.12),
        (0.8, 3.44, 0.08),
        (0, H),
    ]
    TOP = '#aab0b4'
    c = v.car('end', 13.6, 2.65, H, Z)
    L = c.length
    s, f = c.side, c.front
    s.fill(TOP)
    s.band(0, 2.92, RED)
    s.band(0, 2.78, WHITE)
    s.band(0, 0.62, SKIRT)
    c.roof.fill(TOP)
    panes(c, (0.5, 4.6, 2), (6.9, 11.0, 2), z=(1.42, 2.5))
    doors(c, (5.75,), 0.42, 2.62, 1.4, RED, pane=(0.75, 0.2), side=0.18)
    s.poly([(L - 2.2, 1.45, 0.06), (L - 0.55, 1.45, 0.06), (L - 1.15, 2.6, 0.06), (L - 2.2, 2.6, 0.06)], BLACK)
    s.poly(
        [(L - 2.12, 1.53, 0.05), (L - 0.7, 1.53, 0.05), (L - 1.2, 2.52, 0.05), (L - 2.12, 2.52, 0.05)], PANE, glass=1
    )
    s.poly([(L - 0.5, 1.4), (L + 1, 1.4), (L + 1, 3.0), (L - 1.25, 3.0), (L - 1.12, 2.7)], RED)
    f.fill(WHITE)
    f.band(0, 0.62, SKIRT)
    f.rect(-2, 2.66, 2, 3.12, RED)
    f.rect(-2, 3.12, 2, 5, TOP)
    f.poly([(-1.3, 1.36), (1.3, 1.36), (1.3, 2.8), (-1.3, 2.8)], RED)
    f.poly([(-1.1, 1.44, 0.08), (1.1, 1.44, 0.08), (0.98, 2.6, 0.08), (-0.98, 2.6, 0.08)], PANE, glass=1)
    f.rect(-0.5, 2.74, 0.5, 2.98, '#23292e', r=0.04)
    f.rect(-0.4, 2.79, 0.4, 2.93, '#c3cf45', r=0.02)
    [f.rect(q * 0.86 - 0.16, 0.92, q * 0.86 + 0.16, 1.18, '#23292e', r=0.04) for q in (-1, 1)]
    c.body(
        P,
        nose=Nose(
            top=[(0, 1.0), (0.12, 1.35), (0.85, 2.65), (1.08, 3.05), (1.5, H)],
            low=[(0, 0.6), (0.3, Z)],
            wide=[(0, 0.84), (0.12, 0.9), (0.9, 1)],
            straight=True,
        ),
        roof_from=0.8,
        front_from=0.45,
        n=3,
    )
    c.lamps([(0.86, 1.05)], bar=(0.2, 0.16))
    c.coupler(0.7, out=0.4)
    c.under(L - 1.4, L - 0.2, wide=2.1, z=0.14)
    bogies(c, L - 3.0, base=1.8, wheel=0.7)
    c.under(0.6, L - 4.8, z=0.26)
    hatches(c, [(2.0, 3.6), (7.6, 9.2)], light='#c0c5c8')
    c = v.car('motor', 3.3, 2.65, H, Z)
    c.side.fill(RED)
    c.side.band(0, 0.62, SKIRT)
    c.side.band(2.92, 9, TOP)
    c.roof.fill('#8b9196')
    c.side.grille(0.5, 1.9, 1.4, 2.6)
    c.body(P, n=3)
    c.bogie(1.65, base=2.1, wheel=0.86, gauge=1.0)
    c.gear(0.2, 1.0, 1.5, 0.2, z=H - 0.04)
    c.pantograph(2.0, z=H + 0.12, reach=WIRE)
