import CoreLocation
import Foundation
import simd

/// Where something of ours stands, seen from above, in squares of a metre: a plain building whose middle is in there is the one it
/// stands for, whatever number swisstopo gives it today.
nonisolated struct Footprint: Sendable {
    private let frame: LocalFrame, low: SIMD2<Int>, wide: Int, deep: Int
    private var squares: [Bool]

    /// - Parameter triangles: in metres of the frame
    init?(_ frame: LocalFrame, _ triangles: some Sequence<(SIMD2<Double>, SIMD2<Double>, SIMD2<Double>)>) {
        let all = triangles.filter { t in [t.0, t.1, t.2].allSatisfy { abs($0.x) < 2000 && abs($0.y) < 2000 } }
        guard let first = all.first else { return nil }
        var (from, to) = (first.0, first.0)
        for t in all { for p in [t.0, t.1, t.2] { from = simd_min(from, p); to = simd_max(to, p) } }
        let low = SIMD2(Int(from.x.rounded(.down)), Int(from.y.rounded(.down)))
        let wide = Int(to.x.rounded(.down)) - low.x + 1, deep = Int(to.y.rounded(.down)) - low.y + 1
        var squares = [Bool](repeating: false, count: wide * deep)
        for (a, b, c) in all {
            let area = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
            guard abs(area) > 1e-6 else { continue }
            let least = simd_min(a, simd_min(b, c)), most = simd_max(a, simd_max(b, c))
            for y in Int(least.y.rounded(.down)) ...
                Int(most.y.rounded(.down))
            { for x in Int(least.x.rounded(.down)) ... Int(most.x.rounded(.down)) {
                let p = SIMD2(Double(x) + 0.5, Double(y) + 0.5)
                let u = ((p.x - a.x) * (c.y - a.y) - (p.y - a.y) * (c.x - a.x)) / area,
                    v = ((b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)) / area
                if u >= 0, v >= 0, u + v <= 1 { squares[(y - low.y) * wide + x - low.x] = true }
            } }
        }
        (self.frame, self.low, self.wide, self.deep, self.squares) = (frame, low, wide, deep, squares)
    }

    func contains(_ p: CLLocationCoordinate2D) -> Bool {
        let m = frame.metres(p)
        guard abs(m.x) < 1e6, abs(m.y) < 1e6 else { return false }
        let x = Int(m.x.rounded(.down)) - low.x, y = Int(m.y.rounded(.down)) - low.y
        return x >= 0 && y >= 0 && x < wide && y < deep && squares[y * wide + x]
    }

    /// The levels of a station that reach under it, a bit for each.
    func floors(by o: WorldOpening) -> UInt32 {
        guard o.isNear(
            frame,
            SIMD2(Double(max(abs(low.x), abs(low.x + wide))), Double(max(abs(low.y), abs(low.y + deep))))
        ) else { return 0 }
        let t = o.from(frame)
        var out: UInt32 = 0
        for y in 0 ..< deep { for x in 0 ..< wide where squares[y * wide + x] {
            let p = t.offset + SIMD2(Double(low.x + x) + 0.5, Double(low.y + y) + 0.5) * t.scale
            for (k, f) in o.fields.prefix(16).enumerated()
                where out >> UInt32(k) & 1 == 0 && f.contains(p) { out |= 1 << UInt32(k) }
        } }
        return out
    }

    /// Whether it may touch what is within `reach` metres to each side of a place.
    func isNear(_ p: CLLocationCoordinate2D, _ reach: SIMD2<Double>) -> Bool {
        let m = frame.metres(p)
        return m.x + reach.x >= Double(low.x) && m.x - reach.x <= Double(low.x + wide) && m.y + reach
            .y >= Double(low.y) && m.y - reach.y <= Double(low.y + deep)
    }
}

/// What stands in the place of plain buildings: their numbers when it was made, and where it is.
nonisolated struct Replacing: Sendable {
    var keys: Set<UInt64>
    var place: Footprint?
}
