import CoreLocation
import simd

/// The stops of trams, buses and boats (`stops.bin`, `apps/ios/scripts/world-stations/stops.py`) are kept by squares, without heights: they lie on the land, as finely as it is there.
nonisolated extension WorldStationPlan {
    /// The same put on the land, and the height it is counted from; nil where there is none yet. `sheets`: the finest first.
    func laid(on sheets: [LandSheet], round frame: LocalFrame) -> (plan: WorldStationPlan, level: Double)? {
        func height(_ p: SIMD3<Float>) -> Double? {
            let x = frame.x + Double(p.x) * frame.metre, y = frame.y - Double(p.y) * frame.metre
            for s in sheets
                where x >= s.rect.west && x <= s.rect.east && y >= s.rect.north && y <= s.rect
                .south
            { if let h = s.spot(
                mercator: x,
                y
            ) { return Double(h.height) } }
            return nil
        }
        // (at the edge of what is loaded some of them have no land yet: they get theirs when it comes)
        func first(_ p: some Sequence<SIMD3<Float>?>) -> Double? {
            for case let q? in p { if let h = height(q) { return h } }
            return nil
        }
        let some = first(platforms.lazy.map { $0.rings.first?.first }) ?? first(things.lazy.map { $0.at }) ??
            first(decks.lazy.map { $0.line.first }) ?? first(bodies.lazy.map { $0.points.first })
        guard let level = some?.rounded(.down) else { return nil }
        func up(_ p: SIMD3<Float>, _ at: SIMD3<Float>? = nil) -> SIMD3<Float> {
            SIMD3(
                p.x,
                p.y,
                p.z + Float((height(at ?? p) ?? level) - level)
            )
        }
        var q = self
        for i in q.platforms.indices { q.platforms[i].rings = q.platforms[i].rings.map { $0.map { up($0) } } }
        for i in q.things.indices { q.things[i].at = up(q.things[i].at) }
        for i in q.decks.indices { q.decks[i].line = q.decks[i].line.map { up($0) } }
        // (a roof is level: as high as the land in its middle)
        for i in q.bodies.indices {
            let b = q.bodies[i], m = b.points.reduce(SIMD3<Float>(), +) / Float(max(1, b.points.count)),
                rise = up(m).z - m.z
            q.bodies[i].points = b.points.map { SIMD3($0.x, $0.y, $0.z + rise) }
            q.bodies[i].columns = b.columns.map { SIMD4($0.x, $0.y, $0.z + rise, $0.w) }
        }
        return (q, level)
    }
}
