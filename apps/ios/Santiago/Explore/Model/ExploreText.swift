import Foundation

/// The words of Explore's rows.
nonisolated enum ExploreText {
    static func minutes(_ m: Int) -> String {
        SwissTime.shortDuration(max(1, m) * 60)
    }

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
    static func name(_ s: Suggestion) -> String {
        isTown(s) ? String(localized: "Mountain biking around \(s.name)") : s
            .name
    }

    /// "Bern", not "Aletsch Arena" or "Zermatt – Breuil-Cervinia".
    private static func isTown(_ s: Suggestion) -> Bool {
        if case .trails(_, let lifts) = s.why { lifts <= 2 && !s.name.contains(#/[-–\/·0-9]/#) } else { false }
    }

    /// When an event begins that nobody has said the way to yet: that is at the end of its row then.
    private static func start(_ s: Suggestion, now: Date) -> Date? {
        if case .event(let start, _, _) = s.why, s.travel == nil, s.otherDay(now) == nil,
           start > now { start } else { nil }
    }

    /// The second line without its end: "Ski area · 24 lifts", "Museum · until 17:00", "14:00 · Münsterplatz", "Hike of 3 h 15 min".
    static func facts(_ s: Suggestion, now: Date) -> String {
        let facts: [String] = switch s.why {
        case .event(let start, let end, let venue):
            [
                Self.start(s, now: now) != nil ? "" : start > now ? SwissTime.clock(start) : end
                    .map { String(localized: "until \(SwissTime.clock($0))") } ?? SwissTime.clock(start),
                venue
            ]
        case .lifts(let open, let all): open.map { [lifts($0, open: true)] } ?? [
                String(localized: "Ski area"),
                lifts(all, open: false)
            ]
        case .trails(let km, _): isTown(s) ? [String(localized: "\(String(km)) km of trails")] : [
                String(localized: "Mountain biking"),
                "\(km) km"
            ]
        case .hike(let minutes, _): [String(localized: "Hike of \(Self.minutes(minutes))")]
        case .visit(let kind, let from, let until):
            [
                place(kind),
                from.map { String(localized: "opens \($0)") } ?? until.map { String(localized: "until \($0)") } ?? ""
            ]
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
        let day = s.otherDay(now).map(weekday)
        if case .takes(_, _, _, let leave?)? = s.travel { return (
            day ?? String(localized: "leave"),
            SwissTime.clock(leave)
        ) }
        if case .takes(_, _, nil, nil)? = s.travel, day == nil { return (
            String(localized: "leave"),
            String(localized: "now")
        ) }
        if let start = start(s, now: now) { return (String(localized: "starts"), SwissTime.clock(start)) }
        return day.map { ($0, nil) }
    }

    /// All of it as VoiceOver says it: "Grindelwald, Ski area · 24 lifts, 1 h 45 min by train, Leave Sat 08:04".
    static func spoken(_ s: Suggestion, now: Date) -> String {
        var parts = [name(s)], day = s.otherDay(now).map(weekday)
        if let start = start(s, now: now) { parts.append(String(localized: "starts \(SwissTime.clock(start))")) }
        parts.append(facts(s, now: now))
        if case .takes(let minutes, _, let mode, let leave)? = s.travel {
            parts.append(way(minutes, by: mode))
            if let leave {
                parts
                    .append(
                        String(
                            localized: "Leave \([day, SwissTime.clock(leave)].compactMap(\.self).joined(separator: " "))"
                        )
                    )
                day = nil
            }
        } else if let way = way(s) { parts.append(way) }
        return (parts + [day ?? ""]).filter { !$0.isEmpty }.joined(separator: ", ")
    }

    // MARK: On a photo

    /// Over the name, what it is and when: "Skiing · today", "Museum · Saturday".
    static func kicker(_ s: Suggestion, now: Date) -> String {
        "\(what(s)) · \(when(s.day, now: now))"
    }

    static func what(_ s: Suggestion) -> String {
        switch s.why {
        case .event: String(localized: "Event")
        case .lifts: String(localized: "Skiing")
        case .trails: String(localized: "Mountain biking")
        case .hike: String(localized: "Hike")
        // ("Attraction" says nothing)
        case .visit(let kind, _, _), .check(let kind),
             .sight(let kind): englishKind(kind) == "Attraction" ? String(localized: "Day trip") : place(kind)
        }
    }

    /// The day it is for has gone by: "today" would be yesterday. One for tomorrow is good over midnight, and "today" then.
    /// - Parameter opened: when it was opened: the day of one that was for "today"
    static func isOver(_ s: Suggestion, opened: Date, now: Date) -> Bool {
        SwissTime.calendar.startOfDay(for: now) > SwissTime.calendar.startOfDay(for: s.day ?? opened)
    }

    /// "today", "tomorrow", "Saturday"
    static func when(_ day: Date?, now: Date) -> String {
        guard let day, !SwissTime.calendar.isDate(day, inSameDayAs: now) else { return String(localized: "today") }
        if let next = SwissTime.calendar.date(byAdding: .day, value: 1, to: now), SwissTime.calendar.isDate(
            day,
            inSameDayAs: next
        ) { return String(localized: "tomorrow") }
        var style = Date.FormatStyle(
            locale: AppText.locale,
            calendar: SwissTime.calendar,
            timeZone: SwissTime.calendar.timeZone
        )
        style = style.weekday(.wide)
        return day.formatted(style)
    }

    /// One line that makes one look forward: the photo's own, where there is one of that place and in the app's language, else what the data says.
    static func line(_ s: Suggestion, _ pick: ExplorePhotos.Pick?, data: ExploreData, now: Date) -> String {
        if let own = pick?.line?[AppText.language.code], !own.isEmpty { return own }
        switch s.why {
        case .event(let start, let end, let venue): return [
                start > now ? SwissTime.clock(start) : end
                    .map { String(localized: "until \(SwissTime.clock($0))") } ?? "",
                venue
            ].filter { !$0.isEmpty }.joined(separator: " · ")
        case .lifts(_, let all):
            let km = data.ski.first { $0.id == s.key }?.km ?? 0
            return [lifts(all, open: false), km > 0 ? String(localized: "\(String(km)) km of runs") : ""]
                .filter { !$0.isEmpty }.joined(separator: " · ")
        case .trails(let km, _): return String(localized: "\(String(km)) km of trails")
        case .hike(let minutes, _):
            let h = data.hikes.first { $0.id == s.key }
            return [
                String(localized: "\(Self.minutes(minutes)) on foot"),
                h.map { String(localized: "up to \(String($0.top)) m") } ?? ""
            ].filter { !$0.isEmpty }.joined(separator: " · ")
        case .visit, .check, .sight: return data.trips.first { $0.id == s.key }?.town ?? ""
        }
    }

    /// What one has to know of today besides: "13 lifts open", "until 17:00", "check the opening hours"; nil: nothing.
    static func note(_ s: Suggestion) -> String? {
        switch s.why {
        case .lifts(let open?, _): lifts(open, open: true)
        case .visit(_, let from, let until): from.map { String(localized: "opens \($0)") } ?? until
            .map { String(localized: "until \($0)") }
        case .check: String(localized: "check the opening hours")
        default: nil
        }
    }

    /// The promise: when to leave, and how long it takes. "Leave 13:01", "there in 1 h 26 min"; "8 min walk"; "38 km away" while nobody has said.
    static func promise(_ s: Suggestion, now: Date) -> (leave: String?, there: String)? {
        switch s.travel {
        case .takes(let minutes, _, _, let leave?)?: (
                String(localized: "Leave \(SwissTime.clock(leave))"),
                String(localized: "there in \(Self.minutes(minutes))")
            )
        case .takes(let minutes, _, nil, nil)?: (
                s.otherDay(now) == nil ? String(localized: "Leave now") : nil,
                way(minutes, by: nil)
            )
        case .none?: nil
        default: way(s).map { (nil, $0) }
        }
    }

    /// The promise's first line on a page of its own: "Leave 13:01", "Tomorrow, Leave 08:12"; without a time, how long it takes.
    static func headline(_ promise: (leave: String?, there: String), of s: Suggestion, now: Date) -> String {
        guard let leave = promise.leave else { return promise.there }
        guard let day = s.otherDay(now) else { return leave }
        let word = when(day, now: now)
        return "\(word.prefix(1).uppercased(with: AppText.locale))\(word.dropFirst()), \(leave)"
    }

    /// "Sat"
    private static func weekday(_ day: Date) -> String {
        var style = Date.FormatStyle(
            locale: AppText.locale,
            calendar: SwissTime.calendar,
            timeZone: SwissTime.calendar.timeZone
        )
        style = style.weekday(.abbreviated)
        return day.formatted(style)
    }

    /// Areas, sights and their opening hours are from there.
    static var attribution: String { String(localized: "Places © OpenStreetMap contributors") }

    /// Until when in the year the high ways are under snow, roughly; nil in summer.
    static func snow(_ now: Date) -> String? {
        guard let m = ExploreQuestion.season(now)?.snow else { return nil }
        return m >= 3000 ? nil :
            String(localized: "Above about \(String(m)) m there is usually snow on the ways at this time of the year.")
    }

    /// "850 m away", "12 km away": as the crow flies, while nobody has said how long it takes.
    static func away(_ km: Double) -> String {
        String(localized: "\(distance(km)) away")
    }
    static func distance(_ km: Double) -> String {
        km < 0.995 ? JourneyTimeline
            .distance(km * 1000) : km < 10 ?
            "\(km.formatted(.number.precision(.fractionLength(1)).locale(AppText.locale))) km" : "\(Int(km.rounded())) km"
    }

    /// "42 lifts open", "24 ski lifts". (Not "24 lifts": those are a station's, another word in most languages.)
    static func lifts(_ n: Int, open: Bool) -> String {
        if open { return n == 1 ? String(localized: "1 lift open") : String(localized: "\(String(n)) lifts open") }
        return n == 1 ? String(localized: "1 ski lift") : String(localized: "\(String(n)) ski lifts")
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
        let ways = sport == .ski ? String(localized: "\(String(a.km)) km of runs") :
            String(localized: "\(String(a.km)) km of trails")
        return [a.lifts > 0 ? lifts(a.lifts, open: false) : nil, a.km > 0 ? ways : nil].compactMap(\.self)
            .joined(separator: " · ")
    }

    /// A hike in its list: "3 h 15 min · 13 km · 100 m up".
    static func hike(_ h: ExploreData
        .Hike) -> String
    {
        "\(minutes(h.minutes)) · \(h.km) km · \(SportText.up(Double(h.up)))"
    }
}
