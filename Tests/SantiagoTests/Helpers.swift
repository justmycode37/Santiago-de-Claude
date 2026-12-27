import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago
enum LandTests {
    /// A tile in the format "quantized-mesh": a grid of `n` × `n` squares over a land given by a function of 0…1 from the west and the south.
    static func tile(_ n: Int, low: Float, high: Float, normals: Bool = false, _ land: (Double, Double) -> Double) -> Data {
        var d = Data()
        func add<T>(_ v: T) { withUnsafeBytes(of: v) { d.append(contentsOf: $0) } }
        for _ in 0..<3 { add(Double(0)) }
        add(low); add(high)
        for _ in 0..<7 { add(Double(0)) }
        let side = n + 1
        add(UInt32(side * side))
        func deltas(_ v: [Int]) { var last = 0; for x in v { let k = x - last; last = x; add(UInt16(k >= 0 ? k * 2 : -k * 2 - 1)) } }
        // The points in the order the triangles first use them: "high water mark" can name no other.
        var triangles: [Int] = [], order: [Int] = [], number = [Int](repeating: -1, count: side * side)
        for r in 0..<n { for c in 0..<n { let i = r * side + c; triangles += [i, i + 1, i + side, i + 1, i + side + 1, i + side] } }
        for t in triangles where number[t] < 0 { number[t] = order.count; order.append(t) }
        let at = order.map { (Double($0 % side) / Double(n), Double($0 / side) / Double(n)) }
        deltas(at.map { Int(($0.0 * 32767).rounded()) })
        deltas(at.map { Int(($0.1 * 32767).rounded()) })
        deltas(at.map { Int(((land($0.0, $0.1) - Double(low)) / Double(high - low) * 32767).rounded()) })
        add(UInt32(triangles.count / 3))
        var next = 0
        for t in triangles { let code = next - number[t]; add(UInt16(code)); if code == 0 { next += 1 } }
        for _ in 0..<4 { add(UInt32(0)) }
        if normals { add(UInt8(1)); add(UInt32(side * side * 2)); for _ in 0..<side * side { add(UInt8(255)); add(UInt8(127)) } }
        return d
    }

    /// The same of numbers as they are written: the points from the west and the south, each corner counted back from the highest so far, two bytes a point for its way up.
    static func tile(low: Float, high: Float, u: [Int], v: [Int], codes: [UInt16], normals: [UInt8] = []) -> Data {
        var d = Data(count: 24)
        func add<T>(_ v: T) { withUnsafeBytes(of: v) { d.append(contentsOf: $0) } }
        add(low); add(high)
        d.append(Data(count: 56))
        add(UInt32(u.count))
        for list in [u, v, u.map { _ in 0 }] { var last = 0; for x in list { let k = x - last; last = x; add(UInt16(k >= 0 ? k * 2 : -k * 2 - 1)) } }
        add(UInt32(codes.count / 3))
        codes.withUnsafeBytes { d.append(contentsOf: $0) }
        for _ in 0..<4 { add(UInt32(0)) }
        if !normals.isEmpty { add(UInt8(1)); add(UInt32(normals.count)); d.append(contentsOf: normals) }
        return d
    }

    /// The phone keeps land tiles as they were decoded. Whoever changes what comes out of that raises `LandMesh.version`, or phones go on showing the old ones: version 14 did not, and the light notches on cliffs stayed.
    @Test func whatIsDecodedAnotherWayHasAnotherVersion() throws {
        var hash = SHA256()
        for level in [13, 17] {
            // (a slope, a quay, and a cliff right across, which also stands at the tile's edges)
            var data = Self.tile(40, low: 500, high: 1500, normals: true) { x, y in
                let slope = 600 + 300 * x + 40 * y * y, cliff = y > 0.3 + 0.2 * x ? 60.0 : 0, quay = x > 0.8 ? 3.0 : 0
                return slope + cliff + quay
            }
            // (its points look steeply to the east, each a little another way, as on a rock: only then the light along the edges has something to even out)
            let ways = data.count - 41 * 41 * 2
            for i in 0..<41 * 41 { (data[ways + i * 2], data[ways + i * 2 + 1]) = (UInt8(99 + i * 7 % 25), UInt8(225 + i * 11 % 31)) }
            let key = LandGrid.key(level, CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2))
            hash.update(data: try LandMesh(QuantizedMesh(data), key).blob().data)
        }
        let now = hash.finalize().map { String(format: "%02x", $0) }.joined()
        #expect(LandMesh.version == 9 && now == "8e479badc177653b56289150502be5d4c4450c4a1b127159255e73d6ee78496d", "a land tile is decoded another way than before: raise `LandMesh.version`, and write that number and this hash here: \(now)")
    }

}
@Suite struct EdgeTests {
    /// On a cliff a tile's edge is as even as the rock beside it: a ledge between two points, which only the points on the edge have, is no light notch. On a slope, and beside the cliff, the ways up stay as they are.
    @Test func aCliffHasNoNotchesAtATilesEdge() {
        // (a point each 0.4 m of 52; two ledges as above the Axenstrasse's gallery)
        func line(_ way: (Int) -> Float) -> [(at: Float, way: SIMD2<Float>)] { (0...130).map { (Float($0) / 130, SIMD2(-way($0), 0)) } }
        let cliff = LandMesh.Walls.even(line { [60, 85].contains($0) ? 0.65 : [59, 61, 84].contains($0) ? 0.8 : $0 % 2 == 0 ? 0.95 : 0.99 }, 52).map { -$0.x }
        #expect(cliff.min()! > 0.92 && cliff.max()! < 0.98, "\(cliff.min()!) to \(cliff.max()!)")
        #expect(zip(cliff, cliff.dropFirst()).allSatisfy { abs($0 - $1) < 0.02 })
        let hill = LandMesh.Walls.even(line { $0 % 3 == 0 ? 0.4 : 0.6 }, 52).map { -$0.x }
        #expect(hill.enumerated().allSatisfy { abs($0.element - ($0.offset % 3 == 0 ? 0.4 : 0.6)) < 1e-5 })
        let foot = LandMesh.Walls.even(line { $0 < 65 ? 0.02 : 0.97 }, 52).map { -$0.x }
        #expect(foot[..<62].allSatisfy { abs($0 - 0.02) < 0.01 } && foot[80...].allSatisfy { $0 > 0.95 }, "\(foot[55..<75])")
        // One point, or several at one place, is no crash.
        #expect(LandMesh.Walls.even([(0.5, SIMD2(0.9, 0))], 52) == [SIMD2(0.9, 0)] && LandMesh.Walls.even([(0.5, SIMD2(0.9, 0)), (0.5, SIMD2(0.8, 0))], 0).count == 2 && LandMesh.Walls.even([], 52).isEmpty)
    }
}

enum RepoFiles { static func data(_ p: String) throws -> Data { try Data(contentsOf: URL(fileURLWithPath: "data/" + (p.split(separator: "/").last ?? ""))) } }
func clock_gettime_nsec_np(_ c: clockid_t) -> UInt64 { var t = timespec(); clock_gettime(c, &t); return UInt64(t.tv_sec) * 1_000_000_000 + UInt64(t.tv_nsec) }
