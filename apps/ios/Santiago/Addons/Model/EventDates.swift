import Foundation

/// Reading the dates the events carry (they are text: "23 Nov 2026 · 14 - 19 Uhr").
nonisolated enum EventDates {
    static let zone = TimeZone(identifier: "Europe/Zurich")!
    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        c.locale = Locale(identifier: "en_US_POSIX")
        return c
    }()

    static func iso(_ s: String) -> Date? {
        (try? Date(s, strategy: .iso8601)) ?? (try? Date(
            s,
            strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        ))
    }

    // MARK: Events with a date and a time

    /// The parts of "23 Nov 2026 · 14:00–16:00": the day, when it starts, the rest ("–16:00").
    private static func timed(_ when: String) -> (day: DateComponents, hour: Int, minute: Int, rest: Substring)? {
        guard let m = when.prefixMatch(of: #/(\d{1,2}) ([A-Z][a-z]{2}) (\d{4}) · (\d{1,2}):(\d{2})/#),
              let month = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
                  .firstIndex(of: String(m.2)),
              let d = Int(m.1), let y = Int(m.3), let h = Int(m.4), let min = Int(m.5) else { return nil }
        return (DateComponents(year: y, month: month + 1, day: d), h, min, when[m.range.upperBound...])
    }

    /// A Swiss day and time as a moment; nil for one that is not in the calendar ("31 Feb").
    private static func moment(_ day: DateComponents, _ hour: Int, _ minute: Int) -> Date? {
        var c = day
        (c.hour, c.minute) = (hour, minute)
        guard hour < 24, minute < 60, let date = calendar.date(from: c),
              calendar.component(.day, from: date) == day.day else { return nil }
        return date
    }

    /// The Swiss moment an event starts, where its text says one.
    static func start(_ when: String) -> Date? {
        timed(when).flatMap { moment($0.day, $0.hour, $0.minute) }
    }

    /// The time it ends, where its text says one: after midnight that is the next day.
    static func finish(_ when: String) -> Date? {
        guard let t = timed(when), let start = moment(t.day, t.hour, t.minute),
              let m = t.rest.wholeMatch(of: #/\s*[–-]\s*(\d{1,2}):(\d{2})(?: Uhr)?/#),
              let h = Int(m.1), let min = Int(m.2), let end = moment(t.day, h, min) else { return nil }
        return end > start ? end : calendar.date(byAdding: .day, value: 1, to: end)
    }

    /// When an event of one date only is over: at its end, else as that day ends.
    static func over(_ when: String) -> Date? {
        guard let t = timed(when), let start = moment(t.day, t.hour, t.minute),
              t.rest.wholeMatch(of: #/(?:\s*[–-]\s*\d{1,2}:\d{2})?(?: Uhr)?/#) != nil else { return nil }
        return finish(when) ?? calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: start))
    }

    /// The text for the screen: a date with a time in the language's own way ("Mon, 23 Nov · 14:00–16:00"), else as written.
    /// The year only where the day could be meant of another one: when it is past, or most of a year away.
    static func text(_ when: String, locale: Locale, now: Date = AppClock.now) -> String {
        guard let start = start(when), over(when) != nil else { return short(when, now: now) }
        var day = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: zone).weekday(.abbreviated).day()
            .month(.abbreviated)
        let away = start.timeIntervalSince(now) / 86400
        if calendar.component(.year, from: start) != calendar.component(.year, from: now),
           !(0 ... 300).contains(away) { day = day.year() }
        let clock = Date.FormatStyle(locale: Locale(identifier: "de_CH"), calendar: calendar, timeZone: zone)
            .hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
        return "\(start.formatted(day)) · \(start.formatted(clock))" +
            (finish(when).map { "–\($0.formatted(clock))" } ?? "")
    }

    /// Month names and abbreviations in English, German, French and Italian (the events are written in all four).
    private static let months: [String: Int] = {
        let names: [[String]] = [
            ["january", "januar", "janvier", "gennaio", "jan", "janv", "gen"],
            ["february", "februar", "février", "fevrier", "febbraio", "feb", "févr", "fevr"],
            ["march", "märz", "maerz", "mars", "marzo", "mar", "mär"],
            ["april", "avril", "aprile", "apr", "avr"],
            ["may", "mai", "maggio", "mag"],
            ["june", "juni", "juin", "giugno", "jun", "giu"],
            ["july", "juli", "juillet", "luglio", "jul", "juil", "lug"],
            ["august", "août", "aout", "agosto", "aug", "ago"],
            ["september", "septembre", "settembre", "sep", "sept", "set"],
            ["october", "oktober", "octobre", "ottobre", "oct", "okt", "ott"],
            ["november", "novembre", "nov"],
            ["december", "dezember", "décembre", "decembre", "dicembre", "dec", "dez", "déc", "dic"],
        ]
        var m: [String: Int] = [:]
        for (i, words) in names.enumerated() { for w in words { m[w] = i + 1 } }
        return m
    }()

    private static func month(_ word: String) -> Int? {
        let w = word.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return months[w] ?? (w.hasPrefix("jui") ? nil : months[String(w.prefix(3))])
    }

    /// The days the text names: its first date and, after a dash, its last. Both nil for "Tuesdays, 09:30" (it recurs).
    static func span(_ when: String) -> (start: Date, end: Date)? {
        guard let re = try? NSRegularExpression(pattern: #"(\d{1,2})\.? (\p{L}{3,10}\.?) (\d{4})"#) else { return nil }
        let ns = when as NSString
        let found: [Date] = re.matches(in: when, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            guard let d = Int(ns.substring(with: m.range(at: 1))), let y = Int(ns.substring(with: m.range(at: 3))),
                  let mo = month(ns.substring(with: m.range(at: 2))) else { return nil }
            return calendar.date(from: DateComponents(year: y, month: mo, day: d))
        }
        guard let first = found.first else { return nil }
        return (first, found.count > 1 ? max(first, found[1]) : first)
    }

    /// Whether the event is on at some point of `[from, to)` (days at the Swiss clock). An event with no date of its own
    /// (a weekly course, "Tuesdays, 09:30") goes on, so it is on in every period until its `through`.
    static func isOn(_ event: CommunityEvent, from: Date, to: Date) -> Bool {
        guard let s = span(event.when) else {
            if let end = event.end { return end > from }
            return true
        }
        var last = s.end
        if let end = event.end, end > last { last = end }
        let endOfLast = calendar.date(byAdding: .day, value: 1, to: last) ?? last
        return s.start < to && endOfLast > from
    }

    static func short(_ when: String, now: Date = AppClock.now) -> String {
        let year = calendar.component(.year, from: now)
        let ns = when as NSString
        let whole = NSRange(location: 0, length: ns.length)
        guard let yearRe = try? NSRegularExpression(pattern: #"\b(?:19|20)\d\d\b"#),
              let dateRe = try? NSRegularExpression(pattern: #"(\d{1,2}\.? [^\s\d·–-]+) \d{4}\b"#) else { return when }
        let years = yearRe.matches(in: when, range: whole).compactMap { Int(ns.substring(with: $0.range)) }
        if years.contains(where: { $0 != year }) { return when }
        return dateRe.stringByReplacingMatches(in: when, range: whole, withTemplate: "$1")
    }
}
