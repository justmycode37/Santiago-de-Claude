# scene.py <places> <folder> <name>: a plain picture of each scene the program `Scene` wrote; scene.py --around <places>: places round them, for land.py
import sys,math,pathlib
P=[l.split() for l in open(sys.argv[2] if sys.argv[1]=='--around' else sys.argv[1]) if l.strip()]
if sys.argv[1]=='--around':
    print(*[f'{float(p[1])+i*.0006:.6f} {float(p[2])+j*.0006:.6f}' for p in P for i in range(-2,3) for j in range(-3,4)]); sys.exit()
import numpy as np
from PIL import Image
W,H,SS=520,700,2
def draw(p,folder,name):
    a=np.fromfile(f'{folder}/{p[0]}.bin',np.float32).reshape(-1,3,11).astype(float); lat,zoom,tilt,turn=float(p[1]),float(p[3]),math.radians(float(p[4])),math.radians(float(p[5]))
    land=a[a[:,0,3]==0]; d=np.hypot(land[:,:,0].mean(1),land[:,:,1].mean(1)); z0=land[d.argmin(),:,2].mean()
    m=40075016.686*math.cos(math.radians(lat))/512/2**zoom; far=1.5*874*m; f=1.5*874*SS*W/402
    fwd=np.array([math.sin(turn)*math.sin(tilt),math.cos(turn)*math.sin(tilt),-math.cos(tilt)]); right=np.array([math.cos(turn),-math.sin(turn),0]); up=np.cross(right,fwd); eye=np.array([0,0,z0])-fwd*far
    q=a[:,:,:3]-eye; X,Y,Z=q@right,q@up,q@fwd; ok=(Z>1).all(1); a,X,Y,Z=a[ok],X[ok],Y[ok],Z[ok]; w,h=W*SS,H*SS; sx=w/2+X/Z*f; sy=h/2-Y/Z*f
    ok=(sx.max(1)>0)&(sx.min(1)<w)&(sy.max(1)>0)&(sy.min(1)<h); a,sx,sy,Z=a[ok],sx[ok],sy[ok],Z[ok]
    deep=np.full((h,w),np.inf); pic=np.full((h,w),245.); sun=np.array([-.4,.5,.77]); sun/=np.linalg.norm(sun)
    for t in np.argsort(a[:,0,3]==2,kind='stable'):
        x,y,v=sx[t],sy[t],1/Z[t]; x0,x1,y0,y1=max(0,int(x.min())),min(w-1,int(x.max())+1),max(0,int(y.min())),min(h-1,int(y.max())+1); D=(x[1]-x[0])*(y[2]-y[0])-(x[2]-x[0])*(y[1]-y[0])
        if abs(D)<1e-9 or x1<x0 or y1<y0: continue
        gx,gy=np.meshgrid(np.arange(x0,x1+1)+.5,np.arange(y0,y1+1)+.5); i=((gx-x[0])*(y[2]-y[0])-(x[2]-x[0])*(gy-y[0]))/D; j=((x[1]-x[0])*(gy-y[0])-(gx-x[0])*(y[1]-y[0]))/D; o=1-i-j; inside=(i>=0)&(j>=0)&(o>=0)
        if not inside.any(): continue
        iz=o*v[0]+i*v[1]+j*v[2]; z=1/iz; b=np.stack([o*v[0],i*v[1],j*v[2]])*z; kind=int(a[t,0,3]); s=deep[y0:y1+1,x0:x1+1]; see=inside&(z<s+(0.02 if kind==2 else 0)); 
        if not see.any(): continue
        c=a[t]; n=np.cross(c[1,:3]-c[0,:3],c[2,:3]-c[0,:3]); n=n/(np.linalg.norm(n)+1e-12); n=n if n@(eye-c[0,:3])>0 else -n; light=.62+.38*max(0,n@sun); steep=abs(n[2])
        col=np.full(z.shape,{0:205 if steep>.75 else 170,1:236 if steep>.75 else 190,2:250,3:200 if steep<.75 else 225,4:215 if steep>.75 else 165}[kind]*light/ .95); share=np.ones(z.shape)
        if kind in (1,2) and (int(c[0,10])&15) in (3,4,5,6) or kind==2 and 2<(int(c[0,10])&15)<7:
            beside=np.tensordot(c[:,7],b,1); edge=np.tensordot(c[:,8],b,1); line=np.abs(np.abs(beside)-edge)<np.maximum(.06,.6*z/f*SS); col=np.where(line&(steep>.75),150,col)
        if kind==2: share=np.clip(np.tensordot(c[:,9],b,1),0,1); 
        g=pic[y0:y1+1,x0:x1+1]; g[see]=(np.minimum(col,252)*share+g*(1-share))[see]; s[see]=np.where(kind==2,np.minimum(s,z),z)[see]
    Image.fromarray(np.uint8(np.clip(pic,0,255))).resize((W,H),Image.LANCZOS).save(f'{folder}/{p[0]}-{name}.png')
for p in P:
    try: draw(p,sys.argv[2],sys.argv[3]); print(p[0])
    except Exception as e: print(p[0],repr(e))
