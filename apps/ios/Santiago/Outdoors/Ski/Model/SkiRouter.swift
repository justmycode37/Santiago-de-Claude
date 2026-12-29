import Foundation

/// What a way on skis counts with.
nonisolated struct SkiPrefs: Hashable, Sendable {
    /// Your speed on an easy run.
    var kmh = 25.0
    /// The hardest runs it takes.
    var max = SkiGrade.advanced
    /// The wait at every lift of the area (s), `.infinity` for a closed one; nil: 2 minutes at each.
    var waits: [Double]?
    /// Only on skis: no lift down.
    var skisDown = false
}

/// The quickest way on skis through one area, down its runs and up its lifts (kante-rules).
nonisolated enum SkiRouter {
    /// The usual wait at a lift (s).
    static let usualWait = 120.0

    /// How hard a run counts: as mapped, else easy for one skied both ways and intermediate for the others.
    static func grade(_ w: SportWay) -> SkiGrade {
        w.grade
            .flatMap(SkiGrade.init(rawValue:)) ?? (w.twoWay ? .easy : .intermediate)
    }
    static func takes(_ w: SportWay, _ max: SkiGrade) -> Bool {
        grade(w).rawValue <= max.rawValue
    }

    static func route(_ area: SportArea, from: SportPoint, to: SportPoint,
                      _ prefs: SkiPrefs = SkiPrefs()) -> SportRoute?
    {
        SportGraph.route(area, .init(area, from: from, to: to, ski: prefs))
    }

    static func options(
        _ area: SportArea,
        from: SportPoint,
        to: SportPoint,
        kmh: Double,
        waits: [Double]? = nil,
        skisDown: Bool = false
    ) -> [SportRoute] {
        let prefs = SkiPrefs(kmh: kmh, waits: waits, skisDown: skisDown)
        return SportGraph.options(area, .init(area, from: from, to: to, ski: prefs))
    }

    /// The time from each of `froms` to one place (s), `.infinity` without a way.
    static func times(_ area: SportArea, from froms: [SportPoint], to: SportPoint, _ prefs: SkiPrefs) -> [Double] {
        let plan = SportGraph.Plan(area, to: to, starts: froms, ski: prefs)
        let times = Rules.ask("sport", ["times": plan], as: [Double?].self)
        return times?.map { $0 ?? .infinity } ?? Array(repeating: .infinity, count: froms.count)
    }

    /// The tops of the lifts that bring you up from a valley, from which `to` is quickest on skis: the quickest first, at most n.
    static func stations(_ area: SportArea, to: SportPoint, _ prefs: SkiPrefs, max n: Int = 3) -> [(
        point: SportPoint,
        seconds: Double
    )] {
        let tops = area.lifts.enumerated().filter { f, l in
            l.ridesDown && !l.isOutOfService && prefs.waits.flatMap { f < $0.count ? $0[f] : nil } != .infinity
        }.map(\.element.top)
        struct Station: Decodable { let i: Int, s: Double }
        let plan = SportGraph.Plan(area, to: to, starts: tops, ski: prefs)
        let order = Rules.ask("sport", ["skiStations": plan], as: [Station].self) ?? []
        return order.prefix(max(0, n)).map { (point: tops[$0.i], seconds: $0.s) }
    }

    /// How much of an area a start gets to.
    struct Reach: Hashable, Sendable, Decodable {
        /// Its runs, on skis and lifts.
        var km = 0.0
        /// Those skied from there with no lift (from a valley: about none).
        var downKm = 0.0
    }

    static func reach(_ area: SportArea, from froms: [SportPoint], _ prefs: SkiPrefs = SkiPrefs()) -> [Reach] {
        let plan = SportGraph.Plan(area, starts: froms, ski: prefs)
        return Rules.ask("sport", ["reach": plan]) ?? Array(repeating: Reach(), count: froms.count)
    }
}
