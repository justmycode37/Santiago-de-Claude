import Foundation

/// The words both add-ons use: of lifts, runs, trails, places and ways (apps/web/src/extensions/sport-area.ts, ski/index.ts, mtb/index.ts).
nonisolated extension Sport {
    /// "Ski route", "Bike route".
    var routeTitle: String { self == .ski ? String(localized: "Ski route") : String(localized: "Bike route") }
    var areaTitle: String { self == .ski ? String(localized: "Ski area") : String(localized: "Mountain bike area") }
    /// SF Symbol.
    var symbol: String { self == .ski ? "figure.skiing.downhill" : "figure.outdoor.cycle" }

    /// What a lift is called without a name of its own.
    func liftName(_ kind: String) -> String {
        switch kind {
        case "chair_lift": return String(localized: "Chair lift")
        case "gondola", "mixed_lift": return String(localized: "Gondola")
        case "cable_car": return String(localized: "Cable car")
        case "funicular": return String(localized: "Funicular")
        default: return self == .ski ? skiLiftName(kind) : String(localized: "Mountain lift")
        }
    }

    private func skiLiftName(_ kind: String) -> String {
        switch kind {
        case "drag_lift", "j-bar": return String(localized: "Drag lift")
        case "t-bar": return String(localized: "T-bar")
        case "platter": return String(localized: "Button lift")
        case "rope_tow": return String(localized: "Rope tow")
        case "magic_carpet": return String(localized: "Magic carpet")
        default: return String(localized: "Ski lift")
        }
    }

    func placeName(_ kind: String) -> String {
        switch kind {
        case "restaurant": return String(localized: "Restaurant")
        case "cafe": return String(localized: "Café")
        case "bar", "pub": return String(localized: "Bar")
        case _ where self == .ski: return String(localized: "Snack bar")
        case "fast_food": return String(localized: "Snack bar")
        case "alpine_hut": return String(localized: "Mountain hut")
        case "bicycle": return String(localized: "Bike shop")
        case "bicycle_rental": return String(localized: "Bike rental")
        case "bicycle_repair_station": return String(localized: "Repair station")
        default: return String(localized: "Place")
        }
    }

    /// "Red run", "S2 trail".
    func wayName(_ grade: Int?) -> String {
        guard let grade else { return self == .ski ? String(localized: "Run") : String(localized: "Trail") }
        guard self == .ski else { return String(localized: "S\(grade) trail") }
        switch SkiGrade(rawValue: grade) {
        case .novice: return String(localized: "Beginners’ run")
        case .easy: return String(localized: "Blue run")
        case .intermediate: return String(localized: "Red run")
        case .advanced, .expert: return String(localized: "Black run")
        case .freeride: return String(localized: "Ski route")
        case nil: return String(localized: "Run")
        }
    }

    /// The hardest a way takes: "With red", "Up to S2".
    func hardestName(_ grade: Int) -> String {
        guard self == .ski else { return String(localized: "Up to S\(grade)") }
        switch SkiGrade(rawValue: grade) {
        case .intermediate: return String(localized: "With red")
        case .advanced: return String(localized: "With black")
        case .expert: return String(localized: "With expert runs")
        case .freeride: return String(localized: "With ski routes")
        default: return String(localized: "Blue runs")
        }
    }

    // MARK: Messages

    var notInAnArea: String {
        self == .ski ? String(localized: "That place is not in a ski area.") :
            String(localized: "That place is not in a bike area.")
    }
    var areaNotLoaded: String {
        self == .ski ? String(localized: "The ski area could not be loaded. Check your connection.") :
            String(localized: "The bike area could not be loaded. Check your connection.")
    }
    var noStart: String {
        self == .ski ? String(localized: "No start for it on the slopes.") :
            String(localized: "No start for it near a trail.")
    }

    /// You are outside the area, or your position is not known: how to start.
    func howToStart(area: String?) -> String {
        switch (self, area) {
        case (.ski,
              let area?): return String(
                localized: "You are not in \(area). Tap a lift or a restaurant there and choose Start, or hold a spot on its slopes."
            )
        case (.ski,
              nil): return String(
                localized: "Turn on your location, or tap a lift or a restaurant and choose Start, or hold a spot on the slopes."
            )
        case (.mtb,
              let area?): return String(
                localized: "You are not in \(area). Tap a lift or a place there and choose Start, or hold a spot near its trails."
            )
        case (.mtb,
              nil): return String(
                localized: "Turn on your location, or tap a lift or a place and choose Start, or hold a spot near a trail."
            )
        }
    }

    /// `picked`: the start is one you picked, not your position.
    func noWay(from: String, picked: Bool) -> String {
        guard self == .mtb else { return String(localized: "No way there on skis from \(from).") }
        return picked ? String(localized: "No way there by bike from \(from). Close this to ride from where you are.") :
            String(localized: "No way there by bike from \(from).")
    }

    /// The same, within a journey.
    func noWayOnTrip(from: String, liftStates: Bool) -> String {
        guard self == .ski else { return String(localized: "No trails lead there from \(from).") }
        return liftStates ? String(localized: "No runs or open lifts lead there from \(from).") :
            String(localized: "No runs lead there from \(from).")
    }

    /// Once a start is picked and no end yet.
    func startPicked(_ title: String) -> String {
        self == .ski ?
            String(localized: "Start: \(title). Now tap a restaurant or a lift, or hold a spot on the slopes.")
            : String(localized: "Start: \(title). Now tap a place or a lift, or hold a spot near a trail.")
    }

    func welcome(_ area: String) -> String {
        self == .ski ? String(localized: "\(area): runs and lifts are on the map.") :
            String(localized: "\(area): bike trails and lifts are on the map.")
    }

    // MARK: Within a journey

    func downTo(_ place: String) -> String {
        self == .ski ? String(localized: "Ski down to \(place)") :
            String(localized: "Ride down to \(place)")
    }
    func to(_ place: String) -> String {
        self == .ski ? String(localized: "Ski to \(place)") :
            String(localized: "Ride to \(place)")
    }
    func thereFrom(_ place: String) -> String {
        self == .ski ? String(localized: "Ski there from \(place)") :
            String(localized: "Ride there from \(place)")
    }
    func aboutThen(_ time: String) -> String {
        self == .ski ? String(localized: "About \(time) on skis, then ") :
            String(localized: "About \(time) by bike, then ")
    }
    func thenAbout(_ time: String) -> String {
        self == .ski ? String(localized: ", then about \(time) on skis") :
            String(localized: ", then about \(time) by bike")
    }
    var noWayNow: String {
        self == .ski ? String(localized: "No way on skis right now") : String(localized: "No way by bike right now")
    }
}

nonisolated enum SportText {
    /// "12 min", "1 h 05 min".
    static func minutes(_ s: Double) -> String {
        SwissTime.shortDuration(max(60, Int(s.rounded())))
    }

    /// "350 m", "4.2 km".
    static func distance(_ m: Double) -> String {
        m < 950 ? "\(Int((m / 50).rounded()) * 50) m" : String(format: "%.1f km", m / 1000)
    }

    /// The top of a lift, as a start: "Furi, top", "Chair lift, top".
    static func liftTop(_ l: SportLift,
                        _ sport: Sport) -> String
    {
        String(localized: "\(l.name ?? sport.liftName(l.kind)), top")
    }

    /// "With red · 2 lifts", "By lift", "On foot".
    static func label(_ r: SportRoute, _ sport: Sport) -> String {
        guard r.usesWays else { return r.liftCount > 0 ? String(localized: "By lift") : String(localized: "On foot") }
        return sport.hardestName(r.hardest) + (r.liftCount > 0 ? " · \(lifts(r.liftCount))" : "")
    }

    /// A bike route in figures: "4.2 km · 350 m up · 120 m down · hardest S2 · 1 lift".
    static func summary(_ r: SportRoute) -> String {
        ([distance(r.metres), up(r.up), String(localized: "\(String(Int(r.down.rounded()))) m down")] +
            (r.usesWays ? [String(localized: "hardest S\(r.hardest)")] : [])
            + (r.liftCount > 0 ? [lifts(r.liftCount)] : [])).joined(separator: " · ")
    }

    /// "350 m up"
    static func up(_ m: Double) -> String {
        String(localized: "\(String(Int(m.rounded()))) m up")
    }

    /// (not "lifts": those are a station's, another word in most languages)
    private static func lifts(_ n: Int) -> String {
        n == 1 ? String(localized: "1 mountain lift") :
            String(localized: "\(String(n)) mountain lifts")
    }

    /// When a ski area's lifts run, for its card.
    static func season(_ now: Date) -> String {
        guard SportTrip.isSkiSeason(now)
        else { return String(localized: "The ski season is usually from December to April.") }
        return SportTrip
            .areLiftHours(now) ? String(localized: "Lifts usually run until 16:30.") :
            String(localized: "Lifts are usually closed now. They run from 08:30 to 16:30.")
    }

    /// "12.3 km" of a hike.
    static func hikeKm(_ km: Double) -> String {
        String(format: "%.1f km", km)
    }

    /// A step of the way, as listed.
    struct Step: Identifiable, Hashable, Sendable {
        /// Its place in the route's `legs`.
        var id: Int
        var kind: SportLeg.Kind
        var grade: Int?
        /// The run's or lift's name, else what it is.
        var title: String
        /// "Red run", "Gondola", "On foot".
        var what: String
        /// "4 min", "↑120 m · 5 min".
        var detail: String
    }

    /// The steps, without walks of under 100 m.
    static func steps(_ r: SportRoute, _ sport: Sport) -> [Step] {
        r.legs.enumerated().compactMap { i, l in
            if l.kind == .walk, l.metres < 100 { return nil }
            let what: String
            switch l.kind {
            case .walk: what = String(localized: "On foot")
            case .lift: what = sport.liftName(l.liftKind ?? "")
            case .way: what = sport.wayName(l.grade)
            }
            let climb = sport == .mtb && l.kind == .way && l.up >= 10 ? "↑\(Int(l.up.rounded())) m · " : ""
            return Step(
                id: i,
                kind: l.kind,
                grade: l.grade,
                title: l.name.isEmpty ? what : l.name,
                what: what,
                detail: climb + minutes(l.seconds)
            )
        }
    }
}

/// How fast you ski or ride: a pace to choose, or the one measured.
nonisolated struct SportPace: Hashable, Sendable, Identifiable {
    var name: String
    var kmh: Double
    /// Bikes: metres climbed in an hour.
    var climb = 0.0
    var id: String { name }
    /// "Steady", in the app's language.
    var shownName: String {
        switch name {
        case "Relaxed": return String(localized: "Relaxed")
        case "Steady": return String(localized: "Steady")
        case "Fast": return String(localized: "Fast")
        default: return String(localized: "Mine")
        }
    }

    static func presets(_ sport: Sport) -> [SportPace] {
        sport == .ski ? [
            SportPace(name: "Relaxed", kmh: 15),
            SportPace(name: "Steady", kmh: 25),
            SportPace(name: "Fast", kmh: 40)
        ]
            : [
                SportPace(name: "Relaxed", kmh: 12, climb: 400),
                SportPace(name: "Steady", kmh: 16, climb: 600),
                SportPace(name: "Fast", kmh: 22, climb: 900)
            ]
    }

    static func standard(_ sport: Sport) -> SportPace {
        presets(sport)[1]
    }

    /// The pace measured: "Mine".
    static func measured(_ h: SportHistory) -> SportPace? {
        h.kmh.map { SportPace(
            name: "Mine",
            kmh: $0,
            climb: h.sport == .ski ? 0 : h.climb(at: $0) ?? ($0 * 37.5 / 50 + 0.5).rounded(.down) * 50
        ) }
    }

    /// "Steady, 16 km/h on the flat, 600 m an hour up", "Mine, 31 km/h measured".
    func label(_ sport: Sport) -> String {
        let mine = name == "Mine", speed = Int(kmh)
        guard sport == .mtb
        else {
            return mine ? String(localized: "\(shownName), \(speed) km/h measured") : "\(shownName), \(speed) km/h"
        }
        return mine ?
            String(localized: "\(shownName), \(speed) km/h on the flat, \(String(Int(climb))) m an hour up, measured")
            : String(localized: "\(shownName), \(speed) km/h on the flat, \(String(Int(climb))) m an hour up")
    }

    /// In the settings, once enough was measured.
    func note(_ sport: Sport) -> String {
        sport == .ski ?
            String(localized: "Your pace: \(Int(kmh)) km/h on a blue run. Pick “Mine” under a ski route to use it.")
            :
            String(
                localized: "Your pace: \(Int(kmh)) km/h on the flat, \(String(Int(climb))) m an hour up. Pick “Mine” under a bike route to use it."
            )
    }
}

/// The table of what was measured: by kind of run or trail, on the last day and in all.
nonisolated struct SportStats: Hashable, Sendable {
    struct Cell: Hashable, Sendable { var main: String, small: String }
    struct Row: Hashable, Sendable, Identifiable {
        var id: String { name }
        var name: String
        /// nil: climbing.
        var grade: Int?
        var lastDay: Cell?
        var all: Cell
    }
    /// "2026-12-12"
    var lastDay: String
    /// Noon of that day.
    var date: Date? { try? Date("\(lastDay)T11:00:00Z", strategy: .iso8601) }
    var rows: [Row]

    init?(_ h: SportHistory) {
        guard let last = h.lastDay else { return nil }
        lastDay = last
        let all = h.tally(), day = h.tally([last])
        func speed(_ t: SportTally) -> Cell {
            Cell(
                main: "\(Int((t.m / t.s * 3.6).rounded())) km/h",
                small: String(localized: "top \(Int(t.top.rounded()))")
            )
        }
        func climb(_ t: SportTally) -> Cell {
            Cell(
                main: "\(Int((t.dz / t.s * 3600).rounded())) m/h",
                small: SportText.up(t.dz)
            )
        }
        func sum(_ d: SportHistory.Day, _ keys: [String]) -> SportTally? {
            let t = keys.compactMap { d[$0] }
            return t.isEmpty ? nil : t.dropFirst().reduce(t[0]) { SportTally(
                s: $0.s + $1.s,
                m: $0.m + $1.m,
                dz: $0.dz + $1.dz,
                top: max($0.top, $1.top)
            ) }
        }
        rows = []
        func add(_ name: String, _ grade: Int?, _ keys: [String], _ cell: (SportTally) -> Cell) {
            if let a = sum(all, keys) { rows.append(Row(
                name: name,
                grade: grade,
                lastDay: sum(day, keys).map(cell),
                all: cell(a)
            )) }
        }
        if h.sport == .ski {
            // Runs of one name are one row: both black ones.
            for (name, grades) in [
                (String(localized: "Beginners’ run"), [SkiGrade.novice]),
                (String(localized: "Blue run"), [.easy]),
                (String(localized: "Red run"), [.intermediate]),
                (String(localized: "Black run"), [.advanced, .expert]),
                (String(localized: "Ski route"), [.freeride])
            ] {
                add(name, grades.first { all[$0.word] != nil }?.rawValue, grades.map(\.word), speed)
            }
        } else {
            for d in BikeRouter.grades { add("S\(d)", d, ["down\(d)"], speed) }
            add(String(localized: "Climbing"), nil, BikeRouter.grades.map { "up\($0)" }, climb)
        }
    }
}
