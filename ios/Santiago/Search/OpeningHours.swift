import Foundation

/// OpenStreetMap's `opening_hours`, the common part of it: whether a place is open now, and until when. A port of
/// src/opening-hours.ts, which documents what is understood: '24/7', rules separated by ';' (a later rule replaces an
/// earlier one for the days it names) or by ',' before a day (it adds), days (Mo-Fr, Sa,Su, PH, none = every day) and
/// times (08:00-12:00,13:30-18:00, past midnight as 18:00-02:00) or 'off'/'closed'. Anything else (months, weeks,
/// sunrise, open ends …) gives nil and the card shows the hours as mapped without saying open or closed.
///
/// Public holidays are the cantons' own and a place does not say which canton it is in: the PH rule is used on the
/// four days that are holidays everywhere in Switzerland; on a day that is one in some cantons only, nothing is said
/// unless the place keeps that weekday's hours on holidays anyway.
nonisolated enum OpeningHours {
    /// Open or closed now, and the line the card and the list show ('Open · Closes 22:00', 'Closed · Opens Mon 08:00').
    struct State: Equatable, Sendable {
        var open: Bool
        var text: String
    }

    /// A calendar day and the time on it, as read on the wall in Switzerland. Weekday 0 is Monday.
    struct WallClock: Equatable, Sendable {
        var year: Int
        var month: Int   // 1 … 12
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
            self.init(year: c.year ?? 1970, month: c.month ?? 1, day: c.day ?? 1, hour: c.hour ?? 0, minute: c.minute ?? 0)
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

    /// Easter Sunday of a year as (month 0 = January, day), Gregorian.
    static func easter(_ y: Int) -> (month: Int, day: Int) {
        let a = y % 19, b = y / 100, c = y % 100
        let h = (19 * a + b - b / 4 - (b - (b + 8) / 25 + 1) / 3 + 15) % 30
        let l = (32 + 2 * (b % 4) + 2 * (c / 4) - h - (c % 4)) % 7
        let m = (a + 11 * h + 22 * l) / 451
        let n = h + l - 7 * m + 114
        return (n / 31 - 1, n % 31 + 1)
    }

    enum Holiday: Sendable { case none, some, all }

    private static let everywhere: Set<Int> = [101, 801, 1225]
    private static let somewhere: Set<Int> = [102, 106, 301, 319, 501, 623, 629, 815, 922, 925, 1101, 1208, 1226, 1231]
    /// Days from Easter Sunday: Good Friday, Easter Sunday and Monday, Whit Sunday and Monday, Corpus Christi.
    private static let byEaster = [-2, 0, 1, 49, 50, 60]

    /// Whether a day is a public holiday: `.all` in every canton, `.some` in at least one, `.none` in none.
    static func publicHoliday(_ w: WallClock) -> Holiday {
        let y = w.year, month = w.month - 1, day = w.day
        let key = (month + 1) * 100 + day
        if everywhere.contains(key) { return .all }
        let (em, ed) = easter(y)
        let fromEaster = daysFromCivil(y, month + 1, day) - daysFromCivil(y, em + 1, ed)
        if fromEaster == 39 { return .all } // Ascension
        if somewhere.contains(key) || byEaster.contains(fromEaster) { return .some }
        func jsDay(_ m: Int) -> Int { (WallClock(year: y, month: m + 1, day: 1).weekday + 1) % 7 } // 0 = Sunday
        func firstSunday(_ m: Int) -> Int { 1 + (7 - jsDay(m)) % 7 }
        func firstThursday(_ m: Int) -> Int { 1 + (11 - jsDay(m)) % 7 }
        // Näfelser Fahrt (Glarus): April's first Thursday, a week later when that is Maundy Thursday
        let fahrt = firstThursday(3)
        if month == 3 && day == (em == 3 && ed - 3 == fahrt ? fahrt + 7 : fahrt) { return .some }
        // Jeûne genevois: the Thursday after September's first Sunday; the federal fast: its third Sunday and the Monday after
        if month == 8 && [4, 14, 15].contains(day - firstSunday(8)) { return .some }
        return .none
    }

    // MARK: Parsing

    /// An open interval in minutes from its day's midnight (the end may pass 1440).
    struct Span: Equatable, Sendable { var a: Int; var b: Int }

    struct Hours {
        var week: [[Span]]
        var holiday: [Span]?
        var later: Set<Int>
    }

    private struct Unreadable: Error {}

    private static let dayPattern = "(?:Mo|Tu|We|Th|Fr|Sa|Su)"
    private static let dayList = try! NSRegularExpression(
        pattern: "^((?:\(dayPattern)(?:-\(dayPattern))?|PH)(?:,(?:\(dayPattern)(?:-\(dayPattern))?|PH))*)?\\s*(.*)$")
    private static let startsWithDay = try! NSRegularExpression(pattern: "^(?:\(dayPattern)|PH)\\b")
    private static let timeSpan = try! NSRegularExpression(pattern: "^(\\d{1,2}):(\\d{2})-(\\d{1,2}):(\\d{2})\\+?$")
    private static let offWord = try! NSRegularExpression(pattern: "^(off|closed)$", options: [.caseInsensitive])
    private static let hasDigitOrOff = try! NSRegularExpression(pattern: "\\d|off|closed", options: [.caseInsensitive])
    private static let dayNames = ["Mo", "Tu", "We", "Th", "Fr", "Sa", "Su"]
    static let weekdayNames = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
    private static let shortNames = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

    private static func groups(_ re: NSRegularExpression, _ s: String) -> [String?]? {
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            let r = m.range(at: i)
            return r.location == NSNotFound ? nil : ns.substring(with: r)
        }
    }

    private static func matches(_ re: NSRegularExpression, _ s: String) -> Bool { groups(re, s) != nil }

    private static func parseDays(_ s: String) throws -> (days: [Int], holiday: Bool) {
        var out: [Int] = []
        var holiday = false
        for part in s.split(separator: ",", omittingEmptySubsequences: false) {
            if part == "PH" { holiday = true; continue }
            let ends = part.split(separator: "-").map(String.init)
            guard let from = ends.first, let a = dayNames.firstIndex(of: from),
                  let b = dayNames.firstIndex(of: ends.count > 1 ? ends[1] : from) else { throw Unreadable() }
            var d = a
            while true {
                if !out.contains(d) { out.append(d) }
                if d == b { break }
                d = (d + 1) % 7
            }
        }
        return (out, holiday)
    }

    private static func parseTimes(_ s: String) -> [Span]? {
        var out: [Span] = []
        for raw in s.split(separator: ",", omittingEmptySubsequences: false) {
            let part = raw.trimmingCharacters(in: .whitespaces)
            guard let m = groups(timeSpan, part), let h1 = Int(m[1]!), let m1 = Int(m[2]!), let h2 = Int(m[3]!), let m2 = Int(m[4]!) else { return nil }
            let a = h1 * 60 + m1
            var b = h2 * 60 + m2
            if m1 > 59 || m2 > 59 || a >= 24 * 60 || b > 48 * 60 { return nil }
            if b <= a { b += 24 * 60 } // 18:00-02:00: into the next day
            out.append(Span(a: a, b: b))
        }
        return merged(out)
    }

    /// Spans in order, those that overlap or touch as one (07:30-19:00 and 07:30-21:00: until 21:00).
    static func merged(_ spans: [Span]) -> [Span] {
        var out: [Span] = []
        for s in spans.sorted(by: { $0.a < $1.a }) {
            if let last = out.last, s.a <= last.b { out[out.count - 1].b = max(last.b, s.b) } else { out.append(s) }
        }
        return out
    }

    /// A ';' part as its rules: 'Mo-Fr 08:00-12:00,14:00-18:00, Sa,Su 09:00-16:00' is two, the second one adding.
    private static func splitRules(_ part: String) throws -> [String] {
        var rules: [String] = []
        var cur = ""
        for raw in part.split(separator: ",", omittingEmptySubsequences: false) {
            let piece = raw.trimmingCharacters(in: .whitespaces)
            if piece.isEmpty { throw Unreadable() }
            // a comma before a day starts a rule once the one before it has its times; before that it lists days (Sa,Su)
            if !cur.isEmpty && matches(startsWithDay, piece) && matches(hasDigitOrOff, cur) {
                rules.append(cur)
                cur = piece
            } else {
                cur = cur.isEmpty ? piece : "\(cur),\(piece)"
            }
        }
        if !cur.isEmpty { rules.append(cur) }
        return rules
    }

    private static func parse(_ value: String?) throws -> Hours? {
        let v = (value ?? "").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        if v.isEmpty { return nil }
        if v == "24/7" { return Hours(week: Array(repeating: [Span(a: 0, b: 1440)], count: 7), holiday: nil, later: []) }
        var hours = Hours(week: Array(repeating: [], count: 7), holiday: nil, later: [])
        var any = false
        for part in v.split(separator: ";", omittingEmptySubsequences: false) {
            for (i, rule) in try splitRules(String(part)).enumerated() {
                guard let m = groups(dayList, rule) else { throw Unreadable() }
                // times without days after another rule ('Mo-Fr 09:00-12:00; 13:00-16:00'): every day, or the days before? Not read
                if m[1] == nil && any { throw Unreadable() }
                let (days, holiday) = try m[1].map { try parseDays($0) } ?? (Array(0..<7), false)
                let what = (m[2] ?? "").trimmingCharacters(in: .whitespaces)
                let times: [Span]
                if matches(offWord, what) { times = [] } else if let t = parseTimes(what) { times = t } else { throw Unreadable() }
                // after ';' a rule replaces what its days had; after ',' it adds to it
                func set(_ had: [Span]?) -> [Span] { i > 0 && !times.isEmpty ? merged((had ?? []) + times) : times }
                if holiday && i == 0 { hours.later.removeAll() } // the holidays named last: they count
                for d in days {
                    hours.week[d] = set(hours.week[d])
                    if holiday { hours.later.remove(d) } else if hours.holiday != nil { hours.later.insert(d) }
                }
                if holiday {
                    hours.holiday = set(hours.holiday)
                    // 'Mo-Sa 06:00-20:30, Su,PH 07:00-20:30': on a holiday these hours alone, or added to the weekday's? Not said
                    if i > 0 { for d in 0..<7 { hours.later.insert(d) } }
                }
                any = true
            }
        }
        return any ? hours : nil
    }

    static func hours(_ value: String?) -> Hours? { (try? parse(value)) ?? nil }

    /// The week of a value, or nil when it has more than this file understands.
    static func week(_ value: String?) -> [[Span]]? { hours(value)?.week }

    // MARK: Asking

    /// The hours of one date; `holiday` says they are the public holidays' own.
    private struct Day { var spans: [Span]; var holiday: Bool }

    /// The hours of a date, or nil when the place's holiday hours differ from the weekday's and it is a holiday in some
    /// cantons only, or one everywhere on a weekday that a rule after the holidays' names again.
    private static func spansOn(_ hours: Hours, _ date: WallClock) -> Day? {
        let weekday = date.weekday, usual = hours.week[weekday]
        guard let holidayHours = hours.holiday, holidayHours != usual else { return Day(spans: usual, holiday: false) }
        switch publicHoliday(date) {
        case .none: return Day(spans: usual, holiday: false)
        case .all: return hours.later.contains(weekday) ? nil : Day(spans: holidayHours, holiday: true)
        case .some: return nil
        }
    }

    private static func hhmm(_ min: Int) -> String { String(format: "%02d:%02d", (min / 60) % 24, min % 60) }

    /// Open or closed at `now` (Swiss wall clock), or nil.
    static func openState(_ value: String?, now: WallClock = WallClock(Date())) -> State? {
        guard let hours = hours(value) else { return nil }
        let always = { (d: [Span]) in d.count == 1 && d[0].a == 0 && d[0].b >= 24 * 60 }
        if hours.week.allSatisfy(always) && (hours.holiday == nil || always(hours.holiday!)) { return State(open: true, text: "Open 24 hours") }
        let weekday = now.weekday
        func on(_ offset: Int) -> Day? { spansOn(hours, now.adding(days: offset)) }
        let t = now.minutes
        guard let today = on(0) else { return nil }
        func late(_ spans: [Span]) -> [Span] { spans.map { Span(a: $0.a - 1440, b: $0.b - 1440) } }
        var yesterday = on(-1)
        if yesterday == nil {
            // not known which (a holiday in some cantons): only if none could reach now
            let maybe = late(hours.week[(weekday + 6) % 7]) + late(hours.holiday ?? [])
            if maybe.contains(where: { $0.b > t }) { return nil }
            yesterday = Day(spans: [], holiday: false)
        }
        let yday = yesterday!
        let covers = { (s: Span) in t >= s.a && t < s.b }
        let fromToday = today.spans.first(where: covers), fromYesterday = late(yday.spans).first(where: covers)
        if fromToday != nil || fromYesterday != nil {
            let unsure = State(open: true, text: "Open")
            // hours running past midnight into a holiday, or out of one: whether they end at midnight is read both ways
            if fromYesterday != nil && yday.holiday != today.holiday { return fromToday != nil ? unsure : nil }
            // what follows without a gap, the same day or after midnight (Fr 18:00-24:00; Sa 00:00-03:00), runs on
            var end = max(fromToday?.b ?? 0, fromYesterday?.b ?? 0)
            var before = today
            var day = 0
            while day <= 7 && end >= day * 1440 {
                guard let spans = day > 0 ? on(day) : today else { return unsure } // maybe a holiday there
                if end > day * 1440 && spans.holiday != before.holiday { return unsure }
                if let next = spans.spans.first(where: { day * 1440 + $0.a <= end && day * 1440 + $0.b > end }) { end = day * 1440 + next.b }
                before = spans
                day += 1
            }
            if end - t >= 7 * 1440 { return State(open: true, text: "Open 24 hours") }
            // a day or more from now: with its day ('Closes Mon 00:00')
            let dayWord = end - t >= 1440 ? shortNames[(weekday + end / 1440) % 7] + " " : ""
            return State(open: true, text: "Open · Closes \(dayWord)\(hhmm(end))")
        }
        // the next opening: later today, or on one of the seven days after
        for day in 0...7 {
            guard let spans = on(day) else { break } // maybe a holiday there: no promise for when it opens
            if let next = spans.spans.map(\.a).first(where: { day > 0 || $0 > t }) {
                let dayWord = day == 0 ? "" : day == 1 ? "tomorrow " : shortNames[(weekday + day) % 7] + " "
                return State(open: false, text: "Closed · Opens \(dayWord)\(hhmm(next))")
            }
        }
        return State(open: false, text: "Closed")
    }

    /// Which of `weekLines`' lines is today's: the weekday's (0 = Monday); for a place that names the holidays with other
    /// hours, theirs (7) on a day that is a public holiday everywhere, and none (-1) on one in some cantons only.
    static func todayLine(_ lines: [String], now: WallClock = WallClock(Date())) -> Int {
        let weekday = now.weekday, kind = publicHoliday(now)
        func hoursOf(_ line: String) -> Substring { line.range(of: ": ").map { line[$0.lowerBound...] } ?? Substring(line) }
        if lines.count != 8 || kind == .none || hoursOf(lines[7]) == hoursOf(lines[weekday]) { return weekday }
        return kind == .all ? 7 : -1
    }

    /// The week written out for the card ('Monday: 08:00–12:00, 13:30–18:00', 'Sunday: Closed'), and after it the public
    /// holidays where the place names them; [] when not understood.
    static func weekLines(_ value: String?) -> [String] {
        guard let hours = hours(value) else { return [] }
        func line(_ name: String, _ spans: [Span]) -> String {
            let times = spans.isEmpty ? "Closed" : spans.map { $0.a == 0 && $0.b >= 1440 ? "Open 24 hours" : "\(hhmm($0.a))–\(hhmm($0.b))" }.joined(separator: ", ")
            return "\(name): \(times)"
        }
        var out = hours.week.enumerated().map { line(weekdayNames[$0.offset], $0.element) }
        if let h = hours.holiday { out.append(line("Public holidays", h)) }
        return out
    }
}
