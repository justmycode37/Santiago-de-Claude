# views.py <each.pickle> <out folder>: where to look at each station's walls (two views), and for four of them where a wall comes nearest to a platform, a stair, a track, and where it ends
import sys,pickle,pathlib,importlib.util; I=pathlib.Path(__file__).resolve().parents[1]/'ios/scripts'; sys.path[:0]=[str(I),str(I/'world-stations')]
import numpy as np, shapely, rail_walls, station_file, shore_walls, unicodedata; from scipy.spatial import cKDTree; from swiss_land import degrees
sp=importlib.util.spec_from_file_location('mw',I/'make-walls.py'); M=importlib.util.module_from_spec(sp); sp.loader.exec_module(M)
W=pickle.load(open(sys.argv[1],'rb')); O=pathlib.Path(sys.argv[2]); P=M.known(); D=M.STANDS.read_bytes(); R=[p for k,p in M.rails() if not k&(M.UNDER|M.TRAM)]; four=('Bern','Zürich HB','Lausanne','Luzern'); views,risk,rows=[],[],[]
ascii=lambda n:''.join(c for c in unicodedata.normalize('NFD',n).lower().split('/')[0] if c.isascii() and c.isalnum())
def look(name,p,go,aside=0,zoom=18.2,tilt=58):
    lon,lat=degrees(*p[:,None]); return f"{name} {float(lat[0]):.5f} {float(lon[0]):.5f} {zoom} {tilt} {(np.degrees(np.arctan2(go[0],go[1]))+aside)%360:.0f}"
for n in M.STATIONS:
    ws=[w for w in W if w['of']==n]
    if not ws: continue
    c=P[n]; s=[q for q in station_file.read(D,(c[0]-1600,c[1]-1600,c[0]+1600,c[1]+1600))]; tag=ascii(n)
    p=np.concatenate([w['p'] for w in ws]); go=np.concatenate([rail_walls.ways(w['p']) for w in ws]); high=np.concatenate([np.full(len(w['p']),w['tall']) for w in ws]); who=np.concatenate([np.full(len(w['p']),i) for i,w in enumerate(ws)])
    plates=[shapely.Polygon(q[0][:,:2],[h[:,:2] for h in q[1:]]) for t in s for q in t['platforms'] if len(q[0])>2]; plates=[g.buffer(0) for g in plates]; stairs=[shapely.LineString(q[:,:2]).buffer(w/2) for t in s for _,well,w,q in t['flights']]
    far=lambda g:shapely.distance(shapely.union_all(g),shapely.points(p)) if g else np.full(len(p),999.)
    a,b=far(plates),far(stairs); near=[q for q in R if (np.abs(q[:,:2]-c).max(1)<2500).any()]; t=cKDTree(np.concatenate([shore_walls.stations(q[:,:2],.5)[0] for q in near])).query(p)[0]
    big=max(ws,key=lambda w:w['long']*min(w['tall'],6)); m=len(big['p'])//2; g=rail_walls.ways(big['p'])[m]; views.append(look(tag+'-a',big['p'][m],g,45))
    k=int(np.minimum(a,b).argmin()); views.append(look(tag+'-b',p[k],go[k],-40))
    rows.append((n,len(ws),sum(w['long'] for w in ws),max(w['tall'] for w in ws),a.min(),b.min(),t.min()))
    if n in four:
        for what,d in (('platform',a),('stairs',b),('track',t)):
            took=[]
            for k in np.argsort(d):
                if len(took)==3: break
                if any(np.hypot(*(p[k]-p[j]))<60 for j in took): continue
                took.append(k); risk.append((look(f"{tag}-{what}{len(took)}",p[k],go[k],35 if len(took)%2 else -35),f"{d[k]:.1f} m from it, wall {high[k]:.1f} m high"))
        # (its ends that are nearest to a platform)
        e=[(min(a[np.flatnonzero(who==i)[j]] for j in (z,)),np.flatnonzero(who==i)[z]) for i in range(len(ws)) for z in (0,-1)]
        for j,(d,k) in enumerate(sorted(e)[:3]): risk.append((look(f"{tag}-end{j+1}",p[k],go[k],30),f"end of a wall {high[k]:.1f} m high, {d:.1f} m from a platform"))
(O/'stations.txt').write_text('\n'.join(views)+'\n'); (O/'risk.txt').write_text('\n'.join(v for v,_ in risk)+'\n'); (O/'risk-why.txt').write_text('\n'.join(f'{v}  {w}' for v,w in risk)+'\n')
(O/'numbers.txt').write_text('station | walls | m | highest, m | nearest platform, stair, track, m\n'+'\n'.join(f'{n} | {k} | {l:.0f} | {h:.1f} | {a:.1f}, {b:.1f}, {t:.1f}' for n,k,l,h,a,b,t in rows)+'\n'); print((O/'numbers.txt').read_text())
