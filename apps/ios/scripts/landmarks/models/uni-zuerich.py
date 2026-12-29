"""Universität Zürich, main building (Kollegiengebäude) of 1914 by Karl Moser: two wings round courts that touch at a tower under a copper dome.

Measured: swissSURFACE3D 2024 (roofs, eaves, wall lines, terraces, dome and lantern, to about 5 cm), swissBUILDINGS3D 3.0, SWISSIMAGE. Storeys, windows, loggia, bay and
portal were read off photos from solved standpoints (views/uni-zuerich.json has addresses, authors, licences) to 0.1–0.4 m.
Assumed: the windows of the sides no photo shows (north and south side of the south wing, east side of the north wing) in the rhythm of the fronts beside them.
Left out: stone joints, reliefs and statues, glazing bars, lamps, down pipes, the walls of the courts' windows, the two groups of horses and the stairs of the forecourt.
Frame: the tower's middle is (0, 0); y along the hill to the north-north-west, x uphill; the town lies at -x."""

import math
from kit.build import Opening, offset, rect

S, T, C, F, GL = 'molasse', 'tile-brown', 'copper', 'gravel', 'glass-roof'
IGNORE = [
    (
        [(-15.3, 17.1), (2.1, 17.1), (2.1, 42.6), (-15.3, 42.6)],
        469.75,
        472,
        'the railing round the flat roof in the court, too thin for the scan and the model, and small plant behind it',
    ),
    ([(-6, 18), (2.1, 18), (2.1, 28), (-6, 28)], 471.3, 474.5, 'an aerial on the flat roof in the court'),
]


def build(b):
    tower(b)
    bay(b)
    loggia(b)
    north(b)
    north_roof(b)
    portal(b)
    court(b)
    south(b)
    south_roof(b)
    terrace(b)
    apse(b)
    dormers(b)


# --- helpers


def up(b, pts, mat):
    """A roof face whichever way round it was written: it looks up."""
    n = sum(p[0] * q[1] - q[0] * p[1] for p, q in zip(pts, pts[1:] + pts[:1]))
    b.face(pts if n > 0 else pts[::-1], mat)


def slope(b, poly, axis, v0, z0, v1, z1, mat):
    """A plane that rises along x (axis 0) or y (1) from z0 at v0 to z1 at v1, cut to `poly`."""
    up(b, [(*p, z0 + (p[axis] - v0) * (z1 - z0) / (v1 - v0)) for p in poly], mat)


def run(b, pts, z0, z1, mat, ops={}):
    """Walls along a path, outside on its right; ops[i] = [(place along x or y, maker(u))]."""
    for i, (a, c) in enumerate(zip(pts, pts[1:])):
        k = 0 if abs(a[0] - c[0]) > abs(a[1] - c[1]) else 1
        q = []
        for v, f in ops.get(i, ()):
            o = f(abs(v - a[k]), b.lod)
            q += o if isinstance(o, list) else [o]
        b.wall(a, c, z0, z1, mat, q)


def flare(b, path, levels, mat):
    """The bent foot of a roof: bands along an open eave path, each (distance inwards, z)."""
    r = [[(*p, z) for p in offset(path, -d, False)] for d, z in levels]
    b.rings(r, mat, 25, closed=False)


def rows(w, n, lw, foot, top, spans, plate=0.16, depth=0.45):
    """Windows over one another in one recess between the piers, each of n lights with stone posts between; further away one pane for each storey."""

    def make(u, lod):
        if lod:
            return [Opening(u, z0, w, z1 - z0) for z0, z1 in spans]
        s = (w - lw) / (n - 1) if n > 1 else 0
        return Opening(
            u,
            foot,
            w,
            top - foot,
            depth=depth,
            plate=plate,
            lights=[Opening(u + s * (i - (n - 1) / 2), z0, lw, z1 - z0) for i in range(n) for z0, z1 in spans],
        )

    return make


def one(z, w, h, shape='rect', **k):
    return lambda u, lod: Opening(u, z, w, h, shape, **k)


A = rows(2.4, 3, 0.64, 450.0, 459.35, ((450.85, 454.35), (456.2, 459.3)))
A2 = rows(1.6, 2, 0.64, 450.0, 459.35, ((450.85, 454.35), (456.2, 459.3)))
A_UP = rows(2.4, 3, 0.64, 455.4, 459.35, ((456.2, 459.3),))
B = rows(2.3, 1, 2.1, 451.1, 464.25, ((451.4, 454.55), (456.3, 459.75), (461.55, 464.2)), plate=0.12, depth=0.34)
B_UP = rows(2.3, 1, 2.1, 456.0, 464.25, ((456.3, 459.75), (461.55, 464.2)), plate=0.12, depth=0.34)
ARCH = one(446.0, 2.1, 2.9, 'arch', depth=0.4)


def cellar(u, lod):
    return (
        [Opening(u + e * 0.72, 447.1, 0.8, 1.7) for e in (-1, 1)]
        if lod == 0
        else [Opening(u, 447.1, 2.1, 1.7)]
        if lod == 1
        else []
    )


COVE = [(-0.05, 459.45), (0.16, 459.5), (0.4, 459.62), (0.72, 459.78), (1.0, 459.98), (1.0, 460.14), (0.75, 460.34)]


def eaves(b, path, profile, tip, mat=S):
    if b.lod:
        profile = (
            [profile[0], tip] if b.lod == 2 else [profile[0], (tip[0], tip[1] - 0.14), tip]
        )  # `tip`: where the roof begins
    b.sweep(path, profile, mat, closed=False)


# --- the tower


def ring(h, z, e=0.0):
    return [(-h, -h, z), (h - e, -h, z), (h - e, h, z), (-h, h, z)]  # e: the east side stands nearer


def tower(b):
    w, e, s, n = -10.68, 10.6, -11.03, 10.96
    near = b.lod == 0

    def pair(u, lod):
        return (
            [Opening(u, z, 1.5, h, depth=0.35) for z, h in ((472.5, 1.9), (474.7, 1.15))]
            if lod < 2
            else [Opening(u, 472.5, 1.5, 3.35)]
        )

    k = [3.62 * i for i in range(-2, 3)]
    with b.part('tower'):
        run(
            b,
            [(w, n), (w, s)],
            442.4,
            478.3,
            S,
            {
                0: [(v, pair) for v in k]
                + ([(2.95, rows(1.6, 2, 0.68, 466.4, 468.8, ((466.4, 468.8),), 0.06, 0.35))] if b.lod < 2 else [])
            },
        )
        run(b, [(w, s), (e, s)], 442.4, 478.3, S, {0: [(v, pair) for v in (k[0], k[1], k[4])]})
        run(b, [(e, s), (e, n)], 452.5, 478.3, S, {0: [(v, pair) for v in k[1:]]})
        run(b, [(e, n), (w, n)], 459, 478.3, S, {0: [(v, pair) for v in k]})
    c = [(w, s), (e, s), (e, n), (w, n)]
    with b.part('gallery'):
        b.sweep(
            c,
            [(-0.05, 477.75), (0.2, 477.8), (0.72, 478.2), (0.78, 478.5), (0.6, 478.62), (0.6, 478.9)]
            if b.lod < 2
            else [(-0.05, 477.8), (0.75, 478.3), (0.75, 479.7)],
            S,
        )
        b.flat(offset(c, 0.6 if b.lod < 2 else 0.75), 478.9 if b.lod < 2 else 479.7, S)
        if near:
            for a, d in zip(c, c[1:] + c[:1]):
                l = math.dist(a, d)
                for i in range(12):
                    b.block(a, d, l * (i + 0.5) / 12 - 0.22, l * (i + 0.5) / 12 + 0.22, 477.72, 478.25, 0.62, S)
        b.balustrade(offset(c, 0.42), 478.9, 0.98, S, posts=4.3, w=0.32, gap=0.75)
    with b.part('belvedere'):
        h, E = 9.8, 0.3

        def niche(u, lod):
            return (
                Opening(
                    u,
                    479.5,
                    1.55,
                    8.3,
                    'arch',
                    0.42,
                    plate=0.26,
                    lights=[Opening(u, 480.0, 1.0, 4.6), Opening(u, 486.1, 0.9, 1.2)],
                )
                if lod == 0
                else [Opening(u, 480.0, 1.05, 4.6), Opening(u, 486.1, 0.95, 1.2)]
                if lod == 1
                else [Opening(u, 480, 1.05, 7.3)]
            )

        q = [(x, y) for x, y, _ in ring(h, 0, E)]
        run(b, q + q[:1], 478.85, 488.05, S, {i: [(v, niche) for v in (-6.4, -3.2, 0, 3.2, 6.4)] for i in range(4)})
        b.sweep(
            q,
            [(-0.05, 488.0), (0.2, 488.05), (0.72, 488.4), (0.78, 488.6)]
            if b.lod < 2
            else [(-0.05, 487.9), (0.78, 488.6)],
            C if b.lod == 2 else S,
        )
        b.rings(
            [ring(10.58, 488.6, E), ring(9.7, 489.2, E), ring(8.8, 490.05, E)]
            if near
            else [ring(10.58, 488.6, E), ring(8.8, 490.05, E)],
            C,
            20,
        )
        h = 8.85
        q = [(x, y) for x, y, _ in ring(h, 0, E)]
        run(
            b,
            q + q[:1],
            489.9,
            491.95,
            S,
            {
                i: [(v, one(490.6, 0.85, 0.85, 'round', depth=0.25)) for v in (-6.2, -3.05, 0, 3.05, 6.2)]
                for i in range(4)
            }
            if near
            else {},
        )
        b.sweep(
            q,
            [(-0.05, 491.85), (0.35, 492.1), (0.35, 492.3), (-0.3, 492.42)]
            if b.lod < 2
            else [(-0.05, 491.85), (0.2, 492.4)],
            S,
        )
    with b.part('dome'):
        p = [
            (8.95, 492.35),
            (8.5, 493),
            (8.1, 493.5),
            (7.32, 494.5),
            (6.74, 495.5),
            (6.35, 496.5),
            (5.86, 497.5),
            (5.19, 498.5),
            (4.36, 499.5),
            (3.31, 500.5),
            (2.3, 501.2),
        ]
        p = p if near else [p[i] for i in ((0, 2, 4, 6, 8, 10) if b.lod == 1 else (0, 4, 7, 10))]
        b.rings([ring(h, z, 0.5 if h < 8.9 else 0.3) for h, z in p], C, 24)
        r = ring(*p[-1], 0.5)
        b.face(r, C)
    with b.part('lantern'):
        x = -0.25
        if b.lod == 2:
            b.lathe(x, 0, [(1.7, 500.9), (1.7, 504.6), (0, 507.7)], C, 16, 30, 0.4)
            return
        b.lathe(
            x,
            0,
            [
                (2.45, 500.8),
                (2.45, 501.55),
                (2.2, 501.7),
                (1.4, 501.7),
                (1.4, 504.5),
                (1.85, 504.7),
                (1.85, 504.95),
                (1.5, 505.1),
                (1.42, 505.6),
                (1.2, 506.2),
                (0.75, 506.7),
                (0.2, 506.95),
                (0.12, 507.1),
                (0.26, 507.3),
                (0.2, 507.6),
                (0, 507.8),
            ]
            if near
            else [(2.45, 500.8), (2.45, 501.6), (1.5, 501.7), (1.5, 504.6), (1.85, 504.9), (1.3, 506.1), (0, 507.4)],
            C,
            8,
            30,
            math.pi / 8,
        )
        for i in range(8):
            with b.at(x, 0, 0, turn=45 * i):
                m = 1.4 * math.cos(math.pi / 8) + 0.02
                b.face([(m, -0.34, 502.0), (m, 0.34, 502.0), (m, 0.34, 503.7), (m, -0.34, 503.7)], 'dark')
            if near:
                with b.at(x, 0, 0, turn=45 * i + 22.5):
                    b.hull(
                        [
                            (u, v, z)
                            for v in (-0.17, 0.17)
                            for u, z in ((1.3, 501.65), (2.2, 501.65), (2.12, 503.6), (1.8, 504.55), (1.3, 504.55))
                        ],
                        C,
                    )


def bay(b):
    """The tall window of the tower to the town: six lights, four storeys."""
    x, y0, y1 = -12.2, -0.6, -8.5
    p = [(-10.68, y0), (x, y0), (x, y1), (-10.68, y1)]
    with b.part('bay'):
        w = rows(
            6.0, 6, 0.86, 451.2, 468.95, ((451.6, 454.7), (456.5, 459.3), (461.5, 464.4), (466.4, 468.8)), 0.22, 0.45
        )
        run(b, p, 450.6, 469.4, S, {1: [(-4.55, w)]})
        q = offset(p, 0.34, False)
        q[0], q[-1] = (-10.68, q[0][1]), (-10.68, q[-1][1])
        b.sweep(
            p,
            [(-0.03, 469.0), (0.1, 469.02), (0.34, 469.35), (0.34, 469.55)]
            if b.lod < 2
            else [(-0.03, 469.2), (0.34, 469.5)],
            S,
            closed=False,
        )
        a, c, d, e = [(*v, 469.53) for v in q]
        f, g = (-10.68, y0 - 1.0, 471), (-10.68, y1 + 1.0, 471)
        up(b, [a, c, f], C)
        up(b, [c, d, g, f], C)
        up(b, [d, e, g], C)


LOG = (-1.05, -4.68, -8.3)  # the middles of the loggia's three arches


def loggia(b):
    x0, x1, y0, y1 = -14.9, -10.68, 0.9, -10.5
    near = b.lod == 0
    sp = 447.0
    with b.part('loggia'):
        if not near:
            run(
                b,
                [(x0, y0), (x0, y1), (x1, y1)],
                442.4,
                450.7,
                S,
                {
                    0: [(v, one(443.0, 2.6, 6.2, 'arch' if b.lod == 1 else 'rect')) for v in LOG],
                    1: [(-12.8, one(443.0, 2.4, 6.1, 'arch' if b.lod == 1 else 'rect'))],
                },
            )
        else:
            arch = lambda d: lambda u, lod: Opening(u, sp, 2.6, 2.3, 'arch', d, None, foot=True)
            i = 0.75
            run(
                b,
                [(x0, y0), (x0, y1), (x1, y1)],
                sp,
                450.7,
                S,
                {0: [(v, arch(i)) for v in LOG], 1: [(-12.55, arch(i))]},
            )
            run(
                b,
                [(x1, y1 + i), (x0 + i, y1 + i), (x0 + i, y0)],
                sp,
                450.2,
                S,
                {1: [(v, arch(0)) for v in LOG], 0: [(-12.55, arch(0))]},
            )
            b.flat(rect(x0 + i, y1 + i, x1, y0), 450.2, S, up=False)
            b.flat(rect(x0, y1, x1, y0), 443.02, 'paving')
            edges = [y0 - 0.02, LOG[0] + 1.3, LOG[0] - 1.3, LOG[1] + 1.3, LOG[1] - 1.3, LOG[2] + 1.3, LOG[2] - 1.3, y1]
            for v, u in zip(edges[::2], edges[1::2]):
                m = (v + u) / 2
                b.box(x0 + 0.01, u, 446.45, x0 + i, v, sp, S, bottom=True)
                b.lathe(
                    x0 + i / 2,
                    m,
                    [(0.46, 443.0), (0.46, 443.25), (0.36, 443.3), (0.34, 445.95), (0.5, 446.4), (0.3, 446.46)],
                    S,
                    12,
                    40,
                )
            b.box(-11.25, y1, 443, x1, y1 + i, sp, S)
            with b.part('doors of the loggia'):
                P = [(x1 - 0.03, y0), (x1 - 0.03, y1)]
                for v in LOG:
                    arch_pane(b, P, abs(v - y0), 443.05 if v != LOG[1] else 447.1, 2.0, 448.9)
                P_, _ = b.on_wall(*P)
                u = y0 - LOG[1]
                b.face(
                    [P_(u + s, z, 0.01) for s, z in ((-0.85, 443.05), (0.85, 443.05), (0.85, 446.0), (-0.85, 446.0))],
                    'door',
                )
        p = [(x0, y0), (x0, y1), (x1, y1)]
        b.sweep(
            p,
            [(-0.05, 449.95), (0.08, 450.0), (0.28, 450.3), (0.28, 450.55), (0, 450.7)]
            if b.lod < 2
            else [(0, 450.6), (0, 451.4)],
            S,
            closed=False,
        )
        b.flat(rect(x0, y1, x1, y0), 450.7 if b.lod < 2 else 451.4, 'gravel')
        b.balustrade(offset(p, -0.2, False), 450.67, 0.85, S, closed=False, posts=3.7, w=0.32, gap=0.6)


def arch_pane(b, path, u, z0, w, top, mat='glass'):
    P, _ = b.on_wall(*path)
    b.face([P(s, z) for s, z in Opening(u, z0, w, top - z0, 'arch').outline()], mat)


# --- the north wing

GROUP_W = [
    63.5 - 4.216 * k for k in range(15)
]  # (every second one stands under a dormer, whose places are from the scan)
GROUP_S = [-28.2, -24.3, -20.4, -16.5, -12.6]
GROUP_N = [7.35, 11.3, 15.2, 19.05, 23.0, -12.8, -16.7, -20.6, -24.45, -28.3]
PX = -2.7  # the middle of the north portal


def north(b):
    with b.part('north wing'):
        up_ = [(26.0, 48.65), (26.0, 66.9), (-31.35, 66.9), (-31.35, 1.1), (-10.68, 1.1)]
        five = rows(4.4, 5, 0.72, 455.2, 459.15, ((455.5, 459.0),), 0.1, 0.4)
        door = one(449.7, 2.4, 3.8, frame=(0.75, 0.22), depth=0.6, glass='door', foot=True)
        n = [(x, A) for x in GROUP_N] + [(x, A2) for x in (3.6, -9.0)] + [(PX, five), (PX, door)]
        run(
            b,
            up_,
            449.3 if b.lod < 2 else 446.4,
            460.05,
            S,
            {
                0: [(y, A) for y in (51.8, 55.75, 59.75, 63.6)],
                1: n,
                2: [(y, A) for y in GROUP_W],
                3: [(x, A) for x in GROUP_S],
            },
        )
        run(b, [(17.6, 48.65), (26.0, 48.65)], 453.0, 460.05, S, {0: [(20.0, A_UP), (24.1, A_UP)]})
        run(b, [(17.6, 1.8), (17.6, 50.3)], 453.0, 462.9, S, {0: [(18.3 + 4.15 * i, A_UP) for i in range(7)]})
        lo = [(-11.9, 67.15), (-31.65, 67.15), (-31.65, 0.85), (-10.68, 0.85)]
        gate = one(446.2, 2.2, 2.7, 'arch', depth=0.5, glass='door', foot=False)
        run(
            b,
            lo,
            442.4,
            449.3,
            S,
            {
                0: [(x, cellar) for x in GROUP_N[5:]],
                1: [(y, cellar) for y in GROUP_W[:-2] if y != GROUP_W[3]]
                + [(GROUP_W[3], gate)]
                + [(y, q) for y in GROUP_W[-2:] for q in (ARCH, one(444.2, 1.1, 0.8))],
                2: [(x, ARCH) for x in GROUP_S],
            },
        )
        b.wall((-11.9, 66.9), (-11.9, 67.15), 446, 449.3, S)
        b.sweep(
            lo,
            [(-0.02, 449.0), (0.2, 449.12), (0.2, 449.32), (-0.32, 449.55)]
            if b.lod < 2
            else [(0, 449.2), (-0.32, 449.4)],
            S,
            closed=False,
        )
        if b.lod < 2:
            run(b, [(26.2, 48.5), (26.2, 67.1), (-11.9, 67.1)], 446.5, 449.7, S)
            b.sweep([(26.2, 48.5), (26.2, 67.1), (-11.9, 67.1)], [(0, 449.6), (-0.25, 449.8)], S, closed=False)
    with b.part('eaves of the north wing'):
        for p in (
            [(17.6, 48.65), (26.0, 48.65), (26.0, 66.9), (PX + 5.05, 66.9)],
            [(PX - 5.05, 66.9), (-31.35, 66.9), (-31.35, 1.1), (-10.68, 1.1)],
        ):
            eaves(b, p, COVE, (1.0, 460.12))
        eaves(
            b,
            [(17.6, 1.8), (17.6, 48.9)],
            [(-0.05, 462.5), (0.12, 462.55), (0.38, 462.82), (0.38, 463.0), (0.3, 463.06)],
            (0.38, 462.98),
        )


def north_roof(b):
    r, e = 469.47, 464.05
    lv = [(0, 460.12), (1.1, 460.95), (1.85, 462.1), (2.75, e)]
    lv = lv if b.lod == 0 else [lv[0], lv[1], lv[3]] if b.lod == 1 else [lv[0], lv[3]]
    with b.part('roof of the north wing'):
        flare(b, [(17.6, 47.65), (27.0, 47.65), (27.0, 67.9), (PX + 5.05, 67.9)], lv, T)
        flare(b, [(PX - 5.05, 67.9), (-32.35, 67.9), (-32.35, 0.1), (-10.68, 0.1)], lv, T)
        flare(b, [(PX + 5.05, 67.9), (PX - 5.05, 67.9)], lv[1:] if b.lod < 2 else [(1.1, 460.95), (2.75, e)], T)
        up(b, [(24.25, 65.15, e), (-29.6, 65.15, e), (-22.9, 57.5, r), (17, 57.5, r)], T)
        up(b, [(-29.6, 65.15, e), (-29.6, 2.85, e), (-22.9, 9.6, r), (-22.9, 57.5, r)], T)
        up(b, [(-29.6, 2.85, e), (-10.6, 2.85, e), (-10.6, 9.6, r), (-22.9, 9.6, r)], T)
        up(b, [(24.25, 50.4, e), (24.25, 65.15, e), (17, 57.5, r)], T)
        up(b, [(15.8, 50.4, e), (24.25, 50.4, e), (17, 57.5, r), (9.1, 57.5, r)], T)
        up(b, [(17.6, 49.97, 463.1), (17.6, 50.4, e), (15.8, 50.4, e)], T)
        slope(
            b,
            [(17.98, 1.6), (17.98, 48.9), (17.6, 48.9), (17.6, 50.4), (15.8, 50.4), (15.8, 1.6)],
            0,
            17.98,
            462.98,
            15.8,
            e,
            T,
        )
        slope(
            b, [(15.8, 1.6), (15.8, 50.4), (9.1, 57.5), (9.1, 10.9), (10.6, 10.9), (10.6, 1.6)], 0, 15.8, e, 9.1, r, T
        )
        # towards the court
        f = 468.1
        up(b, [(-22.9, 57.5, r), (9.1, 57.5, r), (8.1, 56.45, f), (-21.85, 56.45, f)], T)
        up(b, [(-22.9, 57.5, r), (-21.85, 56.45, f), (-21.85, 44.8, f), (-22.9, 44.8, r)], T)
        up(b, [(9.1, 57.5, r), (9.1, 44.8, r), (8.1, 44.8, f), (8.1, 56.45, f)], T)
        up(b, [(-22.9, 9.6, r), (-10.6, 9.6, r), (-10.6, 11.15, 464.2), (-18.8, 11.15, 464.2)], T)
        up(b, [(-22.9, 9.6, r), (-18.8, 11.15, 464.2), (-18.8, 44.8, 464.2), (-22.9, 44.8, r)], T)
        up(b, [(9.1, 10.9, r), (9.1, 44.8, r), (5.2, 44.8, 464.3), (5.2, 10.9, 464.3)], T)
        up(b, [(-18.8, 11.15, 464.2), (-17.8, 11.15, 463.9), (-17.8, 44.8, 463.9), (-18.8, 44.8, 464.2)], T)
        up(b, [(5.2, 10.9, 464.3), (5.2, 44.8, 464.3), (4.8, 44.8, 463.9), (4.8, 10.9, 463.9)], T)
        b.flat(rect(-21.85, 44.8, 8.1, 56.45), f, F)
        b.flat(rect(-18.6, 10.96, 5.0, 15.2), 464.1, F)
        if b.lod < 2:
            for x, y in ((-16.6, 55), (-12.9, 55), (-4.8, 55), (3.6, 55), (-20.2, 51), (-20.2, 46.8)):
                b.box(x - 1.05, y - 1.05, f - 0.05, x + 1.05, y + 1.05, 469.05, 'zinc', top='zinc' if b.lod else GL)
            b.box(-0.8, 46.6, f - 0.05, 3.3, 51, 468.6, 'zinc')
            b.pyramid(rect(-0.8, 46.6, 3.3, 51), 468.6, 469.7, GL)


def portal(b):
    """The north portal: a barrel vault over two pairs of columns, breaking through the eaves."""
    y0, y1, R, h = 66.9, 69.65, 5.05, 3.8
    n = b.pick(14, 8, 4)
    arc = lambda r, k: [
        (PX + r * math.cos(math.pi * i / n), 460.1 + k * math.sin(math.pi * i / n)) for i in range(n + 1)
    ]
    if b.lod == 2:
        with b.part('north portal'):
            b.hull([(x, y, z) for x, z in arc(R, h) for y in (65.4, y1)], C)
            for s in (-1, 1):
                x0, x1 = sorted((PX + s * 2.9, PX + s * 4.9))
                b.box(x0, y1 - 1.5, 449.6, x1, y1 - 0.2, 460.1, S, top=None)
        return
    with b.part('north portal'):
        b.box(PX - R, y0 - 0.05, 446.5, PX + R, y1, 449.68, S, top='paving')
        o, q = arc(R, h), arc(R - 0.95, h - 0.55)
        back = 64.9
        b.rings([[(x, y, z) for x, z in o] for y in (y1, back)], C, 40, closed=False)
        b.rings([[(x, y, z) for x, z in q] for y in (y0 - 0.02, y1)], S, 40, closed=False)
        for (o0, o1), (q0, q1) in zip(zip(o, o[1:]), zip(q, q[1:])):
            b.face([(o0[0], y1, o0[1]), (q0[0], y1, q0[1]), (q1[0], y1, q1[1]), (o1[0], y1, o1[1])], S)
        b.face([(x, y0, z) for x, z in [(q[0][0], 459.9), *q, (q[-1][0], 459.9)]][::-1], S)
        for s in (-1, 1):
            x0, x1 = sorted((PX + s * 2.78, PX + s * R))
            b.box(x0, y0 - 0.02, 458.9, x1, y1, 460.12, S, bottom=True)
            if b.lod < 2:
                b.sweep(
                    [(x0, y1), (x0, y0), (x1, y0), (x1, y1)],
                    [(-0.02, 459.55), (0.2, 459.75), (0.2, 460.0), (-0.02, 460.1)],
                    S,
                    closed=False,
                )
                b.block((x1, y1), (x0, y1), 0, x1 - x0, 459.7, 460.05, 0.2, S)
            for u in (3.35, 4.45):
                if b.lod == 2 and u > 4:
                    continue
                x = PX + s * (u if b.lod < 2 else 3.9)
                r = 0.45 if b.lod < 2 else 0.9
                if b.lod == 0:
                    b.lathe(
                        x,
                        y1 - 0.75,
                        [
                            (0.58, 449.6),
                            (0.58, 449.85),
                            (0.46, 450.0),
                            (0.42, 457.4),
                            (0.48, 457.5),
                            (0.62, 458.6),
                            (0.62, 458.92),
                        ],
                        S,
                        14,
                        40,
                    )
                else:
                    b.lathe(x, y1 - 0.75, [(r, 449.6), (r, 458.92)], S, 16 if b.lod == 2 else 12, 60)


def court(b):
    with b.part('court'):
        g = 459.4
        p = lambda y: [
            (-21.85, y, 468.1),
            (-18.8, y, 464.2),
            (-17.8, y, 463.9),
            (-17.8, y, g),
            (4.8, y, g),
            (4.8, y, 463.9),
            (5.2, y, 464.3),
            (8.1, y, 468.1),
        ]
        b.face(p(44.8), S)
        b.wall((4.8, 15.2), (-17.8, 15.2), g, 464.1, S)
        b.wall((-17.8, 15.2), (-17.8, 44.8), g, 463.9, S)
        b.wall((4.8, 44.8), (4.8, 15.2), g, 463.9, S)
        up(
            b,
            [(-17.8, 15.2, 459.5), (-17.8, 44.8, 461.0), (-14.9, 44.8, 462.4), (-14.9, 15.2, 462.4)][:0]
            or [(-17.8, 15.2, 461.2), (-14.9, 15.2, 462.6), (-14.9, 44.8, 462.6), (-17.8, 44.8, 461.2)],
            GL,
        )
        up(b, [(1.7, 15.2, 459.4), (3.0, 15.2, 459.4), (3.0, 44.8, 459.4), (1.7, 44.8, 459.4)], 'zinc')
        up(b, [(3.0, 15.2, 461.9), (4.8, 15.2, 461.0), (4.8, 44.8, 461.0), (3.0, 44.8, 461.9)], GL)
        b.wall((3.0, 44.8), (3.0, 15.2), 459.4, 461.9, 'zinc')
        b.flat(rect(-14.95, 15.2, 1.75, 17.5), g, F)
        b.flat(rect(-14.95, 42.2, 1.75, 44.8), g + 0.1, F)
        b.prism(
            [
                (-14.95, 17.5),
                (-7.1, 17.5),
                (-7.1, 29),
                (-5.9, 29),
                (-5.9, 17.5),
                (1.75, 17.5),
                (1.75, 42.2),
                (-14.95, 42.2),
            ],
            g - 0.05,
            469.4,
            'plaster',
            top=F,
        )
        b.flat(rect(-7.1, 17.5, -5.9, 29), 467.0, F)
        b.wall((-7.1, 17.5), (-5.9, 17.5), g, 467.0, 'plaster')
        b.box(-6.2, 42.2, 460, -2.8, 45.0, 468.06, 'plaster', top=F, bottom=True)
        if b.lod == 0:
            b.box(-1.0, 22.5, 469.4, 1.4, 25.2, 470.5, 'zinc')
    with b.part('east building'):
        x0, x1 = 17.6, 25.9
        b.flat(
            rect(x0, 1.9, x1, 48.5)
            if b.lod == 2
            else [(21.45, 4.6), (25.5, 4.6), (25.5, 48.5), (17.6, 48.5), (17.6, 15.5), (21.45, 15.5)],
            453.47,
            F,
        )
        run(
            b,
            [(21.45, 4.5), (x1, 4.5), (x1, 48.5)],
            446.5,
            454.3 if b.lod < 2 else 453.47,
            S,
            {1: [(8 + 4.15 * i, rows(2.4, 3, 0.64, 450.5, 453.2, ((450.7, 453.0),), 0.1, 0.35)) for i in range(10)]}
            if b.lod < 2
            else {},
        )
        if b.lod < 2:
            b.wall((x1 - 0.4, 48.5), (x1 - 0.4, 4.9), 453.5, 454.3, S)
            b.wall((x1 - 0.4, 4.9), (21.45, 4.9), 453.5, 454.3, S)
            b.flat([(21.45, 4.5), (x1, 4.5), (x1, 48.5), (x1 - 0.4, 48.5), (x1 - 0.4, 4.9), (21.45, 4.9)], 454.3, S)
        b.box(17.6, 1.9, 446.5, 21.45, 15.5, 460.92, S, top=F)
        b.box(21.05, 2.75, 460.85, 21.45, 15.5, 461.48, S) if b.lod < 2 else None


# --- the south wing

GROUP_B = [-13.6 - 3.77 * k for k in range(14)]
FACE = [(-7.05, -11.03), (-7.05, -65.75), (45.2, -65.75), (45.2, 1.9), (10.6, 1.9)]


def south(b):
    with b.part('south wing'):
        e = [(y, B) for y in (-62.6, -58.8, -55.0, -51.2, -47.4, -43.6, -20.25, -16.5, -12.7, -8.9, -5.1, -1.35)]
        run(
            b,
            FACE,
            443.8,
            465.1,
            S,
            {
                0: [(y, B) for y in GROUP_B],
                1: [(-4.2 + 3.84 * k, B) for k in range(13)],
                2: e,
                3: [(x, B) for x in (42.55, 38.71, 34.87, 31.03, 27.2)] + [(23.4, B_UP)],
            },
        )
        if b.lod < 2:
            b.sweep(
                [(-7.05, -66.1), (-7.05, -65.75), (45.2, -65.75), (45.2, -40.75)][1:],
                [(-0.02, 450.35), (0.14, 450.45), (0.14, 450.7), (-0.02, 450.8)],
                S,
                closed=False,
            )
    with b.part('eaves of the south wing'):
        eaves(
            b,
            FACE,
            [
                (-0.05, 464.65),
                (0.15, 464.7),
                (0.32, 464.95),
                (0.72, 465.12),
                (0.85, 465.28),
                (0.85, 465.47),
                (0.6, 465.64),
            ],
            (0.85, 465.45),
        )


def south_roof(b):
    r, e = 474.87, 469.35
    lv = [(0, 465.45), (1.2, 466.2), (1.8, 467.2), (2.55, e)]
    lv = lv if b.lod == 0 else [lv[0], lv[1], lv[3]] if b.lod == 1 else [lv[0], lv[3]]
    x0, x1, y0, y1 = 1.35, 36.5, -57.4, -6.5
    a0, a1, b0, b1 = -5.35, 43.5, -64.05, 0.2
    with b.part('roof of the south wing'):
        if b.lod < 2:
            flare(b, [(-7.9, -11.03), (-7.9, -66.6), (46.05, -66.6), (46.05, 2.75), (36, 2.75)], lv, T)
            flare(b, [(36, 2.75), (10.6, 2.75)], [(0, 465.45), (1.15, 466.15), (1.15, 469.45)], T)
            up(b, [(10.6, 1.6, 469.45), (38, 1.6, 469.45), (35, -3.3, 472.2), (10.6, -3.3, 472.2)], T)
            b.face([(38, 1.6, 466.15), (38, 1.6, 469.45), (35, -3.3, 472.2), (37.14, b1, e), (37.97, 1.55, 466.2)], T)
            b.wall((38, 1.6), (36, 1.6), 466.15, 469.45, T)
            slope(b, [(35, -3.3), (37.14, b1), (a1, b1), (x1, y1), (10.6, y1), (10.6, -3.3)], 1, b1, e, y1, r, T)
        else:
            flare(b, [(-7.9, -11.03), (-7.9, -66.6), (46.05, -66.6), (46.05, 2.75), (10.6, 2.75)], lv, T)
            up(b, [(10.6, b1, e), (a1, b1, e), (x1, y1, r), (10.6, y1, r)], T)
        up(b, [(a0, -11.03, e), (a0, b0, e), (x0, y0, r), (x0, -11.03, r)], T)
        up(b, [(a0, b0, e), (a1, b0, e), (x1, y0, r), (x0, y0, r)], T)
        up(b, [(a1, b0, e), (a1, b1, e), (x1, y1, r), (x1, y0, r)], T)
        s, g = 471.4, 469.4
        w = lambda z: x0 + (r - z) / 1.2
        o = lambda z: x1 - (r - z) / 0.92
        ys, yn = -54.7, -9.4
        up(b, [(x0, -11.03, r), (x0, y0, r), (w(s), ys, s), (w(s), -53.9, s), (w(g), -53.9, g), (w(g), -11.03, g)], T)
        up(b, [(x0, y0, r), (x1, y0, r), (o(s), ys, s), (w(s), ys, s)], T)
        up(
            b,
            [
                (x1, y0, r),
                (x1, y1, r),
                (o(s), yn, s),
                (o(s), -10.6, s),
                (o(g), -10.6, g),
                (o(g), -53.9, g),
                (o(s), -53.9, s),
                (o(s), ys, s),
            ],
            T,
        )
        up(b, [(x1, y1, r), (10.6, y1, r), (10.6, yn, s), (o(s), yn, s)], T)
        b.flat(rect(w(s), ys, o(s), -53.9), s, 'zinc')
        b.flat(rect(10.6, -10.6, o(s), yn), s, 'zinc')
        b.flat(rect(w(g), -53.9, 7, -11.03), g, 'zinc')
        b.flat(rect(29.4, -53.9, o(g), -10.6), g, 'zinc')
        b.face([(w(s), -53.9, s), (w(g), -53.9, g), (7, -53.9, g), (7, -53.9, 470), (9.61, -53.9, s)][::-1], 'zinc')
        b.face(
            [(26.753, -53.9, s), (29.4, -53.9, 469.9), (29.4, -53.9, g), (o(g), -53.9, g), (o(s), -53.9, s)][::-1],
            'zinc',
        )
        b.face([(26.753, -10.6, s), (29.4, -10.6, 469.9), (29.4, -10.6, g), (o(g), -10.6, g), (o(s), -10.6, s)], 'zinc')
    with b.part('glass roof'):
        t, xm, h = 475.85, 17.9, 473.3
        p, q = 13.15, 23.4
        up(
            b,
            [
                (7, -11.03, 470),
                (7, -53.9, 470),
                (p, -53.9, h),
                (xm, -49, t),
                (xm, -15.5, t),
                (p, -10.6, h),
                (10.6, -10.6, 471.93),
                (10.6, -11.03, 471.93),
            ],
            GL,
        )
        up(
            b,
            [(29.4, -53.9, 469.9), (29.4, -10.6, 469.9), (q, -10.6, h), (xm, -15.5, t), (xm, -49, t), (q, -53.9, h)],
            GL,
        )
        up(b, [(p, -53.9, h), (q, -53.9, h), (xm, -49, t)], GL)
        up(b, [(p, -10.6, h), (q, -10.6, h), (xm, -15.5, t)], GL)
        b.face([(9.61, -53.9, 471.4), (26.753, -53.9, 471.4), (q, -53.9, h), (p, -53.9, h)], 'zinc')
        b.face(
            [(10.6, -10.6, 471.4), (26.753, -10.6, 471.4), (q, -10.6, h), (p, -10.6, h), (10.6, -10.6, 471.93)][::-1],
            'zinc',
        )
        b.wall((7, -11.03), (7, -53.9), g, 470, 'zinc')
        b.wall((29.4, -53.9), (29.4, -10.6), g, 469.9, 'zinc')
        if b.lod == 0:
            for y in (-48, -39.5, -32, -24.5, -16.5):
                b.box(xm - 0.55, y - 0.7, 475.4, xm + 0.55, y + 0.7, 476.45, 'zinc')
    if b.lod < 2:
        with b.part('chimneys'):
            for u0, v0, u1, v1, z0, z1 in (
                (2.2, -53.2, 3.2, -51, 472, 475),
                (2.2, -33.6, 3.2, -30.9, 472, 475),
                (2.2, -18.8, 3.2, -16.2, 472, 475),
                (34.6, -45.3, 35.4, -42, 472.4, 474.8),
                (34.6, -24.5, 35.4, -22.6, 472.4, 474.8),
                (34.6, -14, 35.4, -12.2, 472.4, 474.8),
                (15.6, -8, 17.6, -7, 472.6, 474.7),
                (19.5, -8, 22, -7, 472.6, 474.7),
                (25.3, -8, 28.3, -7, 472.6, 474.7),
                (34, -55.6, 39.4 - 4.0, -54.9, 471.4, 474.8),
                (4.2, -40.1, 5.2, -35.4, 469.8, 474.2),
            ):
                b.box(u0, v0, z0, u1, v1, z1, 'zinc')


def terrace(b):
    x, y0, y1 = -10.55, -11.03, -66.0
    near = b.lod < 2
    with b.part('terrace'):
        win = lambda u, lod: Opening(u, 444.2, 3.5, 5.0, 'arch' if lod < 2 else 'rect', 0.5)
        run(
            b,
            [(x, y0), (x, y1), (-7.05, y1)],
            442.4,
            450.7 if near else 451.5,
            S,
            {
                0: [(y, win) for y in (-23.3, -31.8, -40.3, -49.0, -57.6)]
                + (
                    [
                        (-15.0, one(443.05, 1.7, 3.7, glass='door', depth=0.4, foot=True)),
                        (-15.0, one(447.35, 2.3, 1.7, 'segment', depth=0.35)),
                    ]
                    if near
                    else []
                )
            },
        )
        b.flat(rect(x, y1, -7.05, y0), 450.7 if near else 451.5, 'gravel')
        b.wall((-7.05, y1), (-7.05, -65.75), 443.8, 450.7, S)
        if near:
            p = [(x, y0), (x, y1), (-7.05, y1)]
            b.sweep(p, [(-0.05, 450.2), (0.08, 450.25), (0.25, 450.45), (0.25, 450.6), (0, 450.7)], S, closed=False)
            b.balustrade(offset(p, -0.35, False), 450.67, 0.88, S, closed=False, posts=4.25, w=0.32, gap=0.75)


# --- the apse of the great hall


def apse(b):
    cx, cy, R = 47.85, -31.95, 8.8
    near = b.lod == 0
    bays = (-78, -52, -26, 0, 26, 52, 78)
    sg = b.pick(28, 14, 7)
    arc = lambda r, x: (
        [(x, cy - r)]
        + [
            (cx + r * math.cos(t), cy + r * math.sin(t))
            for t in (math.radians(-90 + 180 * i / sg) for i in range(sg + 1))
        ]
        + [(x, cy + r)]
    )
    with b.part('apse'):
        u = lambda a: R * math.radians(a + 90)
        ops = []
        for a in bays:
            up_ = Opening(u(a), 460.9, 2.2, 5.75, 'arch', 0.4)
            mid = Opening(u(a), 456.7, 2.2, 2.9, depth=0.35)
            d = abs(a) < 30
            ops += [up_, mid] if b.lod < 2 else [Opening(u(a), 457.0, 2.2, 9.6)]
            if b.lod < 2:
                ops.append(
                    Opening(u(a), 449.9, 1.9, 2.75, depth=0.7, glass='door') if d else Opening(u(a), 451.4, 2.0, 2.9)
                )
        b.bow(cx, cy, R, -90, 90, 448.8, 467.6, S, ops, 1.6 if near else 2.0 if b.lod == 1 else 4.0)
        for s in (-1, 1):
            p = [(45.2, cy + s * R), (cx, cy + s * R)]
            b.wall(*(p if s < 0 else p[::-1]), 448.8, 467.6, S)
        if b.lod < 2:
            for a in (-91, -65, -39, -13, 13, 39, 65, 91):
                if abs(a) > 90 and not near:
                    continue
                with b.at(cx, cy, 0, turn=a):
                    for k in (-0.42, 0.42) if near else (0,):
                        w = 0.3 if near else 0.75
                        b.box(R - 0.2, k - w, 449.0, R + 0.16, k + w, 465.2, S)
                    if near:
                        b.box(R - 0.2, -0.85, 465.2, R + 0.24, 0.85, 465.55, S, bottom=True)
        if near:
            for a in (-26, 0, 26):
                with b.at(cx, cy, 0, turn=a):
                    b.box(R - 0.3, -1.45, 453.2, R + 0.32, 1.45, 455.95, S, bottom=True)
                    b.box(R - 0.3, -1.65, 455.95, R + 0.5, 1.65, 456.25, S, bottom=True)
                    for s in (-1, 1):
                        y0, y1 = sorted((s * 1.02, s * 1.5))
                        b.box(R - 0.3, y0, 449.0, R + 0.4, y1, 453.2, S)
        b.sweep(
            arc(R, 44.6),
            [(-0.05, 467.1), (0.2, 467.15), (0.3, 467.4), (0.8, 467.72), (0.9, 467.95), (0.9, 468.12), (0.6, 468.22)]
            if near
            else [(-0.05, 467.2), (0.88, 467.95), (0.6, 468.2)],
            S,
            closed=False,
        )
    with b.part('roof of the apse'):
        z, xr = 478.97, 36.7
        r2 = 7.1
        e2 = z - 0.888 * r2
        rr = 6.25
        zz = 472.85
        low = [(9.67, 468.02), (9.1, 468.5), (8.2, 469.3), (7.6, 470.6), (r2, e2)]
        low = low if near else [low[0], low[2], low[4]] if b.lod == 1 else [low[0], low[4]]
        b.rings([[(*p, h) for p in arc(r, 39)] for r, h in low], T, 25, closed=False)
        top = arc(r2, xr)
        n = len(top)
        for i in range(1, n - 2):
            b.add([(*top[i], e2), (*top[i + 1], e2), (cx, cy, z)], [(0, 1, 2)], T, 30)
        up(b, [(xr, cy - r2, e2), (cx, cy - r2, e2), (cx, cy, z), (xr, cy, z)], T)
        up(b, [(cx, cy + r2, e2), (xr, cy + r2, e2), (xr, cy, z), (cx, cy, z)], T)
        for s in (-1, 1):
            q = [(xr, cy, z), (xr, cy + s * r2, e2), (xr, cy + s * rr, zz)]
            b.face(q if s > 0 else q[::-1], T)  # where its round end is a little steeper
        m = b.pick(14, 8, 4)
        w = [
            (xr + rr * math.cos(t), cy + rr * math.sin(t))
            for t in (math.radians(90 + 180 * i / m) for i in range(m + 1))
        ]
        b.rings([[(*p, 469.5) for p in w], [(*p, zz) for p in w]], T, 30, closed=False)
        for p, q in zip(w, w[1:]):
            b.add([(*p, zz), (*q, zz), (xr, cy, z)], [(0, 1, 2)], T, 30)


# --- dormers


def dormers(b):
    if b.lod == 2:
        return
    with b.part('dormers'):
        k = 1.35
        for f, c, vs in (
            (270, -32.35, (8.7, 17.15, 25.6, 34.1, 42.45, 50.95, 59.25)),
            (0, 67.8, (-24.4, -20.6, -16.7, -12.8, 7.35, 11.4, 15.1, 19.0)),
            (180, 0.05, (-28.15, -24.25, -20.3, -16.45)),
            (90, 26.95, (51.8, 55.7, 59.75, 63.6)),
        ):
            for v in vs:
                dormer(b, f, c, v, k, 461.25, 463.05)
        for f, c, vs in (
            (270, -7.9, (-13.65, -21.25, -28.75, -36.2, -43.85, -51.3, -58.75)),
            (90, 45.95, (-5.1, -12.7, -20.25, -43.6, -51.2, -58.8)),
            (180, -66.6, (-0.4, 7.1, 14.7, 22.5, 30.1, 38.0)),
        ):
            for v in vs:
                dormer(b, f, c, v, k, 466.35, 468.05)


def dormer(b, face, c, v, k, z0, z1):
    """A small dormer with a hipped hood that stands out on all sides."""
    x, y = {270: (c + k, v), 90: (c - k, v), 0: (v, c - k), 180: (v, c + k)}[face]
    w, o, d = 0.88, 0.35, 2.0
    with b.at(x, y, 0, turn=180 - face):
        b.wall(
            (-w, 0),
            (w, 0),
            z0 - 0.35,
            z1,
            C,
            [Opening(w, z0 + 0.1, 1.35, z1 - z0 - 0.25, depth=0.12)]
            if b.lod == 0
            else [Opening(w, z0 + 0.1, 1.35, z1 - z0 - 0.25)],
        )
        for s in (-1, 1):
            q = [(s * w, 0, z0 - 0.35), (s * w, d, z1), (s * w, 0, z1)]
            b.face(q if s > 0 else q[::-1], T)
        e, t = w + o, 0.08
        r = [(-e, -o), (e, -o), (e, d + 0.5), (-e, d + 0.5)]
        m = [(0, 0.75, z1 + 0.68), (0, d + 0.5, z1 + 0.68)]
        q = [(*p, z1 + t) for p in r]
        if b.lod == 1:
            b.flat(r, z1 + t, C, up=False)
        b.face([q[0], q[1], m[0]], T)
        b.face([q[1], q[2], m[1], m[0]], T)
        b.face([q[3], q[0], m[0], m[1]], T)
        if b.lod == 0:
            b.flat(r, z1, C, up=False)
            for i in (3, 0, 1):
                p, u = r[i], r[(i + 1) % 4]
                b.face([(*p, z1), (*u, z1), (*u, z1 + t), (*p, z1 + t)], C)
