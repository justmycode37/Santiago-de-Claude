import Foundation

/// A stop's departure board (src/engine-departures.ts): the engine's departures, soonest first, each with its line as
/// the badges read it, the platform it leaves from and how late it is.
nonisolated struct BoardDeparture: Identifiable, Sendable {
    var id: String
    var api: Kante_V1_Departure
    /// Its line as the badges read it: "S7" → category S, number 7; a train without a line number by its train number.
    var line: ShownLine
    /// The platform or bay it leaves from ("7", "H"); nil at a stop that has none.
    var platform: String?
    /// The platform the timetable planned, where it leaves from another one.
    var plannedPlatform: String?
    /// The word for it: Platform, Bay, Pier.
    var noun: String

    /// When it is expected to leave.
    var date: Date { Date(kante: api.dep) }
    var cancelled: Bool { api.cancelled }
    /// Whole minutes late, rounded down so that the planned time plus the delay is the time shown; 0 without live data.
    var lateMinutes: Int {
        api.live && api.hasAimedDep ? max(0, Int(floor(Double(Int(api.dep) - Int(api.aimedDep)) / 60))) : 0
    }
    var headsign: String { api.headsign }
    var changedPlatform: Bool { plannedPlatform != nil }
    /// Runs every so many minutes rather than to a timetable.
    var headwayMin: Int? { api.hasHeadwayS && api.headwayS > 0 ? Int((Double(api.headwayS) / 60).rounded()) : nil }
}

nonisolated enum DepartureBoard {
    /// The engine's answer as a board, soonest first.
    static func board(_ res: Kante_V1_DeparturesResponse) -> [BoardDeparture] {
        let quays = Dictionary(res.quays.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return res.departures
            .sorted { $0.dep < $1.dep }
            .map { d in
                let cat = d.line.category, name = d.line.name
                // "S7" → S + 7 and "IC1" → IC + 1; a train without a line number goes by its train number ("IC 1345").
                // Bus and tram lines keep their name ("101", "M80").
                let road = d.line.mode == .bus || d.line.mode == .tram
                let rest = !road && !cat.isEmpty && name.uppercased().hasPrefix(cat.uppercased())
                    ? String(name.dropFirst(cat.count)).trimmingCharacters(in: .whitespaces) : name
                let number = !rest.isEmpty ? rest : (road ? "" : (d.hasNumber ? d.number : ""))
                let line = ShownLine(category: cat, number: number, operator: d.line.operator, to: d.headsign)
                let quay = quays[d.quayID]
                var platform: String?
                if let q = quay, !q.label.isEmpty, q.precision != .station { platform = q.label + (q.hasSectors ? q.sectors : "") }
                let word: String
                switch d.line.mode {
                case .boat: word = "Pier"
                case .bus, .tram, .metro, .onDemand: word = "Bay"
                default: word = "Platform"
                }
                return BoardDeparture(id: "\(d.tripID)|\(d.serviceDate)|\(d.seq)", api: d, line: line, platform: platform,
                                      plannedPlatform: d.hasPlannedLabel && !d.plannedLabel.isEmpty ? d.plannedLabel : nil, noun: word)
            }
    }

    /// The platforms the board has, in order of first departure.
    static func platforms(_ board: [BoardDeparture]) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for d in board { if let p = d.platform, seen.insert(p).inserted { out.append(p) } }
        return out
    }

    /// "now", "3 min", "1 h 05 min": how long until it leaves, by `now`.
    static func countdown(_ date: Date, now: Date) -> String {
        let s = Int(date.timeIntervalSince(now).rounded(.down))
        if s < 45 && s > -60 { return "now" }
        if s < 0 { return "left" }
        let m = Int((Double(s) / 60).rounded())
        return m < 60 ? "\(m) min" : SwissTime.shortDuration(m * 60)
    }
}
