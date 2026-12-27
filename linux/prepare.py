# prepare.py: the app's own sources and tests into this package, without what needs a Mac
import pathlib,re,shutil,sys
ios=pathlib.Path('../ios'); m=ios/'Santiago/World/Model'; out=pathlib.Path('Sources/Santiago')
for f in list(m.glob('Bridge*.swift'))+[m/f'{n}.swift' for n in 'LandCut LandGrid LandMesh LocalFrame QuantizedMesh TileBlob TunnelCuts TunnelFile TunnelFloors TunnelGround TunnelMesh'.split()]: shutil.copy(f,out/f.name)
part=(ios/'Santiago/World/Bridges/BridgePart.swift').read_text()
lines=[l for l in part.split('\n') if re.match(r'    (nonisolated )?static let (laid|near|veil)\b',l)]; away=re.search(r'\n    (?:nonisolated )?static func away\(.*\}',part)
(out/'BridgePart.swift').write_text('import Foundation\nimport simd\nnonisolated enum BridgePart {\n'+'\n'.join(lines)+(away.group(0) if away else '')+'\n}\n')
t=(ios/'SantiagoTests/BridgeTests.swift').read_text()
t=t.replace('import Metal\n','').replace('import os\n','')
# (a test, with what is written over it, up to the brace that closes it)
blocks=re.split(r'(?m)(?=^    (?:///|@Test|@MainActor))',t); keep=[]; gone=0; i=0
while i<len(blocks):
    j=i
    while blocks[j].lstrip().startswith('///') and j+1<len(blocks): j+=1
    b=''.join(blocks[i:j+1])
    if re.search(r'MTLCreate|WorldGPU|WorldContext|BuildingMesh',b): gone+=1; tail=b.rstrip().endswith('\n}'); b='}\n' if tail else ''
    keep.append(b); i=j+1
text=''.join(keep); n=0
def parts(e):
    out=[]; deep=0; at=0; quote=False
    for i,c in enumerate(e):
        if c=='"': quote=not quote
        if quote: continue
        deep+=(c in '([{')-(c in ')]}')
        if c==',' and deep==0: out.append(e[at:i].strip()); at=i+1
    return out+[e[at:].strip()]
def apart(text):
    global n
    lines=[]
    for l in text.split('\n'):
        m=re.match(r'( +)(var all: \[\[UInt8\]\] = |all \+= )\[(.*)\]$',l)
        sums=re.match(r'( +)all \+= (columns\(.*\)) \+ \[(.*)\] \+ (columns\(.*\))$',l)
        if sums:
            for e in [sums[2]]+[f'[{p}]' for p in parts(sums[3])]+[sums[4]]: n+=1; lines+=[f'{sums[1]}let part{n}: [[UInt8]] = {e}',f'{sums[1]}all += part{n}']
        elif m and len(l)>140 and 'columns(' not in l:
            if m[2].startswith('var'): lines.append(m[1]+'var all: [[UInt8]] = []')
            for e in parts(m[3]): n+=1; lines+=[f'{m[1]}let part{n}: [UInt8] = {e}',f'{m[1]}all.append(part{n})']
        else: lines.append(l)
    return '\n'.join(lines)
text=apart(text)
old='at = SIMD2(Double(v.x), Double(v.y)) * (m.step * m.frame.metre), q = SIMD2(m.frame.x - frame.x + at.x, frame.y - m.frame.y + at.y) / frame.metre'
print('typed:',text.count(old))
text=text.replace(old,'one: Double = m.step * m.frame.metre, at: SIMD2<Double> = SIMD2<Double>(Double(v.x) * one, Double(v.y) * one), q: SIMD2<Double> = SIMD2<Double>((m.frame.x - frame.x + at.x) / frame.metre, (frame.y - m.frame.y + at.y) / frame.metre)')
pathlib.Path('Tests/SantiagoTests/BridgeTests.swift').write_text(text); print('tests left out:',gone)

# (the tunnels' tests make their files: only that)
h=(ios/'SantiagoTests/TunnelTests.swift').read_text(); h=h[:h.index('    // MARK: The file')].replace('import Metal\n','')+'}\n'
pathlib.Path('Tests/SantiagoTests/TunnelTests.swift').write_text(apart(h))

# (the head before knows of no landmarks in its index)
if 'modelled: Set<UInt64>' not in (out/'BridgeFile.swift').read_text(): (out/'Shim.swift').write_text('nonisolated extension BridgeIndex { init(_ f: BridgeFile, modelled: Set<UInt64>) { self.init(f) } }\n')
