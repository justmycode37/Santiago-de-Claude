"""Trains of another time: the steam engines and red coaches of the Brienz Rothorn Bahn, the Schynige Platte, the little train of Emosson, old trams and coaches."""

from kit import vehicle, Nose, shade
from kit.shape import box, disc, loft, bar
import math
from ._narrow import Look, sister, face, section, upright, BLACK, DARK, GLASS
from .narrow_rack import row, panes, cabpane


def drum(c, x0, x1, z0, z1, r, colour, n=12):
    """A boiler from (x0, z0) to (x1, z1), its axis may slope; `add`ed in one colour with a lighter hoop."""
    ring = lambda z, k=1: [
        (-math.sin(t) * r * k, z - math.cos(t) * r * k) for t in (2 * math.pi * i / n for i in range(n))
    ]
    import numpy as np

    P, F = loft([(x0, np.array(ring(z0))), (x1, np.array(ring(z1)))])
    c.add(P, F, colour, lods=(0, 1), gloss=0.2)


def pipe(c, x, z0, z1, r, colour, n=10, lods=(0, 1)):
    P, F = disc((x, 0, z1), r, 'z', 1, n, z1 - z0)
    c.add(P, F, colour, lods=lods)


def block(c, x0, x1, y0, y1, z0, z1, colour, bevel=0.03, lods=(0, 1)):
    c.add(*box(x0, x1, y0, y1, z0, z1, bevel, foot=True), colour, lods=lods)


# -- Brienz Rothorn Bahn, H 2/3 of 1992: a black boiler tilted against the mountain, a tall green cab at the valley's end
@vehicle('brb-steam', px=80)
def brb(v):
    G = '#1d5a44'
    c = v.car('loco', 6.3, 2.2, 3.2, 0.55, None, join=False)
    f, r, s = c.front, c.rear, c.side
    s.fill('#1b1d1f')
    s.rect(-1, 0.9, 2.55, 5, G)
    s.poly([(0.75, 1.75, 0.05), (1.75, 1.75, 0.05), (1.75, 2.75, 0.2), (0.75, 2.75, 0.2)], '#14181a')
    s.rect(0.12, 1.9, 0.6, 2.7, GLASS, r=0.05, glass=1)
    s.rect(2.0, 2.0, 2.4, 2.6, GLASS, r=0.05, glass=1)
    s.rect(2.55, 0.95, 4.6, 1.5, G)
    r.fill(G)
    [r.window(a, 2.1, b, 2.75, r=0.05) for a, b in ((-0.85, -0.35), (0.35, 0.85))]
    f.fill(G)
    c.roof.fill('#174a38')
    # (cab, tanks and frame are painted; the boiler and what stands on it is plain black)
    c.body(
        [(0.98, 0.55), (1.05, 0.7), (1.05, 2.85, 0.15), (0.8, 3.12, 0.1), (0, 3.2)],
        nose=Nose(
            top=[(0, 0.86), (3.68, 0.9), (3.72, 3.2)],
            low=[(0, 0.55), (3.7, 0.55)],
            wide=[(0, 0.86), (3.72, 1)],
            rings=3,
            straight=True,
        ),
        radius=0.05,
        n=2,
    )
    for y in (-1, 1):
        a, b = sorted((y * 0.62, y * 1.06))
        P, F = box(2.5, 4.6, a, b, 0.85, 1.5, 0.05)
        c.painted(P, F)
    drum(c, 2.4, 5.95, 2.2, 1.85, 0.56, '#25282b')
    P, F = disc((5.97, 0, 1.85), 0.42, 'x', 1, 12, 0.03)
    c.add(P, F, '#3a3e42')
    pipe(c, 5.45, 2.1, 3.15, 0.15, '#1f2224')
    pipe(c, 5.45, 3.1, 3.25, 0.2, '#3a3e42', lods=(0,))
    pipe(c, 4.2, 2.4, 2.85, 0.24, '#2d3134')
    pipe(c, 3.3, 2.5, 2.8, 0.15, '#b08a3c', lods=(0,))
    for x in (1.2, 2.7, 4.4):
        for y in (-1, 1):
            P, F = disc((x, y * 0.5, 0.33), 0.33, 'y', y, 14, 0.1)
            c.add(P, F, '#8a2a26')
    for y in (-1, 1):
        block(c, 5.0, 5.8, *sorted((y * 0.6, y * 0.95)), 0.5, 0.95, '#2d3134')
        P, F = bar((1.2, y * 0.62, 0.36), (4.4, y * 0.62, 0.36), 0.08)
        c.add(P, F, '#a9aeb1')
    c.lamps([(0.7, 1.3)], r=0.1, n=8, front=False)
    c.lamps([(0.6, 0.72)], r=0.09, n=8)
    k = Look('#c8202a', door=None, paint=None, after=None, roof='#b01c25', skirt=(0.62, '#2c3034'), edge=None)

    def glass(c, end):
        # Round roof of panes between red hoops, open above the benches.
        s = c.side
        n = 9
        w = (c.length - 0.5) / n
        for i in range(n):
            x0, x1 = 0.25 + i * w + 0.05, 0.25 + (i + 1) * w - 0.05
            s.rect(x0, 1.62, x1, 2.9, '#5d6a72', r=0.05, glass=1)
            c.roof.rect(x0, -0.9, x1, 0.9, '#aab6bb', r=0.05, glass=1)

    k.after = glass
    sister(
        v,
        'coach',
        9.6,
        k,
        end=False,
        W=2.2,
        H=3.1,
        Z0=0.5,
        sect=[(1.0, 0.5), (1.1, 0.7, 0.05), (1.1, 2.1, 0.3), (0.86, 2.75, 0.4), (0.4, 3.05, 0.3), (0, 3.1)],
        win=[],
        doors=[],
        gauge=0.8,
        base=1.2,
        wheel=0.55,
        bogies=(1.6, 8.0),
        n=0,
    )


# -- Schynige Platte: a small engine and two coaches with open sides, cream over red
SR, SC = '#c1262b', '#e9dcae'
SPB = Look(SC, door=None, paint=lambda c, end: c.side.band(0, 1.62, SR), roof='#a6a39a', skirt=(0.6, DARK), edge=2.92)
SPBC = Look(
    SC,
    door=None,
    paint=lambda c, end: (c.side.band(0, 1.52, SR), c.side.band(1.5, 1.55, '#e9dcae')),
    roof='#b3b0a6',
    skirt=(0.62, DARK),
    edge=2.86,
)


@vehicle('spb-train', px=70)
def spb(v):
    q = dict(W=2.1, Z0=0.5, glass=False, gauge=0.8)
    sister(
        v,
        'loco',
        6.4,
        SPB,
        H=3.2,
        sect=section(2.1, 3.2, 0.5, wall=2.8, crown=0.88),
        nose=upright(3.2, 0.1),
        front=face(glass=panes(0.86, 1.78, 2.62, (-0.3, 0.3)), lamps=((0.7, 1.1),), foot=(1.62, SR), coupler=0.7),
        both=True,
        zwin=(1.8, 2.6),
        win=[(0.5, 1.1), (1.9, 2.6), (3.8, 4.5), (5.3, 5.9)],
        doors=[],
        base=2.6,
        wheel=0.75,
        bogies=(3.2,),
        pans=[(3.2, True)],
        n=0,
        **q,
    )
    sister(
        v,
        'coach',
        11.4,
        SPBC,
        end=False,
        H=3.1,
        sect=section(2.1, 3.1, 0.5, wall=2.75, crown=0.88),
        zwin=(1.66, 2.68),
        win=row(0.4, 11.0, 12, 0.14),
        doors=[],
        base=1.3,
        wheel=0.55,
        bogies=(2.2, 9.2),
        n=0,
        **q,
    )


# -- VerticAlp, Les Montuires - Pied du barrage: 600 mm, a little red engine with open coaches
@vehicle('verticalp-train', px=90)
def emosson(v):
    R = '#cf2a24'
    k = Look(R, roof='#a81f1b', paint=lambda c, end: c.side.band(0.95, 1.05, '#f1e9cc'), skirt=(0.4, DARK), edge=2.12)
    q = dict(W=1.4, Z0=0.32, glass=False, gauge=0.6, doors=[])
    sister(
        v,
        'loco',
        4.0,
        k,
        H=2.25,
        sect=section(1.4, 2.25, 0.32, wall=1.9),
        nose=upright(2.25, 0.12),
        front=face(glass=[(-0.52, 1.3, 0.52, 1.85)], lamps=((0.42, 0.78),), foot=(0.42, DARK), coupler=0.45),
        both=True,
        zwin=(1.3, 1.85),
        win=[(0.35, 1.3), (1.5, 2.5), (2.7, 3.65)],
        base=1.4,
        wheel=0.45,
        bogies=(2.0,),
        n=0,
        **q,
    )
    k2 = Look(R, roof='#f1e9cc', skirt=(0.4, DARK), edge=2.05)
    sister(
        v,
        'coach',
        6.2,
        k2,
        end=False,
        H=2.2,
        sect=section(1.4, 2.2, 0.32, wall=1.9),
        zwin=(1.05, 1.92),
        win=row(0.25, 5.95, 6, 0.12),
        base=0.9,
        wheel=0.38,
        bogies=(1.2, 5.0),
        n=0,
        **q,
    )


# -- Old trams and railcars: a short box with three panes at both ends
def oldcar(
    v,
    name,
    L,
    c1,
    c2,
    z=1.5,
    W=2.2,
    H=3.5,
    line=None,
    windows=6,
    bogies=None,
    base=2.6,
    pan=True,
    roof='#a9aca8',
    wheel=0.75,
):
    k = Look(
        c2,
        door=c1,
        paint=lambda c, end: (c.side.band(0, z, c1), c.side.band(z, z + 0.05, line or c2)),
        after=cabpane((0.25, 0.85), (1.72, 2.68), both=True),
        roof=roof,
        skirt=(0.62, DARK),
        edge=3.02,
    )
    sister(
        v,
        name,
        L,
        k,
        W=W,
        H=H,
        Z0=0.5,
        sect=section(W, H, 0.5, wall=2.9, crown=0.82),
        nose=upright(H, 0.22),
        front=face(
            glass=panes(W * 0.42, 1.72, 2.7, (-0.32, 0.32)),
            lamps=((0.0, 1.2),) if W < 2.4 else ((0.8, 1.25),),
            foot=(z, c1),
            coupler=0.66,
        ),
        both=True,
        glass=False,
        zwin=(1.7, 2.68),
        win=row(2.1, L - 2.1, windows, 0.14),
        doors=[1.42, L - 1.42],
        wide=0.85,
        zdoor=(0.7, 2.7),
        bogies=bogies or (L / 2,),
        base=base,
        wheel=wheel,
        n=0,
        pans=[(L / 2, True)] if pan else [],
    )


@vehicle('anat-tram', px=70)
def anat(v):
    oldcar(v, 'car', 10.2, '#2c6b3f', '#efe6c8', bogies=(5.1,))


@vehicle('bc-tram', px=60)
def bctram(v):
    oldcar(v, 'car', 13.2, '#23407c', '#efe6c8', bogies=(3.0, 10.2), base=1.5)
    oldcar(v, 'coach', 11.0, '#6a3b22', '#7b4728', line='#d9b45a', bogies=(2.4, 8.6), base=1.3, pan=False)


# -- Blonay - Chamby: a tank engine, black with red wheels
@vehicle('bc-steam', px=70)
def bcsteam(v):
    B = '#23272a'
    c = v.car('loco', 8.4, 2.4, 3.45, 0.7, None, join=False)
    s = c.side
    s.fill(B)
    s.rect(0.5, 1.95, 1.7, 2.85, '#0f1213', r=0.1)
    s.line([(2.35, 1.1), (6.3, 1.1), (6.3, 1.95), (2.35, 1.95), (2.35, 1.1)], 0.04, '#b5442e')
    [f.fill(B) for f in (c.front, c.rear)]
    [c.rear.window(a, 2.2, b, 2.8) for a, b in ((-0.85, -0.3), (0.3, 0.85))]
    c.roof.fill('#33383c')
    c.body(
        [(1.05, 0.7), (1.2, 0.85), (1.2, 2.95, 0.1), (0.9, 3.35, 0.2), (0, 3.45)],
        nose=Nose(
            top=[(0, 0.98), (6.0, 1.0), (6.04, 3.45)],
            low=[(0, 0.7), (6.0, 0.7)],
            wide=[(0, 0.9), (6.04, 1)],
            rings=3,
            straight=True,
        ),
        radius=0.05,
        n=2,
    )
    for y in (-1, 1):
        a, b = sorted((y * 0.62, y * 1.18))
        P, F = box(2.3, 6.35, a, b, 0.98, 2.0, 0.05)
        c.painted(P, F)
    drum(c, 2.3, 7.9, 2.0, 2.0, 0.6, '#1f2326')
    P, F = disc((7.92, 0, 2.0), 0.45, 'x', 1, 12, 0.03)
    c.add(P, F, '#3a3e42')
    pipe(c, 7.3, 2.4, 3.5, 0.17, '#1c1f22')
    pipe(c, 5.6, 2.5, 3.05, 0.3, '#2d3134')
    pipe(c, 4.0, 2.5, 2.95, 0.2, '#b08a3c', lods=(0,))
    for x in (2.2, 3.7, 5.2):
        for y in (-1, 1):
            P, F = disc((x, y * 0.62, 0.46), 0.46, 'y', y, 14, 0.1)
            c.add(P, F, '#9c2d27')
    for y in (-1, 1):
        block(c, 6.5, 7.6, *sorted((y * 0.65, y * 1.08)), 0.4, 0.95, '#2d3134')
        P, F = bar((2.2, y * 0.76, 0.42), (6.6, y * 0.76, 0.5), 0.09)
        c.add(P, F, '#a9aeb1')
    c.lamps([(0.75, 0.86)], r=0.09, n=8)
    c.lamps([(0.75, 1.3)], r=0.09, n=8, front=False)


# -- Le Locle - Les Brenets: white over red, rounded ends, a car of 1950
@vehicle('transn-bde44', px=60)
def brenets(v):
    k = Look(
        '#efece2',
        door='#efece2',
        paint=lambda c, end: c.side.band(0, 1.05, '#d0222a'),
        after=cabpane((0.35, 1.0), (1.75, 2.8), both=True),
        roof='#8f9599',
        skirt=(0.6, '#3a3f43'),
        edge=3.18,
    )
    sister(
        v,
        'car',
        15.5,
        k,
        W=2.65,
        H=3.7,
        Z0=0.45,
        sect=section(2.65, 3.7, 0.45, wall=3.05, crown=0.84),
        nose=Nose(
            top=[(0, 2.9), (0.2, 3.2), (0.7, 3.7)],
            low=[(0, 0.5), (0.2, 0.45)],
            wide=[(0, 0.72), (0.2, 0.89), (0.7, 1)],
            rings=4,
        ),
        front=face(glass=panes(1.02, 1.75, 2.85, (-0.36, 0.36)), lamps=((0.78, 1.3),), foot=(1.05, '#d0222a')),
        both=True,
        glass=False,
        zwin=(1.75, 2.78),
        win=row(3.0, 12.5, 7),
        doors=[1.95, 13.55],
        wide=1.05,
        zdoor=(0.6, 2.8),
        bogies=(3.2, 12.3),
        pans=[(4.0, False)],
        spare=(6.0, 11.5),
        n=2,
    )
