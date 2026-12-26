"""bridge_pictures.py id folder: views of a bridge by its own measures: s, o, metres over the deck, heading from the line, how far away, how high, field of view, look"""
import subprocess, sys
import numpy as np
from kit.bridge import Bridge
import make
V = {
 'teufelsbruecke': ['85.8,4.2,-2.5,-70,24,7,38,light', '79.9,-4.75,-2.5,60,20,8,38,light', '62,0,-6,-90,75,18,44,light', '62,0,-6,-90,75,18,44,dark', '85.8,4.2,-2.3,-45,11,0.6,50,light', '89,4.2,-1,-150,16,6,44,light'],
 'holzbruecke-saeckingen': ['0,0,1.5,8,15,3,42,light', '0,2,0.5,25,9,3,42,light', '46,3,1,-75,26,9,36,light', '46,3,1,-75,26,9,36,dark', '100,0,0,-90,130,60,40,light', '204.6,0,1.5,172,15,3,42,light'],
 'spreuerbruecke': ['18,0,1,10,16,5,42,light', '38,-2,1,75,34,20,40,light', '38,-2,1,75,34,20,40,dark', '70,2,1,-80,34,14,42,light', '55,0,0,90,80,50,40,light', '55,0,0,-90,80,50,40,light'],
}
i, out = sys.argv[1:3]; m = Bridge(i, getattr(make.module(i), 'AXIS', 0)); jobs = []
for n, v in enumerate(V.get(i, [])):
    *q, look = v.split(','); s, o, dz, head, dist, high, fov = map(float, q); p = np.array(m.line.P(s, o, m.z(s) + dz)); d = m.line.way(s); al = np.arctan2(d[1], d[0]) - np.radians(head); eye = p - np.array([np.cos(al), np.sin(al), 0]) * dist + [0, 0, high]
    t = lambda w: ','.join(f'{x:.2f}' for x in w); jobs.append(subprocess.Popen([sys.executable, 'picture.py', i, f'--eye={t(eye)}', f'--at={t(p)}', '--fov', str(fov), '--size', '1500x950', '--look', look, '--around', '--out', f'{out}/{i}-{n + 1}.png']))
for j in jobs: j.wait()
