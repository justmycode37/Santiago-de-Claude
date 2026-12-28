"""Cabins of the large cableways: z = 0 is the lower edge of the cabin, the rope runs along x above it."""

import numpy as np
from kit import vehicle, shade, shape as S
from .others_parts import skin, rounded_ends, hanger

BLACK, STEEL, DARK = '#191c1f', '#8b9094', '#3a3f43'


def cabin(
    v,
    name,
    L,
    W,
    H,
    low,
    high=None,
    *,
    band=(0.8, 1.95),
    belly=0.7,
    roof=None,
    rope=4.7,
    panes=2,
    front_panes=1,
    arm=False,
    foot=0.72,
    px=None,
    sill=DARK,
    bulge=0.45,
    colour=STEEL,
    frame=BLACK,
    rack=True,
):
    """A round cabin on one rope. `low`, `high`: the colours below and above its glass; `foot`: how wide its floor is, as a share."""
    c = v.car(name, L, W, H, 0.0, px)
    w = W / 2
    high = high or low
    for s in (c.side, c.front, c.rear):
        s.fill(low)
        s.band(band[1], H + 1, high)
        s.band(-1, 0.16, sill)
        s.rect(s.x0 - 1, band[0], s.x1 + 1, band[1], frame)
        s.windows(
            s.x0 + 0.13,
            s.x1 - 0.13,
            band[0] + 0.06,
            band[1] - 0.06,
            count=panes if s is c.side else front_panes,
            gap=0.05,
            r=0.12,
            frame=0,
        )
    c.side.line([(L / 2, 0.18), (L / 2, band[1])], 0.025, '#00000090')
    c.doors = [round(L / 2, 2)]
    c.roof.fill(roof or high)
    e = min(L * 0.36, 0.9)
    st = [
        (0, 0.70, 0.30 * H, 0.66 * H),
        (0.05, 0.79, 0.15 * H, 0.80 * H),
        (e * 0.25, 0.90, 0.05 * H, 0.91 * H),
        (e * 0.6, 0.97, 0, 0.98 * H),
        (e, 1, 0, H),
    ]
    st = [(x, w * q, lo, hi) for x, q, lo, hi in st]
    skin(
        c,
        st + [(L - x, *q) for x, *q in st[::-1]],
        [
            (w * foot, 0),
            (w * 0.92, H * 0.10, 0.12),
            (w, H * bulge, 0.4),
            (w * 0.93, H * 0.80, 0.3),
            (w * 0.66, H * 0.96, 0.15),
            (0, H),
        ],
        main=True,
        tol=0.1,
    )
    P, F = S.box(L / 2 - 0.35, L / 2 + 0.35, -0.2, 0.2, H - 0.06, H + 0.12, 0.05)
    c.add(P, F, colour, lods=(0, 1))
    if arm:
        # (three ropes: a bent arm up to a carriage with its rollers)
        y = [(L / 2, 0, H), (L / 2 - 0.35, 0, H + 1.4), (L / 2 - 0.2, 0, rope)]
        for a, b in zip(y, y[1:]):
            P, F = S.bar(a, b, 0.3, 0.38)
            c.add(P, F, colour, lods=(0, 1))
        P, F = S.box(L / 2 - 1.1, L / 2 + 0.9, -0.62, 0.62, rope - 0.1, rope + 0.28, 0.08, foot=True)
        c.add(P, F, colour, lods=(0, 1))
    else:
        hanger(c, rope, colour)
    if rack:
        for k in (-1, 1):
            P, F = S.box(
                L * 0.2, L * 0.8, min(k * w, k * (w + 0.12)), max(k * w, k * (w + 0.12)), 0.5, 0.85, 0.02, foot=True
            )
            c.add(P, F, '#5d6367')
    return c


def tramcar(
    v,
    name,
    L,
    W,
    H,
    low,
    high,
    *,
    band=(0.9, 2.15),
    roof='#8d9296',
    z=6.4,
    panes=4,
    px=None,
    sill=DARK,
    long_=2.0,
    frame=BLACK,
    slant=0.0,
):
    """The cabin of an aerial tramway below its carriage."""
    c = v.car(name, L, W, H, 0.0, px)
    w = W / 2
    for s in (c.side, c.front, c.rear):
        s.fill(low)
        s.band(band[1], H + 1, high)
        s.band(-1, 0.18, sill)
        s.rect(s.x0 - 1, band[0], s.x1 + 1, band[1], frame)
        s.windows(
            s.x0 + 0.14,
            s.x1 - 0.14,
            band[0] + 0.07,
            band[1] - 0.07,
            count=panes if s is c.side else 2,
            gap=0.06,
            r=0.08,
            frame=0,
        )
    c.door(L / 2, 0.14, band[1] + 0.02, wide=1.3, colour=low, pane=(band[0] - 0.05, 0.1), side=0.08)
    c.roof.fill(roof)
    c.roof.rect(L / 2 - 1.0, -0.7, L / 2 + 1.0, 0.7, shade(roof, 0.8), r=0.08)
    st = [
        (0, 0.86, 0.16 * H, 0.80 * H),
        (0.06 + slant * 0.4, 0.93, 0.06 * H, 0.90 * H),
        (0.22 + slant, 0.98, 0, 0.98 * H),
        (0.5 + slant, 1, 0, H),
    ]
    st = [(x, w * q, lo, hi) for x, q, lo, hi in st]
    skin(
        c,
        st + [(L - x, *q) for x, *q in st[::-1]],
        [(w * 0.88, 0), (w, H * 0.16, 0.12), (w, H * 0.80, 0.25), (w * 0.82, H * 0.97, 0.15), (0, H)],
        main=True,
        tol=0.15,
    )
    P, F = S.bar((L / 2, 0, H - 0.05), (L / 2, 0, z - 0.2), 0.34)
    c.add(P, F, STEEL, lods=(0, 1))
    P, F = S.box(L / 2 - 0.8, L / 2 + 0.8, -0.6, 0.6, H - 0.04, H + 0.22, 0.05)
    c.add(P, F, '#6d7377', lods=(0, 1))
    P, F = S.box(L / 2 - long_, L / 2 + long_, -0.4, 0.4, z - 0.32, z, 0.08, foot=True)
    c.add(P, F, '#a9b0b4', lods=(0, 1))
    return c


@vehicle('others-eiger', px=70)
def eiger(v):
    """The Eiger Express: 26 seats, black all round, a bent arm on three ropes."""
    cabin(
        v,
        'cabin',
        4.1,
        2.7,
        2.55,
        '#23272a',
        '#2c3135',
        band=(0.85, 2.0),
        panes=3,
        front_panes=2,
        rope=6.0,
        arm=True,
        colour='#33383c',
        roof='#30353a',
        foot=0.8,
    )


@vehicle('others-gondola', px=80)
def gondolas(v):
    """Cabins for eight or ten: Männlichen, Flims, Fräkmüntegg, Hasliberg and the rest."""
    cabin(v, 'red', 2.25, 2.1, 2.25, '#c5242a', '#d3d7d9')
    cabin(v, 'black', 2.2, 2.15, 2.3, '#24282b', '#2b3034', colour='#4a5054', bulge=0.5)
    cabin(v, 'silver', 2.2, 2.05, 2.25, '#c3c8cb', '#d3d7d9')
    cabin(v, 'blue', 2.0, 1.9, 2.15, '#1f66ad', '#dfe3e5')


@vehicle('others-tramway', px=64)
def tramways(v):
    """Large cabins: Felsenegg's red and blue one, the Dragon Ride, and those of the valleys."""
    tramcar(v, 'red', 4.4, 2.5, 2.6, '#c6281f', '#24282b', band=(0.95, 2.25))
    tramcar(v, 'blue', 4.4, 2.5, 2.6, '#1d74bd', '#24282b', band=(0.95, 2.25))
    tramcar(v, 'dragon', 5.6, 3.1, 2.8, '#33383c', '#c9ced1', band=(0.7, 2.3), slant=0.5, roof='#c9ced1')


@vehicle('others-lift', px=90)
def lift(v):
    """The lift from the Matte up to the minster's terrace: one iron and glass cabin."""
    c = v.car('cabin', 1.8, 1.7, 2.5, 0.0)
    c.roof.fill('#59635e')
    for s in (c.side, c.front, c.rear):
        s.fill('#4c5a54')
        s.windows(s.x0 + 0.12, s.x1 - 0.12, 0.95, 2.2, count=2, gap=0.07, r=0.04)
    skin(
        c,
        rounded_ends(0, 1.8, 0.85, 0, 2.5, 0.06, 0.06, n=2),
        [(0.85, 0), (0.85, 2.5, 0.05), (0, 2.5)],
        radius=0,
        n=1,
        main=True,
    )
    c.doors = [0.9]
