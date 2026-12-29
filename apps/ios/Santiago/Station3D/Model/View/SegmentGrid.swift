import Foundation

/// Line segments found by place: a grid of cells, each with the segments that touch it (geom2d.ts `SegmentGrid`). A
/// segment in several cells can be visited more than once.
nonisolated final class SegmentGrid {
    typealias XY = Station3D.XY
    struct Segment: Sendable { var a: XY; var b: XY; var tag: Int }

    private(set) var segments: [Segment] = []
    private let cell: Double
    private var cells: [SIMD2<Int32>: [Int]] = [:]

    init(cell: Double = 6) {
        self.cell = cell
    }

    private func span(_ lo: Double,
                      _ hi: Double) -> ClosedRange<Int32>
    {
        Int32((lo / cell).rounded(.down)) ... Int32(
            (hi / cell).rounded(.down)
        )
    }

    func add(_ a: XY, _ b: XY, tag: Int = -1) {
        let i = segments.count
        segments.append(Segment(a: a, b: b, tag: tag))
        for gx in span(min(a.x, b.x), max(a.x, b.x)) { for gy in span(min(a.y, b.y), max(a.y, b.y)) { cells[
            SIMD2(gx, gy),
            default: []
        ].append(i) } }
    }
    func add(line: [XY], tag: Int = -1) {
        for (a, b) in zip(line, line.dropFirst()) { add(a, b, tag: tag) }
    }

    /// The first segment in the box for which `test` holds.
    @discardableResult
    func first(from a: XY, to b: XY, pad: Double = 0, where test: (Segment) -> Bool) -> Segment? {
        for gx in span(min(a.x, b.x) - pad, max(a.x, b.x) + pad) {
            for gy in span(min(a.y, b.y) - pad, max(a.y, b.y) + pad) {
                for i in cells[SIMD2(gx, gy)] ?? [] where test(segments[i]) { return segments[i] }
            }
        }
        return nil
    }
    func each(around p: XY, within r: Double, _ visit: (Segment) -> Void) {
        first(from: p, to: p, pad: r) { visit($0); return false }
    }

    func isNear(_ p: XY,
                within r: Double) -> Bool
    {
        first(from: p, to: p, pad: r) { Plane.distance(p, $0.a, $0.b) < r } != nil
    }
    /// Metres to the nearest segment, at most `r`.
    func distance(_ p: XY, within r: Double) -> Double {
        var best = r
        each(around: p, within: r) { best = min(best, Plane.distance(p, $0.a, $0.b)) }
        return best
    }
    func isCrossed(from a: XY, to b: XY) -> Bool {
        first(from: a, to: b) { Plane.crosses(a, b, $0.a, $0.b) } != nil
    }
}

/// Points, segments and rings in the plan.
nonisolated enum Plane {
    typealias XY = Station3D.XY

    struct Box: Hashable, Sendable {
        var x0 = Double.infinity, y0 = Double.infinity, x1 = -Double.infinity, y1 = -Double.infinity
        init() {}
        init(_ points: some Sequence<XY>) {
            for p in points { add(p) }
        }
        mutating func add(_ p: XY) {
            x0 = min(x0, p.x); y0 = min(y0, p.y); x1 = max(x1, p.x); y1 = max(y1, p.y)
        }
        func contains(_ p: XY) -> Bool {
            p.x >= x0 && p.x <= x1 && p.y >= y0 && p.y <= y1
        }
        func overlaps(_ o: Box) -> Bool {
            o.x0 <= x1 && o.x1 >= x0 && o.y0 <= y1 && o.y1 >= y0
        }
        func grown(_ m: Double) -> Box {
            var b = self; b.x0 -= m; b.y0 -= m; b.x1 += m; b.y1 += m; return b
        }
    }

    static func length(_ a: XY, _ b: XY) -> Double {
        hypot(b.x - a.x, b.y - a.y)
    }
    static func isInside(_ p: XY, _ ring: [XY]) -> Bool {
        StationRouter.inRing(p.x, p.y, ring)
    }
    static func loop(_ ring: [XY]) -> [XY] {
        ring.isEmpty ? [] : ring + [ring[0]]
    }

    /// How far along a → b (0…1) the nearest point lies.
    static func along(_ p: XY, _ a: XY, _ b: XY) -> Double {
        let d = b - a, l2 = d.x * d.x + d.y * d.y
        return l2 > 1e-12 ? min(1, max(0, ((p.x - a.x) * d.x + (p.y - a.y) * d.y) / l2)) : 0
    }
    static func distance(_ p: XY, _ a: XY, _ b: XY) -> Double {
        length(p, a + (b - a) * along(p, a, b))
    }

    static func crosses(_ a: XY, _ b: XY, _ c: XY, _ d: XY) -> Bool {
        func o(_ p: XY, _ q: XY, _ r: XY) -> Bool {
            (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x) > 0
        }
        return o(c, d, a) != o(c, d, b) && o(a, b, c) != o(a, b, d)
    }
}
