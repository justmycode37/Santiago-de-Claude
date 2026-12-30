import CoreLocation
import MapLibre
import Network
import UIKit

extension MapFiles {
    /// The app's. (Not among the caches, which iOS clears when it likes.)
    nonisolated static let shared = MapFiles(
        root: .applicationSupportDirectory.appending(path: "MapFiles"),
        others: [.cachesDirectory.appending(path: "World")] // (the world in 3D keeps its tiles decoded: `TileFeed`)
    ) { url, since in
        #if DEBUG
            if UserDefaults.standard
                .bool(forKey: "santiago.map.offline") { throw URLError(.notConnectedToInternet) }
        #endif
        return try await TileFeed.load(url, since: since)
    }
}

/// Keeps the map round where the traveller is and along the journey they follow on the phone (`MapFiles`), for tunnels, mountains and abroad: Rust says
/// which files these are, and when a place is worth it.
final class MapKeep {
    private let files = MapFiles.shared
    private let policy = MapFilesWire.policy(.init(located: true))
    private var stay: MapFilesWire.Stay?
    /// What is kept, or on its way: one place and one journey, the next takes the place of the last.
    private var place: String?, journey: String?
    private var work: [MapFiles.Shelf: Task<Void, Never>] = [:]
    private var clearing: Task<Void, Never>?

    /// - Parameter isKept: false: there is no map of ours there
    func place(_ c: CLLocationCoordinate2D, speed: Double?, isKept: Bool) {
        files.located()
        guard isKept, let round = MapFilesWire.place(.init(
            at: .init(c),
            key: place,
            now: ProcessInfo.processInfo.systemUptime,
            speed: speed,
            stay: stay
        )) else { return }
        (stay, place) = (round.stay, round.key)
        guard let wanted = round.files else { return }
        keep(wanted, on: .place, after: policy?.placeAfterS ?? 0) { [weak self] in self?.place = nil }
    }

    func journey(_ id: String, _ parts: () -> MapFilesWire.Journey) {
        guard journey != id, let wanted = MapFilesWire.journey(parts()) else { return }
        journey = id
        keep(wanted, on: .journey, after: policy?.journeyAfterS ?? 0) { [weak self] in self?.journey = nil }
    }

    /// - Parameter failed: it is tried again when it is asked for again
    private func keep(_ wanted: [MapFilesWire.Wanted], on shelf: MapFiles.Shelf, after seconds: Double,
                      failed: @escaping () -> Void)
    {
        work[shelf]?.cancel()
        work[shelf] = Task { [files] in
            try? await Task.sleep(for: .seconds(seconds)) // (after what is seen)
            guard !Task.isCancelled else { return }
            var isDone = false
            if await !Self.isDear() { isDone = await files.keep(wanted, on: shelf) }
            if !isDone, !Task.isCancelled { failed() }
        }
    }

    /// The app may not know where the traveller is any more: what tells of it goes, and what is still on its way does not come.
    func forgetPlace() {
        work.removeValue(forKey: .place)?.cancel()
        (stay, place) = (nil, nil)
        files.forget()
        tidy()
    }

    /// Clears what MapLibre keeps of the map (hiking routes, and all of it before there was `MapFiles`) after something was forgotten. What was not
    /// done when the app ended is done at the next start.
    func tidy() {
        let last = clearing
        clearing = Task { [files] in
            await last?.value
            await Self.sweep(files)
            let gone = files.gone
            guard !gone.isEmpty else { return }
            try? await Task.sleep(for: .seconds(2)) // (after what is seen)
            let store = MLNOfflineStorage.shared
            // (the packs are read when they are first asked for)
            for _ in 0 ..< 50 where store.packs == nil { try? await Task.sleep(for: .milliseconds(100)) }
            guard let packs = store.packs else { return }
            do {
                for p in packs where p.state != .invalid { try await store.removePack(p) }
                try await store.clearAmbientCache()
                files.cleared(gone)
            } catch {} // (its sign stays: again at the next start)
        }
    }
    @concurrent private static func sweep(_ files: MapFiles) async {
        files.open()
        files.sweep()
    }

    /// Low Data Mode, or no network at all.
    static func isDear() async -> Bool {
        let watch = NWPathMonitor()
        defer { watch.cancel() }
        for await path in watch { return path.isConstrained || path.status != .satisfied }
        return true
    }
}

nonisolated extension MapFilesWire.Point {
    init(_ c: CLLocationCoordinate2D) {
        self.init(lat: c.latitude, lon: c.longitude)
    }
    static func line(_ all: [CLLocationCoordinate2D]) -> [Self] {
        all.map { Self($0) }
    }
}
