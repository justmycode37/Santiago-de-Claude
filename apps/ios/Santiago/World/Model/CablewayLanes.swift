import CoreLocation
import Foundation
import simd

/// Where cabins go over a tile of trees, and how low. In nature a lane is cut for them, and the scan of the trees has it nearly everywhere; some crowns still reach into it, as how wide one is nobody has measured.
nonisolated struct CablewayLanes: Sendable {
    private struct Span: Sendable { var a: SIMD2<Double>, b: SIMD2<Double>, rope: CablewayRope, along: Double,
                                        long: Double, wide: Double, down: Double
    }
    /// Round the tile's north-west corner, metres to the east and to the south.
    private var spans: [Span] = []

    /// Metres a cabin reaches from its rope to the side, with some air; and metres under its floor that are free.
    private static let side = 2.2, air = 1.5

    init(_ index: CablewayIndex?, _ rect: MercatorRect, _ metre: Double) {
        guard let index else { return }
        let m = 20 * metre, corner = SIMD2(rect.west, rect.north)
        for (i, box) in index.boxes.enumerated()
            where box.rect.west < rect.east + m && box.rect.east > rect.west - m && box.rect.north < rect
            .south + m && box.rect.south > rect.north - m
        {
            let kind = index.file.lines[i].kind
            guard let r = index.ropes[i], kind != .drag, kind != .goods else { continue }
            let down = (kind == .tram || kind == .funitel ? CablewayArm.plain : 4.7) + Self.air
            func place(_ p: SIMD2<Double>) -> SIMD2<Double> {
                (SIMD2(
                    r.frame.x + p.x * r.frame.metre,
                    r.frame.y - p.y * r.frame.metre
                ) - corner) / metre
            }
            let size = SIMD2(rect.width, rect.height) / metre
            for (s, t) in zip(r.spots, r.spots.dropFirst()) {
                let a = place(s.p), b = place(t.p), low = simd_min(a, b), high = simd_max(a, b)
                if high.x > -20, high.y > -20, low.x < size.x + 20, low.y < size.y + 20 { spans.append(Span(
                    a: a,
                    b: b,
                    rope: r,
                    along: s.along,
                    long: t.along - s.along,
                    wide: r.half + Self.side,
                    down: down
                )) }
            }
        }
    }

    /// Metres above the sea a crown as wide may reach at a place of the tile; nil: no cabin comes near it.
    func highest(_ p: SIMD2<Double>, broad: Double) -> Double? {
        var out: Double?
        for s in spans {
            let d = s.b - s.a, t = min(1, max(0, simd_dot(p - s.a, d) / simd_length_squared(d)))
            guard simd_distance(p, s.a + d * t) < s.wide + broad else { continue }
            out = min(out ?? .infinity, s.rope.at(s.along + s.long * t).z - s.down)
        }
        return out
    }
}
