# tiles.py <folder> <level> walls <half a side in metres> | places <file>: fetches the land's tiles along the walls near some cities, or round some places; eight a second at most
import sys,math,pathlib; sys.path.insert(0,str(pathlib.Path(__file__).resolve().parents[1]/'ios/scripts'))
from concurrent.futures import ThreadPoolExecutor
import numpy as np, shore_file, shore_lines
C=[(47.0510,8.3085),(47.3680,8.5420),(46.2055,6.1480),(47.5600,7.5930),(46.9480,7.4530),(46.7570,7.6300),(47.1370,7.2400),(46.5060,6.6270),(46.0020,8.9500),(47.6950,8.6370),(46.6850,7.8600),(47.1670,8.5130),(46.9900,6.9320),(46.4320,6.9100),(47.3500,7.9040),(47.2070,7.5380),(46.1660,8.7990),(47.2260,8.8150),(46.4590,6.8430),(46.8040,7.1650)]
folder,z,what,arg=sys.argv[1],int(sys.argv[2]),sys.argv[3],sys.argv[4]; n=1<<z; keys=set()
at=lambda lon,lat:(int((lon+180)/180*n),int((lat+90)/180*n))
if what=='walls':
    r=float(arg)
    for _,p in shore_file.read(pathlib.Path('data/shores.bin').read_bytes()):
        lon,lat=p[:,0]/2e6,p[:,1]/2e6
        if not any(((abs(lat-a)*111200<r)&(abs(lon-o)*76000<r)).any() for a,o in C): continue
        for i in range(len(p)-1):
            for t in np.linspace(0,1,8): keys.add(at(lon[i]+(lon[i+1]-lon[i])*t,lat[i]+(lat[i+1]-lat[i])*t))
elif what=='places':
    for l in open(arg):
        x,y=at(float(l.split()[2]),float(l.split()[1])); keys|={(x+i,y+j) for i in range(-3,4) for j in range(-3,4)}
if what=='trees':
    # (the trees' own tiles, over a box of their own: `TreeGrid`)
    import urllib.request,time
    W,S,E,N=0.10395173048091878,0.799669540091651,0.18307746929678748,0.83441919811829; day=arg; keys=set()
    for _,p in shore_file.read(pathlib.Path('data/shores.bin').read_bytes()):
        lon,lat=p[:,0]/2e6,p[:,1]/2e6
        if any(((abs(lat-a)*111200<600)&(abs(lon-o)*76000<600)).any() for a,o in C): keys|={(int((math.radians(x)-W)/(E-W)*1024),int((math.radians(y)-S)/(N-S)*1024)) for x,y in zip(lon,lat)}
    pathlib.Path(folder).mkdir(exist_ok=True); size=0
    for x,y in sorted(keys):
        f=pathlib.Path(folder)/f'{x}-{y}'
        if f.exists(): continue
        try: d=urllib.request.urlopen(urllib.request.Request(f'https://3d.geo.admin.ch/ch.swisstopo.vegetation.3d/v1/{day}/10/{x}/{y}.i3dm',headers={'User-Agent':'MapClient/1.0'}),timeout=40).read()
        except OSError as e: d=b''
        import gzip
        f.write_bytes(gzip.decompress(d) if d[:2]==b'\x1f\x8b' else d); size+=len(d); time.sleep(.12)
    print(len(keys),'tiles of trees',size,'bytes'); sys.exit()
s=shore_lines.Store(folder)
with ThreadPoolExecutor(6) as e: r=list(e.map(lambda k:len(s.land(z,*k)),sorted(keys)))
print(len(keys),'tiles of level',z,'asked for',s.asked,'empty',sum(not x for x in r))
