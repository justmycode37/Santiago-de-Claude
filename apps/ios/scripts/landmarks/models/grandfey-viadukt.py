"""Grandfey-Viadukt, Freiburg (1857 – 1862 of iron; cased in concrete and given its arches by the SBB's bridge office, Adolf Bühler, 1925 – 1927).

Published: seven openings, the middle ones 42 m clear, 82 m high (structurae.net/de/bauwerke/grandfey-viadukt).
Measured: swissSURFACE3D 2024. It sees the arches' backs (crown - 0.0310 x² - 1.0e-5 x⁴ fits five of them to 5 cm), the six piers with their step at 551 m, every column, the masts, the railings and
the edges of the deck. The arches' undersides lie 1.45 m further in, which gives the published 42 m between
the piers and the few points the scan has of them. The columns' heads (small round arches), the walk's underside: from photos.
Looked at, Wikimedia Commons: "Fribourg - Pont de Grandfey", "ETH-BIB-Fribourg, Grandfey-Viadukt von Südwesten" (Emil Zimmerli), "ETH-BIB-Fribourg, Grandfey-Viadukt, Saane abwärts" (Leo Wehrli).
The walk over the arches' crowns lies at 592.9 m in the scan, up to the abutments' piers, 1.2 m higher than the survey's line of it (591.5 – 591.8, piece 9FC3B7C5): the model has it where it is.
The stairs to it (pieces FD6900E1 and 25F7D5AE) begin in the passages, at 589.9 m; no scan sees them. The survey lets them climb 18 m far, 10 of them out on the arch, where the scan has the walk: so
they go up inside the piers, from door to door (17 steps, the doors' size: usual ones).
Along the bridge: metres from the southern end of the two tracks' middle line, northwards; across: to the east."""

import math
from kit.bridge import Bridge

AXIS = [0, 1]
PIERS = (71.0, 120.0, 168.7, 217.6, 266.2, 315.0)
MIDDLES = (46.6, 95.6, 144.35, 193.1, 241.9, 290.6, 339.4)
SUPPORTS = (24.5, *PIERS, 360.5)  # what stands on the land: the six piers, and an abutment's pier at each end
OFF_LINE = {
    i: (None, 'the stairs reach the walk at the pier, not 10 m further out on the arch')
    for i in ('FD6900E1', '25F7D5AE')
}
STONE = 'concrete'
CROWN, WALK = 592.90, 592.92
SPRING, HEAD = 576.2, 595.3  # where the arches' backs meet the piers; where the little arches under the deck begin
THICK = 1.45  # of the arches, from their backs inwards
COLUMNS = (-17.75, -12.65, -7.6, -2.53, 2.53, 7.6, 12.65, 17.75)


def back(x):
    return CROWN - 0.0310 * x * x - 1.0e-5 * x**4


def build(b):
    m = Bridge('grandfey-viadukt', AXIS)
    z = m.z
    with b.part('deck'):
        m.deck(
            b,
            4.9,
            4.9,
            1.2,
            STONE,
            kerb=(0.3, 1.0),
            only=AXIS,
            soffit=(lambda s: [(-4.9, 0.35), (-3.7, 1.0), (3.7, 1.0), (4.9, 0.35)]) if b.lod < 2 else None,
        )
    with b.part('arches'):
        for c in MIDDLES:
            up, low = [], []
            n = b.pick(9, 5, 2)
            for x in [21.3 * math.sin(math.pi / 2 * t / n) for t in range(-n, n + 1)]:
                k = 0.0620 * x + 4.0e-5 * x**3
                l = math.hypot(1, k)
                up.append((c + x, back(x)))
                low.append((c + x - THICK * k / l, back(x) - THICK / l))
            if b.lod < 2:  # (the last metres, in which the underside goes over into the pier)
                e = [((22.2, 576.0), (20.72, 573.2)), ((22.2, 570.3), (21.0, 570.4))]
                up = [(c - q[0][0], q[0][1]) for q in e[::-1]] + up + [(c + q[0][0], q[0][1]) for q in e]
                low = [(c - q[1][0], q[1][1]) for q in e[::-1]] + low + [(c + q[1][0], q[1][1]) for q in e]
            w = lambda z: 3.75 + (592 - z) * 0.037
            m.rib(b, up, low, lambda z: -w(z), w, STONE)
    with b.part('piers'):
        for s in PIERS:
            m.tower(
                b,
                s,
                [
                    (None, 9.4, 13.2),
                    (535.2, 9.4, 13.2),
                    (535.25, 8.6, 12.4),
                    (551.3, 8.2, 11.6),
                    (551.9, 7.4, 10.9),
                    (572.0, 6.6, 9.9),
                    (SPRING + 0.1, 6.3, 9.6),
                ][:: b.pick(1, 1, 2)]
                if b.lod < 2
                else [(None, 8.8, 12.6), (SPRING + 0.1, 6.4, 9.6)],
                STONE,
            )
            m.tower(b, s, [(SPRING - 0.5, 4.55, 9.35), (z(s) - 0.7, 4.2, 8.35)], STONE, cap=False)
    if b.lod < 2:
        spandrels(b, m)
    else:  # (from far: two of the walls at each side of an arch)
        with b.part('columns'):
            for s in (c + x for c in MIDDLES for x in (-15.2, 15.2)):
                m.tower(b, s, [(back(16.5), 1.3, 7.3), (z(s) - 0.9, 1.3, 7.0)], STONE, cap=False)
    ends(b, m)
    if b.lod < 2:
        things(b, m)


def spandrels(b, m):
    """The columns on the arches' backs, the little arches between their heads, and the walk that goes through them."""
    z = m.z
    first, last = 28.9, 356.8
    at = [c + x for c in MIDDLES for x in COLUMNS if first + 1.5 < c + x < last - 1.5]
    c0 = {s: min(MIDDLES, key=lambda c: abs(c - s)) for s in at}
    with b.part('columns'):
        for s in at:
            x = abs(s - c0[s])
            foot = back(x + 0.45) - b.pick(
                0.15, 0.7
            )  # (the coarser arch is a chain of longer straight pieces, up to 0.6 m under the curve)
            top = z(s) - 0.9
            if b.lod:
                m.tower(b, s, [(foot, 0.95, 7.4), (top, 0.9, 7.0)], STONE, cap=False)
                continue
            h = min(WALK - 0.1, top)
            f = lambda v: 3.52 + (596 - v) * 0.035
            if h - foot > 0.6:
                m.tower(b, s, [(foot, 1.0, 2 * f(foot)), (h, 0.92, 2 * f(h))], STONE)
            for e in (-1, 1):
                m.tower(
                    b,
                    s,
                    [(h - 0.2 if h - foot > 0.6 else foot, 0.92, 1.3), (top, 0.9, 1.25)],
                    STONE,
                    o=e * (f(h) - 0.68),
                    cap=False,
                )
    with b.part('heads'):
        solid = sorted(
            [(s - 0.45, s + 0.45) for s in at]
            + [(s - 2.1, s + 2.1) for s in PIERS]
            + [(first - 1, first), (last, last + 1)]
        )
        gaps = [(a[1], c[0]) for a, c in zip(solid, solid[1:]) if c[0] - a[1] > 1]
        m.arcade(
            b,
            [(u, v, HEAD, HEAD + 1.95) for u, v in gaps],
            first,
            last,
            3.5,
            3.5,
            lambda s: z(s) - 0.85,
            STONE,
            n=b.pick(6, 3, 2),
        )
    if b.lod:
        return
    with b.part('walk'):
        m.run(
            b,
            [first - 0.5, *PIERS, last + 0.5],
            lambda s: [(-2.45, WALK - 0.3), (2.45, WALK - 0.3), (2.45, WALK), (-2.45, WALK)],
            'paving',
        )


def ends(b, m):
    """At each end a pier on the slope with the stairs in it, a passage for the path and the wall behind it."""
    z = m.z
    top = lambda s: z(s) - 0.55
    foot, door, half, steps = 589.9, 1.98, 0.85, 17
    with b.part('abutments'):
        for p, q, u, v in ((20.6, 28.9, 0.6, 16.4), (356.8, 364.6, 369.0, 385.6)):
            c, d = (p + q) / 2, (u + v) / 2
            m.tower(b, d, [(None, v - u, 9.6), (z(d) - 0.6, v - u, 9.0)], STONE)
            h = z(c) - 0.6
            if b.lod == 2:
                m.tower(b, c, [(None, q - p + 0.2, 10.4), (h, q - p, 9.0)], STONE)
            else:
                for e in (-1, 1):
                    m.shaft(
                        b,
                        [
                            (None, p - 0.1, q + 0.1, *sorted((e * half, e * 5.2))),
                            (h, p, q, *sorted((e * half, e * 4.5))),
                        ],
                        STONE,
                    )
                x, y = (p, q) if v < p else (q, p)
                k = 1 if y > x else -1
                at = lambda i: x + (y - x - 0.5 * k) * i / steps
                rise = (WALK - foot) / steps
                line = (
                    [
                        w
                        for i in range(steps)
                        for w in ((at(i) + 0.001 * k, foot + rise * (i + 1)), (at(i + 1), foot + rise * (i + 1)))
                    ]
                    + [(at(steps) + 0.001 * k, WALK - 0.05), (y, WALK - 0.05)]
                    if b.lod == 0
                    else [(x, foot), (at(steps), WALK - 0.05), (y, WALK - 0.05)]
                )
                low = m.ground(c, 0, q - p, 2) - 2.5
                roof = [(x, foot + door), (at(steps), WALK + door), (y, WALK + door)]
                for up, down in ((line, [(s, low) for s, _ in line]), ([(s, h) for s, _ in roof], roof)):
                    m.rib(
                        b, *((up, down) if k > 0 else (up[::-1], down[::-1])), 0.002 - half, half - 0.002, STONE
                    )  # (beside the walls, not in them: check.py looks for whole bodies)
            a, e = (v, p) if v < p else (q, u)
            m.arcade(b, [(a, e, 595.0, 595.0 + (e - a) / 2)], a - 0.3, e + 0.3, 4.45, 4.45, top, STONE, n=(8, 4, 2))


def things(b, m):
    with b.part('railing'):
        for e in (-1, 1):
            m.rail(b, 1.0, 384.5, e * 4.6, 1.02, 2.7, base=0.3)
    with b.part('masts'):
        for s, l, r in zip(
            (24.7, *PIERS, 361.3),
            (7.4, 7.9, 7.4, 7.8, 7.6, 7.8, 7.75, 7.6),
            (7.55, 7.9, 7.4, 7.75, 7.6, 7.8, 8.25, 8.2),
        ):
            m.mast(b, s, -4.15, l, -1.9, base=0.2)
            m.mast(b, s, 4.15, r, 1.9, base=0.2)  # (measured one by one)
