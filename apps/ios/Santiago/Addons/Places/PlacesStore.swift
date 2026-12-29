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
    @ObservationIgnored private var tileTasks: [String: Task<PlaceSet.Outcome, Never>] = [:]
    @ObservationIgnored private var recent: [String] = []
    @ObservationIgnored private var viewTask: Task<Void, Never>?
    /// How far the whole set is on this device (`loadSet`).
    private(set) var setState = PlaceSet.State.coming
    private let files: PlaceSet
    /// Tiles kept in memory (the ones in view stay).
    private let memoryLimit = 80
    @ObservationIgnored private var saidSomeFailedAt = Date.distantPast
    /// When the index in memory was read.
    @ObservationIgnored private var indexReadAt = Date.distantPast

    init(
        base: URL = PlacesSource.base,
        directory: URL = PlacesSource.cacheDirectory(),
        get: @escaping PlaceSet.Get = PlaceSet.overTheNet
    ) {
        files = PlaceSet(base: base, directory: directory, get: get)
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
    ///   - publicMap: only a view chosen by hand may request new tiles; else those of the whole set are read (`loadSet`)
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
        viewTask = Task { [weak self] in
            guard let self else { return }
            let keys = await self.loadBox(around, onlyKept: !publicMap)
            guard !Task.isCancelled else { return }
            let loaded = keys.compactMap { self.tiles[$0] }.flatMap { $0 }
            self.zoom = zoom
            self.shown = PlaceLayout.select(loaded, in: view, groups: groups, zoom: zoom)
        }
    }

    // MARK: Loading

    /// Loads the tiles that touch the box, those nearest to its middle first; → their keys (also those that could not be loaded).
    /// - Parameter onlyKept: only what is on this device already is read
    @discardableResult
    func loadBox(_ box: GeoBox, onlyKept: Bool = false) async -> [String] {
        guard let index = await loadIndex(onlyKept: onlyKept) else { return [] }
        let (keys, outcomes) = await loadTiles(box, index: index, onlyKept: onlyKept)
        if onlyKept { return keys }
        // Tiles of a newer build than the index this process read (the site was deployed while the app lived on): read the
        // index again, at most once a minute, and start over with its tiles. The web asks to reload the page here.
        if outcomes.contains(.updated), Date().timeIntervalSince(indexReadAt) > Self.indexRecheckSeconds {
            if index.version == self.index?.version { (self.index, tiles, recent) = (nil, [:], []) }
            guard let fresh = await loadIndex(onlyKept: false) else { return [] }
            return await loadTiles(box, index: fresh, onlyKept: false).keys
        }
        if outcomes.contains(.failed), Date().timeIntervalSince(saidSomeFailedAt) > 30 {
            saidSomeFailedAt = Date()
            say("Some places could not be loaded.")
        }
        return keys
    }

    private func loadTiles(_ box: GeoBox, index: PlaceIndex,
                           onlyKept: Bool) async -> (keys: [String], outcomes: Set<PlaceSet.Outcome>)
    {
        let keys = index.tiles(touching: box).map(\.key)
        let outcomes = await withTaskGroup(of: PlaceSet.Outcome.self) { group in
            for key in keys { group.addTask { await self.loadTile(key, index: index, onlyKept: onlyKept) } }
            var all: Set<PlaceSet.Outcome> = []
            for await o in group { all.insert(o) }
            return all
        }
        touch(keys)
        return (keys, outcomes)
    }

    // MARK: The whole set

    /// What is here already is used at once, with or without a network.
    func lookOnDevice() async {
        guard setState != .whole, let saved = await files.saved(),
              await files.missing(of: saved).isEmpty else { return }
        adopt(saved)
        setState = .whole
    }

    /// Loads the whole set, once a build, and looks for a newer build. Until that is whole the one before it stays in use.
    /// - Parameters:
    ///   - rounds: how often what could not be loaded is tried
    ///   - pause: between two of them
    func loadSet(rounds: Int = 3, pause: Duration = .seconds(60)) async {
        var using = await files.saved()
        if let saved = using, await !files.missing(of: saved).isEmpty { using = nil }
        if let using {
            adopt(using)
            setState = .whole
        } else { setState = .coming }
        for round in 0 ..< rounds {
            if round > 0 { try? await Task.sleep(for: pause) }
            // (away from the screen: it goes on at the next time, and is still on its way)
            guard !Task.isCancelled else { return }
            guard let new = await files.published() else { continue }
            guard new.index.version != using?.version else { return }
            if using == nil {
                guard await files.use(new.index, new.data) else { continue }
                adopt(new.index)
            }
            var outcome = await files.load(new.index)
            if outcome == .whole, await !files.missing(of: new.index).isEmpty { outcome = .failed }
            guard !Task.isCancelled else { return }
            switch outcome {
            case .whole:
                if using != nil {
                    // (all of it is here: only now does it take the other's place)
                    guard await files.use(new.index, new.data) else { continue }
                    adopt(new.index)
                }
                setState = .whole
                return
            case .heldBack: if using == nil { setState = .heldBack }; return
            case .failed, .updated: break
            }
        }
        if using == nil, !Task.isCancelled { setState = .failed }
    }

    private func adopt(_ new: PlaceIndex) {
        (failed, generated, indexReadAt) = (false, new.generated, Date())
        guard new.version != index?.version else { return }
        (index, tiles, recent) = (new, [:], [])
    }

    private func say(_ text: String) {
        notice = text
        noticeID += 1
    }

    /// How long an index is trusted before tiles of another build make the store read it again.
    static let indexRecheckSeconds: TimeInterval = 60

    /// The places loaded so far that are within the box, for the search.
    func loaded(in box: GeoBox) -> [[MapPlace]] {
        (index?.tiles(touching: box) ?? []).compactMap { tiles[$0.key] }
    }

    /// Whether every tile of the box is in memory.
    func has(_ box: GeoBox) -> Bool {
        guard let index else { return false }
        return index.tiles(touching: box).allSatisfy { tiles[$0.key] != nil }
    }

    private func loadIndex(onlyKept: Bool) async -> PlaceIndex? {
        if let index { return index }
        if onlyKept {
            guard let saved = await files.saved() else { return nil }
            // (a newer one may have come meanwhile)
            if index == nil { adopt(saved) }
            return index
        }
        if let indexTask { return await indexTask.value }
        let task = Task { [files] () -> PlaceIndex? in
            // (a whole set stays in use until a newer one is whole: `loadSet`; without a network the last one)
            let saved = await files.saved()
            if let saved, await files.missing(of: saved).isEmpty { return saved }
            guard let new = await files.published() else { return saved }
            await files.use(new.index, new.data)
            return new.index
        }
        indexTask = task
        let result = await task.value
        indexTask = nil
        if let result { adopt(result) } else {
            failed = true
            say("Places could not be loaded.") // tried again at the next call
        }
        return result
    }

    private func loadTile(_ key: String, index: PlaceIndex, onlyKept: Bool) async -> PlaceSet.Outcome {
        if tiles[key] != nil { return .whole }
        if let task = tileTasks[key] {
            let outcome = await task.value
            if outcome == .whole || onlyKept { return outcome }
        }
        let task = Task { [files] () -> PlaceSet.Outcome in
            let (places, outcome) = await files.tile(key, of: index, onlyKept: onlyKept)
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
}
