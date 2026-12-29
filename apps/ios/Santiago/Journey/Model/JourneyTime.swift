import Foundation
import Synchronization

// Times and days are Swiss (apps/web/src/swiss-time.ts), whatever zone the phone is set to.

nonisolated extension SwissTime {
    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        c.locale = Locale(identifier: "en_GB")
        return c
    }

    /// "Mon 23 Nov", in the language of the app.
    static func day(_ d: Date) -> String {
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

    private static let dateFormatter = Mutex<DateFormatter>(posix("yyyy-MM-dd"))

    /// "2026-11-23": the Swiss date of a moment.
    static func date(_ d: Date) -> String {
        dateFormatter.withLock { $0.string(from: d) }
    }

    /// "Today", "Tomorrow", "Yesterday" or "Mon 23 Nov" ("Fri 1 Jan 2027" in another year): the Swiss day of `date`, seen at `now`.
    /// `inSentence`: "today", as within a sentence.
    static func dayLabel(_ date: Date, now: Date = AppClock.now, inSentence: Bool = false) -> String {
        let cal = calendar
        if cal
            .isDate(date, inSameDayAs: now)
        {
            return inSentence ? String(localized: "today") : String(localized: "Today")
        }
        if let tomorrow = cal.date(byAdding: .day, value: 1, to: now),
           cal
               .isDate(date, inSameDayAs: tomorrow)
        {
            return inSentence ? String(localized: "tomorrow") : String(localized: "Tomorrow")
        }
        if let yesterday = cal.date(byAdding: .day, value: -1, to: now),
           cal
               .isDate(date, inSameDayAs: yesterday)
        {
            return inSentence ? String(localized: "yesterday") : String(localized: "Yesterday")
        }
        let day = self.day(date), year = cal.component(.year, from: date)
        return year == cal.component(.year, from: now) ? day : "\(day) \(year)"
    }

    /// The moment of a Swiss wall time ("2026-10-25", "02:45"); nil for a time that is none. In the hour the clocks
    /// show twice it is the first one, unless `hint` is a moment that reads the same (the second).
    static func moment(date: String, time: String, hint: Date? = nil) -> Date? {
        if let hint, self.date(hint) == date, clock(hint.timeIntervalSince1970 < 0 ? 0 : hint.kanteSeconds) == time {
            return Date(timeIntervalSince1970: (hint.timeIntervalSince1970 / 60).rounded(.down) * 60)
        }
        guard let d = date.wholeMatch(of: #/(\d{4})-(\d{2})-(\d{2})/#),
              let t = time.wholeMatch(of: #/(\d{1,2}):(\d{2})/#),
              let y = Int(d.1), let mo = Int(d.2), let da = Int(d.3), let h = Int(t.1), let mi = Int(t.2), h < 24,
              mi < 60 else { return nil }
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

    // Lengths of time, in the language of the app (not the phone's): these three write them everywhere. The app's own four languages have
    // their words in the catalog ("Std."), the others the short ones the system knows ("23 د"): a unit alone is too little to translate.

    /// "23 min".
    static func minutes(_ m: Int) -> String {
        AppText.language.isOwn ? String(localized: "\(m) min") : unit(
            m * 60,
            .minutes
        )
    }

    /// "+3 min", "−1 min": how late or early something is, to be shown. Every delay with its unit is written here.
    static func delay(_ m: Int, isRightToLeft: Bool = AppText.language.isRightToLeft) -> String {
        SignedNumber.text(m, amount: minutes(abs(m)), isRightToLeft: isRightToLeft)
    }

    /// "+3", or "+3′": the same where there is little room.
    static func shortDelay(_ m: Int, mark: String = "",
                           isRightToLeft: Bool = AppText.language.isRightToLeft) -> String
    {
        SignedNumber.text(m, amount: "\(abs(m))\(mark)", isRightToLeft: isRightToLeft)
    }

    /// "< 1 min", "23 min", "1 h 05 min", "2 h": never "0 min" for a time that is not zero.
    static func shortDuration(_ s: Int) -> String {
        if s > 0 && s < 60 { return AppText.language.isOwn ? String(localized: "< 1 min") : "< \(minutes(1))" }
        let m = max(0, Int((Double(s) / 60).rounded()))
        if m < 60 { return minutes(m) }
        let h = m / 60, r = m % 60
        guard AppText.language.isOwn else { return unit(h * 3600, .hours) + (r > 0 ? " " + unit(
            r * 60,
            .minutes,
            digits: 2
        ) : "") }
        return r > 0 ? String(localized: "\(h) h \(String(format: "%02d", r)) min") : String(localized: "\(h) h")
    }

    /// The length beside its two times: the difference of the minutes they show, so that it adds up ("04:35 – 06:06" is 1 h 31 min, whatever the seconds).
    static func shortDuration(from start: Double, to end: Double) -> String {
        let m = shownMinutes(from: start, to: end)
        return shortDuration(m > 0 ? m * 60 : min(59, max(0, Int((end - start).rounded(.up)))))
    }
    /// (a clock leaves its seconds out)
    static func shownMinutes(from start: Double, to end: Double) -> Int {
        max(
            0,
            Int((end / 60).rounded(.down)) - Int((start / 60).rounded(.down))
        )
    }

    /// Where seconds decide: "45 s", "1 min 15 s", then whole minutes rounded down.
    static func exactDuration(_ seconds: Int) -> String {
        let s = max(0, seconds)
        func rest(_ n: Int) -> String {
            AppText.language.isOwn ? String(localized: "\(n) s") : unit(n, .seconds)
        }
        if s < 60 { return rest(s) }
        if s < 90 { return minutes(1) + (s > 60 ? " " + rest(s - 60) : "") }
        return shortDuration(s / 60 * 60)
    }

    private static func unit(_ seconds: Int, _ unit: Duration.UnitsFormatStyle.Unit, digits: Int = 1) -> String {
        Duration.seconds(seconds).formatted(.units(
            allowed: [unit],
            width: .abbreviated,
            zeroValueUnits: .show(length: digits),
            valueLength: digits
        ).locale(AppText.locale))
    }

    /// "14:05" for an optional Unix time, "--:--" without one.
    static func clock(optional seconds: UInt32?) -> String {
        seconds.map { clock($0) } ?? "--:--"
    }
}

/// When the trip should be: leave at, or arrive by, a moment; no moment = now.
nonisolated struct JourneyTimeQuery: Codable, Equatable, Sendable {
    var arriveBy = false
    var date: Date?
    var windowS: UInt32?

    var start: Date? { date?.addingTimeInterval(arriveBy ? -Double(windowS ?? 0) : 0) }

    var isNow: Bool { date == nil }

    /// A time picked in the sheet: to the minute (the picker keeps the seconds of the moment it opened).
    static func picked(arriveBy: Bool, _ date: Date) -> JourneyTimeQuery {
        JourneyTimeQuery(
            arriveBy: arriveBy,
            date: Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 60).rounded(.down) * 60)
        )
    }
    /// "Leave now", "Leave 14:30", "Arrive by 09:00 Tomorrow".
    var title: String {
        guard let date else { return String(localized: "Leave now") }
        if let windowS, let start {
            let end = start.addingTimeInterval(Double(windowS))
            let day = SwissTime.calendar.isDate(start, inSameDayAs: AppClock.now) ? "" : " " + SwissTime.dayLabel(start)
            let next = SwissTime.calendar.isDate(start, inSameDayAs: end) ? "" : " +1"
            let times = SwissTime.clock(start.kanteSeconds) + "–" + SwissTime.clock(end.kanteSeconds) + next + day
            return (arriveBy ? String(localized: "Arrive") : String(localized: "Leave")) + " " + times
        }
        let clock = SwissTime.clock(date.kanteSeconds), day = SwissTime.dayLabel(date, inSentence: true),
            when = day == SwissTime.dayLabel(
                AppClock.now,
                inSentence: true
            ) ? clock : "\(clock) \(day)"
        return arriveBy ? String(localized: "Arrive by \(when)") : String(localized: "Leave \(when)")
    }
}

nonisolated extension JourneyTimeQuery {
    /// The days the timetable has, whole; nil while the engine has not said.
    static func covered(validFrom: String, validTo: String) -> ClosedRange<Date>? {
        guard let a = SwissTime.moment(date: validFrom, time: "00:00"), let b = SwissTime.moment(
            date: validTo,
            time: "23:59"
        ), a < b else { return nil }
        return a ... b
    }

    /// The time the sheet opens with: the one asked for, else what the journey on show says for this way of asking, else now.
    static func proposal(arriveBy: Bool, asked: JourneyTimeQuery, start: Double?, end: Double?, now: Date) -> Date {
        if let date = asked.date, asked.arriveBy == arriveBy { return date }
        return (arriveBy ? end : start).map { Date(timeIntervalSince1970: $0) } ?? asked.date ?? now
    }
}
