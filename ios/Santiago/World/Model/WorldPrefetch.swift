import CoreLocation
import Foundation

/// Opportunistic low-priority background prefetching for places the traveller is likely to view in 3D next:
/// search/fly-to destinations, journey stops, the flat map resting on a place, and saved Home/Work.
/// Strictly disabled offline and in Low Data Mode (`lean`), and ranked strictly behind all visible tiles (`rank >= 50_000`).
final class WorldPrefetch {
    nonisolated struct Plan: Equatable, Sendable {
        var land: [TileQueue.Wish] = []
        var base: [TileQueue.Wish] = []
        var relief: [TileQueue.Wish] = []
        var buildings: [TileQueue.Wish] = []
        var isEmpty: Bool { land.isEmpty && base.isEmpty && relief.isEmpty && buildings.isEmpty }
    }

    private let feed: TileFeed
    private let sets: BuildingSets
    private var landSource: Int?, baseSource: Int?, reliefSource: Int?, buildingSource: Int?
    private var offline = false, lean = false
    private var destination: CLLocationCoordinate2D?
    private var flatRest: CLLocationCoordinate2D?
    private var journeyStops: [CLLocationCoordinate2D] = []
    private var savedPlaces: [CLLocationCoordinate2D] = []
    private var pendingUpdate: Task<Void, Never>?

    init(feed: TileFeed, sets: BuildingSets = .last()) {
        self.feed = feed
        self.sets = sets
    }

    func setNetwork(offline: Bool, lean: Bool) {
        self.offline = offline
        self.lean = lean
        if offline || lean {
            clearSources()
        } else {
            scheduleApply(delay: 0.4)
        }
    }

    func setDestination(_ place: CLLocationCoordinate2D?) {
        destination = place
        scheduleApply(delay: 0.05)
    }

    func setFlatRest(_ place: CLLocationCoordinate2D?) {
        flatRest = place
        scheduleApply(delay: 0.6)
    }

    func setJourneyStops(_ stops: [CLLocationCoordinate2D]) {
        journeyStops = Array(stops.prefix(4))
        scheduleApply(delay: 0.8)
    }

    func setSaved(_ places: [CLLocationCoordinate2D]) {
        savedPlaces = Array(places.prefix(2))
        scheduleApply(delay: 2.0)
    }

    func stop() {
        pendingUpdate?.cancel()
        pendingUpdate = nil
        clearSources()
    }

    private func scheduleApply(delay: Double) {
        pendingUpdate?.cancel()
        guard !offline, !lean else { clearSources(); return }
        pendingUpdate = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            self?.apply()
        }
    }

    private func ensureSources() {
        guard landSource == nil else { return }
        landSource = feed.add(LandSource()) { _, _ in }
        baseSource = feed.add(VectorSource(name: "base")) { _, _ in }
        reliefSource = feed.add(VectorSource(name: "relief")) { _, _ in }
        buildingSource = feed.add(BuildingSource(sets: sets)) { _, _ in }
    }

    private func clearSources() {
        pendingUpdate?.cancel()
        pendingUpdate = nil
        if let s = landSource { feed.want(s, []) }
        if let s = baseSource { feed.want(s, []) }
        if let s = reliefSource { feed.want(s, []) }
        if let s = buildingSource { feed.want(s, []) }
    }

    private func apply() {
        guard !offline, !lean else { clearSources(); return }
        var ordered: [CLLocationCoordinate2D] = []
        if let d = destination { ordered.append(d) }
        if let f = flatRest { ordered.append(f) }
        ordered.append(contentsOf: journeyStops)
        ordered.append(contentsOf: savedPlaces)
        let plan = Self.plan(places: ordered, sets: sets, index: WorldIndex.app)
        guard !plan.isEmpty else { clearSources(); return }
        ensureSources()
        if let s = landSource { feed.want(s, plan.land) }
        if let s = baseSource { feed.want(s, plan.base) }
        if let s = reliefSource { feed.want(s, plan.relief) }
        if let s = buildingSource { feed.want(s, plan.buildings) }
    }

    /// Computes a bounded, deduplicated low-priority prefetch plan for candidate coordinates.
    nonisolated static func plan(
        places: [CLLocationCoordinate2D],
        sets: BuildingSets = .built,
        index: WorldIndex? = WorldIndex.app,
        maxPlaces: Int = 5,
        buildingsPerPlace: Int = 6
    ) -> Plan {
        // Deduplicate places within ~350 m of an earlier, higher-priority place.
        var unique: [CLLocationCoordinate2D] = []
        for p in places {
            guard p.latitude.isFinite, p.longitude.isFinite else { continue }
            guard LandGrid.exists(LandGrid.key(10, p)) else { continue }
            let near = unique.contains { q in
                let dy = (p.latitude - q.latitude) * BuildingCell.degree
                let dx = (p.longitude - q.longitude) * cos(p.latitude * .pi / 180) * BuildingCell.degree
                return dx * dx + dy * dy < 350 * 350
            }
            if !near {
                unique.append(p)
                if unique.count >= maxPlaces { break }
            }
        }
        guard !unique.isEmpty else { return Plan() }

        let land = DatedSet.land.now
        var landRanks: [TileKey: Float] = [:]
        var baseRanks: [TileKey: Float] = [:]
        var reliefRanks: [TileKey: Float] = [:]
        var bldgRanks: [TileKey: Float] = [:]

        for (i, place) in unique.enumerated() {
            let groupBase: Float = 50_000 + Float(i) * 4_000
            // 1. Terrain pyramid z10..z16 right at the place so height & fine ground are ready immediately.
            for lvl in 10...16 {
                let k = LandGrid.key(lvl, place)
                guard LandGrid.exists(k), index?.hasLand(k, day: land.day, version: land.version) != false else { continue }
                let r = groupBase + Float(lvl - 10) * 40
                landRanks[k] = min(landRanks[k] ?? .infinity, r)
            }
            // 2. Vector map (base + relief) at z14 covering the ~1.7 km square around the place.
            let x = LocalFrame.x(place.longitude), y = LocalFrame.y(place.latitude)
            let n = Double(1 << 14)
            let vk = TileKey(14, Int(x * n), Int(y * n))
            baseRanks[vk] = min(baseRanks[vk] ?? .infinity, groupBase + 320)
            reliefRanks[vk] = min(reliefRanks[vk] ?? .infinity, groupBase + 360)

            // 3. Nearest building cells within 350 m (filtered by availability index to avoid any 403s).
            var localBldgs: [(key: TileKey, dist: Double)] = []
            for set in sets.sets {
                let day = set.day
                set.each(round: place, radius: 350) { cx, cy in
                    if let index, index.hasBuilding(set: set.name, day: day, x: cx, y: cy) == false { return }
                    let cell = BuildingCell(set, cx, cy)
                    let d = cell.distance(to: place)
                    if d <= 350 { localBldgs.append((TileKey(set.level, cx, cy), d)) }
                }
            }
            localBldgs.sort { $0.dist < $1.dist }
            for (j, item) in localBldgs.prefix(buildingsPerPlace).enumerated() {
                let r = groupBase + 500 + Float(j) * 50 + Float(item.dist) * 0.1
                bldgRanks[item.key] = min(bldgRanks[item.key] ?? .infinity, r)
            }
        }

        return Plan(
            land: landRanks.map { TileQueue.Wish(key: $0.key, rank: $0.value) }.sorted { $0.rank < $1.rank },
            base: baseRanks.map { TileQueue.Wish(key: $0.key, rank: $0.value) }.sorted { $0.rank < $1.rank },
            relief: reliefRanks.map { TileQueue.Wish(key: $0.key, rank: $0.value) }.sorted { $0.rank < $1.rank },
            buildings: bldgRanks.map { TileQueue.Wish(key: $0.key, rank: $0.value) }.sorted { $0.rank < $1.rank }
        )
    }
}
