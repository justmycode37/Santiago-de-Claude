# how far the painted edges of two decks of one road miss each other where the one goes on in the other: as drawn today, and with road and rims evened out apart
import sys,math,collections,numpy as np
import os; W=os.environ["IOS"]; sys.path.insert(0,W+"/scripts"); import bridge_file
f=bridge_file.read(open(W+"/Santiago/Resources/Data/Map/bridges.bin","rb").read()); C=111320.
way=f["way"].astype(int); body=f["body"].astype(int); w=f["width"].astype(float); M=f["margins"].astype(float).copy(); on=body>=0; M[on]=np.minimum(M[on],.25); J=f["joined"].astype(int)
ends=collections.defaultdict(list); E={}
for i in np.flatnonzero((way>=2)&(way<=4)):
    l=f["line"][f["first"][i]:f["first"][i+1]]; cs=math.cos(math.radians(l[0,1])); p=(l-l[0])*[cs*C,C,1]; al=np.concatenate([[0],np.cumsum(np.hypot(*np.diff(p[:,:2],axis=0).T))])
    for e in(0,1):
        if not J[i]>>e&1: continue
        s=min(5,al[-1]); s=s if e==0 else al[-1]-s; a=p[0] if e==0 else p[-1]; d=np.array([np.interp(s,al,p[:,k]) for k in(0,1)])-a[:2]; n=np.hypot(*d)
        if n<.01: continue
        g=l[0] if e==0 else l[-1]; E[(i,e)]=(g,d/n,cs); ends[(round(g[1]*C/2),round(g[0]*C/2))].append((i,e))
def nxt(k,lim=-.35):
    g,d,cs=E[k]; best=None; kx,ky=round(g[1]*C/2),round(g[0]*C/2)
    for a in(-1,0,1):
        for b in(-1,0,1):
            for o in ends.get((kx+a,ky+b),()):
                if o[0]==k[0]: continue
                h,u,_=E[o]
                if math.hypot((h[0]-g[0])*cs*C,(h[1]-g[1])*C)>=1 or abs(h[2]-g[2])>1.2: continue
                c=float(d@u)
                if c<lim: best,lim=o,c
    return best
nx={k:nxt(k) for k in E}; pairs=[(k,o) for k,o in nx.items() if o and nx.get(o)==k and k<o]
H=lambda i: 0
