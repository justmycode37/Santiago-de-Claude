"""Regional buses of eastern Switzerland, Graubünden and central Switzerland, in their operators' colours on the shared body. The west and the neighbours: bus_regions_west.py, bus_regions_abroad.py."""

from kit import vehicle
from ._bus import Look, bus

WHITE = '#f3f5f5'


def low(colour, z=0.62, up=None):
    """A lower edge in one colour, the same on walls and ends -> (paint, end)."""
    return (lambda s, T, side: s.band(-1, z, colour)), (lambda f: f.band(-1, up or z, colour))


def slab(s, a, b, colour, lean=0.5, z0=-1.0, z1=1.3):
    s.poly([(a, z0), (b, z0), (b + lean, z1), (a + lean, z1)], colour)


# -- Bus Ostschweiz (Wil, Rheintal, Sargans): white, its lower half blue, and the blue ends in stripes
BLUE = '#1478be'


def ost_side(s, T, side):
    s.band(-1, 0.56, BLUE)
    [s.band(z, z + 0.055, BLUE) for z in (0.62, 0.74, 0.86)]
    s.rect(T - 1.1, -1, T + 1, 0.72, BLUE)


def ost_front(f):
    f.poly([(-2, -1), (2, -1), (2, 0.80), (0.75, 0.60), (-0.75, 0.60), (-2, 0.80)], BLUE)


def ost_rear(f):
    f.band(-1, 0.72, BLUE)


OST = dict(base=WHITE, paint=ost_side, front=ost_front, rear=ost_rear, roof='#eef0f1')


@vehicle('bus-ostschweiz', px=42)
def ost(v):
    l = Look(**OST)
    bus(v, 'solo2', l)
    bus(v, 'artic', l)
    bus(v, 'midi', l)
    bus(v, 'solo2', Look(power='electric', **{**OST, 'cap': BLUE}), prefix='e-')


# -- Stadtbus Frauenfeld: white, red from the knee down, a thin dark line between
def frau_side(s, T, side):
    s.band(-1, 0.74, '#e23a2c')
    s.band(0.80, 0.86, '#3a3d42')


@vehicle('bus-frauenfeld', px=44)
def frauenfeld(v):
    bus(
        v,
        'solo2',
        Look(base=WHITE, paint=frau_side, front=low('#e23a2c', 0.86)[1], rear=low('#e23a2c', 0.74)[1], roof='#eceeee'),
    )


# -- Regiobus (Gossau, Herisau): white, orange at the sill and under the windows
@vehicle('bus-regiobus', px=44)
def regiobus(v):
    p, e = low('#ee6322', 0.52)
    l = Look(base=WHITE, paint=p, front=e, rear=e, edge='#ee6322', edge_wide=0.06, roof='#f0f1f1')
    bus(v, 'solo2', l)
    bus(v, 'artic', l)


# -- BLWE (Wattwil): white, two blues below
def blwe_side(s, T, side):
    s.band(-1, 0.84, '#2f74b5')
    s.band(0.66, 0.76, '#8cc3e6')


def blwe_end(f):
    f.band(-1, 0.94, '#2f74b5')
    f.band(0.74, 0.82, '#8cc3e6')


@vehicle('bus-blwe', px=44)
def blwe(v):
    l = Look(base=WHITE, paint=blwe_side, front=blwe_end, rear=blwe_end, roof='#eceeee')
    bus(v, 'solo2', l)
    bus(v, 'artic', l)


# -- Weesen-Amden: silver coaches with a splash of green and blue
def awa_side(s, T, side):
    m = T * 0.5
    for a, b, z, c in (
        (-1.9, 0.5, 1.02, '#7ac143'),
        (-1.2, 1.6, 0.84, '#2f62b5'),
        (-1.7, 1.2, 0.66, '#7ac143'),
        (-0.5, 1.9, 0.50, '#2f62b5'),
    ):
        s.line([(m + a, z), (m + (a + b) / 2, z + 0.03), (m + b, z - 0.02)], 0.17, c, smooth=True)
    s.circle(m + 1.15, 1.12, 0.12, '#f6b221')


@vehicle('bus-amden', px=44)
def amden(v):
    bus(v, 'coach', Look(base='#c6cacd', paint=awa_side, roof='#d5d8da'))


# -- Schneider (Rapperswil, Eschenbach): all white
@vehicle('bus-white', px=42)
def white(v):
    l = Look(base='#f4f5f5', roof='#f0f1f1')
    bus(v, 'solo2', l)
    bus(v, 'artic', l)
    bus(v, 'coach', l)
    bus(v, 'mini', l)


# -- Bamert (Wollerau): the Zimmerberg's white with orange over brown
def bamert_side(s, T, side):
    s.band(-1, 0.80, '#e0602b')
    s.band(-1, 0.46, '#4c2f29')


def bamert_end(f):
    f.band(-1, 0.86, '#e0602b')
    f.band(-1, 0.54, '#4c2f29')


@vehicle('bus-bamert', px=44)
def bamert(v):
    bus(v, 'solo2', Look(base='#f2f0ea', paint=bamert_side, front=bamert_end, rear=bamert_end, roof='#ecebe6'))


# -- Chur: red all over, a white field between the wheels whose ends lean apart, and white round the star
RED = '#e02a22'


def chur_side(s, T, side):
    s.poly(
        [(4.6, 1.3), (5.15, -1), (T - 4.1, -1), (T - 3.5, 1.3)]
        if T < 14
        else [(T - 7.1, 1.3), (T - 6.6, -1), (T - 4.3, -1), (T - 3.7, 1.3)],
        '#f1f2f2',
    )


def chur_front(f):
    f.poly([(-0.62, 1.1), (-0.30, 0.3), (0.30, 0.3), (0.62, 1.1)], '#f1f2f2')


@vehicle('bus-chur', px=42)
def chur(v):
    l = Look(base=RED, paint=chur_side, front=chur_front, roof='#dc4a42')
    bus(v, 'solo2', l)
    bus(v, 'artic', l)
    bus(v, 'mini', l)


# -- Engadin: blue, roof and all; some white with a black glass
ENGADIN = '#1f78c6'


def engadin_side(s, T, side):
    # (the valley's mountains, in paler blues)
    P = (
        [(-1, -1), (-1, 0.6)]
        + [(k * 1.15 - 0.4, (0.62, 0.98, 0.72, 1.04, 0.66, 0.90)[k % 6]) for k in range(1, int(T / 1.15))]
        + [(T - 1.4, -1)]
    )
    s.poly(P, '#5aa7de')


@vehicle('bus-engadin', px=42)
def engadin(v):
    l = Look(base=ENGADIN, paint=engadin_side, front=lambda f: f.rect(-0.7, 0.52, 0.7, 1.0, '#1d2226'), roof='#3585cc')
    bus(v, 'solo2', l)
    bus(v, 'artic', l)
    bus(v, 'midi', l)
    bus(
        v,
        'solo2',
        Look(base=WHITE, front=lambda f: f.rect(-0.7, 0.52, 0.7, 1.0, '#1d2226'), roof='#eceeef', cap=WHITE),
        prefix='w-',
    )


# -- Davos: white over yellow; those of its contractor white, a grey swing low behind the wheels
def davos_side(s, T, side):
    s.band(-1, 0.66, '#f6cd18')


def davos_front(f):
    f.poly(
        [(-2, -1), (2, -1), (2, 0.92), (1.0, 0.86), (0.72, 0.52), (-0.72, 0.52), (-1.0, 0.86), (-2, 0.92)], '#f6cd18'
    )


def kessler_side(s, T, side):
    s.poly(
        [(T - 5.6, 0.95), (T - 4.4, 0.62), (T - 3.9, 0.36), (T - 4.7, 0.52), (T - 5.7, 0.86)], '#a8a29b', smooth=True
    )
    s.poly([(0.2, 0.98), (1.6, 0.72), (2.2, 0.40), (1.1, 0.60), (0.2, 0.86)], '#a8a29b', smooth=True)


@vehicle('bus-davos', px=42)
def davos(v):
    l = Look(base=WHITE, paint=davos_side, front=davos_front, rear=low('#f6cd18', 0.66)[1], roof='#eef0f0')
    bus(v, 'solo2', l)
    bus(v, 'artic', l)
    bus(v, 'solo2', Look(base=WHITE, paint=kessler_side, roof='#eef0f0'), prefix='w-')


# -- Uri: white, a red line that climbs to the front corner, a pale swirl on the glass at the rear
def uri_side(s, T, side):
    s.poly([(3.0, 0.42), (T - 2.0, 0.42), (T + 1, 0.60), (T + 1, 0.80), (T - 2.2, 0.60), (3.0, 0.52)], '#e0382a')


def uri_front(f):
    [f.poly([(k * 1.4, 0.62), (k * 0.70, 0.55), (k * 0.55, 0.62), (k * 1.4, 0.76)], '#e0382a') for k in (-1, 1)]


def uri_after(s, T, side):
    s.line([(0.6, 1.25), (1.6, 1.55), (2.3, 2.1), (2.6, 2.55)], 0.09, '#8d9499', smooth=True)
    s.line([(1.7, 1.3), (2.6, 1.6), (3.2, 2.2), (3.4, 2.55)], 0.06, '#8d9499', smooth=True)


@vehicle('bus-uri', px=44)
def uri(v):
    l = Look(base=WHITE, paint=uri_side, front=uri_front, after=uri_after, roof='#eef0f0')
    bus(v, 'solo2', l)
    bus(v, 'artic', l)


# -- Rottal: white, a red strip along the sill that widens towards the rear
def rottal_side(s, T, side):
    s.poly([(T - 4.6, 0.44), (T - 4.6, 0.58), (5.6, 0.58), (5.6, 0.44)], RED)
    s.poly([(-1, -1), (1.0, -1), (2.5, 0.62), (2.5, 0.74), (0.3, 0.98), (-1, 0.98)], RED)
    s.rect(T - 2.0, 0.44, T - 1.8, 0.58, RED)


@vehicle('bus-rottal', px=42)
def rottal(v):
    l = Look(base=WHITE, paint=rottal_side, rear=lambda f: f.band(-1, 0.55, RED), roof='#f0f1f1')
    bus(v, 'solo2', l)
    bus(v, 'artic', l)
    bus(v, 'solo2', Look(base=WHITE, paint=rottal_side, power='electric', roof='#f0f1f1'), prefix='e-')


# -- Auto AG Rothenburg (Emmen, Sempachersee): white with green below, others with blue
def aagr(colour):
    return Look(
        base=WHITE,
        paint=lambda s, T, side: s.band(-1, 0.46, colour),
        front=lambda f: f.poly(
            [(-2, -1), (2, -1), (2, 0.86), (1.12, 0.80), (0.85, 0.50), (-0.85, 0.50), (-1.12, 0.80), (-2, 0.86)], colour
        ),
        rear=low(colour, 0.6)[1],
        edge=colour,
        edge_wide=0.05,
        roof='#eef0f0',
    )


@vehicle('bus-rothenburg', px=36)
def rothenburg(v):
    g, b = aagr('#138a5a'), aagr('#1f86cf')
    bus(v, 'solo2', g)
    bus(v, 'artic', g)
    bus(v, 'solo2', b, prefix='b-')
    bus(v, 'artic', b, prefix='b-')
