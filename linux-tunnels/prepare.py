# prepare.py: the app's own land, tunnels and quays, and their tests, into this package (without what needs a Mac)
import pathlib,re,shutil
ios=pathlib.Path('../ios'); m=ios/'Santiago/World/Model'; out=pathlib.Path('Sources/Santiago'); tests=pathlib.Path('Tests/SantiagoTests')
for n in 'BridgeChains BridgeDeck BridgeEnds BridgeFile BridgeHills BridgeJoints BridgeLanes BridgeMesh BridgeModelEnds BridgeMouths BridgeStand LandCut LandGrid LandMesh LocalFrame QuantizedMesh TileBlob ShoreFile TunnelCuts TunnelFile TunnelFloors TunnelGround TunnelMesh WorldEntry LandTree LandAround TileQueue Budget MapZoom'.split(): shutil.copy(next((ios/'Santiago').rglob(f'{n}.swift')),out/f'{n}.swift')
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
# (with the stand-in's matrices beside it the compiler gives up on this one)
a='m = c.map { p in SIMD2(r.west + Double(p.x) / 32767 * r.width - Self.frame.x, Self.frame.y - r.north - Double(p.y) / 32767 * r.height) / Self.frame.metre }'; assert a in t
t=t.replace(a,'m = c.map { p -> SIMD2<Double> in let x: Double = r.west + Double(p.x) / 32767 * r.width - Self.frame.x; let y: Double = Self.frame.y - r.north - Double(p.y) / 32767 * r.height; return SIMD2<Double>(x, y) / Self.frame.metre }')
(tests/'ShoreTests.swift').write_text(t)

# What of the land's store and of the ground's tests needs no Mac: the kept file, and who waits for whom
def part(t,a,b):
    i=t.index(a); return t[i:t.index(b,i)]
t=(ios/'Santiago/World/Ground/LandStore.swift').read_text()
kept=[part(t,'    private nonisolated static let bakedFormatVersion','    private nonisolated static var appBuild'),part(t,'    nonisolated struct BakedMeta','    /// Where the landmarks'),
      part(t,'    /// A tile in its file','    @concurrent private nonisolated static func copyBaked'),part(t,'    /// The file of a tile as the graphics chip has it','    /// Gives back the tiles'),
      part(t,'    nonisolated static func heightRange(','    /// The land slots within a square'),part(t,'    nonisolated static func slots(in','    /// The land that is there within a square')]
(out/'LandStore.swift').write_text('import CoreLocation\nimport Foundation\nimport simd\nnonisolated enum LandStore {\n'+'\n'.join(kept).replace('private ','')+'}\n')
# What a frame sees, and who decodes first
t=(m/'WorldFrame.swift').read_text().replace('import CoreGraphics\n','')
(out/'WorldFrame.swift').write_text(t[:t.index("/// What the camera goes along with stands so high")])
t=(m/'Stations/StationDetail.swift').read_text()
(out/'StationDetail.swift').write_text(t[:t.index('/// A piece on its way')])
t=(m/'TileFeed.swift').read_text()
(out/'DecodePool.swift').write_text('import Foundation\nimport os\n'+part(t,'/// Unified priority-weighted decode pool','/// Priority-ordered network gate'))
t=(ios/'SantiagoTests/LandAroundTests.swift').read_text()
(tests/'LandAroundTests.swift').write_text(without(t[:t.index('    private static let square')]+'}\n',[]))
t=(ios/'SantiagoTests/LandTests.swift').read_text()
(tests/'KeptLandTests.swift').write_text('import CoreLocation\nimport Foundation\nimport simd\nimport Testing\n@testable import Santiago\nextension LandTests {\n'+part(t,'    static func sheet(','    /// A mesh reads')+'    struct Seeded'+part(t,'    struct Seeded','\n')[17:]+'\n}\n@Suite struct KeptLandTests {\n'+part(t,'    /// A tile in its file that goes','    /// A kept tile whose').replace('Self.sheet','LandTests.sheet')+'}\n')
t=(ios/'SantiagoTests/WorldLoadTests.swift').read_text()
(tests/'PoolTests.swift').write_text('import Foundation\nimport os\nimport Testing\n@testable import Santiago\n@Suite struct PoolTests {\n'+part(t,'    /// Whatever the machine, decodes leave','    /// `WorldPrefetch.Motion` returns nil')+'}\n')
t=(ios/'SantiagoTests/GroundPagesTests.swift').read_text()
(tests/'PaceTests.swift').write_text('import Foundation\nimport Testing\n@testable import Santiago\n@MainActor struct PaceTests {\n'+part(t,"    /// The seconds after which the world's own ground","    /// Without the flat map's picture the world comes")+'}\n')
