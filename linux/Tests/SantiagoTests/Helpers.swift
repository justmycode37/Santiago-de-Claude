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

}
nonisolated extension BridgeFile { static let whole = (try? RepoFiles.data("bridges.bin")).flatMap { BridgeFile($0) } }
enum RepoFiles { static func data(_ p: String) throws -> Data { try Data(contentsOf: URL(fileURLWithPath: "data/" + (p.split(separator: "/").last ?? ""))) } }
func clock_gettime_nsec_np(_ c: clockid_t) -> UInt64 { var t = timespec(); clock_gettime(c, &t); return UInt64(t.tv_sec) * 1_000_000_000 + UInt64(t.tv_nsec) }
nonisolated enum LiveGeo { static func distM(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double { let p = LocalFrame(a).metres(b); return (p.x * p.x + p.y * p.y).squareRoot() } }
