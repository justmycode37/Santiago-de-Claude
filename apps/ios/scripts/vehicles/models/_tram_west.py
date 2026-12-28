"""What the trams of Bern, Geneva and Lausanne share: a wall with its band of glass and its doors, bogies, roofs. Lengths are taken off the makers' type sketches."""

from kit import shade, mix

GLASS, BLACK, STEEL, GEAR, DARKROOF = '#181c20', '#121416', '#8d9296', '#a4a9ad', '#4a4e52'


def section(w, h, z0, cove=2.7, top=3.05, draw=0.12, foot=0.10):
    """Half a tram's cross-section: upright walls of half width w, from `cove` up drawn in to the roof."""
    return [
        (w - foot, z0),
        (w - 0.015, z0 + 0.14, 0.08),
        (w, 1.0, 0.3),
        (w, cove, 0.3),
        (w - draw * 0.55, top, 0.2),
        (w - draw * 1.6, h - 0.03, 0.1),
        (0, h),
    ]


def glass(s, a, b, z0, z1, doors=(), half=0.68, wide=1.45, post=0.07, band=BLACK, edge=0.05, r=0.07, tint=GLASS):
    """A dark band from a to b and its panes, none where a door is: doors = [x, ...] or [(x, half its width), ...]."""
    if band:
        s.rect(a, z0, b, z1, band, r=r)
    a, b = max(a, s.x0 + 0.05), min(b, s.x1 - 0.05)
    x = a + edge
    for p, q in sorted((d[0] - d[1], d[0] + d[1]) if isinstance(d, tuple) else (d - half, d + half) for d in doors) + [
        (b - edge, b)
    ]:
        if p - x > 0.3:
            s.windows(
                x,
                p - (edge if q < b else 0),
                z0 + 0.05,
                z1 - 0.05,
                count=max(1, round((p - x) / wide)),
                gap=post,
                r=0.05,
                frame=0,
                tint=tint,
            )
        x = max(x, q + edge)


def door(c, x, z0, z1, wide=1.3, leaves=2, frame=BLACK, panel=None, sill=0.95, rim=0.09, both=True, seam='#1a1d20'):
    """A tram's door: slim leaves of glass in a coloured frame, `panel`: the colour of its lower part, up to `sill` over its foot (None: glass all the way down)."""
    c.doors.append(round(float(x), 2))
    a, w = x - wide / 2, wide / leaves
    for s in (c.side, c.left) if both and c.left.touched else (c.side,):
        s.rect(a - 0.03, z0 - 0.02, a + wide + 0.03, z1 + 0.03, seam, r=0.05)
        for i in range(leaves):
            p, q = a + i * w + 0.012, a + (i + 1) * w - 0.012
            s.rect(p, z0, q, z1, frame, r=0.05)
            if panel:
                s.rect(p + rim, z0 + 0.12, q - rim, z0 + sill - 0.08, panel, r=0.03)
                s.window(p + rim, z0 + sill, q - rim, z1 - 0.12, r=0.04, frame=0, tint=GLASS)
            else:
                s.window(p + rim, z0 + 0.16, q - rim, z1 - 0.12, r=0.05, frame=0, tint=GLASS)


def sides(c, right, left=None):
    """Paints both walls: `right(s)`, and `left(s)` where it is another one (one-way trams)."""
    right(c.side)
    if left:
        left(c.left)


def bogie(c, x, base=1.8, wheel=0.62, gauge=1.0, **k):
    return c.bogie(x, base=base, wheel=wheel, gauge=gauge, outside=False, length=base + 0.8, **k)


def cover(s, x, half=1.05, z0=0.42, z1=0.80, colour='#00000048', w=0.025):
    """The flap over a bogie, as a fine line in the skirt."""
    s.line(
        [
            (x - half, z0 - 0.2),
            (x - half, z1 - 0.1),
            (x - half + 0.1, z1),
            (x + half - 0.1, z1),
            (x + half, z1 - 0.1),
            (x + half, z0 - 0.2),
        ],
        w,
        colour,
    )


def seams(c, xs, colour='#0000001c', z0=None, z1=None):
    for x in xs:
        c.side.rect(x - 0.01, z0 or c.z0, x + 0.01, z1 or c.height, colour)


def busy(c, a, b, w=0.85, z=None, colour='#5b6065'):
    """An open roof's apparatus: a row of boxes and the pipes between them."""
    z = c.height - 0.1 if z is None else z
    n = max(1, round((b - a) / 1.15))
    l = (b - a) / n
    for i in range(n):
        p = a + i * l
        h, k = ((0.24, 0.80), (0.16, 0.62), (0.21, 0.72))[i % 3]
        c.gear(p + 0.08, p + l * 0.86, 2 * w * k, h, z=z, colour=shade(colour, (1.0, 1.35, 1.15)[i % 3]), bevel=0.04)
    for s in (-1, 1):
        c.gear(a, b, 0.09, 0.09, z=z, y=s * w * 0.88, colour='#33373a', bevel=0, lods=(0,))
