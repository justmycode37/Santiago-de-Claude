import CoreLocation
import simd

/// The stops of trams, buses and boats (`stops.bin`, `apps/ios/scripts/world-stations/stops.py`) are kept by squares, without heights: they lie on the land, as finely as it is there.
nonisolated extension WorldStationPlan {
    /// The same put on the land, and the height it is counted from; nil where nothing of it has land yet.
    ///
    /// Each thing goes by the land it lies on itself: in one square there may be the finest land where the picture is, and beside it only what the app brings along, a hundred metres off. What lies there is left out until its land comes.
    /// - Parameters:
    ///   - sheets: the finest first
    ///   - rough: metres the land under a thing may be off at most
    ///   - isAbsent: whether there is no such tile: the one above it is the finest there then
    /// - Returns: `isPart`: something was left out
    func laid(
        on sheets: [LandSheet],
        round frame: LocalFrame,
        rough: Double = .infinity,
        isAbsent: (TileKey) -> Bool = { _ in false }
    ) -> (plan: WorldStationPlan, level: Double, isPart: Bool)? {
        typealias Spot = (height: Double, off: Double)
        func spot(_ p: SIMD3<Float>) -> Spot? {
            let x = frame.x + Double(p.x) * frame.metre, y = frame.y - Double(p.y) * frame.metre
            for s in sheets where x >= s.rect.west && x <= s.rect.east && y >= s.rect.north && y <= s.rect.south {
                guard let h = s.spot(mercator: x, y) else { continue }
                var off = LandGrid.nominal(Int(s.key.level)) * LandTree.share
                if off > Self.close, isAbsent(LandGrid.key(
                    Int(s.key.level) + 1,
                    frame.place(SIMD2(Double(p.x), Double(p.y)))
                )) { off = 0 }
                return (Double(h.height), off)
            }
            return nil
        }
        /// How high the land is under the corners of one thing: nil when it is not known well enough under any of them. A corner on land much coarser than under the others is as high as the nearest of those: the thing
        /// would stand askew else, up into the picture or down out of it.
        func under(_ p: [SIMD3<Float>]) -> [Double]? {
            let s = p.map(spot)
            guard let best = s.lazy.compactMap({ $0?.off }).min(), best <= rough else { return nil }
            let most = min(rough, max(Self.close, best * 4)),
                good = p.indices.filter { s[$0].map { $0.off <= most } ?? false }
            return p.indices.map { i in
                if let q = s[i], q.off <= most { return q.height }
                let near = good
                    .min { simd_distance_squared(p[$0], p[i]) < simd_distance_squared(p[$1], p[i]) } ?? good[0]
                return s[near]!.height
            }
        }
        let plates = platforms.map { under($0.rings.flatMap { $0 }) }, stands = things.map { under([$0.at])?.first },
            ways = decks.map { under($0.line) }
        // (a roof is level: as high as the land in its middle, or as under the corner nearest to that where it is not known)
        let roofs = bodies.map { b -> Double? in b.points.isEmpty ? nil : under(b.points + [b.points.reduce(
            SIMD3<Float>(),
            +
        ) / Float(b.points.count)])?.last }
        let known = plates.compactMap { $0?.first } + stands.compactMap { $0 } + ways.compactMap { $0?.first } + roofs
            .compactMap { $0 }
        guard let level = known.first?.rounded(.down) else { return nil }
        func up(_ p: SIMD3<Float>, _ h: Double) -> SIMD3<Float> {
            SIMD3(p.x, p.y, p.z + Float(h - level))
        }
        var q = self
        q.platforms = zip(platforms, plates).compactMap { p, h in
            guard let h else { return nil }
            var p = p, n = 0
            p.rings = p.rings.map { r in r.map { n += 1; return up($0, h[n - 1]) } }
            return p
        }
        q.things = zip(things, stands).compactMap { t, h in
            guard let h else { return nil }
            var t = t
            t.at = up(t.at, h)
            return t
        }
        q.decks = zip(decks, ways).compactMap { d, h in
            guard let h else { return nil }
            var d = d
            d.line = zip(d.line, h).map(up)
            return d
        }
        q.bodies = zip(bodies, roofs).compactMap { b, h in
            guard let h else { return nil }
            var b = b
            let rise = Float(h - level)
            b.points = b.points.map { SIMD3($0.x, $0.y, $0.z + rise) }
            b.columns = b.columns.map { SIMD4($0.x, $0.y, $0.z + rise, $0.w) }
            return b
        }
        return (q, level, known.count < platforms.count + things.count + decks.count + bodies.count)
    }
    /// Metres the land may be off beside finer land without standing out: as far as beside the picture (`LandAround`).
    private static let close = 1.7
}
