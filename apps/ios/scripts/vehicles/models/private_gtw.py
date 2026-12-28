"""Thurbo GTW RABe 526: two or three light cars that rest on a short power module, 39.4 m (2/6) or 54.5 m (2/8). The module and the windows make one black band."""

from kit import vehicle, Nose
from models.private_flirt1 import panes, cut
from models.private_flirt3 import pods, GLASS, TRED, TGREEN, TBLUE, TYELLOW

W, H, Z0 = 3.0, 3.85, 0.36
WHITE, BAND, ROOF = '#f0f2f3', '#1f2327', '#c0c5c9'
PROFILE = [(1.3, Z0), (1.46, 0.7, 0.15), (1.5, 1.15, 0.4), (1.5, 2.6, 0.6), (1.32, 3.35, 0.5), (0.9, 3.75, 0.3), (0, H)]
NOSE = Nose(
    top=[(0, 1.1), (0.12, 1.7), (0.5, 2.5), (1.1, 3.15), (1.8, 3.55), (2.7, H)],
    low=[(0, 0.6), (0.4, 0.42), (0.9, Z0)],
    wide=[(0, 0.72), (0.12, 0.82), (0.5, 0.91), (1.2, 0.97), (2.2, 1)],
    rings=8,
)


def wall(c, a, b, doors, colours, **k):
    s = c.side
    s.fill(WHITE)
    s.band(-1, 0.52, '#5b6064')
    s.band(3.42, 9, ROOF)
    c.roof.fill(ROOF)
    s.rect(a, 1.36, b, 2.86, BAND, r=0.08)
    panes(s, max(a, 0), min(b, c.length), doors, z=(1.48, 2.74), wide=1.45, gap=0.12, r=0.08, hi=c.length - 0.05, **k)
    for x, q in zip(doors, colours):
        c.door(x, 0.5, 2.86, wide=1.42, colour=q, pane=(0.62, 0.22), side=0.16)


def end(v, name, colour, first=False):
    L = 17.0
    c = v.car(name, L, W, H, Z0)
    s, f = c.side, c.front
    wall(c, -1, L - 3.7, (L - 7.3,), (colour,))
    if first:
        s.rect(L - 6.5, 2.9, L - 3.7, 2.98, '#f2c400')
    # The cab's window runs on from the band and ends in a bow under the white post.
    s.poly(
        [(L - 3.55, 1.4, 0.1), (L - 3.55, 2.86, 0.1), (L - 2.3, 2.86, 0.3), (L - 1.35, 2.3, 0.4), (L - 0.85, 1.4, 0.1)],
        BAND,
    )
    s.poly(
        [
            (L - 3.45, 1.5, 0.08),
            (L - 3.45, 2.76, 0.08),
            (L - 2.35, 2.76, 0.3),
            (L - 1.45, 2.24, 0.4),
            (L - 1.05, 1.5, 0.08),
        ],
        GLASS,
        glass=1,
    )
    s.rect(L - 2.62, 1.5, L - 2.54, 2.8, BAND)
    f.fill(WHITE)
    f.poly(
        [
            (-0.72, 1.3, 0.1),
            (0.72, 1.3, 0.1),
            (0.84, 1.9, 0.3),
            (1.0, 2.9, 0.4),
            (0.84, 5),
            (-0.84, 5),
            (-1.0, 2.9, 0.4),
            (-0.84, 1.9, 0.3),
        ],
        BAND,
    )
    f.poly(
        [(-0.72, 1.78, 0.1), (0.72, 1.78, 0.1), (0.9, 2.9, 0.3), (0.76, 3.3, 0.1), (-0.76, 3.3, 0.1), (-0.9, 2.9, 0.3)],
        GLASS,
        glass=1,
    )
    f.rect(-0.45, 3.1, 0.45, 3.24, '#f0a63c', r=0.02)
    for q in (-1, 1):
        f.poly([(q * 0.7, 1.4, 0.1), (q * 1.28, 1.42, 0.12), (q * 1.28, 1.72, 0.12), (q * 0.74, 1.72, 0.12)], '#8c9296')
    f.poly([(-0.95, 1.12, 0.06), (0.95, 1.12, 0.06), (0.9, -1), (-0.9, -1)], '#2a2e31')
    c.roof.poly([(L - 2.9, -0.7, 0.4), (L + 1, -0.86), (L + 1, 0.86), (L - 2.9, 0.7, 0.4)], BAND)
    cut(s, L - 4.3, 1.75, 0.92, 0.4)
    c.body(PROFILE, nose=NOSE, front_from=0.5, roof_from=0.87)
    c.lamps([(0.88, 1.56), (1.12, 1.58)], r=0.085, n=8)
    c.lamps([(0, 3.42)], r=0.07, n=6)
    c.coupler(0.88, out=0.3, size=0.34)
    pods(c, y=0.92, z=0.9, wide=0.36, high=0.26, out=0.3, colour='#2f3438')
    c.bogie(L - 4.3, base=2.1, wheel=0.75)
    c.under(0.6, L - 6.2, z=0.24)
    for a, b in ((2.0, 5.0), (7.0, 10.0)):
        c.gear(a, b, 1.6, 0.18, colour='#a4aaae', bevel=0.09)
        c.gear(a + 0.3, b - 0.3, 0.8, 0.24, colour='#888f94', bevel=0.05, lods=(0,))


@vehicle('thurbo-gtw', px=35)
def gtw(v):
    end(v, 'red', TRED)
    end(v, 'green', TGREEN)
    end(v, 'blue', TBLUE, first=True)
    c = v.car('mid', 14.6, W, H, Z0)
    wall(c, -1, 15.6, (9.7,), (TYELLOW,))
    cut(c.side, 12.7, 1.6, 0.9, 0.38)
    c.body(PROFILE, n=3)
    c.bogie(12.7, base=2.1, wheel=0.75)
    c.under(0.8, 10.6, z=0.24)
    c.gear(2.0, 5.0, 1.6, 0.18, colour='#a4aaae')
    c.gear(9.0, 12.4, 1.6, 0.18, colour='#a4aaae')
    c = v.car('module', 3.9, W, H, Z0)
    s = c.side
    s.fill(WHITE)
    s.band(-1, 0.52, '#5b6064')
    s.band(3.42, 9, ROOF)
    c.roof.fill(ROOF)
    s.band(1.36, 2.86, BAND)
    s.grille(0.5, 1.6, 1.7, 2.7, '#33393e')
    s.grille(2.2, 1.6, 3.4, 2.7, '#33393e')
    cut(s, 1.95, 1.75, 1.0, 0.43)
    c.roof.rect(0.2, -1.1, 3.7, 1.1, '#8c9297', r=0.05)
    c.body(PROFILE, n=3)
    c.bogie(1.95, base=2.1, wheel=0.86)
    c.pantograph(1.5, z=H + 0.1)
