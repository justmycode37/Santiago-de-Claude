"""Bundeshaus Ost, Bern (Hans Wilhelm Auer, 1888–92): the mirror of the west wing, richer: coupled windows, reliefs, slate roofs."""

import bern_wing as wing
from kit.build import Opening as O, twin

IGNORE = [
    (
        [(-3.5, 1), (-2.5, 1), (-2.5, 2), (-3.5, 2)],
        568.8,
        582,
        'the flagpole: too thin for the scan, its place and height are from photos',
    )
]


def north(b, a, c, X, face, five, one, attic):
    """Towards the street: three doors between two windows, coupled windows in two storeys, triple ones under the cornice, reliefs at the corners."""
    pairs = [u + s * 1.35 for u in one for s in (-1, 1)]
    ground = (
        [O(u, 542.8, 2.1, 5.7, 'arch', 0.6, 'door') for u in five[1:4]]
        + [O(u, 544.6, 1.6, 3.9, 'arch', 0.4, bars=(2, (0.62,))) for u in (five[0], five[4])]
        + [O(u, 544.03, 1.15, 0.9, 'rect', 0.3) for u in pairs]
        + [O(u, 546.3, 1.3, 2.8, 'arch', 0.3, bars=(2, (0.66,))) for u in pairs]
    )
    upper = [
        twin(
            u, 550.05, 2.1, 4.05, 0.9, 2.95, gap=0.14, eye=0.62, eye_z=553.15, depth=0.45, plate=0.18, frame=(0.2, 0.08)
        )
        for u in five
    ] + [twin(u, 555.3, 2.1, 3.3, 0.9, 2.75, gap=0.14, depth=0.42, plate=0.18, frame=(0.2, 0.08)) for u in five + one]
    triples = [
        twin(u, 560.55, 2.45, 2.35, 0.68, 2.2, gap=0.15, n=3, shape='rect', depth=0.4, plate=0.1) for u in five + one
    ]
    face(
        a,
        c,
        ground,
        upper + [O(u, 551.0, 3.0, 2.0, 'rect', 0.1, 'limestone', frame=(0.12, 0.05)) for u in one],
        triples,
    )
    if b.lod == 0:
        for u in pairs:
            b.block(a, c, u - 0.45, u + 0.45, 543.05, 543.6, 0.18, 'dark')
        for u in [X + 3.1 * k for k in (-2.5, -1.5, -0.5, 0.5, 1.5, 2.5)]:
            b.pilaster(a, c, u, 0.45, 560.3, 563.4, 0.12, wing.W)


PANES = [
    (x, y, d)
    for d, q in dict(  # roof windows as they lie in SWISSIMAGE 2024, its lean taken out with the eaves
        n=[(s * (46.2 + k), 18.8) for s in (-1, 1) for k in (-3.75, 0, 3.75)]
        + [(s * (17.2 + 3.3 * k), -1.5) for s in (-1, 1) for k in range(7)],
        s=[(s * (46.2 + k), -15.8) for s in (-1, 1) for k in (-3.75, 0, 3.75)]
        + [(s * (20.5 + 3.3 * k), -14.9) for s in (-1, 1) for k in range(5)],
        e=[(-40.0, 13.8 - 3.05 * k) for k in range(5)] + [(52.3, 13.6), (52.3, -10.6)],
        w=[(40.0, 13.8 - 3.05 * k) for k in range(5)] + [(-52.4, 13.6 - 3.46 * k) for k in range(8)],
    ).items()
    for x, y in q
]


P = dict(
    panes=PANES,
    boxes=(
        (-7.0, -9.8, -5.6, -8.3, 568.3, 569.3, 'zinc'),
        (5.6, -9.8, 7.0, -8.3, 568.3, 569.3, 'zinc'),
        (-4.0, -3.1, -3.0, -2.1, 568.3, 569.2, 'zinc'),
        (12.6, 0.9, 14.0, 2.1, 566.5, 567.5, 'zinc'),
        (-10.4, -19.0, -9.3, -17.0, 566.5, 567.4, 'zinc'),
        (-9.7, -0.75, -9.1, 0.05, 566.6, 569.9, 'zinc'),
        (29.45, -4.85, 30.05, -4.2, 562.8, 564.3, 'zinc'),
        (-32.25, -4.9, -31.4, -4.1, 562.8, 564.28, 'zinc'),
    ),
    block=(15.0, -19.92, 4.33),
    link_y=(-15.96, -0.21),
    arm_y=(-16.7, 19.77),
    link_x=[17.2 + 3.35 * k for k in range(7)],
    end_step=3.7,
    side_step=3.3,
    court=[2.0 + 3.2 * k for k in range(6)],
    arms={
        -1: dict(
            inner=-39.07,
            outer=-53.69,
            proud=0,
            bay=None,
            cut=3.12,
            lantern=(-44.6, -48.3, -11.6, 14.4, 564.1),
            sides=[(-16.7, 19.77, 11)],
            hide=[(-13.6, -5.0), (13.5, 19.0)],
        ),
        1: dict(
            inner=38.67,
            outer=53.35,
            proud=0,
            bay=None,
            cut=3.12,
            lantern=(44.2, 47.9, -11.6, 14.4, 564.1),
            sides=[(-16.7, 19.77, 11)],
        ),
    },
    gate=wing.portal,
    gate_w=2.6,
    sills=2,
    court_doors=(0,),
    link_doors=(),
    front_doors=[(3.1 * k, 1.05) for k in (-1, 0, 1)],
    front_low=[(-6.2, 0.8), (6.2, 0.8)],
    pitch=31,
    roof='slate',
    link_pitch=32,
    link_cut=3.2,
    link_end=43.0,
    wells=[(22.3, 37.2, -9.9, -6.3, 564.0)],
    base=544.0,
    base_mat='limestone',
    attic='rect',
    skin=wing.R,
    arcade=False,
    north=north,
    pilasters=True,
    wide=1.95,
    parapet=(0.6, 0.25, 566.95),
    parapet_mat='zinc',
    deck=(0, 0, ((-8.0, 8.0, -0.3, 3.3), (-7.7, 9.0, -18.9, -15.1))),
    levels=(566.7, 564.0),
    deck_mat='green-roof',
    penthouse=[[(-9.5, -15.1), (9.0, -15.1), (9.0, -0.35), (-9.5, -0.35)]],
    house='white-metal',
    house_top=568.5,
    pole=(-3.0, 1.5, 579.0),
)


def build(b):
    wing.build(b, P)
    with b.part('barrel dormers'):
        if b.lod < 2:
            import math

            for y in (10.1, 6.7, 3.25, -0.2, -3.6, -7.05):  # half barrels of metal over the archive windows
                n = b.pick(6, 4)
                r = 0.98
                arc = [(y + r * math.cos(math.pi * i / n), 562.0 + r * math.sin(math.pi * i / n)) for i in range(n + 1)]
                arc = [(arc[0][0], 560.6)] + arc + [(arc[-1][0], 560.6)]
                b.rings(
                    [[(x, q, min(z, 562.9 + 0.06)) for q, z in arc] for x in (49.4, 54.0)],
                    'white-metal',
                    40,
                    closed=False,
                )
                b.face([(54.0, q, z) for q, z in arc], 'glass')
