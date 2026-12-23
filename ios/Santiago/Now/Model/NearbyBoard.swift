import Foundation

/// The board of a stop near you as it was read, and what of it the page shows at a moment.
nonisolated struct NearbyBoard: Sendable {
    var departures: [BoardDeparture]
    /// When it was read.
    var at: Date

    /// A departure stays this long after it has left: for who is running, and no longer.
    static let graceS = 30.0
    /// Older than this it is no live board any more. (It is asked for every 30 seconds.)
    static let freshS = 60.0

    enum Shown {
        case loading, unavailable, none
        /// `asOf`: when the board was read, where it is not a fresh one: with its age, and without the live dot.
        case departures([BoardDeparture], asOf: Date?)
    }

    /// `failed`: the last try to read it had no answer.
    static func shown(_ board: NearbyBoard?, failed: Bool, now: Date) -> Shown {
        guard let board else { return failed ? .unavailable : .loading }
        let isOld = failed || abs(now.timeIntervalSince(board.at)) > freshS // (the clock can be set back)
        let next = DepartureBoard.services(board.departures, now: now.addingTimeInterval(-graceS))
        if !next.isEmpty { return .departures(next, asOf: isOld ? board.at : nil) }
        // (an old board that has run out says nothing about what leaves now)
        return !isOld ? .none : failed ? .unavailable : .loading
    }
}
