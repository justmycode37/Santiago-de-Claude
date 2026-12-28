"""Baltschiederviadukt (Lötschberg, southern ramp, 1911 – 1913; rebuilt for two tracks and with a girder of concrete in place of the lattice one in 1987/88).

Published: three and two arches of stone and a middle span of 50 m between two great piers, in a curve of 360 m; the new girder is of prestressed concrete (de.wikipedia.org/wiki/Baltschiederviadukt).
Measured: swissSURFACE3D 2022, both great piers with their ledges, the arches' piers on the start's side (their backs, too: the arches are 5 m wide and carry the older track), the pier under the second track, edges of the deck, railings, portals.
From a photo whose camera was found by the piers in it: the arches' crowns and widths, the girder's depth (3.05 m under the rails), the post under its middle and the two struts that run from the post's foot to the girder's ends (each to some 0.3 m).
Estimates: the second track's girder beside the arches (2 m deep), and that the arch furthest from the start is as large as the one beside it: no photo shows them.
Looked at, Wikimedia Commons, category "Baltschiederviadukt".
Along the viaduct: metres from the survey's end of the southern track towards Lalden; across: to the right (down the valley), the older track lies 4.5 m to the left."""

import numpy as np
from kit.bridge import Bridge

SUPPORTS = (42.0, 52.2, 61.9, 72.6, 122.6, 131.3)
WIRES = 'the wires between the portals'
STONE, NEW, IRON = 'rubble', 'concrete', 'steel'
at = lambda row, s: float(np.interp(s, *zip(*row)))
LEFT = ((0, 6.9), (45, 6.95), (57, 7.05), (69, 7.4), (84, 7.65), (96, 7.8), (122, 7.8), (143, 7.7))
RIGHT = 2.65
BOX = (-5.4, 0.4)  # the girder's web faces, the post and the struts
ARCHES = (
    ((43.5, 51.3, 2.3), (53.1, 60.9, 2.3), (62.8, 70.3, 2.3)),
    ((124.7, 130.2, 1.85), (132.4, 137.9, 1.85)),
)  # from – to, crown under the rails
PIERS = (
    (51.3, 53.1, 6.2, (0.03, 0.02), (6.75, 0.015)),
    (60.9, 62.8, 6.2, (0.045, 0.03), (6.95, 0.03)),
    (130.2, 132.4, 4.6, (0.02, 0.02), (7.5, 0.02)),
)  # … depth of the springing, how much wider for each metre down, the left face
GREAT = (
    (70.25, 74.9, 6.4, (0.017, 0.042), 73.2),
    (120.6, 124.7, 6.2, (0.045, 0.02), 122.0),
)  # from – to at the ledge, its depth, wider for each metre down, where the part begins that goes on up to the deck
PORTALS = (
    (18.0, -7.5, 7.55),
    (28.1, -7.6, 9.8),
    (44.0, -8.0, 6.95),
    (69.0, -8.0, 6.95),
    (98.0, -8.0, 6.95),
    (125.6, -8.0, 6.95),
)  # along, the left post, height over the rails


def build(b):
    m = Bridge('baltschieder-viadukt')
    z = m.z
    L = lambda s: at(LEFT, s)
    end = m.s1
    one = 23.2
    slab = lambda s: [(-L(s), 0.9), (RIGHT, 0.9)]
    with b.part('deck'):
        m.deck(b, 2.1, RIGHT, 0.9, NEW, kerb=((0, 0), (0.0, 0.3)), only=(0,), between='ballast', s0=m.s0, s1=one)
        m.deck(b, L, RIGHT, 0.9, NEW, kerb=(0.0, 0.3), between='ballast', s0=one, s1=73.0, soffit=slab)
        m.deck(
            b,
            L,
            RIGHT,
            0.95,
            NEW,
            kerb=(0.0, 0.3),
            between='ballast',
            s0=73.0,
            s1=122.2,
            soffit=(
                lambda s: [
                    (-L(s), 0.9),
                    (BOX[0] - 0.5, 1.05),
                    (BOX[0], 1.25),
                    (BOX[0] + 0.02, 3.05),
                    (BOX[1] - 0.02, 3.05),
                    (BOX[1], 1.25),
                    (BOX[1] + 0.5, 1.05),
                    (RIGHT, 0.9),
                ]
            )
            if b.lod < 2
            else (lambda s: [(-L(s), 0.95), (BOX[0], 3.05), (BOX[1], 3.05), (RIGHT, 0.95)]),
        )
        m.deck(b, L, RIGHT, 0.9, NEW, kerb=(0.0, 0.3), between='ballast', s0=122.2, s1=end, soffit=slab)
    with b.part('post'):
        m.shaft(
            b,
            [
                (z(97.8) - 8.6, 96.85, 98.75, BOX[0] + 0.1, BOX[1] - 0.1),
                (z(97.8) - 2.8, 95.7, 100.35, BOX[0] + 0.1, BOX[1] - 0.1),
            ],
            NEW,
            bottom=True,
        )
        for s, t, e in ((97.2, 77.4, -1), (98.4, 118.0, 1)):
            q = lambda x, d: (x, z(x) - d)
            up, low = [q(s, 7.8), q(t, 2.85)], [q(s, 8.52), q(t, 3.55)]
            if e < 0:
                up, low = up[::-1], low[::-1]
            m.rib(b, up, low, BOX[0], BOX[1], NEW)
    with b.part('arches'):
        for row, s0, s1, left in ((ARCHES[0], 43.4, 70.5, 6.8), (ARCHES[1], 124.4, 138.2, 7.5)):
            m.arcade(
                b,
                [(u, v, z((u + v) / 2) - d - (v - u) / 2, z((u + v) / 2) - d) for u, v, d in row],
                s0,
                s1,
                left,
                -1.9,
                lambda s: z(s) - 0.65,
                STONE,
                lean=0.012,
                n=(16, 8, 5),
            )
    with b.part('piers'):
        for u, v, d, (a, c), (l, k) in PIERS:
            t = z((u + v) / 2) - d + 0.02
            h = t - m.ground((u + v) / 2, -4.4, 3, 5.5) + 2.5
            m.shaft(
                b,
                [
                    (t - h, u - a * h, v + c * h, -l - 0.06 - k * h, -1.9 + 0.06 + 0.015 * h),
                    (t, u, v, -l - 0.06, -1.84),
                ],
                STONE,
            )
        for u, v, d, (a, c), w in GREAT:
            t = z((u + v) / 2) - d
            h = t - m.ground((u + v) / 2, -3.5, 6, 11) + 2.5
            m.shaft(
                b, [(t - h, u - a * h, v + c * h, -8.35 - 0.028 * h, 1.5 + 0.026 * h), (t, u, v, -8.35, 1.5)], STONE
            )
            f = u < 100
            m.shaft(
                b,
                [
                    (t - 0.3, u + 0.05 if f else w, w if f else v - 0.05, -8.3, 1.4),
                    (t + d - 0.68, u + 0.05 if f else w, w if f else v - 0.05, -8.25, 1.35),
                ],
                STONE,
            )  # … up to the deck, and the seat of the girder beside it
            if b.lod < 2:
                m.shaft(
                    b,
                    [
                        (t - 0.2, w - 0.2 if f else u + 0.35, v - 0.35 if f else w + 0.2, -7.9, 1.1),
                        (t + d - 2.8, w - 0.2 if f else u + 0.35, v - 0.35 if f else w + 0.2, -7.9, 1.1),
                    ],
                    NEW,
                )
            m.shaft(
                b,
                [
                    (t + d - 0.75, u + 0.05 if f else w, w if f else v - 0.05, -8.25, -7.0),
                    (t + d - 0.27, u + 0.05 if f else w, w if f else v - 0.05, -8.25, -7.0),
                ],
                STONE,
            )
    with b.part('second track'):  # its own girder beside the arches, and what that lies on
        for s0, s1 in ((43.2, 70.6), (124.3, 138.4)):
            m.bar(b, s0, s1, -1.4, 1.5, -2.0, -0.7, NEW)
        m.shaft(b, [(None, 40.6, 43.5, 0.3, 3.4), (z(42) - 1.1, 40.6, 43.5, 0.3, 3.4)], STONE)
    with b.part('ends'):
        top = lambda s: z(s) - 0.62
        m.dam(b, m.s0 + 0.3, one + 0.5, 1.9, 2.35, top, STONE)
        m.dam(b, one + 0.3, 43.46, 6.88, 2.35, top, STONE, lean=(0.012, 0))
        m.dam(b, 137.96, end - 0.3, 7.58, 2.35, top, STONE, lean=(0.012, 0))
    if b.lod == 2:
        return
    with b.part('railings'):
        m.rail(b, 36.0, 137.0, lambda s: -L(s) + 0.1, 1.1, 2.5)
        m.rail(b, 0.5, end - 1.5, RIGHT - 0.1, 1.0, 2.5)
    with b.part('portals'):
        for s, o, h in PORTALS:
            m.beam(b, (s, o, z(s) - 1.2), (s, o, z(s) + h), 0.2, 0.2, IRON)
            m.beam(b, (s, 2.95, z(s) - 1.2), (s, 2.95, z(s) + h), 0.2, 0.2, IRON)
            m.beam(b, (s, o, z(s) + h - 0.25), (s, 2.95, z(s) + h - 0.25), 0.16, 0.16, IRON)
        m.beam(
            b, (28.1, -7.6, z(28) + 8.45), (28.1, 2.95, z(28) + 8.45), 0.16, 0.16, IRON
        )  # (the second one's beam is a double one)
        for s in (28.1, 44.0, 69.0, 98.0, 125.6):
            m.beam(b, (s, -8.0 if s > 30 else -7.6, z(s) - 0.8), (s, -L(s) + 0.2, z(s) - 0.8), 0.25, 0.25, IRON)
            m.beam(b, (s, 2.95, z(s) - 0.8), (s, RIGHT - 0.2, z(s) - 0.8), 0.25, 0.25, IRON)
