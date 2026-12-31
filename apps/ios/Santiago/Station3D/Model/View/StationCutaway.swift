import Foundation
import simd

/// The cutaway: what stands above the way is taken away in a strip along it, so that it is seen from above through all
/// the floors (station3d-solid.ts `cutAlong`). The strips become a small map over the plan: at each point the height
/// above which nothing is drawn, and how far outside the strips the point lies.
nonisolated struct StationCutaway: Sendable {
    typealias V3 = SIMD3<Float>
    struct Piece: Decodable, Hashable, Sendable { var a: V3; var b: V3; var y: Float; var r: Float }

    static let radius: Float = 14, playRadius: Float = 30, shaftRadius: Float = 3.5, never: Float = 6e4
    var pieces: [Piece] = []
    var isEmpty: Bool { pieces.isEmpty }

    init() {}
    /// `ceilings`: the undersides of all floors; `way`: how far the points float above their floor.
    init(along pts: [V3], ceilings: [Float], way: Float, radius: Float = radius) {
        struct Request: Encodable { let points: [V3], ceilings: [Float], way: Float, radius: Float }
        pieces = StationViewer.ask("cut", Request(points: pts, ceilings: ceilings, way: way, radius: radius)) ?? []
    }

    static func distance(_ x: Float, _ z: Float, _ p: Piece) -> Float {
        let ab = SIMD2(p.b.x - p.a.x, p.b.z - p.a.z), ap = SIMD2(x - p.a.x, z - p.a.z), l2 = simd_dot(ab, ab)
        return simd_length(ap - ab * (l2 > 1e-6 ? min(1, max(0, simd_dot(ap, ab) / l2)) : 0))
    }
    /// In plan, with the radius and the height, for the labels.
    var rows: [[Float]] { pieces.map { [$0.a.x, $0.a.z, $0.b.x, $0.b.z, $0.r, $0.y] } }

    /// The map: `texels` hold (height, metres outside; negative inside) row by row from `origin`, `size` metres a texel.
    struct Map: Sendable {
        var origin = SIMD2<Float>
            .zero; var metres: Float = 1; var width = 1; var height = 1; var texels: [SIMD2<Float>] = [SIMD2(
                never,
                60
            )]
    }

    func map(most: Int = 320) -> Map {
        guard !pieces.isEmpty else { return Map() }
        let edge: Float = 3
        var lo = SIMD2<Float>(repeating: .infinity), hi = -lo
        for p in pieces { for q in [p.a, p.b] { lo = simd_min(lo, SIMD2(q.x, q.z) - p.r - edge); hi = simd_max(
            hi,
            SIMD2(q.x, q.z) + p.r + edge
        ) } }
        let m = max(0.6, max(hi.x - lo.x, hi.y - lo.y) / Float(most)), w = Int((hi.x - lo.x) / m) + 2,
            h = Int((hi.y - lo.y) / m) + 2
        var t = [SIMD2<Float>](repeating: SIMD2(Self.never, edge), count: w * h)
        for p in pieces {
            let a = simd_min(SIMD2(p.a.x, p.a.z), SIMD2(p.b.x, p.b.z)) - p.r - edge, b = simd_max(
                SIMD2(p.a.x, p.a.z),
                SIMD2(p.b.x, p.b.z)
            ) + p.r + edge
            for j in max(0, Int((a.y - lo.y) / m)) ... min(h - 1, Int((b.y - lo.y) / m) + 1) {
                for i in max(0, Int((a.x - lo.x) / m)) ... min(w - 1, Int((b.x - lo.x) / m) + 1) {
                    let d = Self.distance(lo.x + (Float(i) + 0.5) * m, lo.y + (Float(j) + 0.5) * m, p) - p.r,
                        k = j * w + i
                    if d >= edge { continue }
                    t[k].y = min(t[k].y, d)
                    if d < m * 1.5 { t[k].x = min(t[k].x, p.y) }
                }
            }
        }
        return Map(origin: lo, metres: m, width: w, height: h, texels: t)
    }
}
