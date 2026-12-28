"""The country's buses: one low-floor body (after the Mercedes Citaro and, with poles, Hess's trolleybuses) in several lengths, a small bus, a coach and a double-decker, with the operators'
colours on them. See `Look`, and models/bus_post.py for how it is used."""

from dataclasses import dataclass
import numpy as np
from kit import Nose, shade, mix, shape as S

GLASS, BLACK = '#20262b', '#17191b'


@dataclass
class Look:
    """An operator's colours. `paint(s, T, side)` paints the walls as if the whole bus were one: x from its rear (0) to its front (T), `side` 'right' or 'left'; the kit puts windows,
    doors and arches over that. `front(f)` / `rear(f)` paint the ends the same way before their glass and lamps, `after(s, T, side)` goes over all of it (a line across the glass, a sign's shape)."""

    base: str = '#eceeee'
    paint: object = None
    front: object = None
    rear: object = None
    after: object = None
    roof: str = '#e4e6e6'
    skirt: str = None  # a darker lower edge
    band: str = BLACK  # what is between the panes
    doors: str = BLACK  # the doors' frames
    mirrors: str = BLACK
    mask: str = BLACK  # round the windscreen
    display: str = '#f0a030'
    lamps: str = 'modern'  # or 'round'
    power: str = 'diesel'  # 'electric' (a high roof all along), 'trolley' (that and poles), 'hybrid', 'hydrogen'
    # -- (all of these have what fits most)
    face: str = None  # 'citaro', 'ecitaro' (black down to the bumper), 'hess'; None: by `power`
    edge: str = None  # a line along the lower edge of the windows' band, up and down with it
    edge_wide: float = 0.07
    cap: str = None  # the roof's edge over the windows; None: `roof` where the roof is high, else `base`
    pillar: str = None  # the front corners beside the windscreen; None: `base`


#: The cars of each kind from its rear to its front: (name, length, axles from its rear, doors from its rear on the right). The whole is as long as they and the joints (1.0) between.
KINDS = {
    'mini': [('mini', 7.4, (1.9, 5.75), (4.1,))],
    'midi': [('midi', 10.6, (3.43, 7.80), (5.6, 9.62))],
    'solo': [('solo', 12.13, (3.43, 9.33), (1.42, 6.2, 11.15))],
    'solo2': [('solo2', 12.13, (3.43, 9.33), (6.2, 11.15))],
    'long': [('long', 13.7, (2.1, 3.45, 11.0), (7.4, 12.72))],
    'artic': [('artic-b', 6.83, (3.43,), (1.42, 5.5)), ('artic-a', 10.3, (1.6, 7.5), (4.4, 9.32))],
    'double': [
        ('double-b', 5.95, (2.75,), (0.95, 4.75)),
        ('double-m', 7.0, (1.9,), (4.9,)),
        ('double-a', 9.75, (1.6, 7.05), (4.4, 8.78)),
    ],
    'coach': [('coach', 12.9, (3.3, 9.9), (6.0, 11.95))],
    'decker': [('decker', 12.99, (2.35, 3.75, 10.15), (6.4, 12.1))],
}
W, H, Z0 = 2.55, 3.08, 0.30
TALL = 3.34  # with batteries or a trolleybus's gear all along the roof
SILL, TOP = 1.04, 2.44  # of the windows; the black goes on to CROWN
CROWN = 2.68
PROFILE = [(1.16, Z0), (1.275, 0.42, 0), (1.275, 2.50, 0), (1.20, 2.90, 0.18), (1.02, 3.05, 0.12), (0, H)]
FRONT = Nose(
    top=[(0, 2.05), (0.07, 2.50), (0.22, 2.84), (0.55, H)],
    low=[(0, 0.36), (0.3, Z0)],
    wide=[(0, 0.76), (0.06, 0.88), (0.25, 0.975), (0.5, 1)],
    rings=7,
)
REAR = Nose(
    top=[(0, 2.55), (0.08, 2.85), (0.35, H)],
    low=[(0, 0.42), (0.25, Z0)],
    wide=[(0, 0.84), (0.06, 0.93), (0.22, 1)],
    rings=5,
)
PROFILE_TALL = [(1.16, Z0), (1.275, 0.42, 0), (1.275, 2.62, 0), (1.20, 3.02, 0.3), (0.98, 3.29, 0.2), (0, TALL)]
FRONT_TALL = Nose(
    top=[(0, 2.05), (0.08, 2.52), (0.27, 2.92), (0.62, 3.20), (1.15, TALL)],
    low=[(0, 0.36), (0.3, Z0)],
    wide=[(0, 0.76), (0.06, 0.88), (0.25, 0.975), (0.5, 1)],
    rings=8,
)
REAR_TALL = Nose(
    top=[(0, 2.62), (0.10, 2.98), (0.45, TALL)],
    low=[(0, 0.42), (0.25, Z0)],
    wide=[(0, 0.84), (0.06, 0.93), (0.22, 1)],
    rings=6,
)


def kind_of(look):
    return look.face or {'trolley': 'hess', 'electric': 'ecitaro', 'hydrogen': 'ecitaro'}.get(look.power, 'citaro')


def tall(look):
    return look.power in ('electric', 'hydrogen', 'trolley')


def bus(v, kind, look, px=None, prefix=''):
    """Adds the cars of one kind of bus to the vehicle `v` -> their ids for a formation, from the rear to the front."""
    if kind in OWN:
        return OWN[kind](v, look, px, prefix)
    parts = KINDS[kind]
    T = sum(p[1] for p in parts) + (len(parts) - 1) * 1.0
    at = 0.0
    ids = []
    high = tall(look)
    h = TALL if high else H
    for i, (name, L, axles, doors) in enumerate(parts):
        c = v.car(prefix + name, L, W, h, Z0, px, join=(2.2, 0.42, h - 0.22))
        isRear, isFront = i == 0, i == len(parts) - 1
        ids.append(f'{v.id}/{prefix + name}')
        for s, side in ((c.side, 'right'), (c.left, 'left')):
            s.fill(look.base)
            if look.paint:
                with s.moved(at):
                    look.paint(s, T, side)
            if look.skirt:
                s.band(Z0 - 0.1, 0.5, look.skirt)
            wall(s, L, axles, doors if side == 'right' else (), look, isFront, isRear, side)
            if look.after:
                with s.moved(at):
                    look.after(s, T, side)
        c.arches(axles, r=0.56, z=0.47)
        c.doors = [float(d) for d in doors]
        c.roof.fill(look.roof)
        c.roof.rect(0.4, -0.95, L - 0.4, 0.95, shade(look.roof, 0.96), r=0.15)
        for q in range(1, int(L // 2.4) + 1):
            c.roof.rect(q * 2.4 - 0.01, -1.1, q * 2.4 + 0.01, 1.1, '#00000022')
        if isFront:
            face(c, look, h)
        if isRear:
            back(c, look, h)
        c.body(
            PROFILE_TALL if high else PROFILE,
            nose=(FRONT_TALL if high else FRONT) if isFront else None,
            tail=(REAR_TALL if high else REAR) if isRear else None,
            end=0.03,
            roof_from=0.80,
        )
        c.wheels(axles)
        c.under(0.4, L - 0.4, wide=2.1, z=0.2)
        roof(c, look, L, isRear, isFront, len(parts))
        if isFront:
            ends(c, look)
        if isRear:
            c.lamps([(1.06, 1.12)], bar=(0.13, 0.52), front=False)
        at += L + 1.0
    return ids


def lower(L, axles, isFront, isRear, a, b, hess=False, low=False):
    """The lower edge of the windows' black, from the rear to the front: it climbs over the wheels and comes down before the driver."""
    lo, up = SILL - 0.05, SILL + (0.05 if hess else 0.17)
    P = [(a, lo + (0.12 if isRear and not hess else 0))]
    for x in axles:
        if hess:
            continue
        for q, z in ((x - 1.05, lo), (x - 0.62, up), (x + 0.62, up), (x + 1.05, lo)):
            if a + 0.1 < q < b - 0.1:
                P.append((q, z))
    # (beside the driver it comes down, on an eCitaro to the bumper)
    if isFront:
        P = [p for p in P if p[0] < L - 1.7] + (
            [(L - 1.5, 0.88), (b, 0.76)]
            if low
            else [(L - 1.75, lo - (0 if hess else 0.10)), (b, lo - (0 if hess else 0.16))]
        )
    else:
        P.append((b, P[-1][1] if P[-1][0] > b - 0.5 else lo))
    return P


def wall(s, L, axles, doors, look, isFront, isRear, side):
    """One long dark band of glass, its panes, and the doors."""
    hess = kind_of(look) == 'hess'
    a, b = (0.36 if isRear else -0.1), (L - 0.27 if isFront else L + 0.1)
    P = lower(L, axles, isFront, isRear, a, b, hess, kind_of(look) == 'ecitaro')
    crown = CROWN if not hess else TOP + 0.10
    if tall(look) or look.cap:
        s.rect(-1, crown, L + 1, 9, look.cap or look.roof)
    if look.pillar and isFront:
        s.rect(L - 0.27, 0.95, L + 1, crown, look.pillar)
    if look.edge:
        s.poly([(x, z - look.edge_wide, 0.08) for x, z in P] + [(b, SILL + 0.5), (a, SILL + 0.5)], look.edge)
    s.poly(
        [(x, z, 0.08) for x, z in P] + [(b, crown, 0.22 if isFront else 0), (a, crown, 0.22 if isRear else 0)],
        look.band,
    )
    free, x = [], max(a, 0) + 0.08
    stops = sorted((d - 0.70, d + 0.70) for d in doors)
    end = min(b, L) - 0.07
    for p, q in stops + [(end, end)]:
        if p - x > 0.35:
            free.append((x, p))
        x = max(x, q)
    if isFront and side == 'left':
        free[-1] = (free[-1][0], L - 2.05)
        s.poly(
            [(L - 1.85, SILL - 0.02, 0.08), (L - 0.40, SILL - 0.10, 0.1), (L - 0.52, TOP, 0.12), (L - 1.85, TOP, 0.08)],
            GLASS,
            glass=1,
        )
    # (over the engine or the batteries behind there is black, but no glass)
    if isRear and not doors and side == 'left':
        s.grille(free[0][0] + 0.1, 1.35, free[0][0] + 1.0, 2.35, '#2b2f32', 9)
        free[0] = (free[0][0] + 1.15, free[0][1])
    over = [(x - 0.70, x + 0.70) for x in axles]
    for p, q in free:
        n = max(1, round((q - p) / 1.55))
        w = (q - p) / n
        for k in range(n):
            u0, u1 = p + k * w + 0.035, p + (k + 1) * w - 0.035
            s.window(
                u0,
                SILL + (0.22 if not hess and any(u0 < o1 and u1 > o0 for o0, o1 in over) else 0.05),
                u1,
                TOP,
                r=0.05,
                frame=0,
                tint=GLASS,
            )
    if isFront and side == 'right' and len(free):
        p, q = free[-1]
        s.rect(q - 1.15, TOP - 0.20, q - 0.25, TOP - 0.03, '#0e0f10', r=0.02)
        s.rect(q - 1.08, TOP - 0.16, q - 0.35, TOP - 0.07, look.display, r=0.02, alpha=0.85)
    for d in doors:
        s.rect(d - 0.70, 0.33, d + 0.70, TOP + 0.10, BLACK, r=0.05)
        s.rect(d - 0.67, 0.36, d + 0.67, TOP + 0.07, look.doors, r=0.05)
        for k in (-1, 1):
            s.window(d + k * 0.31 - 0.255, 0.46, d + k * 0.31 + 0.255, TOP - 0.02, r=0.06, frame=0, tint=GLASS)


def face(c, look, h):
    """The front: Mercedes's two of today, and Hess's. Everything as wide as the body is there (1.275)."""
    f = c.front
    f.fill(look.base)
    kind = kind_of(look)
    if look.front:
        look.front(f)
    if tall(look) or look.cap:
        f.rect(-2, 2.86, 2, 9, look.cap or look.roof)
    if look.pillar:
        [f.rect(k * 1.0, 0.95, k * 2, 2.86, look.pillar) for k in (-1, 1)]
    # (the line under the windows goes on round the front, below the windscreen's black)
    if look.edge:
        low, up = {'ecitaro': (0.74, 0.74), 'hess': (1.02, 1.02)}.get(kind, (1.05, 1.20))
        f.poly(
            [
                (-2, up - 0.08),
                (-1.2, up - 0.08),
                (-0.6, low - 0.08),
                (0.6, low - 0.08),
                (1.2, up - 0.08),
                (2, up - 0.08),
                (2, up),
                (1.2, up),
                (1.0, 1.4),
                (-1.0, 1.4),
                (-1.2, up),
                (-2, up),
            ],
            look.edge,
        )
    if kind == 'ecitaro':
        f.poly(
            [
                (-1.19, 0.74, 0.12),
                (1.19, 0.74, 0.12),
                (1.21, 2.60, 0.2),
                (1.04, 2.93, 0.25),
                (0, 2.86),
                (-1.04, 2.93, 0.25),
                (-1.21, 2.60, 0.2),
            ],
            look.mask,
        )
        top, sill = 2.38, 1.20
        for z in (0.99, 1.07):
            f.rect(-1.0, z, 1.0, z + 0.022, '#9aa2a8')
        f.circle(0, 1.03, 0.115, '#c9cfd3')
        f.circle(0, 1.03, 0.085, look.mask)
    elif kind == 'hess':
        f.poly(
            [
                (-1.17, 1.02, 0.14),
                (1.17, 1.02, 0.14),
                (1.19, 2.62, 0.2),
                (1.0, 2.90, 0.2),
                (-1.0, 2.90, 0.2),
                (-1.19, 2.62, 0.2),
            ],
            look.mask,
        )
        top, sill = 2.40, 1.10
        for k in (-1, 1):
            f.rect(k * 0.62, 0.62, k * 1.12, 0.88, '#24282b', r=0.10)
    else:
        f.poly(
            [
                (-1.17, 1.20, 0.12),
                (-0.6, 1.05, 0.3),
                (0.6, 1.05, 0.3),
                (1.17, 1.20, 0.12),
                (1.20, 2.62, 0.16),
                (1.02, 2.90, 0.2),
                (-1.02, 2.90, 0.2),
                (-1.20, 2.62, 0.16),
            ],
            look.mask,
        )
        top, sill = 2.42, 1.14
        for k in (-1, 1):
            f.poly(
                [(k * 0.72, 0.62, 0.05), (k * 1.10, 0.62, 0.06), (k * 1.24, 0.94, 0.08), (k * 1.02, 0.90, 0.05)],
                '#c6ccd0',
            )
            f.poly(
                [(k * 0.80, 0.66, 0.04), (k * 1.08, 0.66, 0.05), (k * 1.16, 0.86, 0.06), (k * 1.0, 0.83, 0.04)],
                '#3a4045',
            )
        f.circle(0, 0.86, 0.12, '#b9c0c5')
        f.circle(0, 0.86, 0.09, shade(look.base, 0.8))
    f.poly(
        [(-1.08, sill + 0.03, 0.12), (1.08, sill + 0.03, 0.12), (1.09, top, 0.08), (-1.09, top, 0.08)], GLASS, glass=1
    )
    f.rect(-0.95, top + 0.07, 0.95, top + 0.34, '#0b0c0d', r=0.03)
    f.rect(-0.86, top + 0.12, -0.52, top + 0.29, look.display, r=0.02)
    f.rect(-0.36, top + 0.14, 0.66, top + 0.27, look.display, r=0.02)
    f.rect(-0.7, 0.36, 0.7, 0.44, '#00000040', r=0.03)
    f.rect(-0.26, 0.50, 0.26, 0.61, '#f4f4f2', r=0.01)


def ends(c, look):
    """What sits on the front: mirrors and lamps."""
    kind = kind_of(look)
    c.mirrors(colour=look.mirrors, out=0.26, ahead=0.16, drop=0.55)
    if look.lamps == 'round':
        c.lamps([(0.98, 0.78)], r=0.09)
    elif kind == 'ecitaro':
        c.lamps([(0.98, 0.83)], bar=(0.22, 0.07))
    elif kind == 'hess':
        c.lamps([(0.74, 0.75), (0.98, 0.75)], r=0.075, n=8)
    else:
        c.lamps([(0.98, 0.76)], bar=(0.17, 0.10))


def back(c, look, h):
    f = c.rear
    f.fill(look.base)
    if look.rear:
        look.rear(f)
    if tall(look):
        f.rect(-2, 2.98, 2, 9, look.cap or look.roof)
        f.poly([(-0.98, 1.66, 0.15), (0, 1.54), (0.98, 1.66, 0.15), (1.05, 2.86, 0.15), (-1.05, 2.86, 0.15)], look.band)
        f.window(-0.88, 1.74, 0.88, 2.46, r=0.1, frame=0, tint=GLASS)
        sign = 2.56
    else:
        if look.cap:
            f.rect(-2, 2.90, 2, 9, look.cap)
        f.rect(-1.04, 1.62, 1.04, 2.84, look.band, r=0.16)
        f.window(-0.92, 1.70, 0.92, 2.42, r=0.1, frame=0, tint=GLASS)
        f.grille(-0.72, 0.66, 0.72, 0.98, shade(look.base, 0.72))
        sign = 2.50
    f.rect(-0.62, sign, 0.42, sign + 0.24, '#0b0c0d', r=0.03)
    f.rect(-0.54, sign + 0.05, -0.24, sign + 0.19, look.display, r=0.02)
    f.rect(-0.14, sign + 0.06, 0.32, sign + 0.18, look.display, r=0.02)
    f.rect(-0.26, 0.52, 0.26, 0.63, '#f4f4f2', r=0.01)
    for k in (-1, 1):
        f.poly(
            [(k * 0.94, 0.80, 0.05), (k * 1.24, 0.80, 0.03), (k * 1.24, 1.46, 0.03), (k * 1.0, 1.46, 0.06)], '#7d1316'
        )


def lid(c, x0, x1, wide, high, z, colour, slope=0.45):
    """A hood with sloping ends, of few faces."""
    w = wide / 2
    q = [(w, z), (w * 0.9, z + high), (-w * 0.9, z + high), (-w, z)]
    P = np.array(
        [(x, y, z + (h - z) * (0.1 if x in (x0, x1) else 1)) for x in (x0, x0 + slope, x1 - slope, x1) for y, h in q]
    )
    F = []
    for i in range(3):
        for k in range(3):
            a, b = i * 4 + k, i * 4 + 4 + k
            F += [(a, b + 1, b), (a, a + 1, b + 1)]
    c.add(P, F, colour, lods=(0, 1))


def roof(c, look, L, isRear, isFront, parts):
    z = (TALL if tall(look) else H) - 0.05
    light = shade(look.roof, 0.97)
    if tall(look):
        # (the hood is the body's own; in it lie the lids of the batteries and the air conditioning)
        a, b = 0.7, L - (1.7 if isFront else 0.7)
        n = max(2, round((b - a) / 1.9))
        w = (b - a) / n
        for k in range(n):
            c.roof.rect(a + k * w + 0.06, -0.72, a + (k + 1) * w - 0.06, 0.72, shade(look.roof, 0.88), r=0.08)
        c.gear(a + 0.3, a + 2.5, 1.4, 0.13, z=z, colour=shade(look.roof, 0.92))
        if look.power == 'trolley' and isRear:
            # (its two poles, from the roof's middle back up to the wires)
            x = min(L - 0.8, 5.2)
            c.gear(x - 0.5, x + 0.5, 1.1, 0.24, z=z, colour='#6a6f73')
            for s in (-1, 1):
                P, F = S.bar((x, s * 0.28, z + 0.36), (x - 6.0, s * 0.30, 5.45), 0.06)
                c.add(P, F, '#2c2e30', lods=(0, 1))
                P, F = S.box(x - 0.3, x + 0.3, s * 0.28 - 0.12, s * 0.28 + 0.12, z, z + 0.48, 0.04)
                c.add(P, F, '#5a5e61')
    else:
        hood = look.base if isFront and not look.cap else look.roof
        if isFront:
            lid(c, L - 4.9, L - 1.2, 1.95, 0.24, z, shade(hood, 0.98))
        if isRear:
            c.gear(0.7, 2.4, 1.6, 0.18, z=z, colour=light)
        if parts == 1:
            c.gear(4.0, 5.0, 0.9, 0.10, z=z, colour='#8f9498')
        else:
            c.gear(L * 0.42 - 1.0, L * 0.42 + 0.6, 1.7, 0.18, z=z, colour=light)
        if look.power == 'hybrid' and isFront:
            c.gear(1.2, 3.6, 1.7, 0.26, z=z, colour=light)


# -- the other bodies


def start(v, name, look, px, prefix, w, h, z0):
    _, L, axles, doors = KINDS[name][0]
    c = v.car(prefix + name, L, w, h, z0, px)
    c.doors = [float(d) for d in doors]
    for s, side in ((c.side, 'right'), (c.left, 'left')):
        s.fill(look.base)
        if look.paint:
            look.paint(s, L, side)
        if look.skirt:
            s.band(z0 - 0.1, 0.5, look.skirt)
    for f, p in ((c.front, look.front), (c.rear, look.rear)):
        f.fill(look.base)
        if p:
            p(f)
    c.roof.fill(look.roof)
    return c, L, axles, doors


def leaves(s, d, z0, z1, wide, look, n=2):
    """A narrow door of `n` leaves with tall panes."""
    s.rect(d - wide / 2 - 0.03, z0 - 0.03, d + wide / 2 + 0.03, z1 + 0.03, BLACK, r=0.06)
    s.rect(d - wide / 2, z0, d + wide / 2, z1, look.doors, r=0.05)
    w = wide / n
    for k in range(n):
        s.window(
            d - wide / 2 + k * w + 0.06,
            z0 + 0.12,
            d - wide / 2 + (k + 1) * w - 0.06,
            z1 - 0.10,
            r=0.06,
            frame=0,
            tint=GLASS,
        )


def mini(v, look, px=None, prefix=''):
    """A van's front and a body of its own height behind: Mercedes Sprinter with 15-22 seats."""
    c, L, axles, doors = start(v, 'mini', look, px, prefix, 2.02, 2.78, 0.32)
    for s, side in ((c.side, 'right'), (c.left, 'left')):
        lo = 1.20
        if look.edge:
            s.poly(
                [
                    (0.25, lo - look.edge_wide, 0.05),
                    (L - 1.0, lo - look.edge_wide, 0.05),
                    (L - 1.9, 2.3, 0.1),
                    (0.25, 2.3, 0.1),
                ],
                look.edge,
            )
        s.poly([(0.25, lo, 0.08), (L - 1.15, lo, 0.10), (L - 1.95, 2.20, 0.14), (0.25, 2.20, 0.1)], look.band)
        s.poly(
            [(L - 2.62, lo + 0.05, 0.05), (L - 1.32, lo + 0.05, 0.10), (L - 1.98, 2.10, 0.10), (L - 2.62, 2.10, 0.05)],
            GLASS,
            glass=1,
        )
        if side == 'right':
            s.windows(0.35, 3.35, lo + 0.05, 2.13, count=2, gap=0.08, r=0.06, frame=0, tint=GLASS)
            leaves(s, doors[0], 0.42, 2.25, 0.95, look)
        else:
            s.windows(0.35, L - 2.75, lo + 0.05, 2.13, count=3, gap=0.08, r=0.06, frame=0, tint=GLASS)
        s.rect(-1, 2.34, L + 1, 9, look.cap or look.base)
        s.line([(L - 2.68, 0.45), (L - 2.68, 2.2)], 0.015, '#00000060')
        s.poly(
            [(L - 0.62, 0.86, 0.04), (L - 0.10, 0.82, 0.04), (L - 0.22, 1.05, 0.04), (L - 0.66, 1.08, 0.04)], '#39404a'
        )
    c.arches(axles, r=0.44, z=0.37)
    f = c.front
    f.rect(-2, 0.2, 2, 0.52, shade(look.base, 0.42))
    f.poly([(-0.52, 0.62, 0.08), (0.52, 0.62, 0.08), (0.60, 0.98, 0.08), (-0.60, 0.98, 0.08)], '#1c1f22')
    f.circle(0, 0.80, 0.12, '#c6ccd0')
    f.circle(0, 0.80, 0.09, '#1c1f22')
    f.poly([(-0.93, 1.30, 0.1), (0.93, 1.30, 0.1), (0.80, 2.24, 0.15), (-0.80, 2.24, 0.15)], look.mask)
    f.poly([(-0.87, 1.36, 0.1), (0.87, 1.36, 0.1), (0.75, 2.16, 0.12), (-0.75, 2.16, 0.12)], GLASS, glass=1)
    f.rect(-0.5, 2.30, 0.5, 2.50, '#0b0c0d', r=0.03)
    f.rect(-0.42, 2.34, 0.4, 2.46, look.display, r=0.02)
    for k in (-1, 1):
        f.poly(
            [(k * 0.62, 0.78, 0.05), (k * 1.0, 0.84, 0.03), (k * 1.0, 1.08, 0.03), (k * 0.68, 0.98, 0.05)], '#39404a'
        )
    r = c.rear
    r.rect(-0.82, 1.22, 0.82, 2.18, look.band, r=0.1)
    [r.window(k * 0.42 - 0.36, 1.28, k * 0.42 + 0.36, 2.10, r=0.08, frame=0, tint=GLASS) for k in (-1, 1)]
    r.rect(-0.01, 0.5, 0.01, 2.6, '#00000060')
    r.rect(-0.26, 0.80, 0.26, 0.91, '#f4f4f2', r=0.01)
    for k in (-1, 1):
        r.rect(k * 0.84, 0.85, k * 1.01, 1.5, '#7d1316', r=0.02)
    c.body(
        [(0.92, 0.32), (1.01, 0.46, 0), (1.01, 1.3, 0), (0.90, 2.45, 0.25), (0.72, 2.72, 0.12), (0, 2.78)],
        roof_from=0.85,
        end=0.04,
        tail=Nose(top=[(0, 2.6), (0.12, 2.78)], low=[(0, 0.42), (0.2, 0.32)], wide=[(0, 0.93), (0.1, 1)], rings=3),
        nose=Nose(
            top=[
                (0, 0.90),
                (0.08, 1.02),
                (0.55, 1.18),
                (0.98, 1.32),
                (1.35, 1.85),
                (1.72, 2.36),
                (2.15, 2.68),
                (2.8, 2.78),
            ],
            low=[(0, 0.36), (0.4, 0.32)],
            wide=[(0, 0.80), (0.1, 0.89), (0.4, 0.97), (0.9, 1)],
            rings=10,
        ),
    )
    c.wheels(axles, r=0.36)
    c.under(0.4, L - 0.5, wide=1.7, z=0.24)
    c.mirrors(x=L - 1.35, z=1.42, out=0.22, drop=0.30, ahead=0.12, colour=look.mirrors)
    c.lamps([(0.82, 0.93)], bar=(0.20, 0.09))
    c.lamps([(0.92, 1.15)], bar=(0.10, 0.45), front=False)
    c.gear(1.2, 2.9, 1.2, 0.17, z=2.74, colour=shade(look.roof, 0.96))
    return [f'{v.id}/{prefix}mini']


def coach(v, look, px=None, prefix=''):
    """High-floor buses for passes and long lines: luggage below, windows from 1.6 m up."""
    h = 3.45
    c, L, axles, doors = start(v, 'coach', look, px, prefix, W, h, 0.32)
    lo, hi = 1.62, 2.86
    for s, side in ((c.side, 'right'), (c.left, 'left')):
        if look.edge:
            s.poly(
                [
                    (0.35, lo - look.edge_wide, 0.1),
                    (L - 1.9, lo - look.edge_wide, 0.1),
                    (L - 1.4, 1.18 - look.edge_wide, 0.1),
                    (L - 0.2, 1.18 - look.edge_wide, 0.05),
                    (L - 0.4, 2.5),
                    (0.35, 2.5),
                ],
                look.edge,
            )
        s.poly(
            [
                (0.35, lo, 0.15),
                (L - 1.9, lo, 0.1),
                (L - 1.4, 1.18, 0.1),
                (L - 0.22, 1.18, 0.12),
                (L - 0.52, hi + 0.12, 0.3),
                (0.35, hi + 0.12, 0.15),
            ],
            look.band,
        )
        s.rect(-1, hi + 0.12, L + 1, 9, look.cap or look.base)
        s.windows(0.48, L - 2.0, lo + 0.06, hi, count=6, gap=0.07, r=0.07, frame=0, tint=GLASS)
        s.poly(
            [
                (L - 1.86, lo + 0.06, 0.05),
                (L - 1.4, 1.26, 0.1),
                (L - 0.34, 1.26, 0.12),
                (L - 0.62, hi, 0.2),
                (L - 1.86, hi, 0.05),
            ],
            GLASS,
            glass=1,
        )
        for a in (4.4, 7.0, 8.0):
            s.rect(a, 0.62, a + 0.95, 1.38, '#00000050', r=0.04, width=0.02)
        if side == 'right':
            leaves(s, doors[0], 0.42, 2.30, 0.95, look)
            leaves(s, doors[1], 0.42, 2.45, 0.95, look, 1)
    c.arches(axles, r=0.57, z=0.49)
    f = c.front
    f.poly(
        [
            (-1.20, 1.20, 0.16),
            (1.20, 1.20, 0.16),
            (1.18, 3.0, 0.3),
            (0.9, 3.2, 0.2),
            (-0.9, 3.2, 0.2),
            (-1.18, 3.0, 0.3),
        ],
        look.mask,
    )
    f.poly([(-1.10, 1.28, 0.14), (1.10, 1.28, 0.14), (1.06, 2.72, 0.1), (-1.06, 2.72, 0.1)], GLASS, glass=1)
    f.rect(-2, 3.2, 2, 9, look.cap or look.base)
    f.rect(-0.85, 2.80, 0.85, 3.06, '#0b0c0d', r=0.03)
    f.rect(-0.76, 2.85, -0.44, 3.01, look.display, r=0.02)
    f.rect(-0.3, 2.87, 0.6, 2.99, look.display, r=0.02)
    f.rect(-0.55, 0.74, 0.55, 0.92, '#2a2e31', r=0.05)
    f.rect(-0.26, 0.50, 0.26, 0.61, '#f4f4f2', r=0.01)
    for k in (-1, 1):
        f.poly(
            [(k * 0.72, 0.66, 0.05), (k * 1.12, 0.68, 0.06), (k * 1.18, 0.96, 0.08), (k * 0.80, 0.90, 0.05)], '#3a4045'
        )
    r = c.rear
    r.rect(-1.0, 1.95, 1.0, 2.95, look.band, r=0.18)
    r.window(-0.9, 2.03, 0.9, 2.86, r=0.14, frame=0, tint=GLASS)
    r.grille(-0.75, 0.70, 0.75, 1.20, shade(look.base, 0.72))
    r.rect(-0.26, 1.40, 0.26, 1.51, '#f4f4f2', r=0.01)
    for k in (-1, 1):
        r.rect(k * 0.98, 0.90, k * 1.24, 1.60, '#7d1316', r=0.03)
    c.roof.rect(0.5, -0.9, L - 1.2, 0.9, shade(look.roof, 0.96), r=0.15)
    [c.roof.rect(x, -0.35, x + 0.8, 0.35, shade(look.roof, 0.86), r=0.06) for x in (3.6, 9.2)]
    c.body(
        [(1.16, 0.32), (1.275, 0.45, 0), (1.275, 1.9, 0), (1.20, 3.0, 0.35), (0.98, 3.36, 0.2), (0, h)],
        roof_from=0.80,
        tail=Nose(
            top=[(0, 2.7), (0.14, 3.2), (0.5, h)],
            low=[(0, 0.5), (0.35, 0.32)],
            wide=[(0, 0.84), (0.07, 0.94), (0.25, 1)],
            rings=5,
        ),
        nose=Nose(
            top=[(0, 1.15), (0.10, 1.75), (0.36, 2.70), (0.62, 3.2), (1.15, h)],
            low=[(0, 0.38), (0.3, 0.32)],
            wide=[(0, 0.74), (0.08, 0.88), (0.3, 0.975), (0.6, 1)],
            rings=8,
        ),
    )
    c.wheels(axles, r=0.50)
    c.under(0.4, L - 0.4, wide=2.1, z=0.24)
    c.mirrors(z=2.55, colour=look.mirrors, out=0.28, ahead=0.22)
    c.lamps([(0.98, 0.80)], bar=(0.24, 0.10))
    c.lamps([(1.09, 1.25)], bar=(0.14, 0.5), front=False)
    c.gear(5.2, 7.6, 1.7, 0.17, z=h - 0.05, colour=shade(look.roof, 0.96))
    return [f'{v.id}/{prefix}coach']


def decker(v, look, px=None, prefix=''):
    """Alexander Dennis Enviro500 as PostAuto has it: 4.0 m high, three axles."""
    h = 4.0
    c, L, axles, doors = start(v, 'decker', look, px, prefix, W, h, 0.28)
    low, high = (0.98, 1.86), (2.46, 3.40)
    for s, side in ((c.side, 'right'), (c.left, 'left')):
        if look.edge:
            s.rect(-1, high[0] - 0.07 - look.edge_wide, L + 1, high[0], look.edge)
        s.rect(1.0, low[0], L - 0.28, low[1] + 0.07, look.band, r=0.1)
        s.rect(0.32, high[0] - 0.07, L + 1, high[1] + 0.07, look.band, r=0.14)
        s.rect(-1, high[1] + 0.07, L + 1, 9, look.cap or look.base)
        a, b = (4.75 if side == 'right' else 4.75), L - 1.9
        for p, q in ((a, doors[0] - 0.72), (doors[0] + 0.72, L - 1.6)) if side == 'right' else ((a, b),):
            s.windows(p + 0.03, q - 0.05, low[0] + 0.05, low[1], wide=1.4, gap=0.07, r=0.06, frame=0, tint=GLASS)
        if side == 'left':
            s.window(L - 1.8, low[0] + 0.05, L - 0.42, low[1], r=0.1, frame=0, tint=GLASS)
        s.windows(0.44, L - 0.26, high[0], high[1], count=8, gap=0.07, r=0.08, frame=0, tint=GLASS)
        s.grille(0.35, 0.72, 1.3, 1.6, shade(look.base, 0.72), 7)
        if side == 'right':
            for d in doors:
                leaves(s, d, 0.36, 2.12, 1.25, look)
    c.arches(axles, r=0.55, z=0.47)
    f = c.front
    if look.edge:
        f.rect(-2, 0.94, 2, 1.4, look.edge)
        f.rect(-2, 1.02, 2, 2.3, look.base)
        f.rect(-2, 3.4, 2, 9, look.cap or look.base)
    f.poly(
        [(-1.18, 1.05, 0.2), (1.18, 1.05, 0.2), (1.20, 3.0, 0), (1.08, 3.62, 0.3), (-1.08, 3.62, 0.3), (-1.20, 3.0, 0)],
        look.mask,
    )
    f.poly([(-1.10, 1.12, 0.18), (1.10, 1.12, 0.18), (1.12, 2.02, 0.1), (-1.12, 2.02, 0.1)], GLASS, glass=1)
    f.rect(-0.95, 2.40, 0.95, 2.68, '#0b0c0d', r=0.03)
    f.rect(-0.86, 2.46, -0.52, 2.62, look.display, r=0.02)
    f.rect(-0.36, 2.48, 0.66, 2.60, look.display, r=0.02)
    f.poly([(-1.12, 2.74, 0.08), (1.12, 2.74, 0.08), (1.02, 3.54, 0.25), (-1.02, 3.54, 0.25)], GLASS, glass=1)
    f.rect(-0.26, 0.48, 0.26, 0.59, '#f4f4f2', r=0.01)
    for k in (-1, 1):
        f.rect(k * 0.62, 0.62, k * 1.16, 0.88, '#2f353a', r=0.10)
    r = c.rear
    r.rect(-2, 3.4, 2, 9, look.cap or look.base)
    r.rect(-1.0, 2.44, 1.0, 3.36, look.band, r=0.15)
    r.window(-0.92, 2.52, 0.92, 3.28, r=0.12, frame=0, tint=GLASS)
    r.grille(-0.8, 0.75, 0.8, 1.45, shade(look.base, 0.72))
    r.rect(-0.5, 2.02, 0.4, 2.26, '#0b0c0d', r=0.03)
    r.rect(-0.4, 2.07, 0.0, 2.21, look.display, r=0.02)
    r.rect(-0.26, 0.52, 0.26, 0.63, '#f4f4f2', r=0.01)
    for k in (-1, 1):
        r.rect(k * 1.0, 0.85, k * 1.22, 1.75, '#7d1316', r=0.03)
    c.roof.rect(0.5, -0.9, L - 0.9, 0.9, shade(look.roof, 0.96), r=0.15)
    [c.roof.rect(q * 2.1 - 0.01, -1.1, q * 2.1 + 0.01, 1.1, '#00000022') for q in range(1, 7)]
    c.body(
        [(1.16, 0.28), (1.275, 0.42, 0), (1.275, 2.9, 0), (1.19, 3.62, 0.3), (0.98, 3.92, 0.2), (0, h)],
        roof_from=0.80,
        tail=Nose(
            top=[(0, 3.55), (0.12, 3.85), (0.4, h)],
            low=[(0, 0.45), (0.3, 0.28)],
            wide=[(0, 0.86), (0.07, 0.95), (0.22, 1)],
            rings=5,
        ),
        nose=Nose(
            top=[(0, 1.9), (0.07, 2.55), (0.30, 3.40), (0.52, 3.75), (0.95, h)],
            low=[(0, 0.34), (0.3, 0.28)],
            wide=[(0, 0.76), (0.07, 0.89), (0.28, 0.975), (0.55, 1)],
            rings=8,
        ),
    )
    c.wheels(axles)
    c.under(0.4, L - 0.4, wide=2.1, z=0.2)
    c.mirrors(z=2.0, colour=look.mirrors, out=0.26, ahead=0.16, drop=0.5)
    c.lamps([(0.75, 0.75), (0.99, 0.75)], r=0.075, n=8)
    c.lamps([(1.10, 1.30)], bar=(0.13, 0.6), front=False)
    return [f'{v.id}/{prefix}decker']


OWN = {'mini': mini, 'coach': coach, 'decker': decker}
