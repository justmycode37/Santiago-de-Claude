"""Hofkirche St. Leodegar im Hof, Luzern: two Gothic towers (the northern one 1515 to 1525) that outlived the fire of 1633, between them the
Renaissance front and behind them the nave of 1633 to 1639, with the two needle spires every Luzerner knows.

Measured: swissSURFACE3D 2020 (roofs, spires, cornices, walls, dormers), SWISSIMAGE 2024 (where the dormers stand). The front was read off a photo whose
camera was solved from the scanned string courses (`front` in views/hofkirche.json): Rainmachine, "Hofkirche Fassade 0608" (public domain); the
towers' windows off NeLiUk, "Hofkirche - Luzern" (CC BY-SA 4.0), laid flat by the same corners. The sides of the nave and the choir, hidden behind
trees and halls today, off two air photos of 1919 with solved cameras (`south`, `east`): Walter Mittelholzer, ETH-Bibliothek LBS MH01-001749 and
MH01-000242 (public domain).
Only looked at: Reinhold Möller, "Luzern St. Leodegar im Hof-20130829-RM-193740" (CC BY-SA 4.0); A. Savin, "Luzern asv2022-10 StLeodegar im Hof img2"
(FAL, the porch); trolvag, "Hofkirche - panoramio" (CC BY-SA 3.0); "Lucerne, Switzerland, 5-2013, 3" (CC BY-SA 4.0); zzy002yzz, "Lucerne, Switzerland -
panoramio (9)" (CC BY 3.0); Quicksilver56, "Church Hofkirche Lucerne" (CC BY-SA 3.0, the northern side from afar); all on Wikimedia Commons.
Not seen near: the northern side (windows taken from the southern one, as the far photo shows them), the choir as it is today, how deep the porch is.
Left out: garlands and coats of arms as mere shapes, the arcades round the churchyard (as surveyed).
Frame: turned 31.5°, x along the nave to the choir, y to the north. Square 444.7, ridge 475.2, globes 520.8."""

import math
from plate import plate, star
from kit.build import Opening, rect

O = Opening
WALL, STONE, TOWER, TILE, SPIRE = 'plaster', 'bern', 'molasse', 'tile-brown', 'slate'
G = 444.0  # below the ground everywhere
XF, U0 = -33.45, 5.6  # the front's plane, and its middle along it
ROOF = [(0, 475.15), (2.75, 471.6), (5.4, 468.2), (6.0, 467.42), (7.05, 466.6)]  # the nave's roof across
APSE, RA = 32.2, 6.82
BAYS = [-19.35 + 7.95 * i for i in range(7)]  # the windows, and the buttresses between them
PIERS = [-23.3 + 7.95 * i for i in range(8)]


def build(b):
    towers(b)
    front(b)
    porch_roof(b)
    nave(b)
    choir(b)
    turret(b)
    for s in (1, -1):
        aisle(b, s)


def mould(b, P, path, prof, mat, crease=30, caps=True):
    """A moulding on a wall along a line of (u, z), its section as (out, up from the line)."""
    n = len(path)
    N = []
    for i in range(n):
        t = [(path[j + 1][0] - path[j][0], path[j + 1][1] - path[j][1]) for j in (i - 1, i) if 0 <= j < n - 1]
        q = [(-dz / math.hypot(du, dz), du / math.hypot(du, dz)) for du, dz in t]
        m = (sum(k[0] for k in q), sum(k[1] for k in q))
        f = 1 / max(0.35, (m[0] * q[0][0] + m[1] * q[0][1]))
        N.append((m[0] * f, m[1] * f))
    R = [[P(u + a * h, z + c * h, d) for d, h in prof] for (u, z), (a, c) in zip(path, N)]
    k = len(prof)
    v = [p for r in R for p in r]
    f = []
    for i in range(n - 1):
        for j in range(k):
            j1 = (j + 1) % k
            a, c, d, e = i * k + j, i * k + j1, (i + 1) * k + j1, (i + 1) * k + j
            f += [(a, d, c), (a, e, d)]
    b.add(v, f, mat, crease=crease)
    if caps:
        b.face(R[0], mat)
        b.face(R[-1][::-1], mat)


def arc(u, zc, r, a0, a1, n):
    return [
        (
            u + r * math.sin(math.radians(a0 + (a1 - a0) * i / n)),
            zc + r * math.cos(math.radians(a0 + (a1 - a0) * i / n)),
        )
        for i in range(n + 1)
    ]


# --- the towers


def towers(b):
    near = b.lod == 0
    lancet = lambda u, z, w, h, n=2: O(
        u,
        z,
        w,
        h,
        'pointed',
        depth=0.75,
        glass='dark',
        frame=(0.2, 0.05),
        sill=(0.25, 0.12, 0.25),
        plate=0.4,
        lights=tracery(u, z, w, h, n) if near else None,
    )
    slot = lambda u, z, w=0.5, h=1.8: O(u, z, w, h, 'arch', depth=0.35, glass='dark', frame=(0.15, 0.03))
    for x0, x1, y0, y1, cx, cy, h in (
        (-33.17, -24.95, 5.45, 13.45, -29.08, 9.38, 4.72),
        (-33.08, -24.45, -13.93, -5.66, -28.78, -9.8, 4.84),
    ):
        north = y0 > 0
        lx, ly = x1 - x0, y1 - y0
        Z = 478.8
        with b.part('towers'):
            w, bh, off = (2.2, 5.15, 1.34) if north else (2.5, 5.5, 1.52)
            m = y1 - (9.5 if north else -9.83)
            op = [
                lancet(m - off, 471.7, w, bh, 3),
                lancet(m + off, 471.7, w, bh, 3),
                slot(m, 467.15 if north else 466.75),
                slot(m - 0.1, 458.0),
            ]
            if not north:
                op.append(slot(m - 0.1, 449.5))
            else:
                op.append(O(y1 - 9.2, 446.0, 3.8, 2.6, depth=0.3, glass=STONE, frame=(0.2, 0.05)))
            b.wall((x0, y1), (x0, y0), G, Z, TOWER, op)
            b.wall(
                (x0, y0),
                (x1, y0),
                G,
                Z,
                TOWER,
                [lancet(-28.75 - x0, 472.0, 1.85, 4.9)]
                + ([] if north else [slot(4.05, 464.3, 0.4, 1.3), slot(4.0, 457.4, 0.4, 1.3)]),
            )
            b.wall(
                (x1, y1),
                (x0, y1),
                G,
                Z,
                TOWER,
                [lancet(x1 + 28.75, 472.0, 1.85, 4.9)]
                + ([slot(4.05, 464.3, 0.4, 1.3), slot(4.0, 457.4, 0.4, 1.3)] if north else []),
            )
            b.wall(
                (x1, y0),
                (x1, y1),
                G,
                Z,
                TOWER,
                [lancet(8.05 - y0, 472.0, 1.6, 4.7), lancet(10.4 - y0, 472.0, 1.6, 4.7)]
                if north
                else [lancet(-10.05 - y0, 471.9, 2.35, 5.5, 3), slot(-9.95 - y0, 465.2, 0.4, 1.5)],
            )
            q = rect(x0, y0, x1, y1)
            if b.lod < 2:
                for z in (452.85, 461.55, 470.02):
                    b.sweep(
                        q,
                        [(-0.05, z - 0.32), (0.12, z - 0.28), (0.36, z - 0.1), (0.36, z - 0.04), (-0.05, z + 0.06)],
                        TOWER,
                    )
            if north and b.lod < 2:  # the little roof over the Mount of Olives at the foot
                b.hull(
                    [
                        (x, y, z)
                        for y in (6.6, 11.9)
                        for x, z in ((x0 + 0.05, 450.5), (x0 + 0.05, 450.72), (-35.2, 448.85), (-35.2, 449.02))
                    ],
                    TILE,
                )
        with b.part('spires'):
            E = [(-1, -1), (0, -1), (1, -1), (1, 0), (1, 1), (0, 1), (-1, 1), (-1, 0)]
            ring = lambda m, c, z: [
                (cx + dx * (c * 0.7071 if dx and dy else m), cy + dy * (c * 0.7071 if dx and dy else m), z)
                for dx, dy in E
            ]
            k = h / 4.78
            pr = [
                (h, h * 1.414, 478.92),
                (4.5 * k, 5.95 * k, 479.45),
                (4.24 * k, 5.3 * k, 480.4),
                (4.07 * k, 4.85 * k, 481.5),
                (3.85 * k, 4.42 * k, 482.75),
                (3.56 * k, 3.98 * k, 484.2),
                (3.3, 3.53, 485.8),
                (3.01, 3.14, 487.3),
                (2.7, 2.77, 489.1),
                (2.45, 2.47, 491),
                (2.2, 2.2, 493),
                (1.95, 1.95, 495),
                (1.7, 1.7, 497.2),
                (1.5, 1.5, 499),
                (1.32, 1.32, 500.6),
                (1.1, 1.1, 502.7),
                (0.83, 0.83, 505.7),
                (0.56, 0.56, 509.2),
                (0.34, 0.34, 513),
                (0.2, 0.2, 517),
                (0.13, 0.13, 520.05),
            ]
            pr = b.pick(
                pr, [pr[i] for i in (0, 2, 4, 6, 8, 11, 14, 17, 20)], [pr[0], pr[4], pr[8], pr[14], (0.18, 0.18, 520.6)]
            )
            R = [ring(m, c, z) for m, c, z in pr]
            b.rings(R, SPIRE, crease=20, cap1=SPIRE)
            lo = [(x, y, z - 0.14) for x, y, z in R[0]]
            b.rings([lo, R[0]], SPIRE, crease=20)
            b.face([(x, y, 478.78) for x, y, _ in R[0]][::-1], SPIRE)
            if b.lod == 2:
                continue
            b.lathe(
                cx,
                cy,
                [(0, 519.85), (0.3, 519.98), (0.44, 520.25), (0.44, 520.45), (0.3, 520.72), (0, 520.85)],
                'gold',
                10,
                60,
            )
            if north:  # a cross with leaves at its ends, along the front
                leaf = [(0, -0.3), (0.2, 0), (0, 0.3), (-0.2, 0)]
                b.lathe(cx, cy, [(0.05, 520.7), (0.05, 522.75)], 'steel', 6, 60)
                plate(b, cx, cy, 522.48, 90, [(-0.9, -0.05), (0.9, -0.05), (0.9, 0.05), (-0.9, 0.05)], 0.07, 'steel')
                plate(b, cx, cy, 522.48, 90, star(8, 0.16, 0.42), 0.04, 'steel')
                for u, z, k in ((0, 522.92, 0), (1.08, 522.48, 1), (-1.08, 522.48, 1)):
                    plate(b, cx, cy, z, 90, [(u - w, v) if k else (u + v, w) for v, w in leaf], 0.08, 'gold')
            else:  # a cock on a star, and a crescent beside it
                b.lathe(cx + 0.02, cy, [(0.04, 520.7), (0.04, 522.95)], 'steel', 6, 60)
                plate(b, cx, cy, 522.72, 0, star(6, 0.13, 0.33), 0.09, 'gold')
                plate(
                    b,
                    cx,
                    cy,
                    522.95,
                    0,
                    [
                        (-0.05, 0),
                        (0.3, 0.12),
                        (0.62, 0.22),
                        (0.72, 0.5),
                        (0.5, 0.72),
                        (0.28, 0.6),
                        (0.02, 0.45),
                        (-0.12, 0.7),
                        (-0.26, 0.93),
                        (-0.45, 0.72),
                        (-0.34, 0.5),
                        (-0.27, 0.2),
                    ],
                    0.09,
                    'gold',
                )
                plate(b, cx, cy, 522.62, 0, [(0.2, -0.03), (1.15, -0.12), (1.15, -0.06), (0.2, 0.03)], 0.05, 'steel')
                plate(
                    b,
                    cx + 1.35,
                    cy,
                    522.5,
                    0,
                    [
                        (-0.25, -0.05),
                        (-0.05, -0.32),
                        (0.25, -0.35),
                        (0.05, -0.15),
                        (0.0, 0.05),
                        (0.08, 0.2),
                        (0.3, 0.32),
                        (0.0, 0.33),
                        (-0.2, 0.2),
                    ],
                    0.08,
                    'gold',
                )
            if near:
                louvres(b, cx, cy, pr)
                [beast(b, cx + dx * h, cy + dy * h, dx, dy) for dx, dy in ((1, 1), (1, -1), (-1, 1), (-1, -1))]


def tracery(u, z, w, h, n):
    """The lights of a bell window: n of them with round heads, over them a quatrefoil's worth of openings."""
    g = 0.13
    l = (w - (n + 1) * g + 0.1) / n
    top = z + h - w * 0.72 - (0.35 if n == 3 else 0.2)
    q = [O(u + (i - (n - 1) / 2) * (l + g), z + 0.02, l, top - z, 'arch') for i in range(n)]
    if n == 3:
        q += [O(u + s * w * 0.2, top + 0.13, w * 0.31, w * 0.31, 'round') for s in (-1, 1)] + [
            O(u, top + 0.15 + w * 0.33, w * 0.24, w * 0.24, 'round')
        ]
    else:
        q += [O(u, top + 0.12, w * 0.4, w * 0.4, 'round')]
    return q


def louvres(b, cx, cy, pr):
    """The little openings under their hoods on the spire's slopes, on every side."""

    def rad(z):
        for (m0, _, z0), (m1, _, z1) in zip(pr, pr[1:]):
            if z0 <= z <= z1:
                return m0 + (m1 - m0) * (z - z0) / (z1 - z0)

    for turn in (0, 90, 180, 270):
        with b.at(cx, cy, turn=turn):  # x outwards
            for y, z, w, h in (
                (-0.8, 479.95, 0.55, 0.65),
                (0.8, 479.95, 0.55, 0.65),
                (0.9, 483.2, 0.5, 0.65),
                (0.75, 487.2, 0.45, 0.65),
                (-0.5, 494.2, 0.4, 0.6),
            ):
                r0 = rad(z) - (0.12 if z > 480 else 0.05)
                x = r0 - 0.02
                back = rad(z + h) - 0.6
                b.face([(x, y - w / 2, z), (x, y + w / 2, z), (x, y + w / 2, z + h), (x, y - w / 2, z + h)], 'dark')
                for s in (-1, 1):
                    q = [
                        (x, y + s * w / 2, z),
                        (back, y + s * w / 2, z),
                        (back, y + s * w / 2, z + h),
                        (x, y + s * w / 2, z + h),
                    ]
                    b.face(q[::-1] if s < 0 else q, SPIRE)
                b.face([(x, y - w / 2, z), (back, y - w / 2, z), (back, y + w / 2, z), (x, y + w / 2, z)], SPIRE)
                b.box(back, y - w / 2 - 0.08, z + h, x + 0.1, y + w / 2 + 0.08, z + h + 0.07, SPIRE, bottom=True)


def beast(b, x, y, dx, dy):
    """The gilded beasts that spout the rain at the corners of the eaves."""
    k = 0.7071
    p = lambda t, z, s=0.0: (x + dx * k * t - dy * k * s, y + dy * k * t + dx * k * s, z)
    b.beam(p(-0.3, 478.86), p(0.95, 479.0), 0.13, 0.13, 'gold')
    b.hull(
        [
            p(t, z, s)
            for t, z, w in (
                (0.7, 478.88, 0.1),
                (0.75, 479.3, 0.12),
                (1.15, 479.32, 0.05),
                (1.3, 479.02, 0.05),
                (1.0, 478.85, 0.1),
            )
            for s in (-w, w)
        ],
        'gold',
    )


# --- the front between the towers


def front(b):
    a, c = (XF, 5.48), (XF, -5.7)
    P, l = b.on_wall(a, c)
    near, mid = b.lod == 0, b.lod < 2
    U = U0
    TOP = 464.6
    LOW = 456.3
    B = lambda s0, s1, z0, z1, d, m=STONE, back=-0.05: b._block(P, U + s0, U + s1, z0, z1, d, m, back=back)
    pair = lambda s, h, *k, **q: [B(t * s - h, t * s + h, *k, **q) for t in (-1, 1)]
    with b.part('front'):
        porch = O(U, 445.5, 5.56, 8.4, 'arch', depth=5.6, glass=STONE if near else 'dark')
        win = [
            O(U + s * 3.1, 457.05, 1.45, 4.65, 'arch', depth=0.4, frame=(0.28, 0.12), sill=(0.3, 0.2, 0.18))
            for s in (-1, 1)
        ]
        b.wall(
            a,
            c,
            G,
            TOP,
            STONE,
            [
                porch,
                *win,
                O(U, 460.9, 1.75, 1.75, 'round', depth=0.45, frame=(0.33, 0.16)),
                O(U, 457.5, 1.0, 2.75, 'arch', depth=0.5, glass=STONE, frame=(0.18, 0.14)),
            ],
        )
        for y, q in ((5.48, 1), (-5.7, -1)):
            b.wall(*((-33.0, y), (XF, y))[::q], G, TOP, STONE)
        # the arched gable with its scrolls
        tip = 22.0
        half = [
            (5.25, TOP - 0.05),
            (5.32, 465.1),
            (5.2, 465.62),
            (4.85, 466.05),
            (4.3, 466.28),
            (3.85, 466.48),
            (3.5, 466.88),
            (3.36, 467.4),
            (3.45, 467.85),
            (3.75, 468.2),
        ]
        zc, R = 465.2, 4.8
        t = math.degrees(math.asin(3.75 / R))
        n = b.pick(20, 8, 4)
        top = arc(0, zc, R, -t, t, n)
        if not near:
            half = [half[i] for i in ((0, 3, 5, 7, 9) if mid else (0, 4, 9))]
        line = [(-s, z) for s, z in half] + top[1:-1] + half[::-1]
        G0 = [(U + s, z) for s, z in line]
        b.face([P(u, z, 0.0) for u, z in G0][::-1], STONE)
        b.face([P(u, z, -0.6) for u, z in G0], STONE)
        for p, q in zip(G0, G0[1:]):
            b.face([P(*p, 0.0), P(*q, 0.0), P(*q, -0.6), P(*p, -0.6)], STONE)
        if not mid:
            b.sweep(
                [(XF + 0.2, 5.75), (XF, 5.75), (XF, -5.95), (XF + 0.2, -5.95)],
                [(-0.05, TOP - 0.7), (0.75, TOP - 0.1), (0.75, TOP), (-0.05, TOP)],
                STONE,
                closed=False,
            )
            return
        k = len(half)
        [
            mould(
                b,
                P,
                q,
                [(-0.05, -0.42), (0.3, -0.42), (0.34, -0.2), (0.55, -0.12), (0.55, 0.02), (-0.05, 0.02)]
                if near
                else [(-0.05, -0.4), (0.5, -0.4), (0.5, 0.02), (-0.05, 0.02)],
                STONE,
            )
            for q in (G0[:k], G0[k - 1 : -k + 1], G0[-k:])
        ]
        # the two great cornices; the lower one rises over the arms of the town
        sec = (
            [
                (-0.3, -0.72),
                (0.14, -0.72),
                (0.2, -0.52),
                (0.42, -0.46),
                (0.5, -0.26),
                (0.78, -0.16),
                (0.78, 0.0),
                (-0.3, 0.0),
            ]
            if near
            else [(-0.3, -0.6), (0.2, -0.6), (0.78, -0.16), (0.78, 0), (-0.3, 0)]
        )
        mould(b, P, [(U - 5.95, TOP), (U + 5.95, TOP)], sec, STONE)
        r = 2.1
        q = math.degrees(math.asin(1.5 / r))
        zr = LOW - r * math.cos(math.radians(q))
        mould(b, P, [(U - 5.95, LOW)] + arc(U, zr, r, -q, q, b.pick(12, 5)) + [(U + 5.95, LOW)], sec, STONE)
        # the tall lower storey: pedestals, pilasters, the impost of the great arch and its ring
        for z0, z1, h, d in (
            (G, 446.0, 0.8, 0.62),
            (445.95, 448.02, 0.6, 0.42),
            (448.0, 448.28, 0.72, 0.58),
            (448.25, 448.62, 0.56, 0.32),
            (448.6, 454.95, 0.45, 0.2),
            (454.9, 455.3, 0.56, 0.34),
            (455.28, 455.75, 0.5, 0.24),
        ):
            pair(4.6, h, z0, z1, d)
        for s in (-1, 1):
            B(*sorted((s * 2.72, s * 4.2)), 450.8, 451.15, 0.16)
        m = b.pick(16, 6)
        ro, ri, z0 = 3.35, 2.77, 451.12
        o, i = arc(U, z0, ro, -90, 90, m), arc(U, z0, ri, -90, 90, m)
        b.face([P(u, z, 0.09) for u, z in (o + i[::-1])[::-1]], STONE)
        [b.face([P(*e, 0.0), P(*e, 0.09), P(*f, 0.09), P(*f, 0.0)][::1], STONE) for e, f in zip(o, o[1:])]
        [b.face([P(*e, 0.09), P(*e, -0.02), P(*f, -0.02), P(*f, 0.09)], STONE) for e, f in zip(i, i[1:])]
        # the upper storey: four pilasters on pedestals, gables over the windows
        for s in (1.62, 4.7):
            for z0, z1, h, d in (
                (LOW - 0.05, 457.65, 0.38, 0.32),
                (457.62, 457.85, 0.47, 0.44),
                (457.82, 462.55, 0.25, 0.18),
                (462.5, 463.2, 0.33, 0.28),
                (463.18, 463.92, 0.3, 0.16),
            ):
                pair(s, h, z0, z1, d)
        for s in (-3.13, 3.13):
            B(s - 1.12, s + 1.12, 462.12, 462.3, 0.32)
            b.hull(
                [P(U + s + x, z, d) for x, z in ((-1.2, 462.3), (1.2, 462.3), (0, 462.92)) for d in (-0.05, 0.36)],
                STONE,
            )
        b.clock((XF - 0.05, a[1]), (XF - 0.05, c[1]), U, 466.95, 1.5, ring=STONE, hands='gold', time=(2, 35), proud=0.1)
        if near:
            w = 28
            C = lambda r, d: [
                P(U + r * math.cos(math.tau * k / w), 466.95 + r * math.sin(math.tau * k / w), d) for k in range(w)
            ]
            b.rings(
                [C(1.55, 0.05)[::-1], C(1.62, 0.26)[::-1], C(1.86, 0.26)[::-1], C(1.94, -0.02)[::-1]], STONE, crease=40
            )
        # on top: the tables of the law between cross and basket; the two urns
        pt = lambda s, z, d: P(U + s, z, d)
        b.hull(
            [
                pt(s, z, d)
                for s, z in ((-2.0, 469.55), (-1.35, 470.35), (1.35, 470.35), (2.0, 469.55))
                for d in (-0.55, 0.25)
            ],
            STONE,
        )
        for s, t0 in ((-0.36, -0.1), (0.24, 0.12)):
            b.hull(
                [
                    pt(s + x + t0 * (z - 470.3), z, d - (z - 470.3) * 0.1)
                    for x, z in (
                        (-0.29, 470.3),
                        (0.29, 470.3),
                        (0.29, 472.35),
                        (0.12, 472.6),
                        (-0.12, 472.6),
                        (-0.29, 472.35),
                    )
                    for d in (-0.3, 0.02)
                ],
                STONE,
            )
        b.beam(pt(-1.1, 470.3, -0.15), pt(-1.45, 471.75, -0.2), 0.17, 0.17, STONE)
        b.beam(pt(-1.7, 471.15, -0.18), pt(-0.98, 471.33, -0.18), 0.17, 0.17, STONE)
        b.lathe(
            *pt(1.1, 0, -0.15)[:2],
            [(0.3, 470.25), (0.42, 470.8), (0.6, 471.05), (0.5, 471.45), (0.2, 471.75), (0, 471.8)],
            STONE,
            b.pick(10, 8),
            60,
        )
        for s in (-1, 1):
            x, y, _ = pt(s * 4.5, 0, -0.1)
            b.lathe(
                x,
                y,
                [
                    (0.42, 466.05),
                    (0.42, 466.3),
                    (0.22, 466.4),
                    (0.2, 466.6),
                    (0.5, 466.85),
                    (0.62, 467.15),
                    (0.5, 467.3),
                    (0.55, 467.5),
                    (0.45, 467.85),
                    (0.2, 468.1),
                    (0, 468.15),
                ],
                STONE,
                b.pick(14, 8),
                40,
            )
        # the arms of the empire and the town, borne by two saints, on their console; the Archangel in the niche
        b.hull(
            [
                pt(s, z, d)
                for s, z in ((-0.85, 454.35), (0.85, 454.35), (0.4, 453.75), (-0.4, 453.75))
                for d in (-0.05, 0.45)
            ],
            STONE,
        )
        B(-1.2, 1.2, 454.3, 454.42, 0.55)
        b.hull(
            [
                pt(s, z, d)
                for s, z in ((-0.62, 455.0), (0.62, 455.0), (0.45, 454.4), (-0.45, 454.4))
                for d in (-0.05, 0.3)
            ],
            STONE,
        )
        b.hull(
            [
                pt(s, z, d)
                for s, z in ((-0.33, 455.75), (0.33, 455.75), (0.33, 455.2), (0, 454.95), (-0.33, 455.2))
                for d in (-0.05, 0.36)
            ],
            'gold',
        )
        if near:
            for s in (-0.88, 0.88):
                b.statue(*pt(s, 0, 0.22)[:2], 454.38, 1.5, STONE, face=270)
            b.statue(*pt(0, 0, 0.02)[:2], 457.48, 2.1, 'bronze', face=270, arms=1)
            portal(b)
        for i, (x, z) in enumerate(((-34.25, 444.98), (-33.9, 445.24), (-33.55, 445.46))):
            b.prism(rect(x, -3.95 + 0.25 * i, -33.4, 3.7 - 0.25 * i), G, z, 'granite')


def portal(b):
    """The main door at the back of the porch: columns, a broken pediment, the Virgin above."""
    x = XF + 5.6
    P, l = b.on_wall((x, U0 - 0.12), (x, -U0 - 0.12))
    U = U0
    B = lambda s0, s1, z0, z1, d, m=STONE: b._block(P, U + s0, U + s1, z0, z1, d, m, back=-0.05)
    for z, d in ((445.72, 1.5), (445.94, 1.15), (446.16, 0.8)):
        B(-2.0, 2.0, 445.3, z, d, 'granite')
    o = O(U, 446.16, 2.3, 3.75, 'arch')
    q = o.outline()
    f = o.outline(0.4, drop=0)
    b.face([P(s, z, 0.06) for s, z in q], 'door')
    b.face([P(s, z, 0.3) for s, z in f], STONE, [[P(s, z, 0.3) for s, z in q][::-1]])
    for k in range(1, len(q)):
        (s, z), (s1, z1) = q[k], q[(k + 1) % len(q)]
        b.face([P(s1, z1, 0.3), P(s1, z1, 0.05), P(s, z, 0.05), P(s, z, 0.3)], STONE)
    for k in range(1, len(f)):
        (s, z), (s1, z1) = f[k], f[(k + 1) % len(f)]
        b.face([P(s, z, 0), P(s1, z1, 0), P(s1, z1, 0.3), P(s, z, 0.3)], STONE)
    for s in (-1, 1):
        B(s * 2.05 - 0.36, s * 2.05 + 0.36, 445.4, 447.2, 0.75)
        y = P(U + s * 2.05, 0, 0.42)
        b.column(y[0], y[1], 447.2, 450.45, 0.2, STONE, 'ionic', 10)
    B(-2.5, 2.5, 450.4, 450.75, 0.6)
    B(-2.35, 2.35, 450.7, 451.1, 0.35)
    B(-2.6, 2.6, 451.05, 451.25, 0.75)
    b.hull([P(U + s, z, d) for s, z in ((-1.0, 451.25), (1.0, 451.25), (0, 451.75)) for d in (0, 0.5)], STONE)
    B(-0.75, 0.75, 451.25, 453.1, 0.2)
    b.statue(*P(U, 0, 0.42)[:2], 451.5, 1.5, STONE, face=270)


def porch_roof(b):
    """The roof between the towers, behind the gable, with its valleys against them."""
    x0, x1, xv, yc = -32.95, -24.4, -30.3, 0.0
    zr, e, ze, k = 471.85, 4.2, 466.38, 1.302
    with b.part('porch roof'):
        z = lambda s: zr - k * s
        for s in (1, -1):
            w = 5.5 if s > 0 else 5.7
            b.face([(x, y * s, q) for x, y, q in ((x0, 0, zr), (x0, e, ze), (x1, e, ze), (x1, 0, zr))][::-s], TILE)
            zt = 469.75
            b.face([(x, y * s, q) for x, y, q in ((x0, e, ze), (x0, w, ze), (xv, w, ze), (xv, e, ze))][::-s], 'zinc')
            b.face(
                [(x, y * s, q) for x, y, q in ((xv, e, ze), (xv, w, ze), (x1, w, zt), (x1, (zr - zt) / k, zt))][::-s],
                TILE,
            )
            b.face(
                [
                    (x1, y * s, q)
                    for y, q in (((zr - zt) / k, 466.0), (w + 0.9, 466.0), (w + 0.9, zt), ((zr - zt) / k, zt))
                ][::s],
                WALL,
            )
        b.face(
            [(x0, y, q) for y, q in ((-5.7, 464.0), (-5.7, ze), (-e, ze), (0, zr), (e, ze), (5.5, ze), (5.5, 464.0))],
            STONE,
        )


# --- the nave, the choir and the aisles


def nave(b):
    x0, xa, xe = -24.5, 35.0, 32.75
    pr = ROOF if b.lod < 2 else [ROOF[0], ROOF[2], ROOF[-1]]
    E = pr[-1][0]
    with b.part('nave roof'):
        n = b.pick(20, 10, 4)
        A = [math.radians(-90 + 180 * i / n) for i in range(n + 1)]
        k = len(pr)
        at = lambda a, r, z: (xa + (r / E) * (xe + E * math.cos(a) - xa), (r / E) * E * math.sin(a), z)
        for s in (1, -1):  # the two slopes; they end at the hip, whose tip stands east of the round's middle
            v = [(x0, s * r, z) for r, z in pr] + [at(s * math.pi / 2, r, z) for r, z in pr]
            f = []
            for i in range(k - 1):
                f += [(i, i + 1, k + i + 1), (i, k + i + 1, k + i)]
            b.add(v, f if s < 0 else [t[::-1] for t in f], TILE, crease=30)
        v = [at(a, r, z) for a in A for r, z in pr]
        f = []
        for j in range(n):
            for i in range(k - 1):
                p, q, p1, q1 = j * k + i, j * k + i + 1, (j + 1) * k + i, (j + 1) * k + i + 1
                f += [(p, q, q1)] + ([(p, q1, p1)] if i else [])
        b.add(v, f, TILE, crease=30)
        ed = [(x0, -E)] + [(xe + E * math.cos(a), E * math.sin(a)) for a in A] + [(x0, E)]
        zt, zb = pr[-1][1], pr[-1][1] - 0.16
        for (x, y), (x2, y2) in zip(ed, ed[1:]):
            b.face([(x, y, zb), (x2, y2, zb), (x2, y2, zt), (x, y, zt)], TILE)
        b.flat(ed, zb, WALL, up=False)
        b.face([(x0, y, z) for y, z in [(-r, z) for r, z in pr[::-1]] + pr[1:]], WALL)
        for x in (-16.9, -5.1, 1.5, 9.3, 20.3, 30.4):
            if b.lod == 0:
                b.dormer(
                    x, -3.4, 180, 470.65, 1.15, 1.35, 1.5, wall='wood-dark', roof=TILE, pitch=30, over=0.28, bars=None
                )
        for x in (-16.9, -10.2, -5.1, 1.5, 9.3, 20.3, 25.8, 30.4):
            if b.lod == 0:
                b.dormer(
                    x, -5.2, 180, 468.4, 1.15, 1.1, 1.4, wall='wood-dark', roof=TILE, pitch=30, over=0.28, bars=None
                )
    with b.part('nave walls'):
        for s in (1, -1):
            a, c = ((APSE, 6.72), (x0, 6.72)) if s > 0 else ((x0, -6.72), (APSE, -6.72))
            u = lambda x: APSE - x if s > 0 else x - x0
            b.wall(
                a,
                c,
                462.0,
                zb + 0.02,
                WALL,
                [O(u(x), 464.75, 1.0, 1.55, 'arch', depth=0.35, frame=(0.14, 0.03)) for x in BAYS],
            )
            if b.lod < 2:
                P, l = b.on_wall(a, c)
                for x in PIERS:
                    m = min(max(u(x), 0.5), l - 0.5)
                    b.hull(
                        [
                            P(m + w, z, d)
                            for w in (-0.48, 0.48)
                            for d, z in ((-0.05, 462.2), (0.55, 462.2), (0.55, 465.05), (-0.05, 465.45))
                        ],
                        WALL,
                    )


def choir(b):
    with b.part('choir'):
        top = 466.5
        b.lathe(APSE, 0, [(RA, G), (RA, top)], WALL, 48, 40, start=-90, turn=180)
        P, _ = b.on_bow(APSE, 0, RA, -90, 90)
        for a, z, w, h in (
            (-64, 451.3, 1.75, 8.3),
            (64, 451.3, 1.75, 8.3),
            (0, 461.3, 1.15, 1.8),
        ):  # the windows lie on the round
            if b.lod == 2:
                continue
            q = O(math.radians(a + 90) * RA, z, w, h, 'arch')
            i, o = q.outline(), q.outline(0.24)
            m = len(o)
            b.face([P(s, t, 0.1) for s, t in i], 'glass')
            if b.lod:
                continue
            b.face([P(s, t, 0.19) for s, t in o], WALL, [[P(s, t, 0.19) for s, t in i][::-1]])
            for k in range(m):
                (s, t), (s1, t1) = o[k], o[(k + 1) % m]
                b.face([P(s, t, -0.05), P(s1, t1, -0.05), P(s1, t1, 0.19), P(s, t, 0.19)], WALL)
                (s, t), (s1, t1) = i[k], i[(k + 1) % m]
                b.face([P(s1, t1, 0.1), P(s, t, 0.1), P(s, t, 0.19), P(s1, t1, 0.19)], WALL)
        if b.lod < 2:
            for a in (-32, 32):
                m = math.radians(a + 90) * RA
                w = 0.6
                b.hull([P(m + s, z, d) for s in (-w, 0, w) for z in (G, 465.85) for d in (-0.1, 0.13)], WALL)
            pt = [
                (APSE + RA * math.cos(math.radians(a)), RA * math.sin(math.radians(a)))
                for a in range(-90, 91, b.pick(9, 18))
            ]
            pt = [(-24.3, -6.72)] + [(APSE, -6.8)] + pt[1:-1] + [(APSE, 6.8), (-24.3, 6.72)]
            b.sweep(
                pt,
                [
                    (-0.12, top - 0.62),
                    (0.1, top - 0.62),
                    (0.14, top - 0.35),
                    (0.2, top - 0.2),
                    (0.2, top - 0.03),
                    (-0.12, top - 0.03),
                ],
                WALL,
                closed=False,
            )


def aisle(b, s):
    """One side: tall windows between flat strips, a lean-to roof, and at the choir a wall of two storeys under a small roof of its own."""
    yw, xw, xe = 15.25, -24.75 if s < 0 else -24.97, 32.35
    ye, ze = 16.4, 458.05
    yt = 6.65
    zt = 463.12 if s < 0 else 462.8
    near = b.lod == 0
    k = (zt - ze) / (ye - yt)
    R = lambda y: ze + (ye - y) * k
    q = lambda pts: pts if s < 0 else pts[::-1]
    side = ((xw, -yw), (xe, -yw)) if s < 0 else ((xe, yw), (xw, yw))
    u = lambda x: x - xw if s < 0 else xe - x
    east = ((xe, -yw), (xe, -6.5)) if s < 0 else ((xe, 6.5), (xe, yw))
    v = lambda y: yw - y if s < 0 else y - 6.5
    with b.part('aisles'):
        zs = ze - 0.14
        b.wall(
            *side,
            G,
            zs,
            WALL,
            [O(u(x), 450.7, 1.45, 5.95, 'arch', depth=0.45, frame=(0.24, 0.04), sill=(0.2, 0.12, 0.2)) for x in BAYS],
        )
        b.wall(
            *east,
            G,
            zs,
            WALL,
            [
                O(v(y), z, w, h, sh, depth=0.35, frame=(0.2, 0.04))
                for y in (11.35, 8.1)
                for z, w, h, sh in ((451.4, 1.45, 3.9, 'segment'), (447.5, 1.45, 1.4, 'rect'))
            ],
        )
        b.face(q([(xe, s * yw, zs), (xe, s * yt, zs), (xe, s * yt, R(yt)), (xe, s * yw, R(yw))]), WALL)
        yin = 13.4 if s > 0 else 13.88
        b.face(q([(xw, s * yin, G), (xw, s * yw, G), (xw, s * yw, R(yw) - 0.02), (xw, s * yin, R(yin) - 0.02)]), WALL)
        # the roof, reaching past the tower's back at its foot
        xa, xb = -24.45, 33.25
        f = lambda *p: q([(x, s * y, z) for x, y, z in p])
        b.face(f((xa, ye, ze), (xb, ye, ze), (xb, yt, zt), (xa, yt, zt)), TILE)
        b.face(f((-25.35, ye, ze), (xa, ye, ze), (xa, 14.0, R(14.0)), (-25.35, 14.0, R(14.0))), TILE)
        b.face(f((-25.35, ye, zs), (xb, ye, zs), (xb, ye, ze), (-25.35, ye, ze)), TILE)
        b.face(f((xb, ye, zs), (xb, yt, zt - 0.14), (xb, yt, zt), (xb, ye, ze)), TILE)
        b.face(f((-25.35, 14.0, R(14.0) - 0.14), (-25.35, ye, zs), (-25.35, ye, ze), (-25.35, 14.0, R(14.0))), TILE)
        b.face(f((-25.35, yw - 0.1, zs), (xb, yw - 0.1, zs), (xb, ye, zs), (-25.35, ye, zs)), WALL)
        b.face(f((xe - 0.1, yt, zt - 0.14), (xb, yt, zt - 0.14), (xb, ye, zs), (xe - 0.1, ye, zs)), WALL)
        b.face(
            f((-25.35, 14.0, R(14.0) - 0.14), (xw + 0.1, 14.0, R(14.0) - 0.14), (xw + 0.1, ye, zs), (-25.35, ye, zs)),
            WALL,
        )
        yk = yw - 0.1
        b.face(f((xb, yk, zs), (xb, yk, R(yk) - 0.14), (xb, ye, zs)), TILE)
        b.face(f((-25.35, yk, zs), (-25.35, yk, R(yk) - 0.14), (-25.35, ye, zs))[::-1], TILE)
        if b.lod == 2:
            return
        P, l = b.on_wall(*side)
        for x in PIERS:
            m = min(max(u(x), 0.5), l - 0.5)
            b._block(P, m - 0.5, m + 0.5, 448.8, zs - 0.03, 0.13, WALL, back=-0.05)
        ring = (
            [(xe, -6.9), (xe, -yw), (xw, -yw), (xw, -yin)][::-1]
            if s < 0
            else [(xw, yin), (xw, yw), (xe, yw), (xe, 6.9)][::-1]
        )
        b.sweep(ring, [(-0.05, G), (0.2, G), (0.2, 448.8), (-0.05, 449.05)], WALL, closed=False)
        e = [(xe, -yw + 0.02), (xe, -6.75)] if s < 0 else [(xe, 6.75), (xe, yw - 0.02)]
        b.sweep(e, [(-0.05, 455.95), (0.85, 455.95), (0.85, 456.1), (-0.05, 456.95)], TILE, closed=False)
        Q, l = b.on_wall(*east)
        m = v(8.8)
        b._block(Q, m - 0.7, m + 0.7, 457.95, 460.0, 0.04, WALL, back=-0.05)
        b._block(Q, m - 0.5, m + 0.5, 458.15, 459.8, 0.07, 'dark', back=0.0)
        if near:
            for x in (-18.5, -8.95, -1.35, 7.4, 15.9) if s < 0 else (-18.4, -9.8, -1.1, 6.7, 16.4, 22.3):
                b.dormer(
                    x,
                    s * 12.35,
                    180 if s < 0 else 0,
                    R(12.35) - 0.05,
                    1.2,
                    0.7,
                    2.3,
                    wall='wood-dark',
                    roof=TILE,
                    pitch=33,
                    over=0.15,
                    bars=None,
                )


def turret(b):
    """The slender ridge turret over the choir's beginning."""
    x, y = 17.85, -0.1
    with b.part('ridge turret'):
        L = lambda pr, c=20: (
            b.lathe(x, y, pr, SPIRE, 6 if b.lod == 0 else 24, c, phase=0.0)
            if b.lod == 0
            else b.lathe(x, y, pr, SPIRE, 8, c)
        )
        if b.lod == 2:
            L([(1.15, 473.0), (1.2, 478.3), (1.6, 478.5), (0.45, 481.1), (0.12, 489.4)])
            return
        L([(1.2, 473.0), (1.2, 475.85)])
        L([(1.28, 475.8), (1.28, 475.95), (1.15, 476.0), (1.15, 478.3), (1.68, 478.42), (1.68, 478.52)])
        L(
            [
                (1.68, 478.52),
                (1.25, 478.85),
                (0.98, 479.35),
                (0.78, 479.95),
                (0.58, 480.6),
                (0.44, 481.4),
                (0.35, 482.4),
                (0.26, 484.0),
                (0.17, 486.5),
                (0.1, 489.1),
            ],
            38,
        )
        b.ball(x, y, 489.25, 0.22, 'gold', 8)
        if b.lod == 0:
            for i in range(6):
                a = math.pi / 6 + math.pi / 3 * i
                c, s = math.cos(a), math.sin(a)
                r = 1.15 * math.cos(math.pi / 6) + 0.02
                for z, h in ((474.4, 1.0), (476.3, 1.4)):
                    b.face(
                        [
                            (
                                x + (r + (0.05 if z < 475 else 0)) * c - t * s,
                                y + (r + (0.05 if z < 475 else 0)) * s + t * c,
                                q,
                            )
                            for t, q in O(0, z, 0.5, h, 'arch').outline(n=4)
                        ],
                        'dark',
                    )
