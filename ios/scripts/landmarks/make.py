#!/usr/bin/env python3
"""Builds a model: models/<id>.py → ios/Santiago/Resources/Landmarks/<id>.slm, and tells what is wrong with it.

  make.py <id> [<id> …] [--quick]   --quick: only the near level, no shade and no checks, for a first look (not for the app)
A model's script has build(b), called for each level of detail (b.lod 0, 1, 2) in the building's own frame (`axis` in landmarks.json)."""
import argparse, importlib.util, json, sys, time
import numpy as np
from kit import build, frame as fr, slm
from kit.materials import MATERIALS
from kit.ray import Scene
from kit.truth import Truth

BUDGET = (40000, 6000, 600)


def module(id):
    p = fr.HERE / 'models' / f'{id}.py'; s = importlib.util.spec_from_file_location('model_' + id.replace('-', '_'), p); m = importlib.util.module_from_spec(s); sys.path.insert(0, str(p.parent)); s.loader.exec_module(m); return m


def builder(id, lod):
    b = build.Builder(lod); m = module(id); a = fr.landmark(id).get('axis') or [0, 0, 0]
    with b.at(a[0], a[1], 0, turn=a[2]): m.build(b)
    return b


def flicker(L, thick=0.012):
    """Faces that lie in one plane and overlap: they would flicker. Returns {(part, part): square metres}, only where the colours differ."""
    T = L['tris'].astype(np.float64); n = np.cross(T[:, 1] - T[:, 0], T[:, 2] - T[:, 0]); area = np.linalg.norm(n, axis=1) / 2; n /= np.maximum(1e-12, 2 * area)[:, None]; rng = np.random.default_rng(1); k = np.clip((area * 4).astype(int), 1, 24); own = np.repeat(np.arange(len(T)), k)
    r, q = np.sqrt(rng.random(len(own))) * 0.9 + 0.05, rng.random(len(own)) * 0.9 + 0.05; A = T[own]; P = A[:, 0] * (1 - r)[:, None] + A[:, 1] * (r * (1 - q))[:, None] + A[:, 2] * (r * q)[:, None]
    p, t, _, _ = Scene(T).hit(P + n[own] * 0.03, -n[own]); bad = (p >= 0) & (p != own); same = np.zeros(len(own), bool); same[bad] = (np.abs((n[p[bad]] * n[own[bad]]).sum(1)) > 0.999) & (np.abs(t[bad] - 0.03) < thick) & ((L['mat'][p[bad]] != L['mat'][own[bad]]) | (np.abs(L['tone'][p[bad]] - L['tone'][own[bad]]) > 5)); out = {}
    for i in np.nonzero(same)[0]:
        key = tuple(sorted((f"{L['part'][own[i]]}:{MATERIALS[L['mat'][own[i]]].name}", f"{L['part'][p[i]]}:{MATERIALS[L['mat'][p[i]]].name}"))); e = out.setdefault(key, [0, None]); e[0] += area[own[i]] / k[own[i]]; e[1] = np.round(P[i], 1).tolist()
    return {a: v for a, v in sorted(out.items(), key=lambda x: -x[1][0]) if v[0] > 0.05}


def floating(b, ground):
    """Pieces that touch nothing on the way to the ground."""
    from scipy.sparse import coo_matrix; from scipy.sparse.csgraph import connected_components; from scipy.spatial import cKDTree
    T, _, M, _, Q = b.triangles(); V = np.unique(np.round(T.reshape(-1, 3) * 200).astype(np.int64), axis=0, return_inverse=True)[1].reshape(-1, 3); n = V.max() + 1
    c = connected_components(coo_matrix((np.ones(len(V) * 2), (np.r_[V[:, 0], V[:, 1]], np.r_[V[:, 1], V[:, 2]])), shape=(n, n)), directed=False)[1][V[:, 0]]
    area = np.linalg.norm(np.cross(T[:, 1] - T[:, 0], T[:, 2] - T[:, 0]), axis=1) / 2; k = np.clip((area / 0.02).astype(int), 3, 4000); own = np.repeat(np.arange(len(T)), k); rng = np.random.default_rng(2); r, q = np.sqrt(rng.random(len(own))), rng.random(len(own)); A = T[own]; P = np.concatenate([A[:, 0] * (1 - r)[:, None] + A[:, 1] * (r * (1 - q))[:, None] + A[:, 2] * (r * q)[:, None], T.reshape(-1, 3)]); C = np.r_[c[own], np.repeat(c, 3)]
    m = c.max() + 1; pairs = cKDTree(P); d, i = pairs.query(P, k=6, distance_upper_bound=0.24, workers=4); a = np.repeat(C, 6); j = i.ravel(); ok = j < len(P); e = np.unique(np.stack([a[ok], C[j[ok]]], 1), axis=0); g = connected_components(coo_matrix((np.ones(len(e)), (e[:, 0], e[:, 1])), shape=(m, m)), directed=False)[1]
    size = np.bincount(g[C], minlength=g.max() + 1); main = np.argmax(size); lost = {}
    for t in np.nonzero(g[c] != main)[0]: lost.setdefault(g[c[t]], []).append(t)
    return [(Q[t[0]], len(t), np.round(T[t].reshape(-1, 3).min(0), 1).tolist(), np.round(T[t].reshape(-1, 3).max(0), 1).tolist()) for t in lost.values()]


def inside_out(L, foot):
    """Faces whose back can be seen from outside, in square metres by part (wound the wrong way round, or a gap)."""
    from kit.render import Camera
    T = L['tris'].astype(np.float64); n = np.cross(T[:, 1] - T[:, 0], T[:, 2] - T[:, 0]); s = Scene(T); lo, hi = T.reshape(-1, 3).min(0), T.reshape(-1, 3).max(0); c = (lo + hi) / 2; size = float(np.linalg.norm(hi - lo)); N = 260; X, Y = np.meshgrid(np.arange(N) + .5, np.arange(N) + .5); out = {}
    for az in range(0, 360, 40):
        for el in (4, 40, 80):
            a, e = np.radians(az + el), np.radians(el); cam = Camera(c + size * np.array([np.sin(a) * np.cos(e), np.cos(a) * np.cos(e), np.sin(e)]), c, level=size); o, d = cam.rays(X.ravel(), Y.ravel(), N, N); p, t, _, _ = s.hit(o, d); k = np.nonzero(p >= 0)[0]; k = k[((n[p[k]] * d[k]).sum(1) > 0) & (o[k, 2] + d[k, 2] * t[k] > foot)]
            for i in k: q = out.setdefault(f"{L['part'][p[i]]}:{MATERIALS[L['mat'][p[i]]].name}", [0, None]); q[0] += (size / N) ** 2 / 27; q[1] = np.round(o[i] + d[i] * t[i], 1).tolist()
    return {a: v for a, v in sorted(out.items(), key=lambda x: -x[1][0]) if v[0] > 0.03}


def index():
    """The list the app reads: where each model stands, what it replaces, and the materials."""
    rows = []
    for l in fr.landmarks():
        p = fr.OUT / f"{l['id']}.slm"
        if not p.exists(): continue
        d = slm.HEAD.unpack_from(p.read_bytes()[:slm.HEAD.size]); rows.append({'id': l['id'], 'name': l['name'], 'place': l['place'], 'lat': l['lat'], 'lon': l['lon'], 'foot': round(d[5], 2), 'top': round(d[6], 2), 'reach': round(d[7], 1), 'bytes': p.stat().st_size, 'replaces': l.get('replaces', [])})
    mats = [{'name': m.name, 'light': m.light, 'dark': m.dark, 'satellite': m.satellite, 'gloss': m.gloss, 'course': m.course} for m in MATERIALS]
    (fr.OUT / 'landmarks.json').write_text('{"version": 1,\n"materials": [\n' + ',\n'.join(json.dumps(m) for m in mats) + '\n],\n"landmarks": [\n' + ',\n'.join(json.dumps(r, ensure_ascii=False) for r in rows) + '\n]}\n')


def make(id, quick=False, parts=False):
    t0 = time.time(); l = fr.landmark(id); t = Truth(id); land = t.land() if t.ground else None; levels, near = [], None
    for lod in ((0,) if quick else (0, 1, 2)):
        b = builder(id, lod); near = near or b
        if quick: T, N, M, S, Q = b.triangles(); L = dict(tris=T, normals=N, mat=M, tone=S, part=Q, shade=np.ones((len(T), 3)))
        else: L = slm.level(b, land, cull=True)
        if parts: n, c = np.unique([q.split('/')[0] for q in L['part']], return_counts=True); print('  ' + ', '.join(f'{a or "-"} {k}' for a, k in sorted(zip(n, c), key=lambda x: -x[1])))
        levels.append(L); made = sum(len(p[1]) for p in b.parts); print(f"  level {lod}: {len(L['tris']):6d} triangles ({made} before hidden ones went){'   OVER THE BUDGET of ' + str(BUDGET[lod]) if len(L['tris']) > BUDGET[lod] * 1.05 else ''}")
    ax = l.get('axis') or [0, 0, 0]; c_, s_ = np.cos(np.radians(ax[2])), np.sin(np.radians(ax[2])); mine = lambda p: [round(float((p[0] - ax[0]) * c_ + (p[1] - ax[1]) * s_), 1), round(float(-(p[0] - ax[0]) * s_ + (p[1] - ax[1]) * c_), 1), p[2]]
    foot = float(np.nanmin(t.height(*near.M[:2, 3])) if t.ground else levels[0]['tris'][..., 2].min())
    if quick: return levels[0]
    n, size = slm.write(fr.OUT / f'{id}.slm', l, levels, foot); index(); print(f'  {size / 1000:.0f} kB ({", ".join(f"{z / 1000:.0f}" for _, _, z in n)}), {time.time() - t0:.0f} s')
    for lod, L in enumerate(levels[:2]):
        f = flicker(L)
        for (a, c), (m2, at) in list(f.items())[:12]: print(f'  FLICKER level {lod}: {a} | {c}: {m2:.2f} m² near {mine(at)}')
        for a, (m2, at) in list(inside_out(L, foot).items())[:8]: print(f'  INSIDE OUT level {lod}: {a}: {m2:.2f} m² near {mine(at)}')
    for q in floating(near, land)[:12]: print('  FLOATS: %s, %d triangles, %s – %s' % (q[0], q[1], mine(q[2]), mine(q[3])))
    return levels[0]


if __name__ == '__main__':
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter); a.add_argument('ids', nargs='+'); a.add_argument('--quick', action='store_true'); a.add_argument('--parts', action='store_true', help='triangles by part'); a = a.parse_args()
    for i in a.ids: print(i); make(i, a.quick, a.parts)
