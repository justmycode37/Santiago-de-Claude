// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// The landmarks in the app: every file opens, is whole, stands where the list says, and a damaged one is refused.
struct LandmarkFileTests {
    private nonisolated static let folder = (ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"].map { URL(fileURLWithPath: $0) }
        ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../Santiago/Resources/Data")).appending(path: "../Landmarks").standardizedFileURL
    private nonisolated static let index = try? LandmarkIndex(Data(contentsOf: folder.appending(path: "landmarks.json")))
    private nonisolated static let ids = index?.landmarks.map(\.id) ?? []

    private func file(_ id: String) throws -> Data { try Data(contentsOf: Self.folder.appending(path: "\(id).slm")) }

    @Test func theListIsThere() throws {
        let i = try #require(Self.index)
        #expect(i.version == 1 && !i.landmarks.isEmpty && i.materials.count < 256)
        #expect(Set(i.landmarks.map(\.id)).count == i.landmarks.count)
        for m in i.materials { for t in [m.light, m.dark, m.satellite] { #expect(LandmarkIndex.Material.rgb(t) != nil, "\(m.name)") } }
        #expect(i.landmarks.reduce(0) { $0 + $1.bytes } < 25_000_000)
    }

    /// What is in the folder is in the app: a model that is not in the list would only make it larger.
    @Test func theFolderHasWhatTheListHas() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.folder.path).filter { $0.hasSuffix(".slm") }.map { String($0.dropLast(4)) }
        #expect(Set(files) == Set(Self.ids), "not in the list: \(Set(files).subtracting(Self.ids).sorted()), no file: \(Set(Self.ids).subtracting(files).sorted())")
    }

    @Test(arguments: ids) func aLandmarkIsWhole(id: String) throws {
        let i = try #require(Self.index), e = try #require(i.landmarks.first { $0.id == id }), data = try file(id), f = try LandmarkFile(data)
        #expect(data.count == e.bytes && f.replaces == e.replaces && f.levels.count == 3)
        #expect(abs(f.origin.latitude - e.lat) < 1e-9 && abs(f.origin.longitude - e.lon) < 1e-9)
        #expect((45.7...47.9).contains(e.lat) && (5.9...10.6).contains(e.lon), "in Switzerland")
        #expect(f.foot > 190 && f.top > f.foot && f.top < 4700)
        var before = Int.max
        for k in f.levels.indices {
            let (v, n) = try f.level(k)
            #expect(v.count == f.levels[k].vertices && n.count == f.levels[k].indices && n.count < before)
            before = n.count
            #expect(!f.isNarrow(k) || v.count <= 65536)
            #expect(v.allSatisfy { Int($0.material) < i.materials.count })
            #expect(v.allSatisfy { (110...130).contains(simd_length(SIMD3(Float($0.nx), Float($0.ny), Float($0.nz)))) }, "normals are one long")
            // Faces are wound so that they look the way their corners do.
            var against = 0
            for t in stride(from: 0, to: n.count, by: 3) {
                let (a, b, c) = (v[Int(n[t])], v[Int(n[t + 1])], v[Int(n[t + 2])])
                func p(_ q: LandmarkVertex) -> SIMD3<Float> { SIMD3(Float(q.x), Float(q.y), Float(q.z)) }
                let face = simd_cross(p(b) - p(a), p(c) - p(a)), seen = SIMD3(Float(a.nx) + Float(b.nx) + Float(c.nx), Float(a.ny) + Float(b.ny) + Float(c.ny), Float(a.nz) + Float(b.nz) + Float(c.nz))
                if simd_dot(face, seen) < 0, simd_length(face) > 4000 { against += 1 }
            }
            #expect(against * 200 <= n.count / 3, "\(against) faces inside out")
            // It fills its box.
            let top = v.map { f.middle.z + f.step * Float($0.z) }.max() ?? 0
            #expect(k > 0 || abs(top - f.top) < 0.05)
        }
    }

    /// The houses under a viaduct stay: whatever stands for pieces of the bridges' file alone covers nothing.
    @Test func aBridgeHidesNoHouses() throws {
        let i = try #require(Self.index), place = Footprint(LocalFrame(CLLocationCoordinate2D(latitude: 47, longitude: 8)), [(SIMD2(0, 0), SIMD2(20, 0), SIMD2(0, 20))]), bridges = Set(try #require(BridgeFile.whole).pieces.map(\.id))
        #expect(place != nil)
        var over = 0
        for e in i.landmarks {
            let isBridge = !e.replaces.isEmpty && e.replaces.allSatisfy { bridges.contains(UInt32(truncatingIfNeeded: BuildingMesh.key($0) >> 16)) }
            if isBridge { #expect(e.covers(place) == nil, "\(e.id) hides what stands under it"); over += 1 }
            if e.bridge != true { #expect(e.covers(place) != nil, "\(e.id)") }
        }
        #expect(over > 10)
    }

    /// What runs over a bridge is painted by name, in the tones of all bridges: a name nobody has would leave a road in those of a wall.
    @Test func whatRunsOverABridgeHasItsTone() throws {
        let names = try #require(Self.index).materials.map(\.name)
        for w in LandmarkIndex.ways { #expect(names.contains(w), "\(w)") }
        #expect(WorldShaders.common.contains("kBed = 1, kRail = 2, kRoad = 3, kRoadEdge = 4, kMotorway = 5") && LandmarkIndex.ways == ["ballast", "rail", "road", "road-edge", "motorway"])
    }

    @Test func aDamagedFileIsRefused() throws {
        let id = try #require(Self.ids.first), data = try file(id)
        #expect(throws: LandmarkFile.Failure.self) { try LandmarkFile(Data()) }
        #expect(throws: LandmarkFile.Failure.self) { try LandmarkFile(Data(repeating: 7, count: 400)) }
        #expect(throws: LandmarkFile.Failure.self) { try LandmarkFile(data.prefix(60)) }
        // (cut off in the middle: the last level is not there)
        #expect(throws: LandmarkFile.Failure.self) { try LandmarkFile(data.prefix(data.count / 2)) }
        var bent = data
        let whole = try LandmarkFile(data), start = data.count - 2000
        for i in stride(from: start, to: data.count, by: 37) { bent[i] ^= 0x5a }
        // Whatever comes out of a bent level, no triangle points outside its corners.
        if let f = try? LandmarkFile(bent), let (v, n) = try? f.level(whole.levels.count - 1) { #expect(n.allSatisfy { Int($0) < v.count }) }
    }

    @Test func modelsAndSurveyAreStretchedAlike() {
        let s = LandmarkFile.stretch(latitude: 46.9465), a = LocalFrame(CLLocationCoordinate2D(latitude: 46.9465, longitude: 7.4442))
        // 100 m to the east and to the north on the ellipsoid, in degrees, in the map's metres.
        let e2 = 0.0066943799901413165, w = 1 - e2 * pow(sin(46.9465 * .pi / 180), 2), n = 6_378_137 / w.squareRoot(), m = 6_378_137 * (1 - e2) / (w * w.squareRoot())
        let p = a.metres(CLLocationCoordinate2D(latitude: 46.9465 + 100 / m * 180 / .pi, longitude: 7.4442 + 100 / (n * cos(46.9465 * .pi / 180)) * 180 / .pi))
        #expect(abs(p.x - 100 * s.x) < 0.01 && abs(p.y - 100 * s.y) < 0.01)
    }
}
