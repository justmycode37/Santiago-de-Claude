"""St. Peter, Zürich: the baroque preaching hall of 1705/06 beside the medieval tower with its four dials of 8.7 m and the shingled spire.

Measured: swissSURFACE3D 2024 (roofs, tower, spire, dormers, canopies to about 5 cm), swissBUILDINGS3D 3.0, SWISSIMAGE 2025. The tower stands 3.1 degrees out of
the line of the nave. Windows, doors, dials and vane were read off photos from solved standpoints (views/st-peter-zuerich.json has addresses, authors, licences).
Not seen: the west wall (the scan shows no window recess in it), the south face of the south annex, the foot of the tower behind the houses on its east side. The
south windows stand opposite the northern ones, as their recesses in the scan do. The painted stone joints and hexagonal panes are left out.
Frame: x = 0 the middle of the plot, x along the nave to the tower (east), y towards St. Peterhofstatt (north)."""

import math
import numpy as np
from kit.build import Opening, offset, rect

IGNORE = []
S, W, R, C = 'molasse', 'plaster', 'tile-brown', 'copper'
FOOT, X0, X1, YS, YN = 411.8, -20.87, 13.0, -9.66, 11.05
RIDGE, HIP, XH = (0.6, 439.2), 433.3, -15.0  # ridge, foot of the western half hip, where the ridge ends
SIDE = {-1: [(-5.95, 433.3), (-8.5, 431.4), (-10.6, 430.05)], 1: [(7.15, 433.3), (9.5, 431.5), (11.95, 430.05)]}
RX0, RX1 = -21.55, 13.65


class Oval(Opening):
    """A round opening drawn out upwards by k."""

    def __init__(s, u, z, w, k, *a, **q):
        super().__init__(u, z - w / 2, w, w, 'round', *a, **q)
        s.k, s.c = k, z

    def outline(s, *a, **q):
        return [(u, s.c + (z - s.c) * s.k) for u, z in super().outline(*a, **q)]


def O(*a, **k):
    return Opening(*a, **k)


def build(b):
    nave(b)
    roof(b)
    annexes(b)
    stair(b)
    tower(b)
    for s, x0, x1, y1, posts in (
        (1, 7.3, 11.05, 14.4, 'ew'),
        (1, -7.0, -2.8, 15.15, 'e'),
        (-1, 6.45, 10.8, -13.35, 'ew'),
        (-1, -7.0, -2.8, -14.25, 'e'),
    ):
        canopy(b, s, x0, x1, y1, posts)


def tall(b, u, z=426.15, h=3.45):
    """The high window: a splayed reveal in a flat surround, the narrower pane in its back."""
    if b.lod == 2:
        return O(u, z, 1.3, h, 'arch', 0.0)
    if b.lod == 1:
        return O(u, z, 1.2, h, 'arch', 0.4)
    return O(
        u,
        z,
        1.45,
        h,
        'arch',
        0.55,
        frame=(0.24, 0.05),
        frame_mat=S,
        sill=(0.4, 0.14, 0.26),
        lights=[O(u, z + 0.12, 1.0, h - 0.4, 'arch', 0.12)],
        plate=0.42,
    )


def eye(b, u, z=422.95):
    if b.lod == 2:
        return Oval(u, z, 1.1, 1.25, 0.0)
    if b.lod == 1:
        return Oval(u, z, 1.1, 1.25, 0.4)
    return Oval(
        u, z, 1.35, 1.3, 0.55, frame=(0.24, 0.05), frame_mat=S, lights=[Oval(u, z, 0.98, 1.28, 0.12)], plate=0.42
    )


# --- the nave


def nave(b):
    with b.part('nave'):
        for s in (-1, 1):
            y = YS if s < 0 else YN
            a, c = ((X0, y), (X1, y)) if s < 0 else ((X1, y), (X0, y))
            u = lambda x: abs(x - a[0])
            door = 8.65 if s < 0 else 9.1
            far = [8.96, 5.5, 2.0, -1.47, -4.92, -17.75]
            ops = [tall(b, u(x)) for x in far] + [eye(b, u(x)) for x in (5.45, 1.98, -1.45, -17.75)]
            if b.lod < 2:
                ops += [O(u(x), 420.05, 1.85, 3.0, 'arch', 0.45, 'door', foot=False) for x in (door, -4.9)]
            b.wall(a, c, FOOT, 429.95, W, ops)
            if b.lod == 0:
                for p, q in ((0, 0.85), (abs(X1 - X0) - 0.85, abs(X1 - X0) + 0.03)):
                    b.block(a, c, p, q, FOOT, 429.8, 0.05, S)
                b.sweep(
                    [a, c],
                    [(-0.05, 429.3), (0.05, 429.3), (0.12, 429.5), (0.42, 429.72), (0.42, 429.8), (-0.05, 429.8)],
                    W,
                    closed=False,
                )
        prof = lambda s: [(y, z - 0.18) for y, z in SIDE[s]]
        a, c = (X0, YN), (X0, YS)
        g = [(YN - y, z) for y, z in prof(-1)[1::-1]] + [(YN - y, z) for y, z in prof(1)[:2]]
        b.wall(a, c, FOOT, 430.35, W, [], gable=g)
        for y0, y1, s in ((YS, -4.4, -1), (4.4, YN, 1)):  # the east wall beside the tower
            z = lambda y, s=s: float(np.interp(y, *zip(*sorted(SIDE[s] + [RIDGE])))) - 0.18
            pts = sorted({y0, y1, *[y for y, _ in SIDE[s] if y0 < y < y1]})
            b.face([(X1, y0, FOOT), (X1, y1, FOOT)] + [(X1, y, z(y)) for y in pts[::-1]], W)
        if b.lod == 0:  # Lavater's gravestone
            b.box(-0.6, YN - 0.05, 419, 0.45, YN + 0.28, 420.95, S)
            b.hull(
                [
                    (x, y, z)
                    for y in (YN - 0.06, YN + 0.36)
                    for x, z in ((-0.7, 420.93), (0.55, 420.93), (0.55, 421.1), (-0.7, 421.1), (-0.075, 421.28))
                ],
                S,
            )


def roof(b):
    e = 0.27
    low = lambda p: (p[0], p[1] - e)
    with b.part('roof'):
        for s in (-1, 1):
            p = SIDE[s]
            f = lambda q: b.face(q if s < 0 else q[::-1], R)
            for (y, z), (v, w) in zip(p, p[1:]):
                f([(RX0, v, w), (RX1, v, w), (RX1, y, z), (RX0, y, z)])
            f([(RX0, *p[0]), (RX1, *p[0]), (RX1, *RIDGE), (XH, *RIDGE)])
            (y, z), wall = p[-1], YS if s < 0 else YN
            f([(RX0, y, z - e), (RX1, y, z - e), (RX1, y, z), (RX0, y, z)])
            f([(RX0, wall, z - e), (RX1, wall, z - e), (RX1, y, z - e), (RX0, y, z - e)])
            for x, xw, k in ((RX0, X0, -1), (RX1, X1, 1)):  # the verges
                q = p + ([] if k < 0 else [RIDGE])
                q = sorted(q, key=lambda t: t[0] * s) if k > 0 else p
                flip = (s > 0) != (k > 0)
                for m, n in zip(q, q[1:]):
                    r = [(x, *low(m)), (x, *low(n)), (x, *n), (x, *m)]
                    d = [(xw, *low(m)), (xw, *low(n)), (x, *low(n)), (x, *low(m))]
                    out = (m[0] < n[0]) == (k > 0)
                    b.face(r if out else r[::-1], R)
                    b.face(d if out else d[::-1], R)
        (y0, z), (y1, _) = SIDE[-1][0], SIDE[1][0]
        b.face([(RX0, y1, z), (RX0, y0, z), (XH, *RIDGE)], R)
        b.face([(RX0, y1, z - e), (RX0, y0, z - e), (RX0, y0, z), (RX0, y1, z)], R)
        b.face([(X0, y1, z - e), (X0, y0, z - e), (RX0, y0, z - e), (RX0, y1, z - e)], R)
        if b.lod < 2:
            for x in (-10.9, -3.2, 5.8):
                dormer(b, x, RIDGE[0], -5.75, 5.0, 2.5, 0, 435.1, 437.0)
                dormer(b, x, RIDGE[0], 5.75, 5.0, 2.5, 0, 435.05, 437.0)
            for y in (-1.25, 2.55):
                dormer(b, XH, y, -5.4, 4.65, 3.1, 1, 435.15, 436.4)
        if b.lod == 0:
            b.lathe(
                XH,
                RIDGE[0],
                [(0.12, 439.0), (0.05, 439.5), (0.04, 440.7), (0.16, 440.85), (0.13, 441.0), (0, 441.05)],
                C,
                8,
            )


def dormer(b, x, y, tip, face, back, along, z0, z1):
    """A low shed dormer: the edge of its roof lies `tip` from the ridge, its window wall `face`, it runs into the roof `back` from the ridge."""
    s = math.copysign(1, tip)
    P = (lambda u, d, z: (x + u, y + s * d, z)) if not along else (lambda u, d, z: (x + s * d, y + u, z))
    t = abs(tip)
    b.hull(
        [P(u, d, z) for u in (-0.85, 0.85) for d, z in ((t, z0), (t, z0 - 0.14), (back, z1 + 0.02), (back, z1 - 0.3))],
        R,
    )
    b.hull(
        [
            P(u, d, z)
            for u in (-0.66, 0.66)
            for d, z in ((face, z0 - 1.6), (face, z0 + 0.02), (back + 0.6, z1 - 0.7), (back + 0.6, z1 - 1.6))
        ],
        'wood-dark',
    )
    if b.lod == 0:
        b.hull(
            [P(u, d, z) for u in (-0.42, 0.42) for d in (face - 0.1, face + 0.03) for z in (z0 - 0.62, z0 - 0.12)],
            'glass',
        )


# --- the gabled annex on the north, the hipped one on the south, the stair by the tower


def annexes(b):
    with b.part('north annex'):
        x0, x1, y = -13.95, -7.05, 15.15
        m = (x0 + x1) / 2
        l = x1 - x0
        peak = 430.75
        sh = 428.05
        b.wall(
            (x1, y),
            (x0, y),
            FOOT,
            sh,
            W,
            [tall(b, l / 2, 425.75, 3.15), eye(b, l / 2, 422.6)] if b.lod < 2 else [],
            gable=[(l, sh + 0.02), (l / 2, peak)],
        )
        b.wall(
            (x1, YN),
            (x1, y),
            FOOT,
            427.3,
            W,
            [O(3.2, 419.9, 1.25, 2.75, 'arch', 0.35, 'door', frame=(0.2, 0.05), frame_mat=S, foot=True)]
            if b.lod == 0
            else [],
        )
        b.wall((x0, y), (x0, YN), FOOT, 427.3, W)
        for s in (-1, 1):  # roof, and the gable standing above it
            t = y - 0.65
            q = [(m, 10.4, 429.95), (m, t, 429.95), (m + s * 3.95, t, 427.1), (m + s * 3.95, 10.4, 427.1)]
            b.face(q if s < 0 else q[::-1], R)
            u = [
                (m + s * 3.95, 10.4, 426.9),
                (m + s * 3.95, t, 426.9),
                (m + s * 3.95, t, 427.1),
                (m + s * 3.95, 10.4, 427.1),
            ]
            b.face(u if s > 0 else u[::-1], R)
            u = [
                (m + s * 3.95, 10.4, 426.9),
                (m + s * 3.95, t, 426.9),
                (m + s * 3.4, t, 426.9),
                (m + s * 3.4, 10.4, 426.9),
            ]
            b.face(u if s < 0 else u[::-1], R)
            b.hull(
                [
                    (m + s * a, v, z)
                    for v in (y - 0.75, y + 0.08)
                    for a, z in ((0, peak - 0.1), (0, peak + 0.1), (3.6, sh - 0.1), (3.6, sh + 0.1))
                ],
                S,
            )
        b.face(
            [(x0, y - 0.7, 427.25), (x1, y - 0.7, 427.25), (x1, y - 0.7, sh), (m, y - 0.7, peak), (x0, y - 0.7, sh)], W
        )
        if b.lod == 0:
            for x, z in ((m, peak), (x0 + 0.1, sh), (x1 - 0.1, sh)):
                b.lathe(
                    x,
                    y - 0.2,
                    [(0.16, z - 0.05), (0.1, z + 0.12), (0.2, z + 0.32), (0.12, z + 0.5), (0, z + 0.55)],
                    S,
                    8,
                )
            for p, q in ((0, 0.75), (l - 0.75, l)):
                b.block((x1, y), (x0, y), p, q, FOOT, 427.7, 0.05, S)
    with b.part('south annex'):
        x0, x1, y = -14.0, -7.0, -13.75
        b.wall((x0, YS), (x0, y), FOOT, 427.3, W)
        b.wall((x0, y), (x1, y), FOOT, 427.0, W, [eye(b, 3.5)] if b.lod < 2 else [])
        b.wall(
            (x1, y),
            (x1, YS),
            FOOT,
            427.3,
            W,
            [O(0.9, 419.9, 1.25, 2.75, 'arch', 0.35, 'door', frame=(0.2, 0.05), frame_mat=S, foot=True)]
            if b.lod == 0
            else [],
        )
        m = -10.5
        e = [(-14.4, -9.4, 427.4), (-14.4, -14.25, 427.0), (-6.5, -14.25, 427.0), (-6.5, -9.4, 427.4)]
        top = [(m, -10.2, 429.95), (m, -9.4, 429.95)]
        for q in ((e[0], e[1], top[0], top[1]), (e[1], e[2], top[0]), (e[2], e[3], top[1], top[0])):
            (b.face([q[0], q[1], q[2]], R), b.face([q[0], q[2], q[3]], R)) if len(q) == 4 else b.face(q, R)
        for p, q in zip(e, e[1:]):
            b.face([(*p[:2], p[2] - 0.22), (*q[:2], q[2] - 0.22), q, p], R)

        for (p, q), k in zip(zip(e, e[1:]), ((0.45, 0), (0, 0.55), (-0.55, 0))):
            b.face(
                [
                    (p[0] + k[0], p[1] + k[1], p[2] - 0.22),
                    (q[0] + k[0], q[1] + k[1], q[2] - 0.22),
                    (*q[:2], q[2] - 0.22),
                    (*p[:2], p[2] - 0.22),
                ],
                R,
            )


def stair(b):
    with b.part('stair'):
        x1, y, yt = 18.7, 7.25, 4.3
        g = lambda v: 435.55 - 0.757 * (v - 4.55)
        a, c = (x1, y), (X1 - 0.1, y)
        ops = (
            [O(1.55, 430.2, 0.75, 1.0, 'rect', 0.2), O(4.6, 419.9, 1.3, 2.2, 'rect', 0.25, 'door', foot=True)]
            if b.lod == 0
            else []
        )
        b.wall(a, c, FOOT, g(y) - 0.15, S, ops)
        b.face([(x1, yt, FOOT), (x1, y, FOOT), (x1, y, g(y) - 0.15), (x1, yt, g(yt) - 0.15)], S)
        p, q = (X1, x1 + 0.2), (yt, 7.8)
        b.face([(p[0], q[1], g(q[1])), (p[0], q[0], g(q[0])), (p[1], q[0], g(q[0])), (p[1], q[1], g(q[1]))], R)
        b.face(
            [(p[1], q[0], g(q[0]) - 0.2), (p[1], q[1], g(q[1]) - 0.2), (p[1], q[1], g(q[1])), (p[1], q[0], g(q[0]))], R
        )
        b.face(
            [(p[1], q[1], g(q[1]) - 0.2), (p[0], q[1], g(q[1]) - 0.2), (p[0], q[1], g(q[1])), (p[1], q[1], g(q[1]))], R
        )
        b.face(
            [(p[0], y, g(y) - 0.2), (p[1], y, g(y) - 0.2), (p[1], q[1], g(q[1]) - 0.2), (p[0], q[1], g(q[1]) - 0.2)][
                ::-1
            ],
            R,
        )


# --- the copper canopies on their columns


def canopy(b, s, x0, x1, y1, posts):
    yw = YN if s > 0 else YS
    z0, z1 = 424.0, 424.32
    rise = (
        [(0, 0), (0.42, 0.12), (0.8, 0.52), (1.15, 0.85), (1.6, 1.05)]
        if b.lod == 0
        else [(0, 0), (0.6, 0.3), (1.4, 1.0)]
    )
    yw -= s * 0.05
    d = abs(y1 - yw)
    P = lambda x, v: (x, yw + s * v)
    with b.part('canopy'):
        plan = lambda q: [P(x0 + q, 0), P(x1 - q, 0), P(x1 - q, d - q), P(x0 + q, d - q)][::s]
        b.rings([[(*p, z0) for p in plan(0)], [(*p, z1) for p in plan(0)]], W, cap0=W) if b.lod < 2 else None
        b.rings([[(*p, z1 + z) for p in plan(q)] for q, z in rise], C, 40, cap1=C) if b.lod < 2 else b.hull(
            [(*p, z) for q, z in ((0, z0), (1.0, z1 + 0.9)) for p in plan(q)], C
        )
        if b.lod == 2:
            return
        m = {(1, 2): 9.1, (-1, 2): 8.65}.get((s, len(posts)), -4.9)
        q = sorted((yw - s * 0.2, y1 - s * 0.1))
        b.box(x0 + 0.1, q[0], 418.8, x1 - 0.1, q[1], 420.02, 'paving')
        for x in ([x1 - 0.5] if 'e' in posts else []) + ([x0 + 0.5] if 'w' in posts else []):
            post(b, x, y1 - s * 0.5)
        for k in (-1, 1):
            post(b, m + k * 1.42, yw + s * 0.3)
        if b.lod == 0:  # the beam over the wall columns, the arch round the door
            q = sorted((yw - s * 0.12, yw + s * 0.7))
            b.box(m - 1.8, q[0], 423.58, m + 1.8, q[1], 424.05, S, bottom=True)
            yw += s * 0.05
            a, c = ((m - 1.1, yw), (m + 1.1, yw)) if s < 0 else ((m + 1.1, yw), (m - 1.1, yw))
            Q, _ = b.on_wall(a, c)
            o = O(1.1, 420.05, 1.85, 3.0, 'arch')
            i, t = o.outline()[1:], o.outline(0.26, drop=0)[1:]
            i, t = i + [o.outline()[0]], t + [o.outline(0.26, drop=0)[0]]
            for j in range(len(i) - 1):
                b.face([Q(*t[j], 0.1), Q(*t[j + 1], 0.1), Q(*i[j + 1], 0.1), Q(*i[j], 0.1)], S)
                b.face([Q(*i[j], 0.1), Q(*i[j + 1], 0.1), Q(*i[j + 1], 0), Q(*i[j], 0)], S)
                b.face([Q(*t[j + 1], 0.1), Q(*t[j], 0.1), Q(*t[j], 0), Q(*t[j + 1], 0)], S)


def post(b, x, y):
    b.box(x - 0.31, y - 0.31, 418.7, x + 0.31, y + 0.31, 421.15, S)
    b.column(x, y, 421.15, 423.62, 0.21, S, 'doric', 10)
    b.box(x - 0.23, y - 0.23, 423.6, x + 0.23, y + 0.23, 424.04, S)


# --- the tower

ZC, RO, RI = 450.6, 4.35, 2.92
NUM = 'I II III IIII V VI VII VIII IX X XI XII'.split()
LOW = [
    (455.3, 7.24, 5.12),
    (456, 6.42, 4.62),
    (457, 5.62, 4.12),
    (458, 4.97, 3.75),
    (459, 4.4, 3.42),
    (460, 3.88, 3.18),
    (461, 3.4, 2.98),
    (462, 2.97, 2.78),
    (463, 2.66, 2.6),
    (464, 2.42, 2.4),
    (466, 2.02, 2.02),
    (468, 1.62, 1.62),
    (471, 1.13, 1.13),
    (474, 0.68, 0.68),
    (476.1, 0.4, 0.4),
]


def tower(b):
    with b.at(17.21, -0.185, turn=-3.1), b.part('tower'):
        tiers = [(4.7, FOOT, 437.2), (4.66, 437.2, 445.9), (4.52, 445.9, 455.1)]
        for h, z0, z1 in tiers:
            q = rect(-h, -h, h, h)
            for i in range(4):  # 0 south, 1 east, 2 north, 3 west
                a, c = q[i], q[(i + 1) % 4]
                ops = []
                if z0 == 437.2 and b.lod < 2:
                    ops = (
                        {
                            0: [
                                O(
                                    h,
                                    439.8,
                                    0.95,
                                    2.45,
                                    'rect',
                                    0.3,
                                    lights=[O(h, 439.95, 0.42, 2.15, 'rect', 0.12, 'dark')],
                                    plate=0.2,
                                )
                            ],
                            1: [O(h, 442.05, 0.36, 0.36, 'round', 0.3, 'dark')],
                            2: [
                                O(
                                    h,
                                    440.05,
                                    0.85,
                                    2.5,
                                    'arch',
                                    0.35,
                                    lights=[O(h, 440.2, 0.45, 2.15, 'arch', 0.12, 'dark')],
                                    plate=0.23,
                                )
                            ],
                        }.get(i, [])
                        if b.lod == 0
                        else [O(h, 440, 0.6, 2.3, 'rect', 0.3, 'dark')]
                        if i in (0, 2)
                        else []
                    )
                if h == 4.52 and b.lod < 2:
                    ops = (
                        [
                            O(
                                h,
                                447.55,
                                2.75,
                                5.75,
                                'pointed',
                                0.75,
                                'dark',
                                rise=2.1,
                                lights=[O(h, 447.55, 1.8, 5.15, 'pointed', 0.15, 'dark', rise=1.55)],
                                plate=0.6,
                            )
                        ]
                        if b.lod == 0
                        else [O(h, 447.55, 2.1, 5.3, 'pointed', 0.4, 'dark')]
                    )
                b.wall(a, c, z0, z1, S, ops)
                if h == 4.52:
                    dial(b, a, c, h)
                if h == 4.52 and b.lod == 0:  # tracery: a post, two pointed lights, a quatrefoil's cross
                    P, _ = b.on_wall(a, c)
                    d = -0.72
                    bar = lambda p, q: b.beam(P(h + p[0], p[1], d), P(h + q[0], q[1], d), 0.1, 0.12, S, caps=False)
                    b._block(
                        lambda u, z, o=0.0, P=P, d=d: P(u, z, o + d - 0.02), h - 0.07, h + 0.07, 447.55, 451.35, 0.12, S
                    )
                    for k in (-1, 1):
                        bar((k * 0.88, 450.9), (k * 0.45, 451.55))
                        bar((k * 0.45, 451.55), (0, 450.9))
                        bar((k * 0.45, 451.5), (0, 452.1))
                        bar((0, 451.3), (k * 0.42, 451.75))
        if b.lod < 2:
            for h, z, o in ((4.68, 437.2, 0.3), (4.6, 445.9, 0.42)):
                b.sweep(
                    rect(-h, -h, h, h),
                    [(-0.12, z - 0.3), (0.04, z - 0.3), (o * 0.5, z - 0.12), (o, z), (o, z + 0.08), (-0.2, z + 0.3)],
                    S,
                )
            b.sweep(
                rect(-4.52, -4.52, 4.52, 4.52),
                [(-0.1, 454.8), (0.08, 454.8), (0.2, 454.98), (0.32, 455.02), (0.32, 455.2), (-0.1, 455.2)],
                S,
            )
        else:
            b.prism(rect(-5, -5, 5, 5), 445.7, 446.05, S, bottom=True)
    with b.at(17.21, -0.185, turn=-3.1), b.part('spire'):
        ring = lambda z, rc, rm: [
            (
                (rm if i % 2 else rc) * math.cos(math.pi * (i + 1) / 4),
                (rm if i % 2 else rc) * math.sin(math.pi * (i + 1) / 4),
                z,
            )
            for i in range(8)
        ]
        low = LOW if b.lod == 0 else [LOW[i] for i in ((0, 1, 3, 5, 7, 9, 12, 14) if b.lod == 1 else (0, 3, 6, 9, 14))]
        b.rings([ring(455.16, *LOW[0][1:])] + [ring(*q) for q in low], 'wood-dark', 12, cap0='wood-dark')
        if b.lod == 2:
            b.rings([ring(476.1, 0.4, 0.4), ring(482.9, 0.05, 0.05)], C)
            [cap(b, i) for i in range(4)]
            return
        n = b.pick(8, 6)
        b.lathe(0, 0, [(0.44, 476.0), (0.3, 476.8), (0.2, 477.9), (0.13, 479.1)], C, n, 40)
        G = 'gold'
        b.lathe(
            0,
            0,
            [
                (0.13, 479.0),
                (0.27, 479.16),
                (0.13, 479.32),
                (0.09, 480.05),
                (0.25, 480.2),
                (0.42, 480.42),
                (0.42, 480.68),
                (0.25, 480.9),
                (0.05, 481.0),
                (0.035, 482.6),
                (0.1, 482.68),
                (0.0, 482.95),
            ]
            if b.lod == 0
            else [(0.13, 479.0), (0.42, 480.5), (0.04, 481.0), (0, 482.95)],
            G,
            b.pick(10, 6),
            40,
        )
        if b.lod == 0:
            b.hull(
                [
                    (x, y, z)
                    for y in (-0.03, 0.03)
                    for x, z in ((0.05, 481.75), (0.05, 482.65), (1.5, 481.8), (1.5, 482.6))
                ],
                'white-metal',
            )
            b.beam((0, 0, 482.3), (-0.6, 0, 482.1), 0.06, 0.06, G)
            b.ball(-0.65, 0, 482.08, 0.13, G, 6)
        for i in range(4):
            cap(b, i)


def cap(b, i):
    """One of the four little turrets at the foot of the spire: half a hexagon under a pointed copper hood."""
    with b.at(turn=90 * i):
        x = 4.05
        hexa = lambda r, z: [
            (x + r * math.cos(math.tau * (k + 0.5) / 6), r * math.sin(math.tau * (k + 0.5) / 6), z) for k in range(6)
        ]
        if b.lod == 2:
            b.rings([hexa(0.9, 455.8), hexa(0.95, 458.3), hexa(0.05, 461.8)], 'wood-dark')
            return
        b.rings(
            [
                [(4.3 + (p[0] - 4.3) * 0.1, p[1] * 0.1, 455.5) for p in hexa(0.9, 0)],
                hexa(0.9, 456.6),
                hexa(0.93, 458.3),
            ],
            'wood-dark',
        )
        q = hexa(0.93, 0)
        for a, c in ((q[4], q[5]), (q[5], q[0]), (q[0], q[1])):
            if b.lod == 0:
                b.block(a[:2], c[:2], 0.17, 0.76, 457.05, 457.95, 0.05, 'window-frame')
                P, _ = b.on_wall(a[:2], c[:2])
                b.face(
                    [P(0.23, 457.12, 0.07), P(0.7, 457.12, 0.07), P(0.7, 457.88, 0.07), P(0.23, 457.88, 0.07)], 'glass'
                )
        pr = [(1.15, 458.22), (1.18, 458.34), (0.82, 458.85), (0.5, 459.5), (0.28, 460.2), (0.12, 460.9), (0.07, 461.2)]
        pr = pr if b.lod == 0 else [pr[0], pr[1], pr[3], pr[6]]
        b.rings([hexa(*p) for p in pr], C, 20, cap0='wood-dark', cap1=C)
        if b.lod == 0:
            b.lathe(
                x,
                0,
                [
                    (0.05, 461.15),
                    (0.13, 461.24),
                    (0.06, 461.34),
                    (0.2, 461.52),
                    (0.2, 461.66),
                    (0.05, 461.85),
                    (0, 462.1),
                ],
                'gold',
                7,
                40,
            )


def dial(b, a, c, m):
    """The dial: a black ring with gilt rims and Roman hours round the belfry window, the hour hand with its heart, the long minute hand."""
    P, _ = b.on_wall(a, c)
    n = b.pick(48, 20, 8)
    at = lambda q, d: [P(m + q * math.cos(math.tau * i / n), ZC + q * math.sin(math.tau * i / n), d) for i in range(n)]
    out, inn = at(RO, 0.1), at(RI, 0.1)
    for i in range(n):
        j = (i + 1) % n
        b.face([inn[i], out[i], out[j], inn[j]], 'black')
    if b.lod:
        if b.lod == 1:
            b.face([P(m + x, ZC + y, 0.2) for x, y in ((-0.12, -0.6), (0.12, -0.6), (0.1, 3.2), (-0.1, 3.2))], 'gold')
        return
    for q, w in ((RO - 0.06, 0.17), (RI + 0.06, 0.13)):
        b.rings([at(q - w / 2, 0.0), at(q - w / 2, 0.17), at(q + w / 2, 0.17), at(q + w / 2, 0.0)][::-1], 'gold')
    bar = lambda T, s0, t0, s1, t1, w: b.face(
        [P(m + x, ZC + y, 0.15) for x, y in (T(s0 - w, t0), T(s0 + w, t0), T(s1 + w, t1), T(s1 - w, t1))], 'gold'
    )
    for h, name in enumerate(NUM, 1):
        t = math.tau * h / 12
        d = np.array([math.sin(t), math.cos(t)])
        e = np.array([d[1], -d[0]])
        T = lambda s, r: d * r + e * s
        r0, r1 = 3.2, 4.08
        wide = {'I': 0.2, 'V': 0.46, 'X': 0.46}
        s = -sum(wide[k] for k in name) / 2
        for k in name:
            v = wide[k]
            p, q = s + 0.07, s + v - 0.07
            mid = s + v / 2
            s += v
            if k == 'I':
                bar(T, mid, r0, mid, r1, 0.055)
            if k == 'V':
                bar(T, mid, r0, p, r1, 0.065)
                bar(T, mid, r0, q, r1, 0.045)
            if k == 'X':
                bar(T, q, r0, p, r1, 0.065)
                bar(T, p, r0, q, r1, 0.045)
    for t, l, w in ((math.tau * (10 + 9 / 60) / 12, 2.75, 0.2), (math.tau * 9 / 60, 3.95, 0.17)):
        d = np.array([math.sin(t), math.cos(t)])
        e = np.array([d[1], -d[0]])
        z = 0.3 if l < 3 else 0.42
        T = lambda s, r: P(m + (d * r + e * s)[0], ZC + (d * r + e * s)[1], z)
        b.hull(
            [
                (np.array(T(s, r)) + k * (np.array(P(m, ZC, 1)) - P(m, ZC, 0))).tolist()
                for k in (0, 0.07)
                for s, r in ((-w / 2, -0.5), (w / 2, -0.5), (-w * 0.3, l), (w * 0.3, l))
            ],
            'gold',
        )
        if l < 3:
            b.hull(
                [
                    (np.array(T(s, r)) + k * (np.array(P(m, ZC, 1)) - P(m, ZC, 0))).tolist()
                    for k in (0, 0.09)
                    for s, r in ((0, 1.7), (-0.36, 2.15), (-0.22, 2.42), (0.22, 2.42), (0.36, 2.15), (0, 2.95))
                ],
                'gold',
            )
    b.hull(
        [
            P(m + 0.3 * math.cos(math.tau * i / 8), ZC + 0.3 * math.sin(math.tau * i / 8), d)
            for i in range(8)
            for d in (-0.85, 0.5)
        ],
        'gold',
    )
