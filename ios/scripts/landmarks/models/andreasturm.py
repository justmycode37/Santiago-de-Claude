"""Andreasturm, Zürich-Oerlikon (Gigon/Guyer, 2016–2018): offices on 22 storeys, a pentagon whose upper half overhangs at two corners.

Measured: swissSURFACE3D 2024 (every parapet band to 5 cm, both outlines, roof), swissBUILDINGS3D 3.0, SWISSIMAGE 2025. The windows were read off photos
straightened onto the walls (views/andreasturm.json has their addresses, authors and licences). The ground floor, which no laser saw, follows the plans the
architects show (https://www.gigon-guyer.ch/en/project/andreasturm-en/): set back towards the square, and 10 m under the northern end of the base.
Frame: north up. Heights: square 435, track side 440, foot of the band over the ground floor 438.85, edge of the base 444.35, overhang 477.6, top 515.25."""
import math
from shapely.geometry import Polygon
from kit.build import offset, rect

BAND, POST, GLASS = 'bronze', 'bronze', 'glass'
TONE = 16                      # the bands are copper and gold inlays in glass: lighter than old bronze

W, S, E, N, X = (-25.71, -19.73), (-15.02, -29.02), (16.72, -17.95), (18.55, 10.06), (0.23, 17.24)      # west, south, east … corners of the head
W1, E1 = (-23.36, -17.28), (14.2, -18.83)                                                             # its two corners drawn in under the overhang
PE, PN, PX = (25.85, -17.55), (19.52, 24.95), (10.6, 28.5)                                              # the base: east, north-east, north
HEAD, BODY, BASE = [W, S, E, N, X], [W1, S, E1, N, X], [W1, S, PE, PN, PX, X]
GROUND = [W1, S, (3.17, -20.8), (17.1, -17.1), PE, (21.3, 12.9), (1.75, 18.75), X]
FLOOR, SOFFIT, TOP = 3.443, 477.55, 515.25
IGNORE = [(offset(BODY, -0.6), 440.8, 513, 'mirror images in the panes of the platform and the roofs round the tower: 61 % lie within 0.4 m of a real point when they are turned back over the wall')]
IN = 0.26                      # how far the panes lie behind the bands' lips


def build(b):
    head = [SOFFIT] + [SOFFIT + FLOOR * i for i in range(1, 10)]
    body = [446.75 + FLOOR * i for i in range(9)]
    volume(b, 'head', HEAD, SOFFIT, TOP, [(z, z + 1.08) for z in head] + [(512.35, TOP)], (1, 1, -1, 1, 1))
    volume(b, 'body', BODY, 443.9, SOFFIT + 0.05, [(z, z + 1.08) for z in body], (-1, 1, -1, 1, 1))
    volume(b, 'base', BASE, 438.85, 444.35, [(438.85, 440.0), (442.85, 444.35)], (-1, 1, 1, 1, 1, 1))
    overhangs(b); ground(b); roof(b); terrace(b); sign(b)


def volume(b, name, ring, z0, z1, bands, start):
    """Panes in a plane behind bands with a lip at their foot; behind the panes the posts of the inner front, one or two to a window."""
    pane, posts = offset(ring, -IN if b.lod < 2 else -0.05), offset(ring, -IN + 0.06); n = len(ring)
    with b.part(name):
        for (z, t) in bands:
            if b.lod == 0: b.rings([[(x, y, h) for x, y in offset(ring, o)] for o, h in ((-IN - 0.05, z), (0, z), (0, z + 0.09), (-0.07, z + 0.09), (-0.07, t), (-IN - 0.05, t))], BAND, tone=TONE)
            elif b.lod == 1: b.rings([[(x, y, h) for x, y in offset(ring, o)] for o, h in ((-IN - 0.05, z), (-0.03, z), (-0.03, t), (-IN - 0.05, t))], BAND, tone=TONE)
            else: b.rings([[(x, y, h) for x, y in offset(ring, -0.03)] for h in (z, t)], BAND, tone=TONE)
        gaps = [(t, z) for (_, t), (z, _) in zip(bands, bands[1:])]
        if bands[0][0] > z0 + 0.3: gaps.insert(0, (z0, bands[0][0]))
        if bands[-1][1] < z1 - 0.3: gaps.append((bands[-1][1], z1))
        posts_far = gaps if len(gaps) == 1 else [(sum(gaps[0]) / 2, sum(gaps[-1]) / 2)]  # (ends in the middle of a window, where the light is right)
        for i in range(n):
            a, c = pane[i], pane[(i + 1) % n]; P, l = b.on_wall(a, c); m = 2.815; k = max(1, round(l / m)); m = l / k if abs(l / k - m) < 0.12 else m
            us = [0.0] + [q for q in ((m * j if start[i] > 0 else l - m * j) for j in range(1, k + 1)) if 0.7 < q < l - 0.7] + [l]; us.sort()
            if b.lod == 0:
                for z, t in gaps:
                    for u, v in zip(us, us[1:]): b.face([P(u, z - 0.03), P(v, z - 0.03), P(v, t + 0.03), P(u, t + 0.03)], GLASS, tone=b.random.choice((-10, -5, 0, 0, 4, 9)))
            else: b.face([P(0, z0), P(l, z0), P(l, z1 - 0.05), P(0, z1 - 0.05)], GLASS)
            if b.lod == 2: continue
            Q, lq = b.on_wall(posts[i], posts[(i + 1) % n]); o = (P(0, 0)[0] - Q(0, 0)[0]) * (c[0] - a[0]) / l + (P(0, 0)[1] - Q(0, 0)[1]) * (c[1] - a[1]) / l
            for j, (u, v) in enumerate(zip(us, us[1:])):  # (the posts of two walls meet at the corner)
                w = v - u; strips = [(0, o + 0.2)] if j == 0 else [(o + u - 0.2, o + u + 0.2)]
                if w > 2: strips += [(o + u + w / 2 - 0.13, o + u + w / 2 + 0.13)] + ([(o + u + w * 0.25 + 0.02, o + u + w * 0.25 + 0.12)] if b.lod == 0 else [])
                if j == len(us) - 2: strips.append((o + v - 0.2, lq))
                for s, q in strips:  # (storey by storey; a long one would take its shade from its hidden ends)
                    for z, t in gaps if b.lod == 0 else posts_far: b.face([Q(s, z - 0.03), Q(q, z - 0.03), Q(q, t + 0.03), Q(s, t + 0.03)], POST, tone=TONE - 26)
                for s, turn in ([(o + 0.2, 1)] if j == 0 else []) + ([(o + v - 0.2, -1)] if j == len(us) - 2 else []): q = [Q(s, z0 + 0.02), Q(s, z0 + 0.02, -0.07), Q(s, z1 - 0.06, -0.07), Q(s, z1 - 0.06)]; b.face(q[::turn], POST, tone=TONE - 26)
                if b.lod == 0 and j:
                    for z, t in bands: b.face([P(u - 0.02, z + 0.12, IN - 0.02), P(u + 0.02, z + 0.12, IN - 0.02), P(u + 0.02, t - 0.03, IN - 0.02), P(u - 0.02, t - 0.03, IN - 0.02)], BAND, tone=-24)


def overhangs(b):
    with b.part('overhangs'):
        b.flat(Polygon(offset(HEAD, -0.03)), SOFFIT + 0.01, 'copper-brown', up=False)
        b.flat(Polygon(offset(BASE, -0.03)), 438.86, 'copper-brown', up=False)


def ground(b):
    """The ground floor: panes between upright bronze blades from the paving to the base."""
    ring = offset(GROUND, -0.35); n = len(ring)
    with b.part('ground floor'):
        for i in range(n):
            a, c = ring[i], ring[(i + 1) % n]; P, l = b.on_wall(a, c); closed = i in (4, 5)  # (the lower street: deliveries, mostly closed)
            foot = 431.0 if i in (3, 4, 5, 6) else 433.5
            sill = 435.05 if closed else foot; b.face([P(0, sill), P(l, sill), P(l, 438.9), P(0, 438.9)], GLASS, tone=-6)
            if closed: b.face([P(0, foot), P(l, foot), P(l, sill), P(0, sill)], BAND)
            if closed:
                b.band([a, c], 434.6, 435.05, 0.12, BAND, closed=False, tone=TONE)
                if b.lod == 0:
                    P2, _ = b.on_wall(a, c)
                    for u in (l * 0.2, l * 0.5, l * 0.8): b.face([P2(u - 1.6, 432.2, 0.05), P2(u + 1.6, 432.2, 0.05), P2(u + 1.6, 434.4, 0.05), P2(u - 1.6, 434.4, 0.05)], 'dark')
            if b.lod == 2: continue
            k = max(1, round(l / b.pick(1.41, 2.82)))
            for j in range(k + 1): b._fin(P, min(max(l * j / k, 0.1), l - 0.1), 0.2, foot, 438.88, 0.3, POST, TONE - 26)


def roof(b):
    """Parapet, gravel, the plant room as high as the parapet, and the coolers and pipes beside it."""
    inner = offset(HEAD, (-1.15, -1.15, -0.95, -1.15, -1.2)); lip = offset(HEAD, -0.12 if b.lod < 2 else -0.03); top = TOP + (0.05 if b.lod < 2 else 0)
    with b.part('roof'):
        b.flat(Polygon(lip).difference(Polygon(inner)), top, 'aluminium')
        if b.lod < 2: b.rings([[(x, y, z) for x, y in lip] for z in (TOP - 0.02, TOP + 0.05)], 'aluminium')
        for i in range(5): a, c = inner[i], inner[(i + 1) % 5]; b.face([(*c, 513.5), (*a, 513.5), (*a, top), (*c, top)], 'aluminium')
        b.flat(inner, 513.6, 'gravel')
        room = [(-0.9, 3.15), (-6.5, -5.2), (-4.9, -6.4), (-6.1, -9.6), (-5.0, -11.0), (-0.6, -16.5), (3.2, -15.2), (9.3, -5.7)]
        b.prism(room, 513.5, 515.22, 'aluminium', top='zinc')
        if b.lod == 2: return
        for x, y, l in ((2.9, 2.5, 7.5), (8.2, 0.0, 8.4), (-17.9, -18.4, 7.6), (-13.0, -22.1, 8.2)):  # coolers with their fans
            with b.at(x, y, 0, turn=-34):
                b.box(-0.8, 0, 514.0, 0.8, l, 515.25, 'aluminium', bottom=True)
                if b.lod == 0:
                    for j in range(6): b.lathe(0, 0.75 + (l - 1.5) / 5 * j, [(0.44, 515.2), (0.44, 515.31), (0, 515.31)], 'dark', 8, 30)
                for u in (0.6, l - 0.6): b.box(-0.7, u - 0.1, 513.5, 0.7, u + 0.1, 514.05, 'steel')
        for x, y, z, w, d, t in ((4.9, 13.0, 515.3, 5.0, 1.0, -21), (7.2, 12.4, 515.85, 2.4, 0.5, -21), (10.8, -4.6, 514.85, 3.0, 4.4, -34), (8.9, -2.6, 514.75, 1.8, 1.6, -34), (9.2, -8.2, 514.75, 1.2, 2.4, -34), (11.0, -10.3, 514.8, 1.3, 1.5, -34),
                                 (-7.8, -8.8, 514.8, 1.5, 1.4, -34), (-12.0, -15.0, 514.75, 0.9, 6.6, -34), (-13.6, -18.8, 514.7, 0.9, 3.4, -34), (-13.6, -12.2, 515.2, 1.9, 0.6, 10), (10.4, -4.4, 515.65, 0.5, 5.8, -20)):
            with b.at(x, y, 0, turn=t): b.box(-w / 2, -d / 2, 513.5, w / 2, d / 2, z, 'zinc')
        path = [(2.6, 2.6), (12.0, -3.0), (12.4, -7.2), (6.6, -15.6), (-2.0, -18.5), (-8.8, -13.6), (-12.6, -11.4)]
        for p, q in zip(path, path[1:]): b.beam((*p, 514.0), (*q, 514.0), 0.85, 0.4, 'zinc')
        for x, y in path[1:-1]: b.box(x - 0.3, y - 0.3, 513.5, x + 0.3, y + 0.3, 514.22, 'steel')
        b.box(-4.9, -7.2, 515.1, -3.4, -4.6, 515.9, 'aluminium')
        for x, y, z, r in ((-5.4, -3.3, 518.79, 0.07), (-2.7, 0.7, 517.4, 0.1), (-5.3, -7.5, 516.7, 0.08)): b.lathe(x, y, [(r, 513.5), (r * 0.7, z)], 'steel', 6)
        b.beam((-2.9, 0.5, 516.9), (-2.4, 0.9, 516.9), 0.5, 0.9, 'white-metal'); b.beam((-6.0, -8.0, 516.6), (-4.9, -7.2, 516.6), 0.1, 0.1, 'steel')


def terrace(b):
    """The planted roof of the base with its skylights, round the foot of the tower."""
    inner = offset(BASE, -0.55); lip = offset(BASE, -0.12 if b.lod < 2 else -0.03); top = 444.4 if b.lod < 2 else 444.35
    with b.part('terrace'):
        b.flat(Polygon(lip).difference(Polygon(inner)), top, 'aluminium')
        if b.lod < 2: b.rings([[(x, y, z) for x, y in lip] for z in (444.33, 444.4)], 'aluminium')
        n = len(inner)
        for i in range(1, 5): a, c = inner[i], inner[(i + 1) % n]; b.face([(*c, 443.95), (*a, 443.95), (*a, top), (*c, top)], 'aluminium')
        b.flat(Polygon(inner), 444.02, 'green-roof')
        if b.lod == 2: return
        for x, y, w, d in ((14.6, 24.4, 6.8, 2.2), (6.1, 18.4, 3.2, 3.2), (11.3, 16.2, 2.8, 2.8), (16.6, 14.1, 2.8, 2.8)):
            with b.at(x, y, 0, turn=-21.4): b.box(-w / 2, -d / 2, 443.9, w / 2, d / 2, 444.95, 'aluminium', top='glass-roof')


LETTERS = {'A': [(0, 0, .5, 1), (.5, 1, 1, 0), (.2, .33, .8, .33)], 'N': [(0, 0, 0, 1), (0, 1, 1, 0), (1, 0, 1, 1)], 'D': [(0, 0, 0, 1), (0, 1, .7, .95), (.7, .95, 1, .5), (1, .5, .7, .05), (.7, .05, 0, 0)],
           'R': [(0, 0, 0, 1), (0, 1, .85, .95), (.85, .95, .85, .55), (.85, .55, 0, .48), (.4, .48, 1, 0)], 'E': [(0, 0, 0, 1), (0, 1, .9, 1), (0, .5, .75, .5), (0, 0, .9, 0)],
           'S': [(.95, .85, .5, 1), (.5, 1, .08, .75), (.08, .75, .92, .3), (.92, .3, .5, 0), (.5, 0, .05, .15)], 'T': [(0, 1, 1, 1), (.5, 0, .5, 1)], 'U': [(0, 1, 0, .2), (0, .2, .5, 0), (.5, 0, 1, .2), (1, .2, 1, 1)],
           'M': [(0, 0, 0, 1), (0, 1, .5, .3), (.5, .3, 1, 1), (1, 1, 1, 0)]}


def sign(b):
    """The name on the edge of the base towards the square."""
    if b.lod: return
    P, _ = b.on_wall(S, PE)
    with b.part('sign'):
        for i, ch in enumerate('ANDREASTURM'):
            u, w = 18.75 + 1.0 * i, 0.68 * (1.2 if ch == 'M' else 1)
            for x0, y0, x1, y1 in LETTERS[ch]:
                p, q = P(u + x0 * w, 443.12 + y0 * 0.95, 0.12), P(u + x1 * w, 443.12 + y1 * 0.95, 0.12); b.beam(p, q, 0.16, 0.2, BAND, up=(0.27, -0.96, 0))
