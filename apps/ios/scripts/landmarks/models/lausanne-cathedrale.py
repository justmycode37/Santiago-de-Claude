"""Cathédrale Notre-Dame, Lausanne (1170 – 1235; Montfalcon's portal 1515; crossing spire by Viollet-le-Duc, 1873 – 1876; bell tower's top 1881, as rebuilt).

Measured: swissSURFACE3D of 2025 (416,000 points: every wall, buttress, roof and spire was read off sections through it), swissBUILDINGS3D (what it replaces). Read off photos solved against the scan
(views/lausanne-cathedrale.json): windows, rose, arcades, porch. All on Wikimedia Commons; addresses, authors and licences in the views file. Only looked at: photos of the north side, the west portal, the choir and
the roofs in "Category:Cathédrale de Lausanne" and its sub-categories.
Frame: x along the nave to the choir (about east), y to the north, origin under the crossing spire. Heights: square 524.5 (south-east) to 526.7 (north-west), aisles' eaves 535.6, nave's eaves 545.8 and ridge 553.7,
crossing tower 557.4, its spire 596 (ball 597.7), bell tower's gallery 571, its tip 589.7.
Not seen in any photo: the lower north front of the transept behind the trees (its rows of windows from one oblique photo), the foot of the choir behind the house to the east.
Left out: figures and foliage of the portals, ornament of the cornices, crockets, gargoyles, down-pipes, the crates and scaffold of the restoration."""

import math
from kit import build as kit
from kit.build import Opening as O, rect, ngon, circle, offset
from shapely.geometry import Polygon
from shapely.geometry.polygon import orient
from shapely.ops import unary_union

M, R, TILE, OLD, SLATE, LEAD, DARK = 'molasse', 'molasse-rustic', 'tile', 'tile-brown', 'slate', 'zinc', 'dark'
Z0 = 523.6
_26 = 'the scan did catch this thin tip, but its points are sorted under class 26, which the check does not read: '
_at = lambda x, y, r=0.9: [(x - r, y - r), (x + r, y - r), (x + r, y + r), (x - r, y + r)]
IGNORE = [
    (_at(0.1, 0), 594.1, 600, _26 + 'plate at 596.05 and ball at 597.8 on the spire, as in the photo'),
    (_at(9.15, -14.45), 560.3, 565, _26 + 'up to 563.3'),
    (_at(9.15, 14.55), 560.1, 565, _26 + 'up to 562.2'),
    (_at(0.2, 13.8), 553.5, 557, _26 + 'up to 555.6'),
    (_at(-40.6, -13.1), 550.2, 553, _26 + 'up to 551.6'),
]
FLYERS = (-35.3, -29.2, -23.2, -17.5, -11.6)
BAYS = (-37.0, -32.25, -26.2, -20.35, -14.55, -9.9)
APSE = (13.3, 0.0)
TURNS = (-90, -62, -35, -8, 19, 46, 71, 90)


def build(b):
    if b.lod == 2:
        return far(b)
    nave(b)
    crossing(b)
    transept(b)
    choir(b)
    porch(b)
    belltower(b)
    west(b)
    for m in (False, True):
        with b.at(turn=180, mirror=True) if m else b.at():
            side(b, m)  # built at the south; the north is its picture


# --- small pieces


def few(q, n):
    """The opening q with a head of n pieces."""
    f = q.outline
    q.outline = lambda grow=0.0, n=n, drop=None: f(grow, n, drop)
    return q


def order(u, z, w, h, W, H, drop=0.35, shape='arch', depth=0.75, plate=0.32, **k):
    """A window inside a wider, round-headed or pointed recess, as all of them are here."""
    return few(O(u, z - drop, W, H, shape, depth, lights=[few(O(u, z, w, h, shape), 4)], plate=plate, **k), 6)


def steps(b, x0, x1, back, z0, stages, foot=None, mat=M):
    """A buttress standing out to −y: stages of (front y, its top, top of the slope behind it), in one piece. foot: closed at the back from this height up."""
    if foot:
        b.face([(x1, back, foot), (x0, back, foot), (x0, back, stages[-1][2]), (x1, back, stages[-1][2])], mat)
    if b.lod:
        stages = [
            s for i, s in enumerate(stages) if i == len(stages) - 1 or abs(s[0] - stages[i + 1][0]) > 0.6
        ] or stages[-1:]
    if z0 <= Z0:
        z0 -= 0.3
    stages = [s for s in stages if s[1] > z0]
    p = [(back, z0), (stages[0][0], z0)]
    for i, (y, z, s) in enumerate(stages):
        p += [(y, z), (stages[i + 1][0] if i + 1 < len(stages) else back, s)]
    slab(b, x0, x1, p, mat, back=False)


def slab(b, x0, x1, p, mat=M, back=True):
    """A plate between x0 and x1 with the outline p, [(y, z)] clockwise seen from the east (first edge along the foot); back: the last edge too."""
    p = p[::-1]
    b.face([(x1, y, z) for y, z in p], mat)
    b.face([(x0, y, z) for y, z in p[::-1]], mat)
    n = len(p)
    for i in range(n):
        (y, z), (v, w) = p[i], p[(i + 1) % n]
        if i == n - 1 and not back:
            continue
        b.face([(x0, y, z), (x0, v, w), (x1, v, w), (x1, y, z)], mat)


def saddle(b, x0, x1, y0, y1, z, h, mat=M, over=0.0):
    """A small gabled cap with its ridge along y."""
    x = (x0 + x1) / 2
    x0 -= over
    x1 += over
    b.face([(x0, y0, z), (x1, y0, z), (x, y0, z + h)], mat)
    b.face([(x1, y1, z), (x0, y1, z), (x, y1, z + h)], mat)
    b.face([(x1, y0, z), (x1, y1, z), (x, y1, z + h), (x, y0, z + h)], mat)
    b.face([(x0, y1, z), (x0, y0, z), (x, y0, z + h), (x, y1, z + h)], mat)


def colonnette(b, x, y, z0, z1, r, n=5, top=None):
    if b.lod == 0:
        b.lathe(
            x,
            y,
            [(r * 1.25, z0), (r * 0.95, z1 - r * 2.4), (top or r * 1.8, z1), *([] if top else [(0, z1 + 0.02)])],
            M,
            n if r > 0.15 else 4,
        )


def darks(b, P, arches, z0, spring):
    """An arcade from further away: dark arches on a plain wall."""
    for u, w, k in arches:
        b.face(
            [
                P(u - w / 2, z0, 0.05),
                P(u + w / 2, z0, 0.05),
                P(u + w / 2, spring, 0.05),
                P(u, k, 0.05),
                P(u - w / 2, spring, 0.05),
            ],
            DARK,
        )


def arcade(
    b,
    a,
    c,
    z0,
    spring,
    z1,
    arches,
    t=0.6,
    r=0.16,
    mat=M,
    foot=0.0,
    thin=0.75,
    inner=True,
    gable=None,
    cut=(0.0, 0.0),
    low=None,
):
    """An open arcade from a to c: arches (u, width, crown), columns in the narrow gaps between them, piers in the wide ones. cut: how much the inner face is shorter at either end (mitred corners). foot: parapet or sill below z0's openings."""
    P, l = b.on_wall(a, c)
    if b.lod:
        b.wall(a, c, z0, z1, mat, (), gable)
        return darks(b, P, arches, z0 + foot + 0.1, spring)
    low = low or spring - 0.3
    ops = lambda f, d: [few(O(f(u), low, w, k - low, 'pointed', d, None, rise=k - spring), 5) for u, w, k in arches]
    b.wall(a, c, low, z1, mat, ops(lambda u: u, t), gable)
    i0, i1 = cut[0], l - cut[1]
    k = lambda u: i0 if u < 0.01 else i1 if u > l - 0.01 else u
    if inner:
        b.wall(
            P(i1, 0, -t),
            P(i0, 0, -t),
            low,
            z1,
            mat,
            ops(lambda u: i1 - u, 0),
            [(l - u, z) for u, z in gable[::-1]] if gable else None,
        )
    e = [0.0, *[v for u, w, _ in sorted(arches) for v in (u - w / 2, u + w / 2)], l]
    for u, v in zip(e[::2], e[1::2]):
        if v - u < 0.02:
            continue
        if v - u > thin:
            b.face([P(u, z0, 0), P(v, z0, 0), P(v, low, 0), P(u, low, 0)], mat)
            b.face([P(k(v), z0, -t), P(k(u), z0, -t), P(k(u), low, -t), P(k(v), low, -t)], mat)
            b.face([P(v, z0, 0), P(k(v), z0, -t), P(k(v), low, -t), P(v, low, 0)], mat)
            b.face([P(k(u), z0, -t), P(u, z0, 0), P(u, low, 0), P(k(u), low, -t)], mat)
        else:
            b.face([P(k(u), low, -t), P(k(v), low, -t), P(v, low, 0), P(u, low, 0)], mat)
            x, y, _ = P((u + v) / 2, 0, -t / 2)
            colonnette(b, x, y, z0 + foot, low + 0.02, r, top=min(1.8 * r, (v - u) / 2, t / 2))


def course(b, path, z, out=0.16, h=0.28, closed=False):
    """A string course with a sloping top."""
    if b.lod == 0:
        b.sweep(path, [(-0.05, z - 0.05), (out, z + h * 0.2), (-0.05, z + h)], M, closed)


def spirelet(b, x, y, r, z0, z1, mat, n=8, top=None):
    """A pointed roof on n sides; top: a thin finial up to here."""
    b.lathe(x, y, [(r, z0), (0.05 if top else 0.0, z1)], mat, n, 1, phase=math.pi / n)
    if top and b.lod == 0:
        b.lathe(x, y, [(0.05, z1 - 0.3), (0.05, top - 0.35), (0.13, top - 0.15), (0, top)], LEAD, 4)


def quilt(b, P, q, holes, d0, mat=M):
    """A plate of stone with free holes (polygons in u, z) in front of the glass of q."""
    g = Polygon(q.outline()).difference(unary_union([Polygon(h).buffer(0) for h in holes]))
    for k in g.geoms if hasattr(g, 'geoms') else [g]:
        k = orient(k)
        b.face(
            [P(s, z, d0) for s, z in list(k.exterior.coords)[:-1]],
            mat,
            [[P(s, z, d0) for s, z in list(i.coords)[:-1]] for i in k.interiors],
        )
        for i in k.interiors:
            c = list(i.coords)[:-1]
            for (s, z), (v, w) in zip(c, c[1:] + c[:1]):
                b.face([P(s, z, d0), P(s, z, -q.depth), P(v, w, -q.depth), P(v, w, d0)], mat)


def flower(u, z, r, n, petal=0.36, phase=0.0):
    """The outline of a foil: n round petals of petal·r round a middle."""
    out = []
    m = 3 if n > 4 else 4
    for i in range(n):
        a = phase + 2 * math.pi * i / n
        c, s = u + r * (1 - petal) * math.cos(a), z + r * (1 - petal) * math.sin(a)
        for j in range(m):
            t = a + math.radians(-100 + 200 * j / (m - 1))
            out.append((c + r * petal * math.cos(t), s + r * petal * math.sin(t)))
    return out


def at(ang, r):
    return (APSE[0] + r * math.cos(math.radians(ang)), APSE[1] + r * math.sin(math.radians(ang)))


# --- nave

RIB = [(7.0, 545.72), (6.35, 545.88), (5.0, 547.2), (0.0, 553.72)]


def nave(b):
    with b.part('nave'):
        for s in (1, -1):
            for (y, z), (v, w) in zip(RIB, RIB[1:]):
                q = [(-51.2, -y, z), (-6.3, -y, z), (-6.3, -v, w), (-51.2, -v, w)]
                b.face([(x, s * p, k) for x, p, k in q][::s], TILE)


# --- the sides of the nave: clerestory, aisle, flying buttresses, side turret; built at the south


def side(b, north):
    with b.part('nave walls'):
        a, c = (-51.4, -6.35), (-6.2, -6.35)
        w = [order(x - a[0], 540.2, 0.95, 3.9, 2.3, 5.15, 0.3) for x in (-49.1, -44.9, *BAYS[1:])]
        b.wall(a, c, 536.9, 545.3, M, w)
        b.sweep(
            [a, c],
            [(-0.05, 544.5), (0.16, 544.62), (0.2, 545.2), (0.6, 545.5), (0.66, 545.74), (0.0, 545.86)],
            M,
            closed=False,
        )
        course(b, [(-38.2, -6.35), c], 539.45, 0.14)
    with b.part('aisle'):
        a, c = (-52.3, -12.5), (-6.4, -12.5)
        u = lambda x: x - a[0]
        w = [order(u(x), 530.05, 1.3, 3.95, 2.75, 5.3, 0.35) for x in BAYS if north or not -24 < x < -16.6]
        w[0] = order(u(BAYS[0]), 530.05, 1.0, 3.6, 1.7, 4.6, 0.35)
        w.append(tracery_window(u(-46.6), 529.7, 2.5, 4.6))
        b.wall(a, c, Z0, 535.2, M, w)
        P, _ = b.on_wall(a, c)
        lights(b, P, w[-1])
        b.sweep(
            [a, c],
            [(-0.05, 534.5), (0.1, 534.6), (0.14, 534.95), (0.5, 535.3), (0.55, 535.61), (0.0, 535.7)],
            M,
            closed=False,
        )
        course(b, [a, c], 529.15, 0.2, 0.45)
        b.lod or b.band([a, c], Z0, 526.6, 0.22, R, closed=False)
        # roofs: the long one, and the terrace with its low parapet behind the turret
        b.face([(-38.4, -13.05, 535.6), (-6.4, -13.05, 535.6), (-6.4, -6.3, 538.85), (-38.4, -6.3, 538.85)], TILE)
        b.face([(-52.3, -13.05, 535.45), (-42.8, -13.05, 535.45), (-42.8, -8.75, 537.05), (-52.3, -8.75, 537.05)], OLD)
        b.face([(-52.3, -8.75, 537.0), (-42.8, -8.75, 537.0), (-42.8, -8.35, 538.7), (-52.3, -8.35, 538.7)], M)
        b.face([(-52.3, -8.35, 538.7), (-42.8, -8.35, 538.7), (-42.8, -6.3, 539.0), (-52.3, -6.3, 539.0)], LEAD)
    with b.part('buttresses'):
        for x in FLYERS:
            flyer(b, x, 533 if not north and x in (-23.2, -17.5) else Z0)
    with b.part('side turret'):
        turret(b)


def flyer(b, x, z0=Z0):
    """Buttress of the aisle, pier and flying arch to the nave's wall."""
    if b.lod:
        slab(
            b,
            x - 0.86,
            x + 0.86,
            [(-12.3, z0), (-14.5, z0), (-14.3, 534.4), (-13.9, 535.2), (-12.3, 535.2)],
            back=False,
        )
        slab(b, x - 0.46, x + 0.46, [(-10.1, 535.2), (-13.95, 535.2), (-13.95, 541.5), (-13.0, 541.9), (-10.1, 540.8)])
        return slab(b, x - 0.36, x + 0.36, [(-6.3, 542.4), (-10.1, 540.0), (-10.1, 540.8), (-6.3, 544.15)])
    steps(b, x - 0.86, x + 0.86, -12.3, z0, [(-14.5, 530.9, 531.4), (-14.2, 534.3, 534.3)])
    saddle(b, x - 0.86, x + 0.86, -14.2, -12.6, 534.28, 1.0)
    slab(
        b,
        x - 0.46,
        x + 0.46,
        [
            (-10.1, 535.2),
            (-14.05, 534.4),
            (-14.35, 537.5),
            (-13.95, 538.0),
            (-13.95, 541.35),
            (-12.1, 541.35),
            (-12.1, 540.75),
            (-10.1, 540.75),
        ],
    )
    saddle(b, x - 0.46, x + 0.46, -13.95, -12.1, 541.35, 0.65)
    arch = (
        [(-10.1, 538.4), (-9.95, 539.9), (-9.45, 541.1), (-8.55, 542.0), (-7.2, 542.45)]
        if b.lod == 0
        else [(-10.1, 538.8), (-9.3, 541.2), (-7.2, 542.45)]
    )
    slab(b, x - 0.36, x + 0.36, [(-6.3, 542.45), *arch[::-1], (-10.1, 540.72), (-10.95, 540.78), (-6.3, 544.15)])
    if b.lod == 0:
        b.box(x - 0.4, -7.1, 538.0, x + 0.4, -6.3, 542.5, M, top=False)
        b.lathe(x, -13.6, [(0.09, 541.9), (0.26, 542.7), (0, 543.1)], M, 4)


def tracery_window(u, z, w, h):
    return O(u, z, w, h, 'pointed', 0.6, rise=w * 0.8)


def lights(b, P, q, n=3):
    """Mullions and three foils in the head of a pointed window."""
    if b.lod:
        return
    k = 0.12
    w = (q.w - k * (n + 1)) / n
    s = q.z + q.h - q.rise
    holes = []
    for i in range(n):
        u = q.u - q.w / 2 + k + w / 2 + i * (w + k)
        holes.append(
            [(u - w / 2, q.z + 0.05), (u + w / 2, q.z + 0.05), (u + w / 2, s - 0.1), (u, s + 0.4), (u - w / 2, s - 0.1)]
        )
    for u, z in ((-0.42, 0.62), (0.42, 0.62), (0, 1.3)):
        holes.append(circle(q.u + u * w / 0.7, s + z * q.rise / 2.0, 0.27 * w / 0.7, 6))
    quilt(b, P, q, holes, -0.35)


def turret(b):
    """The square turret over the wide bay, with its open storey and stone roof, and the passage from the nave."""
    x0, x1, y0, y1 = -42.85, -38.35, -15.1, -11.0
    X, Y = -40.6, -13.1
    w = [
        O(2.25, 536.2, 0.5, 1.7, 'rect', 0.35),
        O(2.25, 532.2, 1.1, 1.9, 'arch', 0.4, M),
        O(2.25, 528.6, 1.1, 1.9, 'arch', 0.4, M),
    ]
    b.wall((x0, y0), (x1, y0), Z0, 539.3, M, () if b.lod else w)
    b.wall((x1, y0), (x1, -6.3), Z0, 539.3, M)
    b.wall((x0, -6.3), (x0, y0), Z0, 539.3, M)
    b.band([(x0, -6.3), (x0, y0), (x1, y0), (x1, -6.3)], Z0, 526.4, 0.25, R, closed=False)
    b.sweep(
        [(x0, -11), (x0, y0), (x1, y0), (x1, -11)],
        [(-0.05, 539.0), (0.25, 539.15), (0.25, 539.35), (-0.45, 539.85)],
        M,
        closed=False,
    )
    b.flat(rect(x0 + 0.4, y0 + 0.4, x1 - 0.4, y1), 539.84, M)
    # the passage: shoulders beside a narrower wall with a low lead roof
    for s, e in ((x0, -41.75), (-39.45, x1)):
        b.face([(s, -11.3, 541.6), (e, -11.3, 541.6), (e, -6.3, 540.0), (s, -6.3, 540.0)], LEAD)
    b.face([(x0, -11.3, 539.2), (x1, -11.3, 539.2), (x1, -11.3, 541.6), (x0, -11.3, 541.6)], M)
    for x, k in ((x0, -1), (x1, 1)):
        b.face([(x, -11.3, 539.2), (x, -6.3, 539.2), (x, -6.3, 540.0), (x, -11.3, 541.6)][::k], M)
    b.box(-41.75, -11.6, 539.5, -39.45, -6.3, 545.05, M, top=False)
    b.lod == 0 and b.box(-41.95, -11.6, 544.75, -39.25, -6.3, 545.06, M, bottom=True)
    saddle(b, -41.85, -39.35, -11.7, -6.2, 545.05, 0.42, LEAD)
    # the open storey round an eight-sided core
    core = ngon(X, Y, 3.0)
    h = 2.12
    k = h - 0.12
    zc = 539.8
    if b.lod == 0:
        b.prism(core, zc, 543.4, M, top=False)
        for i in range(8):
            P, l = b.on_wall(core[i], core[(i + 1) % 8])
            if P(l / 2, 0)[1] < Y + 0.9:
                b.face(
                    [
                        P(l / 2 + u, z, 0.02)
                        for u, z in ((-0.15, 540.6), (0.15, 540.6), (0.15, 542.1), (0, 542.25), (-0.15, 542.1))
                    ],
                    'glass',
                )
    q = [(X - h, y1 + 0.02), (X - h, Y - h), (X + h, Y - h), (X + h, y1 + 0.02)]
    for a, c in zip(q, q[1:]):
        l = math.dist(a, c)
        lo, hi = 0.38 if a[1] < y1 else 0.1, l - (0.38 if c[1] < y1 else 0.1)
        w = (hi - lo - 0.6) / 3
        arcade(
            b,
            a,
            c,
            539.8,
            542.0,
            543.3,
            [(lo + w / 2 + (w + 0.3) * j, w, 542.85) for j in range(3)],
            0.34,
            0.12,
            thin=0.5,
            cut=(0.34 if a[1] < y1 else 0, 0.34 if c[1] < y1 else 0),
        )
    b.lod or b.flat(rect(X - h, Y - h, X + h, y1), 543.25, M, up=False)
    if b.lod == 0:
        for x in (X - h, X + h - 0.34):
            b.face(
                [
                    (x + 0.34, y1 + 0.02, 539.8),
                    (x, y1 + 0.02, 539.8),
                    (x, y1 + 0.02, 543.3),
                    (x + 0.34, y1 + 0.02, 543.3),
                ],
                M,
            )
        b.face(
            [
                (X + h, y1 + 0.02, 543.2),
                (X - h, y1 + 0.02, 543.2),
                (X - h, y1 + 0.02, 543.57),
                (X + h, y1 + 0.02, 543.57),
            ],
            M,
        )
    b.sweep(
        [*q, (X + h, Y + h), (X - h, Y + h)][:4],
        [(-0.05, 543.1), (0.18, 543.25), (0.2, 543.5), (-0.3, 543.7)],
        M,
        closed=False,
    )
    # the stone roof: sloping foot, eight-sided drum whose slanting sides rise into the edges of the spire
    r = 1.8
    d = r * math.tan(math.pi / 8)
    f = h + 0.1
    B = [(X + f * i, Y + f * j, 543.55) for i, j in ((-1, -1), (1, -1), (1, 1), (-1, 1))]
    G = [
        [(X + u, Y + v, z) for u, v in ((-d, -r), (d, -r), (r, -d), (r, d), (d, r), (-d, r), (-r, d), (-r, -d))]
        for z in (544.6, 545.9)
    ]
    T = (X, Y, 550.15)
    z = 547.15
    e = (r + d) / 2
    C = [(X + i * e, Y + j * e, z) for i, j in ((-1, -1), (1, -1), (1, 1), (-1, 1))]
    for i in range(4):
        p, q0, q1, s0, s1 = B[i], G[0][2 * i], G[0][2 * i + 1], G[1][2 * i], G[1][2 * i + 1]
        n = B[(i + 1) % 4]
        b.face([p, n, q1, q0], M)
        b.face([p, q0, G[0][2 * i - 1]], M)
        b.face([q0, q1, s1, s0], M)
        b.face([G[0][2 * i - 1], q0, s0, C[i], G[1][2 * i - 1]], M)
        b.face([s0, s1, C[(i + 1) % 4], T, C[i]], M)
        if b.lod == 0:
            with b.at(X, Y, turn=90 * i):
                b.face([(-0.62, -2.12, 543.75), (0.62, -2.12, 543.75), (0, -2.12, 545.2)], M)
                b.face([(0.62, -2.12, 543.75), (0.4, -1.75, 544.65), (0, -1.75, 545.2), (0, -2.12, 545.2)], M)
                b.face([(-0.4, -1.75, 544.65), (-0.62, -2.12, 543.75), (0, -2.12, 545.2), (0, -1.75, 545.2)], M)
                b.face([(x, -2.14, z) for x, z in flower(0, 544.2, 0.32, 3, 0.45, math.pi / 2)], DARK)
            with b.at(X, Y, turn=90 * i + 45):
                b.face([(x, -r - 0.02, z) for x, z in flower(0, 546.05, 0.4, 3, 0.45, math.pi / 2)], DARK)
    b.lod or b.lathe(X, Y, [(0.12, 549.9), (0.32, 550.3), (0.1, 550.6), (0.24, 551.3), (0, 551.6)], M, 5)


# --- crossing tower with Viollet-le-Duc's spire


def crossing(b):
    X = 0.15
    h, k = 6.45, 7.05
    with b.part('crossing tower'):
        for i in range(4):
            with b.at(X, 0, turn=90 * i):
                b.wall(
                    (-h, -h),
                    (h, -h),
                    543.5,
                    557.1,
                    M,
                    [order(u, 551.0, 1.45, 4.1, 2.75, 5.0, 0.4, 'pointed', rise=2.2) for u in (h - 2.55, h + 2.55)],
                )
                b.lod or b._block(b.on_wall((-h, -h), (h, -h))[0], h - 0.5, h + 0.5, 549.5, 556.9, 0.35, M)
                b.lod or course(b, [(-h, -h), (h, -h)], 550.3, 0.2, 0.4)
                p = [
                    (-k, -k),
                    (-k + 1.7, -k),
                    (-k + 1.7, -h + 0.1),
                    (-h + 0.1, -h + 0.1),
                    (-h + 0.1, -k + 1.7),
                    (-k, -k + 1.7),
                ]
                b.prism(p if b.lod == 0 else rect(-k, -k, -k + 1.7, -k + 1.7), 543.5, 557.1, M, top=False)
        q = [(X - k, -k), (X + k, -k), (X + k, k), (X - k, k)]
        b.sweep(q, [(-0.6, 556.85), (0.05, 556.95), (0.3, 557.25), (0.3, 557.45), (-0.2, 557.65)], M)
        b.flat(rect(X - k + 0.1, -k + 0.1, X + k - 0.1, k - 0.1), 557.6, M)
    with b.part('crossing arcade'):
        g = 6.6
        b.lod and b.box(X - g, -g, 557.5, X + g, g, 561.0, M)
        for i in range(4):
            with b.at(X, 0, turn=90 * i):
                l = 2 * 5.15
                a, c = (-5.15, -g), (5.15, -g)
                m = 5.15
                small = [(m + s * u, 0.92, 560.75) for s in (-1, 1) for u in (3.05, 4.3)]
                arches = [*small, (m - 1.75, 1.35, 560.9), (m, 1.5, 560.95), (m + 1.75, 1.35, 560.9)]
                if b.lod:
                    darks(b, b.on_wall(a, c)[0], arches, 557.7, 559.95)
                else:
                    arcade(b, a, c, 557.6, 559.95, 561.0, arches, 0.42, 0.14, thin=0.6)
                gablet(b, g)
                b.lod or b.flat(rect(-2.75, -g, 2.75, -g + 0.42), 561.0, M)
                b.lod or b.sweep(
                    [a, (-2.75, -g)],
                    [(-0.45, 560.95), (0.12, 561.0), (0.12, 561.2), (-0.45, 561.25), (-0.45, 560.95)],
                    M,
                    closed=False,
                )
                b.lod or b.sweep(
                    [(2.75, -g), c],
                    [(-0.45, 560.95), (0.12, 561.0), (0.12, 561.2), (-0.45, 561.25), (-0.45, 560.95)],
                    M,
                    closed=False,
                )
                # the corner turret
                t = ngon(-5.95, -5.95, 2.05)
                if b.lod:
                    b.lathe(-5.95, -5.95, [(1.08, 557.6), (1.12, 561.15)], M, 8, 1, phase=math.pi / 8)
                    b.lathe(-5.95, -5.95, [(1.12, 561.15), (0, 567.4)], SLATE, 8, 1, phase=math.pi / 8)
                    continue
                b.prism(t, 557.6, 561.0, M, top=False)
                if b.lod == 0:
                    for j in range(8):
                        P, w = b.on_wall(t[j], t[(j + 1) % 8])
                        x, y, _ = P(w / 2, 0)
                        if x < -5.9 or y < -5.9:
                            b.face(
                                [
                                    P(w / 2 + u, z, 0.02)
                                    for u, z in (
                                        (-0.22, 558.3),
                                        (0.22, 558.3),
                                        (0.22, 560.2),
                                        (0, 560.6),
                                        (-0.22, 560.2),
                                    )
                                ],
                                DARK,
                            )
                b.lathe(-5.95, -5.95, [(1.0, 560.85), (1.32, 561.1), (1.12, 561.25)], M, 8, 1, phase=math.pi / 8)
                spirelet(b, -5.95, -5.95, 1.15, 561.2, 567.2, SLATE, 8, 568.45)
    with b.part('crossing spire'):
        c = 1 / math.cos(math.pi / 8)
        prof = [
            (5.35, 557.6),
            (4.95, 561.2),
            (4.25, 565.4),
            (3.6, 569.0),
            (2.62, 575.6),
            (1.75, 581.0),
            (0.92, 585.8),
            (0.45, 589.4),
            (0.24, 592.2),
            (0.14, 595.95),
        ]
        b.lathe(
            X - 0.05,
            0,
            [(r * c * 0.985, z) for r, z in (prof if b.lod == 0 else prof[::2])],
            SLATE,
            8,
            1,
            phase=math.pi / 8,
        )
        if b.lod == 0:
            for j in range(8):
                a = math.pi / 8 + j * math.pi / 4
                b.seam(
                    [(X - 0.05 + r * c * 0.985 * math.cos(a), r * c * 0.985 * math.sin(a), z) for r, z in prof[1:-2]],
                    0.24,
                    0.1,
                    LEAD,
                    lambda p, a=a: (math.cos(a), math.sin(a), 0.2),
                    sink=0.06,
                )
        b.lathe(X - 0.05, 0, [(0.13, 595.8), (0.38, 595.97), (0.36, 596.1), (0.04, 596.2), (0.04, 597.35)], LEAD, 5)
        b.lod or b.lathe(X - 0.05, 0, [(0.05, 597.3), (0.22, 597.57), (0, 597.85)], 'gold', 5)


def gablet(b, g):
    """The steep gable over the middle of an arcade, and the slate roof behind it that runs into the spire."""
    hw, z, t = 2.75, 560.95, 0.42
    Y = -g
    if b.lod == 0:
        q = O(0, z, 1.5, 1.95, 'pointed', 0.4, None, rise=1.3)
        tri = Polygon([(-hw, z), (hw, z), (0, 564.95)])
        eyes = [flower(0, 563.65, 0.42, 3, 0.45, math.pi / 2)] + [
            [(s * 1.75 + u * 0.32, z + v) for u, v in ((-0.9, 0), (0.9, 0), (0.7, 0.55), (0, 0.85), (-0.7, 0.55))]
            for s in (-1, 1)
        ]
        gone = unary_union([Polygon(q.outline()).buffer(0), *[Polygon(e).buffer(0) for e in eyes]])
        p = tri.difference(gone)
        for k in p.geoms if hasattr(p, 'geoms') else [p]:
            k = orient(k)
            r = [list(k.exterior.coords)[:-1], *[list(i.coords)[:-1] for i in k.interiors]]
            b.face([(u, Y, v) for u, v in r[0]], M, [[(u, Y, v) for u, v in i] for i in r[1:]])
            for c in r:
                for (u, v), (u2, v2) in zip(c, c[1:] + c[:1]):
                    if abs(v - z) + abs(v2 - z) > 0.01:
                        b.face([(u, Y, v), (u, Y + t, v), (u2, Y + t, v2), (u2, Y, v2)], M)
        q = [(-hw, Y + t, z), (hw, Y + t, z), (0, Y + t, 564.95)]
        b.face(q, SLATE)
        b.face([(x, y + 0.02, k) for x, y, k in q[::-1]], M)
        for s in (-1, 1):
            b.beam((s * (hw + 0.1), Y + 0.2, z + 0.05), (0, Y + 0.2, 565.0), 0.62, 0.2, M)
        b.lathe(0, Y + 0.2, [(0.12, 564.9), (0.12, 565.4), (0.3, 565.65), (0, 566.0)], M, 4)
        for s in (-1, 1):
            b.lathe(s * (hw + 0.1), Y + 0.1, [(0.16, 560.9), (0.16, 561.9), (0.24, 562.0), (0, 562.8)], M, 4)
        back = Y + t
        for s in (-1, 1):
            b.face(
                [(s * hw * 0.93, back, z + 0.15), (0, back, 564.6), (0, -3.6, 564.6), (s * hw * 0.93, -4.6, z + 0.15)][
                    ::-s
                ],
                SLATE,
            )
    else:
        b.face([(-hw, Y, z), (hw, Y, z), (0, Y, 565.0)], M)
        b.face(
            [
                (-0.7, Y - 0.05, z + 0.02),
                (0.7, Y - 0.05, z + 0.02),
                (0.6, Y - 0.05, 562.2),
                (0, Y - 0.05, 562.9),
                (-0.6, Y - 0.05, 562.2),
            ],
            DARK,
        )
        for s in (-1, 1):
            b.face([(s * hw, Y, z), (0, Y, 565.0), (0, -3.6, 564.8), (s * hw, -4.6, z)][::-s], SLATE)


# --- transept


def transept(b):
    with b.part('transept'):
        # west wall (the east wall lies behind the towers), the two fronts
        S = 18.3
        for s in (-1, 1):
            a, c = ((-6.55, -6.3), (-6.55, -S)) if s < 0 else ((-6.55, S), (-6.55, 6.3))
            l = S - 7.0
            u = (lambda y: y + 0.7) if s < 0 else (lambda y: l - y)
            b.wall(
                a,
                c,
                Z0,
                544.4,
                M,
                [
                    order(u(2.3), 539.9, 0.95, 3.2, 2.2, 4.4),
                    order(u(8.7), 539.9, 0.95, 3.2, 2.2, 4.4),
                    order(u(8.2), 530.0, 1.3, 3.9, 2.6, 5.1),
                ],
            )
            b.sweep(
                [a, c],
                [(-0.05, 543.4), (0.16, 543.5), (0.2, 543.95), (0.5, 544.2), (0.55, 544.51), (0.0, 544.6)],
                M,
                closed=False,
            )
            b.wall((6.75, -S) if s < 0 else (6.75, 7.0), (6.75, -7.0) if s < 0 else (6.75, S), 536, 544.4, M)
        front(b)
        north(b)
        # roof: steep, flatter at its foot; hip to the north, gable to the south
        E, G, T = (7.1, 544.5), (5.2, 546.6), (0.07, 553.3)
        ye, yg = b.pick(19.85, 18.7), 18.0
        for s in (-1, 1):
            b.face(
                [(s * E[0], -16.9, E[1]), (s * E[0], ye, E[1]), (s * G[0], yg, G[1]), (s * G[0], -16.9, G[1])][::s], OLD
            )
            b.face([(s * G[0], -16.9, G[1]), (s * G[0], yg, G[1]), (T[0], 14.0, T[1]), (T[0], -16.9, T[1])][::s], OLD)
        b.face([(E[0], ye, E[1]), (-E[0], ye, E[1]), (-G[0], yg, G[1]), (G[0], yg, G[1])], OLD)
        b.face([(G[0], yg, G[1]), (-G[0], yg, G[1]), (T[0], 14.0, T[1])], OLD)
        b.lod or b.sweep(
            [(E[0], ye - 1.5), (E[0], ye), (-E[0], ye), (-E[0], ye - 1.5)],
            [(-1.4, 544.1), (-0.1, 544.2), (0.0, 544.5)],
            M,
            closed=False,
        )
        b.lod or b.lathe(0.07, 14.0, [(0.12, 553.2), (0.2, 553.5), (0.04, 553.8), (0, 555.6)], LEAD, 5)
    with b.part('transept buttresses'):
        full = [
            (-21.0, 529.4, 529.9),
            (-20.65, 533.7, 534.2),
            (-20.25, 538.2, 538.8),
            (-19.95, 543.3, 543.9),
            (-19.45, 549.0, 549.0),
        ]
        steps(b, -6.6, -5.15, -16.6, Z0, full, 545)
        saddle(b, -6.6, -5.15, -19.5, -16.6, 549.0, 1.15, over=0.02)
        with b.at(-6.55, -17.6, turn=-90):
            steps(
                b,
                -0.72,
                0.72,
                0.1,
                Z0,
                [
                    (-2.55, 529.4, 529.9),
                    (-2.3, 533.7, 534.2),
                    (-1.95, 538.2, 538.8),
                    (-1.5, 543.3, 543.9),
                    (-1.2, 549.0, 550.0),
                ],
                544,
            )
        n = [(-21.0, 529.6, 530.2), (-20.6, 534.0, 534.6), (-20.1, 539.0, 539.7), (-19.9, 544.3, 545.2)]
        with b.at(turn=180):
            steps(b, 5.15, 6.6, -18.2, Z0, n)
        with b.at(-6.55, 17.85, turn=-90):
            steps(b, -0.6, 0.6, 0.1, Z0, [(-2.5, 534.2, 534.8), (-1.8, 539.4, 540.2), (-1.6, 544.2, 545.2)])
        # the stair turret in the corner of nave and north transept
        b.box(-8.6, 11.2, Z0, -6.3, 14.3, 545.9, M, top=False)
        with b.at(-6.5, 12.75, turn=-90):
            saddle(b, -1.55, 1.55, -2.1, 2.6, 545.9, 2.3)
        b.lod or b.lathe(
            -8.12,
            12.65,
            [(0.22, 547.9), (0.18, 548.5), (0.4, 548.9), (0.3, 549.25), (0, 549.45)],
            M,
            4,
            1,
            phase=math.pi / 4,
        )
        b.lod or b.face([(-8.63, 12.75 - u, z) for u, z in flower(0, 546.7, 0.36, 4, 0.42, math.pi / 4)], DARK)
        b.box(-7.7, -11.0, 535, -6.4, -9.9, 547.0, M, top=False)
        b.pyramid([(-7.8, -11.1), (-6.4, -11.1), (-6.4, -9.8), (-7.8, -9.8)], 547.0, 548.1, M)
    with b.part('transept towers'):
        towers(b)


def front(b):
    """The south front: three windows, the rose, the dwarf gallery and the gable."""
    y = -18.25
    a, c = (-6.4, y), (6.4, y)
    u = lambda x: x + 6.4
    P, _ = b.on_wall(a, c)
    rose = O(u(0), 536.15, 8.7, 8.7, 'round', 0.85)
    wins = [order(u(x), 530.5, 1.3, 4.0, 2.75, 5.4, 0.5, depth=0.95, plate=0.45) for x in (-3.2, 0, 3.2)]
    b.wall(a, c, Z0, 545.7, M, [*wins, rose])
    if b.lod == 0:
        f = [
            flower(rose.u + 2.72 * math.cos(t), 540.5 + 2.72 * math.sin(t), 1.0, 6, 0.32, t)
            for t in (0, math.pi / 2, math.pi, 1.5 * math.pi)
        ]
        f += [
            flower(rose.u + i * 1.36, 540.5 + j * 1.36, 0.92, 5, 0.34, math.atan2(j, i))
            for i in (-1, 1)
            for j in (-1, 1)
        ] + [flower(rose.u, 540.5, 0.86, 4, 0.42, 0)]
        f += [circle(rose.u + i * 2.32, 540.5 + j * 2.32, 0.36, 6) for i in (-1, 1) for j in (-1, 1)] + [
            circle(rose.u + 3.62 * math.cos(math.radians(t)), 540.5 + 3.62 * math.sin(math.radians(t)), 0.24, 5)
            for q in (0, 90, 180, 270)
            for t in (q + 24, q + 66)
        ]
        quilt(b, P, rose, f, -0.42)
        ring = [(0.35, -0.02), (0.3, 0.18), (0.0, 0.14), (0.0, -0.02)]
        n = 24  # the moulding round it
        C = [
            [
                P(
                    rose.u + (4.35 + r) * math.sin(2 * math.pi * i / n),
                    540.5 - (4.35 + r) * math.cos(2 * math.pi * i / n),
                    d,
                )
                for i in range(n)
            ]
            for r, d in ring
        ]
        b.rings(C, M)
        for x in (-4.62, -1.6, 1.6, 4.62):
            for d in (-0.16, 0.16):
                if abs(x + d) < 4.7:
                    colonnette(b, x + d, y - 0.12, 530.0, 533.4, 0.1, 5)
    b.sweep([a, c], [(-0.05, 529.0), (0.22, 529.1), (0.22, 529.35), (-0.05, 529.9)], M, closed=False)
    b.lod or b.band([a, c], Z0, 526.2, 0.3, R, closed=False)
    # the dwarf gallery in front of a recess, and the gable over it
    b.lod or (
        b.sweep([a, c], [(-0.6, 545.6), (0.18, 545.7), (0.18, 545.95), (-0.6, 546.0)], M, closed=False),
        b.face([(-5.2, y + 0.6, 545.9), (5.2, y + 0.6, 545.9), (5.2, y + 0.6, 548.3), (-5.2, y + 0.6, 548.3)], M),
    )
    dwarf = [(5.2 + 0.87 * (i - 4.5), 0.66, 547.85) for i in range(10)]
    if b.lod:
        b.wall(a, c, 545.7, 548.3, M)
        darks(b, b.on_wall((-5.2, y), (5.2, y))[0], dwarf, 546.0, 547.35)
    else:
        arcade(b, (-5.2, y), (5.2, y), 545.95, 547.35, 548.35, dwarf, 0.35, 0.1, inner=False)
    b.lod or b.sweep(
        [(-5.2, y), (5.2, y)], [(-0.6, 548.2), (0.15, 548.3), (0.15, 548.5), (-0.1, 548.6)], M, closed=False
    )
    w = [
        O(6.4 + x, 549.0, w, h, 'pointed', 0.5, M, rise=w * 0.75)
        for x, w, h in ((-2.35, 0.66, 1.25), (-1.35, 0.72, 2.0), (0, 1.05, 3.1), (1.35, 0.72, 2.0), (2.35, 0.66, 1.25))
    ]
    gable_wall(b, y, w)


def gable_wall(b, y, w):
    b.wall((-6.4, y), (6.4, y), 548.3, 549.4, M, w, gable=[(11.9, 550.1), (6.4, 556.45), (0.9, 550.1)])
    T, g = (0.0, 556.6), 5.65
    if b.lod == 0:
        P, _ = b.on_wall((-6.4, y), (6.4, y))
        for x in (-2.72, -1.86, -0.72, 0.72, 1.86, 2.72):
            colonnette(b, x, y + 0.02, 549.0, 550.2 if abs(x) < 2.5 else 549.7, 0.09, 5)
    for s in (-1, 1):
        q = [(s * g, 550.0), T]
        b.face(
            [(s * g, y - 0.12, 550.0), (0, y - 0.12, 556.62), (0, y + 1.4, 556.62), (s * g, y + 1.4, 550.0)][::-s], M
        )
        b.face([(s * g, y + 1.4, 545.5), (s * g, y + 1.4, 550.0), (0, y + 1.4, 556.62), (0, y + 1.4, 545.5)][::-s], M)
        b.face(
            [(s * g, y - 0.12, 550.0), (s * g, y - 0.12, 549.7), (0, y - 0.12, 556.3), (0, y - 0.12, 556.62)][::-s], M
        )
        b.lod or b.face([(s * g, y - 0.12, 549.7), (0, y - 0.12, 556.3), (0, y, 556.3), (s * g, y, 549.7)][::s], M)
        b.face([(s * 6.4, y + 1.4, 549.4), (s * 6.4, y, 549.4), (s * g, y, 550.0), (s * g, y + 1.4, 550.0)][::-s], M)


def north(b):
    y = 18.4
    u = lambda x: 6.4 - x
    b.wall(
        (6.4, y),
        (-6.4, y),
        Z0,
        544.4,
        M,
        [order(u(x), 537.2, 0.95, 3.3, 2.3, 4.5) for x in (-3.4, 0, 3.4)]
        + [order(u(x), 542.1, 0.8, 1.6, 1.5, 2.1, 0.2) for x in (-3.4, 0, 3.4)]
        + [O(u(1.0), 526.2, 1.9, 4.2, 'pointed', 0.7, 'door', rise=1.5)],
    )
    course(b, [(5.2, y), (-5.2, y)], 536.1, 0.2, 0.4)
    course(b, [(5.2, y), (-5.2, y)], 541.6, 0.18)
    b.lod or b.band([(5.2, y), (2.1, y)], Z0, 526.7, 0.25, R, closed=False)


def towers(b):
    """The two towers east of the transept's arms."""
    for s in (-1, 1):
        x0, x1 = 5.35, 13.0
        y0, y1 = (-18.15, -10.75) if s < 0 else (10.8, 18.4)
        X, Y = (x0 + x1) / 2, (y0 + y1) / 2
        q = [(x0, y0), (x1, y0), (x1, y1), (x0, y1)]
        l, m = x1 - x0, y1 - y0
        top = 547.3
        pair = lambda c, z, w, h, W, H: [few(O(c + d, z, w + 0.25, h, 'arch', 0.5), 6) for d in (-0.95, 0.95)]
        three = lambda c, z, h: [O(c + 1.3 * i, z, 0.95, h, 'arch', 0.5) for i in (-1, 0, 1)]
        outer = [
            *pair(3.8, 543.2, 1.1, 2.6, 1.7, 3.4),
            order(3.8, 537.0, 1.3, 3.2, 2.7, 4.5),
            order(3.8, 531.2, 1.3, 3.0, 2.7, 4.3),
        ]  # south front of the southern one
        if s < 0:
            walls = [
                outer,
                [*pair(3.7, 543.0, 1.05, 2.8, 1.65, 3.5), *pair(3.7, 537.4, 1.05, 3.0, 1.65, 3.7)],
                [order(3.8, 541.9, 0.95, 3.0, 2.0, 4.0)],
                [],
            ]
        else:
            walls = [
                [order(3.8, 541.9, 0.95, 3.0, 2.0, 4.0)],
                [*three(3.6, 543.0, 2.9), *three(3.6, 537.4, 3.0)],
                [*pair(4.0, 542.9, 1.05, 2.8, 1.65, 3.5), order(4.0, 537.0, 1.2, 3.2, 2.5, 4.4)],
                [],
            ]
        for i in range(4):
            a, c = q[i], q[(i + 1) % 4]
            z = (Z0 if (s < 0 and i < 2) or (s > 0 and i in (1, 2)) else 535) if i != 3 else 543.5
            b.wall(
                a,
                c,
                z,
                top if s < 0 else 549.5,
                M,
                walls[i] + ([O(3.7, 547.75, 0.7, 1.2, 'rect', 0.4, DARK)] if s > 0 and i == 1 else []),
            )
            if s < 0:
                arcade(
                    b,
                    a,
                    c,
                    top,
                    549.1,
                    549.55,
                    [(math.dist(a, c) / 2 + 1.35 * k, 1.12, 549.25) for k in (-1.5, -0.5, 0.5, 1.5)],
                    0.4,
                    0.13,
                ) if i < 2 else b.wall(a, c, top, 549.5, M)
        ring = [*q]
        for z in (536.0, 541.9, 547.1):
            course(b, ring, z, 0.2, 0.35, True)
        s < 0 and b.lod == 0 and (
            b.flat(rect(x0 + 0.2, y0 + 0.2, x1 - 0.2, y1 - 0.2), 547.35, M),
            b.box(x0 + 0.05, y0 + 1.4, 547.3, x1 - 1.4, y1 - 0.05, 549.6, DARK, top=False),
            b.box(x1 - 1.5, y1 - 0.9, 547.3, x1 - 0.42, y1 - 0.05, 549.6, DARK, top=False),
        )
        # the roof, flared at its foot
        A = (9.2, -14.6 if s < 0 else 14.7)
        k = [(4.35, 549.45), (3.95, 550.0), (0.0, 560.0)]
        b.lathe(*A, [(r * math.sqrt(2), z) for r, z in k], TILE, 4, 1, phase=math.pi / 4)
        b.flat(rect(A[0] - 4.3, A[1] - 4.3, A[0] + 4.3, A[1] + 4.3), 549.46, M, up=False)
        e = 563.2 if s < 0 else 562.2
        b.lod or b.lathe(*A, [(0.16, 559.7), (0.06, 560.4), (0.05, e - 0.45), (0.2, e - 0.2), (0, e)], LEAD, 4)
        # buttresses: two to the front, one to the east
        k = -1 if s > 0 else 1
        with b.at(mirror=False) if s < 0 else b.at(turn=180):
            f = [
                (-21.0, 529.4, 529.9),
                (-20.6, 533.7, 534.2),
                (-20.25, 538.2, 538.8),
                (-19.95, 543.3, 543.9),
                (-19.75, 549.55, 549.6),
            ]
            for x in ((5.35, 6.75), (11.65, 13.05)):
                e = sorted((k * x[0], k * x[1]))
                steps(b, e[0], e[1], -18.0 if s < 0 else -18.3, Z0, f)
        with b.at(13.0, -17.55 if s < 0 else 17.8, turn=90):
            steps(
                b,
                -0.65,
                0.65,
                0.1,
                Z0,
                [
                    (-2.7, 529.4, 529.9),
                    (-2.35, 533.7, 534.3),
                    (-1.95, 538.2, 538.9),
                    (-1.45, 543.4, 544.0),
                    (-1.2, 549.55, 549.6),
                ],
            )
        with b.at(13.0, y1 - 0.6 if s < 0 else y0 + 0.6, turn=90):
            steps(b, -0.6, 0.6, 0.1, 534, [(-0.95, 549.4, 549.5)])
    # small buildings at the foot of the southern one
    b.wall((5.4, -21.3), (13.6, -21.3), Z0, 527.95, M, [O(4.1, 524.9, 1.1, 2.0, 'segment', 0.3, 'door')])
    b.wall((13.6, -21.3), (13.6, -18.0), Z0, 527.95, M, gable=[(3.3, 530.75)])
    b.wall((5.4, -18.0), (5.4, -21.3), Z0, 527.95, M, gable=[(0.0, 530.75)])
    b.face([(5.36, -21.34, 527.93), (13.64, -21.34, 527.93), (13.64, -18.1, 530.8), (5.36, -18.1, 530.8)], TILE)
    b.wall((13.0, -16.7), (15.4, -16.7), Z0, 527.95, M, gable=[(0.0, 529.6)])
    b.wall((15.4, -16.7), (15.4, -14.0), Z0, 527.95, M)
    b.face([(15.5, -16.8, 527.9), (15.5, -14.0, 527.9), (12.9, -14.0, 529.65), (12.9, -16.8, 529.65)], TILE)
    slab(b, 12.8, 15.1, [(-10.8, Z0), (-14.15, Z0), (-14.15, 537.7), (-12.1, 542.35), (-10.8, 542.35)])


# --- choir


def choir(b):
    X = 13.3
    with b.part('choir'):
        w = [at(t, 6.55) for t in TURNS]
        line = [(6.8, -6.55), *w, (6.8, 6.55)]
        for i, (a, c) in enumerate(zip(line, line[1:])):
            l = math.dist(a, c)
            u = [2.0, 4.9] if i in (0, len(line) - 2) else [l / 2]
            b.wall(a, c, 536, 544.0, M, [order(k, 540.1, 0.95, 3.1, 2.1, 4.2, 0.3) for k in u if l > 2.4])
        b.sweep(
            line,
            [(-0.05, 543.2), (0.14, 543.3), (0.2, 543.8), (0.55, 544.15), (0.65, 544.46), (0.0, 544.55)],
            M,
            closed=False,
        )
        course(b, line, 539.45, 0.14)
        e, g = [at(t, 7.2) for t in TURNS], [at(t, 5.35) for t in TURNS]
        T, z0, z1, zt = (11.7, 0.0, 553.1), 544.45, 546.1, 553.1
        E = [(6.8, -7.1), *e, (6.8, 7.1)]
        G = [(6.8, -5.35), *g, (6.8, 5.35)]
        for i in range(len(E) - 1):
            b.face([(*E[i], z0), (*E[i + 1], z0), (*G[i + 1], z1), (*G[i], z1)], OLD)
        for i in range(1, len(G) - 2):
            b.face([(*G[i], z1), (*G[i + 1], z1), T], OLD)
        b.face([(*G[0], z1), (*G[1], z1), T, (6.8, 0, zt)], OLD)
        b.face([(*G[-2], z1), (*G[-1], z1), (6.8, 0, zt), T], OLD)
    with b.part('ambulatory'):
        k = [at(t, 11.95) for t in TURNS[1:-1]]
        chapel = [(26.95, -1.35), (27.55, 0.55), (27.0, 2.75)]
        W = [(15.0, -11.0), k[0], k[1], k[2], *chapel, k[3], k[4], k[5], (12.9, 11.3)]
        for i, (a, c) in enumerate(zip(W, W[1:])):
            l = math.dist(a, c)
            b.wall(
                a,
                c,
                Z0 - 0.6,
                534.4,
                M,
                [order(l / 2, 529.5, 1.35, 3.8, 2.7, 5.0, 0.35)]
                if l > 3.3
                else [order(l / 2, 529.5, 0.8, 3.2, 1.5, 4.0, 0.3)]
                if 1.9 < l < 2.6
                else [],
            )
        b.sweep(W, [(-0.05, 533.9), (0.12, 534.0), (0.4, 534.5), (0.45, 534.75), (-0.1, 534.85)], M, closed=False)
        course(b, W, 528.6, 0.2, 0.45)
        b.lod or b.band(W, Z0 - 0.6, 525.6, 0.2, R, closed=False)
        o = offset(W, 0.45, False)
        inner = [(13.0, -6.5), *[at(t, 6.6) for t in TURNS[1:-1]], (12.9, 6.5)]
        zi, zo = 538.75, 534.76
        for i, j in ((0, 0), (1, 1), (2, 2), (4, 7), (5, 8), (6, 9)):
            b.face([(*o[j], zo), (*o[j + 1], zo), (*inner[i + 1], zi), (*inner[i], zi)][::1], OLD)
        a, c = inner[3], inner[4]
        b.face([(*o[3], zo), (*o[4], zo), (*a, zi)], OLD)
        b.face([(*o[4], zo), (*o[5], zo), (*a, zi)], OLD)
        b.face([(*o[5], zo), (*c, zi), (*a, zi)], OLD)
        b.face([(*o[5], zo), (*o[6], zo), (*c, zi)], OLD)
        b.face([(*o[6], zo), (*o[7], zo), (*c, zi)], OLD)
        b.face([(13.0, -10.8, 536.15), (*o[0], zo), (13.0, -6.5, 538.75)], OLD)
        b.face([(6.7, -10.8, 536.15), (13.0, -10.8, 536.15), (13.0, -6.5, 538.75), (6.7, -6.5, 538.75)], OLD)
        b.face([(13.0, 10.85, 536.15), (6.7, 10.85, 536.15), (6.7, 6.5, 538.75), (13.0, 6.5, 538.75)], OLD)
    with b.part('choir buttresses'):
        for t in TURNS[1:-1]:
            with b.at(*APSE, turn=t + 90):
                if b.lod:
                    steps(b, -0.62, 0.62, -11.6, Z0 - 0.6, [(-13.25, 532.0, 533.9)])
                    slab(b, -0.42, 0.42, [(-10.0, 534.0), (-12.75, 533.0), (-12.75, 540.4), (-10.0, 540.4)])
                    slab(b, -0.32, 0.32, [(-6.4, 541.1), (-10.0, 539.0), (-10.0, 540.3), (-6.4, 542.95)])
                    continue
                steps(b, -0.62, 0.62, -11.6, Z0 - 0.6, [(-13.25, 528.4, 528.8), (-13.05, 533.0, 533.9)])
                slab(b, -0.42, 0.42, [(-10.0, 536.0), (-12.75, 533.5), (-12.75, 540.25), (-10.0, 540.25)])
                saddle(b, -0.42, 0.42, -12.75, -10.0, 540.25, 0.3)
                arch = (
                    [(-10.0, 537.9), (-9.8, 539.2), (-9.2, 540.4), (-8.2, 541.0), (-7.0, 541.2)]
                    if b.lod == 0
                    else [(-10.0, 538.2), (-9.0, 540.6), (-7.0, 541.2)]
                )
                slab(b, -0.32, 0.32, [(-6.4, 541.2), *arch[::-1], (-10.0, 540.2), (-10.3, 540.25), (-6.4, 542.95)])
                b.lod or (
                    b.box(-0.36, -7.0, 537.5, 0.36, -6.4, 541.25, M, top=False),
                    b.lathe(0, -12.4, [(0.09, 540.4), (0.09, 540.8), (0.24, 541.0), (0, 541.4)], M, 4),
                )
        for x, s in ((12.4, -1), (11.9, 1)):
            with b.at() if s < 0 else b.at(turn=180):
                k = x if s < 0 else -x
                slab(
                    b,
                    k - 0.55,
                    k + 0.55,
                    [(-6.4, 540.9), (-8.0, 540.6), (-9.6, 539.2), (-10.9, 537.6), (-10.9, 540.5), (-6.4, 542.95)],
                )


# --- south porch


def porch(b):
    X, Y = -20.35, -14.7
    x0, x1, y0 = -24.0, -16.65, -18.65
    zr, ze = 537.45, 533.35
    with b.part('porch'):
        q = O(3.68, 527.15, 3.9, 7.8, 'pointed', 0.55, 'glass', rise=3.3, frame=(0.35, 0.12))
        if b.lod == 0:
            q.bars = (3, [0.42])
        b.wall((x0, y0), (x1, y0), Z0, ze, M, [q], [(3.675, zr - 0.005)])
        side_arch = O(2.6, 528.6, 2.3, 5.0, 'pointed', 0.5, 'glass', rise=2.1)
        b.wall((x1, y0), (x1, -12.4), Z0, ze, M, [side_arch], [(6.25, 535.81), (3.95, zr - 0.005)])
        b.wall(
            (x0, -12.4),
            (x0, y0),
            Z0,
            ze,
            M,
            [O(3.65, 528.6, 2.3, 5.0, 'pointed', 0.5, 'glass', rise=2.1)],
            [(2.3, zr - 0.005), (0, 535.81)],
        )
        # two crossing gabled roofs
        c = (X, Y, zr)
        o = -0.05
        d = (zr - ze) / 3.95
        yn = -12.3
        zn = zr - d * 0.62 * (yn - Y)
        F, Bk = (X, y0 - o, zr), None
        for s, xe in ((-1, x0 - 0.02), (1, x1 + 0.02)):
            v = (xe, y0 - o, ze)
            b.face([v, F, c][::-s], TILE)
            b.face([v, c, (xe, Y, zr)][::-s], TILE)
            b.face([(xe, yn, 535.75), (xe, Y, zr), c, (X, yn, 535.75)][:: s * -1], TILE)
        if b.lod == 0:
            for s in (-1, 1):
                b.beam((X + s * 3.85, y0 - 0.12, ze + 0.08), (X, y0 - 0.12, zr + 0.21), 0.35, 0.22, M)
            b.face([(X + u, y0 - 0.03, z) for u, z in flower(0, 536.1, 0.5, 3, 0.45, math.pi / 2)], DARK)
        # the stairs
        for i in range(b.pick(7, 1)):
            k = b.pick(0.31, 2.17)
            b.box(
                -23.0 + 0.0,
                y0 - 0.35 * (i + 1) * b.pick(1, 4),
                Z0,
                -17.7,
                y0 - 0.35 * i + 0.05,
                527.1 - k * i - b.pick(0, 0.9),
                'paving',
            )
    with b.part('porch piers'):
        for s in (-1, 1):
            for x, y in ((X + s * 3.0, -19.25), (X + s * 4.45, -17.75)):
                r = 0.82
                b.box(x - r, y - r, Z0, x + r, y + r, 527.05, R)
                if b.lod == 0:
                    b.box(x - 0.42, y - 0.42, 527.0, x + 0.42, y + 0.42, 530.6, M, top=False)
                    for i in range(4):
                        a = math.radians(45 + 90 * i)
                        colonnette(b, x + 0.78 * math.cos(a), y + 0.78 * math.sin(a), 527.05, 530.55, 0.13, 6)
                    b.box(x - r, y - r, 530.5, x + r, y + r, 530.85, M, bottom=True)
                    b.lathe(
                        x,
                        y,
                        [(0.62, 530.8), (0.6, 531.9), (0.4, 532.2), (0.14, 533.5), (0.26, 533.75), (0, 534.15)],
                        M,
                        5,
                    )
                    for i in range(4):
                        a = math.radians(45 + 90 * i)
                        b.lathe(
                            x + 0.8 * math.cos(a),
                            y + 0.8 * math.sin(a),
                            [(0.22, 530.8), (0.2, 531.7), (0, 532.75)],
                            M,
                            4,
                        )
                else:
                    b.box(x - 0.6, y - 0.6, 527.0, x + 0.6, y + 0.6, 530.8, M, top=False)
                    b.pyramid(rect(x - 0.75, y - 0.75, x + 0.75, y + 0.75), 530.8, 534.0, M)
    with b.part('porch spire'):
        b.prism(ngon(X + 0.1, Y + 0.1, 3.0), 535.0, 538.0, M, top=False)
        b.lathe(
            X + 0.1,
            Y + 0.1,
            [(1.5, 537.7), (2.05, 537.75), (1.45, 539.0), (1.15, 541.0), (0.62, 544.2)],
            TILE,
            8,
            1,
            phase=math.pi / 8,
        )
        b.lathe(
            X + 0.1,
            Y + 0.1,
            [(0.62, 544.2), (0.35, 545.3), (0.12, 546.8), (0.07, 548.4), (0.2, 548.6), (0.05, 548.8), (0, 549.2)]
            if b.lod == 0
            else [(0.62, 544.2), (0, 548.6)],
            LEAD,
            8,
            30,
            phase=math.pi / 8,
        )


# --- bell tower

TX, TY = -58.8, -10.5
RING = [
    (-65.0, -6.9),
    (-65.0, -13.5),
    (-66.9, -15.4),
    (-64.7, -17.75),
    (-63.45, -16.5),
    (-54.15, -16.5),
    (-52.95, -17.7),
    (-50.95, -15.5),
    (-52.6, -13.85),
    (-52.6, -6.7),
    (-54.6, -4.5),
    (-63.3, -4.5),
]
INNER = offset(RING, -0.62)
LEVELS = ((555.4, 560.1, 562.35, 563.3), (563.45, 567.95, 570.15, 570.95))


def belltower(b):
    with b.part('bell tower'):
        S = [
            (-65.4, -4.6),
            (-65.4, -12.5),
            (-66.95, -13.1),
            (-66.95, -17.3),
            (-65.8, -17.9),
            (-63.4, -17.9),
            (-62.0, -17.0),
            (-62.0, -16.7),
            (-52.4, -16.7),
            (-52.4, -4.6),
        ]
        lancet = lambda u, z, h: order(u, z, 0.75, h, 1.9, h + 1.3, 0.6, 'pointed', 0.8, 0.45, rise=1.4)
        for i, (a, c) in enumerate(zip(S, S[1:] + S[:1])):
            w = (
                [
                    lancet(1.45, 531.0, 3.4),
                    lancet(4.75, 531.0, 3.4),
                    order(3.4, 539.4, 0.95, 4.0, 2.3, 5.7, 0.5, 'pointed', 0.8, 0.45, rise=1.8),
                    O(4.8, 525.9, 1.05, 2.5, 'rect', 0.35, 'door'),
                ]
                if i == 7
                else []
            )
            b.wall(a, c, Z0, 555.2, M, w)
        for z in (530.75, 537.7, 543.4, 548.75, 554.68):
            course(b, S, z, 0.22, 0.5, True)
        b.lod or b.band([(-65.4, -4.75), *S[1:8], (-52.55, -16.7)], Z0, 526.5, 0.25, R, closed=False)
        b.flat(Polygon(S), 555.2, M)
        # buttresses, thinner at every course
        f = lambda *y: [(-v, z, z + 0.55) for v, z in zip(y, (530.8, 537.8, 543.5, 548.8, 554.9))]
        with b.at(-66.9, -15.3, turn=-90):
            steps(b, -1.08, 1.08, 0.1, Z0, [*f(3.55, 3.2, 3.1, 2.95)[:4], (-2.75, 554.9, 556.2)], 555)
        with b.at(-64.6, -17.8):
            steps(b, -1.05, 1.05, 0.1, Z0, [*f(3.15, 3.0, 2.9, 2.75)[:4], (-2.5, 554.9, 556.2)], 555)
        with b.at(-53.6, -16.6):
            steps(b, -1.4, 1.35, 0.1, Z0, [(-2.25, 535.7, 536.2), (-2.2, 548.8, 549.4), (-2.05, 554.9, 556.2)], 555)
            b.lod or saddle(b, -1.4, 1.35, -2.24, -0.2, 535.8, 5.0)
        with b.at(-52.4, -15.3, turn=90):
            steps(b, -1.25, 1.25, 0.1, Z0, [(-2.35, 535.7, 537.0), (-2.2, 548.8, 549.4), (-2.05, 554.9, 556.2)], 555)
        with b.at(-65.4, -5.75, turn=-90):
            steps(
                b,
                -1.15,
                1.15,
                0.1,
                Z0,
                [
                    (-6.4, 530.4, 531.0),
                    (-6.0, 535.8, 536.4),
                    (-5.8, 543.5, 545.2),
                    (-4.65, 551.1, 552.6),
                    (-4.0, 554.9, 555.2),
                    (-3.55, 556.9, 558.6),
                    (-2.0, 559.7, 562.2),
                ],
                543,
            )
    with b.part('bell tower arcades'):
        for z0, sp, cr, z1 in LEVELS:
            for i in (0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11):
                a, c = RING[i], RING[(i + 1) % 12]
                l = math.dist(a, c)
                if b.lod and z1 < 564:
                    b.wall(a, c, 555.2, 571.0, M)
                if i in (9, 11):
                    continue  # (the round stair turrets)
                if i in (0, 4, 8, 10) and i not in (4, 10):
                    m = (TY - a[1]) * (-1 if i == 0 else 1)
                    arches = [(m + 2.12 * k, 1.72, cr) for k in (-1, 0, 1)]
                elif i in (4, 10):
                    m = abs(TX - a[0])
                    arches = [(m + 2.12 * k, 1.72, cr) for k in (-1, 0, 1)]
                elif i in (2, 6):
                    arches = [(l / 2, 1.88, cr - 0.3)]
                if i in (0, 8, 4, 10):
                    arches = [k for k in arches if 0.05 < k[0] - k[1] / 2 and k[0] + k[1] / 2 < l - 0.05]
                if b.lod:
                    darks(
                        b,
                        b.on_wall(a, c)[0],
                        [(l / 2, l - 0.9, cr - 0.7)] if i in (1, 3, 5, 7) else arches,
                        z0 + 0.1,
                        sp,
                    )
                    continue
                e = ((c[0] - a[0]) / l, (c[1] - a[1]) / l)
                n0, n1 = INNER[i], INNER[(i + 1) % 12]
                cut = ((n0[0] - a[0]) * e[0] + (n0[1] - a[1]) * e[1], (c[0] - n1[0]) * e[0] + (c[1] - n1[1]) * e[1])
                if i in (1, 3, 5, 7):
                    lo, hi = max(cut[0], 0.2) + 0.05, l - max(cut[1], 0.2) - 0.05
                    arches = [((lo + hi) / 2, min(1.35, hi - lo), cr - 0.7)]
                arcade(
                    b,
                    a,
                    c,
                    z0,
                    arches[0][2] - 0.9 * arches[0][1] if i in (1, 3, 5, 7) else sp - 0.35 if i in (2, 6) else sp,
                    z1,
                    arches,
                    0.62,
                    0.17,
                    cut=cut,
                    low=sp - 0.45,
                )
                if i in (2, 6):
                    P, _ = b.on_wall(a, c)
                    x, y, _ = P(l / 2, 0, -0.35)
                    colonnette(b, x, y, z0, cr - 0.4, 0.15)
        poly = Polygon(RING)
        b.lod or b.flat(poly, 555.41, M)
        b.lod or b.flat(poly, 563.5, M)
        b.lod or b.flat(poly, 563.25, M, up=False)
        b.lod or b.flat(poly, 570.9, M, up=False)
        b.flat(poly, 571.0, M)
        for z in (555.1, 563.2):
            b.lod or b.sweep(RING, [(-0.7, z), (0.16, z + 0.05), (0.16, z + 0.3), (-0.7, z + 0.36)], M)
        b.sweep(RING, [(-0.5, 570.75), (0.1, 570.85), (0.42, 571.0), (0.42, 571.15), (-0.5, 571.2)], M)
        # the belfry's core with its arches
        x0, x1, y0, y1 = TX - 3.7, TX + 3.7, TY - 3.6, TY + 3.6
        q = [(x0, y0), (x1, y0), (x1, y1), (x0, y1)]
        b.lod or [
            b.wall(a, c, z0, z1, M, [O(math.dist(a, c) / 2, z0 + 0.3, 2.4, 5.2, 'pointed', 0.5, DARK, rise=1.8)])
            for a, c in zip(q, q[1:] + q[:1])
            for z0, _, _, z1 in LEVELS
        ]
        for x, y in ((-64.75, -5.55), (-53.2, -5.3)):
            r = 1.72
            b.lathe(x, y, [(r, 543.5), (r, 571.0), (0, 571.02)], M, 12, 40)
            if b.lod == 0:
                for z in (556.6, 559.5, 564.8, 567.8):
                    for a in (105, 45 if x > -60 else 135):
                        c, s = math.cos(math.radians(a)), math.sin(math.radians(a))
                        b.face(
                            [
                                (x + (r * 0.966 + 0.015) * c - s * u, y + (r * 0.966 + 0.015) * s + c * u, v)
                                for u, v in ((-0.13, z), (0.13, z), (0.13, z + 1.5), (-0.13, z + 1.5))
                            ],
                            DARK,
                        )
                for z in (555.1, 563.2, 570.75):
                    b.lathe(x, y, [(r - 0.02, z - 0.05), (r + 0.22, z + 0.15), (r - 0.02, z + 0.45)], M, 12, 1)
    with b.part('bell tower top'):
        for a, c in (
            ((-63.6, -16.75), (-54.1, -16.75)),
            ((-52.35, -14.1), (-52.35, -6.8)),
            ((-55.0, -4.25), (-62.9, -4.25)),
            ((-65.25, -7.2), (-65.25, -14.1)),
        ):
            balustrade(b, a, c, 571.1, 572.35)
        for x, y in ((-64.75, -5.45), (-53.1, -5.4), (-64.75, -15.6), (-52.9, -15.55)):
            pinnacle(b, x, y)
        c = 1 / math.cos(math.pi / 8)
        prof = [(5.1, 572.15), (3.35, 574.0), (2.45, 576.2), (1.7, 578.8), (0.62, 583.6)]
        b.lathe(-58.7, TY, [(5.1 * c, 571.05), (5.1 * c, 572.15)], M, 8, 1, phase=math.pi / 8)
        b.lathe(
            -58.7,
            TY,
            [(r * c, z) for r, z in (prof if b.lod == 0 else [prof[0], prof[1], prof[-1]])],
            TILE,
            8,
            1,
            phase=math.pi / 8,
        )
        b.lathe(
            -58.7,
            TY,
            [
                (0.62, 583.5),
                (0.5, 584.2),
                (0.85, 584.45),
                (0.5, 584.8),
                (1.02, 585.5),
                (0.98, 586.1),
                (0.35, 586.7),
                (0.12, 587.0),
                (0.09, 587.8),
                (0.26, 588.0),
                (0.06, 588.2),
                (0.05, 589.4),
                (0, 589.6),
            ]
            if b.lod == 0
            else [(0.62, 583.5), (0.95, 585.8), (0.2, 587.0), (0, 589.6)],
            LEAD,
            b.pick(8, 6),
            40,
        )


def balustrade(b, a, c, z0, z1):
    """The pierced parapet, as a calm slab under its rail."""
    P, l = b.on_wall(a, c)
    b._bar(P, 0, l, z0, z1, 0.22, M)


def pinnacle(b, x, y):
    """A corner turret over the gallery: eight sides, gablets, a stone spire."""
    q = ngon(x, y, 2.75)
    if b.lod:
        b.lathe(x, y, [(1.45, 571.0), (1.4, 576.0), (0, 581.6)], M, 8, 1, phase=math.pi / 8)
        return
    for i in range(8):
        a, c = q[i], q[(i + 1) % 8]
        P, l = b.on_wall(a, c)
        m = l / 2
        e = (*P(m, 0, -0.75)[:2], 576.6)
        b.face([P(0, 571.0), P(l, 571.0), P(l, 575.3), P(m, 576.7), P(0, 575.3)], M)
        b.face(
            [P(m + u, z, 0.02) for u, z in ((-0.16, 572.6), (0.16, 572.6), (0.16, 574.4), (0, 574.7), (-0.16, 574.4))],
            DARK,
        )
        b.add([P(0, 575.3), P(m, 576.7), P(l, 575.3), e], [(0, 1, 3), (1, 2, 3)], M)
        b.lathe(*a, [(0.24, 574.6), (0.0, 577.35)], M, 4, 1)
    b.lathe(x, y, [(1.25, 575.4), (0.8, 577.0), (0.12, 581.0), (0.26, 581.25), (0, 581.65)], M, 8, 1, phase=math.pi / 8)


# --- the block north of the bell tower: portal, vestibule, the tower that was never built


def west(b):
    with b.part('west block'):
        # walls: vestibule and stump
        b.wall((-65.4, 8.2), (-65.4, -4.6), Z0, 550.4, M)
        b.face(
            [(-51.0, -4.7, 536), (-51.0, 7.3, 536), (-51.0, 7.3, 551.0), (-51.0, -1.9, 555.65), (-51.0, -4.7, 555.65)],
            M,
        )
        b.wall((-53.9, -4.7), (-51.0, -4.7), 536, 555.65, M)
        b.wall((-53.9, 8.2), (-65.4, 8.2), 544.5, 550.34, M)
        b.wall((-51.0, 7.3), (-53.9, 7.3), 535, 550.3, M)
        b.wall((-53.9, 7.3), (-53.9, 8.2), 544.5, 550.35, M)
        n = O(6.6, 530.4, 1.7, 4.8, 'pointed', 0.6, rise=1.4)
        blind = O(6.6, 537.7, 2.6, 5.2, 'pointed', 0.35, M, rise=1.7)
        b.wall((-52.2, 17.05), (-65.4, 17.05), Z0, 545.8, M, [n, blind])
        b.wall((-65.4, 17.05), (-65.4, 8.0), Z0, 545.8, M, [O(4.4, 530.6, 1.5, 4.4, 'pointed', 0.5, rise=1.2)])
        b.wall((-52.2, 7.3), (-52.2, 17.05), Z0, 545.8, M)
        # roofs of the stump: a hipped tent, flared
        E = [(-66.1, 7.9), (-51.35, 7.3), (-51.35, 18.05), (-66.1, 18.05)]
        r0, r1 = (-58.75, 5.4, 551.7), (-58.75, 9.9, 551.7)
        z = 545.8
        m = 547.6
        G = [(-63.7, 7.9), (-53.6, 7.3), (-53.6, 15.15), (-63.7, 15.15)]
        for i, j in ((1, 2), (2, 3), (3, 0)):
            b.face([(*E[i], z), (*E[j], z), (*G[j], m), (*G[i], m)], OLD)
        b.face([(*G[1], m), (*G[2], m), r1, r0], OLD)
        b.face([(*G[2], m), (*G[3], m), r1], OLD)
        b.face([(*G[3], m), (*G[0], m), r0, r1], OLD)
        b.flat(Polygon(E), z, M, up=False)
        # the roof of the vestibule: ridge, hip to the west, the raised strip against the nave
        W, X1 = -66.6, -53.9
        T = (-63.5, 0.0, 554.45)
        zs, zn, zw = 552.3, 550.2, 552.1
        b.face([(-63.5, 0, 554.45), (X1, 0, 554.45), (X1, 8.22, 550.34), (W, 8.22, 550.34), (W, 4.9, zw)], OLD)
        b.face([(W, 4.9, zw), (W, -4.3, zw), T], OLD)
        b.face([(W, -4.3, zw), (X1, -4.6, zs), (X1, 0, 554.45), T], OLD)
        b.face([(X1, -1.9, 555.65), (X1, -4.7, 555.65), (-51.0, -4.7, 555.65), (-51.0, -1.9, 555.65)], OLD)
        b.face([(X1, -1.9, 555.65), (-51.0, -1.9, 555.65), (-51.0, 7.3, 551.0), (X1, 7.3, 551.0)], OLD)
        b.face(
            [
                (X1, -4.7, 552.2),
                (X1, -4.7, 555.65),
                (X1, -1.9, 555.65),
                (X1, 7.3, 551.0),
                (X1, 7.3, 550.6),
                (X1, 0, 554.4),
            ],
            M,
        )
        b.face([(-51.0, 7.3, 550.2), (X1, 7.3, 550.2), (X1, 7.3, 551.0), (-51.0, 7.3, 551.0)], M)
        b.face([(W, 8.22, 550.2), (W, -4.3, 550.2), (W, -4.3, zw), (W, 4.9, zw), (W, 8.22, 550.34)], M)
        b.flat(rect(W, -4.3, -65.3, 8.22), 550.2, M, up=False)
        b.wall((-65.3, 8.22), (W, 8.22), 550.2, 550.34, M)
    with b.part('west buttresses'):
        with b.at(-66.9, 15.8, turn=-90):
            steps(b, -1.1, 1.1, 0.1, Z0, [(-3.2, 531.0, 531.7), (-3.0, 538.0, 538.5), (-2.9, 541.8, 542.5)], 541)
        b.box(-66.95, 13.4, Z0, -62.6, 18.4, 542.0, M)
        with b.at(-64.35, 18.3, turn=180):
            steps(b, -1.1, 1.0, 0.1, Z0, [(-3.15, 531.0, 531.6), (-2.95, 538.0, 538.4), (-2.9, 542.7, 542.7)], 542)
            saddle(b, -1.1, 1.0, -2.95, 1.3, 542.7, 0.85, over=0.02)
        with b.at(-53.2, 17.0, turn=180):
            steps(b, -1.4, 1.4, 0.1, Z0, [(-2.1, 536.0, 536.4), (-2.0, 546.2, 546.2)])
            saddle(b, -1.4, 1.4, -2.1, 1.5, 546.1, 1.4)
        b.wall((-52.4, 13.1), (-48.2, 13.1), Z0, 546.97, M)
        b.wall((-48.2, 13.1), (-48.2, 16.7), Z0, 546.2, M)
        b.wall((-48.2, 16.7), (-52.4, 16.7), Z0, 546.27, M)
        b.face(
            [
                (-52.4, 16.7, 545),
                (-52.4, 13.1, 545),
                (-52.4, 13.1, 546.97),
                (-52.4, 14.8, 547.35),
                (-52.4, 16.7, 546.27),
            ],
            M,
        )
        b.face([(-48.0, 17.0, 546.1), (-52.4, 17.0, 546.1), (-52.4, 14.8, 547.35), (-48.0, 14.8, 547.35)], OLD)
        b.face([(-52.4, 13.0, 546.95), (-48.0, 13.0, 547.0), (-48.0, 14.8, 547.35), (-52.4, 14.8, 547.35)], OLD)
        b.face(
            [
                (-48.2, 13.1, 546),
                (-48.2, 16.7, 546),
                (-48.2, 16.7, 546.27),
                (-48.2, 14.8, 547.35),
                (-48.2, 13.1, 547.0),
            ],
            M,
        )
        b.box(-48.5, 13.8, Z0, -46.3, 16.4, 528.2, M)
        with b.at(-65.4, 5.8, turn=-90):
            steps(
                b,
                -1.25,
                1.2,
                0.1,
                Z0,
                [
                    (-6.45, 530.4, 531.0),
                    (-6.0, 535.9, 536.5),
                    (-5.8, 543.6, 545.2),
                    (-4.65, 551.2, 552.0),
                    (-3.6, 553.35, 553.4),
                ],
                543,
            )
        b.box(-66.95, 6.0, Z0, -65.3, 8.05, 550.5, M)
    with b.part('west portal'):
        portal(b)


def portal(b):
    """Montfalcon's portal: a deep pointed arch in steps, ogee gable, balustrade; behind the terrace a gallery with its own."""
    a, c = (-69.95, 4.7), (-69.95, -4.7)
    P, l = b.on_wall(a, c)
    m = l / 2
    zt = 543.6
    A = lambda w, h: O(m, Z0 + 1.6, w, h - 1.6 - Z0, 'pointed', 0, None, rise=w * 0.62)
    if b.lod:
        b.wall(a, c, Z0, zt, M, [O(m, Z0 + 1.6, 5.2, 12.5, 'pointed', 0.3, 'glass', rise=3.6)])
        b.box(-69.95, -4.7, 543.0, -67.2, 4.7, zt, M)
        b.wall((-67.2, 4.7), (-67.2, -4.7), zt, 551.4, M, [O(4.7, 546.0, 4.6, 4.0, 'arch', 0.3, 'glass')])
        b._bar(P, 0, l, zt, 544.95, 0.2, M)
        b._bar(b.on_wall((-67.0, 4.7), (-67.0, -4.7))[0], 0, l, 551.2, 552.55, 0.2, M)
        b.box(-67.2, -4.7, 550.8, -65.3, 4.7, 551.4, M)
        return
    w = [(7.4, 540.0, 0.0), (6.7, 539.55, -0.55), (6.0, 539.1, -1.1), (5.3, 538.65, -1.65), (4.6, 538.2, -2.2)]
    front = O(m, Z0, 7.4, 540.0 - Z0, 'pointed', 0.55, None, rise=4.3)
    b.wall(a, c, Z0, zt, M, [front])
    outline = lambda k, h: O(m, Z0, k, h - Z0, 'pointed', 0, None, rise=4.3 * k / 7.4).outline(n=10)
    for (k0, h0, d0), (k1, h1, d1) in zip(w, w[1:]):
        o0, o1 = outline(k0, h0), outline(k1, h1)
        for i in range(1, len(o0)):
            p, q, r, s = o0[i], o0[(i + 1) % len(o0)], o1[(i + 1) % len(o1)], o1[i]
            b.face([P(*p, d1), P(*q, d1), P(*r, d1), P(*s, d1)], M)
            d1 != -0.55 and b.face([P(*p, d0), P(*p, d1), P(*q, d1), P(*q, d0)][::-1], M)
    k, h, d = w[-1]
    o = outline(k, h)
    D = d - 0.5
    for i in range(1, len(o)):
        p, q = o[i], o[(i + 1) % len(o)]
        b.face([P(*p, d), P(*p, D), P(*q, D), P(*q, d)][::-1], M)
    q = O(m, 530.6, 4.6, h - 530.6, 'pointed', 0, None, rise=4.3 * 4.6 / 7.4)
    q.depth = 0.5 - d
    b.face([P(u, z, D) for u, z in q.outline()], 'glass')
    head(b, P, q, d)
    for i in (-1, 1):
        b.face(
            [
                P(m + i * 1.15 - 1.0, 525.6, D),
                P(m + i * 1.15 + 1.0, 525.6, D),
                P(m + i * 1.15 + 1.0, 529.7, D),
                P(m + i * 1.15 - 1.0, 529.7, D),
            ],
            'door',
        )
    b._block(P, m - 0.16, m + 0.16, Z0, 530.0, D + 0.25, M, back=D)
    b._block(P, m - 2.3, m + 2.3, 529.7, 530.6, D + 0.3, M, back=D)
    # ogee gable over the arch, pilasters beside it, a course of niches
    for s in (-1, 1):
        p = [
            (0, 540.3),
            (1.6, 539.4),
            (2.9, 537.6),
            (3.25, 537.9),
            (1.75, 539.95),
            (0.7, 541.0),
            (0.18, 542.9),
            (0, 543.2),
        ]
        p = [(m + s * u, z) for u, z in p]
        b.face([P(u, z, 0.18) for u, z in p][::s], M)
        for (u, z), (v, w2) in zip(p, p[1:]):
            b.face([P(u, z, 0), P(v, w2, 0), P(v, w2, 0.18), P(u, z, 0.18)][::s], M)
        b._block(P, *sorted((m + s * 4.1, m + s * 4.6)), Z0, 543.0, 0.2, M)
    b.sweep([a, c], [(-0.05, 543.1), (0.2, 543.25), (0.2, 543.6), (-0.3, 543.65)], M, closed=False)
    balustrade(b, a, c, 543.6, 544.95)
    b.flat(rect(-69.95, -4.7, -65.4, 4.7), 543.62, 'paving')
    # the gallery: a wide round arch between two pairs of small ones
    ga, gc = (-67.1, 4.7), (-67.1, -4.7)
    arcade(
        b,
        ga,
        gc,
        543.65,
        547.9,
        551.2,
        [(1.0, 1.0, 548.9), (2.25, 1.0, 549.2), (4.7, 3.1, 550.2), (7.15, 1.0, 549.2), (8.4, 1.0, 548.9)],
        0.4,
        0.13,
        thin=0.6,
    )
    b.wall((-65.45, 4.7), (-65.45, -4.7), 543.6, 551.2, M, [O(4.7, 545.2, 3.0, 4.6, 'arch', 0.3)])
    b.box(-67.3, -4.7, 551.0, -65.3, 4.7, 551.4, M, bottom=True)
    balustrade(b, (-67.0, 4.7), (-67.0, -4.7), 551.3, 552.55)


def head(b, P, q, d):
    """Four lights and the flowing head of the west window."""
    w = 0.93
    k = 0.17
    s = q.z + q.h - q.rise
    hs = [
        [
            (q.u + (i - 1.5) * (w + k) + x * w / 2, z)
            for x, z in ((-1, q.z + 0.05), (1, q.z + 0.05), (1, s + 0.1), (0, s + 0.75), (-1, s + 0.1))
        ]
        for i in range(4)
    ]
    hs += [
        flower(q.u + x, s + z, r, 4, 0.42, math.pi / 4)
        for x, z, r in ((-1.0, 1.05, 0.42), (1.0, 1.05, 0.42), (0, 1.55, 0.48))
    ]
    g = O(q.u, q.z, q.w, q.h, 'pointed', 0.5 - d, None, rise=q.rise)
    quilt(b, P, g, hs, d - 0.2)


# --- from afar: the same outline out of few pieces


def far(b):
    with b.part('far'):

        def house(
            p, z0, ze, zr, mat, foot=None
        ):  # (a box with a gabled roof, its ridge along the first side; p in the building's own frame)
            x0, y0, x1, y1 = p
            m = (y0 + y1) / 2
            b.box(x0, y0, z0, x1, y1, ze, M, top=False)
            for q in (
                [(x0, y0, ze), (x1, y0, ze), (x1, m, zr), (x0, m, zr)],
                [(x1, y1, ze), (x0, y1, ze), (x0, m, zr), (x1, m, zr)],
            ):
                b.face(q, mat)
            b.face([(x1, y0, ze), (x1, y1, ze), (x1, m, zr)], M)
            b.face([(x0, y1, ze), (x0, y0, ze), (x0, m, zr)], M)

        house((-52.0, -7.0, -6.3, 7.0), 535, 545.7, 553.7, TILE)
        for s in (-1, 1):
            with b.at() if s < 0 else b.at(mirror=True, turn=180):
                b.box(-52.3, -13.0, Z0, -6.4, -6.9, 535.5, M, top=False)
                b.face([(-52.3, -13.0, 535.5), (-6.4, -13.0, 535.5), (-6.4, -6.9, 538.7), (-52.3, -6.9, 538.7)], TILE)
                b.face([(-52.3, -6.9, 535.5), (-52.3, -13.0, 535.5), (-52.3, -6.9, 538.7)], M)
                for x in FLYERS:
                    b.box(x - 0.8, -14.2, Z0, x + 0.8, -11.0, 541.5, M)
                b.box(-42.7, -15.2, Z0, -38.5, -11.0, 543.6, M, top=False)
                b.pyramid(rect(-42.7, -15.2, -38.5, -11.0), 543.6, 551.3, M)
        b.box(-6.55, -18.3, Z0, 6.75, 18.4, 544.5, M, top=False)
        for q in (
            [(-6.6, 18.4, 544.5), (-6.6, -18.3, 544.5), (0, -18.3, 554.5), (0, 14.0, 553.5)],
            [(6.8, -18.3, 544.5), (6.8, 18.4, 544.5), (0, 14.0, 553.5), (0, -18.3, 554.5)],
            [(6.8, 18.4, 544.5), (-6.6, 18.4, 544.5), (0, 14.0, 553.5)],
        ):
            b.face(q, OLD)
        b.face([(-6.6, -18.3, 544.5), (6.8, -18.3, 544.5), (0, -18.3, 554.5)], M)
        b.face(
            [
                (3.9 * math.cos(math.radians(45 * i)), -18.4, 540.5 + 3.9 * math.sin(math.radians(45 * i)))
                for i in range(8)
            ],
            DARK,
        )
        for y in (-14.5, 14.6):
            b.box(5.35, y - 3.8, Z0, 13.0, y + 3.8, 549.5, M, top=False)
            b.pyramid(rect(5.2, y - 3.95, 13.15, y + 3.95), 549.5, 560.4, TILE)
        b.box(-6.6, -20.8, Z0, -5.0, -17.2, 549.2, M)
        # choir
        W = [(6.8, -11.4), *[at(t, 12.3) for t in (-60, -20, 15, 55)], (6.8, 11.4)]
        w = [(6.8, -7.0), *[at(t, 7.0) for t in (-70, -23, 23, 70)], (6.8, 7.0)]
        for i, (a, c) in enumerate(zip(W, W[1:])):
            b.wall(a, c, Z0 - 0.6, 534.7, M)
            b.face([(*a, 534.7), (*c, 534.7), (*w[i + 1], 538.6), (*w[i], 538.6)], OLD)
        for a, c in zip(w, w[1:]):
            b.wall(a, c, 537, 544.4, M)
            b.face(
                [(*a, 544.4), (*c, 544.4), (11.7, 0, 553.1)]
                if a[0] > 7 and c[0] > 7
                else [(*a, 544.4), (*c, 544.4), *[(11.7, 0, 553.1), (6.8, 0, 553.1)][:: 1 if a[1] < 0 else -1]],
                OLD,
            )
        # crossing tower and spire
        b.box(-6.8, -6.9, 545, 7.1, 6.9, 557.6, M)
        b.box(-6.45, -6.6, 557.5, 6.75, 6.6, 561.0, M)
        b.lathe(0.1, 0, [(5.8, 557.6), (2.8, 575.6), (0, 594.0)], SLATE, 8, 1, phase=math.pi / 8)
        for i in range(4):
            with b.at(0.15, 0, turn=90 * i):
                b.box(-7.0, -7.0, 557.5, -4.9, -4.9, 561.2, M, top=False)
                b.pyramid(rect(-7.1, -7.1, -4.8, -4.8), 561.2, 567.4, SLATE)
                b.face([(-2.7, -6.6, 561.0), (2.7, -6.6, 561.0), (0, -6.6, 565.0)], M)
                [
                    b.face(
                        [(k * 2.7, -6.6, 561.0), (0, -6.6, 565.0), (0, -3.6, 565.0), (k * 2.7, -4.6, 561.0)][::-k],
                        SLATE,
                    )
                    for k in (-1, 1)
                ]
        # bell tower
        b.box(-65.4, -16.9, Z0, -52.4, -4.5, 571.1, M)
        b.box(-66.9, -18.6, Z0, -63.5, -15.0, 556, M)
        b.box(-55.0, -18.6, Z0, -50.6, -14.4, 555.5, M)
        b.box(-70.6, -6.9, Z0, -65.4, -4.6, 545, M)
        for z0, sp, cr, z1 in LEVELS:
            for a, c in (
                ((-62.0, -16.95), (-55.6, -16.95)),
                ((-52.35, -13.7), (-52.35, -7.3)),
                ((-55.6, -4.45), (-62.0, -4.45)),
                ((-65.45, -7.3), (-65.45, -13.7)),
            ):
                P, l = b.on_wall(a, c)
                b.face([P(0, z0 + 0.3), P(l, z0 + 0.3), P(l, sp + 0.6), P(0, sp + 0.6)], DARK)
        for x, y in ((-64.75, -5.45), (-53.1, -5.4), (-64.75, -15.6), (-52.9, -15.55)):
            q = ngon(x, y, 2.6, 4)
            b.prism(q, 571.0, 576.2, M, top=False)
            b.pyramid(q, 576.2, 581.6, M)
        b.lathe(-58.7, TY, [(5.5, 571.05), (2.65, 576.2), (0.0, 587.5)], TILE, 8, 1, phase=math.pi / 8)
        # west block, portal, porch
        house((-66.0, -7.0, -52.0, 8.2), Z0, 550.3, 554.5, OLD)
        b.box(-65.6, 8.0, Z0, -52.0, 18.0, 545.7, M, top=False)
        b.pyramid(rect(-66.1, 7.9, -51.4, 18.0), 545.7, 551.7, OLD, at=(-58.75, 9.0))
        b.box(-69.95, -4.7, Z0, -65.3, 4.7, 544.9, M)
        P, l = b.on_wall((-70.0, 4.7), (-70.0, -4.7))
        b.face([P(2.1, Z0 + 3), P(7.3, Z0 + 3), P(7.3, 536), P(4.7, 539.6), P(2.1, 536)], DARK)
        b.box(-70.0, 13.4, Z0, -62.6, 19.8, 542.4, M)
        with b.at(turn=90):
            house((-18.7, 16.65, -12.0, 24.0), Z0, 533.35, 537.4, TILE)
        b.pyramid(ngon(-20.25, -14.6, 3.6, 6), 536.5, 549.0, TILE)
