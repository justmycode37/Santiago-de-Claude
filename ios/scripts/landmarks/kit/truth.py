"""What was measured, as fetch.py left it."""
import json
import numpy as np
from . import frame as fr


class Truth:
    def __init__(s, id):
        s.l = fr.landmark(id); s.d = fr.folder(id); s.frame = fr.frame(s.l); old = fr.stale(s.l)
        if old: raise SystemExit(f"{id}: {', '.join(old)} in {s.d} belong to another origin or radius than landmarks.json has. Run: fetch.py {id}")

    def _npz(s, n):
        p = s.d / n
        return dict(np.load(p)) if p.exists() else None

    @property
    def points(s): return s._npz('points.npz')
    @property
    def ground(s): return s._npz('ground.npz')
    @property
    def surface(s): return s._npz('surface.npz')

    def buildings(s):
        d = s._npz('buildings.npz'); return (d['tris'], d['of'], json.loads((s.d / 'buildings.json').read_text())) if d else (np.zeros((0, 3, 3), np.float32), np.zeros(0, int), [])

    def survey(s):
        """The triangles of the surveyed buildings the model stands for, and those of the others."""
        t, of, info = s.buildings(); mine = [i for i, b in enumerate(info) if b['id'] in s.l.get('replaces', [])]; k = np.isin(of, mine); return t[k], t[~k]

    def height(s, x, y, what='ground'):
        from scipy.ndimage import map_coordinates
        g = getattr(s, what); return map_coordinates(g['z'], [(np.atleast_1d(y) - g['y0']) / g['step'], (np.atleast_1d(x) - g['x0']) / g['step']], order=1, mode='nearest')

    def land(s, every=4):
        from .ray import grid_mesh
        g = s.ground; return grid_mesh(g['z'], g['x0'], g['y0'], float(g['step']), every)
