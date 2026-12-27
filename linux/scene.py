# scene.py <places> <folder> <level>: what `Quays scene` wrote, before (left) and after (right), about as the land's shader paints it; by day and by night
import sys,math,pathlib; sys.path.insert(0,str(pathlib.Path(__file__).resolve().parents[1]/'ios/scripts'))
import numpy as np, shore_lines
from multiprocessing import Pool
from PIL import Image
from shapely import contains_xy, prepare
from shapely.ops import unary_union
from swiss_land import metres
from swiss_mesh import degrees
W,H,SS=640,560,2; P=[l.split() for l in open(sys.argv[1]) if l.strip()]; folder,level=sys.argv[2],sys.argv[3]
smooth=lambda a,b,x:(lambda t:t*t*(3-2*t))(np.clip((x-a)/(b-a),0,1))
def mask(p):
    """What is painted as water, 260 × 260 m, 10 cm a place, rows to the north"""
    E,N=map(float,metres(float(p[2]),float(p[1]))); s=shore_lines.Store(folder+'/vt'); g=np.arange(-130,130,.1)+.05; a,b=degrees(np.array([E-140,E+140]),np.array([N-140,N+140]))
    (x0,y1),(x1,y0)=shore_lines.tile(14,a[0],b[0]),shore_lines.tile(14,a[1],b[1])
    w=unary_union([q for x in range(x0,x1+1) for y in range(y0,y1+1) if (q:=shore_lines.painted(s.vector(14,x,y),x,y)) is not None]); prepare(w); X,Y=np.meshgrid(g,g)
    # (the map's north is not the survey's: a degree of it is a metre at the picture's edge)
    la,lo=float(p[1]),float(p[2]); k=2*math.pi/40075016.686/math.cos(math.radians(la)); lat=np.degrees(np.arctan(np.sinh(np.arcsinh(math.tan(math.radians(la)))+Y.ravel()*k))); X,Y=map(np.asarray,metres(lo+np.degrees(X.ravel()*k),lat))
    return contains_xy(w,X,Y).reshape(len(g),len(g)).astype(np.float32)
def shaded(ground,up,dark):
    sun=np.array([-.45,.54,.95]); sun/=np.linalg.norm(sun); steep=1-up[:,2:]; 
    if dark:
        side=(up[:,:2]@(sun[:2]/np.linalg.norm(sun[:2])))[:,None]; ice=np.clip((ground[:,2:]-ground[:,:1])*14-.2,0,1); lift=(1-np.exp(-(2.9*np.maximum(0,side+.12*np.linalg.norm(up[:,:2],axis=1,keepdims=True))+1.1*steep)))*(.18+.08*ice)
        tint=1+(ground/np.maximum(.02,ground@np.array([.3,.59,.11]))[:,None]-1)*.28; return ground*(1-.4*np.clip(-side*1.6,0,1))+lift*tint
    light=(up@sun)[:,None]-sun[2]; shade=np.clip(np.maximum(0,-light)*.95+steep*.42,0,1); glow=np.clip(light*1.6-steep*.5,0,1); ground=ground*(1-(.022+.028*smooth(0,.012,steep))); cold=np.array([.75,.755,.76])
    c=ground+(ground*cold-ground)*np.minimum(1,shade); return c+(1-c)*np.minimum(.85,glow*.8)
def draw(p,name,wet,dark,z0):
    a=np.fromfile(f'{folder}/{p[0]}-{level}-{name}.bin',np.float32).reshape(-1,3,6).astype(float); lat,zoom,tilt,turn=float(p[1]),float(p[3]),math.radians(float(p[4])),math.radians(float(p[5]))
    m=40075016.686*math.cos(math.radians(lat))/512/2**zoom; far=1.5*874*m; f=1.5*874*SS*W/402
    fwd=np.array([math.sin(turn)*math.sin(tilt),math.cos(turn)*math.sin(tilt),-math.cos(tilt)]); right=np.array([math.cos(turn),-math.sin(turn),0]); up=np.cross(right,fwd); eye=np.array([0,0,z0])-fwd*far
    q=a[:,:,:3]-eye; X,Y,Z=q@right,q@up,q@fwd; w,h=W*SS,H*SS; ok=(Z>1).all(1); a,X,Y,Z=a[ok],X[ok],Y[ok],Z[ok]; sx,sy=w/2+X/Z*f,h/2-Y/Z*f; ok=(sx.max(1)>0)&(sx.min(1)<w)&(sy.max(1)>0)&(sy.min(1)<h); a,sx,sy,Z=a[ok],sx[ok],sy[ok],Z[ok]
    deep=np.full((h,w),np.inf); who=np.full((h,w),-1,np.int32); one=np.zeros((h,w,2),np.float32)
    for t in range(len(a)):
        x,y,v=sx[t],sy[t],1/Z[t]; x0,x1,y0,y1=max(0,int(x.min())),min(w-1,int(x.max())+1),max(0,int(y.min())),min(h-1,int(y.max())+1); D=(x[1]-x[0])*(y[2]-y[0])-(x[2]-x[0])*(y[1]-y[0])
        if abs(D)<1e-9 or x1<x0 or y1<y0: continue
        gx,gy=np.arange(x0,x1+1)+.5-x[0],(np.arange(y0,y1+1)+.5-y[0])[:,None]; i=(gx*(y[2]-y[0])-(x[2]-x[0])*gy)/D; j=((x[1]-x[0])*gy-gx*(y[1]-y[0]))/D; o=1-i-j; z=1/(o*v[0]+i*v[1]+j*v[2]); s=deep[y0:y1+1,x0:x1+1]; see=(i>=-1e-9)&(j>=-1e-9)&(o>=-1e-9)&(z<s)
        if see.any(): s[see]=z[see]; who[y0:y1+1,x0:x1+1][see]=t; one[y0:y1+1,x0:x1+1][see]=np.stack([i*v[1]*z,j*v[2]*z],-1)[see]
    pic=np.full((h,w,3),21/255 if dark else 240/255); on=who>=0; T=a[who[on]]; k=one[on].astype(float); k=np.concatenate([1-k.sum(1,keepdims=True),k],1)[:,:,None]; v=(T*k).sum(1); at=v[:,:3]
    n=np.cross(T[:,1,:3]-T[:,0,:3],T[:,2,:3]-T[:,0,:3]); n/=np.linalg.norm(n,axis=1,keepdims=True)+1e-12; lean,part=v[:,3:5],v[:,5]; u=np.column_stack([lean,np.sqrt(np.maximum(0,1-(lean**2).sum(1)))])
    wall=1-smooth(.34,.72,u[:,2]); edge=np.where(part<=0,0,smooth(0,.6,part)*np.maximum(1-smooth(.8,.97,abs(n[:,2])),smooth(.8,1,part))); col=np.floor((at[:,:2]+130)*10).astype(int); isIn=((col>=0)&(col<wet.shape[0])).all(1); ga=np.where(isIn,wet[np.clip(col[:,1],0,2599),np.clip(col[:,0],0,2599)],0.)
    plain,water=(np.array([21,21,21.])/255,np.array([24,38,45.])/255) if dark else (np.array([248,248,248.])/255,np.array([217,231,237.])/255); ground=plain+(water-plain)*ga[:,None]
    wall=np.maximum(wall,edge*(1-ga)); ga=ga*(1-wall); rock=(np.array([.165,.168,.172])+plain)/2 if dark else plain; ground=ground+(rock-ground)*wall[:,None]; u=u+(np.array([0,0,1.])-u)*ga[:,None]; u/=np.linalg.norm(u,axis=1,keepdims=True); c=shaded(ground,u,dark)
    look=np.clip((eye-at)[:,2]/np.linalg.norm(eye-at,axis=1),0,1)[:,None]; sky=np.array([21,21,21.] if dark else [233,239,243.])/255; c=c+(sky-c)*ga[:,None]*(.35 if dark else .6)*(1-look)**3; pic[on]=c
    return Image.fromarray(np.uint8(np.clip(pic,0,1)*255)).resize((W,H),Image.LANCZOS)
def both(p):
    wet=mask(p); a=np.fromfile(f'{folder}/{p[0]}-{level}-after.bin',np.float32).reshape(-1,3,6); d=np.hypot(a[:,:,0].mean(1),a[:,:,1].mean(1)); z0=float(a[d.argmin(),:,2].mean())
    for dark in ([False,True] if level=='18' and p in P[:5] else [False]):
        im=Image.new('RGB',(2*W+8,H),(255,60,60))
        for i,n in enumerate(('before','after')): im.paste(draw(p,n,wet,dark,z0),(i*(W+8),0))
        im.save(f'{folder}/{p[0]}-{level}-{"dark" if dark else "light"}.png')
    return p[0]
if __name__=='__main__':
    with Pool(4) as pool:
        for n in pool.imap(both,P): print(n,flush=True)
