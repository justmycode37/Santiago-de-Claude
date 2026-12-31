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

/// Hands what the map is to be loaded ahead for to `MapAhead`, for tunnels, mountains and abroad: where the traveller is, and the ways they follow on the phone.
final class MapKeep {
    private let files = MapFiles.shared, path = NWPathMonitor()
    private lazy var ahead = MapAhead(files: files) { [path] in Self.isDear(path.currentPath) }
    private var watch: Task<Void, Never>?
    private var clearing: Task<Void, Never>?

    /// - Parameter isKept: false: there is no map of ours there
    func place(_ c: CLLocationCoordinate2D, speed: Double?, isKept: Bool) {
        files.located()
        guard isKept else { return }
        look()
        ahead.place(.init(c), speed: speed)
    }

    /// - Parameter parts: nil: they follow none any more
    func journey(_ parts: JourneyMapParts?) {
        look()
        let lines = parts?.lines ?? []
        ahead.journey(
            rides: lines.filter { $0.kind == .ride }.map { MapFilesWire.Point.line($0.coordinates) },
            stops: (parts?.legs ?? []).flatMap { [$0.calls.first, $0.calls.last] }
                .compactMap { $0.map { .init(CLLocationCoordinate2D(pair: $0.at)) } },
            walks: lines.filter { $0.kind != .ride }.map { MapFilesWire.Point.line($0.coordinates) }
        )
    }

    /// What failed for want of a network is tried again as soon as there is one.
    private func look() {
        guard watch == nil else { return }
        watch = Task { [weak self, path] in
            for await now in path where !Self.isDear(now) { self?.ahead.online() }
        }
    }

    func forgetPlace() {
        ahead.forgetPlace()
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
    private nonisolated static func isDear(_ path: NWPath) -> Bool {
        path.isConstrained || path.status != .satisfied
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
