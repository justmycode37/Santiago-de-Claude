import CoreLocation
import MapKit
import Observation
import SwiftUI

/// A list of places with pins on the map: a category's best ones, or the places a typed search found.
struct PlaceList: Equatable {
    var title: String
    /// What was searched for (a category's word, or the typed text).
    var text: String
    var category: SearchCategory?
    var places: [SearchResult]
    var loading: Bool
}

/// The search: what is typed, the combined results, the list of places with pins on the map, a pin dropped by hand, and
/// the history and saved places. One store, put into the environment in SantiagoApp.
@Observable
final class SearchStore {
    enum Status: Equatable { case idle, searching, done, unavailable }

    let history: SearchHistory
    let saved: SavedPlaces

    /// What is typed in the search field.
    private(set) var query = ""
    private(set) var results: [SearchResult] = []
    private(set) var status: Status = .idle
    /// The category the typed text names, offered as the first row.
    private(set) var typedCategory: SearchCategory?

    /// The places on the map as a list (a category, or a search's places); nil when none is on show.
    private(set) var list: PlaceList?
    /// The pins on the map, and which one is open.
    private(set) var pins: [SearchResult] = []
    var selectedID: String?

    /// While Home or Work is being set, the next place picked becomes it instead of an end of the trip.
    private(set) var assigning: SavedRole?
    /// Home or Work is waiting for a tap on the map.
    private(set) var pickingOnMap: SavedRole?
    /// A short note under the field ("Home saved").
    private(set) var notice: String?

    /// A dropped pin's name once it is known: the card shows this in place of the pin it was opened with.
    private(set) var renamed: [String: AppPlace] = [:]

    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var listTask: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var requestID = 0
    @ObservationIgnored private var listID = 0
    @ObservationIgnored private var sources = SearchRank.Sources()
    @ObservationIgnored private var arrivals = Set<String>()
    /// Enter was pressed before the typed text's search had answered: carried out once every source is in.
    @ObservationIgnored private var pendingSubmit = false

    init(history: SearchHistory = SearchHistory(), saved: SavedPlaces = SavedPlaces()) {
        self.history = history
        self.saved = saved
    }

    /// Connects the store to the app: where "here" is, the settings' history switch, the sheet's navigation.
    func attach(_ app: AppModel) {
        guard self.app !== app else { return }
        self.app = app
        history.isOn = { [weak app] in app?.settings.settings.searchHistory ?? true }
    }

    /// The trip has a start that was picked (not where you are).
    var startIsPicked: Bool { app?.from != nil }

    // MARK: Where the search measures from

    private var here: LatLon { app.map { LatLon($0.here) } ?? LatLon(lat: 46.948, lon: 7.4474) }
    private var gps: LatLon? { app?.location.location.map { LatLon($0.coordinate) } }
    private var middle: LatLon { app?.visibleRegion.map { LatLon($0.center) } ?? here }

    /// How far around the map's middle nearby places are looked for: the part of the map in view, 1 to 10 km.
    private var radiusKm: Double {
        guard let r = app?.visibleRegion else { return 1.5 }
        return min(max(hypot(r.span.longitudeDelta / 2 * 76, r.span.latitudeDelta / 2 * 111), 1), 10)
    }

    // MARK: Typing

    func setQuery(_ text: String) {
        query = text
        pendingSubmit = false
        searchTask?.cancel()
        requestID += 1
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty {
            results = []
            status = .idle
            typedCategory = nil
            return
        }
        typedCategory = SearchCategories.forText(q)
        status = .searching
        let id = requestID
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            await self?.run(q, id: id)
        }
    }

    private func run(_ text: String, id: Int) async {
        guard let app else { return }
        sources = SearchRank.Sources()
        arrivals = []
        let remote = PlaceCategory.withoutNearPhrase(text)
        let origin = here, center = middle, radius = radiusKm, client = app.kante
        let swiss = Task { [weak self] in
            let rows = try? await SwisstopoSearch.search(remote)
            self?.arrived("swiss", id: id, text: text) { $0.swisstopo = rows }
        }
        let kante = Task { [weak self] in
            let rows = await KanteSearch.search(remote, near: origin, client: client)
            self?.arrived("kante", id: id, text: text) { $0.kante = rows }
        }
        let online = Task { [weak self] in
            let answer = await Self.withTimeout(4) { try? await PhotonSearch.search(remote, center: center, origin: origin, radiusKm: radius) }
            self?.arrived("online", id: id, text: text) { $0.online = answer }
        }
        await swiss.value
        await kante.value
        await online.value
    }

    /// A source answered. The list is built once the stops and addresses are in, with places online if they came; those
    /// that come later join it (a slow answer never holds up the others).
    private func arrived(_ source: String, id: Int, text: String, _ apply: (inout SearchRank.Sources) -> Void) {
        guard id == requestID else { return }
        apply(&sources)
        let first = arrivals.isEmpty || !arrivals.isSuperset(of: ["swiss", "kante"])
        arrivals.insert(source)
        let core = arrivals.isSuperset(of: ["swiss", "kante"])
        if arrivals.count == 3 { publish(text, id: id); return }
        if core && first {
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(250)) // places online get a moment to arrive with the others
                self?.publish(text, id: id)
            }
        } else if core {
            publish(text, id: id)
        }
    }

    private func publish(_ text: String, id: Int) {
        guard id == requestID else { return }
        let combined = SearchRank.combine(text: text, sources)
        results = SearchRank.nudgeNearYou(text: text, list: combined, nearestFirst: sources.online?.category != nil, here: gps)
        if arrivals.count == 3 {
            status = sources.swisstopo == nil && sources.online == nil && sources.kante == nil ? .unavailable : .done
            fillPhotos(of: sources.kante ?? [], id: id)
            if pendingSubmit {
                pendingSubmit = false
                submitResults()
            }
        }
    }

    /// Photos for the engine's places that OpenStreetMap only links to Wikidata join their rows when they arrive.
    private func fillPhotos(of rows: [SearchResult], id: Int) {
        Task { [weak self] in
            let filled = await PlaceEnrichment.fillPhotos(rows)
            guard let self, id == self.requestID, !filled.isEmpty else { return }
            let byID = Dictionary(filled.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            self.results = self.results.map { row in
                guard let f = byID[row.id] else { return row }
                var r = row
                r.photo = f.photo
                r.photoIsLogo = f.photoIsLogo
                return r
            }
        }
    }

    nonisolated static func withTimeout<T: Sendable>(_ seconds: Double, _ op: @escaping @Sendable () async -> T?) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await op() }
            group.addTask { try? await Task.sleep(for: .seconds(seconds)); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    // MARK: Picking

    /// A result picked: Home or Work if one is being set; a place opens its card; a stop, address or town is the trip's
    /// destination.
    func pick(_ r: SearchResult) {
        if r.origin != .pin { history.record(place: r.historyPlace) }
        app?.detent = .half
        if let role = assigning {
            assign(role, r.appPlace)
            return
        }
        setQuery("")
        if r.isPlace { openCard(r) } else { plan(to: r.appPlace) }
    }

    func pick(history e: HistoryEntry) {
        switch e.item {
        case .place(let p): pick(p.searchResult)
        case .category(let c): if let cat = SearchCategories.fromHistory(c) { open(cat) }
        case .trip(let f, let t): plan(from: f.searchResult.appPlace, to: t.searchResult.appPlace)
        }
    }

    func pick(saved s: SavedPlace) {
        let r = s.p.searchResult
        if let role = assigning { assign(role, r.appPlace); return }
        setQuery("")
        // Home and Work are planned at once, a starred place as picking it in the list would
        if s.role == .fav { pick(r) } else { plan(to: r.appPlace) }
    }

    /// Plans a trip to a place: it becomes the destination, from where the trip starts now.
    func plan(to place: AppPlace) {
        guard let app else { return }
        app.to = place
        clearPins()
        if app.path.last != .journeys { app.open(.journeys) }
    }

    func plan(from: AppPlace, to: AppPlace) {
        guard let app else { return }
        app.from = from
        plan(to: to)
    }

    /// A place chosen from a list of places or from its pin on the map: it is remembered, and its card opens.
    func select(_ r: SearchResult) {
        if r.origin != .pin { history.record(place: r.historyPlace) }
        openCard(r)
    }

    /// A card for a place, on the map and in the sheet.
    func openCard(_ r: SearchResult) {
        guard let app else { return }
        cardOpened(r)
        focusAbove(r.position)
        if case .place = app.path.last { app.path.removeLast() }
        app.open(.place(r.appPlace))
    }

    /// The card of `r` is on show: its pin is the one lifted, and the only one unless a list is open.
    func cardOpened(_ r: SearchResult) {
        selectedID = r.id
        if !(list?.places.contains { $0.id == r.id } ?? false) { pins = [r] } else { pins = list?.places ?? [r] }
    }

    func cardClosed(id: String) {
        guard selectedID == id else { return }
        selectedID = nil
        pins = list?.places ?? []
    }

    func clearPins() {
        selectedID = nil
        pins = list?.places ?? []
    }

    // MARK: Lists of places

    /// Enter: a category the text names lists its best places; else, when the best result is a place and the search found
    /// more, those places; else the first result. While Home or Work is being set, the first result becomes it. The
    /// results of the text as typed are waited for (trip-ends.ts), never those of what was typed before.
    func submit() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return }
        if assigning == nil, let c = typedCategory { open(c); return }
        if status == .searching {
            pendingSubmit = true
            return
        }
        submitResults()
    }

    private func submitResults() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if assigning != nil {
            results.first.map(pick)
            return
        }
        let places = results.filter(\.isPlace)
        if results.first?.isPlace == true && places.count >= 2 {
            history.record(place: places[0].historyPlace)
            show(PlaceList(title: "“\(q)”", text: q, category: nil, places: Array(places.prefix(15)), loading: false))
            setQuery("")
        } else if let first = results.first {
            pick(first)
        }
    }

    /// A category: its best places in the part of the map in view, with their pins.
    func open(_ c: SearchCategory) {
        if c.key.hasPrefix("q:") || SearchCategories.byKey(c.key) != nil || c.query != nil {
            history.record(.category(HistoryCategory(key: c.key, label: c.label, query: c.key.hasPrefix("q:") ? c.query : nil)))
        }
        setQuery("")
        if c.opensEvents { app?.open(.languageCourses); return }
        load(c)
    }

    /// (again) the category's places around the map in view.
    func load(_ c: SearchCategory) {
        guard let app, let q = c.query else { return }
        listTask?.cancel()
        listID += 1
        let id = listID
        show(PlaceList(title: c.label, text: q, category: c, places: [], loading: true), fit: false)
        let origin = here, center = middle, radius = radiusKm, client = app.kante
        let view = app.visibleRegion
        listTask = Task { [weak self] in
            // the engine's places (photos, cuisine, hours known) and Photon's, as the search combines them
            async let online = Self.withTimeout(5) { try? await PhotonSearch.search(q, center: center, origin: origin, radiusKm: radius) }
            async let kante = KanteSearch.search(q, near: origin, client: client)
            let (o, k) = await (online, kante)
            guard let self, id == self.listID else { return }
            var combined = SearchRank.combine(text: q, .init(swisstopo: nil, online: o ?? PhotonSearch.PlaceAnswer(category: c.label, openNow: false, results: []), kante: k))
                .filter(\.isPlace)
            combined.sort { ($0.distance ?? .infinity) < ($1.distance ?? .infinity) }
            let found = Array(combined.prefix(30))
            func rank(_ list: [SearchResult]) -> [SearchResult] {
                list.map { r -> (SearchResult, Double) in
                    var score = SearchCategories.placeScore(r, km: origin.km(to: r.position), inView: view.map { Self.contains($0, r.position) } ?? true)
                    if c.key == "offices", r.title.range(of: "migra|einwohner|integration|population", options: [.regularExpression, .caseInsensitive]) != nil { score += 4 }
                    return (r, score)
                }.sorted { $0.1 > $1.1 }.prefix(15).map { var r = $0.0; r.category = SearchCategories.cuisineOr(r.category ?? ""); return r }
            }
            var places = o?.openNow == true ? PhotonSearch.openFirst(rank(found)) : rank(found)
            self.show(PlaceList(title: c.label, text: q, category: c, places: places, loading: false))
            // then again once OpenStreetMap's details (photos, hours, how well known) are in
            let better = await PlaceEnrichment.enrich(found)
            guard id == self.listID, better != found else { return }
            places = rank(better)
            if o?.openNow == true { places = PhotonSearch.openFirst(places) }
            self.update(places, id: id)
        }
    }

    nonisolated static func contains(_ r: MKCoordinateRegion, _ p: LatLon) -> Bool {
        abs(p.lat - r.center.latitude) <= r.span.latitudeDelta / 2 && abs(p.lon - r.center.longitude) <= r.span.longitudeDelta / 2
    }

    private func update(_ places: [SearchResult], id: Int) {
        guard id == listID, var l = list else { return }
        l.places = places
        list = l
        pins = places
    }

    private func show(_ l: PlaceList, fit shouldFit: Bool = true) {
        list = l
        pins = l.places
        selectedID = nil
        app?.detent = .half
        if shouldFit && !l.places.isEmpty { fit(l.places) }
    }

    func closeList() {
        listTask?.cancel()
        listID += 1
        list = nil
        pins = []
        selectedID = nil
    }

    // MARK: The map

    /// Shows the places: the camera takes them all in, a little above the middle (the sheet covers the lower part).
    func fit(_ places: [SearchResult]) {
        guard let app, !places.isEmpty else { return }
        let lats = places.map(\.position.lat), lons = places.map(\.position.lon)
        let span = max((lats.max()! - lats.min()!) * 1.5, (lons.max()! - lons.min()!) * 1.5, 0.006)
        let center = CLLocationCoordinate2D(latitude: (lats.max()! + lats.min()!) / 2 - span * 0.2, longitude: (lons.max()! + lons.min()!) / 2)
        withAnimation { app.camera = .region(MKCoordinateRegion(center: center, span: MKCoordinateSpan(latitudeDelta: span, longitudeDelta: span))) }
    }

    private func focusAbove(_ p: LatLon) {
        guard let app else { return }
        app.focus(CLLocationCoordinate2D(latitude: p.lat - 0.0016, longitude: p.lon), span: 0.01)
    }

    /// Long-press on the map: a pin, named by what stands there, with a card to go there from or to.
    func dropPin(at c: CLLocationCoordinate2D) {
        let at = LatLon(c)
        guard at.inSwitzerland, let app else { return }
        var r = SearchResult(id: String(format: "pin:%.5f,%.5f", at.lat, at.lon), title: "Dropped pin", kind: .address, origin: .pin, position: at)
        r.iconOverride = SearchIcon(symbol: "mappin", tint: .tang)
        openCard(r)
        Task { [weak self] in
            if let named = await self?.name(at: at, client: app.kante) {
                self?.rename(r, title: named.title, subtitle: named.subtitle)
            }
        }
    }

    /// What stands at a point: the engine's reverse geocoder (the nearest address), else Photon's.
    private func name(at p: LatLon, client: KanteClient) async -> (title: String, subtitle: String)? {
        var req = Kante_V1_ReverseRequest()
        req.pos = Kante_V1_Coord(p.coordinate)
        if let hit = try? await client.reverse(req), !hit.name.isEmpty {
            let far = p.metres(to: LatLon(hit.pos.coordinate))
            return (far > 80 ? "Near \(hit.name)" : hit.name, hit.hasDetail ? hit.detail : "")
        }
        if let title = try? await PhotonSearch.reverse(p) { return (title, "") }
        return nil
    }

    private func rename(_ r: SearchResult, title: String, subtitle: String) {
        var named = r
        named.title = title
        named.subtitle = subtitle
        renamed[r.id] = named.appPlace
        // The card reads the new name through latest(_:); its route in the sheet's path is left as it is, since
        // replacing it would rebuild that screen and every one above it.
        pins = pins.map { $0.id == r.id ? named : $0 }
    }

    /// The card's place with its name once the engine told it.
    func latest(_ p: AppPlace) -> AppPlace { renamed[p.id] ?? p }

    // MARK: Saved places

    func role(of p: AppPlace) -> SavedRole? { p.historyPlace.flatMap { saved.find($0)?.role } }

    /// Stars a place, or takes the star away. Home and Work are changed with "Set as".
    func toggleStar(_ p: AppPlace) {
        guard let hp = p.historyPlace, let found = saved.find(hp) else {
            if let hp = p.historyPlace, !saved.addFav(hp) { flash("You have saved as many places as fit.") }
            return
        }
        if found.role == .fav { saved.remove(found.id) }
    }

    func setRole(_ role: SavedRole, _ p: AppPlace) {
        guard let hp = p.historyPlace, saved.setRole(role, hp) else { return }
        flash("\(role.name) saved")
    }

    func startAssigning(_ role: SavedRole) {
        assigning = role
        pickingOnMap = nil
        setQuery("")
    }

    func cancelAssigning() {
        assigning = nil
        pickingOnMap = nil
    }

    /// "Pick a spot on the map": the next tap on the map is Home or Work.
    func pickOnMap(_ role: SavedRole) {
        pickingOnMap = role
        app?.detent = .peek
    }

    func mapTapped(_ c: CLLocationCoordinate2D) {
        guard let role = pickingOnMap, let app else { return }
        let at = LatLon(c)
        guard at.inSwitzerland else { flash("Pins can only be placed in Switzerland."); return }
        pickingOnMap = nil
        var r = SearchResult(id: String(format: "pin:%.5f,%.5f", at.lat, at.lon), title: "Dropped pin", kind: .address, origin: .pin, position: at)
        r.iconOverride = SearchIcon(symbol: "mappin", tint: .tang)
        Task { [weak self] in
            let named = await self?.name(at: at, client: app.kante)
            if let named { r.title = named.title; r.subtitle = named.subtitle }
            self?.assign(role, r.appPlace)
            app.detent = .half
        }
    }

    private func assign(_ role: SavedRole, _ p: AppPlace) {
        let other = saved.get(role == .home ? .work : .home)
        let displaced = other.flatMap { o in p.historyPlace.map { HistoryRules.samePlace(o.p, $0) } } == true
        setRole(role, p)
        if displaced, let other { flash("\(role.name) saved. It is no longer your \(other.role.name.lowercased()).") }
        assigning = nil
        setQuery("")
    }

    func flash(_ text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }
}
