"""Teufelsbrücken, Schöllenen: the third (1955 – 1956, on the Gotthard road) and the second (1820 – 1830, now a footpath), two arches of granite over the Reuss.

Published (de.wikipedia.org/wiki/Schöllenen, .../Teufelsbrücke_(Schöllenen)): the second built 1820 – 1830, the third 1958 opened; the first fell in 1888.
Measured: swissSURFACE3D 2020: both decks with their edges, pavements and parapets, the walls of both at every depth, the back of the third one's arch (a part of a circle of 74.1 m, its middle at 41.1 m), the
second one's round arch, the pier and the passage at the northern end.
From photos: the ring of cut stone, the passage's arch and height, the window beside the tunnel, the ledge under the second one's southern pier.
Not here: the two small arches and the long wall by which the footpath goes on: the survey's piece ends before them, they are the land's.
Looked at, Wikimedia Commons: "2.und3.Brücke", "Dritte Teufelsbrücke Reuss Andermatt UR 20130607-jag9889", "Schöllenen Brücken", "Teufelsbruecken Schoellenen 02 11", "Teufelsbrücke (Devil's Bridge) high in the Swiss Alps".
Along the bridge: metres from the tunnel (Andermatt's side) northwards on the third one, whose middle line is the road's; the second one along its own path, from the rock."""
import math
import numpy as np
from kit.bridge import Bridge, PAINT

CUT, STONE = 'granite', 'rubble'
SUPPORTS = (1.5, 36.0, 60.0, 71.0)
LEFT, RIGHT = 4.75, 4.2                                            # the third one's walls
MID, ROUND, CROWN, FEET = 41.1, 74.1, 1403.42, (2.9, 67.2)         # its arch: a part of a circle
DOOR = (74.2, 77.5, 1402.7, 1404.35)                               # the passage: from – to, where it is round from, its top
arch = lambda s: CROWN - ROUND + math.sqrt(ROUND * ROUND - (s - MID) ** 2)
OLD = (4.6, 22.0, 1384.1, 1392.8)                                  # the second one's arch, along the path


def build(b):
    m = Bridge('teufelsbruecke'); z = m.z; under = lambda s: z(s) - 0.5; end = m.ends(0); near = b.lod == 0
    with b.part('deck'):
        m.deck(b, LEFT + 0.2, RIGHT + 0.25, 0.55, CUT, kerb=((0.35, 1.65), (0.16, 1.1)), only=(0,), between=('road', PAINT), edge='paving', s0=end[0], s1=end[1], soffit=lambda s: [(-LEFT - 0.2, 0.3), (-LEFT + 0.1, 0.55), (RIGHT - 0.1, 0.55), (RIGHT + 0.25, 0.3)])
    with b.part('arch'):
        a, c = FEET; n = b.pick(30, 14, 8); ss = [a + (c - a) * i / n for i in range(n + 1)]
        m.rib(b, [(s, under(s) + 0.02) for s in ss], [(s, arch(s)) for s in ss], -LEFT, RIGHT, CUT)
        if b.lod < 2:
            for o0, o1 in ((-LEFT - 0.1, -LEFT + 0.3), (RIGHT - 0.3, RIGHT + 0.1)): m.rib(b, [(s, min(arch(s) + 1.05, under(s) - 0.2)) for s in ss], [(s, arch(s) - 0.03) for s in ss], o0, o1, CUT)
            r = [m.line.P(s, -LEFT - 0.03, z(5.6) + h) for s, h in ((5.0, -6.0), (5.0, -4.2), (6.2, -4.2), (6.2, -6.0))]; b.face(r[::-1], 'dark')
    with b.part('ends'):
        m.dam(b, end[0] + 0.05, FEET[0] + 0.05, LEFT, RIGHT, lambda s: under(s) + 0.02, CUT, deep=4)
        m.dam(b, FEET[1] - 0.05, DOOR[0], LEFT, RIGHT, lambda s: under(s) + 0.02, CUT)
        m.arcade(b, [DOOR], DOOR[0] - 0.1, DOOR[1] + 0.1, LEFT, RIGHT, lambda s: under(s) + 0.02, CUT, n=(10, 6, 4), ends=True)
        m.dam(b, DOOR[1], end[1] - 0.05, LEFT, RIGHT, lambda s: under(s) + 0.02, CUT)
    q = m.along(1); y = q.z; low = lambda s: y(s) - 0.4; s0, s1 = q.s0, q.s1
    with b.part('old deck'):
        q.deck(b, 3.55, 3.0, 0.45, STONE, kerb=(0.8, 0.45), only=(1,), between='paving')
    with b.part('old arch'):
        a, c, spring, crown = OLD; q.arcade(b, [OLD], a - 1.6, c + 0.3, 3.45, 2.9, lambda s: low(s) + 0.02, STONE, n=(18, 10, 6), shape='ellipse', ends=True)
        q.dam(b, s0 + 0.05, a - 1.5, 3.45, 2.9, lambda s: low(s) + 0.02, STONE)
        h = y(a) - 6.2; q.shaft(b, [(None, 0.4, a + 0.6, -5.5, 5.2), (h, 0.8, a, -4.7, 4.5)], STONE); q.shaft(b, [(h - 0.1, 1.0, a, -3.45, 2.9), (spring + 0.05, 1.0, a, -3.45, 2.9)], STONE)
        q.dam(b, c, s1 - 0.05, 3.6, 3.05, lambda s: low(s) + 0.01, STONE, lean=(0.16, 0.15), step=b.pick(3, 1.5, 3))
    if b.lod == 2: return
    with b.part('railings'):
        for o, h in ((-4.55, 0.35), (4.22, 0.14)): m.rail(b, 1.0, end[1] - 0.4, o, 0.95 if o < 0 else 1.05, 1.5, 'steel', base=h, rows=(1.0, 0.14), w=0.05)
