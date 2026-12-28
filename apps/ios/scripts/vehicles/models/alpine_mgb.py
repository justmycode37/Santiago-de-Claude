"""Matterhorn Gotthard Bahn: Orion, Komet, the Zermatt shuttle, HGe 4/4 II, Deh 4/4 and coaches, Glacier Express; and Gornergratbahn and the Furka steam railway."""

import numpy as np
from kit import vehicle, Nose
from kit import shape as S
from .alpine_parts import *

RED, WHITE, PANE, YELLOW, SILVER = '#dc1a1e', '#eceeee', '#1d2328', '#f4b912', '#b9bec1'


def panes(c, *spans, z=(1.65, 2.65), first=()):
    for i, (a, b, n) in enumerate(spans):
        c.side.rect(a - 0.05, z[0] - 0.05, b + 0.05, z[1] + 0.05, BLACK, r=0.1)
        c.side.windows(a, b, *z, count=n, gap=0.07, frame=0, r=0.06)
        if i in first:
            c.side.rect(a, z[1] + 0.09, b, z[1] + 0.2, YELLOW)


def slashes(s, x, z0, z1, n=4, lean=0.5, step=0.42, wide=0.055):
    """The railway's sign: a few thin white lines, all leaning the same way."""
    for i in range(n):
        s.line([(x + i * step, z0 + i * 0.05), (x + i * step + lean * (1 - i * 0.12), z1)], wide, WHITE)


# -- Orion, ABeh 8/12: 56.6 m, three cars, since 2023
OZ, OH = 0.36, 3.70
ORION = [
    (1.12, OZ),
    (1.27, 0.46, 0.08),
    (1.325, 0.95, 0.2),
    (1.325, 2.88, 0.2),
    (1.22, 3.1, 0.15),
    (0.84, 3.58, 0.12),
    (0, OH),
]


def orion_paint(c):
    s = c.side
    s.fill(RED)
    s.band(0, 1.0, WHITE)
    s.band(0, 0.44, DARK)
    c.roof.fill(RED)
    for a in np.arange(1.6, c.length - 4, 3.2):
        c.roof.rect(a, -0.62, a + 2.2, 0.62, '#c4c9cc', r=0.05)
        c.roof.rect(a + 0.5, -0.45, a + 1.7, 0.45, '#8c9297', r=0.04)


@vehicle('mgb-orion', px=39)
def orion(v):
    c = v.car('end', 18.6, 2.65, OH, OZ)
    L = c.length
    orion_paint(c)
    s = c.side
    panes(c, (1.2, 5.5, 3), (10.6, 14.9, 3), first=(1,))
    s.window(6.0, 1.3, 6.7, 2.65)
    s.window(9.4, 1.5, 10.1, 2.65)
    doors(c, (8.0,), 0.42, 2.6, 1.4, '#dfe2e3', pane=(0.75, 0.2), side=0.2)
    slashes(s, 11.6, 0.95, 1.52)
    s.window(L - 3.1, 1.4, L - 2.72, 2.68, r=0.08)
    s.poly(
        [
            (L - 2.32, 1.5, 0.1),
            (L - 1.0, 1.2, 0.12),
            (L - 0.72, 1.55, 0.12),
            (L - 1.25, 2.78, 0.14),
            (L - 2.32, 2.78, 0.1),
        ],
        BLACK,
    )
    s.poly(
        [
            (L - 2.25, 1.6, 0.08),
            (L - 1.1, 1.36, 0.1),
            (L - 0.86, 1.62, 0.1),
            (L - 1.32, 2.7, 0.1),
            (L - 2.25, 2.7, 0.08),
        ],
        PANE,
        glass=1,
    )
    f = c.front
    f.fill(RED)
    f.band(0, 0.92, WHITE)
    f.band(0, 0.46, DARK)
    f.poly(
        [
            (-0.88, 1.26, 0.12),
            (0.88, 1.26, 0.12),
            (1.06, 1.75, 0.1),
            (1.1, 2.75, 0.3),
            (0.86, 3.42, 0.3),
            (-0.86, 3.42, 0.3),
            (-1.1, 2.75, 0.3),
            (-1.06, 1.75, 0.1),
        ],
        BLACK,
    )
    f.poly([(-0.95, 1.72, 0.14), (0.95, 1.72, 0.14), (1.0, 2.82, 0.12), (-1.0, 2.82, 0.12)], PANE, glass=1)
    f.rect(-0.45, 2.98, 0.45, 3.14, '#f2a63a', r=0.02)
    c.body(
        ORION,
        nose=Nose(
            top=[(0, 1.15), (0.1, 1.5), (0.7, 2.75), (1.05, 3.3), (1.7, OH)],
            low=[(0, 0.52), (0.45, OZ)],
            wide=[(0, 0.77), (0.12, 0.84), (0.6, 0.95), (1.3, 1)],
        ),
        roof_from=0.82,
        front_from=0.5,
        n=3,
    )
    c.lamps([(0.76, 1.47)], bar=(0.32, 0.1))
    c.lamps([(0, 3.3)], bar=(0.28, 0.06))
    c.coupler(0.72, out=0.45)
    c.under(L - 1.5, L - 0.1, wide=2.1, z=0.14)
    bogies(c, 2.7, L - 3.2, base=2.4, wheel=0.79)
    c.under(4.7, L - 5.2, z=0.3)
    c.gear(5.2, 8.0, 1.3, 0.14, z=OH - 0.03, colour='#aeb4b8')
    c = v.car('mid', 17.1, 2.65, OH, OZ)
    orion_paint(c)
    panes(c, (1.2, 5.0, 3), (12.0, 15.9, 3))
    c.side.window(8.6, 1.3, 9.9, 2.65)
    c.side.window(10.3, 1.3, 11.5, 2.65)
    doors(c, (7.0,), 0.42, 2.6, 1.4, '#dfe2e3', pane=(0.75, 0.2), side=0.2)
    slashes(c.side, 12.4, 0.95, 1.52)
    c.body(ORION)
    bogies(c, 2.3, 14.8, wheel=0.79)
    c.under(4.1, 13.0, z=0.3)
    c.gear(6.8, 10.0, 1.3, 0.14, z=OH - 0.03, colour='#aeb4b8')
    c.pantograph(13.6, z=OH + 0.12, reach=WIRE)
    c.pantograph(3.4, up=False, ahead=False, z=OH + 0.12)


# -- Komet, ABDeh 4/8 (56.7 m) and 4/10 (74.7 m), and the shuttle BDSeh 4/8 (52 m): an upright front, a steep red shoulder, panes in it where the floor is high
KZ, KH = 0.36, 3.72
KOMET = [(1.12, KZ), (1.28, 0.46, 0.06), (1.325, 0.9, 0.2), (1.325, 2.94, 0.1), (0.98, 3.54, 0.12), (0, KH)]


def komet_paint(c):
    s = c.side
    s.fill(RED)
    s.band(0.66, 1.62, WHITE)
    s.band(0, 0.42, DARK)
    s.band(2.94, 3.04, WHITE)
    c.roof.fill('#c9c3c2')
    c.roof.rect(-1, -2, c.length + 1, -0.86, RED)
    c.roof.rect(-1, 0.86, c.length + 1, 2, RED)


def panorama(c, a, b, n):
    panes(c, (a, b, n), z=(1.72, 2.8))
    c.side.rect(a - 0.04, 3.1, b + 0.04, 3.46, BLACK, r=0.05)
    c.side.windows(a, b, 3.13, 3.43, count=n, gap=0.09, frame=0, r=0.04)


def komet_front(c, split=False):
    f, s, L = c.front, c.side, c.length
    f.fill(RED)
    f.poly([(-2, 0.62), (2, 0.62), (2, 1.62), (0.9, 1.4), (0, 1.3), (-0.9, 1.4), (-2, 1.62)], WHITE)
    f.band(0, 0.62, RED)
    f.band(0, 0.5, '#54595e')
    f.rect(-2, 2.96, 2, 3.05, WHITE)
    if split:
        [f.window(a, 1.75, b, 2.84, r=0.12, frame=0.05) for a, b in ((-1.06, -0.04), (0.04, 1.06))]
    else:
        f.poly([(-1.05, 1.6, 0.14), (1.05, 1.6, 0.14), (1.1, 2.88, 0.1), (-1.1, 2.88, 0.1)], BLACK)
        f.poly([(-0.98, 1.68, 0.12), (0.98, 1.68, 0.12), (1.02, 2.55, 0.04), (-1.02, 2.55, 0.04)], PANE, glass=1)
        f.rect(-0.42, 2.62, 0.42, 2.78, '#a9b83a', r=0.02)
    for q, l in ((0.1, 0.2), (0.45, 0.3), (0.8, 0.3)):
        f.line([(q - 0.1, 1.42), (q + l - 0.1, 1.42 + l * 0.8)], 0.05, WHITE)
    s.poly([(L - 1.9, 1.35, 0.08), (L - 0.42, 1.35, 0.08), (L - 0.74, 2.82, 0.08), (L - 1.9, 2.82, 0.08)], BLACK)
    s.poly(
        [(L - 1.83, 1.62, 0.06), (L - 0.58, 1.62, 0.06), (L - 0.82, 2.75, 0.06), (L - 1.83, 2.75, 0.06)], PANE, glass=1
    )
    s.window(L - 2.6, 1.4, L - 2.2, 2.75, r=0.06)
    c.roof.rect(L - 1.8, -2, L + 1, 2, RED)
    c.body(
        KOMET,
        nose=Nose(
            top=[(0, 1.3), (0.06, 1.5), (0.5, 2.9), (0.75, 3.12), (1.7, KH)],
            low=[(0, 0.5), (0.3, KZ)],
            wide=[(0, 0.86), (0.12, 0.93), (0.55, 1)],
            rings=8,
        ),
        roof_from=0.85,
        n=3,
        front_from=0.45,
    )
    c.lamps([(0.84, 1.04), (0.62, 1.04)] if not split else [(0.84, 1.42)], r=0.07)
    c.lamps([(0, 3.26)], bar=(0.22, 0.09))
    c.coupler(0.72, out=0.4)
    c.under(L - 1.3, L - 0.15, wide=2.2, z=0.14, colour='#54595e')


KDOOR = '#e6e8e8'


@vehicle('mgb-komet', px=39)
def komet(v):
    # The end with a panoramic part behind its cab, and the one that carries luggage and the pantograph.
    c = v.car('a', 18.2, 2.65, KH, KZ)
    komet_paint(c)
    panorama(c, 10.0, 15.2, 4)
    panes(c, (3.9, 9.4, 4), z=(1.28, 2.7))
    doors(c, (2.4,), 0.42, 2.66, 1.6, KDOOR, pane=(0.85, 0.2), side=0.18)
    komet_front(c)
    bogies(c, 1.9, 15.2, base=1.8, wheel=0.69)
    c.under(3.6, 13.2, z=0.28)
    hatches(c, [(4.0, 6.6)], light='#b9b4b3')
    c = v.car('b', 18.4, 2.65, KH, KZ)
    komet_paint(c)
    panes(c, (4.2, 10.6, 5), (11.2, 12.2, 1), z=(1.28, 2.7))
    doors(c, (2.6,), 0.42, 2.66, 1.6, KDOOR, pane=(0.85, 0.2), side=0.18)
    doors(c, (13.9,), 0.7, 2.66, 1.5, RED, pane=(1.2, 0.25), side=0.16)
    komet_front(c)
    bogies(c, 1.9, 15.4, base=1.8, wheel=0.69)
    c.under(3.6, 13.4, z=0.28)
    c.gear(5.0, 8.6, 1.3, 0.12, z=KH - 0.03)
    c.pantograph(13.6, z=KH + 0.12, reach=WIRE)
    c = v.car('high', 17.6, 2.65, KH, KZ)
    komet_paint(c)
    panorama(c, 1.3, 16.3, 9)
    c.body(KOMET)
    bogies(c, 2.6, 15.0, base=2.54, wheel=0.8)
    c.under(4.8, 12.8, z=0.28)
    c.gear(6.4, 11.2, 1.3, 0.16, z=KH - 0.03)
    c = v.car('low', 17.6, 2.65, KH, KZ)
    komet_paint(c)
    panorama(c, 11.0, 16.4, 4)
    panes(c, (4.0, 10.4, 4), z=(1.28, 2.7))
    doors(c, (2.4,), 0.42, 2.66, 1.6, KDOOR, pane=(0.85, 0.2), side=0.18)
    c.body(KOMET)
    bogies(c, 1.9, 15.4, base=1.8, wheel=0.69)
    c.under(3.6, 13.6, z=0.28)
    hatches(c, [(5.0, 7.6)], light='#b9b4b3')


@vehicle('mgb-shuttle', px=39)
def shuttle(v):
    """Täsch–Zermatt: wide doors for luggage trolleys in both ends, a panoramic motor car between them."""
    for name, pan in (('end', False), ('pan', True)):
        c = v.car(name, 16.9, 2.65, KH, KZ)
        komet_paint(c)
        panes(c, (3.7, 6.4, 2), (8.9, 11.6, 2), z=(1.28, 2.7))
        doors(c, (2.3, 7.6, 12.8), 0.42, 2.66, 1.7, KDOOR, pane=(0.85, 0.2), side=0.18)
        komet_front(c)
        bogies(c, 2.0, 14.4, base=1.8, wheel=0.69)
        c.under(3.7, 12.4, z=0.28)
        c.gear(4.6, 7.2, 1.3, 0.12, z=KH - 0.03)
        if pan:
            c.pantograph(12.6, z=KH + 0.12, reach=WIRE)
    c = v.car('mid', 16.0, 2.65, KH, KZ)
    komet_paint(c)
    panorama(c, 1.2, 14.8, 8)
    c.body(KOMET)
    bogies(c, 2.6, 13.4, base=2.54, wheel=0.8)
    c.under(4.8, 11.2, z=0.28)
    c.gear(5.6, 10.2, 1.3, 0.16, z=KH - 0.03)


# -- HGe 4/4 II: MGB 101–108 (with the Glacier Express) and Zentralbahn's 101 961–968
def hge(v, id_red=RED, lines=True, edge='#8d9398', low='#54595e', chin='#54595e'):
    """`low`: the lowest band of its sides, `chin`: that of its fronts."""
    H, Z = 3.72, 0.5
    c = v.car('loco', 13.9, 2.68, H, Z)
    L = c.length
    s = c.side
    s.fill(id_red)
    s.band(0, 1.12, low)
    s.band(0, 0.62, '#54595e')
    s.band(3.04, 9, edge)
    c.roof.fill('#999fa3')
    for i in range(9):
        s.rect(3.0, 1.35 + i * 0.18, L - 3.0, 1.37 + i * 0.18, '#a91116')
    for i in range(6):
        s.rect(2.9 + i * 1.37, 3.1, 4.13 + i * 1.37, 3.42, '#44494d', r=0.02)
    for X in (lambda x: x, lambda x: L - x):
        a, b = sorted((X(0.75), X(1.45)))
        s.window(a, 1.95, b, 2.8, r=0.05, frame=0.05, rim='#c5c9cc')
        a, b = sorted((X(1.95), X(2.5)))
        s.rect(a, 0.8, b, 2.85, '#b5141a', r=0.05)
        s.window(a + 0.1, 1.9, b - 0.1, 2.7, r=0.05, frame=0)
    if lines:
        slashes(s, 3.6, 1.4, 2.8, n=5, lean=0.8, step=0.45, wide=0.07)
    for f in (c.front, c.rear):
        f.fill(id_red)
        f.band(0, 1.1, chin)
        f.band(0, 0.6, '#54595e')
        f.rect(-2, 3.06, 2, 4, '#b4b9bc' if lines else edge)
        lines or f.band(1.92, 2.96, edge)
        f.window(-1.04, 2.0, 0.22, 2.88, r=0.1, frame=0.05, rim='#c5c9cc')
        f.window(0.38, 2.0, 1.04, 2.88, r=0.1, frame=0.05, rim='#c5c9cc')
        if lines:
            [f.line([(q, 1.5), (q + 0.35, 1.9)], 0.05, WHITE) for q in (-0.6, -0.2, 0.2)]
        [f.rect(q * 0.86 - 0.19, 1.2, q * 0.86 + 0.19, 1.44, BLACK, r=0.04) for q in (-1, 1)]
    n = Nose(
        top=[(0, 1.75), (0.08, 1.92), (0.46, 3.0), (0.62, 3.2), (1.2, H)],
        low=[(0, 0.62), (0.2, Z)],
        wide=[(0, 0.88), (0.12, 0.95), (0.5, 1)],
        rings=5,
    )
    c.body(
        [(1.16, Z, 0), (1.34, 0.6, 0), (1.34, 2.98, 0.08), (1.06, 3.5, 0), (0.8, 3.62, 0), (0, H)],
        nose=n,
        tail=n,
        n=2,
        roof_from=0.86,
    )
    for f in (True, False):
        c.lamps([(0.86, 1.32)], bar=(0.28, 0.14), front=f)
        c.lamps([(0, 3.22)], bar=(0.2, 0.12), front=f)
        c.coupler(0.72, out=0.4, front=f, size=0.32)
    bogies(c, 3.2, L - 3.2, base=2.9, wheel=1.03)
    c.under(0.4, 1.3, wide=2.3, z=0.14, colour='#54595e')
    c.under(L - 1.3, L - 0.4, wide=2.3, z=0.14, colour='#54595e')
    c.under(5.6, L - 5.6, z=0.3)
    c.gear(4.2, 6.6, 1.3, 0.2, z=H - 0.04, colour='#858b90')
    c.gear(7.3, 9.4, 1.3, 0.2, z=H - 0.04, colour='#a7adb1')
    c.pantograph(2.7, up=False, ahead=False, z=H + 0.14)
    c.pantograph(L - 2.8, ahead=False, z=H + 0.14, reach=WIRE)


@vehicle('mgb-hge', px=44)
def hge_mgb(v):
    hge(v)


# -- Glacier Express (RhB and MGB alike): pale panoramic coaches with red ends and roofs, a red one with the kitchen
@vehicle('mgb-gex', px=40)
def gex(v):
    PALE, H, Z = '#dbe6ea', 3.62, 0.42
    P = [(1.18, Z), (1.325, 0.55, 0.06), (1.325, 2.62, 0.35), (1.1, 3.3, 0.3), (0.72, 3.56, 0.2), (0, H)]
    for name, first in (('a', True), ('b', False), ('kitchen', None)):
        c = v.car(name, 17.8, 2.65, H, Z)
        L = c.length
        s = c.side
        s.fill(RED)
        c.roof.fill('#c5161b')
        s.band(0, 0.52, '#7d1014')
        gangway(c, RED, True, True)
        if first is None:
            s.band(2.98, 3.03, WHITE)
            [s.window(a, 1.75, a + 1.35, 2.35, r=0.08) for a in (4.2, 7.0, 9.8, 12.6)]
            doors(c, (0.85, L - 0.85), 0.55, 2.8, 0.86, RED, leaves=1, pane=(1.2, 0.3), side=0.18)
        else:
            s.poly([(1.9, 0.52), (L - 1.3, 0.52), (L - 2.2, 3.0), (1.0 + 1.8, 3.0)], PALE)
            n = 7
            s.rect(2.0, 1.42, L - 2.0, 3.36, BLACK, r=0.18)
            for i in range(n):
                a, b = 2.06 + i * 1.965, 2.06 + (i + 1) * 1.965 - 0.09
                s.window(a, 1.48, b, 2.72, r=0.1, frame=0)
                s.window(a, 2.8, b, 3.3, r=0.08, frame=0)
            if first:
                s.rect(2.0, 1.28, L - 2.0, 1.36, YELLOW)
            doors(c, (0.85, L - 0.85), 0.55, 2.8, 0.86, RED, leaves=1, pane=(1.2, 0.3), side=0.18)
        c.body(P, roof_from=0.86)
        bogies(c, 2.5, L - 2.5, base=1.8, wheel=0.69)
        c.under(4.5, L - 4.5, z=0.32, wide=2.3)
        for a in (2.4, 7.6, 12.8) if first is None else (7.3,):
            c.gear(
                a,
                a + (1.4 if first is None else 3.2),
                1.2,
                0.16,
                z=H - 0.03,
                colour='#b3151a' if first is None else '#b7bcbf',
            )
        c.roof.rect(L / 2 - 3.6, -0.75, L / 2 + 3.6, 0.75, '#b01318', r=0.05)


# -- Push-pull trains until all Orions are there: Deh 4/4, coaches, a driving trailer
@vehicle('mgb-coach', px=40)
def coaches(v):
    for name, first in (('b', False), ('a', True)):
        H, Z = 3.5, 0.5
        c = v.car(name, 17.3, 2.65, H, Z)
        L = c.length
        s = c.side
        s.fill(RED)
        s.band(0.62, 1.55, WHITE)
        s.band(0, 0.62, DARK)
        s.band(2.98, 9, '#aeb3b6')
        c.roof.fill('#a6abaf')
        n, p = (7, 1.93) if first else (8, 1.7)
        a = (L - n * p) / 2
        for i in range(n):
            s.window(a + i * p + 0.15, 1.75, a + (i + 1) * p - 0.15, 2.7, r=0.09, frame=0.05, rim='#c5c9cc')
        if first:
            s.rect(a, 2.82, L - a, 2.91, YELLOW)
        doors(c, (0.95, L - 0.95), 0.55, 2.75, 0.95, KDOOR, leaves=2, pane=(1.0, 0.25), side=0.1)
        gangway(c, RED, True, True)
        c.body([(1.2, Z), (1.325, 0.6, 0.06), (1.325, 2.88, 0.25), (1.1, 3.26, 0.25), (0.6, 3.46, 0.2), (0, H)], n=3)
        bogies(c, 2.5, L - 2.5, base=1.8)
        c.under(4.4, L - 4.4, z=0.42, wide=1.9)
        [c.gear(q, q + 0.4, 0.45, 0.1, z=H - 0.03, colour='#969ca0') for q in (2.6, 6.6, 10.6, 14.6)]
    for name, L, motor in (('bdt', 17.6, False), ('deh', 15.0, True)):
        c = v.car(name, L, 2.65, KH, KZ)
        komet_paint(c)
        s = c.side
        doors(c, (L - 4.4, L - 6.8), 0.7, 2.7, 1.5, KDOOR, pane=(1.1, 0.25), side=0.16)
        s.windows(1.2, L - 8.4, 1.72, 2.66, count=4 if not motor else 3, gap=0.45, frame=0.05, rim='#c5c9cc')
        gangway(c, RED)
        komet_front(c, split=True)
        bogies(c, 2.6, L - 3.4, base=1.8 if not motor else 2.6, wheel=0.74 if not motor else 0.9)
        c.under(4.6, L - 5.4, z=0.32)
        if motor:
            c.gear(1.2, 6.0, 1.5, 0.24, z=KH - 0.04, colour='#8b9196')
            c.pantograph(L - 3.6, z=KH + 0.14, reach=WIRE)
        else:
            c.gear(L - 6.5, L - 4.2, 1.2, 0.2, z=KH - 0.04)


# -- Gornergratbahn: Polaris (Bhe 4/6 3091–3095) and the twin cars before it (Bhe 4/6 3081–3084, Bhe 4/8)
ORANGE, GREY = '#d9431f', '#5b6064'


@vehicle('mgb-ggb-polaris', px=44)
def polaris(v):
    H, Z = 3.62, 0.4
    c = v.car('half', 14.2, 2.65, H, Z)
    L = c.length
    s = c.side
    s.fill(ORANGE)
    s.band(0, 0.72, GREY)
    c.roof.fill('#33383b')
    # One long dark window in a silver line, the doors in it.
    s.rect(0.35, 1.12, L - 2.35, 2.98, '#c9cdd0', r=0.16)
    s.rect(0.42, 1.19, L - 2.42, 2.91, BLACK, r=0.12)
    s.windows(0.6, 3.1, 1.5, 2.78, count=2, gap=0.08, frame=0, r=0.05)
    s.windows(5.0, 11.6, 1.5, 2.78, count=5, gap=0.08, frame=0, r=0.05)
    s.rect(3.2, 0.5, 4.9, 2.91, '#2a2f33', r=0.05)
    doors(c, (4.05,), 0.5, 2.86, 1.5, '#2a2f33', pane=(0.55, 0.15), side=0.08)
    s.poly([(L - 2.1, 1.62, 0.05), (L + 1, 1.62), (L + 1, 2.98), (L - 2.1, 2.98, 0.05)], BLACK)
    s.poly(
        [(L - 1.95, 1.72, 0.05), (L - 1.05, 1.72, 0.05), (L - 1.05, 2.85, 0.05), (L - 1.95, 2.85, 0.05)], PANE, glass=1
    )
    s.poly([(L - 1.6, 0), (L + 1, 0), (L + 1, 1.0), (L - 1.0, 1.0)], GREY)
    f = c.front
    f.fill(ORANGE)
    f.band(0, 0.95, GREY)
    f.rect(-2, 1.62, 2, 2.98, BLACK)
    f.poly([(-0.62, 1.05, 0.2), (0.62, 1.05, 0.2), (0.7, 3.04, 0.2), (-0.7, 3.04, 0.2)], '#cdd1d3')
    f.poly([(-0.52, 1.15, 0.14), (0.52, 1.15, 0.14), (0.6, 2.94, 0.14), (-0.6, 2.94, 0.14)], PANE, glass=1)
    f.rect(-0.72, 3.14, 0.72, 3.4, BLACK, r=0.04)
    f.rect(-0.42, 3.2, 0.42, 3.34, '#e8621e', r=0.02)
    c.body(
        [
            (1.14, Z),
            (1.28, 0.5, 0.06),
            (1.325, 1.0, 0.2),
            (1.325, 2.9, 0.2),
            (1.16, 3.3, 0.12),
            (1.0, 3.5, 0.08),
            (0, H),
        ],
        nose=Nose(
            top=[(0, 2.4), (0.14, 3.06), (0.3, 3.45), (0.7, H)],
            low=[(0, 0.95), (0.25, 0.7), (0.6, Z)],
            wide=[(0, 0.56), (0.35, 0.78), (0.9, 0.96), (1.3, 1)],
        ),
        roof_from=0.8,
        front_from=0.35,
        n=3,
    )
    c.lamps([(0.86, 1.32)], bar=(0.1, 0.34))
    c.coupler(0.62, out=0.4)
    bogies(c, L - 3.2, base=2.6, wheel=0.75)
    bogies(c, 0.9, base=1.6, wheel=0.75)
    c.under(2.4, L - 5.2, z=0.26)
    # Its roof is open: brake resistors, converters with yellow lids, two bows for the two wires.
    c.gear(0.6, 2.6, 1.6, 0.24, colour='#777d81')
    c.gear(3.0, 4.4, 1.6, 0.24, colour='#d9b13a')
    c.gear(4.8, 7.4, 1.6, 0.28, colour='#53595d')
    c.pantograph(9.2, z=H + 0.14, reach=4.9, wide=1.3)


@vehicle('mgb-ggb-twin', px=44)
def twin(v):
    H, Z = 3.6, 0.45
    c = v.car('half', 14.0, 2.65, H, Z)
    L = c.length
    s = c.side
    s.fill(ORANGE)
    s.band(0, 0.62, GREY)
    s.band(2.98, 9, '#d3d6d7')
    c.roof.fill('#c6cacc')
    s.windows(0.8, 5.4, 1.6, 2.7, count=4, gap=0.18, frame=0.04)
    s.windows(7.3, L - 2.5, 1.6, 2.7, count=4, gap=0.18, frame=0.04)
    doors(c, (6.35,), 0.55, 2.8, 1.35, '#d8dbdc', pane=(0.8, 0.2), side=0.16)
    s.window(L - 1.95, 1.65, L - 0.85, 2.72, r=0.08)
    f = c.front
    f.fill(ORANGE)
    f.band(0, 0.62, GREY)
    f.rect(-2, 3.0, 2, 4, '#d3d6d7')
    f.window(-1.05, 1.72, 1.05, 2.82, r=0.12, frame=0.06)
    f.rect(-1.25, 1.18, 1.25, 1.42, BLACK, r=0.1)
    c.body(
        [(1.16, Z), (1.325, 0.55, 0.06), (1.325, 2.88, 0.15), (1.12, 3.3, 0.2), (0.7, 3.52, 0.15), (0, H)],
        nose=Nose(
            top=[(0, 1.6), (0.35, 2.85), (0.55, 3.2), (1.1, H)],
            low=[(0, 0.6), (0.2, Z)],
            wide=[(0, 0.88), (0.12, 0.94), (0.5, 1)],
        ),
        roof_from=0.82,
        n=3,
    )
    c.lamps([(0.98, 1.3), (0.72, 1.3)], r=0.09)
    c.lamps([(0, 3.1)], r=0.09)
    c.coupler(0.65, out=0.4)
    bogies(c, L - 3.0, base=2.6, wheel=0.75)
    bogies(c, 1.2, base=1.8, wheel=0.75)
    c.under(3.0, L - 4.8, z=0.28)
    c.gear(1.0, 4.4, 1.5, 0.24, colour='#e2e4e5')
    c.pantograph(8.2, z=H + 0.14, reach=4.9, wide=1.3)


# -- Dampfbahn Furka-Bergstrecke: HG 3/4 of 1913 and old coaches
def rounds(c, at, r, axis, side, n, thick, colour, lods=(0, 1), **k):
    """Something round: with n corners near, with half of them further away."""
    for l in lods:
        P, F = S.disc(at, r, axis, side, n if l == 0 else n // 2, thick)
        c.add(P, F, colour, lods=(l,), **k)


def pipe(c, x0, x1, r, z, colour, n=14, y=0.0, lods=(0, 1)):
    rounds(c, (x1, y, z), r, 'x', 1, n, x1 - x0, colour, lods, gloss=0.2)


def post(c, x, r, z0, z1, colour, n=12, lods=(0, 1), y=0.0):
    rounds(c, (x, y, z1), r, 'z', 1, n, z1 - z0, colour, lods)


@vehicle('mgb-dfb', px=44)
def furka(v):
    IRON, GREEN, BRASS = '#22262a', '#2c4a38', '#b58a3c'
    H, Z = 3.55, 0.95
    # The body is only the cab with the tanks before it; boiler, chimney and wheels stand on their own.
    c = v.car('loco', 8.3, 2.55, H, 0.8)
    L = c.length
    s = c.side
    s.fill(GREEN)
    s.band(0, 1.0, IRON)
    s.band(3.2, 9, IRON)
    c.roof.fill(IRON)
    c.front.fill(IRON)
    c.rear.fill(GREEN)
    c.rear.band(0, 1.0, IRON)
    c.rear.band(3.2, 9, IRON)
    s.window(0.75, 2.2, 1.65, 3.0, r=0.06, frame=0.05, rim=BRASS)
    [c.rear.window(a, 2.35, a + 0.5, 2.95, r=0.2, frame=0.05, rim=BRASS) for a in (-0.85, 0.35)]
    for x0, x1, y, z0, z1, lid in ((0.0, 2.3, 1.27, 0.95, 3.3, 0), (2.3, 5.3, 1.27, 1.1, 2.2, 0)):
        for sy in (0,):
            P, F = S.box(x0, x1, -y, y, z0, z1, 0.05, foot=True)
            c.painted(P, F, roof_from=0.7)
    P, F = S.box(-0.12, 2.6, -1.38, 1.38, 3.28, 3.42, 0.08, foot=True)
    c.add(P, F, IRON, lods=(0, 1))
    P, F = S.box(0, L, -1.1, 1.1, 0.82, 1.0, 0)
    c.add(P, F, IRON, lods=(0, 1))
    pipe(c, 2.3, L - 0.35, 0.66, 2.1, IRON, 18)
    pipe(c, L - 0.4, L - 0.3, 0.6, 2.1, '#34393d', 18, lods=(0,))
    [pipe(c, x, x + 0.06, 0.675, 2.1, BRASS, 18, lods=(0,)) for x in (5.45, 6.7)]
    post(c, L - 0.95, 0.2, 2.6, 3.45, IRON)
    post(c, L - 0.95, 0.29, 3.42, 3.6, IRON)
    post(c, 5.9, 0.33, 2.6, 3.12, '#2b3034')
    post(c, 4.6, 0.26, 2.6, 3.1, '#2b3034')
    for sy in (-1, 1):
        P, F = S.box(L - 1.55, L - 0.35, sy * 1.0 - 0.24, sy * 1.0 + 0.24, 0.55, 1.15, 0.06, foot=True)
        c.add(P, F, IRON, lods=(0, 1))
        P, F = S.bar((2.2, sy * 0.8, 0.45), (6.6, sy * 0.8, 0.5), 0.09)
        c.add(P, F, '#a9adb0')
        for x, r in ((2.1, 0.455), (3.75, 0.455), (5.4, 0.455), (7.1, 0.3)):
            rounds(c, (x, sy * 0.62, r), r, 'y', sy, 16, 0.13, '#3a3f43')
            P, F = S.disc((x, sy * 0.63, r), r * 0.45, 'y', sy, 10)
            c.add(P, F, '#8b2f2a')
    for y, z in ((0.75, 1.25), (-0.75, 1.25), (0, 2.85)):
        P, F = S.disc((L - 0.02 if y else L - 0.26, y, z), 0.13, 'x', 1, 12, 0.14)
        c.add(P, F, BRASS)
        P, F = S.disc((L, y, z) if y else (L - 0.24, y, z), 0.09, 'x', 1, 8)
        c.add(P, F, '#ffffff', mat=2, lods=(0, 1))
    c.nose, c.tail = Nose(top=[(0, 1.0)]), None
    P, F = S.box(L - 0.12, L, -1.15, 1.15, 0.75, 1.05, 0.02, foot=True)
    c.add(P, F, '#8b2f2a', lods=(0, 1))
    c.shell = (P, F)
    c.coupler(0.82, out=0.35, size=0.28)
    WINE, H, Z = '#a8231f', 3.4, 0.7
    c = v.car('coach', 11.6, 2.6, H, Z)
    L = c.length
    s = c.side
    s.fill(WINE)
    s.band(0, 0.8, IRON)
    s.band(2.86, 9, '#8d9195')
    s.rect(-1, 1.55, L + 1, 1.59, '#d9b45a')
    c.roof.fill('#8b8f92')
    for i in range(7):
        s.window(1.62 + i * 1.22, 1.8, 2.66 + i * 1.22, 2.62, r=0.04, frame=0.05, rim='#7c4a2a')
    for a, b in ((0, 1.25), (L - 1.25, L)):
        s.rect(a, 1.65, b, 2.8, '#3b2a22')
        c.door((a + b) / 2, 0.8, 2.75, wide=0.0001, colour=None, pane=None, seam=WINE)
    gangway(c, WINE, True, True, wide=0.7, z=(1.0, 2.7))
    c.body([(1.25, Z), (1.3, 0.78, 0.04), (1.3, 2.78, 0.08), (1.1, 3.08, 0.2), (0.6, 3.32, 0.2), (0, H)], n=3)
    bogies(c, 2.2, L - 2.2, base=1.5, wheel=0.75)
    c.under(4.0, L - 4.0, z=0.55, wide=1.6)
