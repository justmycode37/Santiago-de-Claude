import math,urllib.request,gzip,pathlib,sys
from concurrent.futures import ThreadPoolExecutor
out=pathlib.Path('data/tiles'); out.mkdir(parents=True,exist_ok=True)
import json
lj=json.load(urllib.request.urlopen(urllib.request.Request('https://3d.geo.admin.ch/ch.swisstopo.terrain.3d/v1/layer.json',headers={'User-Agent':'MapClient/1.0'})))
print(lj['tiles'],lj['version'],lj.get('scheme'),lj.get('maxzoom'))
t=lj['tiles'][0].replace('{version}',lj['version']); base='https://3d.geo.admin.ch/ch.swisstopo.terrain.3d/v1/'
def get(k):
    z,x,y=k; f=out/f'{z}-{x}-{y}.terrain'
    if f.exists(): return k,f.stat().st_size
    u=(t if t.startswith('http') else base+t).replace('{z}',str(z)).replace('{x}',str(x)).replace('{y}',str(y))
    try:
        r=urllib.request.urlopen(urllib.request.Request(u,headers={'User-Agent':'MapClient/1.0','Accept':'application/vnd.quantized-mesh,application/octet-stream;q=0.9'}),timeout=20); b=r.read()
        if b[:2]==b'\x1f\x8b': b=gzip.decompress(b)
        f.write_bytes(b); return k,len(b)
    except Exception as e: return k,str(e)
ks=[]
for la,lo in [tuple(map(float,l.split()[1:3])) for l in open('data/places.txt') if l.strip()]:
    for z in (18,17,16):
        n=2**z
        # (geographic or web mercator is told by layer.json's projection)
        if lj.get('projection','').endswith('3857'):
            x=int((lo+180)/360*n); y=int((1-math.asinh(math.tan(math.radians(la)))/math.pi)/2*n); y=n-1-y if lj.get('scheme')=='tms' else y
        else: x=int((lo+180)/180*n); y=int((la+90)/180*n)
        ks+=[(z,x+i,y+j) for i in (range(-3,4) if z>=17 else range(-2,3)) for j in range(-2,3)]
print(lj.get('projection'))
with ThreadPoolExecutor(8) as p:
    for r in p.map(get,ks): print(r)
