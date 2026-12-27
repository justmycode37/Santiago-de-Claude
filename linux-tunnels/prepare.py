# prepare.py: the app's own land, tunnels and quays, and their tests, into this package (without what needs a Mac)
import pathlib,re,shutil
ios=pathlib.Path('../ios'); m=ios/'Santiago/World/Model'; out=pathlib.Path('Sources/Santiago'); tests=pathlib.Path('Tests/SantiagoTests')
for n in 'BridgeChains BridgeDeck BridgeEnds BridgeFile BridgeHills BridgeJoints BridgeLanes BridgeMesh BridgeModelEnds BridgeMouths BridgeStand LandCut LandGrid LandMesh LocalFrame QuantizedMesh TileBlob ShoreFile TunnelCuts TunnelFile TunnelFloors TunnelGround TunnelMesh'.split(): shutil.copy(next((ios/'Santiago').rglob(f'{n}.swift')),out/f'{n}.swift')
for n in 'tunnels shores bridges walls'.split(): shutil.copy(ios/f'Santiago/Resources/Data/Map/{n}.bin',f'data/{n}.bin')
def without(t,names):
    "a test's functions, with what is said about them"
    lines=t.split('\n')
    for n in names:
        at=[i for i,l in enumerate(lines) if re.match(r'    [^ ].*\bfunc '+n+r'\b',l)]
        if not at: print('not there:',n); continue
        a=b=at[0]
        while re.match(r'    (///|@)',lines[a-1]): a-=1
        if not lines[a].rstrip().endswith('}') or a!=b:
            while lines[b]!='    }' and not (b==at[0] and lines[b].rstrip().endswith('}') and lines[b].count('{')==lines[b].count('}')): b+=1
        del lines[a:b+1]
    return '\n'.join(lines)
t=(ios/'SantiagoTests/TunnelTests.swift').read_text().replace('import Metal\n','')
mac=[r'land\(_ url']+'aTubeIsNotSeenThroughTheLand aMouthIsDrawn nothingFlickersOnTheBorder theLandWaitsForTheFront aGalleryAloneWaitsForRoomAndIsDrawn pictures theFileHasANumber theyAreLight theLandIsClosedUntilTheFrontIsThere theLidGoesWhenTheGalleryIsThere aWayEndsFlatAtTheFront aBusOverATunnelStaysOnItsStreet throughTheGotthardOnTheRoad underpassesAreOnlyDrawnFromNear aBakedTileKeepsItsLids aTileWithAGapInItIsClosedToo'.split()
(tests/'TunnelTests.swift').write_text(without(t,mac))
(tests/'LandCutTests.swift').write_text(without((ios/'SantiagoTests/LandCutTests.swift').read_text(),['aLandmarksListCarriesTheCuts']))
t=without((ios/'SantiagoTests/ShoreTests.swift').read_text(),['keptTilesKnowTheirQuays']).replace('ShoreIndex.app)','ShoreFile(Data(contentsOf: URL(fileURLWithPath: "data/shores.bin"))).map { ShoreIndex($0) })').replace('ShoreIndex.walls)','ShoreFile(Data(contentsOf: URL(fileURLWithPath: "data/walls.bin"))).map { ShoreIndex($0, isDry: true) })').replace(' && file.fingerprint == ShoreFile.appFingerprint','').replace(' && file.fingerprint == ShoreFile.wallsFingerprint','')
(tests/'ShoreTests.swift').write_text(t)
# (the land's own: all up to the first that asks for a Mac's clock, but the one that needs the overview's file)
t=(ios/'SantiagoTests/LandTests.swift').read_text().replace('struct LandTests','struct LandOwnTests'); i=t.index("    /// Tests are not optimised, as the simulator's builds are")
(tests/'LandOwnTests.swift').write_text(without(t[:i].rstrip()+'\n}\n',['trianglesOnEachOtherAreRefused','aWayUpCarriesItsWall']))
