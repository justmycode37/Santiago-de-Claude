"""Metre gauge trains of the years 1994 to 2018 with plainer faces: ASm (STAR and GTW), CJ and Travys GTW, RBS, Forchbahn, Littorail, the gold train of the Simmental."""

from kit import vehicle, Nose, shade
from ._narrow import Look, sister, slab, face, section, upright, leaning, cabside, BLACK, DARK, GLASS

# -- Aare Seeland mobil: red over anthracite, a white line between
RED, ANTH = '#dc2b24', '#4b5258'


def asm_paint(c, end):
    c.side.band(0, 0.98, ANTH)
    c.side.band(0.98, 1.06, '#f1f2f2')


def star_glass(c, end):
    if end:
        cabside(c, 2.1, z=(1.55, 2.95), foot=0.55, top=0.75)


ASM = Look(
    RED,
    door='#eef0f0',
    paint=asm_paint,
    after=star_glass,
    roof='#6b7278',
    skirt=(0.5, '#3c4247'),
    gear='#8b9297',
    edge=3.24,
)
STARFACE = face(
    glass=((-1.04, 1.78, 1.04, 1.78), (0.98, 3.05)),
    mask=((-1.12, 1.62, 1.12, 1.62), (1.05, 3.16)),
    sign=(-0.5, 2.82, 0.5, 3.0),
    lamps=((0.86, 1.30),),
    foot=(0.98, ANTH),
    top=(3.1, '#5b6268'),
    chin=[(0.98, 1.06, '#f1f2f2')],
    coupler=None,
)
STAR = Nose(
    top=[(0, 1.25), (0.32, 2.95), (0.55, 3.35), (1.15, 3.9)],
    low=[(0, 0.40), (0.32, 0.34)],
    wide=[(0, 0.85), (0.10, 0.92), (0.55, 0.985), (1.15, 1)],
    rings=6,
)


@vehicle('asm-star', px=40)
def star(v):
    sister(
        v,
        'end',
        19.0,
        ASM,
        H=3.9,
        Z0=0.32,
        nose=STAR,
        front=STARFACE,
        glass=False,
        win=[(1.0, 2.5), (2.7, 4.2), (4.4, 5.9), (8.2, 10.4, 1.25, 2.86), (11.6, 13.4), (13.6, 15.4)],
        doors=[7.05],
        bogies=(2.4, 15.4),
        pans=[(3.0, True)],
    )


# -- GTW: two saloons on a short power car
def gtw_glass(c, end):
    if end:
        cabside(c, 2.7, z=(1.62, 2.98), foot=0.55, top=1.25)


GTWFACE = dict(
    glass=((-1.06, 1.72, 1.06, 1.72), (0.95, 2.98)),
    sign=(-0.52, 3.1, 0.52, 3.3),
    lamps=((0.86, 1.34),),
    square=(0.3, 0.17),
)
ENDS = dict(win=[(0.6, 2.2), (2.4, 4.0), (4.2, 5.4), (7.9, 9.2), (9.4, 10.6)], doors=[6.65], bogies=(10.6,), n=3)
CORE = dict(end=False, win=[], doors=[], bogies=(2.1,), n=1, pans=[(2.1, True)])


def gtw(v, k, L=13.4, **f):
    sister(v, 'end', L, k, H=3.85, nose=leaning(3.85), front=face(**{**GTWFACE, **f}), glass=False, **ENDS)
    sister(v, 'power', 4.2, k, H=3.85, **CORE)


ASMG = Look(
    RED,
    door='#eef0f0',
    paint=asm_paint,
    after=gtw_glass,
    roof='#6b7278',
    skirt=(0.5, '#3c4247'),
    gear='#8b9297',
    edge=3.24,
)


@vehicle('asm-gtw', px=44)
def asmgtw(v):
    gtw(v, ASMG, foot=(0.98, ANTH), top=(3.02, '#5b6268'), chin=[(0.98, 1.06, '#f1f2f2')])


def cj_paint(c, end):
    c.side.band(0.86, 1.22, '#ece6d4')
    c.side.band(3.2, 3.3, '#ece6d4')


CJG = Look('#d4202c', door='#ece6d4', paint=cj_paint, after=gtw_glass, roof='#9b9fa2', skirt=(0.5, '#5a5f64'))


@vehicle('cj-gtw', px=44)
def cjgtw(v):
    gtw(v, CJG, foot=(0.75, '#6c7277'), top=(3.02, '#9b9fa2'))


def ty_paint(c, end):
    s = c.side
    L = c.length
    if end:
        s.rect(L * 0.45, 0, L + 1, 5, '#cf2347', gradient=((L * 0.45, 0), (L * 0.72, 0), '#c9ccd2', '#cf2347'))


TYG = Look(
    '#c9ccd2', door='#a3236b', paint=ty_paint, after=gtw_glass, face='#cf2347', roof='#70767b', skirt=(0.5, '#4a4f54')
)


@vehicle('travys-gtw', px=44)
def tygtw(v):
    gtw(v, TYG, foot=(0.75, '#4a4f54'), top=(3.02, '#70767b'))


# -- Regionalverkehr Bern-Solothurn: orange all over
ORANGE, LIGHT = '#ee5a20', '#e6e8e8'
RBS = Look(ORANGE, door=LIGHT, roof='#777d82', skirt=(0.52, '#8e3a18'), gear='#a4a9ac', edge=3.42)
#: The NExT's section has its upper corners cut off, and so has its front.
CUT = [(1.22, 0.36), (1.325, 0.55, 0.05), (1.325, 2.98, 0.06), (0.98, 3.52, 0.06), (0.86, 3.70, 0.05), (0, 3.74)]
NEXTDOORS = dict(win=[(1.0, 2.7), (2.9, 4.4), (6.7, 8.2), (8.4, 9.9), (10.1, 11.6), (13.9, 15.4)], doors=[5.55, 12.75])


def next_front(c, k):
    f = c.front
    f.fill(ORANGE)
    f.poly(
        [
            (-1.13, 0.98, 0.05),
            (1.13, 0.98, 0.05),
            (1.13, 2.92, 0.05),
            (0.80, 3.42, 0.05),
            (-0.80, 3.42, 0.05),
            (-1.13, 2.92, 0.05),
        ],
        '#141a21',
    )
    f.window(-1.02, 1.62, 1.02, 2.88, r=0.08, frame=0)
    f.rect(-0.62, 3.0, 0.62, 3.22, k.display, r=0.02)
    f.rect(-0.66, 0, 0.66, 0.82, DARK, r=0.05)
    c.lamps([(0.86, 1.18)], r=0.1, n=8)
    c.lamps([(0, 3.32)], r=0.06, n=6)
    c.coupler(0.72, out=0.35, size=0.3)


def next_glass(c, end):
    if end:
        L = c.length
        c.side.window(L - 1.35, 1.66, L - 0.5, 2.86)
        c.side.window(L - 2.15, 1.75, L - 1.65, 2.86)
        c.side.rect(L - 2.25, 0.7, L - 1.55, 2.95, '#00000050', width=0.03)


@vehicle('rbs-next', px=40)
def rbsnext(v):
    k = Look(**{**RBS.__dict__, 'after': next_glass, 'roof': '#8d9296', 'edge': 3.4})
    nose = Nose(
        top=[(0, 3.42), (0.10, 3.60), (0.35, 3.74)], low=[(0, 0.40), (0.1, 0.36)], wide=[(0, 0.94), (0.10, 1)], rings=3
    )
    sister(
        v,
        'end',
        19.7,
        k,
        H=3.74,
        sect=CUT,
        nose=nose,
        front=next_front,
        glass=False,
        bogies=(2.6, 16.2),
        pans=[(2.6, True)],
        **NEXTDOORS,
    )
    sister(
        v,
        'mid',
        19.7,
        k,
        H=3.74,
        sect=CUT,
        end=False,
        bogies=(2.6, 17.1),
        **{**NEXTDOORS, 'win': NEXTDOORS['win'] + [(15.6, 17.1), (17.3, 18.6)]},
    )


def worbla_front(c, k):
    f = c.front
    f.fill(ORANGE)
    f.poly([(-1.12, 1.62, 0.35), (1.12, 1.62, 0.35), (1.12, 3.52, 0.6), (-1.12, 3.52, 0.6)], '#15181b')
    f.window(-1.02, 1.78, 1.02, 2.92, r=0.25, frame=0)
    f.rect(-0.6, 3.08, 0.6, 3.3, k.display, r=0.02)
    f.rect(-0.62, 0, 0.62, 0.92, DARK, r=0.06)
    for s in (1, -1):
        f.rect(s * 0.92 - 0.24, 1.16, s * 0.92 + 0.24, 1.4, '#22262a', r=0.06)
    c.lamps([(0.92, 1.28)], bar=(0.3, 0.1))
    c.lamps([(0, 3.42)], r=0.06, n=6)
    c.coupler(0.72, out=0.35, size=0.3)


@vehicle('rbs-worbla', px=44)
def worbla(v):
    k = Look(**{**RBS.__dict__, 'after': next_glass, 'roof': '#8d9296'})
    nose = Nose(
        top=[(0, 2.4), (0.10, 2.95), (0.32, 3.45), (0.85, 3.98)],
        low=[(0, 0.42), (0.15, 0.36)],
        wide=[(0, 0.86), (0.10, 0.93), (0.32, 0.985), (0.85, 1)],
        rings=6,
    )
    sister(
        v,
        'end',
        15.0,
        k,
        H=3.98,
        nose=nose,
        front=worbla_front,
        glass=False,
        win=[(0.7, 2.0), (4.2, 5.8), (6.0, 7.6), (9.9, 11.4)],
        doors=[3.1, 8.75],
        bogies=(-0.2, 12.2),
        wide=1.45,
        n=3,
        pans=[(2.4, True)],
    )
    sister(
        v,
        'mid',
        14.3,
        k,
        H=3.98,
        end=False,
        win=[(0.7, 2.2), (4.6, 6.2), (6.4, 7.9), (8.1, 9.7), (12.0, 13.6)],
        doors=[3.4, 10.85],
        bogies=(-0.2,),
        wide=1.45,
        n=3,
    )


def seconda_front(c, k):
    f = c.front
    f.fill(ORANGE)
    f.poly([(-1.16, 1.50, 0.15), (1.16, 1.50, 0.15), (1.06, 3.36, 0.2), (-1.06, 3.36, 0.2)], '#15181b')
    f.poly([(-1.05, 1.68, 0.1), (1.05, 1.68, 0.1), (0.98, 2.92, 0.12), (-0.98, 2.92, 0.12)], GLASS, glass=1)
    f.rect(-0.6, 3.04, 0.6, 3.24, k.display, r=0.02)
    f.band(0, 0.95, '#25282b')
    c.lamps([(0.9, 1.22)], bar=(0.28, 0.14))
    c.lamps([(0, 3.5)], r=0.06, n=6)
    c.coupler(0.72, out=0.4, size=0.3)


@vehicle('rbs-seconda', px=40)
def seconda(v):
    def after(c, end):
        if end:
            cabside(c, 2.0, z=(1.6, 2.92), foot=0.5, top=0.95)
            c.side.rect(c.length - 4.3, 1.45, c.length - 3.45, 3.0, '#27488f')

    k = Look(**{**RBS.__dict__, 'after': after, 'roof': '#4a4f53', 'gear': '#6d7377', 'edge': 3.3})
    w = [(1.0, 2.9), (3.1, 4.4), (6.7, 8.2), (8.4, 9.9), (10.1, 11.6), (13.9, 15.2)]
    sister(
        v,
        'end',
        19.7,
        k,
        H=3.8,
        nose=leaning(3.8, 0.55),
        front=seconda_front,
        glass=False,
        win=w,
        doors=[5.55, 12.75],
        bogies=(2.6, 15.9),
        pans=[(2.6, True)],
    )
    sister(
        v,
        'mid',
        19.7,
        k,
        H=3.8,
        end=False,
        win=w + [(15.6, 17.1), (17.3, 18.6)],
        doors=[5.55, 12.75],
        bogies=(2.6, 17.1),
    )


# -- Forchbahn: red below, cream above, the cab's corners dark
CREAM = '#efe6c8'


def fb_paint(c, end):
    s = c.side
    L = c.length
    s.band(0, 1.36, '#d2202b')
    s.band(3.10, 3.22, '#d2202b')
    if end:
        s.poly([(L - 1.75, 1.45), (L + 1, 1.45), (L + 1, 3.10), (L - 1.75, 3.10)], '#3a3f44')
    s.rect(-1, 0, 1.15, 3.2, '#d2202b')


def fb_glass(c, end):
    if end:
        cabside(c, 1.6, z=(1.6, 2.9), foot=0.42, top=0.68)


FB = Look(CREAM, door='#4a4f54', paint=fb_paint, after=fb_glass, roof='#9ba0a3', skirt=(0.45, '#a81a24'), edge=3.22)
FBFACE = face(
    glass=((-0.96, 1.55, 0.96, 1.55), (0.92, 2.82)),
    mask=((-1.2, 1.42, 1.2, 1.42), (1.1, 3.08)),
    sign=(-0.62, 2.86, 0.62, 3.04),
    lamps=((0.82, 0.98),),
    foot=(1.12, '#d2202b'),
    top=(3.1, '#9ba0a3'),
    chin=[(1.12, 1.42, CREAM)],
    coupler=0.62,
)


@vehicle('forch-be46', px=48)
def forch(v):
    sister(
        v,
        'end',
        12.2,
        FB,
        W=2.4,
        H=3.6,
        Z0=0.32,
        sect=section(2.4, 3.6, 0.32, wall=3.05),
        nose=upright(3.6, 0.30),
        front=FBFACE,
        glass=False,
        win=[(1.3, 2.6), (4.6, 6.0), (6.2, 7.6), (9.6, 10.3)],
        doors=[3.65, 8.6],
        bogies=(-0.25, 9.6),
        zwin=(1.55, 2.8),
        zdoor=(0.38, 2.6),
        n=2,
        pans=[(2.3, True)],
        wheel=0.7,
        base=1.8,
    )


# -- Littorail (Neuchatel - Boudry), once of the Trogenerbahn: green, white, a dark ribbon
def lit_paint(c, end):
    s = c.side
    s.band(0, 1.08, '#6abf3a')
    s.band(1.45, 3.02, '#2c3135')
    s.band(3.12, 3.24, '#6abf3a')


def lit_glass(c, end):
    if end:
        cabside(c, 1.9, z=(1.62, 2.92), foot=0.7, top=1.2)
        L = c.length
        c.side.poly([(L - 0.42, 1.0), (L + 1, 1.0), (L + 1, 3.4), (L - 1.05, 3.4), (L - 0.42, 1.5)], '#f1f2f2')


LIT = Look(
    '#f1f2f2', door='#6abf3a', paint=lit_paint, after=lit_glass, roof='#a6abae', skirt=(0.45, '#4f9a2a'), edge=3.3
)


@vehicle('transn-littorail', px=44)
def lit(v):
    sister(
        v,
        'end',
        17.8,
        LIT,
        W=2.4,
        H=3.7,
        sect=section(2.4, 3.7, 0.36, wall=3.1),
        nose=leaning(3.7, 0.75),
        front=face(
            glass=((-0.94, 1.6, 0.94, 1.6), (0.86, 2.92)),
            sign=(-0.55, 2.7, 0.55, 2.88),
            lamps=((0.82, 1.28),),
            square=(0.28, 0.15),
            foot=(1.05, '#6abf3a'),
            coupler=0.65,
        ),
        glass=False,
        win=[(1.0, 2.5), (2.7, 4.2), (6.6, 8.2), (8.4, 10.0), (10.2, 11.8), (12.0, 13.6), (13.8, 15.2)],
        doors=[5.4],
        bogies=(2.4, 14.6),
        pans=[(3.0, True)],
    )


# -- Zweisimmen - Lenk ("Lenkerpendel"): gold, its windows one dark ribbon
GOLD = '#b08a35'


def lenk_glass(c, end):
    if end:
        cabside(c, 2.4, z=(1.6, 2.98), foot=0.62, top=1.25)


LENK = Look(
    GOLD,
    door='#9a7628',
    after=lenk_glass,
    band=(1.5, 2.98, '#1c1f22'),
    roof='#8f9498',
    skirt=(0.5, '#6f571f'),
    edge=3.3,
)


@vehicle('mob-lenk', px=40)
def lenk(v):
    sister(
        v,
        'end',
        17.4,
        LENK,
        nose=Nose(
            top=[(0, 1.15), (0.15, 1.6), (1.0, 2.95), (1.4, 3.4), (2.0, 3.86)],
            low=[(0, 0.5), (0.4, 0.38)],
            wide=[(0, 0.76), (0.15, 0.87), (1.0, 0.97), (1.4, 1)],
            rings=6,
        ),
        front=face(
            glass=((-1.02, 1.62, 1.02, 1.62), (0.9, 3.0)),
            mask=((-1.1, 1.22, 1.1, 1.22), (0.95, 3.25)),
            lamps=((0.88, 1.36),),
        ),
        glass=False,
        doors=[12.6],
        win=[(0.9, 2.6), (2.8, 4.5), (4.7, 6.4), (6.6, 8.3), (8.5, 10.2), (10.4, 11.7)],
        bogies=(2.4, 13.9),
        pans=[(2.8, True)],
    )
    sister(v, 'mid', 17.0, LENK, end=False)
