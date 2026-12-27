import CoreLocation
import Foundation
import simd
@testable import Santiago
// Teeth: metres of the lines along the roads' edges that are drawn more than a sixth wider or thinner than elsewhere, for the faces they lie on get wider there; and triangles in all
let f = BridgeFile(try! Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))!, i = BridgeIndex(f)
nonisolated struct Found: Sendable { var all = 0.0, bad = 0.0, triangles = 0, at: [(CLLocationCoordinate2D, Double)] = [] }
nonisolated func look(_ i: BridgeIndex, _ key: TileKey, _ low: Double) -> Found {
    var out = Found()
    for isLong in [true, false] {
        let m = BridgeMesh(i, key, isLong: isLong) { _, _ in low }
        out.triangles += m.indices.count / 3
        for t in stride(from: 0, to: m.part(.solid).upperBound, by: 3) {
            let v = (0..<3).map { m.vertices[Int(m.indices[t + $0])] }
            guard v.allSatisfy({ $0.nz > 60 && $0.tone >= 2 && $0.tone <= 4 }) else { continue }
            let b = v.map { Double($0.beside) / 100 }, edge = Double(v[0].edge) / 100, least = b.min()!, most = b.max()!
            guard least < edge && most > edge || least < -edge && most > -edge else { continue }
            let p = v.map { SIMD2(Double($0.x) * m.step, Double($0.y) * m.step) }, u = p[1] - p[0], w = p[2] - p[0], d = u.x * w.y - u.y * w.x
            guard abs(d) > 0.05 else { continue }
            let g = simd_length(SIMD2((b[1] - b[0]) * w.y - (b[2] - b[0]) * u.y, (b[2] - b[0]) * u.x - (b[1] - b[0]) * w.x) / d)
            for side in [-edge, edge] {
                var c: [SIMD2<Double>] = []
                for (a, z) in [(0, 1), (1, 2), (2, 0)] where (b[a] - side) * (b[z] - side) < 0 { c.append(p[a] + (p[z] - p[a]) * ((side - b[a]) / (b[z] - b[a]))) }
                guard c.count == 2 else { continue }
                let l = simd_distance(c[0], c[1])
                out.all += l
                if g < 0.85 || g > 1.18 { out.bad += l; out.at.append((m.frame.place((c[0] + c[1]) / 2), l)) }
            }
        }
    }
    return out
}
let cells = Array(i.cells), lock = NSLock()
nonisolated(unsafe) var found: [Found] = []
DispatchQueue.concurrentPerform(iterations: cells.count) { [i, cells] k in let r = look(i, cells[k].key, Double(cells[k].value.low) - 6); lock.withLock { found.append(r) } }
var spots: [SIMD2<Int32>: (CLLocationCoordinate2D, Double)] = [:]
for r in found { for (c, l) in r.at { spots[SIMD2(Int32(c.latitude * 2000), Int32(c.longitude * 1400)), default: (c, 0)].1 += l } }
print(Int(found.reduce(0) { $0 + $1.all }), "m of lines along the roads,", Int(found.reduce(0) { $0 + $1.bad }), "m of them wider or thinner than they are elsewhere, at", spots.values.count { $0.1 > 2 }, "places;", found.reduce(0) { $0 + $1.triangles }, "triangles in all")
for s in spots.values.sorted(by: { $0.1 > $1.1 }).prefix(14) { print(String(format: "  %.1f m at %.5f, %.5f", s.1, s.0.latitude, s.0.longitude)) }
