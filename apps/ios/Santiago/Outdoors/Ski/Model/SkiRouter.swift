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

/// The quickest way on skis through one area, down its runs and up its lifts (apps/web/src/extensions/ski/route.ts).
nonisolated enum SkiRouter {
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
        SportGraph.paths(area, from: from, to: to, levels: [prefs.max.rawValue], kmh: prefs.kmh,
                         noDown: prefs.skisDown, waits: prefs.waits).first.map { build(area, $0) }
    }

    private static func build(_ area: SportArea, _ found: SportGraph.Path) -> SportRoute {
        var hardest = SkiGrade.easy.rawValue
        let legs = SportGraph.legs(found, lifts: area.lifts) { e, path in
            if e.f < 0 { return SportLeg(kind: .walk, name: "", metres: e.m, seconds: e.s, path: path) }
            if e.f < area.lifts.count {
                let l = area.lifts[e.f]
                return SportLeg(
                    kind: .lift,
                    name: l.name ?? "",
                    liftKind: l.kind,
                    metres: e.m,
                    seconds: e.s,
                    path: path
                )
            }
            let w = area.ways[e.f - area.lifts.count]
            hardest = max(hardest, grade(w).rawValue)
            return SportLeg(kind: .way, name: w.label, grade: w.grade, metres: e.m, seconds: e.s, path: path)
        }
        return SportRoute(
            seconds: found.seconds,
            metres: legs.reduce(0) { $0 + $1.metres },
            legs: legs,
            hardest: hardest
        )
    }

    /// The quickest way for each difficulty, easiest first, and only those worth it (`SportGraph.options`).
    static func options(
        _ area: SportArea,
        from: SportPoint,
        to: SportPoint,
        kmh: Double,
        waits: [Double]? = nil,
        skisDown: Bool = false
    ) -> [SportRoute] {
        let paths = SportGraph.paths(area, from: from, to: to, levels: [1, 2, 3, 4, 5],
                                     kmh: kmh, noDown: skisDown, waits: waits)
        return SportGraph.options(paths.map { build(area, $0) }, ski: true)
    }

    /// The time from each of `froms` to one place (s), `.infinity` without a way.
    static func times(_ area: SportArea, from froms: [SportPoint], to: SportPoint, _ prefs: SkiPrefs) -> [Double] {
        SportGraph.times(area, starts: froms, to: to, prefs)
    }

    /// The tops of the lifts that bring you up from a valley, from which `to` is quickest on skis: the quickest first, at most n.
    static func stations(_ area: SportArea, to: SportPoint, _ prefs: SkiPrefs, max n: Int = 3) -> [(
        point: SportPoint,
        seconds: Double
    )] {
        SportGraph.skiStations(area, to: to, prefs, max: n)
    }

    /// How much of an area a start gets to.
    struct Reach: Hashable, Sendable, Decodable {
        /// Its runs, on skis and lifts.
        var km = 0.0
        /// Those skied from there with no lift (from a valley: about none).
        var downKm = 0.0
    }

    static func reach(_ area: SportArea, from froms: [SportPoint], _ prefs: SkiPrefs = SkiPrefs()) -> [Reach] {
        SportGraph.reach(area, starts: froms, prefs)
    }
}
