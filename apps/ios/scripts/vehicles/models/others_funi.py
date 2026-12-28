"""Funiculars with a look of their own, and the Dolder rack railway. A car lies along its slope, and its front is the end uphill, whichever way it goes (`VehicleMake.facesUp`)."""

import numpy as np
from kit import vehicle, shade, mix, shape as S
from .others_parts import skin, house, compartments, prism, railing, tube

BLACK, GLASS, DARK, STEEL = '#191c1f', '#1d2328', '#2e3235', '#8d9296'


def carriage(c, gauge=1.0, wheel=0.62, inset=1.9, base=1.3, frame=DARK):
    """What it runs on."""
    L = c.length
    c.under(0.5, L - 0.5, wide=1.6, z=0.3, colour=frame)
    for x in (inset, L - inset):
        c.bogie(x, base=base, wheel=wheel, gauge=gauge, outside=False)


def ends(lean, tip, z0, H, chin=1.25):
    """A front from above and from the side: `tip` is how wide it still is there, `lean` how far the windscreen leans back."""
    return [
        (0, tip, z0 + 0.12, chin),
        (0.05, tip + (1 - tip) * 0.45, z0 + 0.04, chin + 0.35),
        (lean * 0.55, tip + (1 - tip) * 0.85, z0, z0 + (H - z0) * 0.72),
        (lean, 0.99, z0, H - 0.14),
        (lean + 0.3, 1, z0, H),
    ]


def modern(
    v,
    name,
    L,
    base,
    roof,
    W=2.4,
    H=3.3,
    z0=0.5,
    band=(1.4, 2.82),
    doors=(),
    parts=1,
    notch=0.16,
    lean=0.45,
    tip=0.84,
    skirt=None,
    top=None,
    pillars=None,
    mask=(1.3, 2.95),
    lamp=(0.78, 1.02),
    paint=None,
    front=None,
    door=None,
    door_pane=(0.12, 0.1),
    panes=1.5,
    low=None,
    inset=1.9,
    px=None,
    lamp_r=0.085,
    tol=0.2,
):
    """A closed car: a dark band of glass along it and round its corners, doors in it, a colour below and one above."""
    c = v.car(name, L, W, H, z0, px)
    s, f, r = c.side, c.front, c.rear
    s.fill(base)
    w = W / 2
    if skirt:
        s.band(0, z0 + 0.38, skirt)
    if top:
        s.band(band[1], H + 1, top)
    if paint:
        paint(s, L)
    # (the black goes round the corners, so that side and front meet in it)
    s.rect(-1, band[0], L + 1, band[1], BLACK)
    x = 0.62
    for d in (*doors, L + 0.12):
        a = d - 0.74
        if a - x > 0.45:
            s.windows(
                x, a, band[0] + 0.07, band[1] - 0.07, count=max(1, round((a - x) / panes)), gap=0.08, r=0.06, frame=0
            )
        x = d + 0.74
    for d in doors:
        c.door(d, z0 + 0.12, band[1] + 0.02, wide=1.36, colour=door or BLACK, pane=door_pane, side=0.09)
    if pillars:
        for k in range(1, int(L / 2.2)):
            s.rect(k * 2.2 - 0.05, band[0], k * 2.2 + 0.05, band[1], pillars)
    for q in (f, r):
        q.fill(base)
        if skirt:
            q.band(0, z0 + 0.38, skirt)
        if top:
            q.band(mask[1], H + 1, top)
        if front:
            front(q)
        q.rect(-w - 1, mask[0], w + 1, mask[1], BLACK)
        q.window(-w * 0.86, mask[0] + 0.1, w * 0.86, mask[1] - 0.12, r=0.16, frame=0)
    c.roof.fill(roof)
    e = ends(lean, tip, z0, H)
    skin(
        c,
        compartments(0, L, parts, w, z0, H, notch=notch, ends=e),
        low or [(w * 0.9, z0), (w, z0 + 0.22, 0.08), (w, H - 0.62, 0.35), (w * 0.84, H - 0.1, 0.18), (0, H)],
        main=True,
        roof_from=0.8,
        tol=tol,
    )
    c.lamps([lamp], r=lamp_r)
    c.lamps([lamp], r=lamp_r, front=False)
    carriage(c, inset=inset)
    return c


def platforms(
    v,
    name,
    L,
    paint,
    roof,
    deck,
    W=2.2,
    H=3.15,
    z0=0.62,
    inside=1.35,
    rail=1.62,
    sill=1.75,
    panes=4,
    sign=None,
    frame=None,
    tall=0.25,
    over=0.0,
    px=None,
    post=None,
):
    """An old car: a closed part with a platform before and behind it, all under one arched roof."""
    c = v.car(name, L, W, H, z0, px)
    s, w = c.side, W / 2
    s.fill(paint)
    s.band(0, z0 + 0.16, DARK)
    a, b = inside, L - inside
    frame = frame or paint
    gap = 0.13
    n = panes
    s.windows(
        a + 0.14, b - 0.14, sill, 2.62, count=n, gap=gap, r=0.05, frame=0.03, rim=frame if frame != paint else BLACK
    )
    wide = (b - a - 0.28 + gap) / n
    for k in range(n + 1):
        x = a + 0.14 - gap / 2 + k * wide
        s.line([(x, z0 + 0.2), (x, sill - 0.08)], 0.02, '#00000055')
    c.doors = [round(a + 0.14 + wide * (k + 0.5), 2) for k in range(n)]
    for q in (c.front, c.rear):
        q.fill(paint)
        q.band(0, z0 + 0.16, DARK)
        q.rect(-w + 0.12, z0 + 0.3, w - 0.12, rail - 0.12, '#ffffff', width=0.02, alpha=0.55)
        q.windows(-w + 0.16, w - 0.16, sill, 2.62, count=3, gap=0.08, r=0.04, frame=0.02)
    if sign:
        s.rect(a - 0.1, 2.72, b + 0.1, H - 0.04, sign)
    c.roof.fill(roof)
    floor = z0 + 0.3
    skin(
        c,
        [
            (0, w * 0.93, z0 + 0.05, floor),
            (0.06, w * 0.98, z0, floor),
            (L - 0.06, w * 0.98, z0, floor),
            (L, w * 0.93, z0 + 0.05, floor),
        ],
        [(w * 0.92, z0), (w * 0.98, z0 + 0.1), (w * 0.98, floor)],
        radius=0,
        n=1,
        main=True,
    )
    for q, e in ((0, inside), (L, L - inside)):
        for box in (
            (min(q, q + (0.07 if q == 0 else -0.07)), max(q, q + (0.07 if q == 0 else -0.07)), -w * 0.93, w * 0.93),
            *(
                (min(q, e), max(q, e), min(k * w * 0.98, k * w * 0.92), max(k * w * 0.98, k * w * 0.92))
                for k in (-1, 1)
            ),
        ):
            P, F = S.box(*box, floor - 0.02, rail, 0)
            c.painted(P, F, roof_from=2)
    house(c, a, b, w * 0.97, floor - 0.05, H - tall + 0.05, 0.04, 0.04)
    for q, e in ((0.07, a), (b, L - 0.07)):
        P, F = S.box(q, e, -w * 0.92, w * 0.92, floor, floor + 0.02)
        c.add(P, F, deck)
    # the roof: arched across, and rising a little over the platforms
    up = 0.10
    st = [
        (-over, w * 0.9, H - tall + up, H - 0.06 + up),
        (a * 0.6, w * 1.02, H - tall, H),
        (L - a * 0.6, w * 1.02, H - tall, H),
        (L + over, w * 0.9, H - tall + up, H - 0.06 + up),
    ]
    skin(c, st, [(w, H - tall), (w, H - tall + 0.06), (w * 0.72, H - 0.07, 0.2), (0, H)], radius=0.05, n=2, colour=roof)
    for x in (0.12, L - 0.12):
        for k in (-1, 1):
            P, F = S.bar((x, k * w * 0.9, rail - 0.02), (x, k * w * 0.9, H - tall + up), 0.07)
            c.add(P, F, post or paint, lods=(0, 1))
    c.lamps([(0, 0.86)], r=0.08)
    c.lamps([(0, 0.86)], r=0.08, front=False)
    carriage(c, inset=min(1.7, L * 0.24))
    return c


# -- Zürich
@vehicle('others-polybahn', px=90)
def polybahn(v):
    """Its front is the end uphill, an open platform under the roof; the end towards Central is closed. Its walls stand upright on a slope of 24 %, and its compartments and their windows go up in steps."""
    RED, LINE, K, W, H, Z = '#cf2027', '#ffffff', 0.24, 2.2, 3.45, 0.85
    w = W / 2
    c = v.car('car', 8.8, W, H, 0.42)
    s = c.side
    A, B, D = 0.05, 6.45, 7.95

    def up(P):
        P = np.array(P, float)
        P[:, 0] += K * P[:, 2]
        return P

    def pane(q, u0, u1, z0, z1, by=0.0, **k):
        """Upright at its sides, level above and below: `u` metres along the track, z0 and z1 at `by`."""
        at = [(u0, z0), (u1, z0), (u1, z1), (u0, z1)]
        q.poly([(u + K * z, z - K * (u - by)) for u, z in at], **k)

    s.fill(RED)
    step = (B - 1.62) / 4
    groups = [(0.12, 1.56)] + [(1.62 + i * step, 1.62 + (i + 1) * step) for i in range(4)]
    for a, b in groups:
        m = (a + b) / 2
        pane(s, a, b, 0.4, 3.02, by=a, colour=shade(RED, 0.9))
        for x0, x1 in ((a + 0.05, m - 0.03), (m + 0.03, b - 0.05)):
            pane(s, x0, x1, 1.86, 2.98, by=a, colour=GLASS, glass=1)
            pane(s, x0 + 0.05, x1 - 0.05, 1.12 + K * (x0 - a), 1.74, by=a, colour=LINE, width=0.02, alpha=0.6)
        c.doors.append(round(m + K * 1.8, 2))
    pane(s, B + 0.1, D - 0.1, 1.05 + K * 0.7, 1.72 + K * 0.7, by=B, colour=LINE, width=0.02, alpha=0.6)
    c.doors = c.doors[1:]
    s.band(0, Z + 0.02, '#5d6266')
    for q in (c.front, c.rear):
        q.fill(RED)
        q.rect(-w + 0.12, 0.98, w - 0.12, 1.70, LINE, width=0.02, alpha=0.6)
        q.band(0, Z + 0.02, '#5d6266')
    c.rear.windows(-w + 0.1, w - 0.1, 1.86, 3.0, count=3, gap=0.07, r=0.03, frame=0)
    c.front.windows(-w + 0.2, w - 0.2, 2.02, 2.72, count=3, gap=0.09, r=0.03, frame=0)
    c.front.circle(0, 2.98, 0.13, '#e8dfc4')
    [c.front.circle(k * 0.2, 3.13, 0.06, BLACK) for k in (-1, 1)]
    c.roof.fill('#cb1f27')
    # the frame under it all, the closed part, the platform's three walls
    P, F = S.box(A, D, -w * 0.97, w * 0.97, 0.45, Z, 0, foot=True)
    P = up(P)
    c.shell = (P, F)
    c.nose = c.tail = True
    c.painted(P, F, roof_from=0.9)
    P, F = S.box(A, B, -w, w, Z, 3.2)
    c.painted(up(P), F, roof_from=0.9)
    for q in ((D - 0.07, D, -w, w), (B, D, -w, -w + 0.06), (B, D, w - 0.06, w)):
        P, F = S.box(*q, Z, 1.86)
        c.painted(up(P), F, roof_from=2)
    P, F = S.box(B, D - 0.05, -w + 0.05, w - 0.05, Z, Z + 0.02)
    c.add(up(P), F, '#6b5a4c')
    for a, b in (
        ((D - 0.03, -w, 1.88), (D - 0.03, w, 1.88)),
        *(((B, k * (w - 0.03), 1.88), (D, k * (w - 0.03), 1.88)) for k in (-1, 1)),
    ):
        P, F = S.bar(a, b, 0.08, 0.05)
        c.add(up(P), F, '#4a1d20')
    # the roof reaches over the platform; boards along both of its edges
    prof = S.rounded([(0, 3.14), (w * 1.04, 3.14), (w * 1.04, 3.2), (w * 0.66, 3.37, 0.2), (0, H)], 0, 2)
    for l, pr in ((0, prof), (1, S.rounded([(0, 3.14), (w * 1.04, 3.14), (w * 1.04, 3.2), (0, H)], 0, 1))):
        P, F = S.loft([(x, S.ring(pr, 1, 3.14, H, 3.14, H)) for x in (A - 0.12, D + 0.02)])
        c.add(up(P), F, '#cb1f27', lods=(l,))
    for k in (-1, 1):
        P, F = S.box(1.5, 6.1, k * w * 1.07 - 0.03, k * w * 1.07 + 0.03, 3.08, 3.42, foot=True)
        c.add(up(P), F, '#efe7d2', lods=(0, 1))
    P, F = S.box(B + 0.02, D - 0.05, -w + 0.08, w - 0.08, 3.10, 3.135, foot=True)
    c.add(up(P), F, '#d9d6cd')
    c.lamps([(0.74, 0.66)], r=0.09)
    c.lamps([(0.74, 0.66)], r=0.09, front=False)
    c.under(0.6, D - 0.3, wide=1.6, z=0.3)
    for x in (2.0, D - 1.7):
        c.bogie(x, base=1.3, wheel=0.62, gauge=0.955, outside=False)


@vehicle('others-rigiblick', px=90)
def rigiblick(v):
    """The cars of 2025: glass all round between a white roof and a blue belly, rounded like the city's new trams."""
    blue = lambda s, L=0: (s.band(0.95, 1.12, '#5aa5d6'), s.band(0, 0.72, '#22669f'))
    c = modern(
        v,
        'car',
        7.9,
        '#3585c0',
        '#f0f2f2',
        H=3.35,
        band=(1.25, 2.85),
        mask=(1.2, 2.88),
        doors=(3.95,),
        top='#f0f2f2',
        lean=0.55,
        tip=0.66,
        paint=blue,
        front=lambda q: (blue(q), q.poly([(-0.5, 0, 0), (0.5, 0, 0), (0.42, 0.95, 0.1), (-0.42, 0.95, 0.1)], BLACK)),
        inset=1.7,
        lamp=(0.72, 1.06),
    )
    c.roof.rect(1.8, -0.55, 6.1, 0.55, '#dfe3e5', r=0.2)
    c.roof.rect(2.6, -0.4, 5.3, 0.4, '#3b4247', r=0.1, glass=0.6)


@vehicle('others-dolder', px=66)
def dolder(v):
    """Stadler's Bhe 1/2 of 2024, on a rack: red, a golden line at its doors, the gear on a black roof."""
    RED = '#d6221e'
    c = v.car('car', 14.2, 2.6, 3.45, 0.42)
    s, L, H = c.side, c.length, c.height
    s.fill(RED)
    s.band(0, 0.6, DARK)
    s.fade(3.05, H, RED, '#5a2a28')
    doors = (3.3, 10.9)
    s.windows(0.75, 2.45, 1.45, 2.75, count=1, gap=0.1)
    s.windows(4.15, 10.05, 1.45, 2.75, count=4, gap=0.1)
    s.windows(11.75, L - 0.75, 1.45, 2.75, count=1, gap=0.1)
    for d in doors:
        c.door(d, 0.62, 2.85, wide=1.5, colour=BLACK, pane=(0.12, 0.1), side=0.08)
        [s.rect(d + k * 0.80 - 0.03, 0.62, d + k * 0.80 + 0.03, 2.85, '#c9a45c') for k in (-1, 1)]
    for q in (c.front, c.rear):
        q.fill(RED)
        q.band(0, 0.6, DARK)
        q.rect(-1.14, 1.22, 1.14, 3.12, BLACK, r=0.2)
        q.window(-1.04, 1.34, 1.04, 2.72, r=0.14, frame=0)
        q.rect(-0.45, 2.8, 0.45, 3.0, '#e6a43a', r=0.02)
    c.roof.fill('#54585b')
    e = [
        (0, 0.86, 0.55, 1.2),
        (0.06, 0.92, 0.46, 1.6),
        (0.32, 0.975, 0.42, 2.9),
        (0.5, 0.99, 0.42, 3.28),
        (0.85, 1, 0.42, H),
    ]
    skin(
        c,
        compartments(0, L, 1, 1.3, 0.42, H, ends=e),
        [(1.18, 0.42), (1.3, 0.66, 0.08), (1.3, 2.85, 0.35), (1.1, 3.34, 0.2), (0, H)],
        main=True,
        roof_from=0.86,
        tol=0.2,
    )
    for k in (1, 0):
        c.lamps([(0.92, 0.95)], r=0.1, front=bool(k))
        c.coupler(0.78, front=bool(k), size=0.26, out=0.25)
    for x in (3.2, L - 3.2):
        c.bogie(x, base=2.4, wheel=0.72, gauge=1.0)
    c.under(5.2, 9.0, z=0.28)
    c.gear(1.6, 3.4, 1.6, 0.26, colour='#4a4e51')
    c.gear(8.0, 12.2, 1.7, 0.28, colour='#6b7074')
    c.pantograph(5.6, z=H + 0.12, reach=5.4, colour='#3a3c3e')


# -- Biel, Lake Biel, Neuchâtel
@vehicle('others-biel', px=68)
def biel(v):
    """Leubringen: red with a black front between grey pillars. Magglingen: white below, red above."""
    modern(
        v,
        'leubringen',
        12.4,
        '#c8202b',
        '#c8202b',
        doors=(2.7, 6.2, 9.7),
        parts=1,
        mask=(0.95, 2.95),
        lean=0.25,
        tip=0.92,
        front=lambda q: (q.rect(-1.2, 0, -1.02, 9, '#8f979c'), q.rect(1.02, 0, 1.2, 9, '#8f979c')),
        lamp=(0.86, 0.78),
    )
    modern(
        v,
        'magglingen',
        11.6,
        '#eceeee',
        '#c5262c',
        doors=(3.0, 5.8, 8.6),
        top='#c5262c',
        lean=0.5,
        tip=0.86,
        mask=(1.45, 2.92),
        lamp=(0.8, 1.05),
    )


@vehicle('others-funambule', px=62)
def funambule(v):
    """The two cars of the Fun'ambule: one red, one yellow, dark grey about their fronts."""
    for name, col in (('red', '#c8102e'), ('yellow', '#f2c500')):
        modern(
            v,
            name,
            12.8,
            col,
            shade(col, 0.96),
            doors=(2.8, 6.4, 10.0),
            H=3.25,
            mask=(0.98, 2.92),
            lean=0.4,
            tip=0.9,
            lamp=(0.86, 0.84),
            paint=lambda s, L: (
                s.band(1.02, 1.4, '#aeb4b8'),
                [s.rect(a, 1.12, a + 1.7, 1.42, '#4b5055') for a in (-0.9, L - 0.8)],
            ),
            front=lambda q: q.band(0.78, 1.1, '#4b5055'),
        )


@vehicle('others-vinifuni', px=80)
def vinifuni(v):
    modern(
        v,
        'car',
        10.6,
        '#c6cbce',
        '#d3d7d9',
        doors=(3.4, 7.2),
        lean=0.55,
        tip=0.84,
        mask=(1.4, 2.95),
        lamp=(0.72, 0.92),
        paint=lambda s, L: s.band(0, 0.74, '#8f969a'),
    )


# -- Bern, Vaud, Valais, St. Gallen, Schwyz, Fribourg
@vehicle('others-gurten', px=60)
def gurten(v):
    modern(
        v,
        'car',
        13.6,
        '#cf2a22',
        '#b9bec1',
        doors=(2.9, 6.8, 10.7),
        parts=1,
        lean=0.35,
        tip=0.92,
        mask=(1.3, 2.95),
        band=(1.35, 2.8),
        panes=1.1,
        front=lambda q: q.band(0, 0.78, '#8a1c18'),
    )


@vehicle('others-cossonay', px=80)
def cossonay(v):
    modern(
        v,
        'car',
        10.8,
        '#0e7a46',
        '#0c6d3f',
        doors=(3.6, 7.2),
        lean=0.3,
        tip=0.9,
        mask=(1.55, 2.92),
        band=(1.4, 2.8),
        lamp=(0.84, 0.82),
        paint=lambda s, L: (
            s.poly([(1.2, 0.4), (2.5, 0.4), (3.0, 1.4), (1.7, 1.4)], '#e9ead9'),
            s.poly([(L - 1.2, 0.4), (L - 2.5, 0.4), (L - 3.0, 1.4), (L - 1.7, 1.4)], '#e9ead9'),
        ),
    )


@vehicle('others-muehlegg', px=100)
def muehlegg(v):
    """One red cabin under a round metal roof, glass on its sides, doors at its ends."""
    c = v.car('car', 5.6, 2.3, 3.2, 0.55)
    s, L, H = c.side, c.length, c.height
    RED = '#c9291f'
    s.fill(RED)
    s.band(0, 0.75, DARK)
    s.poly([(0.3, 1.05, 0.05), (L - 0.3, 1.05, 0.05), (L - 0.3, 2.62, 0.05), (0.3, 2.62, 0.05)], BLACK)
    s.windows(0.36, L - 0.36, 1.1, 2.56, count=4, gap=0.06, r=0.04, frame=0)
    for q in (c.front, c.rear):
        q.fill(RED)
        q.band(0, 0.75, DARK)
        q.door(0, 0.78, 2.72, wide=1.3, colour=BLACK, pane=(0.1, 0.08), side=0.06)
        [q.window(k * 0.92 - 0.18, 1.15, k * 0.92 + 0.18, 2.55, r=0.04) for k in (-1, 1)]
    s.band(2.72, 4, '#a5abaf')
    c.roof.fill('#a9afb3')
    [c.roof.rect(x - 0.012, -1.2, x + 0.012, 1.2, '#00000028') for x in (1.12, 2.24, 3.36, 4.48)]
    c.doors = [0.1, 5.5]
    skin(
        c,
        [(0, 1.13, 0.55, H - 0.03), (0.05, 1.15, 0.55, H), (L - 0.05, 1.15, 0.55, H), (L, 1.13, 0.55, H - 0.03)],
        [(1.12, 0.55), (1.15, 0.7), (1.15, 2.6, 0.3), (0.86, 3.02, 0.3), (0, H)],
        n=4,
        main=True,
        roof_from=0.45,
    )
    c.lamps([(0.95, 0.95)], r=0.06)
    c.lamps([(0.95, 0.95)], r=0.06, front=False)
    carriage(c, inset=1.4)


@vehicle('others-marzili', px=100)
def marzili(v):
    modern(
        v,
        'car',
        5.8,
        '#c8281f',
        '#dcdfe0',
        W=2.1,
        H=3.1,
        doors=(2.9,),
        door='#c8281f',
        door_pane=(1.05, 0.12),
        lean=0.18,
        tip=0.9,
        mask=(1.6, 2.8),
        band=(1.55, 2.7),
        skirt='#e6e8e8',
        inset=1.4,
        lamp=(0.72, 1.3),
        lamp_r=0.06,
        panes=1.2,
    )


@vehicle('others-fribourg', px=100)
def fribourg(v):
    platforms(v, 'car', 6.8, '#1f5a3a', '#dfe3de', '#6b5a45', panes=3, inside=1.35, over=0.1, post='#1a4a31')


@vehicle('others-classic', px=66)
def classic(v):
    """Red, wood-brown and blue cars of the old excursion lines."""
    platforms(v, 'red', 9.6, '#b3261e', '#b9bdbf', '#59504a', panes=6, inside=1.2, frame='#e8dcc2')
    platforms(v, 'brown', 6.6, '#7a3b22', '#9b9f9f', '#6b5a45', panes=3, inside=1.2, frame='#d8c8a4')
    platforms(v, 'blue', 7.4, '#1f6fb5', '#aab6bd', '#6b5a45', panes=4, inside=1.2, frame='#efe9d8', post='#efe9d8')


@vehicle('others-stoos', px=56)
def stoos(v):
    """The steepest: four drums that turn to stay level, black with a yellow rim, and an open deck for goods behind them."""
    c = v.car('car', 17.6, 2.7, 3.75, 0.6)
    s, L, H = c.side, c.length, c.height
    R, z = 1.52, 2.2
    X = [4.9 + i * 3.4 for i in range(4)]
    s.fill(BLACK)
    s.band(0, 0.9, '#3a3f43')
    c.roof.fill('#2a2e32')
    for q in (c.front, c.rear):
        q.fill('#24282b')
        q.windows(-1.1, 1.1, 1.3, 3.2, count=2, gap=0.1)
        q.band(0, 0.75, '#3a3f43')
    for x in X:
        s.circle(x, z, R + 0.05, '#f0b400')
        s.circle(x, z, R - 0.13, BLACK)
        s.poly([(x - 1.2, z + 0.62), (x + 1.2, z + 0.62), (x + 1.28, z - 0.4), (x - 1.28, z - 0.4)], GLASS, glass=1.0)
        s.rect(x - 0.03, z - 1.3, x + 0.03, z + 1.2, '#0f1112')
        c.doors.append(round(x, 2))
        [c.roof.rect(x - R, k * 1.24 - 0.1, x + R, k * 1.24 + 0.1, '#f0b400') for k in (-1, 1)]
        c.roof.rect(x - 0.7, -1.0, x + 0.7, 1.0, '#363b3f', r=0.1)
        with c.level(x, z):
            for l, n in ((0, 22), (1, 10)):
                t = np.linspace(0, 2 * np.pi, n, endpoint=False)
                prism(c, [(x + R * np.cos(a), z + R * np.sin(a)) for a in t], 0, 1.32, lods=(l,))
    P, F = S.box(0.1, L - 0.1, -1.1, 1.1, 0.6, 0.92, 0.04, foot=True)
    c.add(P, F, '#5d6367', lods=(0, 1))
    P, F = S.box(0.2, 3.0, -1.2, 1.2, 0.9, 1.05)
    c.add(P, F, '#8d9296', lods=(0, 1))
    railing(c, [(0.3, 1.1), (2.9, 1.1)], 1.05, 0.9, '#c9cdd0', every=1.3)
    c.shell = (P, F)
    c.nose = c.tail = True
    for x in (1.6, 6.6, 11.0, 15.8):
        c.bogie(x, base=1.2, wheel=0.6, gauge=1.435, outside=False)


@vehicle('others-sierre', px=66)
def sierre(v):
    """Half of a car: two of them run coupled. Red below, white between the glass and the roof."""
    modern(
        v,
        'car',
        11.4,
        '#cb2430',
        '#e9ebec',
        doors=(2.6, 5.7, 8.8),
        top='#e9ebec',
        parts=3,
        lean=0.4,
        tip=0.86,
        mask=(1.25, 2.95),
        pillars='#e3e6e7',
        paint=lambda s, L: s.band(1.22, 1.42, '#eceeee'),
        front=lambda q: q.band(0, 0.8, '#a81c27'),
    )


@vehicle('others-tpn', px=76)
def tpn(v):
    """Neuchâtel's two town funiculars: white, a green line, yellow at the foot."""
    paint = lambda s, L=0: (s.band(0, 0.86, '#f0bd1a'), s.band(0.98, 1.16, '#0e7d52'))
    c = modern(
        v,
        'car',
        9.8,
        '#f0f2f1',
        '#9da4a7',
        doors=(3.2, 6.6),
        lean=0.12,
        tip=0.93,
        mask=(1.5, 2.86),
        band=(1.5, 2.8),
        paint=paint,
        front=paint,
        top='#0e7d52',
        lamp=(0.86, 1.32),
        door='#f0f2f1',
        door_pane=(1.0, 0.12),
    )
    for q in (c.front, c.rear):
        q.rect(-0.05, 1.5, 0.05, 2.86, BLACK)


@vehicle('others-niesen', px=66)
def niesen(v):
    """White in compartments, orange over yellow at the foot."""
    paint = lambda s, L=0: (s.band(0, 0.92, '#e4552b'), s.band(0.92, 1.18, '#f2b63c'))
    c = modern(
        v,
        'car',
        12.4,
        '#e6e8e8',
        '#cfd4d6',
        doors=(1.6, 3.9, 6.2, 8.5, 10.8),
        parts=5,
        notch=0.24,
        lean=0.1,
        tip=0.95,
        mask=(1.6, 2.8),
        band=(1.62, 2.72),
        paint=paint,
        front=paint,
        door='#dfe2e3',
        door_pane=(1.12, 0.12),
        pillars='#e6e8e8',
        lamp=(0.84, 1.36),
        tol=0.3,
    )
