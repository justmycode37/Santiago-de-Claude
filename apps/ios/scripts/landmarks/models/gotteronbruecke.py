"""Pont du Gottéron, Fribourg (Pierre Brasey, 1960): two ribs of concrete, 120 m from foot to foot, high over the ravine of the Gottéron.

Published (fr.wikipedia.org/wiki/Pont_du_Gottéron): an arch of reinforced concrete, 176 m long, blessed on 29 June 1960.
Measured: swissSURFACE3D: the ribs' backs from their feet to 13 m under the road and their width (±0.1 m; between, a smooth line through both sides), the deck's edges and pavements, the fence's two rails, the
lamps, the column on the northern bank.
From photos: the columns' places (in pairs 13.2 m apart, set to the measured lamps), the ribs' depth, the girders' lower edge, where the ribs are closed to a box in the middle, the beams between them.
Not seen, so an estimate: the last two pairs of columns on the northern slope.
Looked at, Wikimedia Commons: "Pont du Gottéron 1", "Friburgo. Pont du Gottéron dalla strada sottostante", "Freiburg Gotteron-Bruecke 01 09".
Along the bridge: metres from the southern end northwards; across: to the right of the road's middle line."""

import math
import numpy as np
from kit.bridge import Bridge, PAINT

CONC, IRON = 'concrete', 'steel'
FEET, MID = (20.2, 139.9), 80.0
BACK = (
    (18.5, 583.0),
    (20.2, 584.7),
    (23, 587.05),
    (26, 589.5),
    (29, 591.75),
    (32, 593.8),
    (35, 595.6),
    (38, 597.28),
    (41, 598.77),
    (44, 600.1),
    (50, 602.25),
    (60, 604.85),
    (70, 606.3),
    (80, 606.72),
    (90, 606.2),
    (100, 604.7),
    (110, 602.1),
    (116, 599.75),
    (120, 597.87),
    (123, 596.33),
    (126, 594.62),
    (129, 592.73),
    (132, 590.64),
    (135, 588.34),
    (138, 585.82),
    (139.9, 584.1),
    (141.6, 582.5),
)  # the ribs' backs
COLUMNS = tuple(80.6 + e * d for e in (-1, 1) for d in (26.6, 39.8, 53.0, 66.2)) + (160.0, 172.6)
SUPPORTS = (20.2, 139.9, 146.8)
IGNORE = [
    (
        [(-30.3, -80.2), (-28.6, -77.0), (-26.2, -78.4), (-28.0, -81.5)],
        613.0,
        620.8,
        'a lamp in the crown of a tree, of which the scan has nothing but its top',
    )
]
IN, OUT = 1.9, 4.1  # a rib, from – to on both sides
BOX = (63.0, 100.5)  # where a slab closes the ribs below
LAMPS = tuple(4.4 + 26.4 * i for i in range(7))
DEEP = 1.95  # the girders' lower edge under the road
_k = np.polyfit([(s - MID) / 60 for s, _ in BACK], [z for _, z in BACK], 6)
back = lambda s: float(np.polyval(_k, (s - MID) / 60))
_d = np.polyder(_k)
rise = lambda s: float(np.polyval(_d, (s - MID) / 60)) / 60  # how steep it is
low = lambda s: back(s) - (1.75 + 0.3 * ((s - MID) / 60) ** 2) * math.hypot(1, rise(s))


def build(b):
    m = Bridge('gotteronbruecke')
    z = m.z
    end = m.ends(0)
    near = b.lod == 0
    sides = ((-OUT, -IN), (IN, OUT))
    wide = lambda s: float(
        np.interp(s, (140, 146, 156, 178), (6.2, 6.6, 7.0, 7.1))
    )  # (it grows wider towards the northern bank)
    with b.part('deck'):
        m.deck(
            b,
            wide,
            wide,
            0.5,
            CONC,
            kerb=((0.2, 2.6), (0.2, 2.55)),
            only=(0,),
            between=('road', PAINT),
            edge='paving',
            s0=end[0],
            s1=end[1],
            soffit=lambda s: [(-wide(s), 0.28), (-4.0, 0.5), (4.0, 0.5), (wide(s), 0.28)],
            more=(140.0, 146.0, 156.0),
        )
        for e in (-1, 1):
            m.bar(b, 1.0, 177.5, *sorted((e * 3.35, e * 4.0)), -DEEP, -0.42, CONC)
        if near:
            for i in range(26):
                s = 80.6 + 6.6 * (i - 11.5)
                m.bar(b, s - 0.15, s + 0.15, -3.4, 3.4, -1.4, -0.44, CONC)
    with b.part('ribs'):
        n = b.pick(32, 16, 10)
        s0, s1 = FEET[0] - 1.2, FEET[1] + 1.2
        ss = sorted({*(s0 + (s1 - s0) * i / n for i in range(n + 1))})
        for o0, o1 in sides:
            m.rib(b, [(s, back(s)) for s in ss], [(s, low(s)) for s in ss], o0, o1, CONC)
        k = b.pick(10, 5, 3)
        sb = [BOX[0] + (BOX[1] - BOX[0]) * i / k for i in range(k + 1)]
        m.rib(b, [(s, low(s) + 0.45) for s in sb], [(s, low(s) + 0.05) for s in sb], -IN - 0.1, IN + 0.1, CONC)
        if b.lod < 2:
            for s in (*COLUMNS[:3], *COLUMNS[4:7]):  # (the beams between the ribs)
                h = back(s)
                m.shaft(
                    b,
                    [
                        (h - 1.5, s - 0.25, s + 0.25, -IN - 0.1, IN + 0.1),
                        (h - 0.35, s - 0.25, s + 0.25, -IN - 0.1, IN + 0.1),
                    ],
                    CONC,
                    bottom=True,
                )
        for s, e in ((FEET[0], -1), (FEET[1], 1)):  # (what the feet stand on)
            a, c = sorted((s + e * 2.2, s - e * 0.7))
            m.shaft(b, [(None, a, c, -4.6, 4.6), (low(s) + 0.75, a, c, -4.6, 4.6)], CONC)
    with b.part('columns'):
        for s in COLUMNS:
            on = FEET[0] < s < FEET[1]
            t = z(s) - DEEP + 0.05
            for e in (-1, 1):
                o0, o1 = sorted((e * 3.4, e * 3.95))
                m.shaft(
                    b,
                    [(back(s) - 0.8 if on else None, s - 0.4, s + 0.4, o0, o1), (t, s - 0.4, s + 0.4, o0, o1)],
                    CONC,
                    cap=False,
                )
    with b.part('ends'):
        m.dam(b, end[0] + 0.05, 1.6, 4.2, 4.2, lambda s: z(s) - 0.45, CONC)
        m.dam(b, 176.4, end[1] - 0.05, 4.2, 4.2, lambda s: z(s) - 0.45, CONC)
    if b.lod == 2:
        return
    with b.part('fence'):
        for e in (-1, 1):
            m.rail(
                b,
                0.6,
                end[1] - 0.6,
                lambda s: e * (wide(s) - 0.7),
                2.5,
                2.2,
                IRON,
                base=0.15,
                rows=(1.0, 0.58),
                w=0.06,
                z=lambda s: z(s) + e * float(np.interp(s, (140, 150), (0, 0.1))),
                more=(140.0, 146.0, 150.0, 156.0),
            )
    with b.part('lamps'):
        for s in LAMPS:
            m.mast(b, s, 5.95, 10.45, None, IRON, r=0.09, base=0.1)
            m.beam(b, (s, 5.2, z(s) + 10.5), (s, 6.1, z(s) + 10.5), 0.3, 0.14, IRON)
