"""Regional buses between Thun, Langenthal, Aarau and Burgdorf in their operators' colours. See bus_regions.py."""

from kit import vehicle, mix
from ._bus import Look, bus
from .bus_regions import WHITE, low

RED = '#dd2a26'


# -- STI (Thun): yellow round black: the corners, the arches, the doors' frames; a dark line along the wall and a dark middle of the face
STI, INK = '#f5cc2b', '#25292d'


def sti_side(s, T, side):
    s.rect(1.2, 0.50, T - 3.4, 0.66, INK)


def sti_front(f):
    f.poly([(-0.98, 0.74), (0.98, 0.74), (1.24, 1.05), (-1.24, 1.05)], INK)
    f.rect(-0.55, 0.50, 0.55, 0.80, INK)


@vehicle('bus-sti', px=42)
def sti(v):
    k = dict(base=STI, paint=sti_side, front=sti_front, doors=STI, roof='#e9d273', cap=STI)
    bus(v, 'solo2', Look(**k))
    bus(v, 'artic', Look(**k))
    bus(v, 'solo2', Look(power='electric', **k), prefix='e-')


# -- Aare Seeland mobil: white, red below, higher at the rear
def asm_side(s, T, side):
    s.poly([(-1, -1), (T + 1, -1), (T + 1, 0.56), (T - 3, 0.50), (3.2, 0.50), (0.2, 1.3), (-1, 1.3)], RED)
    s.poly([(3.45, 0.50), (3.75, 0.50), (0.9, 1.3), (0.45, 1.3)], '#5d6368')


@vehicle('bus-asm', px=44)
def asm(v):
    l = Look(base=WHITE, paint=asm_side, front=low(RED, 0.58)[1], rear=lambda f: f.band(-1, 1.1, RED), roof='#eceeee')
    bus(v, 'solo2', l)
    bus(v, 'artic', l)


# -- Busland (Emmental, BLS): light green face and roof over silver walls
GREEN, SILVER = '#a5cf4c', '#a7adb1'


def busland_front(f):
    f.poly([(-2, -1), (2, -1), (2, 0.72), (1.10, 0.92), (0.78, 0.56), (-0.78, 0.56), (-1.10, 0.92), (-2, 0.72)], SILVER)


def busland_rear(f):
    f.band(-1, 1.6, SILVER)


@vehicle('bus-busland', px=44)
def busland(v):
    l = Look(
        base=GREEN,
        paint=lambda s, T, side: s.rect(-1, -1, T - 0.10, 1.5, SILVER),
        front=busland_front,
        rear=busland_rear,
        cap=GREEN,
        roof='#b4d467',
    )
    bus(v, 'solo2', l)
    bus(v, 'artic', l)


# -- Aarau: white and black, the letters' orange as two small marks
def aarau_side(s, T, side):
    s.rect(T - 5.4, 0.60, T - 4.5, 0.82, '#e5673a')


def aarau_front(f):
    f.rect(-0.2, 0.62, 0.35, 0.80, '#e5673a')


@vehicle('bus-aarau', px=42)
def aarau(v):
    k = dict(base='#f5f6f6', paint=aarau_side, front=aarau_front, roof='#f0f1f1')
    bus(v, 'solo2', Look(power='electric', **k), prefix='e-')
    bus(v, 'artic', Look(**k))
    bus(v, 'solo2', Look(power='hybrid', **k))


# -- Lenzburg: white with small red; the electric ones have a roof from green to blue
def rbl_side(s, T, side):
    s.rect(T - 6.6, 0.58, T - 5.2, 0.80, RED)


def rbl_after(s, T, side):
    s.rect(-1, 2.70, T + 1, 9, '#7cc142', gradient=((0, 0), (T, 0), '#2a86c7', '#86c440'))


@vehicle('bus-lenzburg', px=42)
def lenzburg(v):
    k = dict(base='#f5f6f6', paint=rbl_side, front=lambda f: f.rect(-0.1, 0.66, 0.62, 0.80, RED))
    bus(v, 'solo2', Look(roof='#f0f1f1', **k))
    bus(v, 'artic', Look(roof='#f0f1f1', **k))
    bus(v, 'solo2', Look(power='electric', after=rbl_after, roof='#79bd5a', **k), prefix='e-')


# -- Olten: bright blue, a pale line on the glass
def bogg_after(s, T, side):
    s.line([(1.0, 1.25), (2.6, 1.42), (4.4, 1.95), (5.2, 2.5)], 0.07, '#c9d6de', smooth=True)


@vehicle('bus-olten', px=42)
def olten(v):
    k = dict(base='#3b8fd6', after=bogg_after, cap='#3b8fd6', roof='#e6e9eb')
    bus(v, 'solo2', Look(**k))
    bus(v, 'artic', Look(power='electric', **k), prefix='e-')
    bus(v, 'artic', Look(**k))


# -- AFA (Frutigen, Adelboden): red coaches, silver lines that run out along the wall
def afa_side(s, T, side):
    for k, (a, b) in enumerate(((5.2, 7.6), (3.4, 8.8), (2.6, 8.3), (4.2, 7.2))):
        s.rect(a, 0.50 + k * 0.15, b, 0.55 + k * 0.15, '#cfd2d4')


@vehicle('bus-adelboden', px=42)
def adelboden(v):
    l = Look(base='#d9322c', paint=afa_side, roof='#d5564f')
    bus(v, 'coach', l)
    bus(v, 'solo2', l)
