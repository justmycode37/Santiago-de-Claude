"""Bundeshaus, Bern: the parliament building (Hans Wilhelm Auer, 1894–1902).

Measured: swissSURFACE3D 2023 (profiles of domes, cornices, roofs), swissBUILDINGS3D 3.0, SWISSIMAGE 2024. Bays, windows and columns were read off
photos straightened onto the walls (views/bundeshaus.json has their addresses, authors and licences).
Own frame: the middle of the dome, y towards the Bundesplatz (north), x to the east; the building is the same on both sides of x = 0.
Heights: Bundesplatz 542.9, Bundesterrasse 539.4, first cornice 562.7, main cornice 566.2, drum's cornice 584.9, lantern's eaves 601.5."""

import math
from kit.build import Opening as O, twin, rect, spread, offset, circle, simplify

IGNORE = [
    (37.8, -45, 60, 11, 'roof of the east wing'),
    (41.7, 11, 60, 40, 'eaves of the east wing, 3.5 m over the arcade'),
    (-60, -45, -37.8, 11, 'roof of the west wing'),
    (-60, 11, -40.1, 40, 'eaves of the west wing, 3.5 m over the arcade'),
    (21.5, 9.5, 25.5, 12.5, 'a machine on the roof when it was scanned'),
]
W, R, PALE = 'bern', 'bern-rustic', 'limestone'
CX, CY = 0.0, -15.7  # the middle of the southern bow
SPAN = 45.4  # and how far it reaches to either side, in degrees


def build(b):
    body(b)
    portico(b)
    roofs(b)
    dome(b)
    bow(b)
    for m in (False, True):
        with b.at(mirror=m):
            front_wing(b)
            flank(b)
            tower(b)
            links(b, m)


OUTLINE = [
    (-26.2, -25.5),
    (26.2, -25.5),
    (26.2, 7.45),
    (30.1, 7.45),
    (30.1, 21.85),
    (-30.1, 21.85),
    (-30.1, 7.45),
    (-26.2, 7.45),
]


def body(b):
    """The square body up to its attic: string courses, cornice, attic, flat roof."""
    with b.part('body'):
        for z0, z1, o in ((549.55, 550.05, 0.28), (556.85, 557.1, 0.16)) if b.lod < 2 else ():
            b.band(OUTLINE, z0, z1, o, W)
        b.band(OUTLINE, 538.0, 544.0, 0.14, W)
        if b.lod == 2:
            b.prism(offset(OUTLINE, 0.9), 562.0, 564.4, W, top='gravel', bottom=True)
            return
        b.cornice(OUTLINE, 562.75, 1.12, 0.95, W, dentils=0.95)
        b.prism(offset(OUTLINE, 0.12), 562.6, 563.95, W, top=False)
        b.sweep(offset(OUTLINE, 0.12), [(-0.05, 563.85), (0.28, 563.9), (0.32, 564.4), (-0.9, 564.5)], 'zinc')
        b.prism(offset(OUTLINE, -0.75), 564.3, 564.68, 'zinc', top='gravel')
        for m in (-1, 1):
            for x0, y0, x1, y1 in ((23.4, -24, 26.0, 13.2), (15.2, 18.2, 28.4, 21.0)):
                glazed(b, min(m * x0, m * x1), y0, max(m * x0, m * x1), y1, 564.6, 565.0)
            if b.lod < 2:
                b.box(m * 29.4 - 0.62, 20.4, 564.4, m * 29.4 + 0.62, 21.7, 566.15, W)
                b.box(m * 29.4 - 0.62, 7.7, 564.4, m * 29.4 + 0.62, 8.9, 566.05, W)


def glazed(b, x0, y0, x1, y1, z0, z1):
    if b.lod == 2:
        return
    b.box(x0, y0, z0, x1, y1, z1, 'zinc', top='glass')
    if b.lod:
        return
    along = x1 - x0 > y1 - y0
    n = int((x1 - x0 if along else y1 - y0) / 1.32)
    for i in range(1, n):
        t = i / n
        if along:
            b.box(x0 + (x1 - x0) * t - 0.05, y0, z1 - 0.05, x0 + (x1 - x0) * t + 0.05, y1, z1 + 0.07, 'zinc')
        else:
            b.box(x0, y0 + (y1 - y0) * t - 0.05, z1 - 0.05, x1, y0 + (y1 - y0) * t + 0.05, z1 + 0.07, 'zinc')


def rows(us, side=False):
    """The three storeys of the body over the middles of its bays: ground floor, twin windows under an arch, twin arches."""
    low = [O(u, 545.35, 1.5, 3.05, 'arch', 0.3, frame=None, sill=(0.12, 0.16, 0.2), bars=(2, (0.66,))) for u in us]
    if side:
        return (
            low,
            [
                O(u, 551.1, 1.32, 3.35, 'arch', 0.32, frame=(0.2, 0.07), sill=(0.3, 0.2, 0.2), bars=(2, (0.62,)))
                for u in us
            ],
            [O(u, 557.2, 1.05, 2.3, 'arch', 0.28, bars=(2, (0.6,))) for u in us],
        )
    mid = [
        twin(
            u, 551.05, 2.6, 4.0, 1.08, 3.1, gap=0.3, depth=0.4, plate=0.16, frame=(0.24, 0.08), sill=(0.35, 0.22, 0.24)
        )
        for u in us
    ]
    top = [
        twin(u, 557.15, 2.45, 2.65, 0.98, 2.35, gap=0.34, shape='rect', depth=0.32, plate=0.06, frame=(0.16, 0.06))
        for u in us
    ]
    return low, mid, top


def storeys(b, a, c, us, side=False, z=539.0):
    low, mid, top = rows(us, side)
    if b.lod == 2:
        b.wall(a, c, z - 1.5, 562.0, R, low + mid + top)
        return
    b.wall(a, c, z - 1.5, 549.7, R, low)
    b.wall(a, c, 549.7, 562.0, R, mid + top, tone=4)


def front_wing(b):
    with b.part('front wing'):
        us = [30.1 - x for x in (26.3, 21.15, 16.05)]
        storeys(b, (30.1, 21.85), (13.4, 21.85), us, z=542.5)
        b.wall((30.1, 7.45), (30.1, 21.85), 538, 549.7, R, [])
        low, mid, top = rows([2.4, 12.2])
        b.wall((30.1, 7.45), (30.1, 21.85), 549.7, 562, R, [top[0], mid[1], top[1]])
        b.wall((26.2, 7.45), (30.1, 7.45), 538, 549.7, R)
        b.wall((26.2, 7.45), (30.1, 7.45), 549.7, 562, R, [O(2.0, 557.2, 1.05, 2.3, 'arch', 0.28, bars=(2, (0.6,)))])


def flank(b):
    with b.part('flank'):
        ys = [-23.4 + 3.55 * k for k in range(9)]
        us = [y + 25.5 for y in ys]
        low, mid, top = rows(us, True)
        hid = lambda u: -15.2 < u - 25.5 < -7.4
        if b.lod == 2:
            b.wall((26.2, -25.5), (26.2, 7.45), 537.5, 562, R, low + mid + top)
            return
        b.wall((26.2, -25.5), (26.2, 7.45), 537.5, 549.7, R, [q for q in low if not hid(q.u)])
        b.wall((26.2, -25.5), (26.2, 7.45), 549.7, 562, R, [q for q in mid if not hid(q.u)] + top)


def portico(b):
    """Towards the Bundesplatz: three arches and two niches, the balcony, four columns between two piers, pediment and figures."""
    X, YG, YP, YR = 13.55, 27.85, 26.95, 25.95
    axes = (5.45, 0.0, -5.45)
    f = lambda x: X - x
    with b.part('portico'):
        arches = [O(f(x), 542.4, 3.1, 6.05, 'arch', 1.1, 'dark') for x in axes] + [
            O(f(x), 544.3, 1.75, 3.7, 'arch', 0.75, 'bern', tone=-22) for x in (10.35, -10.35)
        ]
        b.wall((X, YG), (-X, YG), 540.5, 549.5, R, arches)
        b.wall((X, 21.5), (X, YG), 540.5, 549.5, R)
        b.wall((-X, YG), (-X, 21.5), 540.5, 549.5, R)
        for x in (10.35, -10.35) if b.lod < 2 else ():
            b.box(x - 0.9, YG - 0.6, 542, x + 0.9, YG + 0.45, 544.1, W)
            b.statue(x, YG - 0.35, 544.1, 2.3, 'bronze', 0, seated=True)
        base = [(X, 21.5), (X, YG), (-X, YG), (-X, 21.5)]
        b.band(base, 541, 543.95, 0.12, W, closed=False)
        b.prism(
            [(-X - 0.55, 21.6), (X + 0.55, 21.6), (X + 0.55, YG + 0.75), (-X - 0.55, YG + 0.75)],
            549.75,
            550.2,
            W,
            bottom=True,
        )
        b.lod == 2 or b.prism(
            [(-X - 0.2, 21.6), (X + 0.2, 21.6), (X + 0.2, YG + 0.35), (-X - 0.2, YG + 0.35)],
            549.35,
            549.8,
            W,
            bottom=True,
        )
        b.balustrade(
            [(X + 0.3, 22), (X + 0.3, YG + 0.5), (-X - 0.3, YG + 0.5), (-X - 0.3, 22)],
            550.2,
            1.05,
            W,
            closed=False,
            posts=2.72,
        )
        for x in (12.7, 8.2, 2.75, -2.75, -8.2, -12.7) if b.lod < 2 else ():
            b.box(x - 0.42, YG - 0.1, 548.0, x + 0.42, YG + 0.5, 549.4, W, bottom=True)
            if b.lod == 0:
                b.box(x - 0.5, YG + 0.2, 551.25, x + 0.5, YG + 0.75, 551.75, 'green-roof')
        # the recessed wall between the corner piers
        big = [
            twin(
                f(x),
                554.0,
                3.75,
                5.35,
                1.3,
                4.1,
                gap=0.52,
                eye=0.95,
                eye_z=558.2,
                depth=0.6,
                plate=0.22,
                frame=(0.32, 0.1),
                frame_mat=W,
                sill=(0.35, 0.25, 0.3),
            )
            for x in axes
        ]
        niche = [O(f(x), 554.2, 1.75, 4.3, 'arch', 0.7, 'bern', tone=-14, frame=(0.2, 0.08)) for x in (10.35, -10.35)]
        b.wall((X, YR), (-X, YR), 549.9, 563.4, W, big + niche)
        for x in (10.35, -10.35) if b.lod < 2 else ():
            b.box(x - 0.85, YR - 0.5, 553.4, x + 0.85, YR + 0.45, 554.3, W, bottom=True)
            b.statue(x, YR - 0.05, 554.3, 2.45, PALE, 0, seated=True)
            b.box(x - 0.9, YR - 0.2, 559.7, x + 0.9, YR + 0.06, 560.7, 'red-stone', bottom=True, tone=-18)
        for s in (1, -1):
            x0, x1 = sorted((s * 11.55, s * X))
            b.box(x0, 21.5, 549.9, x1, YP, 563.4, R, top=False)
            b.lod == 2 or b.box(x0 - 0.12, 21.6, 551.2, x1 + 0.12, YP + 0.12, 551.75, W, bottom=True)
            if b.lod == 2:
                continue
            b.box(x0 - 0.1, YR - 0.15, 561.35, x1 + 0.1, YP + 0.14, 562.95, W, bottom=True, tone=6)
            b.box(x0 - 0.22, YR - 0.22, 562.75, x1 + 0.22, YP + 0.27, 563.05, W, bottom=True)
        for x in (8.15, 2.72, -2.72, -8.15):
            b.lod == 2 or b.box(x - 0.85, YR - 0.1, 550.1, x + 0.85, 27.15, 552.1, W)
            b.column(x, 26.4, 552.1, 563.05, 0.62, W, 'corinthian', 12)
        # entablature and pediment
        ent = [(X + 0.05, 14), (X + 0.05, YP + 0.05), (-X - 0.05, YP + 0.05), (-X - 0.05, 14)]
        b.prism(rect(-X - 0.05, 14, X + 0.05, YP + 0.05), 563.0, 565.8, W, bottom=True)
        b.band(ent, 563.7, 563.95, 0.14, W, closed=False)
        b.lod == 2 or b.cornice(ent, 566.2, 1.25, 1.0, W, closed=False, dentils=0.7)
        zr, t = 571.3, (571.3 - 566.2) / 14.9
        y = YP + 0.05
        b.face([(X, y, 566.1), (-X, y, 566.1), (0, y, 566.1 + X * t)], W)
        for s in (1, -1) if b.lod < 2 else ():  # the raking cornice, its slab over a thinner bed
            with b.at(0, 0, 0, turn=180):
                b.raking(0, zr + 0.05, s * 14.9, 566.32, -y, 1.25, 0.42, W)
                b.lod == 2 or b.raking(0, zr - 0.34, s * 14.4, 566.1, -y, 0.8, 0.5, W)
            if b.lod == 0:
                for i in range(1, 20):
                    x = s * i * 0.7
                    z = 566.2 + (14.9 - abs(x)) * t
                    b.box(x - 0.17, y - 0.05, z - 1.02, x + 0.17, y + 0.8, z - 0.72, W, bottom=True)
        # Helvetia with the flag between two seated figures, and the griffins at the corners
        if b.lod < 2:
            b.box(-3.2, 25.4, 570, 3.2, 27.5, 571.75, W)
            b.box(-1.15, 25.3, 570, 1.15, 27.7, 572.5, W)
            b.statue(0.25, 26.5, 572.5, 4.4, PALE, 0, arms=1)
            b.beam((-1.0, 26.5, 573), (-1.15, 26.5, 577.75), 0.12, 0.12, PALE)
            if b.lod == 0:
                b.hull(
                    [
                        (x, yy + (0.25 if x > -0.8 else 0), z)
                        for x, z in ((-1.1, 574.6), (-1.12, 577.4), (-0.4, 576.9), (-0.3, 574.8))
                        for yy in (26.45, 26.6)
                    ],
                    PALE,
                )
            for x in (2.3, -2.3):
                b.statue(x, 26.5, 571.75, 2.7, PALE, 0, seated=True, arms=1)
            for s in (1, -1):
                griffin(b, s * 13.2, 27.0, 565.7, s)
    if b.lod == 0:
        with b.part('inscription'):
            for x0, x1 in ((4.2, 9.6), (-3.55, 3.4), (-10.0, -4.3)):
                b.face(
                    [
                        (x1, YP + 0.075, 564.45),
                        (x0, YP + 0.075, 564.45),
                        (x0, YP + 0.075, 564.95),
                        (x1, YP + 0.075, 564.95),
                    ],
                    W,
                    tone=-16,
                )


def griffin(b, x, y, z, s):
    b.box(x - 1.15, y - 1.4, z, x + 1.15, y + 0.7, z + 2.3, W)
    if b.lod:
        b.box(x - 0.6, y - 0.8, z + 2.3, x + 0.6, y + 0.4, z + 4.2, PALE)
        return
    z += 2.3
    b.rings(
        [
            [
                (x + s * (dx + ux * w), y - 0.2 + uy * w * 0.55, z + dz)
                for ux, uy in (((1, -1), (1, 1), (-1, 1), (-1, -1)) if s > 0 else ((-1, -1), (-1, 1), (1, 1), (1, -1)))
            ]
            for dx, dz, w in ((0, 0, 0.95), (0.1, 0.5, 0.85), (-0.1, 1.0, 0.7), (0.35, 1.55, 0.35), (0.55, 2.0, 0.3))
        ],
        PALE,
        60,
        cap1=PALE,
    )
    for d in (-0.4, 0.0):
        b.hull(
            [
                (x + s * dx, y + d + e, z + dz)
                for dx, dz in ((-0.05, 0.75), (-1.2, 1.75), (-0.75, 2.15), (0.2, 1.3))
                for e in (-0.05, 0.08)
            ],
            PALE,
        )


def roofs(b):
    """What stands on the flat roof round the dome: the gabled roofs in front and behind, those at the sides, the corners."""
    P = 18.9
    t = math.tan(math.radians(P))
    with b.part('roofs'):
        b.roof(
            [(-14.85, 11.5), (14.85, 11.5), (14.85, 28.2), (-14.85, 28.2)],
            566.22,
            [90, P, 90, P],
            'zinc',
            gable=W if b.lod == 2 else None,
        )
        b.prism(rect(-13.9, 11.5, 13.9, 22), 564.5, 566.2, W, top=False)
        z = lambda x: 566.22 + (14.85 - abs(x)) * t
        for s in (1, -1):  # glass on the slopes
            pane(
                b,
                [
                    (s * 0.15, 13.0, z(0.15)),
                    (s * 8.4, 13.0, z(8.4)),
                    (s * 8.4, 24.4, z(8.4)),
                    (s * 0.15, 24.4, z(0.15)),
                ],
                s,
            )
        # behind: a gable running out into half a cone over the bow
        s_ = 566.25
        e = 14.25
        apex = (0.0, -21.8, s_ + e * t)
        ph = math.degrees(math.acos(e / 16.0))
        ang = [math.radians(-180 + ph + (180 - 2 * ph) * i / b.pick(20, 8, 3)) for i in range(b.pick(20, 8, 3) + 1)]
        ring = [
            (CX + 16.0 * math.cos(a), CY + 16.0 * math.sin(a), 566.95 if -165 < math.degrees(a) < -15 else 566.5)
            for a in ang
        ]
        for s in (1, -1):
            q = [(s * e, ring[0][1], s_), (s * e, -11.5, s_), (0, -11.5, apex[2]), apex]
            b.face(q if s > 0 else q[::-1], 'zinc')
            zz = lambda x: s_ + (e - abs(x)) * t
            pane(
                b,
                [
                    (s * 0.15, -21.6, zz(0.15)),
                    (s * 7.9, -24.6, zz(7.9)),
                    (s * 7.9, -16.1, zz(7.9)),
                    (s * 0.15, -16.1, zz(0.15)),
                ],
                s,
            )
        ring[0] = (-e, ring[0][1], s_)
        ring[-1] = (e, ring[-1][1], s_)
        for p, q in zip(ring, ring[1:]):
            b.face([p, q, apex], 'zinc')
        inner = [
            (p[0] + (apex[0] - p[0]) * 0.32, p[1] + (apex[1] - p[1]) * 0.32, p[2] + (apex[2] - p[2]) * 0.32)
            for p in ring
        ]
        mid = [q for q in inner if abs(q[0]) < 8.2]
        for p, q in zip(mid, mid[1:]):
            b.face([(p[0], p[1], p[2] + 0.06), (q[0], q[1], q[2] + 0.06), (apex[0], apex[1], apex[2] + 0.02)], 'glass')
        b.prism(
            [(-13.8, -11.5), (-13.8, ring[0][1])]
            + [(x * 0.985, CY + (y - CY) * 0.985) for x, y, _ in ring[1:-1]]
            + [(13.8, ring[-1][1]), (13.8, -11.5)],
            564.5,
            566.5,
            W,
            top='zinc',
        )
        for s in (1, -1):  # the lean-to roofs at the sides
            r = rect(13.4, -13.3, 19.25, 13.3) if s > 0 else rect(-19.25, -13.3, -13.4, 13.3)
            b.roof(r, 566.2, [27, 27, 27, 90] if s > 0 else [27, 90, 27, 27], 'zinc', gable='zinc')
            b.prism(rect(s * 13.4, -13.25, s * 19.2, 13.25), 564.5, 566.21, W)
            k = math.tan(math.radians(27))
            zz = lambda x: 566.2 + (19.25 - abs(x)) * k
            pane(
                b,
                [
                    (s * 14.2, -6.5, zz(14.2)),
                    (s * 18.1, -6.5, zz(18.1)),
                    (s * 18.1, 6.5, zz(18.1)),
                    (s * 14.2, 6.5, zz(14.2)),
                ],
                s,
            )


def pane(b, q, s):
    """Glass a hand's breadth over a slope, in one calm sheet (its bars would be drawn lines)."""
    if b.lod == 2:
        return
    up = 0.07
    q = [(x, y, z + up) for x, y, z in q]
    b.face(q if s > 0 else q[::-1], 'glass')
    if b.lod:
        return
    a, c, d, e = q
    low = lambda v: (v[0], v[1], v[2] - up)
    for v, w in zip(q, q[1:] + q[:1]):
        r = [low(v), low(w), w, v]
        b.face(r if s > 0 else r[::-1], 'zinc')


def chamfered(x, y, c):
    return [(-x, -y + c), (-x + c, -y), (x - c, -y), (x, -y + c), (x, y - c), (x - c, y), (-x + c, y), (-x, y - c)]


def far_drum(b):
    """The drum from far: three blocks."""
    b.prism(rect(-13.7, -12.3, 13.7, 12.3), 565.5, 571.6, W, top='zinc')
    b.prism(chamfered(12.2, 10.8, 3.2), 571.5, 574.4, W)
    b.prism(chamfered(10.05, 8.85, 2.35), 574.3, 584, W, top=False, tone=-22)
    b.prism(chamfered(10.7, 9.6, 2.6), 584, 587.3, W, bottom=True)


def dome(b):
    if b.lod == 2:
        with b.part('drum'):
            far_drum(b)
    else:
        drum(b)
    vault(b)


def drum(b):
    with b.part('drum'):
        b.box(-13.75, -12.35, 565.5, 13.75, 12.35, 569.75, W, top='zinc')
        for sx in (1, -1):
            for sy in (1, -1):  # little hipped roofs lean against the bevelled corners
                b.hull(
                    [
                        (sx * x, sy * y, z)
                        for x, y, z in (
                            (13.95, 12.55, 569.7),
                            (13.95, 8.3, 569.7),
                            (9.4, 12.55, 569.7),
                            (10.9, 9.7, 571.45),
                            (9.4, 8.3, 569.7),
                        )
                    ],
                    'copper',
                )
        b.prism(chamfered(13.45, 12.0, 4.1), 569.6, 571.75, W, top=False)
        steps = [
            (14.05, 12.6, 571.5, 572.2),
            (12.95, 11.5, 572.1, 573.1),
            (11.95, 10.65, 573.0, 573.9),
            (10.95, 9.75, 573.8, 574.72),
        ]
        for x, y, z0, z1 in steps if b.lod < 2 else [(12.6, 11.2, 571.5, 573.3)]:
            b.prism(chamfered(x, y, 4.0 - (14.05 - x) * 0.5), z0, z1, W, bottom=True)
        # the drum: five arches on each side between broad rusticated corners
        X, Y, C = 10.05, 8.85, 2.35
        p = chamfered(X, Y, C)
        p = p[1:] + p[:1]
        b.sweep(p, [(-0.05, 574.6), (0.3, 574.7), (0.25, 575.6), (0.0, 575.9)], W)
        b.band(p, 576.65, 576.95, 0.17, W)
        for i in range(8):
            a, c = p[i], p[(i + 1) % 8]
            l = math.dist(a, c)
            if l < 5:
                b.wall(a, c, 574.6, 584.2, R, [O(l / 2, 580.6, 1.3, 1.3, 'round', 0.12, 'bern', tone=-20)])
                continue
            m = l / 2
            g = 2.0
            b.wall(
                a,
                c,
                574.6,
                584.2,
                W,
                [
                    O(m + g * k, 577.0, 1.28, 4.5, 'arch', 0.55, 'glass', frame=(0.2, 0.08), bars=(1, (0.62,)))
                    for k in (-2, -1, 0, 1, 2)
                ],
            )
            for k in (-1.5, -0.5, 0.5, 1.5):
                P, _ = b.on_wall(a, c)
                q = P(m + g * k, 0, 0.14)
                b.column(q[0], q[1], 577.0, 580.6, 0.24, PALE, 'ionic', 8) if b.lod == 0 else None
            for u0, u1 in ((0.0, 1.75), (l - 1.75, l)):
                b.block(a, c, u0, u1, 575.9, 582.7, 0.13, R)
        b.band(p, 582.75, 583.1, 0.14, W)
        b.cornice(p, 584.92, 0.98, 1.25, W, dentils=0.72)
        # behind the segmental pediments the drum goes on up to the dome's foot
        b.prism(chamfered(9.75, 8.75, 2.3), 584.8, 587.35, W, top='zinc')
        b.sweep(
            chamfered(9.75, 8.75, 2.3)[1:] + chamfered(9.75, 8.75, 2.3)[:1],
            [(-0.05, 586.7), (0.25, 586.8), (0.3, 587.3), (-0.05, 587.4)],
            W,
        )
        for turn, half, dist in ((0, 9.0, 9.85), (90, 7.9, 11.0), (180, 9.0, 9.85), (270, 7.9, 11.0)):
            with b.at(turn=turn):
                n = b.pick(16, 8, 4)
                arc = [
                    (half * -math.cos(math.pi * i / n), 584.95 + 2.45 * math.sin(math.pi * i / n) ** 1.3)
                    for i in range(n + 1)
                ]
                front, back = -dist, -dist + 1.9
                for (x0, z0), (x1, z1) in zip(arc, arc[1:]):
                    if b.lod == 2:
                        b.face([(x0, front, z0), (x1, front, z1), (x1, back + 1, z1), (x0, back + 1, z0)], 'zinc')
                        continue
                    b.face([(x0, front, z0), (x1, front, z1), (x1, back + 1, z1), (x0, back + 1, z0)], 'zinc')
                    lo = lambda x, z: max(584.9, z - 0.55)
                    b.face([(x0, front, lo(x0, z0)), (x1, front, lo(x1, z1)), (x1, front, z1), (x0, front, z0)], W)
                    b.face(
                        [
                            (x0, front, lo(x0, z0)),
                            (x0, back + 1, lo(x0, z0)),
                            (x1, back + 1, lo(x1, z1)),
                            (x1, front, lo(x1, z1)),
                        ],
                        W,
                    )
                b.face([(x, front + 0.85, z - 0.1) for x, z in arc][::-1], W, tone=-8)
                if b.lod < 2:
                    b.box(-half, front + 0.02, 584.8, -half + 0.3, back + 1, 585.0, W)
                    b.box(half - 0.3, front + 0.02, 584.8, half, back + 1, 585.0, W)
                if b.lod == 0:  # the reliefs, as low masses
                    for x, r in (
                        (-4.4, 0.45),
                        (-3.1, 0.65),
                        (-1.7, 0.8),
                        (0, 1.0),
                        (1.7, 0.8),
                        (3.1, 0.65),
                        (4.4, 0.45),
                    ):
                        b.lathe(
                            x,
                            front + 0.75,
                            [
                                (r * 0.8, 584.95),
                                (r * 0.75, 584.95 + r * 0.9),
                                (r * 0.3, 584.95 + r * 1.4),
                                (0, 584.95 + r * 1.75),
                            ],
                            W,
                            5,
                            50,
                        )


def vault(b):
    prof = [
        (9.3, 8.42, 587.3),
        (9.32, 8.43, 589.2),
        (9.12, 8.28, 590.5),
        (8.95, 8.08, 591.35),
        (8.6, 7.85, 592.15),
        (8.25, 7.55, 592.9),
        (7.75, 7.15, 593.7),
        (7.15, 6.7, 594.45),
        (6.4, 6.05, 595.2),
        (5.7, 5.35, 595.85),
        (4.85, 4.55, 596.55),
        (3.6, 3.4, 597.25),
        (2.45, 2.4, 597.6),
    ]
    prof = prof if b.lod == 0 else prof[::3] if b.lod == 1 else prof[::4]
    with b.part('dome'):
        b.lod == 2 or b.sweep(
            chamfered(9.32, 8.43, 2.1)[1:] + chamfered(9.32, 8.43, 2.1)[:1],
            [(-0.05, 587.3), (0.45, 587.35), (0.4, 587.62), (0.0, 587.75)],
            'copper',
            tone=-14,
        )
        cut = lambda z: 2.1 - 1.05 * max(0, (z - 588) / 9.6)
        R_ = [[(x, y, z) for x, y in chamfered(X, Y, min(cut(z), Y * 0.75))] for X, Y, z in prof]
        b.rings(R_, 'copper', 22, cap1='copper')
        if b.lod == 0:
            for i in range(8):  # gilded ribs along the eight edges
                b.seam(
                    [r[i] for r in R_],
                    0.26,
                    0.14,
                    'gold',
                    lambda p: (p[0], p[1], max(0.2, (p[2] - 588) * 0.9)),
                    sink=0.09,
                )
            for i in (0, 2, 4, 6):  # the gilded ornaments up the bevels
                for j in range(1, len(R_) - 2):
                    m = [(R_[j][i][k] + R_[j][(i + 1) % 8][k]) / 2 for k in range(3)]
                    b.ball(m[0], m[1], m[2], 0.26, 'gold', 5)
    for turn, d in ((0, 6.0), (90, 6.3), (180, 6.0), (270, 6.3)):
        with b.part('louvred dormers'), b.at(turn=turn):
            louvre(b, d)
    lantern(b)


def louvre(b, d):
    """The little louvred dormer half way up each side."""
    if b.lod == 2:
        return
    y, w, z = -d - 1.35, 1.7, 592.6
    b.wall(
        (-w / 2, y),
        (w / 2, y),
        z,
        594.4,
        'copper-brown',
        [O(w / 2, z + 0.25, 0.95, 2.0, 'arch', 0.15, 'dark')],
        [(w / 2 + w / 2 * math.cos(math.pi * i / 6), 594.4 + 0.6 * math.sin(math.pi * i / 6)) for i in range(1, 6)],
    )
    for s in (-1, 1):
        q = [(s * w / 2, y, z), (s * w / 2, y + 3.2, z), (s * w / 2, y + 3.2, 594.86), (s * w / 2, y, 594.86)]
        b.face(q if s > 0 else q[::-1], 'copper')
    e = w / 2 + 0.2
    arc = [(-e * math.cos(math.pi * i / 6), 594.45 + 0.75 * math.sin(math.pi * i / 6)) for i in range(7)]
    for (x0, z0), (x1, z1) in zip(arc, arc[1:]):
        b.face([(x0, y - 0.25, z0), (x1, y - 0.25, z1), (x1, y + 4.0, z1), (x0, y + 4.0, z0)], 'copper')
        b.face([(x0, y - 0.25, z0 - 0.16), (x1, y - 0.25, z1 - 0.16), (x1, y - 0.25, z1), (x0, y - 0.25, z0)], 'gold')
        b.face(
            [(x0, y - 0.25, z0 - 0.16), (x0, y + 0.5, z0 - 0.16), (x1, y + 0.5, z1 - 0.16), (x1, y - 0.25, z1 - 0.16)],
            'copper',
            tone=-20,
        )
    for x in (-e, e):
        q = [(x, y - 0.25, 594.29), (x, y + 2.4, 594.29), (x, y + 2.4, 594.45), (x, y - 0.25, 594.45)]
        b.face(q if x > 0 else q[::-1], 'gold')
    b.finial(0, y - 0.05, 595.15, 0.5)


def lantern(b):
    with b.part('lantern'):
        if b.lod == 2:
            b.lathe(0, 0, [(2.2, 597.5), (1.6, 598), (1.6, 601), (2.4, 601.5), (0, 603.9)], 'copper', 16)
            b.box(-0.7, -0.15, 603.7, 0.7, 0.15, 606.1, 'gold')
            return
        oct_ = lambda r: circle(0, 0, r / math.cos(math.pi / 8), 8, math.pi / 8)
        b.prism(oct_(2.55), 597.4, 597.85, 'copper-brown')
        b.rail([(x, y) for x, y in oct_(2.45)], 597.85, 0.95, 'copper-brown', closed=True, step=0.9)
        p = oct_(1.55)
        for i in range(8):
            b.wall(
                p[i],
                p[(i + 1) % 8],
                597.6,
                601.0,
                'copper-brown',
                [
                    O(
                        math.dist(p[i], p[(i + 1) % 8]) / 2,
                        598.0,
                        0.82,
                        2.25,
                        'arch',
                        0.18,
                        'dark',
                        frame=(0.09, 0.05),
                        frame_mat='gold',
                    )
                ],
            )
        b.sweep(
            p,
            [(-0.05, 600.55), (0.2, 600.65), (0.3, 600.95), (0.7, 601.15), (0.8, 601.5), (-0.05, 601.7)],
            'copper-brown',
            least=0,
        )
        if b.lod == 0:
            b.sweep(p, [(0.68, 601.18), (0.85, 601.22), (0.85, 601.4), (0.7, 601.44)], 'gold')
            for x, y in p:
                b.lathe(x * 1.06, y * 1.06, [(0.13, 597.8), (0.11, 600.7)], 'gold', 6)
        pr = [(1.75, 601.6), (1.72, 602.2), (1.55, 602.75), (1.2, 603.25), (0.7, 603.65), (0.28, 603.8)]
        b.rings(
            [[(x, y, z) for x, y in oct_(r)] for r, z in (pr if b.lod == 0 else pr[::2] + pr[-1:])],
            'copper',
            18,
            cap1='copper',
        )
        b.lathe(
            0,
            0,
            [(0.3, 603.75), (0.12, 603.95), (0.34, 604.15), (0.34, 604.3), (0.12, 604.5), (0.1, 604.75)],
            'gold',
            12,
        )
        b.cross(0, 0, 604.7, 1.5, 1.5, 0.32, 'gold', swiss=True)


def bow(b):
    """The southern front in a bow of five bays: arcade, mezzanine, balcony, columns with arched windows and round ones over them."""
    a0, a1 = -90 - SPAN, -90 + SPAN
    bays = (-34, -17, 0, 17, 34)
    cols = (-42.4, -25.5, -8.5, 8.5, 25.5, 42.4)
    ang = lambda r, d: r * math.radians(d + SPAN)
    path = lambda r, k=None: [
        (
            CX + r * math.cos(math.radians(a0 + (a1 - a0) * i / (k or b.pick(28, 14, 4)))),
            CY + r * math.sin(math.radians(a0 + (a1 - a0) * i / (k or b.pick(28, 14, 4)))),
        )
        for i in range((k or b.pick(28, 14, 4)) + 1)
    ]
    with b.part('bow'):
        r = 26.4
        low = [O(ang(r, d), 538.6, 4.9 if abs(d) < 30 else 4.3, 5.5, 'segment', 1.0, 'dark', rise=1.3) for d in bays]
        mez = [O(ang(r, d) + k * 1.95, 545.8, 1.02, 1.95, 'rect', 0.35) for d in bays for k in (-1, 0, 1)]
        b.bow(CX, CY, r, a0, a1, 537.5, 549.6, R, low + mez, b.pick(1.5, 1.5, 3.0))
        b.lod == 2 or b.sweep(path(r), [(-0.05, 545.05), (0.2, 545.1), (0.22, 545.55), (-0.05, 545.6)], W, closed=False)
        b.sweep(
            path(r), [(-0.05, 549.2), (0.55, 549.35), (0.85, 549.6), (0.85, 549.95), (-1.4, 550.0)], W, closed=False
        )
        if b.lod == 0:
            P, l = b.on_bow(CX, CY, r, a0, a1)
            n = 30
            for i in range(n):
                u = l * (i + 0.5) / n
                b._block(P, u - 0.2, u + 0.2, 548.35, 549.35, 0.55, W)
        b.lod == 2 or b.balustrade(path(27.05, b.pick(20, 10, 6)), 549.95, 1.1, W, closed=False, posts=2.4, gap=0.6)
        ru = 25.35
        win = [
            O(
                ang(ru, d),
                551.1,
                3.2 if abs(d) < 30 else 2.9,
                5.45,
                'arch',
                0.55,
                frame=(0.4, 0.14),
                bars=(3, (0.62,)),
                bar=0.14,
            )
            for d in bays
        ]
        eyes = [O(ang(ru, d), 559.65, 1.3, 1.3, 'round', 0.35, frame=(0.24, 0.12)) for d in bays]
        P = b.bow(CX, CY, ru, a0, a1, 549.6, 563.3, W, win + eyes, b.pick(1.5, 1.5, 3.0))
        b.sweep(path(ru), [(-0.05, 557.75), (0.15, 557.8), (0.17, 558.05), (-0.05, 558.1)], W, closed=False)
        for d in bays:
            u = ang(ru, d)
            if b.lod:
                continue
            for s in (-1, 1):
                b._block(P, u + s * 1.55 - 0.2, u + s * 1.55 + 0.2, 558.9, 561.4, 0.28, W)
            b._block(P, u - 1.8, u + 1.8, 558.75, 559.0, 0.34, W)
            b._block(P, u - 0.32, u + 0.32, 556.4, 558.1, 0.42, W)
            m = 8
            hood = [(u - 1.95 + 3.9 * i / m, 561.4 + 0.95 * math.sin(math.pi * i / m)) for i in range(m + 1)]
            for (s, z), (s2, z2) in zip(hood, hood[1:]):
                b.add(
                    [
                        P(s, z, 0),
                        P(s2, z2, 0),
                        P(s2, z2, 0.5),
                        P(s, z, 0.5),
                        P(s, z - 0.22, 0.5),
                        P(s2, z2 - 0.22, 0.5),
                        P(s, z - 0.22, 0),
                        P(s2, z2 - 0.22, 0),
                    ],
                    [(0, 2, 1), (0, 3, 2), (3, 5, 2), (3, 4, 5), (4, 6, 7), (4, 7, 5)],
                    W,
                )
            for (s, z), k in ((hood[0], 1), (hood[-1], -1)):
                b.face([P(s, z - 0.22, 0), P(s, z - 0.22, 0.5), P(s, z, 0.5), P(s, z, 0)][::k], W)
        for d in cols:
            t = math.radians(-90 + d)
            with b.at(CX + 25.9 * math.cos(t), CY + 25.9 * math.sin(t), turn=d):
                b.lod == 2 or b.box(-0.95, -0.8, 550.0, 0.95, 0.9, 551.7, W)
                b.lod == 2 or b.column(0, 0, 551.7, 563.2, 0.68, W, 'corinthian', 12)
        # entablature with the coats of arms, attic with six figures, roof
        b.sweep(
            path(ru),
            [(-0.3, 563.1), (1.15, 563.12), (2.05, 566.3), (-0.4, 566.45)]
            if b.lod == 2
            else [
                (-0.3, 563.1),
                (1.15, 563.12),
                (1.18, 563.75),
                (1.3, 563.8),
                (1.3, 564.0),
                (1.15, 564.05),
                (1.12, 565.05),
                (1.35, 565.3),
                (1.95, 565.55),
                (2.1, 566.15),
                (2.05, 566.3),
                (-0.4, 566.45),
            ],
            W,
            closed=False,
        )
        if b.lod == 0:
            P2, l2 = b.on_bow(CX, CY, ru + 1.12, a0, a1)
            for i in range(17):
                u = l2 * (i + 0.5) / 17
                b.face(
                    [
                        P2(u + 0.42 * math.cos(6.283 * k / 8), 564.55 + 0.42 * math.sin(6.283 * k / 8), 0.1)
                        for k in range(8)
                    ],
                    ('red', 'window-frame', 'gold', 'blue-roof')[i % 4],
                    tone=-10,
                )
            for i in range(64):
                u = l2 * (i + 0.5) / 64
                b._block(P2, u - 0.13, u + 0.13, 565.08, 565.36, 0.55, W)
        b.lod == 2 or b.sweep(
            path(24.95),
            [
                (0.0, 566.3),
                (0.45, 566.4),
                (0.45, 566.75),
                (0.3, 566.8),
                (0.3, 568.1),
                (0.45, 568.2),
                (0.45, 568.5),
                (-0.35, 568.52),
                (-0.35, 566.3),
            ],
            W,
            closed=False,
        )
        for d in (-42.4, -25.5, -8.5, 8.5, 25.5, 42.4):
            t = math.radians(-90 + d)
            with b.at(CX + 25.15 * math.cos(t), CY + 25.15 * math.sin(t), turn=d):
                b.lod == 2 or b.box(-0.6, -0.6, 566.35, 0.6, 0.6, 568.75, W)
                b.statue(0, 0, 568.75, 3.15, W, 180, arms=1)
        for x in (-13.3, 13.3) if b.lod < 2 else ():
            b.box(x - 0.6, -26.3, 566.5, x + 0.6, -25.0, 569.05, 'zinc')
        ring = path(24.7)
        deck = ring + [(18.3, -32.8), (18.3, -25.3), (14, -23.5), (-14, -23.5), (-18.3, -25.3), (-18.3, -32.8)]
        if b.lod == 2:
            b.prism([(q[0], q[1]) for q in deck], 564.4, 566.9, W, top='gravel')
            return
        b.prism(deck, 564.6, 566.9, W, top='gravel')
        skin = [(x, y) for x, y in path(24.2)]
        back = [(x, y) for x, y in path(21.6)]
        for (p, q), (r0, r1) in zip(zip(skin, skin[1:]), zip(back, back[1:])):
            b.face([(*p, 566.98), (*q, 566.98), (*r1, 567.12), (*r0, 567.12)], 'glass')


def tower(b):
    """One of the two towers at the southern corners."""
    x0, x1, y0, y1 = 18.2, 28.3, -34.2, -25.1
    mx, my = 23.4, -29.65
    p = rect(x0, y0, x1, y1)
    with b.part('tower'):
        for i in range(4):
            a, c = p[i], p[(i + 1) % 4]
            m = math.dist(a, c) / 2 + (0.15 if i == 0 else 0)
            out = i in (0, 1)
            hall = [O(m, 538.6, 3.9, 5.35, 'segment', 0.9, 'dark', rise=1.4)] if i in (0, 1) else []
            pair = [
                O(m - 0.95, 545.8, 1.05, 1.95, 'arch' if i == 1 else 'rect', 0.35),
                O(m + 0.95, 545.8, 1.05, 1.95, 'arch' if i == 1 else 'rect', 0.35),
            ]
            b.lod == 2 or b.wall(a, c, 537.5, 549.6, R, hall + pair if out else [])
            mid = [
                twin(m, 551.1, 2.45, 3.35, 1.0, 3.2, gap=0.28, shape='rect', depth=0.4, plate=0.15, frame=(0.3, 0.16)),
                twin(
                    m, 558.15, 2.3, 3.0, 0.95, 2.85, gap=0.26, shape='rect', depth=0.38, plate=0.14, frame=(0.25, 0.12)
                ),
            ]
            top = [O(m + k * 1.62, 568.75, 1.12, 3.35, 'arch', 0.4, frame=(0.2, 0.08)) for k in (-1, 0, 1)]
            b.wall(a, c, 549.6 if b.lod < 2 else 537.5, 574.4, W, (mid if out else []) + top)
            l = math.dist(a, c)
            if b.lod == 0:
                for u0, u1 in ((-0.06, 1.55), (l - 1.55, l + 0.06)):
                    b.block(a, c, u0, u1, 550.0, 562.6, 0.1, R)
                    b.block(a, c, u0, u1, 566.6, 572.9, 0.1, W)
            if out and b.lod < 2:
                for z, w, h in ((555.0, 4.6, 1.0), (561.65, 4.1, 0.9)):  # heads of the windows with their crests
                    b.block(a, c, m - w / 2, m + w / 2, z, z + 0.3, 0.6, W)
                    if b.lod == 0:
                        P, _ = b.on_wall(a, c)
                        s = [
                            (m - w * 0.38, z + 0.28),
                            (m + w * 0.38, z + 0.28),
                            (m + w * 0.24, z + 0.3 + h * 0.75),
                            (m, z + 0.3 + h),
                            (m - w * 0.24, z + 0.3 + h * 0.75),
                        ]
                        b.face([P(u, zz, 0.3) for u, zz in s], W)
                        [
                            b.add(
                                [P(*s[k], 0), P(*s[(k + 1) % 5], 0), P(*s[(k + 1) % 5], 0.3), P(*s[k], 0.3)],
                                [(0, 1, 2), (0, 2, 3)],
                                W,
                            )
                            for k in range(1, 5)
                        ]
                b.block(a, c, m - 3.0, m + 3.0, 549.35, 549.9, 1.15, W)
                P, _ = b.on_wall(a, c)
                q = [P(m - 2.9, 0, 0.1), P(m - 2.9, 0, 1.0), P(m + 2.9, 0, 1.0), P(m + 2.9, 0, 0.1)]
                b.balustrade([v[:2] for v in q], 549.9, 1.05, W, closed=False, posts=2.0, gap=0.6)
                if b.lod == 0:
                    for k in (-2.4, -0.8, 0.8, 2.4):
                        b.block(a, c, m + k - 0.22, m + k + 0.22, 548.2, 549.4, 0.75, W)
        b.band(p, 549.55, 550.0, 0.24, W)
        for z0, z1, o in ((545.05, 545.55, 0.18), (557.75, 558.05, 0.15), (568.2, 568.5, 0.14)) if b.lod < 2 else ():
            b.band(p, z0, z1, o, W)
        b.lod == 2 or b.sweep(
            p,
            [
                (-0.05, 562.8),
                (0.18, 562.9),
                (0.2, 563.6),
                (0.08, 563.7),
                (0.08, 564.9),
                (0.35, 565.2),
                (0.72, 565.5),
                (0.8, 566.15),
                (-0.05, 566.35),
            ],
            W,
        )
        b.band(p, 572.95, 573.25, 0.14, W)
        if b.lod == 2:
            b.prism(offset(p, 0.95), 574.3, 575.2, W, bottom=True)
        else:
            b.cornice(p, 575.2, 1.12, 1.25, W, dentils=0.72)
            b.flat(p, 575.22, W)
        b.prism(offset(p, -0.25), 575.0, 576.2 if b.lod < 2 else 576.5, W)
        b.lod == 2 or b.sweep(
            offset(p, -0.25), [(-0.05, 576.0), (0.25, 576.1), (0.25, 576.5), (-0.6, 576.55)], W, least=0
        )
        prof = [
            (4.62, 4.15, 576.4),
            (4.6, 4.15, 578.5),
            (4.4, 4.0, 579.3),
            (4.1, 3.72, 579.85),
            (3.72, 3.38, 580.35),
            (3.3, 3.0, 580.8),
            (2.7, 2.45, 581.25),
            (2.0, 1.85, 581.7),
            (1.0, 0.95, 582.2),
            (0.4, 0.4, 582.55),
        ]
        prof = prof if b.lod == 0 else prof[::3] if b.lod == 1 else [prof[0], prof[3], prof[7]]
        ring = [
            [
                (mx + x, my + y, z)
                for x, y in (chamfered(X, Y, Y * 0.3) if b.lod < 2 else rect(-X * 0.96, -Y * 0.96, X * 0.96, Y * 0.96))
            ]
            for X, Y, z in prof
        ]
        b.rings(ring, 'copper', 22, cap1='copper')
        if b.lod < 2:
            for sx in (-1, 1):
                for sy in (-1, 1):
                    b.lathe(
                        mx + sx * 4.35,
                        my + sy * 3.95,
                        [(0.5, 576.4), (0.55, 577.2), (0.4, 577.9), (0, 578.3)],
                        'bronze',
                        8,
                        60,
                    )
        b.lathe(
            mx,
            my,
            [
                (0.45, 582.4),
                (0.2, 582.85),
                (0.5, 583.35),
                (0.5, 583.6),
                (0.15, 583.95),
                (0.1, 584.6),
                (0.07, 588),
                (0.04, 589.9),
                (0, 590.05),
            ],
            'copper-brown',
            10,
        )
    # the wall between tower and roof
    b.lod == 2 or b.box(13.95, -25.9, 561.5, 18.5, -25.2, 567.0, W)


def links(b, west):
    if b.lod == 2:
        with b.part('links'):
            x = 41.0 if not west else 39.6
            b.box(26, -15.05, 549, x, -7.75, 557.8, W, top='slate', bottom=True)
            b.box(30, 11.8, 549, x + 1.8, 16.5, 557, W, bottom=True)
        return
    """The arcades to the east and west wings: open towards the square, roofed towards the terrace."""
    with b.part('links'):
        # towards the square: big arches below, a loggia over them, a flat top behind parapets
        (x0, y0), (x1, y1) = ((30.0, 16.85), (43.6, 16.05)) if not west else ((30.0, 16.75), (41.5, 16.1))
        d = 4.75
        l = math.dist((x0, y0), (x1, y1))
        n = 3
        m = 5 if west else 6

        def side(a, c, shade=0):
            b.wall(a, c, 541.4, 550.0, R, [O(u, 541.4, 3.0, 5.6, 'arch', 0.55, None) for u in spread(n, 0.3, l - 0.3)])
            b.wall(
                a, c, 550.0, 556.1, W, [O(u, 551.15, 1.35, 3.9, 'arch', 0.55, None) for u in spread(m, 0.7, l - 0.7)]
            )
            b.band([a, c], 549.7, 550.05, 0.22, W, closed=False)
            b.band([a, c], 550.95, 551.15, 0.12, W, closed=False)
            b.sweep(
                [a, c], [(-0.05, 555.5), (0.2, 555.6), (0.5, 555.85), (0.55, 556.1), (-0.05, 556.2)], W, closed=False
            )

        u = ((x1 - x0) / l, (y1 - y0) / l)
        o = (u[1], -u[0])
        back = lambda p, k: (p[0] + o[0] * k, p[1] + o[1] * k)
        a, c = (x0, y0), (x1, y1)
        side(c, a)
        side(back(a, d), back(c, d))
        inner = lambda k, z0, z1: b.prism([back(a, k), back(a, k + 0.02), back(c, k + 0.02), back(c, k)], z0, z1, W)
        for k, f in ((0.55, 1), (d - 0.55, -1)):  # the walls' inner faces
            p, q = back(a, k), back(c, k)
            p, q = (p, q) if f > 0 else (q, p)
            b.wall(
                p,
                q,
                541.4,
                549.6,
                W,
                [O(v, 541.4, 3.0, 5.6, 'arch', 0, None) for v in spread(n, 0.3, l - 0.3)],
                tone=-8,
            )
            b.wall(
                p,
                q,
                550.0,
                555.7,
                W,
                [O(v, 551.15, 1.35, 3.9, 'arch', 0, None) for v in spread(m, 0.7, l - 0.7)],
                tone=-8,
            )
        for p, k in ((c, 0), (c, d - 0.55)):
            q0, q1 = back(p, k), back(p, k + 0.55)
            b.wall(q1, q0, 541.4, 555.7, W)
        deck = [back(a, 0.02), back(a, d - 0.02), back(c, d - 0.02), back(c, 0.02)]
        b.prism(deck, 549.5, 550.0, W, bottom=True)
        b.prism(deck, 555.6, 556.12, W, top='gravel', bottom=True)
        for k in (0.35, d - 0.35):
            b.balustrade([back(a, k)[:2], back(c, k)[:2]], 556.1, 1.0, W, closed=False, posts=2.6, gap=0.6)
        # towards the terrace: two storeys over a passage, a slate roof with dormers
        x2 = 41.0 if not west else 39.6
        ya, yb = -15.05, -7.75
        f0 = 538
        arch = lambda x: O(x, f0, 4.4, 10.6, 'arch', 0.6, None)
        for a, c, y in (((26.0, ya), (x2, ya), ya), ((x2, yb), (26.0, yb), yb)):
            l2 = x2 - 26.0
            mid = 34.6 - 26.0 if y == ya else x2 - 34.6
            b.wall(a, c, f0, 549.7, R, [arch(mid)])
            b.wall(a, c, 549.7, 555.8, W, [O(v, 551.15, 1.05, 2.9, 'arch', 0.25) for v in spread(7, 0.4, l2 - 0.4)])
            b.band([a, c], 549.55, 550.0, 0.24, W, closed=False)
            b.cornice([a, c], 556.1, 0.6, 0.7, W, closed=False, dentils=0.8)
        for s in (-1, 1):
            q = [
                (34.6 + s * 2.2, ya + 0.6, f0),
                (34.6 + s * 2.2, yb - 0.6, f0),
                (34.6 + s * 2.2, yb - 0.6, 546.4),
                (34.6 + s * 2.2, ya + 0.6, 546.4),
            ]
            b.face(q if s < 0 else q[::-1], R, tone=-12)
        vault = [(34.6 + 2.2 * math.cos(math.pi * i / 8), 546.4 + 2.2 * math.sin(math.pi * i / 8)) for i in range(9)]
        for (p, z), (q, z1) in zip(vault, vault[1:]):
            b.face([(p, ya + 0.6, z), (q, ya + 0.6, z1), (q, yb - 0.6, z1), (p, yb - 0.6, z)], W, tone=-12)
        b.wall((x2, ya), (x2, yb), f0, 555.8, R)
        b.box(26.0, ya - 0.05, 555.7, x2 + 0.05, yb + 0.05, 557.05, W)
        b.roof(rect(26.0, ya - 0.05, x2 + 0.05, yb + 0.05), 557.05, [22.5, 90, 22.5, 90], 'slate')
        if b.lod == 0:
            for x in (29.4, 32.9, 36.4):
                b.dormer(x, ya + 0.75, 180, 557.2, 1.05, 1.0, 1.7, W, 'zinc', 'flat', bars=None)
