# How much land the app raises over the tubes behind the step, with one file and with another: raised.py <part> <parts>
import sys,math,pathlib,gzip; sys.path.insert(0,'ios/scripts'); import numpy as np, tunnel_file as T, swiss_mesh as M, swiss_land as W
real=gzip.decompress
def loose(d):
    try: return real(d)
    except gzip.BadGzipFile: return d
M.gzip.decompress=loose
part,parts=int(sys.argv[1]),int(sys.argv[2]); pathlib.Path('out').mkdir(exist_ok=True)
for name in ('before','after'):
    c,n=T.read(pathlib.Path(name+'.bin').read_bytes()); F=n[0]; lon,lat=c['lon']/4e6,c['lat']/4e6
    hof=np.repeat(np.arange(F),c['parts']>>2); many=c['many']>>3; way=T.summed(np.column_stack([c['way'].reshape(-1,2),c['wayUp']]),many)/100; low=c['wayLow']/100; first=np.concatenate([[0],np.cumsum(many)])
    own=np.floor(lon*200).astype(int)%parts==part; A=[]; P=[]
    for h in np.flatnonzero(own[hof]&(c['earth']>30)):
        f=hof[h]; k=slice(first[h],first[h+1]); q=way[k]; run=np.concatenate([[0],np.cumsum(np.hypot(*np.diff(q[:,:2],axis=0).T))]); half=c['wide'][h]/200
        for u in np.arange(3,min(run[-1],c['earth'][h]/10)+.01,.5):
            i=min(max(int(np.searchsorted(run,u))-1,0),len(q)-2); d=(q[i+1,:2]-q[i,:2]); d=d/np.hypot(*d); p=q[i,:2]+d*(u-run[i]); m=np.array([d[1],-d[0]])
            top=np.interp(u,run,q[:,2])+c['high'][h]/100-np.interp(u,run,low[k])+.4
            for s in np.linspace(-1,1,9): A.append((h,f,u,s,top,half)); P.append(p+m*s*(half+.3))
    A=np.array(A).reshape(-1,6); P=np.array(P).reshape(-1,2); f=A[:,1].astype(int); k=111320.0
    x=lon[f]+P[:,0]/(40075016.686/360*np.cos(np.radians(lat[f]))); y=lat[f]+P[:,1]/(40075016.686/360)
    H=M.heights(np.column_stack(W.metres(x,y)),z=18,workers=8)-c['z'][f]/100
    np.savez_compressed(f'out/{name}-{part}.npz',A=A.astype(np.float32),H=H); print(name,len(A),'places, without land',np.isnan(H).sum(),flush=True)
