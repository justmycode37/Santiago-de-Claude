import Foundation

/// Line segments found by place: a grid of cells, each with the segments that touch it (geom2d.ts `SegmentGrid`).
nonisolated final class SegmentGrid {
    typealias XY = Station3D.XY

    private var segments: [(a: XY, b: XY)] = []
    private var cells: [SIMD2<Int32>: [Int]] = [:]
    private static let cell = 6.0

    private func span(_ lo: Double, _ hi: Double) -> ClosedRange<Int32> {
        Int32((lo / Self.cell).rounded(.down)) ... Int32((hi / Self.cell).rounded(.down))
    }
    func add(line: [XY]) {
        for (a, b) in zip(line, line.dropFirst()) {
            for gx in span(min(a.x, b.x), max(a.x, b.x)) {
                for gy in span(min(a.y, b.y), max(a.y, b.y)) {
                    cells[SIMD2(gx, gy), default: []].append(segments.count)
                }
            }
            segments.append((a, b))
        }
    }
    func isNear(_ p: XY, within r: Double) -> Bool {
        span(p.x - r, p.x + r).contains { gx in
            span(p.y - r, p.y + r).contains { gy in
                (cells[SIMD2(gx, gy)] ?? []).contains { Plane.distance(p, segments[$0].a, segments[$0].b) < r }
            }
        }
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
}
