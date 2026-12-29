import Foundation
import Observation

/// The ways to the places on show: one answer for each, whichever page asks. A page keeps them while it is on show (`keep`) and nobody else asks.
@Observable final class WaysStore {
    /// By where they go, so that a place that has moved has none.
    private(set) var kept: [WatchPlace.Key: KeptWays] = [:]
    @ObservationIgnored private let asks = OneAtATime<WatchPlace.Key>()
    /// The saved places: what was found for them outlasts the app, so that a page opened again has something to show at once. Of others nothing is kept, and what
    /// was kept of a place goes with it. nil: nobody has said yet.
    @ObservationIgnored private var saved: Set<WatchSpot>?
    /// It goes up with `forget`: what was asked for before is not kept after it.
    @ObservationIgnored private var round = 0
    private let store: OutsideStore
    private let own: UserDefaults
    @ObservationIgnored var send: (URLRequest) async throws -> (Data, URLResponse) = OutsideBoard.send
    /// After each answer, and when something may no longer be kept: the complication has the same (`WatchFaceTeller`).
    @ObservationIgnored var changed: () -> Void = {}
    private static let key = "ways.kept.v1"
    private struct Kept: Codable { var place: WatchSpot, ways: KeptWays }

    /// - Parameter store: it knows how far the watch's clock is off
    init(store: OutsideStore, own: UserDefaults) {
        (self.store, self.own) = (store, own)
        let all = own.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Kept].self, from: $0) } ?? []
        kept = Dictionary(all.map { (WatchPlace.Key(to: $0.place), $0.ways) }) { a, _ in a }
    }
    /// Made up for a picture: nothing is asked for.
    @ObservationIgnored var isMadeUp = false

    struct Ask {
        var from: WatchSpot
        var options = Data()
        var lessOutside = false
        /// When to leave from there; nil: now.
        var time: Double?
        var engine: String
    }

    /// The timetable's time.
    private var time: Double { Date.now.timeIntervalSince1970 + store.clockError }

    /// Asks for one place as often as it needs, until the task ends: the page has gone, or nobody looks at it.
    /// - Parameter ask: how to ask now; nil: it is not known from where
    func keep(_ place: WatchPlace, _ ask: () -> Ask?) async {
        guard !isMadeUp else { return }
        await asks.keep(place.key) {
            guard let how = ask() else { return 0.5 }
            // (looked at again every few seconds, for they may have walked on)
            return min(5, (kept[place.key] ?? KeptWays()).nextAsk(time, here: how.from, when: how.time) - time)
        } ask: { if let how = ask() { await load(place, how) } }
    }

    /// Once, now: a pull.
    func ask(_ place: WatchPlace, _ how: Ask) async {
        guard !isMadeUp else { return }
        await asks.once(place.key) { await load(place, how) }
    }

    private func load(_ place: WatchPlace, _ how: Ask) async {
        let answer: Result<OutsidePlan.Answer, Error>, before = round
        do {
            answer = .success(try await OutsidePlan.load(
                from: how.from, to: place.spot, name: place.title, options: how.options, lessOutside: how.lessOutside,
                time: how.time, engine: how.engine, now: { time }, send: send
            ))
        } catch { answer = .failure(error) }
        // (nobody waits for it any more, or it may not be known any more)
        guard !Task.isCancelled, round == before else { return }
        kept[place.key] = (kept[place.key] ?? KeptWays()).after(answer, to: place.title, from: how.from, now: time)
        if case .success = answer { write() }
    }

    // MARK: What is kept

    /// These are the saved places now. What was found for one that is no longer among them goes, unless it is on show.
    func take(saved new: Set<WatchSpot>, onShow: WatchSpot? = nil) {
        guard saved != new, !isMadeUp else { return }
        for gone in (saved ?? Set(kept.keys.map(\.to))).subtracting(new) where gone != onShow {
            for key in kept.keys where key.to == gone { kept[key] = nil }
        }
        saved = new
        write()
    }
    /// It may not be known any more where they are: nothing stays of what was asked for from there. (From a stop on the way nobody has to know it.)
    func forget() {
        guard !isMadeUp else { return }
        round += 1
        kept = kept.filter { $0.key.from != nil }
        write()
    }
    private func write() {
        let all = kept.filter { $0.key.from == nil && saved?.contains($0.key.to) == true && $0.value.at != nil }
        own.set(
            all.isEmpty ? nil : try? JSONEncoder().encode(all.map { Kept(place: $0.key.to, ways: $0.value) }),
            forKey: Self.key
        )
        changed()
    }

    #if DEBUG
        func make(_ all: [WatchPlace.Key: KeptWays]) {
            (kept, isMadeUp) = (all, true)
        }
    #endif
}
