import AppIntents

/// A place you saved, as Shortcuts, Siri, Spotlight and the widgets' settings offer it.
struct SavedPlaceEntity: AppEntity, IndexedEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Saved place")
    static let defaultQuery = SavedPlaceQuery()

    let place: OutsidePlace
    var id: String { place.id }
    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(place.title)", subtitle: place.detail.isEmpty ? nil : "\(place.detail)", image: AppSymbol.isOwn(place.symbol) ? .init(named: place.symbol, isTemplate: true) : .init(systemName: place.symbol))
    }
}

struct SavedPlaceQuery: EntityStringQuery {
    init() {}
    private var all: [OutsidePlace] { OutsideStore.shared.state.places }
    func entities(for ids: [String]) async throws -> [SavedPlaceEntity] { ids.compactMap { id in all.first { $0.id == id }.map(SavedPlaceEntity.init) } }
    func suggestedEntities() async throws -> [SavedPlaceEntity] { all.map(SavedPlaceEntity.init) }
    func entities(matching text: String) async throws -> [SavedPlaceEntity] {
        all.filter { $0.title.localizedStandardContains(text) || $0.detail.localizedStandardContains(text) }.map(SavedPlaceEntity.init)
    }
}

/// A stop with departures.
struct StopEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Stop")
    static let defaultQuery = StopQuery()

    let stop: OutsideStop
    var id: String { stop.uic }
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(stop.name)", image: .init(systemName: "tram")) }
}

/// Every stop of Switzerland by its name, from the list that comes with the app; offered at first: the one opened last and the large stations.
struct StopQuery: EntityStringQuery {
    init() {}
    static let large = ["8503000", "8507000", "8500010", "8501008", "8501120", "8506000", "8505000", "8506302", "8505300"]

    func entities(for ids: [String]) async throws -> [StopEntity] {
        guard let pack = await PlatformStore.shared.pack() else { return [] }
        return ids.compactMap { StopSearch.stop($0, in: pack) }.map(StopEntity.init)
    }
    func suggestedEntities() async throws -> [StopEntity] {
        let last = OutsideStore.shared.lastStop?.uic
        return try await entities(for: [last].compactMap { $0 } + Self.large.filter { $0 != last })
    }
    func entities(matching text: String) async throws -> [StopEntity] {
        guard let pack = await PlatformStore.shared.pack() else { return [] }
        return StopSearch.find(text, in: pack).map(StopEntity.init)
    }
}
