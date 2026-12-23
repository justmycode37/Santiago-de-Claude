import CoreLocation
import Observation
import SwiftUI

/// What the Now page shows above the departures: for Home, Work and the usual routes, when to leave for them from here. It asks the
/// engine for one plan a card, only while the page is on show, and again when the answer is a minute or two old, when none of its
/// connections can be reached any more, when you are somewhere else, or when it is asked to. In between the minutes go on by themselves.
@Observable
final class NowStore {
    struct Card: Identifiable {
        var target: NowTarget
        /// The ways there, as the last answer had them.
        var options: [NowOption] = []
        /// When that was, Unix seconds; nil before the first answer.
        var asked: Double?
        /// Where from.
        var from: LatLon?
        /// The last try had no answer.
        var failed = false
        /// The engine knows no way there.
        var hasNoWay: Bool { asked != nil && options.isEmpty }
        var id: String { target.id }
    }

    private(set) var cards: [Card] = []

    @ObservationIgnored private let app: AppModel
    @ObservationIgnored private let search: SearchStore
    @ObservationIgnored private let engine: JourneyEngine
    @ObservationIgnored private let shelter: Shelter
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let savedJourneys: SavedJourneyStore?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let online: () -> Bool
    /// The last answers, also of the last time the app was open: what is shown without a connection.
    @ObservationIgnored private var kept: [String: Kept]
    @ObservationIgnored private var tried: [String: Double] = [:]
    /// The settings the answers were asked with.
    @ObservationIgnored private var askedWith: Kante_V1_PlanOptions?
    @ObservationIgnored private var askedLess = false

    static let key = "santiago.now.v1"
    /// Somewhere else: further than this from where the last plan was asked for.
    static let movedM = 200.0
    /// After no answer it is tried again after this long.
    static let restS = 20.0

    private struct Kept: Codable { var options: [NowOption]; var asked: Double; var lat: Double; var lon: Double }

    init(app: AppModel, search: SearchStore, engine: JourneyEngine? = nil, shelter: Shelter = .bundled, defaults: UserDefaults = .standard, savedJourneys: SavedJourneyStore? = nil,
         now: @escaping () -> Date = { AppClock.now }, online: (() -> Bool)? = nil) {
        (self.app, self.search, self.shelter, self.defaults, self.now) = (app, search, shelter, defaults, now)
        self.savedJourneys = savedJourneys
        self.engine = engine ?? JourneyEngine(app.kante)
        self.online = online ?? { [weak app] in app?.journeys.isOnline ?? true }
        kept = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: Kept].self, from: $0) } ?? [:]
    }

    var isOnline: Bool { online() }
    var here: LatLon? { app.location.location.map { LatLon($0.coordinate) } }
    /// Neither, or which of the two is still to be set.
    var missing: [SavedRole] { [.home, .work].filter { search.saved.get($0) == nil } }

    /// The page is on show: until the task ends the cards follow what is saved, where you are and the time.
    func run() async {
        #if DEBUG
        if isStandIn { return }
        #endif
        cards = [] // (looked at anew: the order may be another one)
        while !Task.isCancelled {
            update()
            await refresh()
            try? await Task.sleep(for: .seconds(5))
        }
    }

    /// Which cards there are.
    func update() {
        let t = now(), ms = t.timeIntervalSince1970 * 1000
        let journeys = (savedJourneys ?? app.journeys.saved).list(now: t).compactMap { s -> NowTargets.Route? in
            guard let from = s.j.from.place.historyPlace, let to = s.j.to.place.historyPlace else { return nil }
            return .init(id: s.id, from: from, to: to)
        }
        let wanted = NowTargets.targets(saved: search.saved.list, journeys: journeys, history: search.history.isOn() ? search.history.log.list : [], here: here,
                                        hour: Self.hour(t), now: ms) { Self.hour(Date(timeIntervalSince1970: $0 / 1000)) }
        let targets = NowTargets.keepingOrder(cards.map(\.target), wanted)
        if targets == cards.map(\.target) { return }
        cards = targets.prefix(NowTargets.most).map { target in
            if var old = cards.first(where: { $0.id == target.id }) { old.target = target; return old }
            guard let k = kept[target.id], isNear(LatLon(lat: k.lat, lon: k.lon)), NowOption.next(k.options, now: t.timeIntervalSince1970) != nil else { return Card(target: target) }
            return Card(target: target, options: k.options, asked: k.asked, from: LatLon(lat: k.lat, lon: k.lon))
        }
    }

    private static func hour(_ t: Date) -> Int { SwissTime.calendar.component(.hour, from: t) }

    /// Without a position the last answers are taken for right.
    private func isNear(_ p: LatLon) -> Bool { here.map { $0.metres(to: p) < Self.movedM } ?? true }

    /// Asks for the cards that need it, side by side; `all`: for every one (pulled down).
    func refresh(all: Bool = false) async {
        #if DEBUG
        if isStandIn { return }
        #endif
        guard let from = here, isOnline else { return }
        let options = app.settings.settings.planOptions, less = app.settings.settings.lessOutside, t = now().timeIntervalSince1970
        let isOther = askedWith.map { $0 != options || askedLess != less } ?? false
        (askedWith, askedLess) = (options, less)
        let due = cards.filter { c in
            if all || isOther { return true }
            if let last = tried[c.id], abs(t - last) < Self.restS { return false }
            return NowOption.isDue(c.options, asked: c.asked, now: t) || c.from.map { from.metres(to: $0) > Self.movedM } == true
        }
        await withTaskGroup(of: (String, Result<[NowOption], Error>).self) { group in
            for c in due {
                tried[c.id] = t
                let end = JourneyEnd(c.target.to.searchResult.appPlace)
                let trip = JourneyTrip(from: JourneyEnd(.currentLocation(from.coordinate)), to: end, query: JourneyTimeQuery(), options: options, lessOutside: less)
                let id = c.id
                group.addTask { [engine, shelter] in
                    do {
                        let r = try await trip.plan(engine, shelter: shelter).result
                        return (id, .success(((r?.list ?? []) + (r?.walk.map { [$0] } ?? [])).compactMap { NowOption(JourneyTimeline($0, destination: "")) }))
                    } catch { return (id, .failure(error)) }
                }
            }
            for await (id, answer) in group {
                guard !Task.isCancelled, let i = cards.firstIndex(where: { $0.id == id }) else { continue }
                switch answer {
                case .success(let found):
                    (cards[i].options, cards[i].asked, cards[i].from, cards[i].failed) = (found, t, from, false)
                    kept[id] = Kept(options: found, asked: t, lat: from.lat, lon: from.lon)
                case .failure: cards[i].failed = true
                }
            }
        }
        if !due.isEmpty, !Task.isCancelled { save(t) }
    }

    private func save(_ t: Double) {
        kept = kept.filter { NowOption.next($0.value.options, now: t) != nil }
        if let data = try? JSONEncoder().encode(kept) { defaults.set(data, forKey: Self.key) }
    }

    /// The history was cleared, or a place removed: nothing of it stays here either.
    func forget(_ id: String) {
        kept[id] = nil
        cards.removeAll { $0.id == id }
        save(now().timeIntervalSince1970)
    }

    #if DEBUG
    /// Cards that are not asked for (scenes, previews).
    func show(_ cards: [Card]) { (self.cards, isStandIn) = (cards, true) }
    @ObservationIgnored private var isStandIn = false
    #endif
}
