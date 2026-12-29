import Foundation
import Observation

/// The saved journeys that were opened from a complication: their rides are asked for while they are on show, one after the other as the complications ask for them
/// (`OutsideTrip`), and kept where those have theirs.
@Observable final class HeardStore {
    private(set) var heard: [String: OutsideHeard] = [:]
    /// Those whose last failure was the network's.
    private var offline: Set<String> = []
    @ObservationIgnored private let asks = OneAtATime<String>()
    private let store: OutsideStore
    @ObservationIgnored var send: (URLRequest) async throws -> (Data, URLResponse) = WatchAsks.send
    init(store: OutsideStore) {
        self.store = store
    }
    /// Made up for a picture: nothing is asked for.
    @ObservationIgnored var isMadeUp = false

    /// The timetable's time.
    private var time: Double { Date.now.timeIntervalSince1970 + store.clockError }

    /// A journey with what is known of it by now.
    func latest(_ j: OutsideJourney) -> OutsideJourney {
        j.with(heard[j.id])
    }
    /// How old that is, where it matters: long before nothing is known but the timetable's times. That there is no answer is always said.
    /// - Parameter failed: what is said where nothing was ever heard of it (`WatchWords.failed`)
    func age(_ j: OutsideJourney, _ w: OutsideWords, failed: String, now: Double) -> String? {
        let h = heard[j.id], isFailing = WatchAsks.isFailing(h?.fails ?? 0, tried: h?.tried, now: now)
        guard j.leave - now < 3600 || isFailing else { return nil }
        return WatchAsks.age(
            j.asOf,
            isFailing: isFailing,
            isOffline: offline.contains(j.id),
            failed: failed,
            w,
            now: now
        )
    }

    /// It leaves soon, and the engine has an answer but nothing live of any of its rides.
    func isPlan(_ j: OutsideJourney, now: Double) -> Bool {
        guard let h = heard[j.id], h.tried > 0, h.fails == 0 else { return false }
        return j.asOf == nil && j.leave - now < 3600 && j.rides.contains { $0.ask != nil }
    }

    /// What a complication has heard meanwhile.
    func look(_ id: String) {
        guard var h = store.heard[id], h.tried > heard[id]?.tried ?? 0 else { return }
        // (what it had no answer for this page has not asked for yet)
        if h.fails > 0 { (h.fails, h.tried) = (0, 0) }
        heard[id] = h
    }

    /// Asks for one as often as it needs, until the task ends: the page has gone, or nobody looks at it.
    func keep(_ j: OutsideJourney, engine: String) async {
        guard !isMadeUp else { return }
        look(j.id)
        await asks
            .keep(j.id) { WatchAsks.next(latest(j), heard[j.id], now: time) - time } ask: { await load(j, engine) }
    }

    private func load(_ j: OutsideJourney, _ engine: String) async {
        let sent = time, answer: Result<[OutsideJourney.Ride?], Error>
        do { answer = .success(try await OutsideTrip.load(j, engine: engine, send: send)) } catch {
            answer = .failure(error)
        }
        // (nobody waits for it any more)
        guard !Task.isCancelled else { return }
        var h = heard[j.id] ?? OutsideHeard(tried: sent)
        h.tried = time
        switch answer {
        case .success(let rides):
            // (what the complication remembers of a ride that does not run stays with it: `WatchFaceTrips`)
            h.lost = store.heard[j.id]?.lost ?? h.lost
            let was = j.lost(before: h, now: sent), known = latest(j)
            // (as the complication takes it, `OutsideTrip.ask`)
            if let all = known.filled(rides) {
                let isWhole = known.isWhole(rides, now: sent)
                (h.rides, h.at, h.isPart, h.since) = (all, sent, isWhole ? nil : true, isWhole ? nil : known.asOf)
            }
            h.fails = 0
            h.lost = WatchTripRules.lost(j.with(h), was: was, at: sent).flatMap { j.rides[$0].ask }
            store.keep(h, of: j.id)
        case .failure(let e):
            h.fails += 1
            if WatchAsks.isOffline(e) { offline.insert(j.id) } else { offline.remove(j.id) }
        }
        heard[j.id] = h
    }
}
