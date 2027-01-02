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
    /// Prior live times are shown while the upstream feed has paused.
    var isPaused = false

    /// A departure stays this long after it has left: for who is running, and no longer.
    static let graceS = Double(StartupPolicy.boardGraceS)
    /// It is asked for this often, and in Low Power Mode.
    static let everyS = DepartureBoard.refresh().everyMs / 1000
    static let savingS = NowRetry("nearby").view(0, saving: true)?.interval ?? everyS

    enum Shown {
        case loading, unavailable, none
        /// `asOf`: when the board was read, where it is not a fresh one: with its age, and without the live dot.
        case departures([BoardDeparture], asOf: Date?)
    }

    private struct Status: Decodable {
        enum Kind: String, Decodable { case loading, unavailable, none, departures }
        let old: Bool, kind: Kind
    }

    private static func status(_ board: NearbyBoard?, failed: Bool, every: Double, now: Date, count: Int) -> Status {
        struct Query: Encodable { let age: Double?, every: Double, kept: Bool, failed: Bool, count: Int }
        let query = Query(age: board.map { now.timeIntervalSince($0.at) }, every: every,
                          kept: board?.isKept == true, failed: failed, count: count)
        return Rules.ask(.board, ["nearby": query]) ?? Status(old: true, kind: .unavailable)
    }

    func isOld(_ now: Date, every: Double) -> Bool {
        Self.status(self, failed: false, every: every, now: now, count: departures.count).old
    }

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
        let next = board?.next(now) ?? []
        let status = Self.status(board, failed: failed, every: every, now: now, count: next.count)
        switch status.kind {
        case .departures: return .departures(next, asOf: status.old ? board?.at : nil)
        case .none: return .none
        case .loading: return .loading
        case .unavailable: return .unavailable
        }
    }
}
