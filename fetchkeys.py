import urllib.request,gzip,pathlib,json,sys
from concurrent.futures import ThreadPoolExecutor
out=pathlib.Path('data/tiles'); out.mkdir(parents=True,exist_ok=True); H={'User-Agent':'MapClient/1.0','Accept':'application/vnd.quantized-mesh,application/octet-stream;q=0.9'}
base='https://3d.geo.admin.ch/ch.swisstopo.terrain.3d/v1/'; lj=json.load(urllib.request.urlopen(urllib.request.Request(base+'layer.json',headers=H))); t=lj['tiles'][0].replace('{version}',lj['version'])
def get(l):
    z,x,y=l.split(); u=(t if t.startswith('http') else base+t).replace('{z}',z).replace('{x}',x).replace('{y}',y)
    for i in range(3):
        try:
            b=urllib.request.urlopen(urllib.request.Request(u,headers=H),timeout=20).read(); b=gzip.decompress(b) if b[:3]==b'\x1f\x8b\x08' else b
            (out/f'{z}-{x}-{y}.terrain').write_bytes(b); return 1
        except gzip.BadGzipFile: (out/f'{z}-{x}-{y}.terrain').write_bytes(b); return 1
        except Exception as e: err=e
    print(l,err); return 0
ks=[l for l in open('data/need.txt').read().split('\n') if l.strip()]
with ThreadPoolExecutor(12) as p: print(sum(p.map(get,ks)),'of',len(ks),'tiles')
