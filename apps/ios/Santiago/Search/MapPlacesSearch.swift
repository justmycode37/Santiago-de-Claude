import Foundation

/// The map's places for the search: the tiles `PlacesStore` has loaded, each made ready once.
final class MapPlacesSearch: SearchTiles {
    let store: PlacesStore
    private var ready: [String: BundledPlaces.Tile] = [:]
    /// The build of the data they are of.
    private var version: String?

    init(_ store: PlacesStore) {
        self.store = store
    }

    var kinds: [MapPlaceCategory] { store.kinds }
    var setState: PlaceSet.State { store.setState }
    func load(_ box: GeoBox) async {
        await store.loadBox(box)
    }
    func has(_ box: GeoBox) -> Bool {
        store.has(box)
    }

    func searchIndex() async -> BundledPlaces.Index {
        if version != store.version { (version, ready) = (store.version, [:]) }
        let build = version, now = store.loadedTiles
        ready = ready.filter { now[$0.key] != nil }
        let new = now.filter { ready[$0.key] == nil }
        if !new.isEmpty {
            let made = await Self.prepare(new)
            // (another build of the data may have come meanwhile: what was made of the old one is not kept)
            if build == store.version, build == version { ready.merge(made) { _, new in new } }
        }
        return .init(kinds: kinds, tiles: ready.keys.sorted().compactMap { ready[$0] })
    }

    @concurrent private static func prepare(_ tiles: [String: [MapPlace]]) async -> [String: BundledPlaces.Tile] {
        tiles.mapValues { BundledPlaces.Tile($0) }
    }
}
