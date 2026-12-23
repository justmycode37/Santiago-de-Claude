import Foundation
import simd

/// How high the roofs of a cell are, on a grid of half a metre: what tells which walls nobody can see, those between two houses side by side and
/// those inside one. They end exactly in the roofs and the fronts, and would draw a dotted line through both. Lengths in metres.
nonisolated struct BuildingRoofs {
    private let from: SIMD2<Double>, step: Double, wide: Int, deep: Int
    private var tops: [Float]
    /// Indoors is what is under a roof this far from the wall, on both sides: a roof hangs over by less.
    private static let indoors = [0.7, 2, 3.5]

    init(_ triangles: some Collection<(SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)>) {
        var low = SIMD2<Double>(repeating: .infinity), high = -low
        for t in triangles { for p in [t.0, t.1, t.2] { low = simd_min(low, SIMD2(p.x, p.y)); high = simd_max(high, SIMD2(p.x, p.y)) } }
        let size = triangles.isEmpty ? .zero : high - low
        from = triangles.isEmpty ? .zero : low
        step = max(0.5, max(size.x, size.y) / 1000)
        (wide, deep) = (Int(size.x / step) + 1, Int(size.y / step) + 1)
        tops = [Float](repeating: -.infinity, count: wide * deep)
        for t in triangles {
            let n = simd_cross(t.1 - t.0, t.2 - t.0)
            guard abs(n.z) > 0.25 * simd_length(n), abs(n.z) > 1e-9 else { continue }
            let a = (t.0 - SIMD3(from, 0)) / SIMD3(step, step, 1), b = (t.1 - SIMD3(from, 0)) / SIMD3(step, step, 1), c = (t.2 - SIMD3(from, 0)) / SIMD3(step, step, 1)
            let d = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
            let x0 = max(0, Int(min(a.x, b.x, c.x))), x1 = min(wide - 1, Int(max(a.x, b.x, c.x))), y0 = max(0, Int(min(a.y, b.y, c.y))), y1 = min(deep - 1, Int(max(a.y, b.y, c.y)))
            guard x0 <= x1, y0 <= y1 else { continue }
            for y in y0...y1 { for x in x0...x1 {
                // (by the middle of each square)
                let p = SIMD2(Double(x) + 0.5, Double(y) + 0.5)
                let u = ((p.x - a.x) * (c.y - a.y) - (p.y - a.y) * (c.x - a.x)) / d, v = ((b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)) / d
                guard u >= 0, v >= 0, u + v <= 1 else { continue }
                tops[y * wide + x] = max(tops[y * wide + x], Float(a.z + u * (b.z - a.z) + v * (c.z - a.z)))
            } }
        }
    }

    func top(_ p: SIMD2<Double>) -> Double {
        let q = (p - from) / step
        guard q.x >= 0, q.y >= 0, q.x < Double(wide), q.y < Double(deep) else { return -.infinity }
        return Double(tops[Int(q.y) * wide + Int(q.x)])
    }

    enum Sight { case open, partly, hidden }

    /// Whether a wall can be seen: `hidden` when it is indoors on both sides all over, `partly` when some of it is.
    func sight(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) -> Sight {
        let n = simd_cross(b - a, c - a), l = simd_length(SIMD2(n.x, n.y)), middle = (a + b + c) / 3
        guard l > 1e-9, abs(n.z) < 0.25 * l else { return .open }
        let out = SIMD2(n.x, n.y) / l, along = SIMD2(-out.y, out.x)
        // A narrow one, the side of a pillar under the eaves, has to be indoors 2 m to its left and right too.
        let reach = [a, b, c].map { simd_dot(SIMD2($0.x, $0.y), along) }, aside = reach.max()! - reach.min()! < 3 ? [-2.0, 0, 2] : [0]
        let inside = [middle, a + (middle - a) * 0.15, b + (middle - b) * 0.15, c + (middle - c) * 0.15].count { p in
            aside.allSatisfy { s in
                let q = SIMD2(p.x, p.y) + along * s
                return Self.indoors.allSatisfy { d in top(q + out * d) > p.z + 0.05 && top(q - out * d) > p.z + 0.05 }
            }
        }
        return inside == 4 ? .hidden : inside > 0 ? .partly : .open
    }
}
