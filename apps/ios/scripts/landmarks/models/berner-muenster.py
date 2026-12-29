"""Berner Münster, Bern (Matthäus Ensinger and others, 1421 – 1588; octagon and spire 1889 – 1893).

Measured: swissSURFACE3D 2023 (walls, roofs, buttresses, every pinnacle and the spire's outline), swissBUILDINGS3D 3.0 (plan). Windows, portals and
tracery were read off photos (views/berner-muenster.json, and those below), sizes taken from the scan beside them.
Looked at, Wikimedia Commons: "Münster, Turm, von Süden Bern 20230530 0218", "Münsterturm Bern 20230530 0325", "Bern Minster West Facade With Tower 2019-09-1…",
"Bern Münster 2/3/4.JPG", "Bern - June 2025", "Flying buttresses-Bern Minster", "Munster Bern floor plan.PNG"; addresses, authors and licences in the views file.
Own frame: the axis of the spire, x along the nave to the choir (east), y to the north. Heights: Münsterplatz 535.3, Münstergasse by the choir 533.8,
aisles' parapet 545.2, nave's parapet 557.2, ridge 564.9, gallery 565.2, platform 582.3, spire 635.4 (100 m over the square)."""

import math
from kit.build import Opening as O, rect, offset, circle, ngon
from shapely.geometry import Polygon
from shapely.geometry.polygon import orient

IGNORE = [
    (1.2, -21, 5.6, -7.2, 'scaffold and lift over the south aisle by the tower (also in the aerial picture)'),
    (-9.2, -18.8, 1.3, -9.2, 'working platform of the masons over the south aisle'),
    (5.6, -21, 13.4, -9.2, 'scaffold and hut on the south aisle'),
    (36.6, 3.5, 50.2, 20, 'scaffold with a roof over two bays of the north aisle'),
    (30.8, 3.4, 36.7, 10, 'sheets of the same scaffold over the eaves'),
]
W, R, ROOF, LEAD = 'bern', 'bern-rustic', 'tile-brown', 'zinc'
PIERS = (16.15, 23.85, 31.6, 39.35, 47.1)  # the buttresses of the nave
APSE = [(61.0, -6.4), (69.9, -6.4), (73.4, -2.45), (73.4, 2.45), (69.9, 6.4), (61.0, 6.4)]


def build(b):
    nave(b)
    choir(b)
    front(b)
    tower(b)
    octagon(b)
    spire(b)
    for m in (False, True):
        with b.at(turn=180, mirror=True) if m else b.at():
            aisle(b, m)  # y mirrored: the south side is built, the north is its picture


# --- small Gothic pieces


def band(b, *a, **k):
    """A plinth or a string; from far it is left out (15 to 25 cm)."""
    if b.lod < 2:
        b.band(*a, **k)


def pinnacle(b, x, y, z0, z1, w, knobs=0, far=False, share=0.5):
    """A shaft with gablets and a spirelet; z1 is the measured top. knobs: rows of crockets, with a flower on top; 0 for the small ones."""
    if b.lod == 2 and not far:
        return
    if b.lod == 2:
        r = w * 0.7
        b.add(
            [(x + r * math.cos(t), y + r * math.sin(t), z0) for t in (math.pi / 2, math.pi * 7 / 6, math.pi * 11 / 6)]
            + [(x, y, z1)],
            [(0, 1, 3), (1, 2, 3), (2, 0, 3)],
            W,
        )
        return
    if b.lod and not far:
        r = w * 0.55
        b.add(
            [(x - r, y - r, z0), (x + r, y - r, z0), (x + r, y + r, z0), (x - r, y + r, z0), (x, y, z1)],
            [(0, 1, 4), (1, 2, 4), (2, 3, 4), (3, 0, 4)],
            W,
        )
        return
    h = z1 - z0
    zs = z0 + h * (1 - share)
    r = w / 2
    k = w * 0.75
    top = z1 - k
    a = zs + k
    if b.lod:
        p = [(r, z0), (r, zs)]
    elif knobs == 1:
        p = [(r, z0), (r * 1.25, zs), (r * 0.3, top), (r * 0.95, top + w * 0.3)]
    elif not knobs:
        p = [(r, z0), (r * 1.25, zs), (r * 0.6, zs + k * 0.6)]
    else:
        p = [(r, z0), (r * 1.3, zs), (r * 0.72, a)]
        for i in range(knobs):
            t = (i + 0.7) / (knobs + 0.3)
            q = r * (0.72 - 0.5 * t)
            z = a + (top - a) * t
            p += [(q, z - 0.14), (q + w * 0.22, z)]
        p += [(r * 0.2, top), (r * 0.85, top + w * 0.3)]
    n = len(p)
    v = [(x + i * s, y + j * s, z) for s, z in p for i, j in ((-1, -1), (1, -1), (1, 1), (-1, 1))] + [(x, y, z1)]
    b.add(
        v,
        [
            t
            for i in range(n - 1)
            for j in range(4)
            for t in (
                (4 * i + j, 4 * i + (j + 1) % 4, 4 * i + 4 + (j + 1) % 4),
                (4 * i + j, 4 * i + 4 + (j + 1) % 4, 4 * i + 4 + j),
            )
        ]
        + [(4 * n - 4 + j, 4 * n - 4 + (j + 1) % 4, 4 * n) for j in range(4)],
        W,
    )


def steps(b, x0, x1, back, z0, stages, foot=None):
    """A buttress standing out to −y: stages of (front y, its top, top of the slope behind it), all in one piece. foot: closed at the back from this height up."""
    if foot:
        b.face([(x1, back, foot), (x0, back, foot), (x0, back, stages[-1][2]), (x1, back, stages[-1][2])], W)
    p = [(back, z0), (stages[0][0], z0)]
    for i, (y, z, s) in enumerate(stages):
        p += [(y, z), (stages[i + 1][0] if i + 1 < len(stages) else back, s)]
    b.face([(x0, y, z) for y, z in p], W)
    b.face([(x1, y, z) for y, z in p][::-1], W)
    for (y, z), (v, w) in zip(p[1:], p[2:]):
        b.face([(x0, y, z), (x1, y, z), (x1, v, w), (x0, v, w)], W)


def pierced(b, path, z0, z1, w=0.24, closed=False, step=1.0, inside=False):
    """A parapet of tracery, as a calm slab."""
    if b.lod == 2:
        return
    p = [tuple(q[:2]) for q in path]
    n = len(p)
    if b.lod:
        R = [
            [(x, y, z) for x, y in offset(p, o, closed)]
            for o, z in ((w / 2, z0), (w / 2, z1), (-w / 2, z1), (-w / 2, z0))
        ]
        b.rings(R, W, closed=closed)
        if not closed:
            b.face([q[0] for q in R], W)
            b.face([q[-1] for q in R][::-1], W)
        return
    for i in range(n if closed else n - 1):
        a, c = p[i], p[(i + 1) % n]
        P, l = b.on_wall(a, c)
        if l < 0.3:
            continue
        b._bar(P, 0, l, z0, z1, w, W)


def fin(b, x0, x1, back, z0, front, z1):
    """A buttress from far: a wedge, standing out to −y at its foot."""
    b.face([(x1, front, z0), (x1, back, z0), (x1, back, z1)], W)
    b.face([(x0, back, z0), (x0, front, z0), (x0, back, z1)], W)
    b.face([(x0, front, z0), (x1, front, z0), (x1, back, z1), (x0, back, z1)], W)
    b.face([(x1, back, 563), (x0, back, 563), (x0, back, z1), (x1, back, z1)], W)


def tracery(b, P, q, lights, d=None, eyes=1, bar=0.13, transom=None):
    """A plate of stone in front of the glass of a pointed window q: lights with pointed heads, eyes in the arch over them."""
    if b.lod:
        return
    d = -(q.depth - 0.1) if d is None else d
    out = Polygon(q.outline())
    w = (q.w - bar * (lights + 1)) / lights
    rise = q.rise or q.w * 0.9
    spring = q.z + q.h - rise
    holes = []
    top = spring + (0.12 if q.shape == 'pointed' else -0.25) * q.w
    for i in range(lights):
        u = q.u - q.w / 2 + bar + w / 2 + i * (w + bar)
        edge = abs(i - (lights - 1) / 2) / max(1, (lights - 1) / 2)
        t = top - edge * 0.12 * q.w
        zs = [q.z + bar * 0.5, *([z + bar / 2 for z in transom] if transom else [])]
        ze = [*([z - bar / 2 for z in transom] if transom else []), None]
        for z0, z1 in zip(zs, ze):
            holes.append(
                [
                    (u - w / 2, z0),
                    (u + w / 2, z0),
                    *(
                        [(u + w / 2, t - w * 0.7), (u, t), (u - w / 2, t - w * 0.7)]
                        if z1 is None
                        else [(u + w / 2, z1), (u - w / 2, z1)]
                    ),
                ]
            )
    room = q.z + q.h - top
    r = min(room * 0.36, q.w * 0.2)
    if eyes == 1:
        c = [(q.u, top + room * 0.42, r)]
    elif eyes == 3:
        c = [
            (q.u - q.w * 0.19, top + room * 0.2, q.w * 0.125),
            (q.u + q.w * 0.19, top + room * 0.2, q.w * 0.125),
            (q.u, top + room * 0.55, q.w * 0.125),
        ]
    else:
        c = []
    holes += [circle(x, z, s, 6 if eyes == 1 else 4, math.pi / 6 if eyes == 1 else 0) for x, z, s in c if s > 0.08]
    g = out
    for h in holes:
        g = g.difference(Polygon(h))
    for k in g.geoms if hasattr(g, 'geoms') else [g]:
        if k.area > 1e-3:
            k = orient(k)
            b.face(
                [P(s, z, d) for s, z in list(k.exterior.coords)[:-1]],
                W,
                [[P(s, z, d) for s, z in list(i.coords)[:-1]] for i in k.interiors],
            )


def window(u, z, w, h, depth=0.5, rise=None, shape='pointed', glass='glass'):
    return O(
        u,
        z,
        w,
        h,
        shape,
        depth,
        glass,
        rise=rise or (w * 0.72 if shape == 'pointed' else w * 0.3),
        sill=(0.12, 0.12, 0.18),
    )


def gothic(b, a, c, z0, z1, mat, wins, tone=None, **k):
    """A wall with traceried windows: [(Opening, number of lights, eyes, transoms)]."""
    b.wall(a, c, z0, z1, mat, [w[0] for w in wins], tone=tone)
    P, _ = b.on_wall(a, c)
    for w in wins:
        w[1] and tracery(b, P, w[0], w[1], eyes=w[2], transom=w[3] if len(w) > 3 else None)


def hut(b, x, y, face, z, w, h, back, pitch):
    """A dormer at the middle distance: a front, two cheeks, two slopes, nothing that hangs over."""
    r = w / 2
    t = h + r * math.tan(math.radians(pitch))
    with b.at(x, y, z, turn=180 - face):
        b.face([(-r, 0, 0), (r, 0, 0), (r, 0, h), (0, 0, t), (-r, 0, h)], 'wood-dark')
        for s in (-1, 1):
            q = [(s * r, 0, 0), (s * r, back, 0), (s * r, back, h), (s * r, 0, h)]
            g = [(s * r, 0, h), (s * r, back, h), (0, back, t), (0, 0, t)]
            b.face(q[::s], 'wood-dark')
            b.face(g[::s], ROOF)


# --- nave and choir


def nave(b):
    with b.part('nave'):
        for s in (-1, 1):
            a, c = ((6.0, -6.4), (61.0, -6.4)) if s < 0 else ((61.0, 6.4), (6.0, 6.4))
            u = (lambda x: x - 6.0) if s < 0 else (lambda x: 61.0 - x)
            mids = [11.3, 20.0, 27.7, 35.5, 43.2, 50.4, 57.0]
            gothic(
                b,
                a,
                c,
                546.4 if b.lod else 547.2,
                b.pick(555.5, 555.5, 556.5),
                W,
                [(window(u(x), 550.2, 3.4 if x < 48 else 3.15, 4.35, 0.5), 3, 1) for x in mids],
            )
        line = [(6.0, -6.4), *APSE[1:-1], (6.0, 6.4)]
        b.sweep(line, [(-0.05, 555.2), (0.12, 555.3), (0.5, 555.75), (0.52, 556.15), (-0.7, 556.3)], W, closed=False)
        pierced(b, offset(line, 0.32, False), 556.1, 557.2, 0.24, step=0.95)
        # the roof: steeper above, flatter at its foot; a hip over the choir
        eave = [(6.3, -6.05), (69.75, -6.05), (73.0, -2.3), (73.0, 2.3), (69.75, 6.05), (6.3, 6.05)]
        mid = offset(eave, -1.95, False)
        mid = [(6.3, -4.1), *mid[1:-1], (6.3, 4.1)]
        top = (67.2, 0.0, 564.95)
        z0, z1 = 556.5, 558.72
        if b.lod == 2:
            eave = [(6.3, -6.4), *APSE[1:-1], (6.3, 6.4)]
        for i in range(5):
            p, q, r, s = eave[i], eave[i + 1], mid[i + 1], mid[i]
            b.face([(*p, z0), (*q, z0), (*r, z1), (*s, z1)], ROOF)
            b.lod == 2 or b.face([(*p, 556.0), (*q, 556.0), (*q, z0), (*p, z0)], W)
        b.face([(*mid[0], z1), (*mid[1], z1), top, (6.3, 0, 564.95)], ROOF)
        b.face([(*mid[4], z1), (*mid[5], z1), (6.3, 0, 564.95), top], ROOF)
        for i in (1, 2, 3):
            b.face([(*mid[i], z1), (*mid[i + 1], z1), top], ROOF)
        if b.lod < 2:
            for s in (-1, 1):
                for x in (14.1, 28.5, 41.2, 61.0):
                    b.lod and hut(b, x, s * 5.75, 180 if s < 0 else 0, 556.7, 1.9, 1.45, 3.0, 52) or b.lod or b.dormer(
                        x,
                        s * 5.75,
                        180 if s < 0 else 0,
                        556.7,
                        1.7,
                        1.45,
                        3.0,
                        'wood-dark',
                        ROOF,
                        'gable',
                        52,
                        over=0.14,
                        bars=None,
                    )
            b.chimney(59.0, -5.6, 557, 562.9, 0.95, 0.95, 'brick')
        b.lod == 2 or b.lathe(
            67.2,
            0,
            [
                (0.35, 564.5),
                (0.16, 565.3),
                (0.1, 567.9),
                (0.24, 568.05),
                (0.24, 568.35),
                (0.05, 568.5),
                (0.03, 569.7),
                (0, 569.8),
            ],
            'copper',
            8,
        )
    with b.part('nave pinnacles'):
        for x in (*PIERS[:-1], 47.1, 53.35, 60.1, 64.6, 69.75):
            for s in (-1, 1):
                pinnacle(b, x, s * 6.74, 555.9, 560.95, 0.5, 1)
        for s in (-1, 1):
            pinnacle(b, 73.55, s * 2.65, 555.9, 560.9, 0.5, 1)


def choir(b):
    with b.part('choir'):
        T = b.pick(555.5, 555.5, 556.5)
        for i in range(1, 4):  # the three tall windows of the apse
            a, c = APSE[i], APSE[i + 1]
            l = math.dist(a, c)
            gothic(b, a, c, 532.8, T, W, [(window(l / 2, 539.0, 2.95, 14.0, 0.75), 4, 3, (545.0,))])
        b.wall((61, -6.4), (69.9, -6.4), 532.8, T, W, [window(1.75, 548.6, 1.6, 4.6), window(6.2, 548.6, 2.2, 4.8)])
        gothic(b, (69.9, 6.4), (61, 6.4), 532.8, T, W, [(window(2.75, 539.0, 2.7, 14.0, 0.75), 4, 3, (545.0,))])
        line = [(61.0, -6.4), *APSE[1:-1], (61.0, 6.4)]
        band(b, line, 532.8, 535.0, 0.22, R, closed=False)
        b.sweep(line, [(-0.05, 538.0), (0.25, 538.1), (0.22, 538.35), (-0.05, 538.7)], W, closed=False)
        for x, y, t in (
            (64.72, -6.4, 0),
            (69.85, -6.35, 22.5),
            (73.3, -2.5, 67.5),
            (73.3, 2.5, 112.5),
            (69.85, 6.35, 157.5),
            (64.72, 6.4, 180),
        ):
            buttress_choir(b, x, y, t)
    with b.part('sacristy'):  # the low chapel at the south of the choir
        p = [(61.0, -13.2), (68.0, -13.2), (70.6, -10.9), (70.6, -7.8), (68.0, -5.4), (61.0, -5.4)]
        q = [*p[:5]]
        if b.lod == 2:
            p = [(61.0, -13.2), (69.7, -13.2), (69.7, -5.4), (61.0, -5.4)]
            q = p[:3]
        for a, c in zip(q, q[1:]):
            l = math.dist(a, c)
            b.wall(
                a,
                c,
                532.8,
                b.pick(543.4, 543.4, 543.6),
                W,
                [window(u, 536.8, 0.95, 2.6, 0.35, 0.7) for u in ((1.7, 5.2) if l > 6 else (l / 2,))]
                + ([window(u, 540.6, 0.6, 1.4, 0.3, 0.4) for u in (1.7, 5.2)] if l > 6 else []),
            )
        b.sweep(q, [(-0.05, 542.9), (0.25, 543.2), (0.3, 543.55), (-0.05, 543.7)], W, closed=False)
        b.roof(p, 543.6, [43] * (len(p) - 1) + [90], ROOF)
        band(b, q, 532.8, 535.2, 0.12, R, closed=False)
        for x, y, t in ((64.5, -13.2, 0), (68.25, -13.1, 20), (70.6, -10.8, 70)):
            if b.lod < 2:
                with b.at(x, y, turn=t):
                    steps(b, -0.4, 0.4, 0.1, 532.8, [(-0.75, 541.3, 542.2)])
    with b.part('stair'):
        b.lod == 2 or (
            b.box(60.9, 6.2, 532.8, 64.1, 8.2, 535.9, W, top=False),
            b.hull(
                [
                    (x, y, z)
                    for x in (60.8, 64.2)
                    for y, z in ((8.35, 535.8), (8.35, 535.95), (6.2, 537.35), (6.2, 535.8))
                ],
                ROOF,
            ),
        )


def buttress_choir(b, x, y, turn):
    """A buttress of the choir, standing out to −y: stages, a pinnacle set against the top one."""
    with b.at(x, y, turn=turn):
        if b.lod == 2:
            return
        steps(
            b,
            -0.66,
            0.66,
            0.3,
            532.8,
            [(-2.05, 546.4, 547.1), (-1.4, 554.0, 555.4)]
            if b.lod
            else [(-2.15, 538.1, 538.5), (-1.95, 546.4, 547.1), (-1.55, 552.6, 553.4), (-1.2, 554.6, 555.4)],
        )
        pinnacle(b, 0, -1.25, 550.5, 555.8, 0.42, 1)


# --- aisles with their buttresses; built at the south


def lean(y):
    return 549.2 - 0.5333 * (-y - 7.25)  # the nave's aisle roofs


def lean_w(y):
    return 552.75 - 0.52 * (-y - 6.6)  # beside the tower they stand higher


def slab(b, x0, x1, y0, y1, f, mat):
    b.face([(x0, y0, f(y0)), (x1, y0, f(y0)), (x1, y1, f(y1)), (x0, y1, f(y1))], mat)


def aisle(b, north):
    with b.part('aisle'):
        # the wall of the nave's five bays, that of the choir's two, that beside the tower
        A = 16.55
        big = [(window(x - 5.5, 537.3, 4.4, 6.2, 0.65), 5, 3) for x in (20.0, 27.7, 35.5, 43.2)]
        first = [
            (window(8.0, 537.75, 2.6, 4.8, 0.65), 3, 1),
            (O(3.2, 534.0, 1.5, 3.6, 'pointed', 0.5, 'wood-dark', rise=1.0), 0, 0),
        ]
        b.wall((5.5, -A), (48.5, -A), 532.6, 544.25, W, [w[0] for w in big + first])
        P, _ = b.on_wall((5.5, -A), (48.5, -A))
        [tracery(b, P, w[0], w[1], eyes=w[2]) for w in big + first[:1]]
        gothic(
            b,
            (48.5, -13.5),
            (61.0, -13.5),
            532.6,
            545.86,
            W,
            [(window(2.5, 538.6, 3.3, 6.0, 0.6), 4, 3), (window(9.1, 537.3, 3.6, 7.3, 0.6), 4, 3)]
            + (
                [(O(2.75, 534.4, 1.55, 3.2, 'pointed', 0.45, 'wood-dark', rise=1.0), 0, 0)]
                if not north and b.lod < 2
                else []
            ),
        )
        b.wall((48.5, -A), (48.5, -13.4), 532.6, 544.25, W, gable=[(A - 13.4, lean(-13.4) - 0.03)])
        gothic(
            b,
            (-9.9, -16.6),
            (5.6, -16.6),
            532.6,
            547.55,
            W,
            [(window(2.2, 538.6, 1.5, 5.2, 0.5), 2, 1), (window(9.6, 537.9, 3.2, 5.6, 0.65), 4, 3)],
        )
        for q, z in (
            ([(5.5, -A), (48.5, -A), (48.5, -13.5)], 544.1),
            ([(48.5, -13.5), (61.0, -13.5), (61.0, -13.2)], 545.7),
            ([(-9.9, -16.6), (5.6, -16.6), (5.6, -16.3)], 547.2),
        ):
            b.lod == 2 or b.sweep(
                q, [(-0.05, z - 0.75), (0.1, z - 0.65), (0.42, z - 0.25), (0.45, z), (-0.35, z + 0.08)], W, closed=False
            )
        band(b, [(-9.9, -16.6), (5.6, -16.6)], 536.9, 537.25, 0.15, W, closed=False)
        band(b, [(5.5, -A), (48.5, -A)], 536.9, 537.25, 0.15, W, closed=False)
        band(b, [(48.2 if north else 53.45, -13.5), (61, -13.5)], 536.9, 537.25, 0.15, W, closed=False)
        band(b, [(-9.9, -16.6), (5.6, -16.6)], 532.6, 535.9, 0.14, R, closed=False)
        band(b, [(5.5, -A), (48.7, -A)], 532.6, 534.4, 0.2, R, closed=False)
        band(b, [(48.2, -13.5), (61, -13.5)], 532.6, 534.35, 0.2, R, closed=False)
        pierced(b, [(5.6, -16.82), (48.3, -16.82)], 544.05, 545.2)
        pierced(b, [(48.4, -13.75), (60.8, -13.75)], 545.65, 546.85)
        pierced(b, [(-9.4, -16.85), (5.5, -16.85)], 547.15, 548.45)
        k = 0.05 if b.lod == 2 else 0.25
        slab(b, 5.6, 61.0, -13.5 - k, -6.3, lean, ROOF)
        slab(b, 5.6, 48.45, -16.5 - k, -13.5 - k, lean, ROOF)
        slab(b, -7.1, 5.6, -16.55 - k, -6.4, lean_w, ROOF)
        if b.lod < 2:
            None
        # the ends of the roofs: to the east over the choir's aisle, to the west by the tower, and the step between them
        end = lambda x, y0, y1, f, up, zb, k: b.hull(
            [(x + d, y, z) for d in (0, k) for y, z in ((y0, zb), (y1, zb), (y1, f(y1) + up), (y0, f(y0) + up))], W
        )
        if b.lod:
            end = lambda x, y0, y1, f, up, zb, k: b.face(
                [
                    (x + 0.35 if x < 0 else x + k, y, z)
                    for y, z in ((y0, zb), (y1, zb), (y1, f(y1) + up), (y0, f(y0) + up))
                ][:: 1 if x > 0 else -1],
                W,
            )
        up = b.pick(1, 0, 0)
        end(60.7, -13.5, -6.3, lean, 0.35 * up, 533, 0.35)
        end(-7.45, -16.6, -6.5, lean_w, 0.4 * up, 546, 0.4)
        end(5.25, -16.6, -6.4, lean_w, 0.1 * up, 543.5, 0.35)
        if north:
            P, _ = b.on_wall((61.05, -13.5), (61.05, -6.4))
            o = window(4.6, 538.6, 1.7, 4.2, 0.0)
            b.lod == 2 or (b.face([P(s, z, 0.02) for s, z in o.outline()], 'glass'), None)
        if b.lod < 2:
            for x in (27.7, 50.0):
                b.lod and hut(b, x, -13.0, 180, 545.9, 1.9, 1.1, 3.5, 40) or b.lod or b.dormer(
                    x, -13.0, 180, 545.9, 1.8, 1.1, 3.5, 'wood', ROOF, 'gable', 40, glass=False
                )
    with b.part('buttresses'):
        for x, t in zip(PIERS, (557.4, 557.65, 557.85, 557.5, 557.35)):
            pier(b, x, t)
        pier_choir(b, 53.45, 557.85 if north else 556.75)
        corner(b)
        pier_tower(b, 6.2, 555.7 if north else 554.9)
        pier_tower(b, -5.7, 554.6 if north else 553.7, wide=True)
        if b.lod < 2:
            b.box(10.7, -17.2, 532.6, 11.5, -16.4, 543.3, W)


def flyer(b, x, y0, z0, y1, z1, w=0.72):
    """A flying buttress from the pier at y0 up to the nave's wall at y1, with its lead cover and the shaft it leans on."""
    n = b.pick(4, 2, 1)
    low = [
        (y0 + (y1 - y0) * i / n, (z0 - 2.6) + (z1 - 1.75 - z0 + 2.6) * math.sin(math.pi / 2 * i / n) ** 0.8)
        for i in range(n + 1)
    ]
    h = w / 2
    ring = [*low, (y1, z1), (y0, z0)]
    b.face([(x + h, y, z) for y, z in ring], W)
    b.face([(x - h, y, z) for y, z in ring][::-1], W)
    for (ya, za), (yb, zb) in zip(low, low[1:]):
        b.face([(x - h, ya, za), (x - h, yb, zb), (x + h, yb, zb), (x + h, ya, za)], W)
    b.face([(x - h, y0, z0), (x + h, y0, z0), (x + h, y1, z1), (x - h, y1, z1)], LEAD)
    if b.lod:
        return
    P, _ = b.on_wall((x - 0.36, -6.4), (x + 0.36, -6.4))
    b._block(P, 0, 0.72, 549, 555.5, 0.35, W)


def prow(b, x, y, z0, stages):
    """The outer part of a buttress, pointed towards the street: stages of (top, half its width, how far out); the last ends in a slope."""
    p = lambda h, o, z, k=1.0: [
        (x - h * k, y + 0.4, z),
        (x - h * k, y + 0.4 * (1 - k), z),
        (x, y + 0.4 * (1 - k) - o * k, z),
        (x + h * k, y + 0.4 * (1 - k), z),
        (x + h * k, y + 0.4, z),
    ]
    if b.lod:
        stages = stages[-1:]
    r = [p(*stages[0][1:], z0)]
    for i, (z, h, o) in enumerate(stages):
        r += [p(h, o, z)] + (
            [p(*stages[i + 1][1:], z + 0.45)] if i + 1 < len(stages) else [] if b.lod else [p(h, o, z + 0.8, 0.35)]
        )
    b.rings(r, W, closed=False, cap1=W)


def pier(b, x, top):
    """One of the great buttresses: the flyer, the pier over the aisle with its pinnacles, the prow at the wall."""
    k = 0.66
    if b.lod == 2:
        steps(b, x - 0.8, x + 0.8, -12.4, 532.6, [(-17.5, 544.6, 551.4)])
        pinnacle(b, x, -13.75, 551.0, top, 1.05, far=True)
        return
    flyer(b, x, -12.45, 549.35, -6.45, 554.1)
    b.box(x - k, -15.0, 544.0, x + k, -12.4, 551.4, W)
    b.lod or b.box(x - k + 0.06, -16.6, 543.5, x + k - 0.06, -14.9, 549.0, W)
    pinnacle(b, x, -13.75, 551.3, top, 1.05, 2, far=True, share=0.62)
    pinnacle(b, x, -14.95, 550.0, 555.2, 0.62, 1)
    b.lod or pinnacle(b, x, -15.8, 548.0, 552.3, 0.55)
    prow(b, x, -16.95, 532.6, [(539.6, 1.2, 1.2), (543.9, 1.0, 1.0)])
    b.lod or pinnacle(b, x, -17.0, 543.9, 549.85, 0.45, share=0.45)


def pier_choir(b, x, top):
    if b.lod == 2:
        steps(b, x - 0.8, x + 0.8, -11.85, 532.6, [(-15.9, 545.3, 551.0)], 546.0)
        pinnacle(b, x, -12.7, 550.5, top, 0.95, far=True)
        return
    flyer(b, x, -11.9, 549.6, -6.45, 554.1)
    b.box(x - 0.6, -14.0, 544.0, x + 0.6, -11.85, 551.0, W)
    pinnacle(b, x, -12.7, 550.9, top, 0.95, 2, far=True, share=0.62)
    pinnacle(b, x, -13.75, 549.5, 555.2, 0.6, 1)
    steps(
        b,
        x - 0.9,
        x + 0.9,
        -13.4,
        532.6,
        [(-16.1, 540.0, 540.7), (-15.75, 545.3, 546.6)] if b.lod < 2 else [(-15.9, 545.3, 546.6)],
    )
    b.box(x - 0.45, -15.6, 545.2, x + 0.45, -13.7, 548.4, W)
    pinnacle(b, x, -15.3, 548.3, 553.8, 0.55, 1)


def corner(b):
    """The buttress at the end of the choir's aisle, standing out at 45 degrees below, along the flyer above."""
    x = 60.2
    if b.lod == 2:
        with b.at(60.4, -11.6, turn=22):
            steps(b, -0.8, 0.8, 0, 532.6, [(-4.2, 545.4, 551.0)], 546.0)
            pinnacle(b, 0, -1.1, 550.5, 557.0, 0.95, far=True)
        return
    flyer(b, x, -11.6, 549.9, -6.45, 554.1)
    b.box(x - 0.55, -13.6, 544.0, x + 0.5, -11.55, 551.0, W)
    pinnacle(b, x - 0.25, -12.85, 550.9, 557.0, 0.95, 2, far=True, share=0.62)
    with b.at(60.6, -13.4, turn=45):
        steps(
            b,
            -0.9,
            0.9,
            0.8,
            532.6,
            [(-1.95, 540.0, 540.7), (-1.6, 545.4, 546.7)] if b.lod < 2 else [(-1.8, 545.4, 546.7)],
            532.6,
        )
        pinnacle(b, 0, -1.0, 545.8, 552.2, 0.5, 1)


def pier_tower(b, x, z, wide=False):
    if b.lod == 2 and wide:
        return
    if b.lod == 2:
        steps(b, x - 0.9, x + 0.9, -16.3, 532.6, [(-18.3, 546.6, 548.9)])
        pinnacle(b, x, -17.2, 547.8, z, 0.9, far=True)
        return
    prow(b, x, -16.95, 532.6, [(540.0, 1.2, 2.0 if wide else 1.2), (546.6, 1.0, 1.7 if wide else 1.0)])
    y = -17.3 if wide else -17.0
    b.box(x - 0.45, y - 0.45, 546.0, x + 0.45, -16.3, 548.9, W)
    pinnacle(b, x, y, 548.8, z, 0.7, 2, far=True, share=0.6)


# --- the west front


def front(b):
    """Three porches between prow-shaped buttresses, parapets of tracery over them; behind, the portal of the Last Judgement."""
    XC, XS = -11.05, -10.45
    with b.part('west front'):
        mid = O(5.6, 534.6, 7.6, 12.5, 'pointed', 4.0, W, rise=5.7, tone=-26, foot=True)
        b.wall((XC, 5.6), (XC, -5.6), 533.4, 548.93, W, [mid])
        for s in (1, -1):
            o = O(4.6, 534.6, 5.6, 10.75, 'pointed', 3.3, W, rise=4.1, tone=-26, foot=True)
            a, c = ((XS, 16.4), (XS, 7.0)) if s > 0 else ((XS, -7.0), (XS, -16.4))
            b.wall(a, c, 533.4, 546.52, W, [o])
            z = 546.35
            b.sweep(
                [a, c],
                [(-0.05, z - 0.7), (0.1, z - 0.6), (0.5, z - 0.2), (0.55, z + 0.05), (-0.35, z + 0.1)],
                W,
                closed=False,
            )
            pierced(b, [(XS - 0.4, a[1] - 0.6), (XS - 0.4, c[1] + 0.6)], z, 547.55, step=0.95)
            y0, y1 = sorted((s * 6.6, s * 16.5))
            b.face([(XS, y0, 546.55), (-7.0, y0, 548.55), (-7.0, y1, 548.55), (XS, y1, 546.55)], ROOF)
        z = 548.9
        b.sweep(
            [(XC, 5.2), (XC, -5.2)],
            [(-0.05, z - 0.95), (0.1, z - 0.85), (0.55, z - 0.35), (0.7, z), (-0.35, z + 0.08)],
            W,
            closed=False,
        )
        pierced(b, [(XC - 0.5, 5.1), (XC - 0.5, -5.1)], z, 550.2, step=1.0)
        b.face([(XC, -5.75, 548.95), (-6.9, -5.75, 551.55), (-6.9, 5.75, 551.55), (XC, 5.75, 548.95)], LEAD)
        for s in (1, -1):
            for y, tall in ((s * 6.35, True), (s * 16.55, False)):
                west_buttress(b, y, tall)
    if b.lod:
        if b.lod == 1:
            portal_far(b)
        return
    portal(b)


def west_buttress(b, y, tall):
    s = math.copysign(1, y)
    if tall:  # local −y looks west
        with b.at(-10.7, y, turn=-90):
            if b.lod == 2:
                steps(b, -0.9, 0.9, 0.4, 533.2, [(-1.5, 546.4, 550.3)])
            else:
                prow(b, 0, 0, 533.2, [(541.2, 1.45, 1.75), (546.4, 1.3, 1.5), (550.3, 0.85, 1.0)])
                b.face([(0.85, 0.4, 546), (-0.85, 0.4, 546), (-0.85, 0.4, 550.3), (0.85, 0.4, 550.3)], W)
        pinnacle(b, -11.1, y + 0.2 * s, 549.8, 557.95, 0.85, 3, far=True, share=0.55)
        return
    with b.at(-9.7, 16.25 * s, turn=-90 - 45 * s):  # the corners' stand out diagonally
        steps(
            b,
            -0.95,
            0.95,
            0.9,
            533.2,
            [(-1.3, 540.9, 541.4), (-1.05, 545.6, 547.6)] if b.lod == 0 else [(-1.15, 545.6, 547.6)],
            533.2 if b.lod < 2 else None,
        )
        if b.lod < 2:
            b.box(-0.45, -0.95, 545.7, 0.45, 0.3, 549.2, W)
    pinnacle(b, -10.1, 16.35 * s, b.pick(549.1, 549.1, 546), 555.65 if s > 0 else 555.35, 0.75, 2, far=True, share=0.6)


def portal_far(b):
    with b.part('portal'):
        for y in (1.15, -1.15):
            b.box(-7.3, y - 0.75, 534.8, -7.0, y + 0.75, 539.3, 'wood-dark')


def portal(b):
    """Inside the middle porch: two doors under depressed arches, the tympanum, the ring of figures; simple doors in the others."""
    x = -7.05
    F = lambda pts, d, m, t=0: b.face([(x - d, y, z) for y, z in pts], m, tone=t)
    with b.part('portal'):
        arch = lambda w, zs, r, n=5: [
            (w * math.cos(math.pi / 2 * i / n) ** 0.85 if i < n else 0, zs + r * math.sin(math.pi / 2 * i / n))
            for i in range(n + 1)
        ]
        ring = lambda w, zs, r, z0: [
            (-w, z0),
            *[(-u, z) for u, z in arch(w, zs, r)][:-1],
            *arch(w, zs, r)[::-1],
            (w, z0),
        ]
        for w, zs, r, d in ((3.6, 541.2, 5.0, 0.1), (2.85, 541.0, 4.0, 0.0)):  # the splay in steps
            o, i = ring(w, zs, r, 534.6), ring(w - 0.35, zs, r - 0.45, 534.6)
            for k in range(len(o) - 1):
                b.add(
                    [
                        (x - 0.9 + d * -4 + 0.4, *o[k]),
                        (x - 0.5 - d * 4 + 0.0, *o[k + 1]),
                        (x - 0.5 - d * 4, *i[k + 1]),
                        (x - 0.5 - d * 4, *i[k]),
                    ],
                    [(0, 1, 2), (0, 2, 3)],
                    W,
                )
                b.add(
                    [(x - 0.5 - d * 4, *i[k]), (x - 0.5 - d * 4, *i[k + 1]), (x + 0.05, *i[k + 1]), (x + 0.05, *i[k])],
                    [(0, 1, 2), (0, 2, 3)],
                    W,
                    tone=-10,
                )
        F(ring(2.5, 540.6, 3.4, 540.3), 0.12, W, 12)
        for i, (z, n) in enumerate(((540.45, 7), (541.7, 5))):
            for k in range(n):
                b.box(
                    x - 0.45,
                    -2.1 + 4.2 * (k + 0.5) / n * (1 - i * 0.0) - 0.12,
                    z,
                    x + 0.05,
                    -2.1 + 4.2 * (k + 0.5) / n + 0.12,
                    z + 0.75,
                    'limestone',
                    bottom=True,
                )
        b.box(x - 0.55, -2.55, 539.9, x + 0.06, 2.55, 540.35, W, bottom=True)
        for s in (-1, 1):
            q = [
                (s * 1.25 - 0.85, 534.7),
                (s * 1.25 - 0.85, 538.6),
                (s * 1.25 - 0.45, 539.3),
                (s * 1.25 + 0.45, 539.3),
                (s * 1.25 + 0.85, 538.6),
                (s * 1.25 + 0.85, 534.7),
            ]
            F(q, 0.1, 'wood-dark')
            for k in range(2):
                b.lathe(
                    x - 0.75 - 0.9 * k,
                    s * (2.95 + 0.28 * k),
                    [(0.26, 537.0), (0.2, 537.8), (0.28, 538.3), (0.1, 538.5), (0.13, 538.7), (0, 538.85)],
                    'limestone',
                    6,
                )
                b.box(
                    x - 1.0 - 0.9 * k,
                    s * (2.95 + 0.28 * k) - 0.25,
                    534.6,
                    x - 0.5 - 0.9 * k,
                    s * (2.95 + 0.28 * k) + 0.25,
                    537.0,
                    W,
                )
        b.box(x - 0.7, -0.28, 534.6, x + 0.06, 0.28, 537.2, W)
        b.lathe(
            x - 0.45,
            0,
            [(0.3, 537.2), (0.22, 538.1), (0.32, 538.6), (0.12, 538.85), (0.15, 539.05), (0, 539.25)],
            'gold',
            6,
        )
        for s in (-1, 1):
            y = s * 11.6 + 0.0
            q = [
                (y - 1.0, 534.7),
                (y - 1.0, 538.3),
                (y - 0.6, 539.0),
                (y + 0.6, 539.0),
                (y + 1.0, 538.3),
                (y + 1.0, 534.7),
            ]
            b.face([(-7.3, v, z) for v, z in q], 'wood-dark')
            o = [
                (y - 1.9, 534.7),
                (y - 1.9, 539.6),
                (y - 1.2, 541.6),
                (y, 543.0),
                (y + 1.2, 541.6),
                (y + 1.9, 539.6),
                (y + 1.9, 534.7),
            ]
            i = [
                (y - 1.35, 534.7),
                (y - 1.35, 539.4),
                (y - 0.85, 541.0),
                (y, 542.0),
                (y + 0.85, 541.0),
                (y + 1.35, 539.4),
                (y + 1.35, 534.7),
            ]
            for k in range(6):
                b.add(
                    [(-7.75, *o[k]), (-7.75, *o[k + 1]), (-7.75, *i[k + 1]), (-7.75, *i[k])], [(0, 1, 2), (0, 2, 3)], W
                )
                b.add(
                    [(-7.75, *i[k]), (-7.75, *i[k + 1]), (-7.1, *i[k + 1]), (-7.1, *i[k])],
                    [(0, 1, 2), (0, 2, 3)],
                    W,
                    tone=-10,
                )
                b.add([(-7.75, *o[k]), (-7.1, *o[k]), (-7.1, *o[k + 1]), (-7.75, *o[k + 1])], [(0, 1, 2), (0, 2, 3)], W)


# --- the tower


def tower(b):
    H1, H2 = 6.75, 6.15
    with b.part('tower'):
        sq = rect(-H1, -H1, H1, H1)
        up = rect(-H2, -H2, H2, H2)
        for i in range(4):  # south, east, north, west
            a, c = sq[i], sq[(i + 1) % 4]
            e = i == 1
            z0 = 545.0 if not e else 555.0
            gothic(
                b,
                a,
                c,
                z0,
                563.4,
                W,
                [] if e else [(window(H1, 551.9 if i == 3 else 553.4, 2.7, 5.5 if i == 3 else 4.2, 0.7), 4, 3)],
            )
            if not e:
                ogee(b, a, c, H1)
            a, c = up[i], up[(i + 1) % 4]
            gothic(b, a, c, 563.0, 581.0, W, [(window(H2, 565.3, 2.5, 11.3, 0.7, 2.3, glass='dark'), 3, 1, (571.4,))])
            P, l = b.on_wall(a, c)
            if b.lod == 0:
                arcade(b, P, l)
        g = rect(-7.75, -7.3, 7.3, 7.3)
        b.lod == 2 and b.flat(sq, 563.4, LEAD)
        b.lod == 1 and b.box(-7.7, -7.25, 562.8, 7.25, 7.25, 564.05, W, bottom=True)
        b.lod or b.sweep(g, [(-1.2, 562.7), (-0.5, 562.95), (0.0, 563.5), (0.05, 563.95), (-1.4, 564.05)], W)
        pierced(b, offset(g, -0.12), 563.95, 565.15, 0.22, closed=True, step=1.05, inside=False)
        p = rect(-7.0, -7.0, 7.0, 7.0)
        (
            b.sweep(p, [(-0.9, 580.1), (-0.45, 580.5), (0.0, 580.9), (0.05, 581.2), (-0.4, 581.25)], W),
            b.flat(rect(-6.9, -6.9, 6.9, 6.9), 581.22, LEAD),
        ) if b.lod == 0 else b.box(-6.95, -6.95, 580.4, 6.95, 6.95, 581.22, W, bottom=True)
        pierced(b, offset(p, -0.12), 581.15, 582.3, 0.24, closed=True, step=1.1, inside=True)
    with b.part('tower buttresses'):
        for t in (0, 90, 180, 270):
            for s in (-1, 1):
                with b.at(turn=t):
                    stack(b, s * 6.35, low=t != 90)
    with b.part('stair turrets'):
        for s in (-1, 1):
            turret(b, -4.25, s * 7.95, 1.32, 548.0, 584.2, 587.75, 6, 3.9, 551.5)


def ogee(b, a, c, m):
    """The gable in an S-curve over the lower window, with its flower, and the thin shafts beside it."""
    if b.lod:
        return
    P, l = b.on_wall(a, c)
    q = [(1.95, 556.2), (1.75, 557.1), (1.25, 557.95), (0.65, 558.7), (0.22, 559.7), (0.0, 560.9)]
    for s in (-1, 1):
        for (u, z), (v, w) in zip(q, q[1:]):
            b.beam(
                P(m + s * u, z, 0.12),
                P(m + s * v, w, 0.12),
                0.3,
                0.26,
                W,
                up=np_sub(P(0, 0, 1), P(0, 0, 0)),
                caps=False,
            )
        for u in (1.95, 4.4):
            b._block(P, m + s * u - 0.1, m + s * u + 0.1, 552.5 if u < 3 else 558.6, 562.4, 0.16, W)
        b.beam(P(m + s * 1.95, 556.4, 0.1), P(m + s * 3.2, 557.6, 0.1), 0.2, 0.2, W, caps=False)
        b.beam(P(m + s * 3.2, 557.6, 0.1), P(m + s * 4.4, 559.2, 0.1), 0.2, 0.2, W, caps=False)
    b._block(P, m - 0.12, m + 0.12, 560.6, 562.6, 0.3, W)
    b._block(P, m - 0.4, m + 0.4, 561.9, 562.25, 0.4, W)


def np_sub(p, q):
    return tuple(x - y for x, y in zip(p, q))


def arcade(b, P, l):
    """Three wide arches on consoles under the platform."""
    n = 5
    m = l / 2
    for k in (-1, 0, 1):
        c = m + k * 3.74
        arc = [(c - 1.88 + 3.76 * i / n, 577.7 + 2.75 * math.sin(math.pi * i / n) ** 0.75) for i in range(n + 1)]
        for (u, z), (v, w) in zip(arc, arc[1:]):
            b.add(
                [P(u, z, 0.5), P(v, w, 0.5), P(v, 580.5, 0.5), P(u, 580.5, 0.5), P(u, z, 0), P(v, w, 0)],
                [(0, 1, 2), (0, 2, 3), (4, 5, 1), (4, 1, 0)],
                W,
            )
    for k in (-0.5, 0.5):
        u = m + k * 3.74
        b.add(
            [
                P(u - 0.32, 577.7, 0.5),
                P(u + 0.32, 577.7, 0.5),
                P(u, 576.4, 0.0),
                P(u - 0.32, 577.7, 0),
                P(u + 0.32, 577.7, 0),
            ],
            [(0, 2, 1), (3, 2, 0), (1, 2, 4), (0, 1, 4), (0, 4, 3)],
            W,
        )


def stack(b, x, low=True):
    """One of the eight buttresses of the tower, standing out to −y at x: every stage steps back behind a pinnacle."""
    k = 0.72
    st = [
        (-9.45, 558.6, 559.3),
        (-8.75, 563.0, 563.6),
        (-8.05, 568.0, 568.6),
        (-7.4, 576.2, 576.9),
        (-7.0, 580.6, 580.9),
    ]
    st = [(-10.35, 555.2, 556.0), *st] if low else st
    if b.lod == 2:
        fin(b, x - k, x + k, -6.0, 546, -10.6, 580.9)
        return
    if b.lod:
        st = [(-9.9, 556.6, 558.6), (-8.5, 565.5, 568.0), (-7.2, 580.3, 580.9)]
    steps(b, x - k, x + k, -6.0, 545.0 if low else 552.0, st)
    for y, z, h, w, n in ((-9.75, 560.1, 5.2, 0.62, 1), (-9.0, 564.7, 6.2, 0.6, 1), (-8.3, 569.2, 5.6, 0.55, 1))[
        : b.pick(3, 1)
    ]:
        pinnacle(b, x, y, z - h, z, w, n, share=0.6)
    b.lod or b.box(x - k - 0.05, -7.85, 576.0, x + k + 0.05, -6.0, 576.8, W, bottom=True)


def turret(b, x, y, r, z0, z1, top, n, floor, first, phase=0.0, slit=False):
    """A stair turret, all windows and mullions, with its spirelet."""
    p = circle(x, y, r, n, phase)
    if b.lod == 2 and x > 0:
        t = math.atan2(y, x)
        q = [
            (x + r * 1.15 * math.cos(t + a), y + r * 1.15 * math.sin(t + a))
            for a in (0, math.tau / 3, math.tau * 2 / 3)
        ]
        b.prism(q, z0, z1, W, top=False)
        b.pyramid(q, z1, top, W)
        return
    if b.lod == 2:
        q = rect(x - r * 0.9, y - r * 0.9, x + r * 0.9, y + r * 0.9)
        b.prism(q, z0, z1, W, top=False)
        b.pyramid(q, z1, top, W)
        return
    b.prism(p, z0, z1, W, top=False)
    b.lod or b.sweep(p, [(-0.05, z1 - 0.3), (0.16, z1 - 0.12), (0.18, z1 + 0.05), (-0.05, z1 + 0.15)], W, least=0.1)
    b.rings(
        [
            [(x + (u - x) * s, y + (v - y) * s, z) for u, v in p]
            for s, z in (
                (1.1, z1 + 0.02),
                (0.55, z1 + (top - z1) * 0.22),
                (0.16, z1 + (top - z1) * 0.55),
                (0.1, top - 0.7),
                (0.34, top - 0.45),
                (0.1, top - 0.2),
                (0.04, top),
            )
        ][:: b.pick(1, 6)],
        W,
        cap1=W,
    )
    m = int((z1 - 0.4 - first) / floor)
    for i in range(n):
        P, l = b.on_wall(p[i], p[(i + 1) % n])
        for j in range(m):
            z = first + floor * j
            if b.lod == 1:
                if j == 0:
                    b.face(
                        [
                            P(l * 0.3, first, 0.03),
                            P(l * 0.7, first, 0.03),
                            P(l * 0.7, first + floor * m - 0.4, 0.03),
                            P(l * 0.3, first + floor * m - 0.4, 0.03),
                        ],
                        'glass',
                        tone=70,
                    )
                continue
            for u, w in ((0.5, 0.11),) if slit else ((0.5, 0.3),):
                b.face(
                    [
                        P(l * (u + d * w), h, 0.02)
                        for d, h in ((-1, z + 0.15), (1, z + 0.15), (1, z + floor - 0.45), (-1, z + floor - 0.45))
                    ],
                    'dark' if slit else 'glass',
                )
    if b.lod == 0:
        for j in range(0, m + 1, 2):
            b.sweep(
                p,
                [(-0.02, first + floor * j - 0.2), (0.1, first + floor * j - 0.1), (-0.02, first + floor * j + 0.02)],
                W,
                least=0,
            )


OCT = ngon(0, 0, 11.2)


def octagon(b):
    with b.part('octagon'):
        p = OCT
        z0, z1 = 581.0, b.pick(600.2, 600.2, 600.45)
        for i in range(8):
            a, c = p[i], p[(i + 1) % 8]
            l = math.dist(a, c)
            low = window(l / 2, 583.7, 2.35, 4.95, 0.45, 1.0, 'segment')
            high = window(l / 2, 590.8, 2.4, 8.0, 0.6, 1.9, glass='dark')
            gothic(b, a, c, z0, z1, W, [(low, 3, 0), (high, 3, 1, (591.9,))])
        b.sweep(p, [(-0.05, 589.9), (0.2, 590.0), (0.2, 590.2), (-0.05, 590.35)], W, least=0.1)
        b.sweep(p, [(-0.05, 599.3), (0.15, 599.5), (0.4, 600.1), (0.45, 600.4), (-0.9, 600.5)], W)
        pierced(b, offset(p, 0.32), 600.35, 601.7, 0.22, closed=True, step=1.05)
        b.flat(p, 600.45, LEAD)
        for i in range(8):
            x, y = p[i]
            r = math.hypot(x, y)
            t = math.degrees(math.atan2(y, x))
            mx, my = (p[i][0] + p[(i + 1) % 8][0]) / 2 * 1.055, (p[i][1] + p[(i + 1) % 8][1]) / 2 * 1.055
            if b.lod == 2:
                continue
            with b.at(turn=t):
                b.lod or b.box(r - 0.25, -0.24, 581.0, r + 0.2, 0.24, 600.2, W, top=False)
                pinnacle(b, r + 0.1, 0, b.pick(598.2, 594, 594), 603.65, 0.45, 1)
            if b.lod == 0:
                P, l = b.on_wall(p[i], p[(i + 1) % 8])
                b.hull(
                    [P(l / 2 + u, z, d) for d in (0.42, 0.5) for u, z in ((-0.85, 601.0), (0.85, 601.0), (0, 602.4))], W
                )
    with b.part('eastern stairs'):
        for s in (-1, 1):
            turret(b, 4.75, s * 4.7, 1.32, 581.0, 603.3, 606.5 if s > 0 else 606.3, 6, 2.36, 584.2, 0.0, True)
    with b.part('clusters'):
        for s in (-1, 1):
            x, y = -4.55, s * 4.55
            with b.at(x, y, turn=45):
                if b.lod == 2:
                    continue
                b.box(-0.85, -0.85, 581.0, 0.85, 0.85, 586.0, W)
                pinnacle(b, 0, 0, 585.8, 601.95, 0.8, 3, share=0.3)
                for u, v in ((-0.7, -0.7), (0.7, -0.7), (0.7, 0.7), (-0.7, 0.7)):
                    pinnacle(b, u, v, 585.8, 590.6, 0.5, share=0.6)
                    b.lod or pinnacle(b, u * 0.75, v * 0.75, 589.0, 595.0, 0.36, share=0.6)


PROFILE = [(4.85, 600.6), (4.0, 605.5), (2.55, 613.5), (1.55, 619.6), (0.95, 624.6), (0.55, 631.0), (0.06, 635.42)]


def radius(z):
    for (r0, z0), (r1, z1) in zip(PROFILE, PROFILE[1:]):
        if z <= z1:
            return r0 + (r1 - r0) * (z - z0) / (z1 - z0)
    return PROFILE[-1][0]


def spire(b):
    """The openwork spire: eight ribs, four rows of traceried openings one can see through, a crown, two flowers."""
    with b.part('spire'):
        ring = lambda z, k=1.0: circle(0, 0, radius(z) * k, 8, math.pi / 8)
        if b.lod:
            b.rings(
                [
                    [(x, y, z) for x, y in ring(z)]
                    for z in ((600.45, 614.5, 635.4) if b.lod == 2 else (600.6, 605.5, 613.5, 619.6, 624.6, 631.5))
                ],
                W,
                cap1=W if b.lod == 1 else None,
            )
        tiers = [(602.3, 605.75), (606.15, 609.3), (609.65, 612.6), (612.95, 615.6), (615.95, 618.2)]
        for i in range(8 if b.lod < 2 else 0):
            c0, c1 = (lambda z, k=1.0, i=i: ring(z, k)[i]), (lambda z, k=1.0, i=i: ring(z, k)[(i + 1) % 8])
            at = lambda t, z, k: (*((c0(z, k)[j] + (c1(z, k)[j] - c0(z, k)[j]) * t) for j in range(2)), z)
            if b.lod == 1:
                for z0, z1 in tiers[:4]:
                    b.face(
                        [at(t, z, 1.015) for t, z in ((0.22, z0), (0.78, z0), (0.66, z1), (0.34, z1))], 'dark', tone=30
                    )
                continue
            for lo, hi, row in (
                (600.6, 605.95, tiers[:1]),
                (605.95, 609.5, tiers[1:2]),
                (609.5, 612.8, tiers[2:3]),
                (612.8, 615.8, tiers[3:4]),
                (615.8, 619.6, tiers[4:]),
                (619.6, 624.6, []),
                (624.6, 631.5, []),
            ):
                holes = []
                for z0, z1 in row:
                    m = 0.07 if z0 < 612 else 0.09
                    holes = [
                        [(0.17, z0), (0.5 - m, z0), (0.5 - m, z1 - 0.75), (0.36, z1 - 0.35), (0.17, z1 - 1.1)],
                        [(0.5 + m, z0), (0.83, z0), (0.83, z1 - 1.1), (0.64, z1 - 0.35), (0.5 + m, z1 - 0.75)],
                    ]
                if row and row[0][0] > 612:
                    holes = [[(0.3, z0), (0.7, z0), (0.7, z1 - 0.7), (0.5, z1), (0.3, z1 - 0.7)]]
                out = [(0, lo), (1, lo), (1, hi), (0, hi)]
                b.face([at(t, z, 1) for t, z in out], W, [[at(t, z, 1) for t, z in h] for h in holes])
                if not row:
                    continue
                kk = lambda z: 1 - 0.24 / radius(z)
                b.face(
                    [at(t, z, kk(z)) for t, z in out][::-1],
                    W,
                    [[at(t, z, kk(z)) for t, z in h] for h in holes],
                    tone=-14,
                )
                for h in holes:
                    for (t, z), (u, w) in zip(h, h[1:] + h[:1]):
                        b.face([at(t, z, 1), at(t, z, kk(z)), at(u, w, kk(w)), at(u, w, 1)][::-1], W, tone=-8)
            x, y = math.cos(math.pi / 8 + math.tau * i / 8), math.sin(math.pi / 8 + math.tau * i / 8)
            pts = [(x * (r + 0.02), y * (r + 0.02), z) for r, z in PROFILE[:-1]]
            b.seam(pts, 0.42, 0.3, W, lambda p: (p[0], p[1], 0.6), sink=0.16)
            for z in (604.1, 606.2, 608.3, 610.4, 612.4, 614.4, 616.4, 623.4, 627.1):  # crockets on the ribs
                r = radius(z) + 0.15
                o = 0.8 if z < 618 else 0.42
                s = 0.2 if z < 618 else 0.14
                b.hull(
                    [(x * r + a * s * -y, y * r + a * s * x, z + d) for a, d in ((-1, -0.25), (1, -0.25), (0, 0.4))]
                    + [(x * (r + o) + a * s * -y, y * (r + o) + a * s * x, z + 0.3) for a in (-1, 1)],
                    W,
                )
        if b.lod == 1:
            b.lathe(0, 0, [(1.5, 618.7), (2.1, 620.2), (1.2, 621)], W, 8)
        if b.lod == 0:  # the crown half way up its closed part
            q = lambda s: circle(0, 0, s, 8, math.pi / 8)
            b.rings(
                [
                    [(x, y, z) for x, y in q(s)]
                    for s, z in ((1.5, 618.7), (2.05, 619.5), (2.1, 620.6), (1.75, 620.6), (1.5, 619.8))
                ],
                W,
            )
        if b.lod == 0:
            b.lathe(
                0,
                0,
                [
                    (0.5, 629.0),
                    (0.62, 629.6),
                    (1.0, 630.0),
                    (0.75, 630.7),
                    (0.42, 631.1),
                    (0.34, 632.2),
                    (0.75, 632.6),
                    (0.62, 633.1),
                    (0.25, 633.4),
                    (0.2, 634.4),
                    (0.42, 634.8),
                    (0.3, 635.2),
                    (0, 635.42),
                ],
                W,
                8,
                30,
            )
        if b.lod == 0:
            for i in range(8):
                t = math.tau * (i + 0.5) / 8
                x, y = math.cos(t), math.sin(t)
                b.hull(
                    [
                        (x * r - a * y * w, y * r + a * x * w, z)
                        for r, z, w in ((0.6, 630.0, 0.28), (0.6, 630.8, 0.15), (1.8, 630.15, 0.3), (1.75, 630.6, 0.3))
                        for a in (-1, 1)
                    ],
                    W,
                )
                i % 2 or b.hull(
                    [
                        (x * r - a * y * w, y * r + a * x * w, z)
                        for r, z, w in ((0.3, 632.5, 0.2), (0.3, 633.1, 0.12), (1.12, 632.6, 0.2), (1.08, 633.0, 0.2))
                        for a in (-1, 1)
                    ],
                    W,
                )
        elif b.lod == 1:
            b.lathe(0, 0, [(0.55, 631.0), (0.5, 633.0), (0, 635.42)], W, b.pick(8, 6, 4))
            b.lathe(0, 0, [(0.5, 629.8), (1.7, 630.2), (0.5, 630.8)], W, 8)
