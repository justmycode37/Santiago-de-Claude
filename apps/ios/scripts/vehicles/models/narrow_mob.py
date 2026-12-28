"""Montreux - Oberland Bernois: the coaches between the Alpina motor cars, and the GoldenPass Express with its engine."""

from kit import vehicle, Nose, shade
from ._narrow import Look, sister, slab, face, section, upright, BLACK, DARK, GLASS

CREAM, NIGHT, INK = '#ece7d8', '#1d2440', '#12151f'


def pano_paint(c, end):
    c.side.fill(CREAM)
    c.side.band(1.42, 5, NIGHT)


def pano_glass(c, end):
    # The panoramic coaches: tall panes, and a second row bent into the roof's edge.
    s = c.side
    r = c.roof
    n = 7
    a, b = 2.7, c.length - 0.8
    w = (b - a) / n
    for i in range(n):
        x0, x1 = a + i * w + 0.05, a + (i + 1) * w - 0.05
        s.rect(x0, 1.5, x1, 2.82, GLASS, r=0.08, glass=1)
        s.rect(x0, 2.92, x1, 3.55, GLASS, r=0.08, glass=1)
        for y in (-1, 1):
            r.rect(x0, min(y * 0.72, y * 1.4), x1, max(y * 0.72, y * 1.4), GLASS, r=0.06, glass=1)


PANO = Look(CREAM, door=NIGHT, paint=pano_paint, after=pano_glass, roof='#c5c9cb', skirt=(0.5, '#4a4d52'), edge=None)


@vehicle('mob-pano', px=44)
def mobpano(v):
    sister(
        v,
        'coach',
        18.7,
        PANO,
        end=False,
        W=2.7,
        H=3.75,
        sect=section(2.7, 3.75, 0.36, wall=2.85, crown=0.66),
        win=[],
        doors=[1.6],
        wide=1.0,
        bogies=(3.0, 15.7),
        n=0,
        wheel=0.75,
        base=1.8,
    )


# -- GoldenPass Express: dark blue, a cream field round the windows of the coaches between; the interface coach has the front
def gpx_paint(c, end):
    s = c.side
    L = c.length
    s.rect(0.9, 1.22, L - (3.0 if end else 0.9), 3.26, CREAM, r=0.12)
    s.rect(0.98, 1.30, L - (3.08 if end else 0.98), 3.18, '#232b4a', r=0.1)


def gpx_glass(c, end):
    s = c.side
    L = c.length
    a, b = 2.5, L - (3.3 if end else 2.5)
    n = 6
    w = (b - a) / n
    s.rect(a - 0.1, 1.42, b + 0.1, 3.08, CREAM, r=0.1)
    [s.window(a + i * w + 0.06, 1.5, a + (i + 1) * w - 0.06, 3.0, r=0.12) for i in range(n)]
    for y in (-1, 1):
        [
            c.roof.rect(
                a + i * w + 0.1,
                min(y * 0.8, y * 1.12),
                a + (i + 1) * w - 0.1,
                max(y * 0.8, y * 1.12),
                GLASS,
                r=0.05,
                glass=1,
            )
            for i in range(n)
        ]


def gpx_front(c, k, front=True):
    f = c.front
    f.fill(NIGHT)
    f.poly([(-1.02, 1.72, 0.2), (1.02, 1.72, 0.2), (0.95, 3.5, 0.3), (-0.95, 3.5, 0.3)], CREAM)
    f.poly([(-0.97, 1.77, 0.18), (0.97, 1.77, 0.18), (0.9, 3.45, 0.28), (-0.9, 3.45, 0.28)], GLASS, glass=1)
    for s in (1, -1):
        f.circle(s * 0.84, 1.5, 0.14, '#10131c')
    c.lamps([(0.84, 1.5)], r=0.085, n=8)
    c.lamps([(0, 3.62)], r=0.05, n=6)
    c.coupler(0.72, out=0.5, size=0.3)


GPX = Look(NIGHT, door=NIGHT, paint=gpx_paint, after=gpx_glass, roof='#8d9399', skirt=(0.5, '#0f1322'), edge=3.44)


@vehicle('mob-gpx', px=40)
def gpx(v):
    q = dict(
        W=2.7, H=3.95, sect=section(2.7, 3.95, 0.36, wall=3.2, crown=0.82), win=[], wide=0.95, wheel=0.75, base=2.0, n=0
    )
    sister(v, 'coach', 18.7, GPX, end=False, doors=[1.62], bogies=(3.0, 15.7), **q)
    sister(
        v,
        'cab',
        19.6,
        GPX,
        doors=[1.62],
        bogies=(3.0, 15.4),
        front=gpx_front,
        nose=Nose(
            top=[(0, 1.3), (0.12, 1.7), (0.6, 2.8), (1.1, 3.45), (2.0, 3.95)],
            low=[(0, 0.5), (0.4, 0.38)],
            wide=[(0, 0.74), (0.12, 0.84), (0.6, 0.95), (1.1, 1)],
            rings=6,
        ),
        glass=False,
        **q,
    )
    c = v.cars[-1]
    L = c.length
    c.side.poly(
        [(L - 2.4, 1.6, 0.08), (L - 0.75, 1.6, 0.08), (L - 1.35, 3.1, 0.2), (L - 2.4, 3.1, 0.08)], GLASS, glass=1
    )


LOCO = Look(
    '#1b1e26',
    roof='#3b4046',
    paint=lambda c, end: c.side.band(1.62, 1.68, '#b99a55'),
    skirt=(0.9, '#23262b'),
    edge=3.3,
    gear='#565c61',
)


@vehicle('mob-ge44', px=48)
def ge44(v):
    def after(c, end):
        L = c.length
        [c.side.window(a, 1.95, b, 2.85) for a, b in ((0.55, 1.35), (L - 1.35, L - 0.55))]
        c.side.grille(4.6, 2.3, 7.0, 2.9, '#33373d')
        c.side.grille(9.0, 2.3, 11.4, 2.9, '#33373d')

    LOCO.after = after
    sister(
        v,
        'loco',
        16.0,
        LOCO,
        W=2.8,
        H=3.85,
        Z0=0.5,
        sect=section(2.8, 3.85, 0.5, wall=3.15),
        nose=upright(3.85, 0.3),
        front=face(
            glass=((-1.12, 1.95, 1.12, 1.95), (1.05, 2.95)),
            lamps=((0.95, 1.45),),
            foot=(0.9, '#23262b'),
            chin=[(1.62, 1.68, '#b99a55')],
        ),
        both=True,
        glass=False,
        win=[],
        doors=[],
        bogies=(3.4, 12.6),
        base=2.4,
        wheel=1.07,
        pans=[(2.6, False), (13.4, True)],
        spare=(3.6, 12.4),
        n=3,
    )
