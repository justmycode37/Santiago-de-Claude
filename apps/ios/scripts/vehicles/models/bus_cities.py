"""The town and country buses between Basel, Bern, Lucerne, Zürich and St. Gallen, but for PostAuto (bus_post.py): each operator's colours on the shared body."""

from kit import vehicle
from ._bus import Look, bus

WHITE, GREY = '#f4f6f7', '#dfe3e5'


def bands(*b):
    """Stripes from end to end, the same on the sides and on the ends: (from, to, colour)."""

    def sides(s, T, side):
        [s.band(*q) for q in b]

    def ends(f):
        [f.band(*q) for q in b]

    return dict(paint=sides, front=ends, rear=ends)


# -- Zug and Schwyz


@vehicle('bus-zvb', px=44)
def zvb(v):
    l = Look(base=WHITE, roof=WHITE, **bands((0.2, 0.62, '#1c3f95'), (0.86, 0.94, '#2f6fd0')))
    bus(v, 'solo', l)
    bus(v, 'artic', l)


@vehicle('bus-zvb-e', px=44)
def zvb_e(v):
    l = Look(base=WHITE, roof=WHITE, power='electric', paint=lambda s, T, side: s.band(0.84, 0.94, '#2c9f5c'))
    bus(v, 'solo2', l)
    bus(v, 'artic', l)


@vehicle('bus-aags', px=44)
def aags(v):
    red = '#d8202a'

    def sides(s, T, side):
        s.band(0.2, 0.44, red)
        s.poly([(T - 1.0, 0.2), (T + 1, 0.2), (T + 1, 1.0), (T - 0.4, 0.8)], red)

    def front(f):
        [
            f.poly([(k * 0.66, 0.2), (k * 2, 0.2), (k * 2, 1.02), (k * 1.1, 0.98), (k * 0.80, 0.62)], red)
            for k in (-1, 1)
        ]

    l = Look(base=WHITE, roof=WHITE, paint=sides, front=front, rear=lambda f: f.band(0.2, 0.5, red), mirrors=red)
    bus(v, 'solo2', l)
    bus(v, 'midi', l)
    bus(v, 'mini', Look(base=WHITE, roof=WHITE))


# -- Zürich and round about

VBZ = '#1f86cf'


def vbz(**k):
    return Look(base=WHITE, roof='#e9ecee', cap=WHITE, **{**bands((0.2, 0.66, VBZ)), **k})


@vehicle('bus-vbz', px=40)
def vbz_bus(v):
    bus(v, 'solo', vbz())
    bus(v, 'artic', vbz())
    bus(v, 'midi', vbz())
    bus(v, 'mini', vbz())


@vehicle('bus-vbz-e', px=44)
def vbz_e(v):
    l = vbz(power='electric')
    bus(v, 'solo', l)
    bus(v, 'artic', l)


@vehicle('bus-vbz-trolley', px=40)
def vbz_trolley(v):
    l = vbz(power='trolley')
    bus(v, 'artic', l)
    bus(v, 'double', l)


@vehicle('bus-vbg', px=44)
def vbg(v):
    l = Look(base=WHITE, roof=WHITE)
    bus(v, 'solo', l)
    bus(v, 'artic', l)
    bus(v, 'midi', l)


@vehicle('bus-vbg-e', px=44)
def vbg_e(v):
    green = '#55c22c'
    l = Look(base=green, roof=green, power='electric')
    bus(v, 'solo2', l)
    bus(v, 'artic', l)


@vehicle('bus-vzo', px=44)
def vzo(v):
    blue = '#1d2f7c'
    l = Look(
        base=blue, roof='#c9ced3', cap='#24282c', paint=lambda s, T, side: s.rect(-1, 0.74, T - 0.35, 1.3, '#e8ebe6')
    )
    bus(v, 'solo', l)
    bus(v, 'artic', l)
    bus(v, 'midi', l)


@vehicle('bus-szu', px=44)
def szu(v):
    red = '#e8432b'
    bus(v, 'solo2', Look(base=red, roof=red, power='electric'))
    bus(v, 'artic', Look(base=red, roof=red, power='electric'))
    bus(v, 'midi', Look(base=red, roof=red))


@vehicle('bus-winterthur', px=36)
def winterthur(v):
    red = '#d9222f'

    def sides(s, T, side):
        s.band(0.2, 0.62, red)
        s.rect(T - 0.75, 0, T + 1, 9, red)

    k = dict(base='#eceeef', roof=WHITE, paint=sides, front=lambda f: f.fill(red))
    bus(v, 'solo', Look(**k))
    bus(v, 'artic', Look(**k), prefix='d-')
    t = Look(power='trolley', after=lambda s, T, side: s.rect(T - 1.5, 2.54, T + 1, 9, red), **k)
    bus(v, 'artic', t)
    bus(v, 'double', t)


# -- the east and the north


@vehicle('bus-vbsg', px=40)
def vbsg(v):
    red = '#d81f2a'
    b = bands((0.2, 0.46, '#6c7276'))
    b['paint'] = lambda s, T, side: (s.band(0.2, 0.46, '#6c7276'), s.rect(0.35, 0.78, T - 0.4, 1.3, red))
    b['front'] = lambda f: (
        f.band(0.2, 0.46, '#6c7276'),
        f.poly([(-1.05, 1.1), (-0.7, 0.86), (0, 0.80), (0.7, 0.86), (1.05, 1.1)], red),
    )
    b['rear'] = lambda f: (f.band(0.2, 0.46, '#6c7276'), [f.rect(k * 1.0, 1.0, k * 2, 2.9, red) for k in (-1, 1)])
    t = Look(base=WHITE, roof=WHITE, power='trolley', **b)
    bus(v, 'artic', t)
    bus(v, 'double', t)
    bus(v, 'solo', Look(base=WHITE, roof=WHITE, **b))


@vehicle('bus-vbsh', px=38)
def vbsh(v):
    yellow = '#f6c800'
    l = Look(
        base=WHITE, roof='#d5d9dc', cap=WHITE, power='electric', **bands((0.2, 0.40, '#9da3a7'), (0.40, 0.70, yellow))
    )
    bus(v, 'solo', l)
    bus(v, 'artic', l)
    d = Look(base=WHITE, roof=WHITE, **bands((0.2, 0.58, yellow)))
    bus(v, 'midi', d)
    bus(v, 'artic', d, prefix='d-')


# -- Basel


@vehicle('bus-bvb', px=38)
def bvb(v):
    green = '#0c7a55'
    k = dict(base=green, roof=green, edge=WHITE, pillar=WHITE, power='electric')
    bus(v, 'solo', Look(**k))
    bus(v, 'artic', Look(**k))
    bus(v, 'double', Look(face='hess', **k))


@vehicle('bus-blt', px=44)
def blt(v):
    y, r = '#ffd800', '#e8452c'
    k = dict(base=y, paint=lambda s, T, side: s.rect(-1, 0.68, T - 1.6, 0.98, r))
    l = Look(roof=y, power='electric', **k)
    bus(v, 'solo2', l)
    bus(v, 'artic', l)
    bus(v, 'solo', Look(roof=y, doors=y, **k))
    bus(v, 'midi', Look(roof=y, **k))


@vehicle('bus-aagl', px=44)
def aagl(v):
    y = '#ffdd1c'
    l = Look(base=y, roof=y)
    bus(v, 'solo2', l)
    bus(v, 'artic', l)
    bus(v, 'midi', l)


# -- Bern, Biel and Solothurn


@vehicle('bus-bern', px=40)
def bern(v):
    red = '#d9222c'
    l = Look(base=red, roof=red, power='trolley')
    bus(v, 'artic', l)
    bus(v, 'double', l)
    bus(v, 'midi', Look(base=red, roof=red))


@vehicle('bus-bern-e', px=44)
def bern_e(v):
    red = '#d9222c'
    l = Look(base=red, roof=red, power='electric')
    bus(v, 'solo', l)
    bus(v, 'artic', l)


@vehicle('bus-rbs', px=44)
def rbs(v):
    o = '#f3701e'
    l = Look(base=o, roof=o)
    bus(v, 'solo', l)
    bus(v, 'artic', l)
    bus(v, 'midi', l)


@vehicle('bus-rbs-e', px=44)
def rbs_e(v):
    o = '#f3701e'
    l = Look(base=o, roof=o, power='electric')
    bus(v, 'solo', l)
    bus(v, 'artic', l)


@vehicle('bus-aremo', px=40)
def aremo(v):
    o, teal = '#ec4e22', '#0d7d80'
    k = dict(
        base=o,
        roof=teal,
        cap=teal,
        after=lambda s, T, side: s.poly(
            [(T - 0.30, 1.05), (T + 1, 1.05), (T + 1, 9), (T - 0.55, 9), (T - 0.55, 2.68), (T - 0.30, 2.5)], teal
        ),
    )
    l = Look(**k)
    bus(v, 'solo', l)
    bus(v, 'artic', l)
    bus(v, 'midi', l)
    bus(v, 'solo2', Look(power='electric', **k))


@vehicle('bus-biel', px=40)
def biel(v):
    red = '#dc1f2b'
    l = Look(base=red, roof='#e9ebec', cap=red, power='trolley')
    bus(v, 'artic', l)
    bus(v, 'artic', Look(base=red, roof='#e9ebec', cap=red, power='electric', face='hess'), prefix='e-')
    bus(v, 'solo', Look(base=red, roof='#e9ebec', cap=red))


@vehicle('bus-biel-old', px=44)
def biel_old(v):
    green = '#17907b'
    l = Look(
        base='#d62a2c',
        roof=WHITE,
        cap=green,
        power='trolley',
        after=lambda s, T, side: s.rect(-1, 2.98, T + 1, 9, WHITE),
    )
    bus(v, 'artic', l)


# -- Lucerne and the Aargau


@vehicle('bus-vbl', px=40)
def vbl(v):
    blue, red = '#2a62b0', '#dd3a33'

    def sides(s, T, side):
        s.band(0.80, 1.3, blue)
        s.band(0.70, 0.78, red)
        s.poly([(T - 2.6, 0.2), (T + 1, 0.2), (T + 1, 1.3), (T - 1.75, 1.3)], WHITE)
        s.poly([(T - 2.45, 0.2), (T - 2.1, 0.2), (T - 1.6, 1.3), (T - 2.0, 1.3)], blue)

    def front(f):
        f.band(0.40, 0.56, red)

    k = dict(base=WHITE, roof=WHITE)
    t = Look(power='trolley', paint=sides, front=front, **k)
    bus(v, 'artic', t)
    bus(v, 'double', t)


@vehicle('bus-vbl-d', px=44)
def vbl_d(v):
    l = Look(base=WHITE, roof=WHITE, mirrors='#d8262c', **bands((0.2, 0.60, '#17689f')))
    bus(v, 'solo', l)
    bus(v, 'artic', l)
    bus(v, 'midi', l)


@vehicle('bus-ava', px=44)
def ava(v):
    l = Look(base=WHITE, roof=WHITE, **bands((0.2, 0.56, '#d9222f')))
    bus(v, 'solo', l)
    bus(v, 'artic', l)
    bus(v, 'midi', l)


@vehicle('bus-rvbw', px=44)
def rvbw(v):
    red = '#dc2430'
    l = Look(base=WHITE, roof=red, mirrors=red, power='electric')
    bus(v, 'solo2', l)
    bus(v, 'artic', l)
    bus(v, 'solo', Look(base=WHITE, roof=red, cap=red, mirrors=red))
