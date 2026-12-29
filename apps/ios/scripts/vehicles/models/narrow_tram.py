"""Low floor articulated trains: Tramlink (Lugano - Ponte Tresa, Waldenburg) and Tango (Trogen - St. Gallen - Appenzell)."""

from kit import vehicle, Nose, shade
from ._narrow import Look, sister, section, slab, BLACK, DARK, GLASS

W, H, Z0 = 2.4, 3.5, 0.30
SECT = section(W, H, Z0, wall=3.0, crown=0.9)
SNUB = Nose(
    top=[(0, 0.95), (0.14, 1.3), (0.72, 2.92), (0.95, 3.25), (1.35, H)],
    low=[(0, 0.38), (0.3, Z0)],
    wide=[(0, 0.62), (0.14, 0.76), (0.45, 0.87), (0.95, 0.95), (1.6, 1)],
    rings=6,
)


def cab(c, k, foot, smile=None):
    """A Tramlink's face: black from the lamps up to the sign, and round the corners to the first door."""
    f = c.front
    f.fill(k.arch or k.base)
    f.poly([(-1.3, 1.08), (1.3, 1.08), (1.3, 2.95), (0.98, 3.30, 0.1), (-0.98, 3.30, 0.1), (-1.3, 2.95)], BLACK)
    f.poly([(-0.86, 1.45, 0.12), (0.86, 1.45, 0.12), (0.90, 2.86, 0.12), (-0.90, 2.86, 0.12)], GLASS, glass=1)
    f.rect(-0.62, 2.96, 0.62, 3.16, k.display, r=0.02)
    f.band(0, 1.08, foot)
    f.rect(-0.42, 0, 0.42, 0.9, DARK, r=0.05)
    if smile:
        f.line([(-0.24, 1.26), (0, 1.17), (0.24, 1.26)], 0.05, smile, smooth=True)
    c.lamps([(0.72, 1.24)], r=0.08, n=8)
    c.lamps([(0, 3.36)], r=0.05, n=6)
    c.coupler(0.62, out=0.3, size=0.3)


def cabwall(c, end, x=2.55):
    if not end:
        return
    L = c.length
    c.side.poly([(L - x, 1.08), (L + 1, 1.08), (L + 1, 2.6), (L - 0.75, 2.98), (L - x, 2.98)], BLACK)
    c.side.poly(
        [(L - x + 0.12, 1.42, 0.08), (L - 0.62, 1.42, 0.08), (L - 1.0, 2.8, 0.1), (L - x + 0.12, 2.8, 0.08)],
        GLASS,
        glass=1,
    )


Q = dict(W=W, H=H, Z0=Z0, sect=SECT, zwin=(1.22, 2.62), zdoor=(0.34, 2.55), wheel=0.61, base=1.8)


def tramlink(v, k, foot, smile=None):
    """Seven parts, 45.5 m: cabs and two short parts on bogies, three with two doors each hung between."""
    sister(
        v,
        'end',
        7.55,
        k,
        nose=SNUB,
        front=lambda c, k: cab(c, k, foot, smile),
        glass=False,
        win=[(0.5, 3.1)],
        doors=[4.15],
        bogies=(1.9,),
        n=2,
        **Q,
    )
    sister(v, 'door', 5.95, k, end=False, win=[(2.25, 3.7)], doors=[1.15, 4.8], bogies=(), n=2, **Q)
    sister(v, 'wheel', 3.8, k, end=False, win=[(0.5, 3.3)], doors=[], bogies=(1.9,), n=1, **Q)
    sister(v, 'pan', 3.8, k, end=False, win=[(0.5, 3.3)], doors=[], bogies=(1.9,), n=1, pans=[(1.9, True)], **Q)


FLP = Look(
    '#f1f2f2',
    door='#e85a1c',
    paint=lambda c, end: c.side.band(2.98, 3.06, '#e85a1c'),
    after=cabwall,
    roof='#e3e5e5',
    skirt=(0.36, '#c4c7c8'),
    edge=3.12,
)


@vehicle('flp-tramlink', px=60)
def flp(v):
    tramlink(v, FLP, '#f1f2f2', '#e85a1c')


# -- Tango: each half has a long part with the cab, a short one and one more on bogies
ABR = '#d9222a'


def ab_glass(c, end):
    if end:
        L = c.length
        c.side.poly([(L - 2.7, 1.32), (L - 0.55, 1.32), (L - 1.22, 3.0), (L - 2.7, 3.0)], BLACK)
        c.side.poly(
            [(L - 2.3, 1.45, 0.08), (L - 0.78, 1.45, 0.08), (L - 1.25, 2.82, 0.1), (L - 2.3, 2.82, 0.08)],
            GLASS,
            glass=1,
        )


TANGO = Look(
    ABR,
    door='#eceeee',
    band=(1.32, 2.98, BLACK),
    after=ab_glass,
    roof='#a7343a',
    skirt=(0.42, '#8f1c22'),
    edge=3.2,
    gear='#8d9296',
)
TNOSE = Nose(
    top=[(0, 0.85), (0.16, 1.2), (0.95, 2.85), (1.25, 3.25), (1.8, 3.62)],
    low=[(0, 0.40), (0.35, 0.32)],
    wide=[(0, 0.58), (0.16, 0.74), (0.5, 0.87), (0.95, 0.94), (1.8, 1)],
    rings=6,
)


def tango_front(c, k):
    f = c.front
    f.fill(ABR)
    f.poly([(-1.05, 1.16, 0.2), (1.05, 1.16, 0.2), (1.05, 3.40, 0.3), (-1.05, 3.40, 0.3)], BLACK)
    f.poly([(-0.86, 1.50, 0.15), (0.86, 1.50, 0.15), (0.84, 2.84, 0.12), (-0.84, 2.84, 0.12)], GLASS, glass=1)
    f.rect(-0.55, 2.96, 0.55, 3.16, k.display, r=0.02)
    c.roof.rect(c.length - 1.6, -0.75, c.length + 1, 0.75, BLACK)
    c.lamps([(0.76, 1.3)], r=0.08, n=8)
    c.lamps([(0, 3.32)], r=0.05, n=6)


@vehicle('ab-tango', px=52)
def tango(v):
    q = dict(
        W=2.4,
        H=3.62,
        Z0=0.32,
        sect=section(2.4, 3.62, 0.32, wall=3.1, crown=0.9),
        zwin=(1.45, 2.85),
        zdoor=(0.38, 2.6),
        wheel=0.7,
        base=1.9,
    )
    sister(
        v,
        'end',
        10.6,
        TANGO,
        nose=TNOSE,
        front=tango_front,
        glass=False,
        win=[(0.4, 1.9), (3.9, 5.5), (5.7, 7.4)],
        doors=[2.9],
        bogies=(6.6,),
        n=3,
        pans=[(2.2, True)],
        **q,
    )
    sister(v, 'mid', 5.6, TANGO, end=False, win=[(0.4, 1.9), (3.7, 5.2)], doors=[2.8], bogies=(), n=2, **q)
    sister(
        v,
        'rear',
        8.6,
        TANGO,
        end=False,
        win=[(0.5, 2.1), (2.3, 3.9), (6.1, 8.0)],
        doors=[5.0],
        bogies=(2.2, 6.8),
        n=2,
        **q,
    )
