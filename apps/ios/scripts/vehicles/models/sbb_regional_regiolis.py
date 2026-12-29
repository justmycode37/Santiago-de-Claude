"""Régiolis Z 31500 of the Léman Express (Alstom, 4 cars, 72 m, shared bogies): grey-white, a broad red bow round an egg-shaped black screen, two blues behind it, red at the roof's edge."""

from kit import vehicle, Nose
from .sbb_regional import RED, PANEL, SCREEN, both, pair, tub

BODYC, ROOFC, SILL, TURQ, NAVY = '#e3e6e8', '#5a6166', '#6d7478', '#2f9fc2', '#23418c'
W, H, Z0, FLOOR = 2.85, 4.2, 0.36, 0.86
BODY = [(1.425, FLOOR, 0), (1.425, 2.75, 0.6), (1.27, 3.55, 0.4), (0.9, 4.02, 0.3), (0, H)]
NOSE = Nose(
    top=[(0, 1.3), (0.12, 1.7), (0.55, 2.15), (1.2, 2.8), (1.9, 3.42), (2.7, 3.92), (3.7, H)],
    low=[(0, 0.6), (0.6, 0.45), (2.6, 0.45), (3.0, FLOOR)],
    wide=[(0, 0.6), (0.14, 0.74), (0.5, 0.86), (1.2, 0.95), (2.5, 1)],
    rings=8,
)


def wall(c, doors, a, b, stripes):
    s, L = c.side, c.length
    s.fill(BODYC)
    s.band(-1, 0.8, SILL)
    for x in stripes:
        s.poly([(x, 0.8), (x + 0.55, 0.8), (x + 1.9, 3.4), (x + 1.35, 3.4)], TURQ)
        s.poly([(x + 0.8, 0.8), (x + 1.15, 0.8), (x + 2.5, 3.4), (x + 2.15, 3.4)], NAVY)
    s.band(3.3, 3.62, RED)
    s.band(3.62, 9, ROOFC)
    c.roof.fill(ROOFC)
    s.rect(a, 1.4, b, 2.72, PANEL, r=0.12 if b < L else 0)
    edges = [a] + [e for x in doors for e in (x - 0.75, x + 0.75)] + [b]
    for p, q in zip(edges[::2], edges[1::2]):
        p, q = max(p, 0.1), min(q, L - 0.1)
        if q - p > 0.9:
            s.windows(p + 0.12, q - 0.12, 1.5, 2.62, wide=1.4, gap=0.2, frame=0, r=0.1)
    for x in doors:
        s.rect(x - 0.7, 2.66, x + 0.7, 2.86, NAVY)
        c.door(x, 0.52, 2.68, wide=1.4, colour=RED, pane=(0.6, 0.2), side=0.17, r=0.05)
    c.roof.rect(0.3, -0.8, L - (4.4 if b < L else 0.3), 0.8, '#6d7479', r=0.05)


@vehicle('sbb-regiolis', px=43)
def regiolis(v):
    L = 20.4
    c = v.car('end', L, W, H, Z0)
    s, f = c.side, c.front
    wall(c, (6.4, 10.3), 0.0, L - 6.6, (13.9,))
    s.rect(13.8, 0.8, 16.2, 1.35, BODYC)
    # The two blues follow the red bow down to the lamps; the driver's own door is a narrow upright pane.
    s.poly(
        [(L - 1.5, 0.45), (L - 0.95, 0.45), (L - 1.0, 1.6, 0.5), (L - 2.6, 3.4), (L - 3.4, 3.4), (L - 2.2, 1.9, 0.6)],
        TURQ,
    )
    s.poly(
        [(L - 0.95, 0.45), (L - 0.6, 0.45), (L - 0.72, 1.5, 0.5), (L - 2.1, 3.4), (L - 2.6, 3.4), (L - 1.1, 1.7, 0.6)],
        NAVY,
    )
    s.poly(
        [
            (L - 0.5, 1.45),
            (L - 0.75, 1.85),
            (L - 1.5, 2.65),
            (L - 2.4, 3.3),
            (L - 3.6, 3.3),
            (L - 3.6, 9),
            (L + 1, 9),
            (L + 1, 1.45),
        ],
        RED,
    )
    s.rect(-1, 3.62, L - 2.6, 9, ROOFC)
    s.window(L - 3.72, 1.95, L - 3.42, 2.95, r=0.05)
    s.rect(L - 3.95, 0.9, L - 3.2, 3.1, '#00000045', width=0.025, r=0.05)
    s.poly([(L - 0.95, 1.72, 0.05), (L + 1, 1.62), (L + 1, 1.3), (L - 0.6, 1.36, 0.08)], PANEL)
    c.roof.rect(L - 3.5, -0.98, L + 1, 0.98, '#3a4046')
    f.fill(BODYC)
    f.poly(both([(2, 9), (2, 1.78), (1.0, 1.58), (0.62, 1.32, 0.1)]), RED)
    f.poly(both([(0.8, 9), (1.05, 3.4, 0.4), (1.1, 2.6, 0.5), (0.55, 1.78, 0.3)]), '#3a4046')
    f.poly(both([(0.78, 3.62, 0.3), (1.0, 2.9, 0.4), (0.66, 2.05, 0.3)]), SCREEN, glass=1)
    f.rect(-0.45, 3.4, 0.45, 3.54, '#f2a63a', r=0.02)
    pair(f, [(0.62, 1.42, 0.08), (0.9, 1.68, 0.08), (1.7, 1.78), (1.7, 1.34), (0.85, 1.3, 0.1)], PANEL)
    f.poly(both([(0.58, 1.24, 0.08), (0.5, 0.55, 0.1)]), '#1b1d20')
    c.body(BODY, nose=NOSE, front_from=0.48, roof_from=0.8)
    c.lamps([(0.86, 1.52)], r=0.11, n=8)
    c.lamps([(0, 3.78)], r=0.07, n=6)
    c.coupler(0.95, out=0.18)
    tub(c, 1.75, L - 6.5, FLOOR)
    c.bogie(-0.3, base=2.7, wheel=0.8)
    c.bogie(L - 4.6, base=2.6, wheel=0.85)
    c.under(L - 2.2, L - 0.6, wide=1.8, z=0.18, top=0.6)
    c.gear(1.5, 6.0, 1.7, 0.24, z=H - 0.1, colour='#858c90')
    c.gear(7.4, 11.4, 1.7, 0.24, z=H - 0.1, colour='#858c90')
    c.gear(12.4, 14.6, 1.4, 0.14, z=H - 0.1, colour='#858c90', lods=(0,))
    c = v.car('mid', 14.7, W, H, Z0)
    wall(c, (4.6, 10.1), -1, 16, (5.6,))
    s = c.side
    c.body(BODY, n=3, roof_from=0.8)
    tub(c, 1.75, 12.95, FLOOR)
    c.bogie(-0.3, base=2.7, wheel=0.8)
    c.gear(4.0, 7.4, 1.7, 0.24, z=H - 0.1, colour='#858c90')
    c.gear(8.6, 13.2, 1.7, 0.24, z=H - 0.1, colour='#858c90')
    c.pantograph(2.0, z=H + 0.08)
