"""Buses from Geneva to Fribourg and the lower Valais, in their operators' colours on the shared body."""

from kit import vehicle
from ._bus import Look, bus

WHITE = '#f2f4f4'


def slab(s, a, b, colour, lean=0.7, z0=-1, z1=1.2):
    """A piece of wall from a to b whose ends lean towards the front; below the windows if not told else."""
    s.poly([(a, z0), (b, z0), (b + lean, z1), (a + lean, z1)], colour)


def post(s, T, colour):
    """The corner beside the windscreen, from the lamps to the roof, as one sees it from the side."""
    s.rect(T - 0.45, 0.95, T + 1, 9, colour)


def top(v, x, y0, y1, colour):
    """Colour on the roof of the car made last, `x` metres back from its front; y0 to y1 across, up is its left."""
    c = v.cars[-1]
    c.roof.rect(c.length - x, y0, c.length + 1, y1, colour)


def dots(s, a, b, colour, step=1.05, z=0.78, r=0.12):
    n = max(1, int((b - a) / step))
    for k in range(n + 1):
        s.circle(a + k * (b - a) / n, z, r * (1.25 if k % 3 == 0 else 1), colour)


# -- Geneva: all orange with a white face; before that white over dark blue
ORANGE, NAVY = '#f07d17', '#1d3f8f'


def tpg_side(s, T, side):
    s.poly([(T - 0.95, 0.2), (T + 1, 0.2), (T + 1, 1.3), (T - 0.12, 1.3), (T - 0.55, 0.75)], WHITE)


def tpg_front(f):
    for k in (-1, 1):
        f.poly([(k * 1.5, 0.95), (k * 1.10, 1.02), (k * 1.13, 2.95), (k * 0.9, 3.5), (k * 1.5, 3.5)], ORANGE)


@vehicle('bus-tpg', px=42)
def tpg(v):
    k = dict(base=ORANGE, paint=tpg_side, front=lambda f: (f.fill(WHITE), tpg_front(f)), roof='#e3e5e5', cap=ORANGE)
    bus(v, 'solo', Look(**k))
    bus(v, 'artic', Look(**k))
    # (Hess's: its whole face is white, over the corners and up onto the roof)
    k |= dict(
        front=lambda f: f.fill(WHITE),
        after=lambda s, T, side: s.poly(
            [(T - 1.15, 9), (T - 0.85, 2.95), (T - 0.27, 2.45), (T - 0.27, 0.1), (T + 1, 0.1), (T + 1, 9)], WHITE
        ),
    )
    bus(v, 'artic', Look(power='electric', face='hess', **k), prefix='e-')
    v.cars[-1].front.rect(-2, 2.91, 2, 9, WHITE)
    top(v, 1.2, -2, 2, WHITE)


@vehicle('bus-tpg-trolley', px=42)
def tpg_trolley(v):
    bus(
        v,
        'artic',
        Look(
            base=ORANGE,
            paint=tpg_side,
            front=lambda f: (f.fill(WHITE), tpg_front(f)),
            roof='#e3e5e5',
            cap=ORANGE,
            power='trolley',
        ),
    )


@vehicle('bus-tpg-blue', px=42)
def tpg_blue(v):
    low = lambda f: f.band(0.1, 0.62, NAVY)
    look = Look(base=WHITE, paint=lambda s, T, side: s.band(0.1, 0.62, NAVY), front=low, rear=low, roof='#eceeee')
    bus(v, 'solo', look)
    bus(v, 'artic', look)
    bus(v, 'midi', look)


# -- Lausanne: white, and blue fields: half of the face, the corner behind it, small ones at the roof's edge
TL = '#1f45b5'


def tl_front(f):
    f.rect(0.05, 0.1, 2, 1.25, TL)
    f.rect(-1.30, 0.62, -0.92, 0.95, TL)
    f.rect(-2, 2.86, -0.1, 9, TL)


def tl_side(s, T, side):
    if side == 'left':
        s.rect(T - 1.75, 0.1, T + 1, 1.3, TL)


def tl_after(*ends):
    def after(s, T, side):
        for x in ends:
            s.rect(x, 2.72, x + 0.95, 3.02, TL)
        if side == 'right':
            s.rect(T - 2.4, 2.72, T + 1, 9, TL)

    return after


def tl_rear(f):
    f.rect(0.35, 0.1, 2, 0.62, TL)


def tl_look(ends, **k):
    return Look(base=WHITE, paint=tl_side, front=tl_front, rear=tl_rear, after=tl_after(*ends), roof='#eef0f0', **k)


@vehicle('bus-tl', px=44)
def tl(v):
    bus(v, 'solo', tl_look((0.8,)))
    top(v, 1.1, -2, -0.1, TL)
    bus(v, 'artic', tl_look((0.8, 8.2)))
    top(v, 1.1, -2, -0.1, TL)


@vehicle('bus-tl-trolley', px=44)
def tl_trolley(v):
    bus(v, 'artic', tl_look((0.8, 8.2), power='trolley'))
    top(v, 1.5, -2, -0.1, TL)
    bus(v, 'double', tl_look((0.8, 7.3, 15.3), power='trolley'))
    top(v, 1.5, -2, -0.1, TL)


# -- Fribourg: the driver's side red and slanting off to white, a row of red dots along it
def tpf_look(red, **k):
    def side(s, T, side_):
        dots(s, 0.9, T - (4.3 if side_ == 'left' else 0.9), red)
        if side_ == 'left':
            s.poly([(T - 3.55, 0.1), (T + 1, 0.1), (T + 1, 9), (T - 3.0, 9)], red)

    def front(f):
        f.rect(0.0 - 0.28, 0.1, 2, 9, red)
        f.circle(-0.82, 1.0, 0.11, red)

    def after(s, T, side_):
        if side_ == 'left':
            s.poly([(T - 3.1, 2.70), (T + 1, 2.70), (T + 1, 9), (T - 3.0, 9)], red)

    return Look(base='#f1f0ec', paint=side, front=front, after=after, roof='#eceae6', **k)


@vehicle('bus-tpf', px=44)
def tpf(v):
    look = tpf_look('#8f1c2c')
    bus(v, 'solo2', look)
    bus(v, 'artic', look)


@vehicle('bus-tpf-trolley', px=44)
def tpf_trolley(v):
    bus(v, 'artic', tpf_look('#bf1a2b', power='trolley'))
    top(v, 1.65, -0.28, 2, '#bf1a2b')


# -- Neuchâtel: white over a fresh green that climbs at the rear and takes it all
GREEN = '#78c628'


def tn_side(s, T, side):
    s.band(0.1, 0.66, GREEN)
    s.path('M -1 0.4 L 5.2 0.60 C 3.4 0.68 2.2 0.95 1.5 1.5 C 1.1 1.9 0.9 2.4 0.8 9 L -1 9 Z', GREEN)


def tn_front(f):
    f.band(0.1, 0.68, GREEN)


@vehicle('bus-transn', px=42)
def transn(v):
    look = Look(base=WHITE, paint=tn_side, front=tn_front, rear=lambda f: f.fill(GREEN), roof='#eef0ee')
    bus(v, 'solo', look)
    bus(v, 'artic', look)
    bus(v, 'midi', look)


@vehicle('bus-transn-trolley', px=44)
def transn_trolley(v):
    bus(
        v,
        'artic',
        Look(base=WHITE, paint=tn_side, front=tn_front, rear=lambda f: f.fill(GREEN), roof='#eef0ee', power='trolley'),
    )


# -- Morges: green, a cream field behind the front wheels, cream round the windscreen and on the roof
MBC, CREAM = '#0d8a4a', '#efe6cd'


def mbc_side(s, T, side):
    slab(s, T - 7.6, T - 4.0, CREAM, lean=-0.6)
    post(s, T, CREAM)


@vehicle('bus-mbc', px=44)
def mbc(v):
    look = Look(base=MBC, paint=mbc_side, roof='#ece6d6', cap=CREAM, pillar=CREAM, rear=lambda f: f.band(2.7, 9, CREAM))
    bus(v, 'solo', look)
    bus(v, 'artic', look)


# -- Yverdon: white, its two ends and the roof's edge red
TRAVYS = '#d81e34'


def travys_side(s, T, side):
    post(s, T, TRAVYS)
    s.poly([(T - 1.0, 0.1), (T + 1, 0.1), (T + 1, 1.3), (T - 0.5, 1.3)], TRAVYS)
    s.rect(-1, 0.1, 0.55, 9, TRAVYS)


def travys_front(f):
    f.fill(TRAVYS)
    f.poly([(-0.78, 0.64, 0.05), (0.78, 0.64, 0.05), (1.0, 1.15, 0.05), (-1.0, 1.15, 0.05)], WHITE)


@vehicle('bus-travys', px=44)
def travys(v):
    k = dict(base=WHITE, paint=travys_side, front=travys_front, rear=lambda f: f.fill(TRAVYS), cap=TRAVYS)
    bus(v, 'solo2', Look(doors='#b81c2e', roof='#e8e9e9', **k))
    bus(v, 'solo2', Look(power='electric', roof='#e8e9e9', **k), prefix='e-')


# -- Nyon: blue all round
@vehicle('bus-tpn', px=44)
def tpn(v):
    look = Look(base='#1f6fd0', roof='#e6e9ec', cap='#e6e9ec')
    bus(v, 'solo', look)
    bus(v, 'artic', look)


# -- Vevey and Montreux: white, blue below at both ends and along the roof
VMCV = '#1763c4'


def vmcv_side(s, T, side):
    s.poly([(T - 3.3, 0.1), (T + 1, 0.1), (T + 1, 0.95), (T - 0.6, 0.72), (T - 1.6, 0.80)], VMCV)
    s.path('M -1 0.1 L 4.6 0.1 C 3.6 0.55 2.0 0.70 -1 0.72 Z', VMCV)


def vmcv_front(f):
    f.poly([(-2, 0.1), (2, 0.1), (2, 0.96), (0.7, 0.70), (-0.7, 0.70), (-2, 0.96)], VMCV)


@vehicle('bus-vmcv', px=42)
def vmcv(v):
    def side(s, T, side_):
        # (its other buses the other way round: blue, with white bows at the wheels in the middle)
        for x in (T - 4.6, T - 9.0):
            s.path(
                f'M {x - 1.9} 0.1 C {x - 1.4} 0.9 {x - 0.6} 1.2 {x + 0.9} 1.3 L {x + 2.2} 1.3 C {x + 1.4} 0.9 {x + 1.2} 0.5 {x + 1.2} 0.1 Z',
                WHITE,
            )

    look = Look(base=VMCV, paint=side, roof='#e9edf0', cap=VMCV)
    bus(v, 'artic', look)
    bus(v, 'solo', look)
    bus(v, 'midi', look)


@vehicle('bus-vmcv-trolley', px=44)
def vmcv_trolley(v):
    low = lambda f: f.band(0.1, 0.72, VMCV)
    bus(
        v,
        'artic',
        Look(base=WHITE, paint=vmcv_side, front=vmcv_front, rear=low, roof='#d5dade', cap=VMCV, power='trolley'),
    )


# -- the Chablais: green sides, a pale face
LIME, PALE = '#79c52f', '#d4e08c'


@vehicle('bus-tpc', px=42)
def tpc(v):
    look = Look(
        base=LIME,
        paint=lambda s, T, side: s.poly(
            [(T - 0.75, 0.1), (T + 1, 0.1), (T + 1, 1.3), (T + 1, 9), (T - 0.45, 9), (T - 0.45, 1.3)], PALE
        ),
        front=lambda f: f.fill(PALE),
        roof='#e7ebe0',
        cap='#6abf45',
        pillar=PALE,
    )
    bus(v, 'solo2', look)
    bus(v, 'midi', look)
    bus(v, 'mini', Look(base='#55b947', roof='#55b947'))


# -- Martigny: white, red at both ends
TMR = '#d8232a'


def tmr_side(s, T, side):
    post(s, T, TMR)
    slab(s, T - 3.75, T + 2, TMR, lean=0.35)
    slab(s, -2, 2.0, TMR, lean=0.35)


@vehicle('bus-tmr', px=42)
def tmr(v):
    red = lambda f: f.fill(TMR)
    look = Look(base=WHITE, paint=tmr_side, front=red, rear=red, roof='#eceeee', cap=WHITE, pillar=TMR)
    bus(v, 'solo2', look)
    bus(v, 'artic', look)
    bus(v, 'mini', Look(base=TMR, roof='#eceeee'))


# -- Sierre to Crans-Montana: red, with a white field between the wheels
SMC = '#dc2430'


@vehicle('bus-smc', px=44)
def smc(v):
    def side(s, T, side_):
        slab(s, T - 8.2, T - 3.9, WHITE, lean=-0.9)
        s.poly([(T - 6.9, 1.05), (T - 5.1, 0.30), (T - 5.5, 0.72)], '#2f7fc1')
        s.poly([(T - 7.2, 0.72), (T - 5.0, 0.36), (T - 5.9, 0.90)], '#7fb4dc')

    bus(
        v,
        'solo2',
        Look(
            base=SMC,
            paint=side,
            front=lambda f: (
                f.poly([(-0.80, 0.62, 0.05), (0.80, 0.62, 0.05), (1.0, 1.2, 0.05), (-1.0, 1.2, 0.05)], WHITE),
                f.rect(-0.62, 0.64, 0.62, 0.90, '#23272a', r=0.05),
            ),
            roof='#e9ebeb',
            cap=SMC,
        ),
    )


# -- Sion's town buses: white under a dark red roof
SION = '#b5123c'


@vehicle('bus-sion', px=44)
def sion(v):
    bus(v, 'solo2', Look(base=WHITE, roof='#d9dcdd', cap=SION, power='electric', rear=lambda f: f.band(2.2, 9, SION)))


# -- the Jura's railway: white, its front red with a slanting end
CJ = '#e0302c'


@vehicle('bus-cj', px=44)
def cj(v):
    bus(
        v,
        'solo2',
        Look(
            base=WHITE,
            paint=lambda s, T, side: slab(s, T - 4.9, T + 3, CJ, lean=1.1),
            front=lambda f: f.band(0.1, 0.98, CJ),
            roof='#eceeee',
        ),
    )


# -- Theytaz, Hérens: white coaches, a red and a blue sweep before the rear
@vehicle('bus-theytaz', px=44)
def theytaz(v):
    def side(s, T, side_):
        s.path('M 1.0 0.3 C 2.6 0.5 3.2 1.0 3.4 1.6 L 2.5 1.6 C 2.2 1.1 1.6 0.7 0.3 0.5 Z', '#d8232a')
        s.path('M -0.5 0.5 C 1.2 0.7 1.9 1.1 2.2 1.6 L -0.5 1.6 Z', '#24509c')

    bus(v, 'coach', Look(base=WHITE, paint=side, roof='#f2f4f4'))
