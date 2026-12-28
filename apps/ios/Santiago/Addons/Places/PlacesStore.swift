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
/// around the visible region, keeps them on disk, and works out which to draw. The web app's `apps/web/src/app/map-places.ts`.
@Observable
final class PlacesStore {
    /// The places the map draws now.
    private(set) var shown: [MapPlace] = []
    /// Whether the index could not be loaded: nothing to show until the next try.
    private(set) var failed = false
    /// What to tell when places could not be loaded: "Places could not be loaded." (the index) or "Some places could not be
    /// loaded." (a tile; said at most every half minute). `noticeID` rises with each, so the same words show again.
    private(set) var notice: String?
    private(set) var noticeID = 0
    /// The zoom of the view the places were chosen for: names show close in.
    private(set) var zoom = 0.0
    /// Where the data comes from, for the credits (loaded with the index).
    private(set) var generated: String?

    @ObservationIgnored private var index: PlaceIndex?
    @ObservationIgnored private var indexTask: Task<PlaceIndex?, Never>?
    @ObservationIgnored private var tiles: [String: [MapPlace]] = [:]
    @ObservationIgnored private var tileTasks: [String: Task<TileOutcome, Never>] = [:]
    @ObservationIgnored private var recent: [String] = []
    @ObservationIgnored private var viewTask: Task<Void, Never>?
    private let base: URL
    private let directory: URL
    /// Tiles kept in memory (the ones in view stay).
    private let memoryLimit = 80
    @ObservationIgnored private var saidSomeFailedAt = Date.distantPast
    /// When the index in memory was read.
    @ObservationIgnored private var indexReadAt = Date.distantPast

    init(base: URL = PlacesSource.base, directory: URL = PlacesSource.cacheDirectory()) {
        self.base = base
        self.directory = directory
    }

    /// The sources of the data (names), for the card's "Source:" line; empty before the index has come.
    var sources: [String] { index?.sources ?? [] }
    var version: String? { index?.version }
    /// The kinds of place there are; empty before the index has come.
    var kinds: [MapPlaceCategory] { index?.cats ?? [] }
    /// The places in memory by tile.
    var loadedTiles: [String: [MapPlace]] { tiles }

    // MARK: Following the map

    /// The map settled, or the layers changed: load what is needed and choose the icons.
    /// - Parameters:
    ///   - region: what the map shows; nil → nothing
    ///   - zoom: the map's zoom
    ///   - hidden: the groups switched off (`Settings.mapHidden`)
    ///   - enabled: whether the Places add-on is on
    ///   - publicMap: only a view chosen by hand may request new tiles
    func update(region: MKCoordinateRegion?, zoom: Double, hidden: [String], enabled: Bool, publicMap: Bool) {
        viewTask?.cancel()
        let groups = Set(MapGroup.placeGroups.filter { !hidden.contains($0.rawValue) })
        guard enabled, let region, !groups.isEmpty,
              zoom >= PlaceLayout.minZoom
        else {
            if !shown.isEmpty { shown = [] }
            return
        }
        let view = GeoBox(
            center: region.center,
            latitudeDelta: region.span.latitudeDelta,
            longitudeDelta: region.span.longitudeDelta
        )
        let around = GeoBox(center: region.center, latitudeDelta: region.span.latitudeDelta,
                            longitudeDelta: region.span.longitudeDelta, margin: 0.25)
        guard publicMap else {
            self.zoom = zoom
            shown = PlaceLayout.select(loaded(in: around).flatMap { $0 }, in: view, groups: groups, zoom: zoom)
            return
        }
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

    /// Loads the tiles that touch the box, those nearest to its middle first; → their keys (also those that could not be loaded).
    @discardableResult
    func loadBox(_ box: GeoBox) async -> [String] {
        guard let index = await loadIndex() else { return [] }
        let (keys, outcomes) = await loadTiles(box, index: index)
        // Tiles of a newer build than the index this process read (the site was deployed while the app lived on): read the
        // index again, at most once a minute, and start over with its tiles. The web asks to reload the page here.
        if outcomes.contains(.updated), Date().timeIntervalSince(indexReadAt) > Self.indexRecheckSeconds {
            if index.version == self.index?.version {
                self.index = nil
                tiles = [:]
                recent = []
            }
            guard let fresh = await loadIndex() else { return [] }
            return await loadTiles(box, index: fresh).keys
        }
        if outcomes.contains(.failed), Date().timeIntervalSince(saidSomeFailedAt) > 30 {
            saidSomeFailedAt = Date()
            say("Some places could not be loaded.")
        }
        return keys
    }

    private func loadTiles(_ box: GeoBox, index: PlaceIndex) async -> (keys: [String], outcomes: Set<TileOutcome>) {
        let keys = index.tiles(touching: box).map(\.key)
        let outcomes = await withTaskGroup(of: TileOutcome.self) { group in
            for key in keys { group.addTask { await self.loadTile(key, index: index) } }
            var all: Set<TileOutcome> = []
            for await o in group { all.insert(o) }
            return all
        }
        touch(keys)
        return (keys, outcomes)
    }

    private func say(_ text: String) {
        notice = text
        noticeID += 1
    }

    /// How long an index is trusted before tiles of another build make the store read it again.
    static let indexRecheckSeconds: TimeInterval = 60

    enum TileOutcome: Sendable { case loaded, updated, failed }

    /// The places loaded so far that are within the box, for the search.
    func loaded(in box: GeoBox) -> [[MapPlace]] {
        (index?.tiles(touching: box) ?? []).compactMap { tiles[$0.key] }
    }

    /// Whether every tile of the box is in memory.
    func has(_ box: GeoBox) -> Bool {
        guard let index else { return false }
        return index.tiles(touching: box).allSatisfy { tiles[$0.key] != nil }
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
            failed = true
            say("Places could not be loaded.") // tried again at the next call
        }
        return result
    }

    private func loadTile(_ key: String, index: PlaceIndex) async -> TileOutcome {
        if tiles[key] != nil { return .loaded }
        if let task = tileTasks[key] { return await task.value }
        let task = Task { [base, directory] () -> TileOutcome in
            let (places, outcome) = await Self.fetchTile(key, index: index, base: base, directory: directory)
            // (the index may have been read again meanwhile: these rows are the old one's)
            if let places, index.version == self.index?.version { self.tiles[key] = places }
            return outcome
        }
        tileTasks[key] = task
        let outcome = await task.value
        tileTasks[key] = nil
        return outcome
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

    /// Bytes of the index or of a tile (the largest tile has 0.3 MB).
    nonisolated private static let maxBytes = 16 << 20

    /// The index: asked for each launch (an unchanged file costs a revalidation), the saved copy when offline.
    @concurrent
    static func fetchIndex(base: URL, directory: URL) async -> PlaceIndex? {
        let saved = directory.appendingPathComponent("index.json")
        var request = URLRequest(url: base.appendingPathComponent("index.json"))
        request.cachePolicy = .reloadRevalidatingCacheData
        request.timeoutInterval = 20
        if let (data, response) = try? await URLSession.shared.data(for: request, upTo: maxBytes),
           (response as? HTTPURLResponse)?.statusCode == 200, let index = try? PlaceParsing.index(data)
        {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: saved, options: .atomic)
            removeOtherBuilds(keeping: index.version, in: directory)
            return index
        }
        if let data = try? Data(contentsOf: saved) { return try? PlaceParsing.index(data) }
        return nil
    }

    @concurrent
    static func fetchTile(_ key: String, index: PlaceIndex, base: URL,
                          directory: URL) async -> ([MapPlace]?, TileOutcome)
    {
        guard PlaceParsing.isFileName(key), PlaceParsing.isFileName(index.version) else { return (nil, .failed) }
        let folder = directory.appendingPathComponent(index.version, isDirectory: true),
            name = PlaceParsing.fileName(tile: key)
        let file = folder.appendingPathComponent(name)
        if let data = try? Data(contentsOf: file), let places = try? PlaceParsing.places(
            tile: key,
            data: data,
            index: index
        ) {
            return (places, .loaded)
        }
        var request = URLRequest(url: base.appendingPathComponent(name))
        request.timeoutInterval = 30
        request.cachePolicy = .reloadRevalidatingCacheData // (a tile keeps its name from build to build)
        guard let (data, response) = try? await URLSession.shared.data(for: request, upTo: maxBytes) else { return (
            nil,
            .failed
        ) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return (nil, .updated) }
        guard status == 200 else { return (nil, .failed) }
        guard let places = try? PlaceParsing.places(tile: key, data: data, index: index) else { return (nil, .updated) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
        return (places, .loaded)
    }

    /// A new build of the data makes the old tiles useless.
    nonisolated private static func removeOtherBuilds(keeping version: String, in directory: URL) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey])
        else { return }
        for url in items where url.lastPathComponent != version && url.lastPathComponent != "index.json" {
            try? fm.removeItem(at: url)
        }
    }
}
