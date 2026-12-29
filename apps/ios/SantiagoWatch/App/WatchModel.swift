import Foundation
import Observation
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
    @ObservationIgnored let phone: PhoneLink
    @ObservationIgnored private var inbox: WatchInbox

    init(store: OutsideStore = .shared, own: UserDefaults = .standard) {
        WatchLine.open()
        self.store = store
        inbox = WatchInbox(store: store, own: own)
        phone = PhoneLink()
        trip = TripStore(store: store, phone: phone)
        trip.send = WatchLine.send
        trip.notices.opened = { [weak self] in self?.path = [.trip] }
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
            path = [.board(news?.stops.first { $0.uic == uic } ?? OutsideStop(uic: uic, name: words.departures))]
        case .journey: path = [.trip]
        case .search: path = [.search]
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
}
