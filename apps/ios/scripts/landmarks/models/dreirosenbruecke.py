"""Dreirosenbrücke, Basel (Steib + Steib, 1999 – 2004): two decks, streets and trams above, the motorway below between trusses of steel; glass towards the city.

Published (de.wikipedia.org/wiki/Dreirosenbrücke): 226 m, spans of 77, 105 and 84 m; two bridges side by side of 14.90 m each; a boulevard about 10 m wide on the southern side; the motorway glazed on the city's side only.
Measured: swissSURFACE3D: the upper deck's edges and railings, the lower one's edge and underside, the piers' heads, the poles; at the Kleinbasel end the four strips of street between the two ramps down to the motorway, at the other one the two flights of stairs and the street between the ramps there.
The cadastral survey (Amtliche Vermessung, canton Basel-Stadt): the two piers in the river, 4.4 m × 40 m, and the three on the bank at the Kleinbasel end.
From photos: the trusses. Fifteen of their V stand between the piers: one every 7 m, and the spans are 11, 15 and 12 of them.
Usual, not measured: the bearings, how thick the bars are, how far the motorway's mouth in the bank at Grossbasel is drawn (as far as the survey's bridge goes) and the wall between its two halves.
The motorway lies on its lines in `bridges.bin`, 6.4 to 6.5 m under the street and as high as the lower deck's edge in the scan.
Looked at, Wikimedia Commons: "Basel - Dreirosenbrücke Bild 1", "… Bild 2", "Dreirosenbruecke Basel", "Dreirosenbrücke Basel 2006", "Matthäus, Basel, Switzerland - panoramio (8)".
Along the bridge: metres from the Kleinbasel end; across: to the right, down the river."""

import numpy as np
from kit.bridge import PAINT, Bridge

CONC, STEEL, GLASS, ROAD, WALK = 'concrete', 'steel', 'glass-green', 'road', 'paving'
MOUTH = 414.9  # so far one sees into the motorway's tunnel in Grossbasel
L, R = -30.15, 2.95  # the upper deck's edges
PIERS, SKEW = (217.4, 322.4), 0.031  # at the right truss; they stand a little aslant
E0, E1, OPEN = 140.1, 406.1, 126.0  # the banks; from OPEN on the trusses are seen
PANEL = 7.0
SUPPORTS = (217.5, 322.5)
RAMP = (
    (-3, 0, 2, 15, 30, 45, 60, 68, 73),
    (0.6, 0.8, 0.9, 1.55, 2.55, 3.8, 5.2, 5.9, 6.4),
)  # how deep they lie under the street
TRAMS, MAIN, CARS = (
    (4, 2),
    (6, 7, 5, 4, 3, 2, 1, 0),
    ((9, 17), (8, 18)),
)  # the ways' numbers in landmarks.json: both tracks, all that go over the river, the motorway's two halves


def build(b):
    m = Bridge('dreirosenbruecke')
    ways = m.ways
    near, far = b.lod == 0, b.lod == 2
    reach = [m.ends(i) for i in range(len(ways))]

    def high(s, on):
        """The street's height across: that of the ways on it. Where nothing goes for 7 m beside a lane, the pavement there is 20 cm higher; a track is level towards the lane beside it."""
        c = sorted(
            (*ways[k][3].cross(*m.line.at(s)), k)
            for k in ([k for k in on if reach[k][0] - 1.3 <= s <= reach[k][1] + 1.3] or on)
        )
        c = (
            [q[:2] for q in c]
            + [
                (o + e * d, z + 0.2 * float(np.clip((g - 6) / 2, 0, 1)))
                for i, (o, z, k) in enumerate(c)
                for q, e, d in ((5, -1, 3.5), (1, 1, 2.6))
                if k == q and not far
                for g in (abs(c[i + e][0] - o) if 0 <= i + e < len(c) else 9.0,)
                if g > 6
            ]
            + [(o + d, z) for o, z, k in c for q, d in ((4, -0.8), (2, 0.8)) if k == q and near]
            + [(-45.5, m.z(s) - 0.2)] * bool(10 in on and 89 < s < 95)
        )  # (there a path crosses it)
        c.sort()
        return lambda o: float(np.interp(o, [p for p, _ in c], [z for _, z in c]))

    under = []  # the motorway's two halves: along, across, how high against the street
    for half in CARS:
        q = np.concatenate(
            [
                [
                    ways[i][3].P(t, 0, ways[i][3].z(t))
                    for t in np.linspace(0, ways[i][3].length, max(2, int(ways[i][3].length / 2)))
                ]
                for i in half
            ]
        )
        s, o = m.line.to(q[:, 0], q[:, 1])
        k = np.argsort(s)
        under.append((s[k], o[k], np.array([h - m.z(x) for h, x in zip(q[k, 2], s[k])])))

    def cars(s, o):
        """The motorway's height on the lower deck: each half level, as high as its line."""
        return m.z(s) + float(np.interp(o, (-14.0, -13.2), [np.interp(s, a, h) for a, _, h in under]))

    def low(s, o):
        return min(float(m.land(*m.line.P(u, v, 0)[:2])) for u in (s - 4, s, s + 4) for v in (o - 1, o + 1)) - 1.5

    def street(s0, s1, on, l, r, foot, road=None, part=CONC, more=()):
        """A piece of the street with its body. on: the ways on it; l, r: its edges; foot(s, o): how far down its sides go; road: between which places (functions of s) it is a street, else all of it."""
        on = on if near else [k for k in on if k not in (5, 1)]
        f = lambda v: v if callable(v) else (lambda s: v)
        l, r = f(l), f(r)
        a, c = map(f, road or (-99.0, 99.0))
        mid = (s0 + s1) / 2
        marks = []
        rail = 0.0
        for k in on:
            o = ways[k][3].cross(*m.line.at(mid))[0]
            marks += [
                (o + d, k, d)
                for d in ((-0.7625, -0.6725, 0.6725, 0.7625) if k in TRAMS and near else (0.0,) if not far else ())
            ]
        marks.sort()
        rails = (
            [(ways[k][3].cross(*m.line.at(mid))[0] + e) for k in on if k in TRAMS for e in (-0.7175, 0.7175)]
            if near
            else []
        )
        if road:
            marks = sorted([*marks, (a(mid), None, a), (c(mid), None, c)], key=lambda q: q[0])

        def points(s):
            h, u, v = high(s, on), l(s), r(s)
            o = [q[2](s) if q[1] is None else ways[q[1]][3].cross(*m.line.at(s))[0] + q[2] for q in marks]
            o = np.maximum.accumulate(np.clip([u, *o, v], u, v))
            return [(float(x), h(x)) for x in o]

        at = [l(mid), *(q[0] for q in marks), r(mid)]
        mats = [
            (
                'rail-in-road'
                if any(p < q < n for q in rails)
                else (ROAD, PAINT)
                if a(mid) <= (p + n) / 2 <= c(mid)
                else WALK
            )
            for p, n in zip(at, at[1:])
        ]
        own = m.line.corners(b.pick(0.03, 0.15, 0.6))
        ss = m.stations(
            b,
            s0,
            s1,
            more=[
                *more,
                *(
                    float(x)
                    for k in on
                    for x in m.line.to(
                        *np.array(
                            [
                                ways[k][3].P(t, 0, 0)
                                for t in ways[k][3].corners(b.pick(0.04 if k in (5, 1) else 0.03, 0.15, 0.6))
                            ]
                        )[:, :2].T
                    )[0]
                    if s0 + 0.6 < x < s1 - 0.6
                    and min(abs(x - c) for c in own) > (1.25 if s0 < 60 else 2.0 if s0 < 100 else 0.9)
                ),
            ],
        )  # (two cross-sections close to a bend would cut each other at the deck's edge)
        near_by = {q for p, q in zip(own, own[1:]) if q - p < 1.2}
        ss = [x for i, x in enumerate(ss) if i in (0, len(ss) - 1) or x not in near_by]

        def section(s):
            p = points(s)
            return [(p[0][0], foot(s, p[0][0])), (p[-1][0], foot(s, p[-1][0]))] + p[::-1]

        m.run(b, ss, section, [part, part, *mats[::-1], part])

    m0 = m.s0
    turn = lambda s, p, q: float(np.interp(s, (73, 120), (p, q)))
    with b.part('approach'):
        west = lambda s: float(
            np.interp(
                s,
                (0, 30, 64, 64.02, 91.7, 91.72, 94, 99, 105, 111, 120, OPEN, 131),
                (-42.8, -42.1, -41.0, -46.0, -46.0, -40.6, -39.4, -37.3, -35.2, -33.0, -31.2, -30.4, L),
            )
        )
        street(m0, 73.0, (0,), -2.9, R, low)
        street(m0, 73.0, (5, 4, 3, 2, 1), -31.5, -9.0, low)
        street(m0, 73.0, (10,), west, -37.3, low, more=(30.0, 64.0, 64.02))
        for u, v in ((-9.05, -2.85), (-37.35, -31.45)):
            m.run(
                b,
                [s for s in RAMP[0] if s >= m0 + 0.5 or s == 0][:: b.pick(1, 2, 7)],
                lambda s: [
                    (o, high(s, TRAMS)(0) - np.interp(s, *RAMP) + e)
                    for o, e in ((u, -0.4), (v, -0.4), (v, 0.06), (u, 0.06))
                ],
                [None, None, ROAD, None],
                ends=CONC,
            )
        street(
            73.0,
            OPEN,
            (10, *MAIN),
            west,
            R,
            low,
            road=(lambda s: turn(s, -43.0, -17.5), lambda s: turn(s, 2.9, -2.9)),
            more=(91.7, 91.72, 94.0, 99.0, 105.0, 111.0, 120.0),
        )
        street(OPEN, E1, MAIN, L, R, lambda s, o: high(s, MAIN)(o) - 1.3, road=(lambda s: -17.5, lambda s: -2.9))
        m.shaft(
            b, [(None, OPEN - 0.5, OPEN + 1.0, -29.4, 2.2), (m.z(E0) - 7.95, OPEN - 0.5, OPEN + 1.0, -29.4, 2.2)], CONC
        )
        for s, o, w in ((132.3, 1.55, 0.75), (133.0, -13.65, 2.28), (133.9, -28.8, 0.75)):
            m.shaft(
                b,
                [(None, s - 2.7, s + 2.7, o - w, o + w), (m.z(E0) - 7.95, s - 2.7, s + 2.7, o - w, o + w)],
                CONC,
                cap=False,
            )
        steps = lambda s: float(
            np.interp(
                s, (411.4, 411.5, 436.0, 437.5, 440.9, 440.92, 447.0), (L, -38.2, -38.2, -32.6, -32.6, -28.3, -28.3)
            )
        )
        side = lambda s: float(np.interp(s, (436.0, 437.5, 447.0), (11.4, 9.4, 8.2)))
        street(E1, MOUTH, MAIN, steps, side, lambda s, o: high(s, MAIN)(o) - 1.3, more=(411.4, 411.5))
        street(MOUTH, 417.4, MAIN, steps, side, low)
        street(417.4, 421.3, (6, 7, 5, 3, *TRAMS, 1, 12), steps, side, low)
        roof = lambda s, o: high(s, MAIN)(o) - 1.3
        foot = lambda s, o: min(
            low(s, o), cars(s, o) - 1.0
        )  # (the bank beside the mouth is higher than the motorway in it)
        m.run(
            b,
            [E1, 411.4, 411.5, *b.pick((412.7,), (412.7,), ()), MOUTH],
            lambda s: [
                (steps(s), foot(s, steps(s))),
                (side(s), foot(s, side(s))),
                (side(s), roof(s, side(s))),
                (2.3, roof(s, 2.3)),
                (2.3, cars(s, 2.3)),
                (-13.2, cars(s, -13.2)),
                (-14.0, cars(s, -14.0)),
                (-29.5, cars(s, -29.5)),
                (-29.5, roof(s, -29.5)),
                (steps(s), roof(s, steps(s))),
            ],
            [CONC, CONC, CONC, CONC, 'motorway', CONC, 'motorway', CONC, CONC, CONC],
        )
        m.run(
            b,
            [E1, MOUTH],
            lambda s: [
                (-14.0, cars(s, -14.0) - 0.1),
                (-13.2, cars(s, -13.2) - 0.1),
                (-13.2, roof(s, -13.2) + 0.1),
                (-14.0, roof(s, -14.0) + 0.1),
            ],
            CONC,
        )
        street(421.3, 431.45, (14, 13, *TRAMS, 12), steps, side, low)
        street(431.45, 440.9, (15, *TRAMS, 12), steps, side, low, more=(436.0, 437.5))
        street(440.9, 447.0, (*TRAMS, 16), steps, side, low)
        street(447.0, m.s1, TRAMS, -26.8, -3.2, low)
    y = m.z
    with b.part('lower deck'):
        bends = [
            float(s)
            for i in sum(CARS, ())
            for s in m.line.to(
                *np.array([ways[i][3].P(c, 0, 0)[:2] for c in ways[i][3].corners(b.pick(0.02, 0.15, 0.6))]).T
            )[0]
            if s < E1 and min(abs(s - c) for c in m.line.corners(b.pick(0.03, 0.15, 0.6))) > 1.5
        ]
        m.run(
            b,
            m.stations(b, OPEN - 0.1, E1 + 0.1, more=bends),
            lambda s: [
                (-29.85, y(s) - 8.0),
                (2.65, y(s) - 8.0),
                *((o, cars(s, o)) for o in (2.65, 2.3, -13.2, -14.0, -29.5, -29.85)),
            ],
            [CONC, CONC, CONC, 'motorway', CONC, 'motorway', CONC, CONC],
        )
        m.bar(b, OPEN - 0.1, E1 + 0.1, -29.1, -29.0, -6.6, -1.2, GLASS)
        if far:
            m.bar(b, OPEN - 0.1, E1 + 0.1, 1.5, 1.6, -6.6, -1.2, GLASS)
    with b.part('trusses'):
        for o in b.pick((-29.45, -13.6, 2.2), (-29.45, 2.2), ()):
            for i in range(-13, 27):
                s = PIERS[0] - 0.3 - (o - 2.2) * SKEW + PANEL * i
                for e in (-1, 1):
                    p, q = s + e * 0.6, s + e * (PANEL / 2 - 0.3)
                    if not OPEN < min(p, q) < max(p, q) < E1:
                        continue
                    if near:
                        m.beam(b, (p, o, y(p) - 6.75), (q, o, y(q) - 1.2), 0.4, 0.5, STEEL, caps=False)
                    else:
                        m.stick(b, (p, o, y(p) - 6.75), (q, o, y(q) - 1.2), 0.5, (0, 1 if o > 0 else -1, 0), 0.3, STEEL)
    with b.part('piers'):
        head = ((3.3, 2.1), (5.5, 1.5), (6.6, 0.85), (8.0, 0.08))
        tail = ((-35.3, 0.08), (-34.6, 0.7), (-33.6, 1.25), (-31.4, 1.95))
        for p in PIERS:
            mid = lambda o: p - (o - 2.2) * SKEW
            ring = (
                [(mid(o) + w, o) for o, w in head]
                + [(mid(o) - w, o) for o, w in head[::-1]]
                + [(mid(o) - w, o) for o, w in tail[::-1]]
                + [(mid(o) + w, o) for o, w in tail]
            )
            top = y(p) - (9.35 if not far else 8.05)
            foot = m.ground(p, -13.6, 4.0, 40.0) - 2.5
            b.rings([[m.line.P(s, o, h) for s, o in ring[::-1]] for h in (foot, top)], CONC, cap1=CONC)
            if not far:
                for o in (1.6, -11.9, -15.3, -28.8):
                    m.shaft(
                        b,
                        [
                            (top - 0.05, mid(o) - 0.8, mid(o) + 0.8, o - 0.7, o + 0.7),
                            (y(p) - 7.95, mid(o) - 0.8, mid(o) + 0.8, o - 0.7, o + 0.7),
                        ],
                        STEEL,
                        cap=False,
                    )
    with b.part('stairs'):
        for u, v, s0, s1, d in ((3.9, 11.2, 393.0, E1, 11.9), (-38.2, -31.7, 397.0, 411.5, 10.9)):
            top = lambda s: y(s) + 0.02 - d * (s1 - s) / (s1 - s0)
            m.run(b, [s0, s1], lambda s: [(u, low(s1, u) - 5.5), (v, low(s1, v) - 5.5), (v, top(s)), (u, top(s))], CONC)
    if far:
        return
    h = lambda s: high(s, TRAMS)(0.0)
    with b.part('railings'):
        m.rail(b, m0 + 0.2, E1, R - 0.25, 1.2, 4.0, rows=(1.0, 0.17))
        m.rail(b, OPEN, 411.0, L + 0.3, 1.2, 4.0, rows=(1.0, 0.17))
        m.rail(
            b,
            m0 + 0.2,
            63.9,
            lambda s: west(s) + 0.25,
            1.1,
            4.0,
            base=-0.04,
            rows=(1.0, 0.27),
            z=lambda s: high(s, (10,))(west(s)),
            more=b.pick(tuple(np.arange(8, 63, 11)), (), ()),
        )
        for o in (-2.7, -9.2, -31.3, -37.5):
            m.rail(
                b,
                m0 + 0.2,
                73.8,
                o,
                1.1,
                4.0,
                base=-0.04,
                rows=(1.0, 0.27),
                z=h,
                more=b.pick(tuple(np.arange(8, 73, 11)), (), ()),
            )
    with b.part('poles'):

        def pole(s, o, h):
            x, v, _ = m.line.P(s, o, 0)
            foot = min(y(s), high(s, TRAMS)(o)) - 0.3
            b.lathe(
                x, v, [(0.13, foot), (0.104, y(s) + h), (0, y(s) + h + 0.02)], 'steel', 6, 60
            )  # (in Kleinbasel the street falls away under the line)

        for i in range(11):
            for o in (-18.4, -2.7):
                s = 123.7 + 27.9 * i
                pole(s, o, 10.25)
        for s, o, h in (
            (10.9, -9.4, 10.35),
            (38.9, -10.0, 10.25),
            (66.9, -9.2, 10.3),
            (96.0, -6.1, 10.2),
            (99.1, -21.5, 10.1),
            (430.0, -20.9, 9.85),
            (430.0, -2.0, 9.85),
            (458.0, -24.9, 9.0),
            (458.0, -3.1, 9.0),
            (486.0, -24.9, 8.0),
            (486.0, -3.4, 8.0),
            (514.0, -24.9, 7.5),
            (514.0, -3.7, 7.5),
        ):
            pole(s, o, h)
