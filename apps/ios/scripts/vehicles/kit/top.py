"""A car seen from straight above, for the flat map: its near shape drawn into a small picture, front to the right."""

import io
import numpy as np
from PIL import Image

SCALE, FINE, ROOM = (
    20,
    2,
    0.45,
)  # pixels a metre, how many times finer it is drawn first, metres round the car (mirrors, couplers)


def picture(car, mesh, pages, places, place):
    """-> PNG with 64 colours; its size in metres is the car's and `ROOM` all round."""
    s = SCALE * FINE
    w, h = round((car.length + 2 * ROOM) * SCALE) * FINE, round((car.width + 2 * ROOM) * SCALE) * FINE
    out = np.zeros((h, w, 4), np.float32)
    deep = np.full((h, w), -1e9, np.float32)
    page = pages[places[car.name, 'side'][0]].astype(np.float32)
    W, H = car.width / 2, car.height
    for P, N, uv, kind, mat, sh in mesh.parts:
        X = np.c_[(P[:, 0] + ROOM) * s, (W + ROOM - P[:, 1]) * s, P[:, 2]]
        if kind == 'face':
            C = np.array([place(car, places, f, p) for f, p in zip(uv, P)])
        for i in range(0, len(P), 3):
            a, b, c = X[i : i + 3]
            d = (b[0] - a[0]) * (c[1] - a[1]) - (c[0] - a[0]) * (b[1] - a[1])
            # (seen from above, what looks up turns the other way in the picture, whose y goes down)
            if d >= -1e-6 or P[i, 2] > H + 1.2:
                continue
            x0, x1 = max(0, int(min(a[0], b[0], c[0]))), min(w, int(max(a[0], b[0], c[0])) + 2)
            y0, y1 = max(0, int(min(a[1], b[1], c[1]))), min(h, int(max(a[1], b[1], c[1])) + 2)
            if x0 >= x1 or y0 >= y1:
                continue
            gx, gy = np.meshgrid(np.arange(x0, x1) + 0.5, np.arange(y0, y1) + 0.5)
            u = ((gx - a[0]) * (c[1] - a[1]) - (c[0] - a[0]) * (gy - a[1])) / d
            v = ((b[0] - a[0]) * (gy - a[1]) - (gx - a[0]) * (b[1] - a[1])) / d
            z = a[2] + u * (b[2] - a[2]) + v * (c[2] - a[2])
            on = (u >= -1e-4) & (v >= -1e-4) & (u + v <= 1.0001) & (z > deep[y0:y1, x0:x1])
            if not on.any():
                continue
            light = 0.80 + 0.20 * float(np.clip(N[i : i + 3, 2].mean(), 0, 1)) + 0.05 * float(N[i : i + 3, 1].mean())
            if kind == 'face':
                q = C[i] + u[..., None] * (C[i + 1] - C[i]) + v[..., None] * (C[i + 2] - C[i])
                px = page[np.clip(q[..., 1], 0, 1023).astype(int), np.clip(q[..., 0], 0, 1023).astype(int), :3]
            else:
                px = (
                    np.broadcast_to(uv[i][:3].astype(np.float32), on.shape + (3,))
                    if mat[i] == 1
                    else np.broadcast_to(np.float32([236, 234, 224] if mat[i] == 2 else [120, 40, 38]), on.shape + (3,))
                )
            t = out[y0:y1, x0:x1]
            t[on] = np.c_[np.clip(px[on] * light, 0, 255), np.full(on.sum(), 255)]
            deep[y0:y1, x0:x1][on] = z[on]
    t = (
        out.reshape(h // FINE, FINE, w // FINE, FINE, 4)
        .transpose(0, 2, 1, 3, 4)
        .reshape(h // FINE, w // FINE, FINE * FINE, 4)
    )
    a = t[..., 3].mean(-1)
    rgb = t[..., :3].sum(2) / np.maximum((t[..., 3:] > 0).sum(2), 1)
    im = Image.fromarray(np.dstack([rgb, a]).round().astype(np.uint8), 'RGBA').quantize(
        64, method=Image.Quantize.FASTOCTREE
    )
    f = io.BytesIO()
    im.save(f, 'PNG', optimize=True)
    return f.getvalue()


def tone(car):
    """The colour of its side, without what is glass: for the plain shape the map shows until the rest is there."""
    p = car.side.pixels().reshape(-1, 4)
    p = p[p[:, 3] < 40][:, :3] if (p[:, 3] < 40).any() else p[:, :3]
    # (the one there is most of, not a mean: red and white are not pink)
    key = (p // 24).astype(np.int64) @ np.array([1, 16, 256])
    v, n = np.unique(key[p.max(1) > 70] if (p.max(1) > 70).any() else key, return_counts=True)
    m = p[key == v[n.argmax()]].mean(0)
    return '%02x%02x%02x' % tuple(int(round(q)) for q in m)
