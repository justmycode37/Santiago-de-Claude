"""Schloss Oberhofen on Lake Thun: the keep of about 1200 with its roof and oriels of 1430 and 1850, the lake wing, the ranges of 1850 round the keep and the little tower in the lake.

Measured: swissSURFACE3D of 2022 (all walls, eaves, ridges, dormers, chimneys, the lake tower and its bridge). Read off photos solved against the scan (views/oberhofen.json: northwest,
north, east, south, west): windows, doors, shutters, oriels, balconies, gables, clock, poles. Not seen in any photo: the south front of the lake wing below its dormer and the terrace in the
north-east from outside. The north-east tower stood in a scaffold when it was scanned: its roof is measured from the south, west and east, its north side taken from photos of before.
Own frame: x along the lake wing to the east, y north, origin in the middle of the keep's north side. Heights: water 557.6, yard 562, eaves of the wing 569.5, its ridge 574.45, eaves of the
keep 588.25, its ridge 598.25."""

import math
from kit.build import Opening as O, rect, ngon

_SC = 'the scaffold round the north-east tower, there in the scan and in the air photo, not in the photos of before'
IGNORE = [
    ([(4.2, 15.9), (4.2, 11), (5.45, 11), (5.45, 14.75), (17.4, 14.75), (17.4, 15.9)], 562.5, 583, _SC),
    ([(4.2, 14.0), (15.0, 14.0), (15.0, 9.8), (17.4, 9.8), (17.4, 16), (4.2, 16)], 562.5, 583, _SC),
    ([(5.4, 11.8), (15.2, 11.8), (15.2, 16), (5.4, 16)], 577.3, 583, _SC),
    ([(4.4, 5.0), (5.6, 5.0), (5.6, 14), (4.4, 14)], 575, 579.5, _SC),
    (
        [(8.8, -15.5), (10.8, -15.5), (10.8, -11.8), (8.8, -11.8)],
        583.2,
        585,
        'the thin tips of the poles on the south-east tower: the scan caught them only up to 583.34, the photo from the east shows them up to 584.4',
    ),
]
W, OCHRE, SAND, BRICK, TILE, BROWN, LEAD, DARK = (
    'plaster',
    'molasse',
    'bern',
    'brick',
    'tile',
    'tile-brown',
    'zinc',
    'dark',
)
G = 560.6
KEEP = (-6.95, -7.95, 5.85, 3.97)


def build(b):
    keep(b)
    wing(b)
    north_east(b)
    east(b)
    south_east(b)
    south(b)
    terrace(b)
    bridge(b)
    lake_tower(b)


def win(b, u, z, w, h, **k):
    return O(u, z, w, h, **{**dict(depth=0.2), **k})


def shutters(b, a, c, ws, w=0.55):
    """Open shutters on both sides of a window."""
    if b.lod:
        return
    P, l = b.on_wall(a, c)
    for u, z, ww, h in ws:
        for s in (-1, 1):
            m = u + s * (ww / 2 + w / 2 + 0.08)
            b._block(P, m - w / 2, m + w / 2, z, z + h, 0.07, 'wood')


def rise(b, levels, ridge, z, mat, cap=False):
    """A steep roof over a rectangle: rings (x0, y0, x1, y1, z) from the eaves up, then a ridge (or a small flat top)."""
    q = [[(*p, l[4]) for p in rect(*l[:4])] for l in levels]
    b.rings(q, mat, crease=8)
    x0, y0, x1, y1 = ridge
    top = q[-1]
    if cap:
        r = [(*p, z) for p in rect(*ridge)]
        b.rings([top, r], mat)
        b.flat(rect(*ridge), z, LEAD)
        return
    if x1 - x0 > y1 - y0:
        p, r = (x0, y0, z), (x1, y0, z)
        b.face([top[0], top[1], r, p], mat)
        b.face([top[1], top[2], r], mat)
        b.face([top[2], top[3], p, r], mat)
        b.face([top[3], top[0], p], mat)
    else:
        p, r = (x0, y0, z), (x0, y1, z)
        b.face([top[0], top[1], p], mat)
        b.face([top[1], top[2], r, p], mat)
        b.face([top[2], top[3], r], mat)
        b.face([top[3], top[0], p, r], mat)


def bar(b, P, s0, s1, z0, z1, d, back, mat=SAND):
    """A bar of a parapet that stands free: from d inwards to back (both measured outwards from the line), closed on all sides."""
    b._block(P, s0, s1, z0, z1, d, mat, back=back)
    b.face([P(s1, z0, back), P(s0, z0, back), P(s0, z1, back), P(s1, z1, back)], mat)


def dormer(b, x, y, face, z, w, h, back, wall, roof, pitch, over, **k):
    """The kit's gabled dormer, its eaves closed along the sides too."""
    b.dormer(x, y, face, z, w, h, back, wall, roof, pitch=pitch, over=over, **k)
    if b.lod == 2:
        return
    e, f = w / 2 + over, math.tan(math.radians(pitch))
    ze, zw, zr = h - f * over + 0.06, h - 0.08, h + f * w / 2 + 0.06
    with b.at(x, y, z, turn=180 - face):
        for s in (-1, 1):
            q = [(s * e, -over, ze - 0.14), (s * e, back, ze - 0.14), (s * e, back, ze), (s * e, -over, ze)]
            b.face(q if s > 0 else q[::-1], roof)
            q = [
                (s * e, 0, ze - 0.14),
                (s * (w / 2 - 0.02), 0, zw),
                (s * (w / 2 - 0.02), back, zw),
                (s * e, back, ze - 0.14),
            ]
            b.face(q if s > 0 else q[::-1], roof)
            if b.lod:
                q = [(s * e, -over, ze - 0.14), (0, -over, zr - 0.14), (0, 0, zr - 0.14), (s * e, 0, ze - 0.14)]
                b.face(q if s > 0 else q[::-1], roof)
                q = [(s * e, -over, ze - 0.14), (s * e, -over, ze), (0, -over, zr), (0, -over, zr - 0.14)]
                b.face(q if s > 0 else q[::-1], roof)


def bracket(b, P, s, w, d, h, z1, mat=SAND):
    """A rounded bracket on a wall: w wide, d out at its top z1, h high."""
    q = [(d, z1), (d, z1 - 0.22 * h), (0.8 * d, z1 - 0.5 * h), (0.42 * d, z1 - 0.8 * h), (0.0, z1 - h)]
    q = q if b.lod == 0 else [q[0], q[1], q[4]]
    a, c = s - w / 2, s + w / 2
    for (o1, y1), (o0, y0) in zip(q, q[1:]):
        b.face([P(a, y0, o0), P(c, y0, o0), P(c, y1, o1), P(a, y1, o1)], mat)
    e = [(-0.03, z1 - h), (-0.03, z1), *q]
    b.face([P(c, z, o) for o, z in e], mat)
    b.face([P(a, z, o) for o, z in e[::-1]], mat)


def slab(b, f, g, right):
    """The underside g of a small roof f, and its edges."""
    b.face(g[::-1] if right else g, SAND)
    for i in range(4):
        j = (i + 1) % 4
        q = [g[i], g[j], f[j], f[i]]
        b.face(q if right else q[::-1], SAND)


def eaves(b, x0, y0, x1, y1, wx0, wy0, wx1, wy1, z, d=0.16):
    """The soffit and the edge of a roof."""
    if b.lod == 2:
        return
    o, i = [(*p, z - d) for p in rect(x0, y0, x1, y1)], [(*p, z - d) for p in rect(wx0, wy0, wx1, wy1)]
    b.rings([i, o, [(x, y, z) for x, y, _ in o]], SAND, crease=0)


def pole(b, x, y, z0, z1, r=0.07, ball=0.0):
    if b.lod == 2:
        return
    b.lathe(
        x,
        y,
        [(r, z0), (r * 0.7, z1 - 0.9)]
        + ([(ball, z1 - 0.75), (ball * 0.7, z1 - 0.55)] if ball and b.lod == 0 else [])
        + [(0.02, z1)],
        LEAD,
        b.pick(8, 4),
        50,
    )


def keep(b):
    x0, y0, x1, y1 = KEEP
    near = b.lod == 0
    brick = dict(frame=(0.28, 0.05), frame_mat=BRICK) if near else {}
    with b.part('keep'):
        sw, se, ne, nw = rect(*KEEP)
        low = 0 if b.lod == 2 else 1
        nn = [win(b, u, 585.95, 0.85, 1.65, **brick) for u in (4.95, 7.7)] + [
            win(b, u, 586.4, 0.28, 1.15, glass=DARK) for u in (2.25, 10.5)
        ] * low
        ww = [
            win(b, 2.4, 585.95, 0.75, 1.5, **brick),
            win(b, 5.8, 585.9, 1.05, 2.1, shape='segment', **brick),
            win(b, 5.8, 580.0, 1.45, 2.7),
            win(b, 5.8, 575.0, 1.45, 2.3),
            win(b, 5.8, 566.6, 1.3, 3.2, shape='pointed'),
            win(b, 5.8, 561.0, 1.5, 3.2, shape='arch', glass='door'),
        ]
        ee = [win(b, u, 585.95, 0.8, 1.35, **brick) for u in (6.0, 9.15)] + [
            win(b, 7.9, 577.6, 0.8, 1.6, **brick)
        ] * low
        ss = [win(b, u, 585.8, 0.72, 1.45) for u in (5.75, 6.75, 7.75)] + [
            win(b, 10.9, 585.8, 0.8, 1.45, **brick),
            win(b, 7.2, 580.6, 0.22, 0.9, glass=DARK),
        ][: 1 + low]
        b.wall(sw, se, G, 588.2, W, ss)
        b.wall(se, ne, G, 588.2, W, ee)
        b.wall(ne, nw, G, 588.2, W, nn)
        b.wall(nw, sw, G, 588.2, W, ww)
        if b.lod < 2:
            P, l = b.on_wall(nw, sw)
            for z0, z1 in ((570.3, 574.9), (577.45, 579.9), (582.8, 584.3)):
                b._block(P, 4.1, 7.5, z0, z1, 0.12, SAND)  # the strip of dressed stone up the west front
            for s0, s1 in ((4.1, 5.05), (6.55, 7.5)):
                for z0, z1 in ((561.0, 570.3), (574.9, 577.45), (579.9, 582.8)):
                    b._block(P, s0, s1, z0, z1, 0.12, SAND)
        if near:
            P, l = b.on_wall(sw, se)
            b._block(P, 5.3, 8.2, 587.28, 587.5, 0.1, BRICK)
            b._block(P, 5.3, 8.2, 585.6, 585.78, 0.1, BRICK)
            b._block(P, 2.55, 3.55, 585.8, 587.6, 0.06, BRICK)
            P, l = b.on_wall(se, ne)
            b._block(P, 2.4, 3.5, 585.8, 587.6, 0.06, BRICK)
            P, l = b.on_wall(nw, sw)
            b._block(P, 8.75, 9.85, 585.8, 587.75, 0.06, BRICK)
        if b.lod < 2:
            b.sweep(rect(*KEEP), [(0, 587.75), (0.14, 587.9), (0.14, 588.2), (0.3, 588.24)], BRICK)
    with b.part('keep roof'):
        rise(
            b,
            [(-7.35, -8.45, 6.25, 4.5, 588.25), (-6.56, -7.53, 5.57, 3.64, 588.82)],
            (-1.7, -1.93, 0.82, -1.93),
            598.25,
            BROWN,
        )
        eaves(b, -7.35, -8.45, 6.25, 4.5, -7.2, -8.2, 6.1, 4.2, 588.25)
        if b.lod == 2:
            b.flat(rect(-7.35, -8.45, 6.25, 4.5), 588.25, BROWN, up=False)
        for x in (-1.7, 0.8):
            pole(b, x, -1.93, 598.0, 602.0, 0.1, 0.24)
        if b.lod < 2:
            b.lathe(
                -3.95,
                -6.75,
                [(0.36, 590.0), (0.36, 591.9), (0.3, 591.95), (0.3, 594.0), (0.4, 594.05), (0.4, 594.4), (0, 594.45)],
                SAND,
                12,
            )
    with b.part('keep chimney'):
        b.box(4.55, -4.5, 588.0, 6.0, -2.4, 593.4, BRICK)
        b.box(4.75, -4.25, 593.4, 5.85, -2.65, 597.1, BRICK)
        if b.lod < 2:
            b.box(4.4, -4.65, 593.1, 6.12, -2.25, 593.5, BRICK, bottom=True)
            b.box(4.62, -4.4, 596.9, 6.0, -2.5, 597.35, BRICK, bottom=True)
        if b.lod < 2:  # its foot steps up out of the eaves
            for y0_, y1_, z in ((-5.1, -1.8, 588.95), (-4.8, -2.1, 589.6)):
                b.box(5.0, y0_, 588.2, 6.18, y1_, z, BRICK, bottom=True)
    with b.part('keep oriels'):
        b.box(-7.85, -4.1, 587.9, -4.8, 0.1, 591.35, SAND, bottom=True)
        if b.lod < 2:
            b.box(-7.98, -4.2, 591.2, -5.0, 0.2, 591.45, BRICK, bottom=True)
            for a in (-4.1, -2.5, -0.9):
                b.box(-7.9, a, 591.45, -5.4, a + 1.0, 592.35, SAND)
            P, l = b.on_wall((-7.85, 0.1), (-7.85, -4.1))
            b._block(P, 1.55, 2.65, 589.4, 590.8, 0.06, 'glass')
            # the balcony under it
            poly = [(-6.9, -4.75), (-8.0, -4.6), (-8.55, -3.9), (-8.55, 0.1), (-8.0, 0.8), (-6.9, 0.95)][::-1]
            b.prism(poly, 584.55, 584.85, SAND, bottom=True)
            P, l = b.on_wall((-6.95, 0.95), (-6.95, -4.75))
            for i in range(5):
                bracket(b, P, 0.65 + i * 1.08, 0.36, 1.35, 1.75, 584.55)
            for p, q in zip(poly, poly[1:]):
                P, l = b.on_wall(p, q)
                bar(b, P, 0, l, 585.7, 585.88, 0.0, -0.2)
                bar(b, P, 0, l, 584.85, 585.0, 0.0, -0.16)
                n = max(1, round(l / 0.8))
                bar(b, P, 0, l, 585.0, 585.7, -0.07, -0.13)
                for i in range(n + 1):
                    s = min(max(l * i / n, 0.1), l - 0.1)
                    bar(b, P, s - 0.1, s + 0.1, 585.0, 585.7, 0.0, -0.2)
        # the round oriel at the south-west corner
        cx, cy = -7.25, -7.95
        n = b.pick(8, 8, 6)
        b.lathe(
            cx,
            cy,
            [
                (0.1, 584.25),
                (0.5, 584.45),
                (0.85, 585.2),
                (1.12, 585.45),
                (1.22, 585.9),
                (1.24, 586.25),
                (1.02, 586.3),
                (1.02, 589.75),
            ],
            SAND,
            n,
            30,
            phase=22.5,
        )
        b.lathe(
            cx,
            cy,
            [(0.95, 589.72), (1.42, 589.75), (0.78, 590.75), (0.2, 591.9), (0.07, 593.4), (0, 593.7)],
            TILE,
            n,
            30,
            phase=22.5,
        )
        if b.lod == 0:
            for a in (135, 180, 225, 270, 315):
                with b.at(cx, cy, 0, a + 90):
                    P, l = b.on_wall((-0.3, -0.95), (0.3, -0.95))
                    b._block(P, 0.06, 0.54, 587.7, 589.0, 0.06, DARK)


def wing(b):
    E, N, X, S, S2, M = 5.6, 14.0, -23.75, 1.03, 3.14, -14.8
    with b.part('lake wing'):
        up = [win(b, u, 567.1, 0.95, 1.8) for u in (1.65, 5.2, 9.4, 13.2, 17.85, 26.35)]
        down = [win(b, u, 563.8, 0.95, 1.7) for u in (5.3, 13.25, 17.85)]
        door = [win(b, 9.4, 561.2, 1.45, 4.1, shape='arch', depth=0.35, glass='door')]
        a, c = (E - 0.2, N), (X, N)
        b.wall(a, c, G, 569.55, W, up + down + door)
        shutters(b, a, c, [(o.u, o.z, o.w, o.h) for o in up + down])
        a, c = (X, N), (X, S)
        ws = [win(b, u, 567.1, 0.95, 1.8) for u in (3.2, 5.6, 8.4, 11.2)] + [
            win(b, u, 563.6, 0.95, 1.8) for u in (6.8, 9.2, 11.4)
        ]
        b.wall(a, c, G, 569.55, W, ws)
        shutters(b, a, c, [(o.u, o.z, o.w, o.h) for o in ws])
        a, c = (X, S), (M, S)
        ws = [
            win(b, u, z, 1.5, 1.8, frame=(0.2, 0.05) if b.lod == 0 else None, frame_mat=SAND)
            for u in (2.3, 6.5)
            for z in (567.0, 563.0)
        ]
        b.wall(a, c, G, 569.55, W, ws)
        b.wall((M, S), (M, S2), G, 569.55, W)
        a, c = (M, S2), (-6.9, S2)
        b.wall(
            a,
            c,
            G,
            569.75,
            W,
            [
                win(b, u, z, 1.5, 1.8, frame=(0.2, 0.05) if b.lod == 0 else None, frame_mat=SAND)
                for u in (2.0, 5.6)
                for z in (566.9, 562.6)
            ],
        )
    with b.part('wing roof'):
        low = [
            (E, 14.95),
            (-24.65, 14.95),
            (-24.65, 0.2),
            (-14.05, 0.2),
            (-14.05, 2.45),
            (-6.9, 2.45),
            (-6.9, 4.1),
            (E, 4.1),
        ]
        ze, zk = 569.5, 571.05
        eave = [(E, 14.95), (-24.65, 14.95), (-24.65, 0.2), (-14.05, 0.2), (-14.05, 2.45), (-6.9, 2.45)]
        kink = [(E, 12.33), (-22.14, 12.33), (-22.14, 2.5), (-16.15, 2.5), (-16.15, 4.45), (-6.9, 4.45)]
        b.rings([[(*p, ze) for p in eave], [(*p, zk) for p in kink]], BROWN, closed=False)
        if b.lod < 2:
            wall = [(E, N), (X, N), (X, S), (M, S), (M, S2), (-6.9, S2)]
            b.rings(
                [[(*p, ze - 0.14) for p in wall], [(*p, ze - 0.14) for p in eave], [(*p, ze) for p in eave]],
                SAND,
                closed=False,
            )
        else:
            b.flat(low, ze, BROWN, up=False)
        zr = 574.45
        r1, r2, r3 = (-18.88, 9.1, zr), (-19.17, 5.0, 574.15), (-6.2, 9.1, zr)
        k = [(*p, zk) for p in kink]
        b.face([k[0], k[1], r1, r3, (E, 9.1, zr)], BROWN)
        b.face([k[1], k[2], r2, r1], BROWN)
        b.face([k[2], k[3], r2], BROWN)
        b.face([k[3], k[4], r1, r2], BROWN)
        b.face([k[4], k[5], (-6.9, 7.35, 573.17), r3, r1], BROWN)
        # the high part that leans on the keep
        p, q = (-2.2, 3.97, 579.9), (1.9, 3.97, 579.9)
        b.face([(E, 9.1, zr), r3, p, q, (E, 8.0, 575.6)], BROWN)
        b.face([r3, (-6.95, 9.1, 573.1), (-6.95, 3.97, 572.15), p], BROWN)
        b.face([q, (E, 3.97, 575.6), (E, 8.0, 575.6)], BROWN)
        b.face([(-6.97, 7.0, 572.75), (-6.97, 3.9, 570.4), (-6.97, 3.9, 572.17), (-6.97, 7.3, 572.85)], W)
        for x in (3.7, 0.1, -4.2, -7.6, -12.2):
            dormer(b, x, 13.55, 0, 570.6, 1.75, 1.25, 2.6, 'wood', BROWN, pitch=38, over=0.3, win=(1.1, 0.95))
        for y in (10.9, 5.3):
            dormer(b, -23.3, y, 270, 570.5, 1.7, 1.2, 2.6, 'wood', BROWN, pitch=38, over=0.3, win=(1.1, 0.9))
        # the wide sandstone dormer over the south front
        if b.lod < 2:
            a, c = (-12.45, 3.12), (-9.65, 3.12)
            b.wall(
                a,
                c,
                569.75,
                572.1,
                SAND,
                [win(b, u, 570.75, 0.55, 1.3, shape='arch') for u in (0.65, 1.4, 2.15)],
                [(2.8, 572.1), (2.3, 572.9), (1.75, 573.2), (1.4, 573.75), (1.05, 573.2), (0.5, 572.9), (0, 572.1)],
            )
            b.face(
                [
                    (-12.45 + u, 3.15, z)
                    for u, z in (
                        (0, 572.08),
                        (0.5, 572.9),
                        (1.05, 573.2),
                        (1.4, 573.75),
                        (1.75, 573.2),
                        (2.3, 572.9),
                        (2.8, 572.08),
                    )
                ],
                SAND,
            )
            for s in (-1, 1):
                x = -11.05 + s * 1.4
                f = [(x, 3.12, 569.75), (x, 6.0, 569.75), (x, 6.0, 572.1), (x, 3.12, 572.1)]
                b.face(f if s > 0 else f[::-1], SAND)
                f = [
                    (x + s * 0.15, 3.2, 572.0),
                    (x + s * 0.15, 7.6, 572.0),
                    (-11.05, 7.6, 573.55),
                    (-11.05, 3.2, 573.55),
                ]
                b.face(f if s > 0 else f[::-1], BROWN)
                slab(b, f, [(p[0], p[1], p[2] - 0.12) for p in f], s > 0)
        if b.lod < 2:
            b.box(-22.95, 1.35, 570.0, -22.1, 1.95, 572.6, W)
        for y in (8.9, 5.2):
            pole(b, -19.05, y, 574.0, 575.6, 0.06, 0.13)
    with b.part('veranda'):
        c = [(-15.9, 13.9), (-16.6, 15.3), (-18.1, 16.1), (-20.2, 16.1), (-21.7, 15.3), (-22.4, 13.9)]
        for a, d in zip(c, c[1:]):
            l = math.dist(a, d)
            n = 1 if l < 1.8 else 2
            b.wall(
                a,
                d,
                G,
                565.75,
                W,
                [win(b, l * (i + 0.5) / n, 563.0, l / n - 0.28, 2.45, shape='segment', depth=0.12) for i in range(n)]
                if b.lod < 2
                else [win(b, l / 2, 563.0, l - 0.4, 2.4, depth=0.1)],
            )
        o = [(-15.55, 13.95), (-16.35, 15.6), (-18.0, 16.5), (-20.3, 16.5), (-21.95, 15.6), (-22.75, 13.95)]
        t = [(-17.6, 13.95), (-18.0, 14.2), (-18.6, 14.3), (-19.7, 14.3), (-20.3, 14.2), (-20.7, 13.95)]
        b.rings(
            [[(*p, 565.7) for p in c], [(*p, 565.75) for p in o], [(*p, 565.9) for p in o], [(*p, 566.75) for p in t]],
            'copper',
            closed=False,
        )
        b.face([(*p, 566.75) for p in t], 'copper')


def north_east(b):
    x0, y0, x1, y1 = R = (5.5, 5.95, 15.05, 14.85)
    near = b.lod == 0
    with b.part('north-east tower'):
        sw, se, ne, nw = rect(*R)
        n = [win(b, 4.6, 571.4, 1.3, 2.3), win(b, 4.6, 567.2, 1.3, 2.3), win(b, 4.6, 563.4, 1.3, 2.1)]
        w = [win(b, 1.3, 574.5, 0.75, 1.5), win(b, 1.3, 571.5, 0.75, 1.6), win(b, 5.0, 575.0, 0.75, 1.1)][
            : b.pick(2, 2, 1)
        ]
        b.wall(ne, nw, G, 576.13, W, n)
        b.wall(nw, sw, G, 576.13, W, w)
        b.wall(sw, se, 570, 576.13, W)
        b.wall(se, ne, G, 576.13, W, [win(b, u, z, 0.95, 1.65) for u in (3.0, 6.0) for z in (571.6, 574.5)])
        if b.lod < 2:
            P, l = b.on_wall(ne, nw)
            for s0, s1 in ((3.2, 3.95), (5.25, 6.0)):
                b._block(P, s0, s1, 561.5, 574.4, 0.12, SAND)
            for z0, z1 in ((565.6, 567.1), (569.6, 571.3), (573.8, 574.4)):
                b._block(P, 3.95, 5.25, z0, z1, 0.12, SAND)
            for z in (570.6, 574.0):
                b._block(P, 3.0, 6.2, z, z + 0.18, 0.3, SAND)
        # the gable with the clock
        c = 10.35
        a, d = (c + 1.65, y1 + 0.2), (c - 1.65, y1 + 0.2)
        b.wall(
            a,
            d,
            574.4,
            578.0,
            W,
            [win(b, 1.65, 574.95, 1.3, 2.05, depth=0.15)],
            [(3.3, 578.3), (1.65, 581.6), (0, 578.3)],
        )
        for s in (-1, 1):
            x = c + s * 1.65
            f = [(x, y1 - 1.6, 574.4), (x, y1 + 0.2, 574.4), (x, y1 + 0.2, 578.3), (x, y1 - 1.6, 578.3)]
            b.face(f if s > 0 else f[::-1], W)
            f = [
                (c + s * 1.95, y1 - 1.7, 577.95),
                (c + s * 1.95, y1 + 0.4, 577.95),
                (c, y1 + 0.4, 581.85),
                (c, y1 - 3.4, 581.85),
            ]
            b.face(f if s > 0 else f[::-1], BROWN)
            g = [(p[0], p[1], p[2] - 0.14) for p in f]
            b.lod == 2 or slab(b, f, g, s > 0)
        if near:
            b.clock(a, d, 1.65, 579.35, 0.62)
    with b.part('north-east roof'):
        rise(
            b,
            [(5.05, 5.5, 15.4, 15.0, 576.1), (6.59, 6.75, 13.9, 13.6, 576.95)],
            (9.45, 10.06, 11.04, 10.06),
            583.7,
            BROWN,
        )
        eaves(b, 5.05, 5.5, 15.4, 15.0, *R, 576.1)
        if b.lod == 2:
            b.flat(rect(5.05, 5.5, 15.4, 15.0), 576.1, BROWN, up=False)
        for x in (9.6, 10.9):
            pole(b, x, 10.06, 583.5, 585.05, 0.08, 0.17)
    with b.part('north-east terrace'):
        q = [(14.4, 4.45), (17.35, 4.45), (17.75, 9.75), (14.4, 9.85)]
        b.prism(q, G, 570.0, W, top='paving')
        if b.lod < 2:
            for k, (a, c) in enumerate(zip(q[:3], q[1:])):
                P, l = b.on_wall(a, c)
                bar(b, P, 0, l, 569.8, 570.95, 0.1, -0.15)
        else:
            b.prism(q, 570.0, 570.9, SAND, top='paving')


def east(b):
    with b.part('east range'):
        a, c, d, e = (13.6, -7.8), (13.65, -0.2), (14.55, 0.8), (14.75, 5.95)
        b.wall(a, c, G, 570.35, W, [win(b, u, 567.1, 1.05, 2.0) for u in (2.05, 3.35)])
        b.wall(c, d, G, 571.95, W, [win(b, 0.67, 566.2, 0.7, 2.2)])
        b.wall(
            d,
            e,
            G,
            572.3,
            W,
            [win(b, u, 566.2, 0.95, 2.4) for u in (1.6, 3.0)] + ([win(b, 2.7, 570.35, 0.9, 1.4)] if b.lod < 2 else []),
        )
        z = lambda x: 576.75 - 0.805 * (x - 5.85)
        b.face(
            [
                (14.1, -7.8, z(14.1)),
                (14.1, 0.6, z(14.1)),
                (5.85, 0.6, z(5.85)),
                (5.85, -9.9, z(5.85)),
                (13.0, -9.9, z(13.0)),
            ],
            TILE,
        )
        b.face([(5.85, -9.9, 574.45), (8.7, -9.9, 574.45), (5.85, -9.9, z(5.85))], TILE)
        if b.lod < 2:
            b.face(
                [
                    (14.1, -7.8, z(14.1) - 0.15),
                    (14.1, 0.6, z(14.1) - 0.15),
                    (14.1, 0.6, z(14.1)),
                    (14.1, -7.8, z(14.1)),
                ],
                SAND,
            )
            b.face([(13.6, -7.8, 570.0), (13.6, 0.6, 570.0), (14.1, 0.6, 569.96), (14.1, -7.8, 569.96)], SAND)
        # the part towards the tower: a ridge across, hipped to the east with a small gable
        r, s = (5.85, 3.65, 576.85), (11.9, 3.65, 576.85)
        f = [(9.0, 0.0, z(9.0)), (13.7, -0.35, 571.2), (14.9, 0.6, 572.0), (15.1, 5.95, 572.5)]
        b.face([(5.85, 2.9, 575.9), (9.4, 0.0, 572.25), f[1], s, r], TILE)
        b.face([f[1], f[2], s], TILE)
        b.face([f[2], f[3], (12.9, 5.95, 575.0), s], TILE)
        b.face([s, (12.9, 5.95, 575.0), (5.85, 5.95, 575.3), r], TILE)
        if b.lod < 2:
            b.face([(13.7, -0.35, 571.05), (14.9, 0.6, 571.85), f[2], f[1]], SAND)
            b.face([(14.9, 0.6, 571.85), (15.1, 5.95, 572.35), f[3], f[2]], SAND)
            b.face(
                [
                    (13.65, -0.2, 571.1),
                    (14.55, 0.8, 571.85),
                    (14.75, 5.95, 572.3),
                    (15.1, 5.95, 572.35),
                    (14.9, 0.6, 571.85),
                    (13.7, -0.35, 571.05),
                ],
                SAND,
            )
            a, c = (14.72, 2.15), (14.78, 4.85)
            b.wall(
                a, c, 572.0, 573.3, SAND, [win(b, 1.35, 572.45, 0.8, 1.35)], [(2.7, 573.3), (1.35, 575.45), (0, 573.3)]
            )
            for y0, y1, k in ((2.0, 3.5, 1), (5.0, 3.5, -1)):
                g = [(14.95, y0, 573.05), (14.95, y1, 575.55), (12.0, y1, 575.55), (12.0, y0, 573.05)]
                b.face(g if k > 0 else g[::-1], TILE)
                slab(b, g, [(p[0], p[1], p[2] - 0.14) for p in g], k > 0)
                b.face(
                    [
                        (14.75, 2.15 if k > 0 else 4.85, 572.0),
                        (12.6, 2.15 if k > 0 else 4.85, 572.0),
                        (12.6, 2.15 if k > 0 else 4.85, 573.3),
                        (14.75, 2.15 if k > 0 else 4.85, 573.3),
                    ][:: -1 if k > 0 else 1],
                    SAND,
                )
        b.dormer(10.3, -0.9, 90, 573.6, 1.9, 1.75, 3.0, W, TILE, 'hip', pitch=42, over=0.3, win=(1.4, 1.1))
    with b.part('south-east turret'):
        x0, y0, x1, y1 = 11.5, -10.4, 13.85, -7.6
        b.lod == 2 or b.box(x0, y0, G, x1, y1, 569.6, 'rubble', top=False)
        X = 14.1
        q = [(11.5, -10.4), (X - 0.35, -10.4), (X, -10.05), (X, -7.75), (X - 0.35, -7.4), (11.5, -7.4)]
        n = len(q)
        z0 = 569.3 if b.lod < 2 else G
        for i in range(n):
            a, c = q[i], q[(i + 1) % n]
            if i != n - 1:
                b.wall(
                    a,
                    c,
                    z0,
                    573.35,
                    SAND,
                    [win(b, 1.15, 571.75, 0.95, 1.6)]
                    if i == 2
                    else [win(b, 1.1, 571.75, 0.8, 1.6)]
                    if i == 4 and b.lod < 2
                    else [],
                )
        if b.lod < 2:
            b.flat(q, 569.3, SAND, up=False)
            P, l = b.on_wall((13.85, -10.4), (13.85, -7.4))
            [bracket(b, P, s, 0.36, 0.25, 1.3, 569.3) for s in (0.55, 1.5, 2.45)]
        rise(
            b,
            [(11.1, -10.75, 14.45, -7.05, 573.4), (11.95, -9.95, 13.65, -7.85, 574.3)],
            (12.75, -8.95, 12.85, -8.95),
            576.7,
            TILE,
        )
        eaves(b, 11.1, -10.75, 14.45, -7.05, 11.5, -10.4, 13.9, -7.4, 573.4)
        pole(b, 12.8, -8.95, 576.4, 578.4, 0.1, 0.17)


def crow(w, z0, z1, n, top=0.5):
    """A stepped gable over a wall w wide, from the right end up and down again."""
    s = (w - top) / 2 / n
    h = (z1 - z0) / n
    r = []
    for i in range(n):
        r += [(w - s * i, z0 + h * (i + 1)), (w - s * (i + 1), z0 + h * (i + 1))]
    return r + [(w - u, z) for u, z in r[::-1]]


def south_east(b):
    x0, y0, x1, y1 = R = (6.3, -17.85, 13.0, -10.3)
    with b.part('south-east tower'):
        sw, se, ne, nw = rect(*R)
        b.wall(sw, se, G, 574.8, OCHRE, [win(b, 3.5, 565.8, 1.7, 3.1), win(b, 3.5, 571.0, 1.7, 3.5, depth=0.3)])
        b.wall(se, ne, G, 574.8, OCHRE, [win(b, 3.8, 571.5, 2.6, 3.1), win(b, 3.8, 567.3, 0.75, 2.0)])
        b.wall(ne, nw, 570, 574.8, OCHRE)
        b.wall(nw, sw, G, 574.8, OCHRE)
        if b.lod < 2:
            P, l = b.on_wall(se, ne)
            b._block(P, 2.2, 5.4, 571.2, 571.45, 0.3, SAND)
            b._block(P, 2.2, 5.4, 574.65, 575.45, 0.42, SAND)
            b._block(P, 3.1, 4.5, 575.45, 576.0, 0.42, SAND)
            # south: the stepped gable over the balcony
            c = 9.8
            a, d = (c - 1.75, y0 - 0.43), (c + 1.75, y0 - 0.43)
            b.wall(
                a,
                d,
                570.2,
                574.9,
                SAND,
                [win(b, 1.75, 571.0, 1.6, 3.5, depth=0.35), win(b, 1.75, 575.5, 0.75, 0.75, shape='round')][
                    : b.pick(2, 1)
                ],
                crow(3.5, 574.9, 578.4, 5, 0.7),
            )
            back = [(d[0], y0 + 0.45), (a[0], y0 + 0.45)]
            b.wall(*back, 574.9, 575.0, SAND, [], [(3.5, 575.0), *crow(3.5, 575.0, 578.4, 5, 0.7), (0, 575.0)][1:-1])
            s = [(u, z) for u, z in crow(3.5, 574.9, 578.4, 5, 0.7)]
            s = [(3.5, 570.2)] + s + [(0, 570.2)]
            for (u, z), (v, w) in zip(s, s[1:]):
                b.face(
                    [(a[0] + u, a[1], z), (a[0] + u, back[0][1], z), (a[0] + v, back[0][1], w), (a[0] + v, a[1], w)],
                    SAND,
                )
            q = [(c - 2.1, y0 + 0.1), (c - 2.1, y0 - 1.25), (c + 2.1, y0 - 1.25), (c + 2.1, y0 + 0.1)]
            b.prism(q, 569.75, 570.35, SAND, bottom=True)
            P, l = b.on_wall((c - 2.1, y0), (c + 2.1, y0))
            [bracket(b, P, s, 0.5, 1.1, 1.9, 569.75) for s in (0.35, l - 0.35)]
            for a, d in zip(q, q[1:]):
                P, l = b.on_wall(a, d)
                bar(b, P, 0, l, 571.15, 571.35, 0, -0.2)
                n = max(1, round(l / 1.05))
                if b.lod:
                    bar(b, P, 0, l, 570.35, 571.15, -0.04, -0.16)
                    continue
                for i in range(n + 1):
                    s = min(max(l * i / n, 0.1), l - 0.1)
                    bar(b, P, s - 0.1, s + 0.1, 570.35, 571.15, 0, -0.2)
                for i in range(n):
                    u0, u1 = max(l * i / n, 0.1) + 0.1, min(l * (i + 1) / n, l - 0.1) - 0.1
                    [
                        bar(
                            b,
                            P,
                            u0 + (u1 - u0) * k / 3 - 0.05,
                            u0 + (u1 - u0) * k / 3 + 0.05,
                            570.35,
                            571.15,
                            -0.04,
                            -0.15,
                        )
                        for k in (1, 2)
                    ]
    with b.part('south-east roof'):
        rise(
            b,
            [(5.9, -18.25, 13.4, -9.9, 574.72), (7.38, -17.06, 12.26, -10.35, 575.87)],
            (9.62, -14.58, 9.97, -12.7),
            581.85,
            TILE,
            cap=True,
        )
        eaves(b, 5.9, -18.25, 13.4, -9.9, *R, 574.72)
        if b.lod == 2:
            b.flat(rect(5.9, -18.25, 13.4, -9.9), 574.72, TILE, up=False)
        for y in (-14.5, -12.85):
            pole(b, 9.8, y, 581.7, 584.4, 0.07, 0.12)


def south(b):
    X, Y = -11.0, -17.68
    with b.part('south range'):
        a, c = (X, Y), (6.4, Y)
        b.wall(
            a,
            c,
            G,
            571.35,
            OCHRE,
            [win(b, x - X, 566.2, 1.45, 2.9, shape='segment') for x in (0.95, 3.85)]
            + [win(b, 7.6, 566.0, 0.7, 2.2, glass='door'), win(b, 3.4, 567.0, 0.75, 2.7, shape='pointed')],
        )
        b.wall(
            (X, -8.0),
            a,
            G,
            571.35,
            OCHRE,
            [win(b, 5.4, 567.2, 0.8, 2.9, shape='pointed'), win(b, 1.8, 568.7, 0.55, 1.5)],
        )
        if b.lod < 2:  # the frieze under the eaves
            P, l = b.on_wall((X, -10.4), a)
            b._block(P, 0, l, 570.5, 571.35, 0.1, OCHRE)
            P, l = b.on_wall(a, (-5.6, Y))
            b._block(P, 0, 1.95, 570.5, 571.35, 0.1, OCHRE)
            b._block(P, 4.85, l, 570.5, 571.35, 0.1, OCHRE)
    with b.part('south roof'):
        k = (-6.95, -11.64)
        e = (-11.4, -18.0)
        z, ze, zt = 574.6, 571.4, 576.97
        m, m1 = (-9.9, -15.0, 572.48), (6.4, -15.0, 572.48)  # the main slope has a kink three metres above the eaves
        b.face([(*e, ze), (6.4, -18.0, ze), m1, m], TILE)
        b.face([m, m1, (6.4, -7.95, zt), (k[0], -7.95, zt), (*k, z)], TILE)
        b.face([(*e, ze), m, (*k, z), (k[0], -10.6, z), (e[0], -10.6, ze)], TILE)
        b.face([(k[0], -7.95, 573.3), (k[0], -7.95, zt), (*k, z), (k[0], k[1], 573.3)][::-1], W)
        b.face([(e[0], -10.6, 571.35), (k[0], -10.6, z), (k[0], -10.6, 571.35)], OCHRE)
        if b.lod < 2:
            q = [(e[0], -10.6), e, (6.4, -18.0)]
            i = [(X, -10.6), (X, Y), (6.4, Y)]
            b.rings(
                [[(*p, 571.22) for p in i], [(*p, 571.22) for p in q], [(*p, 571.4) for p in q]], SAND, closed=False
            )
        for c in (0.95, 3.85):
            gable(b, c, 1.42, 570.9, 573.95, 575.8, Y + 0.18, -10.4, [win(b, 1.42, 571.75, 1.1, 2.0)], OCHRE)
        gable(
            b,
            -7.65,
            1.35,
            570.6,
            572.0,
            574.1,
            Y + 0.05,
            -13.4,
            [win(b, 1.35, 571.4, 0.75, 0.75, shape='round')],
            OCHRE,
            575.35,
        )
        dormer(b, -3.0, -16.9, 180, 571.95, 1.9, 1.4, 3.6, W, TILE, pitch=45, over=0.25)
        if b.lod < 2:
            b.box(-2.55, -12.55, 574.0, -1.6, -11.6, 578.2, BRICK)
            b.box(-2.68, -12.68, 578.0, -1.47, -11.47, 579.0, SAND, bottom=True)


def gable(b, x, h, z0, ze, zr, y, back, wins, mat, top=None):
    """A gabled bay on the south front: wall, coping, and the roof running back into the main one."""
    t = top or zr + 0.45
    o = 0.24
    s = (t - ze) / h
    b.wall((x - h, y), (x + h, y), z0, ze, mat, wins if b.lod < 2 or not top else [], [(2 * h, ze), (h, t), (0, ze)])
    yb = y + b.pick(0.35, 0.35, 0.02)
    b.face([(x + h, yb, ze), (x - h, yb, ze), (x, yb, t)], mat)
    for k in (-1, 1):
        f = [(x + k * h, y, z0), (x + k * h, back, z0), (x + k * h, back, ze), (x + k * h, y, ze)]
        b.face(f if k > 0 else f[::-1], mat)
        f = [
            (x + k * (h + 0.06), y + 0.3, ze - 0.05),
            (x + k * (h + 0.06), back, ze - 0.05),
            (x, back, zr),
            (x, y + 0.3, zr),
        ]
        b.face(f if k > 0 else f[::-1], TILE)
        if b.lod == 2:
            continue
        # the coping
        p = [(h + 0.12, ze - 0.12), (0, t + 0.02), (0, t + 0.24), (h + 0.12, ze + 0.12)]
        A = [(x + k * u, y - 0.1, z) for u, z in p]
        B = [(u, y + 0.32, z) for u, _, z in A]
        g = lambda q: b.face(q if k < 0 else q[::-1], SAND)
        g(A)
        g(B[::-1])
        g([A[3], A[2], B[2], B[3]])
        g([A[1], A[0], B[0], B[1]])
        g([A[0], A[3], B[3], B[0]])
    if b.lod == 0:
        b.lathe(x, y + 0.1, [(0.16, t + 0.05), (0.09, t + 0.2), (0.17, t + 0.33), (0.04, t + 0.5)], SAND, 6)


def terrace(b):
    """The corbelled terrace over the canted end beside the keep."""
    with b.part('keep terrace'):
        w = [(-6.9, -5.35), (-9.65, -5.35), (-11.0, -8.0)]
        b.rings([[(*p, G) for p in w], [(*p, 571.3) for p in w]], W, closed=False)
        o = [
            (-6.9, 1.4),
            (-8.2, 1.4),
            (-8.25, -4.75),
            (-10.05, -4.75),
            (-11.85, -6.35),
            (-11.95, -9.4),
            (-10.9, -10.65),
            (-6.9, -10.65),
        ]
        m = [
            (-6.9, 1.2),
            (-7.1, 1.2),
            (-7.1, -5.35),
            (-9.65, -5.35),
            (-10.3, -6.6),
            (-11.0, -8.0),
            (-11.0, -10.55),
            (-6.9, -10.55),
        ]
        if b.lod == 2:
            b.rings(
                [[(*p, 571.2) for p in m], [(*p, 572.6) for p in o], [(*p, 574.35) for p in o]], BRICK, closed=False
            )
            b.flat(o, 574.35, 'paving')
            return
        b.rings(
            [
                [(*p, 571.2) for p in m],
                [(*((p[0] + q[0]) / 2, (p[1] + q[1]) / 2), 572.0) for p, q in zip(m, o)],
                [(*p, 572.6) for p in o],
                [(*p, 573.35) for p in o],
            ],
            BRICK,
            closed=False,
        )
        b.flat(o, 573.35, 'paving')
        for a, c in zip(o, o[1:-1]):
            P, l = b.on_wall(a, c)
            if b.lod:
                bar(b, P, 0, l, 573.3, 574.35, -0.03, -0.2)
                continue
            bar(b, P, 0, l, 574.15, 574.37, 0, -0.22)
            bar(b, P, 0, l, 573.3, 573.5, -0.03, -0.2)
            n = max(1, round(l / 1.2))
            bar(b, P, 0, l, 573.5, 574.15, -0.06, -0.14)
            for i in range(n + 1):
                s = min(max(l * i / n, 0.12), l - 0.12)
                bar(b, P, s - 0.12, s + 0.12, 573.5, 574.15, 0.0, -0.22)


def bridge(b):
    with b.part('bridge'):
        # the round stair at the corner of the wing and the lean-to beside it
        b.lathe(-24.55, 14.85, [(1.5, G - 3.5), (1.5, 567.2)], W, b.pick(14, 10, 6), 60)
        b.lathe(-24.55, 14.85, [(1.45, 567.15), (2.0, 567.2), (0, 568.3)], BROWN, b.pick(14, 10, 6), 20)
        b.wall((-25.52, 14.4), (-25.52, 9.75), G - 3, 565.1, W)
        b.wall((-25.52, 9.75), (-23.7, 9.75), G - 3, 565.2, W, [], [(1.82, 566.2), (0, 565.2)])
        b.face([(-25.95, 14.9, 565.05), (-25.95, 9.45, 565.05), (-23.75, 9.45, 566.25), (-23.75, 14.9, 566.25)], BROWN)
        b.lod == 2 or b.face([(-25.95, 9.45, 565.05), (-23.75, 9.45, 565.05), (-23.75, 9.45, 566.25)], W)
        x0, x1 = -32.4, -25.6
        y0, y1 = 13.95, 16.05
        for a, c in (((x0, y0), (x1, y0)), ((x1, y1), (x0, y1))):
            b.wall(
                a,
                c,
                562.05,
                565.3,
                W,
                [win(b, u, 564.0, 0.8, 0.75, depth=0.1) for u in ((2.4, 4.6) if b.lod < 2 else (3.4,))],
            )
            P, l = b.on_wall(a, c)
            if b.lod < 2:
                timber(b, P, l, 562.05, 565.3, 4)
        b.flat(rect(x0, y0, x1, y1), 562.05, 'wood-dark', up=False)
        r = [(y0 - 0.4, 565.15), (y0 + 0.45, 566.1), (15.0, 567.1), (y1 - 0.45, 566.1), (y1 + 0.4, 565.15)]
        for p, q in zip(r, r[1:]):
            b.face([(x0, p[0], p[1]), (-25.4, p[0], p[1]), (-25.4, q[0], q[1]), (x0, q[0], q[1])], BROWN)
        if b.lod == 0:  # the struts below
            for y in (14.15, 15.0, 15.85):
                b.beam((-25.7, y, 559.9), (-28.0, y, 562.0), 0.25, 0.25, 'wood-dark')
                b.beam((-32.5, y, 560.2), (-30.5, y, 562.0), 0.25, 0.25, 'wood-dark')


def timber(b, P, l, z0, z1, n):
    """The frame of dark timber: sill, rail, head and posts stand out of the plaster."""
    if b.lod == 1:
        b._block(P, 0, l, z0, z0 + 0.35, 0.08, 'wood-dark')
        return
    for a, c in ((z0, z0 + 0.32), (z0 + 1.55, z0 + 1.72), (z1 - 0.25, z1)):
        b._block(P, 0, l, a, c, 0.08, 'wood-dark')
    for i in range(n + 1):
        s = min(max(l * i / n, 0.11), l - 0.11)
        b._block(P, s - 0.11, s + 0.11, z0 + 0.32, z0 + 1.55, 0.08, 'wood-dark')
        b._block(P, s - 0.11, s + 0.11, z0 + 1.72, z1 - 0.25, 0.08, 'wood-dark')


TX, TY = -34.17, 15.15


def lake_tower(b):
    with b.part('lake tower'):
        n = b.pick(24, 12, 8)
        b.lathe(
            TX,
            TY,
            [(2.25, 554.5), (2.2, 557.6), (2.05, 560.6), (2.05, 561.0)]
            + ([(2.45, 561.15), (2.45, 561.4), (2.8, 561.55), (2.8, 562.0)] if b.lod < 2 else [(2.8, 562.0)]),
            'rubble',
            n,
            40,
            phase=0,
        )
        o = [(TX + 2.95 * math.cos(math.radians(a)), TY + 2.95 * math.sin(math.radians(a))) for a in range(0, 360, 45)]
        b.flat(o, 562.0, 'wood-dark', up=False)
        for i in range(8):
            a, c = o[i], o[(i + 1) % 8]
            l = math.dist(a, c)
            P, _ = b.on_wall(a, c)
            b.wall(
                a, c, 562.0, 565.75, W, [win(b, l / 2, 563.8, 1.15, 1.25, depth=0.1)] if i in (1, 2, 4, 5, 6) else []
            )
            if b.lod < 2:
                timber(b, P, l, 562.0, 565.75, 1)
        roof = [
            (2.8, 565.7),
            (3.95, 565.75),
            (3.3, 566.15),
            (2.6, 566.6),
            (1.95, 567.3),
            (1.45, 568.6),
            (1.1, 570.5),
            (0.75, 572.7),
            (0.42, 574.6),
        ]
        roof = b.pick(roof, [roof[i] for i in (0, 1, 3, 5, 8)], [roof[i] for i in (0, 1, 4, 8)])
        b.lathe(TX, TY, roof, BROWN, 8, 25, phase=0)
        b.lathe(
            TX,
            TY,
            b.pick(
                [
                    (0.42, 574.6),
                    (0.17, 575.8),
                    (0.1, 577.0),
                    (0.26, 577.15),
                    (0.26, 577.4),
                    (0.08, 577.6),
                    (0.03, 579.4),
                ],
                [(0.42, 574.6), (0.17, 575.8), (0.1, 577.5), (0.02, 579.4)],
                [(0.42, 574.6), (0.0, 579.0)],
            ),
            LEAD,
            b.pick(8, 6, 4),
            50,
        )
        if b.lod == 0:  # the balcony to the south-west
            u = 202.5
            with b.at(TX, TY, 0, u + 90):
                y = -2.95 * math.cos(math.pi / 8)
                b.box(-1.1, y - 0.95, 562.0, 1.1, y, 562.2, 'wood-dark', bottom=True)
                b.box(-1.1, y - 0.95, 563.0, 1.1, y - 0.83, 563.12, 'wood-dark', bottom=True)
                for x in (-1.1, 0.98):
                    b.box(x, y - 0.95, 563.0, x + 0.12, y, 563.12, 'wood-dark', bottom=True)
                for i in range(6):
                    x = -1.1 + i * 0.416
                    b.box(x, y - 0.95, 562.2, x + 0.12, y - 0.83, 563.0, 'wood-dark', top=False)
