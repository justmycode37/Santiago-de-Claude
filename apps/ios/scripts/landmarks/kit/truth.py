"""What was measured, as fetch.py left it."""

import json
import numpy as np
from . import frame as fr


class Truth:
    def __init__(s, id):
        s.l = fr.landmark(id)
        s.d = fr.folder(id)
        s.frame = fr.frame(s.l)
        old = fr.stale(s.l)
        if old:
            raise SystemExit(
                f"{id}: {', '.join(old)} in {s.d} belong to another origin or radius than landmarks.json has. Run: fetch.py {id}"
            )

    def _npz(s, n):
        p = s.d / n
        return dict(np.load(p)) if p.exists() else None

    @property
    def points(s):
        return s._npz('points.npz')

    @property
    def ground(s):
        """The bare ground, as the app draws it: under a hollow building brought to `ground` in landmarks.json."""
        g = s._npz('ground.npz')
        hole, _ = fr.lowered_land(s.l)
        if g and hole:
            from shapely import Polygon, contains_xy

            h, w = g['z'].shape
            x, y = np.meshgrid(g['x0'] + np.arange(w) * g['step'], g['y0'] + np.arange(h) * g['step'])
            k = contains_xy(Polygon(hole['polygon']), x, y)
            g['z'] = np.where(k, np.clip(g['z'], hole.get('min', -np.inf), hole.get('max', np.inf)), g['z'])
        return g

    @property
    def surface(s):
        return s._npz('surface.npz')

    def buildings(s):
        d = s._npz('buildings.npz')
        return (
            (d['tris'], d['of'], json.loads((s.d / 'buildings.json').read_text()))
            if d
            else (np.zeros((0, 3, 3), np.float32), np.zeros(0, int), [])
        )

    def survey(s):
        """The triangles of the surveyed buildings the model stands for, and those of the others."""
        t, of, info = s.buildings()
        mine = [i for i, b in enumerate(info) if b['id'] in s.l.get('replaces', [])]
        k = np.isin(of, mine)
        return t[k], t[~k]

    def height(s, x, y, what='ground'):
        from scipy.ndimage import map_coordinates

        g = getattr(s, what)
        return map_coordinates(
            g['z'],
            [(np.atleast_1d(y) - g['y0']) / g['step'], (np.atleast_1d(x) - g['x0']) / g['step']],
            order=1,
            mode='nearest',
        )

    def land(s, every=4):
        from .ray import grid_mesh

        g = s.ground
        st = float(g['step'])
        T = grid_mesh(g['z'], g['x0'], g['y0'], st, every)
        hole, _ = fr.lowered_land(s.l)
        if not hole:
            return T
        p = np.array(hole['polygon'], float)
        big = st * every
        i0, j0 = (max(0, int((p[:, k].min() - float(g[a])) // big)) for k, a in ((0, 'x0'), (1, 'y0')))
        i1, j1 = (int((p[:, k].max() - float(g[a])) // big) + 1 for k, a in ((0, 'x0'), (1, 'y0')))
        x0, y0 = float(g['x0']) + i0 * big, float(g['y0']) + j0 * big
        x1, y1 = float(g['x0']) + i1 * big, float(g['y0']) + j1 * big
        c = T.mean(1)
        near = (
            (c[:, 0] > x0) & (c[:, 0] < x1) & (c[:, 1] > y0) & (c[:, 1] < y1)
        )  # (round the edge every step of the raster)
        return np.concatenate(
            [T[~near], grid_mesh(g['z'][j0 * every : j1 * every + 1, i0 * every : i1 * every + 1], x0, y0, st)]
        )
