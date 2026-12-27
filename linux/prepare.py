# prepare.py: the app's own sources and tests into this package, without what needs a Mac
import pathlib,re,shutil
ios=pathlib.Path('../ios'); m=ios/'Santiago/World/Model'; out=pathlib.Path('Sources/Santiago'); tests=pathlib.Path('Tests/SantiagoTests')
out.mkdir(parents=True,exist_ok=True); tests.mkdir(parents=True,exist_ok=True)
for n in 'LandCut LandGrid LandMesh LocalFrame QuantizedMesh TileBlob TunnelCuts TunnelFile TunnelFloors TunnelGround TunnelMesh ShoreFile TreeFile'.split(): shutil.copy(m/f'{n}.swift',out/f'{n}.swift')
# (and how a tile was written before the quays, to compare)
with open(out/'LandMesh.swift','a') as f: f.write('\n'+pathlib.Path('before.txt').read_text())
