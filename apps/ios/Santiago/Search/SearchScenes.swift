#if DEBUG
    import CoreLocation
    import SwiftUI

    /// The search's scenes for `scripts/dev.sh shot` (App/DebugScene.swift), and what its previews show.
    enum SearchScenes {
        /// The app's search, once it is attached.
        weak static var store: SearchStore?

        static let all: [String: DebugScene.Run] = [
            // the search with answers of its own, for SantiagoUITests
            "search-stand-in": { app, addon in
                app.settings.settings.liveVehicles = false
                if let addon = Addon(rawValue: addon) { OutdoorScenes.addons?.install(addon) }
            },
            "search-start": { app, _ in fill(); start(app) },
            "search-first": { app, _ in start(app) },
            "search-newcomer": { app, _ in app.settings.settings.newcomer = true; start(app) },
            // search:Bern Gleis 7
            "search": { app, text in fill(); type(app, text.isEmpty ? "Bern" : text) },
            "search-place": { app, _ in fill(); type(app, "Migros Marktgasse") },
            "search-category": { app, _ in type(app, "pharmacy") },
            "search-none": { app, _ in type(app, "xqzvkw") },
            "search-set-home": { app, _ in store?.startAssigning(.home) },
            "search-pick-on-map": { app, _ in store?.startAssigning(.home); store?.pickOnMap(.saved(.home)) },
            // list:restaurants
            "list": { app, key in list(app, key) },
            "list-open-now": { app, key in
                list(app, key)
                await until { store?.list?.loading == false }
                store?.showOpenOnly(true)
            },
            "list-search-area": { app, key in
                list(app, key)
                await until { store?.list?.loading == false }
                store?.mapMovedByHand()
            },
            // place:Zytglogge
            "place": { app, name in await card(app, name.isEmpty ? "Restaurant Kornhauskeller Bern" : name) },
            "place-full": { app, name in
                await card(app, name.isEmpty ? "Restaurant Kornhauskeller Bern" : name); app.detent = .large
            },
            // a sight, with no network needed (for SantiagoUITests)
            "place-sight": { app, _ in
                app.settings.settings.liveVehicles = false
                let sight = KanteSearch.engineIcon("sight")
                var r = SearchResult(
                    title: "Zytglogge",
                    subtitle: "Attraction",
                    kind: sight.kind ?? .other,
                    origin: .kante,
                    position: LatLon(lat: 46.9480, lon: 7.4478)
                )
                (r.iconOverride, r.category) = (sight.icon, "Attraction")
                store?.openCard(r)
            },
            "place-stop": { app, _ in await card(app, "Bern, Zytglogge", stop: true) },
            "place-map": { app, _ in // one of the add-on "Places on the map", with all it can say
                var x = MapPlaceDetails()
                (x.a, x.h, x.f, x.pr, x.w, x.tw, x.e, x.c) = (
                    "Bahnhofplatz 10, 3011 Bern",
                    "Mo-Su 05:00-24:00",
                    "mixed",
                    "CHF 1.00",
                    "yes",
                    "yes",
                    1,
                    1
                )
                (x.ft, x.l, x.d, x.o) = (
                    "Behinderten-WC Fr. 1.-- oder Eurokey, Multifunktions-WC gratis",
                    "-1",
                    "Shown at the middle of the station, the exact spot is not recorded. · À côté des ascenseurs",
                    "SBB"
                )
                let category = MapPlaceCategory(group: "toilets", glyph: "wc", rank: 2, label: "Public toilet")
                app.open(.place(MapPlace(
                    tile: "scene",
                    index: 0,
                    row: PlaceRow(lon: 7.4391, lat: 46.9489, cat: 0, name: nil, details: x),
                    category: category
                ).appPlace(sources: ["OpenStreetMap"])))
                app.detent = .large
            },
            "place-pin": { app, _ in store?.dropPin(at: .init(latitude: 46.9512, longitude: 7.4386)) },
            "saved-bar": { _, _ in fill() },
            "saved-undo": { _, _ in
                fill()
                if let s = store?.saved.favs.first { store?.removeSaved(s) }
            },
            "saved-places": { _, _ in fill(); store?.page = .saved },
            "search-history": { _, _ in fill(); store?.page = .history },
        ]

        /// In the scenes "search-stand-in" and "timetable-stand-in" the app's place search: two sights, one station for all else, and no network.
        static var standIn: PlaceSearch? {
            guard ["search-stand-in", "timetable-stand-in"].contains(DebugScene.requested?.name) else { return nil }
            return PlaceSearch(
                engine: FewPlaces(),
                web: SearchWeb { _, _ in throw URLError(.notConnectedToInternet) },
                memory: AnswerMemory(),
                pictures: WikidataMemory()
            )
        }

        private nonisolated struct FewPlaces: SearchEngine {
            var isAvailable: Bool { true }
            var isAlone: Bool { false }
            var knownMeta: Kante_V1_Meta? { .init() }
            func ready() async -> Kante_V1_Meta? {
                knownMeta
            }
            func search(_ r: Kante_V1_SearchRequest, quiet: Bool) async throws -> Kante_V1_SearchResponse {
                // (one where the map begins, one far from there)
                for (name, town, at) in [
                    ("Zytglogge", "Bern", LatLon(lat: 46.9480, lon: 7.4478)),
                    ("Kapellbrücke", "Luzern", LatLon(lat: 47.0517, lon: 8.3073))
                ] where r.q == name {
                    return .with {
                        $0.results = [.with {
                            ($0.id, $0.name, $0.kind, $0.detail, $0.icon) = (
                                "poi:stand-in:\(name)",
                                name,
                                .poi,
                                "Attraction · \(town)",
                                "sight"
                            )
                            $0.pos = Kante_V1_Coord(at.coordinate)
                        }]
                    }
                }
                return .with {
                    $0.results = [.with {
                        ($0.id, $0.name, $0.kind, $0.modes, $0.distM) = (
                            "st:Parentch:1:sloid:3000",
                            "Zürich HB",
                            .station,
                            [.rail],
                            95_900
                        )
                        $0.pos = Kante_V1_Coord(LatLon(lat: 47.3779, lon: 8.5403).coordinate)
                    }]
                }
            }
            func reverse(_ r: Kante_V1_ReverseRequest) async throws -> Kante_V1_Place {
                throw KanteError(reason: .off)
            }
        }

        private static func start(_ app: AppModel) {
            app.searching = true
        }

        private static func type(_ app: AppModel, _ text: String) {
            start(app)
            store?.setQuery(text)
        }

        private static func list(_ app: AppModel, _ key: String) {
            if let c = SearchCategories.byKey(key.isEmpty ? "restaurants" : key) { store?.open(c) }
        }

        private static func card(_ app: AppModel, _ name: String, stop: Bool = false) async {
            guard let store else { return }
            let session = store.makeSession(.to)
            session.type(name)
            await session.searchNow { !stop }
            if let r = session.results.first(where: { !stop || $0.kind == .station }) { store.openCard(r) }
        }

        private static func until(_ done: () -> Bool) async {
            for _ in 0 ..< 60 where !done() { try? await Task.sleep(for: .milliseconds(250)) }
        }

        // MARK: Something to show

        static func place(_ title: String, _ sub: String, _ kind: SearchKind, _ lat: Double,
                          _ lon: Double) -> HistoryPlace
        {
            HistoryPlace(title: title, sub: sub, kind: kind.rawValue, origin: "kante", lat: lat, lon: lon, kanteID: nil)
        }

        /// Nothing saved, as on the first day.
        static func empty() {
            guard let store else { return }
            store.saved.list.forEach { store.saved.remove($0.id) }
        }

        /// Home, Work, a few stars and searches, when there are none.
        static func fill() {
            if let store { fill(store) }
        }
        static func pickOnMap(_ pick: MapPick) {
            store?.pickOnMap(pick)
        }

        static func star(_ store: SearchStore) {
            store.saved.addFav(place("Marzilibad", "Swimming pool", .sport, 46.9417, 7.4452))
        }

        static func fill(_ store: SearchStore) {
            if store.saved.count == 0 {
                store.saved.setRole(.home, place("Länggassstrasse 12", "3012 Bern", .address, 46.9527, 7.4325))
                store.saved.setRole(.work, place("Bundesplatz 3", "3011 Bern", .address, 46.9466, 7.4441))
                star(store)
                store.saved.addFav(place("Kornhausbibliothek", "Library", .building, 46.9486, 7.4474))
                if let swim = store.saved.favs.first { store.saved.setIcon(swim.id, "figure.pool.swim") }
                if let books = store.saved.favs.last { store.saved.setIcon(books.id, "book.fill"); store.saved.rename(
                    books.id,
                    "Library"
                ) }
            }
            if store.history.count == 0 {
                let bern = place("Bern", "Train, Tram, Bus", .station, 46.9488, 7.4391), thun = place(
                    "Thun",
                    "Train, Bus",
                    .station,
                    46.7549,
                    7.6295
                )
                store.history.record(place: thun)
                store.history.record(.trip(from: bern, to: thun))
                if let c = SearchCategories.byKey("supermarkets") { store.history.record(.category(HistoryCategory(
                    key: c.key,
                    label: c.label,
                    query: nil
                ))) }
                store.history.record(place: place("Zentrum Paul Klee", "Museum", .building, 46.9489, 7.4743))
            }
            if store.savedTrips?.list().isEmpty ?? true {
                store.savedTrips = SavedTrips(
                    list: { [.init(id: "1", title: "Bern → Zürich HB", subtitle: "Today · 14:05 – 15:10 · IC 8")] },
                    open: { _ in },
                    remove: { _ in nil }
                )
            }
        }

        /// A few places as a list has them.
        static let places: [SearchResult] = {
            func one(
                _ title: String,
                _ category: String,
                _ kind: SearchKind,
                _ m: Double,
                _ address: String,
                _ open: String?,
                _ isOpen: Bool?
            ) -> SearchResult {
                var r = SearchResult(
                    title: title,
                    subtitle: "\(category) · \(Distance.place(m)) · \(address)",
                    kind: kind,
                    origin: .place,
                    position: LatLon(lat: 46.948 + m / 1e5, lon: 7.444),
                    distance: m
                )
                (r.category, r.address, r.openText, r.openNow, r.fromOSM) = (category, address, open, isOpen, true)
                return r
            }
            return [one("Kornhauskeller", "Mediterranean", .food, 240, "Kornhausplatz 18", "Open · Closes 23:30", true),
                    one(
                        "Tibits Bern Bahnhof",
                        "Vegetarian",
                        .food,
                        410,
                        "Bahnhofplatz 10",
                        "Closed · Opens 11:00",
                        false
                    ),
                    one("Restaurant Rosengarten", "Swiss", .food, 1200, "Alter Aargauerstalden 31b", nil, nil)]
        }()

        /// A store of its own for a preview, with nothing kept on the device.
        static func preview(filled: Bool = true) -> (app: AppModel, search: SearchStore) {
            let name = "search-preview", defaults = UserDefaults(suiteName: name) ?? .standard
            defaults.removePersistentDomain(forName: name)
            let app = AppModel(), search = SearchStore(
                history: SearchHistory(defaults: defaults),
                saved: SavedPlaces(defaults: defaults)
            )
            search.attach(app)
            if filled { fill(search) }
            return (app, search)
        }
    }

    private struct SearchPreview<Content: View>: View {
        @State private var stores: (app: AppModel, search: SearchStore)
        let content: Content

        init(
            filled: Bool = true,
            then: (AppModel, SearchStore) -> Void = { _, _ in },
            @ViewBuilder content: () -> Content
        ) {
            let made = SearchScenes.preview(filled: filled)
            then(made.app, made.search)
            _stores = State(initialValue: made)
            self.content = content()
        }

        var body: some View {
            content.environment(stores.app).environment(stores.app.settings).environment(stores.app.location)
                .environment(stores.search)
        }
    }

    #Preview("Search, empty") { SearchPreview { SearchContent() } }
    #Preview("Search, first time") { SearchPreview(filled: false) { SearchContent() } }
    #Preview("Search, setting home") { SearchPreview(then: { $1.startAssigning(.home) }) { SearchContent() } }
    #Preview("Place list") { SearchPreview { PlaceListView(list: PlaceList(
        title: "Restaurants",
        text: "restaurant",
        places: SearchScenes.places
    )) } }
    #Preview("Place list, large text") {
        SearchPreview { PlaceListView(list: PlaceList(
            title: "Restaurants",
            text: "restaurant",
            places: SearchScenes.places
        )) }.dynamicTypeSize(.accessibility5)
    }
    #Preview("Place list, loading") { SearchPreview { PlaceListView(list: PlaceList(
        title: "Restaurants",
        text: "restaurant",
        loading: true
    )) } }
    #Preview("Place list, none") { SearchPreview { PlaceListView(list: PlaceList(
        title: "Restaurants",
        text: "restaurant",
        openNow: true
    )) } }
    #Preview("Place card") { SearchPreview { PlaceSheet(place: SearchScenes.places[0].appPlace) } }
    #Preview("Place card, dark, large text") {
        SearchPreview { PlaceSheet(place: SearchScenes.places[0].appPlace) }.dynamicTypeSize(.accessibility3)
            .preferredColorScheme(.dark)
    }
    #Preview("Saved places") { SearchPreview { NavigationStack { SavedPlacesScreen() } } }
    #Preview("Search history") { SearchPreview { NavigationStack { SearchHistoryScreen() } } }
    #Preview("Saved bar") { SearchPreview { SavedPlacesBar() } }
#endif
