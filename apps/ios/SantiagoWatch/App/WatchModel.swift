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
    var isInFront = false { didSet { if isInFront, !oldValue { phone.askForNews() } } }

    let trip: TripStore
    let position = Position()
    @ObservationIgnored let phone: PhoneLink
    private let own: UserDefaults

    init(store: OutsideStore = .shared, own: UserDefaults = .standard) {
        (self.store, self.own) = (store, own)
        WatchLine.open()
        news = own.data(forKey: WatchNews.key).flatMap { try? JSONDecoder().decode(WatchNews.self, from: $0) }
        phone = PhoneLink()
        trip = TripStore(store: store, phone: phone)
        trip.send = WatchLine.send
        trip.notices.opened = { [weak self] in self?.path = [.trip] }
        if let news { trip.take(news) }
        phone.heard = { [weak self] in self?.take($0) }
        phone.heardTrip = { [weak self] in self?.take($0) }
        phone.start()
    }

    var state: OutsideState { news?.state ?? .none }
    var words: OutsideWords { state.words }
    var watchWords: WatchWords { news?.words ?? .own }

    /// What the iPhone says takes the place of what it said before; an older letter that comes late does not.
    func take(_ new: WatchNews) {
        guard new.at >= news?.at ?? 0 else { return }
        var new = new
        // (what the trip says may have come by itself, after this was written)
        if let said = news?.trip, said.at > max(new.at, new.trip?.at ?? 0) { new.trip = said }
        news = new
        own.set(try? JSONEncoder().encode(new), forKey: WatchNews.key)
        var changed = store.tell(new.state)
        trip.take(new)
        if let stop = new.stops.first, store.lastStop != stop { store.remember(stop); changed = true }
        if changed { WidgetCenter.shared.reloadAllTimelines() }
    }
    func take(_ trip: WatchTrip?) {
        guard var n = news, let trip, trip.at >= n.trip?.at ?? n.at else { return }
        n.trip = trip
        news = n
        self.trip.take(n)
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
