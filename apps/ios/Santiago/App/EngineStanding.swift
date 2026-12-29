import Observation

/// Whether the engine in the app can answer, for the screens (`EngineInFront` keeps it so).
@Observable
final class EngineStanding {
    private(set) var stand: EngineStand
    /// How often it has opened since the start: what had to do without it asks again then.
    private(set) var opened = 0
    /// How often somebody wanted it to try again.
    private(set) var asksAgain = 0
    /// Why it cannot leave stairs out yet, though it is open; nil: nothing is missing.
    private(set) var ways: EngineStand?
    /// How often a trip that failed for want of these ways is worth planning again: they have come, or are wanted now.
    private(set) var plansAgain = 0
    /// Counts both: what had no answer may have one now.
    var news: Int { opened + plansAgain }
    @ObservationIgnored private let local: LocalEngine?

    init(_ local: LocalEngine?) {
        self.local = local
        stand = local?.stand ?? .unfit
    }

    func `is`(_ new: EngineStand) {
        guard new != stand else { return }
        stand = new
        if new == .ready { opened += 1 }
    }

    /// What there is to say now of a trip that failed for `why`; nil: it is worth another try.
    func now(_ why: EngineStand) -> EngineStand? {
        guard stand == .ready else { return stand }
        return [.waysComing, .waysHeldBack, .waysFailed].contains(why) ? ways : nil
    }

    func waysAre(_ new: EngineStand?) {
        guard new != ways else { return }
        ways = new
        if new == nil { plansAgain += 1 }
    }

    /// The button under why it is not there.
    func act(on what: EngineStand? = nil) {
        switch what ?? stand {
        case .waysHeldBack, .waysFailed:
            Task {
                await local?.loadWays()
                plansAgain += 1
            }
        case .heldBack: Task { await local?.load() }
        case .offline: Task { await local?.again(atOnce: true) }
        default: asksAgain += 1
        }
    }
}
