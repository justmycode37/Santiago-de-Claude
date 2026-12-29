import Foundation

/// The shared calendar reduces date selectors in a single call. OpeningHours
/// still reads the weekly hours and Swiss holidays just as it does on the map.
nonisolated enum SeasonalHours {
    private struct CalendarRequest: Encodable {
        let year: Int, month: Int, day: Int
        var hours: [String: String] = [:]
    }

    static func weeks(_ values: [String: String], on day: OpeningHours.WallClock) -> [String: String] {
        var question = CalendarRequest(year: day.year, month: day.month, day: day.day)
        var plain: [String: String] = [:]
        for (id, value) in values {
            if OpeningHours.hours(value) != nil { plain[id] = value }
            else { question.hours[id] = value }
        }
        if !question.hours.isEmpty, let reduced: [String: String] = Rules.ask("explore", question) {
            for (id, hours) in reduced where hours == "off" || OpeningHours.hours(hours) != nil {
                plain[id] = hours
            }
        }
        return plain
    }

    /// No entry means uncertain, an empty list means closed.
    static func intervals(_ hours: String, on day: OpeningHours.WallClock) -> [[Int]]? {
        if hours == "off" { return [] }
        guard let h = OpeningHours.hours(hours) else { return nil }
        let usual = h.week[day.weekday]
        if !h.week.allSatisfy({ $0 == [OpeningHours.Span(a: 0, b: 1440)] }) {
            let eve = day.month == 12 && day.day == 24
            if eve ? h.eve == nil && h.holiday != usual : OpeningHours.publicHoliday(day) != .none && h.holiday == nil {
                return usual.isEmpty ? [] : nil
            }
        }
        var at = day, minute = 0, spans: [[Int]] = []
        while minute < 1440 {
            (at.hour, at.minute) = (minute / 60, minute % 60)
            guard let state = OpeningHours.openState(hours, now: at), let open = state.open else { return nil }
            if state.text == "Open 24 hours" { return [[0, 2880]] }
            guard let range = state.text.range(of: open ? "Closes " : "Opens "),
                  let m = state.text[range.upperBound...].wholeMatch(of: #/(\d\d):(\d\d)/#),
                  let hour = Int(m.1), let min = Int(m.2) else { return open ? nil : spans }
            var next = hour * 60 + min
            if open {
                if next <= minute { next += 1440 }
                spans.append([minute, next])
            } else if next <= minute { return nil }
            minute = next
        }
        return spans
    }
}
