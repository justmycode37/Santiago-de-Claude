"""Kanderviadukte, Frutigen (Lötschberg railway): the old one of stone (1911 – 1913), eleven round arches, and 15 m beside it the box girder of concrete for the second track (1981).

Published: ten arches of 20 m and one of 25 m; the new bridge 285 m long, 15 m further north (de.wikipedia.org/wiki/Kanderviadukt).
Measured: swissSURFACE3D 2022: both decks with their edges, the middles of the old piers (each has a rain-pipe there, which the scan sees), the new piers at all heights and the straight haunches of the girder, masts.
From photos: how thick the old piers are (4.5 m, 5 m at the river), how far under the rails the arches' crowns lie (2.3 m), and that the arch beside the river's is a little wider than 20 m.
A usual value: the girder's depth in the middle of a span (2.6 m); the scan sees it only near the piers.
Looked at, Wikimedia Commons: "Kanderviadukt", "Kanderviadukt I über die Kander, Frutigen BE", "Old and new Kander viadict".
Along the bridge: metres from the old track's lower end (Frutigen; the deck begins 7 m before it, where the survey's line has come down to the land); across: to the right, where the new bridge is."""

from kit.bridge import Bridge

AXIS = '2+0'
OLD = (
    (21.2, 4.4),
    (45.5, 4.4),
    (69.9, 4.5),
    (97.8, 5.0),
    (127.7, 5.0),
    (152.0, 4.5),
    (176.2, 4.4),
    (200.7, 4.4),
    (225.0, 4.4),
    (249.9, 4.4),
    (274.4, 4.4),
    (298.8, 4.4),
)  # middle and thickness at the springing; the first and the last are the dams
NEW = (49.0, 73.3, 97.6, 127.4, 151.9, 176.1, 200.6, 224.7, 249.3, 273.8)
SUPPORTS = tuple(sorted([s for s, _ in OLD[1:-1]] + list(NEW)))
STONE, C, HALF, LEAN, TOP, CROWN = 'rubble', -0.35, 2.0, 0.014, 0.75, 2.3


def build(b):
    m = Bridge('kander-viadukt', AXIS)
    z = m.z
    s0, s1 = m.s0, m.ends(0)[1]
    m.ways[0] = (*m.ways[0][:3], m.line)
    top = lambda s: z(s) - TOP
    with b.part('deck'):
        m.deck(
            b,
            3.72,
            3.05,
            TOP + 0.02,
            'concrete',
            kerb=(0.0, 0.3),
            only=(0,),
            between='ballast',
            s0=s0,
            s1=s1,
            soffit=(lambda s: [(-3.72, 0.35), (-2.5, 0.77), (1.8, 0.77), (3.05, 0.35)]) if b.lod < 2 else None,
        )
    arches = [(p + a / 2, q - c / 2) for (p, a), (q, c) in zip(OLD, OLD[1:])]
    first, last = arches[0][0], arches[-1][1]
    with b.part('arches'):
        m.arcade(
            b,
            [(u, v, z((u + v) / 2) - CROWN - 0.99 * (v - u) / 2, z((u + v) / 2) - CROWN) for u, v in arches],
            first - 0.2,
            last + 0.2,
            HALF - C,
            HALF + C,
            top,
            STONE,
            lean=LEAN,
            n=(16, 9, 3),
            ends=True,
        )
        m.dam(b, s0, first, HALF - C, HALF + C, top, STONE, (LEAN, LEAN))
        m.dam(b, last, s1, HALF - C, HALF + C, top, STONE, (LEAN, LEAN))
    with b.part('piers'):
        for (s, a), (u0, v0), (u1, v1) in zip(OLD[1:-1], arches, arches[1:]):
            h = max(z((u + v) / 2) - CROWN - 0.99 * (v - u) / 2 for u, v in ((u0, v0), (u1, v1))) + 0.05
            m.pier(b, s, h, a, 2 * (HALF + LEAN * (z(s) - TOP - h)), STONE, lean=(0.012, LEAN), o=C)
    q = m.along(1)
    y = q.z
    at = lambda s: float(q.line.to(*m.line.P(s, 14, 0)[:2])[0][0])
    piers = [at(s) for s in NEW]
    deep = lambda s: 2.6 + 2.9 * max(0.0, min(1.0, 1 - (min(abs(s - p) for p in piers) - 2.3) / 5.4))
    more = sorted(x for p in piers for x in (p - 7.7, p - 2.3, p + 2.3, p + 7.7) if q.s0 + 1 < x < q.s1 - 1)
    if b.lod == 2:
        more = sorted(x for p in piers for x in (p, p + 11.5) if q.s0 + 1 < x < q.s1 - 1)
    with b.part('new bridge'):
        q.deck(
            b,
            3.0,
            2.95,
            2.6,
            'concrete',
            kerb=((0.0, 0.3), (0.1, 0.5)),
            only=(1,),
            between='ballast',
            more=more,
            soffit=(lambda s: [(-3.0, 0.4), (-2.6, 0.7), (-2.55, deep(s)), (2.6, deep(s)), (2.65, 0.7), (2.95, 0.4)])
            if b.lod < 2
            else (lambda s: [(-2.8, deep(s)), (2.8, deep(s))]),
        )
        for p in piers:
            q.pier(b, p, y(p) - 5.4, 4.2, 5.12, 'concrete', lean=(0.004, 0.0), o=0.02)
    if b.lod == 2:
        return
    with b.part('railings'):
        m.rail(b, 0.5, 300.0, 2.95, 1.05, 3.0)
        m.rail(b, 0.5, 300.0, -3.62, 1.05, 3.0)
        for o in (-2.9, 2.85):
            q.rail(b, 2.0, q.s1 - 1, o, 1.05, 3.0)
    with b.part('masts'):
        for s in (13.8, 69.5, 127.7, 176.1, 225.0, 250.0, 277.0):
            m.mast(b, s, 3.15, 7.5, 0.0, base=-0.6)
        for s in (25.5, 72.2, 130.0, 177.5, 224.0, 275.0):
            q.mast(b, at(s), -3.1, 7.5, 0.0, base=-0.6)
