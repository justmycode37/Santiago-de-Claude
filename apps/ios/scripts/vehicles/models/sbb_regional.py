"""What SBB's regional trains share, and the S-Bahn's double-deckers with it: RABe 511 (Stadler KISS), 6 × 25 m, and as four cars for the west."""

from kit import vehicle, Nose
from kit import shape as S

WHITE, RED, BLUE, SLATE, ROOF, PANEL, SCREEN = (
    '#f2f2f0',
    '#e2141c',
    '#1f3478',
    '#3d444a',
    '#4d555b',
    '#16191c',
    '#1d2328',
)


def both(points):
    """The right half of a shape on a front, from its top to its bottom -> all of it."""
    return [tuple(p) for p in points] + [(-p[0], *p[1:]) for p in reversed(points)]


def pair(f, points, colour, **k):
    f.poly(points, colour, **k)
    f.poly([(-p[0], *p[1:]) for p in points], colour, **k)


def tub(c, x0, x1, top, wide=None, round_=0.2, slope=(0.55, 0.55)):
    """The body's part between the bogies, which hangs lower than the rest: the bogies stay in sight."""
    w = wide or c.width / 2
    z = c.z0
    a, b = slope
    e = top - 0.03
    for lod in (0, 1):
        p = S.rounded([(0, z), (w - round_ * 0.7, z), (w, z + round_), (w, top, 0), (0, top)], 0 if lod else 0.1, 2)
        P, F = S.loft([(x, S.ring(p, 1, l, top, z, top)) for x, l in ((x0, e), (x0 + a, z), (x1 - b, z), (x1, e))])
        c.painted(P, F, lods=(lod,))
    return c


def along(c, line, width, colour, **k):
    """A stripe on the side that follows the nose's own line (by the depth behind the tip), as wide as `width` inwards."""
    return c.side.line([(c.length - d, z) for d, z in line], 2 * width, colour, smooth=True, **k)


# ---- RABe 511
W, H, Z0, FLOOR, END = 2.80, 4.595, 0.28, 0.84, 4.14
KISS = [(1.40, FLOOR, 0), (1.40, 3.2, 0.5), (1.27, 4.10, 0.3), (0.88, 4.47, 0.3), (0, H)]
NOSE = [(0, 1.5), (0.1, 1.85), (0.34, 2.45), (0.98, 3.41), (1.8, 4.14), (2.52, 4.47), (3.1, H)]


def kiss_side(c, dark, doors, front=None):
    """White over blue (S-Bahn) or slate (RegioExpress), a thin line between the floors, a red column over each door up to the roof."""
    s, r = c.side, c.roof
    a, b = doors
    s.fill(WHITE)
    s.band(Z0 - 1, 1.42, dark)
    s.band(2.72, 2.9, dark)
    s.band(4.13, H + 1, ROOF)
    r.fill(ROOF)
    for y in (-0.78, 0.78):
        r.rect(0, y - 0.02, c.length, y + 0.02, '#3f464b')
    for x in doors:
        s.rect(x - 0.8, 0.5, x + 0.8, 4.13, RED)
        s.rect(x - 0.8, 2.78, x + 0.8, 3.02, BLUE)
        s.window(x - 0.33, 3.27, x + 0.33, 4.0, r=0.1)
        c.door(x, 0.52, 2.72, wide=1.5, colour=RED, pane=(0.72, 0.24), side=0.19, r=0.04)
    s.windows(a + 1.1, b - 1.1, 3.27, 4.0, count=5, gap=0.42, r=0.12)
    s.windows(a + 1.45, b - 1.45, 1.2, 1.93, count=5, gap=0.42, r=0.12)


def step(x):
    return Nose(top=[(0, END), (x - 0.3, END), (x, H)], wide=[(0, 1)], straight=True)


def kiss_mid(v, name, dark, pantograph=False):
    """Between the raised roofs of two upper decks lies a hollow, where the converters and the pantographs are."""
    c = v.car(name, 24.05, W, H, Z0)
    kiss_side(c, dark, (6.32, 17.75))
    s = c.side
    for x0, x1 in ((0.64, 1.89), (2.31, 2.9), (21.2, 21.8), (22.2, 23.45)):
        s.window(x0, 2.1, x1, 2.88, r=0.12)
    for x in (2.6, 20.5):
        s.grille(x, 3.55, x + 0.7, 4.05, '#5b6369')
    c.body(KISS, nose=step(2.4), tail=step(2.4), n=3, roof_from=0.6)
    c.nose = c.tail = None
    c.lean = 0.0
    tub(c, 4.2, 19.85, FLOOR)
    c.bogie(2.62)
    c.bogie(21.43)
    c.gear(3.2, 6.0, 1.7, 0.1, colour='#6b7379')
    c.gear(18.0, 20.8, 1.7, 0.1, colour='#6b7379')
    c.gear(21.9, 23.5, 1.9, 0.42, z=END - 0.06, colour='#5f676d')
    if pantograph:
        c.pantograph(1.25, z=END + 0.1, ahead=False)
    else:
        c.gear(0.5, 2.0, 1.6, 0.3, z=END - 0.06, colour='#7c8489')
    return c


def kiss_end(v, dark):
    c = v.car('end', 25.5, W, H, Z0)
    L = c.length
    s, f, r = c.side, c.front, c.roof
    kiss_side(c, dark, (6.9, 16.8))
    s.window(3.65, 2.1, 4.55, 2.88, r=0.12)
    s.window(19.2, 2.1, 19.8, 2.88, r=0.12)
    s.rect(0.9, 1.5, 1.9, 2.85, '#dcdedd', r=0.05)
    s.rect(L - 4.15, 1.47, L - 3.25, 2.82, '#d3d6d6', r=0.06)
    s.rect(L - 4.02, 1.6, L - 3.38, 2.7, '#bfc4c5', r=0.03)
    for x in (4.3, L - 6.7):
        s.grille(x, 3.55, x + 0.7, 4.05, '#5b6369')
    # Before the first door no line; the dark sill runs on round the front.
    s.rect(19.9, 2.6, L + 1, 3.0, WHITE)
    # The red hoop round the windscreen runs up to the dark dome; the cab's window is a black wedge behind it.
    along(c, [(-0.1, 1.62), (0.1, 1.95), (0.34, 2.45), (0.98, 3.41), (1.75, 4.08), (2.3, 4.3)], 0.36, RED)
    s.poly([(L - 1.62, 4.13), (L - 1.62, H + 1), (0, H + 1), (0, 4.13)], ROOF)
    s.poly([(L - 1.0, 2.12, 0.1), (L - 1.68, 3.06, 0.2), (L - 2.9, 3.18, 0.12), (L - 2.9, 2.08, 0.12)], SCREEN, glass=1)
    s.rect(L - 2.13, 2.1, L - 2.06, 3.14, PANEL)
    f.fill(WHITE)
    f.band(Z0 - 1, 1.38, dark)
    f.poly(both([(1.5, H + 1), (1.5, 1.95), (1.22, 1.78), (0.82, 1.72), (0.62, 1.52, 0.12)]), RED)
    f.poly(both([(1.14, H + 1), (1.12, 3.9), (1.02, 3.5)]), ROOF)
    f.poly(both([(0.94, 3.86, 0.08), (1.04, 3.3), (1.02, 2.2, 0.16)]), PANEL)
    f.window(-0.92, 2.28, 0.92, 3.4, r=0.12, frame=0)
    f.rect(-0.66, 3.53, 0.66, 3.77, '#0f1113', r=0.03)
    f.rect(-0.5, 3.57, 0.5, 3.73, '#f2a63a', r=0.02)
    pair(f, [(1.4, 1.92), (1.4, 1.62), (0.86, 1.5, 0.06), (0.74, 1.6, 0.06), (0.92, 1.76, 0.06)], PANEL)
    f.rect(-0.62, 0.5, 0.62, 1.24, '#1b1d20', r=0.05)
    [f.grille(y - 0.25, 0.72, y + 0.25, 1.2, '#33393d', lines=4) for y in (-0.96, 0.96)]
    c.body(
        KISS,
        tail=step(2.9),
        nose=Nose(
            top=NOSE,
            low=[(0, 0.6), (1.9, 0.55), (2.6, FLOOR)],
            wide=[(0, 0.74), (0.12, 0.82), (0.5, 0.9), (1.2, 0.96), (2.4, 1)],
            rings=7,
        ),
        n=3,
        roof_from=0.78,
    )
    c.tail = None
    c.lamps([(0.98, 1.66)], r=0.095, n=8)
    c.lamps([(0, 3.93)], r=0.08, n=8)
    c.coupler(0.9, out=0.3)
    [c.gear(L - 0.5, L + 0.12, 0.42, 0.42, z=0.75, y=y, colour='#2f3438', bevel=0.05, lods=(0,)) for y in (-0.94, 0.94)]
    tub(c, 4.75, 18.85, FLOOR)
    c.bogie(2.9, base=2.7)
    c.bogie(20.71, base=2.7)
    c.under(L - 2.3, L - 0.35, wide=2.1, z=0.18, top=0.6, lods=(0,))
    c.gear(3.4, 6.4, 1.7, 0.1, colour='#6b7379', lods=(0,))
    c.gear(17.4, 21.4, 1.7, 0.1, colour='#6b7379', lods=(0,))
    c.gear(L - 3.9, L - 3.2, 0.7, 0.08, colour='#7c8489', lods=(0,))
    c.pantograph(1.35, z=END + 0.1, ahead=False)
    return c


@vehicle('sbb-rabe511', px=37)
def kiss(v):
    kiss_end(v, BLUE)
    kiss_mid(v, 'mid', BLUE)


@vehicle('sbb-rabe511re', px=37)
def kiss_re(v):
    kiss_end(v, SLATE)
    kiss_mid(v, 'mid', SLATE)
