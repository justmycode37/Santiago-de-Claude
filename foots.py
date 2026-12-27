# The land before every front's wall and before the walls beside the ways in, and over the tubes: foots.py <part> <parts>
import sys,math,pathlib,gzip; sys.path.insert(0,'ios/scripts'); import numpy as np, tunnel_file as T, swiss_mesh as M, swiss_land as W
real=gzip.decompress
def loose(d):
    try: return real(d)
    except gzip.BadGzipFile: return d
M.gzip.decompress=loose
c,n=T.read(pathlib.Path('ios/Santiago/Resources/Data/Map/tunnels.bin').read_bytes()); F=n[0]; Z=int(sys.argv[3]) if len(sys.argv)>3 else 18
lon,lat=c['lon']/4e6,c['lat']/4e6; turn=np.radians(c['turn']/100); ri=np.column_stack([np.cos(turn),np.sin(turn)]); inw=np.column_stack([-ri[:,1],ri[:,0]])
part,parts=int(sys.argv[1]),int(sys.argv[2]); own=np.zeros(F,bool); own[np.argsort(c['lon'],kind='stable')[F*part//parts:F*(part+1)//parts]]=True
of=np.repeat(np.arange(F),c['parts']&3); w=np.column_stack([c['wingAt'].reshape(-1,4)])/100
hof=np.repeat(np.arange(F),c['parts']>>2); many=c['many']>>3; way=T.summed(np.column_stack([c['way'].reshape(-1,2),c['wayUp']]),many)/100; first=np.concatenate([[0],np.cumsum(many)])
A=[]; P=[]   # kind, thing, along, beside -> front, x, y
def put(k,i,f,u,v,p): A.append((k,i,f,u,v)); P.append(p)
S=[-.05,-.25,-.5,-.75,-1,-1.5,-2,-3,-4.5,-6,1.0]
for f in np.flatnonzero(own):
    for t in np.arange(-c['left'][f]/100+.05,c['right'][f]/100,.5):
        for s in S: put(0,f,f,t,s,ri[f]*t+inw[f]*s)
D=[.05,.25,.5,.75,1,1.5,2,3,-1.0]
for i in np.flatnonzero(own[of]):
    a,b=w[i,:2],w[i,2:]; l=np.hypot(*(b-a)); d=(b-a)/l; m=np.array([d[1],-d[0]]); j=np.flatnonzero(hof==of[i])
    mid=np.mean([way[first[k],:2] for k in j],0)
    if (mid-a)@m<0: m=-m
    for u in np.arange(.25,l,.5):
        for v in D: put(1,i,of[i],u,v,a+d*u+m*v)
O=[0,.3,.8,1.5,2.5,4,6,9]
for h in np.flatnonzero(own[hof]&(c['earth']>0)):
    f=hof[h]; q=way[first[h]:first[h+1]]; run=np.concatenate([[0],np.cumsum(np.hypot(*np.diff(q[:,:2],axis=0).T))]); half=c['wide'][h]/200
    for u in np.arange(.65,min(run[-1]+8,c['earth'][h]/10+9),1.0):
        k=min(max(int(np.searchsorted(run,u))-1,0),len(q)-2); d=q[k+1,:2]-q[k,:2]; d=d/np.hypot(*d); p=q[k,:2]+d*(u-run[k]); m=np.array([d[1],-d[0]])
        for o in O:
            for g in ((1,-1) if o else (1,)): put(2,h,f,u,g*(half+o) if o else 0,p+m*g*(half+o if o else 0))
A=np.array(A); P=np.array(P); f=A[:,2].astype(int); k=111320.0; x=lon[f]+P[:,0]/(40075016.686/360*np.cos(np.radians(lat[f]))); y=lat[f]+P[:,1]/(40075016.686/360)
print(len(A),'places',own.sum(),'fronts',flush=True)
H=M.heights(np.column_stack(W.metres(x,y)),z=Z,workers=8); pathlib.Path('out').mkdir(exist_ok=True); np.savez_compressed(f'out/foots-{part}.npz',A=A.astype(np.float32),H=H-c['z'][f]/100); print('without land',np.isnan(H).sum())
