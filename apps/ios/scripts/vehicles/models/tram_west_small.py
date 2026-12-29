"""Three that are alone in their kind: the tram-train Mulhouse - Thann (Siemens Avanto, SNCF U 25500), the little battery tram of the Riffelalp, and the road train of the Val Trupchun."""

import numpy as np
from kit import vehicle, Nose, shade
from kit import shape as S
from ._tram_west import section, glass, door, bogie, cover, GLASS, BLACK, GEAR

# -- Avanto: five parts, silver with a blue foot, blue doors and big grey circles
AH, AZ = 3.50, 0.32
SILVER, BLUE, GREY = '#dfe1e2', '#2247b4', '#8f9395'
AVANTO = section(1.325, AH, AZ, cove=2.92, top=3.22, draw=0.13)
EGG = Nose(
    top=[(0, 0.78), (0.10, 1.00), (0.34, 1.34), (1.15, 2.80), (1.50, 3.26), (2.1, AH)],
    low=[(0, 0.42), (0.34, AZ)],
    wide=[(0, 0.62), (0.10, 0.74), (0.34, 0.85), (1.15, 0.955), (2.1, 1)],
)


def avanto(v, name, L, doors=(), wheels=None, cab=False, circles=()):
    c = v.car(name, L, 2.65, AH, AZ, join=(2.34, 0.40, 3.30))
    s = c.side
    s.fill(SILVER)
    c.roof.fill('#9ba0a4')
    for x, z, r in circles:
        s.circle(x, z, r, GREY)
    s.rect(-1, 3.16, L - 2.75 if cab else L + 1, 4, BLUE)
    for k in (-1, 1):
        c.roof.rect(-1, k * 1.0, L - 2.75 if cab else L + 1, k * 1.4, BLUE)
    if cab:
        c.roof.rect(L - 2.75, -2, L + 1, 2, SILVER)
    if doors:
        glass(s, max(0.1, doors[0] - 0.9) if cab else 0.1, L - 3.35 if cab else L - 0.1, 1.42, 2.62, doors, half=0.74)
    elif wheels:
        glass(s, 0.4, L - 0.4, 1.42, 2.62)
    for d in doors:
        door(c, d, 0.42, 2.72, wide=1.36, frame=BLUE, panel=BLUE, sill=0.95, rim=0.13)
    if wheels:
        if cab:
            s.poly(
                [(wheels - 1.5, 0.0), (wheels - 1.35, 0.72, 0.1), (wheels + 1.35, 0.72, 0.1), (wheels + 1.5, 0.0)],
                '#2a2d30',
            )
            s.rect(wheels - 1.28, 0.30, wheels + 1.28, 0.64, BLUE, r=0.06)
        else:
            s.rect(-1, 0, L + 1, 0.64, BLUE)
        bogie(c, wheels, base=1.9, wheel=0.64, gauge=1.435)
    if not cab:
        c.body(AVANTO, end=0.05)
        return c
    # The blue foot ends behind the cab; over it a window that is as high as the windscreen.
    s.rect(L - 2.72, -1, L + 1, 1.0, BLUE)
    s.line([(L - 2.72, 0), (L - 2.72, 3.4)], 0.02, '#00000038')
    s.poly([(L - 2.42, 1.26, 0.35), (L - 0.95, 1.20, 0.2), (L - 1.62, 2.94, 0.15), (L - 2.50, 2.86, 0.12)], BLACK)
    s.poly(
        [(L - 2.34, 1.34, 0.32), (L - 1.08, 1.29, 0.18), (L - 1.68, 2.86, 0.12), (L - 2.42, 2.79, 0.10)], GLASS, glass=1
    )
    f = c.front
    f.fill(SILVER)
    f.poly([(-2, 0), (2, 0), (2, 1.0), (1.05, 1.0), (0.4, 0.90), (-0.4, 0.90), (-1.05, 1.0), (-2, 1.0)], BLUE)
    f.poly(
        [
            (-0.98, 1.60),
            (-0.60, 1.36),
            (0, 1.30),
            (0.60, 1.36),
            (0.98, 1.60),
            (1.04, 2.4),
            (0.92, 3.02),
            (0.5, 3.24),
            (0, 3.28),
            (-0.5, 3.24),
            (-0.92, 3.02),
            (-1.04, 2.4),
        ],
        BLACK,
        smooth=True,
    )
    f.poly(
        [
            (-0.90, 1.64),
            (-0.56, 1.44),
            (0, 1.38),
            (0.56, 1.44),
            (0.90, 1.64),
            (0.96, 2.3),
            (0.90, 2.74),
            (-0.90, 2.74),
            (-0.96, 2.3),
        ],
        GLASS,
        glass=1,
    )
    f.rect(-0.62, 2.84, 0.62, 3.06, '#0c0d0e', r=0.03)
    f.rect(-0.46, 2.88, 0.46, 3.01, '#d9c25a', r=0.02)
    for k in (-1, 1):
        f.poly(
            [(k * 0.36, 0.95, 0.03), (k * 1.04, 1.04, 0.03), (k * 1.08, 1.32, 0.03), (k * 0.40, 1.12, 0.03)], '#1b1d1f'
        )
    c.body(AVANTO, nose=EGG, front_from=0.5, roof_from=0.80, end=0.05)
    c.lamps([(0.80, 1.12), (0.60, 1.07)], r=0.06)
    return c


@vehicle('sncf-tram-avanto', px=46)
def tramtrain(v):
    c = avanto(v, 'end', 9.7, (1.05, 3.55), 5.85, True, circles=((2.3, 3.0, 1.35), (5.85, 0.62, 0.86)))
    c.gear(0.4, 5.6, 1.7, 0.16, colour='#777d82')
    c = avanto(v, 'bogie', 3.5, (), 1.75, circles=((1.75, 1.0, 1.0),))
    c.gear(0.3, 3.2, 1.7, 0.2, colour='#777d82')
    c = avanto(v, 'mid', 7.2, (1.7, 5.5), circles=((3.6, 2.9, 1.5),))
    c.gear(0.4, 3.6, 1.7, 0.18, colour='#777d82')
    c.pantograph(5.3, z=AH + 0.14, reach=5.5, colour='#3b3f42', wide=1.6)
    c.under(0.2, 7.0, wide=2.0, z=0.18)


# -- Riffelalp: a toast rack on four wheels, open above the waist
RED, OCHRE, GREEN = '#cf1f26', '#d8ab5c', '#1f6b45'


@vehicle('riffelalp-tram', px=56)
def riffelalp(v):
    c = v.car('car', 5.3, 1.5, 2.62, 0.42, join=False)
    L = 5.3
    posts = (0.72, 1.70, 2.65, 3.60, 4.58)
    # (what lies over the waist is seen from far away only, where the car is a plain box)
    for s in (c.side,):
        s.fill(RED)
        s.rect(0.72, 1.32, L - 0.72, 2.32, '#3a3d3a')
        s.rect(-1, 1.32, 0.66, 2.32, '#575b57')
        s.rect(L - 0.66, 1.32, L + 1, 2.32, '#575b57')
        for a, b in zip(posts, posts[1:]):
            m = (a + b) / 2
            s.rect(a + 0.06, 0.60, b - 0.06, 1.24, OCHRE, r=0.02)
            [
                s.rect(q - 0.17, 0.66, q + 0.17, 1.18, '#b98a40', r=0.02)
                or s.rect(q - 0.13, 0.70, q + 0.13, 1.14, OCHRE, r=0.02)
                for q in (m - 0.20, m + 0.20)
            ]
        for p in posts:
            s.rect(p - 0.03, 1.2, p + 0.03, 2.32, RED)
            s.rect(p + 0.04, 1.36, p + 0.16, 2.30, GREEN)
        s.rect(1.35, 2.36, L - 1.35, 2.58, '#e8c876')
    for f in (c.front, c.rear):
        f.fill(RED)
        f.rect(-0.62, 1.38, 0.62, 2.32, '#575b57')
        f.rect(-0.52, 0.56, 0.52, 1.28, shade(RED, 0.88), r=0.03)
        f.rect(-0.49, 0.59, 0.49, 1.25, RED, r=0.03)
    c.roof.fill('#c02a2c')
    c.body(
        [(0.68, 0.42), (0.74, 0.50, 0.03), (0.74, 1.32, 0.02), (0, 1.33)],
        nose=Nose(
            top=[(0, 1.33), (0.16, 1.33)],
            low=[(0, 0.42), (0.16, 0.42)],
            wide=[(0, 0.84), (0.05, 0.93), (0.16, 1)],
            straight=True,
        ),
        tail=Nose(
            top=[(0, 1.33), (0.16, 1.33)],
            low=[(0, 0.42), (0.16, 0.42)],
            wide=[(0, 0.84), (0.05, 0.93), (0.16, 1)],
            straight=True,
        ),
        roof_from=0.99,
        end=0,
    )
    P, F = S.box(0.70, L - 0.70, -0.70, 0.70, 1.325, 1.335)
    c.add(P, F, '#5a4630', lods=(0, 1))
    # The roof: a shallow vault that hangs over both platforms, with the yellow boards on its edges.
    prof = S.rounded([(0, 2.34), (0.78, 2.34), (0.80, 2.42), (0.52, 2.55), (0, 2.62)], 0.05, 2)
    R = [
        (x, S.ring(prof, k, 2.34, h, 2.34, 2.62))
        for x, k, h in (
            (-0.05, 0.80, 2.52),
            (0.10, 0.95, 2.58),
            (0.45, 1, 2.62),
            (L - 0.45, 1, 2.62),
            (L - 0.10, 0.95, 2.58),
            (L + 0.05, 0.80, 2.52),
        )
    ]
    P, F = S.loft(R)
    c.add(P, F, '#c8262b')
    P, F = S.box(-0.05, L + 0.05, -0.79, 0.79, 2.34, 2.62, 0.16, foot=True)
    c.add(P, F, '#c8262b', lods=(1,))
    for k in (-1, 1):
        P, F = S.box(1.35, L - 1.35, *sorted((k * 0.77, k * 0.815)), 2.38, 2.60)
        c.add(P, F, '#e8c876')
        for p in posts + (0.10, L - 0.10):
            P, F = S.bar(
                (p, k * (0.70 if 0.5 < p < L - 0.5 else 0.60), 1.30),
                (p, k * (0.70 if 0.5 < p < L - 0.5 else 0.60), 2.36),
                0.055,
            )
            c.add(P, F, RED)
        for p in posts:
            P, F = S.box(p + 0.03, p + 0.17, *sorted((k * 0.67, k * 0.72)), 1.36, 2.34)
            c.add(P, F, GREEN, lods=(0, 1))
    for x in (1.20, 2.17, 3.12, 4.09):
        P, F = S.box(x - 0.05, x + 0.05, -0.62, 0.62, 1.3, 1.72)
        c.add(P, F, OCHRE)
    bogie(c, L / 2, base=1.7, wheel=0.50, gauge=0.8)
    c.under(0.5, L - 0.5, wide=1.0, z=0.26)
    for end in (True, False):
        c.lamps([(0, 1.08)], r=0.085, front=end)
        c.coupler(z=0.36, out=0.22, front=end, size=0.16)


# -- Alpintrans: a tractor dressed up as a steam engine, and its wagons
YELLOW, DARK, IRON = '#f3cf17', '#1d1f21', '#3a3d40'


def tube(c, x0, x1, y, z, r, colour, n=16, r1=None, lods=(0, 1)):
    """A round body along the car, `r1`: its front's radius. From further away it has eight sides."""
    for l in lods:
        t = np.linspace(0, 2 * np.pi, 8 if l else n, endpoint=False)
        ring = lambda q: np.c_[y - q * np.sin(t), z - q * np.cos(t)]
        P, F = S.loft([(x0, ring(r)), (x1, ring(r1 or r))])
        c.add(P, F, colour, lods=(l,))


@vehicle('alpintrans-train', px=52)
def roadtrain(v):
    c = v.car('engine', 5.1, 1.75, 2.62, 0.42, join=False)
    L = 5.1
    s = c.side
    s.fill(YELLOW)
    c.roof.fill('#e9c515')
    cab = 1.95
    s.rect(-1, 0.40, L + 1, 0.80, DARK)
    s.rect(-1, 0.50, L + 1, 0.72, YELLOW)
    s.rect(0.10, 1.50, cab - 0.05, 2.32, DARK, r=0.05)
    s.windows(0.17, cab - 0.12, 1.56, 2.26, count=2, gap=0.07, r=0.04, frame=0, tint=GLASS)
    s.rect(0.16, 0.92, cab - 0.12, 1.38, shade(YELLOW, 0.93), r=0.03)
    s.rect(cab + 0.02, 1.28, L + 1, 3, '#d9d9d2')
    s.rect(cab + 0.02, 1.28, L - 0.55, 2.02, YELLOW)
    for x in (2.6, 3.3, 4.0):
        s.rect(x - 0.02, 1.28, x + 0.02, 2.02, DARK)
    s.rect(L - 1.35, 2.0, L - 1.05, 2.62, YELLOW)
    f = c.front
    f.fill(YELLOW)
    f.rect(-0.80, 1.52, 0.80, 2.36, DARK, r=0.05)
    f.window(-0.74, 1.58, 0.74, 2.30, r=0.04, frame=0)
    f.rect(-1, 0.42, 1, 0.52, DARK)
    r = c.rear
    r.fill(YELLOW)
    r.rect(-0.72, 1.50, 0.72, 2.32, DARK, r=0.05)
    r.window(-0.66, 1.56, 0.66, 2.26, r=0.04, frame=0)
    # The frame, then the cab and all that stands before it.
    c.body(
        [(0.80, 0.42), (0.86, 0.48, 0.03), (0.86, 0.86, 0.03), (0, 0.88)],
        nose=Nose(
            top=[(0, 0.60), (0.35, 0.86), (0.5, 0.88)],
            low=[(0, 0.42), (0.5, 0.42)],
            wide=[(0, 0.92), (0.2, 1), (0.5, 1)],
            straight=True,
        ),
        roof_from=0.6,
        end=0.02,
    )
    P, F = S.box(0.08, cab, -0.80, 0.80, 0.86, 2.40)
    c.painted(P, F)
    prof = S.rounded([(0, 2.38), (0.90, 2.38), (0.90, 2.44), (0.60, 2.56), (0, 2.62)], 0.05, 2)
    P, F = S.loft(
        [(-0.05, S.ring(prof, 1, 2.38, 2.62, 2.38, 2.62)), (cab + 0.20, S.ring(prof, 1, 2.38, 2.62, 2.38, 2.62))]
    )
    c.add(P, F, YELLOW, lods=(0, 1))
    tube(c, cab - 0.05, 4.35, 0, 1.45, 0.48, YELLOW)
    tube(c, 4.35, 4.62, 0, 1.45, 0.52, YELLOW)
    tube(c, 4.62, 4.66, 0, 1.45, 0.44, DARK, r1=0.42)
    tube(c, 4.66, 4.72, 0, 1.45, 0.13, YELLOW, n=10, lods=(0,))
    for x in (2.45, 3.05, 3.75):
        tube(c, x, x + 0.05, 0, 1.45, 0.492, DARK, lods=(0,))
    for a in np.linspace(0, np.pi, 4, endpoint=False):
        P, F = S.bar(
            (4.67, -0.42 * np.cos(a), 1.45 - 0.42 * np.sin(a)), (4.67, 0.42 * np.cos(a), 1.45 + 0.42 * np.sin(a)), 0.035
        )
        c.add(P, F, YELLOW)

    def column(x, z0, z1, r, r1, colour, n=12, lods=(0, 1)):
        for l in lods:
            n = 6 if l else n
            t = np.linspace(0, 2 * np.pi, n, endpoint=False)
            P = np.r_[
                np.c_[x + r * np.cos(t), r * np.sin(t), np.full(n, z0)],
                np.c_[x + r1 * np.cos(t), r1 * np.sin(t), np.full(n, z1)],
                [[x, 0, z1]],
            ]
            F = [
                q
                for k in range(n)
                for j in [(k + 1) % n]
                for q in ((k, j, n + j), (k, n + j, n + k), (n + k, n + j, 2 * n))
            ]
            c.add(P, np.array(F), colour, lods=(l,))

    column(4.05, 1.88, 2.50, 0.13, 0.15, YELLOW)
    column(4.05, 2.50, 2.60, 0.24, 0.22, YELLOW)
    column(4.05, 2.60, 2.62, 0.17, 0.17, DARK, lods=(0,))
    column(3.35, 1.88, 2.08, 0.20, 0.14, YELLOW)
    column(2.70, 1.88, 2.10, 0.22, 0.15, YELLOW)
    for k in (-1, 1):
        P, F = S.box(2.15, 4.2, *sorted((k * 0.56, k * 0.84)), 0.86, 1.05)
        c.add(P, F, YELLOW)
        P, F = S.disc((4.80, k * 0.66, 1.08), 0.17, 'x', 1, 14, 0.16)
        c.add(P, F, DARK)
        P, F = S.disc((4.81, k * 0.66, 1.08), 0.125, 'x', 1, 12)
        c.add(P, F, '#ffffff', gloss=0.5, mat=2)
    c.wheels([1.0, 3.75], r=0.38, rim=YELLOW, out=-0.02)
    # A wagon: yellow slats to the waist, black posts and panes, a grey roof.
    c = v.car('wagon', 4.9, 1.75, 2.40, 0.40, join=False)
    L = 4.9
    s = c.side
    s.fill(YELLOW)
    s.rect(-1, 1.16, L + 1, 2.16, DARK)
    s.windows(0.10, L - 0.10, 1.24, 2.08, count=5, gap=0.10, r=0.03, frame=0, tint='#3a4248')
    s.rect(-1, 2.16, L + 1, 3, '#9ea3a6')
    for z in (0.56, 0.72, 0.88, 1.04):
        s.rect(-1, z - 0.012, L + 1, z + 0.012, '#6b5a08')
    for i in range(1, 5):
        x = 0.05 + i * (L - 0.1) / 5
        s.rect(x - 0.02, 0.4, x + 0.02, 1.16, '#6b5a08')
    for f in (c.front, c.rear):
        f.fill(YELLOW)
        f.rect(-0.78, 1.20, 0.78, 2.10, DARK, r=0.03)
        f.windows(-0.70, 0.70, 1.28, 2.02, count=2, gap=0.08, r=0.03, frame=0, tint='#3a4248')
        f.rect(-2, 2.16, 2, 3, '#9ea3a6')
    c.roof.fill('#9ea3a6')
    c.body(
        [(0.80, 0.40), (0.86, 0.46, 0.03), (0.86, 2.14, 0.03), (0.80, 2.24, 0.08), (0.5, 2.37, 0.1), (0, 2.40)],
        end=0.04,
    )
    c.wheels([0.95, L - 0.95], r=0.27, rim=YELLOW, out=-0.04)
    c.arches([0.95, L - 0.95], r=0.31, z=0.27)
    P, F = S.bar((L - 0.05, 0, 0.42), (L + 0.55, 0, 0.42), 0.08)
    c.add(P, F, IRON)
