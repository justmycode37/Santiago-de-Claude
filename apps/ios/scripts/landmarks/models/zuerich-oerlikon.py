"""Bahnhof Zürich Oerlikon, the station house at the Hofwiesenstrasse: a high middle under a mansard roof with a bell-shaped gable to the street and to the tracks,
the portal with its curved hood, and two long low wings with arched windows and a small round-headed gable at each end.

Measured: swissSURFACE3D (roofs, eaves, gables, dormers, chimneys, vents), swissBUILDINGS3D 3.0 (outline), SWISSIMAGE.
After photos on Wikimedia Commons ("Bahnhof Oerlikon - 2014-08-24", "Oerlikon Bahnhof 1/2 140824", "Oerlikon Zurich (Ank Kumar) 37-42", "SBB Historic - F 116 00001 560" and "F 122 01240 005-008"; CC BY / CC BY-SA): openings, portal, clock, end gables.
Own frame: x along the house towards the north-east, front to the street at -y, tracks at +y. Heights: street 442.0, platform 442.2, eaves of the wings 446.8 and of the middle 450.0.
Not known: the order of doors and windows under the platform roof. Left out: aerials, the platform roofs."""

import math
from kit.build import Opening as O, offset
from kit.station import slab, dial, rim, hip

W, S, T, Z, G = 'limestone', 'molasse', 'slate', 'zinc', 441.6
X, F, K, P, CF, CK = (
    8.7,
    -7.7,
    3.9,
    3.7,
    -8.12,
    4.2,
)  # the middle: half its width, front and back; the bay under the gable: half its width, its front and back
E, WF, WK = 26.55, -6.72, 3.15  # the wings: their ends, front and back
IGNORE = [
    ([(-90, -90), (90, -90), (90, -9.2), (-90, -9.2)], 390, 530, 'the street and what lies beyond'),
    ([(-90, 6.0), (90, 6.0), (90, 90), (-90, 90)], 390, 530, 'the platforms and their roofs'),
    ([(-90, -90), (90, -90), (90, -6.9), (-90, -6.9)], 390, 445.0, 'people and tables in front'),
    ([(-90, -90), (-26.9, -90), (-26.9, 90), (-90, 90)], 390, 530, 'the shop hall in the south-west'),
    ([(27.0, -90), (90, -90), (90, 3.0), (27.0, 3.0)], 390, 530, 'the shop hall in the north-east'),
    ([(29.2, 0), (90, 0), (90, 90), (29.2, 90)], 390, 530, 'the shop hall in the north-east'),
]
BELL = [(0, 455.2), (2.68, 453.45), (2.95, 452.7), (3.2, 451.95), (3.55, 451.35), (4.22, 450.8)]


def build(b):
    middle(b)
    roofs(b)
    wings(b)
    canopy(b)


def fr(b, w=0.18, d=0.06):
    return (w, d) if b.lod == 0 else None


def bars(b, n, m):
    return (n, m) if b.lod == 0 else None


def ext(b, along, poly, t0, t1, mat):
    """A section (p, z) drawn out along x or y."""
    A = sum(p * w - q * z for (p, z), (q, w) in zip(poly, poly[1:] + poly[:1]))
    poly = poly if (A > 0) == (along == 'x') else poly[::-1]
    b.rings([[(t, p, z) if along == 'x' else (p, t, z) for p, z in poly] for t in (t0, t1)], mat, 0, cap0=mat, cap1=mat)


def skirt(b, path, levels, mat):
    """Eaves along an open path (outside on its right), closed at both ends; levels (out, z) from below."""
    L = [offset(path, d, closed=False) for d, _ in levels][::-1]
    Z_ = [z for _, z in levels][::-1]
    b.rings([[(*L[j][i], Z_[j]) for j in range(len(levels))] for i in range(len(path))], mat, 0, cap0=mat, cap1=mat)


def arched(b, u, w=1.5, z=443.1, top=445.5, foot=False):
    return O(
        u, z, w, top - z, 'arch', depth=0.32, bars=bars(b, 2, (0.62,)), frame=fr(b, 0.24, 0.08), frame_mat=S, foot=foot
    )


def sash(b, u, w, z=447.35, h=1.75, n=2):
    return O(
        u,
        z,
        w,
        h,
        depth=0.25,
        bars=bars(b, n, (0.68,)),
        bar_mat=S,
        frame=fr(b),
        frame_mat=S,
        sill=(0.25, 0.14, 0.14) if b.lod == 0 else None,
    )


def shutters(b, a, c, u, w, z, h):
    if b.lod == 0:
        [
            b.block(a, c, u + s * (w / 2 + 0.52) - 0.3, u + s * (w / 2 + 0.52) + 0.3, z, z + h, 0.1, 'wood')
            for s in (-1, 1)
        ]


# -- the middle


def middle(b):
    with b.part('middle'):
        for y0, s in ((F, 1), (K, -1)):  # beside the bays
            for x0, x1 in ((-X, -P), (P, X)):
                a, c = ((x0, y0), (x1, y0)) if s > 0 else ((x1, y0), (x0, y0))
                l = x1 - x0
                u = 5.8 - P if (x0 > 0) == (s > 0) else l - (5.8 - P)
                b.wall(a, c, G, 450.4, W, [arched(b, u, foot=s < 0, z=443.1 if s > 0 else 442.2), sash(b, u, 1.6)])
                shutters(b, a, c, u, 1.6, 447.35, 1.75)
        for s in (1, -1):
            a, c = ((X, F), (X, K)) if s > 0 else ((-X, K), (-X, F))
            l = K - F
            b.wall(a, c, G, 450.4, W, [sash(b, u, 0.95) for u in (2.2, l / 2, l - 2.2)])
        for y0, s in ((CF, 1), (CK, -1)):
            a, c = ((-P, y0), (P, y0)) if s > 0 else ((P, y0), (-P, y0))
            q = (
                [(P + x, z - 0.12) for x, z in BELL[:0:-1] if x < P]
                + [(P, 455.05)]
                + [(P - x, z - 0.12) for x, z in BELL[1:] if x < P]
            )
            door = (
                [
                    O(
                        P,
                        442.15,
                        4.3,
                        3.85,
                        'arch',
                        depth=0.7,
                        glass='wood-dark',
                        frame=fr(b, 0.35, 0.16),
                        frame_mat=S,
                        foot=True,
                    )
                ]
                if s > 0
                else [arched(b, P + e * 1.9, 1.6, 442.2, 445.4, True) for e in (-1, 1)]
            )
            b.wall(
                a,
                c,
                G,
                451.1,
                W,
                door + [sash(b, P, 2.7, n=3), sash(b, P, 1.7, 450.4, 1.55)],
                gable=q if b.lod < 2 else [(P + 2.6, 453.3), (P, 455.0), (P - 2.6, 453.3)],
            )
            for e in (-1, 1):
                p, r = (e * P, y0), (e * P, F + 0.1 if s > 0 else K - 0.1)
                p, r = (p, r) if (e > 0) == (s > 0) else (r, p)
                b.wall(p, r, G, 451.1, W)
            shutters(b, a, c, P, 2.7, 447.35, 1.75)
            shutters(b, a, c, P, 1.7, 450.4, 1.55)
            dial(b, a, c, P, 453.4, 0.56, 0.12, 0.05) if s > 0 else None
    if b.lod == 2:
        return
    with b.part('middle-trim'):
        path = [(-X, F), (-P, F), (-P, CF), (P, CF), (P, F), (X, F), (X, K), (-X, K)]
        rim(b, path, [(-0.05, 446.32), (0.12, 446.38), (0.12, 446.56), (-0.05, 446.62)], S, True)
        if b.lod == 0:
            a, c = (-P, CF), (P, CF)
            for u in (0.3, 2 * P - 0.3):
                b.block(a, c, u - 0.3, u + 0.3, 446.6, 450.9, 0.08, S)
            for x0, x1 in ((-X, -X + 0.6), (X - 0.6, X)):
                b.block((x0, F), (x1, F), 0, 0.6, G, 446.35, 0.08, S)
                b.block((x0, F), (x1, F), 0, 0.6, 446.6, 449.8, 0.08, S)
            for s in (-1, 1):
                b.block(a, c, P + s * 2.85 - 0.38, P + s * 2.85 + 0.38, G, 445.75, 0.3, S)
                slab(
                    b,
                    a,
                    c,
                    [
                        (P + s * 1.02 - 0.17, 442.0),
                        (P + s * 1.02 + 0.17, 442.0),
                        (P + s * 1.02 + 0.17, 445.9),
                        (P + s * 1.02 - 0.17, 445.9),
                    ],
                    -0.72,
                    -0.3,
                    S,
                )
            b.block(a, c, 0.75, 2 * P - 0.75, 441.7, 442.16, 0.7, 'granite')
            dx = lambda v: (
                math.cos(math.pi * min(1, abs(v) / 2.3)) * 0.42
            )  # the hood: high in the middle, curling out flat at its ends
            V = [-3.35 + 6.7 * i / 20 for i in range(21)]
            top = [(P + v, 446.42 + dx(v)) for v in V]
            slab(b, a, c, [(u, z - 0.3) for u, z in top] + top[::-1], -0.05, 0.62, S)
            b.block(a, c, P - 1.3, P + 1.3, 449.62, 450.18, 0.12, 'dark')
            b.block(a, c, P - 1.3, P - 0.55, 449.62, 450.18, 0.15, 'red')


def roofs(b):
    with b.part('mansard'):
        q = (
            [
                (8.95, -7.92, 4.12, 450.3),
                (8.8, -7.68, 3.88, 451.0),
                (8.62, -7.47, 3.68, 452.7),
                (8.72, -7.56, 3.77, 452.76),
                (8.7, -7.54, 3.75, 452.86),
            ]
            if b.lod < 2
            else [(9.0, -7.95, 4.15, 450.2), (8.66, -7.5, 3.7, 452.8)]
        )
        hip(b, [(-x, y0, x, y1, z) for x, y0, y1, z in q] + [(-3.4, -1.82, 3.5, -1.74, 456.18)], T)
        for s in (-1, 1):
            p = (
                [(P + 0.02, F), (X, F), (X, K), (P + 0.02, K)]
                if s > 0
                else [(-P - 0.02, K), (-X, K), (-X, F), (-P - 0.02, F)]
            )
            skirt(
                b,
                p,
                b.pick(
                    [(-0.1, 449.62), (0.75, 449.78), (1.0, 449.86), (1.0, 450.02), (0.42, 450.32), (-0.1, 450.75)],
                    [(-0.1, 449.62), (1.0, 449.84), (1.0, 450.02), (-0.1, 450.6)],
                    [(-0.1, 449.62), (1.0, 449.9), (-0.1, 450.6)],
                ),
                T,
            )
    with b.part('bells'):
        for y0, y1, d in ((CF - 0.58, -1.9, 0.0), (0.4, CK + 0.56, -0.18)):
            h = [(x, z + d) for x, z in (BELL if b.lod < 2 else [BELL[0], BELL[1], BELL[3], BELL[5]])]
            out = [(-x, z) for x, z in h[:0:-1]] + h
            inn = [(x * 0.94, z - 0.26) for x, z in out[1:-1]]
            ext(b, 'y', out + [(4.16, 450.62 + d)] + inn[::-1] + [(-4.16, 450.62 + d)], y0, y1, T)
    if b.lod == 2:
        return
    with b.part('dormers'):
        k = dict(pitch=36, over=0.2, bars=bars(b, 2, (0.7,)) or (1, 1), win=(1.1, 1.4), frame=fr(b, 0.1, 0.03))
        for s in (-1, 1):
            b.dormer(s * 5.9, -7.95, 180, 450.62, 1.5, 1.95, 1.4, S, T, 'gable', **k)
            b.dormer(s * 5.9, 4.15, 0, 450.62, 1.5, 1.95, 1.4, S, T, 'gable', **k)
            b.dormer(s * 9.0, -1.75, 90 if s > 0 else 270, 450.62, 1.5, 1.95, 1.4, S, T, 'gable', **k)
    with b.part('chimneys'):
        for x0, y0, x1, y1, z, f in (
            (-7.15, -3.7, -6.0, -3.05, 457.05, 453.6),
            (-3.95, -0.75, -3.25, 0.05, 457.35, 455.0),
        ):
            b.box(x0 + 0.05, y0 + 0.05, f, x1 - 0.05, y1 - 0.05, z - 0.55, W, top=False)
            b.box(x0, y0, z - 0.55, x1, y1, z, S, bottom=True)


# -- the wings


def wings(b):
    for s in (-1, 1):
        n = 'north-east' if s > 0 else 'south-west'
        x0, x1 = (X - 0.1, E) if s > 0 else (-E, 0.1 - X)
        us = [s * (10.3 + 2.8 * i) for i in range(6)]
        y = -1.78
        with b.part(n + '-wing'):
            b.wall((x0, WF), (x1, WF), G, 446.6, W, [arched(b, x - x0) for x in us])
            b.wall(
                (x1, WK),
                (x0, WK),
                G,
                446.7,
                W,
                [arched(b, x1 - x, z=442.2 if i % 2 else 443.1, foot=bool(i % 2)) for i, x in enumerate(us)],
            )
            a, c = ((E, WF), (E, WK)) if s > 0 else ((-E, WK), (-E, WF))
            l = WK - WF
            b.wall(a, c, G, 446.6, W, [arched(b, l / 2 + e * 3.1) for e in (-1, 0, 1)])
        with b.part(n + '-roof'):
            e = [(x0, WF), (E, WF), (E, WK), (x0, WK)] if s > 0 else [(x1, WK), (-E, WK), (-E, WF), (x1, WF)]
            skirt(
                b,
                e,
                b.pick(
                    [(-0.12, 446.38), (0.08, 446.42), (0.22, 446.55), (0.28, 446.72), (0.28, 446.9), (-0.12, 446.98)],
                    [(-0.12, 446.4), (0.28, 446.6), (0.28, 446.9), (-0.12, 446.98)],
                    [(-0.12, 446.4), (0.28, 446.75), (-0.12, 446.98)],
                ),
                S,
            )
            i, j = (x0, E - 0.02) if s > 0 else (0.02 - E, x1)
            r0, r1 = (x0, 21.75) if s > 0 else (-21.75, x1)
            b.rings(
                [
                    [(i, WF + 0.02, 446.8), (j, WF + 0.02, 446.8), (j, WK - 0.02, 446.8), (i, WK - 0.02, 446.8)],
                    [(r0, y - 0.03, 448.66), (r1, y - 0.03, 448.66), (r1, y + 0.03, 448.66), (r0, y + 0.03, 448.66)],
                ],
                T,
                cap1=T,
            )
            if b.lod < 2:
                v = l / 2 + (0.0 if s > 0 else 0.0)
                arc = [
                    (v + 1.05 * math.cos(math.pi * i / 10), 447.4 + 1.02 * math.sin(math.pi * i / 10))
                    for i in range(11)
                ]
                slab(
                    b,
                    a,
                    c,
                    [(v - 1.75, 446.8), (v + 1.75, 446.8), (v + 1.6, 447.15), (v + 1.2, 447.4)]
                    + arc
                    + [(v - 1.2, 447.4), (v - 1.6, 447.15)],
                    -0.35,
                    0.12,
                    S,
                )
                for g, h in ((16.0, 0.55),):
                    b.box(s * g - 0.6, y - 0.45, 448.2, s * g + 0.6, y + 0.45, 449.0, Z, top=False)
                    b.rings(
                        [
                            [(s * g + p * w, y + r * w * 0.75, z) for p, r in ((-1, -1), (1, -1), (1, 1), (-1, 1))]
                            for w, z in ((0.72, 448.95), (0.72, 449.05), (0.08, 449.3))
                        ],
                        Z,
                        cap1=Z,
                    )
                if b.lod == 0:
                    b.block(a, c, 0, l, 442.75, 442.92, 0.1, S)
                    for h, k, t in (((x0, WF), (x1, WF), x1 - x0), (a, c, l)):
                        b.block(h, k, 0, t, G, 442.55, 0.08, 'granite')
                    for x in us:
                        b.block((x0, WF), (x1, WF), x - x0 - 0.17, x - x0 + 0.17, 445.72, 446.25, 0.2, S)


def canopy(b):
    """The lean-to roof behind the house, up to the platform's own."""
    with b.part('lean-to'):
        ext(
            b,
            'x',
            [
                (3.05, 447.17),
                (3.05, 446.95),
                (5.36, 446.5),
                (5.36, 446.02),
                (6.22, 445.86),
                (6.22, 446.04),
                (5.42, 446.2),
                (5.42, 446.74),
            ],
            -25.4,
            29.4,
            T,
        )
