"""Bahnhof Bern: the glass building on the Bahnhofplatz (rebuilt by Atelier 5, 2003), the low hall and the row of 1970 along the Bollwerk, the canopy.

Measured: swissSURFACE3D 2023 (roofs, soffit, terrace, floors in the court, sheds of its glass roof), swissBUILDINGS3D 3.0, SWISSIMAGE. The front to the
square was read off a photo that looks straight at it (35 pixels a metre): joints every 1.83 m, floors, clock, sign, terrace, entrance.
Own frame: the middle of the glass building, y towards the north; the square lies south of it, the Bollwerk east.
Heights: square 540.9, slab over the ground floor 545.25, underside of the glass box 549.1, its floors 550.2 / 553.8 / 557.5 / 561.05, glass edge 562.7.
The low houses of the row: dark glass in a fine grid, from a photo over the northern one (Upside to the city, Commons). Not known: the windows of the
tower (no open photo from near); its floors are those the scan shows (3.3 m)."""
import math
from kit.build import Opening as O, rect, offset

IGNORE = [(-30.5, -46, 29, -40.7, 'umbrellas on the square'), (-22.5, 22.8, 22.5, 27, 'fans of the cooling plant: the model has them as plain boxes')]
X, YS, YN = 29.6, -37.6, 37.8                       # the glass skin
BOT, TOP = 549.1, 562.7
FLOORS = (550.2, 553.8, 557.5, 561.05)


def build(b):
    skin(b); lower(b); roof(b); court(b); signs(b); hall(b); row(b); canopy(b)


def rounded(x0, y0, x1, y1, r, n):
    out = []
    for cx, cy, a in ((x1 - r, y0 + r, -90), (x1 - r, y1 - r, 0), (x0 + r, y1 - r, 90), (x0 + r, y0 + r, 180)): out += [(cx + r * math.cos(math.radians(a + 90 * i / n)), cy + r * math.sin(math.radians(a + 90 * i / n))) for i in range(n + 1)]
    return out


SIDES = (((-X + 0.9, YS), (X - 0.9, YS), 32), ((X, YS + 0.9), (X, YN - 0.9), 40), ((X - 0.9, YN), (-X + 0.9, YN), 32), ((-X, YN - 0.9), (-X, YS + 0.9), 40))


def skin(b):
    """The box of glass that hangs over the square, its panes on thin brackets; behind them the blinds, some up, some down."""
    p = rounded(-X, YS, X, YN, 0.9, b.pick(4, 1, 1))
    with b.part('glass'):
        b.prism(p, BOT, FLOORS[0], 'aluminium', top=False); b.prism(offset(p, -0.03), FLOORS[0], FLOORS[3], 'glass', top=False); b.prism(offset(p, -0.12), FLOORS[3], 561.75, 'white-metal', top=False)
        b.flat(p, BOT, 'concrete', up=False, tone=-14)
        if b.lod == 2: b.prism(p, 561.75, TOP, 'glass-roof', top=False); b.flat(p, TOP - 0.5, 'green-roof'); return
        # the panes go on over the edge of the roof
        i = offset(p, -0.12); b.prism(p, 561.7, TOP, 'glass-roof', top=False); b.rings([[(x, y, TOP - 0.02) for x, y in i], [(x, y, 561.2) for x, y in offset(p, -1.0)]], 'glass-roof')
        b.rings([[(x, y, TOP) for x, y in p], [(x, y, TOP) for x, y in i]], 'steel'); b.rings([[(x, y, TOP) for x, y in i], [(x, y, TOP - 0.03) for x, y in i]], 'steel')
        for z in FLOORS[1:3] if b.lod else (): b.band(p, z - 0.12, z + 0.12, 0.05, 'steel')
        for z in FLOORS if b.lod == 0 else (): b.sweep(p, [(-0.05, z - 0.09), (0.1, z - 0.05), (0.1, z + 0.05), (-0.05, z + 0.09)], 'steel')
        for a, c, n in SIDES:
            P, l = b.on_wall(a, c); s = l / n
            if b.lod: continue
            for j in range(n + 1): b.add([P(s * j - 0.05, BOT, 0), P(s * j, BOT, 0.07), P(s * j + 0.05, BOT, 0), P(s * j - 0.05, TOP, 0), P(s * j, TOP, 0.07), P(s * j + 0.05, TOP, 0)], [(0, 1, 4), (0, 4, 3), (1, 2, 5), (1, 5, 4)], 'steel')
            for k in range(3):  # runs of panes with the blinds down, lighter, and up, darker
                j = 0
                while j < n:
                    m = min(n - j, b.random.choice((2, 3, 4, 6, 8))); t = b.random.choice((-12, 6, 10, 14, 16, 20)); q = [(s * j + 0.05, FLOORS[k] + 0.09), (s * (j + m) - 0.05, FLOORS[k] + 0.09), (s * (j + m) - 0.05, FLOORS[k + 1] - 0.09), (s * j + 0.05, FLOORS[k + 1] - 0.09)]
                    b.face([P(u, z, 0.0) for u, z in q], 'glass', tone=t); j += m


def shop(b, a, c, z0, z1, bay=2.3, mat='black', kick=0.25, head=0.55, tone=None, skip=()):
    """Shop windows between dark posts."""
    l = math.dist(a, c); n = max(1, round(l / bay)); s = l / n
    b.wall(a, c, z0, z1, mat, [O(s * (i + 0.5), z0 + kick, s - 0.22, z1 - z0 - kick - head, depth=0.12, tone=b.random.choice((-6, 0, 8, 16)) if tone is None else tone) for i in range(n) if i not in skip])


WE, WW, WS = 26.6, -26.9, -35.9          # the shops, set back under the box
E0, E1 = -6.8, 7.4                       # the open entrance between them


def lower(b):
    with b.part('shops'):
        in_ = [(WW, WS), (E0, WS), (E0, -20.0), (E1, -20.0), (E1, WS), (WE, WS), (WE, 33.7), (WE, YN - 1.3), (WW, YN - 1.3)]
        if b.lod == 2:
            for a, c in zip(in_, in_[1:] + in_[:1]): b.face([(*a, 538), (*c, 538), (*c, BOT), (*a, BOT)], 'black', tone=24)
            b.box(E1 - 0.2, -40.5, 544.5, 28.2, WS, 545.3, 'concrete', bottom=True); b.box(WE - 0.2, -27, 544.5, 30.5, 19, 545.25, 'concrete', bottom=True); return
        side = ((in_[0], in_[1]), (in_[1], in_[2]), (in_[3], in_[4]), (in_[4], in_[5]), (in_[5], in_[7]), (in_[7], in_[8]), (in_[8], in_[0]))
        for i, (a, c) in enumerate(side): shop(b, a, c, 540.75 if i < 4 else 539.6, 544.6, 2.3 if i < 4 else 3.4, skip=() if i < 4 else (3, 7, 8, 12, 16) if i == 4 else (1, 3, 5, 8, 12, 14)); shop(b, a, c, 545.2, BOT + 0.05, 2.3 if i < 4 else 3.4, kick=0.06, head=0.6, skip=() if i < 4 else (2, 5, 9, 10, 15))
        b.prism(in_, 538, 540.76, 'black', top=False); b.prism(offset(in_, 0.02), 544.5, 545.3, 'black', top=False)
        # the way in: dark at the back, a gallery half way up, two columns
        b.wall((E0, -20.02), (E1, -20.02), 540.5, BOT + 0.05, 'dark', [O(2.6, 540.9, 3.6, 3.0, depth=0.3, glass='glass', tone=20), O(11.6, 540.9, 3.6, 3.0, depth=0.3, glass='glass', tone=20)]); b.box(E0, -33.4, 544.55, E1, -20, 545.25, 'concrete', bottom=True); b.flat(rect(E0, -20, E1, -34.6), 540.95, 'paving')
        for y in (-36.6, -27.5): b.box(-0.15, y - 0.35, 540, 0.45, y + 0.35, BOT, 'granite', top=False)
        b.rail([(E0, -33.3), (E1, -33.3)], 545.25, 1.05); b.lod or b.box(E0 + 0.1, -33.36, 545.3, E1 - 0.1, -33.32, 546.15, 'glass-roof', bottom=True)
    with b.part('terrace'):
        S = 'concrete'
        b.box(WW - 0.4, -37.1, 544.55, E0 + 0.45, WS + 0.1, 545.25, S, bottom=True)                       # over the shops on the left
        b.prism([(E1 - 0.5, WS + 0.1), (E1 - 0.5, -40.5), (28.3, -40.5), (28.3, WS + 0.1)], 544.75, 545.3, S, bottom=True)   # the terrace of the restaurant
        b.box(WE - 0.1, -26.6, 544.55, 30.5, 19.0, 545.25, S, bottom=True)                                 # along the Bollwerk
        b.prism([(E1 - 0.4, -36.3), (E1 - 0.4, -40.42), (28.2, -40.42), (28.2, -36.3), (28.12, -36.3), (28.12, -40.34), (E1 - 0.32, -40.34), (E1 - 0.32, -36.3)], 545.28, 546.35, 'glass-roof')
        for i in range(12) if b.lod == 0 else (): x = E1 - 0.36 + i * 1.88; b.box(x - 0.04, -40.5, 545.2, x + 0.04, -40.42, 546.38, 'steel')
        for i in range(3):                                                                                 # its awnings
            x0 = E1 - 0.2 + i * 7.0; b.hull([(x, y, z) for x in (x0, x0 + 6.85) for y, z in ((-37.0, 548.85), (-37.0, 548.75), (-40.0, 547.5), (-40.0, 547.38))], 'white-metal')


R0 = (-21.65, -29.75, 21.75, 22.65)      # the raised ring round the court
C0 = (-15.95, -24.05, 15.95, 16.8)       # the court


def roof(b):
    from shapely.geometry import box
    G = 'green-roof'
    with b.part('roof'):
        if b.lod < 2: b.flat(box(-X + 0.95, YS + 0.95, X - 0.95, 29.35).difference(box(*[q + (0.3 if i < 2 else -0.3) for i, q in enumerate(R0)])), 561.3, G); b.wall((X - 1, 29.35), (-X + 1, 29.35), 561.3, 561.95, 'aluminium')
        ring = box(*R0).difference(box(*C0)); b.prism(ring, 561.0, 564.35, 'aluminium', top=False); b.flat(ring, 564.3, G)
        if b.lod == 0:
            for q, d in ((R0, 1), (C0, -1)): r = rect(*q); b.band(r if d > 0 else r, 564.1, 564.5, 0.12 if d > 0 else 0.02, 'aluminium') if d > 0 else b.prism(box(*[v - (0.02 if i < 2 else -0.02) for i, v in enumerate(q)]).buffer(0.25, join_style=2).difference(box(*[v + (0.05 if i < 2 else -0.05) for i, v in enumerate(q)])), 564.25, 564.5, 'aluminium')
        # the glass over the northern hall
        z = lambda y: 562.02 + (y - 29.3) * 0.0835
        b.face([(-X + 0.35, 29.3, z(29.3)), (X - 0.35, 29.3, z(29.3)), (X - 0.35, YN - 0.1, z(YN - 0.1)), (-X + 0.35, YN - 0.1, z(YN - 0.1))], 'glass-roof', tone=-12)
        if b.lod: b.lod == 2 or b.face([(X - 1, 29.35, 561.2), (X - 0.35, 29.3, 561.2), (X - 0.35, 29.3, z(29.3)), (X - 1, 29.35, z(29.3))][::-1], 'aluminium')
        for i in range(29) if b.lod == 0 else (): x = -X + 0.6 + i * (2 * X - 1.2) / 28; b.seam([(x, 29.3, z(29.3)), (x, YN - 0.1, z(YN - 0.1))], 0.16, 0.09, 'white-metal', lambda p: (0, 0, 1))
        for y in (33.6,) if b.lod == 0 else (): b.seam([(-X + 0.4, y, z(y)), (X - 0.4, y, z(y))], 0.16, 0.07, 'white-metal', lambda p: (0, 0, 1))
        # plant
        if b.lod == 2: b.box(-21, 23.5, 561.3, 23, 26.3, 564.0, 'aluminium'); return
        for x0, x1 in ((-21.0, -11.2), (-10.6, -0.4), (1.6, 11.6), (12.6, 23.0)):
            b.box(x0, 23.6, 561.2, x1, 26.2, 563.9, 'aluminium', tone=-10); n = 6
            for i in range(n) if b.lod == 0 else (): u = x0 + (x1 - x0) * (i + 0.5) / n; b.lathe(u, 24.9, [(0.66, 563.85), (0.66, 564.05), (0.5, 564.05), (0.0, 563.98)], 'steel', 8, 30)
        for q in ((22.1, 5.1, 25.7, 14.8, 564.55), (22.1, 14.8, 25.2, 22.0, 563.68), (-26.1, -21.0, -22.2, -10.9, 564.55), (-25.6, -28.8, -21.8, -21.0, 563.7), (-24.4, 3.2, -22.0, 11.4, 563.0), (12.0, 19.2, 14.8, 22.3, 566.0), (-21.4, -7.0, -19.3, -3.5, 566.0), (22.5, -9.0, 23.6, 0.8, 562.6)): b.box(q[0], q[1], 561.2, q[2], q[3], q[4], 'aluminium')


def court(b):
    """The court: three glazed storeys round it, and the sheds of glass over the great hall."""
    x0, y0, x1, y1 = C0
    with b.part('court'):
        for a, c in (((x1, y0), (x0, y0)), ((x0, y0), (x0, y1)), ((x0, y1), (x1, y1)), ((x1, y1), (x1, y0))):  # (their outside is the court)
            if b.lod == 2: b.face([(*a, 550.5), (*c, 550.5), (*c, 561.1), (*a, 561.1)], 'glass', tone=10); continue
            b.curtain(a, c, 550.4, 561.05, 3, 1.83 if b.lod == 0 else 4, 'glass', 'aluminium', 0.55, 0.06, fin_w=0.08)
        z0, z1, n = 550.75, 551.35, b.pick(20, 20, 1); ys = [-22.6 + 36.6 * i / 20 for i in range(21)]
        b.face([(x0, y0, 551.4), (x1, y0, 551.4), (x1, ys[0], z0), (x0, ys[0], z0)], 'glass-roof'); b.face([(x0, 14.0, 550.9), (x1, 14.0, 550.9), (x1, y1, 550.9), (x0, y1, 550.9)], 'aluminium')
        if b.lod == 2: b.face([(x0, ys[0], z0), (x1, ys[0], z0), (x1, 14.0, 551), (x0, 14.0, 551)], 'glass-roof', tone=-12); return
        for i in range(20):
            a, c = ys[i], ys[i + 1]; b.face([(x0, a, z0), (x1, a, z0), (x1, a + 0.25, z1), (x0, a + 0.25, z1)], 'glass-roof', tone=-30); b.face([(x0, a + 0.25, z1), (x1, a + 0.25, z1), (x1, c, z0), (x0, c, z0)], 'glass-roof', tone=-6)
            b.lod or b.box(x0, a + 0.17, z1 - 0.04, x1, a + 0.33, z1 + 0.06, 'white-metal')
        for i in range(1, 8) if b.lod == 0 else (): x = x0 + (x1 - x0) * i / 8; b.box(x - 0.06, ys[0], 551.2, x + 0.06, 14, 551.44, 'white-metal', bottom=True)
        b.face([(x0, 14.0, z0), (x1, 14.0, z0), (x1, 14.0, 550.9), (x0, 14.0, 550.9)], 'aluminium')


def signs(b):
    a, c = (-X, YS), (X, YS)
    with b.part('signs'):
        P, _ = b.on_wall(a, c); u, z, r = 4.2, 559.05, 1.3
        if b.lod < 2:
            n = b.pick(28, 14); b.rings([[P(u + r * 1.04 * math.cos(2 * math.pi * i / n), z + r * 1.04 * math.sin(2 * math.pi * i / n), d) for i in range(n)][::-1] for d in (0.42, 0.0)], 'white-metal', 40)
            b.clock(a, c, u, z, r, ring='white-metal', time=(10, 9), proud=0.38)
        else: b.clock(a, c, u, z, 1.3, proud=0.1)
        if b.lod == 2: return
        b.block(a, c, 51.7, 54.05, 549.95, 550.72, 0.3, 'red')
        s = 54.3
        for w in ('SBB', 'CFF', 'FFS') if b.lod == 0 else ():  # the lettering, as plain strokes
            for ch in w: letter(b, P, ch, s, 550.02, 0.42, 0.6); s += 0.5
            s += 0.14


STROKES = {'S': ((0, 0, 1, .2), (0, .4, 1, .6), (0, .8, 1, 1), (0, .6, .22, .8), (.78, .2, 1, .4)), 'B': ((0, 0, .22, 1), (.22, 0, 1, .2), (.22, .4, 1, .6), (.22, .8, 1, 1), (.8, .2, 1, .4), (.8, .6, 1, .8)), 'C': ((0, 0, 1, .2), (0, .8, 1, 1), (0, .2, .22, .8)), 'F': ((0, 0, .22, 1), (.22, .8, 1, 1), (.22, .4, .9, .6))}


def letter(b, P, ch, u, z, w, h):
    for x0, y0, x1, y1 in STROKES[ch]: b.face([P(u + w * x, z + h * y, 0.22) for x, y in ((x0, y0), (x1, y0), (x1, y1), (x0, y1))], 'white-metal')


HALL = [(-15.0, 37.2), (-13.5, 38.3), (-7.1, 43.6), (0.7, 50.7), (7.5, 57.8), (13.4, 64.6), (18.8, 71.4), (26.2, 82.4), (27.6, 83.7), (31.0, 89.0), (31.2, 92.6), (36, 92.6), (36, 45), (27.3, 40.2), (27.3, 37.2)]


def hall(b):
    """The low roof behind the glass building, its edge bent along the car park."""
    with b.part('hall'):
        b.prism(HALL, 543, 549.9, 'concrete', top='gravel')
        if b.lod == 2: return
        for p, q in zip(HALL[:11], HALL[1:11]): (P, l) = b.on_wall(q, p); b._bar(lambda s, z, d=0.0: P(s, z, d - 0.15), 0, l, 549.7, 550.35, 0.3, 'concrete')
        b.box(-3.3, 38.4, 549.8, 2.4, 42.2, 553.55, 'concrete')


DECK = [(27.0, 33.7), (42.8, 33.7), (54.9, 75.6), (66.9, 126.4), (69.2, 134.2), (71.2, 139.6), (64.8, 142.0), (67.5, 152.5), (61.2, 154.3), (50.6, 126.6), (39.5, 127.0), (39.5, 100), (27.0, 60)]


def block(b, x0, y0, w, d, z0, z1, floors, bay, foot, band=0.16, mat='black'):
    """One house of the row: dark glass in a thin dark grid, a flat green roof. (x0, y0): its south-west corner."""
    with b.at(x0, y0, turn=-3.0):
        r = rect(0, 0, w, d); fh = (z1 - z0) / floors
        b.prism(r, foot, z0 + 0.02, 'concrete', top=False)
        for a, c in zip(r, r[1:] + r[:1]): b.curtain(a, c, z0, z1, floors, bay, 'glass', mat, band, 0.08, fin=0.12, fin_w=0.09)
        e = offset(r, 0.35); b.prism(e, z1 - 0.1, z1 + 0.42, 'black', top=False, bottom=True)
        if b.lod == 2: b.flat(e, z1 + 0.42, 'green-roof'); return
        i = offset(r, -0.15); b.rings([[(x, y, z1 + 0.42) for x, y in e], [(x, y, z1 + 0.42) for x, y in i], [(x, y, z1 - 0.04) for x, y in i]], 'aluminium'); b.flat(i, z1 - 0.04, 'green-roof')


def row(b):
    with b.part('deck'):
        # the footway one storey up, and the shops under it, set back from the street
        b.prism(DECK, 544.4, 545.35, 'concrete', top='paving', bottom=True); back = [(27, 34.5), (37.5, 34.5), (49.6, 76.6), (61.6, 126.3), (66.5, 140), (62.5, 141), (64.5, 151.5), (61.6, 152.5), (51.6, 126), (39.8, 126), (39.8, 100), (27.2, 60)]
        if b.lod == 2: b.prism(back, 537, 544.5, 'black', top=False, tone=24)
        else:
            for a, c in zip(back, back[1:4]): shop(b, a, c, 539.0 if a[1] < 70 else 537.9, 544.45, 2.4)
            b.prism([(27, 34.6), (37.4, 34.6), (49.5, 76.6), (61.5, 126.3), (66.4, 140), (62.4, 141), (64.4, 151.4), (61.7, 152.4), (51.7, 125.9), (39.8, 125.9), (39.8, 100), (27.2, 60)], 536.5, 544.45, 'black', top=False)
            edge = [(27.1, 33.85), (42.65, 33.85), (54.75, 75.6), (66.75, 126.4), (69.05, 134.2), (70.95, 139.5)]
            for p, q in zip(edge, edge[1:]): P, l = b.on_wall(p, q); b._bar(P, 0, l, 545.3, 545.75, 0.25, 'concrete')
            b.rail(edge, 545.7, 0.75)
    with b.part('row'):
        block(b, 18.25, 40.15, 21.6, 21.8, 545.35, 552.9, 4, 1.8, 545.0)
        block(b, 31.95, 83.4, 21.75, 21.7, 545.35, 552.85, 4, 1.8, 545.0)
        block(b, 39.0, 105.0, 21.75, 21.6, 545.35, 552.85, 4, 1.8, 545.0)
    with b.part('tower'):
        block(b, 25.45, 62.35, 21.35, 21.3, 547.55, 573.95, 8, 1.8, 545.0, 0.95, 'steel')
        with b.at(36.65, 72.2, turn=-3.0): b.box(-5.5, -5.5, 573.7, 5.5, 5.5, 576.25, 'aluminium', top='gravel'); b.lod or b.box(-6.1, -6.3, 573.7, -5.0, 1.0, 575.7, 'steel')
    with b.part('row'):
        if b.lod < 2:
            with b.at(25.15, 49.8, turn=-3.0): b.box(-2.85, -2.85, 552.7, 2.85, 2.85, 554.3, 'aluminium', top='gravel')
            with b.at(47, 111.4, turn=-3): b.box(-1.2, -1.1, 552.7, 1.2, 1.1, 554.1, 'aluminium')


def canopy(b):
    """The roof between the glass building and the post bus station: 17 by 9 cushions on a steel grid."""
    x0, y0, x1, y1, z = -64.65, 24.25, -30.0, 42.35, 554.05
    with b.part('canopy'):
        b.box(x0, y0, z - 0.25, x1, y1, z, 'white-metal', bottom=True)
        for x in (-61.5, -48.5, -35.5) if b.lod else (-61.5, -55, -48.5, -42, -35.5):
            for y in (27.5, 39): b.lod == 2 or b.lathe(x, y, [(0.2, 540), (0.2, z - 0.2)], 'steel', 10)
        if b.lod == 2:
            for x in (-61.5, -35.5):
                for y in (27.5, 39): b.box(x - 0.25, y - 0.25, 540, x + 0.25, y + 0.25, z - 0.2, 'steel')
        if b.lod: return
        nx, ny = 17, 9; dx, dy = (x1 - x0) / nx, (y1 - y0) / ny
        for i in range(nx):
            for j in range(ny):
                u, v = x0 + dx * i, y0 + dy * j; q = [(u + 0.12, v + 0.12, z + 0.01), (u + dx - 0.12, v + 0.12, z + 0.01), (u + dx - 0.12, v + dy - 0.12, z + 0.01), (u + 0.12, v + dy - 0.12, z + 0.01)]; m = (u + dx / 2, v + dy / 2, z + 0.32)
                b.add([*q, m], [(0, 1, 4), (1, 2, 4), (2, 3, 4), (3, 0, 4)], 'white-metal', 60)
