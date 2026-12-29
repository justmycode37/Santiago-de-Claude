"""Triftbrücke, Gadmen (2009): a footbridge on ropes high over the gorge below the lake of the Trift glacier, on the way to the Trift hut.

Published (de.wikipedia.org/wiki/Triftbrücke): some 170 m long; two carrying ropes on each side as high as the walkway, two more as handrails, joined by steel fittings; its eastern head lies some 16 m higher.
Measured: swissSURFACE3D 2023: how the walkway hangs (up to 0.3 m under the survey's line: `bridge-marks.json` has the measured one), its middle and its width with the carrying ropes.
From photos: the planks, the handrails, higher towards both ends, the posts there; the scan has nothing of what is over the walkway.
Not here: the ropes that hold it against the wind, the net of the sides.
Looked at, Wikimedia Commons: "Neue Triftbruecke Sicht von Westen 01 09", "Triftbrücke - panoramio (1)", "… (2)", "Triftbrücke Büsch".
Along the bridge: metres from the western end; across: to the right."""

import numpy as np
from kit.bridge import Bridge

SUPPORTS = (0.0, 168.0)
STEEL, WOOD, STONE = 'steel', 'wood', 'concrete'
O = -0.25  # the walkway's middle, from the survey's line
RAIL = ((0, 2.0), (22, 1.35), (50, 1.1), (118, 1.1), (146, 1.35), (168.2, 2.0))  # the handrails over it


def build(b):
    m = Bridge('triftbruecke')
    z = m.z
    high = lambda s: float(np.interp(s, *zip(*RAIL)))
    ss = m.stations(b, m.s0, m.s1, b.pick(6, 12, 28))
    y = lambda s: float(np.interp(s, ss, [z(u) for u in ss]))
    with b.part('walkway'):
        m.run(
            b,
            ss,
            lambda s: [(O - 0.45, z(s) - 0.12), (O + 0.45, z(s) - 0.12), (O + 0.45, z(s)), (O - 0.45, z(s))],
            WOOD,
            crease=0,
        )
        if b.lod < 2:
            for k in (-1, 1):
                m.run(
                    b,
                    ss,
                    lambda s: [
                        (O + k * 0.62 - 0.08, z(s) - 0.1),
                        (O + k * 0.62 + 0.08, z(s) - 0.1),
                        (O + k * 0.62, z(s) + 0.05),
                    ],
                    STEEL,
                    crease=0,
                )
    with b.part('ends'):
        for s0, s1, h in ((m.s0 - 1.5, m.s0 + 0.5, z(m.s0)), (m.s1 - 0.5, m.s1 + 1.5, z(m.s1))):
            m.shaft(b, [(None, s0, s1, O - 1.0, O + 1.0), (h - 0.03, s0, s1, O - 1.0, O + 1.0)], STONE)
    if b.lod == 2:
        return
    with b.part('ropes'):
        for k in (-1, 1):
            for f in b.pick((1.0, 0.5), (1.0,)):
                w = 0.03 if b.lod == 0 else 0.05
                out = lambda s: O + k * (0.62 + 0.14 * f)
                m.run(
                    b,
                    ss,
                    lambda s: [
                        (out(s) - w, z(s) + f * high(s) - w),
                        (out(s) + w, z(s) + f * high(s) - w),
                        (out(s), z(s) + f * high(s) + 0.5 * w),
                    ],
                    STEEL,
                    ends=False,
                    crease=0,
                )
    if b.lod:
        return
    with b.part('fittings'):
        for i in range(57):
            s = 0.2 + (m.s1 - 0.4) * i / 56
            big = i in (0, 56)
            for k in (-1, 1):
                m.stick(
                    b,
                    (s, O + k * 0.62, y(s) - 0.1),
                    (s, O + k * 0.76, y(s) + high(s) + (0.15 if big else 0)),
                    0.16 if big else 0.04,
                    (0, k, 0),
                    0.12 if big else 0.04,
                    STEEL,
                )
