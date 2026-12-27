import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago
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
