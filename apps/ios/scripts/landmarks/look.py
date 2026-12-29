#!/usr/bin/env python3
"""Looks at what was measured, without perspective and with a grid in metres, to read off sizes.

  look.py <id> top|<azimuth it is seen from, 180 = from the south> [--what survey,scan,model] [--box x0,y0,x1,y1] [--z z0,z1] [--out file]
  look.py <id> top --what photo                      the aerial picture with the surveyed edges
survey: the surveyed buildings; scan: the laser points, coloured by depth (from a side) or height (from above); model: the model as built.
Horizontal ticks from a side are metres along the picture from the origin's perpendicular; with 0, 90, 180, 270 these are x or y themselves.
With `axis: [x, y, turn]` in landmarks.json everything is shown in the building's own frame (what `with b.at(x, y, turn=turn)` gives in the
model), so sizes can be read off along its walls; --world leaves it north up. --box cuts a piece out of the plan first, so that a courtyard front or a section can be seen."""

import argparse, importlib.util, json, math
import numpy as np
from PIL import Image, ImageDraw
from kit import frame as fr, render, slm
from kit.truth import Truth


def axes(im, cam, w, h, top):
    d = ImageDraw.Draw(im)
    m = h / cam.level
    step = next(s for s in (0.5, 1, 2, 5, 10, 20, 50) if s * m > 46)
    r = cam.r
    u = cam.u
    c = cam.eye
    x0 = c @ r
    y0 = c @ u
    sx = -1 if (abs(abs(r[0]) - 1) < 1e-6 and r[0] < 0) or (abs(abs(r[1]) - 1) < 1e-6 and r[1] < 0) else 1
    k = math.ceil((x0 - w / 2 / m) / step)
    while k * step < x0 + w / 2 / m:
        x = w / 2 + (k * step - x0) * m
        d.line([(x, 0), (x, h)], fill=(0, 90, 200, 255) if k == 0 else (120, 150, 190), width=1)
        d.text((x + 2, h - 12), f'{sx * k * step:g}', fill=(0, 60, 160))
        k += 1
    k = math.ceil((y0 - h / 2 / m) / step)
    while k * step < y0 + h / 2 / m:
        y = h / 2 - (k * step - y0) * m
        d.line([(0, y), (w, y)], fill=(120, 150, 190), width=1)
        d.text((2, y - 12), f'{k * step:g}', fill=(0, 60, 160))
        k += 1
    return im


def edges(T, cam, w, h, d, colour, angle=20):
    """The hard edges of a mesh as lines."""
    P = np.round(T.reshape(-1, 3), 2)
    _, ids = np.unique(P, axis=0, return_inverse=True)
    ids = ids.reshape(-1, 3)
    n = np.cross(T[:, 1] - T[:, 0], T[:, 2] - T[:, 0])
    n /= np.maximum(1e-9, np.linalg.norm(n, axis=1))[:, None]
    seen = {}
    for i, t in enumerate(ids):
        for a in range(3):
            k = tuple(sorted((t[a], t[(a + 1) % 3])))
            seen.setdefault(k, []).append((i, a))
    for v in seen.values():
        if len(v) == 1 or min(abs(n[v[0][0]] @ n[o[0]]) for o in v[1:]) < math.cos(math.radians(angle)):
            i, a = v[0]
            q, _ = cam.project(T[i][[a, (a + 1) % 3]], w, h)
            d.line([tuple(q[0]), tuple(q[1])], fill=colour, width=1)


def joined():
    """The arguments, with values that begin with a minus kept with their option."""
    import sys

    out = []
    for q in sys.argv[1:]:
        if out and out[-1].startswith('--') and '=' not in out[-1] and q[:1] == '-' and q[1:2].isdigit():
            out[-1] += '=' + q
        else:
            out.append(q)
    return out


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument('id')
    a.add_argument('side')
    a.add_argument('--what', default='survey')
    a.add_argument('--box')
    a.add_argument('--z')
    a.add_argument('--out')
    a.add_argument('--width', type=int, default=1600)
    a.add_argument('--all', action='store_true', help='also the neighbours')
    a.add_argument('--world', action='store_true')
    a = a.parse_args(joined())
    t = Truth(a.id)
    what = a.what.split(',')
    mine, other = t.survey()
    T = np.concatenate([mine, other]) if a.all or not len(mine) else mine
    r = t.l['radius']
    pts = t.points
    xyz, cls = pts['xyz'], pts['cls']
    own = lambda P: P
    if t.l.get('axis') and not a.world:
        ax, ay, tr = t.l['axis']
        c, s = math.cos(math.radians(tr)), math.sin(math.radians(tr))
        R = np.array([[c, -s, 0], [s, c, 0], [0, 0, 1]])
        own = lambda P: (P - [ax, ay, 0]) @ R
        T, xyz = own(T), own(xyz)
    model = slm.read(fr.OUT / f'{a.id}.slm') if 'model' in what else None
    M = model['levels'][0] if model else None
    if M:
        M['tris'] = own(M['tris'])
        M['normals'] = own(M['normals'] + [*t.l['axis'][:2], 0]) if t.l.get('axis') and not a.world else M['normals']
    lo, hi = (
        (T.reshape(-1, 3).min(0), T.reshape(-1, 3).max(0))
        if len(T)
        else (np.array([-r, -r, xyz[:, 2].min()]), np.array([r, r, xyz[:, 2].max()]))
    )
    lo, hi = np.maximum(lo, [-r, -r, -1e9]), np.minimum(hi, [r, r, 1e9])
    if a.box:
        b = list(map(float, a.box.split(',')))
        lo[:2], hi[:2] = b[:2], b[2:]
    if a.z:
        lo[2], hi[2] = map(float, a.z.split(','))
    inside = lambda P, m=0.3: (
        ((P[..., :2] >= lo[:2] - m) & (P[..., :2] <= hi[:2] + m)).all(-1)
        & (P[..., 2] >= lo[2] - m)
        & (P[..., 2] <= hi[2] + m)
    )
    side = a.side if a.side == 'top' else float(a.side)
    w = a.width
    q = np.array(hi) - lo
    if side == 'top':
        asp = q[0] / q[1]
    else:
        s = math.radians(side)
        asp = (abs(q[0] * math.cos(s)) + abs(q[1] * math.sin(s))) / q[2]
    asp = min(3.2, max(0.5, asp))
    h = int(w / asp)
    w, h = (int(1500 * asp), 1500) if h > 1500 else (w, h)
    cam = render.level(lo, hi, side, aspect=w / h, room=1.04)
    layers = []
    if 'survey' in what:
        k = inside(T.mean(1), 1.0) if a.box else np.ones(len(T), bool)
        layers.append(render.plain_layer(T[k], (236, 233, 226)))
    if M:
        k = inside(M['tris'].mean(1), 1.0)
        layers.append({x: M[x][k] for x in ('tris', 'normals', 'mat', 'shade', 'tone')})
    if layers:
        im = Image.fromarray(render.picture(layers, cam, w, h, sun=(200, 50) if side == 'top' else (side + 30, 42)))
    elif 'photo' in what:
        j = json.loads((t.d / 'above.json').read_text())
        src = Image.open(t.d / 'above.jpg')
        m = h / cam.level
        e = cam.eye
        c0, s0, ax, ay = 1, 0, 0, 0
        if t.l.get('axis') and not a.world:
            ax, ay, tr = t.l['axis']
            c0, s0 = math.cos(math.radians(tr)), math.sin(math.radians(tr))
        ux, uy = (
            e[0] - w / 2 / m,
            e[1] + h / 2 / m,
        )  # (own frame of the picture's upper left corner, then world, then pixel)
        k = 1 / m / j['step']
        X, Y = c0 * ux - s0 * uy + ax, s0 * ux + c0 * uy + ay
        im = src.transform(
            (w, h),
            Image.AFFINE,
            (c0 * k, s0 * k, (X - j['x0']) / j['step'], -s0 * k, c0 * k, (j['y1'] - Y) / j['step']),
            Image.BICUBIC,
        )
        edges(T, cam, w, h, ImageDraw.Draw(im), (255, 60, 40))
    else:
        im = Image.new('RGB', (w, h), (250, 250, 250))
    if 'scan' in what:
        k = inside(xyz) & ~np.isin(cls, (3, 4, 5))
        P = xyz[k]
        p, z = cam.project(P, w, h)
        v = P[:, 2] if side == 'top' else z
        f = np.clip((v - np.percentile(v, 1)) / max(0.1, np.percentile(v, 99) - np.percentile(v, 1)), 0, 1)
        f = f if side == 'top' else 1 - f
        col = np.stack(
            [255 * np.clip(1.5 * f, 0, 1), 60 + 120 * (1 - np.abs(2 * f - 1)), 255 * np.clip(1.4 - 1.6 * f, 0, 1)], 1
        ).astype(np.uint8)
        A = np.array(im)
        o = np.argsort(f if side != 'top' else v)
        p = p[o].astype(int)
        col = col[o]
        for dx in (0, 1):
            for dy in (0, 1):
                x, y = p[:, 0] + dx, p[:, 1] + dy
                ok = (x >= 0) & (y >= 0) & (x < w) & (y < h)
                A[y[ok], x[ok]] = col[ok]
        im = Image.fromarray(A)
    axes(im, cam, w, h, side == 'top')
    out = a.out or str(t.d / f'look-{a.side}-{what[0]}.png')
    im.save(out)
    print(out, im.size, f'{cam.level / h * 100:.1f} cm a pixel')


if __name__ == '__main__':
    main()
