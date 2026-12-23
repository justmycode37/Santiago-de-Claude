import Foundation

/// The map's places for the search: the tiles it has loaded, each made ready once.
extension PlacesStore: SearchTiles {
    func load(_ box: GeoBox) async { await loadBox(box) }

    func searchIndex() async -> BundledPlaces.Index {
        let now = loadedTiles
        searchTiles = searchTiles.filter { now[$0.key] != nil }
        let new = now.filter { searchTiles[$0.key] == nil }
        if !new.isEmpty {
            // (another build of the data may have come meanwhile: what was made of the old one is not kept)
            let made = await Self.prepare(new), build = version
            if build == version { searchTiles.merge(made) { _, new in new } }
        }
        return .init(kinds: kinds, tiles: searchTiles.keys.sorted().compactMap { searchTiles[$0] })
    }

    @concurrent private static func prepare(_ tiles: [String: [MapPlace]]) async -> [String: BundledPlaces.Tile] {
        tiles.mapValues { BundledPlaces.Tile($0) }
    }
}
