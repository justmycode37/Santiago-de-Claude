# prepare.py: the app's own land, tunnels and quays, and their tests, into this package (without what needs a Mac)
import pathlib,re,shutil
ios=pathlib.Path('../ios'); m=ios/'Santiago/World/Model'; out=pathlib.Path('Sources/Santiago'); tests=pathlib.Path('Tests/SantiagoTests')
for n in 'BridgeChains BridgeDeck BridgeEnds BridgeFile BridgeHills BridgeJoints BridgeLanes BridgeMesh BridgeModelEnds BridgeMouths BridgeStand LandCut LandGrid LandMesh LocalFrame QuantizedMesh TileBlob ShoreFile TunnelCuts TunnelFile TunnelFloors TunnelGround TunnelMesh WorldEntry'.split(): shutil.copy(next((ios/'Santiago').rglob(f'{n}.swift')),out/f'{n}.swift')
for n in 'tunnels shores bridges'.split(): shutil.copy(ios/f'Santiago/Resources/Data/Map/{n}.bin',f'data/{n}.bin')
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
mac=[r'land\(_ url']+'aTubeIsNotSeenThroughTheLand aMouthIsDrawn nothingFlickersOnTheBorder theLandWaitsForTheFront aGalleryAloneWaitsForRoomAndIsDrawn pictures theFileHasANumber theyAreLight theLandIsClosedUntilTheFrontIsThere theLidGoesWhenTheGalleryIsThere aWayEndsFlatAtTheFront aBusOverATunnelStaysOnItsStreet throughTheGotthardOnTheRoad underpassesAreOnlyDrawnFromNear aTileWithAGapInItIsClosedToo'.split()
(tests/'TunnelTests.swift').write_text(without(t,mac))
(tests/'LandCutTests.swift').write_text(without((ios/'SantiagoTests/LandCutTests.swift').read_text(),['aLandmarksListCarriesTheCuts']))
t=(ios/'SantiagoTests/ShoreTests.swift').read_text().replace('ShoreIndex.app)','ShoreFile(Data(contentsOf: URL(fileURLWithPath: "data/shores.bin"))).map(ShoreIndex.init))').replace(' && file.fingerprint == ShoreFile.appFingerprint','')
(tests/'ShoreTests.swift').write_text(t)

# What of the land's store and of the ground's tests needs no Mac: the kept file, and who waits for whom
def part(t,a,b):
    i=t.index(a); return t[i:t.index(b,i)]
t=(ios/'Santiago/World/Ground/LandStore.swift').read_text()
kept=[part(t,'    private nonisolated static let bakedFormatVersion','    private nonisolated static var appBuild'),part(t,'    private nonisolated struct BakedMeta','    /// Where the landmarks'),
      part(t,'    private nonisolated static func parseBaked','    @concurrent private nonisolated static func copyBaked'),part(t,'    /// The file of a tile as the graphics chip has it','    /// Gives back the tiles')]
(out/'LandStore.swift').write_text('import CoreLocation\nimport Foundation\nimport simd\nnonisolated enum LandStore {\n'+'\n'.join(kept).replace('private ','')+'}\n')
t=(ios/'SantiagoTests/GroundPagesTests.swift').read_text()
(tests/'PaceTests.swift').write_text('import Foundation\nimport Testing\n@testable import Santiago\n@MainActor struct PaceTests {\n'+part(t,"    /// The seconds after which the world's own ground","    /// Without the flat map's picture the world comes")+'}\n')
