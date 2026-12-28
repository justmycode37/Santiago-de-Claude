"""What SBB's long-distance trains share: their colours and a few strokes. No vehicle of its own."""

import math
import numpy as np

WHITE, RED, NIGHT, ROOF, GLASSBLACK = '#f1f1ef', '#e3001b', '#2d3237', '#4b5055', '#16191c'


def mirror(points):
    """The right half of a shape on a front, from its top to its bottom -> all of it."""
    return [tuple(p) for p in points] + [(-p[0], *p[1:]) for p in reversed(points)]


def dark_ends(c, front=True):
    """The faces towards the next car are dark grey, not white."""
    for f in (c.rear, c.front) if front else (c.rear,):
        f.fill('#3c4146')


def on_both(canvas, points, colour, **k):
    """A shape on both halves of a roof or a front."""
    canvas.poly(points, colour, **k)
    canvas.poly([(x, -y, *r) if canvas.x1 > 5 else (-x, y, *r) for x, y, *r in points], colour, **k)


def grid(canvas, x0, y0, x1, y1, n, colour='#33373b', gap=0.06):
    """Slats across a roof: n of them from x0 to x1."""
    w = (x1 - x0) / n
    for i in range(n):
        canvas.rect(x0 + i * w + gap / 2, y0, x0 + (i + 1) * w - gap / 2, y1, colour)


def flush(c, places, ry, rz, colour='#ffffff', lamp=True, out=0.03, n=10, lods=(0, 1)):
    """Ovals that lie in a front which leans back a lot, where the kit's upright lamps would stand out of it: at (y, z), `ry` wide and `rz` high to each side."""
    for y, z in places:
        for s in (1, -1) if y else (1,):
            m = c.on(s * y, z)
            t = [2 * math.pi * i / n for i in range(n)]
            ring = [(s * y + ry * math.cos(a), z + rz * math.sin(a)) for a in t]
            P = [(max(m - 0.6, min(m + 0.35, c.on(a, b))) + out, a, b) for a, b in ring] + [(m + out, s * y, z)]
            c.add(
                np.array(P),
                np.array([(i, (i + 1) % n, n) for i in range(n)]),
                colour,
                gloss=0.5 if lamp else 0.2,
                lods=lods,
                mat=2 if lamp else 1,
            )
