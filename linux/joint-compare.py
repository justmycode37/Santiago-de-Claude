# joint-compare.py old.txt new.txt: jumps of the painted edges at the joints before and after, how many joints change, the ten that move most and ten at random
import sys,random,math,collections
S="./"; J={int(l.split()[0]):l.split()[1:] for l in open(S+"joints.txt")}
r=[{int(l.split()[0]):list(map(float,l.split()[1:])) for l in open(p)} for p in sys.argv[1:3]]; both=sorted(set(r[0])&set(r[1]))
print(len(J),"joints; measured on both meshes",len(both),"; only before",len(set(r[0])-set(r[1])),"; only after",len(set(r[1])-set(r[0])))
jump=lambda v: max(abs(v[0]-v[2]),abs(v[1]-v[3]))
for t in(.2,.5,1,2): print(f"  painted edge jumps by more than {t} m: before {sum(jump(r[0][n])>t for n in both)}, after {sum(jump(r[1][n])>t for n in both)}")
mv={n:max(abs(a-b) for a,b in zip(r[0][n],r[1][n])) for n in both}; print("  joints whose painted edge moves by more than 0.5 m:",sum(v>.5 for v in mv.values()),"; by more than 2 m:",sum(v>2 for v in mv.values()))
worse=[n for n in both if jump(r[1][n])>jump(r[0][n])+.3]; print("  jump larger than before by over 0.3 m:",len(worse)); 
def show(n): q=J[n]; return f"{q[0][:8]}, {q[1][:7]}  {q[5]}{'(slab)' if q[7]=='1' else ''} {q[6]}{'(slab)' if q[8]=='1' else ''}  jump {jump(r[0][n]):.1f} -> {jump(r[1][n]):.1f}, moves {mv[n]:.1f}"
for n in sorted(worse,key=lambda n:jump(r[0][n])-jump(r[1][n]))[:12]: print("    worse:",show(n))
left=sorted(both,key=lambda n:-jump(r[1][n]))[:12]; print("  largest jumps left:"); [print("   ",show(n)) for n in left]
most=[]; 
for n in sorted(both,key=lambda n:-mv[n]):
    if all(math.dist([float(x) for x in J[n][:2]],[float(x) for x in J[k][:2]])>.0006 for k in most): most.append(n)
    if len(most)==10: break
random.seed(26); some=random.sample([n for n in both if mv[n]>.5 and n not in most],10)
with open(S+"look-joints.txt","w") as o:
    for tag,l in(("most",most),("some",some)):
        print(" ",tag); 
        for k,n in enumerate(l):
            q=J[n]; print("   ",show(n)); d=(math.degrees(math.atan2(float(q[3]),float(q[4])))+20)%360; print(f"{tag}-{k:02d} light {float(q[0]):.6f},{float(q[1]):.6f},19.2,50,{d:.0f}",file=o)
