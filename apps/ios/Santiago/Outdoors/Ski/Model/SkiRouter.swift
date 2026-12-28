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

    private struct Graph {
        /// The place of every node: the runs' and lifts' points, the start, the end, then the points again as reached on foot.
        var points: [SportPoint]
        var out: [[SportEdge]]
        var S: Int, T: Int
        var grid: SportGrid
    }

    private struct LiftEnd: Hashable { var name: String?, kind: String, at: SportPoint }

    private static func graph(_ area: SportArea, to: SportPoint, _ prefs: SkiPrefs) -> Graph {
        var v = SportVertices(), out: [[SportEdge]] = []
        func vertex(_ p: SportPoint, _ f: Int) -> Int {
            let i = v.vertex(p, on: f)
            if i == out.count { out.append([]) }
            return i
        }
        let goneOn = Set(area.lifts.filter(\.goesOn).map { LiftEnd(name: $0.name, kind: $0.kind, at: $0.bottom) })
        for (f, l) in area.lifts.enumerated() {
            let wait = prefs.waits.flatMap { f < $0.count ? $0[f] : nil } ?? usualWait
            if wait == .infinity || l.isOutOfService { continue }
            let a = vertex(l.bottom, f), b = vertex(l.top, f), m = SportGeo.lengthM(l.path),
                ride = l.rideSeconds(length: m)
            out[a].append(SportEdge(to: b, s: ride + (l.goesOn ? 0 : wait), m: m, f: f, path: .lift(reversed: false)))
            if l.ridesDown, !prefs.skisDown {
                let on = goneOn.contains(LiftEnd(name: l.name, kind: l.kind, at: l.top))
                out[b].append(SportEdge(to: a, s: ride + (on ? 0 : wait), m: m, f: f, path: .lift(reversed: true)))
            }
        }
        for (j, w) in area.ways.enumerated() where takes(w, prefs.max) {
            let f = area.lifts.count + j, ms = prefs.kmh / 3.6 * grade(w).pace
            for i in 1 ..< w.path.count {
                let a = vertex(w.path[i - 1], f), b = vertex(w.path[i], f), m = SportGeo.distM(w.path[i - 1], w.path[i])
                out[a].append(SportEdge(to: b, s: m / ms, m: m, f: f, path: .line))
                if w.twoWay { out[b].append(SportEdge(to: a, s: m / ms, m: m, f: f, path: .line)) }
            }
        }
        let n = v.points.count, T = n + 1, foot = n + 2, grid = SportGrid(v.points)
        SportGraph.addWalks(v, grid, into: &out, foot: foot) { _, j, m in walk(j, m) }
        out += [[], []]
        grid.near(to, SportGeo.reachM) { i, m in out[i].append(walk(T, m)) }
        for i in 0 ..< n { out.append(out[i].filter { $0.f >= 0 || $0.to == T }) }
        return Graph(points: v.points + [to, to] + v.points, out: out, S: n, T: T, grid: grid)
    }

    /// On foot, a metre a second.
    private static func walk(_ to: Int, _ m: Double) -> SportEdge {
        SportEdge(to: to, s: m, m: m, f: -1, path: .line)
    }

    static func route(_ area: SportArea, from: SportPoint, to: SportPoint,
                      _ prefs: SkiPrefs = SkiPrefs()) -> SportRoute?
    {
        var g = graph(area, to: to, prefs)
        g.points[g.S] = from
        g.grid.near(from, SportGeo.reachM) { i, m in g.out[g.S].append(walk(i, m)) }
        let direct = SportGeo.distM(from, to)
        if direct <= SportGeo.reachM { g.out[g.S].append(walk(g.T, direct)) }
        if g.out[g.S].isEmpty { return nil }
        let found = SportGraph.dijkstra(g.out, from: g.S, to: g.T)
        guard found.best[g.T] < .infinity else { return nil }
        var hardest = SkiGrade.easy.rawValue
        let legs = SportGraph.legs(found, from: g.S, to: g.T, points: g.points, lifts: area.lifts) { e, path in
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
            seconds: found.best[g.T],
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
        SportGraph.options(
            [SkiGrade.easy, .intermediate, .advanced, .expert, .freeride].map(\.rawValue),
            solve: { max in
                route(
                    area,
                    from: from,
                    to: to,
                    SkiPrefs(kmh: kmh, max: SkiGrade(rawValue: max) ?? .freeride, waits: waits, skisDown: skisDown)
                )
            },
            harder: { $0 != $1 }
        )
    }

    /// The time from each of `froms` to one place (s), `.infinity` without a way.
    static func times(_ area: SportArea, from froms: [SportPoint], to: SportPoint, _ prefs: SkiPrefs) -> [Double] {
        let g = graph(area, to: to, prefs)
        var back = [[SportEdge]](repeating: [], count: g.out.count)
        for (v, edges) in g.out.enumerated() {
            for var e in edges {
                let at = e.to
                e.to = v
                back[at].append(e)
            }
        }
        let best = SportGraph.dijkstra(back, from: g.T).best
        return froms.map { from in
            let direct = SportGeo.distM(from, to)
            var s = direct <= SportGeo.reachM ? direct : .infinity
            g.grid.near(from, SportGeo.reachM) { i, m in s = min(s, m + best[i]) }
            return s
        }
    }

    /// The tops of the lifts that bring you up from a valley, from which `to` is quickest on skis: the quickest first, at most n.
    static func stations(_ area: SportArea, to: SportPoint, _ prefs: SkiPrefs, max n: Int = 3) -> [(
        point: SportPoint,
        seconds: Double
    )] {
        let tops = area.lifts.enumerated().filter { f, l in
            l.ridesDown && !l.isOutOfService && prefs.waits.flatMap { f < $0.count ? $0[f] : nil } != .infinity
        }.map(\.element.top)
        let timed = zip(tops, times(area, from: tops, to: to, prefs)).enumerated().filter { $0.element.1 < .infinity }
            .sorted { ($0.element.1, $0.offset) < ($1.element.1, $1.offset) }
            .map { (point: $0.element.0, seconds: $0.element.1) }
        return SportGeo.dedup(timed, max: n) { $0.point }
    }

    /// How much of an area a start gets to.
    struct Reach: Hashable, Sendable {
        /// Its runs, on skis and lifts.
        var km = 0.0
        /// Those skied from there with no lift (from a valley: about none).
        var downKm = 0.0
    }

    static func reach(_ area: SportArea, from froms: [SportPoint], _ prefs: SkiPrefs = SkiPrefs()) -> [Reach] {
        var g = graph(area, to: SportPoint(area.box.west, area.box.south), prefs)
        let n = g.S, foot = n + 2, lifts = area.lifts.count
        // At the top of a gondola or cable car, the next lift can be a short walk through the village away (Unterterzen, Weglosen, Betten).
        for l in area.lifts where l.ridesDown {
            g.grid.near(l.top, 1) { i, _ in g.grid.near(l.top, SportGeo.reachM) { j, m in g.out[i].append(walk(
                foot + j,
                m
            )) } }
        }
        func km(_ allow: (SportEdge) -> Bool) -> Double {
            let best = SportGraph.dijkstra(g.out, from: g.S, allow: allow).best
            var m = 0.0
            for v in 0 ..< n where min(best[v], best[foot + v]) < .infinity {
                for e in g.out[v] where e.f >= lifts { m += e.m }
            }
            return m / 1000
        }
        return froms.map { from in
            g.out[g.S] = []
            g.grid.near(from, SportGeo.stationM) { i, m in g.out[g.S].append(walk(i, m)) }
            return Reach(km: km { _ in true }, downKm: km { $0.f < 0 || $0.f >= lifts })
        }
    }
}
