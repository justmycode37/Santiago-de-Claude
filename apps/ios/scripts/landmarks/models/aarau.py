"""Bahnhof Aarau (Theo Hotz, 2010): three long houses of glass laid side by side, the middle one higher and turned a little, a long canopy towards the Bahnhofplatz
and one of the largest station clocks of Europe, nine metres across, in front of the glass.

Measured: swissSURFACE3D (roofs, light wells, canopy, the ring of the clock, boxes on the roofs), swissBUILDINGS3D 3.0 (outlines), SWISSIMAGE.
After photos on Wikimedia Commons ("20140606-AarauGare-1", "Aarau-Bahnhof-2", "Bahnhof Aarau bei Sonnenuntergang", "Bahnhof Aarau neu", CC BY-SA): clock, letters, canopy, columns.
The houses are glass all over, so their fronts are one plain face each. Own frame: x along the front from the east to the west, front to the square at -y, tracks at +y.
Heights: square 383.9, canopy 388.9, terrace 395.1, light wells 402.2, outer houses 405.6, middle house 407.4.
Not known: the shop fronts under the canopy and at the first platform (glass behind columns here); the platform roof of the first track is not in here."""

from kit.station import dial, offset, sbb

W, M, Z, G = 'glass-wall', 'white-metal', 'zinc', 383.0
ma = lambda x: -9.45 + 0.0269 * x  # front of the house at the square
mf, mb = lambda x: -0.9 + 0.0765 * x, lambda x: 7.24 + 0.0768 * x  # front and back of the middle house
tb = lambda x: 14.86 + 0.0173 * x  # back of the house at the tracks
IGNORE = [
    ([(-130, -90), (130, -90), (130, -14.9), (-130, -14.9)], 370, 430, 'the square and the roof of the bus station'),
    ([(-130, -20), (130, -20), (130, 20), (-130, 20)], 370, 387.7, 'people and cars under the canopy'),
    ([(-130, -90), (-95.2, -90), (-95.2, 90), (-130, 90)], 370, 430, 'the next house in the east'),
    ([(99.3, -90), (130, -90), (130, 90), (99.3, 90)], 370, 430, 'the street in the west'),
    ([(-130, 13.1), (130, 13.1), (130, 90), (-130, 90)], 370, 390.6, 'the platform and its roof'),
    ([(-130, 15.5), (130, 15.5), (130, 90), (-130, 90)], 370, 430, 'the tracks'),
    ([(35, -3), (44, -3), (44, 2.5), (35, 2.5)], 405.8, 412, 'a frame with aerials'),
    ([(-29, 1), (-28, 1), (-28, 2.2), (-29, 2.2)], 408, 412, 'a pipe'),
]


def build(b):
    square(b)
    middle(b)
    tracks(b)
    wells(b)
    canopy(b)
    clock(b)
    boxes(b)


def house(b, poly, z0, top, roof='green-roof', mat=W, rim=0.35, drop=0.18):
    """A glass house on a footprint, counter-clockwise: walls, the metal edge of the roof and the roof a little lower."""
    b.prism(poly, z0, top - 0.3, mat, top=False)
    if b.lod == 2:
        b.prism(poly, top - 0.3, top, M, top=roof)
        return
    i = offset(poly, -rim, closed=True)
    o = offset(poly, 0.06, closed=True)
    b.rings(
        [[(*q, z) for q in r] for r, z in ((poly, top - 0.3), (o, top - 0.3), (o, top), (i, top), (i, top - drop))], M
    )
    b.flat(i, top - drop, roof)


def strip(f, g, xs):
    return [(x, f(x)) for x in xs] + [(x, g(x)) for x in xs[::-1]]


def square(b):
    with b.part('house-at-the-square'):
        p = [
            (-19.35, ma(-19.35)),
            (94.95, ma(94.95)),
            (95.0, 1.15),
            (61.8, 0.75),
            (41.4, 0.35),
            (41.4, mf(41.4) + 0.3),
            (25.6, mf(25.6) + 0.3),
            (25.6, -2.3),
            (-13.6, -2.75),
            (-13.6, mf(-13.6) + 0.3),
            (-19.35, mf(-19.35) + 0.3),
        ]
        house(b, p, 388.0, 405.62)
    with b.part('terrace'):
        house(
            b,
            [(-94.9, -10.35), (-19.2, -9.85), (-19.2, mf(-19.2) + 0.2), (-94.9, mf(-94.9) + 0.2)],
            388.0,
            395.2,
            'gravel',
        )
    with b.part('ground-floor'):
        b.prism([(-93.6, -8.4), (93.6, -4.8), (93.6, 5.5), (-93.6, -7.6)], G, 388.1, W, top=False)
        if b.lod < 2:
            for i in range(24):
                x = -91.0 + 8.0 * i
                b.lathe(x, min(ma(x), -9.7) + 0.55, [(0.27, G), (0.27, 388.05)], 'concrete', b.pick(12, 6), 60)
        b.flat([(-94.9, -10.35), (-19.3, -9.95), (94.95, ma(94.95)), (94.95, 6.0), (-94.9, -7.5)], 388.02, M, up=False)


def middle(b):
    with b.part('middle-house'):
        house(b, [(-95.0, mf(-95.0)), (97.75, mf(97.75)), (97.05, mb(97.05)), (-95.0, mb(-95.0))], G, 407.45)
    with b.part('west-end'):
        house(b, [(94.6, -0.95), (99.05, -0.95), (99.05, 6.2), (94.6, 5.9)], G, 402.2, 'gravel')


def tracks(b):
    with b.part('house-at-the-tracks'):
        back = [(-0.85, tb(-0.85)), (-50.0, tb(-50.0)), (-95.05, tb(-95.05))]
        f = [
            (-95.05, 2.75),
            (-91.4, 2.75),
            (-91.4, mb(-91.4) - 0.3),
            (-73.0, mb(-73.0) - 0.3),
            (-73.0, 5.55),
            (-37.4, 5.55),
            (-37.4, mb(-37.4) - 0.3),
            (-14.4, mb(-14.4) - 0.3),
            (-14.4, 7.85),
            (-0.85, 8.3),
        ]
        house(b, f + back, G, 405.62)
    with b.part('hall'):  # the low part along the first platform, with a strip of glass at its edge
        p = [(-1.0, mb(-1.0) - 0.2), (85.8, mb(85.8) - 0.2), (85.8, 15.25), (62.0, 14.98), (-1.0, 14.15)]
        house(b, p, G, 391.7, 'gravel')
        if b.lod < 2:
            a, c = (1.5, 13.5), (84.5, 14.55)
            b.beam((*a, 391.62), (*c, 391.62), 0.5, 0.1, 'glass-roof', caps=False)


def wells(b):
    with b.part('light-wells'):
        b.prism([(25.0, mf(25.0) + 0.1), (25.0, -2.5), (-13.0, -2.95), (-13.0, mf(-13.0) + 0.1)][::-1], 401.0, 402.2, Z)
        b.prism([(42.0, 0.2), (94.7, 0.95), (94.7, mf(94.7) + 0.1), (42.0, mf(42.0) + 0.1)], 401.0, 402.2, Z)
        b.prism([(-72.5, mb(-72.5) - 0.1), (-38.0, mb(-38.0) - 0.1), (-38.0, 5.75), (-72.5, 5.75)], 401.0, 402.2, Z)
        b.prism(
            [(-14.0, mb(-14.0) - 0.1), (-0.9, mb(-0.9) - 0.1), (-0.9, 8.5), (-14.0, 8.05)],
            G if b.lod < 2 else 391,
            402.2,
            W,
            top=Z,
        )
        b.prism(
            [(-95.0, mb(-95.0) - 0.1), (-91.0, mb(-91.0) - 0.1), (-91.0, 2.95), (-95.0, 2.95)], 388, 402.2, W, top=Z
        )


def canopy(b):
    e = [(-94.4, -14.75), (-48.6, -14.05), (2.2, -13.2), (62.8, -12.1), (95.1, -11.62)]
    w = [(-94.4, -10.2), (-48.6, -9.9), (2.2, ma(2.2) + 0.15), (62.8, ma(62.8) + 0.15), (95.1, ma(95.1) + 0.15)]
    s = (
        [(0.0, 388.3), (0.55, 388.16), (0.93, 388.3), (1.0, 388.55), (1.0, 388.92), (0.94, 388.96), (0.0, 388.38)]
        if b.lod < 2
        else [(0.0, 388.25), (1.0, 388.4), (1.0, 388.95), (0.0, 388.38)]
    )
    if b.lod == 2:
        e, w = [e[i] for i in (0, 2, 4)], [w[i] for i in (0, 2, 4)]
    with b.part('canopy'):
        r = [[(q[0], q[1] + (p[1] - q[1]) * t, z) for t, z in s] for p, q in zip(e, w)][::-1]
        b.rings(r, M, 35, cap0=M, cap1=M)


def clock(b):
    with b.part('clock'):
        a, c = (-19.35, ma(-19.35)), (94.95, ma(94.95))
        u = -10.58 + 19.35
        dial(b, a, c, u, 400.16, 4.4, 0.42, 0.05, (2, 38))
        sbb(b, a, c, 0.7, 395.35, 0.7, 0.16, 1.9)


def boxes(b):
    if b.lod == 2:
        return
    with b.part('boxes'):
        for x0, x1, y0, y1, z, s in (
            (16.5, 18.6, 1.7, 4.5, 409.0, 0),
            (9.7, 11.5, 1.2, 3.0, 408.95, 0),
            (1.6, 3.5, 0.6, 3.4, 408.95, 0),
            (-5.7, -4.1, 0.1, 2.4, 408.95, 0),
            (-4.0, -0.6, 2.6, 5.9, 409.5, 0),
            (53.4, 54.7, 6.0, 7.7, 408.5, 0),
            (82.0, 83.2, 8.4, 9.6, 408.6, 0),
            (-32.4, -30.3, -0.1, 0.9, 408.7, 0),
            (-87.8, -84.8, 1.4, 5.4, 407.3, 1),
            (-63.8, -31.0, 6.1, 8.7, 407.5, 1),
            (-73.9, -69.5, 6.2, 7.8, 407.1, 1),
        ):
            b.box(x0, y0, (407.2, 405.4)[s], x1, y1, z, Z)
