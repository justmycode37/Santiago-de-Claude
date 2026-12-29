#!/usr/bin/env python3
"""What was measured of a bridge, unrolled along its line: from the side (metres along it and above sea) or from above (along it and to its right).

  look_bridge.py <id> [--s 0,150] [--z 1250,1320] [--o -6,6] [--axis 0,1] [--plan] [--model] [--out file]
  look_bridge.py <id> --cross 165,172        a slice of it, looking along the line: metres to the right and above sea
  look_bridge.py <id> --piers [--at 20]      where something stands under the deck, 20 m below it: from, to (metres along), and how far left and right
Points are coloured by how far to the right they lie (blue left, red right), plants green; the black line is the survey's deck, the brown one the land in the middle. --model lays the model's own edges over them."""

import argparse, math
import numpy as np
from PIL import Image, ImageDraw, ImageFont
from kit import frame as fr
from kit.bridge import Bridge


def crest(s, z, s0, s1, step=1.0):
    """The back of an arch: at each metre the height at which the scan is densest, and an even curve through them (metres from the middle: crown - a·x² - b·x⁴; what lies off it is left out)."""
    X, Z = [], []
    for x in np.arange(s0, s1, step):
        q = np.sort(z[(s >= x) & (s < x + step)])
        if len(q) < 6:
            continue
        k = np.searchsorted(q, q + 0.35, 'right') - np.arange(len(q))
        i = int(np.argmax(k))
        X.append(x + step / 2)
        Z.append(np.median(q[i : i + k[i]]))
    X, Z = np.array(X), np.array(Z)
    best = None
    keep = np.ones(len(X), bool)
    for _ in range(6):
        for c in np.arange((s0 + s1) / 2 - 3, (s0 + s1) / 2 + 3.01, 0.1):
            u = X - c
            A = np.stack([np.ones_like(u), -(u**2), -(u**4)], 1)
            w = np.linalg.lstsq(A[keep], Z[keep], rcond=None)[0]
            e = np.abs(A @ w - Z)
            f = float(np.median(e[keep]))
            if best is None or f < best[0]:
                best = (f, c, w, e)
        keep = best[3] < max(0.25, 2.5 * best[0])
        best = (9, *best[1:]) if _ < 5 else best
    return best[1], best[2], X[keep], Z[keep], best[3][keep]


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument('id')
    a.add_argument('--s')
    a.add_argument('--z')
    a.add_argument('--o')
    a.add_argument('--axis')
    a.add_argument('--plan', action='store_true')
    a.add_argument('--model', action='store_true')
    a.add_argument('--plants', action='store_true')
    a.add_argument('--cross')
    a.add_argument('--arch', help='from,to,low,high: the back of an arch there')
    a.add_argument('--piers', action='store_true')
    a.add_argument('--at', type=float, default=15)
    a.add_argument('--out')
    a.add_argument('--width', type=int, default=1560)
    import sys

    argv = []
    for q in sys.argv[1:]:
        if argv and argv[-1].startswith('--') and '=' not in argv[-1] and q[:1] == '-' and q[1:2].isdigit():
            argv[-1] += '=' + q
        else:
            argv.append(q)
    a = a.parse_args(argv)
    two = lambda v, d: tuple(map(float, v.split(','))) if v else d
    m = Bridge(a.id, [int(i) for i in a.axis.split(',')] if a.axis else 0)
    d = np.load(fr.folder(a.id) / 'points.npz')
    P, c = d['xyz'].astype(float), d['cls']
    s, o = m.line.to(P[:, 0], P[:, 1])
    z = P[:, 2]
    g = m.land(P[:, 0], P[:, 1])
    s0, s1 = two(a.cross or a.s, (m.s0 - 12, m.s1 + 12))
    o0, o1 = two(a.o, (-9, 9))
    deck = np.interp(s, m.line.s, m.line.p[:, 2])
    k = (s > s0) & (s < s1) & (o > o0) & (o < o1) & ((c != 3) | a.plants)
    if a.arch:
        u, v, lo, hi = two(a.arch, None)
        q = (np.abs(o) < min(-o0, o1)) & (c != 3) & (c != 2) & (z > lo) & (z < hi)
        x, w, X, Z, e = crest(s[q], z[q], u, v)
        print(
            f'{a.id}: middle {x:.2f}, crown {w[0]:.2f}, z = {w[0]:.2f} - {w[1]:.6f} x² - {w[2]:.3e} x⁴; {len(X)} metres of it, off by {np.median(e):.2f} (most {e.max():.2f}); at ±{(v - u) / 2:.1f} m: {w[0] - w[1] * ((v - u) / 2) ** 2 - w[2] * ((v - u) / 2) ** 4:.2f}'
        )
        return
    if a.piers:
        q = k & (np.abs(z - (deck - a.at)) < 2.5) & (z > g + 1.5) & (c != 2)
        h = np.histogram(s[q], np.arange(s0, s1 + 0.5, 0.5))[0]
        run = []
        for i in np.flatnonzero(h > 1):
            if run and i - run[-1][1] <= 3:
                run[-1][1] = i
            else:
                run.append([i, i])
        print(
            f'{a.id}: axis {m.line.length:.1f} m, from {m.s0:.1f} to {m.s1:.1f}; deck {m.z(0):.2f} – {m.z(m.line.length):.2f}; {a.at} m below it, scan of {int(d["year"])}'
        )
        for i, j in run:
            e = q & (s >= s0 + i * 0.5) & (s <= s0 + j * 0.5 + 0.5)
            x = (s0 + s0 + (i + j + 1) * 0.5) / 2
            if e.sum() > 6:
                print(
                    f'  {np.percentile(s[e], 2):7.1f} – {np.percentile(s[e], 98):7.1f}  middle {np.percentile(s[e], [2, 98]).mean():7.1f}   across {np.percentile(o[e], 2):6.2f} – {np.percentile(o[e], 98):6.2f}   {e.sum()} points, land {m.land(*m.line.P(x, 0, 0)[:2]):.1f}, deck {m.z(x):.1f}'
                )
        return
    if a.cross:
        s, o, deck, s0, s1, a.width = o, s, deck, o0, o1, min(a.width, 1000)
        (o0, o1) = two(a.cross, None)
        at = (o0 + o1) / 2
    W = a.width
    f = W / (s1 - s0)
    if a.plan:
        v, v0, v1 = o, o0, o1
        f2 = min(f * 4, 900 / (v1 - v0))
    else:
        b = z[k & (z > g - 1)]
        v0, v1 = two(
            a.z,
            (
                float(np.percentile(m.gz[np.isfinite(m.gz)], 0))
                if not len(b)
                else max(
                    b.min(),
                    min(
                        m.land(*(m.line.P(x, 0, 0) if not a.cross else m.line.P(at, x, 0))[:2])
                        for x in np.linspace(s0, s1, 60)
                    )
                    - 3,
                ),
                min(b.max() + 1, max(m.line.p[:, 2]) + 25),
            ),
        )
        v = z
        f2 = min(f, 1100 / (v1 - v0)) if (v1 - v0) * f > 1100 else f
    k &= (v > v0) & (v < v1)
    H = int((v1 - v0) * f2)
    im = np.full((H, W, 3), 255, np.uint8)
    X, Y = ((s[k] - s0) * f).astype(int).clip(0, W - 1), (H - 1 - (v[k] - v0) * f2).astype(int).clip(0, H - 1)
    t = np.clip((o[k] - o0) / (o1 - o0), 0, 1) if not a.plan else np.clip((z[k] - deck[k] + 12) / 16, 0, 1)
    col = np.stack([40 + 200 * t, 60 + 60 * (1 - abs(2 * t - 1)), 230 - 200 * t], 1)
    col[c[k] == 3] = (90, 180, 90)
    col[c[k] == 2] = (170, 140, 100)
    n = np.argsort(z[k])
    for dx in range(2 if f > 6 else 1):
        im[Y[n], np.clip(X[n] + dx, 0, W - 1)] = col[n]
    im = Image.fromarray(im)
    dr = ImageDraw.Draw(im)
    font = ImageFont.load_default(13)
    xs = np.linspace(s0, s1, 400)
    step = next(q for q in (1, 2, 5, 10, 20, 50) if (s1 - s0) / q <= 36)
    up = next(q for q in (0.5, 1, 2, 5, 10, 20) if (v1 - v0) / q <= 24)
    for q in np.arange(math.ceil(s0 / step) * step, s1, step):
        x = (q - s0) * f
        dr.line([(x, 0), (x, H)], fill=(215, 215, 215))
        dr.text((x + 2, 2), f'{q:g}', fill=(200, 0, 0), font=font)
    for q in np.arange(math.ceil(v0 / up) * up, v1, up):
        y = H - 1 - (q - v0) * f2
        dr.line([(0, y), (W, y)], fill=(225, 225, 225))
        dr.text((2, y - 14), f'{q:g}', fill=(200, 0, 0), font=font)
    if not a.plan:
        for h, q in (
            ((lambda x: m.z(at if a.cross else x)), (0, 0, 0)),
            ((lambda x: m.land(*(m.line.P(at, x, 0) if a.cross else m.line.P(x, 0, 0))[:2])), (130, 90, 40)),
        ):
            dr.line([((x - s0) * f, H - 1 - (h(x) - v0) * f2) for x in xs], fill=q)
    if a.model:
        from make import builder

        T = np.asarray(builder(a.id, 0).triangles()[0], float)
        V = T.reshape(-1, 3)
        ms, mo = m.line.to(V[:, 0], V[:, 1])
        ms = mo if a.cross else ms
        w = V[:, 2] if not a.plan else mo
        U = np.stack([(ms - s0) * f, H - 1 - (w - v0) * f2], 1).reshape(-1, 3, 2)
        for q in U:
            dr.polygon([tuple(p) for p in q], outline=(255, 120, 0))
    out = a.out or str(fr.folder(a.id) / 'look.png')
    im.save(out)
    print(out, im.size)


if __name__ == '__main__':
    main()
