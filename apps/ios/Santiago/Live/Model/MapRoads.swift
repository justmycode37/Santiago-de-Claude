import CoreLocation
import Foundation

/// The map's tiles for the shared rules, which lay buses on the roads in them (engine/rust/crates/rules, `vehicle_map/roads.rs`).
/// Which tiles, for how long, and what road a bus is on is decided there. Here are the files. The map loads them, flat and in 3D:
/// for the buses nothing is loaded, they are only looked for on the phone.
final class MapRoads {
    /// A file that is on the phone; no data: there is no such tile.
    typealias Files = @concurrent @Sendable (URL) async -> Data?
    /// Seconds between two looks.
    private static let pause = 0.5

    private let files: Files
    private var laying: Task<Void, Never>?
    private var last: RoadsWire.View?, lookedAt = -Double.infinity

    /// - Parameter files: nil: the map's own
    init(files: @escaping Files = { MapFiles.shared.here($0) }) {
        self.files = files
    }

    /// The buses of this view are drawn next: which tiles they need, twice a second at most. One that was not there is due again some time.
    func look(_ view: LiveBox, at: CLLocationCoordinate2D, zoom: Double, isTilted: Bool, clock: Double) {
        let view = RoadsWire.View(at: VehicleBodies.point(at), clock: clock, loads: true, public: false,
                                  tilted: isTilted, view: view.corners, zoom: zoom)
        last = view
        if !(0 ..< Self.pause).contains(clock - lookedAt) { ask(view) }
    }
    private func ask(_ view: RoadsWire.View) {
        lookedAt = view.clock
        for w in RoadsWire.tiles(view)?.ask ?? [] where w.local {
            Task { [files] in await Self.bring(w, files, asOf: view.clock) }
        }
    }
    @concurrent private nonisolated static func bring(_ w: RoadsWire.Wanted, _ files: Files, asOf clock: Double) async {
        if let url = URL(string: w.address), let data = await files(url),
           RoadsWire.file(.init(file: data.base64EncodedString(), tile: w.tile)) == true { return }
        _ = RoadsWire.failed(.init(clock: clock, tile: w.tile))
    }

    /// Ways wait to be laid (`VehicleLayout.waysWait`), after their tiles were looked for: away from the main thread.
    func lay() {
        if let last { ask(last) }
        guard laying == nil else { return }
        laying = Task {
            await Self.layAll()
            laying = nil
        }
    }
    @concurrent private nonisolated static func layAll() async {
        while RoadsWire.lay() == true {}
    }
}
