"""Schloss Thun: the keep of about 1190 (Zähringen) with its hall, four corner towers and the roof of 1430-36, and what is joined to it on the yard: the covered stairs and the low timber-framed shed.

Measured: swissSURFACE3D (walls, taper of the towers, cones, roof planes, gables, chimneys, roofs in the yard), swissBUILDINGS3D 3.0 (turn of the octagons, plan of stairs and shed).
Read off photos solved against the scan (views/schloss-thun.json, northwest, southeast and air): windows, slits, lion corbels, poles and vanes. Not seen in any photo: the western of the
two hall windows in the north wall (half hidden by the turret; placed as in the south wall), and what lies under the stairs.
Own frame: middle of the keep, x east along the long side, y north. Heights: yard 592.8 to 596, outside in the north 597.5, eaves 618.1, ridge 635.15, eaves of the towers 623.1, tips of their cones 632.2."""

import math
from kit.build import Opening as O

_WHY = 'the scan caught the ball of this pole at 635.5 m, where the model has it, but not the thin vane over it (1.9 m more in the photos of 2014); the cone below stays in the comparison'
W, ROOF, DARK, POLE = 'plaster', 'tile', 'dark', 'zinc'
G = 592.0
# corner towers: axis, half width of the smooth shaft, direction of a side of the octagon, radius of the rough lower part at 598, 606, 611 and 615, the cone (half width at 624, slope, how
# much the foot swings out), windows (direction, foot, width, height, shape)
TOWERS = {
    'ne': (
        10.96,
        7.60,
        2.80,
        28.0,
        (3.35, 3.15, 3.0, 2.92),
        (2.40, 0.272, 0.087),
        [
            (-16, 619.2, 0.45, 1.1, 'arch'),
            (-35, 616.3, 0.35, 1.3, 'rect'),
            (116, 618.1, 0.4, 1.1, 'arch'),
            (134, 615.9, 0.45, 1.0, 'arch'),
        ],
    ),
    'se': (
        10.53,
        -7.24,
        2.67,
        18.0,
        (3.05, 2.98, 2.95, 2.81),
        (2.23, 0.244, 0.079),
        [
            (-19, 619.2, 0.45, 1.1, 'arch'),
            (3, 616.5, 0.35, 1.2, 'arch'),
            (-101, 619.0, 0.4, 1.0, 'arch'),
            (-100, 616.2, 0.4, 0.9, 'arch'),
        ],
    ),
    'nw': (
        -10.33,
        7.75,
        2.67,
        12.0,
        (3.45, 3.16, 3.0, 2.79),
        (2.29, 0.259, 0.065),
        [(214, 618.3, 0.45, 1.2, 'arch'), (183, 615.8, 0.35, 1.3, 'rect'), (100, 618.3, 0.4, 1.1, 'arch')],
    ),
    'sw': (
        -10.50,
        -7.03,
        2.58,
        0.0,
        (2.92, 2.82, 2.76, 2.68),
        (2.14, 0.240, 0.065),
        [
            (153, 618.4, 0.4, 1.1, 'arch'),
            (146, 615.7, 0.5, 1.1, 'rect'),
            (215, 615.7, 0.35, 1.2, 'rect'),
            (-80, 619.0, 0.4, 1.0, 'arch'),
            (-50, 616.2, 0.5, 0.95, 'rect'),
        ],
    ),
}
IGNORE = [
    ([(x + 0.8 * math.cos(math.pi * i / 6), y + 0.8 * math.sin(math.pi * i / 6)) for i in range(12)], 632, 645, _WHY)
    for x, y, *_ in TOWERS.values()
]
IGNORE += [
    (
        [(x + 1.0 * math.cos(math.pi * i / 6), 0.27 + 1.0 * math.sin(math.pi * i / 6)) for i in range(12)],
        636,
        645,
        'the ball of the pole on the ridge; the scan did not catch the vane over it',
    )
    for x in (-3.1, 3.24)
]
A, B, C, D = (
    (-12.0, -8.88),
    (12.7, -8.76),
    (12.09, 9.18),
    (-12.26, 9.34),
)  # the keep's corners, south-west first (they lie inside the towers)
RN, RS, RE, RW = (
    (635.71, -1.9),
    (634.67, 1.89),
    (641.21, -1.86),
    (640.47, 1.82),
)  # the roof's planes: height over the middle, slope


def build(b):
    keep(b)
    roof(b)
    for k, t in TOWERS.items():
        tower(b, k, *t)
    if b.lod < 2:
        gables(b)
    yard(b)


def keep(b):
    far, near = b.lod == 2, b.lod == 0
    seg = dict(shape='segment', depth=0.55, glass='glass')
    hall = dict(shape='arch', depth=0.6, glass='glass')
    small = dict(shape='arch', depth=0.5, glass='glass')
    with b.part('keep'):
        s = (
            [O(x + 12.0, 616.2, 0.9, 1.65, **small) for x in (-5.85, -3.6, -1.25, 1.1)]
            + [O(x + 12.0, 608.2, 1.2, 2.8, **hall) for x in (-4.0, 4.5)]
            + [O(x + 12.0, 604.45, 1.2, 1.95, **hall) for x in (-4.0, 4.5)]
        )
        s += [O(16.6, 615.5, 1.15, 2.2, depth=0.5, glass='wood-dark')]
        n = (
            [O(12.09 - x, 616.2, 0.85, 1.6, **small) for x in (4.4, 1.6, -1.2, -4.0, -6.5)]
            + [O(12.09 - x, 608.2, 1.2, 2.8, **hall) for x in (3.1, -4.4)]
            + [O(12.09 - x, 604.45, 1.2, 1.6, **hall) for x in (2.6, -4.4)]
        )
        e = [O(y + 8.76, 616.2, 1.3, 1.7, **seg) for y in (-1.8, 1.4)]
        w = [O(9.34 - y, 616.3, 1.3, 1.6, **seg) for y in (1.4, -1.8)] + [
            O(9.34 + 1.05, 606.3, 0.3, 1.1, depth=0.4, glass=DARK)
        ]
        b.wall(A, B, G, 617.75, W, s)
        b.wall(B, C, G, 617.75, W, e)
        b.wall(C, D, G, 617.75, W, n)
        b.wall(D, A, G, 617.75, W, w)
        if near:  # the three lions under the eaves in the east
            for y in (-3.9, 0.1, 4.1):
                x = 12.4 - 0.034 * y
                b.box(x - 0.1, y - 0.2, 617.25, x + 0.28, y + 0.2, 617.62, 'bern', bottom=True)
                b.box(x - 0.1, y - 0.26, 617.6, x + 0.48, y + 0.26, 618.02, 'bern', bottom=True)


def ring(z, y1, y0, x1, x0, cut):
    """The roof's outline at a height with its corners cut off, counter-clockwise from the south-west."""
    return [
        (x0, y0 + cut, z),
        (x0 + cut, y0, z),
        (x1 - cut, y0, z),
        (x1, y0 + cut, z),
        (x1, y1 - cut, z),
        (x1 - cut, y1, z),
        (x0 + cut, y1, z),
        (x0, y1 - cut, z),
    ]


def roof(b):
    at = lambda z: ((z - RN[0]) / RN[1], (z - RS[0]) / RS[1], (z - RE[0]) / RE[1], (z - RW[0]) / RW[1])
    with b.part('roof'):
        eaves = ring(618.1, 9.62, -9.17, 12.85, -12.65, 3.8)
        b.rings(
            [ring(617.7, 9.24, -8.8, 12.38, -12.1, 3.6), ring(618.0, 9.5, -9.05, 12.72, -12.5, 3.75), eaves],
            W,
            crease=30,
        )
        # above the curve at the foot four flat planes, and a narrow triangle at each corner from the ridge's end down to the tower
        z, r, u = 635.15, 0.27, 619.6
        y1, y0, x1, x0 = at(u)
        d = 0.248 * (z - u)
        p, q = (-2.93, r, z), (3.26, r, z)
        foot = [
            (x0, r - d, u),
            (p[0] - d, y0, u),
            (q[0] + d, y0, u),
            (x1, r - d, u),
            (x1, r + d, u),
            (q[0] + d, y1, u),
            (p[0] - d, y1, u),
            (x0, r + d, u),
        ]
        b.rings(
            [eaves] + ([ring(618.55, 9.12, -8.65, 12.33, -12.12, 4.0)] if b.lod < 2 else []) + [foot], ROOF, crease=60
        )
        a, c, d, e, f, g, h, i = foot
        b.face([c, d, q, p], ROOF)
        b.face([g, h, p, q], ROOF)
        for v in ((a, c, p), (d, e, q), (e, f, q), (f, g, q), (h, i, p), (i, a, p)):
            b.face(v, ROOF)
    with b.part('poles'):
        for x in (-3.0, 3.3):
            pole(b, x, 0.27, 635.0, 639.5, 643.3, 0.3)


def pole(b, x, y, z0, z1, z2, r):
    """A tapering pole with its ball at z1 and the vane at the top."""
    if b.lod == 2:
        b.lathe(x, y, [(0.13, z0 - 0.3), (0.05, z2)], POLE, 3)
        return
    t = b.pick(0.13, 0.13)
    n = b.pick(8, 4)
    b.lathe(
        x,
        y,
        [(t, z0 - 0.4), (0.075, z1 - r)]
        + ([(r * 0.8, z1 - r * 0.35), (r, z1), (r * 0.8, z1 + r * 0.35)] if b.lod == 0 else [(r, z1)])
        + [(0.045, z1 + r), (0.02, z2)],
        POLE,
        n,
        40,
    )
    if b.lod == 0:
        b.box(x - 0.012, y, z2 - 0.62, x + 0.012, y + 0.52, z2 - 0.12, 'gold', bottom=True)


def tower(b, name, x, y, r, face, low, cone, windows):
    n = b.pick(32, 16, 8)
    near = b.lod == 0
    tan = math.tan(math.pi / 8)
    with b.at(x, y, turn=face), b.part('tower ' + name):
        round_ = lambda q, z, m=n, turn=0.0: [
            (q * math.cos(math.tau * i / m + turn), q * math.sin(math.tau * i / m + turn), z) for i in range(m)
        ]
        eight = lambda a, z, m=8: [tuple(v) + (z,) for v in octagon(a, m)]
        half = -math.pi / n if b.lod == 2 else 0.0
        foot, belly, chest, neck = low
        b.rings(
            [round_(q, z) for q, z in zip((foot + 0.1, foot, belly, chest, neck), (G, 598.0, 606.0, 611.0, 615.0))]
            if b.lod < 2
            else [round_(foot * 1.05, G, 8, half), eight(neck, 615.0)],
            W,
            crease=50,
        )
        a = r + 0.05  # the octagon's half width
        if b.lod == 2:
            b.rings([eight(neck, 615.0), eight(a, 623.0)], W, crease=20)
        else:
            b.rings([round_(neck, 615.0), round_(r, 615.3)], W, crease=50)
            shaft = [
                O(math.radians((d - face) % 360) * r, z, w, h, sh, 0.35, DARK if near else 'dark')
                for d, z, w, h, sh in windows
            ]
            b.bow(0, 0, r, 0, 360, 615.3, 620.4, W, shaft, step=math.tau * r / n * 1.001 / b.pick(1, 2))
            b.rings(
                [round_(r, 620.4), eight(a, 621.05, n)], W, crease=25
            )  # the corners of the head grow out of the round shaft
            c = octagon(a, 8)
            for i in range(8):
                p, q = c[i], c[(i + 1) % 8]
                l = math.dist(p, q)
                b.wall(p, q, 621.05, 623.15, W, [O(l / 2, 621.98, 0.78, 0.82, 'segment', 0.35, DARK)])
        w, slope, out = cone
        wide = lambda z: w + slope * (624 - z) + out * max(0, 626 - z)
        cone = [(wide(z) + d, z) for z, d in ((623.05, 0.1), (623.6, 0.0), (624.6, 0.0), (626.0, 0.0), (632.4, 0.0))]
        cone = b.pick(cone, [cone[i] for i in (0, 1, 3, 4)], [cone[i] for i in (0, 3, 4)])
        under = eight(a - 0.05, 623.1)
        b.rings([under, eight(*cone[0])], ROOF, crease=20)
        b.rings([eight(u, z) for u, z in cone], ROOF, crease=20)
        pole(b, 0, 0, 632.3, 635.45, 637.3, 0.24)


def octagon(a, m=8):
    """Its corners, counter-clockwise, with the middle of a side to the east; m points if more are wanted, spread over the sides (m / 8 on each)."""
    c = [
        (
            a / math.cos(math.pi / 8) * math.cos(math.pi / 8 * (2 * i - 1)),
            a / math.cos(math.pi / 8) * math.sin(math.pi / 8 * (2 * i - 1)),
        )
        for i in range(9)
    ]
    k = m // 8
    out = []
    for p, q in zip(c, c[1:]):
        out += [(p[0] + (q[0] - p[0]) * j / k, p[1] + (q[1] - p[1]) * j / k) for j in range(k)]
    s = k // 2
    return (
        out[s:] + out[:s] if k > 1 else out
    )  # (with more points the first one lies in the east, as on the round shaft)


def gables(b):
    """The low dormers that only lift the tiles, three rows of them, and two chimneys."""

    def lift(x, y, turn, plane, z, w=1.35):  # its front stands at (x, y) and looks to -y in its own frame
        (h0, s), up, o = plane, 0.75, 0.4  # (the tiles reach 0.4 m over the low opening)
        x, y, z = x - o * math.sin(math.radians(turn)), y + o * math.cos(math.radians(turn)), z + up * o
        d = abs(y if turn in (0, 180) else x)
        foot = h0 - abs(s) * d
        rise = lambda t: foot + abs(s) * t
        l = (z - foot) / (abs(s) - up)
        with b.at(x, y, turn=turn):
            v = w / 2
            b.face([(-v, 0, foot - 0.05), (v, 0, foot - 0.05), (v, 0, z), (-v, 0, z)], ROOF)
            if b.lod == 0:
                b.face(
                    [
                        (-v + 0.1, -0.02, foot + 0.06),
                        (v - 0.1, -0.02, foot + 0.06),
                        (v - 0.1, -0.02, z - 0.03),
                        (-v + 0.1, -0.02, z - 0.03),
                    ],
                    DARK,
                )
            b.face(
                [
                    (-v - 0.05, -o, z - up * o),
                    (v + 0.05, -o, z - up * o),
                    (v, l + 0.1, z + up * (l + 0.1)),
                    (-v, l + 0.1, z + up * (l + 0.1)),
                ],
                ROOF,
            )
            b.face([(-v - 0.05, -o, z - up * o), (-v, 0, z - 0.02), (v, 0, z - 0.02), (v + 0.05, -o, z - up * o)], ROOF)
            for q in (1, -1):
                f = [(q * v, 0, foot - 0.05), (q * v, l, z + up * l), (q * v, 0, z)]
                b.face(f if q > 0 else f[::-1], ROOF)

    with b.part('dormers'):
        for y, z, xs in (
            (-8.0, 620.45, (-3.8, 3.9)),
            (-3.8, 628.7, (-2.55, 0.75, 2.8)),
            (-1.62, 632.75, (-1.55, 1.75)),
        ):
            for x in xs:
                lift(x, y, 0, RS, z)
        for y, z, xs in ((8.5, 620.45, (-3.63, 3.9)), (4.22, 628.7, (-2.55, 0.75, 2.85)), (2.1, 632.75, (-1.45, 1.7))):
            for x in xs:
                lift(x, y, 180, RN, z)
        for x, z, y in ((7.25, 628.85, -0.15), (11.8, 620.3, -0.2)):
            lift(x, y, 90, RE, z)
        for x, z, y in ((-7.2, 628.65, 0.1), (-11.65, 620.2, -0.45)):
            lift(x, y, -90, RW, z)
    with b.part('chimneys'):
        b.box(0.28, -7.7, 620, 1.12, -6.95, 622.6, W, top=False)
        b.rings(
            [
                [(0.18, -7.8, 622.6), (1.22, -7.8, 622.6), (1.22, -6.8, 622.6), (0.18, -6.8, 622.6)],
                [(0.5, -7.35, 623.05), (0.9, -7.35, 623.05), (0.9, -7.25, 623.05), (0.5, -7.25, 623.05)],
            ],
            ROOF,
            cap0=ROOF,
            cap1=ROOF,
        )
        b.box(10.7, -1.45, 620, 11.25, -0.68, 621.95, W, top=False)
        b.box(10.6, -1.55, 621.95, 11.35, -0.58, 622.1, ROOF, bottom=ROOF)
        b.box(-10.95, -3.25, 620, -10.3, -2.78, 622.5, 'zinc')


def slab(b, out, h, t, mat, under=None):
    """A thin roof over an outline (counter-clockwise), its upper side at the height h(x, y)."""
    top = [(x, y, h(x, y)) for x, y in out]
    low = [(x, y, z - t) for x, y, z in top]
    b.face(top, mat)
    b.rings([low, top], mat)
    b.face(low[::-1], under or 'wood-dark')


def yard(b):
    """What leans against the keep in the east: the landing before the door of the hall, the covered stairs down to the wall walk, and the shed."""
    x0 = 12.3
    far = b.lod == 2
    lower = 608.35
    e = lambda x, y: 618.6 - 0.59 * x
    with b.part('landing'):
        wall = [(x0, -5.0), (14.2, -5.0), (14.2, 2.45), (x0, 2.45)]
        b.prism(wall[:3] + [(x0, 2.45)], G, lower, W, bottom=False, top=False)
        P, l = b.on_wall((14.26, -5.06), (14.26, 2.45))
        b.rings(
            [[(x, y, z) for x, y in ((x0, -5.06), (14.26, -5.06), (14.26, 2.5), (x0, 2.5))] for z in (lower, 609.95)],
            'wood',
            cap0='wood',
            closed=True,
        )
        if b.lod == 0:
            b.face([P(u, z, 0.02) for u, z in ((1.45, 608.75), (2.15, 608.75), (2.15, 609.65), (1.45, 609.65))], DARK)
        x0 = 12.1
        o = [(x0, -5.75), (14.85, -5.75), (14.85, 2.95), (x0, 2.95)]
        z = e(14.85, 0)
        g = 611.45
        t = 0.14
        low = [(x, y, z) for x, y in o]
        b.face([low[1], low[2], (x0, 1.7, g), (x0, -4.5, g)], ROOF)
        b.face([low[0], low[1], (x0, -4.5, g)], ROOF)
        b.face([low[2], low[3], (x0, 1.7, g)], ROOF)
        b.rings([[(x, y, z - t) for x, y in o], low], ROOF)
        b.face([(x, y, z - t) for x, y in o][::-1], 'wood-dark')
    with b.part('stairs'):
        h = lambda x, y: 611.58 - 0.4 * y - 0.08 * x
        curve = (
            [(14.2, 2.45), (14.3, 3.4), (14.62, 4.6), (15.05, 5.8), (15.3, 7.45)]
            if not far
            else [(14.2, 2.45), (15.3, 7.45)]
        )
        foot = lambda y: 607.45 - 0.42 * (y - 2.45)  # the parapet's top, under the open gallery
        for p, q in zip(curve, curve[1:]):
            b.face([(*p, G), (*q, G), (*q, foot(q[1])), (*p, foot(p[1]))], W)
            b.face(
                [(*p, foot(p[1])), (*q, foot(q[1])), (q[0] - 0.4, q[1], foot(q[1])), (p[0] - 0.4, p[1], foot(p[1]))], W
            )
            b.face(
                [
                    (p[0] - 0.4, p[1], foot(p[1])),
                    (q[0] - 0.4, q[1], foot(q[1])),
                    (q[0] - 0.4, q[1], foot(q[1]) - 1.2),
                    (p[0] - 0.4, p[1], foot(p[1]) - 1.2),
                ],
                W,
            )
        q = curve[-1]
        b.face([(*q, G), (11.6, q[1], G), (11.6, q[1], foot(q[1])), (*q, foot(q[1]))], W)
        for p, q in zip(curve, curve[1:]):
            b.face(
                [
                    (p[0] - 0.4, p[1], foot(p[1]) - 1.2),
                    (q[0] - 0.4, q[1], foot(q[1]) - 1.2),
                    (11.6, q[1], foot(q[1]) - 1.2),
                    (11.6, p[1], foot(p[1]) - 1.2),
                ],
                'wood-dark',
            )
        out = (
            [(12.0, 2.75), (14.98, 2.75), (15.3, 4.2), (15.75, 6.0), (15.95, 7.6), (12.0, 7.6)]
            if not far
            else [(12.0, 2.75), (14.98, 2.75), (15.95, 7.6), (12.0, 7.6)]
        )
        slab(b, out, h, 0.14, ROOF)
        if b.lod == 0:
            for x, y in ((14.0, 3.3), (14.42, 4.7), (14.95, 6.2), (15.1, 7.3)):
                b.box(x - 0.09, y - 0.09, foot(y) - 0.1, x + 0.09, y + 0.09, h(x, y) - 0.1, 'wood-dark')
    with b.part('shed'):
        h = lambda x, y: 605.77 - 0.38 * x + 0.05 * y
        s = [(12.0, -7.35), (17.35, -7.75), (18.75, 7.0), (12.0, 7.0)]
        tz = [h(x, y) - 0.1 for x, y in s]
        sill = 595.95
        low = [(x, y, G) for x, y in s]
        mid = [(x, y, sill + max(0, y) * 0.12) for x, y in s]
        top = [(x, y, z) for (x, y), z in zip(s, tz)]
        for i in (0, 1, 2):
            j = i + 1
            b.face([low[i], low[j], mid[j], mid[i]], 'plaster')
            b.face([mid[i], mid[j], top[j], top[i]], 'plaster')
        slab(b, [(12.0, -7.75), (17.8, -8.1), (19.4, 7.3), (12.0, 7.3)], h, 0.16, ROOF)
        if b.lod == 0:  # the frame of the yard side: posts, a rail, windows between
            p, q = s[1], s[2]
            P, l = b.on_wall(p, q)
            up = lambda u: h(p[0] + (q[0] - p[0]) * u / l, p[1] + (q[1] - p[1]) * u / l) - 0.12
            for i in range(9):
                u = 0.12 + (l - 0.24) * i / 8
                f = sill + max(0, p[1] + (q[1] - p[1]) * u / l) * 0.12
                b._block(P, u - 0.11, u + 0.11, f, up(u), 0.07, 'wood-dark')
            for i in range(8):
                u = 0.12 + (l - 0.24) * (i + 0.5) / 8
                f = sill + max(0, p[1] + (q[1] - p[1]) * u / l) * 0.12
                b._block(P, u - 0.75, u + 0.75, f + 0.95, f + 1.1, 0.06, 'wood-dark')
                b.face(
                    [
                        P(u + a, z, 0.02)
                        for a, z in ((-0.42, f + 1.15), (0.42, f + 1.15), (0.42, up(u) - 0.3), (-0.42, up(u) - 0.3))
                    ],
                    'glass',
                )
