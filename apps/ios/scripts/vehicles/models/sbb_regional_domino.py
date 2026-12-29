"""Domino RBDe 560 with its low-floor coaches (2, 3 or 4 cars of 25 m), white with a black band."""

from kit import vehicle, Nose
from .sbb_regional import WHITE, RED, SLATE, ROOF, PANEL, SCREEN, both, pair

W, H, Z0, L = 2.85, 3.95, 0.72, 24.4
DOORBLUE, GEAR = '#27408f', '#33393e'
BODY = [(1.36, Z0, 0), (1.425, 1.2, 0.3), (1.425, 2.75, 0.5), (1.3, 3.35, 0.3), (0.95, 3.75, 0.3), (0, H)]
#: A plain face: straight up to the window's foot, then leaning back a little.
NOSE = Nose(
    top=[(0, 1.95), (0.04, 2.0), (0.5, 3.5), (0.62, 3.68), (0.9, 3.86), (1.2, H)],
    low=[(0, 0.86), (0.4, 0.82), (0.6, Z0)],
    wide=[(0, 0.93), (0.05, 0.96), (0.2, 1)],
    rings=4,
    straight=True,
)


def coach(v, name, doors, a, b, cab=False, motor=False):
    """`a`, `b`: from where to where the panes go."""
    c = v.car(name, L, W, H, Z0)
    s, r, f = c.side, c.roof, c.front
    s.fill(WHITE)
    s.band(-1, 1.0, SLATE)
    s.band(3.28, 3.44, RED)
    s.band(3.44, 9, ROOF)
    r.fill(ROOF)
    s.rect(a, 1.72, b, 2.72, PANEL)
    edges = [a] + [e for x in doors for e in (x - 0.8, x + 0.8)] + [b]
    for p, q in zip(edges[::2], edges[1::2]):
        p, q = max(p, 0.2), min(q, L - 0.2)
        if q - p > 1.2:
            s.windows(p + 0.2, q - 0.2, 1.8, 2.64, wide=1.1, gap=0.22, frame=0, r=0.06)
    for x in doors:
        s.rect(x - 0.7, 2.86, x + 0.7, 3.08, DOORBLUE)
        c.door(x, 0.8, 2.84, wide=1.4, colour=RED, pane=(0.75, 0.2), side=0.18, r=0.04)
    if cab:
        s.poly([(L - 0.62, 9), (L - 0.52, 3.4), (L - 0.14, 2.05), (L - 0.14, -1), (L + 1, -1), (L + 1, 9)], RED)
        [s.window(L - q, 1.85, L - q + 0.5, 2.72, r=0.06) for q in (1.42, 2.05)]
        f.fill(RED)
        f.poly(both([(1.0, 9), (1.05, 3.6), (1.24, 3.45, 0.1), (1.28, 2.04, 0.1)]), PANEL)
        [f.window(min(q * 0.05, q * 1.14), 2.14, max(q * 0.05, q * 1.14), 3.3, r=0.08, frame=0) for q in (-1, 1)]
        [f.rect(q * 0.6 - 0.3, 3.12, q * 0.6 + 0.3, 3.24, '#f2a63a', r=0.02) for q in (-1, 1)]
        pair(f, [(1.5, 1.68, 0.05), (1.5, 1.36, 0.05), (0.58, 1.36, 0.08), (0.58, 1.68, 0.08)], PANEL)
        f.band(-1, 1.1, '#24282c')
    c.body(BODY, nose=NOSE if cab else None, n=3, front_from=0.55, roof_from=0.8)
    r.rect(0.4, -0.7, L - (1.6 if cab else 0.4), 0.7, '#5f676c')
    if cab:
        c.lamps([(0.86, 1.52)], r=0.11, n=8)
        c.buffers(1.06, out=0.55)
        c.gear(L - 1.25, L - 0.85, 0.5, 0.3, z=H - 0.06, colour=GEAR, bevel=0.05)
        c.lamps([(0, 3.72)], r=0.07, n=6)
        c.gear(L - 2.6, L - 1.4, 1.7, 0.42, colour=GEAR)
        c.under(L - 1.0, L - 0.12, wide=2.3, z=0.2, top=0.9)
    if motor:
        c.gear(L - 9.6, L - 5.6, 1.7, 0.4, colour=GEAR)
        c.gear(8.6, 12.0, 1.7, 0.34, colour=GEAR)
        c.pantograph(2.3)
        c.under(8.0, 15.5, z=0.3)
        s.grille(L - 6.4, 2.9, L - 3.4, 3.2, '#8b9195', lines=3)
    else:
        c.gear(3.4, 6.6, 1.7, 0.3, colour=GEAR)
        c.gear(L - 8.4, L - 5.2, 1.7, 0.3, colour=GEAR)
        c.under(5.6, L - 6.0, wide=2.5, z=0.32)
    c.bogie(3.2, base=2.7, wheel=0.95)
    c.bogie(L - 3.6, base=2.7, wheel=0.95)
    return c


@vehicle('sbb-domino', px=41)
def domino(v):
    coach(v, 'rbde', (9.2,), 0.8, L - 6.0, cab=True, motor=True)
    coach(v, 'b', (6.4, 18.0), 0.8, L - 0.8)
    coach(v, 'abt', (6.4, 17.4), 0.8, L - 3.4, cab=True)
