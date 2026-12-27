# prepare.py: the app's own sources and tests into this package, without what needs a Mac
import pathlib,re,shutil,sys
ios=pathlib.Path('../ios'); m=ios/'Santiago/World/Model'; out=pathlib.Path('Sources/Santiago')
for f in list(m.glob('Bridge*.swift'))+[m/f'{n}.swift' for n in 'LandCut LandGrid LandMesh LocalFrame QuantizedMesh TileBlob TunnelCuts TunnelFile TunnelFloors TunnelGround TunnelMesh'.split()]: shutil.copy(f,out/f.name)
part=(ios/'Santiago/World/Bridges/BridgePart.swift').read_text()
lines=[l for l in part.split('\n') if re.match(r'    (nonisolated )?static let (laid|near|veil)\b',l)]; away=re.search(r'\n    (?:nonisolated )?static func away\(.*?\n    \}\n',part,re.S) or re.search(r'\n    (?:nonisolated )?static func away\(.*',part)
(out/'BridgePart.swift').write_text('import Foundation\nimport simd\nnonisolated enum BridgePart {\n'+'\n'.join(lines)+(away.group(0) if away else '')+'\n}\n')
t=(ios/'SantiagoTests/BridgeTests.swift').read_text()
t=t.replace('import Metal\n','').replace('import os\n','')
# (a test, with what is written over it, up to the brace that closes it)
blocks=re.split(r'(?m)(?=^    (?:///|@Test|@MainActor))',t); keep=[]; gone=0; i=0
while i<len(blocks):
    j=i
    while blocks[j].lstrip().startswith('///') and j+1<len(blocks): j+=1
    b=''.join(blocks[i:j+1])
    if re.search(r'MTLCreate|WorldGPU|WorldContext',b): gone+=1; tail=b.rstrip().endswith('\n}'); b='}\n' if tail else ''
    keep.append(b); i=j+1
pathlib.Path('Tests/SantiagoTests/BridgeTests.swift').write_text(''.join(keep)); print('tests left out:',gone)
