"""Stadler FLIRT of the third generation and later: SOB "Traverso" (8 cars, 150.2 m) and its silver sister (4 cars, 75 m), BLS "MIKA" RABe 528 (6 cars, 104.9 m), Thurbo and RegionAlps FLIRT Evo RABe 533.
A car's own data say where its doors are, a livery which colour is where. The cars stand on shared bogies: each has the one under its rear end, the train's halves meet turned round."""

from kit import vehicle, Nose, shape as S

W, H, Z0 = 2.88, 4.06, 0.34
BLACK, DARK, GLASS = '#16191c', '#24272a', '#1d2328'
PROFILE = [
    (1.22, Z0),
    (1.38, 0.62, 0.15),
    (1.44, 1.15, 0.4),
    (1.44, 2.55, 0.6),
    (1.33, 3.35, 0.5),
    (1.02, 3.93, 0.3),
    (0, H),
]
#: The long-distance front: a short bluff, a hood, the windscreen leaning back by 40 degrees; well rounded seen from above.
LONG = Nose(
    top=[(0, 1.25), (0.14, 1.72), (0.45, 2.1), (1.1, 2.92), (1.72, 3.55), (2.3, 3.88), (3.2, H)],
    low=[(0, 0.5), (0.35, 0.37), (0.8, Z0)],
    wide=[(0, 0.70), (0.14, 0.82), (0.5, 0.915), (1.2, 0.97), (2.3, 1)],
    rings=7,
)
#: The Evo's: steeper and broader.
EVO = Nose(
    top=[(0, 1.4), (0.12, 1.85), (0.36, 2.25), (0.85, 3.05), (1.28, 3.6), (1.8, 3.9), (2.7, H)],
    low=[(0, 0.5), (0.36, 0.36), (0.85, Z0)],
    wide=[(0, 0.78), (0.12, 0.88), (0.36, 0.935), (0.85, 0.978), (1.8, 1)],
    rings=7,
)


class Livery:
    """body; cap (round the windscreen and over it); hood (between the lamps); doors (one colour, or one for each); sill; roof; rim (from which height on which colour); `paint(c, a, b, cab)`: stripes under the windows' band; `over(c)`: on top of all."""

    def __init__(
        self,
        body,
        doors,
        roof='#8b9196',
        cap=None,
        hood=None,
        sill=DARK,
        paint=None,
        over=None,
        rim=None,
        evo=False,
        top=None,
    ):
        (
            self.body,
            self.doors,
            self.roof,
            self.cap,
            self.hood,
            self.sill,
            self.paint,
            self.over,
            self.rim,
            self.evo,
            self.top,
        ) = body, doors, roof, cap or body, hood or body, sill, paint, over, rim, evo, top or roof


def opening(c, x, half=2.05, high=0.95, base=2.7, r=0.43):
    """The skirt is cut out over a bogie; what one sees of it is painted there."""
    s = c.side
    s.poly([(x - half, -1), (x - half + 0.12, high, 0.12), (x + half - 0.12, high, 0.12), (x + half, -1)], '#1c1e20')
    s.rect(x - base / 2 - 0.35, 0.44, x + base / 2 + 0.35, 0.68, '#4a4e52', r=0.05)
    for q in (-base / 2, base / 2):
        s.circle(x + q, r, r * 0.92, '#5e6367')
        s.circle(x + q, r, 0.17, '#33373a')


def pods(c, y=0.98, z=0.86, wide=0.42, high=0.42, out=0.16, colour='#4b5054'):
    """The ribbed crash buffers beside the coupler."""
    for q in (1, -1):
        x = c.on(q * y * 0.8, z)
        P, F = S.box(x - 0.35, x + out, q * y - wide / 2, q * y + wide / 2, z - high / 2, z + high / 2, 0.05, foot=True)
        c.add(P, F, colour)


def wall(c, l, a, b, doors, colours, high=None, blind=()):
    """The side: livery, the dark band from a to b, panes and doors. `high`: from there on the floor is high and the panes begin higher; `blind`: no panes there."""
    s = c.side
    s.fill(l.body)
    s.band(-1, 0.56, l.sill)
    c.roof.fill(l.top)
    if l.rim:
        s.band(l.rim[0], H + 1, l.rim[1])
    (l.paint or (lambda c, a, b: s.rect(a, 1.36, b, 2.88, BLACK, r=0.07)))(c, a, b)
    edges = [a] + [e for x in doors for e in (x - 0.8, x + 0.8)] + [b]
    for p, q in zip(edges[::2], edges[1::2]):
        cut = [e for e in (high or ()) if p < e < q]
        for p, q in zip([p] + cut, cut + [q]):
            p, q = max(p, 0.05), min(q, c.length - 0.05)
            if q - p > 1.0:
                s.windows(
                    p + 0.13,
                    q - 0.13,
                    1.78 if high and min(high) <= (p + q) / 2 <= max(high) else 1.5,
                    2.72,
                    wide=1.3,
                    gap=0.2,
                    frame=0,
                    r=0.09,
                    skip=blind,
                )
    for x, k in zip(doors, colours):
        c.door(x, 0.58, 2.88, wide=1.42, colour=k, pane=(0.62, 0.22), side=0.15)


def roofs(c, l, boxes, a=0.0, b=None, vents=()):
    """The equipment lies in a grey trough between the painted edges."""
    b = b or c.length
    c.roof.rect(a, -0.86, b, 0.86, '#7b8186', r=0.05)
    for x in vents:
        c.roof.rect(x - 0.6, -0.95, x + 0.6, 0.95, l.top)
        c.roof.rect(x - 0.5, -0.66, x + 0.5, 0.66, '#696f73', r=0.05)
        [c.roof.rect(x - 0.42 + i * 0.2, -0.6, x - 0.35 + i * 0.2, 0.6, '#4c5155') for i in range(5)]
    for p, q, w, h in boxes:
        c.gear(p, q, w, h, z=H - 0.1, colour='#8d9397', bevel=0.09)
        c.gear(p + 0.3, q - 0.3, w * 0.5, h + 0.06, z=H - 0.1, colour='#a6abae', bevel=0.05, lods=(0,))


def long_front(c, l):
    L = c.length
    s, f = c.side, c.front
    c.roof.rect(L - 3.1, -2, L + 1, 2, l.cap)
    dark = l.cap < '#404040'
    if not dark:
        s.poly(
            [
                (L - 3.1, H + 1),
                (L - 3.1, 3.62),
                (L - 2.3, 3.5),
                (L - 1.45, 2.85),
                (L - 0.75, 2.05),
                (L + 1, 2.05),
                (L + 1, H + 1),
            ],
            l.cap,
        )
    else:
        s.poly([(L - 3.1, H + 1), (L - 3.1, 3.66), (L - 1.9, 3.6), (L - 1.2, H + 1)], l.cap)
    f.fill(l.body)
    if not dark:
        f.poly([(-1.16, 2.1), (-1.5, H + 1), (1.5, H + 1), (1.16, 2.1), (0.9, 1.98), (-0.9, 1.98)], l.cap)
    f.poly([(-0.99, 2.2), (0, 1.9), (0.99, 2.2), (0.66, 1.3), (-0.66, 1.3)], l.hood)
    f.poly(
        [
            (-1.0, 2.16, 0.08),
            (0, 1.74, 0.1),
            (1.0, 2.16, 0.08),
            (1.02, 3.1, 0.3),
            (0.82, 3.9, 0.2),
            (-0.82, 3.9, 0.2),
            (-1.02, 3.1, 0.3),
        ],
        BLACK,
    )
    f.poly(
        [
            (-0.9, 2.26, 0.08),
            (0, 2.14, 0.6),
            (0.9, 2.26, 0.08),
            (0.9, 3.05, 0.3),
            (0.75, 3.64, 0.15),
            (-0.75, 3.64, 0.15),
            (-0.9, 3.05, 0.3),
        ],
        GLASS,
        glass=1,
    )
    f.rect(-0.4, 3.46, 0.4, 3.58, '#f0a63c', r=0.02)
    for q in (-1, 1):
        f.poly([(q * 0.68, 1.3, 0.04), (q * 1.0, 1.24, 0.06), (q * 1.27, 2.04, 0.05), (q * 0.97, 2.1, 0.05)], '#14171a')
        f.poly([(q * 0.8, 1.37), (q * 0.96, 1.34), (q * 1.16, 1.97), (q * 1.03, 1.99)], '#c4cdd3')
    f.poly([(-0.68, 1.2, 0.06), (0.68, 1.2, 0.06), (0.6, 0.55, 0.05), (-0.6, 0.55, 0.05)], '#1a1c1e')
    return [(0.86, 1.47)]


def evo_front(c, l):
    L = c.length
    s, f = c.side, c.front
    k = l.rim[1]
    c.roof.rect(L - 3.6, -2, L + 1, 2, k)
    c.roof.rect(L - 2.5, -0.98, L + 1, 0.98, '#20252b')
    s.poly(
        [
            (L - 4.4, l.rim[0]),
            (L - 2.4, 3.22, 0.5),
            (L - 1.25, 2.75, 0.6),
            (L - 0.62, 2.0, 0.4),
            (L - 0.42, 1.5),
            (L + 1, 1.5),
            (L + 1, H + 1),
            (L - 4.4, H + 1),
        ],
        k,
    )
    f.fill(l.body)
    f.rect(-2, 1.5, 2, H + 1, k)
    f.poly(
        [
            (-1.13, 2.22, 0.08),
            (0, 1.98, 0.1),
            (1.13, 2.22, 0.08),
            (1.06, 3.4, 0.3),
            (0.98, H + 1),
            (-0.98, H + 1),
            (-1.06, 3.4, 0.3),
        ],
        '#20252b',
    )
    f.poly([(-0.95, 2.42, 0.08), (0.95, 2.42, 0.08), (0.84, 3.58, 0.12), (-0.84, 3.58, 0.12)], GLASS, glass=1)
    f.rect(-0.45, 3.38, 0.45, 3.52, '#f0a63c', r=0.02)
    f.poly([(-0.72, 1.55), (0.72, 1.55), (0.62, 1.28), (-0.62, 1.28)], k)
    for q in (-1, 1):
        f.poly(
            [(q * 0.62, 1.42, 0.06), (q * 1.2, 1.42, 0.08), (q * 1.24, 1.82, 0.08), (q * 0.78, 1.72, 0.08)], '#14171a'
        )
        f.poly([(q * 0.76, 1.5), (q * 1.12, 1.5), (q * 1.14, 1.72), (q * 0.86, 1.64)], '#c4cdd3')
    f.rect(-0.66, 0.55, 0.66, 1.26, '#1a1c1e', r=0.05)
    return [(0.95, 1.6)]


def cab(
    v,
    l,
    name='cab',
    length=21.4,
    doors=(10.95,),
    colours=None,
    gear=((2.2, 6.2, 1.66, 0.2), (7.4, 11.2, 1.66, 0.22)),
    vents=(14.4, 16.0),
    saloon=5.0,
):
    c = v.car(name, length, W, H, Z0)
    L = length
    s = c.side
    wall(c, l, 0.0, L - saloon, doors, colours or [l.doors] * 9, high=(L - 8.6, L))
    roofs(c, l, gear, b=13.2, vents=vents)
    lamps = evo_front(c, l) if l.evo else long_front(c, l)
    # The driver's window points ahead; behind it his door between two bright handrails.
    s.poly(
        [
            (L - 2.95, 2.98, 0.1),
            (L - 2.1, 2.86, 0.12),
            (L - 1.3, 2.2, 0.08),
            (L - 1.6, 1.98, 0.1),
            (L - 2.78, 2.08, 0.1),
        ]
        if not l.evo
        else [
            (L - 2.3, 2.95, 0.12),
            (L - 1.62, 2.9, 0.2),
            (L - 1.1, 2.12, 0.1),
            (L - 1.25, 1.92, 0.1),
            (L - 2.1, 1.95, 0.12),
        ],
        GLASS,
        glass=1,
    )
    x = L - 3.75 if not l.evo else L - 3.0
    s.rect(x - 0.36, 0.95, x + 0.36, 3.05, '#00000045', r=0.1, width=0.03)
    s.window(x - 0.17, 2.22, x + 0.17, 2.85, frame=0.02)
    for q in (x - 0.5, x + 0.5):
        s.rect(q - 0.02, 1.0, q + 0.02, 2.3, '#c9cdd0')
    opening(c, L - 5.3)
    opening(c, -0.2, 1.75, 0.86, r=0.38)
    s.rect(L - 2.4, -1, L + 1, 0.46, '#3c3f42')
    c.front.band(-1, 0.5, '#3c3f42')
    if l.over:
        l.over(c)
    c.body(PROFILE, nose=EVO if l.evo else LONG, front_from=0.5, roof_from=0.87)
    c.lamps(lamps, r=0.085, n=8)
    c.lamps([(0, 3.8)], r=0.06, n=6)
    c.coupler(0.9, out=0.12, size=0.36)
    if l.evo:
        pods(c)
    c.bogie(-0.2, base=2.7, wheel=0.76)
    c.bogie(L - 5.3, base=2.7, wheel=0.87)
    c.under(2.0, L - 7.4, z=0.24)
    return c


def middle(
    v,
    l,
    name='mid',
    length=16.3,
    doors=(8.6,),
    colours=None,
    pan=None,
    blind=(),
    gear=((1.6, 5.6, 1.66, 0.2), (9.8, 14.2, 1.66, 0.2)),
):
    """`pan`: where its pantograph stands."""
    c = v.car(name, length, W, H, Z0)
    wall(c, l, -1, length + 1, doors, colours or [l.doors] * 9, blind=blind)
    roofs(c, l, gear)
    opening(c, -0.2, 1.75, 0.86, r=0.38)
    opening(c, length + 0.2, 1.75, 0.86, r=0.38)
    if l.over:
        l.over(c)
    c.body(PROFILE, n=3)
    c.under(2.2, length - 2.2, z=0.24)
    c.bogie(-0.2, base=2.7, wheel=0.76)
    if pan:
        c.pantograph(pan, z=H + 0.12)
    return c


# -- SOB: copper, or silver, round a black band in a red frame that ends aslant behind the cab
COPPER, RED = '#c47b4c', '#d5342b'


def frame(c, a, b):
    s = c.side
    cab_ = b < c.length
    low = b + 0.6 if cab_ else b + 1
    top = low - 0.8 if cab_ else low
    s.poly([(-2, 1.10), (low, 1.10), (top, 3.07), (-2, 3.07)], RED)
    s.poly([(-2, 1.33), (low - 0.48, 1.33), (top - 0.33, 2.88), (-2, 2.88)], BLACK)


def end_inside(v, l):
    """The Traverso's end without a cab, in the train's middle: over its own driven bogie the floor is high."""
    c = v.car('inner', 19.6, W, H, Z0)
    wall(c, l, -1, 20.6, (8.8,), [l.doors], high=(13.4, 19.6))
    roofs(c, l, ((1.8, 5.8, 1.66, 0.2), (7.0, 10.8, 1.66, 0.22)), b=12.6, vents=(14.2, 15.8))
    opening(c, 16.0)
    opening(c, -0.2, 1.75, 0.86, r=0.38)
    c.body(PROFILE, n=3)
    c.bogie(-0.2, base=2.7, wheel=0.76, both=False)
    c.bogie(16.0, base=2.7, wheel=0.87)
    c.under(2.0, 13.8, z=0.24)


@vehicle('sob-traverso', px=35)
def traverso(v):
    l = Livery(COPPER, '#b4b9bd', top=COPPER, cap='#9ba1a6', sill='#868c90', paint=frame)
    cab(v, l)
    middle(v, l)
    middle(v, l, 'pan', pan=2.4, gear=((4.6, 8.4, 1.66, 0.2), (9.8, 14.2, 1.66, 0.2)))
    end_inside(v, l)


@vehicle('sob-flirt3', px=42)
def flirt3(v):
    l = Livery('#b9bec2', '#aab0b4', top='#aeb4b8', cap='#a3a9ae', sill='#7d8387', paint=frame)
    cab(v, l)
    middle(v, l, length=15.8, pan=2.4, gear=((4.6, 8.4, 1.66, 0.2), (9.6, 13.8, 1.66, 0.2)))


# -- BLS: silver, green doors, a thin green line along the roof that runs down beside the windscreen
GREEN, BSILVER = '#a4d619', '#b7bdc2'


def green_line(c):
    s = c.side
    L = c.length
    s.band(3.2, 3.33, GREEN)
    if c.name.startswith('cab'):
        s.rect(L - 3.6, 3.15, L + 1, 3.4, BSILVER)
        s.line([(L - 3.7, 3.265), (L - 2.5, 3.2), (L - 1.55, 2.78), (L - 0.72, 2.02)], 0.13, GREEN, smooth=True)


def mika():
    return Livery(
        BSILVER, GREEN, top='#8f969b', cap='#23282d', hood=GREEN, sill='#7f868a', over=green_line, rim=(3.33, '#a6acb1')
    )


@vehicle('bls-mika', px=42)
def mika_re(v):
    l = mika()
    cab(v, l, length=20.9, doors=(10.45,))
    middle(v, l, length=15.3, doors=(8.5,))
    middle(v, l, 'pan', length=15.3, doors=(8.5,), pan=2.2, gear=((4.6, 8.0, 1.66, 0.2), (9.4, 13.4, 1.66, 0.2)))


@vehicle('bls-mika-s', px=42)
def mika_s(v):
    l = mika()
    cab(v, l, length=20.9, doors=(6.1, 12.2))
    middle(v, l, length=15.3, doors=(4.7, 10.6))
    middle(v, l, 'pan', length=15.3, doors=(4.7, 10.6), pan=2.2, gear=((4.6, 8.0, 1.66, 0.2), (9.4, 13.4, 1.66, 0.2)))


# -- FLIRT Evo: white, red over the roof's edge and down round the front; Thurbo's doors have all colours
TRED, TYELLOW, TGREEN, TBLUE, TVIOLET, WHITE, ERED = (
    '#d9252a',
    '#f6c500',
    '#86b829',
    '#4fb4e6',
    '#a862a8',
    '#f1f2f2',
    '#dd2c26',
)


def evo():
    return Livery(WHITE, ERED, top='#c62d2a', rim=(3.38, ERED), evo=True, sill='#55595d')


@vehicle('thurbo-evo3', px=40)
def evo3(v):
    l = evo()
    cab(v, l, 'red', 21.5, (10.95,), [TRED], saloon=4.8)
    middle(
        v,
        l,
        'yellow',
        16.2,
        (11.0,),
        [TYELLOW],
        pan=2.2,
        blind=((5.4, 9.9),),
        gear=((4.8, 9.0, 1.66, 0.2), (10.4, 14.2, 1.66, 0.2)),
    )
    cab(v, l, 'green', 21.5, (10.95,), [TGREEN], saloon=4.8)


@vehicle('thurbo-evo4', px=33)
def evo4(v):
    l = evo()
    cab(v, l, 'blue', 20.9, (5.3, 10.9), [TRED, TBLUE], saloon=4.5)
    middle(
        v,
        l,
        'yellow',
        16.0,
        (5.2, 10.7),
        [TYELLOW, TGREEN],
        blind=((6.0, 9.8),),
        pan=2.2,
        gear=((4.6, 8.4, 1.66, 0.2), (9.8, 14.0, 1.66, 0.2)),
    )
    middle(v, l, 'violet', 16.0, (5.2, 10.7), [TBLUE, TVIOLET])
    cab(v, l, 'red', 20.9, (5.3, 10.9), [TRED, TGREEN], saloon=4.5)


@vehicle('ra-evo', px=40)
def ra_evo(v):
    l = evo()
    cab(v, l, length=20.9, doors=(5.3, 10.9), saloon=4.5)
    middle(v, l, length=16.0, doors=(5.2, 10.7), pan=2.2, gear=((4.6, 8.4, 1.66, 0.2), (9.8, 14.0, 1.66, 0.2)))
