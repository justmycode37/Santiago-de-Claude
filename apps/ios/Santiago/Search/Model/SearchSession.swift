import Foundation
import Observation

/// Which end of the trip a field searches for.
nonisolated enum SearchField: Sendable { case from, via, to }

/// Where the search looks and measures from.
nonisolated struct SearchContext: Sendable {
    /// Where you are by GPS; nil while that is not known.
    var gps: LatLon?
    /// The middle of the map, and the part of it in view.
    var center: LatLon
    var view: SearchArea
    /// The trip's start, once one is picked.
    var start: LatLon?

    init(gps: LatLon? = nil, center: LatLon, view: SearchArea, start: LatLon? = nil, byHand: Bool = false) {
        (self.gps, self.center, self.view, self.start) = (gps, center, view, start)
        self.byHand = byHand
    }

    private let byHand: Bool
    var publicMap: Bool { byHand && gps == nil && start == nil }

    /// Distances are measured from the trip's start or from you when they are in view, else from the middle of the map.
    func origin(for field: SearchField) -> LatLon {
        guard let point = SearchFlow.frame(self, field)?.point else { return center }
        return LatLon(lat: point[1], lon: point[0])
    }

    /// A few kilometres around a point, before there is a map.
    init(around p: LatLon) {
        self.init(
            center: p,
            view: SearchArea(west: p.lon - 0.03, south: p.lat - 0.03, east: p.lon + 0.03, north: p.lat + 0.03)
        )
    }
    static let bern = SearchContext(around: LatLon(lat: 46.948, lon: 7.4474))

    /// How far around the middle places are looked for: to the corner of the view, 1 to 10 km.
    var radiusKm: Double { SearchFlow.frame(self, .to)?.radiusKm ?? 1 }
}

/// The places of the map's tiles, as the search needs them (`PlacesStore`; a stand-in in the tests).
protocol SearchTiles: AnyObject {
    /// Loads the tiles that touch the box; `onlyKept`: those on this device already.
    func load(_ box: GeoBox, onlyKept: Bool) async
    /// How far the whole set is on this device.
    var setState: PlaceSet.State { get }
    /// The places loaded so far.
    func searchIndex() async -> BundledPlaces.Index
    /// The kinds of place there are; empty before the tables have come.
    var kinds: [MapPlaceCategory] { get }
}

/// What the search needs from around it.
struct SearchEnvironment {
    var places: PlaceSearch
    var tiles: (any SearchTiles)?
    /// (asked for at each search: the platforms load later than the app)
    var platforms: () -> KanteSearch.PlatformFinder? = { nil }
    var context: () -> SearchContext
    var isOnline: () -> Bool = { true }
}

/// One search field being typed in: what is typed, the rows found, and what to say while there are none. Asks the engine
/// the places on this device and those of the map's tiles, and shows each as it comes (apps/web/src/app/search-places.ts `search`,
/// `typeAhead`). The rows a view draws around them (saved, history, categories) are SearchStore's.
@Observable
final class SearchSession {
    let field: SearchField
    /// What is typed.
    private(set) var text = ""
    private(set) var results: [SearchResult] = []
    /// The kind of place the text asks for ("Pharmacies"); nil for a name.
    private(set) var placeCategory: String?
    /// What to say while there are no rows; nil before anything was searched for.
    private(set) var message: Message?
    /// The rows are there, but stops and addresses could not be asked for.
    private(set) var isPartial = false
    /// Whether every row is shown, or the first ones with "Show more…".
    var isExpanded = false
    /// Every source has answered or failed for the text as typed.
    private(set) var isDone = false

    nonisolated enum Message: String, Equatable, Sendable {
        case searching, noResults, noConnection, unavailable
        /// The set of places is not on this device yet (`PlaceSet`).
        case placesComing, placesHeldBack, placesFailed
        var isOfPlaces: Bool { [.placesComing, .placesHeldBack, .placesFailed].contains(self) }
        var text: String {
            switch self {
            case .searching: return String(localized: "Searching…")
            case .noResults: return String(localized: "No results")
            case .noConnection: return String(localized: "No connection. The search works again once you’re online.")
            case .unavailable: return String(localized: "Search unavailable")
            case .placesComing: return String(localized: "The places are still loading.")
            case .placesHeldBack: return String(localized: "The places are not loaded in Low Data Mode.")
            case .placesFailed: return String(localized: "Places could not be loaded.")
            }
        }
    }

    /// How many rows are shown at first: fewer than a phone's sheet holds, more of a kind of place.
    var collapsedCount: Int { SearchFlow.select(.init(labelled: placeCategory != nil))?.collapsed ?? 0 }
    var visible: [SearchResult] { isExpanded ? results : Array(results.prefix(collapsedCount)) }
    var hasMore: Bool { results.count > visible.count }
    /// Said above the rows while `isPartial`.
    var partialNote: String {
        env
            .isOnline() ? String(localized: "Stops and addresses could not be loaded.") :
            String(localized: "No connection: stops and addresses show once you’re online.")
    }
    /// The places among the rows, which the map can show together.
    var places: [SearchResult] { results.filter(\.isPlace) }

    @ObservationIgnored let env: SearchEnvironment
    @ObservationIgnored private var searchID = 0
    @ObservationIgnored private var typing: Task<Void, Never>?
    @ObservationIgnored private var running: (text: String, task: Task<Void, Never>)?
    /// What the search under way asks for beside its own task: ended with it.
    @ObservationIgnored private var parts: [Task<Void, Never>] = []
    /// The text whose sources have answered at least in part: its rows can be taken.
    @ObservationIgnored private var answeredText: String?
    /// Told when the first row stays the first, whatever comes in yet.
    @ObservationIgnored private var certain: (() -> Void)?
    /// The street the arrow of a row filled in, and its town.
    @ObservationIgnored private var filled: FilledStreet?
    /// The text the rows are for, and whether every source had its say.
    @ObservationIgnored private var listed: (text: String, full: Bool)?
    /// How long the places online took last (ms): they get a moment to arrive with the others when that was short.
    @ObservationIgnored private var onlineMs = 0.0
    @ObservationIgnored private var ahead = Ahead()
    /// To be searched again once the device is online.
    @ObservationIgnored private var waitsForNetwork = false
    @ObservationIgnored private var openings = 0
    @ObservationIgnored private var missingEngineRows = false
    @ObservationIgnored private var canSubmit = false

    func accepts(_ id: Int, _ q: String) -> Bool {
        SearchFlow.response(.init(ticket: id, current: searchID, scope: q, active: text))?.accept == true
    }

    init(field: SearchField = .to, env: SearchEnvironment) {
        self.field = field
        self.env = env
    }

    private var engine: any SearchEngine { env.places.engine }
    private var memory: AnswerMemory { env.places.memory }

    // MARK: Typing

    static var pauseMs: Double { SearchFlow.begin(.init(text: ""))?.delay ?? 0 }

    /// The field's text changed.
    func type(_ new: String) {
        let q = new.trimmingCharacters(in: .whitespacesAndNewlines)
        if q == text { return }
        text = q
        typing?.cancel()
        waitsForNetwork = false
        guard let plan = SearchFlow.begin(.init(text: q, kept: isKept(q))), plan.active else {
            reset()
            return
        }
        isDone = false
        if results.isEmpty { message = .searching }
        overtake()
        let pause = plan.delay
        typing = Task { [weak self] in
            try? await Within.sleep(pause / 1000)
            if !Task.isCancelled { self?.start(q) }
        }
        typeAhead(q)
    }

    /// Clears the rows and forgets what is under way.
    private func reset() {
        overtake()
        results = []
        placeCategory = nil
        message = nil
        isPartial = false
        isExpanded = false
        isDone = false
        listed = nil
        answeredText = nil
        typeAheadOff()
    }

    /// The arrow of a row: its name (of an address its street) goes into the field, to type on from there. Returns the text.
    func fill(_ r: SearchResult) -> String {
        let new = SearchFill.text(title: r.title, kind: r.kind, typed: text)
        filled = r.info[PlaceInfo.kept] != nil ? nil : SearchFill.place(kind: r.kind, subtitle: r.subtitle)
            .map { FilledStreet(
                street: new,
                place: $0
            ) }
        return new
    }

    /// The field was left or a row taken: what comes in now is not shown.
    func stop() {
        typing?.cancel()
        overtake()
        typeAheadOff()
    }

    /// Enter: returns once there are rows for the text as typed, searching at once, without the pause, when there are none. They
    /// are waited for until every source had its say, or until no other row can become the first one and `enough` says so.
    func searchNow(enough: @escaping () -> Bool = { true }) async {
        _ = await submit(enough: enough)
    }

    func submit(enough: @escaping () -> Bool) async -> Bool {
        typing?.cancel()
        if SearchFlow.begin(.init(text: text))?.active != true || (isDone && answeredText == text) { return true }
        if running?.text != text { start(text) }
        if canSubmit && enough() { return true }
        guard let task = running?.task else { return false }
        let id = searchID, q = text
        _ = await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            var waiting: CheckedContinuation<Void, Never>? = c
            func goOn() {
                waiting?.resume(); waiting = nil
            }
            certain = { if enough() { goOn() } }
            Task { await task.value; goOn() }
        }
        return accepts(id, q)
    }

    /// Retry an unanswered query once after the timetable becomes available.
    /// Stopped sessions and fields that have since changed cannot be restarted.
    func engineOpened() {
        openings += 1
        guard isDone, missingEngineRows, running?.text == text else { return }
        again()
    }

    /// The device is online again: a search that found no connection, or only what was there without one, runs again.
    func networkCameBack() {
        guard waitsForNetwork, SearchFlow.begin(.init(text: text))?.active == true else { return }
        waitsForNetwork = false
        start(text)
    }

    /// "Try again" after a failure.
    func again() {
        guard SearchFlow.begin(.init(text: text))?.active == true else { return }
        waitsForNetwork = false
        if results.isEmpty { message = .searching }
        start(text)
    }

    /// The same text once more, where it has rows.
    func searchAgain() {
        if SearchFlow.begin(.init(text: text))?.active == true, !results.isEmpty { start(text) }
    }

    /// The search under way is not wanted any more: it asks for nothing new. (What it has asked for already comes in and is
    /// kept, `AnswerMemory`: a letter deleted, and it is wanted again.)
    private func overtake() {
        searchID += 1
        canSubmit = false
        waitsForNetwork = false
        running?.task.cancel()
        parts.forEach { $0.cancel() }
        (running, parts) = (nil, [])
    }

    private func start(_ q: String) {
        overtake()
        isDone = false
        answeredText = nil
        let id = searchID
        running = (q, Task { [weak self] in await self?.run(q, id: id) })
    }

    /// What the services are asked for: without "near me", with the town of the street that was filled in.
    private func remoteText(_ q: String) -> String {
        let remote = PlaceCategory.withoutNearPhrase(q)
        guard let f = filled, SearchFill.isOn(q, street: f.street) else { return remote }
        return SearchFill.with(place: f.place, street: f.street, text: remote)
    }

    /// Whether the stops and addresses for the text are in memory, or on their way.
    private func isKept(_ q: String) -> Bool {
        let remote = remoteText(q)
        return KanteSearch.keys(remote).allSatisfy(memory.has)
    }

    // MARK: A search

    /// The answers of one search as they come in.
    private final class Answers {
        var sources = SearchRank.Sources()
        var onlineDone = false, tilesDone = false, nearDone = false
    }

    private func kanteRows(_ remote: String, from: LatLon, quiet: Bool = false) async -> [SearchResult]? {
        await KanteSearch.search(
            remote,
            near: from,
            engine: engine,
            memory: memory,
            platforms: env.platforms(),
            quiet: quiet
        )
    }

    private func loadTiles(_ box: GeoBox, onlyKept: Bool) async {
        await env.tiles?.load(box, onlyKept: onlyKept)
    }
    /// Why there may be more places than those found: nil where all are on this device, or those in view were asked for.
    private func missing(_ c: SearchContext) -> Message? {
        guard !c.publicMap, let tiles = env.tiles else { return nil }
        switch tiles.setState {
        case .coming: return env.isOnline() ? .placesComing : .noConnection
        case .whole: return nil
        case .heldBack: return .placesHeldBack
        case .failed: return .placesFailed
        }
    }
    /// The places have come: what was looked for without them is looked for again.
    func placesCame() {
        if SearchFlow.begin(.init(text: text))?.active == true, results.isEmpty, message?.isOfPlaces == true { start(text) }
    }
    /// The tiles of the map in view (as far as 15 km from its middle, 30 when only the view is searched) and 10 km around it.
    private func loadTiles(_ c: SearchContext, area: Bool) async {
        let kept = !c.publicMap
        async let view: Void = loadTiles(
            c.view.box.clipped(to: GeoBox(around: c.center, km: area ? 30 : 15)),
            onlyKept: kept
        )
        async let around: Void = loadTiles(GeoBox(around: c.center, km: 10), onlyKept: kept)
        _ = await (view, around)
    }

    private func matches(_ q: String, from: LatLon) async -> BundledPlaces.Matches {
        guard let tiles = env.tiles else { return .init() }
        return await Self.match(q, in: await tiles.searchIndex(), from: from)
    }
    @concurrent private static func match(_ q: String, in index: BundledPlaces.Index,
                                          from: LatLon) async -> BundledPlaces.Matches
    {
        BundledPlaces.search(q, in: index, from: from)
    }

    private func run(_ q: String, id: Int) async {
        // (a letter typed since makes the rows those of another text, also before the search for it starts)
        func stale() -> Bool {
            !accepts(id, q)
        }
        guard let plan = SearchFlow.begin(.init(text: q)) else { return }
        let openedAtStart = openings
        ahead.asks = 0
        let context = env.context(), origin = context.origin(for: field)
        if let f = filled, !SearchFill.isOn(q, street: f.street) { filled = nil }
        let remote = remoteText(q), a = Answers(), places = env.places
        let began = ProcessInfo.processInfo.systemUptime
        let online = Task {
            let answer = await Within.seconds(plan.placesMs / 1000) { try? await places.search(
                remote,
                center: context.center,
                origin: origin,
                radiusKm: context.radiusKm, publicMap: context.publicMap
            ) }
            if !stale() { onlineMs = (ProcessInfo.processInfo.systemUptime - began) * 1000 }
            a.sources.online = answer
            a.onlineDone = true
        }
        parts.append(online)
        // (a letter typed at once ends both before they ask; tiles already on their way are kept, the next search wants the same ones)
        let near = Task {
            if Task.isCancelled { return }
            await loadTiles(GeoBox(around: context.center, km: 2), onlyKept: !context.publicMap)
            a.nearDone = true
        }
        let tiles = Task {
            if Task.isCancelled { return }
            await loadTiles(context, area: false)
            a.tilesDone = true
        }
        parts += [near, tiles]
        let kante = await kanteRows(remote, from: origin)
        if stale() { return }
        a.sources.kante = kante
        // (the engine has the register of addresses and the names of the national map itself)
        if !a.tilesDone { _ = await Within.seconds(plan.tiles / 1000) { await tiles.value; return true } }
        if stale() { return }
        // A load that finishes during the snapshot still needs a fresh match.
        let hadTiles = a.tilesDone, hadNear = a.nearDone
        a.sources.local = await matches(q, from: origin)
        if stale() { return }
        func show(final: Bool) {
            publish(q, id, a, final: final, opened: openings != openedAtStart)
        }
        if !a.onlineDone, onlineMs <= plan.paint {
            let inTime = await Within.seconds(plan.paint / 1000) { await online.value; return true }
            if stale() { return }
            if inTime == nil, !a.onlineDone { onlineMs = max(onlineMs, plan.paint + 1) }
        }
        isExpanded = false
        if hadTiles && a.onlineDone {
            show(final: true)
            return
        }
        show(final: false)
        let late = hadTiles || hadNear ? nil : Task {
            await near.value
            if stale() || a.tilesDone { return }
            let rows = await matches(q, from: origin)
            if stale() || a.tilesDone { return }
            a.sources.local = rows
            show(final: false)
        }
        let tilesLate = hadTiles ? nil : Task {
            await tiles.value
            if stale() { return }
            a.sources.local = await matches(q, from: origin)
            if !stale(), !a.onlineDone { show(final: false) }
        }
        if !a.onlineDone {
            await online.value
            if !stale(), !a.tilesDone { show(final: false) }
        }
        await tilesLate?.value
        late?.cancel()
        if !stale() { show(final: true) }
    }

    private func publish(_ q: String, _ id: Int, _ a: Answers, final: Bool, opened: Bool) {
        let gps = env.context().gps
        let all = SearchRank.combine(text: q, a.sources, here: gps)
        let top = all.results.first
        let progress = SearchFlow.Progress(
            engine: a.sources.kante != nil, places: a.sources.online != nil,
            pending: final ? 0 : 1, offline: !env.isOnline(), rows: all.results.count,
            engineRows: a.sources.kante?.isEmpty == false, firstPlace: top?.isPlace == true,
            firstKm: top.flatMap { row in gps?.km(to: row.position) },
            kindsKnown: a.tilesDone || env.tiles?.kinds.isEmpty == false,
            kind: !a.sources.local.kinds.isEmpty || all.category != nil, text: remoteText(q),
            missing: missing(env.context())?.rawValue, opened: opened
        )
        guard let state = SearchFlow.response(.init(ticket: id, current: searchID, scope: q,
                                                   active: text, progress: progress)), state.accept else { return }
        placeCategory = all.category
        results = all.results
        isPartial = state.partial == true
        message = state.message.flatMap(Message.init(rawValue:))
        waitsForNetwork = state.retryOnline == true
        missingEngineRows = state.missingEngine == true
        listed = (q, true)
        answeredText = q
        canSubmit = state.certain == true
        if canSubmit { certain?() }
        isDone = state.done == true
        if state.retryEngine == true { again() }
    }

    // MARK: Asking ahead

    /// While the letters come in, before the pause that starts a search: the rows still fitting stay, and the engine is asked
    /// for the text so far, at most twice between two searches.
    private struct Ahead {
        var text = "", timer: Task<Void, Never>?, keyAt = -1000.0, pause = 0.0, asks = 0, isBusy = false
    }

    private func typeAheadOff() {
        filled = nil
        ahead.timer?.cancel()
        ahead.text = ""
        ahead.asks = 0
        listed = nil
    }

    private func typeAhead(_ q: String) {
        ahead.timer?.cancel()
        ahead.text = q
        let now = ProcessInfo.processInfo.systemUptime * 1000, gap = now - ahead.keyAt
        ahead.keyAt = now
        var fitting = 0
        if let was = listed {
            if was.text == q { fitting = results.count }
            else {
                struct Input: Encodable { var text: String, previous: String, names: [String] }
                struct Narrowed: Decodable { var fitting: Int, keep: [Int] }
                let input = Input(text: q, previous: was.text, names: results.map { "\($0.title) \($0.subtitle)" })
                let narrowed: Narrowed? = Rules.ask(.searchIntent, ["narrow": input])
                fitting = narrowed?.fitting ?? 0
                if let narrowed, fitting > 0 {
                    results = narrowed.keep.map { results[$0] }
                    listed = (q, false)
                }
            }
        }
        guard let plan = aheadPlan(q, gap: gap, fitting: fitting) else { return }
        ahead.pause = plan.pause
        if let delay = plan.ahead { askAhead(after: delay) }
    }

    private func aheadPlan(_ q: String, gap: Double = 0, fitting: Int = 0) -> SearchFlow.Plan? {
        SearchFlow.begin(.init(text: q, kept: isKept(q), available: engine.isAvailable, gap: gap,
                               pause: ahead.pause > 0 ? ahead.pause : nil, asks: ahead.asks, busy: ahead.isBusy,
                               fitting: fitting, via: field == .via))
    }

    private func askAhead(after ms: Double) {
        ahead.timer = Task { [weak self] in
            if ms > 0 { try? await Within.sleep(ms / 1000) }
            if !Task.isCancelled { await self?.askAhead() }
        }
    }

    private func askAhead() async {
        let q = ahead.text
        let id = searchID
        guard accepts(id, q), listed?.text != q || listed?.full != true,
              let plan = aheadPlan(q), plan.ahead != nil else { return }
        let remote = remoteText(q), origin = env.context().origin(for: field)
        ahead.asks += 1
        ahead.isBusy = true
        // (not a part of the timer's task: the next letter ends that, the answer is still wanted)
        let rows = await Task { await kanteRows(remote, from: origin, quiet: true) }.value
        ahead.isBusy = false
        if !accepts(id, q) {
            if !ahead.text.isEmpty { askAhead(after: max(
                0,
                ahead.pause - (ProcessInfo.processInfo.systemUptime * 1000 - ahead.keyAt)
            )) }
            return
        }
        guard let rows, !rows.isEmpty, q == text, listed?.text != q || listed?.full != true else { return }
        // a kind of place waits for all its sources
        if !plan.preview || BundledPlaces.asksKind(q, kinds: env.tiles?.kinds ?? []) { return }
        placeCategory = nil
        results = SearchRank.combine(text: q, .init(kante: rows), here: env.context().gps).results
        isExpanded = false
        isPartial = false
        listed = (q, false)
    }

    // MARK: Searching a part of the map

    /// "Search this area": the places for the text in the part of the map in view; nil when something else was searched for
    /// meanwhile. The rows and the kind of place become these, unless there are none.
    func searchArea(_ q: String) async -> (places: [SearchResult], openNow: Bool)? {
        typing?.cancel()
        overtake()
        typeAheadOff()
        let id = searchID, context = env.context(), origin = context.origin(for: field), places = env.places
        guard let plan = SearchFlow.begin(.init(text: q)) else { return nil }
        let scope = text
        async let online = Within.seconds(plan.placesMs / 1000) { try? await places.search(
            q,
            center: context.center,
            origin: origin,
            radiusKm: context.radiusKm,
            area: context.view, publicMap: context.publicMap
        ) }
        async let kante = kanteRows(q, from: origin)
        async let loaded: Void = loadTiles(context, area: true)
        let (o, k, _) = await (online, kante, loaded)
        let local = await Self.match(q, in: await env.tiles?.searchIndex() ?? .empty, from: origin, area: context.view)
        guard accepts(id, scope) else { return nil }
        let all = SearchRank.combine(text: q, .init(online: o, local: local, kante: k))
        let found = all.results.filter { $0.isPlace && context.view.contains($0.position) }
        if !found.isEmpty { (results, placeCategory, isPartial) = (found, all.category, false) }
        return (found, o?.openNow ?? false)
    }
    @concurrent private static func match(_ q: String, in index: BundledPlaces.Index, from: LatLon,
                                          area: SearchArea) async -> BundledPlaces.Matches
    {
        BundledPlaces.search(q, in: index, from: from, area: area)
    }

    // MARK: The best places of a category

    struct CategoryAnswer: Sendable {
        /// The best ones, the best first.
        var places: [SearchResult] = []
        var openNow = false
        /// False when the places could not be asked for.
        var answered = false
        /// Why there may be more than those found.
        var missing: Message?
    }

    /// The best places of a category around the middle of the map, or only those in the part of it in view
    /// (apps/web/src/app/categories.ts `loadCategory`); without an answer, those of the map's tiles by distance.
    func best(of c: SearchCategory, inView: Bool) async -> CategoryAnswer {
        let context = env.context(), origin = context.origin(for: field), q = c.query ?? c.label, places = env.places
        let area = inView ? context.view : nil
        let tiles = Task { await loadTiles(context, area: inView) }
        guard let plan = SearchFlow.begin(.init(text: q)) else { return CategoryAnswer() }
        let localAnswer = await Within.seconds(plan.placesMs / 1000) { try? await places.search(
            q,
            center: context.center,
            origin: origin,
            radiusKm: context.radiusKm,
            area: area, publicMap: context.publicMap
        ) }
        var a = CategoryAnswer(openNow: localAnswer?.openNow ?? false, answered: localAnswer != nil)
        let pool = PlaceSearch.nearestPool(localAnswer?.results ?? [], from: origin, 30)
        if !pool.isEmpty {
            a.places = SearchCategories.best(pool, of: c, from: origin, view: context.view)
        } else {
            await tiles.value
            let local = await Self.match(
                q,
                in: await env.tiles?.searchIndex() ?? .empty,
                from: origin,
                area: context.view
            )
            a.places = Array(PlaceSearch.nearestFirst(local.kinds, from: origin).prefix(15))
            a.missing = missing(context)
        }
        return a
    }
}
