"""Things cut out of sheet metal: weathercocks, crosses, suns on spires."""

import math


def plate(b, x, y, z, turn, outline, t, mat, holes=()):
    """An upright sheet of thickness t: its outline (u, z), counter-clockwise, round (x, y, z), u along `turn` (degrees from east)."""
    c, s = math.cos(math.radians(turn)), math.sin(math.radians(turn))
    P = lambda u, w, d: (x + u * c + d * s, y + u * s - d * c, z + w)
    for d, k in ((t / 2, 1), (-t / 2, -1)):
        b.face([P(u, w, d) for u, w in outline][::k], mat, [[P(u, w, d) for u, w in h][::k] for h in holes])
    for r in (outline, *[h[::-1] for h in holes]):
        for (u, w), (u1, w1) in zip(r, [*r[1:], r[0]]):
            b.face([P(u, w, t / 2), P(u, w, -t / 2), P(u1, w1, -t / 2), P(u1, w1, t / 2)], mat)


def star(n, r0, r1, start=90):
    """The outline of a star with n rays from r0 to r1."""
    return [
        (r * math.cos(math.radians(start + 180 * i / n)), r * math.sin(math.radians(start + 180 * i / n)))
        for i in range(2 * n)
        for r in (r0 if i % 2 else r1,)
    ]
