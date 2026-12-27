# land.py <folder> <level> [lat lon ...]: fetches swisstopo's terrain tiles (or reads "x y" lines from stdin), unpacked, eight at a time
import sys,json,gzip,urllib.request,pathlib,concurrent.futures as cf
R="https://3d.geo.admin.ch/ch.swisstopo.terrain.3d/v1/"; H={"User-Agent":"MapClient/1.0","Accept":"application/vnd.quantized-mesh,application/octet-stream;q=0.9,*/*;q=0.1","Accept-Encoding":"gzip"}
def get(u):
    with urllib.request.urlopen(urllib.request.Request(u,headers=H),timeout=40) as r:
        d=r.read(); return gzip.decompress(d) if d[:2]==b"\x1f\x8b" else d
out=pathlib.Path(sys.argv[1]); z=int(sys.argv[2]); p=list(map(float,sys.argv[3:])); n=1<<z
keys={(int((lon+180)/180*n),int((lat+90)/180*n)) for lat,lon in zip(p[::2],p[1::2])} if p else {tuple(map(int,l.split())) for l in sys.stdin}
L=json.loads(get(R+"layer.json")); t=L["tiles"][0]; print(t,L.get("version"),L.get("maxzoom"))
def one(k):
    f=out/f"{z}-{k[0]}-{k[1]}.terrain"
    if f.exists(): return 0
    u=t.replace("{z}",str(z)).replace("{x}",str(k[0])).replace("{y}",str(k[1])).replace("{version}",str(L.get("version")))
    u=u if u.startswith("http") else R+u
    try: d=get(u)
    except Exception as e: return (k,repr(e)[:80])
    f.write_bytes(d); return len(d)
with cf.ThreadPoolExecutor(8) as e: r=list(e.map(one,sorted(keys)))
print(len(keys),"tiles",sum(x for x in r if isinstance(x,int)),"bytes; failed:",[x for x in r if not isinstance(x,int)][:5],sum(not isinstance(x,int) for x in r))
