"""Poyabrücke, Fribourg (GVH, 2009 – 2014), the road over the Saane.

Published: 851.6 m in spans of 35, 45, 47, 50, 54, 86, 196, 86, three of 54, 51 and 39.6 m from the east, 19.25 m wide, girders 2.05 m high and 1.05 m in the cabled part (Structurae; fib-CH, "4 bridges", 2014; fr.ch).
Measured: swissSURFACE3D. It sees the deck and its windscreens (3 m), the pylons from the deck up at every height and the shafts under them, each of the 56 stays, and the roof over the western part from below its
first edge to the tunnel. The pylons stand 196 m apart in it; one pier of the western part shows itself, too, where the published spans put it.
From photos: how a pylon's legs come together again under the deck, the piers' heads. A usual value: the distance of the struts under the roof (6.2 m).
Looked at, Wikimedia Commons, search "Pont de la Poya Fribourg".
Along the bridge: metres from the survey's eastern end; across: to the right."""

import numpy as np
from kit.bridge import Bridge

AXIS = '0+1'
PYLONS = ((324.55, 0.9), (520.6, -0.05))  # (along, across: the road does not lie in the bridge's middle)
PIERS = (42.5, 87.5, 134.5, 184.5, 238.5, 606.6, 660.6, 714.6, 768.6, 819.6)
SUPPORTS = tuple(sorted(PIERS + tuple(p for p, _ in PYLONS)))
STONE = 'concrete'
LEFT = (
    (0, 11.0),
    (165, 11.0),
    (195, 9.4),
    (222, 8.3),
    (300, 8.4),
    (370, 8.9),
    (460, 9.25),
    (520, 9.6),
    (610, 9.8),
    (875, 9.8),
)
RIGHT = ((0, 11.0), (300, 10.9), (340, 10.6), (400, 10.25), (460, 10.0), (520, 9.65), (610, 9.45), (875, 9.6))
JOINT = 698.71  # here the survey's two pieces of the road meet
SCREEN = 2.35  # so far inside the edge the windscreen stands
ROOF = ((697.2, 5.66), (810, 5.62), (830, 6.2), (858, 7.0))


IGNORE = [
    (x - 1.2, y - 1.2, x + 1.2, y + 1.2, why)
    for x, y, why in (
        (195.8, -224.0, 'a lamp, 8 m high, one of a row; the model has none'),
        (-126.7, 112.2, 'a lamp, 8 m high, one of a row; the model has none'),
        (152.0, -204.9, 'a traffic sign on its arm'),
        (151.5, -206.3, 'a traffic sign on its arm'),
    )
]
IGNORE.append(
    (
        [(-316.3, 260.0), (-285.9, 304.6), (-309.4, 319.1), (-336.4, 272.3)],
        600.1,
        604.6,
        'the broad cover of the tunnel behind the end of the bridge, 2.4 m higher than the bridge\'s roof',
    )
)


def left(s):
    return float(np.interp(s, *zip(*LEFT)))


def right(s):
    return float(np.interp(s, *zip(*RIGHT)))


def middle(s):
    return (right(s) - left(s)) / 2


def roof(s):
    return float(np.interp(s, *zip(*ROOF)))


def build(b):
    m = Bridge('poyabruecke', AXIS)
    z = m.z
    near = b.lod == 0
    deep = lambda s: float(np.interp(s, (225, 245, 600, 620), (2.45, 1.55, 1.55, 2.45)))

    def soffit(s):
        c, l, r, d = middle(s), left(s), right(s), deep(s)
        return (
            [
                (-l, 1.15),
                (-l + 0.35, 1.35),
                (c - 5.0, 1.35),
                (c - 4.6, d),
                (c + 4.6, d),
                (c + 5.0, 1.35),
                (r - 0.35, 1.35),
                (r, 1.15),
            ]
            if b.lod < 2
            else [(-l, 1.3), (c - 4.6, d), (c + 4.6, d), (r, 1.3)]
        )

    with b.part('deck'):
        body = lambda s0, s1, only, more=(): m.deck(
            b,
            lambda s: left(s) - 0.7,
            lambda s: right(s) - 0.7,
            1.5,
            STONE,
            soffit=soffit,
            only=only,
            s0=s0,
            s1=s1,
            more=more,
        )
        body(
            m.s0,
            JOINT,
            (0, 2) if b.lod < 2 else (0,),
            [s for s, _ in LEFT + RIGHT] + [225, 245, 600, 620] if b.lod < 2 else [165, 222, 340, 520],
        )
        body(JOINT, 767.0, (1, 3))
        body(770.4, m.s1, (1,))  # (in the west the footway goes off to the slope)
        m.deck(
            b,
            5.0,
            lambda s: right(s) - 0.7,
            1.5,
            STONE,
            soffit=lambda s: [(-5.0, 2.45), (4.6, 2.45), (5.0, 1.35), (right(s), 1.15)],
            only=(1,),
            s0=767.0,
            s1=770.4,
        )
        y = z(768.0) - 0.305
        m.shaft(b, [(y - 1.0, 767.0, 770.4, -13.4, -4.9), (y, 767.0, 770.4, -13.4, -4.9)], STONE, bottom=True)
    with b.part('piers'):
        for p in PIERS:
            c, t = middle(p), z(p) - deep(p) + 0.05
            g = m.ground(p, c, 2.2, 5.2)
            h = min(4.2, max(1.0, (t - g) * 0.5))
            m.tower(b, p, [(None, 2.2, 5.2), (t - h, 2.2, 5.2), (t, 2.2, 9.0)], STONE, o=c)
    with b.part('pylons'):
        for p, c in PYLONS:
            d = z(p)
            a = 2.07
            side = lambda e, u, v: tuple(sorted((c + e * u, c + e * v)))
            m.shaft(
                b,
                [
                    (None, p - a, p + a, c - 4.72, c + 4.72),
                    (d - 13.6, p - a, p + a, c - 4.72, c + 4.72),
                    (d - 10.6, p - a, p + a, c - 6.05, c + 6.05),
                ]
                if b.lod < 2
                else [(None, p - a, p + a, c - 4.72, c + 4.72), (d - 11, p - a, p + a, c - 5.8, c + 5.8)],
                STONE,
            )
            for e in (-1, 1):
                m.shaft(
                    b,
                    [
                        (d - 11.6, p - a, p + a, *side(e, 0.05, 5.6)),
                        (d - 2.4, p - a, p + a, *side(e, 6.3, 10.35)),
                        (d - 0.6, p - a, p + a, *side(e, 6.95, 10.95)),
                        (d + 1.0, p - a, p + a, *side(e, 6.9, 10.75)),
                        (d + 22.4, p - a, p + a, *side(e, 0.0, 3.05)),
                    ],
                    STONE,
                    cap=False,
                )
            m.shaft(
                b,
                [
                    (d + 20.6, p - a, p + a, c - 3.7, c + 3.7),
                    (d + 22.4, p - a, p + a, c - 3.05, c + 3.05),
                    (d + 26.2, p - a, p + a, c - 2.6, c + 2.6),
                    (d + (37.7 if p < 400 else 37.4), p - a, p + a, c - 1.72, c + 1.72),
                ]
                if b.lod < 2
                else [
                    (d + 20.6, p - a, p + a, c - 3.6, c + 3.6),
                    (d + (37.7 if p < 400 else 37.4), p - a, p + a, c - 1.72, c + 1.72),
                ],
                STONE,
                bottom=True,
            )
    with b.part('stays'):
        for p, c in PYLONS:
            for i in range(7) if b.lod < 2 else (0, 2, 4, 6):
                for k in (-1, 1):
                    x = 18.8 + 11.75 * i
                    s = p + k * x
                    h = 22.6 + 2.03 * i + (0.9 if p < 400 else 0)
                    for o, q in ((-left(s) + 1.15, c - 1.3), (right(s) - 1.15, c + 1.3)):
                        e = 0.17 if b.lod < 2 else 0.3
                        m.beam(b, (p + k * 1.9, q, z(p) + h), (s, o, z(s) + 0.1), e, e, 'white-metal', caps=False)
    with b.part('windscreens'):
        for s0, s1 in ((46.0, 322.4), (326.7, 518.4), (522.8, 697.0)):
            for e in (-1, 1):
                m.rail(
                    b,
                    5.0 if s0 < 50 else s0,
                    s1,
                    (lambda s: -left(s) + SCREEN) if e < 0 else (lambda s: right(s) - SCREEN),
                    2.75,
                    6.0,
                    rows=(1.0, 0.66, 0.33),
                    w=0.09,
                )
    with b.part('roof'):
        o0, o1 = -9.6, 9.05
        t = lambda s: z(s) + roof(s)
        m.run(
            b,
            m.stations(b, 697.2, 858.0, None, [s for s, _ in ROOF[1:-1]]),
            lambda s: [
                (o0, t(s) - 0.3),
                (o0 + 0.6, t(s) - 0.5),
                (o1 - 0.6, t(s) - 0.4),
                (o1, t(s) - 0.15),
                (o1 - 0.2, t(s) + 0.13),
                (0.0, t(s)),
                (o0 + 0.2, t(s) - 0.05),
            ],
            'aluminium',
        )  # (not 'steel': from above so dark a tone looks like a road)
        n = b.pick(26, 13, 0)
        at = lambda i: 698.4 + 155.0 * i / max(n, 1)
        for i in range(n + 1 if n else 0):
            for e in (-1, 1):
                o, u = (-9.0, o0 + 1.3) if e < 0 else (8.75, o1 - 1.3)
                s = at(i)
                foot = (s, o, z(s) - 0.45)
                m.beam(b, foot, (s, u, t(s) - 0.4), 0.22, 0.22, 'steel', caps=False)
                if i and not (e < 0 and at(i - 1) < 768.7 < s):
                    r = at(i - 1)
                    m.beam(
                        b, foot, (r + 0.3, u, t(r) - 0.4), 0.22, 0.22, 'steel', caps=False
                    )  # (none across the way out to the side)
        for s0, s1, o in ((697.4, 766.8, -7.45), (770.6, 857.0, -7.45), (697.4, 857.0, 7.2)):
            m.rail(b, s0, s1, o, 1.6, 6.2, rows=(1.0, 0.5), w=0.09)
