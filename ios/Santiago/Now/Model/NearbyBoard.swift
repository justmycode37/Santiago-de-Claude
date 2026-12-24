import Foundation

/// The board of a stop near you as it was read, and what of it the page shows at a moment.
nonisolated struct NearbyBoard: Sendable {
    var departures: [BoardDeparture]
    /// When it was read.
    var at: Date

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

    /// Whole minutes until something leaves, rounded down: nobody is told a minute they do not have. Counted to the minute it is in, so that
    /// every countdown steps as the clock does (`MinuteTicks`). nil an hour or more before, when the time of day says more.
    static func minutes(_ leave: Double, now: Double) -> Int? {
        let s = (leave / 60).rounded(.down) * 60 - now
        return s >= 3600 ? nil : max(0, Int((s / 60).rounded(.down)))
    }

    func isOld(_ now: Date, every: Double) -> Bool { abs(now.timeIntervalSince(at)) > every + Self.lateS } // (the clock can be set back)

    /// When something that is shown of it at `now` goes. (What moves up then goes with the minute, or with the next answer.)
    func goes(after now: Date) -> [Date] { next(now).map { $0.date.addingTimeInterval(Self.graceS) } }
    private func next(_ now: Date) -> [BoardDeparture] { DepartureBoard.services(departures, now: now.addingTimeInterval(-Self.graceS)) }

    /// Whether as much is shown of it at `now` as of another, whenever they were read.
    func looksLike(_ b: NearbyBoard, now: Date) -> Bool {
        next(now).elementsEqual(b.next(now)) { $0.id == $1.id && $0.api == $1.api && $0.platform == $1.platform && $0.plannedPlatform == $1.plannedPlatform }
    }

    /// - Parameters:
    ///   - failed: the last try to read it had no answer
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
