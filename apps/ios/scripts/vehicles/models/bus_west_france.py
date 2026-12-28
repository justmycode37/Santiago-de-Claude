"""Buses of the French side of the border, in their networks' colours on the shared body."""

from kit import vehicle
from ._bus import Look, bus

WHITE = '#f3f5f5'

# -- Annecy: white over light blue, leaves of three colours
SIBRA = '#35a3df'


def leaf(s, x, z, l, colour, up=0.45):
    s.path(
        f'M {x} {z} Q {x + l * 0.2} {z + l * up} {x + l} {z + l * up} Q {x + l * 0.75} {z - l * 0.05} {x} {z} Z', colour
    )


def sibra_side(s, T, side):
    s.band(0.1, 0.52, SIBRA)
    [
        leaf(s, x, z, l, c)
        for x, z, l, c in (
            (T - 5.6, 0.62, 0.9, '#7fbf3f'),
            (T - 4.9, 0.56, 0.8, '#2f7fc4'),
            (T - 6.4, 0.60, 0.8, '#f0932b'),
            (0.9, 0.58, 0.9, '#7fbf3f'),
        )
    ]


def sibra_front(f):
    f.band(0.1, 0.48, SIBRA)
    leaf(f, -0.66, 0.56, 0.50, '#7fbf3f')
    leaf(f, 0.30, 0.54, 0.42, '#f0932b')


@vehicle('bus-sibra', px=44)
def sibra(v):
    look = Look(
        base=WHITE, paint=sibra_side, front=sibra_front, rear=lambda f: f.band(0.1, 0.52, SIBRA), roof='#eceeee'
    )
    bus(v, 'solo', look)
    bus(v, 'artic', look)


# -- Evian: white, a green line that rises to the rear
@vehicle('bus-evian', px=44)
def evian(v):
    bus(
        v,
        'solo',
        Look(
            base=WHITE,
            paint=lambda s, T, side: s.poly([(-1, 0.42), (T - 1, 0.34), (T - 1, 0.40), (-1, 0.62)], '#1f8a5b'),
            rear=lambda f: f.band(0.42, 0.60, '#1f8a5b'),
            roof='#eceeee',
        ),
    )


# -- Saint-Louis near Basel: blue
@vehicle('bus-distribus', px=44)
def distribus(v):
    bus(v, 'solo', Look(base='#2482cf', cap='#2482cf', roof='#e6e9ec'))


# -- the coaches of the region Auvergne-Rhône-Alpes: white, two light blue fields under the windows and a pale blue face
@vehicle('bus-region', px=44)
def region(v):
    def side(s, T, side_):
        s.poly([(T - 2.9, 0.1), (T + 1, 0.1), (T + 1, 1.75), (T - 2.2, 1.75)], '#b5dcf0')
        s.poly([(-1, 1.18), (1.9, 1.18), (2.4, 1.75), (-1, 1.75)], '#1f9ddb')
        s.poly([(T - 6.3, 1.18), (T - 1.7, 1.18), (T - 2.0, 1.75), (T - 5.8, 1.75)], '#1f9ddb')

    bus(v, 'coach', Look(base=WHITE, paint=side, front=lambda f: f.band(0.1, 1.4, '#8ccaea'), roof='#eef1f2'))
