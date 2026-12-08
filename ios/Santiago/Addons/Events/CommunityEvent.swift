import Foundation
import SwiftUI

/// The kind of an event, which gives it its colour, glyph and name (src/extensions/events/index.ts CATEGORIES).
nonisolated enum EventKind: String, Codable, CaseIterable, Sendable {
    case language, food, legal, jobs, workshop, community, sport, kids, health

    var label: String {
        switch self {
        case .language: return "Language"
        case .food: return "Community meal"
        case .legal: return "Advice"
        case .jobs: return "Work & training"
        case .workshop: return "Creative workshop"
        case .community: return "Meetup"
        case .sport: return "Sport"
        case .kids: return "Kids & learning"
        case .health: return "Health"
        }
    }

    var color: MapColor {
        switch self {
        case .language, .legal, .jobs: return .navy
        case .food, .health: return .tang
        case .workshop, .community: return .rose
        case .sport, .kids: return .sun
        }
    }

    var symbol: String {
        switch self {
        case .language: return "bubble.left.fill"
        case .food: return "fork.knife"
        case .legal: return "scalemass.fill"
        case .jobs: return "briefcase.fill"
        case .workshop: return "paintbrush.fill"
        case .community: return "heart.fill"
        case .sport: return "sportscourt.fill"
        case .kids: return "book.fill"
        case .health: return "cross.fill"
        }
    }
}

/// One event on one date (series are flattened in the bundled JSON by ios/scripts/build-events-json.mjs).
nonisolated struct CommunityEvent: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var cat: EventKind
    var title: String
    var lat: Double
    var lon: Double
    var city: String
    /// Name and street: "PBZ Oerlikon, Hofwiesenstrasse 379".
    var venue: String
    /// In words: "Tuesdays, 09:30–11:30", "23 Nov 2026 · 14 - 19 Uhr".
    var when: String
    /// ISO date and time after which it is over and no longer shown; none: it goes on.
    var through: String?
    var cost: String
    var attendance: String
    var about: String
    var audience: String
    /// Who it is for and what it offers: "newcomers", "language", "free-food", "women" … (Settings shows events by these).
    var tags: [String]
    /// The organizer's page.
    var url: String
    /// A picture: a file of the web app's site (`event-images/…`) or an address.
    var image: String?
    /// Only the town is known: the coordinates are a point in the town, not the venue.
    var areaOnly: Bool?

    /// The place as the app's shared type, to travel there.
    @MainActor var place: AppPlace {
        AppPlace(id: "event:\(id)", name: areaOnly == true ? "\(title) (\(city) area)" : title, subtitle: venue,
                 coordinate: .init(latitude: lat, longitude: lon), kind: .event, symbol: cat.symbol, category: cat.label)
    }

    var pinKey: String { "\(lon),\(lat)" }

    /// When it ends: `through`, the end of a range in `when`, or nil for one that goes on.
    var end: Date? { through.flatMap(EventDates.iso) }

    /// "21 Nov 2026 · 13:00" → "21 Nov · 13:00" in the current year; a range across years keeps both.
    func shortWhen(now: Date = Date()) -> String { EventDates.short(when, now: now) }

    /// Where the picture is: the site's own copy, or an address.
    var imageURL: URL? {
        guard let image else { return nil }
        if image.hasPrefix("http") { return URL(string: image) }
        return URL(string: image, relativeTo: EventSource.site)?.absoluteURL
    }
}

nonisolated enum EventSource {
    static let site = URL(string: "https://justmycode37.github.io/Santiago-de-Claude/")!
}

/// Reading the dates the events carry (they are text: "23 Nov 2026 · 14 - 19 Uhr").
nonisolated enum EventDates {
    static let zone = TimeZone(identifier: "Europe/Zurich")!
    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        c.locale = Locale(identifier: "en_US_POSIX")
        return c
    }

    static func iso(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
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

    static func short(_ when: String, now: Date = Date()) -> String {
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

/// Which events are shown.
nonisolated enum EventFilter {
    /// Is the event still on, and does it have one of the tags asked for? (none asked: every event)
    static func matches(_ event: CommunityEvent, tags: [String], now: Date = Date()) -> Bool {
        if let end = event.end, end < now { return false }
        return tags.isEmpty || tags.contains { event.tags.contains($0) }
    }

    static let newcomerTags = ["newcomers", "language"]

    /// What the map and the list show: events matching the tags of "Events for you"; language courses and the other
    /// events for newcomers only for those who said they are new to Switzerland.
    static func visible(_ events: [CommunityEvent], tags: [String], newcomer: Bool, now: Date = Date()) -> [CommunityEvent] {
        events.filter { e in
            matches(e, tags: tags, now: now) && (newcomer || !e.tags.contains { newcomerTags.contains($0) })
        }
    }
}

/// The date filter of the Events screen.
enum EventDateFilter: String, CaseIterable, Identifiable, Sendable {
    case any, today, week, month
    var id: String { rawValue }
    var label: String {
        switch self {
        case .any: return "Any time"
        case .today: return "Today"
        case .week: return "This week"
        case .month: return "This month"
        }
    }

    /// The days it covers from `now`, or nil for any time.
    nonisolated func range(now: Date = Date()) -> (from: Date, to: Date)? {
        let cal = EventDates.calendar
        let today = cal.startOfDay(for: now)
        switch self {
        case .any: return nil
        case .today: return (today, cal.date(byAdding: .day, value: 1, to: today)!)
        case .week: return (today, cal.date(byAdding: .day, value: 7, to: today)!)
        case .month: return (today, cal.date(byAdding: .day, value: 30, to: today)!)
        }
    }
}
