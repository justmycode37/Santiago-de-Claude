"""Lorraineviadukt, Bern (1937 – 1941): the four tracks from the Wylerfeld to the station, on a frame of concrete, a slab on short supports and, over the Aare, one arch of 150 m.

Published (de.wikipedia.org/wiki/Lorraineviadukt, structurae.net 20017323): four parts of 400, 199, 327 and 199 m; the second a slab on supports 7.5 to 11 m apart; the arch 150 m wide and 33 m high, a box of three cells, 5.0 m deep at its feet and 3.2 m at its crown.
Measured: swissSURFACE3D: the deck's edges and the raised way along the river side; the arch's upper and lower edge from its feet to where the deck begins to hide them; the columns at the Aare, their places, thickness and how far they reach across; the portals of the overhead line and how high their posts go.
The cadastral survey (Amtliche Vermessung, canton Bern): the columns of the first part and those before and behind the arch, the block and the walls of the last part.
From photos: the four beams under the deck with their straight haunches, the beams between them.
Usual, not measured: the depth of the beams (3.5 m); where the supports of the slab stand and how thick they are.
Looked at, Wikimedia Commons: "Bern, Eisenbahnbrücke über die Aare", "SBB Aarebruecke Bern 01 10", "Viadukt-Talwegmulde", "RailCare 2019 Lorraine Viaduct".
Along the bridge: metres on the track at the river side from the Wylerfeld to the station; across: to the right, where the river comes from."""

import numpy as np
from kit.bridge import Bridge

CONC = 'concrete'
R, L = 3.05, -14.4  # the deck's edges
NORTH = [
    27.0,
    53.9,
    81.0,
    108.3,
    135.7,
    163.0,
    190.4,
    217.7,
    245.3,
    272.7,
    300.0,
    327.6,
    354.9,
    382.1,
    409.4,
]  # the first part's columns
AARE = [
    (605.6, 2.4),
    (632.8, 2.3),
    (659.6, 2.5),
    (686.5, 2.8),
    (713.4, 3.2),
    (734.4, 1.7),
    (751.9, 1.4),
    (833.6, 1.6),
    (851.3, 1.7),
    (872.2, 2.8),
    (899.1, 2.7),
]  # middle and thickness
ON = (734.4, 751.9, 833.6, 851.3)  # these stand on the arch
SLAB = [418.4 + 9.36 * i for i in range(20)]  # the second part's supports
BLOCK = (925.0, 936.1)  # between the third part and the last
LAST = [954.7, 977.5, 1000.2]  # the last part's walls, as far as it is here
ARCH = (
    (714, 501.3, 493.9),
    (720, 507.4, 500.8),
    (725, 512.0, 506.1),
    (730, 516.1, 510.8),
    (740, 523.1, 518.7),
    (750, 528.6, 524.8),
    (760, 532.7, 529.3),
    (770, 535.6, 532.5),
    (780, 537.4, 534.4),
    (791.8, 538.3, 535.2),
    (800, 538.0, 535.0),
    (810, 536.8, 533.6),
    (820, 534.5, 531.1),
    (830, 531.0, 527.3),
    (840, 526.3, 522.1),
    (850, 520.2, 515.4),
    (855, 516.5, 511.4),
    (860, 512.5, 506.8),
    (871, 501.8, 495.0),
)  # along, upper and lower edge
WHY = 'a train that stood on the viaduct when the scan was flown'
IGNORE = [
    (
        [
            (13.9, 8.6),
            (13.4, -16.3),
            (12.1, -53.1),
            (10.5, -74.6),
            (9.5, -82.5),
            (4.6, -81.9),
            (5.5, -74.1),
            (7.1, -52.8),
            (8.4, -16.2),
            (8.9, 8.7),
        ],
        539.6,
        543.8,
        WHY,
    ),
    (
        [
            (-13.6, -182.2),
            (-15.9, -189.0),
            (-25.2, -213.9),
            (-58.8, -301.5),
            (-63.5, -299.7),
            (-29.9, -212.1),
            (-20.6, -187.3),
            (-18.4, -180.6),
        ],
        540.7,
        544.9,
        WHY,
    ),
    (
        [
            (-78.4, -318.6),
            (-108.3, -396.4),
            (-118.4, -420.7),
            (-122.5, -430.2),
            (-126.5, -428.5),
            (-122.4, -419.1),
            (-112.3, -394.8),
            (-82.4, -317.1),
        ],
        540.9,
        544.9,
        WHY,
    ),
    (
        [
            (24.5, 227.8),
            (22.7, 219.7),
            (19.4, 201.2),
            (16.6, 179.2),
            (15.7, 168.8),
            (12.4, 169.0),
            (13.2, 179.5),
            (16.1, 201.7),
            (19.4, 220.3),
            (21.2, 228.6),
        ],
        540.7,
        545.5,
        WHY,
    ),
    (
        [
            (15.7, 168.8),
            (15.0, 159.3),
            (13.8, 135.0),
            (13.7, 126.9),
            (10.3, 127.0),
            (10.4, 135.1),
            (11.6, 159.6),
            (12.4, 169.0),
        ],
        540.2,
        544.8,
        WHY,
    ),
    ([(13.6, 127.0), (12.4, 60.9), (9.0, 61.0), (10.2, 127.0)], 539.6, 544.4, WHY),
    ([(12.4, 60.9), (11.3, 5.4), (11.2, 0.9), (7.8, 1.0), (7.9, 5.5), (9.0, 61.0)], 539.3, 543.7, WHY),
    ([(11.2, 0.9), (9.6, -47.1), (6.2, -46.9), (7.8, 1.0)], 539.3, 543.4, WHY),
]
SUPPORTS = tuple(sorted([*NORTH, *(s for s, _ in AARE if s not in ON), *SLAB, sum(BLOCK) / 2, *LAST]))


PORTALS = (
    (9.6, 6.7),
    (54.0, 7.7, 11.0),
    (71.9, 8.5),
    (81.0, 8.5),
    (108.4, 7.7),
    (135.9, 7.7, 10.3),
    (163.1, 7.6, 0, 10.4),
    (190.4, 7.7, 10.4),
    (217.9, 7.7),
    (245.3, 7.7),
    (272.7, 7.6, 0, 10.3),
    (300.0, 7.7, 0, 10.2),
    (327.6, 7.7),
    (355.0, 7.7),
    (382.2, 7.7),
    (409.1, 8.5),
    (452.9, 7.7, 10.3),
    (493.4, 8.1),
    (511.8, 7.7, 10.9, 10.6),
    (522.9, 7.6),
    (552.1, 7.7),
    (579.2, 7.6),
    (606.1, 7.7, 0, 10.2),
    (632.8, 7.7, 11.3, 11.0),
    (659.7, 7.7, 10.1),
    (686.5, 7.8),
    (713.5, 7.7, 9.5),
    (751.9, 7.7, 11.1, 11.0, 11.1),
    (792.9, 7.2),
    (833.9, 7.7, 11.1, 11.0, 11.1),
    (851.4, 8.2),
    (872.1, 7.1, 9.6),
    (926.2, 7.6, 11.0, 8.5, 11.1),
    (977.6, 6.9, 0, 0, 10.3),
)  # the overhead line's: where, how high; where a post goes on: the left one, the right one, a third between them
WEBS = ((-12.5, -11.7), (-7.8, -7.2), (-4.5, -3.9), (0.0, 0.8))
LEGS = ((-12.47, -7.23), (-4.47, 0.77))
FRAMES = ((5.5, NORTH[-1], [(s, 2.4) for s in NORTH]), (AARE[0][0], 926.0, [*AARE, (926.0, 2.0)]))


def build(b):
    m = Bridge('lorraineviadukt')
    z = m.z
    ways = m.ways
    near, far = b.lod == 0, b.lod == 2
    across = lambda k, s: ways[k][3].cross(*m.line.at(s))

    def bends(b, s0, s1, only=None):
        """The tracks bend at nearly the same places: one more cross-section only where one of them would else be 3 cm too high or too low."""
        more = (
            [float(s) for s in m.line.to(*ways[5][3].p[1:-1, :2].T)[0]] + [899.8, 902.3]
            if near and 4 in (only or ())
            else []
        )
        ss = m.stations(b, s0, s1, more=more)
        at = np.arange(s0, s1, 1.0)
        H = {k: np.array([across(k, s)[1] for s in at]) for k in only or ()} if near else {}
        while H:
            e = {k: abs(h - np.interp(at, ss, [across(k, s)[1] for s in ss])) for k, h in H.items()}
            k = max(e, key=lambda k: e[k].max())
            i = int(np.argmax(e[k]))
            if e[k][i] < 0.03 or min(abs(at[i] - s) for s in ss) < 0.3:
                break
            ss = sorted([*ss, float(at[i])])
            more.append(float(at[i]))
        return more

    m.bends = bends

    def top(b, only=None, between=CONC):
        """One bed of ballast under all the tracks; near there are the rails."""
        g = b.pick((-0.7625, -0.6725, 0.6725, 0.7625), (0.0,), ())
        link = near and 4 in only  # (between two of the tracks a third one changes over from one to the other)

        def points(s):
            w = [across(k, s) for k in only]
            p = [(w[0][0] - 1.75, w[0][1]), *((o + d, h) for o, h in w for d in g), (w[-1][0] + 1.75, w[-1][1])]
            if link:  # (it lies up to 20 cm lower than the one it leaves: the rail between them comes down to it)
                o, h = across(5, s)
                u = min(1.0, max(0.0, (o - p[4][0]) / 0.3))
                p[3:5] = [(d, h + 0.02 + (y - h - 0.02) * u) for d, y in p[3:5]]
                p.insert(5, (min(max(o, p[4][0] + 0.01), p[5][0] - 0.01), h))
            return p

        return points, ['ballast', *['ballast'] * link, *['rail', 'ballast'] * (2 * len(only))] if near else [
            'ballast'
        ] * (len(only) * len(g) + 1)

    m.top = top
    first, e3, e2, e1, e0 = m.ends(0)[0], *(m.ends(i)[1] for i in (3, 2, 1, 0))
    framed = lambda s: any(a <= s <= c for a, c, _ in FRAMES)
    low = lambda l: (
        lambda s: [
            (l, 0.5),
            (max(l + 0.05, WEBS[0][0]), 3.6 if far and framed(s) else 1.1),
            (WEBS[-1][1], 3.6 if far and framed(s) else 1.1),
            (R, 0.5),
        ]
    )
    joints = [x + e for a, c, _ in FRAMES for x in (a, c) for e in (-0.02, 0.02)] if far else ()
    with b.part('deck'):
        for only, l, s0, s1 in (
            ((8, 6, 1, 0), L, first, 10.8),
            ((3, 6, 1, 0), L, 10.8, 25.1),
            ((3, 2, 1, 0), L, 25.1, e3),
            ((4, 2, 1, 0), L, e3, e2),
            ((1, 0), -6.1, e2, e1),
            ((0,), -1.85, e1, e0),
        ):
            m.deck(
                b,
                -l,
                R,
                1.1,
                CONC,
                kerb=((0.25, 0.9) if l == L else (0.0, 0.0), (0.27, 1.15)),
                only=only,
                between='ballast',
                s0=s0,
                s1=s1,
                soffit=low(l),
                more=joints,
            )
        q = m.along(4)
        q.top = lambda b, *a: (
            lambda s: [(d, q.z(s)) for d in (-1.75, *b.pick((-0.7625, -0.6725, 0.6725, 0.7625), (), ()), 1.75)],
            ['ballast', 'rail', 'ballast', 'rail', 'ballast'] if near else ['ballast'],
        )
        end = float(q.line.to(*m.line.P(e2, -12.6, 0)[:2])[0][0])
        q.bends = lambda *a: []
        fork = q.ends(10)[1]
        beside = lambda s: q.ways[10][3].cross(*q.line.at(s))
        q.deck(b, 2.3, 2.3, 1.1, CONC, kerb=((0.0, 0.0), (0.25, 0.4)), only=(4,), between='ballast', s0=fork, s1=end)

        def forked(s):  # (towards the station a second track leaves this one, on the same slab)
            o, h = beside(s)
            g = b.pick((-0.7625, -0.6725, 0.6725, 0.7625), (), ())
            return [
                (min(-1.75, o - 1.65), h),
                *((min(o + d, -0.7625 - 0.02 * (4 - i)), h) for i, d in enumerate(g)),
                *((d, q.z(s)) for d in g),
                (1.75, q.z(s)),
            ]

        q.top = lambda b, *a: (forked, ['ballast', *['rail', 'ballast'] * 4] if near else ['ballast'])
        q.deck(
            b,
            lambda s: max(2.3, 1.7 - beside(s)[0]),
            2.3,
            1.1,
            CONC,
            kerb=((0.0, 0.0), (0.25, 0.4)),
            only=(4, 10),
            between='ballast',
            s0=q.ends(4)[0],
            s1=fork,
            more=[float(s) for s in q.line.to(*q.ways[10][3].p[1:-1, :2].T)[0]],
        )
    with b.part('frame'):
        for a, c, legs in FRAMES if not far else ():
            deep = lambda s: 3.5 + 1.2 * max(0.0, min(1.0, 1 - (min(abs(s - p) - t / 2 for p, t in legs) - 0.3) / 4.0))
            more = sorted(p + e * (t / 2 + d) for p, t in legs for e in (-1, 1) for d in (0.3, 4.3))
            ss = m.stations(b, a, c, more=[s for s in more if a < s < c])
            for u, v in WEBS if near else ((WEBS[0][0], WEBS[-1][1]),):
                m.run(
                    b, ss, lambda s: [(u, z(s) - 0.9), (u, z(s) - deep(s)), (v, z(s) - deep(s)), (v, z(s) - 0.9)], CONC
                )
            for (p, t), (n, w) in zip(legs, legs[1:]) if near else ():
                k = max(1, round((n - p) / 5.4))
                for s in (p + (n - p) * i / k for i in range(1, k)):
                    m.shaft(
                        b,
                        [
                            (z(s) - 2.7, s - 0.17, s + 0.17, WEBS[0][1] - 0.1, WEBS[-1][0] + 0.1),
                            (z(s) - 1.0, s - 0.17, s + 0.17, WEBS[0][1] - 0.1, WEBS[-1][0] + 0.1),
                        ],
                        CONC,
                        cap=False,
                        bottom=True,
                    )
    rise = lambda s, k: float(np.interp(s, [p[0] for p in ARCH], [p[k] for p in ARCH]))
    with b.part('arch'):
        e = b.pick(ARCH, ARCH[::2], ARCH[::3])
        m.rib(b, [(s, h) for s, h, _ in e], [(s, h) for s, _, h in e], WEBS[0][0], WEBS[-1][1], CONC)
    with b.part('columns'):
        for s, t in (*FRAMES[0][2], *AARE):
            foot = min(rise(s - t / 2, 1), rise(s + t / 2, 1)) - b.pick(0.4, 1.0, 1.9) if s in ON else None
            h = z(s) - (3.5 if far else 4.65)
            for u, v in LEGS if not far else ((LEGS[0][0], LEGS[1][1]),):
                m.shaft(b, [(foot, s - t / 2, s + t / 2, u, v), (h, s - t / 2, s + t / 2, u, v)], CONC)
            if near:
                m.shaft(
                    b,
                    [
                        (h, s - t / 2 + 0.2, s + t / 2 - 0.2, LEGS[0][1] - 0.1, LEGS[1][0] + 0.1),
                        (z(s) - 1.0, s - t / 2 + 0.2, s + t / 2 - 0.2, LEGS[0][1] - 0.1, LEGS[1][0] + 0.1),
                    ],
                    CONC,
                    cap=False,
                    bottom=True,
                )
        m.shaft(b, [(None, *BLOCK, -13.9, 1.85), (z(BLOCK[0]) - 1.0, *BLOCK, -13.9, 1.85)], CONC)
        for s in LAST:
            m.shaft(
                b, [(None, s - 0.35, s + 0.35, -15.05, 1.85), (z(s) - 0.82, s - 0.35, s + 0.35, -15.05, 1.85)], CONC
            )
        if not far:  # (one track goes on for another 65 m)
            m.shaft(
                b,
                [(None, 1019.35, 1024.05, -15.5, -11.3), (z(1000) - 0.6, 1019.35, 1024.05, -15.5, -11.3)],
                CONC,
                cap=False,
            )
            for s, o in (
                (1029.9, -11.3),
                (1036.1, -15.18),
                (1042.7, -11.8),
                (1048.5, -15.15),
                (1055.0, -11.7),
                (1061.5, -15.1),
            ):
                m.shaft(
                    b,
                    [
                        (None, s - 0.18, s + 0.18, o - 0.18, o + 0.18),
                        (z(1000) - 0.6, s - 0.18, s + 0.18, o - 0.18, o + 0.18),
                    ],
                    CONC,
                    cap=False,
                )
        for s in SLAB[::2] if far else SLAB:
            row = (-11.1, -0.6)
            if far:
                m.shaft(
                    b,
                    [
                        (None, s - 0.45, s + 0.45, row[0] - 0.45, row[1] + 0.45),
                        (z(s) - 1.0, s - 0.45, s + 0.45, row[0] - 0.45, row[1] + 0.45),
                    ],
                    CONC,
                )
                continue
            for o in row:
                m.shaft(
                    b,
                    [
                        (None, s - 0.45, s + 0.45, o - 0.45, o + 0.45),
                        *(
                            [
                                (z(s) - 2.1, s - 0.45, s + 0.45, o - 0.45, o + 0.45),
                                (z(s) - 1.0, s - 1.2, s + 1.2, o - 1.2, o + 1.2),
                            ]
                            if near
                            else [(z(s) - 1.0, s - 0.45, s + 0.45, o - 0.45, o + 0.45)]
                        ),
                    ],
                    CONC,
                    cap=False,
                )
    with b.part('end'):
        m.dam(b, first, 6.5, -L - 0.1, R - 0.1, lambda s: z(s) - 0.6, CONC)
    if far:
        return
    with b.part('railings'):
        m.rail(b, 1.0, e2 - 1, L + 0.15, 0.85, 12.0, base=0.2, w=0.08)
        m.rail(b, 1.0, e0 - 1, R - 0.12, 0.85, 12.0, base=0.22, w=0.08)
    with b.part('portals'):
        for s, h, *up in PORTALS:
            y = z(s)
            posts = [(L + 0.45, 0), (R - 0.45, 0), (-6.1, 0)]
            up = [*up, 0, 0, 0][:3]
            w = 0.13
            for (o, _), e in zip(posts, up):
                if o == -6.1 and not e:
                    continue
                e = max(h, e)
                if near:
                    m.shaft(b, [(y - 0.1, s - w, s + w, o - w, o + w), (y + e, s - w, s + w, o - w, o + w)], 'steel')
                else:
                    m.stick(b, (s, o, y), (s, o, y + e), 0.25, (0, 1 if o > 0 else -1, 0), 0.2)
            u, v = L + 0.45, R - 0.45
            if near:
                for d in (h - 0.75, h - 0.1):
                    m.beam(b, (s, u, y + d), (s, v, y + d), 0.12, 0.1, 'steel', caps=False)
            else:
                m.stick(b, (s, u, y + h - 0.4), (s, v, y + h - 0.4), 0.4, (0, 0, 1), 0.2)
