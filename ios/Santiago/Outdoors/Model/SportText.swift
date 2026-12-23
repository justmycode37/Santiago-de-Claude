import Foundation

/// The words both add-ons use: of lifts, runs, trails, places and ways (src/extensions/sport-area.ts, ski/index.ts, mtb/index.ts).
nonisolated extension Sport {
    /// "Ski here", "Ride down to …".
    var verb: String { self == .ski ? "Ski" : "Ride" }
    /// "Ski route", "Bike route".
    var routeTitle: String { self == .ski ? "Ski route" : "Bike route" }
    var byMode: String { self == .ski ? "on skis" : "by bike" }
    /// "a ski area".
    var noun: String { self == .ski ? "ski" : "bike" }
    /// SF Symbol.
    var symbol: String { self == .ski ? "figure.skiing.downhill" : "figure.outdoor.cycle" }
    private var somewhere: String { self == .ski ? "a restaurant" : "a place" }
    private var onSpot: String { self == .ski ? "on the slopes" : "near a trail" }

    /// What a lift is called without a name of its own.
    func liftName(_ kind: String) -> String {
        switch kind {
        case "chair_lift": return "Chair lift"
        case "gondola", "mixed_lift": return "Gondola"
        case "cable_car": return "Cable car"
        case "funicular": return "Funicular"
        default: return self == .ski ? skiLiftName(kind) : "Lift"
        }
    }

    private func skiLiftName(_ kind: String) -> String {
        switch kind {
        case "drag_lift", "j-bar": return "Drag lift"
        case "t-bar": return "T-bar"
        case "platter": return "Button lift"
        case "rope_tow": return "Rope tow"
        case "magic_carpet": return "Magic carpet"
        default: return "Lift"
        }
    }

    func placeName(_ kind: String) -> String {
        switch kind {
        case "restaurant": return "Restaurant"
        case "cafe": return "Café"
        case "bar", "pub": return "Bar"
        case _ where self == .ski: return "Snack bar"
        case "fast_food": return "Snack bar"
        case "alpine_hut": return "Mountain hut"
        case "bicycle": return "Bike shop"
        case "bicycle_rental": return "Bike rental"
        case "bicycle_repair_station": return "Repair station"
        default: return "Place"
        }
    }

    /// "Red run", "S2 trail".
    func wayName(_ grade: Int?) -> String {
        guard let grade else { return self == .ski ? "Run" : "Trail" }
        guard self == .ski else { return "S\(grade) trail" }
        switch SkiGrade(rawValue: grade) {
        case .novice: return "Beginners’ run"
        case .easy: return "Blue run"
        case .intermediate: return "Red run"
        case .advanced, .expert: return "Black run"
        case .freeride: return "Ski route"
        case nil: return "Run"
        }
    }

    /// The hardest a way takes: "With red", "Up to S2".
    func hardestName(_ grade: Int) -> String {
        guard self == .ski else { return "Up to S\(grade)" }
        switch SkiGrade(rawValue: grade) {
        case .intermediate: return "With red"
        case .advanced: return "With black"
        case .expert: return "With expert runs"
        case .freeride: return "With ski routes"
        default: return "Blue runs"
        }
    }

    // MARK: Messages

    var notInAnArea: String { "That place is not in a \(noun) area." }
    var areaNotLoaded: String { "The \(noun) area could not be loaded. Check your connection." }
    var noStart: String { "No start for it \(onSpot)." }

    /// You are outside the area, or your position is not known: how to start.
    func howToStart(area: String?) -> String {
        area.map { "You are not in \($0). Tap a lift or \(somewhere) there and choose Start, or hold a spot \(self == .ski ? "on its slopes" : "near its trails")." }
            ?? "Turn on your location, or tap a lift or \(somewhere) and choose Start, or hold a spot \(onSpot)."
    }

    /// `picked`: the start is one you picked, not your position.
    func noWay(from: String, picked: Bool) -> String {
        "No way there \(byMode) from \(from)." + (self == .mtb && picked ? " Close this to ride from where you are." : "")
    }

    /// The same, within a journey.
    func noWayOnTrip(from: String, liftStates: Bool) -> String {
        self == .ski ? "No runs\(liftStates ? " or open lifts" : "") lead there from \(from)." : "No trails lead there from \(from)."
    }

    /// Once a start is picked and no end yet.
    func startPicked(_ title: String) -> String {
        "Start: \(title). " + (self == .ski ? "Now tap a restaurant or a lift, or hold a spot on the slopes." : "Now tap a place or a lift, or hold a spot near a trail.")
    }

    func welcome(_ area: String) -> String { "\(area): \(self == .ski ? "runs" : "bike trails") and lifts are on the map." }
}

nonisolated enum SportText {
    /// "12 min", "1 h 5 min".
    static func minutes(_ s: Double) -> String {
        let m = max(1, Int((s / 60).rounded()))
        return m < 60 ? "\(m) min" : "\(m / 60) h \(m % 60) min"
    }

    /// "350 m", "4.2 km".
    static func distance(_ m: Double) -> String {
        m < 950 ? "\(Int((m / 50).rounded()) * 50) m" : String(format: "%.1f km", m / 1000)
    }

    /// The top of a lift, as a start: "Furi, top", "Chair lift, top".
    static func liftTop(_ l: SportLift, _ sport: Sport) -> String { "\(l.name ?? sport.liftName(l.kind)), top" }

    /// "With red · 2 lifts", "By lift", "On foot".
    static func label(_ r: SportRoute, _ sport: Sport) -> String {
        guard r.usesWays else { return r.liftCount > 0 ? "By lift" : "On foot" }
        return sport.hardestName(r.hardest) + (r.liftCount > 0 ? " · \(lifts(r.liftCount))" : "")
    }

    /// A bike route in figures: "4.2 km · 350 m up · 120 m down · hardest S2 · 1 lift".
    static func summary(_ r: SportRoute) -> String {
        ([distance(r.metres), "\(Int(r.up.rounded())) m up", "\(Int(r.down.rounded())) m down"] + (r.usesWays ? ["hardest S\(r.hardest)"] : [])
            + (r.liftCount > 0 ? [lifts(r.liftCount)] : [])).joined(separator: " · ")
    }

    private static func lifts(_ n: Int) -> String { "\(n) lift\(n > 1 ? "s" : "")" }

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
            case .walk: what = "On foot"
            case .lift: what = sport.liftName(l.liftKind ?? "")
            case .way: what = sport.wayName(l.grade)
            }
            let climb = sport == .mtb && l.kind == .way && l.up >= 10 ? "↑\(Int(l.up.rounded())) m · " : ""
            return Step(id: i, kind: l.kind, grade: l.grade, title: l.name.isEmpty ? what : l.name, what: what, detail: climb + minutes(l.seconds))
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

    static func presets(_ sport: Sport) -> [SportPace] {
        sport == .ski ? [SportPace(name: "Relaxed", kmh: 15), SportPace(name: "Steady", kmh: 25), SportPace(name: "Fast", kmh: 40)]
            : [SportPace(name: "Relaxed", kmh: 12, climb: 400), SportPace(name: "Steady", kmh: 16, climb: 600), SportPace(name: "Fast", kmh: 22, climb: 900)]
    }

    static func standard(_ sport: Sport) -> SportPace { presets(sport)[1] }

    /// The pace measured: "Mine".
    static func measured(_ h: SportHistory) -> SportPace? {
        h.kmh.map { SportPace(name: "Mine", kmh: $0, climb: h.sport == .ski ? 0 : h.climb(at: $0) ?? ($0 * 37.5 / 50 + 0.5).rounded(.down) * 50) }
    }

    /// "Steady, 16 km/h on the flat, 600 m an hour up", "Mine, 31 km/h measured".
    func label(_ sport: Sport) -> String {
        let mine = name == "Mine", speed = Int(kmh)
        guard sport == .mtb else { return "\(name), \(speed) km/h\(mine ? " measured" : "")" }
        return "\(name), \(speed) km/h on the flat, \(Int(climb)) m an hour up\(mine ? ", measured" : "")"
    }

    /// In the settings, once enough was measured.
    func note(_ sport: Sport) -> String {
        sport == .ski ? "Your pace: \(Int(kmh)) km/h on a blue run. Pick “Mine” under a ski route to use it."
            : "Your pace: \(Int(kmh)) km/h on the flat, \(Int(climb)) m an hour up. Pick “Mine” under a bike route to use it."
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
        func speed(_ t: SportTally) -> Cell { Cell(main: "\(Int((t.m / t.s * 3.6).rounded())) km/h", small: "top \(Int(t.top.rounded()))") }
        func climb(_ t: SportTally) -> Cell { Cell(main: "\(Int((t.dz / t.s * 3600).rounded())) m/h", small: "\(Int(t.dz.rounded())) m up") }
        func sum(_ d: SportHistory.Day, _ keys: [String]) -> SportTally? {
            let t = keys.compactMap { d[$0] }
            return t.isEmpty ? nil : t.dropFirst().reduce(t[0]) { SportTally(s: $0.s + $1.s, m: $0.m + $1.m, dz: $0.dz + $1.dz, top: max($0.top, $1.top)) }
        }
        rows = []
        func add(_ name: String, _ grade: Int?, _ keys: [String], _ cell: (SportTally) -> Cell) {
            if let a = sum(all, keys) { rows.append(Row(name: name, grade: grade, lastDay: sum(day, keys).map(cell), all: cell(a))) }
        }
        if h.sport == .ski {
            // Runs of one name are one row: both black ones.
            for (name, grades) in [("Beginners’ run", [SkiGrade.novice]), ("Blue run", [.easy]), ("Red run", [.intermediate]), ("Black run", [.advanced, .expert]), ("Ski route", [.freeride])] {
                add(name, grades.first { all[$0.word] != nil }?.rawValue, grades.map(\.word), speed)
            }
        } else {
            for d in BikeRouter.grades { add("S\(d)", d, ["down\(d)"], speed) }
            add("Climbing", nil, BikeRouter.grades.map { "up\($0)" }, climb)
        }
    }
}
