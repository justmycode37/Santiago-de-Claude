"""Fraumünster, Zürich: Romanesque choir and Gothic transept of the 13th century, the nave rebuilt in 1911 (Gustav Gull) with its west front and porch,
the north tower of 1732 under four gables with clocks and a copper spire.

Measured: swissSURFACE3D 2024 (roofs, belts, spire, buttresses to about 5 cm), swissBUILDINGS3D 3.0, SWISSIMAGE 2025. Windows, doors and tracery were read off
photos straightened onto the walls (views/fraumuenster.json has their addresses, authors and licences). Not seen, so assumed: the south windows of the nave
(as in the north) and of the transept (one great window, whose place the scan shows); the south aisle stands behind the cloister of the town hall.
Frame: x along the nave towards the Limmat (east), y towards the Münsterhof (north); y = 0.95 is the ridge of the nave."""

import math
import numpy as np
from kit.build import Opening as O, offset, rect

S, R, CU = 'molasse', 'tile-brown', 'copper'
FOOT = 408.2
IGNORE = []


def build(b):
    if b.lod == 2:
        far(b)
        tower(b)
        spire(b)
        return
    nave(b)
    aisles(b)
    west(b)
    transept(b)
    choir(b)
    chapel(b)
    tower(b)
    spire(b)
    if b.lod == 0:  # two rods on the ridge
        with b.part('nave'):
            [b.beam((x, y, 435.4), (x, y, 436.76), 0.09, 0.09, 'steel') for x, y in ((21.4, 1.3), (-3.5, 1.1))]


def far(b):
    """The far level: the same masses, each as simple as can be."""
    q = lambda x0, y0, x1, y1, z0, z1, m=S: b.face([(x0, y0, z0), (x1, y1, z0), (x1, y1, z1), (x0, y0, z1)], m)
    with b.part('nave'):
        x0, x1 = -28.9, 9.6
        q(1, 7.6, x0, 7.6, 418, 427.4)
        q(x0, -5.8, 1, -5.8, 418, 427.4)
        b.face([(x0, 8.15, 427.4), (x0, 0.95, 435.68), (x1, 0.95, 435.68), (x1, 8.15, 427.4)], R)
        b.face([(x0, -6.25, 427.4), (x1, -6.25, 427.4), (x1, 0.95, 435.68), (x0, 0.95, 435.68)], R)
        b.face(
            [
                (x0, 11.9, FOOT),
                (x0, -10.5, FOOT),
                (x0, -10.5, 418),
                (x0, -5.8, 421.8),
                (x0, -5.8, 427.88),
                (x0, 0.95, 435.66),
                (x0, 7.6, 428.0),
                (x0, 7.6, 422.2),
                (x0, 11.9, 418.4),
            ],
            S,
        )
        for x in LIGHTS:
            q(x + 0.8, 7.66, x - 0.8, 7.66, 422.3, 425.3, 'glass')
            q(x - 0.8, -5.86, x + 0.8, -5.86, 422.4, 425.3, 'glass')
            q(x + 0.8, 11.96, x - 0.8, 11.96, 411.8, 416, 'glass')
        q(1, 11.9, x0, 11.9, FOOT, 418.5)
        b.face([(x0, 12.38, 418.5), (x0, 7.5, 422.1), (1, 7.5, 422.1), (1, 12.38, 418.5)], R)
        q(x0, -10.5, 1, -10.5, FOOT, 417.9)
        b.face([(-17.3, -10.95, 417.85), (1, -10.95, 417.85), (1, -5.5, 421.9), (-17.3, -5.5, 421.9)], R)
        b.box(-28.7, -10.5, 417, -17.3, -5.7, 421.9, R, top='gravel')
        b.face(
            [
                (-28.96, 2.6, 417.5),
                (-28.96, -0.8, 417.5),
                (-28.96, -0.8, 421.5),
                (-28.96, 0.9, 424.4),
                (-28.96, 2.6, 421.5),
            ],
            'glass',
        )
        for y in (6.25, -5.58):
            b.box(-30.5, y, FOOT, -28.8, y + 1.17, 424.2, S)
        b.box(-30.22, -4.5, FOOT, -28.8, 6.35, 417.9, S)
        b.face(
            [(-30.27, 3.3, 409), (-30.27, -1.5, 409), (-30.27, -1.5, 413), (-30.27, 0.9, 416.3), (-30.27, 3.3, 413)],
            'dark',
        )
    with b.part('transept'):
        z = 427.45
        p = [(0.32, -13.05), (19.75, -12.6), (19.75, 7.9), (12.05, 7.9), (12.05, 15.7), (0.32, 15.7)]
        t0, t1 = (10.2, 8.7, 435.68), (10.2, -5.9, 435.68)
        w = [(0.75, -12.6), (19.3, -12.15), (19.3, 7.9), None, (12.05, 15.4), (0.75, 15.4)]
        [q(*w[i], *w[j], FOOT, z) for i, j in ((0, 1), (1, 2), (4, 5), (5, 0))]
        b.face([(*p[5], z), (*p[0], z), t1, t0], R)
        b.face([(*p[0], z), (*p[1], z), t1], R)
        b.face([(*p[1], z), (*p[2], z), (12.05, 7.9, 434.0), (12.05, 9.96, 434.0), t0, t1], R)
        b.face([(*p[4], z), (*p[5], z), t0, (12.05, 9.96, 434.0)], R)
        b.face(
            [(7.5, 15.46, 416), (5, 15.46, 416), (5, 15.46, 423.5), (6.25, 15.46, 426), (7.5, 15.46, 423.5)], 'glass'
        )
        b.box(-0.35, 15.2, FOOT, 12, 16.4, 415.2, S)
    with b.part('choir'):
        q(19, -6.2, 30, -6.2, FOOT, 426.6)
        q(30, -6.2, 30, 9.3, FOOT, 426.6)
        q(30, 9.3, 19, 9.3, FOOT, 426.6)
        e = (30.5, -6.95, 426.6), (30.5, 9.85, 426.6)
        t = (24.0, 1.45, 435.62)
        r = (10.4, 1.45, 435.62)
        b.face([(10.4, -6.95, 426.6), e[0], t, r], R)
        b.face([e[1], (19, 9.85, 426.6), (10.4, 9.85, 426.6), r, t], R)
        b.face([*e, t], R)
        for y, h in ((-0.9, 422), (2.0, 424.2), (4.95, 422)):
            q(30.06, y - 0.55, 30.06, y + 0.55, 412.6, h, 'glass')
        z = 416.78
        b.face([(26.4, 9.25, z), (26.4, 16.25, z), (19.35, 9.25, 421.25)], R)
        b.face([(26.4, 16.25, z), (19.25, 16.25, z), (19.25, 9.25, 421.25)], R)
        q(26, 9.2, 26, 15.3, FOOT, z)
        q(26, 15.3, 19.3, 15.3, FOOT, z)
        q(26.06, 11.1, 26.06, 13.1, 408.8, 414.2, 'dark')


def deep(b, u, z, w, h, iw, shape='pointed', foot=0.25, glass='glass', depth=0.5):
    """A window in a splayed reveal: a deep niche with the narrower pane in its back (farther off: the pane alone)."""
    d = (w - iw) / 2
    k = d * (1.0 if shape == 'arch' else 1.35)
    if b.lod:
        return O(u, z + foot, iw + d, h - foot - k / 2, shape, 0.3, glass)
    return O(
        u,
        z,
        w,
        h,
        shape,
        depth,
        glass,
        lights=[O(u, z + foot, iw, h - foot - k, shape, 0.12, glass)],
        plate=depth - 0.12,
    )


def tracery(b, a, c, u, z, zs, h, w, n, depth):
    """Posts and two rings of tracery just before the pane: n lights below the spring at zs, h the height of the head."""
    if b.lod:
        return
    P, _ = b.on_wall(a, c)
    t = 0.12
    d = -depth + 0.1
    for i in range(1, n):
        x = u + w * (i / n - 0.5)
        b.beam(P(x, z, d), P(x, zs, d), t, t, S, caps=False)
    for i in range(n):  # the little pointed heads of the lights
        x0 = u + w * (i / n - 0.5)
        s = w / n
        top = zs + s * 0.75
        b.beam(P(x0, zs, d), P(x0 + s / 2, top, d), t, t, S, caps=False)
        b.beam(P(x0 + s, zs, d), P(x0 + s / 2, top, d), t, t, S, caps=False)
    r = w * (0.24 if n > 2 else 0.2)
    zc = zs + h * 0.47
    k = 10
    q = [(u + r * math.cos(math.tau * i / k), zc + r * math.sin(math.tau * i / k)) for i in range(k)]
    for (p, y), (v, m) in zip(q, q[1:] + q[:1]):
        b.beam(P(p, y, d), P(v, m, d), t, t, S, caps=False)


def frieze(b, a, c, u0, u1, z, pitch=0.75, h=0.75, out=0.14):
    """A row of little blind arches hanging under the eaves whose foot is at z."""
    if b.lod:
        return
    P, l = b.on_wall(a, c)
    n = max(2, round((u1 - u0) / pitch))
    s = (u1 - u0) / n
    r = s / 2 - 0.07
    foot = z - h
    pts = [(u0, foot)]
    for i in range(n):
        m = u0 + (i + 0.5) * s
        pts += [(m - r * math.cos(math.pi * k / 4), foot + 0.12 + r * math.sin(math.pi * k / 4)) for k in range(5)]
    pts += [(u1, foot)]
    b.face([P(u, q, out) for u, q in pts] + [P(u1, z, out), P(u0, z, out)], S)
    for (u, q), (v, w) in zip(pts, pts[1:]):
        b.face([P(u, q, 0), P(v, w, 0), P(v, w, out), P(u, q, out)], S)


def eaves(b, path, wall, z, closed=False):
    """The underside of the overhanging tiles, from the roof's edge (path) back to the wall's line, and their edge."""
    for p, q, v, w in zip(path, path[1:], wall, wall[1:]):
        b.face([(*q, z - 0.16), (*p, z - 0.16), (*v, z - 0.16), (*w, z - 0.16)], S)
        b.face([(*p, z - 0.16), (*q, z - 0.16), (*q, z), (*p, z)], R)


def buttress(b, x, y, w, out, zt, zf, z0=FOOT):
    """A buttress before a wall that looks north (out > 0) or south: its back at y with the top at zt, its front `out` off with the top at zf."""
    s = 1 if out > 0 else -1
    b.hull(
        [
            (x + d, yy, z)
            for d in (-w / 2, w / 2)
            for yy, z in ((y - s * 0.1, z0), (y + out, z0), (y + out, zf), (y - s * 0.1, zt))
        ],
        S,
    )


BAYS = [-22.25, -17.6, -12.95, -8.3, -3.6]  # the buttresses of the nave
LIGHTS = [-25.0, -19.95, -15.3, -10.6, -5.95, -1.45]  # its windows
NW, NE_, SW_, SE_ = 7.42, 7.6, -5.8, -5.35  # the walls of its upper storey, west and east


# --- the nave


def nave(b):
    x0, x1, e = -29.05, 9.6, -28.7
    prof = [(-6.25, 427.4), (-4.55, 428.85), (0.95, 435.68), (6.45, 428.85), (8.15, 427.4)]
    with b.part('roof of the nave'):
        for (y, z), (v, w) in zip(prof, prof[1:]):
            b.face(
                [(x0, y, z), (x1, y, z), (x1, v, w), (x0, v, w)]
                if y > v
                else [(x0, v, w), (x0, y, z), (x1, y, z), (x1, v, w)],
                R,
            )
        for y, v, k in ((-6.25, SW_, 1), (8.15, NW, -1)):
            b.face([(x0, y, 427.24), (x1, y, 427.24), (x1, y, 427.4), (x0, y, 427.4)][::k], R)
            b.face([(x0, y, 427.24), (x0, v, 427.24), (x1, v, 427.24), (x1, y, 427.24)][::k], S)
        low = [(y, z - 0.2) for y, z in prof]
        b.face([(x0, y, z) for y, z in prof] + [(x0, y, z) for y, z in low[::-1]], R)
        for (y, z), (v, w) in zip(low, low[1:]):
            b.face([(x0, y, z), (x0, v, w), (e + 0.1, v, w), (e + 0.1, y, z)], S)
    with b.part('nave'):
        for a, c, s in (((1.0, NE_), (e, NW), 1), ((e, SW_), (1.0, SE_), -1)):
            u = lambda x: abs(x - a[0])
            ops = [deep(b, u(x), 421.9 + (0.25 if s < 0 else 0), 2.05, 3.95, 1.4) for x in LIGHTS]
            b.wall(a, c, 418, 427.3, S, ops)
            for x in LIGHTS:
                tracery(b, a, c, u(x), 422.2, 424.2, 1.3, 1.4, 3, 0.5)
            if b.lod < 2:
                y = lambda x: (NW if s > 0 else SW_) + (x - e) / 29.7 * ((NE_ - NW) if s > 0 else (SE_ - SW_))
                for x in [-28.2] + BAYS:
                    buttress(b, x, y(x), 0.72, s * 0.62, 426.0, 425.45, 418)


def aisles(b):
    x0, x1 = -28.7, 0.8
    # north
    prof = [(7.4, 422.3), (8.9, 420.85), (10.5, 419.5), (12.38, 418.5)]
    with b.part('roof of the north aisle'):
        for (y, z), (v, w) in zip(prof, prof[1:]):
            b.face([(x0, v, w), (x1, v, w), (x1, y, z), (x0, y, z)][::-1], R)
        b.face([(x1, 12.38, 418.34), (x0, 12.38, 418.34), (x0, 12.38, 418.5), (x1, 12.38, 418.5)], R)
        b.face([(x0, 11.75, 418.34), (x0, 12.38, 418.34), (x1, 12.38, 418.34), (x1, 11.75, 418.34)], S)
    with b.part('north aisle'):
        a, c = (x1, 11.8), (x0, 11.7)
        u = lambda x: x1 - x
        ops = [deep(b, u(x), 411.55, 1.95, 5.1, 1.4) for x in LIGHTS if x != -10.6] + [
            deep(b, u(-10.6), 412.8, 1.95, 3.85, 1.4)
        ]
        ops += [
            O(
                u(-10.6),
                408.75,
                2.9,
                3.75,
                'pointed',
                0.7,
                'door',
                lights=[O(u(-10.6), 408.75, 1.9, 3.05, 'pointed', 0.12, 'door', foot=True)],
                plate=0.55,
                foot=True,
            )
            if b.lod == 0
            else O(u(-10.6), 408.75, 2.2, 3.3, 'pointed', 0.4, 'door'),
            O(u(-25.0), 408.75, 1.15, 2.15, 'rect', 0.3, 'door'),
        ]
        b.wall(a, c, FOOT, 418.45, S, ops)
        for x in LIGHTS:
            tracery(b, a, c, u(x), 411.85 if x != -10.6 else 413.1, 414.9, 1.3, 1.4, 3, 0.5)
        b.band([a, c], FOOT, 409.35, 0.12, S, closed=False) if b.lod == 0 else None
        if b.lod < 2:
            for x in BAYS:
                buttress(b, x, 11.75, 1.02, 0.9, 417.95, 416.5)
                buttress(b, x, 12.4, 1.08, 0.72, 411.6, 411.3)
                if b.lod == 0:
                    b.hull(
                        [(x + d, y, z) for y in (12.3, 12.85) for d, z in ((-0.55, 416.1), (0.55, 416.1), (0, 417.35))],
                        S,
                    )
    # south: the aisle behind the cloister, and the house of the west bays
    with b.part('south aisle'):
        x2 = -17.3
        p = [(-5.2, 422.0), (-6.4, 421.55), (-8.2, 419.9), (-10.95, 417.85)]
        for (y, z), (v, w) in zip(p, p[1:]):
            b.face([(x2, v, w), (x1, v, w), (x1, y, z), (x2, y, z)], R)
        b.wall(
            (x2, -10.5),
            (x1, -10.5),
            FOOT,
            417.8,
            S,
            [deep(b, x - x2, 413.9, 1.7, 3.1, 1.2) for x in LIGHTS[1:] if x > x2 + 1] if b.lod < 2 else [],
        )
        b.face([(x2, -10.95, 417.69), (x2, -10.5, 417.69), (x1, -10.5, 417.69), (x1, -10.95, 417.69)], S)
        b.face([(x2, -10.95, 417.69), (x1, -10.95, 417.69), (x1, -10.95, 417.85), (x2, -10.95, 417.85)], R)
        y0, y1 = -10.55, -5.5
        b.wall((-28.72, y0), (x2, y0), FOOT, 419.4, S)
        b.wall((x2, y0), (x2, y1), 417, 419.4, S)
        b.face([(-28.6, y0, 419.35), (-28.6, y1, 419.35), (-26.45, y1, 422.35), (-26.45, y0, 422.35)][::-1], R)
        b.face([(x2, y0, 419.35), (x2, y1, 419.35), (-18.45, y1, 421.85), (-18.45, y0, 421.85)], R)
        b.face(
            [(-28.6, y0, 419.35), (x2, y0, 419.35), (-18.45, y0, 421.85), (-26.0, y0, 422.05), (-26.45, y0, 422.35)], R
        )
        b.face([(-26.45, y0, 422.35), (-26.0, y0, 422.05), (-26.0, y1, 422.05), (-26.45, y1, 422.35)][::1], 'zinc')
        b.face([(-26.0, y0, 422.05), (-18.45, y0, 421.85), (-18.45, y1, 421.85), (-26.0, y1, 422.05)], 'gravel')
        if b.lod < 2:
            b.box(-22.75, -8.9, 421.8, -21.2, -7.0, 422.75, 'zinc')


# --- the west front of 1911


def west(b):
    x = -28.7
    a, c = (x, 7.4), (x, -5.8)
    u = lambda y: 7.4 - y
    m = u(0.9)
    with b.part('west front'):
        ops = [deep(b, m, 417.6, 4.7, 8.05, 3.3, foot=0.3, depth=0.85)]
        b.wall(a, c, FOOT, 426.6, S, ops)
        tracery(b, a, c, m, 417.9, 421.3, 3.0, 3.3, 5, 0.85)
        rk = lambda y: (
            435.35 - 1.242 * abs(y - 0.95)
            if abs(y - 0.95) < 5.5
            else 435.35 - 1.242 * 5.5 - 0.84 * (abs(y - 0.95) - 5.5)
        )
        lan = []
        if b.lod == 0:  # the blind lancets of the gable, and its three slits
            for k in range(-8, 9):
                y = 0.93 - 0.62 * k
                top = rk(y) - 1.35
                if abs(k) < 2:
                    lan.append(O(u(y), 427.25, 0.36, 2.0 + (0.45 if k == 0 else 0), 'pointed', 0.4, 'dark'))
                    lan.append(O(u(y), 430.2, 0.46, top - 430.2, 'pointed', 0.16, S))
                    continue
                lan.append(O(u(y), 427.0, 0.46, max(0.7, top - 427.0), 'pointed', 0.16, S))
        elif b.lod == 1:
            lan = [O(m, 427.25, 1.6, 2.2, 'pointed', 0.3, 'dark')]
        b.wall(a, c, 426.6, 426.98, S)
        gable = [(u(y), rk(y)) for y in (-5.8, -4.55, 0.95, 6.45, 7.4)]
        b.wall(a, c, 426.98, 427.0, S, lan, gable)
        b.band([a, c], 426.55, 426.85, 0.16, S, closed=False)
        if b.lod < 2:
            for p, q in (
                ((7.75, rk(7.75)), (6.45, rk(6.45))),
                ((6.45, rk(6.45)), (0.95, 435.35)),
                ((0.95, 435.35), (-4.55, rk(-4.55))),
                ((-4.55, rk(-4.55)), (-5.95, rk(-5.95))),
            ):
                b.hull([(xx, y, z + d) for xx in (x - 0.22, x + 0.1) for y, z in (p, q) for d in (-0.45, 0.1)], S)
        # the walls before the two aisles
        for s, y0, y1, zi, zo in ((1, 7.4, 11.75, 422.35, 418.55), (-1, -5.8, -10.55, 421.9, 418.2)):
            q, r = ((x, y1), (x, y0)) if s > 0 else ((x, y0), (x, y1))
            l = abs(y1 - y0)
            zz = min(zi, zo) - 0.05
            k = abs(8.8 - y1) if s > 0 else abs(-6.85 - y0)
            b.wall(q, r, FOOT, 417.0, S)
            b.wall(
                q,
                r,
                417.0,
                zz,
                S,
                [O(k, 417.6, 0.62, 1.75, 'pointed', 0.3)] if b.lod < 2 else [],
                [(l, zi if s > 0 else zo), (0, zo if s > 0 else zi)],
            )
            b.band([q, r], 416.85, 417.12, 0.18, S, closed=False)
            b.hull(
                [
                    (xx, y, z + d)
                    for xx in (x - 0.15, x + 0.35)
                    for y, z in ((y0, zi), (y1 + s * 0.25, zo))
                    for d in (-0.1 if s > 0 else -1.4, 0.2)
                ],
                S,
            )

        for y, w, top in ((12.05, 1.1, 423.6), (-9.85, 0.95, 424.4)):  # the pinnacles at the corners
            t = 0.42
            b.box(x - 0.75, y - w / 2, FOOT, x + 0.35, y + w / 2, 416.3, S)
            b.hull(
                [
                    (xx, yy, z)
                    for xx, yy, z in (
                        (x - 0.75, y - w / 2, 416.3),
                        (x - 0.75, y + w / 2, 416.3),
                        (x + 0.35, y - w / 2, 416.3),
                        (x + 0.35, y + w / 2, 416.3),
                        (x - 0.15, y - t, 418.4),
                        (x - 0.15, y + t, 418.4),
                        (x + 0.3, y - t, 418.4),
                        (x + 0.3, y + t, 418.4),
                    )
                ],
                S,
            )
            if b.lod < 2:
                cx = x + 0.28
                b.box(cx - t, y - t, 416.2, cx + t, y + t, 420.4, S)
                b.pyramid(rect(cx - t * 1.15, y - t * 1.15, cx + t * 1.15, y + t * 1.15), 420.4, top - 0.35, S)
                b.lod or b.lathe(
                    cx, y, [(0.0, top - 0.75), (0.2, top - 0.55), (0.1, top - 0.35), (0.2, top - 0.2), (0, top)], S, 8
                )
                for f, g in ((0, -1), (0, 1), (-1, 0), (1, 0)):
                    b.lod or b.hull(
                        [
                            (cx + f * t * k + g * h, y + g * t * k + f * h, z)
                            for k in (0.8, 1.2)
                            for h, z in ((-t, 419.8), (t, 419.8), (0, 421.0))
                        ],
                        S,
                    )
    with b.part('buttresses of the front'):
        for y0, y1 in ((6.25, 7.42), (-5.58, -4.41)):
            m_ = (y0 + y1) / 2
            b.box(x - 1.92, y0, FOOT, x + 0.1, y1, 418.3, S)
            b.box(x - 1.35, y0 + 0.1, 418.2, x + 0.1, y1 - 0.1, 423.4, S)
            b.hull(
                [
                    (xx, yy, z)
                    for yy in (y0 - 0.05, y1 + 0.05)
                    for xx, z in ((x - 1.95, 423.35), (x + 0.1, 423.35), (x - 1.95, 423.6), (x + 0.1, 425.55))
                ],
                S,
            )
            if b.lod == 0:
                b.box(x - 2.0, y0 - 0.08, 408.2, x + 0.1, y1 + 0.08, 409.3, S)
                b.box(x - 2.0, y0 - 0.07, 418.05, x + 0.1, y1 + 0.07, 418.3, S, bottom=True)
                b.box(
                    x - 1.92, y0 + 0.02, 421.9, x - 1.2, y1 - 0.02, 423.4, S, bottom=True
                )  # the canopy over two figures
                for d in (-0.29, 0.29):
                    b.box(x - 1.84, m_ + d - 0.26, 418.2, x - 1.3, m_ + d + 0.26, 419.75, S)
                    b.statue(x - 1.58, m_ + d, 419.75, 2.1, S, 270)
                    b.hull(
                        [
                            (xx, m_ + d + e, z)
                            for xx in (x - 1.98, x - 1.5)
                            for e, z in ((-0.28, 421.95), (0.28, 421.95), (0, 422.75))
                        ],
                        S,
                    )
            elif b.lod == 1:
                b.box(x - 1.8, y0 + 0.1, 418.2, x - 1.3, y1 - 0.1, 423.4, S)
        # the stair turret in the southern corner
        b.box(x - 1.1, -4.5, 417, x + 0.1, -2.95, 419.3, S)
        b.hull(
            [
                (xx, y, z)
                for xx, y, z in (
                    (x - 1.2, -4.5, 419.25),
                    (x - 1.2, -2.85, 419.25),
                    (x + 0.1, -2.85, 419.25),
                    (x + 0.1, -4.5, 419.25),
                    (x - 0.3, -4.5, 421.2),
                    (x + 0.1, -4.5, 421.2),
                    (x + 0.1, -3.9, 421.2),
                )
            ],
            S,
        )
    with b.part('porch'):
        x2 = -30.22
        a, c = (x2, 6.35), (x2, -4.5)
        u = lambda y: 6.35 - y
        ops = [O(u(0.9), FOOT + 0.7, 5.1, 7.6, 'pointed', 1.5, S, foot=True, rise=3.65)] + [
            O(u(y), 413.05, 0.38, 1.35, 'rect', 0.3) for y in (5.05, -3.3)
        ]
        b.wall(a, c, FOOT, 417.1, S, ops if b.lod < 2 else [O(u(0.9), FOOT + 0.7, 5.1, 7.6, 'pointed', 0.5, 'dark')])
        b.flat(rect(x2, -4.5, x + 0.1, 6.35), 417.08, 'paving')
        P, l = b.on_wall(a, c)
        b.band([a, c], 416.75, 417.12, 0.2, S, closed=False)
        if b.lod < 2:
            for p, q in ((0, u(3.55)), (u(-1.75), l)):
                b._block(P, p, q, 412.55, 412.85, 0.18, S)
            q = [
                P(u(0.9) + d, 408.95 + h, -1.44)
                for d, h in ((-1.02, 0), (1.02, 0), (1.02, 3.0), (0.6, 3.35), (0, 3.5), (-0.6, 3.35), (-1.02, 3.0))
            ]
            b.face(q, 'door')
            # the ogee hood with its finial
            hood = [
                (2.55, 412.85),
                (2.44, 413.7),
                (2.12, 414.6),
                (1.6, 415.45),
                (0.95, 416.3),
                (0.45, 416.95),
                (0.14, 417.9),
            ]
            hood = hood if b.lod == 0 else hood[::2] + hood[-1:] if len(hood) % 2 == 0 else hood[::2]
            for s in (-1, 1):
                for (d, z), (e, w) in zip(hood, hood[1:]):
                    b.hull(
                        [
                            P(u(0.9) + s * dd, zz, o)
                            for dd, zz in ((d, z), (e, w), (d + 0.34, z + 0.05), (e + 0.34, w + 0.05))
                            for o in (-0.05, 0.3)
                        ],
                        S,
                    )
                if b.lod == 0:
                    for d, z in ((2.88, 413.3), (2.62, 414.4), (2.12, 415.35), (1.5, 416.15), (0.92, 416.85)):
                        b.lathe(
                            *P(u(0.9) + s * d, z, 0.2)[:2],
                            [(0, z - 0.2), (0.24, z), (0.1, z + 0.2), (0, z + 0.25)],
                            S,
                            6,
                        )
        if b.lod == 0:
            b.box(x2 - 0.25, 0.75, 417.1, x2 + 0.05, 1.05, 419.75, S)
            b.lathe(x2 - 0.1, 0.9, [(0, 418.35), (0.5, 418.55), (0.55, 418.95), (0.15, 419.1)], S, 4)
            b.lathe(x2 - 0.1, 0.9, [(0.1, 419.6), (0.25, 419.75), (0.1, 419.95), (0, 420.0)], S, 8)
            for s in (-1, 1):  # the tympanum's mouldings round the door
                b.beam(P(u(0.9) + s * 1.2, 408.9, -1.4), P(u(0.9) + s * 1.2, 412.3, -1.4), 0.2, 0.2, S)
                arc = [(1.2, 412.3), (1.15, 413.1), (0.85, 414.1), (0, 415.3)]
                for (d, z), (e, w) in zip(arc, arc[1:]):
                    b.beam(P(u(0.9) + s * d, z, -1.4), P(u(0.9) + s * e, w, -1.4), 0.2, 0.2, S)
        for y0, y1 in ((1.05, 6.25), (-4.41, 0.75)):
            if b.lod == 0:
                b.balustrade(
                    [(x2 + 0.05, y1), (x2 + 0.05, y0)], 417.1, 1.1, S, closed=False, posts=5.2, w=0.24, gap=0.42
                )
            elif b.lod == 1:
                b.box(x2 + 0.05, y0, 417.0, x2 + 0.3, y1, 418.2, S)


# --- transept, choir and the porch chapel beside the tower


def transept(b):
    x0, x1, e0, e1 = 0.75, 19.3, 0.32, 19.75
    z = 427.45
    W = lambda x: z + (x - e0) * (435.68 - z) / (10.2 - e0)
    Ea = lambda x: z + (e1 - x) * (435.68 - z) / (e1 - 10.2)
    nb, sb = 13.9, -11.15
    inv = lambda q: e0 + (q - z) / (435.68 - z) * (10.2 - e0)
    inve = lambda q: e1 - (q - z) / (435.68 - z) * (e1 - 10.2)
    with b.part('roof of the transept'):
        t = (10.2, 8.7, 435.68), (10.2, -5.9, 435.68)
        c = 12.05
        zn, zs = 429.1, 429.05
        b.face([(e0, 15.7, z), (inv(zn), nb, zn), t[0], t[1], (inv(zs), sb, zs), (e0, -13.05, z)][::-1], R)
        b.face([(e0, 15.7, z), (c, 15.7, z), (c, nb, zn), (inv(zn), nb, zn)][::-1], R)
        yc = 8.7 + (15.7 - 8.7) * (c - 10.2) / (e1 - 10.2)
        b.face([(inv(zn), nb, zn), (c, nb, zn), (c, yc, Ea(c)), t[0]][::-1], R)
        b.face([t[1], (inve(zs), sb + 0.3, zs), (e1, -12.6, z), (e1, 7.9, z), (c, 7.9, Ea(c)), (c, yc, Ea(c)), t[0]], R)
        b.face([(e0, -13.05, z), (e1, -12.6, z), (inve(zs), sb + 0.3, zs), (inv(zs), sb, zs)], R)
        b.face([(inv(zs), sb, zs), (inve(zs), sb + 0.3, zs), t[1]], R)
        ring = [(c, 15.7), (e0, 15.7), (e0, -13.05), (e1, -12.6), (e1, 7.9)]
        wall = [(c, 15.25), (x0, 15.25), (x0, -12.6), (x1, -12.15), (x1, 7.9)]
        eaves(b, ring, wall, z)
        if b.lod < 2:
            for x, y, f, zz in (
                (9.1, 13.5, 0, 429.6),
                (6.3, -10.6, 180, 429.7),
                (13.6, -10.5, 180, 429.7),
                (17.2, -3.6, 90, 429.65),
            ):
                hatch(b, x, y, f, zz)
    with b.part('transept'):
        p = [(12.0, 15.25), (x0, 15.25), (x0, -12.6), (x1, -12.15), (x1, 8.0)]
        u = lambda x: 12.0 - x
        big = lambda q: deep(b, q, 415.85, 3.7, 11.0, 2.4, foot=0.2, depth=0.8)
        b.wall(p[0], p[1], FOOT, 427.35, S, [big(u(6.2))])
        tracery(b, p[0], p[1], u(6.2), 416.1, 423.35, 2.5, 2.4, 3, 0.8)
        b.wall(p[1], p[2], FOOT, 427.35, S)
        b.wall(p[2], p[3], FOOT, 427.35, S, [big(6.3)])
        tracery(b, p[2], p[3], 6.3, 416.1, 423.35, 2.5, 2.4, 3, 0.8)
        b.wall(p[3], p[4], FOOT, 427.35, S)
        frieze(b, p[1], p[2], 0.9, 7.1, 427.28, 0.72, 0.85)
        frieze(b, p[2], p[3], 0.6, 18.0, 427.28, 0.72, 0.85)
        # the thicker foot of the north wall with its door
        a, c = (12.0, 16.35), (-0.35, 16.35)
        o = lambda x: 12.0 - x
        door = [
            O(o(4.35), 408.6, 1.55, 2.75, 'pointed', 0.35, 'door', foot=True, frame=(0.28, 0.12)),
            O(o(10.75), 409.6, 0.45, 1.25, 'rect', 0.3),
        ]
        b.wall(a, c, FOOT, 414.65, S, door if b.lod < 2 else [])
        b.wall(c, (-0.35, 15.0), FOOT, 414.65, S)
        b.wall((-0.35, 15.0), (1.0, 15.0), FOOT, 414.65, S)
        b.face([(12.0, 16.45, 414.6), (-0.35, 16.45, 414.6), (-0.35, 15.2, 416.0), (12.0, 15.2, 416.0)], S)
        b.face([(12.0, 16.45, 414.6), (12.0, 16.3, 414.5), (-0.35, 16.3, 414.5), (-0.35, 16.45, 414.6)], S)
        b.lod or b.block((12.0, 15.25), (0.75, 15.25), 0, 11.25, 415.85, 416.05, 0.14, 'zinc')
        b.face([(-0.35, 16.45, 414.6), (-0.35, 15.2, 414.6), (-0.35, 15.2, 416.0)][::1], S)
        if b.lod == 0:
            P, _ = b.on_wall(a, c)
            for s in (-1, 1):
                b.beam(P(o(4.35) + s * 1.25, 411.1, 0.08), P(o(4.35), 413.6, 0.08), 0.2, 0.24, S)
            b.lathe(
                *P(o(4.35), 0, 0.1)[:2], [(0.08, 413.4), (0.08, 414.0), (0.22, 414.15), (0.1, 414.35), (0, 414.6)], S, 6
            )
            b._block(P, o(8.1), o(6.9), 410.2, 411.8, 0.22, S)
            b.hull(
                [
                    P(q, z_, d)
                    for q in (o(8.35), o(6.65))
                    for z_, d in ((411.7, 0.65), (411.7, -0.05), (411.85, 0.65), (412.5, -0.05))
                ],
                R,
            )
        # the corner buttress with its little gable, the slab over it, and the one against the tower
        b.box(-0.35, 15.0, 414, 0.95, 16.5, 419.7, S)
        b.hull([(x, y, q) for y in (14.9, 16.62) for x, q in ((-0.5, 419.65), (1.1, 419.65), (0.3, 420.95))], S)
        b.lod == 2 or b.box(-0.05, 15.0, 419.6, 0.75, 15.65, 424.0, S)
        b.hull(
            [
                (x, y, q)
                for x in (11.05, 12.25)
                for y, q in ((15.0, FOOT), (17.0, FOOT), (17.0, 413.6), (16.5, 414.9), (15.0, 414.9))
            ],
            S,
        )
        b.hull(
            [(x, y, q) for x in (11.1, 12.2) for y, q in ((15.0, 414.8), (16.5, 414.8), (16.5, 418.4), (15.0, 423.4))],
            S,
        )
        b.box(11.3, -14.4, FOOT, 13.3, -12.1, 421.2, S, top=R)


def hatch(b, x, y, face, z, w=1.05, h=0.95):
    """One of the small wooden dormers under a tiled hood."""
    b.dormer(x, y, face, z, w, h, 1.6, 'wood-dark', R, 'gable', 22, True, over=0.3, win=(0.6, 0.6), bars=None)


def choir(b):
    x1, y0, y1 = 29.95, -6.2, 9.3
    e0, e1, ex = -6.95, 9.85, 30.5
    z, zb, zr = 426.62, 428.1, 435.62
    k0, k1, kx = -5.08, 7.98, 28.6
    with b.part('roof of the choir'):
        t = (24.0, 1.45, zr)
        w = 10.4
        n = 19.0
        b.face([(w, e0, z), (ex, e0, z), (kx, k0, zb), (w, k0, zb)], R)
        b.face([(w, k0, zb), (kx, k0, zb), t, (w, 1.45, zr)], R)
        b.face([(n, e1, z), (ex, e1, z), (kx, k1, zb), (n, k1, zb)][::-1], R)
        b.face([(w, k1, zb), (kx, k1, zb), t, (w, 1.45, zr)][::-1], R)
        b.face([(ex, e0, z), (ex, e1, z), (kx, k1, zb), (kx, k0, zb)], R)
        b.face([(kx, k0, zb), (kx, k1, zb), t], R)
        eaves(b, [(n, e0), (ex, e0), (ex, e1), (n, e1)], [(n, y0), (x1, y0), (x1, y1), (n, y1)], z)
        if b.lod < 2:
            for x, y, f, q in (
                (27.65, 3.9, 90, 429.65),
                (27.65, -0.9, 90, 429.65),
                (25.4, 7.0, 0, 429.2),
                (21.9, 5.4, 0, 431.05),
            ):
                hatch(b, x, y, f, q)
    with b.part('choir'):
        south, east, north = ((19.0, y0), (x1, y0)), ((x1, y0), (x1, y1)), ((x1, y1), (19.0, y1))
        g = dict(shape='arch', foot=0.15, depth=0.75)
        b.wall(*south, FOOT, 426.5, S, [deep(b, 24.35 - 19, 413.1, 1.75, 11.0, 0.95, **g)])
        b.wall(
            *east,
            FOOT,
            426.5,
            S,
            [deep(b, y - y0, 412.45, 1.75, h, 0.95, **g) for y, h in ((-0.9, 9.95), (2.0, 12.15), (4.95, 9.95))],
        )
        b.wall(*north, FOOT, 426.5, S, [deep(b, x1 - 24.35, 418.6, 1.75, 5.6, 0.95, **g)])
        for q, l in ((south, 8.0), (north, 8.0)):
            frieze(b, *q, 2.4 if q is north else 0.6, 2.4 + l if q is north else 0.6 + l, 426.45, 0.72, 0.95)
        frieze(b, *east, 1.4, 13.95, 426.45, 0.72, 0.95)
        for s, y in ((-1, y0), (1, y1)):  # the corner piers, spreading towards the foot
            inn = y - s * 1.45
            o = y + s * 0.14
            f = y + s * 1.15
            xi, xo, xf = 27.6, x1 + 0.12, x1 + 0.95
            b.hull([(x, yy, q) for x in (xi, xo) for yy in (inn, o) for q in (416.0, 426.45)], S)
            b.hull(
                [(x, yy, FOOT) for x in (xi, xf) for yy in (inn, f)]
                + [(x, yy, 416.05) for x in (xi, xo) for yy in (inn, o)],
                S,
            )


def chapel(b):
    """The low hall in the corner between the tower and the choir, open to the quay by a great traceried door."""
    x1, y1 = 26.0, 15.2
    ex, ey, z = 26.4, 16.25, 416.78
    with b.part('hall beside the tower'):
        b.face([(ex, 9.25, z), (ex, ey, z), (19.35, 9.25, 421.25)], R)
        b.face([(ex, ey, z), (19.25, ey, z), (19.25, 9.25, 421.25), (19.35, 9.25, 421.25)], R)
        b.face([(19.25, 15.2, z - 0.16), (19.25, 15.2, z + 0.67), (19.25, ey, z), (19.25, ey, z - 0.16)], S)
        eaves(b, [(ex, 9.25), (ex, ey), (19.25, ey)], [(x1, 9.25), (x1, y1), (19.25, y1)], z)
        a, c, d = (x1, 9.0), (x1, y1), (19.3, y1)
        u = 12.1 - 9.0
        b.wall(
            a,
            c,
            FOOT,
            416.7,
            S,
            [
                O(
                    u,
                    408.75,
                    2.9,
                    6.4,
                    'pointed',
                    0.45,
                    'dark',
                    foot=True,
                    lights=[
                        O(u, 408.75, 2.05, 3.9, 'segment', 0.5, 'dark', foot=True),
                        O(u, 412.85, 1.9, 1.95, 'pointed', 0.25, 'dark'),
                    ],
                    plate=0.3,
                )
                if b.lod == 0
                else O(u, 408.75, 2.2, 5.8, 'pointed', 0.45, 'dark')
            ],
        )
        b.wall(c, d, FOOT, 416.7, S, [deep(b, x1 - 22.4, 409.7, 2.75, 5.4, 1.9, depth=0.6)])
        tracery(b, c, d, x1 - 22.4, 410.0, 413.0, 1.7, 1.9, 4, 0.6)
        if b.lod == 0:
            P, _ = b.on_wall(a, c)
            for s in (-1, 1):
                b.beam(P(u + s * 0.33, 412.9, -0.32), P(u + s * 0.33, 413.8, -0.32), 0.1, 0.12, S)
                b.statue(*P(u + s * 1.75, 0, 0.12)[:2], 410.9, 1.35, S, 90)
                b._block(P, u + s * 1.75 - 0.2, u + s * 1.75 + 0.2, 408.9, 410.9, 0.3, S)
        if b.lod < 2:
            b.hull(
                [
                    (x, y, q)
                    for x, y, q in (
                        (26.12, 14.3, FOOT),
                        (26.12, 15.95, FOOT),
                        (25.0, 15.95, FOOT),
                        (25.0, 15.0, FOOT),
                        (26.12, 14.3, 413.6),
                        (26.12, 15.95, 412.6),
                        (25.0, 15.95, 412.6),
                        (25.0, 15.1, 414.6),
                        (25.9, 15.1, 414.9),
                        (26.05, 14.4, 414.6),
                    )
                ],
                S,
            )


# --- the tower

TX, TY = 15.62, 11.6
OGEE = [
    (3.55, 446.15),
    (3.5, 446.7),
    (3.2, 447.3),
    (2.7, 448.0),
    (2.1, 449.0),
    (1.5, 450.0),
    (1.0, 451.0),
    (0.6, 452.0),
    (0.3, 453.0),
    (0.0, 454.1),
]


def tower(b):
    with b.at(TX, TY), b.part('tower'):
        slit = lambda m, z, h=1.8, d=0.0: O(m + d, z, 0.42, h, 'rect', 0.4, 'dark')
        for z0, z1, h in ((FOOT, 428.1, 3.68), (428.1, 435.85, 3.6), (435.85, 446.15, 3.52)):
            q = rect(-h, -h, h, h)
            for i in range(4):  # 0 south, 1 east, 2 north, 3 west
                a, c = q[i], q[(i + 1) % 4]
                ops = []
                if z1 < 429:
                    ops = [
                        [],
                        [slit(h, 420.9, 1.5, 0.05), slit(h, 425.1, 1.7)],
                        [slit(h, 420.8, 1.6), slit(h, 414.7, 1.1), O(h - 0.2, 410.9, 0.55, 1.5, 'arch', 0.35)],
                        [],
                    ][i]
                elif z1 < 436:
                    ops = [slit(h, 430.9, 1.9)] if i in (1, 2) else []
                b.wall(
                    a,
                    c,
                    z0,
                    z1,
                    S,
                    ops if b.lod < 2 else [],
                ) if z1 < 440 else front(b, a, c, z0, h)
            if z1 < 440:
                b.sweep(q, [(-0.1, z1 - 0.28), (0.08, z1 - 0.28), (0.2, z1 - 0.08), (0.2, z1), (-0.12, z1 + 0.1)], S)
        b.sweep(
            rect(-3.68, -3.68, 3.68, 3.68),
            [(-0.05, 420.05), (0.06, 420.05), (0.16, 420.2), (0.16, 420.28), (-0.05, 420.4)],
            S,
        )


def front(b, a, c, z0, h):
    """One of the four fronts at the top: belfry window, gable, dial."""
    bell = (
        O(
            h,
            z0 + 1.55,
            3.0,
            5.85,
            'pointed',
            0.75,
            'dark',
            lights=[O(h, z0 + 1.95, 1.95, 4.75, 'pointed', 0.15, 'dark')],
            plate=0.6,
        )
        if b.lod == 0
        else O(h, z0 + 1.75, 2.2, 5.2, 'pointed', 0.4, 'dark')
    )
    top = OGEE if b.lod == 0 else [OGEE[i] for i in (0, 2, 4, 6, 9)] if b.lod == 1 else [OGEE[i] for i in (0, 3, 9)]
    b.wall(a, c, z0, 446.1, S, [bell])
    b.wall(
        a,
        c,
        446.1,
        446.15,
        S,
        [],
        [(h + min(u, h), z) for u, z in top] + [(h - min(u, h), z) for u, z in top[::-1][1:]],
    )
    tracery(b, a, c, h, z0 + 2.0, z0 + 4.6, 1.8, 1.95, 3, 0.6)
    P, l = b.on_wall(a, c)
    zc, r = 446.85, 2.9
    n = b.pick(36, 18, 8)
    ring = lambda q, d: [
        P(h + q * math.cos(math.tau * i / n), zc + q * math.sin(math.tau * i / n), d) for i in range(n)
    ]

    if b.lod == 2:
        b.face(ring(r, 0.1), 'black')
        return
    out, inn = ring(r, 0.1), ring(r * 0.68, 0.1)
    for i in range(n):
        j = (i + 1) % n
        b.face([inn[i], out[i], out[j], inn[j]], 'black')
    if b.lod:
        if b.lod == 1:
            b.face([P(h + x, zc + y, 0.13) for x, y in ((-0.1, -0.5), (0.1, -0.5), (0.08, 2.3), (-0.08, 2.3))], 'gold')
        return
    for q, w in ((r, 0.16), (r * 0.68, 0.1)):  # gilded rims
        A = [ring(q - w / 2, 0.0), ring(q - w / 2, 0.16), ring(q + w / 2, 0.16), ring(q + w / 2, 0.0)]
        b.rings(A[::-1], 'gold')
    for i in range(12):  # the hours
        t = math.tau * i / 12
        d = np.array([math.sin(t), math.cos(t)])
        s = np.array([d[1], -d[0]])
        w = 0.11 if i % 3 else 0.17
        q = [d * r * 0.73 - s * w, d * r * 0.73 + s * w, d * r * 0.93 + s * w, d * r * 0.93 - s * w]
        b.face([P(h + x, zc + y, 0.13) for x, y in q[::-1]][::-1], 'gold')
    for t, l_, w in ((math.tau * (10 + 9 / 60) / 12, 0.62, 0.15), (math.tau * 9 / 60, 0.88, 0.1)):
        v = np.array([math.sin(t), math.cos(t)]) * r
        b.beam(
            P(h - v[0] * 0.2, zc - v[1] * 0.2, 0.22),
            P(h + v[0] * l_, zc + v[1] * l_, 0.22),
            w,
            0.06,
            'gold',
            up=(0, 0, 1) if abs(v[0]) > 0.2 else (1, 0, 0),
        )
    for s in (-1, 1):  # the coping of the gable
        for (u, z), (v, w) in zip(OGEE, OGEE[1:]):
            b.hull(
                [
                    P(h + s * x, y, d)
                    for x, y in ((u, z), (v, w), (u + 0.13, z + 0.06), (v + 0.13, w + 0.08))
                    for d in (-0.1, 0.12)
                ],
                S,
            )


def spire(b):
    """The copper roof: from the four gables and the four corners into one eight-sided spire."""
    low = [
        (446.15, 3.6, 3.6),
        (446.7, 3.5, 3.52),
        (447.3, 3.2, 3.33),
        (448, 2.7, 3.03),
        (449, 2.1, 2.6),
        (450, 1.5, 2.31),
        (451, 1.0, 2.12),
        (452, 0.6, 1.99),
        (453, 0.3, 1.91),
        (454.1, 0.0, 1.84),
    ]
    up = [
        (454.75, 2.56, 1.78),
        (456, 2.36, 1.68),
        (460, 2.02, 1.44),
        (465, 1.56, 1.1),
        (470, 1.12, 0.79),
        (475, 0.68, 0.48),
        (479, 0.36, 0.25),
        (483.3, 0.11, 0.08),
    ]
    if b.lod:
        low = [low[i] for i in ((0, 2, 4, 6, 9) if b.lod == 1 else (0, 3, 9))]
        up = [up[i] for i in ((0, 1, 3, 5, 7) if b.lod == 1 else (0, 7))]
    turn = lambda x, y, k: [(x, y), (-y, x), (-x, -y), (y, -x)][k]
    hh, dz = (3.62, 0.1) if b.lod == 0 else (3.5, 0.0)
    R12 = [
        [(*turn(*p, k), z + dz) for k in range(4) for p in ((hh, u), (min(c, hh), min(c, hh)), (u, hh))]
        for z, u, c in low
    ] + [[(*turn(*p, k), z) for k in range(4) for p in ((s, 0), (d, d), (0, s))] for z, s, d in up]
    with b.at(TX, TY), b.part('spire'):
        v, f, m = [], [], 12
        ids = {}

        def at(p):
            return ids.setdefault(tuple(np.round(p, 4) + 0.0), len(ids))

        for r, q in zip(R12, R12[1:]):
            for j in range(m):
                if j % 3 == 2 and r is not R12[-1]:
                    # between two quadrants lies the front of a gable: nothing to cover until the ridge
                    if (
                        abs(r[j][0] - r[(j + 1) % m][0]) + abs(r[j][1] - r[(j + 1) % m][1]) < 1e-6
                        and q[j] == q[(j + 1) % m]
                    ):
                        continue
                    if r[0][2] < 454:
                        continue
                a, c, d, g = r[j], r[(j + 1) % m], q[(j + 1) % m], q[j]
                for t in ((a, c, d), (a, d, g)):
                    if len({tuple(np.round(p, 4)) for p in t}) == 3:
                        f.append(tuple(at(p) for p in t))
        b.add([k for k, _ in sorted(ids.items(), key=lambda i: i[1])], f, CU)
        top = R12[-1]
        b.lathe(
            0,
            0,
            [
                (0.1, 483.2),
                (0.1, 483.6),
                (0.3, 483.85),
                (0.3, 484.05),
                (0.1, 484.3),
                (0.42, 484.6),
                (0.5, 484.95),
                (0.36, 485.3),
                (0.06, 485.5),
                (0.05, 488.0),
                (0, 488.05),
            ],
            'gold',
            b.pick(14, 6, 4),
        )
        if b.lod == 0:
            b.beam((-1.15, 0.1, 487.75), (0.45, -0.05, 487.75), 0.05, 0.38, 'gold')
        for k in range(4):
            x, y = turn(3.45, 0, k)
            b.lod == 2 or b.lathe(
                x,
                y,
                [(0.09, 453.8), (0.07, 455.4), (0.2, 455.55), (0.07, 455.7), (0.28, 455.95), (0, 456.25)],
                'gold',
                b.pick(10, 5),
                60,
            )
            if b.lod == 0:  # the copper dolphins at the corners
                p = lambda r, z, w: [
                    (*turn((r - w) / math.sqrt(2), (r + w) / math.sqrt(2), k), z),
                    (*turn((r + w) / math.sqrt(2), (r - w) / math.sqrt(2), k), z),
                ]
                b.hull(
                    [
                        q
                        for r, z, w in (
                            (4.6, 446.1, 0.2),
                            (4.6, 446.5, 0.2),
                            (5.7, 445.75, 0.28),
                            (5.75, 446.35, 0.28),
                            (6.05, 445.8, 0.12),
                            (6.05, 446.1, 0.12),
                        )
                        for q in p(r, z, w)
                    ],
                    'bronze',
                )
                b.hull(
                    [
                        q
                        for r, z, w in ((4.9, 446.3, 0.12), (5.25, 446.3, 0.12), (4.85, 447.0, 0.1), (5.1, 447.0, 0.1))
                        for q in p(r, z, w)
                    ],
                    'bronze',
                )
                b.hull(
                    [
                        q
                        for r, z, w in (
                            (4.85, 446.95, 0.08),
                            (5.1, 446.95, 0.08),
                            (5.0, 447.35, 0.28),
                            (5.35, 447.45, 0.28),
                        )
                        for q in p(r, z, w)
                    ],
                    'bronze',
                )
            else:
                b.lod == 2 or b.hull(
                    [
                        (*turn(x, y, k), z)
                        for x, y, z in (
                            (3.3, 3.3, 446),
                            (3.3, 3.3, 446.5),
                            (4.2, 3.9, 445.8),
                            (3.9, 4.2, 445.8),
                            (4.2, 3.9, 446.4),
                            (3.9, 4.2, 446.4),
                        )
                    ],
                    'bronze',
                )
