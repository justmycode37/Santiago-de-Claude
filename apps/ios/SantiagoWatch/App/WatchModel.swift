import Foundation
import Observation
import WatchKit
import WidgetKit

/// A page of the watch app.
nonisolated enum WatchPage: Hashable, Sendable {
    /// The trip under way.
    case trip
    case board(OutsideStop)
    /// The next ways to a place.
    case ways(WatchPlace)
    /// One of them, with its steps; nil: a saved journey, opened from a complication.
    case way(OutsideJourney, to: WatchPlace?)
    case search
}

/// What the watch app knows, and where it is. What comes from the iPhone is in `news`; the stores of the pages ask the engine.
@Observable final class WatchModel {
    /// The app group of the watch: what the complications read.
    let store: OutsideStore
    private(set) var news: WatchNews?
    var path: [WatchPage] = [] {
        // (before the page that comes asks from there)
        didSet { if isInFront, path != oldValue { position.forgetOld() } }
    }
    var isInFront = false {
        didSet {
            guard isInFront, !oldValue else { return }
            position.forgetOld()
            open()
            phone.askForNews()
        }
    }

    let trip: TripStore
    let position = Position()
    let ways: WaysStore
    let boards: BoardStore
    let heard: HeardStore
    let near = NearStore()
    private let faces: WatchFaceTeller
    /// What they look for another way for.
    private var broken: BrokenTrip?
    /// What was typed or said for the search.
    var typed = ""
    #if DEBUG
        /// In place of what the devices say, for pictures (`WatchScene`).
        var made = WatchMade()
    #endif
    @ObservationIgnored let phone: PhoneLink
    @ObservationIgnored private var inbox: WatchInbox

    init(store: OutsideStore = .shared, own: UserDefaults = .standard) {
        self.store = store
        inbox = WatchInbox(store: store, own: own)
        (ways, boards, heard) = (WaysStore(store: store, own: own), BoardStore(store: store), HeardStore(store: store))
        faces = WatchFaceTeller(store: store, ways: ways)
        phone = PhoneLink(store: store)
        trip = TripStore(store: store, phone: phone)
        WatchLine.open(store) { [trip] in Task { @MainActor in trip.look() } }
        trip.notices.opened = { [weak self] in self?.path = [.trip] }
        trip.isOnPage = { [weak self] in self?.isOnShow(.trip) == true }
        phone.heard = { [weak self] in self?.take($0, asked: $1) }
        phone.heardTrip = { [weak self] in self?.take($0) }
        phone.mark = { [weak self] in self?.inbox.heard.count ?? 0 }
        phone.isBack = { [weak self] in if self?.isInFront == true { self?.phone.askForNews() } }
        position.lost = { [weak self] isRefused in
            self?.near.forget()
            if isRefused { self?.ways.forget() }
        }
        open()
        phone.start()
    }

    var state: OutsideState { news?.state ?? .none }
    var words: OutsideWords { state.words }
    var watchWords: WatchWords { news?.words ?? .own }

    /// How far the watch's clock is behind the timetable's (s). All that is asked for has the timetable's time, and so have the pages; only what the trip says
    /// (`TripPage.now`) is by the watch's.
    var clockError: Double { store.clockError }
    var time: Double { Date.now.timeIntervalSince1970 + clockError }

    /// What the iPhone says takes the place of what it said before (`WatchInbox`).
    /// - Parameter asked: `PhoneLink.mark` when the watch asked for it
    func take(_ new: WatchNews, asked: Int? = nil) {
        open()
        if let isNews = inbox.take(new, asked: asked) { show(isNews) }
    }
    func take(_ word: WatchTripWord) {
        open()
        if inbox.take(word) { show(false) }
    }
    /// Reads what is kept, as soon as the watch was unlocked: watchOS may have started the app before that.
    private func open() {
        guard let isNews = inbox.open() else { return }
        trip.open()
        show(isNews)
    }
    private func show(_ isForComplications: Bool) {
        if let new = inbox.heard.news {
            if news?.last != nil, new.last == nil { boards.forget(but: Set(new.stops.map(\.uic))) }
            if news != new { news = new }
            trip.take(new)
            faces.take(new)
            ways.take(saved: Set(new.spots.values), onShow: placeOnShow?.spot)
        }
        if isForComplications { WidgetCenter.shared.reloadAllTimelines() }
    }
    /// watchOS has woken the app for the trip (`TripStore.refresh`).
    func refresh() async {
        open()
        await trip.refresh()
    }

    /// A complication or a control was tapped to come here: what it opened stays, also where a trip is under way (`WatchRoot`).
    @ObservationIgnored var isLinked = false
    /// A tap on a complication (`OutsideLink`).
    func open(_ url: URL) {
        guard let hash = url.fragment(percentEncoded: true), let link = OutsideLink(hash: "#" + hash) else { return }
        open(link)
    }
    func open(_ link: OutsideLink) {
        isLinked = true
        switch link {
        case .home: ways(OutsidePlace.home)
        case .work: ways(OutsidePlace.work)
        case .saved(let id): ways(id)
        case .board(let uic): openBoard(uic)
        case .journey(let id):
            if id == OutsideJourney.followed { return path = [.trip] }
            // (a saved one is shown with its steps and Start, and with what the complication has heard of it)
            heard.look(id)
            path = saved(id).map { [.way($0, to: nil)] } ?? []
        case .search:
            typed = ""
            path = [.search]
        case .departures, .recent: path = []
        }
    }
    /// A saved journey as it is known by now; nil: it is over, or no longer saved.
    func saved(_ id: String) -> OutsideJourney? {
        (news?.journeys.first { $0.id == id }).map { heard.latest($0) }.flatMap { $0.isOver(time) ? nil : $0 }
    }
    private func ways(_ id: String) {
        guard let place = place(id) else { return path = [] }
        path = [.ways(place)]
    }
    /// A saved place with where it is; nil where that is not known.
    func place(_ id: String) -> WatchPlace? {
        guard let p = state.places.first(where: { $0.id == id }), let spot = news?.spots[id] else { return nil }
        return WatchPlace(title: p.title, symbol: p.symbol, spot: spot)
    }

    // MARK: Where they are

    var whereabouts: Position.State {
        #if DEBUG
            if let made = made.position { return made }
        #endif
        return position.state
    }
    /// Why nothing can be planned from here, where they can do something about it.
    var noPosition: String? {
        switch whereabouts {
        case .refused: watchWords.allowPosition
        case .imprecise: watchWords.exactPosition
        default: nil
        }
    }
    /// Well enough known to plan from; a fix of a whole district is not.
    var here: WatchSpot? {
        guard case .at(let c, let metres) = whereabouts, metres <= 500 else { return nil }
        return WatchSpot(latitude: c.latitude, longitude: c.longitude)
    }
    /// A place with the stop they go there from by now, where that is on the way of a trip that does not work any more; every other place as it is.
    func asNow(_ place: WatchPlace, now: Double) -> WatchPlace {
        guard place.from != nil, let broken else { return place }
        guard let page = tripPage, let trip = page.journey, WatchTripRules.isSame(trip, broken.journey)
        else { return broken.place(place, now: now) }
        return broken.place(place, as: trip, isBroken: page.now.tone == .trouble, now: now)
    }
    /// How to ask for the ways to a place now; nil: it is not known from where, or no longer from the stop it names (the page is about to ask from the next one).
    func ask(_ place: WatchPlace) -> WaysStore.Ask? {
        let now = time, there = asNow(place, now: now)
        guard there.key == place.key else { return nil }
        return there.start(here: here, now: now).map { WaysStore.Ask(
            from: $0.spot,
            options: news?.options ?? Data(),
            lessOutside: news?.lessOutside ?? false,
            time: $0.time,
            engine: state.engine
        ) }
    }
    /// From where they go to a place, for what is shown of the ways there.
    func start(to place: WatchPlace, now: Double) -> WatchWhere {
        if let start = place.start(here: here, now: now) { return .at(start.spot, when: start.time) }
        switch whereabouts {
        case .refused, .imprecise: return .refused
        case .missing: return .missing
        case .unknown, .asking, .at: return .looking
        }
    }
    /// What every page shows of the ways to a place.
    func shown(_ place: WatchPlace, now: Double) -> WaysShown {
        (ways.kept[place.key] ?? KeptWays()).shown(words, start(to: place, now: now), now: now)
    }

    // MARK: What is on show

    /// The page is the one somebody looks at now: only that one asks.
    func isOnShow(_ page: WatchPage) -> Bool {
        isInFront && path.last == page
    }
    var isHomeOnShow: Bool { isInFront && path.isEmpty }
    /// The place whose ways are on show, or one of them.
    var placeOnShow: WatchPlace? {
        guard isInFront else { return nil }
        switch path.last {
        case .ways(let place): return place
        case .way(_, let place): return place
        default: return nil
        }
    }
    var needsPosition: Bool {
        if isInFront, case .board = path.last { return true }
        return isHomeOnShow || placeOnShow != nil
    }

    /// Where the platforms of a stop are.
    func edges(of stop: OutsideStop) async -> [WatchSpot] {
        guard let uic = Int(stop.uic), let pack = await PlatformStore.shared.pack() else { return [] }
        return pack.stop(uic: uic)?.edges.map { WatchSpot(latitude: $0.latitude, longitude: $0.longitude) } ?? []
    }

    /// A stop as somewhere to go to.
    func place(of stop: OutsideStop) async -> WatchPlace? {
        guard let uic = Int(stop.uic), let pack = await PlatformStore.shared.pack(), let s = pack.stop(uic: uic),
              let edge = s.edges.first else { return nil }
        return WatchPlace(
            title: stop.name,
            symbol: s.mode == .train ? "tram" : s.mode == .boat ? "ferry" : s.mode == .cable ? "cablecar" : s
                .mode == .tram ? "tram" : "bus",
            spot: WatchSpot(latitude: edge.latitude, longitude: edge.longitude, station: stop.stations.first)
        )
    }

    /// The trip does not work any more: the ways to where it was to go. On board from the stop where they get off, for when they are there; else from where they are,
    /// or from the stop they are at by its times where that is not known (`asNow`).
    func findOtherWay() {
        guard let page = tripPage, let journey = page.journey else { return path = [] }
        let t = time, isBroken = page.now.tone == .trouble,
            own = state.places.first { $0.title == journey.destination }.flatMap { place($0.id) }
        Task {
            var there = own, trip = BrokenTrip(journey: journey)
            if there == nil { there = await place(called: journey.rides.last?.to, in: journey) }
            if let next = journey.goesOn(t, isBroken: isBroken) {
                trip.stops[next.stop] = await place(called: next.stop, in: journey)?.spot
            }
            broken = trip
            path = there.map { [.ways(trip.place($0, isBroken: isBroken, now: t))] } ?? []
            // (the others, for when they are further on)
            for name in trip.names where trip.stops[name] == nil {
                trip.stops[name] = await place(called: name, in: journey)?.spot
            }
            if broken?.journey == journey { broken = trip }
        }
    }
    /// A stop of a trip: by its id, else the one of exactly this name. (One with a name like it would be somewhere else.)
    private func place(called name: String?, in journey: OutsideJourney) async -> WatchPlace? {
        guard let name, let pack = await PlatformStore.shared.pack() else { return nil }
        let id = journey.station(of: name)
        guard let stop = id.flatMap(PlatformPack.uic).flatMap({ StopSearch.stop(String($0), in: pack) })
            ?? StopSearch.named(name, in: pack), var place = await place(of: stop) else { return nil }
        if let id { place.spot.station = id }
        return place
    }

    // MARK: The trip

    /// There is one: the app opens at it.
    var isUnderWay: Bool {
        #if DEBUG
            if made.staysHome { return false }
        #endif
        return tripPage != nil
    }
    /// Where another trip goes to that ends when this one is started, wherever it is followed; nil: none does.
    func replaces(_ journey: OutsideJourney) -> String? {
        guard let page = tripPage, page.now.tone != .arrived, page.now.tone != .trouble,
              page.journey.map({ !WatchTripRules.isSame($0, journey) }) ?? true else { return nil }
        return page.words.destination
    }
    func start(_ journey: OutsideJourney) {
        WKInterfaceDevice.current().play(.start)
        trip.start(journey)
        path = [.trip]
    }
    func endTrip() {
        WKInterfaceDevice.current().play(.stop)
        trip.end()
        path = []
    }
}
