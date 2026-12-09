import CoreLocation
import Foundation
import MapKit
import Observation

/// Where the places data lives: the deployed web app's `map-places/` (built by tools/build-map-places.mts).
nonisolated enum PlacesSource {
    static let base = URL(string: "https://justmycode37.github.io/Santiago-de-Claude/map-places/")!

    /// The cache folder: `Caches/map-places/`. The tiles of one build live in a folder named for its version, so a new
    /// build never mixes with the old.
    static func cacheDirectory() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("map-places", isDirectory: true)
    }
}

/// The places of the map (toilets, drinking water, health, help …): loads the index and, on demand, the tiles in and
/// around the visible region, keeps them on disk, and works out which to draw. The web app's `src/app/map-places.ts`.
@Observable
final class PlacesStore {
    /// The places the map draws now.
    private(set) var shown: [MapPlace] = []
    /// Whether the last load failed (nothing to show because the network or the site did not answer).
    private(set) var failed = false
    /// The zoom of the view the places were chosen for: names show close in.
    private(set) var zoom = 0.0
    /// Where the data comes from, for the credits (loaded with the index).
    private(set) var generated: String?

    @ObservationIgnored private var index: PlaceIndex?
    @ObservationIgnored private var indexTask: Task<PlaceIndex?, Never>?
    @ObservationIgnored private var tiles: [String: [MapPlace]] = [:]
    @ObservationIgnored private var tileTasks: [String: Task<Bool, Never>] = [:]
    @ObservationIgnored private var recent: [String] = []
    @ObservationIgnored private var viewTask: Task<Void, Never>?
    private let base: URL
    private let directory: URL
    /// Tiles kept in memory (the ones in view stay).
    private let memoryLimit = 80
    /// When the index in memory was read.
    @ObservationIgnored private var indexReadAt = Date.distantPast

    init(base: URL = PlacesSource.base, directory: URL = PlacesSource.cacheDirectory()) {
        self.base = base
        self.directory = directory
    }

    /// The sources of the data (names), for the card's "Source:" line; empty before the index has come.
    var sources: [String] { index?.sources ?? [] }
    var version: String? { index?.version }

    // MARK: Following the map

    /// The map settled, or the layers changed: load what is needed and choose the icons.
    /// - Parameters:
    ///   - region: what the map shows; nil → nothing
    ///   - hidden: the groups switched off (`Settings.mapHidden`)
    ///   - enabled: whether the Places add-on is on
    func update(region: MKCoordinateRegion?, hidden: [String], enabled: Bool) {
        viewTask?.cancel()
        let groups = Set(MapGroup.placeGroups.filter { !hidden.contains($0.rawValue) })
        guard enabled, let region, !groups.isEmpty,
              PlaceLayout.shows(longitudeDelta: region.span.longitudeDelta) else {
            if !shown.isEmpty { shown = [] }
            return
        }
        let view = GeoBox(center: region.center, latitudeDelta: region.span.latitudeDelta, longitudeDelta: region.span.longitudeDelta)
        let around = GeoBox(center: region.center, latitudeDelta: region.span.latitudeDelta,
                            longitudeDelta: region.span.longitudeDelta, margin: 0.25)
        let zoom = PlaceLayout.zoom(longitudeDelta: region.span.longitudeDelta)
        viewTask = Task { [weak self] in
            guard let self else { return }
            let keys = await self.loadBox(around)
            guard !Task.isCancelled else { return }
            let loaded = keys.compactMap { self.tiles[$0] }.flatMap { $0 }
            self.zoom = zoom
            self.shown = PlaceLayout.select(loaded, in: view, groups: groups, zoom: zoom)
        }
    }

    // MARK: Loading

    /// Loads the tiles that touch the box; → their keys (also those that could not be loaded).
    @discardableResult
    func loadBox(_ box: GeoBox) async -> [String] {
        guard let index = await loadIndex() else { return [] }
        let keys = index.tiles(touching: box).map(\.key)
        let failures = await withTaskGroup(of: Bool.self) { group in
            for key in keys { group.addTask { await self.loadTile(key, index: index) } }
            var failed = 0
            for await ok in group where !ok { failed += 1 }
            return failed
        }
        touch(keys)
        // Tiles that will not load may be of a newer build than the index this process read (the site was deployed
        // while the app lived on): read the index again, at most every few minutes, and start over with its tiles.
        if failures > 0, index.version == self.index?.version,
           Date().timeIntervalSince(indexReadAt) > Self.indexRecheckSeconds {
            self.index = nil
            tiles = [:]
            recent = []
        }
        return keys
    }

    /// How long an index is trusted before tiles that fail make the store read it again.
    static let indexRecheckSeconds: TimeInterval = 300

    /// Loads the places within about `km` of a point (for a search "near here") and returns them.
    func places(near c: CLLocationCoordinate2D, km: Double) async -> [MapPlace] {
        let dLat = km / 111.0, dLon = km / (111.0 * max(cos(c.latitude * .pi / 180), 0.2))
        let box = GeoBox(west: c.longitude - dLon, south: c.latitude - dLat, east: c.longitude + dLon, north: c.latitude + dLat)
        let keys = await loadBox(box)
        return keys.compactMap { tiles[$0] }.flatMap { $0 }.filter { box.contains(lon: $0.row.lon, lat: $0.row.lat) }
    }

    private func loadIndex() async -> PlaceIndex? {
        if let index { return index }
        if let indexTask { return await indexTask.value }
        let task = Task { [base, directory] () -> PlaceIndex? in
            await Self.fetchIndex(base: base, directory: directory)
        }
        indexTask = task
        let result = await task.value
        indexTask = nil
        if let result {
            indexReadAt = Date()
            index = result
            generated = result.generated
            failed = false
        } else {
            failed = true // tried again at the next call
        }
        return result
    }

    private func loadTile(_ key: String, index: PlaceIndex) async -> Bool {
        if tiles[key] != nil { return true }
        if let task = tileTasks[key] { return await task.value }
        let task = Task { [base, directory] () -> Bool in
            let places = await Self.fetchTile(key, index: index, base: base, directory: directory)
            guard let places else { return false }
            self.tiles[key] = places
            return true
        }
        tileTasks[key] = task
        let ok = await task.value
        tileTasks[key] = nil
        return ok
    }

    /// Keeps the most recent tiles in memory; the ones just asked for stay.
    private func touch(_ keys: [String]) {
        recent.removeAll { keys.contains($0) }
        recent.append(contentsOf: keys)
        while tiles.count > memoryLimit, let oldest = recent.first {
            recent.removeFirst()
            tiles[oldest] = nil
        }
    }

    // MARK: Network and disk (off the main actor)

    /// The index: asked for each launch (an unchanged file costs a revalidation), the saved copy when offline.
    @concurrent
    static func fetchIndex(base: URL, directory: URL) async -> PlaceIndex? {
        let saved = directory.appendingPathComponent("index.json")
        var request = URLRequest(url: base.appendingPathComponent("index.json"))
        request.cachePolicy = .reloadRevalidatingCacheData
        request.timeoutInterval = 20
        if let (data, response) = try? await URLSession.shared.data(for: request),
           (response as? HTTPURLResponse)?.statusCode == 200, let index = try? PlaceParsing.index(data) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: saved, options: .atomic)
            removeOtherBuilds(keeping: index.version, in: directory)
            return index
        }
        if let data = try? Data(contentsOf: saved) { return try? PlaceParsing.index(data) }
        return nil
    }

    @concurrent
    static func fetchTile(_ key: String, index: PlaceIndex, base: URL, directory: URL) async -> [MapPlace]? {
        guard PlaceParsing.isFileName(key), PlaceParsing.isFileName(index.version) else { return nil }
        let folder = directory.appendingPathComponent(index.version, isDirectory: true)
        let file = folder.appendingPathComponent("\(key).json")
        if let data = try? Data(contentsOf: file), let places = try? PlaceParsing.places(tile: key, data: data, index: index) {
            return places
        }
        var request = URLRequest(url: base.appendingPathComponent("\(key).json"))
        request.timeoutInterval = 30
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let places = try? PlaceParsing.places(tile: key, data: data, index: index) else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
        return places
    }

    /// A new build of the data makes the old tiles useless.
    nonisolated private static func removeOtherBuilds(keeping version: String, in directory: URL) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        for url in items where url.lastPathComponent != version && url.lastPathComponent != "index.json" {
            try? fm.removeItem(at: url)
        }
    }
}
