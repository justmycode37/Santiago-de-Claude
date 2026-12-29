"""Bundeshaus West, Bern (Jakob Friedrich Studer, 1852–57): the first federal building, round arches everywhere, a red-brown roof."""

import bern_wing as wing
from kit.build import Opening as O

IGNORE = [
    (
        [(0.1, -5.1), (1.1, -5.1), (1.1, -4.1), (0.1, -4.1)],
        568.6,
        582,
        'the flagpole: too thin for the scan, its place and height are from photos',
    )
]


def north(b, a, c, X, face, five, one, attic):
    """Towards the street: an arcade of five arches, the windows over it in the same axes."""
    arches = [O(u, 542.4, 2.15, 6.0, 'arch', 1.0, 'dark') for u in five] + [wing.low(u) for u in one]
    face(a, c, arches, [wing.mid(u, 1.8) for u in five + one] + [wing.top(u) for u in five + one], attic)


PANES = [
    (x, y, d)
    for d, q in dict(  # roof windows as they lie in SWISSIMAGE 2024, its lean taken out with the eaves
        n=[(x, 23.5) for x in (-52, -50, -46.7, -44.6, 44, 46.4, 48.8, 51)]
        + [(x, -8.3) for x in (-34.2, -31, -27.7, -24.2, -20.9, -17.5, 20.2, 23.5, 27, 30.2, 33.7)],
        s=[(x, -21.2) for x in (-52, -50, -47.3, -45, 44, 45.9, 49, 50.9)]
        + [(s * x, -20.5) for s in (-1, 1) for x in (17.4, 21, 24.3, 27.8, 31.2, 34.6, 38)],
        e=[(-42.8, y) for y in (19, 15.7, 12, 8.7, 5, 1.5, -1.9, -5.6)]
        + [(53.8, y) for y in (19.6, 16, -11.9, -17.3)]
        + [(54.7, y) for y in (8.8, 5.7, 1.7, -2.2, -5.3)],
        w=[(42, y) for y in (19.6, 16, 12.1, 8.8, 5.5, 1.7, -1.9, -5.4)]
        + [(-54.3, y) for y in (18.9, 15.6, -12.9, -16.7)]
        + [(-57.3, y) for y in (8.4, 4.9, 1.4, -2.1, -5.8)],
    ).items()
    for x, y in q
]


P = dict(
    panes=PANES,
    pane=dict(s=(1.2, 1.9), sl=(1.25, 1.9), nl=(1.1, 1.3)),
    boxes=(
        (-12.7, -23.2, -11.0, -16.6, 565.8, 566.45, 'glass-roof'),
        (10.0, -23.2, 11.7, -16.6, 565.8, 566.45, 'glass-roof'),
        (-3.6, -25.3, -2.1, -24.95, 565.8, 567.3, 'zinc'),
    ),
    block=(14.9, -25.65, -2.96),
    link_y=(-21.75, -6.89),
    arm_y=(-22.52, 25.67),
    link_x=[16.65 + 3.45 * k for k in range(7)],
    end_step=4.43,
    side_step=3.55,
    court=[1.9 + 3.5 * k for k in range(9)],
    arms={
        -1: dict(
            inner=-39.74,
            outer=-56.47,
            proud=-60.13,
            bay=(-11.1, 14.19),
            cut=4.35,
            lantern=(-48.9, -51.1, -5.5, 4.8, 565.3),
            sides=[(-22.52, -11.1, 3), (-11.1, 14.19, 7), (14.19, 25.67, 3)],
        ),
        1: dict(
            inner=39.4,
            outer=56.06,
            proud=57.85,
            bay=(-11.5, 14.2),
            cut=4.15,
            lantern=(47.8, 49.4, -5.5, 4.8, 565.1),
            sides=[(-22.52, -11.5, 3), (-11.5, 14.2, 7), (14.2, 25.67, 3)],
            hide=[(-18.6, -11.0), (8.2, 13.4)],
        ),
    },
    gate=wing.door,
    gate_w=2.0,
    sills=0,
    court_doors=(3, 4, 5),
    link_doors=(1,),
    front_doors=[(3.1 * k, 1.075) for k in range(-2, 3)],
    front_low=[],
    pitch=26.7,
    roof='tile',
    link_cut=3.42,
    link_end=46.5,
    base=None,
    attic='arch',
    skin=wing.W,
    arcade=True,
    north=north,
    parapet=(0.1, 0.55, 566.68),
    parapet_mat=wing.W,
    deck=(0, 0, ((-9.0, 7.4, -7.6, -4.0), (-7.8, 7.9, -24.6, -20.2))),
    levels=(565.95, 564.1),
    deck_mat='green-roof',
    penthouse=[
        [
            (-11.0, -11.5),
            (-8.7, -11.5),
            (-8.7, -20.2),
            (8.4, -20.2),
            (8.4, -11.5),
            (10.7, -11.5),
            (10.7, -7.6),
            (-11.0, -7.6),
        ]
    ],
    house='copper',
    house_top=568.2,
    pole=(0.6, -4.6, 578.0),
)


def build(b):
    wing.build(b, P)
