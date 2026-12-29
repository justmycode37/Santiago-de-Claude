"""What the trams of Zurich, Basel and the Limmat valley share: metre gauge, low floors, one car per part, so that they bend.

Each end is drawn with its nose at the front. The last part of a one-way tram stands turned round in its formation ("z<"): so its doors, which are on the tram's
right, are on its own LEFT, and its lamps are red by themselves. `Part.doors_on` says which side has them; the other one gets panes where the doors would be."""

from kit import shade, mix

GLASS, BLACK, SEAM = '#20262b', '#191b1d', '#00000038'
GAUGE, WHEEL = 1.0, 0.62


def sides(c, paint):
    """paint(s, side) for both walls."""
    for s, side in ((c.side, 'right'), (c.left, 'left')):
        paint(s, side)


def bogie(c, x, base=1.8, wheel=WHEEL, **k):
    c.bogie(
        x, base=base, wheel=wheel, gauge=GAUGE, frame='#33363a', outside=False, discs='#5d6165', length=base + 0.75, **k
    )


def cover(s, x, half, z0, z1, colour=None):
    """The lid before a bogie: its seams, and the dark gap under it where the wheels are seen."""
    if colour:
        s.poly(
            [
                (x - half, z0 - 0.1),
                (x + half, z0 - 0.1),
                (x + half, z1 - 0.1, 0.08),
                (x + half - 0.15, z1, 0.08),
                (x - half + 0.15, z1, 0.08),
                (x - half, z1 - 0.1, 0.08),
            ],
            colour,
        )
    s.line(
        [
            (x - half, z0),
            (x - half, z1 - 0.1),
            (x - half + 0.12, z1),
            (x + half - 0.12, z1),
            (x + half, z1 - 0.1),
            (x + half, z0),
        ],
        0.03,
        SEAM,
    )
    s.rect(x - half + 0.18, z0 - 0.1, x + half - 0.18, z0 + 0.10, '#1c1e20', r=0.05)


def panes(s, spans, z0, z1, gap=0.09, r=0.06, frame=0.0, tint=GLASS, post=None):
    """Windows side by side in each of the spans [(from, to, how many)]."""
    for a, b, n in spans:
        s.windows(a, b, z0, z1, count=n, gap=gap, r=r, frame=frame, tint=tint)


def door(s, x, z0, z1, wide=1.3, leaves=2, frame='#d9dcdd', leaf=BLACK, edge=0.05, foot=0.18, r=0.06, bottom=None):
    """A door with nearly all of it glass: `frame` round it, `leaf` between the panes, `bottom` the colour of its lowest part."""
    a, b = x - wide / 2, x + wide / 2
    s.rect(a - edge, z0 - 0.02, b + edge, z1 + edge, frame, r=r)
    s.rect(a, z0, b, z1, leaf, r=r * 0.6)
    w = wide / leaves
    if bottom:
        s.rect(a, z0, b, z0 + foot, bottom)
    for i in range(leaves):
        s.window(a + i * w + 0.07, z0 + foot + 0.05, a + (i + 1) * w - 0.07, z1 - 0.08, r=0.05, frame=0, tint=GLASS)
    if leaves > 1:
        s.rect(x - 0.012, z0, x + 0.012, z1, frame if frame != leaf else '#3a3d40')


def roof(c, colour, edge=None, wide=0.86, boxes=(), z=None):
    """The roof with its darker middle, where the gear stands: boxes [(from, to, wide, high[, colour])]."""
    c.roof.fill(edge or colour)
    w = c.width / 2
    if edge:
        c.roof.rect(0.0, -w * wide, c.length - (1.0 if c.nose else 0.0), w * wide, colour, r=0.05)
    # (an end has little to spare for the middle distance: its flat boxes are left to the painted roof there)
    for b in boxes:
        q = b[4] if len(b) > 4 else '#a7acb0'
        c.roof.rect(b[0], -b[2] / 2, b[1], b[2] / 2, q, r=0.05)
        c.gear(
            b[0],
            b[1],
            b[2],
            b[3],
            z=c.height - 0.10 if z is None else z,
            colour=q,
            bevel=0.05,
            lods=(0,) if getattr(c, 'nose', None) and b[3] < 0.25 else (0, 1),
        )


def display(f, z0, z1, wide=0.8, colour='#f0a030', number=True, back='#0d0e0f'):
    """The sign over the windscreen: its dark pane, and lit bars where the number and the place are (no letters)."""
    f.rect(-wide, z0, wide, z1, back, r=0.05)
    m, h = (z0 + z1) / 2, (z1 - z0) * 0.24
    if number:
        f.rect(-wide * 0.86, m - h, -wide * 0.62, m + h, colour, r=0.02)
    f.rect(-wide * 0.45, m - h * 0.7, wide * 0.72, m + h * 0.7, colour, r=0.02)


def mirror(c, side, x, z=2.75, drop=0.55, out=0.24, ahead=0.3, colour=BLACK):
    """One mirror hanging on an arm before the corner; `side` 1 left, -1 right."""
    from kit import shape as S

    y = side * c.width * 0.44
    tip = side * (c.width / 2 + out - 0.1)
    P, F = S.bar((x, y, z + 0.12), (x + ahead, tip, z + 0.02), 0.07)
    c.add(P, F, colour)
    a, b = sorted((tip - side * 0.11, tip + side * 0.09))
    P, F = S.box(x + ahead - 0.06, x + ahead + 0.07, a, b, z - drop, z + 0.05, 0.03, foot=True)
    c.add(P, F, colour)


def wire(c, x, ahead=True, up=True, colour='#3f4346'):
    """The pantograph; the towns' wires are about 5.3 m over the rail."""
    c.gear(x - 0.95, x + 0.95, 1.1, 0.07, z=c.height - 0.02, colour='#6d7276', lods=(0,))
    c.pantograph(x, up=up, ahead=ahead, z=c.height + 0.12, reach=5.35, colour=colour, wide=1.5)
