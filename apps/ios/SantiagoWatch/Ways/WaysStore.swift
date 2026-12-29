import Foundation
import Observation

/// The ways to the places on show: one answer for each, whichever page asks. A page keeps them while it is on show (`keep`) and nobody else asks.
@Observable final class WaysStore {
    /// By where they go, so that a place that has moved has none.
    private(set) var kept: [WatchSpot: KeptWays] = [:]
    @ObservationIgnored private var asked: Set<WatchSpot> = []
    /// Made up for a picture: nothing is asked for.
    @ObservationIgnored var isMadeUp = false

    struct Ask {
        var from: WatchSpot
        var options: Data
        var engine: String
    }

    /// Asks for one place as often as it needs, until the task ends: the page has gone, or nobody looks at it.
    /// - Parameter ask: how to ask now; nil: it is not known from where
    func keep(_ place: WatchPlace, _ ask: () -> Ask?) async {
        while !Task.isCancelled, !isMadeUp {
            let now = Date.now.timeIntervalSince1970, how = ask(),
                due = (kept[place.spot] ?? KeptWays()).nextAsk(now, here: how?.from)
            if let how, due <= now { await self.ask(place, how) } else {
                // (looked at again every few seconds, for they may have walked on)
                try? await Task.sleep(for: .seconds(how == nil ? 1 : min(5, max(0.3, due - now))))
            }
        }
    }

    /// Once, now: a pull.
    func ask(_ place: WatchPlace, _ how: Ask) async {
        guard !isMadeUp, asked.insert(place.spot).inserted else { return }
        defer { asked.remove(place.spot) }
        let answer: Result<[OutsideJourney], Error>
        do {
            answer = .success(try await OutsidePlan.load(
                from: how.from, to: place.spot, name: place.title, options: how.options, engine: how.engine
            ))
        } catch { answer = .failure(error) }
        // (nobody waits for it any more)
        guard !Task.isCancelled else { return }
        kept[place.spot] = (kept[place.spot] ?? KeptWays())
            .after(answer, from: how.from, now: Date.now.timeIntervalSince1970)
    }

    #if DEBUG
        func make(_ all: [WatchSpot: KeptWays]) { (kept, isMadeUp) = (all, true) }
    #endif
}
