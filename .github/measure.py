"""Measures for the models at work on, run beside the build: python measure.py id"""
import sys, json; sys.path.insert(0, '.')
import numpy as np, make
from kit.bridge import Bridge
from kit import frame as fr
id = sys.argv[1]
if id == 'viaduc-de-chillon':
    P = np.load(fr.folder(id) / 'points.npz')['xyz']; m0 = Bridge(id, 0)
    for w in (0, 1):
        q = m0 if w == 0 else m0.along(1); S, O = map(np.asarray, q.line.to(P[:, 0], P[:, 1])); Z = P[:, 2] - np.interp(S, q.line.s, q.line.p[:, 2]); near = (abs(O) < 11) & (abs(Z) < 2.6)
        for s in range(25, int(q.line.length), 50):
            k = near & (abs(S - s) < 25); o, z = O[k], Z[k]; row = []
            for side in (-1, 1):
                e = side * o; road = (e > 3) & (e < 8.9); 
                if road.sum() < 50: row.append('-'); continue
                a = np.polyfit(o[road], z[road], 1)
                for _ in range(6): g = road & (abs(z - np.polyval(a, o)) < 0.12); a = np.polyfit(o[g], z[g], 1) if g.sum() > 20 else a
                h = z - np.polyval(a, o); r = (e > 4.5) & (e < 9.5) & (h > 0.45) & (h < 1.25); edge = np.percentile(e[(abs(h) < 0.12) & (e < 9.5)], 99.7)
                row.append('rail %d at %.2f (%.2f…%.2f) high %.2f edge %.2f' % (r.sum(), np.median(o[r]), *np.percentile(o[r], [10, 90]), np.percentile(h[r], 97), side * edge) if r.sum() > 10 else 'no rail, edge %.2f' % (side * edge))
            print(w, s, ' | '.join(row))
