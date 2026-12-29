"""Buses of Ticino, in their operators' colours on the shared body."""

from kit import vehicle
from ._bus import Look, bus

WHITE = '#f2f4f4'

# -- Lugano: white, blue from below with a green line over it, both sinking towards the front
BLUE, GREEN = '#2a59b0', '#74b843'


def tpl_side(s, T, side):
    s.poly([(-1, 0.1), (T + 1, 0.1), (T + 1, 0.60), (T - 1.5, 0.66), (-1, 0.72)], GREEN)
    s.poly([(-1, 0.05), (T + 1, 0.05), (T + 1, 0.50), (T - 1.5, 0.56), (-1, 0.62)], BLUE)


def tpl_end(f):
    f.band(0.1, 0.60, GREEN)
    f.band(0.1, 0.50, BLUE)


@vehicle('bus-tpl', px=42)
def tpl(v):
    k = dict(base=WHITE, paint=tpl_side, front=tpl_end, rear=tpl_end, roof='#eceeee')
    bus(v, 'solo', Look(**k))
    bus(v, 'midi', Look(**k))
    bus(v, 'artic', Look(power='electric', face='hess', **k), prefix='e-')


# -- Locarno: cream over blue
CREAM, FART = '#f3ead0', '#1c63bd'


@vehicle('bus-fart', px=44)
def fart(v):
    k = dict(base=CREAM, roof='#efe9d8', cap=CREAM)
    low = lambda f: f.band(0.1, 0.70, FART)
    bus(v, 'solo', Look(paint=lambda s, T, side: s.band(0.1, 0.70, FART), front=low, rear=low, doors='#d9d0b8', **k))
    # (its newest, the long ones: a lighter blue all the way up to the windows)
    new = '#2a86c4'
    high = lambda f: f.band(0.1, 1.25, new)
    bus(v, 'artic', Look(paint=lambda s, T, side: s.band(0.1, 1.3, new), front=high, rear=high, **k))


# -- Mendrisio: since 2026 white over green with a blue bow at the front wheels and the roof; before, white over orange
LEAF, SKY, ORANGE = '#1fae4b', '#2f86d6', '#ee6a1f'


def amsa_side(s, T, side):
    s.band(0.1, 0.64, LEAF)
    s.poly([(T - 3.95, 0.1), (T - 1.75, 0.1), (T - 1.75, 1.3), (T - 3.35, 1.3)], SKY)


@vehicle('bus-amsa', px=44)
def amsa(v):
    low = lambda c: lambda f: f.band(0.1, 0.62, c)
    bus(
        v,
        'solo',
        Look(base=WHITE, paint=amsa_side, front=low(LEAF), rear=low(LEAF), roof='#e8ebec', cap=SKY, power='electric'),
    )
    bus(
        v,
        'solo',
        Look(
            base=WHITE,
            paint=lambda s, T, side: s.band(0.1, 0.62, ORANGE),
            front=low(ORANGE),
            rear=low(ORANGE),
            roof='#eceeee',
            doors='#d9601c',
        ),
        prefix='old-',
    )


# -- the Blenio valley: white, a green round field behind; white coaches over the pass
@vehicle('bus-blenio', px=44)
def blenio(v):
    bus(v, 'solo2', Look(base=WHITE, after=lambda s, T, side: s.circle(4.95, 1.0, 0.62, '#8cc63f'), roof='#f0f2f2'))
    bus(v, 'coach', Look(base=WHITE, roof='#eceeee'))
