"""The Rhaetian Railway's two bridges over the Hinterrhein at Reichenau: the lattice girder of 1895/96 and beside it "Sora Giuvna" (the younger sister) of 2018, a trough of steel on three V-shaped piers.

Published: the new bridge's spans 45.85, 63, 40.99 and 46.45 m, a trapezoidal frame with V-shaped legs of steel, some 200 m long (structurae.net/de/bauwerke/hinterrheinbruecke-reichenau-2018).
Measured: swissSURFACE3D 2020: both decks with their rims, the old bridge's walls, every bar of its lattice (panels of 3.15 m, each bar over two of them), its chords, piers and gangway, the end walls, masts.
From photos, by the place of both piers in the picture: how far the legs of the new bridge's V reach (17.4 and 12.1 m), how low their foot lies (8.5 m under the rails), how deep the trough's walls are (2.5 m).
Estimates: the third, lower V beside the road, of which no photo shows the size; the depth of the old line's deck over the road.
Looked at, Wikimedia Commons: "Sora Giuvna", "Hinterrheinbrücke Reichenau".
Along the bridges: the new one in metres from its western end (Reichenau), across to the right, which is upstream; the old one is measured the other way, along its own line."""

from kit.bridge import Bridge

SUPPORTS = (9.0, 55.2, 118.2, 159.2, 172.0)
IRON, NEW, STONE = 'steel', 'concrete', 'rubble'  # (the new bridge's paint is as light as concrete)
C = 0.22  # the new trough's middle beside its track
VS = (
    (55.2, 8.5, 12.1, 17.4),
    (118.2, 8.5, 17.4, 12.1),
    (159.2, 4.6, 6.6, 6.6),
)  # middle, foot under the rails, how far the legs reach back and on
P = 3.15
FIRST, PIERS, LAST = 63.2, (107.3, 170.3), 214.4  # the old bridge: one panel, its ends and its piers


def build(b):
    m = Bridge('reichenau-hinterrhein')
    z = m.z
    box = lambda s: (
        [(-3.25, 1.95), (-2.2, 1.95), (-2.1, 0.6), (2.55, 0.6), (2.65, 1.95), (3.68, 1.95)]
        if b.lod < 2
        else [(-3.25, 1.95), (3.68, 1.95)]
    )
    with b.part('new bridge'):
        m.deck(
            b,
            2.95,
            3.35,
            1.95,
            NEW,
            kerb=((0.6, 0.82), (0.6, 0.82)),
            only=(0,),
            between='ballast',
            s0=m.ends(0)[0],
            s1=m.ends(0)[1],
            soffit=box,
        )
        m.dam(b, 0.5, 10.0, 3.0, 3.5, lambda s: z(s) - 0.45, NEW)
        if b.lod == 0:
            for i in range(98):
                s = 11.0 + 2.0 * i
                m.beam(b, (s, -2.4, z(s) - 0.85), (s, 2.85, z(s) - 0.85), 0.16, 0.6, NEW, caps=False)
    with b.part('V'):
        for s, d, back, on in VS:
            side = lambda h, e: C + e * (0.7 + 2.15 * max(0.0, min(1.0, (h - z(s) + d) / (d - 1.9))))
            k = 1.4 if d > 6 else 1.1
            for e in (-1, 1):
                for t, far in ((-1, back), (1, on)):
                    q = lambda x, y: (s + t * x, z(s + t * x) - y)
                    m.rib(
                        b,
                        *(
                            r if t > 0 else r
                            for r in ([q(0, d - k), q(far - 2.7 * k / 1.4, 1.75)], [q(1.0, d), q(far, 1.75)])
                        ),
                        (lambda h, e=e: side(h, e) - 0.45),
                        (lambda h, e=e: side(h, e) + 0.45),
                        NEW,
                    ) if t > 0 else m.rib(
                        b,
                        [q(far - 2.7 * k / 1.4, 1.75), q(0, d - k)],
                        [q(far, 1.75), q(1.0, d)],
                        (lambda h, e=e: side(h, e) - 0.45),
                        (lambda h, e=e: side(h, e) + 0.45),
                        NEW,
                    )
            m.shaft(
                b,
                [
                    (z(s) - d, s - 1.0, s + 1.0, C - 1.15, C + 1.15),
                    (z(s) - d + k * 0.55, s - 0.55, s + 0.55, C - 1.2, C + 1.2),
                ],
                NEW,
                bottom=True,
            )
    with b.part('piers'):
        for s, d, *_ in VS:
            m.pier(b, s, z(s) - d - 0.15, 2.1, 2.6, NEW, lean=(0.09, 0.05), o=C)
            m.tower(b, s, [(z(s) - d - 0.2, 1.2, 1.7), (z(s) - d + 0.05, 1.2, 1.7)], IRON, o=C)
    old(b, m.along(1))
    if b.lod == 2:
        return
    with b.part('masts'):
        for s, o, h in (
            (-2.3, -2.6, 12.4),
            (55.4, -2.6, 13.5),
            (117.9, -2.6, 13.8),
            (167.4, -2.6, 13.8),
            (207.5, -2.5, 13.6),
        ):
            m.mast(b, s, o, h, 0.0, r=0.16, base=0.4 if s > 0 else -0.4)
        m.beam(b, (193.3, 2.62, z(193.3) - 0.3), (193.3, 2.62, z(193.3) + 5.65), 0.22, 0.22, IRON)
        m.beam(
            b, (193.3, 2.62, z(193.3) + 3.9), (193.3, 2.62, z(193.3) + 5.5), 0.35, 0.75, IRON
        )  # a post with something wide at its head (a signal, as it stands before the station); only the scan shows it


def old(b, m):
    z = m.z
    n = round((LAST - FIRST) / P)
    u = [FIRST + (LAST - FIRST) * i / n for i in range(n + 1)]
    up, low = 0.98, 6.3
    W = ((-2.17, -1), (1.97, 1))
    with b.part('old line'):  # over the road and on its end walls
        m.deck(
            b,
            3.3,
            3.15,
            1.5,
            NEW,
            kerb=((0.6, 1.0), (0.6, 0.75)),
            only=(1,),
            between='ballast',
            s0=m.ends(1)[0],
            s1=FIRST - 1.62,
        )
        m.dam(b, 45.0, FIRST - 1.0, 3.2, 3.1, lambda s: z(s) - 0.8, STONE)
        m.dam(b, LAST + 0.64, m.s1 - 0.5, 2.9, 2.5, lambda s: z(s) - 0.4, STONE)
        m.deck(b, 3.0, 2.6, 0.5, STONE, only=(1,), between='ballast', s0=LAST + 0.62, s1=m.ends(1)[1])
    with b.part('old deck'):
        m.deck(
            b, 2.6, 2.45, 0.7, IRON, kerb=(-0.38, 0.8), only=(1,), between='ballast', s0=FIRST - 1.625, s1=LAST + 0.625
        )
    with b.part('lattice'):
        for o, e in W:
            for d, t, w in ((0.6, 0.75, 0.2), (5.95, 0.7, 0.2)):
                m.bar(b, u[0] - 0.3, u[-1] + 0.3, o - w, o + w, -d - t, -d, IRON)
            for i in (0, 14, 34, 48):
                m.beam(
                    b,
                    (u[i], o, z(u[i]) - 6.2),
                    (u[i], o, z(u[i]) - 0.8),
                    0.46,
                    0.95 if 0 < i < 48 else 0.6,
                    IRON,
                    caps=False,
                )
            for a, c in ((0, 14), (14, 34), (34, 48)):
                step = 1 if b.lod < 2 else 4
                for i in range(a - 1 if step == 1 else a, c, step):
                    for k in (1, -1):  # down as the line runs, and up; at the ends half a bar from the post
                        g = lambda j: a + c - j if k < 0 else j
                        x = lambda j: u[g(j)] if 0 <= g(j) <= 48 else None
                        mid = (up + low) / 2
                        p = (u[a] if k > 0 else u[c], mid) if i < a else (x(i) + 0.2 * k, up)
                        q = (u[c] if k > 0 else u[a], mid) if i + 2 > c else (x(i + 2) - 0.2 * k, low)
                        y = o + 0.075 * k * e
                        if b.lod == 2:
                            m.stick(b, (p[0], o, z(p[0]) - p[1]), (q[0], o, z(q[0]) - q[1]), 0.5, (0, e, 0), 0.15, IRON)
                        else:
                            m.beam(
                                b, (p[0], y, z(p[0]) - p[1]), (q[0], y, z(q[0]) - q[1]), 0.13, 0.22, IRON, caps=False
                            )
        if b.lod < 2:
            for i in range(0, 49, 1 if b.lod == 0 else 2):
                m.beam(b, (u[i], W[0][0], z(u[i]) - 6.45), (u[i], W[1][0], z(u[i]) - 6.45), 0.2, 0.3, IRON, caps=False)
                if b.lod == 0:
                    m.beam(
                        b, (u[i], W[0][0], z(u[i]) - 0.95), (u[i], W[1][0], z(u[i]) - 0.95), 0.2, 0.5, IRON, caps=False
                    )
    with b.part('gangway'):
        way = m.ways[2][3]
        at = lambda p, line: float(line.to(*p[:2])[0].item())
        floor = lambda s: float(
            way.z(min(max(at(m.line.P(s, 0, 0), way), 0.0), way.length))
        )  # (its own line: at its western end it comes to the ground)
        if b.lod < 2:
            m.bar(
                b,
                FIRST - 0.95,
                LAST + 0.55,
                -0.72,
                0.48,
                -0.1,
                0.0,
                'concrete',
                z=floor,
                more=[at(way.P(s, 0, 0), m.line) for s in way.s] if b.lod == 0 else (),
            )
    with b.part('old piers'):
        for s in PIERS:
            m.pier(b, s, z(s) - 7.0, 2.5, 7.0, STONE, lean=(0.04, 0.04), o=-0.1, head=(0.5, 0.12))
            for o, _ in W:
                m.tower(b, s, [(z(s) - 7.05, 0.8, 0.7), (z(s) - 6.6, 0.8, 0.7)], IRON, o=o)
        for s in (FIRST + 0.2, LAST - 0.2):
            m.pier(b, s, z(s) - 6.62, 1.6, 6.2, STONE)
    if b.lod == 2:
        return
    with b.part('railings'):
        for o in (-2.5, 2.35):
            m.rail(b, FIRST - 1.4, LAST + 0.4, o, 1.1, P, base=-0.38)
        if b.lod == 0:
            for o in (-0.68, 0.44):
                m.rail(b, FIRST, LAST, o, 1.0, 2 * P, base=-0.05, z=floor)
