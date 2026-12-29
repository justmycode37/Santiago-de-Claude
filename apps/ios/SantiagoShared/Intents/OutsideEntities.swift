import AppIntents

/// A place you saved, as Shortcuts, Siri, Spotlight and the widgets' settings offer it.
struct SavedPlaceEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Saved place")
    static let defaultQuery = SavedPlaceQuery()

    let place: OutsidePlace
    var id: String { place.id }
    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(place.title)",
            subtitle: place.detail.isEmpty ? nil : "\(place.detail)",
            image: AppSymbol
                .isOwn(place.symbol) ? .init(named: place.symbol, isTemplate: true) : .init(systemName: place.symbol)
        )
    }
}

#if !os(watchOS) // (Spotlight is the iPhone's)
    extension SavedPlaceEntity: IndexedEntity {}
#endif

struct SavedPlaceQuery: EntityStringQuery {
    init() {}
    private var all: [OutsidePlace] { OutsideStore.shared.state.places }
    /// (one that is no longer saved is still answered for, or a widget that had it would show others in its place)
    func entities(for ids: [String]) async throws -> [SavedPlaceEntity] {
        let state = OutsideStore.shared.state
        return ids.map { id in SavedPlaceEntity(place: state.places.first { $0.id == id } ?? state.missing(id)) }
    }
    func suggestedEntities() async throws -> [SavedPlaceEntity] {
        all.map(SavedPlaceEntity.init)
    }
    func entities(matching text: String) async throws -> [SavedPlaceEntity] {
        all.filter { $0.title.localizedStandardContains(text) || $0.detail.localizedStandardContains(text) }
            .map(SavedPlaceEntity.init)
    }
}

/// A stop with departures.
struct StopEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Stop")
    static let defaultQuery = StopQuery()

    let stop: OutsideStop
    var id: String { stop.uic }
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(
        title: "\(stop.name)",
        image: .init(systemName: "tram")
    ) }
}

/// Every stop of Switzerland by its name, from the list that comes with the app; offered at first: the one opened last and the large stations.
struct StopQuery: EntityStringQuery {
    init() {}
    static let large = [
        "8503000",
        "8507000",
        "8500010",
        "8501008",
        "8501120",
        "8506000",
        "8505000",
        "8506302",
        "8505300"
    ]

    func entities(for ids: [String]) async throws -> [StopEntity] {
        let pack = await PlatformStore.shared.pack(), store = OutsideStore.shared
        // (a stop that is no longer in the list is asked for all the same: the engine then says that it has no departures for it)
        return ids.map { id in StopEntity(stop: pack.flatMap { StopSearch.stop(id, in: $0) } ?? OutsideStop(
            uic: id,
            name: store.state.words.departures
        )) }
    }
    func suggestedEntities() async throws -> [StopEntity] {
        guard let pack = await PlatformStore.shared.pack() else { return [] }
        let last = OutsideStore.shared.lastStop?.uic
        return ([last].compactMap { $0 } + Self.large.filter { $0 != last })
            .compactMap { StopSearch.stop($0, in: pack) }.map(StopEntity.init)
    }
    func entities(matching text: String) async throws -> [StopEntity] {
        guard let pack = await PlatformStore.shared.pack() else { return [] }
        return StopSearch.find(text, in: pack).map(StopEntity.init)
    }
}
