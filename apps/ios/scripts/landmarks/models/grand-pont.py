"""Grand-Pont, Lausanne (Adrien Pichard, William Fraisse, 1839 – 1844): stone arches over the valley of the Flon, since that was filled up in 1874 – 1876 without their lower storey; a slab of concrete lies on them since 2022.

Published (fr.wikipedia.org/wiki/Grand-Pont_(Lausanne)): nineteen arches of 7.20 m, 175 m with its ends, 13 m high today; stone 10 m wide, the deck 15.3 m, with ways of 3 m at the south and 4 m at the north.
Measured: swissSURFACE3D: the deck's edges, its kerbs and railings; the poles for the flags, one over every pier, 9.07 m apart, the lamps between them and the masts of the trolleybuses. The survey's bridge begins at the place Saint-François in the middle of an arch.
From photos: how far the arches' crowns lie under the road (1.45 m), the bands at the springings and the strips down the piers' fronts.
Usual, not measured: that the stone lies in the middle under the deck.
Looked at, Wikimedia Commons: "Grand-Pont Lausanne 2020", "Tour BelAir Grand Pont", "Leflon Lausanne".
Along the bridge: metres from the place Saint-François towards Bel-Air; across: to the right, the south-west side over the place de l'Europe."""

from kit.bridge import Bridge, PAINT

CONC, STONE, BAND, IRON = 'concrete', 'rubble', 'limestone', 'steel'
LEFT, RIGHT, WALL = 8.12, 7.42, 5.0
PIERS = [-1.97 + 9.07 * i for i in range(14)]
OPEN = 42.9  # up to here houses stand against it on the left
SUPPORTS = tuple(PIERS[5:])  # (between those before them are the rooms)
CROWN, SPRING = 1.45, 5.05


def build(b):
    m = Bridge('grand-pont')
    z = m.z
    s0, s1 = m.ends(0)
    first = PIERS[0] - 0.9
    near = b.lod == 0
    left = lambda s: LEFT if s > OPEN else WALL + 0.2
    with b.part('deck'):
        m.deck(
            b,
            left,
            RIGHT,
            0.6,
            CONC,
            kerb=((0.17, 3.95), (0.2, 3.25)),
            only=(0,),
            between=('road', PAINT),
            edge='paving',
            s0=s0,
            s1=s1,
            more=(OPEN - 0.01, OPEN + 0.01),
            soffit=lambda s: [(-left(s), 0.25 if s > OPEN else 0.55), (-WALL, 0.6), (WALL, 0.6), (RIGHT, 0.25)],
        )
        m.bar(b, first - 0.02, s0 - 0.02, 4.3, RIGHT, -0.55, 0.2, 'paving')
        m.bar(
            b, first - 0.02, s0 - 0.03, -WALL - 0.02, 4.28, -0.48, -0.3, CONC
        )  # (the first arch begins before the survey's bridge does: there the land goes up to the way)
    arches = [
        (p + 0.935, q - 0.935, z(max(s0, (p + q) / 2)) - SPRING, z(max(s0, (p + q) / 2)) - CROWN)
        for p, q in zip(PIERS, PIERS[1:])
    ]
    with b.part('arches'):
        m.arcade(b, arches, first, s1, WALL, WALL, lambda s: z(s) - 0.5, STONE, n=(16, 8, 4), ends=True)
    with b.part('piers'):
        for p in PIERS:
            a, c = max(first, p - 0.935), min(s1, p + 0.935)
            h = z(p) - SPRING
            foot = None if p > OPEN else z(p) - 13.4
            m.shaft(
                b,
                [(foot, a - 0.05, c + 0.05 * (c < s1), -WALL - 0.08, WALL + 0.08), (h, a, c, -WALL, WALL)],
                STONE,
                cap=False,
            )
            if b.lod == 2:
                continue
            for k in (-1, 1) if p > OPEN else (1,):
                o = sorted((k * (WALL - 0.1), k * (WALL + 0.25)))
                m.shaft(b, [(foot, p - 0.4, p + 0.4, *o), (z(p) - 0.55, p - 0.4, p + 0.4, *o)], STONE, cap=False)
            if near:
                m.shaft(
                    b,
                    [
                        (h - 0.18, a - 0.1, min(s1, c + 0.1), -WALL - 0.12, WALL + 0.12),
                        (h + 0.1, a - 0.1, min(s1, c + 0.1), -WALL - 0.12, WALL + 0.12),
                    ],
                    BAND,
                    bottom=True,
                )
        m.bar(
            b, first + 0.02, OPEN - 0.3, 3.7, 3.9, -13.4, -0.7, 'glass'
        )  # (in the first arches are rooms: their fronts)
    if b.lod == 2:
        return
    with b.part('railings'):
        m.rail(
            b,
            first,
            s1,
            RIGHT - 0.24,
            1.2,
            9.07 / 4,
            IRON,
            base=0.18,
            rows=(1.0, 0.55, 0.12),
            z=lambda s: z(max(s, s0)),
        )
        m.rail(b, OPEN + 0.1, s1, 0.24 - LEFT, 1.2, 9.07 / 4, IRON, base=0.15, rows=(1.0, 0.55, 0.12))
    if not near:
        return
    with b.part('poles'):
        for p in PIERS[1:-1]:
            for k, e in ((1, RIGHT), (-1, LEFT)) if p > OPEN else ((1, RIGHT),):
                m.stick(
                    b,
                    (p, k * (e - 0.05), z(p) - 0.1),
                    (p, k * (e + 2.0), z(p) + 4.6),
                    0.12,
                    (1, 0, 0),
                    0.1,
                    IRON,
                    caps=True,
                )
        for s in (3.1, 30.2, 57.3, 84.3, 111.4):
            for o in (RIGHT + 0.12, -LEFT - 0.12) if s > OPEN else (RIGHT + 0.12,):
                m.mast(b, s, o, 11.15, None, r=0.16, base=-0.6)
        for s in (12.1, 21.0, 39.4, 48.1, 66.3, 75.3, 93.4, 102.4):
            for o in (RIGHT - 0.24, 0.24 - LEFT) if s > OPEN else (RIGHT - 0.24,):
                m.shaft(
                    b,
                    [
                        (z(s) + 0.1, s - 0.09, s + 0.09, o - 0.09, o + 0.09),
                        (z(s) + 4.45, s - 0.09, s + 0.09, o - 0.09, o + 0.09),
                    ],
                    IRON,
                )  # lamps
