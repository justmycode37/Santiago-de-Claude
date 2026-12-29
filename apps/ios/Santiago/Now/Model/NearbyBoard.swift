import Foundation

/// The board of a stop near you as it was read, and what of it the page shows at a moment.
nonisolated struct NearbyBoard: Sendable {
    var departures: [BoardDeparture]
    /// When it was read.
    var at: Date
    /// Restored from the last launch before a live refresh has answered: always shown with `asOf`, never as live.
    var isKept = false
    /// By the timetable alone: there was no live data.
    var isTimetable = false

    /// A departure stays this long after it has left: for who is running, and no longer.
    static let graceS = 30.0
    /// It is asked for this often, and in Low Power Mode.
    static let everyS = 30.0, savingS = 60.0
    /// So long over that it is no live board any more.
    static let lateS = 30.0

    enum Shown {
        case loading, unavailable, none
        /// `asOf`: when the board was read, where it is not a fresh one: with its age, and without the live dot.
        case departures([BoardDeparture], asOf: Date?)
    }

    func isOld(_ now: Date,
               every: Double) -> Bool
    {
        isKept || abs(now.timeIntervalSince(at)) > every + Self
            .lateS
    } // (the clock can be set back)

    /// When something that is shown of it at `now` goes. (What moves up then goes with the minute, or with the next answer.)
    func goes(after now: Date) -> [Date] {
        next(now).map { $0.date.addingTimeInterval(Self.graceS) }
    }
    private func next(_ now: Date) -> [BoardDeparture] {
        DepartureBoard.services(
            departures,
            now: now.addingTimeInterval(-Self.graceS)
        )
    }

    /// Whether as much is shown of it at `now` as of another, whenever they were read.
    func looksLike(_ b: NearbyBoard, now: Date) -> Bool {
        next(now)
            .elementsEqual(b.next(now)) {
                $0.id == $1.id && $0.api == $1.api && $0.platform == $1.platform && $0.plannedPlatform == $1
                    .plannedPlatform
            }
    }

    /// What stands at a stop whose board is `unavailable`.
    enum Gap: Equatable {
        /// It is on its way.
        case coming
        /// Nothing: the page says above what is missing for all of them, and asking again here is of no use.
        case saidAbove
        case noConnection, tryAgain
    }
    /// Only the engine on this device is asked for these boards: `stand` says whether it can answer.
    static func gap(_ stand: EngineStand, isOnline: Bool) -> Gap {
        if !isOnline { return .noConnection }
        if stand.isComing { return .coming }
        return stand == .ready || stand == .away ? .tryAgain : .saidAbove
    }

    /// - Parameters:
    ///   - failed: it is said that the last tries to read it had no answer (`NowRetry`)
    ///   - every: how often it is asked for, in seconds
    static func shown(_ board: NearbyBoard?, failed: Bool, every: Double = everyS, now: Date) -> Shown {
        guard let board else { return failed ? .unavailable : .loading }
        let isOld = failed || board.isOld(now, every: every)
        let next = board.next(now)
        if !next.isEmpty { return .departures(next, asOf: isOld ? board.at : nil) }
        // (an old board that has run out says nothing about what leaves now)
        return !isOld ? .none : failed ? .unavailable : .loading
    }
}
