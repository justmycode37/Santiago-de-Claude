"""Jesuitenkirche St. Franz Xaver, Luzern (1666 to 1673, the towers' upper storeys and onion domes 1893): the first large baroque church of Switzerland.

Measured: swissSURFACE3D 2020 (roofs, walls, cornices, the domes, the buttresses' curves), SWISSIMAGE 2024 (the small roof windows). The river front and the
eastern side were read off two photos whose cameras were solved from the scanned cornices (`river` and `quay` in views/jesuitenkirche.json):
Maksym Kozlenko, "2017-05-04 Jesuitenkirche Luzern" (CC BY-SA 4.0), Andrew Bossi, "6417 - Luzern - Jesuitenkirche" (CC BY-SA 2.5).
Only looked at: trolvag, "Jesuitenkirche - panoramio (10)" (CC BY-SA 3.0), Hansueli Krapf, "2012-08-24 10-15-16 Switzerland Kanton Luzern Luzern"
(CC BY-SA 3.0); all on Wikimedia Commons.
Not seen on any photo: the western side (taken as the mirror image of the eastern one; the scan shows the same buttresses there) and the choir from the south.
Left out: scrollwork and coats of arms as mere shapes.
Frame: turned 13.5°, x to the east, y along the nave to the river front. Square 434.7, ridge 465.9, globes 482.3."""

import math
from plate import plate, star
from shapely.geometry import Polygon
from kit.build import Opening, rect

O = Opening
WALL, STONE, TILE = 'plaster', 'bern', 'tile-brown'
G = 434.2  # below the ground everywhere
CX, CY = 10.36, 19.2  # the middle of the towers (and of −CX)
NAVE = [(0, 465.95), (5.5, 459.25), (6.4, 458.2), (7.4, 457.35), (10.02, 455.2)]  # the roof across
APSE = -25.2  # the middle of the round choir
PIERS = [-23.9, -15.75, -7.7, 0.4, 8.55]  # buttresses and the strips under them
BAYS = [-19.9, -11.8, -3.7, 4.4, 12.4]
LOW, TOP = 447.95, 458.9  # the two great cornices of the front


class Oval(Opening):
    """A window with half circles at both ends, taller than wide."""

    def outline(s, grow=0.0, n=None, drop=None):
        r, z0, z1 = s.w / 2 + grow, s.z + s.w / 2, s.z + s.h - s.w / 2
        n = n or 9
        return [
            (s.u + r * math.cos(math.pi * (1 + i / n)), z0 + r * math.sin(math.pi * (1 + i / n))) for i in range(n + 1)
        ] + [(s.u + r * math.cos(math.pi * i / n), z1 + r * math.sin(math.pi * i / n)) for i in range(n + 1)]


def oval(u, z, w, h, **k):
    return Oval(u, z, w, h, 'round', **k)


def build(b):
    front(b)
    gable(b)
    nave(b)
    link(b)
    for m in (False, True):
        with b.at(mirror=m):
            tower(b)
            aisle(b)
    turret(b)


# --- the river front


def half(b):
    """The eastern half of the front's line, from the back of the tower to the middle: [(x, y)], breaking forward at every pilaster."""
    if b.lod == 2:
        return [(13.9, 15.46), (13.9, 22.7), (8.3, 22.7), (8.3, 23.6)]
    return [
        (14.0, 15.46),
        (14.0, 16.9),
        (13.75, 16.9),
        (13.75, 21.0),
        (14.0, 21.0),
        (14.0, 22.85),
        (12.4, 22.85),
        (12.4, 22.55),
        (9.2, 22.55),
        (9.2, 22.85),
        (8.3, 22.85),
        (8.3, 23.85),
        (6.75, 23.85),
        (6.75, 23.5),
        (3.75, 23.5),
        (3.75, 23.85),
        (2.45, 23.85),
        (2.45, 23.5),
    ]


def front(b):
    e = half(b)
    line = e + [(-x, y) for x, y in e[::-1]]
    fr = dict(frame=(0.3, 0.1), frame_mat=STONE, depth=0.35)
    near = b.lod == 0

    def windows(a, c):
        """What the wall from a to c holds, by where it stands."""
        (x0, y0), (x1, y1) = a, c
        m = abs(x0 + x1) / 2
        if b.lod == 2:
            if x0 == -x1 and abs(x0) > 8:
                return [O(8.3, 449.3, 9, 4), O(8.3, 435, 6, 8)]
            return []
        if abs(x0 - x1) < 0.01 and abs(y1 - y0) > 4:
            u = 18.95 - y0 if y1 > y0 else y0 - 18.95
            return [O(u, 449.55, 1.3, 4.15, 'arch', sill=(0.35, 0.2, 0.2), **fr), O(u, 440.6, 1.5, 2.5, 'arch', **fr)]
        if y0 != y1:
            return []
        u = (x0 - x1) / 2
        if y0 == 22.55 and abs(x0 - x1) > 3:
            u = abs(x0) - CX if x0 > 0 else -x0 * 0 + x0 + CX
            u = abs(x0 - math.copysign(CX, x0))
            return bay(u, 1.45)
        if y0 == 23.5 and 2.9 < abs(x0 - x1) < 3.1:
            return bay(abs(x0 - math.copysign(5.15, x0)), 1.5)
        if y0 == 23.5 and abs(x0 - x1) > 4:
            return [
                O(u, 435.0, 2.35, 4.65, depth=0.6, glass='door', frame=(0.5, 0.2), frame_mat=STONE),
                O(u, 442.0, 1.45, 3.45, 'arch', depth=0.7, glass=WALL, frame=(0.4, 0.2), frame_mat=STONE),
                oval(u, 449.2, 2.2, 5.2, frame=(0.45, 0.12), frame_mat=STONE, depth=0.35),
            ]
        return []

    def bay(u, w):
        return [
            O(u, 435.0, w, 4.4, 'arch', depth=0.45, glass=STONE, frame=(0.3, 0.12), frame_mat=STONE),
            O(u, 443.15, w, 2.0, 'segment', sill=(0.55, 0.32, 0.3), **fr),
            O(u, 440.2, w, 2.3, depth=0.2, glass=WALL, frame=(0.25, 0.14), frame_mat=STONE),
            O(u, 449.4, 1.3, 4.2, 'arch', sill=(0.35, 0.2, 0.2), **fr),
        ]

    with b.part('front'):
        for a, c in zip(line, line[1:]):
            deep = (
                abs(a[0]) in (3.75, 2.45, 6.75)
                and a[1] == c[1] == 23.85
                or (a[1] == c[1] and a[1] == 22.85)
                or a[0] == c[0]
                and (abs(a[0]) == 14.0 or abs(a[1] - c[1]) < 1.1)
            )
            b.wall(a, c, G, TOP, STONE if deep and b.lod < 2 else WALL, [] if deep and b.lod < 2 else windows(a, c))
        if b.lod < 2:
            for s in (1, -1):  # the green doors under their shells, and behind the pilasters' faces nothing
                for x, y in ((CX, 22.55), (5.15, 23.5)):
                    P, _ = b.on_wall((s * x + 0.6, y), (s * x - 0.6, y))
                    b._block(P, 0, 1.2, 434.95, 438.05, -0.35 if near else 0.12, 'door', back=-0.45 if near else 0.0)
        b.flat(rect(-8.45, 22.4, 8.45, 23.5), TOP - 0.03, STONE)
        # architraves and the two cornices, breaking forward with the pilasters
        for z, h in ((LOW, 0.7), (TOP, 0.75)):
            b.cornice(line, z, 0.65, h, STONE, closed=False)
            if near:
                b.band(line, z - 1.75, z - 1.45, 0.1, STONE, closed=False)
        if near:
            for s in (1, -1):
                with b.at(mirror=s < 0):
                    caps(b)
            portal(b)


def caps(b):
    """Bases and Ionic capitals of the pilasters on the eastern half."""

    def one(a, c, z0, z1):
        P, l = b.on_wall(a, c)
        b._block(P, -0.14, l + 0.14, z0, z0 + 0.42, 0.14, STONE, back=-0.3)
        b._block(P, -0.07, l + 0.07, z0 + 0.42, z0 + 0.75, 0.07, STONE, back=-0.3)
        b._block(P, -0.12, l + 0.12, z1 - 0.2, z1, 0.14, STONE, back=-0.3)
        for s in (0.02, l - 0.02):  # the scrolls
            R = [
                P(s + 0.24 * math.cos(math.pi * k / 4), z1 - 0.44 + 0.24 * math.sin(math.pi * k / 4), 0.16)
                for k in range(8)
            ]
            Q = [
                P(s + 0.24 * math.cos(math.pi * k / 4), z1 - 0.44 + 0.24 * math.sin(math.pi * k / 4), -0.02)
                for k in range(8)
            ]
            b.face(R, STONE)
            [b.face([Q[k], Q[(k + 1) % 8], R[(k + 1) % 8], R[k]], STONE) for k in range(8)]
        b._block(P, 0.2, l - 0.2, z1 - 0.56, z1 - 0.26, 0.1, STONE)

    for a, c in (
        ((14.0, 15.65), (14.0, 16.9)),
        ((14.0, 21.0), (14.0, 22.85)),
        ((14.0, 22.85), (12.4, 22.85)),
        ((9.2, 22.85), (8.5, 22.85)),
        ((8.3, 23.85), (6.75, 23.85)),
        ((3.75, 23.85), (2.45, 23.85)),
    ):
        for z0, z1 in ((434.9, LOW - 1.75), (448.05, TOP - 1.75)):
            one(a, c, z0, z1)


def portal(b):
    """The main door's arched pediment, and St. Francis Xavier in the niche over it."""
    P, l = b.on_wall((2.3, 23.5), (-2.3, 23.5))
    m = l / 2
    b._block(P, m - 2.1, m + 2.1, 440.45, 441.0, 0.5, STONE)
    arch(b, 0, 1.9, 441.0, 0.95, 0.32, 23.5, 24.0, STONE)
    arch(b, 0, 1.7, 441.0, 0.75, 0, 23.5, 23.72, WALL)
    for s in (-1, 1):
        b._block(P, m + s * 1.75 - 0.22, m + s * 1.75 + 0.22, 439.7, 440.45, 0.38, STONE)
        b._block(P, m + s * 1.75 - 0.2, m + s * 1.75 + 0.2, 435.0, 439.7, 0.28, STONE)
        b.hull(
            [
                P(m + s * x, z, d)
                for x, z in ((1.12, 442.0), (1.8, 442.0), (1.75, 442.6), (1.35, 443.1), (1.12, 443.1))
                for d in (-0.05, 0.22)
            ],
            STONE,
        )
    b.hull(
        [
            P(m + x, z, d)
            for x, z in ((-0.7, 445.85), (0.7, 445.85), (0.45, 446.12), (-0.45, 446.12))
            for d in (-0.05, 0.3)
        ],
        STONE,
    )
    b._block(P, m - 0.45, m + 0.45, 442.0, 442.6, -0.05, STONE, back=-0.7)
    b.statue(0, 23.15, 442.6, 2.3, STONE, face=0)


def arch(b, x, w, z, rise, t, y0, y1, mat, top=None, n=16, back=False):
    """A segment of a circle standing on z, half as wide as w: a band t thick (0: a full field) from y0 out to y1 (towards the river)."""
    n = b.pick(n, max(4, n // 2), 4)
    R = (w * w + rise * rise) / (2 * rise)
    zc = z + rise - R
    a0 = math.asin(w / R) if zc <= z else math.pi - math.asin(w / R)
    pt = lambda r, a: (x + r * math.sin(a), zc + r * math.cos(a))
    out = [pt(R, a0 - 2 * a0 * i / n) for i in range(n + 1)]
    if t:
        r = R - t
        a1 = math.acos(min(1, (z - zc) / r))
        inn = [pt(r, -a1 + 2 * a1 * i / n) for i in range(n + 1)]
    else:
        inn = []
    ring = out + inn  # (seen from the river x runs to the left)
    b.face([(p, y1, q) for p, q in ring][::-1], mat)
    if back:
        b.face([(p, y0, q) for p, q in ring], mat)
    for (p, q), (p1, q1) in zip(out, out[1:]):
        b.face([(p, y0, q), (p1, y0, q1), (p1, y1, q1), (p, y1, q)][::-1], top or mat)
    for (p, q), (p1, q1) in zip(inn, inn[1:]):
        b.face([(p, y0, q), (p1, y0, q1), (p1, y1, q1), (p, y1, q)][::-1], mat)


def gable(b):
    """The great arched gable between the towers and the little storey with its scrolls and arms on top of it."""
    with b.part('gable'):
        arch(b, 0, 8.1, TOP, 3.4, 0, 22.6, 23.55, WALL, 'copper', back=True)
        if b.lod == 2:
            b.box(-2.7, 22.9, 461.5, 2.7, 23.8, 466.2, WALL)
            arch(b, 0, 2.9, 466.0, 1.2, 0, 22.9, 23.9, STONE, 'copper', back=True)
            return
        arch(b, 0, 8.1, TOP, 3.42, 0.9, 23.5, 24.25, STONE, 'copper')
        P, l = b.on_wall((8, 23.55), (-8, 23.55))
        near = b.lod == 0
        for s in (-1, 1):
            b._block(P, 8 + s * 3.05 - 0.55, 8 + s * 3.05 + 0.55, TOP, 461.2, 0.2, STONE)
        if near:
            n = 24
            c = lambda r, d: [
                P(8 + r * math.cos(math.tau * k / n), 460.15 + r * math.sin(math.tau * k / n), d) for k in range(n)
            ]
            o, i, o0, i0 = c(1.3, 0.22), c(0.92, 0.22), c(1.3, 0), c(0.92, 0)
            b.face(o, STONE, [i[::-1]])
            [b.face([o0[k], o0[(k + 1) % n], o[(k + 1) % n], o[k]], STONE) for k in range(n)]
            [b.face([i[k], i[(k + 1) % n], i0[(k + 1) % n], i0[k]], STONE) for k in range(n)]
        # the storey above: a white foot, two pilasters with the shield between them, an arched pediment
        b.box(-2.75, 22.85, 461.4, 2.75, 23.6, 463.35, WALL)
        b.box(-2.95, 22.8, 463.3, 2.95, 23.9, 463.62, STONE, bottom=True)
        b.box(-2.3, 22.9, 463.59, 2.3, 23.55, 465.5, WALL)
        Q, l = b.on_wall((2.3, 23.55), (-2.3, 23.55))
        for s in (0.4, l - 0.4):
            b._block(Q, s - 0.27, s + 0.27, 463.62, 465.45, 0.14, STONE)
        b.box(-2.55, 22.85, 465.45, 2.55, 23.8, 465.75, STONE, bottom=True)
        b.box(-3.1, 22.8, 465.75, 3.1, 24.0, 466.0, STONE, bottom=True)
        arch(b, 0, 3.0, 466.0, 1.25, 0.5, 23.3, 23.98, STONE, 'copper', 12)
        arch(b, 0, 2.95, 466.0, 1.2, 0, 22.85, 23.5, WALL, 'copper', 12, back=True)
        if near:
            b.hull(
                [
                    Q(2.3 + x, z, d)
                    for x, z in ((-0.75, 465.2), (0.75, 465.2), (0.65, 464.0), (0, 463.75), (-0.65, 464.0))
                    for d in (-0.05, 0.18)
                ],
                STONE,
            )
        S = [
            (2.24, 462.2),
            (4.4, 461.75),
            (4.85, 462.3),
            (4.95, 462.9),
            (4.7, 463.55),
            (4.15, 463.95),
            (3.45, 464.05),
            (3.05, 464.35),
            (2.85, 464.8),
            (2.9, 465.2),
            (2.6, 465.4),
            (2.24, 465.3),
        ]
        S = S if near else [S[i] for i in (0, 1, 3, 5, 6, 8, 11)]
        for s in (1, -1):
            r = [(s * x, z) for x, z in S][::s]
            b.face([(x, 23.7, z) for x, z in r][::-1], STONE)
            b.face([(x, 23.0, z) for x, z in r], STONE)
            for (x, z), (x1, z1) in zip(r, r[1:] + r[:1]):
                if (x, z) != (r[-1] if s > 0 else r[0]) or True:
                    b.face([(x, 23.0, z), (x, 23.7, z), (x1, 23.7, z1), (x1, 23.0, z1)][::1], STONE)
        b.box(-0.55, 23.0, 467.1, 0.55, 23.75, 467.95, STONE)
        b.box(-0.75, 22.85, 467.95, 0.75, 23.9, 468.15, STONE, bottom=True)
        b.box(-0.35, 23.15, 468.15, 0.35, 23.6, 468.5, STONE)
        if near:
            b.cross(0, 23.38, 468.5, 1.25, 0.8, 0.09)


# --- the towers


def cut(x, y, h, c):
    """A square of half-width h whose corners are cut off by c."""
    return [
        (x + h, y - h + c),
        (x + h, y + h - c),
        (x + h - c, y + h),
        (x - h + c, y + h),
        (x - h, y + h - c),
        (x - h, y - h + c),
        (x - h + c, y - h),
        (x + h - c, y - h),
    ]


def tower(b):
    x, y = CX, CY
    with b.part('towers'):
        b.wall((6.5, 15.46), (13.9 if b.lod == 2 else 14.0, 15.46), G, TOP, WALL)
        b.wall((6.5, 22.6), (6.5, 15.46), 455.0, TOP, WALL)
        b.flat(rect(6.5, 15.46, 13.9, 22.7), TOP, 'zinc')
        if b.lod < 2:
            b.cornice([(6.6, 15.46), (14.0, 15.46)], TOP, 0.55, 0.75, STONE, closed=False)
            b.balustrade(rect(6.55, 15.55, 13.85, 22.65), TOP + 0.02, 1.92, STONE, posts=3.6, w=0.42, gap=0.42)
        s, c, z1 = 3.0, 0.9, 470.3
        q = cut(x, y, s, c)
        for a, e in zip(q, q[1:] + q[:1]):
            l = math.dist(a, e)
            b.wall(
                a,
                e,
                TOP,
                z1,
                WALL,
                [
                    O(
                        l / 2,
                        462.15,
                        1.65,
                        5.1,
                        'arch',
                        depth=0.4,
                        glass='dark',
                        frame=(0.42, 0.08),
                        frame_mat=STONE,
                        sill=(0.42, 0.18, 0.2),
                    )
                ]
                if l > 3
                else [],
            )
        b.band(q, 468.8, 469.12, 0.13, STONE)
        b.lod == 2 or b.cornice(q, 471.12, 0.82, 0.95, STONE)
    with b.part('onions'):
        R = [
            (3.75, 471.1),
            (3.0, 471.3),
            (2.5, 471.75),
            (2.36, 472.1),
            (2.62, 472.45),
            (2.9, 473.0),
            (3.04, 473.7),
            (3.02, 474.4),
            (2.82, 475.1),
            (2.45, 475.8),
            (1.98, 476.45),
            (1.45, 477.15),
            (0.98, 477.85),
            (0.6, 478.6),
            (0.32, 479.35),
            (0.15, 480.1),
        ]
        R = b.pick(
            R,
            [R[i] for i in (0, 1, 3, 5, 6, 8, 10, 12, 13, 15)],
            [(3.0, 470.3), (3.75, 471.1), (2.4, 472.0), (3.05, 474.0), (1.0, 477.9), (0.25, 482.3)],
        )
        ring = lambda r: cut(x, y, r, r * 0.42)
        b.rings([[(*p, z) for p in ring(r)] for r, z in R], 'copper', crease=32)
        if b.lod == 2:
            return
        b.lathe(
            x,
            y,
            [(0.13, 480.0), (0.12, 480.45), (0.33, 480.6), (0.33, 480.75), (0.12, 480.9), (0.12, 481.4)]
            if b.lod == 0
            else [(0.14, 480.0), (0.14, 481.5)],
            'copper',
            10,
            40,
        )
        b.ball(x, y, 481.83, 0.5, 'gold', 14)
        if b.lod < 2:  # the sun with the letters IHS
            b.lathe(x, y, [(0.07, 482.25), (0.06, 483.65), (0.02, 483.75), (0.02, 485.0)], 'gold', b.pick(6, 3), 40)
            rays = star(b.pick(16, 8), 0.54, 0.62, 90)
            rays = [(u * 0.84 / 0.62, w * 0.84 / 0.62) if i % 2 == 0 else (u, w) for i, (u, w) in enumerate(rays)]
            plate(b, x, y, 485.35, 0, rays, 0.05, 'gold', [star(b.pick(12, 5), 0.43, 0.43)] if b.lod == 0 else [])
            if b.lod == 0:
                plate(b, x, y, 485.35, 0, [(-0.34, -0.3), (-0.27, -0.3), (-0.27, 0.26), (-0.34, 0.26)], 0.04, 'gold')
                plate(b, x, y, 485.35, 0, [(-0.45, -0.02), (0.45, -0.02), (0.45, 0.05), (-0.45, 0.05)], 0.04, 'gold')
                plate(b, x, y, 485.35, 0, [(-0.05, -0.45), (0.02, -0.45), (0.02, 0.45), (-0.05, 0.45)], 0.03, 'gold')
                plate(b, x, y, 485.35, 0, [(0.24, -0.34), (0.31, -0.34), (0.31, 0.32), (0.24, 0.32)], 0.04, 'gold')


# --- the nave, the choir and the aisles


def nave(b):
    with b.part('nave roof'):
        pr = NAVE if b.lod < 2 else [NAVE[0], NAVE[2], NAVE[-1]]
        ya = 15.6
        for s in (1, -1):
            v = [(s * x, y, z) for y in (APSE, ya) for x, z in pr]
            n = len(pr)
            f = []
            for i in range(n - 1):
                f += [(i, i + 1, n + i + 1), (i, n + i + 1, n + i)]
            b.add(v, f if s > 0 else [t[::-1] for t in f], TILE, crease=30)
            c = [p for p in pr if p[0] < 6.6]
            c = c if c[-1][0] > 6.3 else c + [(6.4, 458.2)]
            c = c + [(6.6, 458.03)]
            n = len(c)
            v = [(s * x, y, z) for y in (ya, 23.2) for x, z in c]
            f = []
            for i in range(n - 1):
                f += [(i, i + 1, n + i + 1), (i, n + i + 1, n + i)]
            b.add(v, f if s > 0 else [t[::-1] for t in f], TILE, crease=30)
            b.face(
                [
                    (s * x, y, z)
                    for x, y, z in (
                        (10.02, APSE, 455.02),
                        (10.02, ya, 455.02),
                        (10.02, ya, 455.2),
                        (10.02, APSE, 455.2),
                    )
                ][::s],
                TILE,
            )
            b.face([(s * x, y, 455.02) for x, y in ((8.5, APSE), (8.5, ya), (10.02, ya), (10.02, APSE))][::s], WALL)
        b.lathe(0, APSE, [(10.02, 455.02), (10.02, 455.2)] + pr[::-1][1:], TILE, 48, 40, start=180, turn=180)
        b.flat(half_disc(9.2, 10.02, b.pick(24, 12, 6)), 455.02, WALL, up=False)
        if b.lod == 0:
            for x, y in ((4.95, -1.9), (4.68, -17.6)):
                b.dormer(
                    x + 0.75,
                    y,
                    90,
                    458.95 if x > 4.8 else 459.2,
                    0.7,
                    0.55,
                    1.0,
                    wall='wood-dark',
                    roof=TILE,
                    kind='shed',
                    pitch=20,
                    over=0.12,
                )
    with b.part('choir'):
        R = 9.35
        b.lathe(0, APSE, [(R, G), (R, 455.05)], WALL, 48, 40, start=180, turn=180)
        if b.lod == 0:  # the small windows where the round begins
            P = b.on_bow(0, APSE, R, 180, 360)[0]
            for u in (math.radians(10) * R, math.radians(170) * R):
                o, i = O(u, 450.6, 1.0, 2.2, 'arch').outline(0.3), O(u, 450.6, 1.0, 2.2, 'arch').outline()
                b.face([P(s, z, 0.12) for s, z in o], WALL, [[P(s, z, 0.12) for s, z in i][::-1]])
                b.face([P(s, z, 0.05) for s, z in i], 'glass')
                for q, d0, d1 in ((o, -0.05, 0.12), (i[::-1], 0.05, 0.12)):
                    [
                        b.face(
                            [P(*q[k], d0), P(*q[(k + 1) % len(q)], d0), P(*q[(k + 1) % len(q)], d1), P(*q[k], d1)], WALL
                        )
                        for k in range(len(q))
                    ]
        if b.lod < 2:
            arc = [
                (R * math.cos(math.radians(a)), APSE + R * math.sin(math.radians(a)))
                for a in range(180, 361, b.pick(7, 15) if False else b.pick(6, 15))
            ]
            b.sweep(
                arc,
                [(-0.05, 454.35), (0.12, 454.35), (0.2, 454.7), (0.62, 455.03), (-0.05, 455.03)],
                WALL,
                closed=False,
            )
        for s in (1, -1):
            b.face(
                [(s * 9.35, APSE, G), (s * 8.4, APSE, G), (s * 8.4, APSE, 455.05), (s * 9.35, APSE, 455.05)][::s], WALL
            )


def half_disc(r0, r1, n):
    """Half a ring to the south of the choir's middle."""
    a = [math.pi * (1 + i / n) for i in range(n + 1)]
    return Polygon(
        [(r1 * math.cos(t), APSE + r1 * math.sin(t)) for t in a]
        + [(r0 * math.cos(t), APSE + r0 * math.sin(t)) for t in a[::-1]]
    )


def aisle(b):
    """The eastern side: chapels with round windows, above their roof the arched windows of the nave between curved buttresses."""
    x0, x1, y0, y1 = 8.55, 13.2, -24.45, 15.6
    near = b.lod == 0
    roof = lambda x: 450.4 - (x - x0) * 0.5508
    with b.part('nave walls'):
        P, l = b.on_wall((x0, APSE), (x0, y1))
        b.wall((x0, APSE), (x0, y0 + 0.1), G, 449.1, WALL)
        b.wall(
            (x0, APSE),
            (x0, y1),
            449.0,
            455.05,
            WALL,
            [O(y - APSE, 450.35, 2.9, 2.4, 'arch', depth=0.75, frame=(0.42, 0.08)) for y in BAYS],
        )
        if b.lod < 2:
            b.sweep(
                [(x0, APSE), (x0, y1)],
                [(-0.05, 454.82), (0.15, 454.82), (0.35, 455.0), (0.35, 455.03), (-0.05, 455.03)],
                WALL,
                closed=False,
            )
        if near:
            for y in BAYS:
                hood(b, P, y - APSE)
    with b.part('buttresses'):
        T = [
            (8.5, 454.85),
            (9.0, 454.85),
            (9.0, 454.35),
            (8.95, 453.75),
            (9.1, 453.1),
            (9.4, 452.5),
            (9.75, 452.08),
            (10.2, 451.72),
            (10.7, 451.35),
            (11.2, 451.0),
            (11.25, 450.58),
            (11.7, 450.42),
            (12.1, 450.12),
            (12.4, 449.72),
            (12.5, 449.3),
            (12.38, 448.85),
            (12.15, 448.55),
            (12.15, 448.4),
            (12.38, 448.36),
            (12.38, 448.05),
            (8.5, 450.1),
        ]
        T = b.pick(T, [T[i] for i in (0, 1, 4, 7, 9, 10, 12, 14, 17, 19, 20)], [T[i] for i in (0, 9, 19, 20)])
        for y in PIERS:
            w = 1.02
            p = T[::-1]  # seen from the south x runs to the right
            b.face([(x, y - w, z) for x, z in p], WALL)
            b.face([(x, y + w, z) for x, z in T], WALL)
            k = len(T)
            v = [(x, y + s * w, z) for s in (-1, 1) for x, z in T]
            f = []
            for i in range(k - 2):
                f += [(i, i + 1, k + i + 1), (i, k + i + 1, k + i)]
            b.add(v, f, WALL, crease=34)
    with b.part('aisles'):
        op = [oval(y - y0, 443.85, 1.65, 2.2, frame=(0.45, 0.1), depth=0.6) for y in BAYS] + [
            O(y - y0, 437.2, 1.7, 4.25, 'segment', frame=(0.42, 0.1), sill=(0.75, 0.25, 0.28), depth=0.35) for y in BAYS
        ]
        b.wall((x1, y0), (x1, y1), G, 447.12, WALL, op)
        b.wall((x0 - 0.2, y0), (x1, y0), G, 447.12, WALL)
        if b.lod < 2:
            P, l = b.on_wall((x1, y0), (x1, y1))
            for y in PIERS:
                b._block(P, max(0, y - 1.05 - y0), y + 1.05 - y0, 436.3, 446.4, 0.1, WALL)
            if near:
                for y in BAYS:
                    b._block(P, y - y0 - 1.2, y - y0 + 1.2, 441.95, 443.15, 0.1, WALL)
                    b._block(P, y - y0 - 1.35, y - y0 + 1.35, 443.15, 443.4, 0.24, WALL)
                b.band([(x0, y0), (x1, y0), (x1, y1)], G, 436.3, 0.14, WALL, closed=False)
            b.sweep(
                [(x0, y0), (x1, y0), (x1, y1)],
                [(-0.05, 446.4), (0.16, 446.4), (0.25, 446.8), (0.8, 447.11), (-0.05, 447.11)],
                WALL,
                closed=False,
            )
        ex, ey = 14.22, y0 - 0.65
        hx = 1.6  # the roof: a slope, hipped at the choir
        E0, E1, T0, T1 = (ex, ey, roof(ex)), (ex, y1, roof(ex)), (x0, ey + hx, roof(x0)), (x0, y1, roof(x0))
        b.face([E0, E1, T1, T0], TILE)
        b.face([(x0, ey, roof(ex)), E0, T0], TILE)
        zb = roof(ex) - 0.16
        b.face([(ex, ey, zb), (ex, y1, zb), E1, E0], TILE)
        b.face([(x0, ey, zb), (ex, ey, zb), E0, (x0, ey, roof(ex))], TILE)
        b.flat(
            Polygon([(x0, ey), (ex, ey), (ex, y1), (x1 - 0.1, y1), (x1 - 0.1, y0 + 0.1), (x0, y0 + 0.1)]),
            zb,
            WALL,
            up=False,
        )


def hood(b, P, u):
    """The flat arch over a window of the nave."""
    n = 10
    w, z, rise, t = 2.45, 454.0, 0.78, 0.26
    ring = []
    for r, k in ((0, 1), (t, -1)):
        ww, zz = w - (r and 0.55), rise - r
        R = (ww * ww + zz * zz) / (2 * zz)
        a = math.asin(ww / R)
        ring += [
            (u + R * math.sin(a * (1 - 2 * i / n)), z + zz - R + R * math.cos(a * (1 - 2 * i / n)))
            for i in range(n + 1)
        ][::k]
    b.face([P(s, q, 0.2) for s, q in ring], WALL)
    m = len(ring)
    for i in range(m):
        (s, q), (s1, q1) = ring[i], ring[(i + 1) % m]
        b.face([P(s, q, 0), P(s1, q1, 0), P(s1, q1, 0.2), P(s, q, 0.2)], WALL)
    for s in (-1, 1):
        b._block(P, u + s * 2.2 - 0.42, u + s * 2.2 + 0.42, 453.8, 454.02, 0.24, WALL)
        b._block(P, u + s * 2.15 - 0.12, u + s * 2.15 + 0.12, 449.6, 453.8, 0.08, WALL)


def turret(b):
    """The red ridge turret over the choir."""
    x, y, f = 0, -23.65, math.pi / 8
    with b.part('ridge turret'):
        if b.lod == 2:
            b.lathe(
                x,
                y,
                [(1.2, 463.0), (1.2, 470.1), (1.5, 470.6), (0.55, 472.0), (0.55, 473.0), (0.85, 473.5), (0, 475.4)],
                'red',
                24,
                20,
                phase=f,
            )
            return
        n = b.pick(8, 16)
        L = lambda pr, c=20: b.lathe(x, y, pr, 'red', n if b.lod == 0 else 16, c, phase=f)
        L([(1.28, 463.0), (1.28, 466.75)])
        L(
            [
                (1.28, 466.7),
                (1.45, 466.8),
                (1.45, 466.95),
                (1.15, 467.0),
                (1.15, 469.75),
                (1.3, 469.95),
                (1.55, 470.05),
                (1.55, 470.2),
            ]
        )
        L(
            [
                (1.55, 470.2),
                (1.4, 470.3),
                (1.42, 470.7),
                (1.25, 471.2),
                (0.95, 471.6),
                (0.62, 471.85),
                (0.55, 472.0),
                (0.55, 472.85),
                (0.8, 473.0),
                (0.95, 473.05),
                (0.95, 473.15),
                (0.84, 473.2),
                (0.86, 473.5),
                (0.68, 473.85),
                (0.35, 474.1),
                (0.1, 474.3),
                (0.06, 474.7),
            ],
            38,
        )
        b.ball(x, y, 474.75, 0.17, 'gold', 8)
        b.lathe(x, y, [(0.04, 474.9), (0.03, 475.4), (0, 475.5)], 'gold', 6)
        if b.lod == 0:
            r = 1.15 * math.cos(f)
            for k in range(8):
                a = math.pi / 4 * k
                c, s = math.cos(a), math.sin(a)
                for q, z, w, h in ((r + 0.02, 467.4, 0.44, 1.75), (0.55 * math.cos(f) + 0.02, 472.15, 0.2, 0.55)):
                    O_ = Opening(0, z, w, h, 'arch').outline(n=4)
                    b.face([(x + q * c - t * s, y + q * s + t * c, zz) for t, zz in O_], 'dark')


def link(b):
    """The piece of roof and wall that joins the former college's wing to the western tower (the wing itself stays as surveyed)."""
    r, e, zr, ze = 18.35, 14.75, 452.95, 450.5
    n = 21.95
    x = -13.7
    wn, ws = 20.75, 15.6
    with b.part('college wing'):
        N, S, W, R0 = (-18.9, n, ze), (-18.4, e, ze), (-23.4, r, zr), (x, r, zr)
        b.face([(x, n, ze), N, W, R0], TILE)
        b.face([S, (x, e, ze), R0, W], TILE)
        b.face([S, W, N], TILE)
        b.wall((-18.85, wn), (-18.15, ws), G, ze + 0.2, WALL)  # closed towards the wing
        d = 0.18
        b.face([(x, n, ze - d), (N[0], n, ze - d), N, (x, n, ze)], TILE)
        b.face([(S[0], e, ze - d), (x, e, ze - d), (x, e, ze), S], TILE)
        b.flat([(-18.6, ws), (-18.6, e), (x, e), (x, ws)], ze - d, WALL, up=False)
        b.flat([(x, wn), (x, n), (-18.9, n), (-18.9, wn)], ze - d, WALL, up=False)
        b.wall(
            (x, wn),
            (-18.85, wn),
            G,
            ze - d,
            WALL,
            [O(2.9, z, 1.05, 1.75, frame=(0.2, 0.06), depth=0.2) for z in (440.3, 443.6, 447.0)]
            + [O(2.3, 434.9, 2.5, 3.4, 'arch', depth=0.35, glass='door', frame=(0.3, 0.06))],
        )
        b.wall(
            (-18.15, ws),
            (x, ws),
            G,
            ze - d,
            WALL,
            [O(2.0, z, 1.05, 1.75, frame=(0.2, 0.06), depth=0.2) for z in (443.6, 447.0)],
        )
