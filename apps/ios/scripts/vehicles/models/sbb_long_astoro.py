"""ETR 610 / RABe 503 "Astoro" (Alstom New Pendolino): seven cars, 187.4 m; SBB's red and white, and Trenitalia's in the EuroCity green."""

from kit import vehicle, Nose
from .sbb_long_parts import WHITE, RED, NIGHT, GLASSBLACK, dark_ends, flush, mirror, on_both

W, H, Z0 = 2.83, 4.05, 0.34
PROFILE = [
    (1.16, Z0),
    (1.34, 0.6, 0.12),
    (1.415, 1.3, 0.5),
    (1.39, 2.4, 0.7),
    (1.14, 3.48, 0.5),
    (0.7, 3.93, 0.4),
    (0, H),
]
BAND = (1.92, 2.76)


class Paint:
    def __init__(self, hood, line, roof, doors, skirt, restaurant):
        self.hood, self.line, self.roof, self.doors, self.skirt, self.restaurant = (
            hood,
            line,
            roof,
            doors,
            skirt,
            restaurant,
        )


SBB = Paint(RED, (3.36, 3.48), '#40454b', '#d9141f', NIGHT, '#d9341f')
GREEN = Paint('#0fa04a', (3.2, 3.5), '#4a4f55', '#c3182a', '#6d7174', GLASSBLACK)


def livery(c, q):
    s = c.side
    s.fill(WHITE)
    s.band(Z0 - 1, 1.02, q.skirt)
    s.band(*q.line, q.hood)
    s.band(q.line[1], H + 1, q.roof)
    c.roof.fill(q.roof)


def windows(c, a, b, n, wall=GLASSBLACK):
    c.side.rect(a, BAND[0], b, BAND[1], wall, r=0.06)
    c.side.windows(a + 0.2, b - 0.2, BAND[0] + 0.07, BAND[1] - 0.07, count=n, gap=0.2, r=0.1, frame=0, tint='#262d33')


def door(c, x, q, ahead):
    """SBB paints the wall beside a door and its upper half, Trenitalia the whole door."""
    if q is SBB:
        a, b = sorted((x - ahead * 0.5, x + ahead * 1.05))
        c.side.rect(a, BAND[0], b, BAND[1], q.doors)
        c.door(x, 0.92, 3.05, wide=0.88, leaves=1, pane=(1.0, 0.3), side=0.18)
    else:
        c.door(x, 0.92, 3.05, wide=0.88, leaves=1, colour=q.doors, pane=(1.0, 0.3), side=0.18)


def roof(c, q, a, b):
    for x in (a, (a + b) / 2 - 1.7, b - 3.4):
        c.gear(x, x + 3.4, 1.4, 0.16, colour='#5d6368')


def middle(v, name, q, pantograph=False, restaurant=False):
    c = v.car(name, 25.8, W, H, Z0)
    livery(c, q)
    dark_ends(c)
    windows(c, 2.5, 23.3, 11, q.restaurant if restaurant else GLASSBLACK)
    door(c, 1.0, q, 1)
    door(c, 24.8, q, -1)
    c.body(PROFILE, roof_from=0.8)
    c.bogie(3.4, base=2.7)
    c.bogie(22.4, base=2.7)
    c.under(6.0, 19.8, z=0.24)
    if pantograph:
        c.pantograph(4.2, z=H + 0.1)
        c.gear(7.0, 9.6, 1.2, 0.2, colour='#8f959a')
        c.gear(19.6, 23.0, 1.4, 0.16, colour='#5d6368')
    else:
        roof(c, q, 2.4, 23.4)


def end(v, q):
    c = v.car('end', 28.0, W, H, Z0)
    L = c.length
    livery(c, q)
    dark_ends(c, front=False)
    s, f, r = c.side, c.front, c.roof
    windows(c, 2.5, L - 9.4, 9)
    door(c, 1.0, q, 1)
    s.rect(L - 8.7, 1.1, L - 7.9, 3.1, '#e6e6e3', r=0.05)
    s.rect(L - 8.7, 1.1, L - 7.9, 3.1, '#9a9fa2', r=0.05, width=0.035)
    s.poly([(L - 6.5, 1.02), (L - 3.4, 0.86), (L - 1.4, 0.66), (L + 1, 0.6), (L + 1, 1.3), (L - 6.5, 1.3)], WHITE)
    # From above the hood is a pointed oval: its colour comes down both sides of the black round the windscreen.
    s.poly(
        [
            (L - 0.35, 1.55),
            (L - 1.2, 1.74),
            (L - 2.4, 2.1),
            (L - 3.7, 2.72),
            (L - 5.0, 3.2),
            (L - 6.8, q.line[0]),
            (L - 6.8, q.line[1]),
            (L + 1, q.line[1]),
            (L + 1, 1.55),
        ],
        q.hood,
    )
    s.poly(
        [
            (L - 2.3, 2.42),
            (L - 3.6, 2.98),
            (L - 4.9, 3.4),
            (L - 6.6, 3.5),
            (L - 6.6, H + 1),
            (L + 1, H + 1),
            (L + 1, 2.42),
        ],
        '#24282c',
    )
    s.poly(
        [(L - 6.1, 1.95, 0.05), (L - 4.0, 1.95, 0.05), (L - 5.75, 3.0, 0.2), (L - 6.1, 2.9, 0.1)], '#1d2328', glass=1
    )
    f.fill(WHITE)
    f.band(Z0 - 1, 0.62, q.skirt)
    f.poly(mirror([(1.6, H + 1), (1.6, 1.98), (0.95, 1.6, 0.2), (0.62, 1.42, 0.2)]), q.hood)
    f.poly(mirror([(1.02, H + 1), (1.02, 2.95), (0.88, 2.42, 0.2), (0.4, 2.16, 0.2)]), '#1d2125')
    f.poly(mirror([(0.72, 3.38, 0.15), (0.86, 2.62, 0.14)]), '#1d2328', glass=1)
    r.rect(L - 6.6, -1.0, L - 2.2, 1.0, '#24282c')
    r.rect(L - 2.2, -1.6, L + 1, 1.6, q.hood)
    on_both(r, [(L - 4.4, 1.5), (L - 3.9, 1.04), (L, 1.0), (L, 1.5)], q.hood)
    c.body(
        PROFILE,
        nose=Nose(
            top=[(0, 1.3), (0.2, 1.62), (1.0, 2.0), (2.1, 2.45), (3.6, 3.32), (5.0, 3.82), (6.8, H)],
            low=[(0, 0.85), (1.0, 0.45), (2.1, Z0)],
            wide=[(0, 0.50), (0.2, 0.66), (1.0, 0.86), (2.1, 0.95), (3.6, 0.99), (5.0, 1)],
            rings=8,
        ),
        n=3,
        front_from=0.34,
        roof_from=0.94,
    )
    flush(c, [(0.90, 1.84)], 0.20, 0.125, WHITE, lamp=False, out=0.02, lods=(0,))
    flush(c, [(0.90, 1.84)], 0.16, 0.098, '#23282c', lamp=False, out=0.035)
    flush(c, [(0.90, 1.84)], 0.09, 0.05, out=0.05)
    flush(c, [(0, 3.62)], 0.09, 0.04)
    c.bogie(3.4, base=2.7)
    c.bogie(L - 6.0, base=2.7)
    c.under(6.0, L - 8.4, z=0.24)
    roof(c, q, 2.4, L - 7.6)


def train(v, q):
    end(v, q)
    middle(v, 'mid', q)
    middle(v, 'pan', q, pantograph=True)
    middle(v, 'wr', q, restaurant=True)


@vehicle('sbb-rabe503', px=36)
def astoro(v):
    train(v, SBB)


@vehicle('sbb-etr610-ti', px=36)
def trenitalia(v):
    end(v, GREEN)
    middle(v, 'mid', GREEN)
    middle(v, 'pan', GREEN, pantograph=True)
