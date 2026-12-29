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
    /// One of them, with its steps.
    case way(OutsideJourney)
    case search
}

/// Somewhere to go to: a saved place, or a stop that was searched for.
nonisolated struct WatchPlace: Codable, Hashable, Sendable {
    var title: String
    var symbol: String
    var spot: WatchSpot
    /// From where, as long as it is not known where they are: the stop a trip that no longer works would have come to next.
    var from: WatchSpot?
}

/// What the watch app knows, and where it is. What comes from the iPhone is in `news`; the stores of the pages ask the engine.
@Observable final class WatchModel {
    /// The app group of the watch: what the complications read.
    let store: OutsideStore
    private(set) var news: WatchNews?
    var path: [WatchPage] = []
    var isInFront = false {
        didSet {
            guard isInFront, !oldValue else { return }
            open()
            phone.askForNews()
        }
    }

    let trip: TripStore
    let position = Position()
    let ways: WaysStore
    let boards: BoardStore
    let near = NearStore()
    /// What was typed or said for the search.
    var typed = ""
    #if DEBUG
        /// In place of what the devices say, for pictures (`WatchScene`).
        var made = WatchMade()
    #endif
    @ObservationIgnored let phone: PhoneLink
    @ObservationIgnored private var inbox: WatchInbox

    init(store: OutsideStore = .shared, own: UserDefaults = .standard) {
        WatchLine.open()
        self.store = store
        inbox = WatchInbox(store: store, own: own)
        (ways, boards) = (WaysStore(own: own), BoardStore(store: store))
        phone = PhoneLink(store: store)
        trip = TripStore(store: store, phone: phone)
        trip.send = WatchLine.send
        trip.notices.opened = { [weak self] in self?.path = [.trip] }
        trip.isOnPage = { [weak self] in self?.isOnShow(.trip) == true }
        phone.heard = { [weak self] in self?.take($0, asked: $1) }
        phone.heardTrip = { [weak self] in self?.take($0) }
        phone.mark = { [weak self] in self?.inbox.heard.count ?? 0 }
        phone.isBack = { [weak self] in if self?.isInFront == true { self?.phone.askForNews() } }
        open()
        phone.start()
    }

    var state: OutsideState { news?.state ?? .none }
    var words: OutsideWords { state.words }
    var watchWords: WatchWords { news?.words ?? .own }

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
            if news != new { news = new }
            trip.take(new)
            ways.saved = Set(new.spots.values)
        }
        if isForComplications { WidgetCenter.shared.reloadAllTimelines() }
    }
    /// watchOS has woken the app for the trip (`TripStore.refresh`).
    func refresh() async {
        open()
        await trip.refresh()
    }

    /// A tap on a complication (`OutsideLink`).
    func open(_ url: URL) {
        guard let hash = url.fragment(percentEncoded: true), let link = OutsideLink(hash: "#" + hash) else { return }
        open(link)
    }
    func open(_ link: OutsideLink) {
        switch link {
        case .home: ways(OutsidePlace.home)
        case .work: ways(OutsidePlace.work)
        case .saved(let id): ways(id)
        case .board(let uic):
            path =
                [.board((news.map { $0.stops + [$0.last].compactMap(\.self) } ?? [])
                            .first { $0.uic == uic } ?? OutsideStop(
                                uic: uic,
                                name: words.departures
                            ))]
        case .journey(let id):
            if id == OutsideJourney.followed { return path = [.trip] }
            // (a saved one is shown with its steps and Start)
            let saved = news?.journeys
                .first { $0.id == id && !$0.isOver(Date.now.timeIntervalSince1970 + store.clockError) }
            path = saved.map { [.way($0)] } ?? []
        case .search:
            typed = ""
            path = [.search]
        case .departures, .recent: path = []
        }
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
    /// How to ask for the ways to a place now.
    func ask(_ place: WatchPlace) -> WaysStore.Ask? {
        (here ?? place.from).map { WaysStore.Ask(
            from: $0,
            options: news?.options ?? Data(),
            lessOutside: news?.lessOutside ?? false,
            engine: state.engine
        ) }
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
        for case .ways(let place) in path.suffix(2) { return place }
        return nil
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

    /// The trip does not work any more: the ways to where it was to go, from where they are, else from its next stop.
    func findOtherWay() {
        guard let journey = tripPage?.journey else { return path = [] }
        let next = journey.nextStop(Date.now.timeIntervalSince1970 + store.clockError),
            own = state.places.first { $0.title == journey.destination }.flatMap { place($0.id) }
        Task {
            var there = own
            if there == nil { there = await place(called: journey.rides.last?.to) }
            there?.from = await place(called: next)?.spot
            path = there.map { [.ways($0)] } ?? []
        }
    }
    private func place(called name: String?) async -> WatchPlace? {
        guard let name, let pack = await PlatformStore.shared.pack(), let stop = StopSearch.find(
            name,
            in: pack,
            limit: 1
        ).first else { return nil }
        return await place(of: stop)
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
