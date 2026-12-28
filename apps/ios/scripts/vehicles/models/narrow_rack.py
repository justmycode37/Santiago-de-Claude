"""The rack railways: Wengernalp, Jungfrau, Rigi, Pilatus, Rochers-de-Naye, Monte Generoso and the steep lines of the Appenzeller Bahnen and the Chablais."""

from kit import vehicle, Nose, shade
from ._narrow import Look, sister, slab, face, section, upright, leaning, cabside, BLACK, DARK, GLASS


def row(a, b, n, gap=0.18):
    w = (b - a + gap) / n
    return [(a + i * w, a + (i + 1) * w - gap) for i in range(n)]


def panes(half, z0, z1, posts=(0.0,), gap=0.09):
    """The panes of an old, upright front: from -half to half, with posts at these places."""
    e = [-half] + sorted(posts) + [half]
    return [
        (a + (gap / 2 if i else 0), z0, b - (gap / 2 if i < len(e) - 2 else 0), z1)
        for i, (a, b) in enumerate(zip(e, e[1:]))
    ]


def cabpane(x=(0.45, 1.5), z=(1.8, 2.85), both=False):
    """The cab's side windows of an upright front, for `after`."""

    def after(c, end):
        if not end:
            return
        L = c.length
        c.side.window(L - x[1], z[0], L - x[0], z[1])
        if both:
            c.side.window(x[0], z[0], x[1], z[1])

    return after


# -- Wengernalpbahn: yellow over green. The "Pano" trains have dark window fields and glass in the edges of the roof.
WY, WG = '#f2c21a', '#1f6b3a'


def pano_paint(c, end):
    s = c.side
    L = c.length
    s.band(0, 1.02, WG)
    s.band(1.02, 1.12, WY)
    s.band(1.12, 1.24, WG)
    s.band(1.58, 2.94, '#3a4046')
    s.band(2.94, 3.12, WY)
    if end:
        s.rect(L - 1.9, 1.58, L + 1, 2.94, '#3a4046')


def pano_after(c, end):
    r = c.roof
    L = c.length
    # (the slanting panes over the windows)
    for y in (-1, 1):
        r.rect(0.4, min(y * 0.78, y * 1.06), L - (2.2 if end else 0.4), max(y * 0.78, y * 1.06), GLASS, glass=1)
    cabpane((0.4, 1.7), (1.66, 2.86))(c, end)


PANO = Look(
    WY, door=WY, paint=pano_paint, after=pano_after, roof=WY, skirt=(0.42, '#17502b'), edge=3.12, gear='#9aa0a4'
)
WABQ = dict(
    W=2.4,
    H=3.5,
    Z0=0.4,
    sect=section(2.4, 3.5, 0.4, wall=3.0, crown=0.8),
    glass=False,
    zwin=(1.66, 2.86),
    gauge=0.8,
    base=1.75,
    wheel=0.68,
)


def pano_front(c, k, front=True):
    slab(
        c,
        k,
        front,
        glass=((-1.0, 1.66, 1.0, 1.66), (0.96, 2.88)),
        mask=((-1.2, 1.58, 1.2, 1.58), (1.2, 2.96)),
        lamps=((0.84, 1.36),),
        square=(0.24, 0.2),
        foot=(1.12, WG),
        coupler=0.7,
        sign=(-0.3, 3.08, 0.3, 3.3),
    )


@vehicle('wab-pano', px=52)
def pano(v):
    sister(
        v,
        'end',
        15.4,
        PANO,
        nose=upright(3.5, 0.10),
        front=pano_front,
        win=[(0.6, 2.2), (2.4, 4.0), (6.4, 8.0), (8.2, 9.8), (10.0, 11.6), (11.8, 13.4)],
        doors=[5.2],
        bogies=(2.4, 12.4),
        pans=[(2.8, True)],
        spare=(0.7, 4.8),
        n=1,
        **WABQ,
    )
    sister(
        v,
        'mid',
        14.2,
        PANO,
        end=False,
        win=row(0.6, 5.7, 3) + row(8.5, 13.6, 3),
        doors=[7.1],
        bogies=(2.4, 11.8),
        n=0,
        **WABQ,
    )


def wabold_paint(c, end):
    s = c.side
    s.band(0, 1.18, WG)
    s.band(1.02, 1.08, WY)
    s.band(1.34, 1.42, '#c8322a')


WABO = Look(WY, door=WY, paint=wabold_paint, after=cabpane(), roof='#8f9599', skirt=(0.45, '#17502b'), edge=3.14)


@vehicle('wab-bdhe', px=52)
def wabold(v):
    sister(
        v,
        'end',
        14.6,
        WABO,
        nose=upright(3.5, 0.14),
        front=face(
            glass=panes(1.02, 1.68, 2.84),
            lamps=((0.82, 1.42),),
            square=(0.24, 0.17),
            foot=(1.18, WG),
            chin=[(1.2, 1.26, WY)],
            coupler=0.7,
        ),
        win=row(0.6, 4.4, 3) + row(6.4, 12.4, 4),
        doors=[5.4],
        bogies=(2.4, 11.8),
        pans=[(3.0, True)],
        n=3,
        **WABQ,
    )


# -- Jungfraubahn: red, the older cars with yellow lines
JR = '#d01f26'
JBQ = dict(
    W=2.65, H=3.7, Z0=0.4, sect=section(2.65, 3.7, 0.4, wall=3.15, crown=0.84), glass=False, base=2.0, wheel=0.73
)


def jb_front(c, k, front=True):
    slab(
        c,
        k,
        front,
        glass=((-1.08, 1.6, 1.08, 1.6), (1.05, 2.96)),
        mask=((-1.32, 1.38, 1.32, 1.38), (1.24, 3.36)),
        lamps=((0.92, 1.22),),
        square=(0.34, 0.12),
        foot=(0.7, DARK),
        sign=(-0.5, 3.04, 0.5, 3.24),
    )


def jb_after(c, end):
    if end:
        L = c.length
        c.side.rect(L - 0.5, 1.38, L + 1, 3.15, BLACK)
        c.side.window(L - 1.8, 1.7, L - 0.55, 2.94, frame=0)


JB = Look(
    JR,
    door=JR,
    band=(1.5, 3.02, BLACK),
    after=jb_after,
    roof='#8a2228',
    skirt=(0.6, '#3a3f43'),
    edge=3.3,
    gear='#9aa0a4',
)


@vehicle('jb-bhe48', px=44)
def jb(v):
    sister(
        v,
        'end',
        15.4,
        JB,
        nose=upright(3.7, 0.12),
        front=jb_front,
        win=row(0.6, 4.2, 2) + row(6.4, 13.2, 4),
        doors=[5.3],
        bogies=(2.4, 12.4),
        pans=[(2.8, True)],
        n=3,
        **JBQ,
    )
    sister(
        v,
        'mid',
        14.6,
        JB,
        end=False,
        win=row(0.6, 5.9, 3) + row(8.7, 14.0, 3),
        doors=[7.3],
        bogies=(2.4, 12.2),
        n=3,
        **JBQ,
    )


def jbo_paint(c, end):
    s = c.side
    [s.band(z, z + 0.06, '#f3c522') for z in (1.06, 1.2)]
    s.band(3.06, 3.14, '#f3c522')


JBO = Look(JR, door=JR, paint=jbo_paint, after=cabpane(), roof='#a4a9ac', skirt=(0.6, '#5b6064'), edge=3.24)


@vehicle('jb-bdhe48', px=44)
def jbold(v):
    sister(
        v,
        'end',
        15.7,
        JBO,
        nose=upright(3.7, 0.18),
        front=face(
            glass=panes(1.12, 1.7, 2.92, (0.25,)),
            lamps=((0.92, 1.4),),
            square=(0.3, 0.18),
            chin=[(1.02, 1.12, '#f3c522'), (1.18, 1.24, '#f3c522')],
            foot=(0.66, '#8a9094'),
        ),
        win=row(0.6, 4.6, 3) + row(7.0, 13.6, 4),
        doors=[5.8],
        bogies=(2.5, 12.6),
        pans=[(3.0, True)],
        n=3,
        **JBQ,
    )


# -- Rigi Bahnen, the trains of 2021: white, the dark windows stepping up and down, champagne at the cabs and doors
GOLD = '#a08f66'


def rigi_paint(c, end):
    s = c.side
    L = c.length
    x = 9.3 if end else 0
    D = c_door = L * 0.40
    T = 3.08
    # one outline: high in the saloon, down to the floor beside the door and at the joint
    s.poly(
        [
            (-1, T),
            (-1, 0.95),
            (1.1, 0.95),
            (2.0, 1.72),
            (D - 2.1, 1.72),
            (D - 1.3, 1.0),
            (D + 1.3, 1.0),
            (D + 2.1, 1.72),
            (L - 0.4, 1.72),
            (L - 0.4, T),
        ],
        BLACK,
    )
    if end:
        s.poly([(L - 3.1, 0), (L - 2.3, 1.72), (L - 2.3, 5), (L + 1, 5), (L + 1, 0)], GOLD)


def rigi_after(c, end):
    if end:
        L = c.length
        s = c.side
        s.poly(
            [(L - 1.95, 1.72, 0.08), (L - 0.5, 1.72, 0.08), (L - 0.62, 3.0, 0.08), (L - 1.95, 3.0, 0.08)],
            GLASS,
            glass=1,
        )
        c.roof.rect(L - 2.3, -2, L + 1, 2, GOLD)


def rigi_front(c, k, front=True):
    f = c.front
    f.fill(GOLD)
    f.poly(
        [
            (-0.98, 0.75),
            (0.98, 0.75),
            (1.12, 1.0),
            (1.06, 3.1),
            (0.86, 3.42),
            (-0.86, 3.42),
            (-1.06, 3.1),
            (-1.12, 1.0),
        ],
        BLACK,
    )
    f.poly([(-0.94, 1.72, 0.05), (0.94, 1.72, 0.05), (0.90, 3.04, 0.05), (-0.90, 3.04, 0.05)], GLASS, glass=1)
    f.rect(-0.42, 1.42, 0.42, 1.6, '#e8e8e4', r=0.02)
    c.lamps([(0.9, 0.98)], bar=(0.09, 0.4))
    c.lamps([(0, 3.28)], bar=(0.5, 0.07))
    c.coupler(0.62, out=0.25, size=0.3)


RIGI = Look(
    '#f0f1f0',
    door=GOLD,
    paint=rigi_paint,
    after=rigi_after,
    roof='#d3d5d4',
    skirt=(0.5, '#b9bcbb'),
    edge=3.3,
    gear='#4a4f53',
)


@vehicle('rigi-bhe46', px=44)
def rigi(v):
    sister(
        v,
        'end',
        16.4,
        RIGI,
        W=2.65,
        H=3.75,
        Z0=0.4,
        sect=[(1.22, 0.4), (1.325, 0.62, 0.05), (1.325, 2.95, 0.06), (1.02, 3.6, 0.06), (0.9, 3.72, 0.05), (0, 3.75)],
        nose=Nose(
            top=[(0, 3.3), (0.25, 3.75)],
            low=[(0, 0.75), (0.35, 0.45)],
            wide=[(0, 0.88), (0.25, 1)],
            rings=3,
            straight=True,
        ),
        front=rigi_front,
        glass=False,
        win=row(0.3, 4.7, 2) + row(8.6, 13.9, 3),
        doors=[6.56],
        zwin=(1.82, 2.96),
        bogies=(-0.25, 13.2),
        base=2.0,
        wheel=0.76,
        gauge=1.435,
        pans=[(3.0, True)],
        n=4,
    )


# -- Rigi, the older trains: red from Vitznau, blue and white from Arth-Goldau
def old_rigi(c1, c2, z):
    def paint(c, end):
        s = c.side
        s.band(0, z, c2)
        s.band(z, z + 0.05, '#f2f3f3')

    return Look(
        c1,
        door=c1,
        paint=paint,
        after=cabpane((0.4, 1.3), both=True),
        roof='#b4b9bb',
        skirt=(0.6, '#4a4f53'),
        edge=3.26,
    ), face(glass=panes(1.12, 1.74, 2.84, (-0.42, 0.42)), lamps=((0.86, 1.36),), foot=(0.62, DARK), chin=[(0.6, z, c2)])


VRB, VRBF = old_rigi('#cf2229', '#cf2229', 1.46)
ARB, ARBF = old_rigi('#1b6db0', '#eef1f3', 1.52)
OLDQ = dict(
    W=2.7,
    H=3.7,
    Z0=0.5,
    sect=section(2.7, 3.7, 0.5, wall=3.1, crown=0.86),
    nose=upright(3.7, 0.12),
    glass=False,
    both=True,
    gauge=1.435,
    base=2.2,
    wheel=0.8,
    win=row(3.3, 12.2, 7),
    doors=[2.2, 13.3],
    bogies=(3.0, 12.4),
    spare=(3.6, 12.0),
    zdoor=(0.7, 2.75),
    wide=1.1,
)


@vehicle('rigi-vrb', px=52)
def vrb(v):
    sister(v, 'motor', 15.5, VRB, front=VRBF, pans=[(2.8, True)], n=0, **OLDQ)
    sister(v, 'trailer', 15.5, VRB, front=VRBF, n=0, **OLDQ)


@vehicle('rigi-arb', px=52)
def arb(v):
    sister(v, 'motor', 15.5, ARB, front=ARBF, pans=[(2.8, True)], n=0, **OLDQ)
    sister(v, 'trailer', 15.5, ARB, front=ARBF, n=0, **OLDQ)


# -- Pilatus: a red frame round black glass; its windows lean with the mountain
PR = '#d2222d'


def pil_side(c, end):
    s = c.side
    L = c.length
    s.poly([(0.28, 0.72, 0.15), (L - 0.95, 0.72, 0.15), (L - 0.35, 3.0, 0.15), (0.75, 3.0, 0.15)], BLACK)
    for i in range(8):
        x = 0.62 + i * 1.36
        s.poly([(x, 0.95, 0.06), (x + 1.18, 0.95, 0.06), (x + 1.5, 2.85, 0.06), (x + 0.32, 2.85, 0.06)], GLASS, glass=1)
    r = c.roof
    r.rect(0.5, -0.82, L - 0.5, 0.82, BLACK, r=0.15)
    [r.rect(1.9 + i * 1.36, -0.7, 3.06 + i * 1.36, 0.7, GLASS, r=0.06, glass=1) for i in range(7)]


def pil_front(c, k, front=True):
    f = c.front if front else c.rear
    f.fill(PR)
    f.rect(-0.9, 0.85, 0.9, 3.1, BLACK, r=0.14)
    f.rect(-0.8, 1.25, 0.8, 2.98, GLASS, r=0.1, glass=1)
    c.lamps([(0.55, 1.05)], bar=(0.32, 0.07), front=front)


@vehicle('pilatus-bhe22', px=70)
def pilatus(v):
    n = Nose(
        top=[(0, 3.1), (0.12, 3.28), (0.3, 3.35)], low=[(0, 0.5), (0.2, 0.42)], wide=[(0, 0.94), (0.2, 1)], rings=3
    )
    sister(
        v,
        'car',
        12.34,
        Look(PR, after=pil_side, roof=PR, skirt=None, edge=None),
        W=2.13,
        H=3.35,
        Z0=0.42,
        sect=[(0.98, 0.42), (1.065, 0.6, 0.06), (1.065, 3.05, 0.2), (0.86, 3.32, 0.1), (0, 3.35)],
        nose=n,
        front=pil_front,
        both=True,
        glass=False,
        win=[],
        doors=[],
        bogies=(),
        pans=[(1.1, False)],
        n=0,
    )
    c = v.cars[-1]
    for x in (2.2, 10.1):
        c.bogie(x, base=1.5, wheel=0.62, gauge=0.8)


# -- Rochers-de-Naye: cream over night blue, a cream line in the blue
def naye_paint(c, end):
    s = c.side
    s.band(0, 1.28, '#26406f')
    s.band(0.92, 1.1, '#efe7cd')


NAYE = Look(
    '#efe9d6',
    door='#e8d9a0',
    paint=naye_paint,
    band=(1.62, 2.86, '#2a3a55'),
    after=cabpane((0.4, 1.4), (1.72, 2.76)),
    roof='#b9bec1',
    skirt=(0.55, '#2c3136'),
    edge=3.12,
)


@vehicle('mvr-naye', px=52)
def naye(v):
    sister(
        v,
        'end',
        13.4,
        NAYE,
        W=2.45,
        H=3.55,
        Z0=0.45,
        sect=section(2.45, 3.55, 0.45, wall=3.02),
        nose=upright(3.55, 0.22),
        front=face(
            glass=panes(1.05, 1.68, 2.82), lamps=((0.84, 1.42),), foot=(1.26, '#26406f'), chin=[(0.92, 1.1, '#efe7cd')]
        ),
        glass=False,
        zwin=(1.72, 2.76),
        win=row(0.5, 4.6, 3) + row(6.5, 11.6, 4),
        doors=[5.55],
        gauge=0.8,
        base=1.8,
        wheel=0.7,
        bogies=(2.3, 10.8),
        pans=[(2.6, True)],
        n=3,
    )


# -- Monte Generoso: blue below, orange frames
MO, MB = '#ea5b21', '#1f7fc4'


def mg_paint(c, end):
    s = c.side
    s.band(0, 1.5, MB)
    s.band(1.02, 1.08, '#7fb9de')
    s.band(0.62, 0.74, MO)


MG = Look(
    MO,
    door=MB,
    paint=mg_paint,
    after=cabpane((0.35, 1.25), (1.72, 2.8)),
    roof='#c2c7c9',
    skirt=(0.6, '#2c3136'),
    edge=3.04,
)


@vehicle('mg-bhe48', px=56)
def mg(v):
    sister(
        v,
        'end',
        12.2,
        MG,
        W=2.35,
        H=3.45,
        Z0=0.45,
        sect=section(2.35, 3.45, 0.45, wall=2.95),
        nose=upright(3.45, 0.2),
        front=face(
            glass=((-0.98, 1.74, 0.98, 1.74), (0.93, 2.82)), lamps=((0.78, 1.24),), foot=(1.62, MB), top=(2.98, MB)
        ),
        glass=False,
        zwin=(1.66, 2.84),
        win=row(0.5, 4.2, 3) + row(5.9, 10.8, 4),
        doors=[5.05],
        gauge=0.8,
        base=1.7,
        wheel=0.66,
        bogies=(2.2, 9.9),
        pans=[(2.4, True)],
        n=3,
    )


# -- Appenzeller Bahnen, Gais - Altstaetten: a motor car, a coach and a driving trailer in red and grey
AR = '#d6242b'


def ab_paint(c, end):
    s = c.side
    s.band(1.62, 2.94, '#6c7277')
    s.band(0, 0.86, '#4a4f54')


ABZ = Look(
    AR,
    door='#dfe2e3',
    paint=ab_paint,
    after=cabpane((0.7, 1.9), (1.75, 2.85)),
    roof='#8c9296',
    skirt=(0.55, '#33383c'),
    edge=3.26,
)
ABFACE = face(
    glass=((-1.04, 1.74, 1.04, 1.74), (0.94, 2.9)),
    mask=((-1.12, 1.62, 1.12, 1.62), (1.0, 3.02)),
    lamps=((0.84, 1.36),),
    square=(0.3, 0.17),
    foot=(0.86, '#4a4f54'),
)
ABQ = dict(W=2.65, H=3.75, Z0=0.4, sect=section(2.65, 3.75, 0.4, wall=3.15), glass=False, zwin=(1.75, 2.82))


@vehicle('ab-bdeh44', px=44)
def abz(v):
    sister(
        v,
        'motor',
        18.2,
        ABZ,
        nose=leaning(3.75, 0.5),
        front=ABFACE,
        win=row(0.7, 4.4, 3) + row(6.4, 12.6, 5),
        doors=[5.4, 13.8],
        wide=1.15,
        bogies=(3.0, 15.0),
        pans=[(3.0, True)],
        **ABQ,
    )
    sister(
        v,
        'coach',
        17.6,
        ABZ,
        end=False,
        win=row(3.0, 14.6, 8),
        doors=[1.9, 15.7],
        wide=1.15,
        bogies=(3.0, 14.6),
        n=0,
        **ABQ,
    )
    sister(
        v,
        'cab',
        18.2,
        ABZ,
        nose=leaning(3.75, 0.5),
        front=ABFACE,
        win=row(0.7, 4.4, 3) + row(6.4, 12.6, 5),
        doors=[5.4, 13.8],
        wide=1.15,
        bogies=(3.0, 15.0),
        n=0,
        **ABQ,
    )


# -- Rorschach - Heiden: one light rack train, red and white
def rhb_paint(c, end):
    s = c.side
    L = c.length
    s.band(0, 1.5, AR)
    if end:
        s.poly([(L - 3.6, 0), (L - 2.2, 5), (L + 1, 5), (L + 1, 0)], AR)


HEID = Look(
    '#f1f2f2',
    door=AR,
    paint=rhb_paint,
    band=(1.64, 2.92, '#22272b'),
    after=lambda c, end: cabside(c, 2.3, z=(1.66, 2.9), foot=0.62, top=1.2) if end else None,
    face=AR,
    roof='#b4b9bc',
    skirt=(0.55, '#4a4f54'),
    edge=3.24,
)


@vehicle('ab-bdeh36', px=48)
def heiden(v):
    sister(
        v,
        'end',
        13.4,
        HEID,
        H=3.75,
        nose=leaning(3.75, 0.85),
        front=face(
            glass=((-1.06, 1.68, 1.06, 1.68), (0.96, 2.96)),
            lamps=((0.86, 1.3),),
            square=(0.3, 0.17),
            foot=(0.7, '#4a4f54'),
        ),
        glass=False,
        win=row(0.6, 4.4, 2) + row(6.4, 10.8, 3),
        doors=[5.4],
        bogies=(-0.25, 10.2),
        pans=[(2.8, True)],
        n=3,
        gauge=1.435,
    )


# -- Rheineck - Walzenhausen: one small car of 1958
WALZ = Look(
    '#cf2a2c',
    door='#cf2a2c',
    paint=lambda c, end: c.side.band(1.34, 1.42, '#ece6d4'),
    after=cabpane((0.3, 1.05), (1.74, 2.72), both=True),
    roof='#a9aeb1',
    skirt=(0.6, '#3a3f43'),
    edge=3.0,
)


@vehicle('ab-rhw', px=80)
def rhw(v):
    sister(
        v,
        'car',
        8.7,
        WALZ,
        W=2.4,
        H=3.35,
        Z0=0.5,
        sect=section(2.4, 3.35, 0.5, wall=2.85, crown=0.88),
        nose=upright(3.35, 0.2),
        front=face(
            glass=panes(0.98, 1.72, 2.72, (-0.36, 0.36)),
            lamps=((0.72, 1.12),),
            foot=(0.6, DARK),
            chin=[(1.34, 1.42, '#ece6d4')],
        ),
        both=True,
        glass=False,
        zwin=(1.7, 2.74),
        win=row(2.3, 6.4, 4),
        doors=[1.62, 7.08],
        wide=0.8,
        zdoor=(0.7, 2.7),
        gauge=1.2,
        base=3.0,
        wheel=0.7,
        bogies=(4.35,),
        pans=[(2.6, True)],
        n=1,
        spare=(3.8, 6.4),
    )


# -- Chablais. Aigle - Leysin: leaf green over pale green
LEAF, PALE = '#4fb63c', '#dfe9a6'


def al_paint(c, end):
    s = c.side
    L = c.length
    s.poly([(-1, 1.0), (L * 0.3, 1.0), (L * 0.62, 1.6), (L * 0.70, 5), (-1, 5)], LEAF)


AL = Look(
    PALE,
    door='#8d9296',
    paint=al_paint,
    after=cabpane((0.7, 2.0), (1.75, 2.85)),
    roof='#5b6165',
    skirt=(0.55, '#5b6165'),
    edge=3.2,
)
ALQ = dict(
    W=2.55,
    H=3.7,
    Z0=0.45,
    sect=section(2.55, 3.7, 0.45, wall=3.1),
    nose=leaning(3.7, 0.45),
    glass=False,
    zwin=(1.75, 2.82),
    win=row(0.7, 4.0, 3) + row(6.0, 11.6, 5),
    doors=[5.0, 12.7],
    wide=1.1,
    bogies=(2.8, 13.6),
)


@vehicle('tpc-al', px=48)
def al(v):
    f = face(
        glass=panes(1.08, 1.8, 2.88),
        lamps=((0.8, 1.2),),
        foot=(0.6, '#5b6165'),
        chin=[(1.34, 1.8, LEAF)],
        top=(2.98, '#4a5054'),
    )
    sister(v, 'motor', 16.6, AL, front=f, pans=[(3.0, True)], **ALQ)
    sister(v, 'cab', 16.6, AL, front=f, n=0, **ALQ)


# Aigle - Le Sepey - Les Diablerets: the cars of 1987, both ends alike
def asd_paint(c, end):
    s = c.side
    L = c.length
    s.poly([(L * 0.24, 1.1), (L * 0.76, 1.1), (L * 0.82, 5), (L * 0.18, 5)], LEAF)
    [s.rect(a, 1.62, b, 3.2, LEAF) for a, b in ((-1, 1.3), (L - 1.3, L + 1))]


ASD = Look(
    PALE,
    door='#5b6165',
    paint=asd_paint,
    after=cabpane((0.3, 1.1), (1.76, 2.8), both=True),
    roof='#5b6165',
    skirt=(0.6, '#4a4f54'),
    edge=3.2,
)


@vehicle('tpc-asd', px=48)
def asd(v):
    sister(
        v,
        'car',
        17.4,
        ASD,
        W=2.65,
        H=3.7,
        Z0=0.45,
        sect=section(2.65, 3.7, 0.45, wall=3.1),
        nose=upright(3.7, 0.16),
        front=face(
            glass=panes(1.12, 1.74, 2.9, (-0.36, 0.36)),
            lamps=((0.86, 1.36),),
            square=(0.3, 0.18),
            foot=(0.62, '#4a4f54'),
            chin=[(1.12, 3.02, LEAF)],
            top=(3.02, '#2c3136'),
        ),
        both=True,
        glass=False,
        zwin=(1.76, 2.8),
        win=row(3.4, 14.0, 7),
        doors=[2.3, 15.1],
        wide=1.2,
        bogies=(3.2, 14.2),
        pans=[(3.6, False)],
        spare=(5.0, 14.0),
        n=3,
    )


# Bex - Villars - Bretaye: yellow, red ends, roof and foot, blue doors
def bvb_paint(c, end):
    s = c.side
    L = c.length
    s.band(0, 0.92, '#cf2a2c')
    s.band(3.0, 5, '#cf2a2c')
    if end:
        s.poly([(L - 1.9, 0), (L - 0.95, 1.5), (L - 2.3, 5), (L + 1, 5), (L + 1, 0)], '#cf2a2c')


BVB = Look(
    '#f4c31d',
    door='#2f79c0',
    paint=bvb_paint,
    after=lambda c, end: cabside(c, 2.4, z=(1.66, 2.86), foot=0.62, top=1.2) if end else None,
    face='#cf2a2c',
    roof='#b23a35',
    skirt=(0.5, '#7d1f20'),
    edge=3.3,
)


@vehicle('tpc-bvb', px=44)
def bvb(v):
    sister(
        v,
        'end',
        15.9,
        BVB,
        W=2.5,
        H=3.7,
        Z0=0.4,
        sect=section(2.5, 3.7, 0.4, wall=3.1),
        nose=leaning(3.7, 0.85),
        front=face(glass=((-1.0, 1.5, 1.0, 1.5), (0.92, 2.94)), lamps=((0.8, 1.2),), square=(0.28, 0.16)),
        glass=False,
        zwin=(1.7, 2.8),
        win=row(0.7, 4.4, 3) + row(6.6, 12.9, 4),
        doors=[5.5],
        bogies=(2.6, 12.8),
        pans=[(3.0, True)],
        n=4,
    )
