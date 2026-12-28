import Foundation
import Observation

/// Which end of the trip a field searches for: a stop on the way can only be a station while the engine plans by no other.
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

    init(gps: LatLon? = nil, center: LatLon, view: SearchArea, start: LatLon? = nil) {
        (self.gps, self.center, self.view, self.start) = (gps, center, view, start)
    }

    /// Distances are measured from the trip's start or from you when they are in view, else from the middle of the map.
    func origin(for field: SearchField) -> LatLon {
        if field == .to, let start, view.contains(start) { return start }
        if let gps, view.contains(gps) { return gps }
        return center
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
    var radiusKm: Double { min(max(hypot((view.east - center.lon) * 76, (view.north - center.lat) * 111), 1), 10) }
}

/// The places of the map's tiles, as the search needs them (`PlacesStore`; a stand-in in the tests).
protocol SearchTiles: AnyObject {
    /// Loads the tiles that touch the box.
    func load(_ box: GeoBox) async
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

/// One search field being typed in: what is typed, the rows found, and what to say while there are none. Asks the engine,
/// swisstopo, the places online and those of the map's tiles, and shows each as it comes (apps/web/src/app/search-places.ts `search`,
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

    nonisolated enum Message: Equatable, Sendable {
        case searching, noResults, noConnection, unavailable
        var text: String {
            switch self {
            case .searching: return String(localized: "Searching…")
            case .noResults: return String(localized: "No results")
            case .noConnection: return String(localized: "No connection. The search works again once you’re online.")
            case .unavailable: return String(localized: "Search unavailable")
            }
        }
    }

    /// How many rows are shown at first: fewer than a phone's sheet holds, more of a kind of place.
    var collapsedCount: Int { placeCategory == nil ? 3 : 5 }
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

    init(field: SearchField = .to, env: SearchEnvironment) {
        self.field = field
        self.env = env
    }

    private var engine: any SearchEngine { env.places.engine }
    private var memory: AnswerMemory { env.places.memory }

    // MARK: Typing

    static let pauseMs = 200.0, keptPauseMs = 60.0

    /// The field's text changed.
    func type(_ new: String) {
        let q = new.trimmingCharacters(in: .whitespacesAndNewlines)
        if q == text { return }
        text = q
        typing?.cancel()
        waitsForNetwork = false
        guard q.utf16.count >= 2 else {
            reset()
            return
        }
        isDone = false
        if results.isEmpty { message = .searching }
        let pause = isKept(q) ? Self.keptPauseMs : Self.pauseMs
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
        filled = SearchFill.place(kind: r.kind, subtitle: r.subtitle).map { FilledStreet(street: new, place: $0) }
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
        typing?.cancel()
        if text.utf16.count < 2 || answeredText == text { return }
        if running?.text != text { start(text) }
        guard let task = running?.task else { return }
        _ = await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            var waiting: CheckedContinuation<Void, Never>? = c
            func goOn() {
                waiting?.resume(); waiting = nil
            }
            certain = { if enough() { goOn() } }
            Task { await task.value; goOn() }
        }
    }

    /// The device is online again: a search that found no connection, or only what was there without one, runs again.
    func networkCameBack() {
        guard waitsForNetwork, text.utf16.count >= 2 else { return }
        waitsForNetwork = false
        start(text)
    }

    /// "Try again" after a failure.
    func again() {
        guard text.utf16.count >= 2 else { return }
        waitsForNetwork = false
        if results.isEmpty { message = .searching }
        start(text)
    }

    /// The same text once more, where it has rows.
    func searchAgain() {
        if text.utf16.count >= 2, !results.isEmpty { start(text) }
    }

    /// The search under way is not wanted any more: it asks for nothing new. (What it has asked for already comes in and is
    /// kept, `AnswerMemory`: a letter deleted, and it is wanted again.)
    private func overtake() {
        searchID += 1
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
        guard engine.knowsNames || memory.has(SwisstopoSearch.url(remote).absoluteString) else { return false }
        return !engine.isAvailable || KanteSearch.keys(remote, near: env.context().origin(for: field))
            .allSatisfy(memory.has)
    }

    // MARK: A search

    /// The answers of one search as they come in.
    private final class Answers {
        var sources = SearchRank.Sources()
        var swissDone = false, onlineDone = false, tilesDone = false, nearDone = false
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

    private func loadTiles(_ box: GeoBox) async {
        await env.tiles?.load(box)
    }
    /// The tiles of the map in view (as far as 15 km from its middle, 30 when only the view is searched) and 10 km around it.
    private func loadTiles(_ c: SearchContext, area: Bool) async {
        async let view: Void = loadTiles(c.view.box.clipped(to: GeoBox(around: c.center, km: area ? 30 : 15)))
        async let around: Void = loadTiles(GeoBox(around: c.center, km: 10))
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
            id != searchID || q != text
        }
        ahead.asks = 0
        let context = env.context(), origin = context.origin(for: field)
        if field == .via, !engine.has("via_place") {
            let rows = await kanteRows(remoteText(q), from: origin)
            if stale() { return }
            results = (rows ?? []).filter { $0.kanteID?.hasPrefix("st:") == true }
            placeCategory = nil
            isPartial = false
            isExpanded = false
            message = rows == nil ? .unavailable : .noResults
            listed = (q, true)
            answeredText = q
            isDone = true
            return
        }
        if let f = filled, !SearchFill.isOn(q, street: f.street) { filled = nil }
        let remote = remoteText(q), a = Answers(), places = env.places, web = places.web, memory = memory
        let began = ProcessInfo.processInfo.systemUptime
        let online = Task {
            let answer = await Within.seconds(4) { try? await places.search(
                remote,
                center: context.center,
                origin: origin,
                radiusKm: context.radiusKm
            ) }
            if !stale() { onlineMs = (ProcessInfo.processInfo.systemUptime - began) * 1000 }
            a.sources.online = answer
            a.onlineDone = true
        }
        parts.append(online)
        // (a letter typed at once ends both before they ask; tiles already on their way are kept, the next search wants the same ones)
        let near = Task {
            if Task.isCancelled { return }
            await env.tiles?.load(GeoBox(around: origin, km: 2))
            a.nearDone = true
        }
        let tiles = Task {
            if Task.isCancelled { return }
            async let around: Void = loadTiles(GeoBox(around: origin, km: 10))
            async let view: Void = loadTiles(context, area: false)
            _ = await (around, view)
            a.tilesDone = true
        }
        parts += [near, tiles]
        func askSwisstopo() -> Task<Void, Never> {
            let asked = Task {
                a.sources.swisstopo = try? await SwisstopoSearch.search(remote, web: web, memory: memory)
                a.swissDone = true
            }
            parts.append(asked)
            return asked
        }
        let engineNames = engine.knowsNames
        var swiss: Task<Void, Never>? = engineNames ? nil : askSwisstopo()
        let kante = await kanteRows(remote, from: origin)
        if stale() { return }
        a.sources.kante = kante
        if engineNames {
            // the engine has the register and the names itself; swisstopo only when it did not answer
            if kante != nil { a.sources.swisstopo = []; a.swissDone = true } else { swiss = askSwisstopo() }
        }
        if !a.tilesDone { _ = await Within.seconds(0.3) { await tiles.value; return true } }
        if stale() { return }
        a.sources.local = await matches(q, from: origin)
        let hadNear = a.nearDone, kindWord = PlaceCategory.match(PlaceSearch.splitOpenNow(remote).text) != nil
        // the engine's rows do not wait for swisstopo, unless a kind of place is asked for (its list is made of all)
        if !a.swissDone, kante?.isEmpty != false || !a.sources.local.kinds.isEmpty || kindWord { await swiss?.value }
        if stale() { return }
        func show(final: Bool) {
            publish(q, a, final: final)
        }
        func allIn() -> Bool {
            a.onlineDone && a.swissDone
        }
        if !a.onlineDone, onlineMs <= 250 {
            let inTime = await Within.seconds(0.25) { await online.value; return true }
            if stale() { return }
            if inTime == nil, !a.onlineDone { onlineMs = max(onlineMs, 251) }
        }
        isExpanded = false
        show(final: allIn())
        if let kante { parts.append(Task { await fillPhotos(of: kante, id: id) }) }
        // what is not in yet joins the list as it comes
        let late = a.tilesDone ? nil : Task {
            if !hadNear {
                await near.value
                if stale() || a.tilesDone { return }
                a.sources.local = await matches(q, from: origin)
                if !stale() { show(final: false) }
            }
        }
        let tilesLate = a.tilesDone ? nil : Task {
            await tiles.value
            if stale() { return }
            a.sources.local = await matches(q, from: origin)
            if !stale() { show(final: allIn()) }
        }
        let rest = [a.swissDone ? nil : swiss, a.onlineDone ? nil : online].compactMap { $0 }.map { task in
            Task {
                await task.value
                if !stale(), tilesLate == nil || a.tilesDone { show(final: allIn()) }
            }
        }
        for t in rest { await t.value }
        await tilesLate?.value
        late?.cancel()
        if !stale() { isDone = true }
    }

    private func publish(_ q: String, _ a: Answers, final: Bool) {
        let gps = env.context().gps
        if a.swissDone {
            let all = SearchRank.combine(text: q, a.sources)
            placeCategory = all.category
            results = SearchRank.nudgeNearYou(
                text: q,
                list: all.results,
                nearestFirst: !a.sources.local.kinds.isEmpty || all.category != nil,
                here: gps
            )
        } else {
            placeCategory = nil
            results = SearchRank.nudgeNearYou(text: q, list: a.sources.kante ?? [], nearestFirst: false, here: gps)
        }
        let answered = a.sources.swisstopo != nil || a.sources.online != nil || a.sources.kante != nil,
            offline = !env.isOnline()
        isPartial = final && a.sources.swisstopo == nil && a.sources.kante == nil && !results.isEmpty
        message = !final || !a.tilesDone ? .searching : offline && results
            .isEmpty ? .noConnection : answered ? .noResults : .unavailable
        if final, offline, results.isEmpty || isPartial { waitsForNetwork = true }
        listed = (q, true)
        answeredText = q
        // the engine's rows lead the list for a name; a stop, a town or an address on top is what Enter takes, unless it is so far
        // from you that a nearer row still to come could pass it (`SearchRank.nudgeNearYou`)
        let kindsKnown = a.tilesDone || env.tiles?.kinds.isEmpty == false
        if a.sources.kante?.isEmpty == false, let top = results.first, !top.isPlace,
           gps.map({ $0.km(to: top.position) <= SearchRank.sameNameKm }) ?? true, kindsKnown,
           a.sources.local.kinds.isEmpty, placeCategory == nil,
           PlaceCategory.match(PlaceSearch.splitOpenNow(remoteText(q)).text) == nil { certain?() }
    }

    /// Photos for the engine's places that OpenStreetMap only links to Wikidata join their rows when they arrive.
    private func fillPhotos(of rows: [SearchResult], id: Int) async {
        let found = await env.places.fillPhotos(rows)
        if found.isEmpty || id != searchID { return }
        let byID = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for i in results.indices {
            if results[i].photo == nil,
               let f = byID[results[i].id] { results[i].photo = f.photo; results[i].photoIsLogo = f.photoIsLogo }
        }
    }

    // MARK: Asking ahead

    /// While the letters come in, before the pause that starts a search: the rows still fitting stay, and the engine is asked
    /// for the text so far, at most twice between two searches.
    private struct Ahead {
        static let ms = 120.0, maxMs = 160.0, asks = 2
        var text = "", timer: Task<Void, Never>?, keyAt = -1000.0, pause = Ahead.ms, asks = 0, isBusy = false
    }

    private func typeAheadOff() {
        filled = nil
        ahead.timer?.cancel()
        ahead.text = ""
        ahead.asks = 0
        listed = nil
    }

    private static func fits(_ r: SearchResult, _ words: [String]) -> Bool {
        let own = Folding.words("\(r.title) \(r.subtitle)")
        return words.allSatisfy { w in own.contains { $0.hasPrefix(w) } }
    }

    private func typeAhead(_ q: String) {
        if field == .via { return }
        ahead.timer?.cancel()
        ahead.text = q
        let now = ProcessInfo.processInfo.systemUptime * 1000, gap = now - ahead.keyAt
        ahead.keyAt = now
        if gap < 400 { ahead.pause = min(Ahead.maxMs, max(Ahead.ms, gap * 1.3)) }
        var fitting = 0
        if let was = listed {
            if was.text == q { fitting = results.count }
            else if Folding.fold(q).hasPrefix(Folding.fold(was.text)) {
                let words = Folding.words(q), before = Folding.words(was.text)
                fitting = results.count { Self.fits($0, words) }
                if fitting > 0 {
                    // (a row that never fitted by its words, a typo or another spelling, stays)
                    results = results.filter { Self.fits($0, words) || !Self.fits($0, before) }
                    listed = (q, false)
                }
            }
        }
        if isKept(q) || !engine.isAvailable || ahead.isBusy { return }
        // (nothing on show fits: the first question goes at once, as on the web, and rows are there a pause earlier; the next one waits)
        askAhead(after: fitting == 0 && ahead.asks < Ahead.asks - 1 ? 0 : ahead.pause)
    }

    private func askAhead(after ms: Double) {
        ahead.timer = Task { [weak self] in
            if ms > 0 { try? await Within.sleep(ms / 1000) }
            if !Task.isCancelled { await self?.askAhead() }
        }
    }

    private func askAhead() async {
        let q = ahead.text
        guard q == text, q.utf16.count >= 2, listed?.text != q || listed?.full != true, !isKept(q) else { return }
        let remote = remoteText(q), origin = env.context().origin(for: field)
        if !KanteSearch.keys(remote, near: origin).allSatisfy(memory.has) {
            if ahead.asks >= Ahead.asks { return }
            ahead.asks += 1
        }
        ahead.isBusy = true
        // (not a part of the timer's task: the next letter ends that, the answer is still wanted)
        let rows = await Task { await kanteRows(remote, from: origin, quiet: true) }.value
        ahead.isBusy = false
        if ahead.text != q {
            if !ahead.text.isEmpty { askAhead(after: max(
                0,
                ahead.pause - (ProcessInfo.processInfo.systemUptime * 1000 - ahead.keyAt)
            )) }
            return
        }
        guard let rows, !rows.isEmpty, q == text, listed?.text != q || listed?.full != true else { return }
        // a kind of place waits for all its sources
        if PlaceCategory
            .match(PlaceSearch.splitOpenNow(PlaceCategory.withoutNearPhrase(q)).text) != nil || BundledPlaces.asksKind(
                q,
                kinds: env.tiles?.kinds ?? []
            ) { return }
        placeCategory = nil
        results = SearchRank.nudgeNearYou(text: q, list: rows, nearestFirst: false, here: env.context().gps)
        isExpanded = false
        isPartial = false
        listed = (q, false)
    }

    // MARK: Searching a part of the map

    /// "Search this area": the places for the text in the part of the map in view; nil when something else was searched for
    /// meanwhile. The rows and the kind of place become these, unless there are none.
    func searchArea(_ q: String) async -> (places: [SearchResult], openNow: Bool)? {
        searchID += 1
        let id = searchID, context = env.context(), origin = context.origin(for: field), places = env.places
        async let online = Within.seconds(4) { try? await places.search(
            q,
            center: context.center,
            origin: origin,
            radiusKm: context.radiusKm,
            area: context.view
        ) }
        async let kante = kanteRows(q, from: origin)
        async let loaded: Void = loadTiles(context, area: true)
        let (o, k, _) = await (online, kante, loaded)
        let local = await Self.match(q, in: await env.tiles?.searchIndex() ?? .empty, from: origin, area: context.view)
        if id != searchID { return nil }
        let all = SearchRank.combine(text: q, .init(swisstopo: nil, online: o, local: local, kante: k))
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
        /// What the best ones were chosen from, for choosing again with `better`.
        fileprivate var pool: [SearchResult] = []
        fileprivate var origin: LatLon, view: SearchArea
    }

    /// The best places of a category around the middle of the map, or only those in the part of it in view
    /// (apps/web/src/app/categories.ts `loadCategory`); without an answer, those of the map's tiles by distance.
    func best(of c: SearchCategory, inView: Bool) async -> CategoryAnswer {
        let context = env.context(), origin = context.origin(for: field), q = c.query ?? c.label, places = env.places
        let area = inView ? context.view : nil
        let tiles = Task { await loadTiles(context, area: inView) }
        let online = await Within.seconds(4) { try? await places.search(
            q,
            center: context.center,
            origin: origin,
            radiusKm: context.radiusKm,
            area: area
        ) }
        var a = CategoryAnswer(
            openNow: online?.openNow ?? false,
            answered: online != nil,
            origin: origin,
            view: context.view
        )
        a.pool = PlaceSearch.nearestPool(online?.results ?? [], from: origin, 30)
        if !a.pool.isEmpty {
            a.places = SearchCategories.best(a.pool, of: c, from: origin, view: a.view)
        } else {
            await tiles.value
            let local = await Self.match(
                q,
                in: await env.tiles?.searchIndex() ?? .empty,
                from: origin,
                area: context.view
            )
            a.places = Array(PlaceSearch.nearestFirst(local.kinds, from: origin).prefix(15))
        }
        return a
    }

    /// Chosen again once the photos, hours and how well known they are have been looked up; nil when nothing needs to be.
    func better(_ a: CategoryAnswer, of c: SearchCategory) async -> [SearchResult]? {
        guard !a.pool.isEmpty, env.places.wantsDetails(a.pool) else { return nil }
        return SearchCategories.best(await env.places.enrich(a.pool), of: c, from: a.origin, view: a.view)
    }
}
