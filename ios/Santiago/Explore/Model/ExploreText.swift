import Foundation

/// The words of Explore's rows.
nonisolated enum ExploreText {
    static func minutes(_ m: Int) -> String { SwissTime.shortDuration(max(1, m) * 60) }

    /// "8 min on foot", "1 h 24 min by train".
    static func way(_ minutes: Int, by mode: LineMode?) -> String {
        let time = Self.minutes(minutes)
        return switch mode {
        case nil: String(localized: "\(time) on foot")
        case .train: String(localized: "\(time) by train")
        case .tram: String(localized: "\(time) by tram")
        case .bus: String(localized: "\(time) by bus")
        case .boat: String(localized: "\(time) by boat")
        case .cable: String(localized: "\(time) by cable car")
        }
    }

    /// The first grey line: why; for another day, first which one.
    static func reason(_ s: Suggestion, now: Date) -> String { [s.day.map(weekday), why(s.why, now: now)].compactMap(\.self).joined(separator: " · ") }

    /// The second: when to leave and how long the way is, "Leave 09:12 · 1 h 24 min by train"; how far away, while nobody has said.
    static func way(_ s: Suggestion) -> String? {
        switch s.travel {
        case .takes(let minutes, _, let mode, let leave)?:
            let way = Self.way(minutes, by: mode)
            return leave.map { "\(String(localized: "Leave \(SwissTime.clock($0))")) · \(way)" } ?? way
        case .none?: return nil
        case nil: return away(s.km)
        }
    }

    /// "Sat"
    private static func weekday(_ day: Date) -> String {
        var style = Date.FormatStyle(locale: AppText.locale, calendar: SwissTime.calendar, timeZone: SwissTime.calendar.timeZone)
        style = style.weekday(.abbreviated)
        return day.formatted(style)
    }

    /// Areas, sights and their opening hours are from there.
    static var attribution: String { String(localized: "Places © OpenStreetMap contributors") }

    /// Until when in the year the high ways are under snow, roughly; nil in summer.
    static func snow(_ now: Date) -> String? {
        let m = ExploreQuestion.snowFree(now)
        return m >= 3000 ? nil : String(localized: "Above about \(String(m)) m there is usually snow on the ways at this time of the year.")
    }

    /// "850 m away", "12 km away": as the crow flies, while nobody has said how long it takes.
    static func away(_ km: Double) -> String { String(localized: "\(distance(km)) away") }
    static func distance(_ km: Double) -> String { km < 0.995 ? JourneyTimeline.distance(km * 1000) : km < 10 ? String(format: "%.1f km", km) : "\(Int(km.rounded())) km" }

    /// "14:00 · Münsterplatz", "24 lifts, usually until 16:30", "Hike of 3 h 15 min · light until 16:42".
    static func why(_ why: Suggestion.Why, now: Date) -> String {
        switch why {
        case .event(let start, let end, let venue):
            let when = start > now ? SwissTime.clock(start) : end.map { String(localized: "Until \(SwissTime.clock($0))") } ?? SwissTime.clock(start)
            return venue.isEmpty ? when : "\(when) · \(venue)"
        case .lifts(let open?, _): return lifts(open, open: true)
        case .lifts(nil, let all): return String(localized: "\(lifts(all, open: false)), usually until 16:30")
        case .trails(let km, let count):
            let trails = String(localized: "\(String(km)) km of trails")
            return count > 0 ? "\(trails) · \(lifts(count, open: false))" : trails
        case .hike(let minutes, let light): return String(localized: "Hike of \(self.minutes(minutes)) · light until \(SwissTime.clock(light))")
        case .visit(let kind, let from, let until):
            let hours: String? = switch (from, until) {
            case (nil, nil): String(localized: "Always open")
            case (nil, let until?): String(localized: "open until \(until)")
            case (let from?, nil): String(localized: "open from \(from)")
            case (let from?, let until?): String(localized: "open \("\(from)\u{2060}–\u{2060}\(until)")")
            }
            return [place(kind), hours].compactMap(\.self).joined(separator: " · ")
        }
    }

    /// "42 lifts open", "24 lifts". (The number as text: "%lld lifts" are those of a station, another word in German, French and Italian.)
    static func lifts(_ n: Int, open: Bool) -> String {
        if open { return n == 1 ? String(localized: "1 lift open") : String(localized: "\(String(n)) lifts open") }
        return n == 1 ? String(localized: "1 lift") : String(localized: "\(String(n)) lifts")
    }

    /// As the search calls it (`PlaceKindWords`).
    static func englishKind(_ kind: String) -> String {
        switch kind {
        case "museum": "Museum"
        case "castle": "Castle"
        case "zoo": "Zoo"
        case "aquarium": "Aquarium"
        case "theme_park": "Theme park"
        case "viewpoint": "Viewpoint"
        case "tower": "Tower"
        default: "Attraction"
        }
    }

    /// What a place of a day trip is.
    static func place(_ kind: String) -> String {
        switch kind {
        case "museum": String(localized: "Museum")
        case "castle": String(localized: "Castle")
        case "zoo": String(localized: "Zoo")
        case "aquarium": String(localized: "Aquarium")
        case "theme_park": String(localized: "Theme park")
        case "viewpoint": String(localized: "Viewpoint")
        case "tower": String(localized: "Tower")
        default: String(localized: "Attraction")
        }
    }

    /// An area in its list: "24 lifts · 91 km of runs".
    static func area(_ a: ExploreData.Area, _ sport: Sport) -> String {
        let ways = sport == .ski ? String(localized: "\(String(a.km)) km of runs") : String(localized: "\(String(a.km)) km of trails")
        return [a.lifts > 0 ? lifts(a.lifts, open: false) : nil, a.km > 0 ? ways : nil].compactMap(\.self).joined(separator: " · ")
    }

    /// A hike in its list: "3 h 15 min · 13 km · 100 m up".
    static func hike(_ h: ExploreData.Hike) -> String { "\(minutes(h.minutes)) · \(h.km) km · \(SportText.up(Double(h.up)))" }
}
