"""Kirchenfeldbrücke, Bern (Moritz Probst and Jules Röthlisberger, 1881 – 1883; strengthened 1913; piers cased in concrete).

Measured: swissSURFACE3D 2023. It sees the deck, both railings, the lamps, and from the side the flanges of all four ribs: circles that fit
those points to 4 – 7 cm. Everything between them (webs, lattice girder, columns, bracing) was read off photos and placed on the measured
grid: posts every 14.3 m from the middle pier, which are also the places of the masts (every second) and the columns; eight panels between two posts.
Looked at, Wikimedia Commons: "Kirchenfeldbrücke Bern 20230530 0219" (Tilman2007, CC BY-SA 4.0), "Bern-Kirchenfeldbruecke-msu-2024--2834" (Matthias Süßen,
CC BY-SA 4.0), "Kirchenfeldbrücke-up" (Alexey M., CC BY-SA 4.0), "Kirchenfeldbruecke.20210811 140655" (Rc1959, CC BY-SA 4.0), "Kirchenfeldbrücke Bern
KGS-Nr- 701" 1 and 2 (Lightshaper, CC BY-SA 3.0), "Bern Kirchenfeldbruecke vom Muenster" (WillYs Fotowerkstatt, CC BY 3.0); more in the views file.
The carriageway: as wide as the scan has it between the guards at 4.6 m, on the survey's line for it, which leaves the middle at the northern end; both tracks on theirs. So the app's way behind the deck begins just as wide, and its rails go on.
Left out: the safety nets and their ropes beside the bridge, the tram's wire along it.
Own frame: y along the bridge to the old town (north), x to the east; the deck falls evenly to the south."""

import functools
import math
import numpy as np
from kit import bridge, frame as fr

IGNORE = [
    (
        [(-4.8, 118.5), (2.9, 118.5), (2.9, 136.5), (-4.8, 136.5)],
        538.2,
        544,
        'two trams stood here when the scan was flown: roofs at 540.8 and 541.1, 3.4 m over the rails, pantographs at 543.3 and 543.6',
    ),
    (
        [(4.6, 133), (6.1, 133), (6.1, 134.2), (4.6, 134.2)],
        539.9,
        540.8,
        'something 1 m wide at 2.4 to 3 m over the road, only here: a sign or the top of a vehicle',
    ),
    (
        [(6.2, -99), (9, -99), (9, -95), (6.2, -95)],
        533.75,
        535,
        'twigs of a tree on the bank: a loose cloud over the railing and beside it',
    ),
]
IRON, STONE = 'steel', 'concrete'
END_S, END_N, HEAD = (
    -107.6,
    127.3,
    136.2,
)  # the girders' ends; the land comes up to the deck at 128 m on one side and at 136 m on the other
MID, BAY = 18.4, 14.3  # the middle pier; posts, columns, masts
PAN = BAY / 8
PIERS = (MID - 6 * BAY, MID, MID + 6 * BAY)
SOUTH = (
    (-25.08, 481.07, 49.79),
    (483.86, 45.46),
    -57.2,
    57.0,
)  # upper flange (y, z, radius), lower flange (z, radius), from, to (degrees from the crown)
NORTH = ((63.05, 482.98, 49.87), (485.67, 45.65), -59.4, 53.0)
IN, OUT = 5.35, 6.58  # a rib, from its inner to its outer face


DECK = (
    (-107.6, 532.195),
    (-95, 532.45),
    (-87.4, 532.614),
    (31.3, 535.25),
    (56.6, 535.81),
    (82.7, 536.395),
    (91.7, 536.595),
    (117.3, 537.17),
    (120, 537.25),
    (126.75, 537.47),
    (130.5, 537.585),
    (133.9, 537.655),
    (136.2, 537.715),
)


ROAD, TRACKS, SIDES = (
    '3191FB09',
    ('F99F2593', 'D5C9288D'),
    (4.83, 3.83),
)  # the ways on it; from the road's line to its left and to its right edge, both inside the guards


def deck(y):
    return float(
        np.interp(y, *zip(*DECK))
    )  # between the survey's three lines, the road's and both tracks', of which none lies more than 4 cm off


def build(b):
    way(b)
    road(b)
    girder(b)
    for a in (SOUTH, NORTH):
        arch(b, a)
    for y in PIERS:
        pier(b, y)
    columns(b)
    if b.lod < 2:
        things(b)


# --- pieces


def stick(b, p, q, w, out, d=0.1, mat=IRON):
    """A flat bar from p to q as one sees it from the side `out`: w wide, its back a ridge (six triangles)."""
    p, q, o = (np.asarray(v, float) for v in (p, q, out))
    t = q - p
    o = o - t * (o @ t) / (t @ t)
    o /= np.linalg.norm(o)
    s = np.cross(t, o)
    s *= w / 2 / np.linalg.norm(s)
    b.add(
        [p - s, p + s, p - o * d, q - s, q + s, q - o * d],
        [(0, 1, 4), (0, 4, 3), (1, 2, 5), (1, 5, 4), (2, 0, 3), (2, 3, 5)],
        mat,
    )


def bar(b, path, x0, x1, h0, h1, mat=IRON, ends=True):
    """A box along points (y, z), from x0 to x1, from z + h0 to z + h1."""
    R = [[(x0, y, z + h0), (x1, y, z + h0), (x1, y, z + h1), (x0, y, z + h1)] for y, z in path]
    b.rings([r[::-1] for r in R], mat, cap0=mat if ends else None, cap1=mat if ends else None)


def line(b, y0, y1, step, fine=False):
    n = max(1, round((y1 - y0) / step))
    ys = sorted({y0, y1, *(y0 + (y1 - y0) * i / n for i in range(1, n)), *(y for y, _ in DECK if y0 < y < y1 and fine)})
    return [(y, deck(y)) for i, y in enumerate(ys) if i in (0, len(ys) - 1) or y1 - 0.3 > y > y0 + 0.3]


# --- deck and girder


def way(b):
    with b.part('deck'):
        p = line(b, END_S, END_N, b.pick(14.3, 60, 80), b.lod == 0)

        def trough(y0, y1, h, mat):
            b.rings(
                [
                    [(6.75, y, deck(y)), (6.75, y, deck(y) - h), (-6.75, y, deck(y) - h), (-6.75, y, deck(y))]
                    for y in rows(b, y0, y1)
                ],
                mat,
                closed=False,
                cap0=mat,
                cap1=mat,
            )  # (what lies on top: `road`)

        if b.lod == 2:
            trough(END_S, END_N, 3.2, IRON)
            trough(END_N, HEAD, 0.55, 'paving')
            return
        trough(END_S, HEAD, 0.55, 'paving')
        for s in (-1, 1):
            bar(b, p, *sorted((s * 6.72, s * 6.85)), b.pick(-0.6, -0.75, -0.6), 0.12)
        if b.lod:
            return
        for y, z in line(b, END_S + 1.5, END_N - 1.5, BAY / 2):
            b.box(-6.2, y - 0.12, z - 1.25, 6.2, y + 0.12, z - 0.5, IRON, bottom=True)  # the cross-girders
        for x in (-3.4, 0, 3.4):
            bar(b, line(b, END_S + 1, END_N - 1, BAY), x - 0.15, x + 0.15, -1.0, -0.5)


@functools.cache
def ways():
    """The lines of what runs on it as the survey has them, from south to north: {piece: [(x, y), …]}, straight on beyond their ends."""
    l = fr.landmark('kirchenfeldbruecke')
    ax, ay, turn = l['axis']
    c, s = math.cos(math.radians(turn)), math.sin(math.radians(turn))
    out = {}
    for i, _, _, _, p in bridge.pieces({**l, 'bridge': {'pieces': [ROAD, *TRACKS]}}):
        x, y = p[:, 0] - ax, p[:, 1] - ay
        q = np.stack([x * c + y * s, y * c - x * s], 1)
        q = q if q[0, 1] < q[-1, 1] else q[::-1]
        d0, d1 = q[0] - q[1], q[-1] - q[-2]
        out[i] = np.array([q[0] + d0 / np.hypot(*d0) * 9, *q, q[-1] + d1 / np.hypot(*d1) * 9])
    return out


@functools.cache
def beside(k, o):
    """A line o metres to the right of a way's: x at a place y."""
    q = ways()[k]
    d = np.diff(q, axis=0)
    d /= np.hypot(*d.T)[:, None]
    e = np.array([d[0], *(d[:-1] + d[1:]), d[-1]])
    e /= np.hypot(*e.T)[:, None]
    p = q + np.stack([e[:, 1], -e[:, 0]], 1) * o / (e * np.array([d[0], *d])).sum(1)[:, None]
    return lambda y: float(np.interp(y, p[:, 1], p[:, 0]))


def cuts(b, y):
    """Where one strip of the deck's top ends and the next begins: [x] from the left to the right edge; near, the lines beside the road and the rails are strips too."""
    lines = [
        (ROAD, -SIDES[0], 0.06),
        *((k, o, 0.045) for k in TRACKS for o in (-bridge.GAUGE['tram'], bridge.GAUGE['tram'])),
        (ROAD, SIDES[1], 0.06),
    ]
    return (
        [-6.75, *(beside(k, o)(y) + e for k, o, h in lines for e in (-h, h)), 6.75]
        if b.lod == 0
        else [-6.75, beside(ROAD, -SIDES[0])(y), beside(ROAD, SIDES[1])(y), 6.75]
    )


def rows(b, y0, y1):
    """The places along it that the deck's top needs, so that no edge and no height is further off than that."""
    tight = b.pick(0.015, 0.08, 0.2)
    must = [y0, *([END_N] if y0 < END_N < y1 else []), y1]
    ask = [
        y
        for y in sorted(
            {*(y for y, _ in DECK), *(round(float(y), 2) for k in (ROAD, *TRACKS) for y in ways()[k][1:-1, 1])}
        )
        if y0 + 0.3 < y < y1 - 0.3
    ]
    q = {y: np.array([*cuts(b, y), deck(y)]) for y in (*must, *ask)}
    while True:
        off = {}
        for y in ask:
            i = int(np.searchsorted(must, y))
            a, c = must[i - 1], must[min(i, len(must) - 1)]
            if y not in must:
                off[y] = abs(q[a] + (q[c] - q[a]) * (y - a) / (c - a) - q[y]).max()
        if not off or max(off.values()) < tight:
            return must
        must = sorted([*must, max(off, key=off.get)])


def road(b):
    """What the deck shows from above: the pavements, the road between its two lines, and the rails of both tracks in it."""
    asphalt = ('road', bridge.PAINT)
    mats = (
        ['paving', 'road-edge', *('rail-in-road' if i % 2 else asphalt for i in range(9)), 'road-edge', 'paving']
        if b.lod == 0
        else ['paving', asphalt, 'paving']
    )
    ys = rows(b, END_S, HEAD)
    V = np.array([[(x, y, deck(y)) for x in cuts(b, y)] for y in ys])
    n = V.shape[1]
    by = {}
    for j, m in enumerate(mats):
        for i in range(len(ys) - 1):
            a = i * n + j
            by.setdefault(m, []).extend([(a, a + 1, a + 1 + n), (a, a + 1 + n, a + n)])
    with b.part('deck'):
        for m, f in by.items():
            b.add(V.reshape(-1, 3), f, *((m[0], 25, m[1]) if isinstance(m, tuple) else (m, 25)))


def girder(b):
    if b.lod == 2:
        return
    with b.part('girder'):
        for s in (-1, 1):
            x0, x1 = sorted((s * 6.2, s * 6.6))
            o = (s, 0, 0)
            x = s * 6.55
            at = lambda y, h: (x, y, deck(y) + h)
            p = line(b, END_S, END_N, b.pick(BAY, 80))
            T, B = -0.93, -2.88
            bar(b, p, x0, x1, T, -0.45)
            bar(b, p, x0, x1, -3.2, B)
            for k in range(-8, 8):
                c = MID + k * BAY
                w = PAN / 2
                for q in (-w, w):
                    if b.lod == 0:
                        stick(b, at(c + q, B), at(c + q, T), 0.36, o, 0.3)
                if b.lod:
                    stick(b, at(c, B), at(c, T), 1.2, o, 0.3)
                else:
                    for u, v in ((B, T), (T, B)):
                        stick(b, at(c - w, u), at(c + w, v), 0.2, o)
                lo, hi = c + w, min(c + BAY - w, END_N)
                n = b.pick(7, 2, 1)
                m = (BAY - 2 * w) / n
                for i in range(n):
                    y = lo + i * m
                    if y + m > hi + 0.01:
                        break
                    if b.lod:
                        stick(b, at(y, B), at(y + m / 2, T), 0.3, o)
                        stick(b, at(y + m / 2, T), at(y + m, B), 0.3, o)
                        continue
                    stick(b, at(y, B), at(y + m, T), 0.19, o)
                    stick(b, at(y, T), at(y + m, B), 0.19, o, 0.14)
                    if i in (2, 5):
                        stick(b, at(y, B), at(y, T), 0.16, o)
            if b.lod == 0:  # the short bay before the southern abutment
                y = MID - 8 * BAY - PAN / 2
                m = PAN
                while y - m > END_S:
                    stick(b, at(y, B), at(y - m, T), 0.19, o)
                    stick(b, at(y, T), at(y - m, B), 0.19, o, 0.14)
                    y -= m


# --- arches


def arch(b, a):
    (cy, cz, r), (lz, lr), f0, f1 = a
    d = lz - cz
    n = b.pick(32, 10, 8)

    def up(f):
        return (cy + r * math.sin(f), cz + r * math.cos(f))

    def low(f):
        t = d * math.cos(f) + math.sqrt(lr * lr - (d * math.sin(f)) ** 2)
        return (cy + t * math.sin(f), cz + t * math.cos(f))

    F = [math.radians(f0 + (f1 - f0) * i / n) for i in range(n + 1)]
    K = [
        math.radians(f0 - 3.4 + (f1 - f0 + 6.8) * i / n) for i in range(n + 1)
    ]  # the lower flange runs on down to its bearing
    with b.part('arch'):
        for s in (-1, 1):
            x0, x1 = sorted((s * IN, s * OUT))
            band = lambda pts: b.rings(
                [[(x0, *p), (x1, *p), (x1, *q), (x0, *q)] for p, q in pts], IRON, 25, cap0=IRON, cap1=IRON
            )
            if b.lod == 2:
                band([(up(f), low(k)) for f, k in zip(F, K)])
                continue
            t = b.pick(0.38, 0.4)
            for g, e in ((up, -t), (low, t)):
                band(
                    [
                        (g(f), (g(f)[0] + e * math.sin(f), g(f)[1] + e * math.cos(f)))[:: 1 if e < 0 else -1]
                        for f in (F if g is up else K)
                    ]
                )
            zu = lambda y: cz + math.sqrt(r * r - (y - cy) ** 2) - 0.2
            zl = lambda y: lz + math.sqrt(lr * lr - (y - cy) ** 2) + 0.2
            crown = MID + BAY * round((cy - MID) / BAY)
            q = PAN * b.pick(1, 3)
            for x, o, w in (
                ((s * (OUT - 0.07), (s, 0, 0), 0.24), (s * (IN + 0.07), (-s, 0, 0), 0.24))
                if b.lod == 0
                else ((s * (OUT - 0.3), (s, 0, 0), 0.34),)
            ):
                for e in (-1, 1):  # upright posts; the diagonals rise towards the feet
                    end = low(K[0] if e < 0 else K[-1])[0]
                    k = 0
                    while True:
                        y, v = crown + e * q * (k + 0.5), crown + e * q * (k + 1.5)
                        if (v - end) * e > 0:
                            break
                        if o[0] == s or k % 2 == 0:
                            stick(b, (x, y, zl(y)), (x, y, zu(y)), w, o, 0.12)
                        stick(b, (x, y, zl(y)), (x, v, zu(v)), w * 0.8, o)
                        k += 1
                y, v = crown - q / 2, crown + q / 2
                for g, h in ((y, v), (v, y)):
                    stick(b, (x, g, zl(g)), (x, h, zu(h)), w * 0.8, o)
        if b.lod:
            return
        m = 13
        H = [math.radians(f0 + 3 + (f1 - f0 - 6) * i / m) for i in range(m + 1)]  # the bracing between the two ribs
        for i, f in enumerate(H):
            y, z = low(f)
            o = (0, math.sin(f), math.cos(f))
            stick(b, (-IN, y, z + 0.1), (IN, y, z + 0.1), 0.35, o, 0.3)
            if i < m:
                (v, w) = low(H[i + 1])
                [stick(b, (-e * IN, y, z + 0.1), (e * IN, v, w + 0.1), 0.24, o, 0.2) for e in (-1, 1)]


def top(y):
    """The upper flange at y."""
    for (cy, cz, r), _, f0, f1 in (SOUTH, NORTH):
        if cy + r * math.sin(math.radians(f0)) < y < cy + r * math.sin(math.radians(f1)):
            return cz + math.sqrt(r * r - (y - cy) ** 2)


# --- columns and piers


def columns(b):
    with b.part('columns'):
        for k in (-8, -7, -5, -4, -2, -1, 1, 2, 4, 5, 7):
            y = MID + k * BAY
            z1 = deck(y) - 3.15
            foot = {-8: 525.9, -7: 521.3, 7: 522.9}.get(k)
            z0 = foot or top(y) - 0.15
            h = z1 - z0
            w = 0.88 if h > 4 else 0.7
            if b.lod == 2 and h < 4:
                continue
            for s in (-1, 1):
                x0, x1 = sorted((s * 5.45, s * 6.5))
                if b.lod:
                    b.box(
                        x0 + 0.2,
                        y - w * 0.75,
                        z0 - (0.9 if not foot else 0),
                        x1 - 0.1,
                        y + w * 0.75,
                        z1,
                        IRON,
                        top=b.lod == 1,
                    )
                    b.lod == 1 and foot and b.box(
                        x0 - 0.4, y - 1.4, foot - 3, x1 + 0.4, y + 1.4, foot, STONE, bottom=True
                    )
                    continue
                for x in (s * 5.5, s * 6.5):
                    for v in (-w, w):
                        e = 0.09
                        b.box(x - e, y + v - e, z0 - (0.7 if not foot else 0), x + e, y + v + e, z1, IRON, top=False)
                n = max(1, round(h / 1.75))
                q = h / n
                for i in range(n):
                    a, c = z0 + q * i, z0 + q * (i + 1)
                    for u, v in ((a, c), (c, a)):
                        stick(b, (s * 6.56, y - w, u), (s * 6.56, y + w, v), 0.15, (s, 0, 0), 0.08)
                    stick(
                        b,
                        (s * 5.44, y - w, a if i % 2 else c),
                        (s * 5.44, y + w, c if i % 2 else a),
                        0.15,
                        (-s, 0, 0),
                        0.08,
                    )
                    for v in (-1, 1):
                        stick(
                            b,
                            (s * 5.5, y + v * (w + 0.06), a if i % 2 else c),
                            (s * 6.5, y + v * (w + 0.06), c if i % 2 else a),
                            0.13,
                            (0, v, 0),
                            0.08,
                        )
                    i and stick(b, (s * 6.57, y - w, a), (s * 6.57, y + w, a), 0.16, (s, 0, 0), 0.08)
                if foot:
                    b.box(x0 - 0.4, y - 1.4, foot - 3, x1 + 0.4, y + 1.4, foot, STONE, bottom=True)
                else:
                    b.box(
                        x0 - 0.02,
                        y - w - 0.25,
                        z0 - (0.9 if h > 4 else 0.3),
                        x1 + 0.02,
                        y + w + 0.25,
                        z0 + 0.25,
                        IRON,
                        bottom=True,
                    )  # the shoe on the rib
            if b.lod or h < 4:
                continue
            m = max(1, round(h / 6))
            q = h / m  # the crosses between the two columns
            for i in range(m):
                a, c = z0 + q * i, z0 + q * (i + 1)
                stick(b, (-5.4, y, c - 0.15), (5.4, y, c - 0.15), 0.3, (0, 1, 0), 0.25)
                for e in (-1, 1):
                    stick(b, (-5.4 * e, y, a), (5.4 * e, y, c - 0.2), 0.2, (0, 1, 0), 0.15)


def pier(b, y):
    """A slab across the whole bridge, slightly wider at its head and on a foot that takes the arches."""
    sq = lambda x, h, z: [(-x, y - h, z), (x, y - h, z), (x, y + h, z), (-x, y + h, z)]
    t = deck(y) - 3.1
    foot, base = {
        MID: ((6.95, 2.0, 508.3), (7.8, 3.8, 504.4, 499.5)),
        PIERS[0]: ((6.95, 2.3, 512.4), None),
        PIERS[2]: ((7.7, 1.8, 514.4), None),
    }[y]
    with b.part('piers'):
        b.rings([sq(6.5, 1.28, foot[2] - 0.05), sq(6.35, 1.14, t - 1.25)], STONE, cap0=STONE)
        b.rings([sq(6.3, 1.1, t - 1.25), sq(6.55, 1.32, t - 1.2), sq(6.55, 1.32, t)], STONE, cap0=STONE, cap1=STONE)
        if b.lod == 2 and y != MID:
            return
        x, h, z = foot
        b.rings(
            [sq(x + 0.05, h + 0.05, z - 9), sq(x, h, z - 0.35), sq(x - 0.35, h - 0.35, z)][:: b.pick(1, 1, 2)],
            STONE,
            cap0=STONE,
            cap1=STONE,
        )
        if base and b.lod < 2:
            x, h, z, g = base
            b.rings([sq(x, h, g), sq(x, h, z), sq(x - 0.5, h - 0.8, z + 0.35)], STONE, cap0=STONE, cap1=STONE)
        if y == MID and b.lod < 2:  # the abutments
            for y0, y1, g in ((END_S - 1.6, END_S + 0.6, 526.5), (END_N - 0.6, HEAD - 0.05, 523.0)):
                b.box(-6.9, y0, g, 6.9, y1, deck(y1) - 0.46, STONE, bottom=True)


# --- railings, masts, lamps


def things(b):
    p = line(b, END_S, END_N, b.pick(BAY, 60))
    with b.part('railing'):
        for s in (-1, 1):
            on = [] if s < 0 else line(b, END_N, HEAD - 2.8, 14.3)[1:]  # (on the right it goes on beside the abutment)
            for h, w in ((1.06, 0.09), (0.55, 0.05), (0.2, 0.05)) if b.lod == 0 else ((1.02, 0.12),):
                bar(b, p + on, *sorted((s * 6.64 - w / 2, s * 6.64 + w / 2)), h - w / 2, h + w / 2)
            if b.lod:
                continue
            for y in np.linspace(END_N, HEAD - 2.9, 4)[1:] if on else ():
                z = deck(y)
                stick(b, (6.7, y, z), (6.7, y, z + 1.05), 0.09, (1, 0, 0), 0.09)
            bar(b, p, *sorted((s * 4.6, s * 4.7)), 0.55, 0.72)  # the guard beside the road
            n = round((END_N - END_S) / (BAY / 5))
            for i in range(n + 1):
                y = END_S + 0.1 + (END_N - END_S - 0.2) * i / n
                z = deck(y)
                stick(b, (s * 6.7, y, z), (s * 6.7, y, z + 1.05), 0.09, (s, 0, 0), 0.09)
                i % 2 or stick(b, (s * 4.6, y, z), (s * 4.6, y, z + 0.6), 0.1, (-s, 0, 0), 0.1)
    with b.part('masts'):
        for s in (-1, 1):
            for k in range(-6, 7, 2):
                y = MID + k * BAY
                b.lathe(
                    s * 6.86,
                    y,
                    [(0.13, deck(y) - 3.0), (0.12, deck(y) + 3), (0.07, deck(y) + 7.95), (0, deck(y) + 7.97)],
                    IRON,
                    b.pick(6, 12),
                    60,
                )
            if b.lod:
                continue
            for k in range(-6, 7, 2):  # half a wire from mast to mast, the lamp over the middle of the road
                y = MID + k * BAY
                z = deck(y)
                b.beam((s * 6.86, y, z + 7.6), (s * 0.3, y, z + 7.12), 0.05, 0.05, IRON, caps=False)
                s > 0 or b.box(-0.35, y - 0.17, z + 6.95, 0.35, y + 0.17, z + 7.14, 'white-metal', bottom=True)
            for k in range(-4, 4):
                for j in (1, 2):
                    y = MID + (k + j / 3) * 2 * BAY
                    if not -90 < y < 126:
                        continue
                    z = deck(y)
                    b.lathe(s * 6.86, y, [(0.055, z - 0.4), (0.04, z + 3.45)], IRON, 4)
                    b.lathe(
                        s * 6.86,
                        y,
                        [(0.06, z + 3.4), (0.17, z + 3.85), (0.15, z + 3.95), (0, z + 4.02)],
                        'white-metal',
                        5,
                    )
