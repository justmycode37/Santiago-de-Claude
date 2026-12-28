#!/usr/bin/env python3
"""Pictures of a model in the look of the app, and side by side with photos taken from the same standpoint.

  picture.py <id>                        a sheet: eight sides from the air, four without perspective, from above
  picture.py <id> --from 215,30          one view: seen from azimuth 215, 30 degrees above (--fov 28, --zoom 2 --at x,y,z nearer)
  picture.py <id> --eye x,y,z --at x,y,z --fov 40
  picture.py <id> --view front           photo | model | half and half, of a view in views/<id>.json
  picture.py <id> --set <folder>         the four pictures everybody shows: landmark-<id>-photo.png (the first saved view), -above1, -above2 (from the
                                         south-west and north-east) and -dark.png beside its neighbours
  picture.py <id> --solve front --photo 27 --points "712,322=0,27.3,571.3; …"   finds where photo 27 was taken from
  picture.py <id> --flat front --wall x0,y0,x1,y1 --z 542,566    the photo straightened onto a wall, with metres along (u) and up:
                                         sizes and places of windows are read off here
  --look light|dark|satellite  --level 0|1|2  --around (land and neighbours too)  --quick (builds without shade, from the script)  --out file --size 1500x1000
All coordinates are in the building's own frame (`axis`), z in metres above sea. --points needs at least five, not all on one wall; pixels
are those of the photo's file. Good points are corners of cornices and ridges, whose places the scan gives (look.py)."""

import argparse, json, math
import numpy as np
from PIL import Image, ImageDraw
from kit import frame as fr, render, slm
from kit.truth import Truth

VIEWS = fr.HERE / 'views'


def views(id):
    p = VIEWS / f'{id}.json'
    return json.loads(p.read_text()) if p.exists() else {}


def camera(p):
    """From the solver's numbers: eye, azimuth and height of the axis, roll (degrees), field of view, shift."""
    x, y, z, a, e, r, f, sx, sy = p
    a, e = math.radians(a), math.radians(e)
    d = np.array([math.sin(a) * math.cos(e), math.cos(a) * math.cos(e), math.sin(e)])
    return render.Camera((x, y, z), np.array([x, y, z]) + d, fov=f, roll=r, shift=(sx, sy))


def solve(px, P, w, h, near):
    from scipy.optimize import least_squares

    px, P = np.array(px, float), np.array(P, float)
    c = P.mean(0)
    best = None
    free = len(px) >= 7

    def err(q):
        q = np.r_[q, [0, 0]] if len(q) == 7 else q
        uv, z = camera(q).project(P, w, h)
        e = (uv - px) / h * 1000
        e[z < 1] = 500
        return np.r_[e.ravel(), q[5] * 0.5, q[7:] * 60]

    for a in np.arange(0, 360, 30):
        for dist in (60, 200, 700):
            eye = c + [math.sin(math.radians(a)) * dist, math.cos(math.radians(a)) * dist, near - c[2]]
            d = c - eye
            q0 = [
                *eye,
                math.degrees(math.atan2(d[0], d[1])),
                math.degrees(math.asin(d[2] / np.linalg.norm(d))),
                0,
                min(80, 2 * math.degrees(math.atan(45 / dist))),
            ]
            try:
                s = least_squares(err, q0, x_scale=[10, 10, 5, 3, 3, 1, 5], loss='soft_l1', f_scale=4, max_nfev=30)
            except Exception:
                continue
            if (best is None or s.cost < best.cost) and 1 < s.x[6] < 110 and s.x[2] > near - 60:
                best = s
    q = least_squares(err, best.x, x_scale=[10, 10, 5, 3, 3, 1, 5], loss='soft_l1', f_scale=4).x
    if free:
        q = least_squares(err, np.r_[q, 0, 0], x_scale=[10, 10, 5, 3, 3, 1, 5, 0.05, 0.05], loss='soft_l1', f_scale=4).x
    q = np.r_[q, [0, 0]][:9]
    uv, _ = camera(q).project(P, w, h)
    return q, np.linalg.norm(uv - px, axis=1)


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
    a.add_argument('--from', dest='frm')
    a.add_argument('--eye')
    a.add_argument('--at')
    a.add_argument('--fov', type=float, default=28)
    a.add_argument('--zoom', type=float, default=1)
    a.add_argument('--view')
    a.add_argument('--solve')
    a.add_argument('--photo', type=int)
    a.add_argument('--points')
    a.add_argument('--flat')
    a.add_argument('--wall')
    a.add_argument('--z')
    a.add_argument('--set')
    a.add_argument('--look', default='light')
    a.add_argument('--level', type=int, default=0)
    a.add_argument('--around', action='store_true')
    a.add_argument('--quick', action='store_true')
    a.add_argument('--out')
    a.add_argument('--size', default='1500x1000')
    a.add_argument('--crop', help='x0,y0,x1,y1 of the photo, 0 to 1')
    a = a.parse_args(joined())
    w, h = map(int, a.size.split('x'))
    nums = lambda s: [float(q) for q in s.split(',')]
    if a.set:
        import subprocess, sys

        v = next(iter(views(a.id)), None)
        runs = ([['photo', '--view', v]] if v else print('  no saved view of a photo yet (--solve)') or []) + [
            ['above1', '--from', '215,25', '--zoom', '1.25'],
            ['above2', '--from', '35,32', '--zoom', '1.25', '--around'],
            ['dark', '--from', '150,22', '--zoom', '1.25', '--around', '--look', 'dark'],
        ]
        for r in [
            subprocess.Popen([sys.executable, __file__, a.id, *r[1:], '--out', f'{a.set}/landmark-{a.id}-{r[0]}.png'])
            for r in runs
        ]:
            r.wait()
        return
    t = Truth(a.id)
    ax, ay, tr = t.l.get('axis') or (0, 0, 0)
    c, s = math.cos(math.radians(tr)), math.sin(math.radians(tr))
    R = np.array([[c, -s, 0], [s, c, 0], [0, 0, 1]])
    own = lambda P: (np.asarray(P, float) - [ax, ay, 0]) @ R
    tag = a.view or a.solve or a.flat or (a.frm or 'sheet').replace(',', '-')
    out = a.out or str(t.d / f'picture-{tag}.png')
    vs = views(a.id)
    photo = lambda v: Image.open(t.d / 'photos' / v['file']).convert('RGB')
    if a.solve:
        k = next(p for p in json.loads((t.d / 'photos/photos.json').read_text()) if p['n'] == a.photo)
        im = Image.open(t.d / 'photos' / k['file']).convert('RGB')
        pairs = [p.split('=') for p in a.points.split(';') if p.strip()]
        px, P = [nums(p[0]) for p in pairs], [nums(p[1]) for p in pairs]
        q, e = solve(px, P, *im.size, float(t.height(0, 0)[0]) + 1.7)
        vs[a.solve] = dict(
            photo=k['page'],
            author=k['author'],
            licence=k['licence'],
            title=k['title'],
            file=k['file'],
            size=im.size,
            camera=[round(float(v), 3) for v in q],
            points=[[*u, *v] for u, v in zip(px, P)],
        )
        VIEWS.mkdir(exist_ok=True)
        (VIEWS / f'{a.id}.json').write_text(
            '{\n' + ',\n'.join(f'{json.dumps(k)}: {json.dumps(v, ensure_ascii=False)}' for k, v in vs.items()) + '\n}\n'
        )
        print(
            f'  eye {np.round(q[:3], 1).tolist()}, looking {q[3]:.0f}°/{q[4]:+.0f}°, field of view {q[6]:.0f}°, roll {q[5]:.1f}°, shift {q[7]:.2f} {q[8]:.2f}'
        )
        for p, d in zip(pairs, e):
            print(f'  {p[0].strip():>12} = {p[1].strip():<24} off by {d:.1f} px')
        return
    if a.flat:
        v = vs[a.flat]
        im = np.array(photo(v)).astype(float)
        H0, W0 = im.shape[:2]
        cam = camera(v['camera'])
        x0, y0, x1, y1 = nums(a.wall)
        z0, z1 = nums(a.z)
        l = math.hypot(x1 - x0, y1 - y0)
        m = min(1500 / l, 1100 / (z1 - z0))
        W, H = int(l * m), int((z1 - z0) * m)
        u, z = np.meshgrid((np.arange(W) + 0.5) / m, z1 - (np.arange(H) + 0.5) / m)
        P = np.stack([x0 + (x1 - x0) * u / l, y0 + (y1 - y0) * u / l, z], -1).reshape(-1, 3)
        uv, d = cam.project(P, W0, H0)
        from scipy.ndimage import map_coordinates

        o = np.stack(
            [map_coordinates(im[..., b], [uv[:, 1] - 0.5, uv[:, 0] - 0.5], order=1, cval=255) for b in range(3)], 1
        ).reshape(H, W, 3)
        o = Image.fromarray(o.astype(np.uint8))
        dr = ImageDraw.Draw(o)
        for i in range(int(l) + 1):
            dr.line([(i * m, 0), (i * m, H)], fill=(255, 60, 40) if i % 5 == 0 else (255, 190, 60), width=1)
            dr.text((i * m + 2, 2), str(i), fill=(255, 40, 40))
        for i in range(math.ceil(z0), int(z1) + 1):
            dr.line(
                [(0, (z1 - i) * m), (W, (z1 - i) * m)], fill=(255, 60, 40) if i % 5 == 0 else (255, 190, 60), width=1
            )
            dr.text((2, (z1 - i) * m - 11), str(i), fill=(255, 40, 40))
        o.save(out)
        print(out, o.size, f'{100 / m:.1f} cm a pixel')
        return
    if a.quick:
        from make import make

        L = make(a.id, True)
    else:
        L = slm.read(fr.OUT / f'{a.id}.slm')['levels'][a.level]
    L = dict(L)
    L['tris'] = own(L['tris'])
    L['normals'] = np.asarray(L['normals']) @ R
    M = [render.model_layer(L)]
    rest = []
    if a.around or a.view:
        _, others = t.survey()
        rest = [render.plain_layer(own(t.land(2)), 'land'), render.plain_layer(own(others), 'other')]
    lo, hi = L['tris'].reshape(-1, 3).min(0), L['tris'].reshape(-1, 3).max(0)
    lo[2] = max(lo[2], float(np.nanmin(t.height(0, 0))) - 2) if hi[2] - lo[2] < 60 else lo[2]
    sun = (render.SUN[0] + tr, render.SUN[1])
    if a.view:
        v = vs[a.view]
        ph = photo(v)
        k = min(1.0 * w / ph.width, 1400 / ph.height)
        W, H = int(ph.width * k), int(ph.height * k)
        ph = ph.resize((W, H), Image.LANCZOS)
        cam = camera(v['camera'])
        az = v['camera'][3]
        m = Image.fromarray(
            render.picture(M + rest, cam, W, H, a.look, turn=tr, sun=(v.get('sun') or [az + 180 - 40, 40]))
        )
        half = Image.blend(ph, m, 0.5)
        if a.crop:
            b = nums(a.crop)
            b = (int(b[0] * W), int(b[1] * H), int(b[2] * W), int(b[3] * H))
            f = min(1500 / (b[2] - b[0]), 1400 / (b[3] - b[1]))
            W, H = int((b[2] - b[0]) * f), int((b[3] - b[1]) * f)
            src = photo(v)
            g = src.width / ph.width
            ph = src.crop(tuple(int(q * g) for q in b)).resize((W, H), Image.LANCZOS)
            cw, ch = int(m.width * f), int(m.height * f)
            m = (
                Image.fromarray(
                    render.picture(M + rest, cam, cw, ch, a.look, turn=tr, sun=(v.get('sun') or [az + 180 - 40, 40]))
                )
                .crop(tuple(int(q * f) for q in b))
                .resize((W, H))
            )
            half = Image.blend(ph, m, 0.5)
        sheet = Image.new('RGB', (W * 3 + 16, H), 'white')
        for i, p in enumerate((ph, m, half)):
            sheet.paste(p, (i * (W + 8), 0))
        sheet.thumbnail((3000, 1600))
        sheet.save(out)
        print(out, sheet.size)
        return
    if a.eye or a.frm:
        if a.eye:
            cam = render.Camera(nums(a.eye), nums(a.at), a.fov)
        else:
            az, el = nums(a.frm)
            cam = render.around(lo, hi, az, el, a.fov, aspect=w / h)
            if a.zoom != 1 or a.at:
                at = np.array(nums(a.at)) if a.at else (lo + hi) / 2
                cam = render.Camera(at + (cam.eye - cam.look) / a.zoom, at, a.fov)
        Image.fromarray(render.picture(M + rest, cam, w, h, a.look, turn=tr, sun=sun)).save(out)
        print(out)
        return
    W, H = 760, 520
    sheet = Image.new('RGB', (W * 4, H * 4), 'white')
    shots = (
        [render.around(lo, hi, z, 28, aspect=W / H) for z in range(0, 360, 45)]
        + [render.level(lo, hi, z, aspect=W / H) for z in (0, 90, 180, 270)]
        + [render.level(lo, hi, 'top', aspect=W / H)]
    )
    for i, q in enumerate(shots):
        sheet.paste(
            Image.fromarray(
                render.picture(
                    M + (rest if i < 8 else []),
                    q,
                    W,
                    H,
                    a.look,
                    turn=tr,
                    sun=sun if i < 8 or i == 12 else ((i - 8) * 90 + 30, 45),
                )
            ),
            ((i % 4) * W, (i // 4) * H),
        )
    for i, (lv, lk) in enumerate(((0, 'dark'), (0, 'satellite'), (1, 'light')) if not a.quick else ()):
        Q = dict(slm.read(fr.OUT / f'{a.id}.slm')['levels'][lv])
        Q['tris'] = own(Q['tris'])
        Q['normals'] = Q['normals'] @ R
        sheet.paste(
            Image.fromarray(render.picture([render.model_layer(Q)], shots[3], W, H, lk, turn=tr, sun=sun)),
            ((1 + i) * W, 3 * H),
        )
    sheet.save(out)
    print(out, sheet.size)


if __name__ == '__main__':
    main()
