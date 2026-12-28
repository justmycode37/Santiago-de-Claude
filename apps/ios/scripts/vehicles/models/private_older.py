"""Older trains of the small railways: SZU's double-deckers behind a Re 456, the NPZ "Domino" of TPF and RegionAlps, TPF's metre gauge train, and a museum's steam train."""

import math
from kit import vehicle, Nose, shape as S
from models.private_flirt1 import SRED, TPF
from models.private_flirt3 import GLASS, BLACK
from models._narrow import Look, sister

DARK = '#2c3034'
SGREY = '#8d9397'


def lens(c, y, z, r=0.1, front=True):
    c.lamps([(y, z)], r=r, n=7, front=front)


# -- SZU: engine, double-deck coaches with doors over the bogies, a single-deck cab coach
def re456(v):
    c = v.car('re456', 15.0, 2.8, 4.1, 0.5)
    L = c.length
    s = c.side
    s.fill(SRED)
    s.band(-1, 0.95, DARK)
    s.band(3.42, 9, SGREY)
    c.roof.fill(SGREY)
    for i in range(6):
        s.grille(3.2 + i * 1.5, 2.45, 4.4 + i * 1.5, 3.1, '#a8161d', lines=4)
    for d in (lambda x: x, lambda x: L - x):
        a, b = sorted((d(0.85), d(1.6)))
        s.window(a, 2.1, b, 2.95, r=0.08)
        a, b = sorted((d(1.95), d(2.7)))
        s.rect(a, 1.0, b, 3.1, '#b3181f', r=0.05)
        s.window(a + 0.13, 2.1, b - 0.13, 2.95, r=0.06)
    for f in (c.front, c.rear):
        f.fill(SRED)
        f.band(-1, 0.95, DARK)
        f.band(3.45, 9, SGREY)
        f.window(-1.12, 2.1, 1.12, 3.05, r=0.12, frame=0.05)
        f.rect(-0.5, 3.14, 0.5, 3.34, '#b9d23a', r=0.02)
        for y in (-0.92, 0.92):
            f.rect(y - 0.26, 1.35, y + 0.26, 1.6, DARK, r=0.05)
    n = lambda: Nose(
        top=[(0, 1.95), (0.5, 3.1), (0.75, 3.5), (1.1, 3.8), (1.8, 4.1)],
        low=[(0, 0.7), (0.5, 0.5)],
        wide=[(0, 0.86), (0.12, 0.93), (0.5, 1)],
        rings=3,
    )
    c.body(
        [(1.3, 0.5), (1.4, 0.9, 0.1), (1.4, 3.1, 0.2), (1.08, 3.8, 0.25), (0, 4.1)],
        nose=n(),
        tail=n(),
        n=2,
        front_from=0.5,
        roof_from=0.82,
    )
    for front in (True, False):
        lens(c, 0.92, 1.47, front=front)
        c.buffers(front=front, out=0.5)
    c.bogie(3.0, base=2.8, wheel=1.1)
    c.bogie(L - 3.0, base=2.8, wheel=1.1)
    c.under(5.0, L - 5.0, z=0.3)
    c.pantograph(L - 3.6, z=4.2)
    c.gear(3.0, 6.4, 1.5, 0.2, colour='#a4aaae', lods=(0,))
    c.gear(7.2, 10.0, 1.6, 0.16, colour='#7b8186', lods=(0,))


def deck(v):
    c = v.car('deck', 26.3, 2.78, 4.6, 0.34)
    s, L = c.side, c.length
    s.fill(SRED)
    s.band(4.16, 9, SGREY)
    c.roof.fill(SGREY)
    s.windows(4.6, L - 4.6, 3.08, 3.82, count=11, gap=0.28, r=0.1)
    s.windows(5.4, L - 5.4, 1.05, 1.8, count=9, gap=0.28, r=0.1)
    for x in (1.2, L - 1.9):
        s.window(x, 1.98, x + 0.7, 2.8, r=0.08)
    for x in (3.1, L - 3.1):
        c.door(x, 0.82, 2.86, wide=1.35, colour='#c51a21', pane=(0.75, 0.3), side=0.18, r=0.03)
    c.body([(1.39, 0.84, 0), (1.39, 3.0, 0.4), (1.2, 4.1, 0.4), (0.75, 4.5, 0.4), (0, 4.6)], n=3, roof_from=0.62)
    p = S.rounded([(0, 0.34), (1.25, 0.34), (1.39, 0.54), (1.39, 0.84)], 0.1, 2)
    c.painted(
        *S.loft(
            [
                (x, S.ring(p, 1, l, 0.84, 0.34, 0.84))
                for x, l in ((5.4, 0.81), (5.95, 0.34), (L - 5.95, 0.34), (L - 5.4, 0.81))
            ]
        )
    )
    c.bogie(3.4)
    c.bogie(L - 3.4)
    for x in (8.0, 15.0):
        c.gear(x, x + 3.4, 1.5, 0.12, colour='#a4aaae')


@vehicle('szu-s4', px=36)
def s4(v):
    re456(v)
    deck(v)
    c = v.car('bt', 24.3, 2.8, 3.8, 0.5)
    s, f, L = c.side, c.front, c.length
    s.fill(SRED)
    s.band(-1, 0.75, DARK)
    s.band(3.4, 9, SGREY)
    c.roof.fill(SGREY)
    s.windows(1.2, 5.4, 1.9, 2.85, count=3, gap=0.3, rim='#c5c9cb')
    s.windows(7.6, 15.4, 1.9, 2.85, count=5, gap=0.3, rim='#c5c9cb')
    s.windows(17.6, 20.8, 1.9, 2.85, count=2, gap=0.3, rim='#c5c9cb')
    for x in (6.5, 16.5):
        c.door(x, 0.75, 2.95, wide=1.4, colour='#c51a21', pane=(0.95, 0.3), side=0.18)
    s.window(L - 1.9, 1.95, L - 0.75, 2.9, r=0.1)
    f.fill(SRED)
    f.band(3.42, 9, SGREY)
    f.band(-1, 0.75, DARK)
    for y in (-0.6, 0.6):
        f.window(y - 0.52, 1.95, y + 0.52, 2.95, r=0.1, rim='#c5c9cb')
    c.body(
        [(1.32, 0.5), (1.4, 0.8, 0.1), (1.4, 3.1, 0.35), (1.0, 3.65, 0.4), (0, 3.8)],
        nose=Nose(
            top=[(0, 1.9), (0.3, 3.0), (0.6, 3.4), (1.4, 3.8)],
            low=[(0, 0.65), (0.4, 0.5)],
            wide=[(0, 0.8), (0.15, 0.9), (0.7, 1)],
            rings=5,
        ),
        n=3,
        front_from=0.5,
        roof_from=0.82,
    )
    lens(c, 0.95, 1.5, 0.12)
    lens(c, 0, 3.25, 0.09)
    c.buffers(out=0.5)
    c.bogie(3.2)
    c.bogie(L - 3.4)
    c.under(5.4, L - 5.6, z=0.35)
    [c.gear(x, x + 0.8, 0.8, 0.14, colour='#a4aaae') for x in (4.0, 9.0, 14.0, 19.0)]


# -- Domino: a flat red face with a black mask, a motor coach with grilles on the roof's edge, a newer coach with low doors between
DPROFILE = [
    (1.34, 0.45),
    (1.41, 0.75, 0.1),
    (1.42, 1.2, 0.3),
    (1.42, 2.95, 0.4),
    (1.15, 3.6, 0.3),
    (0.8, 3.85, 0.2),
    (0, 3.95),
]


def domino_end(v, name, motor, wall, face, doors):
    L = 24.5
    c = v.car(name, L, 2.84, 3.95, 0.45)
    s, f = c.side, c.front
    s.fill('#f1f2f1')
    s.band(-1, 0.72, '#4d5256')
    s.band(3.3, 9, '#5d6368')
    c.roof.fill('#5d6368')
    wall(s, L)
    s.windows(1.0, 5.4, 1.75, 2.75, count=3, gap=0.3)
    b = 17.4 if motor else 19.4
    s.windows(8.0, b, 1.75, 2.75, count=6 if motor else 7, gap=0.3)
    c.door(6.7, 0.72, 2.92, wide=1.4, colour=doors, pane=(0.9, 0.25), side=0.18)
    if motor:
        [s.grille(18.0 + i * 1.0, 3.36, 18.8 + i * 1.0, 3.66, '#7b8287') for i in range(3)]
    s.rect(L - 2.85, 0.8, L - 2.1, 2.95, '#00000050', r=0.06, width=0.03)
    s.window(L - 2.7, 1.85, L - 2.25, 2.8, r=0.06)
    s.window(L - 1.75, 1.85, L - 0.75, 2.8, r=0.1)
    face(f)
    f.poly([(-1.3, 1.72, 0.08), (1.3, 1.72, 0.08), (1.24, 3.36, 0.1), (-1.24, 3.36, 0.1)], BLACK)
    f.window(-1.14, 1.86, -0.05, 2.96, r=0.06, frame=0)
    f.window(0.05, 1.86, 1.14, 2.96, r=0.06, frame=0)
    f.rect(-0.95, 3.04, -0.1, 3.24, '#b9d23a', r=0.02)
    f.band(-1, 0.95, '#2a2d30')
    f.band(3.5, 9, '#5d6368')
    for y in (-1, 1):
        f.rect(y * 0.95 - 0.3, 1.2, y * 0.95 + 0.3, 1.48, '#1c1f22', r=0.05)
    c.body(
        DPROFILE,
        n=3,
        nose=Nose(
            top=[(0, 1.7), (0.1, 1.9), (0.45, 3.1), (0.65, 3.5), (1.1, 3.8), (1.8, 3.95)],
            low=[(0, 0.6), (0.3, 0.45)],
            wide=[(0, 0.9), (0.1, 0.94), (0.5, 1)],
            rings=5,
            straight=True,
        ),
        front_from=0.5,
        roof_from=0.82,
    )
    lens(c, 0.95, 1.34, 0.095)
    lens(c, 0, 3.62, 0.08)
    c.buffers(out=0.5)
    w = 0.95 if motor else 0.85
    c.bogie(3.3, base=2.7, wheel=w)
    c.bogie(L - 3.9, base=2.7, wheel=w)
    c.under(5.6, L - 6.2, z=0.3)
    if motor:
        c.pantograph(4.4, z=4.05)
        c.gear(L - 4.6, L - 2.2, 1.7, 0.3, colour='#4a4f54')
        c.gear(8.0, 12.0, 1.4, 0.22, colour='#7b8287')
        c.gear(13.0, 17.5, 1.5, 0.18, colour='#7b8287')
    else:
        c.gear(5.0, 8.4, 1.5, 0.2, colour='#7b8287')
        c.gear(14.0, 17.4, 1.5, 0.2, colour='#7b8287')


def domino_mid(v, wall, doors):
    L = 24.5
    c = v.car('mid', L, 2.84, 3.95, 0.45)
    s = c.side
    s.fill('#f1f2f1')
    s.band(-1, 0.6, '#4d5256')
    s.band(3.3, 9, '#5d6368')
    c.roof.fill('#5d6368')
    wall(s, None)
    s.windows(0.9, 6.0, 1.75, 2.75, count=3, gap=0.3)
    s.windows(9.0, 15.5, 1.55, 2.75, count=4, gap=0.3)
    s.windows(18.5, L - 0.9, 1.75, 2.75, count=3, gap=0.3)
    for x in (7.5, 17.0):
        c.door(x, 0.6, 2.86, wide=1.42, colour=doors, pane=(0.65, 0.22), side=0.18)
    c.body(DPROFILE, n=3)
    c.bogie(3.0)
    c.bogie(L - 3.0)
    c.under(5.2, L - 5.2, z=0.28)
    c.gear(5.0, 8.4, 1.6, 0.22, colour='#8d9397')
    c.gear(16.0, 19.4, 1.6, 0.22, colour='#8d9397')


def ra_wall(s, L):
    b = (L - 5.4) if L else 99
    s.rect(-1, 1.6, b, 2.9, '#dc2a24')
    s.band(3.2, 3.32, '#dc2a24')


def tpf_wall(s, L):
    x = 0.4
    while x < (L or 24.5) - 0.3:
        s.circle(x, 1.12, 0.09, TPF.RED)
        x += 0.7


def tpf_face(f):
    f.fill('#f0f0ee')
    f.poly([(0.05, -1), (0.05, 9), (9, 9), (9, -1)], TPF.RED)


@vehicle('ra-domino', px=38)
def ra_domino(v):
    a = (ra_wall, lambda f: f.fill('#e0141c'), '#dc2a24')
    domino_end(v, 'motor', True, *a)
    domino_end(v, 'cab', False, *a)
    domino_mid(v, ra_wall, '#dc2a24')


@vehicle('tpf-domino', px=38)
def tpf_domino(v):
    a = (tpf_wall, tpf_face, '#bfc5c9')
    domino_end(v, 'motor', True, *a)
    domino_end(v, 'cab', False, *a)
    domino_mid(v, tpf_wall, '#bfc5c9')


# -- TPF's metre gauge: Stadler's sister in three parts, cream with a row of red dots, half of its face red
CREAM = '#f1ede0'


def surf_paint(c, end):
    x, L = 0.4, c.length
    while x < L - (1.6 if end else 0.3):
        c.side.circle(x, 1.0, 0.07 + (0.06 * max(0, 1 - (L - x) / 8) if end else 0), TPF.RED)
        x += 0.55


def same(a, b):
    """What is painted on one side so far, onto the other: from there on they differ."""
    for p, q in ((a.colour, b.colour), (a.mask, b.mask)):
        k = q.getCanvas()
        k.save()
        k.resetMatrix()
        k.drawImage(p.makeImageSnapshot(), 0, 0)
        k.restore()
    b.touched = True


def surf_after(c, end):
    # (its left half, with the hood's edge before the cab's window and half of the roof's bow)
    L = c.length
    f = c.front
    f.poly([(0.05, 0.62), (0.05, 1.62), (9, 1.62), (9, 0.62)], TPF.RED)
    f.poly([(1.02, 1.6), (1.02, 9), (9, 9), (9, 1.6)], TPF.RED)
    c.roof.rect(L - 2.1, 0.62, L + 1, 2, TPF.RED)
    same(c.side, c.left)
    c.left.poly(
        [
            (L + 1, 0.62),
            (L - 0.5, 0.62),
            (L - 0.52, 1.55),
            (L - 0.8, 2.5),
            (L - 1.34, 3.16),
            (L - 2.1, 3.3),
            (L - 2.1, 9),
            (L + 1, 9),
        ],
        TPF.RED,
    )


@vehicle('tpf-surf', px=42)
def surf(v):
    from models._narrow import domefront

    def face(c, k):
        domefront(c, k)
        surf_after(c, True)

    k = Look(
        CREAM,
        door='#b4babd',
        paint=surf_paint,
        arch=CREAM,
        face=CREAM,
        maskz=(1.66, 3.66),
        lamps=((0.88, 1.42),),
        roof='#6d7378',
        skirt=(0.6, CREAM),
    )
    sister(v, 'end', 18.1, k, pans=[(3.2, True)], front=face)
    sister(v, 'mid', 16.6, k, end=False)


# -- Steam: a tank engine with three axles, and two-axled coaches with platforms
def tube(c, x0, x1, y, z, r, colour, n=12, lods=(0, 1)):
    ring = [(y + r * math.cos(2 * math.pi * i / n), z + r * math.sin(2 * math.pi * i / n)) for i in range(n)]
    P = [(x, a, b) for x in (x0, x1) for a, b in ring] + [(x0, y, z), (x1, y, z)]
    F = []
    for i in range(n):
        j = (i + 1) % n
        F += [(i, j, n + j), (i, n + j, n + i), (n + i, n + j, 2 * n + 1), (j, i, 2 * n)]
    c.add(P, F, colour, lods=lods)


def stack(c, x, r, z0, z1, colour, n=10, lods=(0,)):
    ring = [(r * math.cos(2 * math.pi * i / n), r * math.sin(2 * math.pi * i / n)) for i in range(n)]
    P = [(x + a, b, z) for z in (z0, z1) for a, b in ring] + [(x, 0, z1)]
    F = []
    for i in range(n):
        j = (i + 1) % n
        F += [(i, j, n + j), (i, n + j, n + i), (n + i, n + j, 2 * n)]
    c.add(P, F, colour, lods=lods)


@vehicle('dvzo-steam', px=40)
def steam(v):
    green = '#23452f'
    c = v.car('engine', 8.6, 2.8, 3.7, 0.95)
    L = c.length
    s = c.side
    # The body is the cab at the rear; boiler, tanks and frame are built on.
    s.fill(green)
    c.roof.fill('#33383b')
    c.front.fill(green)
    c.rear.fill(green)
    s.rect(0.5, 1.95, 1.1, 2.8, GLASS, r=0.05, glass=1)
    s.rect(1.5, 1.95, 2.2, 2.95, '#15181a', r=0.08)
    c.length = 2.7
    c.body([(1.35, 0.95), (1.38, 1.2, 0.05), (1.38, 3.0, 0.1), (1.0, 3.5, 0.3), (0, 3.7)], n=2)
    c.length = L
    tube(c, 2.6, L - 0.45, 0, 2.2, 0.68, '#1f2224', 14)
    tube(c, L - 1.35, L - 0.42, 0, 2.2, 0.72, '#17191b', 14, (0,))
    stack(c, L - 0.95, 0.2, 2.7, 3.95, '#17191b', 6, (0, 1))
    stack(c, L - 0.95, 0.27, 3.75, 4.0, '#2b2e30')
    stack(c, L - 2.7, 0.34, 2.7, 3.25, '#1f2224')
    stack(c, 3.5, 0.24, 2.7, 3.15, '#a58a45')
    c.gear(2.6, L - 2.0, 0.55, 1.1, z=1.05, y=1.08, colour=green, bevel=0.05)
    c.gear(2.6, L - 2.0, 0.55, 1.1, z=1.05, y=-1.08, colour=green, bevel=0.05)
    c.gear(0.1, L - 0.1, 2.5, 0.25, z=0.9, colour='#1c1e20', bevel=0.03)
    c.gear(L - 0.25, L, 2.7, 0.35, z=0.85, colour='#a8232a', bevel=0.03)
    for x in (2.0, 3.7, 5.4):
        for y in (0.76, -0.76):
            P, F = wheel(x, y, 0.62)
            c.add(P, F, '#8f2226')
    for y in (0.76, -0.76):
        P, F = wheel(7.3, y, 0.42)
        c.add(P, F, '#8f2226')
        c.add(*S.box(2.0, 5.5, y * 1.14 - 0.03, y * 1.14 + 0.03, 0.55, 0.68, 0.01), '#a9aeb1')
    c.under(1.4, 7.7, wide=1.7, z=0.1, colour='#3a2223', lods=(1,), top=1.0)
    coach(v, 'green', '#27503a')
    coach(v, 'red', '#a52a2c')


def wheel(x, y, r, n=14):
    w = 0.07
    ring = [(r * math.cos(2 * math.pi * i / n), r + r * math.sin(2 * math.pi * i / n)) for i in range(n)]
    P = [(x + a, y + q, z) for q in (-w, w) for a, z in ring] + [(x, y - w, r), (x, y + w, r)]
    F = []
    for i in range(n):
        j = (i + 1) % n
        F += [(j, i, n + i), (j, n + i, n + j), (n + j, n + i, 2 * n + 1), (i, j, 2 * n)]
    return P, F


def coach(v, name, colour):
    c = v.car(name, 12.2, 2.8, 3.65, 0.9)
    s, L = c.side, c.length
    s.fill(colour)
    s.band(-1, 1.05, '#1c1e20')
    s.band(3.1, 9, '#8a8f90')
    c.roof.fill('#8a8f90')
    s.rect(-1, 1.95, 0.85, 3.02, '#22282a')
    s.rect(L - 0.85, 1.95, L + 1, 3.02, '#22282a')
    s.windows(1.2, L - 1.2, 1.95, 2.8, count=9, gap=0.24, r=0.05)
    s.band(1.72, 1.76, '#c9b26a')
    for f in (c.front, c.rear):
        f.fill(colour)
        f.window(-1.0, 1.95, -0.45, 2.8, r=0.05)
        f.window(0.45, 1.95, 1.0, 2.8, r=0.05)
    c.body([(1.36, 0.9), (1.4, 1.1, 0.05), (1.4, 3.0, 0.1), (1.0, 3.48, 0.4), (0, 3.65)], n=3)
    for x in (2.6, L - 2.6):
        for y in (0.76, -0.76):
            P, F = wheel(x, y, 0.46)
            c.add(P, F, '#4a4e50')
        c.under(x - 0.5, x + 0.5, wide=1.7, z=0.1, lods=(1,), top=0.95)
        c.gear(x - 0.9, x + 0.9, 2.2, 0.24, z=0.6, colour='#2a2d2f', bevel=0.03)
    for x in (3.0, L / 2, L - 3.0):
        c.gear(x - 0.15, x + 0.15, 0.3, 0.2, colour='#6d7274', bevel=0.05, lods=(0,))
