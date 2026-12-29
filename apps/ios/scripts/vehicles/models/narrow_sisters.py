"""Stadler's metre gauge trains since 2010: one body, a dozen railways. Lengths off the data sheets where there is one (CJ, BOB, AB, LEB), else shared out from the whole."""

from kit import vehicle, shade
from ._narrow import Look, domefront, sister, bow, cabglass, stretch, WIN, DARK, BLACK, GREY, GLASS

WHITE = '#f1f2f2'


# -- Chemins de fer du Jura: red with a cream line, the hood light grey
CJRED = '#d4202c'


def cj_paint(c, end):
    c.side.band(1.0, 1.38, '#ece6d4')
    c.side.band(3.26, 3.36, '#ece6d4')


CJ = Look(CJRED, door='#ece6d4', paint=cj_paint, arch='#c9cccd', face=CJRED, maskz=(1.80, 3.10), roof='#9b9fa2')


@vehicle('cj-abe412', px=40)
def cj412(v):
    sister(v, 'end', 17.6, CJ, pans=[(3.2, True)])
    sister(v, 'mid', 15.6, CJ, end=False)


# -- Morges-Biere-Cossonay: cream, green hills along the foot, the hood green
def mbc_paint(c, end):
    s = c.side
    L = c.length
    G = '#12805a'
    s.poly(
        [
            (-1, 0),
            (-1, 1.55),
            (L * 0.10, 1.62),
            (L * 0.22, 1.25),
            (L * 0.32, 0.98),
            (L * 0.42, 1.15),
            (L * 0.55, 1.62),
            (L * 0.68, 1.45),
            (L * 0.80, 1.0),
            (L * 0.88, 0.62),
            (L * 0.9, 0),
        ],
        G,
        smooth=True,
    )


MBC = Look(
    '#efe9d8', door='#12805a', paint=mbc_paint, arch='#12805a', face='#efe9d8', maskz=(1.70, 3.45), roof='#8d9396'
)


@vehicle('mbc-be44', px=40)
def mbc(v):
    sister(v, 'end', 18.95, MBC, pans=[(3.4, True)])
    sister(v, 'mid', 17.9, MBC, end=False)


# -- Travys (Yverdon - Ste-Croix): silver grey over white, the hood carmine
def travys_paint(c, end):
    s = c.side
    s.band(1.55, 3.4, '#a9a9b2')
    s.band(0.62, 1.55, '#ececee')


TRAVYS = Look(
    '#ececee',
    door='#b5203a',
    paint=travys_paint,
    arch='#b5203a',
    face='#b5203a',
    maskz=(1.78, 3.62),
    roof='#85888d',
    bumper='#ececee',
)


@vehicle('travys-be44', px=40)
def travys(v):
    sister(v, 'end', 18.95, TRAVYS, pans=[(3.4, True)])
    sister(v, 'mid', 17.9, TRAVYS, end=False)


# -- Nyon - St-Cergue - Morez: red, the hood white
NSTCM = Look(
    '#d9231f', door='#f2f2f0', arch='#f2f2f0', face='#f2f2f0', maskz=(1.80, 3.66), roof='#8a9094', lamps=((0.86, 1.55),)
)


def nstcm_after(c, end):
    if end:
        c.front.band(0.62, 1.22, '#d9231f')


NSTCM.after = nstcm_after


@vehicle('nstcm-abe48', px=40)
def nstcm(v):
    sister(v, 'end', 18.9, NSTCM, pans=[(3.4, True)])


# -- Lausanne - Echallens - Bercher: white, thin green lines, a black face
LEBG = '#1f9a45'


def leb_paint(c, end):
    c.side.band(0.78, 0.88, LEBG)
    c.side.band(3.12, 3.40, LEBG)


HOOD = '#434b51'


def leb_bow(c, end):
    if not end:
        return
    L = c.length
    H = c.height
    c.side.line(
        [(L - 0.62, 0.9), (L - 0.62, 1.5), (L - 1.05, 2.5), (L - 1.62, 3.2), (L - 1.95, 3.26)],
        0.13,
        '#7ec13a',
        smooth=True,
    )


def leb_front(c, k):
    domefront(c, k)
    c.front.band(0.62, 1.26, '#eef0ee')
    c.front.band(1.10, 1.16, '#7ec13a')


def leb3_paint(c, end):
    c.side.band(0.86, 0.96, '#7ec13a')
    c.side.band(3.10, 3.40, '#7ec13a')


LEB3 = Look(
    '#e9ecec',
    door='#7ec13a',
    paint=leb3_paint,
    after=leb_bow,
    arch=HOOD,
    face=HOOD,
    mask='#2a3035',
    maskz=(1.66, 3.66),
    lamps=((0.88, 1.48),),
    roof='#6d757b',
    skirt=(0.55, '#c9cdcd'),
)
LEB = Look(
    '#eef0ee',
    door=LEBG,
    paint=leb_paint,
    arch='#eef0ee',
    maskz=(1.38, 3.66),
    lamps=((0.88, 1.42),),
    roof='#878d91',
    skirt=(0.6, '#eef0ee'),
)


@vehicle('leb-rbe48', px=40)
def leb2(v):
    sister(
        v,
        'end',
        20.4,
        LEB,
        pans=[(3.4, True)],
        win=stretch([w for i, w in enumerate(WIN) if i not in (3,)], 20.4 / 19.1),
        doors=[5.9 * 1.07, 10.95 * 1.07][1:],
    )


@vehicle('leb-be48', px=40)
def leb3(v):
    sister(
        v,
        'end',
        15.8,
        LEB3,
        front=leb_front,
        pans=[(3.0, True)],
        win=[(1.2, 2.9), (3.1, 4.8), (7.6, 9.4), (9.6, 11.4)],
        doors=[6.2],
    )
    sister(
        v,
        'mid',
        11.6,
        LEB3,
        end=False,
        win=[(0.8, 2.4), (2.6, 4.4), (7.2, 9.0), (9.2, 10.8)],
        doors=[5.8],
        bogies=(2.0, 9.6),
        n=3,
    )


# -- Bremgarten-Dietikon ("Diamant"): white over grey, a blue and a red line, the hood dark blue grey
def bd_paint(c, end):
    s = c.side
    L = c.length
    s.band(0.5, 1.22, '#8c9298')
    s.band(1.22, 1.30, '#c8202e')
    s.band(1.30, 1.52, '#2b3f7e')
    if end:
        s.poly([(L * 0.5, 0.86), (L * 0.62, 1.22), (L + 1, 1.22), (L + 1, 0.5), (L * 0.5, 0.5)], '#8c9298')


BD = Look(
    '#eceeef',
    door='#c8202e',
    paint=bd_paint,
    arch='#4a5362',
    maskz=(1.42, 3.5),
    face='#2b3f7e',
    lamps=((0.88, 1.30),),
    roof='#7d848c',
    skirt=(0.6, '#7b8187'),
    bumper='#8c9298',
)


def bd_after(c, end):
    if end:
        c.side.poly(
            [(c.length - 1.1, 0.5), (c.length + 1, 0.5), (c.length + 1, 1.22), (c.length - 1.0, 1.22)], '#8c9298'
        )
        c.front.band(1.08, 1.2, '#c8202e')


BD.after = bd_after


@vehicle('ava-diamant', px=40)
def bd(v):
    sister(v, 'end', 18.2, BD, pans=[(3.2, True)])


# -- Aargau Verkehr ("Saphir"): dark blue ends under huge white strokes, white in the middle
NAVY = '#26316f'


def ava_paint(c, end):
    s = c.side
    L = c.length
    s.fill('#eef0f2')
    if end:
        s.poly([(L * 0.36, 0), (L * 0.36, 5), (L + 1, 5), (L + 1, 0)], NAVY)


def ava_strokes(c, end):
    if not end:
        return
    x = c.length * 0.5
    for a, b in ((0, 1.35), (1.5, 2.85), (3.0, 4.35)):
        c.side.line([(x + a, 0.72), (x + b, 3.28)], 0.55, '#eef0f2')


AVA = Look(
    NAVY,
    door=None,
    paint=ava_paint,
    after=ava_strokes,
    arch='#eef0f2',
    face=NAVY,
    maskz=(1.42, 3.6),
    lamps=((0.84, 1.40),),
    roof='#8b9198',
    skirt=(0.6, NAVY),
)


@vehicle('ava-saphir', px=40)
def ava(v):
    sister(v, 'end', 20.0, AVA, pans=[(3.4, True)])
    sister(v, 'mid', 17.6, AVA, end=False)


# -- Centovalli: champagne, a blue field under the windscreen
BEIGE = '#d3c49c'


def fart_paint(c, end):
    s = c.side
    L = c.length
    if end:
        s.poly([(-1, 5), (-1, 0), (L * 0.44, 0), (L * 0.50, 5)], '#ddd9cc')
        s.poly([(-1, 0), (-1, 1.15), (L * 0.52, 1.15), (L * 0.60, 0.62), (L * 0.6, 0)], '#3b3d40')
    else:
        s.fill('#ddd9cc')
        s.band(0, 1.15, '#3b3d40')


FART = Look(
    BEIGE,
    door='#3b3d40',
    paint=fart_paint,
    arch=BEIGE,
    face=BEIGE,
    maskz=(1.78, 3.70),
    lamps=((0.78, 1.50),),
    roof='#c9c2ad',
    skirt=(0.55, '#3b3d40'),
    bumper=BEIGE,
)


def fart_after(c, end):
    s = c.side
    s.rect(c.length * 0.45, 3.08, c.length * 0.62, 3.18, '#f0d020') if end else None


FART.after = fart_after


def fart_front(c, k):
    domefront(c, k)
    c.front.poly([(-0.98, 1.80), (0.98, 1.80), (0.90, 1.36, 0.1), (0, 1.20, 0.4), (-0.90, 1.36, 0.1)], '#1c62b4')
    c.front.circle(0.78, 1.52, 0.13, '#22272b')
    c.front.circle(-0.78, 1.52, 0.13, '#22272b')


@vehicle('fart-abe', px=40)
def fart(v):
    sister(v, 'end', 16.8, FART, pans=[(3.0, True)], front=fart_front)
    sister(v, 'mid', 13.7, FART, end=False, win=[(0.9, 2.6), (2.8, 5.4), (8.3, 10.9), (11.1, 12.8)], doors=[6.85], n=3)


# -- Appenzeller Bahnen "Walzer": red all round, one dark ribbon of windows
AB = Look(
    '#d8232a',
    door='#e9ebeb',
    band=(1.58, 2.98, BLACK),
    arch='#d8232a',
    maskz=(1.28, 3.72),
    lamps=((0.88, 1.40),),
    roof='#c4343a',
    gear='#8f9498',
    skirt=(0.6, '#8c2025'),
)


@vehicle('ab-walzer', px=40)
def walzer(v):
    sister(v, 'end', 18.8, AB, H=3.99, pans=[(3.4, True)])
    sister(v, 'mid', 18.675, AB, end=False, H=3.99)


# -- Frauenfeld - Wil: white with broad red bows
def fw_paint(c, end):
    s = c.side
    L = c.length
    for a in (0.02, 0.26, 0.52, 0.74) if end else (0.1, 0.5, 0.8):
        x = a * L
        s.poly(
            [
                (x, 0),
                (x + 0.5, 1.4),
                (x + 1.9, 3.0),
                (x + 2.6, 3.9),
                (x + 4.0, 3.9),
                (x + 2.6, 2.4),
                (x + 1.7, 0.9),
                (x + 1.5, 0),
            ],
            '#cf1f2d',
            smooth=True,
        )


FW = Look(
    '#f1f2f2',
    door='#25282b',
    paint=fw_paint,
    band=(1.6, 2.98, BLACK),
    arch='#f1f2f2',
    maskz=(1.70, 3.62),
    roof='#8f959a',
    skirt=(0.55, '#f1f2f2'),
)


@vehicle('ab-fw', px=40)
def fw(v):
    sister(v, 'end', 18.2, FW, pans=[(3.2, True)])


# -- transN: white over green, a black face
TNG = '#7cc242'


def tn_paint(c, end):
    s = c.side
    L = c.length
    s.poly(
        [
            (-1, 0),
            (-1, 1.5),
            (L * 0.2, 1.5, 0.3),
            (L * 0.24, 1.12, 0.3),
            (L * 0.66, 1.12, 0.3),
            (L * 0.70, 1.5, 0.3),
            (L + 1, 1.5),
            (L + 1, 0),
        ],
        TNG,
    )


TN = Look(
    '#f1f2f2',
    door=TNG,
    paint=tn_paint,
    band=(1.62, 2.98, BLACK),
    arch='#f1f2f2',
    face=TNG,
    maskz=(1.42, 3.68),
    lamps=((0.86, 1.52),),
    roof='#dfe2e2',
    skirt=(0.58, TNG),
)


@vehicle('transn-abe48', px=40)
def transn(v):
    sister(v, 'end', 18.4, TN, pans=[(3.2, True)])


# -- Bergbahn Lauterbrunnen - Muerren: yellow running into orange, the cab silver
def blm_paint(c, end):
    s = c.side
    L = c.length
    s.rect(-1, 0, L + 1, 5, '#f0c518', gradient=((0, 0), (L * 0.55, 0), '#ea8a1c', '#f0cf1c'))
    s.poly([(L - 3.5, 0), (L - 4.0, 1.6), (L - 3.3, 5), (L + 1, 5), (L + 1, 0)], '#b9bdc2')


BLM = Look(
    '#f0cf1c',
    door=None,
    paint=blm_paint,
    band=(1.62, 2.98, BLACK),
    arch='#b9bdc2',
    maskz=(1.80, 3.68),
    lamps=((0.84, 1.55),),
    roof='#8b9196',
    skirt=(0.55, '#5c6166'),
)


@vehicle('blm-be46', px=44)
def blm(v):
    sister(
        v,
        'end',
        14.6,
        BLM,
        pans=[(3.0, True)],
        win=[(1.2, 2.9), (3.1, 4.4), (6.6, 8.3), (8.5, 10.1)],
        doors=[5.5],
        bogies=(1.0, 10.9),
        n=3,
    )


# -- MOB: "Alpina", night blue over cream
CREAM, NIGHT = '#ece7d8', '#1d2440'


def mob_paint(c, end):
    s = c.side
    s.fill(CREAM)
    s.band(1.52, 5, NIGHT)
    L = c.length
    if end:
        s.poly([(L - 3.2, 1.52), (L - 1.6, 1.60), (L - 0.5, 1.35), (L + 1, 1.2), (L + 1, 1.7), (L - 3.2, 1.7)], NIGHT)


MOB = Look(
    CREAM,
    door=NIGHT,
    paint=mob_paint,
    band=(1.62, 2.98, '#12151f'),
    arch=NIGHT,
    face=CREAM,
    maskz=(1.52, 3.64),
    lamps=((0.88, 1.44),),
    roof='#9a9fa3',
    skirt=(0.5, '#4a4d52'),
    display='#e8e0c8',
)


@vehicle('mob-alpina', px=40)
def alpina(v):
    sister(v, 'end', 18.9, MOB, H=3.95, pans=[(3.4, True)])


# (the hood's bow over the side is the wall's own colour here: nothing to add)


# -- Transports publics du Chablais: leaf green over pale green
LEAF, PALE = '#4fb63c', '#dfe9a6'


def tpc_paint(c, end):
    s = c.side
    L = c.length
    s.fill(PALE)
    s.poly([(-1, 5), (-1, 0), (L * 0.26, 0), (L * 0.36, 1.3), (L * 0.52, 2.2), (L * 0.8, 5)], '#8ccb3f')
    s.poly([(-1, 5), (-1, 0), (L * 0.1, 0), (L * 0.2, 1.6), (L * 0.42, 5)], LEAF)


TPC = Look(
    PALE,
    door='#4d4596',
    paint=tpc_paint,
    arch=LEAF,
    face=PALE,
    maskz=(1.42, 3.4),
    lamps=((0.88, 1.52),),
    roof='#8b9196',
    skirt=(0.55, '#c8d58c'),
)
POWER = dict(win=[(0.5, 1.3, 1.9, 2.8)], doors=[], bogies=(2.0,), n=1)


@vehicle('tpc-surf', px=44)
def tpcsurf(v):
    sister(
        v,
        'end',
        15.6,
        TPC,
        pans=[],
        win=[(0.8, 2.6), (2.8, 4.6), (7.0, 8.7), (8.9, 10.5), (10.7, 12.2)],
        doors=[5.8],
        bogies=(11.6,),
        n=3,
    )
    sister(v, 'power', 4.4, TPC, end=False, pans=[(2.2, True)], **POWER)


# -- Vevey - Les Pleiades: the same train in the MOB's colours
@vehicle('mvr-surf', px=44)
def mvrsurf(v):
    sister(
        v,
        'end',
        15.6,
        MOB,
        pans=[],
        win=[(0.8, 2.6), (2.8, 4.6), (7.0, 8.7), (8.9, 10.5), (10.7, 12.2)],
        doors=[5.8],
        bogies=(11.6,),
        n=3,
    )
    sister(v, 'power', 4.4, MOB, end=False, pans=[(2.2, True)], **POWER)


# -- Berner Oberland-Bahn: blue with yellow fields, two white lines, the hood graphite
BLUE, YELLOW = '#24408e', '#f0cf3c'


def bob_paint(c, end):
    s = c.side
    L = c.length
    s.fill(BLUE)
    s.rect(0.3 if end else -1, 1.55, (L - 0.9) if end else L + 1, 3.0, YELLOW)
    s.band(1.02, 1.08, '#e8ecf4')
    s.band(1.16, 1.28, '#e8ecf4')
    s.rect(L * 0.36, 1.4, L * 0.5, 3.1, BLUE) if end else s.rect(L * 0.4, 1.4, L * 0.6, 3.1, BLUE)


BOB = Look(
    BLUE,
    door='#dfe4ea',
    paint=bob_paint,
    arch='#4c5158',
    face=YELLOW,
    maskz=(1.80, 3.6),
    lamps=((0.86, 1.52),),
    roof='#5b6066',
    bumper=BLUE,
)


def bob_front(c, k):
    domefront(c, k)
    c.front.rect(-2, 0.62, 2, 1.22, BLUE)


@vehicle('bob-abdeh88', px=40)
def bob(v):
    sister(
        v,
        'end',
        15.7,
        BOB,
        H=4.02,
        front=bob_front,
        pans=[(2.6, True)],
        win=[(1.0, 2.5), (2.7, 4.2), (7.2, 9.0), (9.2, 11.0)],
        doors=[5.7],
        base=2.54,
        wheel=0.84,
    )
    sister(v, 'mid', 17.2, BOB, end=False, H=4.02, pans=[(4.0, True)], base=2.54, wheel=0.84)


# -- Mont-Blanc Express of 2026 (TMR and SNCF): white, a slanting field in red at the Swiss end and in blue at the French one
def tmr(colour):
    def paint(c, end):
        s = c.side
        L = c.length
        if end:
            s.poly(
                [(L * 0.30, 0), (L * 0.30, 5), (L - 3.0 - 2.4, 5), (L - 5.4, 3.3), (L - 3.4, 1.1), (L - 3.4, 0)], colour
            )

    def front(c, k):
        domefront(c, k)
        c.front.poly([(-1.0, 1.84), (1.0, 1.84), (0.92, 1.34, 0.12), (-0.92, 1.34, 0.12)], colour)
        [c.front.circle(s * 0.8, 1.55, 0.13, '#22272b') for s in (1, -1)]

    return Look(
        '#eef0f1',
        door='#eef0f1',
        paint=paint,
        band=(1.62, 2.98, BLACK),
        arch='#eef0f1',
        maskz=(1.78, 3.68),
        lamps=((0.8, 1.55),),
        roof='#a3a8ab',
        skirt=(0.85, '#2b2e31'),
    ), front


@vehicle('tmr-beh48', px=40)
def tmr48(v):
    for name, colour in (('ch', '#d3222a'), ('fr', '#1f8fd0')):
        k, f = tmr(colour)
        sister(
            v,
            name,
            17.2,
            k,
            front=f,
            pans=[(3.2, True)],
            win=[(1.0, 2.6), (2.8, 4.4), (4.6, 6.2), (8.8, 10.3), (10.5, 12.0), (12.2, 13.7)],
        )
    sister(
        v,
        'mid',
        12.6,
        tmr('#d3222a')[0],
        end=False,
        win=[(0.8, 2.4), (2.6, 4.8), (7.8, 10.0), (10.2, 11.8)],
        doors=[6.3],
        bogies=(2.0, 10.6),
        n=3,
    )
