import Foundation
import Synchronization

// Times and days are Swiss (src/swiss-time.ts), whatever zone the phone is set to.

nonisolated extension SwissTime {
    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        c.locale = Locale(identifier: "en_GB")
        return c
    }

    /// "Mon 23 Nov", in the language of the app.
    private static func day(_ d: Date) -> String {
        let locale = AppText.locale
        return dayFormatters.withLock { all in
            if let f = all[locale.identifier] { return f.string(from: d) }
            let f = DateFormatter()
            f.timeZone = zone
            if locale.language.languageCode == .english {
                f.locale = Locale(identifier: "en_GB")
                f.dateFormat = "EEE d MMM"
            } else {
                f.locale = locale
                f.setLocalizedDateFormatFromTemplate("EEEdMMM")
            }
            all[locale.identifier] = f
            return f.string(from: d)
        }
    }
    private static let dayFormatters = Mutex<[String: DateFormatter]>([:])

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.timeZone = zone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// "2026-11-23": the Swiss date of a moment.
    static func date(_ d: Date) -> String {
        if !PerfFlags.useOld, let local = localSeconds(utc: Int64(floor(d.timeIntervalSince1970))) {
            let (y, mo, da) = civilFromDays(Int(local / 86_400))
            return String(decoding: [
                UInt8(48 + (y / 1000) % 10), UInt8(48 + (y / 100) % 10), UInt8(48 + (y / 10) % 10), UInt8(48 + y % 10),
                45, UInt8(48 + mo / 10), UInt8(48 + mo % 10),
                45, UInt8(48 + da / 10), UInt8(48 + da % 10),
            ], as: UTF8.self)
        }
        return dateFormatter.string(from: d)
    }

    /// "Today", "Tomorrow", "Yesterday" or "Mon 23 Nov" ("Fri 1 Jan 2027" in another year): the Swiss day of `date`, seen at `now`.
    /// `inSentence`: "today", as within a sentence.
    static func dayLabel(_ date: Date, now: Date = AppClock.now, inSentence: Bool = false) -> String {
        if !PerfFlags.useOld,
           let localDate = localSeconds(utc: Int64(floor(date.timeIntervalSince1970))),
           let localNow = localSeconds(utc: Int64(floor(now.timeIntervalSince1970))) {
            let dayDate = Int(localDate / 86_400), dayNow = Int(localNow / 86_400)
            let diff = dayDate - dayNow
            if diff == 0 { return inSentence ? String(localized: "today") : String(localized: "Today") }
            if diff == 1 { return inSentence ? String(localized: "tomorrow") : String(localized: "Tomorrow") }
            if diff == -1 { return inSentence ? String(localized: "yesterday") : String(localized: "Yesterday") }
            let day = self.day(date), year = civilFromDays(dayDate).year, nowYear = civilFromDays(dayNow).year
            return year == nowYear ? day : "\(day) \(year)"
        }
        let cal = calendar
        if cal.isDate(date, inSameDayAs: now) { return inSentence ? String(localized: "today") : String(localized: "Today") }
        if let tomorrow = cal.date(byAdding: .day, value: 1, to: now), cal.isDate(date, inSameDayAs: tomorrow) { return inSentence ? String(localized: "tomorrow") : String(localized: "Tomorrow") }
        if let yesterday = cal.date(byAdding: .day, value: -1, to: now), cal.isDate(date, inSameDayAs: yesterday) { return inSentence ? String(localized: "yesterday") : String(localized: "Yesterday") }
        let day = self.day(date), year = cal.component(.year, from: date)
        return year == cal.component(.year, from: now) ? day : "\(day) \(year)"
    }

    /// The moment of a Swiss wall time ("2026-10-25", "02:45"); nil for a time that is none. In the hour the clocks
    /// show twice it is the first one, unless `hint` is a moment that reads the same (the second).
    static func moment(date: String, time: String, hint: Date? = nil) -> Date? {
        if let hint, self.date(hint) == date, clock(hint.timeIntervalSince1970 < 0 ? 0 : hint.kanteSeconds) == time {
            return Date(timeIntervalSince1970: (hint.timeIntervalSince1970 / 60).rounded(.down) * 60)
        }
        guard let d = date.wholeMatch(of: #/(\d{4})-(\d{2})-(\d{2})/#), let t = time.wholeMatch(of: #/(\d{1,2}):(\d{2})/#),
              let y = Int(d.1), let mo = Int(d.2), let da = Int(d.3), let h = Int(t.1), let mi = Int(t.2), h < 24, mi < 60 else { return nil }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        guard let wall = utc.date(from: DateComponents(year: y, month: mo, day: da, hour: h, minute: mi)),
              utc.component(.month, from: wall) == mo, utc.component(.day, from: wall) == da else { return nil }
        for offset in [2.0, 1.0] {
            let at = wall.addingTimeInterval(-offset * 3600)
            if Double(zone.secondsFromGMT(for: at)) == offset * 3600 { return at }
        }
        return wall.addingTimeInterval(-3600)
    }

    /// "< 1 min", "23 min", "1 h 05 min", "2 h": never "0 min" for a time that is not zero.
    static func shortDuration(_ s: Int) -> String {
        if s > 0 && s < 60 { return "< 1 min" }
        let m = max(0, Int((Double(s) / 60).rounded()))
        if m < 60 { return "\(m) min" }
        let h = m / 60, r = m % 60
        return r > 0 ? "\(h) h \(r < 10 ? "0" : "")\(r) min" : "\(h) h"
    }

    /// Where seconds decide: "45 s", "1 min 15 s", then whole minutes rounded down.
    static func exactDuration(_ seconds: Int) -> String {
        let s = max(0, seconds)
        if s < 60 { return "\(s) s" }
        if s < 90 { return ["\(s / 60) min", s > 60 ? "\(s % 60) s" : nil].compactMap { $0 }.joined(separator: " ") }
        return shortDuration(s / 60 * 60)
    }

    /// "14:05" for an optional Unix time, "--:--" without one.
    static func clock(optional seconds: UInt32?) -> String { seconds.map { clock($0) } ?? "--:--" }
}

/// When the trip should be: leave at, or arrive by, a moment; no moment = now.
nonisolated struct JourneyTimeQuery: Equatable, Sendable {
    var arriveBy = false
    var date: Date?

    var isNow: Bool { date == nil }

    /// A time picked in the sheet: to the minute (the picker keeps the seconds of the moment it opened).
    static func picked(arriveBy: Bool, _ date: Date) -> JourneyTimeQuery {
        JourneyTimeQuery(arriveBy: arriveBy, date: Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 60).rounded(.down) * 60))
    }
    /// "Leave now", "Leave 14:30", "Arrive by 09:00 Tomorrow".
    var title: String {
        guard let date else { return String(localized: "Leave now") }
        let clock = SwissTime.clock(date.kanteSeconds), day = SwissTime.dayLabel(date, inSentence: true), when = day == SwissTime.dayLabel(AppClock.now, inSentence: true) ? clock : "\(clock) \(day)"
        return arriveBy ? String(localized: "Arrive by \(when)") : String(localized: "Leave \(when)")
    }
}

nonisolated extension JourneyTimeQuery {
    /// The days the timetable has, whole; nil while the engine has not said.
    static func covered(validFrom: String, validTo: String) -> ClosedRange<Date>? {
        guard let a = SwissTime.moment(date: validFrom, time: "00:00"), let b = SwissTime.moment(date: validTo, time: "23:59"), a < b else { return nil }
        return a...b
    }

    /// The time the sheet opens with: the one asked for, else what the journey on show says for this way of asking, else now.
    static func proposal(arriveBy: Bool, asked: JourneyTimeQuery, start: Double?, end: Double?, now: Date) -> Date {
        if let date = asked.date, asked.arriveBy == arriveBy { return date }
        return (arriveBy ? end : start).map { Date(timeIntervalSince1970: $0) } ?? asked.date ?? now
    }
}
