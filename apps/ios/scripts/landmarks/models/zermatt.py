"""Bahnhof Zermatt: the chalet between the covered tracks and the Bahnhofstrasse. A long wooden house on a white ground floor, two cross gables through it,
bent balconies on every storey under a wide, flat gabled roof.

Measured: swissSURFACE3D (planes of the roof, edges of eaves and gables, chimneys, handrails of the balconies), swissBUILDINGS3D 3.0 (walls), SWISSIMAGE.
After photos on Wikimedia Commons (Philipp Gross, Bybbisch94, Wayne77 and others, CC BY and CC BY-SA): storeys, openings, purlins, which balconies turn the corner.
Own frame: x along the ridge towards the north, front to the Bahnhofstrasse at -y, the tracks at +y. Heights: street 1604.8, terrace 1605.6, floors 1608.65, 1611.8, 1614.5, ridge 1619.9.
The survey has the eaves some 0.3 m nearer to the tracks than the scan; the model stands 0.1 m towards the survey.
Not known: the northern gable (windows in the rhythm of the southern one), the side over the roof of the tracks. The flat roof over the tracks with the sign of the railway is not in here."""

import math
from kit.build import Opening as O

W, D, B, R = 'plaster', 'wood', 'white-metal', 'slate'
G, F1, F2, F3 = 1604.2, 1608.65, 1611.8, 1614.5  # below the ground, the floors
L, YE, YW = 19.7, -5.7, 5.95  # the long house: ±L, wall to the street, wall to the tracks
S0, S1, SE, SW = -15.15, -5.7, -8.9, 7.7  # southern cross house
N0, N1, NE, NW = 5.8, 14.9, -9.2, 7.5  # northern cross house
RY, RZ, K, TH = -0.147, 1619.9, 0.45, 0.34  # main ridge, slope, thickness of the roof
CS, CN, CZ, CK = -10.0, 10.78, 1619.55, 0.45  # ridges of the cross houses
IGNORE = [
    (
        [(-60, -60), (60, -60), (60, -7.8), (4.5, -7.8), (4.5, -10.9), (-60, -10.9)],
        1600,
        1625,
        'the street, its cars and the houses across it',
    ),
    ([(-4.6, -11), (4.6, -11), (4.6, -7.6), (-4.6, -7.6)], 1600, 1608.3, 'stalls in front of the shops'),
    ([(-60, 6.7), (60, 6.7), (60, 60), (-60, 60)], 1600, 1613.4, 'the roof over the tracks'),
    ([(-60, -60), (-21.3, -60), (-21.3, 60), (-60, 60)], 1600, 1625, 'sunshades on the terrace'),
    ([(-21.4, 6.4), (-18, 6.4), (-18, 9), (-21.4, 9)], 1600, 1613.6, 'the sign on the roof over the tracks'),
    ([(21.3, -60), (60, -60), (60, 60), (21.3, 60)], 1600, 1625, 'the houses in the north'),
]


def build(b):
    walls(b)
    balconies(b)
    roofs(b)
    things(b)


def top(y):
    return RZ - K * abs(y - RY) - 0.17


def ctop(x, m):
    return CZ - CK * abs(x - m) - 0.17


def bars(b, n, m):
    return (n, m) if b.lod == 0 else None


def door(b, u, z, w=2.2, h=2.05, n=3):
    return O(u, z + 0.05, w, h, depth=0.16, bars=bars(b, n, 1))


def win(b, u, z, w=1.5, h=1.25, n=2):
    return O(
        u, z, w, h, depth=0.16, bars=bars(b, n, 1), frame=(0.12, 0.05) if b.lod == 0 else None, frame_mat='wood-dark'
    )


def shop(b, u, w, z=1604.9, h=2.7, n=3):
    return O(u, z, w, h, depth=0.3, bars=bars(b, n, 1), foot=True)


def wall(b, a, c, low, high, gable=None, z1=None):
    """White ground floor, wood above it."""
    b.wall(a, c, G, 1608.4, W, low)
    b.wall(a, c, 1608.4, z1, D, high, **({'gable': gable} if gable else {}))


def walls(b):
    with b.part('long-house'):
        a, c = (-L, YW), (-L, YE)
        w = YW - YE
        hi = [door(b, u, f) for f in (F1, F2) for u in (2.1, 5.9, 9.6)] + [
            door(b, u, F3, w=1.9, h=1.75) for u in (2.6, 6.0, 9.2)
        ]
        wall(
            b,
            a,
            c,
            [shop(b, 2.0, 2.4, 1605.7, 2.1), shop(b, 5.4, 2.8, 1605.7, 2.1), shop(b, 9.3, 2.8, 1605.7, 2.1)],
            hi,
            [(w, top(YE)), (YW - RY, top(RY))],
            top(YW),
        )
        a, c = (L, YE), (L, YW)
        hi = [win(b, u, f + 0.85) for f in (F1, F2, F3 - 0.05) for u in (2.4, 5.6, 9.0)]
        wall(b, a, c, [shop(b, 2.6, 2.6), shop(b, 7.4, 2.6)], hi, [(w, top(YW)), (RY - YE, top(RY))], top(YE))
        t = top(YE)
        wall(
            b,
            (-L, YE),
            (S0, YE),
            [shop(b, 2.3, 2.9, 1605.4, 2.3)],
            [win(b, 3.0, F1 + 0.7, 0.9, 1.3, 1)] + [door(b, 2.4, f, 1.5, h, 2) for f, h in ((F2, 2.05), (F3, 1.95))],
            z1=t,
        )
        wall(
            b,
            (S1, YE),
            (N0, YE),
            [shop(b, 2.4, 3.2), shop(b, 5.75, 2.4), shop(b, 9.1, 3.2)],
            [door(b, u, f, h=h) for f, h in ((F1, 2.05), (F2, 2.05), (F3, 1.95)) for u in (2.2, 5.75, 9.3)],
            z1=t,
        )
        wall(b, (N1, YE), (L, YE), [shop(b, 2.4, 2.9)], [win(b, 2.4, f + 0.8) for f in (F1, F2, F3 - 0.1)], z1=t)
        t = top(YW)
        for x0, x1 in ((L, N1), (N0, S1), (S0, -L)):
            l = x0 - x1
            n = 3 if l > 8 else 1
            b.wall((x0, YW), (x1, YW), G, t, D, [win(b, l * (i + 0.5) / n, F3 + 0.55, 1.6, 1.3) for i in range(n)])
    for name, x0, x1, ye, yw, m in (('southern-gables', S0, S1, SE, SW, CS), ('northern-gables', N0, N1, NE, NW, CN)):
        with b.part(name):
            l = x1 - x0
            e0, e1, r = ctop(x0, m), ctop(x1, m), ctop(m, m)
            hi = [door(b, l / 2 + s * 2.1, f, 2.4, 2.05) for f in (F1, F2, F3) for s in (-1, 1)]
            wall(
                b,
                (x0, ye),
                (x1, ye),
                [shop(b, l / 2 - 2.25, 3.4), shop(b, l / 2 + 2.25, 3.4)],
                hi,
                [(l, e1), (m - x0, r)],
                e0,
            )
            b.wall(
                (x1, yw),
                (x0, yw),
                G,
                e1,
                D,
                [win(b, l / 2 + s * 2.1, F3 + 0.55, 1.8, 1.35, 3) for s in (-1, 1)],
                gable=[(l, e0), (x1 - m, r)],
            )
            for x, s in ((x0, -1), (x1, 1)):
                z = ctop(x, m)
                p, q = ((x, YE), (x, ye)) if s < 0 else ((x, ye), (x, YE))
                d = abs(YE - ye)
                b.wall(p, q, G, 1608.4, W)
                b.wall(
                    p,
                    q,
                    1608.4,
                    z,
                    D,
                    [win(b, d / 2, f + 0.85, 0.8, 1.25, 1) for f in (F1, F2, F3 - 0.1)] if b.lod < 2 else [],
                )
                p, q = ((x, yw), (x, YW)) if s < 0 else ((x, YW), (x, yw))
                b.wall(p, q, G, z, D)


# -- balconies: a white slab, a parapet of boards; bent outwards in the middle


def bow(p, q, rise, n):
    """Points from p to q, pushed out to the right of the way by `rise` in the middle."""
    l = math.dist(p, q)
    nx, ny = (q[1] - p[1]) / l, -(q[0] - p[0]) / l
    return [
        (
            p[0] + (q[0] - p[0]) * i / n + nx * rise * (1 - (2 * i / n - 1) ** 2),
            p[1] + (q[1] - p[1]) * i / n + ny * rise * (1 - (2 * i / n - 1) ** 2),
        )
        for i in range(n + 1)
    ]


def balcony(b, path, inner, floor):
    """`path`: the outer edge with the outside on its right; `inner`: back along the walls."""
    from kit.station import offset

    b.prism(offset(path, -0.06, closed=False)[:] + inner, floor - 0.24, floor, W, bottom=True)
    if b.lod == 2:
        return
    q = offset(path, -0.09, closed=False)
    b.prism(path + q[::-1], floor - 0.12, floor + 0.98, D, bottom=True)
    if b.lod == 0:
        o, i = offset(path, 0.05, closed=False), offset(path, -0.14, closed=False)
        b.prism(o + i[::-1], floor + 0.98, floor + 1.08, D, bottom=True)


def balconies(b):
    n = b.pick(8, 4, 2)
    with b.part('balconies'):
        x = -20.55
        balcony(b, [(-L + 0.1, 5.85), *bow((x, 5.85), (x, -4.9), 0.5, n), (-L + 0.1, -4.9)], [], F1)
        for f, y, x0 in ((F2, 6.2, -L + 0.1), (F3, 6.75, -19.0)):
            balcony(
                b,
                [(x0, 5.85), (x0, y), *bow((x, y), (x, -6.85), 0.5, n), (-16.0, -6.85), (-16.0, YE + 0.1)]
                if f == F3
                else [(x0, y), *bow((x, y), (x, -6.85), 0.5, n), (-16.0, -6.85), (-16.0, YE + 0.1)],
                [(-L + 0.1, YE + 0.1), (-L + 0.1, 5.85)] if f == F3 else [(-L + 0.1, YE + 0.1)],
                f,
            )
        for f in (F1, F2, F3):
            for x0, x1, y, w, r in ((-14.0, -6.0, -9.8, SE, 0.6), (6.8, 14.8, -9.95, NE, 0.6)):
                balcony(b, [(x0, w + 0.1), *bow((x0, y), (x1, y), r, n), (x1, w + 0.1)], [], f)
            y = -7.1 if f == F1 else -7.5
            balcony(b, [(S1 - 0.1, y), (N0 + 0.1, y)], [(N0 + 0.1, YE + 0.1), (S1 - 0.1, YE + 0.1)], f)


# -- roofs: slabs with a wide overhang


def slab(b, pt, prof, ends):
    """A gabled slab: `prof` (across, height) of its top from one eaves to the other, `ends` the two edges as functions of `across`, pt(along, across, z)."""
    low = [(v, z - TH) for v, z in prof]
    near, far = ends
    ring = lambda q, e: [pt(e(v), v, z) for v, z in q]
    A, C = ring(prof, near), ring(prof, far)
    P, Q = ring(low, near), ring(low, far)
    b.rings([C, A], R, 0, closed=False)
    b.rings([[A[0], P[0], P[1], P[2], A[2]], [C[0], Q[0], Q[1], Q[2], C[2]]], D, 0, closed=False)
    b.face([*A, *P[::-1]], D)
    b.face([*Q, *C[::-1]], D)


def roofs(b):
    with b.part('main-roof'):
        prof = [(y, RZ - K * abs(y - RY)) for y in (-7.05, RY, 6.55)]
        slab(b, lambda s, v, z: (s, v, z), prof, (lambda v: -20.85 + 0.1 * abs(v - RY), lambda v: 21.05))
    for name, m, w, y0, y1 in (
        ('southern-cross-roof', CS, 6.05, -10.15, 8.45),
        ('northern-cross-roof', CN, 6.05, -10.35, 8.25),
    ):
        with b.part(name):
            prof = [(m - s * w, CZ - (CK * w if s else 0)) for s in (-1, 0, 1)]
            slab(b, lambda s, v, z: (v, s, z), prof, (lambda v, y0=y0: y0, lambda v, y1=y1: y1))
    if b.lod:
        return
    with b.part('purlins'):
        for v in (YE + 0.1, -2.9, RY, 2.7, YW - 0.1):
            z = RZ - K * abs(v - RY) - TH - 0.06
            for x0, x1 in ((-20.35, -L + 0.1), (L - 0.1, 20.7)):
                b.box(x0, v - 0.13, z - 0.34, x1, v + 0.13, z + 0.12, D, bottom=True)
        for m, a, c, ye, yw, y0, y1 in ((CS, S0, S1, SE, SW, -9.85, 8.15), (CN, N0, N1, NE, NW, -10.05, 7.95)):
            for v in (a + 0.1, m, c - 0.1):
                z = CZ - CK * abs(v - m) - TH - 0.06
                for p, q in ((y0, ye + 0.1), (yw - 0.1, y1)):
                    b.box(v - 0.13, p, z - 0.34, v + 0.13, q, z + 0.12, D, bottom=True)


def things(b):
    if b.lod == 2:
        return
    with b.part('chimneys'):
        for x0, x1, y0, y1, z in (
            (-2.0, -0.2, 4.0, 4.95, 1619.45),
            (1.8, 3.0, 3.9, 5.0, 1619.4),
            (4.5, 6.6, 2.5, 5.0, 1619.1),
            (11.4, 12.0, 4.7, 6.1, 1619.35),
        ):
            b.box(x0 + 0.06, y0 + 0.06, 1616.9, x1 - 0.06, y1 - 0.06, z - 0.1, W, top=False)
            b.box(x0, y0, z - 0.1, x1, y1, z, 'zinc', bottom=True)
