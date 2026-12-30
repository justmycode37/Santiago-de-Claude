import Foundation

/// How far the phone's clock is off, as the app found out from the engine (`AppClock`), for the widgets, which ask no clock themselves.
/// It holds only as long as nobody has set the phone's clock and it was not started again: both show in when the phone, by its own clock,
/// was started. Then its clock is believed again until the app has looked.
nonisolated struct PhoneClock: Codable, Equatable, Sendable {
    /// What to add to the phone's clock (s).
    private var ahead: Double
    /// When the phone was started, by its clock.
    private var started: Double
    /// The two clocks of a phone part by less than this in days.
    private static let driftS = 10.0

    /// - Parameters:
    ///   - wall: the phone's clock (Unix seconds)
    ///   - steady: a clock that is never set and goes on while the phone sleeps, from its start on
    init(error: Double, wall: Double = Self.wall, steady: Double = Self.steady) {
        (ahead, started) = (
            error,
            wall - steady
        )
    }

    func error(wall: Double = Self.wall,
               steady: Double = Self.steady) -> Double
    {
        abs(wall - steady - started) < Self.driftS ? ahead : 0
    }

    static var wall: Double { Date().timeIntervalSince1970 }
    static var steady: Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 }
}

nonisolated extension OutsideStore {
    private static let clockKey = "outside.clock.v1"
    private var clock: PhoneClock? {
        !isOpen ? nil : defaults.data(forKey: Self.clockKey).flatMap { try? JSONDecoder().decode(
            PhoneClock.self,
            from: $0
        ) }
    }

    /// What to add to the phone's clock to have the engine's (s); 0 where it is right, or not known.
    var clockError: Double { clock?.error() ?? 0 }
    /// The app has found out how far the phone's clock is off. Whether it is news.
    @discardableResult
    func tell(clockError e: Double) -> Bool {
        guard isOpen, abs(clockError - e) > 1 else { return false }
        if e != 0,
           let data = try? JSONEncoder().encode(PhoneClock(error: e)) { defaults.set(data, forKey: Self.clockKey) }
        else { defaults.removeObject(forKey: Self.clockKey) }
        return true
    }
}

nonisolated extension KeptBoard {
    /// One picture of the widget: iOS shows it from `at` on, by the phone's clock; what stands in it is of `now`, the timetable's time.
    struct Picture: Equatable, Sendable { var at: Date; var now: Date }

    /// The pictures made ahead with their board, and when to ask again, by the phone's clock that is `error` seconds behind. Only when a
    /// picture comes is given in the phone's time: the times printed in it stay the timetable's.
    func pictures(phone: Date, error: Double) -> (board: KeptBoard, pictures: [Picture], ask: Date, limit: Int) {
        let now = phone.addingTimeInterval(error), ahead = ahead(from: now)
        return (
            ahead.board,
            ahead.dates.map { Picture(at: $0.addingTimeInterval(-error), now: $0) },
            ahead.next.addingTimeInterval(-error), ahead.limit
        )
    }

    /// Where a picture made ahead says something else before the next one comes: its minutes in place of a time and in one digit, and how old it is.
    /// - Parameters:
    ///   - dates: the timetable's time of each picture
    ///   - oldS: from this age on it is said
    ///   - minutesS: from so long before on the minutes are said, not the time
    func turns(between dates: [Date], oldS: Double, minutesS: Double) -> [Date] {
        var out = at.map { [$0.addingTimeInterval(oldS)] } ?? []
        for d in dates {
            if let next = upcoming(d)
                .first(where: { !$0.cancelled })
            {
                out += [1 - minutesS, -599].map { next.date.addingTimeInterval($0) }.filter { $0 > d }
            }
        }
        guard let first = dates.first, let last = dates.last else { return [] }
        return Set(out).subtracting(dates).filter { $0 > first && $0 < last }.sorted()
    }
}
