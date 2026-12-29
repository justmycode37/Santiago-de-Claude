"""Bahnhof Schaffhausen: two head buildings with three great arches each (Schweizerische and Deutsche Bundesbahn), between them the long arcade with a gabled portal in the middle,
a wing with a balustrade in the north, the annexe of the SBB with its clock in the south and the flat pavilion beyond.

Measured: swissSURFACE3D (all roofs, eaves, cornices, parapets, chimneys, skylights), swissBUILDINGS3D 3.0 (outlines), SWISSIMAGE.
After photos on Wikimedia Commons ("Bahnhof Schaffhausen SBB", "… DB", "CH Schaffhausen, Bahnhof 005" and "022", "… Vorderseite", "… Restaurierter Südflügel"; CC BY-SA): openings, hoods, portal, clock, inscriptions' place.
Own frame: x along the Bahnhofstrasse towards the north-east, front to the street at -y, tracks at +y. Heights: street 403.5, platform 404.1, cornice 410.7, eaves of the head buildings 416.7.
Not known: the back under the platform roof, the sides of the pavilion."""

import math
from kit.build import Opening as O, rect
from kit.station import slab, arc, dial, rim, hip, sbb

W, S, T, Z, G = 'molasse', 'limestone', 'tile', 'zinc', 402.6
F, K, FW, KW = -7.55, 6.0, -7.25, 6.0  # front and back of the head buildings, of the wings
SH, NH = (-12.85, -1.3), (43.3, 55.1)  # the head buildings along x
P0, P1, PC = 16.95, 25.15, 21.05  # the portal
END = 62.75
COR, PAR, EAVE = 410.72, 411.8, 416.72
IGNORE = [
    ([(-120, -60), (90, -60), (90, -8.5), (-120, -8.5)], 390, 430, 'the street, its shelters and lamps'),
    ([(-120, 6.75), (90, 6.75), (90, 60), (-120, 60)], 390, 410.4, 'the platforms and their roofs'),
    ([(-120, -60), (90, -60), (90, -7.7), (-120, -7.7)], 390, 407, 'shelters, steps and people'),
    ([(-95, -60), (-54.5, -60), (-54.5, 60), (-95, 60)], 409, 430, 'overhead lines'),
    ([(-55, -5.6), (-53.9, -5.6), (-53.9, -4), (-55, -4)], 412.3, 430, 'a mast at the edge'),
    ([(-34, -1), (-31, -1), (-31, 3), (-34, 3)], 414.3, 430, 'aerials'),
    ([(-28, -0.5), (-27, -0.5), (-27, 1), (-28, 1)], 414.2, 430, 'aerial'),
    ([(41.5, 0.7), (42.6, 0.7), (42.6, 1.9), (41.5, 1.9)], 414.2, 430, 'aerial'),
    ([(-46.6, 0), (-43, 0), (-43, 3), (-46.6, 3)], 413.9, 430, 'aerial'),
    ([(-37, 0), (-34, 0), (-34, 3), (-37, 3)], 413.8, 430, 'aerial'),
    ([(-120, -60), (-80.4, -60), (-80.4, 60), (-120, 60)], 390, 430, 'the neighbour in the south'),
    ([(63.3, -60), (90, -60), (90, 60), (63.3, 60)], 390, 430, 'the yard in the north'),
    ([(-6.5, -4), (-4, -4), (-4, -1), (-6.5, -1)], 420.2, 430, 'aerial'),
]


def build(b):
    heads(b)
    arcades(b)
    portal(b)
    north_end(b)
    annexe(b)
    pavilion(b)
    roofs(b)
    things(b)


def fr(b, w=0.35, d=0.08):
    return (w, d) if b.lod == 0 else None


def bars(b, n, m):
    return (n, m) if b.lod == 0 else None


def arched(b, u, w, z, crown, frame=0.45, depth=0.45, foot=False, n=3):
    return O(
        u, z, w, crown - z, 'arch', depth=depth, bars=bars(b, n, 4), frame=fr(b, frame, 0.1), frame_mat=S, foot=foot
    )


def key(b, a, c, u, z, w=0.2, h=0.75, out=0.3):
    if b.lod:
        return
    P, _ = b.on_wall(a, c)
    b.hull(
        [
            P(u + t, v, o)
            for t, v in ((-w, z - 0.05), (w, z - 0.05), (-w * 1.4, z + h), (w * 1.4, z + h))
            for o in (-0.05, out)
        ],
        S,
    )


def hood(b, a, c, u, w, z0, z1):
    """A window's frame with consoles and a little cornice."""
    if b.lod:
        return
    P, _ = b.on_wall(a, c)
    b.block(a, c, u - w / 2 - 0.5, u + w / 2 + 0.5, z1 + 0.62, z1 + 0.8, 0.34, S)
    b.block(a, c, u - w / 2 - 0.32, u + w / 2 + 0.32, z1 + 0.45, z1 + 0.62, 0.14, S)
    for s in (-1, 1):
        b.block(a, c, u + s * (w / 2 + 0.3) - 0.09, u + s * (w / 2 + 0.3) + 0.09, z1 + 0.05, z1 + 0.62, 0.22, S)
    b.block(a, c, u - w / 2 - 0.25, u + w / 2 + 0.25, z0 - 0.16, z0, 0.12, S)


# -- the two head buildings


def heads(b):
    for name, (x0, x1), north in (('south-head', SH, False), ('north-head', NH, True)):
        l = x1 - x0
        m = l / 2
        a, c = (x0, F), (x1, F)
        q, r = (x1, K), (x0, K)
        with b.part(name):
            w, top, z = (2.3, 409.1, 404.1) if north else (2.6, 409.25, 404.1)
            b.wall(
                a,
                c,
                G,
                411.75,
                W,
                [arched(b, m + s * (3.3 if north else 3.45), w, z, top, 0.5, 0.7, True) for s in (-1, 0, 1)],
            )
            b.wall(
                a,
                c,
                411.75,
                EAVE - 0.1,
                W,
                [
                    O(
                        m + s * 3.2,
                        411.95,
                        1.05,
                        1.85,
                        depth=0.25,
                        bars=bars(b, 2, 3),
                        frame=fr(b, 0.18, 0.06),
                        frame_mat=S,
                    )
                    for s in (-1, 0, 1)
                ],
            )
            b.wall(q, r, G, 411.75, W, [arched(b, m + s * 3.4, 2.2, 404.1, 408.0, 0.3, 0.4, True) for s in (-1, 0, 1)])
            b.wall(
                q,
                r,
                411.75,
                EAVE - 0.1,
                W,
                [
                    O(
                        m + s * 3.2,
                        411.95,
                        1.05,
                        1.85,
                        depth=0.25,
                        bars=bars(b, 2, 3),
                        frame=fr(b, 0.18, 0.06),
                        frame_mat=S,
                    )
                    for s in (-1, 0, 1)
                ],
            )
            d = K - F
            side = lambda us: [
                O(
                    u,
                    413.95 if not north else 411.95,
                    1.05,
                    1.3 if not north else 1.85,
                    depth=0.25,
                    bars=bars(b, 2, 2),
                    frame=fr(b, 0.18, 0.06),
                    frame_mat=S,
                )
                for u in us
            ]
            b.wall((x1, F), (x1, K), G, EAVE - 0.1, W, side((3.4, 6.8, 10.2)) if north else [])
            b.wall((x0, K), (x0, F), G, EAVE - 0.1, W, side((3.4,)) if not north else [])
            if b.lod < 2:
                for s in (-1, 0, 1):
                    key(b, a, c, m + s * (3.3 if north else 3.45), top, 0.22, 0.85)
                    hood(b, a, c, m + s * 3.2, 1.05, 411.95, 413.8)
                    hood(b, q, r, m + s * 3.2, 1.05, 411.95, 413.8)
                if north and b.lod == 0:
                    [hood(b, (x1, F), (x1, K), u, 1.05, 411.95, 413.8) for u in (3.4, 6.8, 10.2)]
                for u in (0.42, l - 0.42):  # corner pilasters above, rusticated piers below
                    for h, i in ((a, c), (q, r)):
                        b.block(h, i, u - 0.4, u + 0.4, 411.9, 415.0, 0.1, S)
                if b.lod == 0:
                    e = 3.3 if north else 3.45
                    for u, h in (
                        (m - e - w / 2 - 0.62, 0.55),
                        (m - e / 2, (e - w) / 2 - 0.03),
                        (m + e / 2, (e - w) / 2 - 0.03),
                        (m + e + w / 2 + 0.62, 0.55),
                    ):
                        b.block(a, c, u - h, u + h, 407.75, 408.0, 0.2, S)
                    b.block(a, c, m - 2.9, m + 2.9, 410.98, 411.5, 0.12, S)  # the railway's name
        with b.part(name + '-cornices'):
            p = [(x0, K), (x0, F), (x1, F), (x1, K)]
            rim(
                b,
                [(x0, F + 0.5), (x0, F), (x1, F), (x1, F + 0.5)],
                [
                    (-0.05, 410.4),
                    (0.2, 410.5),
                    (0.42, 410.62),
                    (0.42, COR),
                    (0.08, 410.92),
                    (0.08, 411.6),
                    (0.2, 411.7),
                    (0.2, 411.82),
                    (-0.05, 411.92),
                ],
                S,
            ) if b.lod < 2 else None
            if b.lod < 2:
                rim(b, p, [(-0.05, 414.95), (0.16, 415.02), (0.16, 415.2), (-0.05, 415.26)], S, True)
            if b.lod == 0:
                for h, i, n in ((a, c, 19), ((x1, F), (x1, K), 21), (q, r, 19), ((x0, K), (x0, F), 21)):
                    k = math.dist(h, i)
                    for j in range(n):
                        u = 0.3 + (k - 0.6) * j / (n - 1)
                        b.block(h, i, u - 0.11, u + 0.11, 415.6, 416.45, 0.52, S)
            rim(
                b,
                p,
                b.pick(
                    [(-0.05, 416.35), (0.3, 416.42), (0.6, 416.52), (0.72, 416.6), (0.72, 416.7)],
                    [(-0.05, 416.35), (0.72, 416.55), (0.72, 416.7)],
                    [(-0.05, 416.35), (0.72, 416.6), (0.72, 416.7)],
                ),
                S,
                True,
            )
        with b.part(name + '-roof'):
            e = (x0 - 0.77, F - 0.77, x1 + 0.77, K + 0.77)
            c0 = (x0 + x1) / 2
            hip(b, [(*e, 416.66), (*e, 416.78), (c0 - 0.06, -2.75, c0 + 0.06, 1.2, 419.28)], T)


# -- the arcade on both sides of the portal


def arcades(b):
    with b.part('arcade'):
        for x0, x1 in ((SH[1], P0), (P1, NH[0])):
            l = x1 - x0
            a, c = (x0, FW), (x1, FW)
            us = [l * (i + 0.5) / 5 for i in range(5)]
            b.wall(
                a,
                c,
                G,
                410.5,
                W,
                [arched(b, u, 2.0, 405.15, 408.9, 0.42, 0.4) for u in us]
                + ([O(u, 403.85, 1.0, 0.45, depth=0.15) for u in us] if b.lod == 0 else []),
            )
            b.wall((x1, KW), (x0, KW), G, 410.65, W, [arched(b, l - u, 2.1, 404.1, 408.0, 0.3, 0.35, True) for u in us])
            if b.lod:
                continue
            for u in us:
                key(b, a, c, u, 408.9, 0.17, 0.62, 0.22)
                b.block(a, c, u - 1.35, u + 1.35, 404.98, 405.15, 0.16, S)
            for i in range(6):
                lo, hi = max(0.02, l * i / 5 - 0.42), min(l - 0.02, l * i / 5 + 0.42)
                b.block(a, c, lo, hi, 407.75, 407.95, 0.18, S)
                b.block(a, c, lo + (0.12 if i else 0), hi - (0.12 if i < 5 else 0), 404.75, 407.75, 0.08, S)
    with b.part('parapets'):
        for x0, x1 in ((SH[1], P0), (P1, NH[0])):
            b.rings(
                [
                    [
                        (x, y, z)
                        for y, z in (
                            [
                                (-7.2, 410.4),
                                (-7.42, 410.5),
                                (-7.62, 410.6),
                                (-7.62, COR),
                                (-7.32, 410.85),
                                (-7.32, 411.62),
                                (-7.42, 411.68),
                                (-7.42, PAR),
                                (-6.75, PAR),
                                (-6.75, 410.6),
                            ]
                            if b.lod < 2
                            else [(-7.2, 410.4), (-7.62, 410.6), (-7.42, PAR), (-6.75, PAR), (-6.75, 410.6)]
                        )
                    ][::-1]
                    for x in (x0, x1)
                ],
                S,
            )


def portal(b):
    y = -7.75
    a, c = (P0, y), (P1, y)
    l = P1 - P0
    m = PC - P0
    with b.part('portal'):
        b.wall(a, c, G, 411.95, W, [arched(b, m, 1.9, 403.75, 408.3, 0.3, 0.7, True)], gable=[(m, 413.55)])
        for x, s in ((P0, -1), (P1, 1)):
            p, q = ((x, FW + 0.3), (x, y)) if s < 0 else ((x, y), (x, FW + 0.3))
            b.wall(p, q, G, 411.95, W)
            p, q = ((x, -4.1), (x, FW + 0.3)) if s < 0 else ((x, FW + 0.3), (x, -4.1))
            b.wall(p, q, 410.6, 411.95, W)
        if b.lod < 2:
            rim(
                b,
                [(P0, y + 0.5), a, c, (P1, y + 0.5)],
                [(-0.05, 410.4), (0.2, 410.5), (0.4, 410.62), (0.4, COR), (-0.05, 410.9)],
                S,
            )
            for u in (0.6, l - 0.6):
                b.block(a, c, u - 0.55, u + 0.55, 404.7, 410.4, 0.14, S)
                b.block(a, c, u - 0.5, u + 0.5, 410.9, 411.95, 0.14, S)
        if b.lod == 0:
            for s in (-1, 1):  # columns, and a gable over the door
                b.block(a, c, m + s * 1.65 - 0.25, m + s * 1.65 + 0.25, 403.4, 404.7, 0.5, S)
                P, _ = b.on_wall(a, c)
                X, Y, _ = P(m + s * 1.65, 0, 0.27)
                b.lathe(X, Y, [(0.21, 404.7), (0.2, 404.9), (0.16, 405.0), (0.14, 407.3), (0.22, 407.5)], S, 10)
                b.block(a, c, m + s * 1.65 - 0.25, m + s * 1.65 + 0.25, 407.5, 408.75, 0.5, S)
            b.block(a, c, m - 2.1, m + 2.1, 408.75, 409.0, 0.6, S)
            P, _ = b.on_wall(a, c)
            b.hull([P(m + u, z, o) for u, z in ((-2.0, 409.0), (2.0, 409.0), (0, 409.75)) for o in (-0.05, 0.42)], S)
        b.wall(
            (P1, KW),
            (P0, KW),
            G,
            410.65,
            W,
            [arched(b, l / 2 + s * 2.6, 2.1, 404.1, 408.0, 0.3, 0.35, True) for s in (-1, 0, 1)],
        )
    with b.part('portal-gable'):
        e, h = 4.35, 0.42  # half width at the eaves, rise per metre
        P = lambda u, z, o: (PC + u, y - o, z)
        r0, r1 = 413.88, 413.88 - h * e
        q = [(-e, r1), (0, r0), (e, r1), (e, r1 - 0.32), (0, r0 - 0.32), (-e, r1 - 0.32)]
        b.rings([[P(u, z, o) for u, z in q] for o in (0.4, -0.35)], S, cap0=S, cap1=S)
        b.rings(
            [[(PC + u, yy, z) for u, z in ((-e, r1 - 0.08), (0, r0 - 0.08), (e, r1 - 0.08))] for yy in (y + 0.3, 0.2)],
            T,
        )
        if b.lod < 2:
            n = b.pick(16, 8)
            b.face(
                [
                    P(0.36 * math.cos(math.tau * i / n), 412.0 + 0.52 * math.sin(math.tau * i / n), 0.05)
                    for i in range(n)
                ],
                'dark',
            )
            for u, z in ((-3.35, 412.45), (3.35, 412.45), (0, 413.85)):
                b.box(PC + u - 0.3, y - 0.35, z - 0.1, PC + u + 0.3, y + 0.25, z + 0.3, S)
                b.lathe(PC + u, y - 0.05, [(0.12, z + 0.3), (0.26, z + 0.5), (0.2, z + 0.7), (0, z + 0.85)], S, 8, 60)


def north_end(b):
    x0, x1, y0, y1 = NH[1], END, -7.2, 6.0
    with b.part('north-wing'):
        lo = lambda u: O(u, 405.1, 1.25, 2.15, depth=0.25, bars=bars(b, 2, 3), frame=fr(b, 0.2, 0.06), frame_mat=S)
        up = lambda u: O(u, 408.5, 1.1, 1.1, depth=0.25, bars=bars(b, 2, 2), frame=fr(b, 0.2, 0.06), frame_mat=S)
        a, c = (x0, y0), (x1, y0)
        b.wall(a, c, G, 410.5, W, [f(u) for u in (1.7, 5.0) for f in (lo, up)])
        d, e = (x1, y0), (x1, y1)
        b.wall(d, e, G, 410.5, W, [f(u) for u in (2.6, 6.65, 10.7) for f in (lo, up)])
        b.wall((x1, y1), (x0, y1), G, 410.5, W, [f(u) for u in (2.65, 5.95) for f in (lo, up)])
        if b.lod == 0:
            for h, i, us in ((a, c, (1.7, 5.0)), (d, e, (2.6, 6.65, 10.7))):
                for u in us:
                    b.block(h, i, u - 1.0, u + 1.0, 407.75, 407.95, 0.22, S)
            for h, i, u in ((a, c, 7.15), (d, e, 0.5), (d, e, 12.7)):
                b.block(h, i, u - 0.48, u + 0.48, 404.7, 410.4, 0.1, S)
    with b.part('north-balustrade'):
        p = [(x0, y0), (x1, y0), (x1, y1), (x0, y1)]
        rim(
            b,
            p,
            [(-0.05, 410.4), (0.2, 410.5), (0.4, 410.62), (0.4, COR), (-0.05, 410.9)]
            if b.lod < 2
            else [(-0.05, 410.4), (0.4, 410.62), (-0.05, 410.9)],
            S,
        )
        b.flat(rect(x0 - 0.05, y0 + 0.02, x1 - 0.02, y1 - 0.02), 410.93, Z)
        q = [(x0, y0 + 0.2), (x1 - 0.2, y0 + 0.2), (x1 - 0.2, y1 - 0.2), (x0, y1 - 0.2)]
        for u, v in zip(q, q[1:]):
            l = math.dist(u, v)
            wa, wc = u, v
            if b.lod == 2:
                b.beam((*u, 411.35), (*v, 411.35), 0.3, 0.9, S, caps=False)
                continue
            b.beam((*u, 411.02), (*v, 411.02), 0.4, 0.22, S, caps=False)
            b.beam((*u, 411.72), (*v, 411.72), 0.42, 0.18, S, caps=False)
            n = max(2, round(l / 3.4))
            dx, dy = (v[0] - u[0]) / l, (v[1] - u[1]) / l
            for i in range(n + 1):
                t = min(max(l * i / n, 0.25), l - 0.0)
                X, Y = u[0] + dx * t, u[1] + dy * t
                b.box(X - 0.27, Y - 0.27, 410.92, X + 0.27, Y + 0.27, 411.86, S)
            if b.lod == 0:
                for i in range(n):
                    g = l / n
                    for j in range(5):
                        t = g * i + 0.5 + (g - 1.0) * (j + 0.5) / 5
                        b.lathe(u[0] + dx * t, u[1] + dy * t, [(0.07, 411.1), (0.14, 411.3), (0.06, 411.62)], S, 6, 60)


# -- the annexe of the SBB

A0, A1 = -54.6, SH[0]
fy = lambda x: -5.75 + (x - A0) / (A1 - A0) * -1.4  # its front runs out towards the head building


def annexe(b):
    a, c = (A0, fy(A0)), (A1, fy(A1))
    q, r = (A1, 6.0), (A0, 6.25)
    l = math.dist(a, c)
    u = lambda x: (x - A0) / (A1 - A0) * l
    M = 'concrete'
    with b.part('annexe'):
        xs = [-53.4 + 1.6 * i for i in range(8)] + [-38.2 + 1.6 * i for i in range(16)]
        k = dict(depth=0.22, frame=fr(b, 0.12, 0.05), frame_mat=M)
        up = [O(u(x), 409.0, 0.95, 1.5, bars=bars(b, 2, 2), **k) for x in xs] if b.lod < 2 else []
        b.wall(
            a,
            c,
            G,
            411.55,
            M,
            up
            + [O(u(-38.2 + 1.6 * i), 404.9, 0.95, 2.3, bars=bars(b, 1, 3), **k) for i in range(4, 16) if b.lod < 2]
            + [
                O(u(-39.6), 403.4, 8.0, 3.5, depth=1.5, glass='dark', foot=True),
                O(u(-51), 403.4, 5.2, 2.6, depth=0.3, bars=bars(b, 4, 1), foot=True),
                *([O(u(-53.0 + 1.35 * i), 406.45, 0.85, 1.3, **k) for i in range(4)] if b.lod == 0 else []),
            ],
        )
        b.wall(
            q,
            r,
            G,
            411.55,
            M,
            [O(1.6 + 2.4 * i, 409.0, 0.95, 1.5, bars=bars(b, 2, 2), **k) for i in range(17)] if b.lod < 2 else [],
        )
        b.wall(
            r,
            a,
            G,
            411.55,
            M,
            [O(2.0 + 2.0 * i, 409.0, 0.95, 1.5, bars=bars(b, 2, 2), **k) for i in range(5)] if b.lod < 2 else [],
        )
        if b.lod < 2:
            v = u(-40.2)
            b.block(a, c, v - 1.05, v + 1.05, 408.7, 411.3, 0.75, M)
            P, _ = b.on_wall(a, c)
            b.hull(
                [P(v + s * 1.05, z, o) for s in (-1, 1) for z, o in ((407.9, 0.0), (408.72, 0.0), (408.72, 0.75))], M
            )
            dial(b, a, c, v, 410.0, 0.9, 0.85, -0.7, (4, 5))
            sbb(b, a, c, u(-20.5), 407.75, 0.62, 0.2, 1.7, ('SBB', 'CFF', 'FFS'), back=-0.06)
        if b.lod == 0:
            for x in range(4):
                X = -42.6 + 2.0 * x
                b.box(X - 0.2, fy(X) + 0.3, 403.3, X + 0.2, fy(X) + 0.7, 406.95, M)
            for i in range(46):
                t = 0.45 + (l - 0.9) * i / 45
                b.block(a, c, t - 0.09, t + 0.09, 411.12, 411.5, 0.5, M)
    with b.part('annexe-roof'):
        e = [(A0 - 0.55, fy(A0) - 0.72), (A1 + 0.05, fy(A1) - 0.75), (A1 + 0.05, 6.78), (A0 - 0.55, 7.0)]
        g = [(-48.9, -0.65), (A1 + 0.05, -0.8), (A1 + 0.05, -0.78), (-48.9, -0.63)]
        b.rings([[(*p, 411.5) for p in e], [(*p, 411.7) for p in e], [(*p, 413.84) for p in g]], T, cap1=T)
        b.flat(e, 411.5, M, up=False)


def pavilion(b):
    with b.part('pavilion'):
        p = [(-80.15, -7.1), (-54.4, -7.02), (-54.4, 6.05), (-78.7, 6.05), (-78.7, 1.15), (-80.2, 1.1)]
        q = [(-79.2, -6.1), (-54.5, -6.0), (-54.5, 5.2), (-77.8, 5.2), (-77.8, 0.3), (-79.2, 0.25)]
        b.prism(p, 406.85, 407.68, 'steel', top='gravel', bottom=True)
        b.prism(q, G, 406.9, 'glass-wall', top=False)
        if b.lod < 2:
            for x in (-76.0, -71.2, -66.35, -61.5, -56.7):
                for y in (-3.0, 1.75):
                    if x == -61.5 and y > 0 and b.lod:
                        continue
                    b.box(x - 0.8, y - 0.8, 407.6, x + 0.8, y + 0.8, 407.85, 'white-metal', top=False)
                    b.rings(
                        [
                            [(x + i * h, y + j * h, z) for i, j in ((-1, -1), (1, -1), (1, 1), (-1, 1))]
                            for h, z in ((0.8, 407.85), (0.05, 408.12))
                        ],
                        'glass-roof',
                        cap1='glass-roof',
                    )
            b.box(-60.3, 4.0, 407.6, -58.0, 5.2, 408.45, 'steel')


# -- roofs of the arcade, chimneys


def roofs(b):
    with b.part('arcade-roof'):
        x0, x1 = SH[1] - 0.05, NH[0] + 0.05
        b.rings(
            [
                [
                    (x, y, z)
                    for y, z in (
                        (6.55, 410.66),
                        (6.55, 410.78),
                        (0.05, 413.93),
                        (-0.05, 413.93),
                        (-6.8, 410.85),
                        (-6.8, 410.68),
                    )
                ]
                for x in (x0, x1)
            ],
            T,
            cap0=T,
            cap1=T,
        )
        b.rings(
            [[(x, y, z) for y, z in ((6.5, 410.64), (6.5, 410.48), (5.95, 410.46), (5.95, 410.64))] for x in (x0, x1)][
                ::-1
            ],
            S,
            cap0=S,
            cap1=S,
        )


def things(b):
    if b.lod == 2:
        return
    with b.part('chimneys'):
        for x0, x1, y0, y1, z, foot in (
            (26.6, 27.6, -2.3, -1.5, 414.6, 412.4),
            (26.9, 27.6, -0.15, 0.6, 414.4, 413.0),
            (7.1, 8.0, 0.4, 1.3, 414.1, 412.8),
            (-6.1, -5.0, -2.95, -2.2, 419.85, 417.8),
            (-20.8, -19.9, 2.2, 3.0, 414.0, 412.2),
            (-48.5, -48.0, -0.95, -0.4, 414.5, 413.2),
        ):
            b.box(x0 + 0.05, y0 + 0.05, foot, x1 - 0.05, y1 - 0.05, z - 0.1, W, top=False)
            b.box(x0, y0, z - 0.1, x1, y1, z, S, bottom=True)
        b.box(60.9, -5.2, 410.9, 61.5, 0.4, 411.6, 'steel')
