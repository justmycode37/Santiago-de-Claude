"""The two older wings of the Bundeshaus have one plan: a U open to the street, a higher block in its middle. This builds either.

Own frame: x = 0 is the middle of the high block, y to the north (the street), outside walls measured in swissSURFACE3D 2023. String courses at
545.2, 549.8 and 555.0, eaves 560.35, cornice of the high block 565.55; Bundesterrasse 539.4, street 542.7. Windows read off photos (views/*.json)."""

import math
from kit.build import Opening as O, twin, rect, offset

W, R = 'bern', 'bern-rustic'
EAVES, TOP, CUT = 560.35, 565.55, 14.0
GAP, REST = 0.97, 0.42  # consoles under the eaves


def low(u):
    return O(u, 545.55, 1.35, 2.75, 'arch', 0.32, bars=(2, (0.66,)))


def mid(u, w=1.7):
    return O(u, 550.1, w, 3.3, 'arch', 0.36, bars=(2, (0.62,)))


def top(u):
    return O(u, 555.25, 1.3, 2.45, 'arch', 0.3, bars=(2, (0.62,)))


def cellar(u):
    return O(u, 541.3, 1.15, 1.45, 'rect', 0.3)


def door(u, w=2.0):
    return O(u, 542.3, w, 5.7, 'arch', 0.6, 'door')


def portal(u):
    return O(u, 542.75, 1.55, 3.7, 'arch', 0.4, 'door', frame=(0.5, 0.24), head='pediment', frame_mat='limestone')


def plinth(b, path, z1, mat, gaps=(), closed=False, z0=538, out=0.16):
    """The foot of the walls up to z1 (or a string course from z0), open at the doors: gaps = (x, y, half the width)."""
    if b.lod == 2:
        return
    gaps = [(x, y, h + 0.04) for x, y, h in gaps]
    pts = list(path) + ([path[0]] if closed else [])
    runs = [[pts[0]]]
    for a, c in zip(pts, pts[1:]):
        l = math.dist(a, c)
        e = ((c[0] - a[0]) / l, (c[1] - a[1]) / l)
        cut = []
        for x, y, h in gaps:
            t = (x - a[0]) * e[0] + (y - a[1]) * e[1]
            if 0 < t < l and abs((x - a[0]) * e[1] - (y - a[1]) * e[0]) < 0.05:
                cut.append((t - h, t + h))
        for t0, t1 in sorted(cut):
            runs[-1].append((a[0] + e[0] * t0, a[1] + e[1] * t0))
            runs.append([(a[0] + e[0] * t1, a[1] + e[1] * t1)])
        runs[-1].append(c)
    if closed and len(runs) > 1:
        runs[0] = runs.pop()[:-1] + runs[0]
    if closed and len(runs) == 1:
        b.band(path, z0, z1, out, mat)
        return
    for r in runs:
        b.band(r, z0, z1, out, mat, closed=False)


def consoles(b, path, z0, z1, out, step=GAP, w=REST, closed=False):
    """A row of brackets under a cornice."""
    if b.lod:
        return
    n = len(path)
    for i in range(n if closed else n - 1):
        a, c = path[i], path[(i + 1) % n]
        l = math.dist(a, c)
        k = int((l - 0.3) / step)
        if k < 1:
            continue
        P, _ = b.on_wall(a, c)
        s = l / k
        for j in range(k):
            u = s * (j + 0.5)
            v = [
                P(u - w / 2, z0, 0.1),
                P(u + w / 2, z0, 0.1),
                P(u + w / 2, z1, 0.1),
                P(u - w / 2, z1, 0.1),
                P(u - w / 2, z0 + 0.12, out * 0.6),
                P(u + w / 2, z0 + 0.12, out * 0.6),
                P(u + w / 2, z1, out),
                P(u - w / 2, z1, out),
            ]
            b.add(v, [(4, 5, 6), (4, 6, 7), (0, 4, 7), (0, 7, 3), (5, 1, 2), (5, 2, 6), (0, 1, 5), (0, 5, 4)], W)


def eaves(b, path, z, out, h, closed=False):
    """Frieze, brackets and the slab over them, with the gutter."""
    if b.lod == 2:
        b.sweep(path, [(-0.05, z - h * 0.45), (out, z - h * 0.2), (out, z), (-0.05, z + 0.02)], W, closed)
        return
    b.sweep(
        path,
        [
            (-0.05, z - h - 0.22),
            (0.12, z - h - 0.2),
            (0.14, z - h),
            (0.1, z - h + 0.02),
            (0.1, z - h * 0.42),
            (out * 0.8, z - h * 0.4),
            (out * 0.86, z - h * 0.18),
            (out, z - h * 0.06),
            (out, z),
            (-0.05, z + 0.03),
        ],
        W,
        closed,
    )
    consoles(b, path, z - h, z - h * 0.41, out * 0.72, closed=closed)


def front(b, a, c, us, south=False, first=None, doors=(), hide=None, wide=1.7, lesenes=(), gate=door):
    """One straight wall of the lower parts with its windows at us (metres from a). south: cellar windows in the high foot (1) or in the plinth (2)."""
    ok = [u for u in us if not (hide and hide[0] < u < hide[1])]
    first = first or low
    ground = [gate(u) if i in doors else first(u) for i, u in enumerate(us) if u in ok] + (
        [cellar(u) for u in us] if south == 1 else []
    )
    if south == 2 and b.lod == 0:
        [
            b.block(a, c, u - 0.45, u + 0.45, 543.05, 543.6, 0.18, 'dark')
            for i, u in enumerate(us)
            if u in ok and i not in doors
        ]
    if b.lod == 2:
        b.wall(a, c, 537.5, 560.2, W, ground + [mid(u) for u in us] + [top(u) for u in us])
        return
    b.wall(a, c, 537.5, 549.8, R, ground)
    b.wall(a, c, 549.8, 560.2, W, [mid(u, wide) for u in ok] + [top(u) for u in us])
    l = math.dist(a, c)
    free = min(
        [1.28] + [min(u, l - u) - wide / 2 - 0.12 for u in us]
    )  # (the dressed corner ends before the first window)
    for s in lesenes:
        u0, u1 = (-0.1, free) if s == 0 else (l - free, l + 0.1)
        b.block(a, c, u0, u1, 549.9, 558.7, 0.08, R)


def pane(b, at, s, n, w=1.0, l=1.3):
    """A roof window: at a point of the slope, s along the slope upwards (unit), n its other side in plan."""
    if b.lod:
        return
    x, y, z = at
    q = [
        (x + n[0] * w * i / 2 + s[0] * l * j / 2, y + n[1] * w * i / 2 + s[1] * l * j / 2, z + s[2] * l * j / 2)
        for i, j in ((-1, -1), (1, -1), (1, 1), (-1, 1))
    ]
    up = [(p[0], p[1], p[2] + 0.1) for p in q]
    low_ = [(p[0], p[1], p[2] - 0.03) for p in q]
    b.face(up, 'glass')
    for i in range(4):
        j = (i + 1) % 4
        b.face([low_[i], low_[j], up[j], up[i]], 'zinc')


def roof_window(b, p, q, x, y, d):
    """A window in the slope over the wall that looks to d (n, s, e, w); x and y as they lie in the plan."""
    (ls, ln), (ys, yn) = p['link_y'], p['arm_y']
    link = abs(x) < abs(q['inner']) + 0.3 and d in 'ns'
    pitch = p.get('link_pitch', p['pitch']) if link else p['pitch']
    if d in 'ns':
        up = (ln if link else yn) - y if d == 'n' else y - (ls if link else ys)
        s = (0, -1 if d == 'n' else 1)
    else:
        inside = (d == 'w') == (x > 0)
        wall = q['inner'] if inside else q['proud'] if q['bay'] and q['bay'][0] < y < q['bay'][1] else q['outer']
        up = abs(x - wall)
        s = (-1 if d == 'e' else 1, 0)
    t = math.tan(math.radians(pitch))
    k = math.hypot(1, t)
    pane(
        b,
        (x, y, EAVES + 0.05 + (up + 0.1) * t),
        (s[0] / k, s[1] / k, t / k),
        (s[1], -s[0]),
        *p.get('pane', {}).get(d + ('l' if link else ''), (0.95, 1.25)),
    )


def spread(l, n, step):
    return [l / 2 + (i - (n - 1) / 2) * step for i in range(n)]


def low_parts(b, p):
    """Both arms with what joins them to the middle block. p: the numbers of one building."""
    for side in (-1, 1):
        q = p['arms'][side]
        xi, xo, xb = q['inner'], q['outer'], q['proud']
        ys, yn, y0, y1 = p['arm_y'][0], p['arm_y'][1], *(q['bay'] or (0, 0))
        ls, ln = p['link_y']
        arm = (
            [(xi, ys), (xo, ys)]
            + ([(xo, y0), (xb, y0), (xb, y1), (xo, y1)] if q['bay'] else [])
            + [(xo, yn), (xi, yn), (xi, ln)]
        )
        path = [(side * CUT, ls), (xi, ls)] + arm + [(side * CUT, ln)]
        if side < 0:
            path = path[::-1]
        with b.part('wing ' + ('east' if side > 0 else 'west')):
            for z0, z1, o in ((549.55, 549.95, 0.2), (554.8, 555.1, 0.13)):
                b.lod == 2 or b.band(path, z0, z1, o, W, closed=False)
            n = p['court']
            at = p['link_x']
            gate, half, sills = p['gate'], p['gate_w'] / 2, p['sills']
            cd, ld = p['court_doors'], p['link_doors']
            gaps = [(xi, ln + n[k], half) for k in cd] + [(side * at[k], ln, half) for k in ld]
            plinth(b, path, 540.6 if p['base'] is None else p['base'], p.get('base_mat', W), gaps)
            plinth(b, path, 545.3, W, gaps, z0=544.95, out=0.12)
            eaves(b, path, EAVES, 0.95, 1.55)
            s = lambda a, c, us, lesenes=(), doors=(), **m: (
                front(b, a, c, us, lesenes=lesenes, doors=doors, **m)
                if side > 0
                else front(
                    b,
                    c,
                    a,
                    [math.dist(a, c) - u for u in us][::-1],
                    lesenes=[1 - k for k in lesenes],
                    doors=[len(us) - 1 - k for k in doors],
                    **m,
                )
            )
            run = [x - CUT for x in at]
            s((side * CUT, ls), (xi, ls), run, south=True)
            w = abs(xo - xi)
            ends = spread(w, 3, p['end_step'])
            s((xi, ys), (xo, ys), ends, south=True, lesenes=(0, 1))
            s((xo, yn), (xi, yn), ends, lesenes=(0, 1))
            l = yn - ln
            us = [l - u for u in n]
            s(
                (xi, yn),
                (xi, ln),
                sorted(us),
                first=p.get('court_first'),
                lesenes=(0,),
                doors=[len(n) - 1 - k for k in cd],
                gate=gate,
                south=sills,
            )
            s((xi, ls), (xi, ys), [])
            s(
                (xi, ln),
                (side * CUT, ln),
                sorted(abs(xi) - abs(x) for x in at),
                wide=p.get('wide', 1.7),
                first=p.get('link_first'),
                doors=[len(at) - 1 - k for k in ld],
                gate=gate,
                south=sills,
            )
            hide = q.get('hide', [])
            for a, c, m in q['sides']:
                l = abs(c - a)
                x = xb if q['bay'] and y0 - 0.01 <= a <= y1 and y0 <= c <= y1 + 0.01 else xo
                us = [u for u in spread(l, m, p['side_step']) if not any(h0 < a + u < h1 for h0, h1 in hide)]
                s((x, a), (x, c), us, lesenes=(0, 1) if not q['bay'] or x == xb else ((0,) if a == ys else (1,)))
            if q['bay']:
                for y, (a, c) in ((y0, (xo, xb)), (y1, (xb, xo))):
                    s((a, y), (c, y), [])
            # the little pilasters between the windows towards the court
            if p.get('pilasters') and b.lod == 0:
                a, c = ((xi, ln), (side * CUT, ln)) if side > 0 else ((side * CUT, ln), (xi, ln))
                g = [abs(xi) - abs(x) for x in at] if side > 0 else [x - CUT for x in at]
                g = sorted(g)
                for u, v in zip(g, g[1:]):
                    b.pilaster(a, c, (u + v) / 2, 0.5, 550.0, 554.8, 0.12, W)
                    b.pilaster(a, c, (u + v) / 2, 0.5, 555.1, 558.6, 0.12, W)
        with b.part('roof ' + ('east' if side > 0 else 'west')):
            z = EAVES + 0.05
            mat, pitch = p['roof'], p['pitch']
            g = 0.1
            poly = (
                [(xi, ys), (xo, ys)]
                + ([(xo, y0), (xb, y0), (xb, y1), (xo, y1)] if q['bay'] else [])
                + [(xo, yn), (xi, yn)]
            )
            poly = poly if side > 0 else poly[::-1]
            b.roof(offset(poly, g), z, pitch, mat, top=q['cut'], flat='zinc')
            e = side * p['link_end']
            r = rect(min(side * CUT, e), ls - g, max(side * CUT, e), ln + g)
            lp = p.get('link_pitch', pitch)
            b.roof(r, z, [lp, 90, lp, 90], mat, top=p['link_cut'], flat='gravel', gable='zinc')
            x0, x1, a0, a1, h = q['lantern']
            b.box(min(x0, x1), a0, z + q['cut'] - 0.4, max(x0, x1), a1, h, 'zinc', top='glass')
            for x, y, d in p['panes'] if b.lod == 0 else ():
                if x * side > 0:
                    roof_window(b, p, q, x, y, d)
            for wx0, wx1, wy0, wy1, wz in p.get('wells', []):
                b.box(
                    *sorted((side * wx0, side * wx1))[:1],
                    wy0,
                    z + p['link_cut'] - 0.1,
                    max(side * wx0, side * wx1),
                    wy1,
                    wz,
                    'zinc',
                    top='glass',
                )


def block(b, p):
    """The middle block with its cornice, parapet, terraces and the storey on the roof."""
    X, ys, yn = p['block']
    ring = rect(-X, ys, X, yn)
    with b.part('block'):
        for z0, z1, o in ((549.55, 549.95, 0.2), (554.8, 555.1, 0.13), (559.9, 560.25, 0.16)):
            b.lod == 2 or b.band(ring, z0, z1, o, W)
        plinth(
            b,
            ring,
            540.6 if p['base'] is None else p['base'],
            p.get('base_mat', W),
            [(x, yn, h) for x, h in p['front_doors']],
            True,
        )
        plinth(b, ring, 545.3, W, [(x, yn, h) for x, h in p['front_doors'] + p['front_low']], True, 544.95, 0.12)
        eaves(b, ring, TOP, 1.3, 2.05, closed=True)
        five = [X + 3.1 * k for k in (-2, -1, 0, 1, 2)]
        one = [X - 11.2, X + 11.2]
        l = 2 * X
        attic = [O(X + 1.3 * (k - 5.5), 560.4, 0.92, 2.3, p['attic'], 0.55, 'dark') for k in range(12)] + [
            O(u, 560.45, 4.0, 2.25, 'rect', 0.12, W, tone=-6) for u in one
        ]

        def face(a, c, ground, upper, attic_):
            if b.lod == 2:
                b.wall(a, c, 537.5, 564.6, W, ground + upper + attic_)
                return
            b.wall(a, c, 537.5, 549.8, R, ground)
            b.wall(a, c, 549.8, 560.1, p['skin'], upper)
            b.wall(a, c, 560.1, 564.6, W, attic_)
            for u in (0.75, X - 8.55, X + 8.55, l - 0.75):
                w = 0.8 if u in (0.75, l - 0.75) else 0.5
                b.block(a, c, u - w, u + w, 549.9, 563.4, 0.1, R)

        # to the terrace: the balcony on four brackets before five tall windows
        S = ((-X, ys), (X, ys))
        face(
            *S,
            [cellar(u) for u in one + five] + [low(u) for u in one + five],
            [O(u, 550.0, 1.9, 3.5, 'arch', 0.4, bars=(2, (0.62,))) for u in five]
            + [mid(u) for u in one]
            + [top(u) for u in one + five],
            attic,
        )
        b.block(*S, X - 8.2, X + 8.2, 549.45, 549.95, 1.55, W)
        q = [(-8.05, ys - 0.1), (-8.05, ys - 1.4), (8.05, ys - 1.4), (8.05, ys - 0.1)]
        b.balustrade(q, 549.95, 1.0, W, closed=False, posts=3.1)
        if b.lod == 0:
            for k in (-7.6, -4.65, -1.55, 1.55, 4.65, 7.6):
                b.block(*S, X + k - 0.25, X + k + 0.25, 548.3, 549.5, 1.0, W)
        p['north'](b, (X, yn), (-X, yn), X, face, five, one, attic)
        for a, c in (((X, ys), (X, yn)), ((-X, yn), (-X, ys))):
            b.wall(a, c, 537.5, 564.6, W, [])
            [
                b.block(a, c, u - 0.8, u + 0.8, 549.9, 563.4, 0.1, R)
                for u in ((0.75, yn - ys - 0.75) if b.lod < 2 else ())
            ]
        if p['arcade']:  # a frieze of little arches under the attic
            for a, c in (S, ((X, yn), (-X, yn))):
                P, _ = b.on_wall(a, c)
                for u0, u1 in ((1.6, X - 9.1), (X - 8.0, X + 8.0), (X + 9.1, l - 1.6)):
                    b.lod or consoles(b, [P(u0, 0)[:2], P(u1, 0)[:2]], 558.9, 559.95, 0.2, 0.62, 0.3)
    with b.part('roof of the block'):
        i, o, z = p['parapet']
        px0, px1, wells = p['deck']
        zt, zw = p['levels']
        x, y, tip = p['pole']
        if b.lod == 2:  # from far a closed block: no courts sunk in the terrace
            b.prism(
                rect(-X - o, ys - o, X + o, yn + o), TOP - 0.05, z, p['parapet_mat'], top=p['deck_mat'], bottom=True
            )
            for poly in p['penthouse']:
                b.prism(poly, z - 0.1, p['house_top'], p['house'], top='green-roof')
            return
        b.prism(rect(-X - o, ys - o, X + o, yn + o), TOP - 0.05, z, p['parapet_mat'], top=False)
        a = X - i, ys + i, yn - i
        b.sweep(
            rect(-X - o, ys - o, X + o, yn + o),
            [(0, z - 0.02), (0.05, z), (0.05, z + 0.08), (-o - i, z + 0.08), (-o - i, TOP - 2.5)],
            'zinc',
            least=-1,
        )
        # the terrace with its two sunk courts
        hx0, hx1, h0, h1 = wells[0]
        sx0, sx1, s0, s1 = wells[1]
        xs = a[0] + 0.05
        b.box(-xs, a[1] - 0.05, zt - 1.0, xs, s0, zt, 'zinc', top=p['deck_mat'])
        b.box(-xs, h1, zt - 1.0, xs, a[2] + 0.05, zt, 'zinc', top=p['deck_mat'])
        b.box(-xs, s0, zt - 2.4, min(hx0, sx0), h1, zt, 'zinc', top=p['deck_mat'])
        b.box(max(hx1, sx1), s0, zt - 2.4, xs, h1, zt, 'zinc', top=p['deck_mat'])
        b.box(-xs, ys + 0.3, zw - 0.5, xs, yn - 0.3, zw, 'zinc', top='gravel')
        for poly in p['penthouse']:
            b.prism(poly, zw - 0.1, p['house_top'], p['house'], top='green-roof')
            b.lod or b.sweep(
                poly,
                [
                    (-0.05, p['house_top'] - 0.25),
                    (0.1, p['house_top'] - 0.25),
                    (0.1, p['house_top'] + 0.12),
                    (-0.25, p['house_top'] + 0.12),
                    (-0.25, p['house_top'] - 0.05),
                ],
                'zinc',
                least=-1,
            )
        for x0, y0, x1, y1, z0, z1, m in p.get('boxes', ()):
            b.box(x0, y0, z0, x1, y1, z1, 'zinc', top=m)
        b.lathe(x, y, [(0.09, zw - 0.1), (0.05, tip), (0, tip + 0.05)], 'white-metal', 6)  # the flagpole, in the photos


def build(b, p):
    low_parts(b, p)
    block(b, p)
