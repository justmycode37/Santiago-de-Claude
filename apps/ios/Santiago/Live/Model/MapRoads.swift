import CoreLocation
import Foundation

/// The map's tiles for the shared rules, which lay buses on the roads in them (engine/rust/crates/rules, `vehicle_map/roads.rs`).
/// Which tiles, for how long, and what road a bus is on is decided there. Here are the files.
final class MapRoads {
    /// Whether a file may be loaded, or is only looked for on the phone: nil when it is not there.
    typealias Files = @concurrent @Sendable (_ url: URL, _ isLocal: Bool) async -> Data?

    private let files: Files
    private var laying: Task<Void, Never>?

    /// - Parameter files: nil: the map's own
    init(files: Files? = nil) {
        self.files = files ?? { await Self.ofTheMap($0, isLocal: $1) }
    }

    /// Which tiles the view needs. To be asked about once a second while buses are drawn: one that failed is due again some time.
    /// - Parameter isPublic: the view tells nothing of where they are: files may be loaded for it
    func look(_ view: LiveBox, at: CLLocationCoordinate2D, zoom: Double, isTilted: Bool, isPublic: Bool,
              clock: Double)
    {
        let view = RoadsWire.View(at: VehicleBodies.point(at), clock: clock, public: isPublic, tilted: isTilted,
                                  view: view.corners, zoom: zoom)
        guard let change = RoadsWire.tiles(view) else { return }
        for w in change.ask {
            Task { [files] in await Self.bring(w, files, asOf: clock) }
        }
    }
    @concurrent private nonisolated static func bring(_ w: RoadsWire.Wanted, _ files: Files, asOf clock: Double) async {
        if let url = URL(string: w.address), let data = await files(url, w.local),
           RoadsWire.file(.init(file: data.base64EncodedString(), tile: w.tile)) == true { return }
        _ = RoadsWire.failed(.init(clock: clock, tile: w.tile))
    }

    /// Ways wait to be laid (`VehicleLayout.waysWait`): away from the main thread.
    func lay() {
        guard laying == nil else { return }
        laying = Task {
            await Self.layAll()
            laying = nil
        }
    }
    @concurrent private nonisolated static func layAll() async {
        while RoadsWire.lay() == true {}
    }

    /// The files the map draws as well (`MapFiles`). No data: there is no such tile.
    @concurrent private nonisolated static func ofTheMap(_ url: URL, isLocal: Bool) async -> Data? {
        if isLocal { return MapFiles.shared.here(url) }
        guard let (data, status) = try? await MapFiles.shared.file(url),
              status == 200 || status == 204 else { return nil }
        return status == 204 ? Data() : data
    }
}
