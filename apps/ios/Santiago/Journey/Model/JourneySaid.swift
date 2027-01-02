import Foundation

// What the engine says of a journey by the times known last (apps/web/src/said.ts, docs/journeys.md "The engine says it"): what is cancelled, left out,
// tight or missed, and when to leave. Nobody else in the app works that out. Nothing is said of a journey put together here until the engine has been asked.

nonisolated extension Kante_V1_JourneySaid {
    /// A change of it, or the way to the first ride, takes too long.
    var isMissed: Bool { first.level == .missed || changes.contains { $0.level == .missed } }
}

nonisolated extension Journey {
    /// What is said of the change to its ride `n` from the one before.
    func saidChange(to n: Int) -> Kante_V1_SaidChange? {
        let rides = rides
        guard n > 0, rides.indices.contains(n), rides[n - 1].said != nil, rides[n].said != nil,
              api.said.changes.indices.contains(n - 1) else { return nil }
        let change = api.said.changes[n - 1]
        return change.level == .unspecified ? nil : change
    }
    /// The first departure's delay when the engine flags it for the list.
    var saidLate: Int {
        rides.first?.said == nil ? 0 : Int(api.said.lateMin)
    }

    /// A change of it cannot be made.
    var missedConnection: Bool { api.said.isMissed }
    /// Every ride of it runs and stops where it is to, and every change can be made, as the engine says.
    var canBeMade: Bool { !missedConnection && !rides.contains { $0.trouble() != nil } }
}
