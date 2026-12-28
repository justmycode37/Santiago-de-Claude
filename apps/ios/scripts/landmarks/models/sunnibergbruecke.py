"""Sunnibergbrücke, Klosters-Serneus (Christian Menn, with Bänziger, Bacchetta, Fehlmann; 1996 – 1998).

Published (elevation with the geology, Wikimedia Commons "Sunniberg Bridge elevation with geology"): spans of 59, 128, 140, 134 and 65 m, piers up to 62 m high under the road.
Measured: swissSURFACE3D 2020. It sees the four pairs of legs at every height (how wide, how far they lean out), their bars, the deck's edges and barriers, and the cables one by one: anchored
every 6 m along the deck and every 1.2 m of height at the pylons, eight on the inner side of the bend and nine on the outer one. Seen well at the second and third pylon; at the others the same is taken.
From photos: the recess between a leg's two flanges, the deck's edge beams, the cables' white sleeves.
Looked at, Wikimedia Commons: "Pylon der Sunnibergbrücke", "Sunnibergbruecke nordwest", "… sued", "… unten".
The road leans into the bend by up to 9 % in reality; here it is level across, as what runs on it is drawn.
Along the bridge: metres from the survey's northern end; across: to the right, which is the inner side of the bend."""

import numpy as np
from kit.bridge import Bridge

PYLONS = (73.7, 201.35, 341.5, 475.5)
SUPPORTS = (13.4, *PYLONS, 541.6)
BARS = {201.35: (-17.6, -38.7), 341.5: (-17.4, -35.0), 475.5: (-17.6,)}
STONE = 'concrete'
LEG = (
    (-64, 1.68, 4.46, 2.75),
    (-38, 1.75, 4.48, 2.8),
    (-30, 1.85, 4.62, 3.0),
    (-24, 1.98, 4.82, 3.25),
    (-18, 2.16, 5.17, 3.6),
    (-12, 2.36, 5.7, 4.15),
    (-6, 2.65, 6.28, 4.7),
    (0, 3.0, 6.86, 5.2),
    (5, 3.35, 7.45, 5.65),
    (10, 3.62, 8.15, 6.25),
    (15.0, 3.92, 8.85, 6.85),
)  # metres over the road: half as long, its outer face, its inner one


TOPS = {
    73.7: (12.75, 11.7),
    201.35: (15.09, 13.93),
    341.5: (15.09, 13.94),
    475.5: (13.83, 12.78),
}  # the legs' upper ends over the road's middle, left and right (the road leans, and the legs with it)


def leg(h):
    return [float(np.interp(h, [q[0] for q in LEG], [q[k] for q in LEG])) for k in (1, 2, 3)]


def build(b):
    m = Bridge('sunnibergbruecke')
    z = m.z
    with b.part('deck'):
        m.deck(
            b,
            6.45,
            6.3,
            0.9,
            STONE,
            soffit=(
                lambda s: [
                    (-6.45, 0.4),
                    (-6.15, 1.0),
                    (-5.1, 1.0),
                    (-4.75, 0.45),
                    (4.65, 0.45),
                    (5.0, 1.0),
                    (6.0, 1.0),
                    (6.3, 0.4),
                ]
            )
            if b.lod == 0
            else None,
        )
        if b.lod < 2:
            for o0, o1 in ((-5.12, -4.72), (4.6, 5.0)):
                m.bar(b, 0, m.s1, o0, o1, -0.1, 0.88, STONE)
    with b.part('pylons'):
        for c in PYLONS:
            d = z(c)
            g = min(m.ground(c, o, 3.6, 2) for o in (-3.7, 3.7)) - 2.5
            hs = [g - d] + [q[0] for q in LEG if q[0] > g - d + 2]
            hs = (
                hs[:1] + hs[1:-1:2] + hs[-1:]
                if b.lod == 0
                else [h for h in hs if h in (hs[0], -30, -18, -6, 0, 15)]
                if b.lod == 1
                else [hs[0], -12, 15]
            )
            for e in (-1, 1):
                f1 = TOPS[c][e > 0] / 15.0
                lv = [(h, *leg(h)) for h in hs]
                at = lambda h, p, q, u, v: (d + (h * f1 if h > 0 else h), c + p, c + q, *sorted((e * u, e * v)))
                if b.lod:
                    m.shaft(b, [at(h, -a, a, i, o) for h, a, o, i in lv], STONE)
                    continue
                f = lambda a: 0.42 * a + 0.05  # (a flange's length, from the end of the leg)
                for k in (-1, 1):
                    m.shaft(b, [at(h, *sorted((k * a, k * (a - f(a)))), i, o) for h, a, o, i in lv], STONE)
                m.shaft(
                    b,
                    [at(h, -(a - f(a)) - 0.05, a - f(a) + 0.05, i + 0.3, o - 0.35) for h, a, o, i in lv[:-1]]
                    + [at(14.2, -2.2, 2.2, leg(14.2)[2] + 0.3, leg(14.2)[1] - 0.35)],
                    STONE,
                )
            for h in BARS.get(c, ()):
                w = leg(h)[2] + 0.1
                m.shaft(
                    b, [(d + h - 1.8, c - 1.0, c + 1.0, -w, w), (d + h, c - 1.0, c + 1.0, -w, w)], STONE, bottom=True
                )
            w = leg(-2)[2] + 0.1
            m.rib(b, [(c - 1.2, d - 0.7), (c + 1.2, d - 0.7)], [(c - 1.2, d - 2.6), (c + 1.2, d - 2.6)], -w, w, STONE)
    with b.part('cables'):
        for c in PYLONS:
            for e in (-1, 1):
                for r, n, a0, h0, i0 in ((-1, 9, 17.6, 3.85, 0), (1, 8, 19.0, 4.05, 0)):
                    for i in range(n) if b.lod < 2 else (2, 5, n - 1):
                        a, h = a0 + 6.0 * i, h0 + 1.18 * i
                        s = c + e * a
                        if not 14.5 < s < 540.8:
                            continue
                        l, o, q = leg(h)
                        p0 = (c + e * (l - 0.4), r * (o + q) / 2, z(c) + h * (1 - l / a))
                        p1 = (s, r * 5.72, z(s) + 0.02)
                        w = b.pick(0.15, 0.24, 0.4)
                        m.stick(
                            b, p0, p1, w, (0, r, 0.5), w, 'steel'
                        )  # (white in reality; on the light map only a grey line shows)
    with b.part('abutments'):
        for s, k in ((13.4, 1), (541.6, -1)):
            m.tower(b, s, [(None, 2.6, 12.2), (z(s) - 0.4, 2.6, 12.0)], STONE)
    if b.lod:
        return
    with b.part('railing'):
        for o in (-4.92, 4.8):
            m.rail(b, 1.0, m.s1 - 1, o, 0.34, 6.0, base=0.86, rows=(1.0,), w=0.12)
