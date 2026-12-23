import MapKit
import os

/// Picture tiles of a web map as a `MapShape` (`.tiles(…)`), kept on the phone (`TileStore`). Nearer than the service's
/// deepest zoom its last tiles are enlarged, as the web's map does. Keep one for as long as the app runs: a new one is
/// loaded anew.
nonisolated final class MapTiles: MKTileOverlay, @unchecked Sendable {
    private let store: TileStore
    private let deepest: Int
    private let rect: MKMapRect
    private let paused = OSAllocatedUnfairLock(initialState: false), missed = OSAllocatedUnfairLock(initialState: false)

    /// Nothing is loaded (the shape is not seen at this zoom, `MapShape.zooms`).
    var isPaused: Bool {
        get { paused.withLock { $0 } }
        set { paused.withLock { $0 = newValue } }
    }

    /// Whether some could not be fetched since it was last asked.
    func takeMissed() -> Bool { missed.withLock { was in defer { was = false }; return was } }

    /// - Parameters:
    ///   - deepest: the last zoom the service has pictures for
    ///   - box: where it has any; nothing is asked for outside
    init(_ store: TileStore, deepest: Int, box: GeoBox) {
        self.store = store
        self.deepest = deepest
        let a = MKMapPoint(CLLocationCoordinate2D(latitude: box.north, longitude: box.west)), b = MKMapPoint(CLLocationCoordinate2D(latitude: box.south, longitude: box.east))
        rect = MKMapRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
        super.init(urlTemplate: nil)
        tileSize = CGSize(width: 256, height: 256)
        minimumZ = 0
        maximumZ = 21
        canReplaceMapContent = false
    }

    /// A layer of the Swiss federal map service, transparent where it has nothing ("ch.astra.wanderland": the hiking routes).
    /// Its source belongs beside what shows it ("© swisstopo, SchweizMobil").
    static func swisstopo(_ layer: String, deepest: Int = 16) -> MapTiles {
        MapTiles(TileStore(name: layer, template: "https://wmts.geo.admin.ch/1.0.0/\(layer)/default/current/3857/{z}/{x}/{y}.png"), deepest: deepest,
                 box: GeoBox(west: 5.7, south: 45.6, east: 10.7, north: 48.0))
    }

    override var boundingMapRect: MKMapRect { rect }

    private struct Missing: Error {}

    override func loadTile(at path: MKTileOverlayPath, result: @escaping (Data?, (any Error)?) -> Void) {
        guard !isPaused else { result(TileStore.blank, nil); return }
        let key = TileStore.Key(z: path.z, x: path.x, y: path.y), up = max(0, path.z - deepest), store = store, missed = missed
        let answer = Answer(give: result)
        Task.detached(priority: .userInitiated) {
            guard let data = await store.tile(key.parent(up)) else {
                missed.withLock { $0 = true }
                answer.give(nil, Missing())
                return
            }
            answer.give(data.isEmpty ? TileStore.blank : TileStore.part(of: data, for: key, up: up) ?? TileStore.blank, nil)
        }
    }

    /// (MapKit takes the answer on any thread)
    private struct Answer: @unchecked Sendable { var give: (Data?, (any Error)?) -> Void }
}
