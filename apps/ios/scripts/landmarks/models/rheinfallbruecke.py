"""Rheinbrücke bei Laufen, also called Rheinfallbrücke (Rheinfallbahn, Carl Ruland, 1855/56; walkways on both sides since 1957 – 1959).

Published (de.wikipedia.org/wiki/Rheinbrücke_bei_Laufen): 177 m long, nine arches 12 – 18 m wide and a small one of 6 m on the left bank, piers up to 18.6 m apart, not quite straight; vaults some 4 m wide; trough of concrete with
two walkways of 1.4 m, 7.6 m wide in all.
Measured: swissSURFACE3D: the northern face with the lower half of its arches, the plinths' tops, faces and widths, the bend of the masonry and of the deck, trough, walkways, railings, portals.
From a photo whose camera was found by the plinths in it: the arches' crowns (to some 0.2 m).
Estimates: the plinths' southern side (rounded, by that photo), the first arch's foot on the left bank.
Looked at, Wikimedia Commons, category "Eisenbahnbrücke am Rheinfall".
Along the bridge: metres from the end at Laufen to the one at Neuhausen; across: to the right (up the river)."""

import numpy as np
from kit.bridge import Bridge

SUPPORTS = (18.0, 37.0, 52.8, 70.2, 86.3, 102.6, 121.1, 137.4, 153.5, 169.5)
IGNORE = [([(-82.8, -3.5), (-80.6, -3.4), (-80.5, -5.1), (-82.7, -5.2)], 390.2, 396.6, 'a post in the crown of a tree')]
WIRES = 'the wires between the portals'
STONE, NEW, IRON = 'rubble', 'concrete', 'steel'
at = lambda row, s: float(np.interp(s, *zip(*row)))
DECK = (
    (20, 0.15),
    (40, 0.25),
    (65, 0.43),
    (100, 0.5),
    (112, 0.5),
    (130, 0.4),
    (150, 0.28),
    (175, 0.25),
)  # how far right of the track the middle of the deck lies
BODY = (
    (18, 0.37),
    (37, 0.37),
    (52.8, 0.15),
    (70, 0.37),
    (86.4, 0.53),
    (102.7, 0.68),
    (121, 0.62),
    (137, 0.5),
    (153.6, 0.45),
    (170, 0.4),
)  # … and that of the masonry
PLINTHS = (
    (34.85, 39.05),
    (50.4, 55.1),
    (68.9, 71.5),
    (85.05, 87.6),
    (101.2, 103.9),
    (119.7, 122.45),
    (136.05, 138.7),
    (152.1, 154.85),
)
LEDGE, SPRING = (
    6.2,
    6.9,
)  # metres under the rails: the plinths' tops, and the middle of the arches' ellipses (inside the plinths)
ARCHES = (
    (18.55, 35.0, 1.9),
    (38.62, 50.85, 1.85),
    (54.75, 69.05, 1.95),
    (71.08, 85.55, 1.8),
    (87.18, 101.95, 1.8),
    (103.48, 120.05, 1.85),
    (121.78, 136.4, 1.7),
    (137.78, 152.8, 1.65),
    (154.38, 168.5, 1.75),
)  # from – to, crown


def build(b):
    m = Bridge('rheinfallbruecke')
    z = m.z
    d = m.aside(lambda s: at(DECK, s))
    q = m.aside(lambda s: at(BODY, s))
    top = lambda s: z(s) - 0.6
    with b.part('deck'):
        d.deck(b, 2.35, 2.35, 0.8, NEW, kerb=(0.2, 0.25), only=(0,), between='ballast')
        for i, s0, s1, k in ((1, 0.35, 179.3, 1), (2, 22.25, 180.2, -1)):
            l, r = (-2.3, 3.8) if k > 0 else (3.8, -2.3)
            d.deck(
                b,
                l,
                r,
                0.7,
                NEW,
                only=(i,),
                s0=s0,
                s1=s1,
                soffit=lambda s, l=l, r=r, k=k: [(-l, 0.78 if k > 0 else 0.58), (r, 0.58 if k > 0 else 0.78)],
            )
    with b.part('arches'):
        q.arcade(
            b,
            [(3.55, 9.85, z(6.7) - 3.9, z(6.7) - 1.15)],
            1.0,
            13.0,
            2.0,
            2.0,
            top,
            STONE,
            n=(12, 6, 4),
            shape='ellipse',
        )
        q.arcade(
            b,
            [(u, v, z((u + v) / 2) - SPRING, z((u + v) / 2) - c) for u, v, c in ARCHES],
            13.0,
            171.0,
            2.0,
            2.0,
            top,
            STONE,
            n=(16, 10, 6),
            shape='ellipse',
        )
    with b.part('plinths'):
        for u, v in PLINTHS:
            t = z((u + v) / 2) - LEDGE
            g = m.ground((u + v) / 2, 0.4, v - u, 5) - 2.5
            c = 0.55
            ring = lambda y: (
                lambda e: [
                    q.line.P(s, o, y)
                    for s, o in (
                        (u, -2.3 - e),
                        (u, 1.95 + e),
                        *(((u + c, 2.5 + e), (v - c, 2.5 + e)) if b.lod < 2 else ()),
                        (v, 1.95 + e),
                        (v, -2.3 - e),
                    )
                ]
            )((t - y) * 0.06)
            b.rings([ring(g), ring(t)], STONE, cap1=STONE)
    with b.part('ends'):
        under = lambda s: z(s) - 0.65
        for s0, s1 in ((0.6, 3.6), (9.75, 18.7), (168.4, 188.3), (191.9, m.s1 - 0.1)):
            q.dam(b, s0, s1, 1.97, 1.97, under, STONE)
    if b.lod == 2:
        return
    with b.part('railings'):
        for k, s0 in ((-1, 22.5), (1, 0.6)):
            d.rail(b, s0, 179.0, k * 3.72, 1.2, 2.5, base=-0.3)
            d.rail(b, s0, 179.0, k * 2.22, 0.95, 3.0, base=0.2, rows=(1.0,))
    with b.part('portals'):
        for s in (14.9, 52.7, 102.5, 153.4):
            for k in (-1, 1):
                d.beam(b, (s, k * 3.93, z(s) - 0.6), (s, k * 3.93, z(s) + 7.6), 0.2, 0.2, IRON)
            d.beam(b, (s, -3.9, z(s) + 7.2), (s, 3.9, z(s) + 7.2), 0.16, 0.16, IRON)
