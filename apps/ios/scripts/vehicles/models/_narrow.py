"""Shared bodies of the metre gauge railways: Stadler's sisters under many colours, low floor articulated cars, and the older boxes. Used by models/narrow_*.py."""

from dataclasses import dataclass
from kit import Nose, shade, mix

GLASS, BLACK, DARK, GREY, ALU = '#1d2328', '#17191c', '#2c3034', '#8f959a', '#a9aeb2'


@dataclass
class Look:
    """A railway's colours. `paint(c, end)` paints the walls before their windows, `after(c, end)` over them; `end`: the car has a cab."""

    base: str = '#f1f2f2'
    door: str = None  # None: as the wall
    paint: object = None
    after: object = None
    roof: str = GREY
    edge: float = 3.36  # from here up the side has the roof's colour
    skirt: tuple = (0.62, DARK)
    band: tuple = None  # (from, to, colour) between the panes
    posts: bool = True  # panes apart, not one dark ribbon
    face: str = None  # the front below the windscreen
    arch: str = None  # the hood round the windscreen, seen from the side a bow
    mask: str = BLACK
    maskz: tuple = (1.72, 3.62)
    lamps: tuple = ((0.86, 1.52),)
    display: str = '#f0a030'
    bumper: str = None
    gear: str = '#b3b7ba'


#: Off the data sheets: upright walls, the roof's edges drawn in, the gear between them.
def section(W=2.65, H=3.86, Z0=0.36, wall=3.22, crown=0.84):
    w = W / 2
    return [
        (w - 0.12, Z0),
        (w - 0.02, Z0 + 0.14, 0.08),
        (w, 1.0, 0.3),
        (w, wall, 0.25),
        (w * crown, H - 0.16, 0.15),
        (w * 0.62, H - 0.02, 0.1),
        (0, H),
    ]


#: The front of the sisters since 2010: an upright bow, its windscreen leaning back into a high hood.
def dome(H=3.86):
    return Nose(
        top=[(0, 1.45), (0.10, 1.85), (0.42, 2.72), (0.85, 3.25), (1.45, H - 0.22), (2.3, H)],
        low=[(0, 0.52), (0.42, 0.39), (0.85, 0.36)],
        wide=[(0, 0.72), (0.10, 0.82), (0.42, 0.925), (0.85, 0.975), (1.45, 1)],
        rings=6,
    )


def side(c, k, win, doors, bogies, end, zwin=(1.72, 2.86), zdoor=(0.42, 2.58), wide=1.35, ratio=1.0):
    s = c.side
    L = c.length
    s.fill(k.base)
    c.roof.fill(k.roof)
    c.rear.fill(DARK)
    if k.paint:
        k.paint(c, end)
    if k.skirt:
        s.band(c.z0 - 1, k.skirt[0], k.skirt[1])
    if k.edge:
        s.band(k.edge, c.height + 1, k.roof)
    panes = [(w + zwin if len(w) == 2 else w) for w in win]
    if k.band and panes:
        a, b = min(p[0] for p in panes) - 0.12, max(p[1] for p in panes) + 0.12
        s.rect(a, k.band[0], b, k.band[1], k.band[2], r=0.12)
    for a, b, z0, z1 in panes:
        s.window(a, z0, b, z1, r=0.1)
    # The skirts are cut out over the bogies.
    for x in bogies:
        s.poly(
            [(x - 1.65, c.z0 - 0.5), (x + 1.65, c.z0 - 0.5), (x + 1.45, 0.86, 0.12), (x - 1.45, 0.86, 0.12)], '#1c1e20'
        )
    for x in doors:
        c.door(x, *zdoor, wide=wide, colour=k.door, pane=(0.62, 0.2))
    if k.after:
        k.after(c, end)


def bow(c, colour, back=(0.55, 0.95, 1.5, 2.15), foot=0.4):
    """The hood's colour over the side and the roof: all that lies before a bow."""
    L = c.length
    a, b, d, e = back
    H = c.height
    c.side.poly(
        [
            (L + 1, foot),
            (L - a * 0.75, foot),
            (L - a, 1.5),
            (L - b, 2.5),
            (L - d, 3.2),
            (L - e, H + 0.02),
            (L - e, H + 1),
            (L + 1, H + 1),
        ],
        colour,
    )
    c.roof.rect(L - e, -2, L + 1, 2, colour)


def cabglass(c, x=2.5, z=(1.62, 3.08), lean=(0.62, 0.86, 1.4), door=True):
    """The cab's side window, its front edge following the bow, and the driver's door behind it."""
    L = c.length
    s = c.side
    z0, z1 = z
    q = [
        (L - x, z0, 0.12),
        (L - lean[0], z0, 0.12),
        (L - lean[1], z0 + 0.62 * (z1 - z0), 0.25),
        (L - lean[2], z1, 0.3),
        (L - x, z1, 0.12),
    ]
    s.poly(q, BLACK)
    s.poly([(a + (0.06 if a < L - 1.6 else -0.06), b + (0.06 if b < 2 else -0.06), r) for a, b, r in q], GLASS, glass=1)
    if door:
        s.rect(L - x - 0.78, 0.75, L - x - 0.12, z1 + 0.05, '#00000055', r=0.08, width=0.03)
        s.window(L - x - 0.68, z0 + 0.12, L - x - 0.22, z1 - 0.06, r=0.08)


def domefront(c, k, half=(1.06, 1.05, 0.84), bars=True):
    """The sisters' face: the mask of the windscreen up into the hood, the lamps below, the crash boxes beside the coupler."""
    f = c.front
    H = c.height
    z0, z1 = k.maskz
    a, b, d = half
    f.fill(k.arch or k.base)
    if k.face:
        f.poly([(-2, 0), (2, 0), (2, z0 - 0.02), (0.95, z0 + 0.04), (-0.95, z0 + 0.04), (-2, z0 - 0.02)], k.face)
    f.poly(
        [(-a * 0.93, z0, 0.16), (a * 0.93, z0, 0.16), (b, 2.75, 0.3), (d, z1, 0.22), (-d, z1, 0.22), (-b, 2.75, 0.3)],
        k.mask,
    )
    lo = max(z0 + 0.07, 1.78)
    f.poly(
        [
            (-a * 0.86, lo, 0.12),
            (a * 0.86, lo, 0.12),
            (b * 0.92, 2.72, 0.2),
            (0.88, 3.12, 0.14),
            (-0.88, 3.12, 0.14),
            (-b * 0.92, 2.72, 0.2),
        ],
        GLASS,
        glass=1,
    )
    f.rect(-0.56, 3.2, 0.56, 3.42, '#0d0f11', r=0.04)
    f.rect(-0.44, 3.24, 0.44, 3.38, k.display, r=0.02)
    f.band(c.z0 - 1, 0.62, DARK)
    if k.bumper:
        f.rect(-2, 0.62, 2, 1.08, k.bumper)
    for y, z in k.lamps:
        [f.circle(s * y, z, 0.145, '#2a2e31') for s in (1, -1)]
    # The hood behind the mask's top belongs to the roof's picture: it goes on there.
    L = c.length
    c.roof.poly(
        [(L - 2.1, -0.60, 0.15), (L + 1, -d - 0.1), (L + 1, d + 0.1), (L - 2.1, 0.60, 0.15)],
        k.mask if z1 > 3.55 else (k.arch or k.roof),
    )
    c.lamps(k.lamps, r=0.085, n=8)
    c.lamps([(0, min(3.6, H - 0.3))], r=0.06, n=6)
    c.coupler(0.72, out=0.55, size=0.3)
    if bars:
        for s in (1, -1):
            x = c.on(s * 0.72, 0.85)
            c.add(*_box(x - 0.25, x + 0.22, s * 0.86 - 0.24, s * 0.86 + 0.24, 0.66, 1.0), DARK)


def _box(x0, x1, y0, y1, z0, z1, b=0.03):
    from kit.shape import box

    return box(x0, x1, y0, y1, z0, z1, b, foot=True)


#: Off the sheet of a Be 4/4: panes, door and bogies by metres from the rear of a car of 19.1 m with one cab.
STD = 19.1
WIN = [(1.85, 3.45), (3.6, 5.2), (5.5, 7.0, 1.22, 2.86), (10.1, 11.8, 1.22, 2.86), (12.0, 13.6), (13.8, 15.4)]


def stretch(win, f):
    return [(w[0] * f, w[1] * f) + tuple(w[2:]) for w in win]


def roofs(c, k, end, pans=(), n=4, spare=None):
    """The row of boxes along the roof, with the pantographs in between."""
    a, b = spare or (0.7, c.length - (2.9 if end else 0.7))
    H = c.height
    r = c.roof
    step = (b - a) / max(n, 1)
    if n:
        r.rect(a, -0.62, b, 0.62, shade(k.roof, 0.86), r=0.1)
    for i in range(n):
        x0, x1 = a + i * step + 0.15, a + (i + 1) * step - 0.15
        if any(x0 - 0.6 < p[0] < x1 + 0.6 for p in pans):
            continue
        c.gear(x0, x1, 1.36, 0.16, z=H - 0.06, colour=k.gear if i % 2 else mix(k.gear, k.roof, 0.4), lods=(0, 1))
    for p in pans:
        c.pantograph(
            p[0], up=p[1], ahead=p[2] if len(p) > 2 else True, z=H + 0.08, reach=5.3, wide=1.4, colour='#4a4d50'
        )


def sister(
    v,
    name,
    L,
    k,
    end=True,
    win=None,
    doors=None,
    bogies=None,
    W=2.65,
    H=3.86,
    Z0=0.36,
    pans=(),
    px=None,
    nose=None,
    front=None,
    glass=True,
    wheel=0.81,
    base=2.0,
    n=4,
    zwin=(1.72, 2.86),
    wide=1.35,
    sect=None,
    both=False,
    gauge=1.0,
    spare=None,
    **kw,
):
    """One car of the metre gauge family; without `end` a middle car with two flat ends."""
    c = v.car(name, L, W, H, Z0, px, join=False if both else (min(1.5, W * 0.62), 0.75, min(2.75, H - 0.6)))
    f = L / STD
    if win is None:
        win = stretch(WIN, f) if end else mids(L)
    doors = ([8.15 * f] if end else [L / 2]) if doors is None else doors
    bogies = ((2.2 * f, L - 3.8) if end else (2.2, L - 2.2)) if bogies is None else bogies
    # (the body first: lamps and couplers ask it where its front is)
    N = (nose or dome(H)) if end else None
    sect = sect or section(W, H, Z0)
    # (with a cab at both ends: sharp corners where nobody sees them, for the middle distance has only so many triangles)
    if both and len(sect) == 7:
        sect = [q[:2] + (0.0,) if i in (1, 2, 5) else q for i, q in enumerate(sect)]
    c.body(sect, nose=N, tail=N if both else None, n=3, front_from=0.60, roof_from=0.80 if end else 0.72)
    side(c, k, win, doors, bogies, end, zwin=zwin, wide=wide, **kw)
    if end:
        if k.arch:
            bow(c, k.arch)
        if glass:
            cabglass(c)
        (front or domefront)(c, k)
        if both:
            front(c, k, False)
    for x in bogies:
        c.bogie(x, base=base, wheel=wheel, gauge=gauge)
    spans = sorted(bogies)
    a = spans[0] + 1.7 if spans else L
    b = (spans[-1] - 1.7) if len(spans) > 1 else L - 1.0
    if b - a > 1 and Z0 > 0.31:
        c.under(a, b, z=0.28)
    roofs(c, k, end, pans, n, spare)
    return c


def mids(L):
    """Three panes on each side of a door in the middle."""
    q = (L / 2 - 1.1 - 0.9 - 0.3) / 3
    m = L / 2
    return [(m - 1.0 - (i + 1) * q - i * 0.15, m - 1.0 - i * q - i * 0.15) for i in range(3)][::-1] + [
        (m + 1.0 + i * (q + 0.15), m + 1.0 + i * (q + 0.15) + q) for i in range(3)
    ]


def slab(
    c,
    k,
    front=True,
    glass=((-1.0, 1.75, 1.0, 1.75), (0.98, 3.0)),
    mask=None,
    sign=None,
    lamps=((0.85, 1.35),),
    square=None,
    foot=None,
    coupler=0.72,
    top=None,
    rim=0.05,
    chin=None,
):
    """A plainer face, on either end. `glass`: ((left, z, right, z) of its foot, (half width, z) of its top), or a list of panes (y0, z0, y1, z1); `mask` the same way: the black round it; `square`: (wide, high) of
    square lamps; `foot`: (z, colour) below; `top`: (z, colour) above; `chin`: a list of (z0, z1, colour) between."""
    f = c.front if front else c.rear
    f.fill(k.face or k.base)
    if top:
        f.rect(-2, top[0], 2, 9, top[1])
    for a, b, q in chin or ():
        f.band(a, b, q)
    if foot:
        f.band(-1, *foot)

    def trap(g, e=0.0, r=0.12):
        (y0, z0, y1, _), (h, z1) = g
        return [(y0 - e, z0 - e, r), (y1 + e, z0 - e, r), (h + e, z1 + e, r), (-h - e, z1 + e, r)]

    if mask:
        f.poly(trap(mask), k.mask)
    if isinstance(glass, list):
        [f.window(*g, r=0.1, frame=rim) for g in glass]
    else:
        f.poly(trap(glass, rim), BLACK) if rim else None
        f.poly(trap(glass), GLASS, glass=1)
    if sign:
        a, z, b, y = sign
        f.rect(a, z, b, y, '#0d0f11', r=0.04)
        f.rect(a + 0.1, z + 0.04, b - 0.1, y - 0.04, k.display, r=0.02)
    for y, z in lamps:
        for s in (1, -1):
            f.rect(
                s * y - square[0] * 0.75,
                z - square[1] * 0.75,
                s * y + square[0] * 0.75,
                z + square[1] * 0.75,
                '#2a2e31',
                r=0.03,
            ) if square else f.circle(s * y, z, 0.145, '#2a2e31')
    c.lamps(lamps, r=0.085, n=8, front=front, bar=square)
    c.lamps([(0, c.height - 0.28)], r=0.06, n=6, front=front)
    if coupler:
        c.coupler(coupler, out=0.5, size=0.3, front=front)


def face(**q):
    """A `slab` with its measures, as `sister` wants it."""
    return lambda c, k, front=True: slab(c, k, front, **q)


#: Fronts by what they do in the side view: nearly upright (boxes), leaning as a whole (GTW), the snub nose of a tram.
def upright(H, lean=0.12):
    return Nose(
        top=[(0, min(1.3, H * 0.4)), (lean, min(2.95, H - 0.55)), (lean + 0.2, H - 0.45), (lean + 0.65, H)],
        low=[(0, 0.5), (lean, 0.40)],
        wide=[(0, 0.90), (lean, 0.96), (lean + 0.2, 1)],
        rings=5,
        straight=True,
    )


def leaning(H, back=0.95):
    return Nose(
        top=[(0, 1.22), (0.12, 1.55), (back, 2.95), (back + 0.35, H - 0.42), (back + 0.85, H)],
        low=[(0, 0.5), (0.12, 0.4)],
        wide=[(0, 0.88), (0.12, 0.93), (back, 0.99), (back + 0.35, 1)],
        rings=5,
        straight=True,
    )


def cabside(c, x, z=(1.62, 3.0), foot=0.5, top=1.05, front=True):
    """A cab's side window with its front edge parallel to a leaning windscreen: from `x` behind the tip."""
    L = c.length
    q = [(x, z[0]), (foot, z[0]), (top, z[1]), (x, z[1])]
    at = (lambda d: L - d) if front else (lambda d: d)
    c.side.poly([(at(d + (0.05 if d == x else -0.05)), b + (0.05 if b > 2 else -0.05), 0.1) for d, b in q], BLACK)
    c.side.poly([(at(d), b, 0.08) for d, b in q], GLASS, glass=1)
