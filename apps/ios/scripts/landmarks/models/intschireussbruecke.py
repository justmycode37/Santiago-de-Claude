"""Intschireussbrücke, Gurtnellen (Gotthard railway): two beams of concrete, one under each track, on two tall piers over the Reuss, where the iron bridge of 1881 and 1908 stood before.

Published (commons.wikimedia.org, "ReinforcedIntschiReussBridge…", from Röll's encyclopedia of 1914): the old one's rails 76.5 m over the river; it had one span, today's has three.
Measured: swissSURFACE3D 2019/2020: the deck's edges and how deep the beams are, both piers with their lean and their feet, the four portals of the overhead line, one over each support.
From photos: that a slab stands out over the beams, the railings. Assumed: how wide each beam is, and the gap between them for the footpath.
Looked at, Wikimedia Commons: "Intschireussbruecke", "SBB Re 4-4 II Intschireussbrücke".
Along the bridge: metres from the lower (northern) end of the western track; across: to the right, where the other track is."""

from kit.bridge import Bridge

CONC = 'concrete'
PIERS = ((35.95, 1.45), (66.2, 1.6))  # the middle and half the thickness
SUPPORTS = (35.95, 66.2)
FIRST, LAST = 6.1, 95.9  # where the beams rest on the rock
PORTALS = (5.95, 35.8, 66.2, 95.9)
DEEP = 2.75


def build(b):
    m = Bridge('intschireussbruecke')
    z = m.z
    soffit = (
        (lambda s: [(-3.5, 0.25), (-2.2, 0.5), (5.1, 0.5), (6.45, 0.25)])
        if b.lod < 2
        else (lambda s: [(-3.0, DEEP), (5.9, DEEP)])
    )
    with b.part('deck'):
        m.deck(b, 3.5, 6.45, 0.4, CONC, kerb=(0.25, 0.35), between='ballast', soffit=soffit)
    with b.part('beams'):
        for o0, o1 in ((-2.2, 0.6), (2.3, 5.1)) if b.lod == 0 else ((-2.2, 5.1),) if b.lod == 1 else ():
            m.run(
                b,
                m.stations(b, FIRST - 0.6, LAST + 0.6),
                lambda s: [(o0, z(s) - DEEP), (o1, z(s) - DEEP), (o1, z(s) - 0.4), (o0, z(s) - 0.4)],
                [CONC, CONC, None, CONC],
                ends=CONC,
            )
    with b.part('piers'):
        for s, a in PIERS:
            foot = z(s) - 22.0
            m.shaft(
                b,
                [(foot - 1.0, s - a - 0.15, s + a + 0.15, -3.95, 6.55), (z(s) - DEEP + 0.05, s - a, s + a, -3.2, 5.8)],
                CONC,
            )
            m.shaft(b, [(None, s - a - 0.9, s + a + 0.9, -4.6, 7.7), (foot, s - a - 0.9, s + a + 0.9, -4.6, 7.7)], CONC)
    with b.part('ends'):
        m.shaft(b, [(None, 0.6, FIRST, -3.35, 6.3), (z(3) - 0.42, 0.6, FIRST, -3.35, 6.3)], 'rubble')
        m.shaft(b, [(None, LAST, 106.9, -3.35, 6.3), (z(LAST) - 0.42, LAST, 106.9, -3.35, 6.3)], CONC)
    if b.lod == 2:
        return
    with b.part('railings'):
        for o in (-3.32, 6.27):
            m.rail(b, 0.6, 106.8, o, 1.0, 2.5, base=0.25)
    with b.part('portals'):
        for s in PORTALS:
            for o in (-3.3, 6.25):
                m.beam(b, (s, o, z(s) + 0.2), (s, o, z(s) + 7.6), 0.24, 0.24, 'steel')
            m.beam(b, (s, -3.3, z(s) + 7.35), (s, 6.25, z(s) + 7.35), 0.26, 0.3, 'steel')
            if b.lod == 0:
                for o in (0.0, 3.6):
                    m.beam(b, (s, o + 1.2, z(s) + 7.25), (s, o + 1.2, z(s) + 5.6), 0.08, 0.08, 'steel')
                    m.beam(b, (s, o + 1.2, z(s) + 5.75), (s, o, z(s) + 5.65), 0.06, 0.06, 'steel')
