"""Sphinx, Jungfraujoch (weather station of 1937 on its rock at 3571 m, dome of 1950, glass pavilion and terraces of 1996).

Measured: swissSURFACE3D (pavilion, its roof, transoms, terraces, stairs, rails, tower, domes, sheds on the roof); swissBUILDINGS3D 3.0 draws the pavilion up to a metre too
small and leaves the terraces out. Read off photos solved against the scan (views/jungfraujoch.json: south, north, west, southeast): windows, porch, bay on the north, bars
of the glass, piers and solar panels under the pavilion. Not seen: what stands under the terraces.
Own frame: x along the building to the east, y north, y = 0 the middle of the pavilion. Heights: terrace 3571.5, deck round the pavilion 3567.65, its eaves 3574.2,
its roof 3578.0, roof of the tower 3580.45, ring 3583.1, dome 3588.1. `Z` is taken off all heights below."""

import math
from shapely.geometry import Polygon
from kit.build import Opening as O, rect, ngon

IGNORE = [
    (
        [(19.7, -3.6), (36, 2.4), (36, 11.2), (19.7, 9.4)],
        3573.7,
        3576.3,
        'ropes strung from the masts to the posts of the rail, over the heads of the visitors',
    )
]
Z = 3500
STONE, CONC, GLASS, ALU, STEEL, FLOOR, ZINC = (
    'granite',
    'concrete',
    'glass-wall',
    'aluminium',
    'steel',
    'paving',
    'zinc',
)
PAV = [(-13.3, -5.7), (1.8, -5.7), (3.3, -2.25), (3.3, 5.7), (-13.3, 5.7), (-16.6, 0)]
S = lambda y: 0.58 * y + 77.59  # the slopes of the glass roof, as the scan has them
N = lambda y: -0.6 * y + 77.7


def build(b):
    with b.at(z=Z):
        foot(b)
        pavilion(b)
        block(b)
        tower(b)
        dome(b)
        roofs(b)
        terraces(b)


def pane(b, a, c, z0, z1):
    """A glazed front: glass all over, so one plain wall."""
    P, l = b.on_wall(a, c)
    b.face([P(0, z0), P(l, z0), P(l, z1), P(0, z1)], GLASS)


def foot(b):
    """Concrete down to the rock: closed to the west like a ship's bow, piers on the south, solar panels on the south-west face."""
    with b.part('foot'):
        p = [(-13.0, -4.8), (2.1, -4.8), (2.9, -2.9), (2.9, 5.2), (-13.0, 5.2), (-16.1, 0)]
        b.prism(p, 52, 67.4, CONC, top=False)
        b.box(-2.9, -5.7, 52, 1.8, -4.8, 67.4, CONC, top=False)
        b.box(-2.1, 5.2, 52, 3.3, 5.7, 67.4, CONC, top=False)
        for x0, x1 in ((-13.0, -9.8), (-5.8, -4.1), (-2.6, -0.9)):
            b.lod == 2 or b.box(x0, -5.4, 52, x1, -4.7, 67.4, CONC, top=False)
        if b.lod < 2:
            a, c = p[-1], p[0]
            P, l = b.on_wall(a, c)
            b._block(P, 0, 0.5, 52, 67.4, 0.25, CONC)
            b._block(P, l - 0.7, l, 52, 67.4, 0.25, CONC)
            b._block(P, 0.62, l - 0.8, 57.5, 66.3, 0.12, 'black')
        else:
            P, l = b.on_wall(p[-1], p[0])
            b.face([P(0.6, 57.5, 0.1), P(l - 0.8, 57.5, 0.1), P(l - 0.8, 66.3, 0.1), P(0.6, 66.3, 0.1)], 'black')


def pavilion(b):
    with b.part('pavilion'):
        z0, z1 = 67.6, 74.2
        low = 70.75
        sw, se, ge, ne, nw, tip = PAV
        b.flat(PAV, 67.4, CONC, up=False)
        # the long sides: glass down to the deck in the west, concrete under the glass towards the tower
        for a, c, x in ((sw, se, -2.9), (ne, nw, -2.1)):
            m = (x, a[1])
            west, east = ((a, m), (m, c)) if a[1] < 0 else ((m, c), (a, m))
            pane(b, *west, z0, z1)
            pane(b, *east, 71.5, z1)
            P, l = b.on_wall(*east)
            b.wall(*east, 67.4, low, CONC)
            b._block(P, 0, l, low, 71.55, 0.08, ALU) if b.lod < 2 else b.face(
                [P(0, low), P(l, low), P(l, 71.5), P(0, 71.5)], ALU
            )
        pane(b, nw, tip, z0, z1)
        pane(b, tip, sw, z0, z1)
        # the slanted end beside the tower
        P, l = b.on_wall(se, ge)
        b.face([P(0, low), P(l, low), P(l, S(ge[1]) - 0.02), P(0, S(se[1]) - 0.02)], GLASS)
        b.wall(se, ge, 67.4, low, CONC)
        b.face([(3.3, 5.4, 74), (3.3, 5.84, 74), (3.3, 5.84, 74.2), (3.3, 5.4, N(5.4))], ALU)
        # the roof: panes below, sheets above
        e = 5.84
        m = -3.9
        zm = S(m)
        mn = (77.7 - zm) / 0.6
        x = lambda y, z: (z - 83.24 + 0.31 * abs(y)) / 0.54 if abs(y) > 0 else (z - 83.24) / 0.54
        X = lambda y: x(y, S(y) if y < 0 else N(y))
        gx = lambda y: 1.8 + (y + 5.7) * 1.5 / 3.45
        t = -2.5
        tn = 2.55
        zt = 76.15
        b.face([(X(-e), -e, S(-e)), (gx(-e), -e, S(-e)), (gx(m), m, zm), (X(m), m, zm)], 'glass-roof')
        b.face([(X(m), m, zm), (gx(m), m, zm), (gx(t), t, S(t)), (X(t), t, S(t))], ZINC)
        b.face([(3.3, e, N(e)), (X(e), e, N(e)), (X(mn), mn, zm), (3.3, mn, zm)], 'glass-roof')
        b.face([(3.3, mn, zm), (X(mn), mn, zm), (X(tn), tn, N(tn)), (3.3, tn, N(tn))], ZINC)
        q = (x(0, 74.2), 0, 74.2)
        r = (x(0, zt), 0, zt)
        b.face([q, (X(-e), -e, S(-e)), (X(t), t, S(t)), r], 'glass-roof')
        b.face([(X(e), e, N(e)), q, r, (X(tn), tn, N(tn))], 'glass-roof')
        for a, c in (
            ((X(-e), -e), (gx(-e), -e)),
            ((3.3, e), (X(e), e)),
            ((X(e), e), (q[0], 0)),
            ((q[0], 0), (X(-e), -e)),
        ):
            P, l = b.on_wall(a, c)
            b.face([P(0, 74.0), P(l, 74.0), P(l, 74.21), P(0, 74.21)], ALU)
            if b.lod < 2:
                b.face([P(0, 74.0, -0.16), P(l, 74.0, -0.16), P(l, 74.0), P(0, 74.0)], ALU)
        if b.lod:
            return
        for i in range(1, 16):  # rafters over the panes
            u = X(-e) + (gx(-e) - X(-e)) * i / 16
            b.beam((u, -e, S(-e) + 0.04), (u, m, zm + 0.04), 0.1, 0.16, ALU)
            u = X(e) + (3.3 - X(e)) * i / 17
            b.beam((u, e, N(e) + 0.04), (u, mn, zm + 0.04), 0.1, 0.16, ALU)
        for sgn, f, h in ((-1, S, t), (1, N, tn)):
            for i in range(0, 7):
                k = i / 7
                p0 = (q[0] + (X(sgn * e) - q[0]) * k, sgn * e * k, 74.24)
                p1 = (r[0] + (X(h) - r[0]) * k, h * k, zt + (f(h) - zt) * k + 0.04)
                b.beam(p0, p1, 0.1, 0.16, ALU)


def block(b):
    """The grey storey on top of the glass, with a flat roof one walks on."""
    with b.part('block'):
        p = [(3.4, 2.55), (-11.65, 2.55), (-13.05, 0.03), (-11.65, -2.5), (3.4, -2.5)]
        win = [
            O(u, 76.5, w, 0.62, depth=0.12, glass='glass-green') for u, w in ((0.42, 0.66), (1.36, 0.58), (2.3, 0.66))
        ]
        for i, (a, c) in enumerate(zip(p, p[1:])):
            b.wall(a, c, 75.9, 77.72, ALU, win if i in (1, 2) and b.lod < 2 else [])
        b.wall((3.4, -2.5), (3.4, -2.2), 75.9, 77.72, ALU)
        o = [(3.4, 2.95), (-11.95, 2.95), (-13.35, 0.1), (-11.95, -2.75), (3.4, -2.75)]
        b.prism(o, 77.7, 78.03, ALU, top='gravel', bottom=True if b.lod < 2 else None)
        b.rail(o, 78.03, 1.0, STEEL, step=1.55, r=0.035)
        b.lathe(
            -10.2,
            -0.5,
            [
                (1.42, 78.0),
                (1.42, 79.75),
                (1.55, 79.78),
                (1.52, 80.3),
                (1.36, 80.75),
                (1.05, 81.12),
                (0.6, 81.35),
                (0, 81.43),
            ],
            'white-metal',
            24,
        )
        if b.lod < 2:
            b.box(-12.0, 1.0, 80.95, -7.7, 3.0, 81.13, STEEL, bottom=True)
            for x in (-11.8, -7.9):
                for y in (1.2, 2.75):
                    b.beam((x, y, 78.0), (x, y, 81.0), 0.12, 0.12, STEEL, caps=False)


TW = [(3.3, -2.25), (15.9, -2.25), (15.9, 4.9), (9.6, 4.9), (9.6, 5.45), (3.3, 5.45)]


def tower(b):
    near = dict(depth=0.22, frame=(0.13, 0.05))
    w = lambda u, z, a, h, **k: O(u, z, a, h, **{**near, **k})
    with b.part('tower'):
        z0, z1 = 64.0, 80.15
        rows = [w(u, z, 1.12, h) for u in (1.62, 3.9, 6.28, 8.62, 10.9) for z, h in ((78.25, 1.45), (75.1, 1.42))] + [
            w(u, 72.1, 2.35, 1.65, depth=0.4, frame=None) for u in (1.55, 4.6, 7.75, 10.95)
        ]
        b.wall(TW[0], TW[1], z0, z1, STONE, rows)
        b.wall(
            TW[1],
            TW[2],
            z0,
            z1,
            STONE,
            [
                w(1.15, 75.0, 1.25, 1.55),
                w(3.4, 74.6, 1.4, 2.0),
                w(6.2, 75.0, 1.45, 1.5),
                w(1.2, 72.3, 1.2, 1.4),
                w(6.0, 72.3, 1.2, 1.4),
            ],
        )
        b.wall(
            TW[2],
            TW[3],
            z0,
            z1,
            STONE,
            [w(1.3, 78.5, 1.2, 1.35), w(3.65, 78.5, 1.2, 1.35), w(1.15, 75.55, 1.9, 1.4), w(1.75, 72.65, 2.15, 1.45)],
        )
        b.wall(TW[3], TW[4], z0, z1, STONE)
        b.wall(
            TW[4],
            TW[5],
            z0,
            z1,
            STONE,
            [
                w(1.5, 76.9, 0.72, 1.05),
                w(1.5, 74.25, 0.75, 1.05),
                w(1.6, 71.75, 0.7, 0.95),
                w(3.95, 78.5, 1.1, 1.25),
                w(4.3, 72.5, 1.2, 1.35),
            ],
        )
        b.wall(TW[5], TW[0], 73.8, z1, STONE)
        # the upper storey stands out to the east
        a, c = (16.45, -1.95), (16.45, 4.5)
        b.wall(a, c, 77.2, z1, STONE, [w(1.85, 78.35, 1.3, 1.5), w(4.4, 78.35, 1.3, 1.5)])
        b.wall((15.9, a[1]), a, 77.2, z1, STONE)
        b.wall(c, (15.9, c[1]), 77.2, z1, STONE)
        b.flat(rect(15.9, a[1], 16.45, c[1]), 77.2, CONC, up=False)
        # the bay on the north
        if b.lod < 2:
            b.box(4.6, 5.4, 74.7, 6.7, 6.3, 78.4, ALU, bottom=True)
            P, l = b.on_wall((6.7, 6.3), (4.6, 6.3))
            [b._block(P, s, s + 0.78, 74.95, 78.15, 0.06, 'dark') for s in (0.2, 1.12)]
        # porch and balcony over the door
        if b.lod < 2:
            b.wall(
                (17.2, -1.2),
                (17.2, 2.7),
                71.4,
                74.3,
                STONE,
                [O(1.95, 71.56, 1.9, 2.25, depth=0.3, frame=(0.13, 0.05), glass='glass')],
            )
            b.wall((15.9, -1.2), (17.2, -1.2), 71.4, 74.3, STONE)
            b.wall((17.2, 2.7), (15.9, 2.7), 71.4, 74.3, STONE)
            b.box(15.8, -1.5, 74.28, 17.6, 3.0, 74.55, CONC, bottom=True)
            b.rail([(15.9, -1.42), (17.52, -1.42), (17.52, 2.92), (15.9, 2.92)], 74.55, 1.0, STEEL, step=1.1)
        else:
            b.box(15.9, -1.3, 71.4, 17.4, 2.8, 74.5, STONE)
        o = [(2.1, -2.75), (17.0, -2.75), (17.0, 5.75), (16.2, 6.1), (2.6, 6.1), (2.1, 3.0)]
        b.prism(o, 80.1, 80.45, CONC, top='gravel', bottom=True if b.lod < 2 else None)
        b.rail(
            [(2.3, 0.6), (2.3, -2.65), (16.9, -2.65), (16.9, 5.65), (16.2, 6.0), (13.0, 6.0)],
            80.45,
            0.95,
            STEEL,
            step=1.5,
            r=0.035,
        )


CX, CY = 6.1, 3.08


def dome(b):
    with b.part('dome'):
        b.lathe(CX, CY, [(3.0, 80.4), (3.0, 82.8), (3.85, 82.86), (3.85, 83.08), (3.15, 83.08)], ALU, 40)
        b.box(8.6, 1.9, 82.8, 12.45, 6.35, 83.1, ALU, bottom=True if b.lod < 2 else None)
        P, l = b.on_wall((12.2, 6.05), (9.0, 6.05))
        b.wall(
            (12.2, 6.05),
            (9.0, 6.05),
            80.4,
            82.85,
            'white-metal',
            [O(u, 81.4, 0.55, 0.6, depth=0.1, glass='glass') for u in (0.75, 1.6, 2.45)] if b.lod < 2 else [],
        )
        b.wall((9.0, 2.2), (12.2, 2.2), 80.4, 82.85, 'white-metal')
        b.wall((12.2, 2.2), (12.2, 6.05), 80.4, 82.85, 'white-metal')
        b.wall((9.0, 6.05), (9.0, 2.2), 80.4, 82.85, 'white-metal')
        R, zc = 3.28, 84.8
        n = b.pick(9, 5, 3)
        arc = [(R * math.cos(math.pi / 2 * i / n), zc + R * math.sin(math.pi / 2 * i / n)) for i in range(n)] + [
            (0, zc + R)
        ]
        b.lathe(CX, CY, [(3.15, 83.05), (3.25, 84.0), *arc], ALU, 40, crease=60)
        if b.lod == 0:  # the shutter, north-west as the scan and the air photo have it
            with b.at(CX, CY, 0, 130):
                m = 18
                w = 0.85
                pts = []
                for i in range(m + 1):
                    a = math.radians(-8 + 196 * i / m)
                    f = lambda r, y: (r * math.cos(a), y, zc + r * math.sin(a))
                    r0, r1 = math.sqrt(R * R - w * w) - 0.06, R + 0.12
                    pts.append([f(r0, w), f(r1, w), f(r1, -w), f(r0, -w)])
                for p, q in zip(pts, pts[1:]):
                    for k in range(3):
                        b.face([p[k + 1], p[k], q[k], q[k + 1]], ALU)
                b.face(pts[0], ALU)
                b.face(pts[-1][::-1], ALU)
        t = [(CX + 3.78 * math.cos(math.radians(a)), CY + 3.78 * math.sin(math.radians(a))) for a in range(55, 306, 25)]
        b.rail([(12.35, 2.4), (12.35, 6.25), (8.7, 6.25), *t[1:]], 83.08, 1.0, STEEL, step=2.0, r=0.035)


def roofs(b):
    """What stands on the roof of the tower."""
    with b.part('roofs'):
        b.box(12.3, 2.7, 80.4, 16.1, 5.5, 81.95, 'white-metal')
        b.lod == 2 or b.box(12.3, 5.5, 80.4, 16.1, 6.0, 81.28, 'white-metal')
        if b.lod < 2:
            b.box(12.45, -1.9, 80.4, 16.6, 2.6, 80.85, STEEL)
            b.lathe(4.9, -1.0, [(0.88, 80.4), (0.88, 82.3), (0.6, 82.52), (0, 82.6)], 'white-metal', 20)
            b.lathe(10.05, 0.95, [(1.35, 80.4), (1.35, 81.1), (1.1, 81.9), (0.6, 82.35), (0, 82.5)], 'white-metal', 20)
        if b.lod == 0:
            b.beam((16.2, 2.2, 80.4), (16.2, 2.2, 83.7), 0.22, 0.22, STEEL)
            b.beam((16.2, 2.2, 83.55), (16.2, 5.4, 83.55), 0.16, 0.16, STEEL)
            b.beam((16.2, 2.3, 82.6), (16.2, 3.4, 83.5), 0.1, 0.1, STEEL)


DECK = [(-18.95, 0.1), (-14.75, -7.6), (-0.8, -7.6), (-0.8, 7.85), (-14.7, 7.85)]
MAIN = [
    (7.8, 5.3),
    (15.85, 4.8),
    (15.85, -2.2),
    (2.0, -2.2),
    (2.0, -5.3),
    (15.85, -5.3),
    (15.85, -7.55),
    (19.75, -7.55),
    (19.75, -2.75),
    (35.9, 2.95),
    (35.35, 10.2),
    (19.6, 7.75),
    (7.8, 7.75),
]


def plate(b, poly, z, t=0.3):
    b.prism(poly, z - t, z, STEEL, top=FLOOR, bottom=True)


def flight(b, x0, x1, y0, y1, z0, z1):
    """A flight between two walks, rising from x0 to x1."""
    n = b.pick(max(2, round((z1 - z0) / 0.19)), 1, 1)
    d = 0.3
    if n == 1:
        v = [(x0, z0 - d), (x1, z1 - d), (x1, z1), (x0, z0)]
    else:
        v = [(x0, z0 - d), (x1, z1 - d)]
        s = [(x1, z1)]
        for i in range(n)[::-1]:
            x = x0 + (x1 - x0) * i / n
            s += [(x, z0 + (z1 - z0) * (i + 1) / n), (x, z0 + (z1 - z0) * i / n)]
        v += s
    if x0 > x1:
        v = v[::-1]
    b.face([(x, y0, z) for x, z in v], STEEL)
    b.face([(x, y1, z) for x, z in v][::-1], STEEL)
    for (p, q), (r, s) in zip(v, v[1:] + v[:1]):
        b.face(
            [(p, y0, q), (p, y1, q), (r, y1, s), (r, y0, s)], FLOOR if (p, q) != v[0] and abs(p - r) > 0.01 else STEEL
        )


def terraces(b):
    with b.part('terraces'):
        plate(b, Polygon(DECK).difference(Polygon(PAV).buffer(-0.02)), 67.65)
        plate(b, Polygon(MAIN), 71.5)
        plate(b, rect(2.0, -7.55, 13.7, -5.25), 69.6)
        plate(b, rect(2.0, 5.55, 5.2, 7.85), 69.7)
        flight(b, -0.8, 2.0, -7.55, -5.75, 67.65, 69.6)
        flight(b, 13.7, 15.85, -7.55, -5.3, 69.6, 71.5)
        flight(b, -0.8, 2.0, 5.75, 7.85, 67.65, 69.7)
        flight(b, 5.2, 7.8, 5.55, 7.85, 69.7, 71.5)
        h, k = 1.2, dict(mat=STEEL, step=1.6, r=0.04)
        b.rail(
            [
                (-0.8, -7.52, 67.65),
                (-14.72, -7.52, 67.65),
                (-18.85, 0.1, 67.65),
                (-14.67, 7.77, 67.65),
                (-0.8, 7.77, 67.65),
                (2.0, 7.77, 69.7),
                (5.2, 7.77, 69.7),
                (7.8, 7.67, 71.5),
                (19.6, 7.67, 71.5),
                (35.27, 10.1, 71.5),
                (35.8, 3.0, 71.5),
                (19.67, -2.7, 71.5),
                (19.67, -7.47, 71.5),
                (15.85, -7.47, 71.5),
                (13.7, -7.47, 69.6),
                (2.0, -7.47, 69.6),
                (-0.8, -7.52, 67.65),
            ],
            0,
            h,
            **k,
        )
        b.rail([(15.8, -5.22), (2.1, -5.22), (2.1, -4.4)], 71.5, h, **k)
        if b.lod:
            return
        for x, y, u, v in (
            (-15.6, 5.9, -0.8, 0.45),
            (-17.2, 3.2, -0.85, 0.5),
            (-15.6, -6.0, -0.8, -0.45),
            (-17.2, -3.1, -0.85, -0.5),
            *((x, 7.8, 0, 1) for x in (-10.6, -7.9, -5.2, -2.6, 2.9)),
            *((x, 7.9 + max(0, x - 19.6) * 0.156, 0, 1) for x in (9.3, 13.6, 17.8, 21.9, 25.9, 29.9)),
        ):
            z = 67.4 if x < 0 else 69.4 if x < 5 else 71.25
            b.beam((x, y, z), (x + u * 1.1, y + v * 1.1, z), 0.12, 0.12, STEEL)
            b.beam((x + u * 1.05, y + v * 1.05, z), (x + u * 1.05, y + v * 1.05, z + 2.9), 0.09, 0.09, STEEL)
        for x, y, z in ((31.4, 5.8, 81.3),):
            b.lathe(x, y, [(0.12, 71.5), (0.1, 76.5), (0.06, z), (0, z)], STEEL, 8, 60)
        b.flag(35.3, 6.55, 70.5, 9.8, 1.5, face=60)
