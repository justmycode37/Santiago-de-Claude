import MapLibre

/// Picture tiles of a web map as a `MapShape` (`.tiles(…)`). MapLibre keeps those seen on the phone (`kept`; the map itself: `MapFiles`), and
/// enlarges the service's last ones nearer than its deepest zoom.
nonisolated struct MapTiles: Hashable, Sendable {
    /// Bytes at most, of all of them.
    static let kept: UInt = 50_000_000

    /// The address with `{z}`, `{x}` and `{y}`.
    var template: String
    /// The last zoom the service has pictures for.
    var deepest: Int
    /// Where it has any; nothing is asked for outside.
    var box: GeoBox
    /// Who they are from. Say it beside what shows them too.
    var source: String

    /// A layer of the Swiss federal map service, transparent where it has nothing ("ch.astra.wanderland": the hiking routes).
    /// Its source belongs beside what shows it ("© swisstopo, SchweizMobil").
    static func swisstopo(_ layer: String, deepest: Int = 16) -> MapTiles {
        MapTiles(
            template: "https://wmts.geo.admin.ch/1.0.0/\(layer)/default/current/3857/{z}/{x}/{y}.png",
            deepest: deepest,
            box: GeoBox(west: 5.7, south: 45.6, east: 10.7, north: 48.0),
            source: "© swisstopo"
        )
    }
}
