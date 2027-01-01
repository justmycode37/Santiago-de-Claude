import CoreLocation
import Network
import UIKit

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

    /// Deletes what was forgotten, and what versions before this one kept of the map (`MapFiles.before`). What was not done when the app ended is done at the next start.
    func tidy() {
        let last = clearing
        clearing = Task { [files] in
            await last?.value
            await Self.sweep(files)
        }
    }
    @concurrent private static func sweep(_ files: MapFiles) async {
        files.open()
        files.sweep()
        for old in MapFiles.before { try? FileManager.default.removeItem(at: old) }
        files.cleared(files.gone)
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
