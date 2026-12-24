import Foundation

/// The words of Explore's rows.
nonisolated enum ExploreText {
    static func minutes(_ m: Int) -> String { SwissTime.shortDuration(max(1, m) * 60) }

    /// "8 min walk", "1 h 24 min by train".
    static func way(_ minutes: Int, by mode: LineMode?) -> String {
        let time = Self.minutes(minutes)
        return switch mode {
        case nil: String(localized: "\(time) walk")
        case .train: String(localized: "\(time) by train")
        case .tram: String(localized: "\(time) by tram")
        case .bus: String(localized: "\(time) by bus")
        case .boat: String(localized: "\(time) by boat")
        case .cable: String(localized: "\(time) by cable car")
        }
    }

    /// The first line: the name; of a bike area that is called like its town, what one does there.
    static func name(_ s: Suggestion) -> String { isTown(s) ? String(localized: "Mountain biking around \(s.name)") : s.name }

    /// "Bern", not "Aletsch Arena" or "Zermatt – Breuil-Cervinia".
    private static func isTown(_ s: Suggestion) -> Bool {
        if case .trails(_, let lifts) = s.why { lifts <= 2 && !s.name.contains(#/[-–\/·0-9]/#) } else { false }
    }

    /// When an event begins that nobody has said the way to yet: that is at the end of its row then.
    private static func start(_ s: Suggestion, now: Date) -> Date? {
        if case .event(let start, _, _) = s.why, s.travel == nil, s.day == nil, start > now { start } else { nil }
    }

    /// The second line without its end: "Ski area · 24 lifts", "Museum · until 17:00", "14:00 · Münsterplatz", "Hike of 3 h 15 min".
    static func facts(_ s: Suggestion, now: Date) -> String {
        let facts: [String] = switch s.why {
        case .event(let start, let end, let venue):
            [Self.start(s, now: now) != nil ? "" : start > now ? SwissTime.clock(start) : end.map { String(localized: "until \(SwissTime.clock($0))") } ?? SwissTime.clock(start), venue]
        case .lifts(let open, let all): open.map { [lifts($0, open: true)] } ?? [String(localized: "Ski area"), lifts(all, open: false)]
        case .trails(let km, _): isTown(s) ? [String(localized: "\(String(km)) km of trails")] : [String(localized: "Mountain biking"), "\(km) km"]
        case .hike(let minutes, _): [String(localized: "Hike of \(Self.minutes(minutes))")]
        case .visit(let kind, let from, let until):
            [place(kind), from.map { String(localized: "opens \($0)") } ?? until.map { String(localized: "until \($0)") } ?? ""]
        case .check(let kind): [place(kind), String(localized: "check the opening hours")]
        case .sight(let kind): [place(kind)]
        }
        return facts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Its end: how long the way is, "1 h 45 min away", "8 min walk"; how far away, while nobody has said.
    static func way(_ s: Suggestion) -> String? {
        switch s.travel {
        case .takes(let minutes, _, nil, _)?: way(minutes, by: nil)
        case .takes(let minutes, _, _, _)?: String(localized: "\(Self.minutes(minutes)) away")
        case .none?: nil
        case nil: away(s.km)
        }
    }

    /// At the end of the row: "leave" or the day, and below when; when an event starts, until that is known.
    static func leave(_ s: Suggestion, now: Date) -> (word: String, time: String?)? {
        let day = s.day.map(weekday)
        if case .takes(_, _, _, let leave?)? = s.travel { return (day ?? String(localized: "leave"), SwissTime.clock(leave)) }
        if case .takes(_, _, nil, nil)? = s.travel, day == nil { return (String(localized: "leave"), String(localized: "now")) }
        if let start = start(s, now: now) { return (String(localized: "starts"), SwissTime.clock(start)) }
        return day.map { ($0, nil) }
    }

    /// All of it as VoiceOver says it: "Grindelwald, Ski area · 24 lifts, 1 h 45 min by train, Leave Sat 08:04".
    static func spoken(_ s: Suggestion, now: Date) -> String {
        var parts = [name(s)], day = s.day.map(weekday)
        if let start = start(s, now: now) { parts.append(String(localized: "starts \(SwissTime.clock(start))")) }
        parts.append(facts(s, now: now))
        if case .takes(let minutes, _, let mode, let leave)? = s.travel {
            parts.append(way(minutes, by: mode))
            if let leave {
                parts.append(String(localized: "Leave \([day, SwissTime.clock(leave)].compactMap(\.self).joined(separator: " "))"))
                day = nil
            }
        } else if let way = way(s) { parts.append(way) }
        return (parts + [day ?? ""]).filter { !$0.isEmpty }.joined(separator: ", ")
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
    static func distance(_ km: Double) -> String { km < 0.995 ? JourneyTimeline.distance(km * 1000) : km < 10 ? "\(km.formatted(.number.precision(.fractionLength(1)).locale(AppText.locale))) km" : "\(Int(km.rounded())) km" }

    /// "42 lifts open", "24 lifts". (The number as text: "%lld lifts" are those of a station, another word in German, French and Italian.)
    static func lifts(_ n: Int, open: Bool) -> String {
        if open { return n == 1 ? String(localized: "1 lift open") : String(localized: "\(String(n)) lifts open") }
        return n == 1 ? String(localized: "1 lift") : String(localized: "\(String(n)) lifts")
    }

    /// The category of the place it opens as: the search's word for it (`PlaceKindWords`), looked up where it is shown.
    static func englishKind(_ kind: String) -> String {
        switch kind {
        case "museum": "Museum"
        case "castle": "Castle"
        case "zoo": "Zoo"
        case "aquarium": "Aquarium"
        case "theme_park": "Theme park"
        case "viewpoint": "Viewpoint"
        case "tower": "Tower"
        case "town": "Historic town"
        case "park": "Park"
        case "bridge": "Bridge"
        case "fountain": "Fountain"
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
        case "town": String(localized: "Historic town")
        case "park": String(localized: "Park")
        case "bridge": String(localized: "Bridge")
        case "fountain": String(localized: "Fountain")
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
