"""Bern's trams: Stadler Tramlink (901-927, 42.5 m), Siemens Combino Advanced (751-765, 31.5 m or 41.3 m) and Combino XL (651-671, 41.45 m). Metre gauge, 2.30 m wide."""

from kit import vehicle, Nose, shade
from ._tram_west import section, glass, door, sides, bogie, cover, busy, GLASS, BLACK, GEAR, DARKROOF

RED, WHITE = '#ea1520', '#eceeee'

# -- Tramlink: seven parts, doors on both sides, a flat face that leans back; red below and in the cove, all between is black
TW, TH, TZ = 2.30, 3.42, 0.28
TRAMLINK = section(1.15, TH, TZ, cove=2.86, top=3.18, draw=0.10)
SILL, TOP = 1.34, 2.94
FACE = Nose(
    top=[(0, 0.98), (0.10, 1.26), (0.98, 3.0), (1.16, 3.28), (1.5, TH)],
    low=[(0, 0.36), (0.35, TZ)],
    wide=[(0, 0.80), (0.08, 0.87), (0.9, 0.955), (1.9, 1)],
)


def link(v, name, L, doors=(), wheels=None, cab=False):
    c = v.car(name, L, TW, TH, TZ, join=(2.06, 0.36, 3.24))
    s = c.side
    s.fill(RED)
    glass(s, -0.3, L + (0.3 if not cab else -0.1), SILL, TOP, [(d, h) for d, h, _ in doors], band=BLACK)
    c.roof.fill(DARKROOF)
    for k in (-1, 1):
        c.roof.rect(-1, k * 0.90, L + 1, k * 1.3, RED)
    if cab:
        # (the black runs on into the windscreen, along its slope)
        s.poly([(L - 2.02, SILL, 0.04), (L + 0.2, SILL), (L - 0.62, 3.02), (L - 2.02, TOP, 0.04)], BLACK)
        s.poly(
            [
                (L - 1.92, SILL + 0.07, 0.05),
                (L - 0.40, SILL + 0.07, 0.06),
                (L - 1.06, TOP - 0.06, 0.06),
                (L - 1.92, TOP - 0.06, 0.05),
            ],
            GLASS,
            glass=1,
        )
        c.roof.rect(L - 2.3, -2, L + 1, 2, RED)
    for d, h, n in doors:
        door(c, d, 0.36, 2.86, wide=2 * h - 0.08, leaves=n, frame='#e3e6e8', panel=RED, sill=0.98, rim=0.10)
    if wheels:
        cover(s, wheels)
        bogie(c, wheels, base=1.75, wheel=0.60)
    if not cab:
        c.body(TRAMLINK, end=0.05)
        return c
    f = c.front
    f.fill(RED)
    f.poly([(-1.2, 1.32), (1.2, 1.32), (1.2, 3.24, 0.1), (-1.2, 3.24, 0.1)], BLACK)
    f.poly([(-0.84, 0.96, 0.08), (0.84, 0.96, 0.08), (0.98, 1.36), (-0.98, 1.36)], BLACK)
    f.window(-0.90, 1.37, 0.90, 2.66, r=0.1, frame=0)
    f.rect(-0.80, 2.78, 0.80, 3.08, '#0e0f10', r=0.03)
    f.rect(-0.70, 2.83, -0.52, 3.03, '#e9edf0', r=0.02)
    f.rect(-0.40, 2.86, 0.50, 3.0, '#e9edf0', r=0.02)
    f.rect(-1.2, 0.60, 1.2, 0.615, '#00000030')
    c.body(TRAMLINK, nose=FACE, front_from=0.55, roof_from=0.8, end=0.05)
    c.lamps([(0.70, 1.14)], bar=(0.17, 0.20))
    c.lamps([(0, 3.17)], bar=(0.34, 0.05))
    return c


@vehicle('bernmobil-tramlink', px=50)
def tramlink(v):
    c = link(v, 'end', 6.95, [(4.35, 0.52, 1)], wheels=1.95, cab=True)
    busy(c, 0.3, 4.4)
    c.under(0.3, 5.9, wide=1.8, z=0.16)
    # (its doors are not in the middle: the one turned round lies the other way)
    c = link(v, 'one', 5.95, [(4.4, 0.69, 2)])
    busy(c, 0.3, 5.7)
    c.under(0.2, 5.75, wide=1.8, z=0.16)
    c = link(v, 'two', 5.95, [(1.2, 0.69, 2), (4.6, 0.69, 2)])
    busy(c, 0.3, 5.7)
    c.under(0.2, 5.75, wide=1.8, z=0.16)
    c = link(v, 'mid', 4.0, [(2.75, 0.69, 2)])
    c.gear(0.3, 2.2, 1.6, 0.26, colour='#6d7276')
    busy(c, 2.4, 3.8)
    c = link(v, 'bogie', 3.85, wheels=1.93)
    busy(c, 0.3, 3.6)
    c = link(v, 'pan', 3.85, wheels=1.93)
    c.gear(0.25, 1.15, 1.5, 0.28, colour='#8b9094')
    c.pantograph(2.4, z=TH + 0.14, reach=5.3, colour='#3b3f42', wide=1.5)


# -- the two Combinos: the same parts, another face; doors on the right only
CW, CH, CZ = 2.30, 3.36, 0.27
COMBINO = section(1.15, CH, CZ, cove=2.75, top=3.08, draw=0.12)


class Look:
    def __init__(self, advanced):
        self.advanced = advanced
        self.sill, self.top = (1.42, 2.80) if advanced else (1.30, 2.88)
        # The Advanced: a round bonnet, a steeper pane, the sign in a black head over it. The XL: one slope from the lamps to the roof.
        self.nose = (
            Nose(
                top=[(0, 0.80), (0.10, 1.08), (0.30, 1.30), (0.82, 2.72), (0.98, 3.12), (1.45, CH)],
                low=[(0, 0.40), (0.35, CZ)],
                wide=[(0, 0.74), (0.10, 0.83), (0.45, 0.93), (1.3, 1)],
            )
            if advanced
            else Nose(
                top=[(0, 0.90), (0.10, 1.14), (1.18, 3.0), (1.38, 3.24), (1.8, CH)],
                low=[(0, 0.40), (0.35, CZ)],
                wide=[(0, 0.72), (0.10, 0.81), (0.7, 0.92), (1.6, 1)],
            )
        )


def combino(v, look, name, L, doors=(), wheels=None, end=0):
    """`end`: 1 the front, -1 the rear, 0 between. Everything is painted for a front and, for the rear, counted from the other side."""
    c = v.car(name, L, CW, CH, CZ, join=(2.06, 0.34, 3.18))
    X = (lambda x: x) if end >= 0 else (lambda x: L - x)
    A = look.advanced

    def wall(s, doors_):
        s.fill(RED)
        a, b = sorted((X(-0.3), X(L - (2.0 if end else -0.3))))
        near = [d for d in doors_ if a < d[0] < b]
        glass(s, a, b, look.sill, look.top, near, band='#23272a' if A else BLACK)
        if A:
            s.rect(X(-0.5), 1.35, X(L - 0.55 if end else L + 0.5), 1.40, WHITE)
        if end:
            # The cab's own window behind the red post of the windscreen.
            p = [
                (L - 2.02, look.sill),
                (L - 0.72, look.sill - (0.14 if A else 0)),
                (L - (1.16 if A else 1.58), look.top),
                (L - 2.02, look.top),
            ]
            s.poly([(X(x), z, 0.08) for x, z in p], BLACK)
            p = [
                (L - 1.94, look.sill + 0.05),
                (L - 0.86, look.sill - (0.06 if A else -0.05)),
                (L - (1.24 if A else 1.68), look.top - 0.06),
                (L - 1.94, look.top - 0.06),
            ]
            s.poly([(X(x), z, 0.07) for x, z in p], GLASS, glass=1)
        if wheels:
            cover(s, wheels, z1=0.74)

    wall(c.side, doors)
    wall(c.left, ())
    for d, h, n in doors:
        door(c, d, 0.33, 2.80 if A else 2.86, wide=2 * h - 0.08, leaves=n, frame=RED, rim=0.10, both=False)
    c.roof.fill('#8f9498')
    c.roof.rect(0.1, -0.78, L - 0.1, 0.78, '#7d8286', r=0.05)
    for k in (-1, 1):
        c.roof.rect(-1, k * 0.94, L + 1, k * 1.3, RED)
    if wheels:
        bogie(c, wheels, base=1.85, wheel=0.60)
    if end:
        f = c.front if end > 0 else c.rear
        f.fill(RED)
        c.roof.rect(X(L - 1.75), -2, X(L + 1), 2, BLACK if A else RED)
        if A:
            f.poly(
                [(-0.93, 1.30, 0.12), (0.93, 1.30, 0.12), (0.95, 2.72), (0.95, 3.5), (-0.95, 3.5), (-0.95, 2.72)], BLACK
            )
            f.window(-0.84, 1.37, 0.84, 2.62, r=0.12, frame=0, tint='#2a3238')
            f.rect(-0.76, 2.76, 0.76, 3.10, '#0e0f10', r=0.03)
            for k in (-1, 1):
                f.poly(
                    [(k * 0.44, 0.92, 0.03), (k * 0.92, 0.92, 0.03), (k * 0.92, 1.12, 0.05), (k * 0.74, 1.10, 0.03)],
                    BLACK,
                )
            f.rect(-1.2, 0.74, 1.2, 0.86, '#25282a', r=0.05)
            on = '#b9d24a'
        else:
            f.poly([(-0.76, 1.12, 0.06), (0.76, 1.12, 0.06), (0.92, 3.16, 0.08), (-0.92, 3.16, 0.08)], BLACK)
            f.window(-0.72, 1.20, 0.72, 2.62, r=0.08, frame=0)
            f.rect(-0.74, 2.74, 0.74, 3.04, '#0e0f10', r=0.03)
            on = '#b9d24a'
            for k in (-1, 1):
                f.rect(k * 0.70, 0.92, k * 0.86, 1.42, BLACK, r=0.05)
        f.rect(-0.66, 2.83, -0.50, 3.02, on, r=0.02)
        f.rect(-0.36, 2.86, 0.40, 2.99, on, r=0.02)
        f.rect(-1.2, 0.56, 1.2, 0.575, '#00000030')
        c.body(
            COMBINO,
            nose=look.nose if end > 0 else None,
            tail=look.nose if end < 0 else None,
            front_from=0.55,
            roof_from=0.84,
            end=0.05,
        )
        lamps = [(0.74, 1.0)] if A else [(0.78, 1.06), (0.78, 1.25)]
        r = 0.085 if A else 0.06
        if end > 0:
            c.lamps(lamps, r=r)
        else:
            [f.circle(k * y, z, r, '#d0181e') for y, z in lamps for k in (-1, 1)]
    else:
        c.body(COMBINO, end=0.05)
    return c


def parts(v, look):
    c = combino(v, look, 'front', 5.95, [(3.85, 0.50, 1)], 1.95, 1)
    c.gear(0.3, 3.7, 1.55, 0.16)
    c.mirrors(x=5.05, z=2.2, out=0.22, ahead=0.18, drop=0.5)
    c = combino(v, look, 'rear', 5.95, [(2.05, 0.50, 1)], 4.0, -1)
    c.gear(2.3, 5.65, 1.55, 0.16)
    for n in ('big', 'pan'):
        c = combino(v, look, n, 6.78, [(1.68, 0.74, 2), (5.05, 0.74, 2)])
        c.gear(1.0, 3.5, 1.7, 0.30, colour='#b3b7ba')
        c.under(0.2, 6.6, wide=1.8, z=0.16)
        if n == 'pan':
            c.pantograph(5.2, z=CH + 0.14, reach=5.3, colour='#3b3f42', wide=1.5, ahead=False)
        else:
            c.gear(4.2, 6.3, 1.5, 0.16)
    c = combino(v, look, 'short', 3.46, (), 1.73)
    c.gear(0.3, 3.16, 1.55, 0.18)
    c = combino(v, look, 'mid', 5.14, [(2.6, 0.74, 2)])
    c.gear(1.4, 3.8, 1.7, 0.30, colour='#b3b7ba')
    c.under(0.2, 4.9, wide=1.8, z=0.16)


@vehicle('bernmobil-combino', px=48)
def advanced(v):
    parts(v, Look(True))


@vehicle('bernmobil-combino-xl', px=48)
def xl(v):
    parts(v, Look(False))
