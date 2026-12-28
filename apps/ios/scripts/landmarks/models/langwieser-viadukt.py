"""Langwieser Viadukt, Langwies (Chur-Arosa-Bahn, Eduard Züblin after Hermann Schürch, 1912 – 1914), the first great railway bridge of reinforced concrete.

Published: an arch of 100 m span and 42 m rise, 62 m over the Plessur, 284 – 287 m long (Structurae; Rhätische Bahn, release of 2009).
Measured: swissSURFACE3D 2020. It sees both ribs' backs and outer faces (crown - 0.0110 x² - 1.727e-6 x⁴, to 0.2 m), the struts between them, every column with the bars between its two legs, the two
main piers of two walls each, the girders' undersides with their haunches, the piers' heads that rise over the deck. The girders' width and cross-beams: from photos.
Looked at, Wikimedia Commons: "Langwies 20220927E714", "Langwies bei Viadukt", "Langweiser Viadukt in den Wolken".
Along the bridge: metres from the survey's western end; across: to the right of the track's middle."""

import math
from kit.bridge import Bridge

STONE, MID = 'concrete', 123.5
LEGS = (
    (23.2, 1.4),
    (39.2, 1.4),
    (55.1, 1.4),
    (191.9, 1.65),
    (207.9, 1.65),
    (223.9, 1.6),
    (256.7, 1.2),
    (269.6, 1.2),
)  # pairs of legs on the land: where, and how long
ON = (82.5, 91.5, 100.4, 146.6, 155.5, 164.5)  # pairs on the arch
WALLS = (70.85, 73.65, 173.25, 176.4)  # the main piers, two walls each
BLOCK = (239.0, 244.6)  # a pier like a house, at the eastern slope
SUPPORTS = (23.2, 39.2, 55.1, 72.2, 174.8, 191.9, 207.9, 223.9, 241.8, 256.7, 269.6)
FLAT, LOW = 1.95, 4.5  # the girders' underside, in the middle and at a pier
BARS = (1306.6, 1299.0, 1291.4, 1283.9)  # the bars between two legs


def back(x):
    return 1317.0 - 0.0110 * x * x - 1.727e-6 * x**4


def outer(z):
    return 2.55 + 0.035 * max(0, 1316.5 - z)


def build(b):
    m = Bridge('langwieser-viadukt')
    z = m.z
    stand = sorted(
        [(s, a) for s, a in LEGS]
        + [(s, 0.9) for s in ON]
        + [(s, 1.25) for s in WALLS]
        + [((BLOCK[0] + BLOCK[1]) / 2, BLOCK[1] - BLOCK[0])]
    )
    with b.part('deck'):
        m.deck(b, 2.5, 2.5, 1.0, STONE, kerb=(-0.55, 1.05))
    with b.part('girders'):
        edge = [(0.0, 5.0)] + [(s - a / 2, s + a / 2) for s, a in stand] + [(279.8, 286)]
        gaps = [(p[1], q[0]) for p, q in zip(edge, edge[1:]) if q[0] - p[1] > 3]
        rows = [[g for g in gaps if g[1] < 101], [g for g in gaps if g[0] > 146]]
        for row, s0, s1 in ((rows[0] + [(100.85, 111.0)], 3.0, 112), ([(136.0, 146.15)] + rows[1], 135, 283)):
            arches = [
                (
                    u,
                    v,
                    z((u + v) / 2) - (LOW if v - u > 9.5 else 3.6),
                    z((u + v) / 2) - FLAT,
                    4.6 if v - u > 11 else 2.4,
                )
                for u, v in row
            ]
            for l, r in ((2.36, -1.86), (-1.86, 2.36)) if b.lod < 2 else ((2.36, 2.36),):
                m.arcade(b, arches, s0, s1, l, r, lambda s: z(s) - 0.95, STONE, n=(8, 4, 2), ends=True)
            if b.lod == 0:
                for u, v in row:
                    k = max(2, round((v - u) / 3.4))
                    for i in range(1, k):
                        s = u + (v - u) * i / k
                        m.beam(b, (s, -1.9, z(s) - 1.3), (s, 1.9, z(s) - 1.3), 0.3, 0.75, STONE, caps=False)
    with b.part('arch'):
        n = b.pick(11, 6, 3)
        up, low = [], []
        for x in [48.6 * math.sin(math.pi / 2 * t / n * 0.92) / math.sin(math.pi / 2 * 0.92) for t in range(-n, n + 1)]:
            k = 0.0220 * x + 6.908e-6 * x**3
            l = math.hypot(1, k)
            t = 2.1 + 0.045 * abs(x)
            up.append((MID + x, back(x)))
            low.append((MID + x - t * k / l, back(x) - t / l))
        up = [(MID - 50.4, 1273.0)] + up + [(MID + 50.4, 1273.0)]
        low = [(MID - 47.6, 1272.6)] + low + [(MID + 47.6, 1272.6)]
        inner = lambda h: outer(h) - 1.2 - 0.008 * (1317 - h)
        for e in (-1, 1):
            m.rib(
                b, up, low, (lambda h: -outer(h)) if e < 0 else inner, (lambda h: -inner(h)) if e < 0 else outer, STONE
            )
        if b.lod < 2:
            for x in (23.1, 27.7, 32.0, 36.5, 41.0, 45.5):
                for e in (-1, 1):
                    k = 0.0220 * x + 6.908e-6 * x**3
                    l = math.hypot(1, k)
                    c = (x - 1.7 * k / l, back(x) - 1.7 / l)
                    w = inner(c[1]) + 0.05
                    ds, dz = 0.85 / l, 0.85 * k / l
                    m.rib(
                        b,
                        [(MID + e * c[0] + q * ds, c[1] - e * q * dz + 0.28) for q in (-1, 1)],
                        [(MID + e * c[0] + q * ds, c[1] - e * q * dz - 0.28) for q in (-1, 1)],
                        -w,
                        w,
                        STONE,
                    )
    with b.part('columns'):
        for s, a in [(s, a) for s, a in LEGS] + [(s, 0.9) for s in ON]:
            on = s in ON
            g = back(abs(s - MID) + a / 2) - 0.3 if on else None
            top = z(s) - 1.0
            foot = g if on else m.ground(s, 0, a, 5.5) - 2.5
            f = lambda h: 2.4 + 0.034 * (top - h)
            if b.lod == 2:
                m.tower(b, s, [(foot, a, 2 * f(foot)), (top, a, 2 * f(top))], STONE, cap=False, bottom=on)
                continue  # (on the arch its foot hangs over the gap between the two ribs)
            w = 0.72 if a < 1.5 else 0.8
            for e in (-1, 1):
                m.rib(
                    b,
                    [(s - a / 2 - 0.012 * (top - foot), foot), (s - a / 2, top)],
                    [(s + a / 2 + 0.012 * (top - foot), foot), (s + a / 2, top)],
                    (lambda h: -f(h)) if e < 0 else (lambda h: f(h) - w),
                    (lambda h: -f(h) + w) if e < 0 else f,
                    STONE,
                    ends=False,
                )
            for h in BARS:
                if foot + 4.5 < h < top - 3:
                    m.beam(
                        b, (s, -f(h) + w - 0.05, h - 0.35), (s, f(h) - w + 0.05, h - 0.35), 0.75, 0.7, STONE, caps=False
                    )
            m.beam(b, (s, -2.0, top - 1.4), (s, 2.0, top - 1.4), a * 0.8, 1.2, STONE, caps=False)
    with b.part('main piers'):
        for s in WALLS:
            h = z(s) - 0.6
            m.pier(b, s, h, 1.2, 4.86, STONE, lean=(0.002, 0.030), foot=1273.0)
        for s, o0 in ((71.6, 9.4), (174.9, 7.2)):
            m.tower(b, s, [(None, o0, 10.4), (1273.8, o0 - 0.6, 9.4)], STONE)
        s = (BLOCK[0] + BLOCK[1]) / 2
        m.pier(b, s, z(s) - 0.6, BLOCK[1] - BLOCK[0], 4.9, STONE, lean=(0.01, 0.03))
    with b.part('abutments'):
        m.pier(b, 2.0, z(0) - 0.6, 6.4, 4.8, STONE, lean=(0, 0.03))
        m.pier(b, 282.7, z(285) - 0.6, 5.6, 4.8, STONE, lean=(0, 0.03))
    if b.lod == 2:
        return
    with b.part('heads'):  # the piers go on over the deck's edge
        for s, a in (
            [(s, a) for s, a in LEGS] + [(s, 1.2) for s in WALLS] + [((BLOCK[0] + BLOCK[1]) / 2, BLOCK[1] - BLOCK[0])]
        ):
            for e in (-1, 1):
                m.tower(b, s, [(z(s) - 1.6, a, 0.62), (z(s) + 0.66, a, 0.62)], STONE, o=e * 2.3)
    with b.part('railing'):
        for e in (-1, 1):
            m.rail(b, 0.3, 284.9, e * 2.42, 1.05, 2.6, base=-0.55)
    with b.part('masts'):
        for s in (40.0, 92.0, 156.0, 208.5, 270.2):
            m.mast(b, s, 2.36, 9.3 if s > 260 else 9.7, 0.0, base=0.1 if s in (40.0, 208.5) else -0.3)
