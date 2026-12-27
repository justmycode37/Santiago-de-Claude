# prepare.py: the app's own sources and tests into this package, without what needs a Mac
import pathlib,re,shutil
ios=pathlib.Path('../ios'); m=ios/'Santiago/World/Model'; out=pathlib.Path('Sources/Santiago'); tests=pathlib.Path('Tests/SantiagoTests')
out.mkdir(parents=True,exist_ok=True); tests.mkdir(parents=True,exist_ok=True)
for n in 'LandCut LandGrid LandMesh LocalFrame QuantizedMesh TileBlob TunnelCuts TunnelFile TunnelFloors TunnelGround TunnelMesh ShoreFile TreeFile'.split(): shutil.copy(m/f'{n}.swift',out/f'{n}.swift')
for n in 'LandCutTests ShoreTests'.split():
    if (ios/f'SantiagoTests/{n}.swift').exists(): shutil.copy(ios/f'SantiagoTests/{n}.swift',tests/f'{n}.swift')
t=(ios/'SantiagoTests/LandTests.swift').read_text(); i=t.index('@MainActor struct LandTests'); j=t.index('    /// The phone keeps land tiles as they were decoded')
(tests/'LandTests.swift').write_text('import CoreLocation\nimport Foundation\nimport simd\nimport Testing\n@testable import Santiago\n'+t[i:j]+'}\n')
f=tests/'LandCutTests.swift'; t=f.read_text(); f.write_text(t[:t.index('    @Test func aLandmarksListCarriesTheCuts')]+'}\n')
f=tests/'ShoreTests.swift'; t=f.read_text(); i=t.index('    /// Another file of the quays: the tiles kept'); t=t[:i]+'}\n'
f.write_text(t.replace('ShoreIndex.app)','ShoreFile(Data(contentsOf: URL(fileURLWithPath: "data/shores.bin"))).map(ShoreIndex.init))').replace(' && file.fingerprint == ShoreFile.appFingerprint',''))
