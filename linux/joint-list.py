# joint-list.py > joints.txt: every joint of two roads: number, lat, lon, height, which way the first runs out, ids, whether each lies on a slab
s=open("kinks.py").read(); s=s[:s.index("H=lambda i")]; exec(compile(s,"k","exec"))
for n,(a,b) in enumerate(pairs):
    (g,d,_),(h,u,_)=E[a],E[b]; o=u-d; o=o/np.hypot(*o); print(n,"%.8f %.8f %.2f %.4f %.4f %08X %08X %d %d"%((g[1]+h[1])/2,(g[0]+h[0])/2,(g[2]+h[2])/2,o[0],o[1],f["id"][a[0]],f["id"][b[0]],on[a[0]],on[b[0]]))
