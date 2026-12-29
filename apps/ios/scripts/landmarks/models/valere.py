"""Basilique de Valère on its rock over Sion: the fortified church of the 12th and 13th century, with the stepped gable and the rose in the west, the crenellated aisle, the bell tower, the
polygonal apse with battlements over its round foot, and the buildings in front of the west side.

Measured: swissSURFACE3D of 2022 (all roofs, gables, walls and parapets: 21 points a square metre, read to about 10 cm), swissBUILDINGS3D, SWISSIMAGE. Read off photos solved against the scan (views/valere.json):
windows, battlements, buttresses, portal.
  south: Hadi, "SION Suisse HDSR S5is IMG 2170"; west: "Sion-023"; north: "Basilique de Valère, Sion (VS)"; northeast: "Château de Valère from Tourbillon"; east: "Est de Valère". All on Wikimedia Commons, only looked at;
  authors and licences are listed in photos.json when fetched.
Not seen in any photo: the west wall of the block under the terrace and the north side of the house in front of it (a tree stands there), the wall behind the scaffolding of 2022.
Left out: down-pipes, wall anchors, gutters, putlog holes, the shutters. The houses and walls round the church, also the pointed roof of the well, stay those of the survey.
Frame: x along the nave towards the choir, y = 0 under its ridge. Heights: ground 610 to 616, eaves 633.6, ridge 636.5, eaves of the tower 641.2, its tip 645.8."""

import math
from shapely.geometry import Polygon
from kit.build import Opening as O, offset
from castle import sheet

STONE, SLATE, LEAD, DARK, WOOD, GLASS = 'rubble', 'slate', 'zinc', 'dark', 'wood-dark', 'glass'
Z0 = 609.0
APSE = [(26.8, -4.72), (30.1, -4.52), (32.95, -2.1), (33.0, 2.2), (30.4, 4.65), (27.2, 4.75)]
DRUM = [
    (29.45, -5.3),
    (30.7, -4.95),
    (31.6, -4.4),
    (32.45, -3.75),
    (33.2, -2.9),
    (33.7, -2.1),
    (34.05, -1.1),
    (34.15, 0),
    (34.1, 1.1),
    (33.9, 2.1),
    (33.5, 3.0),
    (32.95, 3.9),
    (32.0, 4.9),
]
TOWER = [(17.9, 4.1), (27.33, 4.1), (27.22, 11.35), (17.88, 11.72)]
RIBS = ((-4.7, -3.8), (2.3, 3.15), (9.75, 10.6))
_WORKS = 'scaffolding and covers of the restoration of 2022, photo 56 (Château de Valère from Tourbillon)'
IGNORE = [
    ([(-4.0, 8.75), (2.9, 8.75), (2.9, 11.0), (-4.0, 11.0)], 616.8, 626.0, _WORKS),
    ([(-3.75, 4.6), (2.25, 4.6), (2.25, 8.0), (-3.75, 8.0)], 626.0, 630.6, _WORKS),
]


def build(b):
    if b.lod == 2:
        return far(b)
    nave(b)
    aisles(b)
    west(b)
    houses(b)
    transept(b)
    choir(b)
    tower(b)
    annexes(b)


# --- helpers


def few(q, n):
    """The opening q with a head of n pieces."""
    f = q.outline
    q.outline = lambda grow=0.0, n=n, drop=None: f(grow, n, drop)
    return q


def order(u, z, w, h, W=None, H=None, shape='arch', depth=0.75, plate=0.35, **k):
    """A window deep in a wider recess with the same head."""
    W = W or w + 0.6
    H = H or h + 0.35
    return few(O(u, z - 0.05, W, H, shape, depth, lights=[few(O(u, z, w, h, shape), 6)], plate=plate, **k), 8)


def hole(u, z, w, h, **k):
    return O(u, z, w, h, **{**dict(depth=0.35, glass=DARK), **k})


def cross(u, z, w, h, at=0.6):
    return O(u, z, w, h, depth=0.25, bars=(2, (at,)), bar=0.16, bar_mat='molasse')


def expand(path, lod):
    """A line [(u, z)] with stretches of steps, (u, z, number of steps): seen from near each step, else a slope."""
    out = [path[0][:2]]
    for p, q in zip(path, path[1:]):
        (u0, z0), (u1, z1) = p[:2], q[:2]
        if len(q) > 2 and not lod:
            for i in range(q[2]):
                z = z0 + (z1 - z0) * (i + 0.5) / q[2]
                out += [(u0 + (u1 - u0) * i / q[2], z), (u0 + (u1 - u0) * (i + 1) / q[2], z)]
        else:
            out.append((u1, z1))
    return [p for i, p in enumerate(out) if not i or math.dist(p, out[i - 1]) > 1e-4]


def rampart(b, a, c, z0, path, thick, ops=(), back=None, lids=0.0, mat=STONE):
    """A wall whose top follows a line along it, with its thickness and an inner face down to `back`. lids: flat stones on the level parts, standing out so far."""
    P, l = b.on_wall(a, c)
    t = expand(path, b.lod)
    m = min(z for _, z in t)
    b.wall(
        a,
        c,
        z0,
        m,
        mat,
        ops,
        gable=[q for q in t[::-1] if not (q[1] <= m + 1e-6 and (q[0] < 1e-6 or q[0] > l - 1e-6))] or None,
    )
    back = z0 if back is None else back
    b.face([P(l, back, -thick), P(0, back, -thick), *[P(u, z, -thick) for u, z in t]], mat)
    for (u, z), (v, w) in zip(t, t[1:]):
        flat = abs(z - w) < 1e-6 and lids and not b.lod
        if not flat:
            b.face([P(u, z, 0), P(v, w, 0), P(v, w, -thick), P(u, z, -thick)], mat)
            continue
        i = t.index((u, z))
        up = lambda k, j: 0 <= k < len(t) and t[k][1] > t[j][1] + 1e-6
        s0, s1 = u - (0 if up(i - 1, i) else lids), v + (0 if up(i + 2, i + 1) else lids)
        b._block(P, s0, s1, z - 0.02, z + 0.07, lids, SLATE, back=-thick - lids)
        b.face(
            [
                P(s1, z - 0.02, lids),
                P(s0, z - 0.02, lids),
                P(s0, z - 0.02, -thick - lids),
                P(s1, z - 0.02, -thick - lids),
            ],
            SLATE,
        )
        b.face(
            [
                P(s1, z - 0.02, -thick - lids),
                P(s0, z - 0.02, -thick - lids),
                P(s0, z + 0.07, -thick - lids),
                P(s1, z + 0.07, -thick - lids),
            ],
            SLATE,
        )
    for (u, z), s in ((t[0], 1), (t[-1], -1)):
        b.face([P(u, back, -thick), P(u, back, 0), P(u, z, 0), P(u, z, -thick)][::s], mat)


def slab(b, x0, x1, p, mat=STONE):
    """A plate between x0 and x1 with the outline p, [(y, z)] clockwise seen from the east; the last edge stays open."""
    p = p[::-1]
    b.face([(x1, y, z) for y, z in p], mat)
    b.face([(x0, y, z) for y, z in p[::-1]], mat)
    n = len(p)
    for i in range(n - 1):
        (y, z), (v, w) = p[i], p[i + 1]
        b.face([(x0, y, z), (x0, v, w), (x1, v, w), (x1, y, z)], mat)


def course(b, path, z, out=0.14, h=0.24, closed=False, mat=STONE):
    if b.lod == 0:
        b.sweep(path, [(-0.05, z - 0.03), (out, z + 0.02), (out, z + h * 0.45), (-0.05, z + h)], mat, closed)


def hood(b, P, u, z, r, w, out, n=8):
    """A raised half ring round an arch springing at z."""
    if b.lod:
        return
    A = [math.pi * i / n for i in range(n + 1)]
    R = [
        [P(u + k * math.cos(t), z + k * math.sin(t), d) for t in A]
        for k, d in ((r, 0.0), (r, out), (r + w, out), (r + w, 0.0))
    ]
    for p, q in zip(R, R[1:]):
        for i in range(n):
            b.face([p[i], q[i], q[i + 1], p[i + 1]], STONE)
    for i, s in ((0, 1), (n, -1)):
        b.face([R[k][i] for k in range(4)][::-s], STONE)


# --- nave

ridge = lambda x: 636.2 + 0.0225 * (x + 10)


def nave(b):
    with b.part('nave'):
        x0, x1 = -11.3, 18.05
        for s in (-1, 1):
            a, c = ((x0, -4.45), (x1, -4.45)) if s < 0 else ((x1, 4.45), (x0, 4.45))
            u = lambda x: x - x0 if s < 0 else x1 - x
            b.wall(
                a,
                c,
                626.0,
                633.6,
                STONE,
                [order(u(x), 628.6, 0.85, 2.85) for x in ((-7.6, -0.8, 6.1, 14.0) if s < 0 else (-7.5, -0.8, 5.9))],
                gable=[(0, 634.2)] if s < 0 else [(x1 - x0, 634.2)],
            )
        e = lambda x, y, d: (x, y, ridge(x) + d)
        sheet(
            b,
            [
                f
                for s in (-1, 1)
                for f in (
                    [e(x0, s * 5.1, -2.78), e(x1, s * 5.1, -2.78), e(x1, s * 4.2, -2.2), e(x0, s * 4.2, -2.2)][::-s],
                    [e(x0, s * 4.2, -2.2), e(x1, s * 4.2, -2.2), e(x1, 0, 0), e(x0, 0, 0)][::-s],
                )
            ],
            0.22,
            SLATE,
        )
    with b.part('west gable'):
        a, c = (-12.05, 8.2), (-12.05, -8.7)
        k = lambda y: 8.2 - y
        T = [
            (0, 630.35),
            (k(4.6), 632.5, 9),
            (k(4.6), 634.45),
            (k(0.5), 637.0, 9),
            (k(0.5), 637.3),
            (k(-0.5), 637.3),
            (k(-0.5), 637.0),
            (k(-4.6), 634.45, 9),
            (k(-4.6), 632.5),
            (k(-8.7), 630.2, 9),
        ]
        q = O(
            k(0.2),
            628.12,
            3.5,
            3.5,
            'round',
            depth=0.55,
            lights=[
                O(
                    k(0.2) + 0.95 * math.cos(math.pi * i / 4 + math.pi / 8),
                    629.87 + 0.95 * math.sin(math.pi * i / 4 + math.pi / 8) - 0.3,
                    0.6,
                    0.6,
                    'round',
                )
                for i in range(8)
            ]
            + [O(k(0.2), 629.22, 1.3, 1.3, 'round')],
            plate=0.35,
        )
        q = few(q, 20)
        q.lights = [few(p, 8) for p in q.lights[:-1]] + [few(q.lights[-1], 14)]
        rampart(
            b,
            a,
            c,
            625.8,
            T,
            0.95,
            [q, hole(k(4.85), 628.6, 0.65, 1.2), hole(k(-4.5), 628.5, 0.45, 1.1, shape='arch')],
            back=626.0,
            lids=0.08,
        )


def aisles(b):
    with b.part('south aisle'):
        a, c = (-11.35, -8.65), (17.45, -8.65)
        u = lambda x: x - a[0]
        b.wall(a, c, Z0, 626.6, STONE, [order(u(x), 621.0, 1.0, 3.35, 1.65, 3.85) for x in (-8.0, -1.0, 6.3, 14.0)])
        P, _ = b.on_wall(a, c)
        for x in (-10.95, -4.35, 2.65, 10.2):
            b._block(P, u(x) - 0.45, u(x) + 0.45, 616.5, 626.4, 0.12, STONE)
        sheet(
            b,
            [
                [(-11.2, -9.25, 626.2), (17.45, -9.25, 626.6), (17.45, -8.55, 627.0), (-11.2, -8.55, 626.8)],
                [(-11.2, -8.55, 626.8), (17.45, -8.55, 627.0), (17.45, -4.4, 628.4), (-11.2, -4.4, 628.4)],
            ],
            0.18,
            SLATE,
        )
    with b.part('south buttresses'):
        for x0, x1 in RIBS:
            slab(b, x0, x1, [(-4.4, 626.4), (-8.65, 626.0), (-8.65, 629.0), (-8.2, 629.05), (-4.4, 632.0)])
    with b.part('north aisle'):
        a, c = (15.95, 8.5), (-11.6, 8.25)
        u = lambda x: a[0] - x
        g = lambda x, w: [(u(x + w / 2), 628.25), (u(x + w / 2), 627.4), (u(x - w / 2), 627.4), (u(x - w / 2), 628.25)]
        T = [
            (0, 626.25),
            (u(10.6), 626.25),
            (u(10.6), 628.95),
            (u(9.75), 628.95),
            (u(9.75), 628.25),
            *g(8.2, 1.2),
            *g(4.7, 1.2),
            (u(3.1), 628.25),
            (u(3.1), 628.95),
            (u(2.35), 628.95),
            (u(2.35), 628.25),
            *g(0.95, 1.3),
            *g(-2.7, 1.3),
            (u(-3.85), 628.25),
            (u(-3.85), 628.95),
            (u(-4.65), 628.95),
            (u(-4.65), 628.25),
            *g(-6.1, 0.9),
            *g(-9.2, 1.1),
            (u(-11.6), 628.25),
        ]
        if b.lod:
            T = [(0, 626.25), (u(10.4), 626.25), (u(10.4), 628.1), (u(-11.6), 628.1)]
        door = few(
            O(
                u(-0.8),
                616.3,
                3.3,
                4.75,
                'arch',
                depth=1.0,
                lights=[few(O(u(-0.8), 616.3, 2.0, 2.95), 2)],
                plate=0.75,
                glass='door',
            ),
            12,
        )
        rampart(
            b,
            a,
            c,
            Z0,
            T,
            0.6,
            [
                order(u(6.1), 621.0, 0.95, 3.6, 1.6, 4.0, 'pointed'),
                few(
                    O(
                        u(-0.6),
                        622.3,
                        2.3,
                        2.3,
                        'round',
                        0.7,
                        lights=[few(O(u(-0.6), 622.7, 1.5, 1.5, 'round'), 14)],
                        plate=0.3,
                    ),
                    14,
                ),
                door,
                hole(u(-8.0), 623.2, 0.18, 1.2),
            ],
            back=626.0,
            lids=0.06,
        )
        P, l = b.on_wall(a, c)
        course(b, [a, c], 626.1, 0.2, 0.3)
        for x in (10.15, 2.75, -4.25):
            b._block(P, u(x) - 0.4, u(x) + 0.4, Z0 if x != 2.75 else 621.8, 626.1, 0.14, STONE)
        hood(b, P, u(-0.8), 619.4, 1.65, 0.22, 0.12, 12)
        if b.lod == 0:
            for i in range(26):
                s = u(9.6) + (l - u(9.6) - 0.4) * i / 25
                b._block(P, s, s + 0.3, 625.85, 626.1, 0.16, STONE)
            for i in range(5):
                r = 2.05 + 0.36 * i
                b.prism(
                    [(-0.8 + r * math.cos(math.pi * j / 8), 8.36 + r * math.sin(math.pi * j / 8)) for j in range(9)],
                    613.6,
                    616.28 - 0.32 * i,
                    STONE,
                )
        sheet(
            b,
            [
                [(9.8, 4.4, 628.4), (18.0, 4.4, 628.4), (18.0, 7.9, 627.0), (9.8, 7.9, 626.75)],
                [(9.8, 7.9, 626.75), (18.0, 7.9, 627.0), (18.0, 9.0, 626.05), (9.8, 9.0, 625.95)],
            ],
            0.18,
            SLATE,
        )
        b.face([(-11.6, 7.95, 626.7), (-11.6, 4.4, 628.4), (9.8, 4.4, 628.4), (9.8, 7.95, 626.7)][::-1], SLATE)
    with b.part('north buttresses'):
        for x0, x1 in RIBS:
            t = (
                [(4.4, 632.1)]
                + [
                    q
                    for i in range(9)
                    for q in ((4.4 + 0.42 * i, 632.0 - 0.33 * i), (4.4 + 0.42 * (i + 1), 632.0 - 0.33 * i))
                ]
                if b.lod == 0
                else [(4.4, 632.05), (8.2, 629.0)]
            )
            slab(
                b,
                x0,
                x1,
                [*t, (8.2, 628.95), (8.2, 626.2), (4.4, 626.2)][::1] if False else [(4.4, 626.2), *t, (8.2, 626.2)],
            )


# --- west


def west(b):
    with b.part('west block'):
        W, E = -19.0, -11.3
        rampart(b, (W, 8.15), (W, -8.7), Z0, [(0, 627.05), (16.85, 627.05)], 1.1, back=626.0)
        a, c = (W, -8.7), (E, -8.7)
        u = lambda x: x - W
        rampart(
            b,
            a,
            c,
            Z0,
            [(0, 627.9), (u(-16.85), 627.9), (u(-11.9), 630.15, 11), (u(E), 630.15)],
            0.85,
            [
                hole(3.8, 626.5, 0.3, 0.9),
                hole(2.35, 624.2, 0.55, 0.9),
                hole(5.85, 624.2, 0.42, 1.0),
                cross(5.35, 621.0, 1.35, 1.95),
                hole(5.1, 617.9, 0.3, 0.9),
                hole(6.7, 623.0, 0.22, 0.5),
            ],
            back=626.0,
            lids=0.06,
        )
        P, _ = b.on_wall(a, c)
        b.prism(
            [(W, -8.7), (-16.85, -8.7), (-16.85, -7.85), (-18.0, -7.85), (-18.0, -6.2), (W, -6.2)], 627.0, 629.05, STONE
        )
        if b.lod < 2:
            b._block(P, 2.5, 3.5, 620.3, 622.0, 0.7, STONE)
            b.face([P(2.42, 621.98, 0.8), P(3.58, 621.98, 0.8), P(3.58, 622.3, 0), P(2.42, 622.3, 0)], SLATE)
            b.face([P(3.5, 620.3, 0.7), P(2.5, 620.3, 0.7), P(2.7, 619.8, 0), P(3.3, 619.8, 0)], STONE)
        if b.lod == 0:
            for s, t in ((2.42, 1), (3.58, -1)):
                b.face([P(s, 621.98, 0.8), P(s, 622.3, 0), P(s, 621.98, 0)][::t], SLATE)
            for s, r, t in ((2.5, 2.7, 1), (3.5, 3.3, -1)):
                b.face([P(s, 620.3, 0), P(r, 619.8, 0), P(s, 620.3, 0.7)][::t], STONE)
        a, c = (E, 8.25), (W, 8.15)
        u = lambda x: E - x
        rampart(
            b,
            a,
            c,
            Z0,
            [(0, 630.3), (u(-11.9), 630.3), (u(-18.9), 627.35, 14), (7.7, 627.35)],
            0.75,
            [cross(u(-15.1), 621.0, 1.35, 1.95), hole(u(-17.5), 621.9, 0.3, 0.6)],
            back=626.0,
            lids=0.06,
        )
        b.face([(-17.95, -7.9, 626.15), (-12.0, -7.9, 627.95), (-12.0, 7.45, 627.95), (-17.95, 7.45, 626.15)], LEAD)


def houses(b):
    with b.part('west house'):
        A, B, C, D = (-33.85, 2.4), (-33.85, -5.65), (-23.85, -6.95), (-23.85, 2.4)
        W, E = (-34.2, -1.75, 624.4), (-23.4, -2.2, 624.35)
        b.wall(
            A,
            B,
            Z0,
            620.95,
            STONE,
            [
                hole(2.65, 619.4, 0.5, 1.0, glass=GLASS),
                hole(6.15, 619.4, 0.5, 1.0, glass=GLASS),
                hole(2.65, 616.75, 0.5, 0.95, glass=GLASS),
                hole(6.15, 616.75, 0.5, 0.95, glass=GLASS),
                hole(3.75, 622.0, 0.24, 0.6),
                hole(5.1, 622.0, 0.24, 0.6),
            ],
            gable=[(8.05, 621.2), (4.17, 624.3)],
        )
        b.wall(
            B,
            C,
            Z0,
            621.15,
            STONE,
            [
                hole(3.75, 619.4, 0.55, 1.0, glass=GLASS),
                hole(7.45, 619.3, 0.55, 1.0, glass=GLASS),
                hole(3.8, 616.7, 0.9, 1.2, glass=GLASS),
                hole(7.5, 617.05, 0.6, 1.25, glass=GLASS),
            ],
        )
        b.wall(C, D, Z0, 620.95, STONE, gable=[(4.73, 624.25), (0, 621.15)])
        b.wall(
            D,
            A,
            Z0,
            620.95,
            STONE,
            [
                hole(7.6, 619.2, 0.55, 1.1, glass=GLASS),
                hole(4.2, 619.2, 0.55, 1.1, glass=GLASS),
                hole(7.6, 616.6, 0.55, 1.1, glass=GLASS),
            ],
        )
        sheet(
            b,
            [
                [(-34.4, -6.35, 620.72), (-23.4, -7.6, 620.72), E, W],
                [W, E, (-23.5, 2.95, 620.62), (-34.2, 2.95, 620.62)],
            ],
            0.18,
            SLATE,
        )
        b.chimney(-27.4, -4.9, 621.5, 624.0, 0.45, 0.45, STONE)
        if b.lod == 0:
            P, _ = b.on_wall(B, C)
            b._block(P, 8.1, 11.2, 616.0, 616.15, 1.1, WOOD)
            b.face([P(11.2, 616.0, 1.1), P(8.1, 616.0, 1.1), P(8.1, 616.0, 0), P(11.2, 616.0, 0)], WOOD)
            b.rail(
                [
                    P(8.15, 616.15, 0.03)[:2],
                    P(8.15, 616.15, 1.05)[:2],
                    P(11.15, 616.15, 1.05)[:2],
                    P(11.15, 616.15, 0.03)[:2],
                ],
                616.15,
                0.95,
                WOOD,
                step=1.0,
                r=0.035,
            )
    with b.part('link'):
        b.wall(
            (-24.0, -6.95),
            (-18.9, -8.35),
            Z0,
            618.15,
            STONE,
            [
                hole(1.0, 616.2, 0.8, 1.5, glass='door'),
                hole(2.6, 616.6, 0.6, 0.95, glass=GLASS),
                hole(4.3, 616.6, 0.6, 0.95, glass=GLASS),
            ],
            gable=[(0, 618.7)],
        )
        b.wall(
            (-24.15, 8.05),
            (-24.15, 2.3),
            Z0,
            615.6,
            STONE,
            [hole(2.2, 612.3, 0.6, 1.0, glass=GLASS)],
            gable=[(5.75, 619.35)],
        )
        b.wall(
            (-18.9, 8.05),
            (-24.15, 8.05),
            Z0,
            615.6,
            STONE,
            [hole(1.5, 613.0, 0.6, 1.0, glass=GLASS), hole(3.7, 613.0, 0.6, 1.0, glass=GLASS)],
        )
        sheet(
            b,
            [
                [(-24.4, -7.95, 618.35), (-18.95, -9.25, 617.8), (-18.95, -0.8, 621.55), (-24.4, -0.8, 621.55)],
                [(-24.4, -0.8, 621.55), (-18.95, -0.8, 621.55), (-18.95, 8.8, 615.1), (-24.4, 8.8, 615.1)],
            ],
            0.18,
            SLATE,
        )


# --- east


def transept(b):
    with b.part('south transept'):
        A, B = (17.38, -11.5), (26.85, -11.5)
        b.wall(
            A,
            B,
            Z0,
            630.2,
            STONE,
            [order(4.55, 622.55, 1.0, 3.2, 1.6, 3.7), few(O(3.1, 617.25, 1.15, 2.1, 'arch', 0.25, STONE), 6)],
        )
        rampart(b, (17.5, -4.5), A, Z0, [(0, 633.3), (7.0, 631.9)], 0.95, back=630.0)
        rampart(b, B, (26.75, -4.5), Z0, [(0, 631.9), (7.0, 633.3)], 0.9, back=630.0)
        P, _ = b.on_wall(A, B)
        b._block(P, 0, 0.75, Z0, 630.2, 0.1, STONE)
        b._block(P, 8.72, 9.47, Z0, 630.2, 0.1, STONE)
        for x0, x1 in ((17.38, 18.35), (25.92, 26.85)):
            b.face([(x0, -11.5, 630.2), (x1, -11.5, 630.2), (x1, -11.5, 631.9), (x0, -11.5, 631.9)], STONE)
        sheet(
            b,
            [
                [(18.35, -12.1, 629.6), (25.92, -12.1, 629.6), (25.92, -11.35, 630.3), (18.35, -11.35, 630.3)],
                [(18.35, -11.35, 630.3), (25.92, -11.35, 630.3), (25.92, -4.7, 632.5), (18.35, -4.7, 632.5)],
            ],
            0.18,
            SLATE,
        )


def choir(b):
    with b.part('apse'):
        W, H = 635.12, 634.2
        top = lambda l, gaps: (
            [(0, W), *[q for g in gaps for q in ((g - 0.32, W), (g - 0.32, H), (g + 0.32, H), (g + 0.32, W))], (l, W)]
            if not b.lod
            else [(0, W - 0.2), (l, W - 0.2)]
        )
        gaps = ((1.6,), (1.05, 2.65), (1.25, 3.05), (1.0, 2.6), (1.6,))
        slim = lambda u, z, h, w=0.5: order(u, z, w, h, w + 0.4, h + 0.3, depth=0.6, plate=0.3)
        for i, (a, c) in enumerate(zip(APSE, APSE[1:])):
            l = math.dist(a, c)
            m = {4: 1.95}.get(i, l / 2)
            ops = (
                [slim(m, 628.05, 2.75), slim(m, 625.45, 1.6, 0.42)]
                if i in (1, 2, 3)
                else [slim(m, 628.05, 2.75)]
                if i == 4
                else []
            )
            rampart(b, a, c, Z0 if i == 0 else 624.0, top(l, gaps[i]), 0.62, ops, back=634.0, lids=0.07)
        for z in (627.75, 632.6):
            course(b, APSE, z, 0.13, 0.2)
    with b.part('choir roof'):
        g = offset(APSE, -0.6, False)
        e = offset(APSE, -1.1, False)
        T = (28.9, 0.0, 637.2)
        G = (18.6, 0.0, 637.28)
        e[0], e[-1] = (18.6, -3.6), (27.0, 3.6)
        g[0], g[-1] = (18.6, -4.3), (27.0, 4.2)
        e = [(*p, 634.8) for p in e]
        h = [(*p, 634.1) for p in g]
        b.face([e[0], e[1], T, G], SLATE)
        for i in range(1, 4):
            b.face([e[i], e[i + 1], T], SLATE)
        b.face([e[4], e[5], (27.0, 0.0, 637.22), T], SLATE)
        b.face([(18.6, 4.15, 636.9), G, (27.0, 0.0, 637.22), (27.0, 4.15, 634.6)], SLATE)
        for i in range(5):
            b.face([h[i], h[i + 1], e[i + 1], e[i]], SLATE)
        b.wall((18.0, -4.75), (26.8, -4.75), 630.0, 634.1, STONE)
        b.flat([(18.0, -4.75), (26.8, -4.75), (26.8, -4.2), (18.0, -4.2)], 634.1, STONE)
    with b.part('chancel gable'):
        rampart(
            b,
            (18.0, 4.2),
            (18.0, -4.95),
            626.5,
            [(0, 637.45), (3.7, 637.45), (3.7, 637.72), (4.7, 637.72), (4.7, 637.5), (9.15, 635.6, 9)],
            0.68,
            back=632.0,
            lids=0.06,
        )
    with b.part('foot of the apse'):
        lo = offset(DRUM, 0.42, False)
        f = b.pick(DRUM, DRUM[::2])
        lo = b.pick(lo, lo[::2])
        up = b.pick(offset(DRUM, 0.12, False), f)
        w = [APSE[1]] * 3 + [
            (31.3, -3.5),
            (32.0, -2.9),
            APSE[2],
            APSE[2],
            (32.97, 0),
            (32.98, 1.1),
            APSE[3],
            APSE[3],
            (31.7, 3.42),
            APSE[4],
        ]
        w = b.pick(w, w[::2])
        for i in range(len(f) - 1):
            q = lambda p, z: (*p[i], z)
            r = lambda p, z: (*p[i + 1], z)
            for p in (
                [q(lo, Z0), r(lo, Z0), r(lo, 620.25), q(lo, 620.25)],
                [q(lo, 620.25), r(lo, 620.25), r(f, 620.75), q(f, 620.75)],
                [q(f, 620.75), r(f, 620.75), r(f, 624.6), q(f, 624.6)],
                [q(f, 624.6), r(f, 624.6), r(up, 624.62), q(up, 624.62)],
                [q(up, 624.62), r(up, 624.62), r(up, 624.8), q(up, 624.8)],
            ):
                b.face(p, STONE)
            p = [q(up, 624.8), r(up, 624.8), r(w, 625.15), q(w, 625.15)]
            b.face([k for j, k in enumerate(p) if math.dist(k, p[j - 1]) > 1e-6], SLATE)
    with b.part('eastern buttress'):
        with b.at(34.1, 0.45, turn=90):
            slab(
                b,
                -0.6,
                0.6,
                [(0.3, Z0), (-2.5, Z0), (-2.5, 619.8), (-1.5, 620.6), (-1.5, 622.9), (-0.9, 623.2), (0.3, 624.75)],
            )


def tower(b):
    q = TOWER
    low = offset(q, 0.07)
    with b.part('tower'):
        for i in range(4):
            a, c, A, C = q[i], q[(i + 1) % 4], low[i], low[(i + 1) % 4]
            l = math.dist(a, c)
            r = {0: (), 1: (2.05, 4.1, 6.2), 2: (2.0, 4.7, 7.4), 3: (1.65, 3.85, 6.05)}[i] or (2.0, 4.7, 7.4)
            twin = lambda u: few(
                O(
                    u,
                    633.15,
                    1.6,
                    3.3,
                    'arch',
                    0.6,
                    DARK,
                    lights=[few(O(u + d, 633.25, 0.55, 2.6, 'arch'), 4) for d in (-0.4, 0.4)],
                    plate=0.32,
                ),
                10,
            )
            T = {1: (2.35, 5.3), 2: (2.85, 6.55), 3: (2.35, 5.45)}.get(i, ())
            b.wall(
                a,
                c,
                633.0 if i else 634.0,
                641.6,
                STONE,
                [*[hole(u, 639.85, 1.15, 1.1, depth=0.45) for u in r], *[twin(u) for u in T]],
            )
            if i:
                b.wall(
                    A,
                    C,
                    Z0,
                    633.0,
                    STONE,
                    [order(4.95, 622.3, 1.1, 3.7, 1.6, 4.2), hole(7.95, 628.4, 0.6, 1.8, shape='arch')]
                    if i == 2
                    else [],
                )
                b.face([(*A, 633.0), (*C, 633.0), (*c, 633.02), (*a, 633.02)], STONE)
            P, _ = b.on_wall(a, c)
            for u in T:
                hood(b, P, u, 635.65, 0.86, 0.22, 0.08)
        course(b, [low[1], low[2], low[3], low[0]], 632.75, 0.13, 0.27)
        course(b, [low[2], low[3]], 621.1, 0.12, 0.25)
    with b.part('tower roof'):
        e = offset(q, 0.62)
        f = offset(q, 0.1)
        T = (22.55, 7.8, 645.8)
        n = 4
        sheet(
            b,
            [
                p
                for i in range(4)
                for j in [(i + 1) % 4]
                for p in (
                    [(*e[i], 641.15), (*e[j], 641.15), (*f[j], 641.75), (*f[i], 641.75)],
                    [(*f[i], 641.75), (*f[j], 641.75), T],
                )
            ],
            0.16,
            SLATE,
        )
        b.lathe(
            *T[:2],
            [(0.12, 645.5), (0.1, 646.15), (0.33, 646.5), (0.1, 646.85), (0.05, 647.1)],
            'black',
            b.pick(8, 6, 4),
        )
    with b.part('cross'):
        x, y = T[:2]
        b.box(x - 0.05, y - 0.05, 646.9, x + 0.05, y + 0.05, 649.9, 'black')
        b.box(x - 0.05, y - 0.85, 648.5, x + 0.05, y + 0.85, 648.62, 'black', bottom=True)


def annexes(b):
    with b.part('stair of the tower'):
        A, B, C, D = (17.95, 11.79), (15.9, 11.79), (15.9, 8.4), (17.95, 8.4)
        b.wall(A, B, Z0, 628.55, STONE, gable=[(0, 629.9)])
        b.wall(B, C, Z0, 628.55, STONE, [hole(1.8, 627.2, 0.25, 0.9)])
        b.wall(C, D, 625.8, 628.55, STONE, gable=[(2.05, 629.9)])
        sheet(
            b, [[(15.6, 11.95, 628.5), (15.6, 8.25, 628.5), (17.95, 8.25, 630.05), (17.95, 11.95, 630.05)]], 0.16, SLATE
        )
    with b.part('northern vestry'):
        z = lambda y: 626.55 - 0.575 * (y - 4.7) - 0.09
        A, B, C = (32.05, 4.6), (31.35, 9.05), (27.2, 9.05)
        l = math.dist(A, B)
        b.wall(A, B, Z0, z(9.05), STONE, [hole(2.5, 623.35, 0.6, 0.6)], gable=[(0, z(4.6))])
        b.wall(B, C, Z0, z(9.05), STONE, [hole(1.9, 620.7, 0.45, 1.7)])
        sheet(
            b,
            [
                [(27.2, 4.65, 626.55), (27.2, 9.0, 624.1), (31.7, 9.0, 624.1), (32.35, 4.65, 626.55)],
                [(27.2, 9.0, 624.1), (27.2, 9.75, 623.55), (31.6, 9.75, 623.55), (31.7, 9.0, 624.1)],
            ],
            0.16,
            SLATE,
        )
    with b.part('southern vestry'):
        A, B, C = (26.8, -8.6), (29.35, -8.6), (29.5, -5.0)
        b.wall(A, B, Z0, 624.15, STONE)
        b.wall(B, C, Z0, 624.15, STONE, gable=[(3.6, 625.7)])
        sheet(
            b,
            [
                [(26.8, -9.6, 623.4), (29.75, -9.6, 623.4), (29.75, -9.0, 624.08), (26.8, -9.0, 624.08)],
                [(26.8, -9.0, 624.08), (29.75, -9.0, 624.08), (29.75, -4.6, 626.0), (26.8, -4.6, 626.0)],
            ],
            0.16,
            SLATE,
        )


def far(b):
    pass
