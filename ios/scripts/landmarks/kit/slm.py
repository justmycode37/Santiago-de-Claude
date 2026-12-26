"""From triangles to a landmark's file: hidden faces out, shade baked, welded, quantised, packed. The format is in ios/docs/landmarks.md."""
import json, math, struct, uuid, zlib
import numpy as np
from .ray import Eyes, Scene, sphere, grid_mesh

MAGIC, VERSION = b'SLM1', 1
HEAD = struct.Struct('<4sHHdd ff f 3f f 3f 3f HH')  # magic, version, levels, lon, lat, foot, top, reach, middle, step, box, how many ids, 0
LEVEL = struct.Struct('<IIfIIII')  # vertices, indices, error, offset, packed, raw, bytes of an index
ERRORS = (0.03, 0.35, 1.5)


def visible(T, tick=None, foot=None, stand=None):
    """Which triangles can be seen from anywhere above or level with them; with the foot also by somebody standing in a court; with `stand`, triangles of the land, by whoever stands on that, also in a passage under it all."""
    s, eyes = Scene(T), None if stand is None else Eyes(stand).scene; n = len(T); nr = np.cross(T[:, 1] - T[:, 0], T[:, 2] - T[:, 0]); area = np.linalg.norm(nr, axis=1); nr /= area[:, None]; out = np.zeros(n, bool); rng = np.random.default_rng(3)
    D = sphere(200); D = D[D[:, 2] > -0.8]
    for k, dirs in ((3, 14), (6, 30), (16, 90)):
        left = np.nonzero(~out)[0]
        if not len(left): break
        r1, r2 = np.sqrt(rng.random((len(left), k))) * 0.96 + 0.02, rng.random((len(left), k)) * 0.96 + 0.02; A = T[left]
        P = A[:, None, 0] * (1 - r1)[..., None] + A[:, None, 1] * (r1 * (1 - r2))[..., None] + A[:, None, 2] * (r1 * r2)[..., None] + nr[left][:, None] * 0.004
        d = D[rng.integers(0, len(D), (len(left), k, dirs))]; dot = np.einsum('ikjc,ic->ikj', d, nr[left]); ok = dot > 0.05
        o = np.broadcast_to(P[:, :, None], d.shape)[ok]
        if eyes is None: free = ~s.blocked(o, d[ok])
        else:  # (or its ray comes by somebody's eyes before it meets anything; what it meets from behind is the body it goes through)
            q, far, _, _ = s.hit(o, d[ok]); e, near, _, _ = eyes.hit(o, d[ok]); free = (q < 0) | (e >= 0) & (near < far) & ((nr[q] * d[ok]).sum(1) < 0)
        own = np.broadcast_to(np.arange(len(left))[:, None, None], ok.shape)[ok]
        out[left[np.unique(own[free])]] = True
    return out | seen(T, s, foot=foot, stand=stand)


def seen(T, s, directions=90, step=0.16, foot=None, stand=None):
    """Which triangles the first ray meets, looking at the whole from all round: the big ones of which only a corner shows. With the foot, what is
    seen from below is seen from the eyes of somebody on the ground under the open sky (as make.inside_out looks), so that roofs over a court keep their undersides; with `stand`, triangles of the land, from wherever
    one can stand on that."""
    eyes = None if stand is None else Eyes(stand)
    out = np.zeros(len(T), bool); V = T.reshape(-1, 3); c = (V.min(0) + V.max(0)) / 2; D = sphere(directions); D = D[D[:, 2] > -0.45]; n = np.cross(T[:, 1] - T[:, 0], T[:, 2] - T[:, 0])
    for d in D:
        x = np.cross([0, 0, 1], d); x /= np.linalg.norm(x); y = np.cross(d, x); u, v, w = (V - c) @ x, (V - c) @ y, (V - c) @ d; k = max(step, math.sqrt((np.ptp(u) * np.ptp(v)) / 1e6)); U, W = np.meshgrid(np.arange(u.min(), u.max(), k), np.arange(v.min(), v.max(), k))
        o = c + U.ravel()[:, None] * x + W.ravel()[:, None] * y + d * (w.max() + 1); starts = [o]
        if eyes and d[2] < -0.02: starts.append(eyes.along(o, d, float(np.ptp(w)) + 2))
        elif foot is not None and d[2] < -0.02: e = o - d * ((o[:, 2] - foot - 1.7) / d[2])[:, None]; starts.append(e[s.hit(e, np.tile([0, 0, 1.0], (len(e), 1)))[0] < 0])
        for o in starts:
            if len(o): p = s.hit(o, np.broadcast_to(-d, o.shape))[0]; p = np.unique(p[p >= 0]); out[p[n[p] @ d > 0]] = True
    return out


def bends(comp, corner, ft, most=12.0):
    """Joins upright flat pieces that meet in a corner and look nearly the same way (at most `most` degrees apart): the facets of a bent wall
    become one piece. Returns the piece of each triangle, and which pieces are bent."""
    from scipy.sparse import coo_matrix; from scipy.sparse.csgraph import connected_components
    n = comp.max() + 1; look = np.zeros((n, 3)); np.add.at(look, comp, ft); look /= np.maximum(1e-9, np.linalg.norm(look, axis=1))[:, None]; up = np.abs(ft[:, 2]) < 0.02
    e = np.unique(np.stack([corner[up].ravel(), np.repeat(comp[up], 3)], 1), axis=0); a, b = [], []
    for k in range(1, 13): same = e[k:, 0] == e[:-k, 0]; a.append(e[:-k, 1][same]); b.append(e[k:, 1][same])  # (no more pieces than that meet in a corner)
    a, b = np.concatenate(a), np.concatenate(b); d = (look[a] * look[b]).sum(1); k = d > np.cos(np.radians(most)); a, b, d = a[k], b[k], d[k]
    new = connected_components(coo_matrix((np.ones(len(a)), (a, b)), shape=(n, n)), directed=False)[1]; bent = np.zeros(new.max() + 1, bool); bent[new[a[d < np.cos(np.radians(1.0))]]] = True
    return new[comp], bent


def shade(T, N, ground=None, rays=64):
    """How open to the sky each corner is (0 … 1); what lies near counts more, the ground throws light back. One value for each point and
    direction, so faces side by side meet without a step; over a large flat face it is a soft gradient (its corners alone would leave streaks)."""
    P0 = T.reshape(-1, 3); Q = N.reshape(-1, 3); mid = np.repeat(T.mean(1), 3, 0); d = mid - P0; l = np.linalg.norm(d, axis=1); P = P0 + d * np.minimum(0.25, 0.5 / np.maximum(l, 1e-6))[:, None]
    cr = np.cross(T[:, 1] - T[:, 0], T[:, 2] - T[:, 0]); area = np.linalg.norm(cr, axis=1) / 2; ft = cr / np.maximum(1e-9, 2 * area)[:, None]; fn = np.repeat(ft, 3, 0)
    key = np.round(np.concatenate([P * 10, Q * 10], 1)).astype(np.int32); _, first, back = np.unique(key.view('V24').ravel(), return_index=True, return_inverse=True); back = back.ravel()
    g = 0 if ground is None else len(ground); s = Scene(T if ground is None else np.concatenate([ground, T])); S = sphere(rays * 2)

    def opened(p1, q1, f1):
        """How much of what a face could see from these points is sky; −1 where the point is inside something."""
        o = np.zeros(len(p1))
        for i in range(0, len(p1), 20000):
            p, q, f = p1[i:i + 20000], q1[i:i + 20000], f1[i:i + 20000]; w = q @ S.T; ok = (w > 0.03) & (f @ S.T > 0.0); a, b = np.nonzero(ok)
            prim, t, _, _ = s.hit(p[a] + f[a] * 0.01, S[b]); light = np.ones(len(a)); h = prim >= 0; land = h & (prim < g)
            light[h] = np.clip(t[h] / 12, 0, 1) ** 0.6; light[land] = 0.6 + 0.4 * np.clip(t[land] / 6, 0, 1) ** 0.7  # (a plain wall in the open is as light as an ordinary building's)
            ww = w[a, b]; den = np.maximum(1e-9, np.bincount(a, ww, len(p))); r = np.bincount(a, ww * light, len(p)) / den
            inside = h & ~land; inside[inside] = (cr[prim[inside] - g] * S[b[inside]]).sum(1) > 0; r[np.bincount(a, ww * inside, len(p)) / den > 0.5] = -1; o[i:i + 20000] = r
        return o
    open_ = opened(P[first], Q[first], fn[first]).clip(0)
    v = open_[back]; w = np.repeat(np.maximum(area, 1e-3), 3)
    k = np.round(np.concatenate([P0 * 50, Q * 10], 1)).astype(np.int32); _, corner = np.unique(k.view('V24').ravel(), return_inverse=True); corner = corner.ravel(); v = (np.bincount(corner, v * w) / np.bincount(corner, w))[corner]
    # large flat faces: a gradient of second order, from points spread over what is seen of them (their corners are often inside other parts)
    dist = (T.mean(1) * ft).sum(1); plane = np.round(np.concatenate([ft * 60, dist[:, None] * 20], 1)).astype(np.int32); _, pl = np.unique(np.ascontiguousarray(plane).view('V16').ravel(), return_inverse=True); pl = pl.ravel()
    from scipy.sparse import coo_matrix; from scipy.sparse.csgraph import connected_components
    c3 = corner.reshape(-1, 3); node = np.unique(np.stack([np.repeat(pl, 3), corner], 1), axis=0, return_inverse=True)[1].ravel().reshape(-1, 3); m = node.max() + 1
    comp = connected_components(coo_matrix((np.ones(2 * len(node)), (np.r_[node[:, 0], node[:, 1]], np.r_[node[:, 1], node[:, 2]])), shape=(m, m)), directed=False)[1][node[:, 0]]
    where = np.unique(np.ascontiguousarray(np.round(P0 * 50).astype(np.int32)).view('V12').ravel(), return_inverse=True)[1].reshape(-1, 3); comp, bent = bends(comp, where, ft)
    size = np.bincount(comp, area); count = np.bincount(comp); v = v.reshape(-1, 3); order = np.argsort(comp, kind='stable'); edges = np.r_[0, np.cumsum(count)]
    rng = np.random.default_rng(4); big = np.nonzero(size > 2)[0]; own, pts = [], []
    for c in big:
        i = order[edges[c]:edges[c + 1]]; k = int(np.clip(size[c] / 2, 16, 300)); t = i[rng.choice(len(i), k, p=area[i] / area[i].sum())]; r, q = np.sqrt(rng.random(k))[:, None], rng.random(k)[:, None]; A = T[t]; pts.append(A[:, 0] * (1 - r) + A[:, 1] * r * (1 - q) + A[:, 2] * r * q); own.append(t)
    if len(big): seen_ = np.split(opened(np.concatenate(pts), ft[np.concatenate(own)], ft[np.concatenate(own)]), np.cumsum([len(o) for o in own])[:-1])
    for c, X0, y0, t in zip(big, pts, seen_ if len(big) else [], own):
        i = order[edges[c]:edges[c + 1]]; ok = y0 >= 0
        if ok.sum() < 8: continue
        n = ft[i[0]]; x = np.cross([0, 0, 1.0] if abs(n[2]) < 0.9 else [1.0, 0, 0], n); x /= np.linalg.norm(x); y = np.cross(n, x); X0, y0, F0 = X0[ok], y0[ok], ft[t][ok]; m = X0.mean(0); la, lb = max(1, np.ptp(X0 @ x)), max(1, np.ptp(X0 @ y))
        def terms(X, F):
            b = np.clip((X - m) @ y / lb, -0.6, 0.6)
            if bent[c]: return np.stack([np.ones(len(X)), F[:, 0], F[:, 1], b, b * 0, b * 0], 1)  # (straight up the wall, or its uneven triangles would show; round it by where each facet looks)
            a = np.clip((X - m) @ x / la, -0.6, 0.6); return np.stack([np.ones_like(a), a, b, a * a, b * b, a * b], 1)
        lo, hi = np.percentile(y0, [10, 90]); q = np.linalg.lstsq(np.r_[terms(X0, F0), np.eye(6) * 0.3 * np.array([0, 1, 1, 1, 1, 1])], np.r_[y0, np.zeros(6)], rcond=None)[0]; v[i] = np.clip(terms(T[i].reshape(-1, 3), np.repeat(ft[i], 3, 0)) @ q, lo, hi).reshape(-1, 3)
    return np.clip(v / 0.86, 0, 1)  # (what misses only a little of the sky is as light as an ordinary building)


def level(b, ground=None, cull=True, foot=None, stand=None):
    """What a Builder made, ready to pack: corners, normals, materials, shade, tones, parts. foot: the height people stand at; stand: the land they stand on, of a bridge."""
    T, N, M, S, Q = b.triangles(); whole = T
    if cull: k = visible(T, foot=foot, stand=stand) | np.array([str(q).split('/')[0] == 'passage' for q in Q], bool) & (N[:, :, 2].min(1) > 0.5) & (b.lod < 2); T, N, M, S, Q = T[k], N[k], M[k], S[k], Q[k]  # (the floor of a `passage` stays, however dark it is there: one walks on it)
    if stand is not None and ground is not None: ground = ground - np.array([0, 0, 0.6])  # (at a bridge's ends the land lies as high as its deck, and would shade it as if it were buried)
    return dict(tris=T, normals=N, mat=M, tone=S, part=Q, shade=shade(T, N, ground), whole=whole)   # (whole: with the hidden faces, to tell what is inside a body)


def pack_level(L, middle, step):
    n = len(L['tris']); q = np.clip(np.round((L['tris'].reshape(-1, 3) - middle) / step), -32767, 32767).astype(np.int16); nr = np.clip(np.round(L['normals'].reshape(-1, 3) * 127), -127, 127).astype(np.int8)
    v = np.zeros((n * 3, 12), np.uint8); v[:, 0:6] = q.view(np.uint8).reshape(-1, 6); v[:, 6] = np.repeat(L['mat'], 3); v[:, 7] = np.round(L['shade'].ravel() * 63) * 255 / 63; v[:, 8:11] = nr.view(np.uint8); v[:, 11] = (np.repeat(np.clip(L['tone'], -100, 100), 3).astype(int) + 128).astype(np.uint8)
    _, first, back = np.unique(v.view('V12').ravel(), return_index=True, return_inverse=True); back = back.ravel()
    order = np.argsort(first, kind='stable'); rank = np.empty(len(first), int); rank[order] = np.arange(len(first)); V = v[first[order]]; I = rank[back].reshape(-1, 3); I = I[(I[:, 0] != I[:, 1]) & (I[:, 1] != I[:, 2]) & (I[:, 0] != I[:, 2])]
    size = 2 if len(V) < 65536 else 4; xyz = V[:, :6].copy().view('<i2').reshape(-1, 3).astype(np.int32); dx = np.diff(xyz, axis=0, prepend=0).astype(np.int16).view(np.uint8).reshape(-1, 6)
    planes = [dx[:, i] for i in range(6)] + [np.diff(V[:, i], prepend=np.uint8(0)).astype(np.uint8) for i in range(6, 12)]
    di = np.diff(I.ravel().astype(np.int64), prepend=0); zz = np.where(di >= 0, di * 2, -di * 2 - 1).astype('<u4').view(np.uint8).reshape(-1, 4); planes += [zz[:, i] for i in range(4)]
    raw = b''.join(p.tobytes() for p in planes); c = zlib.compressobj(9, zlib.DEFLATED, -15); return len(V), I.size, size, raw, c.compress(raw) + c.flush()


def write(path, l, levels, foot):
    allp = np.concatenate([L['tris'].reshape(-1, 3) for L in levels]); lo, hi = allp.min(0), allp.max(0); middle = (lo + hi) / 2; step = float((hi - lo).max() / 2 / 32700)
    ids = [uuid.UUID(i[3:]).bytes for i in l.get('replaces', [])]; head = HEAD.size + LEVEL.size * len(levels) + 16 * len(ids); off = head; rows, blobs, counts = [], [], []
    for L, e in zip(levels, ERRORS):
        nv, ni, size, raw, z = pack_level(L, middle, step); rows.append(LEVEL.pack(nv, ni, e, off, len(z), len(raw), size)); blobs.append(z); off += len(z); counts.append((ni // 3, nv, len(z)))
    data = HEAD.pack(MAGIC, VERSION, len(levels), l['lon'], l['lat'], foot, float(hi[2]), float(np.hypot(allp[:, 0], allp[:, 1]).max()), *middle, step, *lo, *hi, len(ids), 0) + b''.join(rows) + b''.join(ids) + b''.join(blobs)
    path.parent.mkdir(parents=True, exist_ok=True); path.write_bytes(data); return counts, len(data)


def read(path):
    """The file back as arrays (the same steps as the Swift reader)."""
    d = path.read_bytes(); h = HEAD.unpack_from(d, 0); assert h[0] == MAGIC and h[1] == VERSION; middle, step = np.array(h[8:11]), h[11]; out = []; at = HEAD.size
    for k in range(h[2]):
        nv, ni, err, off, pk, raw, size = LEVEL.unpack_from(d, at + k * LEVEL.size); a = np.frombuffer(zlib.decompress(d[off:off + pk], -15), np.uint8); assert len(a) == raw
        p = a[:nv * 12].reshape(12, nv); xyz = np.cumsum(p[:6].T.copy().view('<i2').reshape(-1, 3).astype(np.int64), 0).astype(np.int16); o = np.cumsum(p[6:].astype(np.int64), 1).astype(np.uint8)
        z = a[nv * 12:].reshape(4, ni).T.copy().view('<u4').ravel().astype(np.int64); I = np.cumsum(np.where(z & 1, -(z + 1) // 2, z // 2)).reshape(-1, 3)
        out.append(dict(tris=(xyz * step + middle)[I], normals=(o[2:5].T.astype(np.uint8).view(np.int8) / 127.0)[I], mat=o[0][I[:, 0]].astype(int), shade=(o[1] / 255.0)[I], tone=o[5][I[:, 0]].astype(int) - 128, error=err))
    ids = ['ID_' + str(uuid.UUID(bytes=d[at + h[2] * LEVEL.size + 16 * i:][:16])).upper() for i in range(h[18])]
    return dict(lon=h[3], lat=h[4], foot=h[5], top=h[6], reach=h[7], lo=np.array(h[12:15]), hi=np.array(h[15:18]), replaces=ids, levels=out)
