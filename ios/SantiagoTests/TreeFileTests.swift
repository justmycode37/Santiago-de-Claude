// LOGIC_TEST
import CoreLocation
import Foundation
import Metal
import simd
import Testing
@testable import Santiago

/// swisstopo's trees: read from its files, put where they stand.
@MainActor struct TreeFileTests {
    /// The earth's own axes, from a place (WGS 84).
    static func earth(_ lat: Double, _ lon: Double, _ h: Double) -> SIMD3<Double> {
        let a = 6_378_137.0, f = 1 / 298.257223563, e2 = f * (2 - f), (p, l) = (lat * .pi / 180, lon * .pi / 180), n = a / (1 - e2 * sin(p) * sin(p)).squareRoot()
        return SIMD3((n + h) * cos(p) * cos(l), (n + h) * cos(p) * sin(l), (n * (1 - e2) + h) * sin(p))
    }

    static func file(_ trees: [(lat: Double, lon: Double, ground: Double, tall: Float)]) -> Data {
        func pad(_ s: String) -> Data { var d = Data(s.utf8); while d.count % 8 != 0 { d.append(32) }; return d }
        let n = trees.count, table = pad(#"{"INSTANCES_LENGTH":\#(n),"POSITION":{"byteOffset":0},"SCALE":{"byteOffset":\#(n * 12)}}"#), names = pad(#"{"Height":[\#(trees.map { "\($0.ground)" }.joined(separator: ","))]}"#)
        var body = Data(), d = Data("i3dm".utf8)
        for t in trees { let e = earth(t.lat, t.lon, t.ground + 50); for v in [Float(e.x), Float(e.y), Float(e.z)] { withUnsafeBytes(of: v) { body.append(contentsOf: $0) } } }
        for t in trees { withUnsafeBytes(of: t.tall) { body.append(contentsOf: $0) } }
        for v in [1, 32 + table.count + body.count + names.count, table.count, body.count, names.count, 0, 0] { withUnsafeBytes(of: UInt32(v)) { d.append(contentsOf: $0) } }
        return d + table + body + names
    }
    static func both(_ parts: [Data]) -> Data {
        var d = Data("cmpt".utf8)
        for v in [1, 16 + parts.reduce(0) { $0 + $1.count }, parts.count] { withUnsafeBytes(of: UInt32(v)) { d.append(contentsOf: $0) } }
        return parts.reduce(d, +)
    }

    @Test func aPlaceComesBackFromTheEarthsAxes() {
        let p = TreeFile.place(Self.earth(46.5, 8.1, 3000))
        #expect(abs(p.latitude - 46.5) < 1e-9 && abs(p.longitude - 8.1) < 1e-9 && abs(p.height - 3000) < 0.001)
    }

    /// (as asked of the server on 23 December 2026)
    @Test func theTileOfAPlace() {
        #expect(TreeGrid.key(CLLocationCoordinate2D(latitude: 46.9466, longitude: 7.4442)) == TileKey(10, 336, 580))
        #expect(TreeGrid.key(CLLocationCoordinate2D(latitude: 46.963, longitude: 7.41)) == TileKey(10, 328, 589))
    }

    @Test func treesStandWhereTheyAre() throws {
        let k = TileKey(10, 336, 580), r = TreeGrid.rect(k), want = [(46.9466, 7.4442, 540.0, Float(22.5)), (46.9470, 7.4450, 543, 6), (46.9462, 7.4440, 520.5, 31)]
        let one = try TreeFile(Self.file([want[0]].map { (lat: $0.0, lon: $0.1, ground: $0.2, tall: $0.3) }), k)
        #expect(one.trees.count == 1)
        let f = try TreeFile(Self.both([Self.file([want[0], want[1]].map { (lat: $0.0, lon: $0.1, ground: $0.2, tall: $0.3) }), Self.file([want[2]].map { (lat: $0.0, lon: $0.1, ground: $0.2, tall: $0.3) })]), k)
        #expect(f.trees.count == 3)
        for w in want {
            let t = try #require(f.trees.min { abs(Float($0.tall) / 4 - w.3) < abs(Float($1.tall) / 4 - w.3) })
            let metre = LocalFrame(CLLocationCoordinate2D(latitude: 46.9466, longitude: 7.4442)).metre
            let x = r.west + Double(t.x) / 65535 * r.width, y = r.north + Double(t.y) / 65535 * r.height
            #expect(abs(x - LocalFrame.x(w.1)) / metre < 1 && abs(y - LocalFrame.y(w.0)) / metre < 1)
            #expect(abs(Double(f.low + Float(t.ground) / 65535 * f.range) - w.2) < 0.1)
        }
        // Those seen from furthest come first.
        #expect(zip(f.trees, f.trees.dropFirst()).allSatisfy { $0.seed >= $1.seed })
        #expect(try f.blob()?.size(1) == 24)
    }

    @Test func brokenTreesDoNotCrash() {
        let k = TileKey(10, 336, 580), good = Self.both([Self.file([(46.9466, 7.4442, 540, 20), (46.9470, 7.4450, 543, 6)])])
        for n in stride(from: 0, to: good.count, by: 3) { #expect(throws: (any Error).self) { try TreeFile(good.prefix(n), k) } }
        for i in 0..<good.count { var d = good; d[i] ^= 0x55; _ = try? TreeFile(d, k) }
    }

    /// The shaders of the land and the trees are text: they have to become programs. (They compare the layout of what they are given with Swift's themselves.)
    @Test func theShadersCompile() async throws {
        guard let device = MTLCreateSystemDefaultDevice(), let gpu = WorldGPU(device) else { return }
        for s in [LandShader.source, TreeShader.source] { _ = try await gpu.library(GroundShader.source + s) }
    }

    /// The lid a crown is made of: each corner of it is there, all of it is turned the same way, and nothing of it is twice.
    @Test(arguments: [(18, true), (14, false), (9, false)]) func aCrownIsWhole(_ sides: Int, _ isNear: Bool) {
        let s = TreeShader.shape(sides: sides, isNear: isNear)
        #expect(s.triangles.count == (isNear ? sides * 3 + 8 : sides) * 3 && s.triangles.allSatisfy { Int($0) < s.points.count })
        var area: Float = 0
        for t in stride(from: 0, to: s.triangles.count, by: 3) {
            let p = (0..<3).map { s.points[Int(s.triangles[t + $0])] }
            guard p[0].w == 0 else { continue }
            let q = p.map { SIMD2($0.x, $0.y) * $0.z }, a = ((q[1].x - q[0].x) * (q[2].y - q[0].y) - (q[2].x - q[0].x) * (q[1].y - q[0].y)) / 2
            #expect(a > 0)
            area += a
        }
        // (as large as the circle)
        #expect(abs(area - .pi) < 0.02)
    }
}
