"""Ganterbrücke, Ried-Brig (Christian Menn, 1976 – 1980), on the road over the Simplon.

Published: spans of 35, 50, 127, 174, 127, 80, 50 and 35 m, 678 m long, piers up to 150 m high (Wikipedia; Structurae).
Measured: swissSURFACE3D 2022. It sees the piers at every height, the girder's depth and haunches, the pylons' heads, and the walls in which the cables run: their upper edge falls by 17 cm a metre, the
lower one by 36 cm, so that beside the pylons an open triangle stays over the road. The piers stand where the published spans put them, to half a metre.
From photos: how deep the beam between a pylon's two legs is.
Looked at, Wikimedia Commons, category "Ganter bridge".
Along the bridge: metres from the survey's northern end; across: to the right."""

import numpy as np
from kit.bridge import Bridge

PYLONS, PIERS, ENDS = (217.0, 390.6), (39.5, 89.5, 517.3, 597.8, 647.8), (3.4, 684.0)
SUPPORTS = (39.5, 89.5, 217.0, 390.6, 517.3, 597.8, 647.8)
STONE = 'concrete'
IGNORE = [
    (
        x - 1.2,
        y - 1.2,
        x + 1.2,
        y + 1.2,
        'something thin on the low end of a wall with cables or just beyond it, 1.5 m high or a post of 7 m; only the scan shows it',
    )
    for x, y in (
        (-143.5, 112.2),
        (-149.4, 105.5),
        (-64.3, 21.6),
        (-33.9, -27.5),
        (-28.8, -20.1),
        (-159.5, 115.0),
        (56.9, -115.6),
        (-65.7, 23.1),
        (-67.0, 24.4),
        (-68.3, 25.9),
        (-69.6, 27.4),
        (-35.8, -25.3),
    )
]
HALF = (
    (-150, 6.6),
    (-129, 5.6),
    (-121, 5.0),
    (-113, 4.45),
    (-105, 4.2),
    (-90, 3.85),
    (-75, 3.75),
    (-50, 3.55),
    (-25, 3.35),
    (-9, 3.25),
    (-3, 3.7),
    (0, 4.0),
    (6.6, 4.5),
    (13.0, 5.0),
)  # metres over the road, half a pylon's length there


def half(h):
    return float(np.interp(h, *zip(*HALF)))


def deep(s):
    x = min(abs(s - p) for p in PYLONS + PIERS[1:4])
    return 2.5 + 2.6 * max(0, 1 - x / 28) ** 1.5


def upper(x):
    return 12.7 - 0.172 * x


def lower(x):
    return 12.5 - 0.365 * x


def build(b):
    m = Bridge('ganterbruecke')
    z = m.z
    near = PYLONS + PIERS[1:4]
    more = sorted(
        {
            p + e
            for p in near
            for e in (
                (-28, -20, -12, -5, 0, 5, 12, 20, 28)
                if b.lod == 0
                else (-28, -12, 0, 12, 28)
                if b.lod == 1
                else (-24, 0, 24)
            )
        }
    )
    with b.part('deck'):
        m.deck(
            b,
            5.05,
            5.05,
            2.5,
            STONE,
            kerb=(1.1, 0.5) if b.lod < 2 else (0, 0),
            soffit=lambda s: [(-5.05, deep(s)), (5.05, deep(s))],
            more=more,
        )
    with b.part('piers'):
        for p in PIERS:
            m.pier(b, p, z(p) - 2.2, 3.1, 10.2, STONE, lean=(0.003, 0))
        for p in ENDS:
            m.pier(b, p, z(p) - 0.8, 4.0, 10.1, STONE, lean=(0, 0))
    with b.part('pylons'):
        for p in PYLONS:
            d = z(p)
            g = m.ground(p, 0, 11, 13) - 2.5 - d
            hs = [h for h in (-129, -121, -113, -105, -90, -50, -9) if h > g + 3]
            hs = (
                hs
                if b.lod == 0
                else [h for h in hs if h in (-113, -90, -9)]
                if b.lod == 1
                else [h for h in hs if h in (-105,)]
            )
            m.tower(b, p, [(d + h, 2 * half(h), 12.2) for h in [g, *hs, -2.6]], STONE)
            for e in (-1, 1):
                up = [-3.2, 0, 6.6, 13.0] if b.lod == 0 else [-3.2, 13.0]
                o = sorted((e * 4.5, e * 6.1))
                m.shaft(b, [(d + h, p - half(h), p + half(h), *o) for h in up], STONE, cap=False)
            m.rib(
                b,
                [(p - 5.35, d + 14.35), (p - 0.7, d + 13.85), (p + 5.2, d + 14.95)],
                [(p - 5.0, d + 12.2), (p - 0.7, d + 12.2), (p + 5.0, d + 12.2)],
                -6.1,
                6.1,
                STONE,
            )
    with b.part('sails'):
        for p in PYLONS:
            for k in (-1, 1):
                xs = [4.4, 14, 24, 34.6, 44, 54, 64.5] if b.lod == 0 else [4.4, 34.6, 64.5]
                xs = xs if k > 0 else xs[::-1]
                up = [(p + k * x, z(p + k * x) + upper(x)) for x in xs]
                low = [(p + k * x, z(p + k * x) + (lower(x) if x < 34 else -0.35)) for x in xs]
                for e in (-1, 1):
                    m.rib(b, up, low, *sorted((e * 4.42, e * 5.3)), STONE)
