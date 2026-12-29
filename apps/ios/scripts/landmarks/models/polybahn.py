"""Polybahnbrücke, Zürich: the steel bridge on which the funicular leaves its lower station inside the house at Central 1, over Seilergraben and Hirschengraben.

Measured: swissSURFACE3D 2024. It sees the upper chords of both girders, the masts, the sleepers and the rails, and from the side one column of each
trestle. The rails lie as high as the scan has them, in plan on the survey's own line (swissTLM3D); that is up to 0.4 m higher at the lower end. The cars run on the line of `bridges.bin`, which has the rails' height from here (`bridge-marks.json`).
The panels (1.62 m, a post and a cross each) are from the girder's shadow on the street in SWISSIMAGE 2025.
Read off photos: the lower chord, the closed underside as far as the first trestle, the crosses of the trestles, the portal in the house.
Looked at, Wikimedia Commons: "Polybahn Zürich-20131011", "PolybahnZuerich P1050296", "Polybahn, Zürich (2019) - 2", "Polybahn.JPG", "Polybahn Zürich 01",
"Zürich Polybahn track, seen from Auf der Mauer", "Zürich Polybahn 1000377", "Polybahn Zürich 2022-09-24 01".
Left out: the rope and its rollers, wires, the wire mesh in the panels over Hirschengraben.
Own frame: x to the east (up the hill), y to the north."""

import numpy as np

IGNORE = [
    (-40, -8, -26.2, 8, 'the house whose lower floor is the station: its own surveyed building'),
    ([(-27, -8), (-25, -8), (-25, 8), (-27, 8)], 421, 440, 'the eaves of that house and a wire fixed to it'),
]
IRON = 'steel'
OFF_LINE = {
    k: (0.5, 'the line is the top of the rails; between them one sees the sleepers and, 0.4 m lower, the floor')
    for k in ('5E009CBC', '49A8CAFB', '7BF199F1')
}
X0, X1 = -26.5, 26.0
PANEL = (X1 - X0) / 32
AT = (-25, -22, -19, -16, -13, -10, -7, -4, -1, 2, 5, 8, 11, 14, 17, 20, 23)
TOP = (
    417.36,
    418.16,
    418.90,
    419.70,
    420.50,
    421.20,
    421.94,
    422.64,
    423.27,
    423.85,
    424.48,
    425.08,
    425.73,
    426.29,
    426.86,
    427.47,
    428.07,
)  # the upper chords
SOUTH = (
    -2.68,
    -2.66,
    -2.63,
    -2.60,
    -2.57,
    -2.53,
    -2.50,
    -2.47,
    -2.43,
    -2.40,
    -2.36,
    -2.32,
    -2.29,
    -2.25,
    -2.21,
    -2.18,
    -2.14,
)
NORTH = (1.27, 1.32, 1.36, 1.39, 1.42, 1.46, 1.50, 1.54, 1.58, 1.63, 1.69, 1.75, 1.86, 2.08, 2.33, 2.58, 2.80)
DEEP = 2.35  # a girder, over all
TRESTLES = ((1.88, 411.6), (11.3, 417.2))
MASTS = (-15.5, -5.3, 10.8, 24.8)
LOW = [
    (-26.49, -0.25, 415.44),
    (-18.5, -0.22, 417.36),
    (-12.5, -0.20, 418.89),
    (-9.5, -0.19, 419.70),
    (-3.5, -0.17, 421.14),
    (1.67, -0.15, 422.30),
]  # the tops of the rails, metres above sea
LINE = (
    LOW + [(13.10, 0.06, 424.58), (20.5, 0.94, 426.06), (26.23, 1.63, 427.34)],
    LOW + [(6.20, -0.20, 423.22), (18.55, -0.83, 425.73), (25.78, -0.79, 427.16)],
)  # over the northern and the southern track of the loop


def run(xs, ys):
    """A measured row as a function that goes on straight beyond its ends."""
    xs, ys = np.array(xs, float), np.array(ys, float)

    def f(x):
        i = int(np.clip(np.searchsorted(xs, x) - 1, 0, len(xs) - 2))
        return ys[i] + (x - xs[i]) * (ys[i + 1] - ys[i]) / (xs[i + 1] - xs[i])

    return f


top, south, north = run(AT, TOP), run(AT, SOUTH), run(AT, NORTH)
TRACKS = [
    (run([p[0] for p in l], [p[1] for p in l]), run([p[0] for p in l], [p[2] for p in l])) for l in LINE
]  # (how far north, how high) of the way up on the northern and on the southern track
rail = TRACKS[0][1]


def build(b):
    girders(b)
    floor(b)
    trestles(b)
    portal(b)
    if b.lod < 2:
        track(b)
        masts(b)


def stick(b, p, q, w, out, d=0.1, mat=IRON):
    """A flat bar from p to q as one sees it from the side `out`: w wide, its back a ridge (six triangles)."""
    p, q, o = (np.asarray(v, float) for v in (p, q, out))
    t = q - p
    o = o - t * (o @ t) / (t @ t)
    o /= np.linalg.norm(o)
    s = np.cross(t, o)
    s *= w / 2 / np.linalg.norm(s)
    b.add(
        [p - s, p + s, p - o * d, q - s, q + s, q - o * d],
        [(0, 1, 4), (0, 4, 3), (1, 2, 5), (1, 5, 4), (2, 0, 3), (2, 3, 5)],
        mat,
    )


def bar(b, xs, y0, y1, z0, z1, mat=IRON, ends=True):
    """A box along x; its sides and heights are functions of x."""
    R = [[(x, y0(x), z0(x)), (x, y0(x), z1(x)), (x, y1(x), z1(x)), (x, y1(x), z0(x))] for x in xs]
    b.rings([r[::-1] for r in R], mat, cap0=mat if ends else None, cap1=mat if ends else None)


def steps(b, a, c, near=3.3, middle=6.6, far=17.5):
    n = max(1, round((c - a) / b.pick(near, middle, far)))
    return [a + (c - a) * i / n for i in range(n + 1)]


def off(f, d):
    return lambda x: f(x) + d


def girders(b):
    with b.part('girder'):
        xs = steps(b, X0, X1)
        for y, s in ((south, -1), (north, 1)):
            bar(b, xs, off(y, -0.13), off(y, 0.13), off(top, -0.13), top)
            bar(b, xs, off(y, -0.12), off(y, 0.12), off(top, -DEEP), off(top, -DEEP + 0.24))
            n = b.pick(32, 32, 16)
            q = (X1 - X0) / n
            o = (0, s, 0)
            out = lambda x, d: y(x) + s * d
            lo, hi = (lambda x: top(x) - DEEP + 0.2), (lambda x: top(x) - 0.1)
            for i in range(n + 1):
                x = X0 + 0.09 + i * q * (1 - 0.18 / (X1 - X0))
                wide = min(abs(x - v[0]) for v in TRESTLES) < PANEL / 2
                if b.lod < 2:
                    stick(b, (x, out(x, 0.09), lo(x)), (x, out(x, 0.09), hi(x)), 0.3 if wide else 0.17, o, 0.18)
                if i == n:
                    break
                v = x + q
                if b.lod < 2 or i % 2 == 0:
                    stick(b, (x, out(x, 0.05), lo(x)), (v, out(v, 0.05), hi(v)), b.pick(0.11, 0.13, 0.3), o, 0.07)
                if b.lod == 0 or b.lod == 2 and i % 2:
                    stick(b, (x, out(x, 0.0), hi(x)), (v, out(v, 0.0), lo(v)), b.pick(0.11, 0.13, 0.3), o, 0.07)


def floor(b):
    """What closes the bridge from below, the gratings one walks on, the cross-girders where it is open."""
    xs = steps(b, X0 - 0.03, X1 + 0.27)
    end = TRESTLES[0][0]  # (as far as the line goes)
    with b.part('floor'):
        bar(b, xs, off(south, 0.1), off(north, -0.1), off(rail, -0.6), off(rail, -0.4))
        if b.lod == 2:
            return
        bar(
            b,
            steps(b, X0 + 0.03, end),
            off(south, 0.14),
            off(north, -0.14),
            lambda x: min(top(x) - DEEP + 0.03, rail(x) - 0.64),
            off(rail, -0.55),
            'aluminium',
        )
        within = [x + (0.03 if x == xs[0] else -0.03 if x == xs[-1] else 0) for x in xs]
        bar(
            b,
            within,
            lambda x: max(TRACKS[0][0](x) + 0.95, north(x) - 1.1),
            off(north, -0.14),
            off(rail, -0.3),
            off(rail, -0.12),
            'aluminium',
        )
        bar(
            b,
            within,
            off(south, 0.14),
            lambda x: TRACKS[1][0](x) - 0.95,
            off(rail, -0.3),
            off(rail, -0.12),
            'aluminium',
        )
        if b.lod:
            return
        for i in range(1, 15):
            x = end + i * PANEL
            b.box(x - 0.08, south(x), top(x) - DEEP + 0.02, x + 0.08, north(x), rail(x) - 0.45, IRON, bottom=True)


def track(b):
    with b.part('track'):
        apart = lambda x: TRACKS[0][0](x) - TRACKS[1][0](x)
        two = next(x for x in np.arange(0, X1, 0.5) if apart(x) > 0.3)
        for k, (y, z) in enumerate(TRACKS):
            for s in (-1, 1):
                outer = s == (1, -1)[k]
                bar(
                    b,
                    steps(b, X0 if outer else two, X1 + 0.2, 3.3, 6.6),
                    off(y, s * 0.535 - 0.05),
                    off(y, s * 0.535 + 0.05),
                    off(z, -0.2),
                    z,
                )
        if b.lod:
            return
        n = 66
        for i in range(n):
            x = X0 + 0.4 + (X1 - X0 - 0.6) * i / (n - 1)
            b.box(
                x - 0.1,
                TRACKS[1][0](x) - 0.85,
                rail(x) - 0.36,
                x + 0.1,
                TRACKS[0][0](x) + 0.85,
                rail(x) - 0.17,
                'aluminium',
                bottom=True,
            )


def trestles(b):
    with b.part('trestle'):
        for x, foot in TRESTLES:
            y0, y1, z = south(x) + 0.05, north(x) - 0.05, top(x) - DEEP + 0.1
            head = z - 0.05
            for y in (y0, y1):
                b.box(x - 0.15, y - 0.15, foot, x + 0.15, y + 0.15, z, IRON, top=False)
            if b.lod == 2:
                continue
            b.box(x - 0.16, y0, z - 0.4, x + 0.16, y1, z, IRON, bottom=True)
            base = {1.88: 417.6, 11.3: 419.6}[x]
            stick(b, (x - 0.02, y0, base + 0.1), (x - 0.02, y1, base + 0.1), 0.16, (-1, 0, 0))
            for a, c in ((y0, y1), (y1, y0)):
                stick(
                    b,
                    (x + (0.03 if a < c else -0.08), a, base + 0.1),
                    (x + (0.03 if a < c else -0.08), c, head - 0.3),
                    0.15,
                    (-1, 0, 0),
                )
        b.box(
            X1 - 0.75, south(X1) - 0.35, 422.6, X1 + 0.35, north(X1) + 0.35, rail(X1) - 0.5, 'rubble', bottom=True
        )  # the abutment


def portal(b):
    """The opening in the house through which the track goes: its wall is closed in the survey, so the dark of the opening stands just before it."""
    x = lambda y: -26.52 - (y + 2.6) * 0.05
    z0, z1 = top(X0) - DEEP - 0.1, 420.45
    y0, y1 = -2.62, 1.52
    c = 0.45
    with b.part('portal'):
        ring = [(y0, z0), (y1, z0), (y1, z1 - c), (y1 - c, z1), (y0 + c, z1), (y0, z1 - c)]
        b.rings(
            [[(x(y) - 0.5, y, z) for y, z in ring], [(x(y), y, z) for y, z in ring]], 'dark', cap0='dark', cap1='dark'
        )
        if b.lod:
            return
        for y, w in ((y0 - 0.32, 0.34), (y1 - 0.02, 0.34)):
            b.box(x(y) - 0.4, y, z0, x(y) + 0.1, y + w, z1 + 0.3, 'molasse')
        b.box(x(y1) - 0.4, y0 - 0.45, z1 + 0.28, x(y0) + 0.35, y1 + 0.45, z1 + 0.6, 'molasse', bottom=True)


def masts(b):
    with b.part('masts'):
        for x in MASTS:
            z = top(x) + 2.75
            y0, y1 = south(x) - 0.17, north(x) + 0.17
            for y in (y0, y1):
                b.lathe(x, y, [(0, top(x) - 1.22), (0.085, top(x) - 1.2), (0.07, z), (0, z + 0.02)], IRON, b.pick(6, 4))
            b.beam((x, y0, z - 0.3), (x, y1, z - 0.3), 0.08, 0.08, IRON, caps=False)
            if b.lod:
                continue
            for y, s in ((y0, 1), (y1, -1)):
                b.beam((x, y, z - 1.1), (x, y + s * 0.75, z - 0.33), 0.05, 0.05, IRON, caps=False)
