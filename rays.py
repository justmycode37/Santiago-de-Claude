# Which triangle is seen at each pixel of a picture 1206 x 2622: for each place an id picture and its triangles. (Runs on GitHub.)
import numpy as np, sys, math
from concurrent.futures import ProcessPoolExecutor
W,H,V=1206,2622,36.86989764584402
def one(line):
    name,lat,lon,zoom,tilt,bear=line.split(); lat,lon,zoom,tilt,bear=map(float,(lat,lon,zoom,tilt,bear)); tilt=min(tilt,60)
    L=np.fromfile(f'out/{name}-land.bin','<f4').reshape(-1,3,8).astype(float); U=np.fromfile(f'out/{name}-above.bin','<f4').reshape(-1,3,6).astype(float); F=np.fromfile(f'out/{name}-front.bin','<f4').reshape(-1,3,11).astype(float)
    F=F[(np.abs(F[:,:,:2]).max((1,2))<400)]
    # the land's height in the middle
    G=L[np.isin(L[:,0,6],(0,1))]; A,B,C=(G[:,i,:2] for i in range(3)); cr=lambda a,b:a[:,0]*b[:,1]-a[:,1]*b[:,0]
    d=cr(B-A,C-A); u=cr(-A,C-A)/np.where(d==0,1,d); v=cr(B-A,-A)/np.where(d==0,1,d); i=np.flatnonzero((d!=0)&(u>=0)&(v>=0)&(u+v<=1))
    z0=max([G[k,0,2]*(1-u[k]-v[k])+G[k,1,2]*u[k]+G[k,2,2]*v[k] for k in i] or [G[np.abs(G[:,:,:2]).sum((1,2)).argmin(),0,2]]); print(name,len(G),len(i),G[:,:,:2].min((0,1)),G[:,:,:2].max((0,1)),z0)
    near=L[(np.abs(L[:,:,:2]).max((1,2))<80)].astype('f4')
    U=U[np.isin(L[:,0,6],(0,2))]; L=L[np.isin(L[:,0,6],(0,2))]
    ppm=512*2**zoom/(40075016.686*math.cos(math.radians(lat))); away=H/3/2/math.tan(math.radians(V/2))/ppm
    p,b=math.radians(tilt),math.radians(bear); fwd=np.array([math.sin(p)*math.sin(b),math.sin(p)*math.cos(b),-math.cos(p)]); right=np.array([math.cos(b),-math.sin(b),0]); up=np.cross(right,fwd)
    eye=np.array([0,0,z0])-fwd*away; foc=H/2/math.tan(math.radians(V/2))
    T=np.concatenate([L[:,:,:3],F[:,:,:3]]); own=np.concatenate([np.zeros(len(L)),np.ones(len(F))]); q=T-eye; w=q@fwd
    n=np.cross(T[:,1]-T[:,0],T[:,2]-T[:,0]); lin=(F[:,0,6].astype(int)&15)==10; hid=np.zeros(len(T),bool); far=np.linalg.norm(q,axis=2)
    hid[len(L):][lin]=((0.05*far[len(L):]-(F[:,:,8:11]*q[len(L):]).sum(2)).max(1)<0)[lin]
    sx=W/2+(q@right)/w*foc; sy=H/2-(q@up)/w*foc; ok=(w.min(1)>.5)&~hid
    ids=np.full((H,W),-1,np.int32); Z=np.zeros((H,W)); 
    iz=1/w*(1+own[:,None]*0.7/np.maximum(far,10))
    for k in np.flatnonzero(ok):
        x,y=sx[k],sy[k]; x0,x1=max(0,int(x.min())),min(W-1,int(x.max())+1); y0,y1=max(0,int(y.min())),min(H-1,int(y.max())+1)
        if x0>x1 or y0>y1: continue
        d=(x[1]-x[0])*(y[2]-y[0])-(x[2]-x[0])*(y[1]-y[0])
        if abs(d)<1e-9: continue
        X,Y=np.meshgrid(np.arange(x0,x1+1)+.5,np.arange(y0,y1+1)+.5); u=((X-x[0])*(y[2]-y[0])-(x[2]-x[0])*(Y-y[0]))/d; v=((x[1]-x[0])*(Y-y[0])-(X-x[0])*(y[1]-y[0]))/d
        z=iz[k,0]*(1-u-v)+iz[k,1]*u+iz[k,2]*v; m=(u>=0)&(v>=0)&(u+v<=1)&(z>Z[y0:y1+1,x0:x1+1])
        Z[y0:y1+1,x0:x1+1][m]=z[m]; ids[y0:y1+1,x0:x1+1][m]=k
    seen=np.unique(ids); seen=seen[seen>=0]; to=np.full(len(T)+1,-1,np.int32); to[seen]=np.arange(len(seen))
    np.savez_compressed(f'out/{name}.npz',near=near,frontnear=F[np.abs(F[:,:,:2]).max((1,2))<80].astype('f4'),ids=to[ids],land=L[seen[seen<len(L)]],above=U[seen[seen<len(L)]],front=F[seen[seen>=len(L)]-len(L)],eye=eye,fwd=fwd,right=right,up=up,foc=foc,z0=z0)
    return f'{name}: ground {z0:.2f}, away {away:.1f} m, {len(seen)} triangles seen, nothing at {(ids<0).mean():.4f}'
if __name__=='__main__':
    with ProcessPoolExecutor() as p:
        for r in p.map(one,[l for l in open('data/places.txt').read().split('\n') if l]): print(r)
