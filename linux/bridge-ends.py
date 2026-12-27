# bridge-ends.py: every end of a bridge's piece within 12 m of a wall: latitude, longitude, its number, the deck's height
import sys,pathlib; sys.path.insert(0,str(pathlib.Path(__file__).resolve().parents[1]/'ios/scripts'))
import numpy as np, shore_file, bridge_file
from scipy.spatial import cKDTree
b=bridge_file.read(pathlib.Path('../ios/Santiago/Resources/Data/Map/bridges.bin').read_bytes()); f=b['first'].astype(int); L=b['line']
ends=np.concatenate([L[f[:-1]],L[f[1:]-1]]); ids=[f'{i:08x}-{e}' for e in (0,1) for i in b['id'].tolist()]
k=np.array([76000.,111200.]); w=[]
for _,p in shore_file.read(pathlib.Path('data/shores.bin').read_bytes()):
    q=p[:,:2]/2e6*k
    for i in range(len(q)-1): w.append(q[i]+(q[i+1]-q[i])*np.linspace(0,1,2+int(np.hypot(*(q[i+1]-q[i]))/3))[:,None])
d,_=cKDTree(np.concatenate(w)).query(ends[:,:2]*k)
for i in np.flatnonzero(d<12): print(f'{ends[i,1]:.7f} {ends[i,0]:.7f} {ids[i]} {ends[i,2]:.2f}')
