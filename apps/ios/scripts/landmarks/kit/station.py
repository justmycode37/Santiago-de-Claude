"""What stations have in common: flat shapes on a wall (arches, gables, canopies in section), round clocks that hang free, the railways' lettering."""

import math
from shapely.geometry import Polygon
from shapely.geometry.polygon import orient
from kit.build import offset, rect


def slab(b, a, c, poly, d0, d1, mat, back=True, front=True, tone=None):
    """A flat shape (u, z) on the wall a→c (as `Builder.wall`: outside on the right), from d0 to d1 in front of it, with its holes."""
    P, _ = b.on_wall(a, c)
    poly = poly if hasattr(poly, 'geom_type') else Polygon(poly)
    for g in poly.geoms if hasattr(poly, 'geoms') else [poly]:
        if g.geom_type != 'Polygon' or g.is_empty:
            continue
        g = orient(g)
        R = [list(r.coords)[:-1] for r in (g.exterior, *g.interiors)]
        if front:
            b.face([P(u, z, d1) for u, z in R[0]], mat, [[P(u, z, d1) for u, z in r] for r in R[1:]], tone)
        if back:
            b.face([P(u, z, d0) for u, z in R[0]][::-1], mat, [[P(u, z, d0) for u, z in r][::-1] for r in R[1:]], tone)
        for r in R:
            for (u, z), (v, w) in zip(r, r[1:] + r[:1]):
                b.add([P(u, z, d1), P(u, z, d0), P(v, w, d0), P(v, w, d1)], [(0, 1, 2), (0, 2, 3)], mat, tone=tone)


def arc(r, z=0.0, n=12, u=0.0, h=None):
    """Half a circle over (u, z) from right to left, as points (u, z); h: its height, if it is flatter or steeper."""
    return [(u + r * math.cos(math.pi * i / n), z + (h or r) * math.sin(math.pi * i / n)) for i in range(n + 1)]


def dial(b, a, c, u, z, r, depth=0.2, back=0.0, time=(10, 9), ring='white-metal'):
    """A station clock as a drum, `depth` thick in front of the wall and reaching `back` behind it."""
    if b.lod == 2:
        b.clock(a, c, u, z, r, proud=depth)
        return
    P, _ = b.on_wall(a, c)
    n = b.pick(28 if r > 0.9 else 20, 12)
    k = r * 1.04
    b.rings(
        [
            [P(u + k * math.cos(math.tau * i / n), z + k * math.sin(math.tau * i / n), d) for i in range(n)][::-1]
            for d in (depth, -back)
        ],
        ring,
        40,
    )
    b.clock(a, c, u, z, r, ring=ring, time=time, proud=depth - 0.04)


STROKES = {
    'S': ((0, 0, 1, 0.2), (0, 0.4, 1, 0.6), (0, 0.8, 1, 1), (0, 0.6, 0.22, 0.8), (0.78, 0.2, 1, 0.4)),
    'B': (
        (0, 0, 0.22, 1),
        (0.22, 0, 1, 0.2),
        (0.22, 0.4, 1, 0.6),
        (0.22, 0.8, 1, 1),
        (0.8, 0.2, 1, 0.4),
        (0.8, 0.6, 1, 0.8),
    ),
    'C': ((0, 0, 1, 0.2), (0, 0.8, 1, 1), (0, 0.2, 0.22, 0.8)),
    'F': ((0, 0, 0.22, 1), (0.22, 0.8, 1, 1), (0.22, 0.4, 0.9, 0.6)),
}


def sbb(b, a, c, u, z, h, depth=0.2, box=3.0, order=('SBB', 'CFF', 'FFS'), back=0.0, mat='white-metal', foot=None):
    """The red box with the railways' letters beside it, h high, beginning at u, on a thin rail and, with `foot`, posts down to that height;
    returns where it ends."""
    if b.lod == 2:
        return u
    P, _ = b.on_wall(a, c)
    s = u + box * h + 0.35 * h

    def piece(u0, u1, z0, z1, m):
        b._block(P, u0, u1, z0, z1, depth, m, back=back)
        b.face([P(u1, z0, back), P(u0, z0, back), P(u0, z1, back), P(u1, z1, back)], m)  # (they often stand free)

    piece(u, u + box * h, z - h * 0.1, z + h * 1.1, 'red')
    e = s + (len(order) * 2.52 - 0.38) * h
    if b.lod == 0:
        piece(u + box * h, e, z - h * 0.1, z - h * 0.02, mat)
        for i in range(4) if foot is not None else ():
            v = u + 0.2 + (e - u - 0.4) * i / 3
            piece(v - 0.04, v + 0.04, foot, z - h * 0.06, 'steel')
    for w in order if b.lod == 0 else ():
        for ch in w:
            for x0, y0, x1, y1 in STROKES[ch]:
                piece(s + 0.62 * h * x0, s + 0.62 * h * x1, z + h * y0, z + h * y1, mat)
            s += 0.76 * h
        s += 0.24 * h
    return s


def rim(b, path, levels, mat, closed=False):
    """A cornice or an eaves along a path (outside on its right): `levels` are (out, z) from the bottom to the top."""
    if b.lod == 2 and len(levels) > 3:
        levels = [levels[0], next(q for q in levels if q[0] == max(d for d, _ in levels)), levels[-1]]
    b.rings([[(*q, z) for q in offset(path, d, closed=closed)] for d, z in levels], mat, closed=closed)


def hip(b, rects, mat, crease=0.0):
    """A roof through level rectangles (x0, y0, x1, y1, z), the last one perhaps a mere ridge."""
    b.rings([[(x0, y0, z), (x1, y0, z), (x1, y1, z), (x0, y1, z)] for x0, y0, x1, y1, z in rects], mat, crease)
    x0, y0, x1, y1, z = rects[-1]
    if x1 > x0 and y1 > y0:
        b.flat(rect(x0, y0, x1, y1), z, mat)
