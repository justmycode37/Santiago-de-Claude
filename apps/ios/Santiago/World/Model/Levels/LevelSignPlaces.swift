import simd

/// Where the numbers of a level's platforms stand. A platform has its place in its middle, and side by side they are a few metres apart: from a little further off one number would lie on the next, and only one of
/// them be drawn. So every other one goes along its platform until it has room beside the next.
nonisolated struct LevelSignPlaces {
    typealias XY = SIMD2<Double>
    /// The place of each platform's own number, and that of the one for its island (its own, where it is none).
    private(set) var edges: [XY], middles: [XY]

    /// Metres one goes to either side of its middle, and how far from the others it has to be then; how far the two numbers at an island's edges go apart.
    static let aside = 45.0, room = 45.0, apart = 6.0

    /// - Parameter platforms: each with its level, its middle, and which other one is on the same island
    init(_ platforms: [(level: Double, at: XY, other: Int?)], _ s: Station3D.Solid) {
        middles = platforms.map { p in p.other.map { (p.at + platforms[$0].at) / 2 } ?? p.at }
        edges = platforms.map(\.at)
        for level in Set(platforms.map(\.level)) {
            guard let z = s.levels.first(where: { $0.id == level })?.z else { continue }
            let tracks = s.tracks.filter { $0.kind != "tram" && $0.line.count > 1 && abs($0.z + 0.5 - z) < 1.6 }
                .map(\.line), slabs = s.slabs.filter { $0.level == level }
            // (an island once, by the lower of its two)
            let mine = platforms.indices.filter { platforms[$0].level == level && ($0 < platforms[$0].other ?? .max) }
            guard let first = mine.first, let along = Self.way(at: middles[first], tracks) else { continue }
            // (from one side of the station to the other)
            let across = XY(-along.y, along.x), row = mine.sorted { simd_dot(middles[$0], across) < simd_dot(
                middles[$1],
                across
            ) }
            for (k, n) in row.enumerated() {
                func moved(_ p: XY, _ by: Double) -> XY {
                    Self.moved(p, by, along, tracks, slabs)
                }
                // (the first stays in the middle, the next goes to one side, the one after that to the other)
                func room(_ by: Double) -> Double {
                    let p = moved(middles[n], by); return row[..<k].map { simd_distance(
                        middles[$0],
                        p
                    ) }.min() ?? .infinity
                }
                let ways = [0, 1, -1, 0.5, -0.5, 1.5, -1.5].map { $0 * Self.aside },
                    by = ways.first { room($0) >= Self.room } ?? ways.max { room($0) < room($1) } ?? 0
                middles[n] = moved(middles[n], by)
                guard let other = platforms[n].other else { edges[n] = middles[n]; continue }
                let isAhead = simd_dot(edges[other] - edges[n], along) < 0
                edges[n] = moved(edges[n], by + (isAhead ? Self.apart : -Self.apart))
                edges[other] = moved(edges[other], by + (isAhead ? -Self.apart : Self.apart))
                middles[other] = middles[n]
            }
        }
    }

    /// The way the nearest track goes there.
    private static func way(at p: XY, _ tracks: [[XY]]) -> XY? {
        tracks.lazy.flatMap { zip($0, $0.dropFirst()) }.filter { $0 != $1 }
            .min { Plane.distance(p, $0.0, $0.1) < Plane.distance(
                p,
                $1.0,
                $1.1
            ) }.map { simd_normalize($0.1 - $0.0) }
    }
    /// Along the nearest track, as far beside it as it was; less far where its platform ends before that.
    private static func moved(_ p: XY, _ by: Double, _ along: XY, _ tracks: [[XY]],
                              _ slabs: [Station3D.Solid.Slab]) -> XY
    {
        func gone(_ far: Double) -> XY {
            var q = p
            // (a few metres at a time: platforms are bent)
            for _ in 0 ..<
                10
            {
                guard let w = way(at: q, tracks) else { return p }; q += (simd_dot(w, along) < 0 ? -w : w) * (far / 10)
            }
            return q
        }
        let own = slabs.filter { LevelSign.isOn($0, p) }
        for share in [1, 0.6, 0.3] { let q = gone(by * share); if own.isEmpty || own.contains(where: { LevelSign.isOn(
            $0,
            q
        ) }) { return q } }
        return p
    }
}
