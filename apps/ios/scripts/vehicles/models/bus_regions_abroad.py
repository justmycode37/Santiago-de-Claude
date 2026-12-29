"""Buses round Lake Constance and along the Rhine: Liechtenstein, Vorarlberg, Kreuzlingen, Konstanz, Lindau, southern Baden. See bus_regions.py."""

from kit import vehicle
from ._bus import Look, bus
from .bus_regions import WHITE, low

# -- Liechtenstein: lime green, three thin stripes up the rear corner
LIME = '#cddb1f'


def lie_side(s, T, side):
    for k, c in enumerate(('#d9392f', '#4a4fa3', '#7a3f8f')):
        s.rect(0.62 + k * 0.16, -1, 0.78 + k * 0.16, 9, c)


def lie_after(s, T, side):
    for k, c in enumerate(('#d9392f', '#4a4fa3', '#7a3f8f')):
        s.rect(0.62 + k * 0.16, 2.68, 0.78 + k * 0.16, 9, c)


@vehicle('bus-liemobil', px=42)
def lie(v):
    k = dict(base=LIME, paint=lie_side, after=lie_after, roof='#d6e04e', cap=LIME)
    bus(v, 'solo2', Look(**k))
    bus(v, 'artic', Look(**k))
    bus(v, 'midi', Look(**k))
    bus(v, 'solo2', Look(power='electric', **k), prefix='e-')


# -- Vorarlberg's Landbus: yellow over a grey sill
YELLOW, GREY = '#ecdc23', '#6b7074'


@vehicle('bus-landbus', px=40)
def landbus(v):
    p, e = low(GREY, 0.50)
    k = dict(
        base=YELLOW, paint=p, front=lambda f: f.band(-1, 0.44, GREY), rear=e, roof='#efe173', cap=YELLOW, mirrors=YELLOW
    )
    bus(v, 'solo2', Look(**k))
    bus(v, 'artic', Look(**k))
    bus(v, 'midi', Look(**k))
    bus(v, 'solo2', Look(power='electric', **k), prefix='e-')


# -- Kreuzlingen: white, waves of lime and blue from the rear, a yellow bumper
def wave(s, T):
    s.poly([(-1, -1), (T - 3.0, -1), (T - 4.6, 0.5), (T - 6.2, 0.95), (4.4, 1.3), (-1, 1.3)], '#b9d23c')
    s.poly([(-1, -1), (4.6, -1), (3.6, 0.7), (2.4, 1.3), (-1, 1.3)], '#2f86c4')
    s.line([(4.75, 0.2), (3.75, 0.75), (2.55, 1.35)], 0.09, WHITE, smooth=True)


def kreuz_after(s, T, side):
    s.rect(-1, 2.70, T * 0.72, 9, '#b9d23c', gradient=((0, 0), (T * 0.72, 0), '#3f94c9', '#d5e06a'))
    s.poly([(T * 0.72, 2.6), (T * 0.72 + 0.7, 2.6), (T * 0.72, 3.4)], '#d5e06a')


@vehicle('bus-kreuzlingen', px=44)
def kreuzlingen(v):
    bus(
        v,
        'solo2',
        Look(
            base=WHITE,
            paint=lambda s, T, side: wave(s, T),
            front=low('#f2cf1d', 0.52)[1],
            rear=lambda f: f.band(-1, 1.5, '#2f86c4'),
            after=kreuz_after,
            power='electric',
            roof='#eef0ee',
        ),
    )


# -- Konstanz: red over a dark sill, the lake and the town along the wall
def konst_side(s, T, side):
    s.poly(
        [(-1, -1), (T - 3.7, -1), (T - 4.0, 0.62), (T - 5.2, 0.86), (T * 0.45, 0.70), (3.0, 0.92), (-1, 0.74)],
        '#4d9bd6',
        smooth=False,
    )
    s.poly([(-1, 0.74), (3.0, 0.92), (T * 0.45, 0.70), (T - 5.2, 0.86), (T - 4.3, 1.3), (-1, 1.3)], '#c9b48c')
    s.band(-1, 0.40, '#53585c')


@vehicle('bus-konstanz', px=42)
def konstanz(v):
    k = dict(
        base='#dc2430',
        paint=konst_side,
        front=low('#53585c', 0.55)[1],
        rear=low('#53585c', 0.5)[1],
        roof='#cfd1d2',
        cap='#dc2430',
    )
    bus(v, 'solo2', Look(**k))
    bus(v, 'artic', Look(**k))
    bus(v, 'artic', Look(power='electric', **k), prefix='e-')


# -- Lake Constance's yellow (Radolfzell, Singen): the front half yellow, the rear one red
def hegau_side(s, T, side):
    s.poly([(-1, -1), (T - 5.2, -1), (T - 4.4, 1.4), (-1, 1.4)], '#dd4a3c')


@vehicle('bus-hegau', px=42)
def hegau(v):
    k = dict(base='#f3bd1a', roof='#eed98a', cap='#f3bd1a')
    bus(v, 'solo2', Look(paint=hegau_side, rear=lambda f: f.fill('#dd4a3c'), **k))
    bus(v, 'artic', Look(**{**k, 'base': '#f1da45', 'cap': '#f1da45'}), prefix='y-')


# -- Lindau's town buses: turquoise
@vehicle('bus-lindau', px=44)
def lindau(v):
    bus(v, 'solo2', Look(base='#25a0a6', roof='#d5dcdc', cap='#25a0a6'))


# -- Singen's town buses: pale silver, a yellow line under a blue one along the walls and over the windows
def singen_side(s, T, side):
    s.band(0.78, 0.92, '#f2cf33')
    s.band(0.92, 1.3, '#2f74b8')


@vehicle('bus-singen', px=44)
def singen(v):
    bus(
        v,
        'solo2',
        Look(
            base='#d3d9dc',
            paint=singen_side,
            front=lambda f: f.band(-1, 0.50, '#aeb6bb'),
            rear=lambda f: singen_side(f, 0, ''),
            after=lambda s, T, side: (s.band(2.70, 2.80, '#f2cf33'), s.band(2.80, 9, '#2f74b8')),
            roof='#dfe3e5',
        ),
    )


# -- Vorarlberg's towns: Dornbirn red, Bregenz blue, both over the same grey sill
def town(colour, roof, **k):
    p, e = low('#8a8f93', 0.46)
    return Look(base=colour, paint=p, front=lambda f: f.band(-1, 0.42, '#8a8f93'), rear=e, cap=colour, roof=roof, **k)


@vehicle('bus-dornbirn', px=44)
def dornbirn(v):
    bus(v, 'solo2', town('#d5202c', '#c9cbcd', power='electric'))
    bus(v, 'artic', town('#d5202c', '#d9dada', power='hybrid'), prefix='h-')


@vehicle('bus-bregenz', px=44)
def bregenz(v):
    l = town('#4190d0', '#dfe2e4')
    bus(v, 'solo2', l)
    bus(v, 'artic', l)


# -- Südbadenbus: red all over, as the railway's buses are
@vehicle('bus-suedbaden', px=44)
def suedbaden(v):
    l = Look(base='#e3000f', roof='#d9dada', cap='#e3000f')
    bus(v, 'solo2', l)
    bus(v, 'artic', l)


# -- SWEG: white walls, yellow face and roof's edge
def sweg_front(f):
    f.poly([(-2, -1), (2, -1), (2, 0.80), (1.10, 1.00), (0.75, 0.62), (-0.75, 0.62), (-1.10, 1.00), (-2, 0.80)], WHITE)


@vehicle('bus-sweg', px=44)
def sweg(v):
    l = Look(
        base='#ffd400',
        paint=lambda s, T, side: s.rect(-1, -1, T - 0.10, 1.5, WHITE),
        front=sweg_front,
        rear=lambda f: f.band(-1, 1.5, WHITE),
        edge='#ffd400',
        edge_wide=0.05,
        cap='#ffd400',
        roof='#eceeee',
        mirrors='#f2c800',
    )
    bus(v, 'solo2', l)
    bus(v, 'artic', l)
