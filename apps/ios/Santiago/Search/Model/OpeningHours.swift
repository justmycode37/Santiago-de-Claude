import Foundation

/// Local calendar conversion and display models for the shared Rust hours reader.
nonisolated enum OpeningHours {
    /// Open or closed now, and the line the card and the list show ('Open · Closes 22:00', 'Closed · Opens Mon 08:00').
    /// `open` is nil when that cannot be said ('Public holiday · hours may differ').
    struct State: Equatable, Sendable, Decodable {
        var open: Bool?
        var text: String
    }

    /// A calendar day and the time on it, as read on the wall in Switzerland. Weekday 0 is Monday.
    struct WallClock: Equatable, Sendable, Encodable {
        var year: Int
        var month: Int // 1 … 12
        var day: Int
        var hour: Int
        var minute: Int

        init(year: Int, month: Int, day: Int, hour: Int = 0, minute: Int = 0) {
            self.year = year; self.month = month; self.day = day; self.hour = hour; self.minute = minute
        }

        /// The Swiss wall clock at `date`.
        init(_ date: Date) {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = SwissTime.zone
            let c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            self.init(
                year: c.year ?? 1970,
                month: c.month ?? 1,
                day: c.day ?? 1,
                hour: c.hour ?? 0,
                minute: c.minute ?? 0
            )
        }

        /// Days since 1970-01-01 (proleptic Gregorian).
        var dayNumber: Int { OpeningHours.daysFromCivil(year, month, day) }
        /// 0 = Monday … 6 = Sunday.
        var weekday: Int { ((dayNumber + 3) % 7 + 7) % 7 } // 1970-01-01 was a Thursday (3)
        var minutes: Int { hour * 60 + minute }

        func adding(days n: Int) -> WallClock {
            let (y, m, d) = OpeningHours.civilFromDays(dayNumber + n)
            return WallClock(year: y, month: m, day: d, hour: hour, minute: minute)
        }
    }

    // MARK: Calendar maths

    static func daysFromCivil(_ y0: Int, _ m: Int, _ d: Int) -> Int {
        let y = m <= 2 ? y0 - 1 : y0
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }

    static func civilFromDays(_ z0: Int) -> (Int, Int, Int) {
        let z = z0 + 719468
        let era = (z >= 0 ? z : z - 146096) / 146097
        let doe = z - era * 146097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        return (m <= 2 ? y + 1 : y, m, d)
    }

    enum Holiday: String, Sendable, Decodable { case none = "", some, all }

    private struct Query: Encodable { var value: String, now: WallClock }
    private struct Today: Encodable { var lines: [String], now: WallClock }

    static func openState(_ value: String?, now: WallClock = WallClock(AppClock.now)) -> State? {
        guard let value, !value.isEmpty else { return nil }
        return Rules.ask(.hours, ["state": Query(value: value, now: now)])
    }

    static func weekLines(_ value: String?) -> [String] {
        guard let value, !value.isEmpty else { return [] }
        return Rules.ask(.hours, ["lines": value]) ?? []
    }

    static func todayLine(_ lines: [String], now: WallClock = WallClock(AppClock.now)) -> Int {
        Rules.ask(.hours, ["today": Today(lines: lines, now: now)]) ?? -1
    }

    static func publicHoliday(_ now: WallClock) -> Holiday {
        Rules.ask(.hours, ["holiday": now]) ?? .none
    }
}
