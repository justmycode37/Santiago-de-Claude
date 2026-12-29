import CoreLocation
import Foundation
import simd

/// A level as a plan, for the map that lies flat: outlines on the map.
nonisolated struct LevelOutline: Sendable {
    typealias Ring = [CLLocationCoordinate2D]
    /// What one looks into, each with its holes.
    let ground: [[Ring]]
    let floors: [(rings: [Ring], isPlatform: Bool)]
    let stairs: [Ring], walls: [Ring], tracks: [Ring]

    init(_ l: Station3D.Level, _ s: Station3D.Solid, _ m: Station3D.Model, _ field: LevelField, frame: LocalFrame) {
        func on(_ r: [SIMD2<Double>]) -> Ring {
            r.map { m.toCoordinate($0) }
        }
        ground = Self.rings(field).map { $0.map { $0.map { frame.place($0) } } }
        // (what trains stop at has a platform of the model over most of it)
        let platforms = m.areas.filter { $0.level == l.id && $0.kind == .platform }.map(\.ring)
        floors = s.slabs
            .filter {
                $0.level == l.id && !($0.rings.first ?? []).isEmpty && field
                    .at(frame.metres(m.toCoordinate($0.rings[0][0]))) > -0.5
            }.map { slab in
                let p = slab.rings[0], mid = p.reduce(.zero, +) / Double(max(1, p.count))
                return (slab.rings.map(on), platforms.contains { Plane.isInside(mid, $0) })
            }
        walls = (s.walls.filter { $0.level == l.id && $0.kind == "wall" }.map(\.line) + (s.inside?.walls ?? [])
            .filter { $0.level == l.id }.map(\.line)).map(on)
        tracks = s.tracks.filter { t in t.kind != "tram" && abs(t.z - l.z) < 2 }.map { on($0.line) }
        stairs = s.connectors
            .filter { $0.kind != "elevator" && $0.pts.count > 1 && $0.pts.contains { abs($0.z - l.z) < 0.6 } }
            .map { c in
                let line = c.pts.map { SIMD2($0.x, $0.y) }, half = max(0.5, c.width / 2)
                func side(_ i: Int) -> SIMD2<Double> {
                    let d = line[min(i + 1, line.count - 1)] - line[max(0, i - 1)],
                        n = simd_length(d); return n > 0 ? SIMD2(
                            -d.y,
                            d.x
                        ) / n * half : .zero
                }
                return on(line.indices.map { line[$0] + side($0) } + line.indices.reversed()
                    .map { line[$0] - side($0) })
            }
    }

    /// The edge of a field as rings: each outline, with the holes that lie in it.
    static func rings(_ f: LevelField) -> [[[SIMD2<Double>]]] {
        func key(_ p: SIMD2<Double>) -> SIMD2<Int> {
            SIMD2(Int((p.x * 1000).rounded()), Int((p.y * 1000).rounded()))
        }
        var next: [SIMD2<Int>: [SIMD2<Double>]] = [:]
        for e in f.edge() { next[key(e.a), default: []].append(e.b) }
        var out: [[SIMD2<Double>]] = []
        while let first = next.first {
            var ring: [SIMD2<Double>] = [], at = first.key
            while var ways = next[at], let p = ways.popLast() {
                next[at] = ways.isEmpty ? nil : ways
                ring.append(p)
                at = key(p)
            }
            if ring.count > 3 { out.append(thin(ring)) }
        }
        let whole = out.filter { Triangulation.area($0) > 0 }.sorted { Triangulation.area($0) < Triangulation.area($1) }
        var sets = whole.map { [$0] }
        for h in out
            where Triangulation
            .area(h) < 0 { if let n = whole.firstIndex(where: { Plane.isInside(h[0], $0) }) { sets[n].append(h) } }
        return sets
    }

    /// Without the points on a straight line: a metre's steps are more than a plan needs.
    private static func thin(_ r: [SIMD2<Double>]) -> [SIMD2<Double>] {
        var out: [SIMD2<Double>] = [r[0]]
        for i in 1 ..< r.count {
            let a = out[out.count - 1], b = r[(i + 1) % r.count], d = b - a, l = simd_length(d)
            if l < 1e-6 || abs(d.x * (r[i].y - a.y) - d.y * (r[i].x - a.x)) / l > 0.12 { out.append(r[i]) }
        }
        return out
    }
}
