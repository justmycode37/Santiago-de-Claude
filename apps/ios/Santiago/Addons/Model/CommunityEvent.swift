import Foundation

/// The kind of an event, which gives it its colour, glyph and name (apps/web/src/extensions/events/index.ts CATEGORIES).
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

    var symbol: String {
        switch self {
        case .language: return "bubble.left"
        case .food: return "fork.knife"
        case .legal: return "scalemass"
        case .jobs: return "briefcase"
        case .workshop: return "paintbrush"
        case .community: return "heart"
        case .sport: return "sportscourt"
        case .kids: return "book"
        case .health: return "cross"
        }
    }
}

/// One event on one date (series are flattened in the bundled JSON by apps/ios/scripts/build-events-json.mjs).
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
    /// ISO date and time after which it is over and no longer shown.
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

    private enum CodingKeys: String, CodingKey {
        case id, cat, title, lat, lon, city, venue, when, through, cost, attendance, about, audience, tags, url, image,
             areaOnly
    }

    /// The place as the app's shared type, to travel there.
    @MainActor var place: AppPlace {
        AppPlace(id: "event:\(id)", name: areaOnly == true ? "\(title) (\(city) area)" : title, subtitle: venue,
                 coordinate: .init(latitude: lat, longitude: lon), kind: .event, symbol: cat.symbol,
                 category: cat.label)
    }

    var pinKey: String { "\(lon),\(lat)" }

    /// The Swiss moment it starts, where `when` names one: "23 Nov 2026 · 14:00–16:00".
    private(set) var start: Date?
    /// When it is over: `through`, or the end of the one date in `when`; nil for one that goes on.
    private(set) var end: Date?

    /// The first day it names, with the time where that is told our way; nil for one that recurs ("Tuesdays").
    var firstDay: Date? { start ?? EventDates.span(when)?.start }
    /// Whether it is on one date only: those of the same name and place are a series.
    var isOneDate: Bool { start != nil || EventDates.span(when).map { $0.start == $0.end } == true }

    func isOver(at now: Date) -> Bool {
        end.map { $0 < now } ?? false
    }

    /// "21 Nov 2026 · 13:00" → "21 Nov · 13:00" in the current year; a range across years keeps both.
    func shortWhen(now: Date = AppClock.now) -> String {
        EventDates.short(when, now: now)
    }

    /// Where the picture is: the site's own copy, or an address.
    var imageURL: URL? {
        guard let image else { return nil }
        if image.hasPrefix("http") { return URL(string: image) }
        return URL(string: image, relativeTo: EventSource.site)?.absoluteURL
    }
}

nonisolated extension CommunityEvent {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ k: CodingKeys) throws -> String {
            try c.decode(String.self, forKey: k)
        }
        self.init(id: try text(.id), cat: try c.decode(EventKind.self, forKey: .cat), title: try text(.title),
                  lat: try c.decode(Double.self, forKey: .lat), lon: try c.decode(Double.self, forKey: .lon),
                  city: try text(.city),
                  venue: try text(.venue), when: try text(.when), through: try c.decodeIfPresent(
                      String.self,
                      forKey: .through
                  ),
                  cost: try text(.cost), attendance: try text(.attendance), about: try text(.about),
                  audience: try text(.audience),
                  tags: try c.decode([String].self, forKey: .tags), url: try text(.url),
                  image: try c.decodeIfPresent(String.self, forKey: .image), areaOnly: try c.decodeIfPresent(
                      Bool.self,
                      forKey: .areaOnly
                  ))
    }

    init(
        id: String,
        cat: EventKind,
        title: String,
        lat: Double,
        lon: Double,
        city: String,
        venue: String,
        when: String,
        through: String? = nil,
        cost: String,
        attendance: String,
        about: String,
        audience: String,
        tags: [String],
        url: String,
        image: String? = nil,
        areaOnly: Bool? = nil
    ) {
        (self.id, self.cat, self.title, self.lat, self.lon, self.city, self.venue) = (
            id,
            cat,
            title,
            lat,
            lon,
            city,
            venue
        )
        (self.when, self.through, self.cost, self.attendance, self.about, self.audience) = (
            when,
            through,
            cost,
            attendance,
            about,
            audience
        )
        (self.tags, self.url, self.image, self.areaOnly) = (tags, url, image, areaOnly)
        start = EventDates.start(when)
        end = through.flatMap(EventDates.iso) ?? EventDates.over(when)
    }

    /// The page of the web app that opens this event (what "Share" sends).
    var link: URL? {
        id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
            .flatMap { URL(string: "\(EventSource.site.absoluteString)#event/\($0)") }
    }
}

nonisolated enum EventSource {
    static let site = URL(string: "https://justmycode37.github.io/Santiago-de-Claude/")!
}

/// Which events are shown.
nonisolated enum EventFilter {
    /// Is the event still on, and does it have one of the tags asked for? (none asked: every event)
    static func matches(_ event: CommunityEvent, tags: [String], now: Date = AppClock.now) -> Bool {
        if event.isOver(at: now) { return false }
        return tags.isEmpty || tags.contains { event.tags.contains($0) }
    }

    static let newcomerTags = ["newcomers", "language"]

    /// What the map and the list show: events matching any tag of "Events for you"; with none chosen every event, but language
    /// courses and the others for newcomers only for those who said they are new to Switzerland.
    static func visible(_ events: [CommunityEvent], tags: [String], newcomer: Bool,
                        now: Date = AppClock.now) -> [CommunityEvent]
    {
        events.filter { e in
            matches(e, tags: tags, now: now) &&
                (!tags.isEmpty || newcomer || !e.tags.contains { newcomerTags.contains($0) })
        }
    }
}

/// A subject the events are shown for instead of "Events for you": the search's "Language courses".
nonisolated enum EventTopic: Hashable, Sendable {
    case language
    func includes(_ event: CommunityEvent) -> Bool {
        event.tags.contains("language")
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
    nonisolated func range(now: Date = AppClock.now) -> (from: Date, to: Date)? {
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
