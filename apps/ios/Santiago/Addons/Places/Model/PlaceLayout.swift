import Foundation

/// Which places the map gets, and from which zoom. The map's engine thins them, and says how large they are and which have their names
/// (engine/rust/crates/map/src/transit/mod.rs).
nonisolated enum PlaceLayout {
    /// Places show from this zoom (the web map's, `MapZoom`).
    static let minZoom = 12.5

    /// The places of the groups shown inside `box`, the better-ranked first. (Of more than `limit` no more would have room.)
    static func select(
        _ places: [MapPlace],
        in box: GeoBox,
        groups: Set<MapGroup>,
        limit: Int = 2000
    ) -> [MapPlace] {
        Array(places
            .filter { groups.contains($0.group) && $0.category.glyph != "sign" && box.contains(
                lon: $0.row.lon,
                lat: $0.row.lat
            ) }
            .sorted { ($0.order, $0.id) < ($1.order, $1.id) }
            .prefix(limit))
    }
}
