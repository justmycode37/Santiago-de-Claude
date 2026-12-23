import Foundation
import Synchronization

/// Reading the dates the events carry (they are text: "23 Nov 2026 · 14 - 19 Uhr").
nonisolated enum EventDates {
    static let zone = TimeZone(identifier: "Europe/Zurich")!
    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        c.locale = Locale(identifier: "en_US_POSIX")
        return c
    }()

    // MARK: Fast pure-integer Gregorian + Europe/Zurich time math

    @inline(__always)
    private static func isLeap(_ y: Int) -> Bool { (y % 4 == 0 && y % 100 != 0) || (y % 400 == 0) }

    @inline(__always)
    private static func daysInMonth(_ y: Int, _ m: Int) -> Int {
        switch m {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2: return isLeap(y) ? 29 : 28
        default: return 0
        }
    }

    /// Howard Hinnant's civil-to-days algorithm (days since 1970-01-01).
    @inline(__always)
    static func daysFromCivil(year y0: Int, month m: Int, day d: Int) -> Int {
        let y = m <= 2 ? y0 - 1 : y0
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    @inline(__always)
    private static func lastSunday(year y: Int, month m: Int) -> Int {
        let last = daysInMonth(y, m)
        // 1970-01-01 was Thursday (4); Sunday is 0.
        let dow = ((daysFromCivil(year: y, month: m, day: last) + 4) % 7 + 7) % 7
        return last - dow
    }

    /// Exact Europe/Zurich civil -> Date (EU/Swiss DST 1981–2099; Calendar fallback outside that range).
    static func zurichDate(year y: Int, month m: Int, day d: Int, hour h: Int = 0, minute min: Int = 0, second s: Int = 0) -> Date? {
        guard m >= 1, m <= 12, d >= 1, d <= daysInMonth(y, m), h >= 0, h < 24, min >= 0, min < 60, s >= 0, s < 60 else { return nil }
        guard y >= 1981 && y <= 2099 else {
            var c = DateComponents(year: y, month: m, day: d, hour: h, minute: min, second: s)
            c.timeZone = zone
            guard let dt = calendar.date(from: c), calendar.component(.day, from: dt) == d else { return nil }
            return dt
        }
        let naive = Double(daysFromCivil(year: y, month: m, day: d) * 86_400 + h * 3_600 + min * 60 + s)
        let dstStart = Double(daysFromCivil(year: y, month: 3, day: lastSunday(year: y, month: 3)) * 86_400 + 3_600)
        let dstEnd = Double(daysFromCivil(year: y, month: 10, day: lastSunday(year: y, month: 10)) * 86_400 + 3_600)
        let asCest = naive - 7_200
        if asCest >= dstStart && asCest < dstEnd { return Date(timeIntervalSince1970: asCest) }
        return Date(timeIntervalSince1970: naive - 3_600)
    }

    /// Pure ASCII ISO-8601 parser ("2026-11-23T23:59:59+01:00", "2026-11-23T23:00:00.000Z"); falls back to Date.ISO8601FormatStyle.
    static func iso(_ s: String) -> Date? {
        if PerfFlags.useOld {
            return (try? Date(s, strategy: .iso8601)) ?? (try? Date(s, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        }
        let parsed: Date? = s.utf8.withContiguousStorageIfAvailable { buf -> Date? in
            let n = buf.count
            guard n >= 20, buf[4] == 45, buf[7] == 45, (buf[10] == 84 || buf[10] == 116 || buf[10] == 32),
                  buf[13] == 58, buf[16] == 58 else { return nil }
            @inline(__always) func d2(_ i: Int) -> Int? {
                let a = Int(buf[i]) - 48, b = Int(buf[i + 1]) - 48
                guard a >= 0 && a <= 9 && b >= 0 && b <= 9 else { return nil }
                return a * 10 + b
            }
            guard let y1 = d2(0), let y2 = d2(2), let mo = d2(5), let d = d2(8),
                  let h = d2(11), let mi = d2(14), let sec = d2(17) else { return nil }
            let y = y1 * 100 + y2
            guard mo >= 1, mo <= 12, d >= 1, d <= daysInMonth(y, mo), h < 24, mi < 60, sec < 60 else { return nil }
            var i = 19
            var frac = 0.0
            if i < n && buf[i] == 46 { // '.'
                i += 1
                var scale = 0.1
                let startF = i
                while i < n && buf[i] >= 48 && buf[i] <= 57 {
                    frac += Double(buf[i] - 48) * scale
                    scale *= 0.1
                    i += 1
                }
                guard i > startF else { return nil }
            }
            guard i < n else { return nil }
            var tzOffset = 0
            if buf[i] == 90 || buf[i] == 122 { // 'Z'/'z'
                i += 1
            } else if buf[i] == 43 || buf[i] == 45 { // '+'/'-'
                let sign = buf[i] == 43 ? 1 : -1
                i += 1
                guard i + 2 <= n, let th = d2(i) else { return nil }
                i += 2
                if i < n && buf[i] == 58 { i += 1 }
                var tm = 0
                if i + 2 <= n, let m2 = d2(i) { tm = m2; i += 2 }
                guard th < 24, tm < 60 else { return nil }
                tzOffset = sign * (th * 3_600 + tm * 60)
            } else {
                return nil
            }
            guard i == n else { return nil }
            let ts = Double(daysFromCivil(year: y, month: mo, day: d) * 86_400 + h * 3_600 + mi * 60 + sec - tzOffset) + frac
            return Date(timeIntervalSince1970: ts)
        } ?? nil
        if let parsed { return parsed }
        return (try? Date(s, strategy: .iso8601)) ?? (try? Date(s, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
    }

    // MARK: Events with a date and a time

    private struct Timed {
        var year: Int, month: Int, day: Int, hour: Int, minute: Int
        var start: Date
        var isSimpleEnd: Bool
        var endHour: Int?
        var endMinute: Int?
        var finish: Date?
    }

    @inline(__always)
    private static func engMonth(_ a: UInt8, _ b: UInt8, _ c: UInt8) -> Int? {
        switch (UInt32(a) << 16) | (UInt32(b) << 8) | UInt32(c) {
        case 0x4A616E: return 1  // Jan
        case 0x466562: return 2  // Feb
        case 0x4D6172: return 3  // Mar
        case 0x417072: return 4  // Apr
        case 0x4D6179: return 5  // May
        case 0x4A756E: return 6  // Jun
        case 0x4A756C: return 7  // Jul
        case 0x417567: return 8  // Aug
        case 0x536570: return 9  // Sep
        case 0x4F6374: return 10 // Oct
        case 0x4E6F76: return 11 // Nov
        case 0x446563: return 12 // Dec
        default: return nil
        }
    }

    /// Single-pass UTF-8 parser for "23 Nov 2026 · 14:00[–16:00][ Uhr]".
    private static func parseTimed(_ when: String) -> Timed? {
        var s = when
        return s.withUTF8 { buf -> Timed? in
            let n = buf.count
            guard n >= 18 else { return nil }
            var i = 0
            // 1–2 digit day
            guard buf[i] >= 48 && buf[i] <= 57 else { return nil }
            var d = Int(buf[i] - 48); i += 1
            if i < n && buf[i] >= 48 && buf[i] <= 57 { d = d * 10 + Int(buf[i] - 48); i += 1 }
            guard i + 12 < n, buf[i] == 32 else { return nil }; i += 1
            // 3-letter English month
            guard let mo = engMonth(buf[i], buf[i + 1], buf[i + 2]), buf[i + 3] == 32 else { return nil }
            i += 4
            // 4-digit year
            var y = 0
            for _ in 0..<4 {
                guard buf[i] >= 48 && buf[i] <= 57 else { return nil }
                y = y * 10 + Int(buf[i] - 48); i += 1
            }
            // " · " = 0x20, 0xC2, 0xB7, 0x20
            guard i + 6 < n, buf[i] == 32, buf[i + 1] == 0xC2, buf[i + 2] == 0xB7, buf[i + 3] == 32 else { return nil }
            i += 4
            // 1–2 digit hour : 2 digit minute
            guard buf[i] >= 48 && buf[i] <= 57 else { return nil }
            var h = Int(buf[i] - 48); i += 1
            if i < n && buf[i] >= 48 && buf[i] <= 57 { h = h * 10 + Int(buf[i] - 48); i += 1 }
            guard i + 2 < n, buf[i] == 58, buf[i + 1] >= 48 && buf[i + 1] <= 57, buf[i + 2] >= 48 && buf[i + 2] <= 57 else { return nil }
            let mi = Int(buf[i + 1] - 48) * 10 + Int(buf[i + 2] - 48)
            i += 3
            guard let start = zurichDate(year: y, month: mo, day: d, hour: h, minute: mi) else { return nil }

            // Parse optional rest: `(?:\s*[–-]\s*\d{1,2}:\d{2})?(?: Uhr)?`
            var simple = false
            var endH: Int?, endM: Int?, fin: Date?
            var j = i
            while j < n && (buf[j] == 32 || buf[j] == 9) { j += 1 }
            var hasDash = false
            if j < n && buf[j] == 45 { // '-'
                hasDash = true; j += 1
            } else if j + 2 < n && buf[j] == 0xE2 && buf[j + 1] == 0x80 && buf[j + 2] == 0x93 { // '–'
                hasDash = true; j += 3
            }
            if hasDash {
                while j < n && (buf[j] == 32 || buf[j] == 9) { j += 1 }
                if j < n && buf[j] >= 48 && buf[j] <= 57 {
                    var eh = Int(buf[j] - 48); j += 1
                    if j < n && buf[j] >= 48 && buf[j] <= 57 { eh = eh * 10 + Int(buf[j] - 48); j += 1 }
                    if j + 2 < n && buf[j] == 58 && buf[j + 1] >= 48 && buf[j + 1] <= 57 && buf[j + 2] >= 48 && buf[j + 2] <= 57 {
                        let em = Int(buf[j + 1] - 48) * 10 + Int(buf[j + 2] - 48)
                        j += 3
                        // Optional " Uhr"
                        if j + 4 == n && buf[j] == 32 && buf[j + 1] == 85 && buf[j + 2] == 104 && buf[j + 3] == 114 { j = n }
                        if j == n {
                            simple = true
                            endH = eh; endM = em
                            if let e = zurichDate(year: y, month: mo, day: d, hour: eh, minute: em) {
                                if e > start {
                                    fin = e
                                } else {
                                    let (ny, nm, nd) = civilFromDays(daysFromCivil(year: y, month: mo, day: d) + 1)
                                    fin = zurichDate(year: ny, month: nm, day: nd, hour: eh, minute: em)
                                }
                            }
                        }
                    }
                }
            } else {
                // No dash: valid simple end iff empty or " Uhr"
                if i == n || (i + 4 == n && buf[i] == 32 && buf[i + 1] == 85 && buf[i + 2] == 104 && buf[i + 3] == 114) {
                    simple = true
                }
            }
            return Timed(year: y, month: mo, day: d, hour: h, minute: mi, start: start, isSimpleEnd: simple, endHour: endH, endMinute: endM, finish: fin)
        }
    }

    /// The Swiss moment an event starts, where its text says one.
    static func start(_ when: String) -> Date? { parseTimed(when)?.start }

    /// The time it ends, where its text says one: after midnight that is the next day.
    static func finish(_ when: String) -> Date? { parseTimed(when)?.finish }

    /// When an event of one date only is over: at its end, else as that day ends.
    static func over(_ when: String) -> Date? {
        guard let t = parseTimed(when), t.isSimpleEnd else { return nil }
        if let fin = t.finish { return fin }
        let nextDay = daysFromCivil(year: t.year, month: t.month, day: t.day) + 1
        // Convert nextDay midnight in Zurich via civil date
        let (ny, nm, nd) = civilFromDays(nextDay)
        return zurichDate(year: ny, month: nm, day: nd, hour: 0, minute: 0)
    }

    /// Howard Hinnant's days-to-civil algorithm (inverse of `daysFromCivil`).
    @inline(__always)
    static func civilFromDays(_ z0: Int) -> (year: Int, month: Int, day: Int) {
        let z = z0 + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp + (mp < 10 ? 3 : -9)
        return (y + (m <= 2 ? 1 : 0), m, d)
    }

    private struct DayStyleKey: Hashable { var locale: String; var withYear: Bool }
    private static let dayStyles = Mutex<[DayStyleKey: Date.FormatStyle]>([:])

    private static func dayStyle(locale: Locale, withYear: Bool) -> Date.FormatStyle {
        let key = DayStyleKey(locale: locale.identifier, withYear: withYear)
        if let hit = dayStyles.withLock({ $0[key] }) { return hit }
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: zone).weekday(.abbreviated).day().month(.abbreviated)
        if withYear { style = style.year() }
        dayStyles.withLock { $0[key] = style }
        return style
    }

    @inline(__always)
    private static func hhmm(_ h: Int, _ m: Int) -> String {
        let bytes: [UInt8] = [UInt8(48 + h / 10), UInt8(48 + h % 10), 58, UInt8(48 + m / 10), UInt8(48 + m % 10)]
        return String(decoding: bytes, as: UTF8.self)
    }

    /// The text for the screen: a date with a time in the language's own way ("Mon, 23 Nov · 14:00–16:00"), else as written.
    /// The year only where the day could be meant of another one: when it is past, or most of a year away.
    static func text(_ when: String, locale: Locale, now: Date = AppClock.now) -> String {
        guard let t = parseTimed(when), t.isSimpleEnd else { return short(when, now: now) }
        let away = t.start.timeIntervalSince(now) / 86_400
        let nowYear = zurichYear(of: now)
        let withYear = t.year != nowYear && !(0...300).contains(away)
        let day = t.start.formatted(dayStyle(locale: locale, withYear: withYear))
        let startClock = hhmm(t.hour, t.minute)
        if let eh = t.endHour, let em = t.endMinute {
            return "\(day) · \(startClock)–\(hhmm(eh, em))"
        }
        return "\(day) · \(startClock)"
    }

    /// Fast Zurich year of a Date (exact 1981–2099).
    static func zurichYear(of date: Date) -> Int {
        let ts = Int(floor(date.timeIntervalSince1970))
        // Estimate with CET (+3600); check Oct/Mar transition only near Dec 31/Jan 1 (always CET!).
        let days = (ts + 3_600) >= 0 ? (ts + 3_600) / 86_400 : ((ts + 3_600) - 86_399) / 86_400
        return civilFromDays(days).year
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
        var w = word.lowercased()
        while w.hasPrefix(".") { w.removeFirst() }
        while w.hasSuffix(".") { w.removeLast() }
        return months[w] ?? (w.hasPrefix("jui") ? nil : months[String(w.prefix(3))])
    }

    private nonisolated(unsafe) static let spanRegex = try! NSRegularExpression(pattern: #"(\d{1,2})\.? (\p{L}{3,10}\.?) (\d{4})"#)
    private nonisolated(unsafe) static let yearRegex = try! NSRegularExpression(pattern: #"\b(?:19|20)\d\d\b"#)
    private nonisolated(unsafe) static let dateRegex = try! NSRegularExpression(pattern: #"(\d{1,2}\.? [^\s\d·–-]+) \d{4}\b"#)

    /// The days the text names: its first date and, after a dash, its last. Both nil for "Tuesdays, 09:30" (it recurs).
    static func span(_ when: String) -> (start: Date, end: Date)? {
        if PerfFlags.useOld {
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
        // Fast reject: must contain at least one 4-digit year-like sequence (digit run of length 4).
        guard hasFourDigits(when) else { return nil }
        // Fast pure-token scan for `<1-2 digits>[.] <3-10 letters>[.] <4 digits>`.
        var first: Date?, second: Date?
        let tokens = when.split(separator: " ")
        if tokens.count >= 3 {
            var i = 0
            while i + 2 < tokens.count {
                if let d = parseDayToken(tokens[i]), let y = parseFourDigits(tokens[i + 2]),
                   let mo = parseMonthToken(tokens[i + 1]),
                   let dt = zurichDate(year: y, month: mo, day: d) {
                    if first == nil { first = dt } else if second == nil { second = dt; break }
                    i += 3
                    continue
                }
                i += 1
            }
        }
        if let first { return (first, second.map { max(first, $0) } ?? first) }
        // Fallback to static regex only for punctuation-adjacent cases (e.g. "(23 Nov 2026)").
        let ns = when as NSString
        let matches = spanRegex.matches(in: when, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return nil }
        var f: Date?, s: Date?
        for m in matches {
            guard let d = Int(ns.substring(with: m.range(at: 1))), let y = Int(ns.substring(with: m.range(at: 3))),
                  let mo = month(ns.substring(with: m.range(at: 2))),
                  let dt = zurichDate(year: y, month: mo, day: d) else { continue }
            if f == nil { f = dt } else { s = dt; break }
        }
        guard let f else { return nil }
        return (f, s.map { max(f, $0) } ?? f)
    }

    @inline(__always)
    private static func hasFourDigits(_ s: String) -> Bool {
        var run = 0
        for b in s.utf8 {
            if b >= 48 && b <= 57 { run += 1; if run == 4 { return true } } else { run = 0 }
        }
        return false
    }

    @inline(__always)
    private static func parseDayToken(_ sub: Substring) -> Int? {
        let u = sub.utf8
        guard !u.isEmpty && u.count <= 3 else { return nil }
        var val = 0, digits = 0
        var i = u.startIndex
        while i < u.endIndex {
            let b = u[i]
            if b >= 48 && b <= 57 {
                digits += 1; if digits > 2 { return nil }
                val = val * 10 + Int(b - 48)
            } else if b == 46 && u.index(after: i) == u.endIndex {
                break
            } else {
                return nil
            }
            i = u.index(after: i)
        }
        return digits > 0 && val >= 1 && val <= 31 ? val : nil
    }

    @inline(__always)
    private static func parseFourDigits(_ sub: Substring) -> Int? {
        var val = 0, digits = 0
        for b in sub.utf8 {
            if b >= 48 && b <= 57 {
                digits += 1
                if digits > 4 { return nil }
                val = val * 10 + Int(b - 48)
            } else {
                // Allow trailing punctuation like "2026," or "2026)"
                if digits == 4 { return val }
                return nil
            }
        }
        return digits == 4 ? val : nil
    }

    private static func parseMonthToken(_ sub: Substring) -> Int? {
        let count = sub.count
        guard count >= 3 && count <= 11 else { return nil }
        // Fast 3-letter ASCII English month check (handles >90% of bundled events!)
        if sub.utf8.count == 3 {
            let u = sub.utf8
            let i0 = u.startIndex, i1 = u.index(after: i0), i2 = u.index(after: i1)
            if let m = engMonth(u[i0], u[i1], u[i2]) { return m }
        }
        return month(String(sub))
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
        if PerfFlags.useOld {
            let year = calendar.component(.year, from: now)
            let ns = when as NSString
            let whole = NSRange(location: 0, length: ns.length)
            guard let yearRe = try? NSRegularExpression(pattern: #"\b(?:19|20)\d\d\b"#),
                  let dateRe = try? NSRegularExpression(pattern: #"(\d{1,2}\.? [^\s\d·–-]+) \d{4}\b"#) else { return when }
            let years = yearRe.matches(in: when, range: whole).compactMap { Int(ns.substring(with: $0.range)) }
            if years.contains(where: { $0 != year }) { return when }
            return dateRe.stringByReplacingMatches(in: when, range: whole, withTemplate: "$1")
        }
        // Fast reject: no 4-digit year present (e.g. "Tuesdays, 09:30–11:30").
        guard hasFourDigits(when) else { return when }
        let year = zurichYear(of: now)
        let ns = when as NSString
        let whole = NSRange(location: 0, length: ns.length)
        let yearMatches = yearRegex.matches(in: when, range: whole)
        guard !yearMatches.isEmpty else { return when }
        for m in yearMatches {
            if let y = Int(ns.substring(with: m.range)), y != year { return when }
        }
        return dateRegex.stringByReplacingMatches(in: when, range: whole, withTemplate: "$1")
    }
}
