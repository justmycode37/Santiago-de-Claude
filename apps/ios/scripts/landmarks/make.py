#!/usr/bin/env python3
"""Builds a model: models/<id>.py → apps/ios/Santiago/Resources/Landmarks/<id>.slm, and tells what is wrong with it.

  make.py <id> [<id> …] [--quick]   --quick: only the near level, no shade and no checks, for a first look (not for the app)
A model's script has build(b), called for each level of detail (b.lod 0, 1, 2) in the building's own frame (`axis` in landmarks.json)."""

import argparse, functools, importlib.util, json, sys, time
import numpy as np
from kit import build, frame as fr, slm
from kit.ends import ends, spans
from kit.materials import MATERIALS
from kit.ray import Eyes, Scene
from kit.truth import Truth

GREAT, BUDGET = (
    (40000, 6000, 600),
    (20000, 3000, 500),
)  # triangles by level: for those marked "great" in landmarks.json, and for the others
BRIDGE = (
    12000,
    4000,
    1200,
)  # for bridges: hundreds of metres long, and the app goes to a farther level by distance, not by size


def module(id):
    p = fr.HERE / 'models' / f'{id}.py'
    if not p.is_file():
        raise SystemExit(f'{p} is missing. See apps/ios/docs/landmarks.md to restore archived models.')
    s = importlib.util.spec_from_file_location('model_' + id.replace('-', '_'), p)
    m = importlib.util.module_from_spec(s)
    sys.path.insert(0, str(p.parent))
    s.loader.exec_module(m)
    return m


def builder(id, lod):
    b = build.Builder(lod)
    m = module(id)
    a = fr.landmark(id).get('axis') or [0, 0, 0]
    with b.at(a[0], a[1], 0, turn=a[2]):
        m.build(b)
    return b


def flicker(L, thick=0.012):
    """Faces that lie in one plane and overlap: they would flicker. Returns {(part, part): square metres}, only where the colours differ."""
    T = L['tris'].astype(np.float64)
    n = np.cross(T[:, 1] - T[:, 0], T[:, 2] - T[:, 0])
    area = np.linalg.norm(n, axis=1) / 2
    n /= np.maximum(1e-12, 2 * area)[:, None]
    rng = np.random.default_rng(1)
    k = np.clip((area * 4).astype(int), 1, 24)
    own = np.repeat(np.arange(len(T)), k)
    r, q = np.sqrt(rng.random(len(own))) * 0.9 + 0.05, rng.random(len(own)) * 0.9 + 0.05
    A = T[own]
    P = A[:, 0] * (1 - r)[:, None] + A[:, 1] * (r * (1 - q))[:, None] + A[:, 2] * (r * q)[:, None]
    p, t, _, _ = Scene(T).hit(P + n[own] * 0.03, -n[own])
    bad = (p >= 0) & (p != own)
    same = np.zeros(len(own), bool)
    same[bad] = (
        (np.abs((n[p[bad]] * n[own[bad]]).sum(1)) > 0.999)
        & (np.abs(t[bad] - 0.03) < thick)
        & ((L['mat'][p[bad]] != L['mat'][own[bad]]) | (np.abs(L['tone'][p[bad]] - L['tone'][own[bad]]) > 5))
    )
    out = {}
    for i in np.nonzero(same)[0]:
        key = tuple(
            sorted(
                (
                    f"{L['part'][own[i]]}:{MATERIALS[L['mat'][own[i]]].name}",
                    f"{L['part'][p[i]]}:{MATERIALS[L['mat'][p[i]]].name}",
                )
            )
        )
        e = out.setdefault(key, [0, None])
        e[0] += area[own[i]] / k[own[i]]
        e[1] = np.round(P[i], 1).tolist()
    return {a: v for a, v in sorted(out.items(), key=lambda x: -x[1][0]) if v[0] > 0.05}


def floating(b, ground):
    """Pieces that touch nothing on the way to the ground, and do not stand on it by themselves."""
    from scipy.sparse import coo_matrix
    from scipy.sparse.csgraph import connected_components
    from scipy.spatial import cKDTree

    T, _, M, _, Q = b.triangles()
    V = np.unique(np.round(T.reshape(-1, 3) * 200).astype(np.int64), axis=0, return_inverse=True)[1].reshape(-1, 3)
    n = V.max() + 1
    c = connected_components(
        coo_matrix((np.ones(len(V) * 2), (np.r_[V[:, 0], V[:, 1]], np.r_[V[:, 1], V[:, 2]])), shape=(n, n)),
        directed=False,
    )[1][V[:, 0]]
    area = np.linalg.norm(np.cross(T[:, 1] - T[:, 0], T[:, 2] - T[:, 0]), axis=1) / 2
    k = np.clip((area / 0.02).astype(int), 3, 4000)
    own = np.repeat(np.arange(len(T)), k)
    rng = np.random.default_rng(2)
    r, q = np.sqrt(rng.random(len(own))), rng.random(len(own))
    A = T[own]
    P = np.concatenate(
        [A[:, 0] * (1 - r)[:, None] + A[:, 1] * (r * (1 - q))[:, None] + A[:, 2] * (r * q)[:, None], T.reshape(-1, 3)]
    )
    C = np.r_[c[own], np.repeat(c, 3)]
    m = c.max() + 1
    pairs = cKDTree(P)
    d, i = pairs.query(P, k=6, distance_upper_bound=0.24, workers=4)
    a = np.repeat(C, 6)
    j = i.ravel()
    ok = j < len(P)
    e = np.unique(np.stack([a[ok], C[j[ok]]], 1), axis=0)
    g = connected_components(coo_matrix((np.ones(len(e)), (e[:, 0], e[:, 1])), shape=(m, m)), directed=False)[1]
    size = np.bincount(g[C], minlength=g.max() + 1)
    main = np.argmax(size)
    lost = {}
    for t in np.nonzero(g[c] != main)[0]:
        lost.setdefault(g[c[t]], []).append(t)
    if ground is not None and lost:
        soil = np.asarray(ground, float).reshape(-1, 3)
        near = cKDTree(soil[:, :2])

        def stands(t):
            v = T[t].reshape(-1, 3)
            v = v[np.argsort(v[:, 2])[:12]]
            return bool((v[:, 2] < soil[near.query(v[:, :2])[1], 2] + 0.15).any())

        lost = {k: t for k, t in lost.items() if not stands(t)}
    return [
        (
            Q[t[0]],
            len(t),
            np.round(T[t].reshape(-1, 3).min(0), 1).tolist(),
            np.round(T[t].reshape(-1, 3).max(0), 1).tolist(),
        )
        for t in lost.values()
    ]


def encased(T, n, scene, soil, P, share=0.4, most=8):
    """Which places lie in one of a model's bodies, also in one that is open below, or where another goes into it. Either that is what they see of its faces from behind, taken all round (1: closed on all sides, 0: outside);
    or on two opposite sides more faces are met from behind than from before; or on one, and on all others that or a hill (a wall in a slope ends where its land begins)."""
    if not len(P):
        return np.zeros(0, bool)

    def out(v):
        o, k, i = np.array(P, float), np.zeros(len(P), int), np.arange(len(P))
        d = np.array(v, float)
        for _ in range(most):
            if not len(i):
                break
            p, t, _, _ = scene.hit(o[i], np.tile(d, (len(i), 1)))
            i, p, t = i[p >= 0], p[p >= 0], t[p >= 0]
            k[i] += np.sign(n[p] @ d).astype(int)
            o[i] += d * (t + 1e-3)[:, None]
        return k > 0

    sides = [[1, 0, 0], [-1, 0, 0], [0, 1, 0], [0, -1, 0]]
    a = np.array([out(v) for v in sides])
    hill = np.array([soil.hit(P, np.tile(np.array(v, float), (len(P), 1)))[0] >= 0 for v in sides])
    within = a[0] & a[1] | a[2] & a[3] | (a | hill).all(0) & a.any(0)
    left = np.flatnonzero(~within)  # (the costly look all round only for the others)
    for i in range(0, len(left), 100):
        a, b, c = (T[None, :, k] - P[left[i : i + 100], None] for k in range(3))
        la, lb, lc = (np.sqrt((v * v).sum(2)) for v in (a, b, c))
        dot = lambda u, v: (u * v).sum(2)
        within[left[i : i + 100]] = (
            np.arctan2(dot(a, np.cross(b, c)), la * lb * lc + dot(a, b) * lc + dot(b, c) * la + dot(c, a) * lb).sum(1)
            / (2 * np.pi)
            > share
        )
    return within


def inside_out(L, foot, own=lambda p: p, step=0.2, land=None):
    """Faces whose back can be seen from outside (a gap, a missing face, or one wound the wrong way round): square metres, seen from 90
    sides; `land`: triangles of the ground nobody looks through (of a bridge, whose feet stand at many heights): from below one looks from 1.7 m over it, wherever that is. Returns the sum and the worst places [(m², part:material, where the face looks, where it is, from where it was seen, m² from the side that sees most of it)]."""
    from kit.ray import sphere

    T = L['tris'].astype(np.float64)
    n = np.cross(T[:, 1] - T[:, 0], T[:, 2] - T[:, 0])
    n /= np.maximum(1e-12, np.linalg.norm(n, axis=1))[:, None]
    s = Scene(T if land is None else np.concatenate([T, land]))
    W = L.get('whole', T).astype(np.float64)
    nw = np.cross(W[:, 1] - W[:, 0], W[:, 2] - W[:, 0])
    nw /= np.maximum(1e-12, np.linalg.norm(nw, axis=1))[:, None]
    body, soil, eyes = (Scene(W), Scene(land), Eyes(land)) if land is not None else (None, None, None)
    V = T.reshape(-1, 3)
    c = (V.min(0) + V.max(0)) / 2
    D = sphere(90)
    D = D[D[:, 2] > -0.45]
    found = {}

    def behind(o, d, far):
        """Which of the rays that begin at o and look along -d meet a face from behind: their beginnings, those faces, how far."""
        if d[2] < -0.02 and eyes:
            o = eyes.along(o, d, far)
        elif d[2] < -0.02:  # (from below: from somebody's eyes on the ground outside, not through the ground)
            o = o - d * ((o[:, 2] - foot - 1.7) / d[2])[:, None]
            o = o[s.hit(o, np.tile([0, 0, 1.0], (len(o), 1)))[0] < 0]
        if not len(o):
            return []
        p, t, _, _ = s.hit(o, np.broadcast_to(-d, o.shape))
        q = np.nonzero((p >= 0) & (p < len(T)) & ((land is not None) | (o[:, 2] - d[2] * t > foot + 0.3)))[0]
        q = q[n[p[q]] @ d < -1e-6]
        if land is not None:
            q = q[
                soil.hit(o[q] - d * t[q][:, None], np.tile([0, 0, 1.0], (len(q), 1)))[0] < 0
            ]  # (what lies in the ground, seen from beyond the ground's edge)
            q = q[
                ~encased(W, nw, body, soil, o[q])
            ]  # (nobody stands in a pier: asked of the whole, for the faces between two bodies are taken away as hidden)
        return [(p[i], o[i] - d * t[i]) for i in q]

    key = lambda i, at: (L['part'][i], int(L['mat'][i]), *np.round(n[i] * 2).astype(int), *np.round(at / 6).astype(int))
    for j, d in enumerate(D):
        x = np.cross([0, 0, 1], d)
        x /= np.linalg.norm(x)
        y = np.cross(d, x)
        u, v, w = (V - c) @ x, (V - c) @ y, (V - c) @ d
        k = max(step, float(np.sqrt(np.ptp(u) * np.ptp(v) / 1e6)))
        grid = lambda u0, u1, v0, v1, k: (
            lambda A, B: c + A.ravel()[:, None] * x + B.ravel()[:, None] * y + d * (w.max() + 1)
        )(*np.meshgrid(np.arange(u0 + k / 2, u1, k), np.arange(v0 + k / 2, v1, k)))
        mine = {}
        for i, at in behind(grid(u.min(), u.max(), v.min(), v.max(), k), d, float(np.ptp(w)) + 2):
            e = found.setdefault(key(i, at), [0, n[i], at, d, {}])
            e[0] += k * k / len(D)
            m = mine.setdefault(key(i, at), [0, []])
            m[0] += k * k
            m[1].append(((at - c) @ x, (at - c) @ y))
        for g, (m2, spots) in mine.items():
            if (
                k > 0.1 and m2 > 0.04 and land is not None
            ):  # (on a long bridge one ray stands for more than may be open at all: such a place is looked at once more, a ray every 5 cm)
                mid = np.mean(spots, 0)
                (a0, b0), (a1, b1) = (
                    np.minimum(np.min(spots, 0) - 2 * k, mid - 4),
                    np.maximum(np.max(spots, 0) + 2 * k, mid + 4),
                )
                m2 = 0.0025 * sum(
                    key(i, h)[:5] == g[:5] for i, h in behind(grid(a0, a1, b0, b1, 0.05), d, float(np.ptp(w)) + 2)
                )
            found[g][4][j] = m2
    rows = sorted(((e[0], f'{k[0]}:{MATERIALS[k[1]].name}', *e[1:]) for k, e in found.items()), key=lambda r: -r[0])
    side = lambda v: (
        'up'
        if v[2] > 0.7
        else 'down'
        if v[2] < -0.7
        else 'N NE E SE S SW W NW'.split()[int(round(np.degrees(np.arctan2(v[0], v[1])) / 45)) % 8]
    )
    return sum(r[0] for r in rows), [
        (
            a,
            b_,
            side(own(m) - own([0, 0, 0])),
            np.round(own(at), 1).tolist(),
            side(own(d) - own([0, 0, 0])),
            max(q.values()),
        )
        for a, b_, m, at, d, q in rows
    ]


def ground(l):
    """`ground` of a landmark as the app reads it: its polygon in longitude and latitude."""
    g, _ = fr.lowered_land(l)
    if not g:
        return {}
    lon, lat = fr.frame(l).to_lonlat(*np.array(g['polygon'], float).T)
    return {
        'ground': [
            {**{k: g[k] for k in ('max', 'min') if k in g}, 'polygon': np.round(np.stack([lon, lat], 1), 8).tolist()}
        ]
    }


def lowest(t, T):
    """The lowest land under a bridge, looked for along the edges of its triangles. (The land at its origin may lie far above its piers' feet; and one that spans a gorge is as tall as that is deep.)"""
    P = np.asarray(T, float)[..., :2]
    u = np.linspace(0, 1, 33)[:, None, None, None]
    Q = (P + (np.roll(P, -1, 1) - P) * u).reshape(-1, 2)
    return float(t.height(Q[:, 0], Q[:, 1]).min())


def index():
    """The list the app reads: where each model stands, what it replaces, and the materials. Only what passed check.py as it lies there is in it."""
    rows = []
    for l in fr.landmarks():
        p = fr.OUT / f"{l['id']}.slm"
        if not fr.passed(l['id']):
            continue
        d = slm.HEAD.unpack_from(p.read_bytes()[: slm.HEAD.size])
        rows.append(
            {
                'id': l['id'],
                'name': l['name'],
                'place': l['place'],
                'lat': l['lat'],
                'lon': l['lon'],
                'foot': round(d[5], 2),
                'top': round(d[6], 2),
                'reach': round(d[7], 1),
                'bytes': p.stat().st_size,
                'replaces': l.get('replaces', []),
                **({'rails': l['rails']} if 'rails' in l else {}),
                **ground(l),
                **({'bridge': True, 'ends': ends(l)} if spans(l) else {}),
            }
        )
    mats = [
        {
            'name': m.name,
            'light': m.light,
            'dark': m.dark,
            'satellite': m.satellite,
            'gloss': m.gloss,
            'course': m.course,
        }
        for m in MATERIALS
    ]
    (fr.OUT / 'landmarks.json').write_text(
        '{"version": 1,\n"materials": [\n'
        + ',\n'.join(json.dumps(m) for m in mats)
        + '\n],\n"landmarks": [\n'
        + ',\n'.join(json.dumps(r, ensure_ascii=False) for r in rows)
        + '\n]}\n'
    )


def make(id, quick=False, parts=False):
    t0 = time.time()
    l = fr.landmark(id)
    t = Truth(id)
    land = t.land() if t.ground else None
    levels, near = [], None
    most = BRIDGE if 'bridge' in l else GREAT if l.get('great') else BUDGET
    for lod in (0,) if quick else (0, 1, 2):
        b = builder(id, lod)
        near = near or b
        foot = float(np.nanmin(t.height(*near.M[:2, 3]))) if t.ground else None
        if quick:
            T, N, M, S, Q = b.triangles()
            L = dict(tris=T, normals=N, mat=M, tone=S, part=Q, shade=np.ones((len(T), 3)))
        else:
            L = slm.level(b, land, cull=True, foot=foot, stand=land if 'bridge' in l else None)
        if parts:
            n, c = np.unique([q.split('/')[0] for q in L['part']], return_counts=True)
            print('  ' + ', '.join(f'{a or "-"} {k}' for a, k in sorted(zip(n, c), key=lambda x: -x[1])))
        levels.append(L)
        made = sum(len(p[1]) for p in b.parts)
        print(
            f"  level {lod}: {len(L['tris']):6d} triangles ({made} before hidden ones went){'   OVER THE BUDGET of ' + str(most[lod]) if len(L['tris']) > most[lod] * 1.05 else ''}"
        )
    ax = l.get('axis') or [0, 0, 0]
    c_, s_ = np.cos(np.radians(ax[2])), np.sin(np.radians(ax[2]))
    mine = lambda p: np.array(
        [(p[0] - ax[0]) * c_ + (p[1] - ax[1]) * s_, -(p[0] - ax[0]) * s_ + (p[1] - ax[1]) * c_, p[2]]
    )
    if foot is None:
        foot = float(levels[0]['tris'][..., 2].min())
    if land is not None and 'bridge' in l:
        foot = lowest(t, near.triangles()[0])
    if quick:
        return levels[0]
    _, size = slm.write(fr.OUT / f'{id}.slm', l, levels, foot)
    index()
    print(f'  {size / 1000:.0f} kB, {time.time() - t0:.0f} s')
    bad = dict(budget=list(most), behind=[], hole=[], flicker=[], triangles=[len(L['tris']) for L in levels])
    for lod, L in enumerate(levels):
        f = flicker(L) if lod < 2 else {}  # (from far nothing flickers that much)
        for (a, c), (m2, at) in list(f.items())[:12]:
            print(f'  FLICKER level {lod}: {a} | {c}: {m2:.2f} m² near {np.round(mine(at), 1).tolist()}')
        m2, rows = inside_out(L, foot, mine, land=land, step=0.1) if l.get('bridge') else inside_out(L, foot, mine)
        hole = max([r[5] for r in rows], default=0.0)
        bad['hole'].append(round(hole, 3))
        print(f'  seen from behind, level {lod}: {m2:.2f} m²')
        bad['behind'].append(round(m2, 2))
        bad['flicker'].append(round(sum(v[0] for v in f.values()), 2))
        for a, what, looks, at, d, one in sorted(rows, key=lambda r: -r[5])[:12]:
            print(
                f'    INSIDE OUT {a:.2f} m² ({one:.2f} m² from one side): {what}, a face that looks {looks}, near {at}, seen from {d}'
            )
    loose = floating(near, land)
    bad['floats'] = len(loose)
    for q in loose[:12]:
        print(
            '  FLOATS: %s, %d triangles, %s – %s'
            % (q[0], q[1], np.round(mine(q[2]), 1).tolist(), np.round(mine(q[3]), 1).tolist())
        )
    bad['file'] = fr.digest(id)
    (t.d / 'make.json').write_text(json.dumps(bad))
    return levels[0]


if __name__ == '__main__':
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument('ids', nargs='+')
    a.add_argument('--quick', action='store_true')
    a.add_argument('--parts', action='store_true', help='triangles by part')
    a = a.parse_args()
    for i in a.ids:
        print(i)
        make(i, a.quick, a.parts)
