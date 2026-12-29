"""Pictures of models on the CPU in the look of the app: one sun with shadow, sky light, baked shade."""

import math
import numpy as np
from .materials import MATERIALS, rgb
from .ray import Scene

LOOKS = {  # drawn light and dark: the app's own tones and light (WorldLook in World/Render/WorldPart.swift), without cast shadows
    'light': dict(
        sky=(243, 242, 240),
        land=(243, 242, 240),
        wall=(239, 237, 233),
        other=(251, 250, 248),
        sunlight=0.34,
        foot=0.17,
        line=0.05,
    ),
    'dark': dict(
        sky=(25, 26, 26), land=(25, 26, 26), wall=(52, 53, 54), other=(65, 66, 67), sunlight=0.30, foot=0.4, line=0.12
    ),
    'satellite': dict(
        sky=(214, 222, 230),
        land=(128, 132, 112),
        wall=(190, 184, 174),
        other=(178, 160, 148),
        sun=0.45,
        amb=0.76,
        line=0.16,
    ),
}
DRAWN = (
    -0.45,
    0.54,
    0.95,
)  # towards the sun (east, north, up) in the drawn map: from the north-west, as on relief maps
SUN = (215.0, 42.0)  # azimuth, height


class Camera:
    """eye, what it looks at, field of view up and down in degrees; or level = metres of height of the picture (no perspective).
    shift: the picture's middle moved by parts of its height (photos of buildings are often cropped); roll in degrees."""

    def __init__(s, eye, look, fov=40.0, level=None, roll=0.0, shift=(0, 0)):
        s.eye, s.look, s.fov, s.level, s.roll, s.shift = (
            np.array(eye, float),
            np.array(look, float),
            fov,
            level,
            roll,
            shift,
        )
        d = s.look - s.eye
        s.f = d / np.linalg.norm(d)
        up = np.array([0, 0, 1.0]) if abs(s.f[2]) < 0.9999 else np.array([0, 1.0, 0])
        r = np.cross(s.f, up)
        r /= np.linalg.norm(r)
        u = np.cross(r, s.f)
        c, k = math.cos(math.radians(roll)), math.sin(math.radians(roll))
        s.r, s.u = r * c + u * k, u * c - r * k

    def rays(s, px, py, w, h):
        x, y = (px - w / 2) / h - s.shift[0], (h / 2 - py) / h - s.shift[1]
        if s.level:
            o = s.eye + np.outer(x * s.level, s.r) + np.outer(y * s.level, s.u)
            return o, np.broadcast_to(s.f, o.shape)
        t = 2 * math.tan(math.radians(s.fov) / 2)
        d = s.f + np.outer(x * t, s.r) + np.outer(y * t, s.u)
        d /= np.linalg.norm(d, axis=1)[:, None]
        return np.broadcast_to(s.eye, d.shape), d

    def project(s, P, w, h):
        d = np.asarray(P, float) - s.eye
        x, y, z = d @ s.r, d @ s.u, d @ s.f
        k = (h / s.level) if s.level else h / (2 * math.tan(math.radians(s.fov) / 2)) / np.maximum(z, 1e-6)
        return np.stack([w / 2 + s.shift[0] * h + x * k, h / 2 - s.shift[1] * h - y * k], -1), z


def around(lo, hi, azimuth, height=30.0, fov=28.0, room=1.08, aspect=1.5):
    """A camera looking at a box from `azimuth` (where it stands: 0 north, 90 east) and `height` degrees above."""
    c = (np.array(lo) + hi) / 2
    r = np.linalg.norm(np.array(hi) - lo) / 2
    a, e = math.radians(azimuth), math.radians(height)
    d = np.array([math.sin(a) * math.cos(e), math.cos(a) * math.cos(e), math.sin(e)])
    corners = np.array([[x, y, z] for x in (lo[0], hi[0]) for y in (lo[1], hi[1]) for z in (lo[2], hi[2])]) - c
    f = -d
    rr = np.cross(f, [0, 0, 1.0])
    rr /= np.linalg.norm(rr)
    u = np.cross(rr, f)
    t = math.tan(math.radians(fov) / 2) / room
    dist = max(max(abs(p @ u) / t, abs(p @ rr) / (t * aspect)) - p @ f for p in corners)
    return Camera(c + d * dist, c, fov)


def level(lo, hi, azimuth, z0=None, z1=None, room=1.06, aspect=1.6):
    """A view without perspective, straight from a side ('top' from above)."""
    lo, hi = np.array(lo, float), np.array(hi, float)
    c = (lo + hi) / 2
    if azimuth == 'top':
        return Camera(c + [0, 0, 500], c, level=max(hi[1] - lo[1], (hi[0] - lo[0]) / aspect) * room)
    a = math.radians(azimuth)
    d = np.array([math.sin(a), math.cos(a), 0])
    r = np.array([-d[1], d[0]])
    w = abs((hi - lo)[0] * r[0]) + abs((hi - lo)[1] * r[1])
    return Camera(c + d * 400, c, level=max(hi[2] - lo[2], w / aspect) * room)


def model_layer(L):
    return dict(tris=L['tris'], normals=L['normals'], mat=L['mat'], shade=L['shade'], tone=L['tone'])


def plain_layer(T, colour):
    return dict(tris=T, colour=colour)


def picture(layers, cam, w=1500, h=1000, look='light', aa=True, sun=SUN, shadow=True, turn=0.0):
    """layers: model_layer / plain_layer dicts. Returns an RGB array. turn: of the frame they are in (`axis`), so that the drawn map's light comes
    from where it comes from in the app; sun and shadow count for the satellite look only."""
    k = LOOKS[look]
    tone_at = {'light': 1, 'dark': 2, 'satellite': 3}[look]
    table = np.array([rgb(m[tone_at]) for m in MATERIALS], float)
    gloss = np.array([m.gloss for m in MATERIALS])
    course = np.array([m.course for m in MATERIALS])
    layers = [l for l in layers if len(l['tris'])]
    T = np.concatenate([l['tris'] for l in layers]).astype(np.float32)
    n = len(T)
    fn = np.cross(T[:, 1] - T[:, 0], T[:, 2] - T[:, 0]).astype(np.float64)
    fn /= np.maximum(1e-12, np.linalg.norm(fn, axis=1))[:, None]
    N = np.repeat(fn[:, None], 3, 1)
    C = np.zeros((n, 3))
    G = np.zeros(n)
    K = np.zeros(n)
    A = np.ones((n, 3))
    own = np.zeros(n, bool)
    at = 0
    for l in layers:
        m = len(l['tris'])
        q = slice(at, at + m)
        at += m
        if 'mat' in l:
            C[q] = table[l['mat']] * (1 + l['tone'][:, None] / 250.0)
            G[q] = gloss[l['mat']]
            K[q] = course[l['mat']]
            A[q] = l['shade']
            N[q] = l['normals']
            own[q] = True
        else:
            C[q] = l['colour'] if not isinstance(l['colour'], str) else k[l['colour']]
            if l['colour'] == 'other':
                C[q] = np.where((fn[q, 2] > 0.32)[:, None], C[q], k['wall'])
    s = Scene(T)
    a, e = map(math.radians, sun)
    L = np.array([math.sin(a) * math.cos(e), math.cos(a) * math.cos(e), math.sin(e)])
    drawn = 'sunlight' in k
    if drawn:
        gloss = gloss * 0
        G[:] = 0
        shadow = False
        L = np.array(DRAWN) / np.linalg.norm(DRAWN)
        c_, s_ = math.cos(math.radians(turn)), math.sin(math.radians(turn))
        L = np.array([L[0] * c_ + L[1] * s_, -L[0] * s_ + L[1] * c_, L[2]])
    sky = np.array(k['sky'], float)

    def shot(px, py):
        o, d = cam.rays(px, py, w, h)
        p, t, u, v = s.hit(o, d)
        out = np.tile(sky, (len(p), 1))
        ok = p >= 0
        if not ok.any():
            return out, p
        q = p[ok]
        u, v = u[ok][:, None], v[ok][:, None]
        nn = N[q, 0] * (1 - u - v) + N[q, 1] * u + N[q, 2] * v
        nn /= np.maximum(1e-9, np.linalg.norm(nn, axis=1))[:, None]
        dd = d[ok]
        back = (fn[q] * dd).sum(1) > 0
        nn[back & ~own[q]] *= -1
        g = np.where((back & ~own[q])[:, None], -fn[q], fn[q])
        ao = A[q, 0] * (1 - u[:, 0] - v[:, 0]) + A[q, 1] * u[:, 0] + A[q, 2] * v[:, 0]
        P = o[ok] + dd * t[ok][:, None]
        lit = np.maximum(0, nn @ L)
        if shadow:
            f = np.nonzero((lit > 0) & (g @ L > 0))[0]
            lit[(g @ L) <= 0] = 0
            hid = s.blocked(P[f] + g[f] * 0.03 + L * 0.02, np.broadcast_to(L, (len(f), 3)))
            lit[f[hid]] = 0
        amb = k.get('amb', 1) * (0.88 + 0.12 * nn[:, 2]) * (0.50 + 0.50 * ao)
        c = C[q].copy()
        z = K[q]
        if (z > 0).any():
            px_m = (
                t[ok] * (2 * math.tan(math.radians(cam.fov) / 2) / h)
                if not cam.level
                else np.full(len(q), cam.level / h)
            )
            r = np.where(z > 0, z, 1)
            ph = np.abs((P[:, 2] / r) % 1 - 0.5) * r
            wide = np.maximum(0.025, px_m * 0.7)
            on = (z > 0) & (np.abs(nn[:, 2]) < 0.6)
            c *= (
                1
                - np.where(
                    on,
                    k['line']
                    * 1.6
                    * np.clip(1 - np.abs(r / 2 - ph) / wide, 0, 1)
                    * np.clip(1.6 - px_m / (r * 0.25), 0, 1),
                    0,
                )
            )[:, None]
        c = (
            c
            * ((1 - k['sunlight'] * (0.5 - 0.5 * (nn @ L))) * (0.5 + 0.5 * ao) if drawn else amb + k['sun'] * lit)[
                :, None
            ]
        )
        cos = np.abs((nn * dd).sum(1))
        mir = G[q] * (0.25 + 0.75 * (1 - cos) ** 3)
        up = dd - 2 * (dd * nn).sum(1)[:, None] * nn
        refl = sky * np.clip(0.55 + 0.6 * up[:, 2], 0.45, 1.05)[:, None]
        c = c * (1 - mir)[:, None] + refl * mir[:, None]
        c[back & own[q]] = (255, 0, 200)
        out[ok] = c
        return out, p

    X, Y = np.meshgrid(np.arange(w) + 0.5, np.arange(h) + 0.5)
    img, p = shot(X.ravel(), Y.ravel())
    img = img.reshape(h, w, 3)
    p = p.reshape(h, w)
    if aa:  # (only where neighbours differ are more rays sent)
        e = np.zeros((h, w), bool)
        d = np.abs(np.diff(img, axis=1)).max(2) > 5
        e[:, :-1] |= d
        e[:, 1:] |= d
        d = np.abs(np.diff(img, axis=0)).max(2) > 5
        e[:-1] |= d
        e[1:] |= d
        yy, xx = np.nonzero(e)
        acc = np.zeros((len(yy), 3))
        S = [
            (-0.375, -0.125),
            (-0.125, 0.375),
            (0.375, 0.125),
            (0.125, -0.375),
            (-0.3, 0.2),
            (0.3, -0.2),
            (0.2, 0.3),
            (-0.2, -0.3),
        ]
        if len(yy):
            for dx, dy in S:
                acc += np.clip(shot(xx + 0.5 + dx, yy + 0.5 + dy)[0], 0, 255)
            img[yy, xx] = acc / len(S)
    return np.clip(img, 0, 255).astype(np.uint8)
