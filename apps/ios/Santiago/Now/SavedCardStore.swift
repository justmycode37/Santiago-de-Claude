import Foundation
import Observation

/// The saved journeys on the Now page: each its own rides and times, not the place it goes to (that is `NowTargets`). Their live times are asked for by the
/// rides, only while the page is on show, only of the cards on it, and seldom while it is long until then (`SavedSays.restS`).
@Observable
final class SavedCardStore {
    /// "Show all".
    var showsAll = false

    private var heard: [String: SavedHeard] = [:]
    private var pins: JourneyPins
    private var retries: [String: NowRetry] = [:]
    @ObservationIgnored private var tried: [String: Double] = [:]

    @ObservationIgnored private let list: (Date) -> [SavedJourney]
    @ObservationIgnored private let trip: @Sendable (Kante_V1_TripRequest) async throws -> Kante_V1_Trip
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let secs: () -> Double

    init(
        list: @escaping (Date) -> [SavedJourney],
        trip: @escaping @Sendable (Kante_V1_TripRequest) async throws -> Kante_V1_Trip,
        defaults: UserDefaults = .standard,
        now: @escaping () -> Date = { AppClock.now },
        secs: @escaping () -> Double = NowRetry.clock
    ) {
        (self.list, self.trip, self.defaults, self.now, self.secs) = (list, trip, defaults, now, secs)
        pins = .read(defaults)
    }

    func cards(now: Double) -> [SavedCard] {
        #if DEBUG
            let saved = standIn ?? list(Date(timeIntervalSince1970: now))
        #else
            let saved = list(Date(timeIntervalSince1970: now))
        #endif
        return saved.map { SavedCard(
            saved: $0,
            says: SavedSays($0, heard: heard[$0.id], now: now),
            isPinned: pins.ids.contains($0.id)
        ) }
    }
    func placed(now: Double) -> SavedCard.Placed {
        SavedCard.placed(cards(now: now), now: now, all: showsAll)
    }

    /// Where those go that are not there yet: the place needs no second card because it was searched for.
    func ends(now: Double) -> [HistoryPlace] {
        cards(now: now).filter { $0.says.stage != .there }
            .compactMap { $0.saved.j.to.place.historyPlace }
    }

    /// When a card says something else by itself, after `now`.
    func goes(after now: Date) -> [Date] {
        cards(now: now.timeIntervalSince1970).flatMap(\.says.goes).map { Date(timeIntervalSince1970: $0) }
            .filter { $0 > now }
    }

    /// As of when its live times are, where that has to be said.
    func note(_ c: SavedCard, now: Double, isOnline: Bool) -> NowShown.Note? {
        guard let h = heard[c.saved.id], c.says.isOld(asked: h.at, now: now) else { return nil }
        return .init(why: !isOnline ? .noInternet : retries[c.saved.id]?.isSaid() == true ? .failed : .old, asked: h.at)
    }

    // MARK: Asking

    /// Those that had no answer: when to ask again.
    var waiting: [NowRetry] { Array(retries.values) }

    /// Asks for the cards on show that need it, side by side; `all`: for every one (pulled down).
    func refresh(all: Bool = false) async {
        #if DEBUG
            if standIn != nil { return }
        #endif
        let t = now().timeIntervalSince1970
        let due = placed(now: t).all.filter { c in
            let id = c.saved.id
            return c.says.stage != .there && (all || retries[id]?.isDue(secs()) == true || c.says.isDue(
                asked: heard[id]?.at,
                tried: tried[id],
                now: t
            ))
        }
        for c in due { tried[c.saved.id] = t }
        var open = Set(due.map(\.saved.id))
        await withTaskGroup(of: NowAnswer<[SavedRide?]>.self) { group in
            for c in due {
                let id = c.saved.id, asks = SavedRide.asks(c.saved.j.rides), trip = trip
                group.addTask {
                    do { return NowAnswer(id: id, result: .success(try await Self.rides(asks, trip))) } catch {
                        return NowAnswer(
                            id: id,
                            result: .failure(error)
                        )
                    }
                }
            }
            for await a in group {
                guard !Task.isCancelled else { continue }
                open.remove(a.id)
                switch a.result {
                case .success(let rides): (heard[a.id], retries[a.id]) = (SavedHeard(rides: rides, at: t), nil)
                case .failure(let error):
                    var retry = retries[a.id] ?? NowRetry()
                    retry.miss(error, at: secs())
                    retries[a.id] = retry
                }
            }
        }
        for id in open { tried[id] = nil } // (the page was left: asked for at once when it is back)
        let there = Set(list(now()).map(\.id))
        if retries.keys.contains(where: { !there.contains($0) }) { retries = retries.filter { there.contains($0.key) } }
    }

    /// A journey's rides, one after the other: there are two or three. One the engine does not know, as it is too far ahead, is none to ask for again at once.
    private nonisolated static func rides(
        _ asks: [SavedRide.Ask],
        _ trip: @Sendable (Kante_V1_TripRequest) async throws -> Kante_V1_Trip
    ) async throws -> [SavedRide?] {
        var out: [SavedRide?] = []
        for ask in asks {
            do { out.append(SavedRide(try await trip(.with { ($0.id, $0.date) = (ask.trip, ask.date) }), ask)) }
            catch let e as KanteError where e.reason == .refused { out.append(nil) }
        }
        return out
    }

    // MARK: Changed by hand

    func isPinned(_ id: String) -> Bool {
        pins.ids.contains(id)
    }
    func pin(_ id: String, _ isPinned: Bool) {
        pins.set(id, pinned: isPinned, among: list(now()).map(\.id))
        pins.write(defaults)
    }

    #if DEBUG
        /// Journeys that are not asked for (scenes).
        func show(_ journeys: [SavedJourney], heard: [String: SavedHeard], pinned: [String]) {
            (standIn, self.heard) = (journeys, heard)
            for id in pinned { pins.set(id, pinned: true, among: journeys.map(\.id)) }
        }
        private var standIn: [SavedJourney]?
    #endif
}
