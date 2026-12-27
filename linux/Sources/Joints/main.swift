import CoreLocation
import Foundation
import simd
@testable import Santiago
// joints <bridges.bin> <joints.txt>: from where to where the painted road reaches 0.6 m before and behind each joint, in metres to the right of it, as the mesh has it
nonisolated struct Joint: Sendable { var n: Int, lat: Double, lon: Double, z: Double, out: SIMD2<Double> }
nonisolated struct Piece: Sendable { var joint: Int, side: Int, from: Double, to: Double }
let index = BridgeIndex(BridgeFile(try! Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))!)
let joints = try! String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8).split(separator: "\n").map { l -> Joint in
    let w = l.split(separator: " ").prefix(6).map { Double($0)! }
    return Joint(n: Int(w[0]), lat: w[1], lon: w[2], z: w[3], out: SIMD2(w[4], w[5]))
}.sorted { $0.lat < $1.lat }
nonisolated func look(_ i: BridgeIndex, _ key: TileKey, _ low: Double, _ joints: [Joint]) -> [Piece] {
    var out: [Piece] = []
    for isLong in [true, false] {
        let m = BridgeMesh(i, key, isLong: isLong) { _, _ in low }, middle = m.frame.place(.zero)
        guard !m.vertices.isEmpty else { continue }
        var (a, b) = (0, joints.count)
        while a < b { let k = (a + b) / 2; if joints[k].lat < middle.latitude - 0.03 { a = k + 1 } else { b = k } }
        var near: [SIMD2<Int32>: [(Joint, SIMD2<Double>)]] = [:]
        func box(_ x: Double, _ y: Double) -> SIMD2<Int32> { SIMD2(Int32((x / 32).rounded(.down)), Int32((y / 32).rounded(.down))) }
        while a < joints.count, joints[a].lat < middle.latitude + 0.03 {
            let j = joints[a]
            a += 1
            guard abs(j.lon - middle.longitude) < 0.045 else { continue }
            let p = m.frame.metres(CLLocationCoordinate2D(latitude: j.lat, longitude: j.lon)), q = SIMD2(p.x, p.y), l = box(q.x - 20, q.y - 20), h = box(q.x + 20, q.y + 20)
            for y in l.y...h.y { for x in l.x...h.x { near[SIMD2(x, y), default: []].append((j, q)) } }
        }
        guard !near.isEmpty else { continue }
        for t in stride(from: 0, to: m.part(.solid).upperBound, by: 3) {
            let v = (0..<3).map { m.vertices[Int(m.indices[t + $0])] }
            guard v.allSatisfy({ $0.nz > 60 && $0.tone >= 2 && $0.tone <= 4 }) else { continue }
            let p = v.map { SIMD3(Double($0.x) * m.step, Double($0.y) * m.step, m.base + Double($0.z) * m.step) }
            // (a triangle may be longer than a box: all those it may touch)
            let l = box(min(p[0].x, p[1].x, p[2].x), min(p[0].y, p[1].y, p[2].y)), h = box(max(p[0].x, p[1].x, p[2].x), max(p[0].y, p[1].y, p[2].y))
            var seen: Set<Int> = []
            for y in l.y...h.y { for x in l.x...h.x { for (j, q) in near[SIMD2(x, y)] ?? [] where seen.insert(j.n).inserted {
                let right = SIMD2(j.out.y, -j.out.x)
                for side in 0..<2 {
                    // Where the line across the road cuts it, and what is painted there.
                    let s = side == 0 ? -0.6 : 0.6
                    var ends: [(x: Double, paint: SIMD2<Double>, z: Double)] = []
                    for (c, d) in [(0, 1), (1, 2), (2, 0)] {
                        let u = SIMD2(p[c].x, p[c].y) - q, w = SIMD2(p[d].x, p[d].y) - q, su = simd_dot(u, j.out) - s, sw = simd_dot(w, j.out) - s
                        guard su * sw <= 0, abs(su - sw) > 1e-9 else { continue }
                        let k = su / (su - sw), at = u + (w - u) * k
                        func edges(_ v: BridgeMesh.Vertex) -> SIMD2<Double> { SIMD2(Double(v.edge) - Double(v.beside), Double(v.edge) + Double(v.beside)) / 100 }
                        ends.append((simd_dot(at, right), edges(v[c]) + (edges(v[d]) - edges(v[c])) * k, p[c].z + (p[d].z - p[c].z) * k))
                    }
                    guard var e = ends.first, var f = ends.max(by: { abs($0.x - e.x) < abs($1.x - e.x) }), abs(f.x - e.x) > 1e-6, abs((e.z + f.z) / 2 - j.z) < 1.2, min(abs(e.x), abs(f.x)) < 20 else { continue }
                    if f.x < e.x { swap(&e, &f) }
                    // (both numbers are more than none where it is painted)
                    var (from, to) = (e.x, f.x)
                    for c in 0..<2 {
                        let (a, b) = (e.paint[c], f.paint[c])
                        if a < 0, b < 0 { (from, to) = (1, 0) } else if a < 0 { from = max(from, e.x + (f.x - e.x) * (-a / (b - a))) } else if b < 0 { to = min(to, e.x + (f.x - e.x) * (a / (a - b))) }
                    }
                    if to > from { out.append(Piece(joint: j.n, side: side, from: from, to: to)) }
                }
            } } }
        }
    }
    return out
}
let cells = Array(index.cells), lock = NSLock()
nonisolated(unsafe) var all: [Piece] = []
DispatchQueue.concurrentPerform(iterations: cells.count) { [index, cells, joints] k in let r = look(index, cells[k].key, Double(cells[k].value.low) - 6, joints); lock.withLock { all.append(contentsOf: r) } }
var by: [Int: [[(Double, Double)]]] = [:]
for p in all { by[p.joint, default: [[], []]][p.side].append((p.from, p.to)) }
for (n, sides) in by.sorted(by: { $0.key < $1.key }) {
    /// The one that has the joint's middle, or is nearest to it, with all it touches.
    let r = sides.map { l -> (Double, Double)? in
        var runs: [(Double, Double)] = []
        for x in l.sorted(by: { $0.0 < $1.0 }) { if let last = runs.last, x.0 < last.1 + 0.12 { runs[runs.count - 1].1 = max(last.1, x.1) } else { runs.append(x) } }
        return runs.min { max($0.0, -$0.1, 0) < max($1.0, -$1.1, 0) }
    }
    if let a = r[0], let b = r[1] { print(n, String(format: "%.2f %.2f %.2f %.2f", a.0, a.1, b.0, b.1)) }
}
