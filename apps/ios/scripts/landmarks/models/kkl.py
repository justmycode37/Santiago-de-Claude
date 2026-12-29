"""KKL, Kultur- und Kongresszentrum Luzern (Jean Nouvel, 1995 to 2000): three buildings side by side under one great roof that reaches 25 m out over the square and the lake.

Measured: swissSURFACE3D 2020 (every plane of the roof, its fifteen beams, sheds and glass ridges, the western and southern fronts), SWISSIMAGE 2024.
What stands under the roof the laser hardly sees. It was measured from photos: the northern fronts, the two lift towers and the height of the ceiling
from three pictures of one afternoon solved together (Bybbisch94, "20240906.Ansichten von Luzern.-011.1" to "-011.3", CC BY 4.0), the eastern
front from the air (Beat Ruest, "Aerial view of KKL Luzern with Pilatus", CC BY 4.0). Only looked at: OttoKrueja, "Culture and Congress Centre"
(CC BY-SA 3.0), Ludovic Delot, "KKL Luzern in Lucerne (2025-12-12, DLTL4678)" (CC BY-SA 4.0); all on Wikimedia Commons.
No photo of the southern front was found: its storeys are from the scan, the division between them is assumed to be that of the western one.
Left out: the banners on the lift towers, the café's pergola on the quay, the basins and decks of the square.
Frame: turned 6.3°, x to the east along the lake front, y to the north. Square 435.4, ceiling 456.4, top 460.8."""

import math
from shapely.geometry import Polygon
from kit.build import Opening as O, rect

W, E, N, S = -53.45, 53.6, 56.7, -56.3  # the edge of the roof
CEIL, EDGE, GROUND = 456.4, 456.73, 434.9
UP = CEIL + 0.1  # walls end a little above the ceiling
BEAMS = [36.5 - 5.398 * i for i in range(15)]  # their middles, from the east
MAIN = [BEAMS[i] for i in (0, 1, 7, 8, 13, 14)]  # those that run on to the southern edge
HALF = 0.41
ROOF, RIM, PANEL, GLASS = 'zinc', 'copper', 'steel', 'glass-wall'
north = lambda y: EDGE + 0.0954 * (N - y)  # the slope to the lake
south = lambda y: 460.03 - 0.0815 * (19 - y)  # the one behind the ridge, down to y = 1.2
inner = lambda y: 459.515 + 0.0182 * y  # where the eastern slope begins, at the first beam
SHEDS = [
    (1.2, 457.53),
    (-0.2, 457.53),
    (-0.2, 458.45),
    (-7.2, 458.45),
    (-7.2, 457.53),
    (-11.2, 457.53),
    (-11.2, 458.45),
    (-18.2, 458.45),
    (-18.2, 457.53),
    (-21.95, 457.53),
    (-21.95, 458.45),
    (-28.95, 458.45),
    (-28.95, 457.53),
    (-32.75, 457.53),
    (-32.75, 458.45),
    (-39.7, 458.45),
    (-39.7, 457.53),
    (-41.25, 457.53),
    (-41.25, 458.57),
    (-47.75, 458.07),
    (-55.95, 458.5),
]
ROWS = [
    (1.2, south(1.2)),
    (-6.7, 458.97),
    (-15.0, 458.43),
    (-22.5, 458.82),
    (-31.5, 458.26),
    (-39.0, 458.62),
    (-47.75, 458.07),
    (-55.95, 458.5),
]


SOUTH, SET = -55.95, -53.35  # the southern fronts, and the ground floor set back under them


def build(b):
    roof(b)
    beams(b)
    glazing(b)
    congress(b)
    middle(b)
    hall(b)
    towers(b)


def strip(b, x0, x1, prof, mat):
    """A roof between two beams: a line of (y, z) from north to south, drawn out from x0 to x1."""
    for (y0, z0), (y1, z1) in zip(prof, prof[1:]):
        b.face([(x0, y1, z1), (x1, y1, z1), (x1, y0, z0), (x0, y0, z0)], mat)


def roof(b):
    wz = lambda x, y: 464.98 + 0.095 * x - 0.0575 * max(y, 22.0)  # the western slope
    A, C, w0, e0 = BEAMS[-1], BEAMS[0], 22.9, 23.1
    hw = lambda y: W + (N - y) / (N - w0) * (A - W)
    he = lambda y: E - (N - y) / (N - e0) * (E - C)
    r = 53.3
    with b.part('roof'):
        b.face([(hw(r), r, north(r)), (he(r), r, north(r)), (E, N, EDGE), (W, N, EDGE)], RIM)
        b.face([(A, w0, north(w0)), (C, e0, north(e0)), (he(r), r, north(r)), (hw(r), r, north(r))], ROOF)
        b.face([(A, 21.9, 460.03), (C, 21.9, 460.03), (C, e0, north(e0)), (A, w0, north(w0))], ROOF)
        strip(b, A, C, [(21.9, 460.03), (19, 460.03), (1.2, south(1.2))], ROOF)
        # west
        b.face([(W, N, EDGE), (W, 22, wz(W, 22)), (A, 22, 460.0), (A, w0, north(w0))], ROOF)
        b.face([(W, 22, wz(W, 22)), (W, 1.7, wz(W, 22)), (A, 18, south(18)), (A, 22, 460.0)], ROOF)
        b.face([(W, 1.7, wz(W, 22)), (W, 1.2, wz(W, 22)), (A, 1.2, south(1.2)), (A, 18, south(18))], ROOF)
        b.face([(W + 0.4, 1.2, south(1.2)), (A, 1.2, south(1.2)), (W + 0.4, 1.2, wz(W, 22))], ROOF)
        # east: a surface that turns a little, flatter to the south
        ys = b.pick([e0, 10, -4, -18, -32, -45, S], [e0, 0, -28, S], [e0, S])
        m = 50.3
        k = (m - C) / (E - C)
        v = []
        for y in ys:
            v += [(C, y, inner(y)), (m, y, inner(y) + (EDGE - inner(y)) * k), (E, y, EDGE)]
        q = lambda i, j: [(3 * i + j, 3 * i + 3 + j, 3 * i + 4 + j), (3 * i + j, 3 * i + 4 + j, 3 * i + 1 + j)]
        n = len(ys) - 1
        b.add(v, [t for i in range(n) for t in q(i, 0)], ROOF, crease=30)
        b.add(v, [t for i in range(n) for t in q(i, 1)], RIM, crease=30)
        H, M = (he(r), r, north(r)), v[1]
        b.face([(E, N, EDGE), H, M, (E, e0, EDGE)], RIM)
        b.face([H, (C, e0, inner(e0)), M], ROOF)
        # the southern half between the beams
        step = [(1.2, south(1.2))] + SHEDS
        far = [(1.2, south(1.2)), (1.2, 458.45), (-41.25, 458.4), (-47.75, 458.07), (-55.95, 458.5)]
        for x0, x1, p in ((W + 0.4, BEAMS[14], step), (BEAMS[13], BEAMS[8], step), (BEAMS[7], BEAMS[1], ROWS)):
            strip(b, x0, x1, p if b.lod < 2 else far, ROOF)
        for x0, x1 in ((BEAMS[14], BEAMS[13]), (BEAMS[8], BEAMS[7]), (BEAMS[1], BEAMS[0])):
            strip(
                b,
                x0,
                x1,
                [(1.2, south(1.2)), (1.2, 457.7), (-47.0, 457.7), (-47.0, 458.5), (-51.7, 458.25), (-55.95, 458.5)]
                if b.lod < 2
                else far,
                ROOF,
            )
        if b.lod == 2:
            b.face(
                [
                    (C, 17, inner(17)),
                    (C, 1.2, 458.45),
                    (C, -41.25, 458.4),
                    (C, -47.75, 458.07),
                    (C, -55.95, 458.5),
                    (C, -55.95, inner(-55.95)),
                ],
                RIM,
            )
            b.face([(C, 17, inner(17)), (C, e0, inner(e0)), (C, 21.9, 460.03), (C, 19, 460.03)], ROOF)
        # the edge: thin to the lake, higher where the roof rises behind it
        T = 458.64
        u = wz(W, 22)
        for ring in ([(W, N), (E, N)], [(E, N), (E, S)]):
            (x0, y0), (x1, y1) = ring
            b.face([(x1, y1, CEIL), (x0, y0, CEIL), (x0, y0, EDGE), (x1, y1, EDGE)], RIM)
        b.face([(W, N, CEIL), (W, S, CEIL), (W, S, T), (W, 1.2, T), (W, 1.2, u), (W, 22, u), (W, N, EDGE)], RIM)
        b.face([(W, S, CEIL), (E, S, CEIL), (E, S, EDGE), (C, S, inner(S)), (C, S, T), (W, S, T)], RIM)
        b.face([(W, S, T), (W + 0.4, S + 0.35, T), (W + 0.4, 1.2, T), (W, 1.2, T)], RIM)
        b.face([(W, S, T), (C, S, T), (C, S + 0.35, T), (W + 0.4, S + 0.35, T)], RIM)
        b.face([(W + 0.4, S + 0.35, 457.4), (W + 0.4, 1.2, 457.4), (W + 0.4, 1.2, T), (W + 0.4, S + 0.35, T)], RIM)
        b.face([(C, S + 0.35, 458.3), (W + 0.4, S + 0.35, 458.3), (W + 0.4, S + 0.35, T), (C, S + 0.35, T)], RIM)
        b.face([(W, 1.2, T), (W + 0.4, 1.2, T), (W + 0.4, 1.2, 458.5), (W, 1.2, 458.5)], RIM)
    with b.part('ceiling'):
        hole = rect(31.6, -46.5, 36.0, -0.5)
        flat = Polygon(rect(W, S, E, N))
        if b.lod == 2:
            b.flat(flat, CEIL, 'aluminium', up=False)
            return
        b.flat(flat.difference(Polygon(hole)), CEIL, 'aluminium', up=False)
        b.flat(hole, CEIL + 0.5, 'glass-roof', up=False)
        p = hole[::-1]
        for a, c in zip(p, p[1:] + p[:1]):
            b.face([(*a, CEIL), (*c, CEIL), (*c, CEIL + 0.5), (*a, CEIL + 0.5)], 'aluminium')


def beams(b):
    """The ribs of green copper on the roof: they grow out of the slope to the lake; six of them run on, always lower, to the southern edge."""
    if b.lod == 2:
        return
    with b.part('beams'):
        for x in BEAMS:
            top = [(51.0, 457.42), (24.2, 460.77), (19.0, 460.79)] + (
                [(-55.95, 458.84)] if x in MAIN else [(17.2, 460.79), (0.9, 458.62)]
            )
            low = [(51.0, 457.2), (24.2, 459.6), (19.0, 459.6)] + (
                [(1.2, 457.2), (-55.95, 457.2)] if x in MAIN else [(0.9, 458.4)]
            )
            ring = [(y, z) for y, z in top] + low[::-1]
            l, r = x - HALF, x + HALF
            b.face([(r, y, z) for y, z in ring], RIM)
            b.face([(l, y, z) for y, z in ring][::-1], RIM)
            strip(b, l, r, top, RIM)
            y, z = top[0]
            b.face([(r, y, 457.2), (l, y, 457.2), (l, y, z), (r, y, z)], RIM)
            y, z = top[-1]
            b.face([(l, y, low[-1][1]), (r, y, low[-1][1]), (r, y, z), (l, y, z)], RIM)


def glazing(b):
    """Three glass ridges between the main beams, and the panes in the slopes."""
    if b.lod == 2:
        return
    with b.part('glass roofs'):
        for i, (w, e) in enumerate(((14, 13), (8, 7), (1, 0))):
            x0, x1 = BEAMS[w] + HALF, BEAMS[e] - HALF
            m = (x0 + x1) / 2
            for y1, y0 in (
                [(0.6, -46.93)] if i < 2 or b.lod else [(1.0 - 5.36 * j, 1.0 - 5.36 * j - 4.75) for j in range(9)]
            ):
                p = [(x0, 457.86), (m, 458.52), (x1, 457.86)]
                b.face([(x0, y1, 457.86), (x0, y0, 457.86), (m, y0, 458.52), (m, y1, 458.52)], 'glass-roof')
                b.face([(m, y1, 458.52), (m, y0, 458.52), (x1, y0, 457.86), (x1, y1, 457.86)], 'glass-roof')
                b.face([(x0, y0, 457.6), (x1, y0, 457.6)] + [(x, y0, z) for x, z in p[::-1]], RIM)
                b.face([(x1, y1, 457.6), (x0, y1, 457.6)] + [(x, y1, z) for x, z in p], RIM)
        for x, y, z0, z1, w in (
            ((-45.75, -0.1, 458.4, 461.35, 0.22), (0.75, -48.05, 457.9, 460.35, 0.16)) if b.lod == 0 else ()
        ):
            b.lathe(
                x, y, [(0.06, z0), (0.06, z1 - 0.2), (w, z1 - 0.18), (w, z1), (0, z1 + 0.02)], 'white-metal', 8
            )  # two little masts
        for x0, x1 in ((0.0, 4.55 - 0.85), (26.35, 29.9)):
            pane(b, x0 + 0.1, x1, 2.0, 6.5, south)


def pane(b, x0, x1, y0, y1, z, h=0.1):
    q = [(x0, y0), (x1, y0), (x1, y1), (x0, y1)]
    b.face([(x, y, z(y) + h) for x, y in q], 'glass-roof')
    for (a, c), (d, e) in zip(q, q[1:] + q[:1]):
        b.face([(a, c, z(c) - 0.05), (d, e, z(e) - 0.05), (d, e, z(e) + h), (a, c, z(c) + h)], RIM)


def grid(b, a, c, z1, z0=GROUND):
    """The fronts of steel gratings before glass, glass all over: one plain wall, without lines for its floors and posts. a – c is the line of the glass."""
    P, l = b.on_wall(a, c)
    b.face([P(0, z0), P(l, z0), P(l, z1), P(0, z1)], GLASS)


def congress(b):
    """The western building, with the art museum on top: steel gratings before glass, flush with the roof's edge; a terrace at the northern end."""
    x0, x1, y1, yt, ys = -53.17, -39.25, 40.1, 31.2, -55.95
    top = 454.75
    with b.part('congress'):
        grid(b, (x0, y1), (x0, yt), top)
        grid(b, (x0, yt), (x0, SET), UP)
        grid(b, (x0, SET), (x0, ys), UP, z0=443.6)
        grid(b, (x1, y1), (x0, y1), top)
        grid(b, (x1, yt), (x1, y1), top)
        grid(b, (x1, -3.0), (x1, yt), UP)
        flank(b, x1, -3.0, -1, PANEL)
        under(b, x0, x1, ys)
        b.face([(x1, yt, 453.55), (x0, yt, 453.55), (x0, yt, UP), (x1, yt, UP)], GLASS)
        if b.lod == 2:
            b.flat(rect(x0, yt, x1, y1), top, PANEL)
            return
        b.flat(rect(x0, yt, x1, y1), 453.55, 'gravel')
        t = 0.2
        for a, c in (((x0, yt), (x0, y1)), ((x0, y1), (x1, y1)), ((x1, y1), (x1, yt))):
            P, l = b.on_wall(a, c)
            b.face([P(0, 453.5, t), P(l, 453.5, t), P(l, top, t), P(0, top, t)], PANEL)
            b.face([P(0, top, t), P(l, top, t), P(l, top, -0.25), P(0, top, -0.25)], PANEL)
        for x, y in ((-46.2, 36.8), (-43.2, 34.0)):
            b.lathe(x, y, [(0.3, 453.5), (0.3, UP)], PANEL, b.pick(12, 6))


def flank(b, x, y, s, mat):
    """The side of a building from y to its southern front; s: 1 looks west, -1 east."""
    b.face([(x, y, GROUND), (x, SET, GROUND), (x, SET, 443.6), (x, SOUTH, 443.6), (x, SOUTH, UP), (x, y, UP)][::s], mat)


def under(b, x0, x1, y, foot=443.6, back=2.6, on=0):
    """A southern front: it hangs over a set-back ground floor; it runs on by `on` into the next part."""
    grid(b, (x0, y), (x1 + on, y), UP, foot)
    b.face([(x0, y, foot), (x0, y + back, foot), (x1, y + back, foot), (x1, y, foot)], PANEL)
    b.face([(x0, y + back, GROUND), (x1, y + back, GROUND), (x1, y + back, foot), (x0, y + back, foot)], GLASS)
    b.lod == 2 or b._block(b.on_wall((x0, y), (x1, y))[0], 0, x1 + on - x0, foot, foot + 0.4, 0.25, PANEL)


def middle(b):
    """The Luzerner Saal between the two water channels, with the foyer and its terrace before it."""
    x0, x1, yf, ys = -31.0, -8.8, 21.5, -55.95
    slab, deck = 441.4, 443.0
    with b.part('middle'):
        b.face([(x1, 0, GROUND), (x0, 0, GROUND), (x0, 0, UP), (x1, 0, UP)], PANEL)
        flank(b, x0, 0, 1, PANEL)
        flank(b, x1, 0, -1, PANEL)
        under(b, x0, x1, ys)
        x0, x1 = -30.52, -11.02
        # the foyer: a pane as high as the storey under a broad dark edge
        P, l = b.on_wall((x1, yf - 0.6), (x0, yf - 0.6))
        b.face([P(0, GROUND), P(l, GROUND), P(l, slab), P(0, slab)], GLASS)
        b.prism(rect(x0, -0.2, x1, yf), slab, deck, PANEL, top='paving', bottom=PANEL)
        for x, s in ((x0, 1), (x1, -1)):
            q = [(x, yf - 0.6, GROUND), (x, 0, GROUND), (x, 0, slab), (x, yf - 0.6, slab)]
            b.face(q[::s], GLASS)
        if b.lod == 0:
            for j in range(7):
                s = min(max(l * j / 6, 0.12), l - 0.12)
                b._fin(P, s, 0.2, GROUND, slab, 0.3, PANEL, None)
            b.rail([(x0, 0.2), (x0, yf - 0.1), (x1, yf - 0.1), (x1, 0.2)], deck, 1.0, step=2.4)
        # the ends of the water channels
        for a, c in ((-31.0, -39.25), (-2.35, -8.8)):
            b.face([(a, -3.0, GROUND), (c, -3.0, GROUND), (c, -3.0, UP), (a, -3.0, UP)], GLASS)
            b.face([(c, SET, GROUND), (a, SET, GROUND), (a, SET, UP), (c, SET, UP)], GLASS)
        if b.lod < 2:
            b.box(-6.9, 5.0, 447.8, -2.3, 11.8, 451.2, PANEL, bottom=PANEL)
            b.box(-9.0, -3.1, 442.6, -2.3, 3.0, 443.1, PANEL, bottom=PANEL)
            b.box(-39.3, -3.1, 442.6, -30.9, 3.0, 443.1, PANEL, bottom=PANEL)


def hall(b):
    """The concert hall: a dark box with deep windows hangs over a glass foyer, behind it the hall itself with its two galleries to the lake."""
    x0, x1, yn, yb, low, top = -2.35, 30.11, 30.14, 8.6, 441.8, 452.65
    ys = -55.95
    d = 0.9
    with b.part('concert hall'):
        n = lambda a, c, z0, z1: O(x1 - (a + c) / 2, z0, c - a, z1 - z0, depth=d)
        e = lambda a, c, z0, z1: O((a + c) / 2 - yb, z0, c - a, z1 - z0, depth=0.6)
        near = b.lod < 2
        q = [
            (22.4, 25.1, 442.9, 450.95),
            (15.4, 20.1, 446.75, 449.6),
            (5.9, 14.4, 447.2, 450.1),
            (1.6, 14.0, 442.8, 445.7),
        ]
        b.wall(
            (x1, yn),
            (x0, yn),
            low,
            top,
            PANEL,
            [n(*w) for w in q] + ([O(x1 - 18.4, 444.28, 1.4, 0.4, depth=0.5)] if b.lod == 0 else []),
        )
        if near:  # their eastern sides are cut at a slant
            for a, c, z0, z1 in ((18.0, 20.1, 446.75, 449.6), (11.9, 14.4, 447.2, 450.1), (12.4, 14.0, 442.8, 445.7)):
                b.face([(c, yn - 0.02, z0), (a, yn - d + 0.03, z0), (a, yn - d + 0.03, z1), (c, yn - 0.02, z1)], PANEL)
        b.wall((x0, yn), (x0, yb), low, top, PANEL, [O(yn - 21.75, 446.7, 5.7, 2.35, depth=0.6)] if near else [])
        b.wall(
            (x1, yb),
            (x1, yn),
            low,
            top,
            PANEL,
            [e(14.8, 24.3, 448.75, 450.3), e(15.7, 24.3, 442.45, 444.3)] if near else [],
        )
        b.flat(rect(x0, yb, x1, yn), low, PANEL, up=False)
        b.flat(rect(x0, yb, x1, yn), top, 'paving')
        b.rail([(x0 + 0.3, yb), (x0 + 0.3, yn - 0.3), (x1 - 0.3, yn - 0.3), (x1 - 0.3, yb)], top, 1.0, step=2.4)
        if near:
            for x in (5.0, 9.5, 14.0, 22.5):
                b.lathe(x, 24.0, [(0.28, top), (0.28, UP)], PANEL, b.pick(12, 6))
            for x in (-1.6, 16.6):
                b.box(x, 21.0, top, x + 2.3, 23.5, UP, GLASS)
        # the body behind it, up to the ceiling; on the lake side a bay is cut out
        xi = 26.0
        b.face([(xi, yb, low), (x0, yb, low), (x0, yb, UP), (xi, yb, UP)], PANEL)
        flank(b, x0, yb, 1, PANEL)
        b.face([(xi, yb, low), (x1, yb, low), (x1, yb, top), (xi, yb, top)], PANEL)
        b.face([(xi, -2.9, GROUND), (xi, yb, GROUND), (xi, yb, UP), (xi, -2.9, UP)], PANEL)
        b.face([(x1, -2.9, low - 0.6), (xi, -2.9, low - 0.6), (xi, -2.9, UP), (x1, -2.9, UP)], PANEL)
        b.face(
            [
                (x1, -46.6, GROUND),
                (x1, -16, GROUND),
                (x1, -16, 441.2),
                (x1, -2.9, 441.2),
                (x1, -2.9, UP),
                (x1, -46.6, UP),
            ],
            PANEL,
        )
        b.face([(x1, -16, GROUND), (xi, -16, GROUND), (xi, -16, 441.2), (x1, -16, 441.2)], PANEL)
        b.face([(xi, -16, GROUND), (xi, -2.9, GROUND), (xi, -2.9, 441.2), (xi, -16, 441.2)], GLASS)
        b.face([(xi, -16, 441.2), (xi, -2.9, 441.2), (x1, -2.9, 441.2), (x1, -16, 441.2)], PANEL)
        under(b, x0, x1, ys, on=0.1)
        # the galleries, and the lower blocks at the foot
        for y0, y1, z0, z1 in ((-45.8, 27.4, 445.8, 448.85), (-45.8, 12.5, 442.1, 445.1)):
            b.box(xi - 0.2, y0, z0, 34.7, y1, z1, PANEL, bottom=PANEL)
        b.box(xi - 0.2, 2.8, 438.9, 33.7, 27.4, 441.75, PANEL, bottom=PANEL)
        b.box(xi - 0.2, -8.0, GROUND, 33.7, 17.4, 437.9, PANEL)
        b.box(x1 - 0.1, -48.0, GROUND, 33.7, -40.0, 438.1, PANEL)
    with b.part('hall foyer'):
        gx0, gx1, gy = -1.5, 27.4, 29.4
        for a, c in (((gx1, gy), (gx0, gy)), ((gx0, gy), (gx0, yb)), ((xi, yb), (gx1, yb)), ((gx1, yb), (gx1, gy))):
            P, l = b.on_wall(a, c)
            b.face([P(0, GROUND), P(l, GROUND), P(l, low), P(0, low)], GLASS)
        if near:
            for x, y in ((29.3, 27.3), (28.6, 24.6), (-1.75, 29.6), (29.2, 19.6)):
                b.lathe(x, y, [(0.32, GROUND), (0.32, low)], 'white-metal', b.pick(12, 6))
    with b.part('stair tower'):  # green, on thin legs, at the south-eastern corner
        x2, y0, y1, foot = 36.9, -56.2, -46.6, 441.8
        b.face([(x2, y0, foot), (x2, y1, foot), (x2, y1, UP), (x2, y0, UP)], RIM)
        b.face([(x2, y1, foot), (x1, y1, foot), (x1, y1, UP), (x2, y1, UP)], RIM)
        b.face([(x1, y0, foot), (x2, y0, foot), (x2, y0, UP), (x1, y0, UP)], RIM)
        b.flat(rect(x1, y0, x2, y1), foot, RIM, up=False)
        b.face([(x1, SET, foot), (x1, y0, foot), (x1, y0, UP), (x1, ys, UP), (x1, ys, 443.6), (x1, SET, 443.6)], RIM)
        b.face([(x1, SET, GROUND), (x1, y1, GROUND), (x1, y1, 443.6), (x1, SET, 443.6)], PANEL)
        if near:
            for x, y in ((36.4, -47.1), (36.4, -55.7), (31.8, -55.7), (33.4, -47.1)):
                b.lathe(x, y, [(0.22, GROUND), (0.22, foot)], 'white-metal', b.pick(10, 5))


def towers(b):
    """The two lift towers in the water channels: open steel frames up to the ceiling."""
    with b.part('lift towers'):
        for x0, x1 in ((-10.98, -7.28), (-34.54, -30.56)):
            y0, y1 = 18.6, 22.31
            r = rect(x0, y0, x1, y1)
            b.prism(rect(x0 + 0.45, y0 + 0.45, x1 - 0.45, y1 - 0.45), GROUND, UP, PANEL, top=False)
            if b.lod == 2:
                continue
            for x, y in r:
                sx, sy = (1 if x == x0 else -1), (1 if y == y0 else -1)
                b.box(
                    min(x, x + sx * 0.3),
                    min(y, y + sy * 0.3),
                    GROUND,
                    max(x, x + sx * 0.3),
                    max(y, y + sy * 0.3),
                    UP,
                    PANEL,
                    top=False,
                )
            k = b.pick(12, 4)
            for i in range(1, k + 1):
                z = GROUND + 0.6 + (CEIL - GROUND - 0.8) * i / k
                b.band(rect(x0 + 0.3, y0 + 0.3, x1 - 0.3, y1 - 0.3), z - 0.12, z + 0.12, 0.27, PANEL)
