"""What the vehicles of the big metre-gauge railways (RhB, MGB, Zentralbahn, Gornergrat, Furka) share. No vehicle of its own."""

from kit import Nose

DARK, BLACK, GEAR = '#2b2f33', '#15181b', '#a7acb0'
#: The wire hangs lower than on standard gauge.
WIRE = 5.35


def bogies(c, *xs, base=1.9, wheel=0.74, **k):
    for x in xs:
        c.bogie(x, base=base, wheel=wheel, gauge=1.0, **k)


def doors(c, xs, z0, z1, wide=1.3, colour='#c9cdd0', **k):
    for x in xs:
        c.door(x, z0, z1, wide=wide, colour=colour, **k)


def hoops(c, colour, wide=0.3, z=2.9, ends=(True, True)):
    """The body's colour drawn over the roof at a car's ends, as on Stadler's trains."""
    for on, a, b in ((ends[0], -1, wide), (ends[1], c.length - wide, c.length + 1)):
        if on:
            c.side.rect(a, z, b, c.height + 1, colour)
            c.roof.rect(a, -2, b, 2, colour)


def gangway(c, body, front=False, rear=True, wide=0.92, z=(0.95, 2.95), door='#3b4044'):
    """An open end of a coach: its wall with the rubber frame round the way through."""
    for on, f in ((front, c.front), (rear, c.rear)):
        if not on:
            continue
        f.fill(body)
        f.rect(-wide / 2 - 0.12, z[0] - 0.1, wide / 2 + 0.12, z[1] + 0.12, '#1c1e20', r=0.12)
        f.rect(-wide / 2, z[0], wide / 2, z[1], door, r=0.05)
        f.window(-wide * 0.3, z[0] + 1.0, wide * 0.3, z[1] - 0.25, r=0.05, frame=0)


def hatches(c, spans, wide=1.0, light='#c3c8cb', dark='#6f757a', grille=True):
    """Flat lids and air grilles painted on a roof: [(x0, x1), ...]."""
    for a, b in spans:
        c.roof.rect(a, -wide / 2, b, wide / 2, light, r=0.05)
        if grille:
            m = (a + b) / 2
            c.roof.rect(m - 0.45, -wide * 0.36, m + 0.45, wide * 0.36, dark, r=0.03)
            for i in range(4):
                c.roof.rect(
                    m - 0.4, -wide * 0.3 + i * wide * 0.17, m + 0.4, -wide * 0.3 + i * wide * 0.17 + 0.05, '#4a4f53'
                )


def bent(*parts, n=8):
    """An outline of corners (x, z) and of curves ((from), (pull), (pull), (to)), as points for `poly` (the kit's `path` needs a part of skia that is not there)."""
    out = []
    for p in parts:
        if len(p) == 2:
            out.append(p)
            continue
        a, b, c, d = p
        for i in range(n + 1):
            t = i / n
            u = 1 - t
            out.append(tuple(u**3 * a[k] + 3 * u * u * t * b[k] + 3 * u * t * t * c[k] + t**3 * d[k] for k in (0, 1)))
    return out
