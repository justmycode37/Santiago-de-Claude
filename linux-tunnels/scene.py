# scene.py <places> <folder> <level>: what `Quays scene` wrote, before (left) and after (right), about as the land's shader paints it; by day and by night
import sys,math,pathlib; sys.path.insert(0,str(pathlib.Path(__file__).resolve().parents[1]/'ios/scripts'))
import numpy as np, shore_lines
from multiprocessing import Pool
from PIL import Image
from shapely import contains_xy, prepare
from shapely.ops import unary_union
from swiss_land import metres
from swiss_mesh import degrees
import json,zlib,struct,shapely
KIND={1:(.80,.795,.78),2:(.52,.52,.52),3:(.93,.93,.93),4:(.72,.74,.76),5:(.45,.62,.70)}; NIGHT={1:(.17,.17,.17),2:(.36,.36,.36),3:(.15,.15,.153),4:(.30,.31,.32),5:(.25,.42,.50)}
def rails():
    d=zlib.decompress(pathlib.Path('../ios/Santiago/Resources/Data/Map/rails.bin').read_bytes()[12:],-15); at=8; col=[]
    for k in range(5):
        size,=struct.unpack('<I',d[at:at+4]); b=np.frombuffer(d,np.uint8,size,at+4); at+=4+size
        if k==1: col.append(b); continue
        e=np.flatnonzero(b<128); s=np.concatenate([[0],e[:-1]+1]); v=np.zeros(len(e),np.int64)
        for i in range(int((e-s).max())+1): on=s+i<=e; v[on]|=(b[s[on]+i]&127).astype(np.int64)<<7*i
        col.append(v>>1^-(v&1))
    q=np.column_stack([np.cumsum(col[2])/1e6,np.cumsum(col[3])/1e6,np.cumsum(col[4])/20]); return list(zip(col[1].tolist(),np.split(q,np.cumsum(col[0])[:-1])))
def more(p,land):
    """The tracks' beds at the survey's height, and houses as boxes: neither is in the land"""
    la,lo=float(p[1]),float(p[2]); k=40075016.686*math.cos(math.radians(la)); X=lambda lon:(np.asarray(lon)-lo)/360*k; Y=lambda lat:(np.arcsinh(np.tan(np.radians(lat)))-math.asinh(math.tan(math.radians(la))))/(2*math.pi)*k
    out=[]
    def quad(a,b,c,d,kind): out.extend([[*q,0,0,0,kind] for q in (a,b,c,a,c,d)])
    for kind,q in rails():
        if kind&10: continue
        x,y=X(q[:,0]),Y(q[:,1])
        if not ((abs(x)<150)&(abs(y)<150)).any(): continue
        w=np.column_stack([x,y,q[:,2]]); g=np.gradient(w[:,:2],axis=0); g/=np.hypot(*g.T)[:,None]+1e-9; r=np.column_stack([g[:,1],-g[:,0],0*g[:,0]])
        for i in range(len(w)-1):
            if max(abs(w[i][:2]).max(),abs(w[i+1][:2]).max())>400: continue
            for a,b,z,c in ((-1.75,1.75,-.16,1),(-.78,-.7,0,2),(.7,.78,0,2)): up=np.array([0,0,z]); quad(w[i]+r[i]*a+up,w[i]+r[i]*b+up,w[i+1]+r[i+1]*b+up,w[i+1]+r[i+1]*a+up,c)
    from scipy.spatial import cKDTree
    tree=cKDTree(land[:,:,:2].mean(1)); hs=land[:,:,2].mean(1); s=shore_lines.Store(folder+'/vt'); E,N=map(float,metres(lo,la)); a,b=degrees(np.array([E-140,E+140]),np.array([N-140,N+140])); (x0,y1),(x1,y0)=shore_lines.tile(14,a[0],b[0]),shore_lines.tile(14,a[1],b[1])
    for x in range(x0,x1+1):
        for y in range(y0,y1+1):
            f,e=shore_lines.layer(s.vector(14,x,y),'building',lambda t:t)
            for kind,rings,t in f:
                for ring in rings:
                    lon,lat=shore_lines.lonlat(14,x,y,e,ring); q=np.column_stack([X(lon),Y(lat)])
                    if kind!=3 or len(q)<3 or abs(q).max()>125: continue
                    g=hs[tree.query(q)[1]]; low,top=g.min()-2,np.median(g)+min(60,max(2.5,t.get('render_height',5)))
                    P=shapely.Polygon(q).buffer(0)
                    # (a house between the eye and the middle is left out, or there would be nothing to see)
                    c=np.array(P.centroid.coords[0]) if not P.is_empty else q.mean(0); look=math.radians(float(p[5])); far=c@[math.sin(look),math.cos(look)]; wide=abs(q@[math.cos(look),-math.sin(look)]).min()
                    if shapely.box(-14,-14,14,14).distance(P)>0 and (q@[math.sin(look),math.cos(look)]).min()<0 and far<4 and (wide<60): continue
                    for i in range(len(q)): u,v=q[i],q[(i+1)%len(q)]; quad([*u,low],[*v,low],[*v,top],[*u,top],3)
                    for T in shapely.get_parts(shapely.delaunay_triangles(P)):
                        if P.contains(T.centroid): out.extend([[*c,top,0,0,0,3] for c in shapely.get_coordinates(T)[:3]])
    # (the app's own platforms with their walls, and stairs over ground in another colour, to see whether a wall goes through one)
    import station_file
    for st in station_file.read(STANDS,(E-150,N-150,E+150,N+150)):
        for rings in st['platforms']:
            R=[]
            for r in rings: a,b=degrees(r[:,0],r[:,1]); R.append(np.column_stack([X(a),Y(b),r[:,2]]))
            if (np.hypot(*R[0][:,:2].T).min()>200): continue
            for r in R:
                for i in range(len(r)): u,v=r[i],r[(i+1)%len(r)]; quad(u-[0,0,1.5],v-[0,0,1.5],v,u,4)
            if len(R[0])<3: continue
            P=shapely.Polygon(R[0][:,:2],[q[:,:2] for q in R[1:]]).buffer(0); at=np.concatenate(R); tree2=cKDTree(at[:,:2])
            for T in shapely.get_parts(shapely.delaunay_triangles(P)):
                if P.contains(T.representative_point()): c=shapely.get_coordinates(T)[:3]; out.extend([[*q,at[tree2.query(q)[1],2],0,0,0,4] for q in c])
        for _,well,wide,q in st['flights']:
            if well: continue
            a,b=degrees(q[:,0],q[:,1]); w=np.column_stack([X(a),Y(b),q[:,2]])
            if np.hypot(*w[:,:2].T).min()>150: continue
            for u,v in zip(w,w[1:]):
                g=v[:2]-u[:2]; l=np.hypot(*g)
                if l<.05: continue
                r=np.array([g[1],-g[0],0])/l*wide/2; quad(u-r,u+r,v+r,v-r,5)
    return np.array(out,float).reshape(-1,3,7)
STANDS=pathlib.Path('../ios/Santiago/Resources/Stations/stations.bin').read_bytes(); W,H,SS=640,560,2; P=[l.split() for l in open(sys.argv[1]) if l.strip()]; folder,level=sys.argv[2],sys.argv[3]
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
def draw(p,name,wet,dark,z0,extra):
    a=np.fromfile(f'{folder}/{p[0]}-{level}-{name}.bin',np.float32).reshape(-1,3,6).astype(float); a=np.concatenate([np.concatenate([a,np.zeros((len(a),3,1))],2),extra]); lat,zoom,tilt,turn=float(p[1]),float(p[3]),math.radians(float(p[4])),math.radians(float(p[5]))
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
    n=np.cross(T[:,1,:3]-T[:,0,:3],T[:,2,:3]-T[:,0,:3]); n/=np.linalg.norm(n,axis=1,keepdims=True)+1e-12; kind=T[:,0,6].astype(int); n*=np.where(n[:,2:]<0,-1,1); n*=np.where((kind==3)&(abs(n[:,2])<.1)&((n*(eye-at)).sum(1)<0),-1,1)[:,None]; lean,part=np.where((kind>0)[:,None],n[:,:2],v[:,3:5]),v[:,5]; u=np.column_stack([lean,np.sqrt(np.maximum(0,1-(lean**2).sum(1)))])
    wall=np.where(kind>0,0,1-smooth(.34,.72,u[:,2])); edge=np.where(part<=0,0,smooth(0,.6,part)*np.maximum(1-smooth(.8,.97,abs(n[:,2])),smooth(.8,1,part))); col=np.floor((at[:,:2]+130)*10).astype(int); isIn=((col>=0)&(col<wet.shape[0])).all(1); ga=np.where(isIn&(kind==0),wet[np.clip(col[:,1],0,2599),np.clip(col[:,0],0,2599)],0.)
    plain,water=(np.array([21,21,21.])/255,np.array([24,38,45.])/255) if dark else (np.array([248,248,248.])/255,np.array([217,231,237.])/255); ground=plain+(water-plain)*ga[:,None]; ground=np.where((kind>0)[:,None],np.array([(0,0,0)]+[(NIGHT if dark else KIND)[i] for i in (1,2,3,4,5)])[kind],ground)
    wall=np.maximum(wall,edge*(1-ga)); ga=ga*(1-wall); rock=(np.array([.165,.168,.172])+plain)/2 if dark else plain; ground=ground+(rock-ground)*wall[:,None]; u=u+(np.array([0,0,1.])-u)*ga[:,None]; u/=np.linalg.norm(u,axis=1,keepdims=True); c=shaded(ground,u,dark)
    look=np.clip((eye-at)[:,2]/np.linalg.norm(eye-at,axis=1),0,1)[:,None]; sky=np.array([21,21,21.] if dark else [233,239,243.])/255; c=c+(sky-c)*ga[:,None]*(.35 if dark else .6)*(1-look)**3; pic[on]=c
    return Image.fromarray(np.uint8(np.clip(pic,0,1)*255)).resize((W,H),Image.LANCZOS)
def both(p):
    wet=mask(p); a=np.fromfile(f'{folder}/{p[0]}-{level}-after.bin',np.float32).reshape(-1,3,6); extra=more(p,a); d=np.hypot(a[:,:,0].mean(1),a[:,:,1].mean(1)); z0=float(a[d.argmin(),:,2].mean())
    for dark in ([False,True] if level=='18' and not sys.argv[1].startswith('stations') else [False]):
        im=Image.new('RGB',(2*W+8,H),(255,60,60))
        for i,n in enumerate(('before','after')): im.paste(draw(p,n,wet,dark,z0,extra),(i*(W+8),0))
        im.save(f'{folder}/{p[0]}-{level}-{"dark" if dark else "light"}.png')
    return p[0]
if __name__=='__main__':
    with Pool(4) as pool:
        for n in pool.imap(both,P): print(n,flush=True)
