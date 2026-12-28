"""Bahnhof Baden (1847, enlarged later): the oldest station house in Switzerland that still serves; a middle with a gable to both sides, three arches and the clock turret,
lower blocks beside it, long low wings and a gabled pavilion at each end, the roof of the first platform along the whole house.

Measured: swissSURFACE3D (roofs, eaves, turret, canopy, platform roof), swissBUILDINGS3D 3.0 (walls), SWISSIMAGE.
After photos on Wikimedia Commons ("Baden - Bahnhof 20100524 14-16-50 ShiftN", "20120921 - Bahnhof Baden (Schweiz) …", "Baden Aufnahmegebaude", "Baden SBB Train Station (Bahnhof), Aargau Canton", CC BY-SA): openings, shutters, hoods, brackets, turret, canopy.
Own frame: x along the house towards the north, front to the Bahnhofplatz at -y, tracks at +y. Heights: square 385.4, platform 385.55, eaves of the wings 389.9, of the side blocks 394.5, ridge 398.6.
Not known: the wings' openings towards the platform, the trusses of the platform roof (posts and one plain beam here)."""

import math
from kit.build import Opening as O
from kit.station import dial, rim, sbb, slab

P, S, T, Z, G = 'plaster', 'limestone', 'tile-brown', 'zinc', 384.6
MX, MY, SY = (-4.8, 5.5), (-6.3, 6.1), (-5.9, 5.45)  # middle block along x and y, side blocks along y
CX = 0.35
IGNORE = [
    ([(-90, 15.15), (90, 15.15), (90, 90), (-90, 90)], 370, 430, 'the tracks'),
    ([(-90, -90), (90, -90), (90, -7.5), (-90, -7.5)], 370, 388.7, 'the square'),
    ([(-90, -90), (90, -90), (90, -11.05), (-90, -11.05)], 370, 430, 'the square, its lifts and bus roof'),
    ([(-90, 5), (90, 5), (90, 15.5), (-90, 15.5)], 370, 389.15, 'the platform and the trusses of its roof'),
    ([(-90, -90), (-31.2, -90), (-31.2, 4), (-90, 4)], 370, 430, 'the yard in the south'),
    ([(31.8, -90), (90, -90), (90, 4), (31.8, 4)], 370, 430, 'the yard in the north'),
    ([(-90, 0), (-62.2, 0), (-62.2, 20), (-90, 20)], 370, 430, 'the platform roof next to it'),
    ([(56.2, 0), (90, 0), (90, 20), (56.2, 20)], 370, 430, 'the platform beyond the roof'),
    ([(-30.5, 6), (-27, 6), (-27, 9), (-30.5, 9)], 391, 430, 'overhead lines'),
    ([(28, 6), (31, 6), (31, 9), (28, 9)], 391, 430, 'overhead lines'),
]


def build(b):
    middle(b)
    sides(b)
    low(b)
    pavilions(b)
    turret(b)
    canopy(b)
    platform(b)


def fr(b, w=0.17, d=0.07):
    return (w, d) if b.lod == 0 else None


def saddle(b, x, hw, y0, y1, zr, ze, t=0.24, mat=T):
    """A saddle roof with its ridge along y, wooden verges and eaves t thick."""
    top = [(-hw, ze), (0, zr), (hw, ze)]
    low = [(hw, ze), (hw, ze - t), (0, zr - t), (-hw, ze - t), (-hw, ze)]
    b.rings([[(x + u, y, z) for u, z in top] for y in (y0, y1)], mat, closed=False)
    b.rings([[(x + u, y, z) for u, z in low] for y in (y0, y1)], S, closed=False)
    cap = [(-hw, ze - t), (0, zr - t), (hw, ze - t), (hw, ze), (0, zr), (-hw, ze)]
    b.face([(x + u, y0, z) for u, z in cap], S)
    b.face([(x + u, y1, z) for u, z in cap[::-1]], S)


def hood(b, a, c, u, w, z, foot=None):
    """A little cornice over an opening, and a sill."""
    if b.lod:
        return
    b.block(a, c, u - w / 2 - 0.42, u + w / 2 + 0.42, z + 0.42, z + 0.56, 0.24, S)
    b.block(a, c, u - w / 2 - 0.3, u + w / 2 + 0.3, z + 0.17, z + 0.42, 0.09, S)
    if foot:
        b.block(a, c, u - w / 2 - 0.3, u + w / 2 + 0.3, foot - 0.17, foot, 0.16, S)


def shutters(b, a, c, u, w, z0, z1, k=0.58):
    if b.lod == 0:
        [
            b.block(
                a,
                c,
                u + s * (w / 2 + 0.06) + (0 if s > 0 else -k),
                u + s * (w / 2 + 0.06) + (k if s > 0 else 0),
                z0,
                z1,
                0.09,
                'wood-dark',
            )
            for s in (-1, 1)
        ]


def one(b, u, w, z0, z1):
    return O(u, z0, w, z1 - z0, depth=0.22, bars=(2, 3) if b.lod == 0 else None, frame=fr(b), frame_mat=S)


def twin(b, u, w, z0, z1):
    return (
        [
            O(
                u + s * (w + 0.24) / 2,
                z0,
                w,
                z1 - z0,
                depth=0.22,
                bars=(2, 3) if b.lod == 0 else None,
                frame=fr(b, 0.12),
                frame_mat=S,
            )
            for s in (-1, 1)
        ]
        if b.lod < 2
        else []
    )


def middle(b):
    x0, x1 = MX
    l = x1 - x0
    m = l / 2
    with b.part('middle'):
        for a, c, back in (((x0, MY[0]), (x1, MY[0]), False), ((x1, MY[1]), (x0, MY[1]), True)):
            arch = [
                O(
                    m + s * (3.1 if back else 2.8),
                    385.45,
                    (2.05, 1.6)[back] if s or not back else 2.2,
                    3.55,
                    'arch',
                    depth=0.5,
                    foot=True,
                    bars=(4, 3) if b.lod == 0 else None,
                    frame=fr(b, 0.3 if back else 0.22),
                    frame_mat=S,
                )
                for s in (-1, 0, 1)
            ]
            up = [one(b, m + s * 2.85, 1.02, 390.65, 392.68) for s in (-1, 0, 1)]
            att = [o for s in (-1, 0, 1) for o in twin(b, m + s * 2.85, 0.46, 394.2, 395.4)]
            b.wall(
                a,
                c,
                G,
                396.65,
                P,
                (arch + up + att + [O(m, 396.38, 0.56, 0.56, 'round', depth=0.15, frame=fr(b, 0.1), frame_mat=S)])
                if b.lod < 2
                else [],
                gable=[(m, 398.3)],
            )
            if b.lod == 2:
                continue
            for s in (-1, 0, 1):
                u = m + s * 2.85
                hood(b, a, c, u, 1.02, 392.68)
                shutters(b, a, c, u, 1.02, 390.6, 392.7)
                hood(b, a, c, u, 1.16, 395.4, 394.2)
                shutters(b, a, c, u, 1.16, 394.17, 395.42, 0.42)
            if back:
                continue
            b.block(a, c, 0, l, 390.42, 390.62, 0.2, S)
            b.block(a, c, 0, l, 389.75, 389.95, 0.14, S)  # the band under the windows, with little consoles
            if b.lod == 0:
                for s in (-1, 0, 1):
                    for k in (-0.6, 0.6):
                        b.block(a, c, m + s * 2.85 + k - 0.09, m + s * 2.85 + k + 0.09, 390.0, 390.42, 0.15, S)
                for u in (0.72, m - 1.4, m + 1.4, l - 0.72):
                    h = 0.32 if 1 < u < l - 1 else 0.62
                    b.block(a, c, u - h, u + h, G, 387.75, 0.12, S)
                    b.block(a, c, u - h - 0.05, u + h + 0.05, 387.75, 387.95, 0.2, S)
                    b.block(a, c, u - h - 0.05, u + h + 0.05, G, 385.85, 0.18, S)
            for u in (0.4, l - 0.4):
                b.block(a, c, u - 0.4, u + 0.4, 389.95, 396.5, 0.07, S)
            slab(
                b,
                a,
                c,
                [
                    (0, 396.4),
                    (0.8, 395.9),
                    (m, 397.3),
                    (l - 0.8, 395.9),
                    (l, 396.4),
                    (l, 396.62),
                    (m, 398.25),
                    (0, 396.62),
                ],
                -0.02,
                0.07,
                S,
            )
            dial(b, a, c, m, 388.42, 0.34, 0.12, 0.5, (8, 17))
            sbb(b, a, c, m - 1.48, 393.45, 0.42, 0.16, 2.4, ('SBB',), foot=None)
        for p, q in (((x1, MY[0]), (x1, MY[1])), ((x0, MY[1]), (x0, MY[0]))):
            b.wall(p, q, G, 396.65, P)
    with b.part('middle-roof'):
        saddle(b, CX, 6.68, -7.32, 7.0, 398.62, 396.45)
        if b.lod == 0:
            for y, o in ((MY[0], -1), (MY[1], 1)):
                for i in range(8):
                    u = -4.55 + 1.3 * i
                    z = 398.4 - abs(u) * 0.325
                    b.hull(
                        [
                            (CX + u + d, y + o * k, z + h)
                            for d in (-0.07, 0.07)
                            for k, h in ((-0.02, -0.75), (-0.02, 0.05), (0.75, 0.05), (0.75, -0.12), (0.3, -0.22))
                        ],
                        S,
                    )
            for s in (-1, 1):
                w = MX[0] if s < 0 else MX[1]
                for i in range(9):
                    y = -5.8 + 1.45 * i
                    b.hull(
                        [
                            (w + s * k, y + d, 396.62 - (abs(w - CX) + k - 5.15) * 0.325 + h)
                            for d in (-0.07, 0.07)
                            for k, h in ((-0.02, -0.7), (-0.02, -0.05), (1.2, -0.05), (1.2, -0.17), (0.5, -0.25))
                        ],
                        S,
                    )


def sides(b):
    for name, x0, x1, s in (('south', -9.5, -4.75, -1), ('north', 5.45, 10.9, 1)):
        l = x1 - x0
        y0, y1 = SY
        m = l / 2 + (-0.05 if s < 0 else 0.02)
        top = 394.3
        with b.part(name + '-block'):
            for a, c, u in (((x0, y0), (x1, y0), m), ((x1, y1), (x0, y1), l - m)):
                b.wall(a, c, G, top, P, twin(b, u, 0.8, 386.4, 388.3) + twin(b, u, 0.8, 390.55, 392.45))
                if b.lod == 2:
                    continue
                for z0, z1 in ((386.4, 388.3), (390.55, 392.45)):
                    hood(b, a, c, u, 1.85, z1, z0)
                shutters(b, a, c, u, 1.85, 390.52, 392.48, 0.72)
            a, c = ((x1, y0), (x1, y1)) if s > 0 else ((x0, y1), (x0, y0))
            d = y1 - y0
            v = (lambda u: u) if s > 0 else (lambda u: d - u)
            b.wall(
                a,
                c,
                G,
                top,
                P,
                [one(b, v(2.4), 1.0, 391.6, 393.3), O(v(4.6), 392.2, 0.6, 0.8, depth=0.2, frame=fr(b), frame_mat=S)]
                if b.lod < 2
                else [],
            )
            if b.lod == 0:
                shutters(b, a, c, v(2.4), 1.0, 391.58, 393.32, 0.5)
            if b.lod < 2:
                p = [(x1, y0), (x1, y1)] if s > 0 else [(x0, y1), (x0, y0)]
                path = [(x0, y0), (x1, y0), (x1, y1), (x0, y1)] if s > 0 else [(x1, y1), (x0, y1), (x0, y0), (x1, y0)]
                rim(b, path, [(-0.05, 389.75), (0.12, 389.8), (0.12, 389.95), (-0.05, 390.02)], S)
                rim(
                    b,
                    path,
                    [(-0.05, 393.55), (0.1, 393.6), (0.1, 393.75), (0.35, 394.0), (0.35, 394.28), (-0.05, 394.3)],
                    S,
                )
        with b.part(name + '-roof'):
            e0, e1, f = (-10.85, -4.7, -4.78) if s < 0 else (5.4, 11.5, 5.48)
            y0, y1 = -6.5, 6.08
            q = [(e0, y0), (e1, y0), (e1, y1), (e0, y1)]
            ap = (e1 if s < 0 else e0, -0.21)
            b.prism(q, 394.25, 394.5, S, top=False, bottom=True)
            z = 394.5
            h = (*ap, 396.5)
            R = [(*k, z) for k in q]
            for i in ((0, 1), (2, 3), (3, 0) if s < 0 else (1, 2)):
                b.face([R[i[0]], R[i[1]], h], T)


def low(b):
    for name, x0, x1, s in (('south', -21.2, -9.4, -1), ('north', 10.8, 22.6, 1)):
        l = x1 - x0
        a, c, d, e = (x0, -4.7), (x1, -4.7), (x1, 4.65), (x0, 4.65)
        at = (lambda t: l - t) if s < 0 else (lambda t: t)
        with b.part(name + '-wing'):
            up = [o for t in (1.85, 8.45) for o in twin(b, at(t), 0.72, 386.4, 388.2)] + [
                O(
                    at(5.1),
                    385.45,
                    1.2,
                    2.75,
                    depth=0.25,
                    foot=True,
                    bars=(2, 1) if b.lod == 0 else None,
                    frame=fr(b),
                    frame_mat=S,
                )
            ]
            b.wall(a, c, G, 389.75, P, up if b.lod < 2 else [])
            b.wall(
                d,
                e,
                G,
                389.75,
                P,
                [
                    O(
                        1.9 + 2.9 * i,
                        385.6,
                        1.9,
                        2.7,
                        depth=0.25,
                        foot=True,
                        bars=(2, 1) if b.lod == 0 else None,
                        frame=fr(b),
                        frame_mat=S,
                    )
                    for i in range(4)
                ]
                if b.lod < 2
                else [],
            )
            if b.lod == 0:
                b.block(a, c, 0.05, l - 0.05, 388.95, 389.1, 0.07, S)
                for i in range(11):
                    u = 0.6 + (l - 1.2) * i / 10
                    b.block(a, c, u - 0.06, u + 0.06, 389.25, 389.62, 0.55, S)
        with b.part(name + '-wing-roof'):
            r = [(5.0, 389.9), (0.05, 391.84), (-5.5, 389.78)]
            f = [(-5.5, 389.78), (-5.5, 389.58), (-4.6, 389.62)]
            g = [(4.55, 389.66), (5.0, 389.7), (5.0, 389.9)]
            b.rings([[(x, y, z) for y, z in r] for x in (x0, x1)], T, closed=False)
            b.rings([[(x, y, z) for y, z in f] for x in (x0, x1)], S, closed=False)
            b.rings([[(x, y, z) for y, z in g] for x in (x0, x1)], S, closed=False)
            e = (-23.2, x0 + 0.02) if s < 0 else (x1 - 0.02, 23.85)
            b.rings(
                [[(x, y, z) for y, z in ((1.75, 391.16), (0.05, 391.84), (-1.9, 391.115))] for x in e], T, closed=False
            )  # its ridge runs into the pavilion's roof


def pavilions(b):
    for name, x0, x1, xr, hw, s in (('south', -29.3, -21.0, -25.6, 5.2, -1), ('north', 22.4, 30.0, 26.25, 5.22, 1)):
        l = x1 - x0
        y0, y1 = -5.4, 5.2
        m = xr - x0
        H = lambda u: 392.72 - abs(u - m) * 0.415
        with b.part(name + '-pavilion'):
            f = [one(b, m + k * 1.6, 1.0, 386.35, 388.7) for k in (-1, 1)] + [
                O(m, 390.95, 0.6, 0.6, 'round', depth=0.15, frame=fr(b, 0.1), frame_mat=S)
            ]
            a, c = (x0, y0), (x1, y0)
            z = min(H(0), H(l))
            b.wall(a, c, G, z, P, f if b.lod < 2 else [], gable=[(l, H(l)), (m, H(m)), (0, H(0))])
            d, e = (x1, y1), (x0, y1)
            m2 = l - m
            b.wall(
                d,
                e,
                G,
                z,
                P,
                [one(b, m2 + k * 1.9, 1.3, 385.6, 388.3) for k in (-1, 1)] if b.lod < 2 else [],
                gable=[(l, H(0)), (m2, H(m)), (0, H(l))],
            )
            w = [one(b, u, 1.0, 386.35, 388.7) for u in (2.3, 5.3, 8.3)] if b.lod < 2 else []
            b.wall((x1, y0), (x1, y1), G, H(l), P, w if s > 0 else [])
            b.wall((x0, y1), (x0, y0), G, H(0), P, w if s < 0 else [])
            if b.lod < 2:
                q, r = ((x1, y0), (x1, y1)) if s > 0 else ((x0, y1), (x0, y0))
                k = y1 - y0
                b.block(a, c, 0, l, 389.65, 389.85, 0.1, S)
                b.block(q, r, 0, k, 389.65, 389.85, 0.1, S)
                for h, i, n in ((a, c, l), (q, r, k)):
                    for u in (0.32, n - 0.32):
                        b.block(h, i, u - 0.32, u + 0.32, G, 389.65, 0.08, S)
                [hood(b, a, c, m + t * 1.6, 1.0, 388.7, 386.35) for t in (-1, 1)]
                [hood(b, q, r, u, 1.0, 388.7, 386.35) for u in (2.3, 5.3, 8.3)]
        with b.part(name + '-pavilion-roof'):
            saddle(b, xr, hw, -6.42, 6.0, 392.9, 392.9 - hw * 0.415, 0.2)
            if b.lod == 0:
                for i in range(6):
                    u = -3.5 + 1.4 * i
                    z = 392.72 - abs(u) * 0.415
                    b.hull(
                        [
                            (xr + u + d, y0 - k, z + h)
                            for d in (-0.06, 0.06)
                            for k, h in ((-0.02, -0.6), (-0.02, 0.03), (0.75, 0.03), (0.75, -0.1), (0.3, -0.18))
                        ],
                        S,
                    )
                for i in range(8):
                    y = y0 + 0.4 + 1.4 * i
                    X = x0 if s < 0 else x1
                    z = 392.7 - abs(X - xr) * 0.415
                    b.hull(
                        [
                            (X + s * k, y + d, z - k * 0.415 + h)
                            for d in (-0.06, 0.06)
                            for k, h in ((-0.02, -0.5), (-0.02, 0.0), (1.1, 0.0), (1.1, -0.1), (0.4, -0.16))
                        ],
                        S,
                    )
    with b.part('chimney'):
        if b.lod < 2:
            b.box(-26.95, -2.15, 391.8, -26.35, -1.55, 393.3, 'granite', top=False)
            b.box(-27.03, -2.23, 393.3, -26.27, -1.47, 393.5, 'granite', bottom=True)


def turret(b):
    X, Y = 0.32, -0.15
    with b.part('turret'):
        R = lambda h: [(X - h, Y - h), (X + h, Y - h), (X + h, Y + h), (X - h, Y + h)]
        b.box(X - 0.72, Y - 0.72, 398.2, X + 0.72, Y + 0.72, 399.1, 'wood-dark')
        if b.lod < 2:
            for i in (-1, 1):
                for j in (-1, 1):
                    b.box(
                        X + i * 0.56 - 0.1,
                        Y + j * 0.56 - 0.1,
                        399.05,
                        X + i * 0.56 + 0.1,
                        Y + j * 0.56 + 0.1,
                        400.35,
                        'wood-dark',
                        top=False,
                    )
        else:
            b.box(X - 0.5, Y - 0.5, 399.05, X + 0.5, Y + 0.5, 400.35, 'wood-dark', top=False)
        b.box(X - 0.7, Y - 0.7, 400.3, X + 0.7, Y + 0.7, 401.6, 'wood-dark', bottom=True)
        b.rings(
            [
                [(*q, z) for q in R(h)]
                for h, z in (
                    (0.68, 401.45),
                    (1.14, 401.62),
                    (1.16, 401.78),
                    (0.62, 402.05),
                    (0.3, 402.45),
                    (0.09, 403.1),
                )
            ],
            'zinc',
            cap1='zinc',
        )
        if b.lod < 2:
            b.lathe(
                X, Y, [(0.04, 403.05), (0.04, 403.3), (0.14, 403.42), (0.04, 403.55), (0.025, 404.5)], 'steel', 6, 60
            )
        if b.lod < 2:
            for a, c in (
                (R(0.7)[0], R(0.7)[1]),
                (R(0.7)[1], R(0.7)[2]),
                (R(0.7)[2], R(0.7)[3]),
                (R(0.7)[3], R(0.7)[0]),
            ):
                dial(b, a, c, 0.7, 400.95, 0.52, 0.07, 0.05, (2, 8))


def canopy(b):
    x0, x1, y0, y1 = -5.1, 5.75, -10.9, MY[0] - 0.02
    with b.part('canopy'):
        b.hull(
            [
                (x, y, z)
                for x in (x0, x1)
                for y, z in ((y0, 388.86), (y0, 389.0), (y1 - 0.15, 389.5), (y1 - 0.15, 389.36))
            ],
            Z,
        )
        if b.lod == 2:
            return
        b.box(x0 - 0.02, y0 - 0.06, 388.72, x1 + 0.02, y0 + 0.08, 388.96, 'steel', bottom=True)
        for x in (CX - 4.45, CX - 1.4, CX + 1.4, CX + 4.45):  # curved brackets
            P0 = [
                (y1, 387.95),
                (y1 - 0.5, 388.35),
                (y1 - 1.4, 388.62),
                (y1 - 2.8, 388.7),
                (y0 + 0.1, 388.72),
                (y0 + 0.1, 388.88),
                (y1, 389.37),
            ]
            b.rings([[(x + d, y, z) for y, z in P0] for d in (0.05, -0.05)], 'steel', cap0='steel', cap1='steel')


def platform(b):
    zf = lambda y: 390.62 - abs(9.7 - y) * (0.208 if y < 9.7 else 0.213)
    for name, x0, x1, y0 in (('a', -61.95, -29.4, 4.1), ('b', -29.4, 30.05, 5.2), ('c', 30.05, 56.05, 4.1)):
        with b.part('platform-roof'):
            r = [(15.0, zf(15.0)), (9.7, 390.62), (y0, zf(y0))]
            u = [(y0, zf(y0)), (y0, zf(y0) - 0.18), (9.7, 390.42), (15.0, zf(15.0) - 0.18), (15.0, zf(15.0))]
            b.rings([[(x, y, z) for y, z in r] for x in (x0, x1)], Z, closed=False)
            b.rings([[(x, y, z) for y, z in u] for x in (x0, x1)], 'steel', closed=False)
            cap = [(x0, y, z) for y, z in r + u[1:4]]
            if name != 'b':
                b.face(cap, 'steel')
                b.face([(x1, y, z) for _, y, z in cap[::-1]], 'steel')
    with b.part('platform-posts'):
        if b.lod == 2:
            return
        for i in range(13):
            x = -58.0 + 9.2 * i
            for y in (13.0,) + ((6.0,) if not -31 < x < 31.5 else ()):
                b.lathe(x, y, [(0.2, G), (0.2, 385.9), (0.11, 386.1), (0.11, zf(y) - 0.3)], 'steel', b.pick(10, 5), 60)
            if b.lod == 0:
                b.beam((x, 6.0 if not -31 < x < 31.5 else 6.2, 389.2), (x, 13.0, 389.2), 0.14, 0.2, 'steel')
        b.beam((-61.8, 13.0, 389.55), (55.9, 13.0, 389.55), 0.12, 0.3, 'steel')
        b.beam((-61.8, 6.0, 389.5), (-30.6, 6.0, 389.5), 0.12, 0.3, 'steel')
        b.beam((31.3, 6.0, 389.5), (55.9, 6.0, 389.5), 0.12, 0.3, 'steel')
