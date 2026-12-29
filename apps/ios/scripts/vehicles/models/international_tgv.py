"""TGV Duplex / Euroduplex (200 m, two power cars and eight double-deck coaches on shared bogies): TGV Lyria's livery and TGV inOui's."""

from kit import vehicle
from kit.paint import mix, shade
from .international import wrap, screen, both, nose, lamps, hull

W, HP, HC = 2.90, 4.10, 4.32
GRILLE, UNDER = '#20262d', '#3b3f44'
PP = [
    (1.16, 0.42),
    (1.38, 0.72, 0.2),
    (1.45, 1.35, 0.4),
    (1.43, 2.4, 0.6),
    (1.27, 3.25, 0.6),
    (0.98, 3.88, 0.4),
    (0.55, 4.06, 0.3),
    (0, HP),
]
PC = [
    (1.20, 0.32),
    (1.40, 0.62, 0.2),
    (1.45, 1.1, 0.4),
    (1.45, 2.3, 0.6),
    (1.26, 3.62, 0.5),
    (0.92, 4.18, 0.4),
    (0.5, 4.30, 0.3),
    (0, HC),
]


def power(v, body, flank, hood, edge, roof, tail):
    """`flank` behind the cab's door, `hood` the dark from the windscreen down to the bumper, `edge` its line."""
    c = v.car('power', 22.0, W, HP, 0.42)
    L = c.length
    s = c.side
    s.fill(body)
    s.rect(-1, 0, L - 7.0, 5, flank)
    s.rect(-1, 0, 1.5, 5, tail)
    s.fade(3.72, HP, flank, roof, x1=L - 7.4)
    c.roof.fill(roof)
    c.roof.rect(L - 7.2, -2, L + 1, 2, body)
    # Two rows of grilles: the long one in the middle of the side, the row of small ones under the roof.
    s.rect(1.8, 1.55, L - 7.9, 2.56, GRILLE, r=0.05)
    [s.rect(q, 1.55, q + 0.03, 2.56, '#0e1114') for q in (4.9, 8.0, 11.1)]
    [s.rect(6.6 + i * 0.94, 3.12, 7.42 + i * 0.94, 3.64, '#15191d', r=0.04) for i in range(8)]
    s.rect(2.2, 3.2, 4.4, 3.6, shade(roof, 0.7), r=0.05)
    s.rect(-1, 0, L - 3.4, 0.86, UNDER)
    s.poly([(L - 3.5, 0), (L + 1, 0), (L + 1, 0.60), (L - 2.4, 0.60), (L - 3.6, 0.86)], UNDER)
    c.door(L - 7.35, 0.95, 3.0, wide=0.74, colour=flank, leaves=1, pane=None)
    s.poly(
        [
            (L - 5.05, 2.44, 0.06),
            (L - 4.45, 2.40, 0.08),
            (L - 4.28, 2.62, 0.08),
            (L - 4.62, 2.98, 0.08),
            (L - 5.05, 2.98, 0.06),
        ],
        '#1d2328',
        glass=1,
    )
    c.front.fill(body)
    c.front.band(0, 0.60, UNDER)
    c.rear.fill(tail)
    hull(
        c,
        PP,
        nose=nose(
            [
                (0, 1.02, 0.70, 0.34),
                (0.07, 1.28, 0.58, 0.54),
                (0.35, 1.58, 0.48, 0.76),
                (1.2, 2.02, 0.42, 0.90),
                (2.1, 2.48, 0.42, 0.96),
                (3.3, 3.32, 0.42, 1),
                (4.5, 3.88, 0.42, 1),
                (6.0, HP, 0.42, 1),
            ],
            rings=7,
        ),
        n=2,
        front_from=0.34,
        roof_from=0.75,
    )
    wrap(
        c,
        both(
            [
                (0, 1.42),
                (0.62, 1.44),
                (0.98, 1.58, 0.15),
                (1.28, 2.0, 0.2),
                (1.24, 2.6, 0.4),
                (1.02, 3.42, 0.5),
                (0.62, 3.98),
                (0, 4.05),
            ]
        ),
        edge,
    )
    wrap(
        c,
        both(
            [
                (0, 1.44),
                (0.55, 1.47),
                (0.86, 1.62, 0.15),
                (1.13, 2.0, 0.2),
                (1.09, 2.6, 0.4),
                (0.88, 3.42, 0.5),
                (0.5, 3.96),
                (0, 4.03),
            ]
        ),
        hood,
    )
    screen(c, both([(0, 2.46), (0.80, 2.50, 0.1), (0.70, 3.24, 0.12), (0, 3.30)]))
    lamps(c, [(0.80, 1.86), (0.98, 1.92)], 0.085, 0.055)
    c.bogie(3.6, 3.0, 0.92)
    c.bogie(L - 4.4, 3.0, 0.92)
    c.under(5.7, 15.2, z=0.3)
    c.pantograph(4.2, z=HP + 0.1, ahead=False)
    c.gear(5.8, 14.2, 1.7, 0.1, colour=shade(roof, 0.86), z=HP - 0.04, bevel=0.05)
    return c


def coach(v, name, length, paint, door, own=False, bar=False):
    """`own`: next to a power car: a bogie of its own at its front. Else it rests on the bogies it shares with the cars behind and before it."""
    c = v.car(name, length, W, HC, 0.32)
    L = c.length
    paint(c)
    s = c.side
    last = L - (3.4 if own else 0.8)
    n = int((last - 2.6) / 1.95)
    s.windows(2.4, last, 2.98, 3.50, count=n, gap=0.42, r=0.12)
    s.windows(2.9, L - (4.6 if own else 2.6), 1.12, 1.70, count=n - 2, gap=0.42, r=0.12)
    c.door(1.3, 0.42, 2.45, wide=0.95, colour=door, leaves=1, pane=(0.95, 0.25), side=0.2)
    c.body(PC, n=3)
    c.bogie(-0.18, 3.0, 0.92, both=not own)
    if own:
        c.bogie(L - 3.0, 3.0, 0.92)
    c.under(2.2, L - (5.0 if own else 2.0), z=0.24)
    c.gear(L * 0.5 - 1.5, L * 0.5 + 1.5, 1.4, 0.08, z=HC - 0.05, bevel=0.05, colour=c.tone)
    return c


def lyria(c):
    s = c.side
    grey, roof = '#777c82', '#5d6369'
    s.fill(grey)
    s.band(2.80, 3.66, '#4a4f56')
    s.band(0.92, 1.88, '#5c6167')
    s.band(0, 0.66, '#45494e')
    s.fade(3.9, HC, grey, roof)
    c.roof.fill(roof)
    c.tone = '#6a7076'
    s.rect(-1, 0.66, 2.3, 3.9, '#d5202e')
    s.rect(2.3, 2.42, c.length + 1, 2.50, '#d5202e')


def inoui(c):
    s = c.side
    roof = '#bfc3c6'
    s.fill('#eceded')
    s.band(2.80, 3.66, '#d3d6d9')
    s.band(0.92, 1.88, '#dcdfe1')
    s.band(0, 0.62, '#8f959a')
    s.fade(3.9, HC, '#eceded', roof)
    c.roof.fill(roof)
    c.tone = '#b0b5b9'
    s.band(2.42, 2.50, '#b3203f')


def train(v, paint, door):
    coach(v, 'end', 21.5, paint, door, own=True)
    coach(v, 'mid', 18.35, paint, door)


@vehicle('sncf-tgvlyria', px=38)
def tgv_lyria(v):
    power(v, '#f1f2f3', '#d5202e', '#232a3c', '#cf2038', '#83888d', '#777c82')
    train(v, lyria, '#c81a28')


@vehicle('sncf-tgvinoui', px=38)
def tgv_inoui(v):
    power(v, '#f0f1f1', '#eceded', '#3f444a', '#8e2145', '#bfc3c6', '#dcdfe1')
    train(v, inoui, '#9c1c3c')
