"""Charles Kuonen Hängebrücke, Randa (Swissrope, 2017): 494 m of footbridge on ropes over the Dorfbach, the way from Zermatt to Grächen.

Published (de.wikipedia.org/wiki/Charles_Kuonen_Hängebrücke): 494 m long, 65 cm wide, at most 85 m over the ground, ropes of 53 mm, opened on 29 July 2017.
Measured: swissSURFACE3D 2021, some eight points a metre: how the walkway hangs (one height each 10 m, to 5 cm), the ropes over it: 2.9 m high at both ends and 1.55 m in the middle, the handrails, the width between them.
From photos: the posts, the beams along the gratings, the blocks at the ends.
Not here: the net of the sides and the ropes that hold it against the wind.
In the survey the bridge is a straight line from end to end, up to 20 m too high: `bridge-marks.json` has the measured one.
Looked at, Wikimedia Commons: "SWISSROPE SkyWalk Randa 494 m", "… 498 m", "… 499 m", "Hängebrücke Randa".
Along the bridge: metres from the western end; across: to the right."""

import numpy as np
from kit.bridge import Bridge

SUPPORTS = (0.0, 494.0)
STEEL, STONE = 'steel', 'concrete'
ROPES = ((0, 2.9), (20, 2.15), (40, 1.65), (90, 1.55), (420, 1.55), (440, 1.75), (460, 2.15), (494.4, 2.95))  # over it
WIDE = ((0, 0.78), (40, 0.6), (100, 0.52), (400, 0.52), (450, 0.55), (494.4, 0.78))


def build(b):
    m = Bridge('charles-kuonen-bruecke')
    y = m.z
    wide = lambda s: float(np.interp(s, *zip(*WIDE)))
    rope = lambda s: float(np.interp(s, *zip(*ROPES)))
    n = b.pick(50, 25, 10)
    ss = [m.s0 + (m.s1 - m.s0) * i / n for i in range(n + 1)]
    ss = sorted({*ss, *(s for s in m.line.s if b.lod == 0 and min(abs(s - u) for u in ss) > 1)})
    with b.part('walkway'):
        m.run(
            b,
            ss,
            lambda s: (
                [
                    (-0.42, y(s) - 0.16),
                    (0.42, y(s) - 0.16),
                    (0.42, y(s) + 0.06),
                    (0.36, y(s) + 0.06),
                    (0.36, y(s)),
                    (-0.36, y(s)),
                    (-0.36, y(s) + 0.06),
                    (-0.42, y(s) + 0.06),
                ]
                if b.lod == 0
                else [(-0.42, y(s) - 0.16), (0.42, y(s) - 0.16), (0.42, y(s)), (-0.42, y(s))]
            ),
            STEEL,
            crease=0,
        )
    with b.part('ends'):
        for s0, s1, z in ((m.s0 - 2.2, m.s0 + 0.6, y(m.s0)), (m.s1 - 0.6, m.s1 + 2.2, y(m.s1))):
            m.shaft(b, [(None, s0, s1, -1.15, 1.15), (z - 0.03, s0, s1, -1.15, 1.15)], STONE)
    if b.lod == 2:
        return
    with b.part('ropes'):
        for k in (-1, 1):
            w = b.pick(0.045, 0.06)
            m.run(
                b,
                ss,
                lambda s: [
                    (k * wide(s) - w, y(s) + rope(s) - 1.4 * w),
                    (k * wide(s) + w, y(s) + rope(s) - 1.4 * w),
                    (k * wide(s), y(s) + rope(s) + 0.4 * w),
                ],
                STEEL,
                ends=False,
                crease=0,
            )
            if b.lod == 0:
                m.run(
                    b,
                    ss,
                    lambda s: [(k * 0.5 - 0.025, y(s) + 1.1), (k * 0.5 + 0.025, y(s) + 1.1), (k * 0.5, y(s) + 1.15)],
                    STEEL,
                    ends=False,
                    crease=0,
                )
    if b.lod:
        return
    with b.part('posts'):
        n = 124
        for i in range(n + 1):
            s = 0.3 + (m.s1 - 0.6) * i / n
            big = i % 3 == 0
            for k in (-1, 1):
                m.stick(
                    b,
                    (s, k * 0.42, y(s) - 0.1),
                    (s, k * wide(s), y(s) + rope(s)),
                    0.1 if big else 0.06,
                    (0, k, 0),
                    0.07 if big else 0.05,
                    STEEL,
                )
