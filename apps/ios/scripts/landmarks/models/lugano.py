"""Stazione di Lugano (Gotthardbahn, red and white again since 2017): the middle house of three storeys with its three arches and a heavy cornice on brackets,
two corner pavilions joined to it by lower links behind a terrace, the flat annexe to the north and the roof along the first platform.

Measured: swissSURFACE3D (walls, eaves, ridges, terrace, annexe, platform roof), swissBUILDINGS3D 3.0 (outlines), SWISSIMAGE. Windows, arches and mouldings after
photos of the square and of the side towards the tracks, set to the measured terrace and eaves.
Own frame: x along the square towards the north, y towards the tracks; x 0 is the middle of the house. Heights: square 334.9, terrace 341.75, eaves of the pavilions
347.65, eaves of the house 350.2, its ridge 353.2, platform roof 340.
Not known: the annexe's walls (its front with arches like the links), the ground floor towards the platform (arches in the rhythm of the windows above)."""

import math
from kit.build import Opening as O, rect
from kit.station import slab, dial, sbb, rim, hip

W, S, T, Z, G = 'red-stone', 'limestone', 'tile-brown', 'zinc', 334.0
IGNORE = [
    ([(-3, 7), (2, 7), (2, 10), (-3, 10)], 351.6, 357, 'aerials on the roof'),
    ([(-50, -20), (-30.2, -20), (-30.2, 20), (-50, 20)], 340.3, 344, 'the roof over the square next to it'),
    ([(49, 11), (52, 11), (52, 15.5), (49, 15.5)], 340.4, 345, 'something thin on the platform roof'),
]
MX, F, K = 10.85, -8.35, 9.35  # the house
PX0, PX1, PF, PK, LF, TF = 23.0, 31.7, -5.55, 9.1, -0.6, -4.6  # pavilion, front of the link, front of the terrace


def build(b):
    house(b)
    for s in (-1, 1):
        side(b, s)
    annexe(b)
    platform_roof(b)


def turn(s, a, c):
    """The same wall on the other side of the house."""
    return (a, c) if s > 0 else ((-c[0], c[1]), (-a[0], a[1]))


def small(b, u, z=347.0):
    return O(u, z, 0.85, 1.05, depth=0.22, frame=(0.24, 0.07) if b.lod == 0 else None, frame_mat=S)


def noble(b, u, z=342.95, h=2.35, w=1.1, head=True):
    n = b.lod == 0
    return O(
        u,
        z,
        w,
        h,
        depth=0.25,
        frame=(0.24, 0.08) if n else None,
        frame_mat=S,
        sill=(0.16, 0.2, 0.25) if n else None,
        head=(0.18, 0.3, 0.3) if n and head else None,
    )


def arch(b, u, w, top, z0=335.0, foot=False):
    return O(u, z0, w, top - z0, 'arch', depth=0.4, frame=(0.42, 0.1) if b.lod == 0 else None, frame_mat=S, foot=foot)


def keys(b, a, c, us, top):
    """The keystones of the arches."""
    if b.lod:
        return
    P, _ = b.on_wall(a, c)
    for u in us:
        b.hull(
            [
                P(u + x, z, o)
                for x, z in ((-0.2, top - 0.05), (0.2, top - 0.05), (-0.36, top + 0.85), (0.36, top + 0.85))
                for o in (-0.05, 0.26)
            ],
            S,
        )


def girdle(b, path, closed=False):
    """The cornice between the ground floor and the first."""
    rim(
        b,
        path,
        b.pick(
            ((0, 341.2), (0.1, 341.25), (0.1, 341.5), (0.32, 341.62), (0.36, 341.85), (0.02, 341.95)),
            ((0, 341.3), (0.34, 341.62), (0.02, 341.95)),
            ((0, 341.4), (0.3, 341.75), (0.0, 341.9)),
        ),
        S,
        closed,
    )
    if b.lod < 2:
        rim(b, path, ((0, 342.6), (0.1, 342.63), (0.1, 342.8), (0, 342.83)), S, closed)


def house(b):
    r = rect(-MX, F, MX, K)
    fr = [MX + x for x in (-7.7, -2.7, 0, 2.7, 7.7)]
    with b.part('house'):
        a, c = r[0], r[1]
        three = fr[1:4]
        b.wall(
            a,
            c,
            G,
            349.0,
            W,
            [arch(b, u, 1.75, 339.55, 334.85, True) for u in three]
            + [
                O(u, 334.95, 1.2, 3.1, depth=0.3, glass='dark', frame=(0.28, 0.08) if b.lod == 0 else None, frame_mat=S)
                for u in (fr[0], fr[4])
            ]
            + [noble(b, u) for u in fr]
            + [small(b, u) for u in fr],
        )
        keys(b, a, c, three, 339.55)
        if b.lod < 2:
            for u in (MX - 4.05, MX - 1.35, MX + 1.35, MX + 4.05):
                b.block(a, c, u - 0.4, u + 0.4, G, 338.3, 0.2, S)
            for x0, x1 in ((0, fr[1] - 1.8), (fr[3] + 1.8, 2 * MX)):
                b.block(a, c, x0, x1, 337.75, 338.0, 0.08, S)
        if b.lod == 0:  # the round heads of the three middle windows
            P, _ = b.on_wall(a, c)
            for u in three:
                b.hull(
                    [
                        P(u + x, z, o)
                        for x, z in ((-0.95, 345.78), (0.95, 345.78), (-0.6, 346.05), (0.6, 346.05), (0, 346.15))
                        for o in (-0.05, 0.3)
                    ],
                    S,
                )
        a, c = r[2], r[3]
        b.wall(
            a,
            c,
            G,
            349.0,
            W,
            [q for u in fr for q in (arch(b, u, 1.7, 338.9, 335.3), noble(b, u, 342.6, 2.1), small(b, u))],
        )
        for a, c, k in ((r[1], r[2], 1), (r[3], r[0], -1)):
            l = K - F
            at = lambda y: (y - F) if k > 0 else (K - y)
            b.wall(
                a,
                c,
                G,
                349.0,
                W,
                [
                    noble(b, at(-6.3)),
                    small(b, at(-6.3)),
                    small(b, at(-2.9)),
                    O(
                        at(-2.3),
                        341.9,
                        0.8,
                        2.0,
                        'arch',
                        depth=0.25,
                        frame=(0.2, 0.06) if b.lod == 0 else None,
                        frame_mat=S,
                    ),
                ],
            )
        girdle(b, r, True)
        rim(
            b,
            r,
            b.pick(
                (
                    (0, 348.4),
                    (0.1, 348.45),
                    (0.1, 348.75),
                    (0.2, 348.85),
                    (0.2, 349.45),
                    (0.72, 349.52),
                    (0.85, 349.62),
                    (0.85, 350.2),
                ),
                ((0, 348.6), (0.2, 348.85), (0.2, 349.45), (0.85, 349.6), (0.85, 350.2)),
                ((0, 349.0), (0.85, 349.6), (0.85, 350.2)),
            ),
            S,
            True,
        )
        if b.lod == 0:  # its brackets
            for a, c in zip(r, r[1:] + r[:1]):
                l = math.dist(a, c)
                n = round(l / 0.72)
                for i in range(n):
                    u = l * (i + 0.5) / n
                    b.block(a, c, u - 0.14, u + 0.14, 349.05, 349.55, 0.66, S)
    with b.part('house-roof'):
        hip(b, [(-MX - 0.85, F - 0.85, MX + 0.85, K + 0.85, 350.2), (-1.8, 0.48, 2.2, 0.52, 353.2)], T)
        if b.lod < 2:
            f = lambda y: 350.2 + (y - F + 0.85) * 3.0 / (0.48 - F + 0.85) + 0.05
            b.face([(-1.6, -2.3, f(-2.3)), (1.5, -2.3, f(-2.3)), (1.5, 0.2, f(0.2)), (-1.6, 0.2, f(0.2))], 'glass-roof')
        if b.lod == 0:
            for x, y in ((-6.9, 3.0), (7.6, 2.9)):
                b.box(x - 0.35, y - 0.4, 350.8, x + 0.35, y + 0.4, 352.5, W)


def side(b, s):
    with b.part('pavilions'):
        mid = (PX0 + PX1) / 2
        w = lambda *q: turn(s, *q)
        a, c = w((PX0, PF), (PX1, PF))
        l = PX1 - PX0
        b.wall(a, c, G, 347.2, W, [arch(b, l / 2, 2.2, 339.5, 335.7), noble(b, l / 2, w=1.25)])
        keys(b, a, c, [l / 2], 339.5)
        if b.lod < 2:
            b.block(a, c, 0, l / 2 - 1.8, 337.6, 337.95, 0.08, S)
            b.block(a, c, l / 2 + 1.8, l, 337.6, 337.95, 0.08, S)
        a, c = (PX1, PF), (PX1, PK)
        a, c = (a, c) if s > 0 else ((-PX1, PK), (-PX1, PF))
        l = PK - PF
        us = [2.6, l / 2, l - 2.6]
        b.wall(
            a,
            c,
            G,
            347.2,
            W,
            [noble(b, u, w=1.1 if i != 1 else 1.7) for i, u in enumerate(us)]
            + ([arch(b, u, 1.6, 339.2, 335.0) for u in us] if s < 0 else []),
        )
        s < 0 and keys(b, a, c, us, 339.2)
        a, c = (PX0, LF), (PX0, PF)
        a, c = (a, c) if s > 0 else ((-PX0, PF), (-PX0, LF))
        b.wall(a, c, G, 347.2, W)
        a, c = w((PX1, PK), (MX, PK))
        a, c = (a, c) if s > 0 else ((-MX, PK), (-PX1, PK))
        l = PX1 - MX
        at = [2.2, 5.6, 9.6, 12.6, 15.6, 18.6]
        at = at if s > 0 else [l - u for u in at]
        b.wall(a, c, G, 347.2, W, [q for u in at for q in (arch(b, u, 1.6, 338.9, 335.3), noble(b, u, 342.6, 2.1))])
        p = [(MX, LF), (PX0, LF), (PX0, PF), (PX1, PF), (PX1, PK), (MX, PK)]
        path = p if s > 0 else [(-x, y) for x, y in p][::-1]
        rim(
            b,
            path,
            b.pick(
                (
                    (0, 346.4),
                    (0.08, 346.45),
                    (0.08, 346.7),
                    (0.2, 346.8),
                    (0.2, 347.0),
                    (0.55, 347.12),
                    (0.68, 347.25),
                    (0.68, 347.65),
                ),
                ((0, 346.6), (0.2, 346.8), (0.68, 347.25), (0.68, 347.65)),
                ((0, 346.9), (0.68, 347.3), (0.68, 347.65)),
            ),
            S,
        )
        q = [(PX0, LF), (PX0, PF), (PX1, PF), (PX1, PK), (MX, PK)]
        girdle(b, q if s > 0 else [(-x, y) for x, y in q][::-1])
    with b.part('links'):
        a, c = w((MX, LF), (PX0, LF))
        l = PX0 - MX
        b.wall(a, c, 341.0, 347.2, W, [noble(b, l * (i + 0.5) / 3, 342.6, 2.1) for i in range(3)])
        a, c = w((MX, TF), (PX0, TF))
        us = [l * (i + 0.5) / 4 for i in range(4)]
        b.wall(a, c, G, 341.5, W, [arch(b, u, 1.9, 339.3, 334.95, True) for u in us])
        keys(b, a, c, us, 339.3)
        x0, x1 = sorted((s * MX, s * PX0))
        b.flat(rect(x0, TF, x1, LF), 341.75, 'gravel')
        b.box(x0 - 0.05, TF - 0.32, 341.35, x1 + 0.05, TF + 0.3, 342.5, S, bottom=True)
        if b.lod == 0:
            for u in [l * i / 4 for i in range(1, 4)]:
                b.block(a, c, u - 0.24, u + 0.24, G, 338.1, 0.14, S)
    with b.part('side-roofs'):
        e = 0.68
        p = [
            (MX - 0.06, LF - e),
            (PX0 - e, LF - e),
            (PX0 - e, PF - e),
            (PX1 + e, PF - e),
            (PX1 + e, PK + e),
            (MX - 0.06, PK + e),
        ]
        k = [11.9, 11.9, 11.9, 11.9, 11.9, 90]
        if s < 0:
            p = [(-x, y) for x, y in p][::-1]
            k = [k[(len(k) - 2 - i) % len(k)] for i in range(len(k))]
        b.roof(p, 347.65, k, T)
        if b.lod == 0:
            for x, y, h in ((-21.9, 8.4, 349.85),) if s < 0 else ((22.9, 6.2, 349.6),):
                b.box(x - 0.4, y - 0.7, 347.5, x + 0.4, y + 0.7, h, W)


def annexe(b):
    with b.part('annexe'):
        x0, x1, x2 = PX1, 44.7, 51.2
        a, c = (x0, -4.5), (x1, -4.5)
        n = 4
        l = x1 - x0
        us = [l * (i + 0.5) / n for i in range(n)]
        b.wall(a, c, G, 342.55, W, [arch(b, u, 1.8, 339.2, 335.0) for u in us])
        b.wall((x1, -4.5), (x1, 9.15), G, 342.55, W)
        b.wall((x1, 9.15), (x0, 9.15), G, 342.55, W, [arch(b, u, 1.6, 338.9, 335.3) for u in us])
        b.flat(rect(x0, -4.35, x1 - 0.15, 9.0), 341.35, 'gravel')
        for q in ((x0, -4.5, x1, -4.2), (x0, 8.85, x1, 9.15), (x1 - 0.3, -4.2, x1, 8.85)):
            b.box(q[0] - 0.04, q[1] - 0.05, 342.3, q[2] + 0.05, q[3] + 0.05, 342.58, S, bottom=True)
            b.box(q[0] + 0.1, q[1] + 0.1, 341.3, q[2] - 0.1, q[3] - 0.1, 342.4, S)
        if b.lod < 2:
            for x in (35.9, 40.3):
                b.box(x, -4.2, 341.3, x + 0.3, 8.85, 342.5, S)
            b.block(a, c, 0, l, 341.3, 341.6, 0.12, S)
        r = rect(x1 - 0.05, -1.7, x2, 9.1)
        b.prism(r, G, 342.27, W, top='gravel')
        b.box(46.0, 2.0, 342.2, 49.6, 6.3, 343.6, Z)


def platform_roof(b):
    with b.part('platform-roof'):
        sec = [(PK + 0.35, 339.55), (14.6, 339.72), (14.6, 340.02), (PK + 0.35, 339.98)]
        b.rings([[(x, y, z) for y, z in sec] for x in (-33.1, 54.1)], Z, 0, cap0=Z, cap1=Z)
        for i in range(0, 13, b.pick(1, 2, 4)):
            x = -30.5 + 6.85 * i
            b.beam((x, 13.2, G), (x, 13.2, 339.7), 0.24, 0.24, 'steel', up=(0, 1, 0), caps=False)
