"""Rays against triangles on the CPU (Embree), for shade, pictures and checks."""
import math
import multiprocessing as mp
import numpy as np
from embreex import rtcore_scene
from embreex.mesh_construction import TriangleMesh


class Scene:
    def __init__(s, tris):
        s.tris = np.ascontiguousarray(tris, np.float32); s.n = len(tris); s.scene = rtcore_scene.EmbreeScene(); s.mesh = TriangleMesh(s.scene, s.tris)

    def _run(s, what, o, d):
        """In pieces, on a few processes when there are many rays (a Mac that others work on too: never more than four)."""
        global _now
        n, chunk = len(o), 1 << 19; o, d = np.asarray(o, np.float32), np.asarray(d, np.float32); _now = (s.scene, what, o, d, chunk)
        if n < 3 * chunk: return [_piece(i) for i in range(0, max(n, 1), chunk)]
        with mp.get_context('fork').Pool(4) as p: return p.map(_piece, range(0, n, chunk))

    def hit(s, o, d):
        """First hit of each ray: triangle (−1: none), distance, barycentric u and v."""
        r = s._run('hit', o, d); return tuple(np.concatenate([q[k] for q in r]) for k in range(4))

    def blocked(s, o, d): return np.concatenate(s._run('blocked', o, d))


def _piece(i):
    scene, what, o, d, chunk = _now; o, d = np.ascontiguousarray(o[i:i + chunk]), np.ascontiguousarray(d[i:i + chunk])
    if what == 'blocked': return scene.run(o, d, query='OCCLUDED') != -1
    r = scene.run(o, d, output=True); return tuple(np.array(r[k]) for k in ('primID', 'tfar', 'u', 'v'))


def sphere(n):
    """n directions spread evenly over the sphere."""
    i = np.arange(n) + 0.5; z = 1 - 2 * i / n; a = math.pi * (1 + 5 ** 0.5) * i; r = np.sqrt(1 - z * z)
    return np.stack([r * np.cos(a), r * np.sin(a), z], 1)


def grid_mesh(z, x0, y0, step, every=1):
    """A height raster as triangles (rows go north)."""
    z = z[::every, ::every]; step *= every; h, w = z.shape; X, Y = np.meshgrid(x0 + np.arange(w) * step, y0 + np.arange(h) * step); P = np.stack([X, Y, z], 2)
    a, b, c, d = P[:-1, :-1], P[:-1, 1:], P[1:, 1:], P[1:, :-1]; t = np.concatenate([np.stack([a, b, c], 2).reshape(-1, 3, 3), np.stack([a, c, d], 2).reshape(-1, 3, 3)])
    return t[np.isfinite(t).all((1, 2))]
