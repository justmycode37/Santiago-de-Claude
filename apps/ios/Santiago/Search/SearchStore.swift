import CoreLocation
import MapKit
import Observation
import SwiftUI

/// The search: what is typed and found (`SearchSession`), the history and the saved places, the places shown on the map as a
/// list with pins (SearchStore+Places.swift), Home and Work being set (SearchStore+Saved.swift). One store, put into the
/// environment in SantiagoApp.
@Observable
final class SearchStore {
    let history: SearchHistory
    let saved: SavedPlaces

    /// What is typed in the search field, and the category it names, offered as the first row.
    private(set) var query = ""
    private(set) var typedCategory: SearchCategory?
    /// Enter was pressed before there were rows: the best one is taken once it is certain.
    private(set) var isSubmitting = false
    /// The rows found for it, and what to say while there are none.
    private(set) var session: SearchSession
    /// The lines on the way nearby that the typed text names ("Bus 10").
    private var foundLines: [LineSearch.Group] = []

    // (the ones below are set by the store's own files only)

    /// The places on the map as a list (a category, or a search's places); nil when none is on show.
    var list: PlaceList? { didSet { if list == nil { tripUnder = nil } } }
    /// The trip that was open as the list took its place: a place chosen from the list is another destination of it.
    @ObservationIgnored var tripUnder: TripUnder?
    struct TripUnder {
        var from: AppPlace?
        var to: AppPlace
        var via: JourneyVia?
        var query: JourneyTimeQuery
    }
    /// The pins on the map, and which one is open.
    var pins: [SearchResult] = []
    var selectedID: String?
    /// The map was moved by hand while a list is on show: "Search this area" is offered.
    var areaOffered = false
    /// While Home, Work or a new favourite is being set, the next place picked becomes it instead of an end of the trip.
    var assigning: SavedRole?
    /// What the next tap on the map sets.
    var pickingOnMap: MapPick?
    /// Told the spot of a pick `.underWay`.
    @ObservationIgnored var spotPicked: ((AppPlace) -> Void)?
    /// The page to go back to once it has one, what was open over the map, and the page its trip came from.
    @ObservationIgnored var pageBefore: AppPage?
    @ObservationIgnored var mapBefore: [SheetRoute] = []
    @ObservationIgnored var tripBefore: AppPage?
    /// The hiking add-on is on: "Hikes" is a category.
    var offersHikes = false
    /// The ski add-on is on: "Ski day" is one too.
    var offersSkiDay = false
    /// The spot was tapped, and what stands there is being looked up.
    var isNamingSpot = false
    @ObservationIgnored var spotTask: Task<Void, Never>?
    /// The moved pin stays on the map until journeys go there (MovedPin.swift).
    var moved: MovedPin?
    @ObservationIgnored var isPlacingMoved = false
    @ObservationIgnored var moveTask: Task<Void, Never>?
    /// A short note over the sheet ("Home saved").
    private(set) var notice: SearchNotice?
    /// Counts up where the search field is to be typed in at once (opened from outside).
    var wantsField = 0
    /// The screens opened over the search: the saved places, the search history.
    var page: SearchPage? { didSet { if page != nil, oldValue == nil { Haptics.answer(.open) } } }
    /// A dropped pin's name once it is known: the card shows this in place of the pin it was opened with.
    var renamed: [String: AppPlace] = [:]

    /// Finds the platforms of a station for "Bern Gleis 7", once the stops that come with the app are read.
    @ObservationIgnored private var platforms: KanteSearch.PlatformFinder?
    /// Shows a line's vehicles on the map; the line rows are offered once this is set.
    @ObservationIgnored var openLine: ((LineSearch.Group) -> Void)?
    /// The journeys you saved, listed in the search and with the saved places.
    var savedTrips: SavedTrips?

    @ObservationIgnored weak var app: AppModel?
    /// The map before a departure's vehicle was opened.
    @ObservationIgnored private(set) var mapReturn: MapReturn?
    @ObservationIgnored var listTask: Task<Void, Never>?
    @ObservationIgnored var listID = 0
    @ObservationIgnored private var tiles: MapPlacesSearch?
    @ObservationIgnored private var engine = LiveSearchEngine(.shared)
    @ObservationIgnored private(set) var places: PlaceSearch
    @ObservationIgnored private var connection: ConnectionWatch?
    @ObservationIgnored private var sessions = NSHashTable<SearchSession>.weakObjects()
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var noticeCount = 0
    /// A shared place on its way to a plan; the next link from outside stops it.
    @ObservationIgnored var sharedTask: Task<Void, Never>?
    @ObservationIgnored private var lineTask: Task<Void, Never>?
    @ObservationIgnored private var linesFor: (text: String, at: Double)?
    @ObservationIgnored private var vehicles: [GeoBox: (at: Double, all: [Kante_V1_Vehicle])] = [:]

    /// The place search the tests put in place of the app's.
    @ObservationIgnored private let given: PlaceSearch?

    init(
        history: SearchHistory = SearchHistory(),
        saved: SavedPlaces = SavedPlaces(),
        places given: PlaceSearch? = nil
    ) {
        self.history = history
        self.saved = saved
        #if DEBUG
            let given = given ?? SearchScenes.standIn
        #endif
        self.given = given
        let places = given ?? Self.placeSearch(engine)
        self.places = places
        session = SearchSession(env: .init(places: places, context: { SearchContext.bern }))
    }

    private static func placeSearch(_ engine: LiveSearchEngine) -> PlaceSearch {
        PlaceSearch(engine: engine, memory: AnswerMemory())
    }

    /// Connects the store to the app: where "here" is, the settings' history switch, the sheet's navigation, the network.
    func attach(_ app: AppModel) {
        guard self.app !== app else { return }
        self.app = app
        #if DEBUG
            SearchScenes.store = self
        #endif
        mapReturn = MapReturn(map: app.map)
        app.whenMapIsTaken = { [weak self] in self?.mapIsTaken(ofList: $0) }
        app.closeSearchPage = { [weak self] in
            defer { self?.page = nil }
            return self?.page != nil
        }
        history.isOn = { [weak app] in app?.settings.settings.searchHistory ?? true }
        history.whenCleared = { [weak self] in
            self?.closeNotice() // (its "Undo" may be of what is erased now)
            PlaceImages.forget()
            ExploreGallery.shared.forget()
            NowKept.forget()
            NearbyKept.forget()
            OutsideMemory.clear()
        }
        saved.roleNames = { [.home: AppText.string("Home"), .work: AppText.string("Work")] }
        KindWord.inSentence = { AppText.language.code == "de" ? AppText.string($0) : AppText.string($0).lowercased() }
        savedTrips = SavedTrips(app)
        engine = LiveSearchEngine(app.kante)
        places = given ?? Self.placeSearch(engine)
        if connection == nil {
            let watch = ConnectionWatch()
            watch.cameBack = { [weak self] in
                guard let engine = self?.engine else { return }
                engine.wake()
                self?.sessions.allObjects.forEach { $0.networkCameBack() }
            }
            connection = watch
        }
        session = makeSession(.to)
        Task { [weak self] in
            if let pack = await PlatformStore.shared.pack() { self?.platforms = KanteSearch.finder(pack) }
        }
        app.map
            .onUserGesture(self) { [weak self] gesture in
                if gesture == .pan || gesture == .zoom { self?.mapMovedByHand() }
            }
    }

    /// Whether the add-on "Community events" is on: "Language courses" is its category.
    @ObservationIgnored var hasEvents: () -> Bool = { true }

    /// The words of the app are another language's now: the rows on show are made again with them.
    func languageChanged() {
        sessions.allObjects.forEach { $0.searchAgain() }
    }

    /// A search deadline can expire while the first timetable is downloading.
    func engineOpened() {
        sessions.allObjects.forEach { $0.engineOpened() }
        if linesFor?.text == typed, foundLines.isEmpty {
            linesFor = nil
            lookForLines()
        }
    }

    /// The map's places answer in the search too.
    func use(_ places: PlacesStore) {
        if tiles?.store !== places { tiles = MapPlacesSearch(places) }
    }

    /// The whole set of places has come, or will not: what said that it was awaited looks again.
    func placesCame() {
        sessions.allObjects.forEach { $0.placesCame() }
        if let l = list, l.places.isEmpty, !l.loading, l.waitsForPlaces, let c = l.category { load(c) }
    }

    /// A search of its own for a field ("from", "via"), with everything this one knows. Whoever shows it keeps it.
    func makeSession(_ field: SearchField) -> SearchSession {
        let s = SearchSession(field: field, env: SearchEnvironment(
            places: places, tiles: TilesLink(store: self), platforms: { [weak self] in
                guard let self else { return nil }
                return platforms
            },
            context: { [weak self] in self?.context ?? .bern }, isOnline: { [weak self] in self?.isOnline ?? true }
        ))
        sessions.add(s)
        return s
    }

    /// The map's places, whichever store has them by now.
    private final class TilesLink: SearchTiles {
        weak var store: SearchStore?
        init(store: SearchStore) {
            self.store = store
        }
        var kinds: [MapPlaceCategory] { store?.tiles?.kinds ?? [] }
        var setState: PlaceSet.State { store?.tiles?.setState ?? .coming }
        func load(_ box: GeoBox, onlyKept: Bool) async {
            await store?.tiles?.load(box, onlyKept: onlyKept)
        }
        func searchIndex() async -> BundledPlaces.Index {
            await store?.tiles?.searchIndex() ?? .empty
        }
    }

    var isOnline: Bool { connection?.isOnline ?? true }
    /// The trip has a start that was picked (not where you are).
    var startIsPicked: Bool { app?.from != nil }

    /// Where the search looks and measures from.
    var context: SearchContext {
        guard let app else { return .bern }
        let start = app.from.map { LatLon($0.coordinate) }, gps = app.location.location.map { LatLon($0.coordinate) }
        if let r = app.map.region {
            return SearchContext(
                gps: gps,
                center: LatLon(r.center),
                view: SearchArea(r),
                start: start,
                byHand: app.publicPlaceMap
            )
        }
        let c = SearchContext(around: LatLon(app.here))
        return SearchContext(gps: gps, center: c.center, view: c.view, start: start)
    }

    // MARK: Typing

    /// The query without the spaces around it.
    var typed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    func setQuery(_ text: String) {
        query = text
        typedCategory = typed.isEmpty ? nil : SearchCategories.forText(
            typed,
            events: hasEvents(),
            hiking: offersHikes,
            skiing: offersSkiDay
        )
        session.type(text)
        lookForLines()
    }

    /// "Try again": the engine is asked at once, also when it rests after a failure.
    func searchAgain() {
        engine.wake()
        session.again()
    }

    /// The arrow of a row: its name goes into the field, to type on from there.
    func fill(_ r: SearchResult) {
        setQuery(session.fill(r))
    }

    var savedMatches: [SavedPlace] { suggestions.saved }
    var historyMatches: [HistoryEntry] { suggestions.recent }

    private var suggestions: (saved: [SavedPlace], recent: [HistoryEntry]) {
        guard !typed.isEmpty else { return ([], []) }
        let allowed = historyFilter
        let recent = history.recent(.max) { e in
            guard allowed(e) else { return false }
            switch e.item {
            case .place: return true
            case .category(let c): return self.typedCategory?.key != c.key
            case .trip: return !self.startIsPicked
            }
        }
        return SearchRank.suggestions(typed, results: session.results, saved: assigning == nil ? saved.list : [],
                                      recent: recent, now: SearchHistory.now())
    }

    /// What of the history is offered: nothing that is saved, and only places while Home or Work is being set.
    var historyFilter: HistoryLog.Filter {
        let unsaved = saved.notSaved(), placesOnly = assigning != nil
        return { e in
            if case .place = e.item { return unsaved(e) }
            return !placesOnly
        }
    }

    /// Enter: the line the text names; else the category; else the row on top that is saved or recent; else, when the best
    /// result is a place and there are more, those on the map; else the first result. The rows of the text as typed are waited
    /// for, never those of what was typed before.
    func submitTyped() {
        let q = typed
        if q.isEmpty { return }
        Task { [weak self] in
            guard let self else { return }
            guard typed == q else { return }
            let choice = SearchFlow.Selection(assigning: assigning != nil, line: !lines.isEmpty,
                                              category: typedCategory != nil, waiting: true)
            switch SearchFlow.select(choice)?.action {
            case "line": choose(lines[0]); return
            case "category": open(typedCategory!); return
            case "wait": break
            default: return
            }
            isSubmitting = true
            // (a saved or recent row is taken only when none of the results is that place, so those have to be complete)
            let accepted = await session.submit { self.savedMatches.isEmpty && self.historyMatches.isEmpty }
            isSubmitting = false
            guard accepted, typed == q else { return }
            switch SearchEnter.row(
                saved: savedMatches,
                history: historyMatches,
                results: session.results,
                assigning: assigning != nil
            ) {
            case .saved(let s): pick(saved: s)
            case .history(let e): pick(history: e)
            case .places: showPlaces()
            case .result(let r): pick(r)
            case nil: Haptics.play(.warning) // (what was typed finds nothing: the page says it)
            }
        }
    }

    // MARK: Lines

    var lines: [LineSearch.Group] { openLine == nil || assigning != nil || linesFor?.text != typed ? [] : foundLines }

    func choose(_ line: LineSearch.Group) {
        setQuery("")
        openLine?(line)
    }

    private func lookForLines() {
        let q = typed, now = ProcessInfo.processInfo.systemUptime
        lineTask?.cancel()
        guard openLine != nil, assigning == nil, let line = LineSearch.query(q), engine.isAvailable,
              let kante = app?.kante
        else {
            linesFor = nil
            foundLines = []
            return
        }
        let from = context.origin(for: .from)
        guard let plan = LineSearch.windows(from) else { return }
        if let was = linesFor, was.text == q, now - was.at < plan.refresh / 1000 { return }
        linesFor = nil
        foundLines = []
        lineTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(plan.delay))
            if Task.isCancelled { return }
            let found = await LineSearch.find(line, from: from) { box in await self?.vehicles(
                in: box,
                kante,
                cache: plan.cache / 1000
            ) }
            guard let self, !Task.isCancelled, typed == q else { return }
            linesFor = (q, ProcessInfo.processInfo.systemUptime)
            foundLines = found
        }
    }

    /// The vehicles in a box, those of the last 20 seconds again without asking.
    private func vehicles(in box: GeoBox, _ kante: KanteClient, cache: Double) async -> [Kante_V1_Vehicle]? {
        let key = box.rounded, now = ProcessInfo.processInfo.systemUptime
        if let kept = vehicles[key], now - kept.at < cache { return kept.all }
        var r = Kante_V1_VehiclesRequest()
        r.bbox = key.bbox
        guard let answer = try? await kante.cachedVehicles(r) else { return nil }
        if vehicles.count > 8 { vehicles = [:] }
        vehicles[key] = (now, answer.vehicles)
        return answer.vehicles
    }

    // MARK: Picking

    /// A result picked: Home or Work if one is being set; a place opens its card; a stop, address or town is the trip's
    /// destination.
    func pick(_ r: SearchResult) {
        pick(r, direct: false)
    }

    private func pick(_ r: SearchResult, direct: Bool) {
        app?.detent = .half
        if let role = assigning { assign(role, r.appPlace); return }
        setQuery("")
        switch SearchFlow.select(.init(first: true, place: r.isPlace, tap: true, direct: direct))?.action {
        case "card": select(r)
        case "choose": plan(to: r.appPlace)
        default: break
        }
    }

    func pick(history e: HistoryEntry) {
        if assigning != nil {
            guard case .place = e.item else { return } // (a category or a trip is nobody's home)
        }
        switch e.item {
        case .place(let p): pick(p.searchResult)
        case .category(let c):
            if let cat = SearchCategories.fromHistory(c, events: hasEvents()) { open(cat) }
            else { history.remove(e.id) }
        case .trip(let f, let t): plan(from: f.searchResult.appPlace, to: t.searchResult.appPlace)
        }
    }

    func pick(saved s: SavedPlace) {
        pick(s.p.searchResult, direct: s.role != .fav)
    }

    private var ends: TripEnds? { app.map { TripEnds(trip: $0, history: history) } }

    /// Plans a trip to a place: it becomes the destination, from where the trip starts now.
    func plan(to place: AppPlace) {
        guard let app, let ends else { return }
        // (the page is not that trip's any more, and the trip over: it goes on from where it started, at the time and by the stops chosen for it)
        guard var before = tripUnder, app.page == .map, !app.isTripOpen, app.journeys.followedID == nil,
              app.to == nil || app.to?.id == before.to.id else { return showJourneys(ends.choose(place)) }
        guard !place.isSameEnd(as: before.from) else { return flash(Self.sameEnds) }
        (app.from, app.to) = (before.from, nil)
        let isTrip = ends.choose(place)
        // (a time that is over by now, as the app slept with the list open, is now)
        (app.journeys.query, app.journeys.via) = (
            before.query.date.map { $0 < AppClock.now } == true ? .init() : before.query,
            before.via
        )
        // (the next one of the list is another destination of it too)
        before.to = place
        tripUnder = before
        showJourneys(isTrip)
    }

    /// Plans a trip of before again, leaving now.
    func plan(from: AppPlace, to: AppPlace) {
        if let ends { showJourneys(ends.choose(from: from, to: to)) }
    }

    /// A place put into the trip's start or destination on its card or the timetable; what is chosen there besides stays. False, and said
    /// so, where both would be one spot.
    @discardableResult
    func fill(start: Bool, with place: AppPlace) -> Bool {
        filled(ends?.fill(start: start, with: place))
    }

    /// Both ends of a trip of before, on the timetable.
    @discardableResult
    func fill(from: AppPlace, to: AppPlace) -> Bool {
        filled(ends?.fill(from: from, to: to))
    }

    /// The way back, on the trip's card; nil, and said so, where both ends would be one spot.
    func swapEnds() -> TripEnds.Swapped? {
        guard let swapped = ends?.swap(here: app?.location.location.map { .currentLocation($0.coordinate) })
        else { return nil }
        if swapped == .sameSpot { flash(Self.sameEnds); return nil }
        // (the way back goes by the stops on the way the other way round)
        if swapped == .trip, let journeys = app?.journeys { journeys.via = .chain(journeys.vias.reversed()) }
        return swapped
    }

    private func filled(_ isTrip: Bool?) -> Bool {
        if isTrip == false { flash(Self.sameEnds) }
        return isTrip == true
    }

    private func showJourneys(_ isTrip: Bool) {
        guard isTrip else { return flash(Self.sameEnds) }
        clearPins()
        app?.open(.journeys)
    }

    /// A place is where the trip starts: planned at once when it has a destination, else that is asked for.
    func startHere(_ place: AppPlace) {
        guard let app else { return }
        guard ends?.start(at: place) == true else { flash(Self.sameEnds); return }
        setQuery("")
        if app.to != nil {
            clearPins()
            app.open(.journeys)
        } else {
            app.popToRoot()
            app.searching = true
            flash(String(localized: "Your trip starts at \(place.name). Where to?"), .hint)
        }
    }

    static var sameEnds: String { String(localized: "Start and destination can't be the same") }

    /// A place chosen from a list of places or from its pin on the map: it is remembered, and its card opens.
    func select(_ r: SearchResult) {
        if r.origin != .pin { history.record(place: r.historyPlace) }
        openCard(r)
    }

    /// A card for a place, on the map and in the sheet.
    func openCard(_ r: SearchResult) {
        guard let app else { return }
        cardOpened(r)
        reveal(r.position)
        if case .place = app.path.last { app.path.removeLast() }
        app.open(.place(r.appPlace))
    }

    // MARK: Opened from outside

    /// A place another app shared: planned to where it has a spot, else its text is searched for. False when there is none.
    @discardableResult
    func openShared(_ shared: SharedPlace.Shared) -> Bool {
        guard let place = SharedPlace(shared)
        else { flash(String(localized: "No place found in what was shared.")); return false }
        guard let at = place.at else {
            ends?.startAfresh()
            app?.popToRoot()
            app?.searching = true
            setQuery(place.q ?? "")
            return true
        }
        guard place.inside else { flash(Self.onlySwitzerland); return false }
        sharedTask = Task { [weak self, places] in
            // (the plan's heading shows the name: it gets a moment to come)
            let known = if let name = place.name { name }
            else { await Within.seconds(2) { try? await places.reverse(at) } }
            guard let self, !Task.isCancelled else { return }
            planFromHere(to: Self.pin(at, title: known).appPlace)
        }
        return true
    }

    /// Plans the trip there from where you are, now or `leaving` then.
    func planFromHere(to place: AppPlace, leaving: Date? = nil) {
        planFromHere(
            to: place,
            at: leaving.map { .picked(arriveBy: false, $0) }
        )
    }

    /// Plans the trip there from where you are, whatever was planned before: also where the same trip is on show from earlier.
    /// - Parameter query: the time that was said beside it (a suggestion of Explore, the last way home); nil is now
    func planFromHere(to place: AppPlace, at query: JourneyTimeQuery?) {
        guard let app else { return }
        // (nor is it another destination of the trip that a list was opened over)
        tripUnder = nil
        ends?.startAfresh()
        plan(to: place)
        if let query { app.journeys.query = query }
        app.journeys.plan()
        // (a rough start has its own note above the journeys)
        if app.location.location != nil,
           !app.location
               .isCurrent
        {
            flash(String(localized: "Where you are now is not known yet. Once it is, the trip is planned again."))
        }
    }

    /// Whether a recent search starts where you are: a place does, a trip has its own start.
    func startsHere(recent id: String) -> Bool {
        if case .place = history.log.list.first(where: { $0.id == id })?.item { true } else { false }
    }

    /// One of the icon's recent searches (`RecentShortcut`): planned to again, from where you are now. False when it is no longer there.
    @discardableResult
    func openRecent(_ id: String) -> Bool {
        guard history.isOn(), let e = history.log.list.first(where: { $0.id == id }) else { return false }
        switch e.item {
        case .place(let p): planFromHere(to: p.searchResult.appPlace)
        case .trip(let f, let t):
            plan(from: f.searchResult.appPlace, to: t.searchResult.appPlace)
            if app?.path
                .last == .journeys { app?.journeys.plan() } // (leaving now, also where it is on show from earlier)
        case .category: return false
        }
        return true
    }

    /// Says something for a moment, also to VoiceOver; with `undo`, long enough to take it back (`NoticeRules`).
    /// - Parameter button: what stands on its button in place of "Undo"
    func flash(_ text: String, _ kind: SearchNotice.Kind = .info, button: String? = nil, undo: (() -> Void)? = nil) {
        let hasUndo = undo != nil,
            isAssisted = UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning
        noticeCount += 1
        notice = SearchNotice(
            id: noticeCount,
            text: text,
            kind: kind,
            canClose: NoticeRules.canClose(hasUndo: hasUndo, isAssisted: isAssisted),
            button: button,
            undo: undo
        )
        AccessibilityNotification.Announcement(NoticeRules.spoken(
            text,
            hasUndo: hasUndo && button == nil,
            isAssisted: isAssisted
        )).post()
        if let h = kind.haptic { Haptics.play(h) }
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(NoticeRules.seconds(hasUndo: hasUndo, isAssisted: isAssisted)))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    func undo() {
        let n = notice
        closeNotice()
        n?.undo?()
    }

    /// Puts away what is said now.
    func closeNotice() {
        noticeTask?.cancel()
        notice = nil
    }
}

/// What `SearchStore.flash` says.
struct SearchNotice: Identifiable {
    /// Something is in the way; it is done; what to do next, or what the app found by itself.
    enum Kind {
        case info, done, hint
        var haptic: Haptic? { switch self { case .info: .warning; case .done: .success; case .hint: nil } }
    }
    var id: Int
    var text: String
    var kind: Kind
    /// It stays long, and has a button to put it away.
    var canClose = false
    /// What stands on its button; nil: "Undo".
    var button: String?
    var undo: (() -> Void)?
}

/// The screens over the search.
enum SearchPage: String, Identifiable {
    case saved, history
    var id: String { rawValue }
}

/// The saved journeys as the search shows them, whoever keeps them (the app: `JourneyStore.saved`).
struct SavedTrips {
    struct Trip: Identifiable, Hashable {
        var id: String
        /// "Bern → Zürich HB"
        var title: String
        /// "Today · 14:05 – 15:10 · IC 8"
        var subtitle: String
    }
    var list: () -> [Trip]
    var open: (Trip.ID) -> Void
    /// Forgets one; returns what brings it back (false: it could not), if that can be done.
    var remove: (Trip.ID) -> (() -> Bool)?
}

extension SavedTrips {
    init(_ app: AppModel) {
        self.init(list: { [weak app] in
            let now = AppClock.now
            return app?.journeys.saved.list(now: now).map { Trip(
                id: $0.id,
                title: $0.title,
                subtitle: $0.subtitle(now: now)
            ) } ?? []
        }, open: { [weak app] id in
            guard let app,
                  let e = app.journeys.saved.list(now: AppClock.now).first(where: { $0.id == id }) else { return }
            app.journeys.open(saved: e)
        }, remove: { [weak app] id in
            guard let saved = app?.journeys.saved,
                  let e = saved.list(now: AppClock.now).first(where: { $0.id == id }) else { return nil }
            saved.remove(id, now: AppClock.now)
            // (saved again meanwhile: it is back already)
            return {
                saved.restore(e, now: AppClock.now) || saved.list(now: AppClock.now).contains { SavedJourneyLog.same(
                    $0.j,
                    e.j
                ) }
            }
        })
    }
}

extension AppModel: TripHost {
    var isTripOpen: Bool { path.contains(where: \.isTrip) }
    func resetTime() {
        (journeys.query, journeys.via) = (.init(), nil)
    }
}

extension SearchArea {
    init(_ r: MKCoordinateRegion) {
        self.init(
            west: r.center.longitude - r.span.longitudeDelta / 2,
            south: r.center.latitude - r.span.latitudeDelta / 2,
            east: r.center.longitude + r.span.longitudeDelta / 2,
            north: r.center.latitude + r.span.latitudeDelta / 2
        )
    }
}

extension AppModel {
    var publicPlaceMap: Bool {
        map.wasPanned && location.location == nil && from == nil && to == nil && journeys.via == nil && !showsJourney
    }
}
