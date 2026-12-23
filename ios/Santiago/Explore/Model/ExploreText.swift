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

    /// The second line without its end: "Skiing · 24 lifts", "Museum · until 17:00", "14:00 · Münsterplatz", "Hike of 3 h 15 min".
    static func facts(_ s: Suggestion, now: Date) -> String {
        let facts: [String] = switch s.why {
        case .event(let start, let end, let venue):
            [start > now ? SwissTime.clock(start) : end.map { String(localized: "until \(SwissTime.clock($0))") } ?? SwissTime.clock(start), venue]
        case .lifts(let open, let all): [String(localized: "Skiing"), open.map { lifts($0, open: true) } ?? lifts(all, open: false)]
        case .trails(let km, _): [String(localized: "\(String(km)) km of trails")]
        case .hike(let minutes, _): [String(localized: "Hike of \(Self.minutes(minutes))")]
        case .visit(let kind, let from, let until):
            [place(kind), from.map { String(localized: "from \($0)") } ?? until.map { String(localized: "until \($0)") } ?? ""]
        }
        return facts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Its end: how long the way is, "1 h 45 min", "8 min on foot"; how far away, while nobody has said.
    static func way(_ s: Suggestion) -> String? {
        switch s.travel {
        case .takes(let minutes, _, nil, _)?: way(minutes, by: nil)
        // (beside the hours of the hike it has to say which these are)
        case .takes(let minutes, _, _, _)?: s.kind == .hike ? String(localized: "\(Self.minutes(minutes)) away") : Self.minutes(minutes)
        case .none?: nil
        case nil: away(s.km)
        }
    }

    /// At the end of the row: when to leave, over the word for it or the day.
    static func leave(_ s: Suggestion) -> (time: String?, below: String)? {
        let day = s.day.map(weekday)
        if case .takes(_, _, _, let leave?)? = s.travel { return (SwissTime.clock(leave), day ?? String(localized: "leave")) }
        return day.map { (nil, $0) }
    }

    /// All of it as VoiceOver says it: "Grindelwald, Skiing · 24 lifts, 1 h 45 min by train, Leave Sat 08:04".
    static func spoken(_ s: Suggestion, now: Date) -> String {
        var parts = [s.name, facts(s, now: now)], day = s.day.map(weekday)
        if case .takes(let minutes, _, let mode, let leave)? = s.travel {
            parts.append(way(minutes, by: mode))
            if let leave {
                parts.append(String(localized: "Leave \([day, SwissTime.clock(leave)].compactMap(\.self).joined(separator: " "))"))
                day = nil
            }
        } else if let way = way(s) { parts.append(way) }
        return (parts + [day].compactMap(\.self)).joined(separator: ", ")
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
