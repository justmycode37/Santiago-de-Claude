"""Stadler FLIRT of the first generation, four cars, 74.3 m: SOB RABe 526 041-063, TPF RABe 527 191-198, transN RABe 527 / 523. And SZU Be 510/570 for the Uetliberg, 50 m, whose middle part has the motors."""

from kit import vehicle, Nose
from models.private_flirt3 import opening, pods, GLASS, BLACK

W, H, Z0 = 2.88, 4.03, 0.36
PROFILE = [
    (1.24, Z0),
    (1.38, 0.62, 0.15),
    (1.44, 1.1, 0.4),
    (1.44, 2.6, 0.6),
    (1.32, 3.38, 0.5),
    (0.98, 3.92, 0.3),
    (0, H),
]
#: Upright below, then a high round forehead; seen from above almost a half circle.
NOSE = Nose(
    top=[(0, 1.45), (0.1, 1.8), (0.42, 2.4), (0.88, 3.05), (1.3, 3.48), (1.85, 3.82), (2.8, H)],
    low=[(0, 0.55), (0.42, 0.39), (0.88, Z0)],
    wide=[(0, 0.66), (0.1, 0.775), (0.42, 0.895), (0.88, 0.95), (1.85, 1)],
    rings=7,
)


def panes(
    s, a, b, doors, high=None, z=(1.5, 2.72), up=1.8, wide=1.2, gap=0.28, half=0.8, r=0.09, frame=0, lo=0.05, hi=99, **k
):
    """Panes between the doors from a to b; where the floor is `high` they begin higher."""
    edges = [a] + [e for x in doors for e in (x - half, x + half)] + [b]
    for p, q in zip(edges[::2], edges[1::2]):
        cut = [e for e in (high or ()) if p < e < q]
        for p, q in zip([p] + cut, cut + [q]):
            p, q = max(p, lo), min(q, hi)
            if q - p > 0.9:
                s.windows(
                    p + 0.14,
                    q - 0.14,
                    up if high and min(high) <= (p + q) / 2 <= max(high) else z[0],
                    z[1],
                    wide=wide,
                    gap=gap,
                    frame=frame,
                    r=r,
                    **k,
                )


def roof(c, boxes, trough='#777d82', half=0.84, a=0.0, b=None, gear='#8f9599'):
    c.roof.rect(a, -half, b or c.length, half, trough, r=0.05)
    for p, q, w, h in boxes:
        c.gear(p, q, w, h, z=c.height - 0.1, colour=gear, bevel=0.09)


# -- the liveries: each paints one side `s` of a car, front(f) the front
class SOB:
    body, roof, cap, doors, sill = '#c2c6c9', '#9aa0a5', '#6d7378', '#3b3f44', '#80868a'
    ORANGE = '#e4502c'

    def side(self, s, L, b, left=False):
        o = self.ORANGE
        if b:
            s.poly([(-2, 0.66), (L - 5.6, 0.66), (L - 3.2, 1.75, 0.5), (L - 4.6, 3.05, 1.2), (-2, 3.05)], o)
            s.rect(-2, 1.32, b, 2.86, '#34383d', r=0.07)
        else:
            s.band(0.66, 3.05, o)
            s.band(1.32, 2.86, '#34383d')

    def front(self, f):
        pass


class TPF:
    body, roof, cap, doors, sill = '#f0f0ee', '#5b6167', '#5b6167', '#bfc5c9', '#3a3e42'
    RED = '#d11f28'
    dot = 0.94

    def side(self, s, L, b, left=False):
        if b and left:
            s.poly([(L - 4.7, -1), (L - 4.7, 2.6, 0.9), (L - 5.3, 9), (L + 1, 9), (L + 1, -1)], self.RED)
        x = (b - 0.4) if b else L - 0.4
        while x > 0.2:
            s.circle(x, self.dot, 0.075 + (0.055 * max(0, 1 - (b - x) / 9) if b else 0), self.RED)
            x -= 0.62

    def front(self, f):
        f.poly([(0.05, -1), (0.05, 2.2), (0.5, 9), (9, 9), (9, -1)], self.RED)


class TRN:
    body, roof, cap, doors, sill = '#f1f2f0', '#50565b', '#50565b', '#a2c617', '#3a3e42'
    LIME = '#a2c617'

    def side(self, s, L, b, left=False):
        s.poly(
            [
                (-2, -1),
                (-2, 0.98),
                (L * 0.42, 0.98),
                (L * 0.42 + 0.25, 1.16),
                (L * 0.62, 1.16),
                (L * 0.62 + 0.25, 0.98),
                (L - 4.4 if b else L + 2, 0.98),
                (L - 3.9 if b else L + 2, 1.28),
                (L + 2, 1.28),
                (L + 2, -1),
            ],
            self.LIME,
        )
        if b:
            s.poly([(-2, 1.36), (L - 3.6, 1.36, 0.2), (L - 3.0, 2.9, 0.3), (-2, 2.9)], '#3c4146')
        else:
            s.band(1.36, 2.9, '#3c4146')

    def front(self, f):
        f.band(-1, 1.32, self.LIME)


def sides(c, l):
    return ((c.side, False), (c.left, True)) if isinstance(l, TPF) else ((c.side, False),)


def cab(v, l, length=20.5, door=10.6):
    c = v.car('cab', length, W, H, Z0)
    L = length
    b = L - 5.0
    f = c.front
    c.roof.fill(l.roof)
    roof(c, ((1.6, 5.4, 1.6, 0.18), (6.6, 10.4, 1.6, 0.2)), b=11.8)
    for x in (13.2, 14.6):
        c.roof.rect(x - 0.45, -0.7, x + 0.45, 0.7, '#7a8085', r=0.05)
    for s, left in sides(c, l):
        s.fill(l.body)
        s.band(-1, 0.58, l.sill)
        s.band(3.55, H + 1, l.roof)
        l.side(s, L, b, left)
        panes(s, 0, b, (L - door,), high=(L - 8.2, L), frame=0.02 if l.body != '#c2c6c9' else 0)
        # The driver's big window, cut aslant by the windscreen's post, and a narrow one behind it.
        s.poly(
            [
                (L - 2.55, 2.92, 0.12),
                (L - 1.75, 2.9, 0.35),
                (L - 0.95, 2.05, 0.1),
                (L - 0.95, 1.75, 0.1),
                (L - 2.55, 1.75, 0.1),
            ],
            GLASS,
            glass=1,
        )
        s.window(L - 3.25, 1.75, L - 2.75, 2.92, frame=0.01)
        s.rect(L - 2.2, -1, L + 1, 0.5, '#4b5055')
    c.door(L - door, 0.58, 2.86, wide=1.42, colour=l.doors, pane=(0.62, 0.22), side=0.15)
    f.fill(l.body)
    l.front(f)
    f.poly([(-1.02, 3.02, 0.1), (1.02, 3.02, 0.1), (0.8, H + 1), (-0.8, H + 1)], l.cap)
    c.roof.rect(L - 2.6, -0.85, L + 1, 0.85, l.cap)
    f.poly([(-0.66, 1.86, 0.12), (0.66, 1.86, 0.12), (1.04, 3.06, 0.12), (-1.04, 3.06, 0.12)], BLACK)
    f.poly([(-0.6, 1.98, 0.1), (0.6, 1.98, 0.1), (0.92, 2.98, 0.1), (-0.92, 2.98, 0.1)], GLASS, glass=1)
    f.poly([(-0.86, 3.14, 0.06), (0.86, 3.14, 0.06), (0.76, 3.5, 0.08), (-0.76, 3.5, 0.08)], '#14171a')
    f.rect(-0.6, 3.22, 0.6, 3.42, '#f0a63c', r=0.02)
    for q in (-1, 1):
        f.poly(
            [
                (q * 0.6, 1.6, 0.05),
                (q * 0.9, 1.4, 0.1),
                (q * 1.3, 1.46, 0.08),
                (q * 1.36, 1.74, 0.08),
                (q * 0.95, 1.74, 0.1),
            ],
            '#191c1f',
        )
    f.poly([(-0.5, 1.22, 0.1), (0.5, 1.22, 0.1), (0.42, 0.7, 0.05), (-0.42, 0.7, 0.05)], '#1a1c1e')
    f.band(-1, 0.52, '#4b5055')
    for s, _ in sides(c, l):
        cut(s, L - 4.95)
        cut(s, -0.2, 1.75, 0.86, 0.38)
    c.body(PROFILE, nose=NOSE, front_from=0.5, roof_from=0.87)
    c.lamps([(0.98, 1.58)], r=0.1, n=8)
    c.lamps([(0, 3.62)], r=0.08, n=6)
    c.coupler(0.95, out=0.2, size=0.36)
    pods(c, y=0.95, z=1.0, wide=0.36, high=0.34, out=0.3)
    c.bogie(-0.2, base=2.7, wheel=0.76)
    c.bogie(L - 4.95, base=2.7, wheel=0.86)
    c.under(2.0, L - 7.0, z=0.24)
    return c


def cut(s, x, half=2.05, high=0.93, r=0.42):
    opening(type('C', (), {'side': s}), x, half, high, r=r)


def mid(v, l, length=16.0, pan=2.4):
    c = v.car('mid', length, W, H, Z0)
    L = length
    c.roof.fill(l.roof)
    roof(c, ((5.2, 8.6, 1.6, 0.18), (10.0, 14.0, 1.6, 0.18)))
    for s, left in sides(c, l):
        s.fill(l.body)
        s.band(-1, 0.58, l.sill)
        s.band(3.55, H + 1, l.roof)
        l.side(s, L, None, left)
        panes(s, 0, L, (8.8,), hi=L - 0.05, frame=0.02 if l.body != '#c2c6c9' else 0)
        cut(s, -0.2, 1.75, 0.86, 0.38)
        cut(s, L + 0.2, 1.75, 0.86, 0.38)
    c.door(8.8, 0.58, 2.86, wide=1.42, colour=l.doors, pane=(0.62, 0.22), side=0.15)
    c.body(PROFILE, n=3)
    c.bogie(-0.2, base=2.7, wheel=0.76)
    c.under(2.2, L - 2.2, z=0.24)
    c.pantograph(pan, z=H + 0.12)


@vehicle('sob-flirt', px=42)
def sob(v):
    cab(v, SOB())
    mid(v, SOB())


@vehicle('tpf-flirt', px=36)
def tpf(v):
    cab(v, TPF())
    mid(v, TPF())


@vehicle('trn-flirt', px=42)
def trn(v):
    cab(v, TRN())
    mid(v, TRN())


# -- SZU: a flatter, broader front with a silver forehead, red all over, white doors
SRED, SROOF = '#da1f26', '#a9afb3'
SNOSE = Nose(
    top=[(0, 1.55), (0.1, 1.85), (0.62, 3.05), (0.85, 3.4), (1.25, 3.72), (2.0, 3.9)],
    low=[(0, 0.62), (0.4, 0.42)],
    wide=[(0, 0.82), (0.1, 0.9), (0.5, 0.95), (1.3, 1)],
    rings=7,
)
SPROFILE = [
    (1.3, 0.42),
    (1.44, 0.7, 0.15),
    (1.47, 1.1, 0.3),
    (1.47, 2.95, 0.3),
    (1.32, 3.42, 0.3),
    (1.0, 3.8, 0.25),
    (0, 3.9),
]


@vehicle('szu-510', px=42)
def szu(v):
    c = v.car('cab', 18.3, 2.94, 3.9, 0.42)
    L = 18.3
    s, f = c.side, c.front
    s.fill(SRED)
    s.band(-1, 0.55, '#303337')
    s.band(3.3, 9, SROOF)
    c.roof.fill(SROOF)
    panes(s, 0, L - 3.6, (L - 8.0,), high=(L - 6.6, L), z=(1.5, 2.75), wide=1.2, gap=0.3, frame=0.03, half=0.85)
    s.poly(
        [(L - 2.0, 2.95, 0.12), (L - 1.05, 2.95, 0.12), (L - 0.75, 1.62, 0.12), (L - 2.0, 1.62, 0.12)], GLASS, glass=1
    )
    s.window(L - 2.85, 1.62, L - 2.2, 2.95, r=0.12, frame=0.02)
    c.door(L - 8.0, 0.55, 2.95, wide=1.42, colour='#eceeee', pane=(0.55, 0.25), side=0.2)
    f.fill(SRED)
    f.band(3.02, 9, SROOF)
    f.poly([(-1.2, 1.82, 0.1), (1.2, 1.82, 0.1), (1.12, 3.08, 0.1), (-1.12, 3.08, 0.1)], BLACK)
    f.poly([(-1.1, 1.92, 0.08), (1.1, 1.92, 0.08), (1.02, 3.0, 0.08), (-1.02, 3.0, 0.08)], '#39424a', glass=1)
    f.poly([(-0.86, 3.12, 0.05), (0.86, 3.12, 0.05), (0.74, 3.4, 0.05), (-0.74, 3.4, 0.05)], '#23272b')
    f.rect(-0.62, 3.18, 0.62, 3.34, '#b9d23a', r=0.02)
    f.rect(-0.5, 0.75, 0.5, 1.16, '#1c1e20', r=0.05)
    f.band(-1, 0.6, '#4b5055')
    f.band(1.24, 1.26, '#a5161c')
    cut(s, L - 4.2)
    s.rect(L - 1.5, -1, L + 1, 0.6, '#4b5055')
    c.body(SPROFILE, nose=SNOSE, front_from=0.55, roof_from=0.87)
    c.lamps([(0.85, 1.55)], r=0.11, n=8)
    c.lamps([(0, 3.5)], r=0.07, n=6)
    c.coupler(0.95, out=0.25, size=0.36)
    pods(c, y=1.0, z=0.98, wide=0.34, high=0.3, out=0.32, colour='#2f3337')
    c.bogie(L - 4.2, base=2.1, wheel=0.75)
    c.under(1.5, L - 6.0, z=0.26)
    roof(c, ((3.6, 7.0, 1.7, 0.2),), trough='#9aa0a5', b=8.0, gear='#b4b9bc')
    c.pantograph(1.6, z=4.0)
    m = v.car('motor', 12.2, 2.94, 3.9, 0.42)
    s = m.side
    s.fill(SRED)
    s.band(-1, 0.55, '#303337')
    s.band(3.3, 9, SROOF)
    m.roof.fill(SROOF)
    panes(s, 0, 12.2, (3.9, 8.3), high=(0, 0.01), z=(1.6, 2.75), wide=1.1, gap=0.3, frame=0.03, half=0.85)
    for x in (3.9, 8.3):
        m.door(x, 0.55, 2.95, wide=1.42, colour='#eceeee', pane=(0.55, 0.25), side=0.2)
    cut(s, 1.3, 1.5)
    cut(s, 10.9, 1.5)
    m.body(SPROFILE, n=3)
    m.bogie(1.3, base=2.1, wheel=0.87)
    m.bogie(10.9, base=2.1, wheel=0.87)
    m.under(3.0, 9.2, z=0.26)
    roof(m, ((1.0, 5.2, 1.8, 0.24), (6.6, 11.2, 1.8, 0.24)), trough='#9aa0a5', gear='#b4b9bc')
