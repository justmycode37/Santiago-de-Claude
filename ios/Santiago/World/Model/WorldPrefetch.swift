import CoreLocation
import Foundation
import simd

/// Speculative low-priority prefetch for camera motion look-ahead and likely destinations (home, work, last place, tapped stop).
/// All prefetched tiles stay strictly at `>= TileQueue.offscreenRank` (so visible work always preempts them), obey Low Data Mode,
/// and respect an explicit byte budget so server load and disk usage never spike.
nonisolated enum WorldPrefetch {
    /// Default per-pass byte budget for idle destination prefetch (4 MB).
    static let defaultMaxBytes = 4_000_000
    /// Minimum camera ground speed (m/s) before look-ahead prefetch activates.
    static let minLookAheadSpeed = 30.0
    /// Look-ahead horizon along smoothed camera velocity (seconds) and max offset (metres).
    static let lookAheadSeconds = 0.5
    static let maxLookAheadMetres = 400.0
    /// Radius around a look-ahead point for speculative off-screen building cells (metres).
    static let lookAheadBuildingRadius = 250.0
    /// Radius around a likely destination for idle disk-only building prefetch (metres).
    static let placeBuildingRadius = 350.0

    /// Smoothed camera ground velocity tracker for `0.5 s` look-ahead during pans and flights.
    nonisolated struct Motion: Sendable {
        private var last: (x: Double, y: Double, time: Double)?
        private var velocity = SIMD2<Double>.zero

        init() {}

        mutating func reset() {
            last = nil
            velocity = .zero
        }

        /// Updates camera motion from `frame` and returns a look-ahead coordinate `0.5 s` ahead when panning/flying, or `nil` at rest.
        mutating func lookAhead(for frame: WorldFrame) -> CLLocationCoordinate2D? {
            let m = frame.anchor.metres(frame.middle)
            let x = frame.anchor.x + m.x * frame.anchor.metre
            let y = frame.anchor.y - m.y * frame.anchor.metre
            let t = frame.time
            defer { last = (x, y, t) }
            guard let prev = last else { velocity = .zero; return nil }
            let dt = t - prev.time
            guard dt > 0.001, dt <= 0.25 else { velocity = .zero; return nil }
            let inst = SIMD2((x - prev.x) / frame.anchor.metre / dt, -(y - prev.y) / frame.anchor.metre / dt)
            let alpha = min(1.0, dt * 10.0)
            velocity = velocity * (1 - alpha) + inst * alpha
            let speed = simd_length(velocity)
            guard speed >= WorldPrefetch.minLookAheadSpeed else { return nil }
            let shift = min(WorldPrefetch.maxLookAheadMetres, speed * WorldPrefetch.lookAheadSeconds)
            let dir = velocity / speed
            return frame.anchor.place(m + dir * shift)
        }
    }

    /// Minimal disk-only prefetch plan for likely destinations: direct-to-target near terrain leaves (`z12..z15`),
    /// `z14` base+relief vector tile (covers all `z14..z19` ground pages), and immediate building cells (`<= 350 m`).
    nonisolated struct Plan: Equatable, Sendable {
        var land: [TileKey] = []
        var vector: [TileKey] = []
        var buildings: [TileKey] = []
        var estimatedBytes: Int = 0
        var isEmpty: Bool { land.isEmpty && vector.isEmpty && buildings.isEmpty }
    }

    private static let estLandTileBytes = 65_000
    private static let estVectorPairBytes = 160_000
    private static let estBuildingCellBytes = 85_000

    /// Builds a deduplicated, byte-budgeted prefetch plan for `places` (empty in Low Data Mode or when `maxBytes <= 0`).
    static func plan(
        places: [CLLocationCoordinate2D],
        sets: [BuildingSet],
        maxBytes: Int = defaultMaxBytes,
        isConstrained: Bool = false
    ) -> Plan {
        guard !isConstrained, maxBytes > 0, !places.isEmpty else { return Plan() }
        // Deduplicate places within ~500 m so repeated or neighboring stops don't double-count.
        var unique: [CLLocationCoordinate2D] = []
        for p in places {
            guard CLLocationCoordinate2DIsValid(p) else { continue }
            let tooClose = unique.contains { q in
                let dLat = (p.latitude - q.latitude) * BuildingCell.degree
                let dLon = (p.longitude - q.longitude) * BuildingCell.degree * cos(p.latitude * .pi / 180)
                return dLat * dLat + dLon * dLon < 500 * 500
            }
            if !tooClose { unique.append(p) }
        }
        var out = Plan()
        var seenLand: Set<TileKey> = [], seenVec: Set<TileKey> = [], seenBld: Set<TileKey> = []
        let landMeta = DatedSet.land.now
        let landTable = WorldIndex.app?.landTable(day: landMeta.day, version: landMeta.version)
        let index = WorldIndex.app

        for place in unique {
            // 1. Ground vector tile at z14 (one base+relief pair covers all z14..z19 ground pages around `place`).
            let scale = Double(1 << 14)
            let vx = max(0, min((1 << 14) - 1, Int(LocalFrame.x(place.longitude) * scale)))
            let vy = max(0, min((1 << 14) - 1, Int(LocalFrame.y(place.latitude) * scale)))
            let vecKey = TileKey(14, vx, vy)
            if !seenVec.contains(vecKey), out.estimatedBytes + estVectorPairBytes <= maxBytes {
                seenVec.insert(vecKey)
                out.vector.append(vecKey)
                out.estimatedBytes += estVectorPairBytes
            }
            // 2. Direct-to-target near terrain leaf at z15 (plus z13 coarse fallback if missing).
            for level in [15, 13] {
                let k = LandGrid.key(level, place)
                guard !seenLand.contains(k), LandGrid.exists(k), landTable?.contains(k) != false else { continue }
                guard out.estimatedBytes + estLandTileBytes <= maxBytes else { break }
                seenLand.insert(k)
                out.land.append(k)
                out.estimatedBytes += estLandTileBytes
            }
            // 3. Immediate building cells within `placeBuildingRadius` (350 m), nearest first.
            var candidates: [(key: TileKey, dist: Double)] = []
            for s in sets {
                let day = s.day
                s.each(round: place, radius: placeBuildingRadius) { x, y in
                    if let index, index.hasBuilding(set: s.name, day: day, x: x, y: y) == false { return }
                    let cell = BuildingCell(s, x, y)
                    let d = cell.distance(to: place)
                    guard d <= placeBuildingRadius else { return }
                    let key = TileKey(s.level, x, y)
                    guard !seenBld.contains(key) else { return }
                    candidates.append((key, d))
                }
            }
            candidates.sort { $0.dist < $1.dist }
            for item in candidates {
                guard !seenBld.contains(item.key), out.estimatedBytes + estBuildingCellBytes <= maxBytes else { break }
                seenBld.insert(item.key)
                out.buildings.append(item.key)
                out.estimatedBytes += estBuildingCellBytes
            }
        }
        return out
    }

    /// Converts a `Plan` into strictly off-screen wishes (`>= TileQueue.offscreenRank`) so visible tiles always preempt prefetch.
    static func wishes(for plan: Plan) -> (land: [TileQueue.Wish], vector: [TileQueue.Wish], buildings: [TileQueue.Wish]) {
        let base = TileQueue.offscreenRank + 50_000
        let land = plan.land.enumerated().map { TileQueue.Wish(key: $0.element, rank: base + Float($0.offset)) }
        let vector = plan.vector.enumerated().map { TileQueue.Wish(key: $0.element, rank: base + 1_000 + Float($0.offset)) }
        let buildings = plan.buildings.enumerated().map { TileQueue.Wish(key: $0.element, rank: base + 2_000 + Float($0.offset)) }
        return (land, vector, buildings)
    }
}
