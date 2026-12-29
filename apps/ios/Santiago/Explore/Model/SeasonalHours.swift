import Foundation
import Synchronization

/// OpenStreetMap's opening hours with seasons, for one day: "Apr-Oct 09:00-18:00; Nov-Mar 10:00-16:00" on 14 January is "10:00-16:00", which `OpeningHours` reads.
/// Understood before a rule: months, dates, days from Easter, lists and ranges of them, also over the turn of the year and with a year; the first,
/// second … last weekday of a month; and remarks. What is not understood, or left to a phone call, a school's holidays or the sun, is `.unknown`: a guess would send
/// somebody to a closed door.
nonisolated enum SeasonalHours: Hashable, Sendable {
    /// The rules that count on the day, without seasons.
    case hours(String)
    /// Shut that day: out of its season, or it says so.
    case closed
    case unknown

    typealias Day = OpeningHours.WallClock

    init(_ value: String, on day: Day) {
        // (most have no season, and are read as they are)
        guard value.contains(where: { $0 == "\"" || $0 == "[" || $0 == "|" }) || Self.words
            .contains(where: value.contains)
        else {
            self = OpeningHours.hours(value) == nil ? .unknown : .hours(value)
            return
        }
        guard let rules = Self.known(value) else { self = .unknown; return }
        var kept: [String] = [], shut: Rule.Reach?, isUnsure = false, namesYear = false
        for rule in rules {
            if rule.dates.contains(where: { $0.namesYear }) { namesYear = true }
            guard rule.applies(on: day) else { continue }
            guard var rest = Self.nth(rule.text, on: day) else { isUnsure = true; continue }
            // (its days are another week's)
            if rest.isEmpty, !rule.text.isEmpty { continue }
            switch Self.meaning(of: rule, beside: rest) {
            case .nothing: if rest.isEmpty { continue }
            case .closed: rest = "off"
            case .unsure: isUnsure = true; continue
            }
            if Self.isOff(rest) {
                (kept, shut, isUnsure) = ([], max(shut ?? .year, rule.reach(on: day)), false)
                continue
            }
            // (what is shut on a day stays so where a season or the usual week is only named after it)
            if let shut, rule.reach(on: day) < shut { continue }
            shut = nil
            if (Self.dayNames + ["PH"]).contains(where: rest.hasPrefix) { kept.append(rest) } else {
                // (a holiday that is named has these hours, whatever others do)
                (kept, isUnsure) = ([rule.reach(on: day) == .day ? "Mo-Su,PH \(rest)" : rest], false)
            }
        }
        if isUnsure {
            self = .unknown
        } else if shut != nil {
            self = .closed
        } else if !kept.contains(where: { $0.contains(":") }) {
            // (hours of a year that has gone by: nobody has said what holds since)
            self = namesYear ? .unknown : .closed
        } else {
            let text = kept.joined(separator: "; ")
            self = OpeningHours.hours(text) == nil ? .unknown : .hours(text)
        }
    }

    // MARK: Rules

    /// "May-Oct: Tu-Su 10:00-17:00 "Führungen auf Anfrage"": when in the year, what then, and the remark.
    private struct Rule {
        /// None: all year.
        var dates: [Range]
        var text: String
        var remark: String

        func applies(on day: Day) -> Bool {
            dates.isEmpty || dates.contains { $0.contains(day) }
        }
        /// How closely it names the day: always, by a season, or as this very day.
        enum Reach: Int, Comparable {
            case year, season, day
            static func < (a: Reach, b: Reach) -> Bool {
                a.rawValue < b.rawValue
            }
        }
        func reach(on day: Day) -> Reach {
            dates.isEmpty ? .year : dates
                .contains { $0.to == nil && !$0.from.isMonth && $0.contains(day) } ? .day : .season
        }
    }

    private static let monthNames = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    /// What a value with seasons, or with more than the week, has one of.
    private static let words = monthNames + ["easter", "SH", "week", "sun"]
    private static let dayNames = ["Mo", "Tu", "We", "Th", "Fr", "Sa", "Su"]
    private static var startsWithDate: Regex<Substring> {
        #/^(?:\d{4} )?(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec|easter)\b/#
    }
    private static func isOff(_ text: String) -> Bool {
        ["off", "closed"].contains(text.lowercased())
    }

    /// Each value is taken apart once: the page asks again every minute.
    private static let read = Mutex<[String: [Rule]?]>([:])
    private static func known(_ value: String) -> [Rule]? {
        if let known = read.withLock({ $0[value] }) { return known }
        let new = rules(value)
        read.withLock { $0[value] = .some(new) }
        return new
    }

    /// nil: not to be read at all.
    private static func rules(_ value: String) -> [Rule]? {
        var remarks: [String] = [], text = ""
        // (remarks have commas and semicolons of their own: each is a mark until the rules are apart)
        for (i, piece) in value.split(separator: "\"", omittingEmptySubsequences: false).enumerated() {
            if i % 2 == 0 { text += piece } else { text += "\u{1}"; remarks.append(String(piece)) }
        }
        text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            // "Apr 01 -Nov 01" is a range, "easter -7 days" is not
            .replacing(#/ ?[-–] ?(?!\d+ days?\b)/#, with: "-")
            .replacing(#/ (?=[\[:,;])/#, with: "").replacing(#/, /#, with: ",")
        // (what follows "||" holds where the hours say nothing: mostly "or by appointment")
        if let end = text.firstRange(of: "||") { text = String(text[..<end.lowerBound]) }
        var rules: [Rule] = []
        for part in text.split(separator: ";") {
            var pieces: [String] = []
            for piece in part.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) {
                // a comma before a date begins a rule once the one before has its hours; before that it lists dates
                if let last = pieces.last,
                   piece.firstMatch(of: startsWithDate) == nil || last.firstMatch(of: #/\d:\d\d|off|closed/#) == nil
                {
                    pieces[pieces.count - 1] = last + "," + piece
                } else { pieces.append(piece) }
            }
            for piece in pieces {
                var left = Substring(piece), remark: [String] = []
                guard let dates = dates(&left) else { return nil }
                while let mark = left.firstIndex(of: "\u{1}") {
                    guard !remarks.isEmpty else { return nil }
                    remark.append(remarks.removeFirst())
                    left = left[..<mark] + left[left.index(after: mark)...]
                }
                rules.append(Rule(
                    dates: dates,
                    text: left.trimmingCharacters(in: .whitespaces),
                    remark: remark.joined(separator: " ")
                ))
            }
        }
        return rules
    }

    // MARK: Remarks

    private enum Meaning { case nothing, closed, unsure }

    /// What a remark makes of its rule: guided tours and the last entry change nothing, "geschlossen" closes it, and so does "nach Vereinbarung", where one cannot
    /// just go (beside other hours it adds to them). Anything else has to be asked.
    private static func meaning(of rule: Rule, beside rest: String) -> Meaning {
        let remark = rule.remark
        if remark.isEmpty || isOff(rest) { return .nothing }
        if remark
            .firstMatch(
                of: #/(?i)^(?:Führung|guided|visites? guidée|visite guidate|last entry|letzter Einlass|dernière entrée|ultima entrata|Sommerzeit|Winterzeit)/#
            ) !=
            nil { return .nothing }
        guard rest.isEmpty else { return .unsure }
        if remark.firstMatch(of: #/(?i)geschlossen|closed|fermé|chius[oa]/#) != nil { return .closed }
        guard remark
            .firstMatch(
                of: #/(?i)vereinbarung|absprache|anfrage|anmeldung|nur mit einer führung|rendez-vous|sur demande|appointment|booking|appuntamento|prenotazione/#
            ) !=
            nil else { return .unsure }
        return rule.dates.isEmpty ? .nothing : .closed
    }

    // MARK: The first Sunday of the month

    /// "Tu,Su[1] 14:00-17:00" without those of its days that are another week's; empty: none is left. nil: not understood.
    private static func nth(_ text: String, on day: Day) -> String? {
        guard !["SH", "week", "sun", "dawn", "dusk", "open"].contains(where: text.contains) else { return nil }
        guard text.contains("[") else { return text }
        guard let head = text
            .prefixMatch(of: #/(?:(?:Mo|Tu|We|Th|Fr|Sa|Su|PH)(?:\[[-\d,]+\]|-(?:Mo|Tu|We|Th|Fr|Sa|Su))?,?)+/#)
        else { return nil }
        let rest = text[head.range.upperBound...]
        guard !rest.contains("[") else { return nil }
        let days = head.0.matches(of: #/([A-Z][a-zH])(?:\[([-\d,]+)\]|(-[A-Z][a-z]))?/#).compactMap { m -> String? in
            guard let which = m.2 else { return String(m.0) }
            let isToday = dayNames.firstIndex(of: String(m.1)) == day.weekday
            return isToday && which.split(separator: ",").contains { isNth(Int($0) ?? 0, day) } ? String(m.1) : nil
        }
        return days.isEmpty ? "" : days.joined(separator: ",") + rest
    }

    /// The first (1), second … or last (-1) of its weekday in the month.
    private static func isNth(_ n: Int, _ day: Day) -> Bool {
        n > 0 ? (day.day - 1) / 7 + 1 == n : n < 0 && (length(
            day.year,
            day.month
        ) - day.day) / 7 + 1 == -n
    }

    private static func length(_ year: Int, _ month: Int) -> Int {
        OpeningHours.daysFromCivil(month == 12 ? year + 1 : year, month == 12 ? 1 : month + 1, 1) - OpeningHours
            .daysFromCivil(
                year,
                month,
                1
            )
    }

    // MARK: Dates

    /// "Mar", "Mar 29", "2026 Apr 17", "Oct Su[-1]", "easter -7 days".
    private struct Point {
        var year: Int?
        /// nil: Easter Sunday.
        var month: Int?
        var day: Int?
        var weekday: (day: Int, nth: Int)?
        var plus = 0

        var isMonth: Bool { month != nil && day == nil && weekday == nil }

        /// As a day's number, in a year; of a month its first or its last day.
        func number(_ y: Int, isEnd: Bool) -> Int {
            guard let month else { let e = OpeningHours.easter(y); return OpeningHours.daysFromCivil(
                y,
                e.month + 1,
                e.day
            ) + plus }
            let length = SeasonalHours.length(y, month)
            if let weekday {
                let first = (weekday.day - Day(year: y, month: month, day: 1).weekday + 7) % 7 + 1
                let day = weekday
                    .nth > 0 ? first + 7 * (weekday.nth - 1) : first + 7 * ((length - first) / 7 + 1 + weekday.nth)
                return OpeningHours.daysFromCivil(y, month, day) + plus
            }
            return OpeningHours.daysFromCivil(y, month, min(day ?? (isEnd ? length : 1), length)) + plus
        }
    }

    /// From a date (or a month) until another, both included; `to` nil: the one date or month.
    private struct Range {
        var from: Point
        var to: Point?

        var namesYear: Bool { from.year != nil || to?.year != nil }

        func contains(_ day: Day) -> Bool {
            let n = day.dayNumber, end = to ?? from
            // (over the turn of the year it began last year)
            return (from.year.map { [$0] } ?? [day.year - 1, day.year]).contains { y in
                let a = from.number(y, isEnd: false)
                var b = end.number(to?.year ?? y, isEnd: true)
                if b < a, to?.year == nil { b = end.number(y + 1, isEnd: true) }
                return (a ... max(a, b)).contains(n) && a <= b
            }
        }
    }

    /// Takes the dates off the front of a rule: "Mar,Apr,Sep,Oct: ", "Dec 25,26,31,Jan 01 ", "Dec 21-Mar 20: "; none: all year. nil: begins like one, and is not.
    private static func dates(_ text: inout Substring) -> [Range]? {
        var all: [Range] = []
        guard text.firstMatch(of: startsWithDate) != nil else { return all }
        while true {
            guard let from = point(&text, after: all.last?.to ?? all.last?.from) else { return nil }
            var range = Range(from: from)
            if text.hasPrefix("-") {
                text.removeFirst()
                guard let to = point(&text, after: from) else { return nil }
                range.to = to
            }
            all.append(range)
            // ("Dec 25,26": another; "Aug 01,10:00": not a date)
            guard text.hasPrefix(","), let next = Optional(text.dropFirst()),
                  next.firstMatch(of: startsWithDate) != nil || next.firstMatch(of: #/^\d{1,2}(?!\d|:\d)/#) != nil
            else { break }
            text = next
        }
        if text.hasPrefix(":") { text.removeFirst() }
        text = text.drop { $0 == " " }
        return all
    }

    /// One date; `last`: whose month a day alone belongs to.
    private static func point(_ text: inout Substring, after last: Point?) -> Point? {
        var p = Point()
        if let m = text.prefixMatch(of: #/(\d{1,2})(?!\d|:\d)/#), let month = last?.month {
            (p.month, p.day, p.year) = (month, Int(m.1), last?.year)
            text = text[m.range.upperBound...]
            return valid(p)
        }
        guard let m = text
            .prefixMatch(
                of: #/(?:(\d{4}) )?(?:easter|(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)(?: (\d{1,2})(?!\d|:\d)| (Mo|Tu|We|Th|Fr|Sa|Su)\[(-?\d)\])?)(?: ?([+-]\d+) days?)?/#
            )
        else { return nil }
        p.year = m.1.flatMap { Int($0) }
        p.month = m.2.flatMap { monthNames.firstIndex(of: String($0)) }.map { $0 + 1 }
        p.day = m.3.flatMap { Int($0) }
        if let name = m.4, let day = dayNames.firstIndex(of: String(name)),
           let nth = m.5.flatMap({ Int($0) })
        { p.weekday = (
            day,
            nth
        ) }
        p.plus = m.6.flatMap { Int($0) } ?? 0
        text = text[m.range.upperBound...]
        return valid(p)
    }

    private static func valid(_ p: Point) -> Point? {
        (p.day.map { (1 ... 31).contains($0) } ?? true) &&
            (p.weekday.map { $0.nth != 0 && abs($0.nth) <= 5 } ?? true) ? p : nil
    }
}
