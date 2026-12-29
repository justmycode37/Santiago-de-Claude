import CoreLocation
import Foundation

/// Where swisstopo keeps its buildings now: two sets in a folder with the date they were made on.
nonisolated struct BuildingSets: Codable, Equatable, Sendable {
    /// The newer set covers the country's towns first, the older one the rest.
    var sets: [BuildingSet]

    /// As it was when the app was built: good until the service says otherwise, so the first tilt waits for no list.
    static let built = BuildingSets(sets: [
        BuildingSet(
            base: "https://3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/20261116/sb3_0/",
            name: "sb3_0",
            west: 0.1124855278350822 * 180 / .pi,
            south: 0.7996693598163742 * 180 / .pi,
            east: 0.1688218613180878 * 180 / .pi,
            north: 0.8342953819889662 * 180 / .pi,
            level: 11
        ),
        BuildingSet(
            base: "https://3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/20261116/sb2_0/",
            name: "sb2_0",
            west: 0.1040118274090453 * 180 / .pi,
            south: 0.8005554534866727 * 180 / .pi,
            east: 0.1831240027021035 * 180 / .pi,
            north: 0.8241716096914917 * 180 / .pi,
            level: 9
        ),
    ])

    /// The days in the names of the two folders, one after the other: tiles of others are other tiles.
    var day: Int { sets.reduce(0) { all, s in
        all * 100_000_000 + (s.base.split(separator: "/").compactMap { $0.count == 8 ? Int($0) : nil }.last ?? 0) %
            100_000_000
    } }
    /// Both sets, and each as it can be: with only one of them half of the country would be empty.
    var isWhole: Bool {
        sets.count == 2 && Set(sets.map(\.name)) == Set(Self.built.sets.map(\.name)) && sets.allSatisfy(\.isPlausible)
    }
    /// Whether their cells are the same, so that what stands may go on standing.
    func hasGrid(of other: BuildingSets) -> Bool {
        sets.count == other.sets.count && zip(sets, other.sets).allSatisfy { a, b in
            a.name == b.name && a.level == b
                .level && abs(a.west - b.west) < 1e-9 && abs(a.south - b.south) < 1e-9 && abs(a.east - b.east) < 1e-9 &&
                abs(a.north - b.north) < 1e-9
        }
    }

    func set(of key: TileKey) -> BuildingSet? {
        sets.first { $0.level == Int(key.level) }
    }
    func cell(_ key: TileKey) -> BuildingCell? {
        set(of: key).map { BuildingCell($0, Int(key.x), Int(key.y)) }
    }

    private static let kept = "santiago.world.buildings"
    /// What the service said last.
    static func last(_ defaults: UserDefaults = .standard) -> BuildingSets {
        defaults.data(forKey: kept).flatMap { try? JSONDecoder().decode(BuildingSets.self, from: $0) }
            .flatMap { $0.isWhole ? $0 : nil } ?? built
    }

    static let maxListBytes = 8_000_000

    /// Asks the service where its buildings are now, and keeps it for the next start of the app: what is on the screen does not change under
    /// one's eyes. Only an answer that names both sets counts. - Returns: nil: there was none
    @discardableResult @concurrent static func ask(
        _ fetch: TileFeed.Fetch,
        _ defaults: @Sendable () -> UserDefaults = { .standard }
    ) async -> BuildingSets? {
        guard let root = URL(string: BuildingSet.root),
              let (list, status) = try? await TileFeed.$fetchLimit.withValue(
                  maxListBytes,
                  operation: { try await fetch(root) }
              ),
              status == 200, list.count <= maxListBytes else { return nil }
        var sets: [BuildingSet] = []
        for (name, url) in BuildingSet.lists(list) {
            guard let at = URL(string: url),
                  let (own, status) = try? await TileFeed.$fetchLimit.withValue(
                      maxListBytes,
                      operation: { try await fetch(at) }
                  ),
                  status == 200, own.count <= maxListBytes else { return nil }
            if let s = BuildingSet(name: name, url: url, list: own) { sets.append(s) }
        }
        let found = BuildingSets(sets: sets.sorted { $0.level > $1.level })
        guard found.isWhole, let data = try? JSONEncoder().encode(found) else { return nil }
        defaults().set(data, forKey: kept)
        return found
    }
}

/// swissBUILDINGS3D as tiles of the world.
nonisolated struct BuildingSource: TileSource {
    let sets: BuildingSets
    /// The folder does not answer any more: the service has a newer one, or none for now.
    var lost: @Sendable () -> Void = {}
    let name = "buildings", limit = 150_000_000, maxBytes = 16_000_000, isSlow = true, networkHost = "3d.geo.admin.ch"
    /// Mapped on disk and validated/copied into `WorldArena` off the main thread by `BuildingStore.putAsync`, so delivery is unthrottled.
    var isMapped: Bool { true }
    var countsTowardUpload: Bool { false }
    var version: Int { sets.day * 100 + BuildingMesh.version }
    func url(_ k: TileKey) -> URL? {
        guard let set = sets.set(of: k) else { return nil }
        if WorldIndex.app?.hasBuilding(set: set.name, day: set.day, x: Int(k.x), y: Int(k.y)) == false { return nil }
        return URL(string: BuildingCell(set, Int(k.x), Int(k.y)).url)
    }
    func proof(_ k: TileKey) -> URL? {
        sets.set(of: k).flatMap { URL(string: $0.base + "tileset.json") }
    }
    func refused(_ k: TileKey) {
        lost()
    }
    func decode(_ data: Data, _ k: TileKey) throws -> TileBlob? {
        guard let cell = sets.cell(k) else { return nil }
        return try BuildingMesh(BuildingFile(data), origin: cell.middle)?.blob()
    }
}

/// Which buildings are a station's: `Resources/Data/Map/station-buildings.bin`, six bytes each, sorted.
nonisolated struct StationBuildings: Sendable {
    private let keys: [UInt64]
    init(_ data: Data) {
        let b = [UInt8](data)
        keys = stride(from: 0, to: b.count / 6 * 6, by: 6)
            .map { i in b[i ..< i + 6].reduce(0) { $0 << 8 | UInt64($1) } }
    }
    var count: Int { keys.count }
    func contains(_ key: UInt64) -> Bool {
        guard key != 0 else { return false }
        var low = 0, high = keys.count
        while low < high {
            let mid = (low + high) / 2
            if keys[mid] < key { low = mid + 1 } else { high = mid }
        }
        return low < keys.count && keys[low] == key
    }
}
