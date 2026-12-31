import CoreLocation
import Foundation

/// Where somebody walks inside a station with a model, and the way on from there (docs/live.md, "Its walks"). Each look puts them on the station's walking graph, from what the phone's sensors say
/// (`IndoorSession`), or by a good fix alone. On the way that is shown they go along it; off it, or turned back, the way is worked out anew from where they are. Nothing here needs a network.
nonisolated struct StationProgress: Sendable {
    typealias R = StationRouter

    /// What the sensors say: the filter's place and all its guesses, the height the phone has gone up or down, its steps.
    struct Reading: Sendable {
        var estimate: IndoorEstimate
        var height: Double?
        var steps: Int
        var hasPressure: Bool
        /// Which filter has the guesses: the rules look at them there, some thousand numbers each time. (The tests give their own: x, y, metres over the street, how likely.)
        var filter: UInt32?
        var guesses: [SIMD4<Double>] = []
        /// The steps are counted: none is standing, and not a phone that does not say.
        var counts = true
        /// When the height was measured (s, by the same clock always); nil: at the look.
        var heightAt: Double?
    }
    struct Look: Sendable {
        var fix: LiveFix
        var reading: Reading?
        /// The model's level the journey has them on.
        var level: Double
        var from: Station3DPoint, to: Station3DPoint
        var prefs: R.Prefs
        /// The way that is shown is the station's own between these two.
        var isShown: Bool
        /// The walk goes a way of the station's, that one or the last this has found.
        var isStations = true
        /// On the street beside the way GPS and the engine know better: the walk goes on out there, or is not the station's own.
        var leavesStreet = false
        /// The level they have said they are on.
        var told: Told?
        /// Seconds.
        var now: Double
    }
    /// They say where they are, for the `n`th time.
    struct Told: Sendable, Equatable { var level: Double, n: Int }
    /// A place on the graph.
    struct Match: Sendable {
        var point: Station3D.XYL, edge: Int, share: Double
        var endpoint: R.Endpoint { .matched(edge: edge, share: share) }
    }
    enum News: Sendable {
        /// So many metres along the way that is shown, in plan.
        case on(Double)
        case way(Way)
    }
    struct Way: Sendable {
        var walk: StationWalk
        /// Where they really went since the last one began; and so many metres along that they were when they were first seen on it (nil: never).
        var past: WalkedPiece?, joined: Double?
    }

    enum Tuning {
        static let often = 120.0
        static let lost = 10.0, lostBy = 3.0, lostAtMost = 60.0
        static let surely = 8.0, island = 12.0
        static let drift = 0.03, around = 25.0, hold = 4.0
    }
    private typealias T = Tuning

    /// The way that is shown, with how far along each point is (m, in plan) and how high.
    private struct Line: Sendable {
        var route: R.Route, cum: [Double], z: [Double]
        /// It began where they were: who is behind its beginning walks away from it.
        var isTheirs = false
        /// The platform it ends at (that has more than one number); empty: it ends somewhere else.
        var goal: Set<String> = [], level = 0.0
        /// The graph's line under one that is laid on the floors, with how far along that each point is.
        var under: (points: [Station3D.XYL], cum: [Double], z: [Double]) = ([], [], [])
        init(_ r: R.Route, _ m: Station3D.Model, isTheirs: Bool = false) {
            (route, self.isTheirs) = (r, isTheirs)
            cum = r.points.indices.reduce(into: []) { c, i in c.append(i == 0 ? 0 : c[i - 1] + hypot(
                r.points[i].x - r.points[i - 1].x,
                r.points[i].y - r.points[i - 1].y
            )) }
            z = r.points.map { m.z($0.level) }
            under = (r.graph.map(\.point), r.graph.map { [cum] in cum[$0.index] }, r.graph.map { m.z($0.point.level) })
            // (it may end at the head of the stairs: what begins there is the platform)
            guard let e = r.edges.last(where: { $0 >= 0 }), let end = r.points.last,
                  case let g = R.prepare(m) else { return }
            level = end.level
            let head = [g.EA[e], g.EB[e]]
                .min { hypot(g.nodes[$0].x - end.x, g.nodes[$0].y - end.y) + 5 * abs(g.nodes[$0].level - level) < hypot(
                    g.nodes[$1].x - end.x,
                    g.nodes[$1].y - end.y
                ) + 5 * abs(g.nodes[$1].level - level) }!
            goal = Set((g.platKeys[e] ?? []) + (0 ..< g.E).filter { g.EA[$0] == head || g.EB[$0] == head }
                .flatMap { g.platKeys[$0] ?? [] })
        }
        func isGoal(_ e: Int,
                    _ g: R.Prepared) -> Bool
        {
            e >= 0 && abs(g.nodes[g.EA[e]].level - level) < 0.6 &&
                abs(g.nodes[g.EB[e]].level - level) < 0.6 && g.platKeys[e].map { !goal.isDisjoint(with: $0) } == true
        }
        var wire: RouteInput {
            func points(_ ps: [Station3D.XYL], _ zs: [Double], _ ds: [Double]) -> [[Double]] {
                ps.indices.map { i in [ps[i].x, ps[i].y, zs[i], ds[i]] }
            }
            return .init(route: points(route.points, z, cum), under: points(under.points, under.z, under.cum),
                         theirs: isTheirs, goal: !goal.isEmpty)
        }
        /// The place on the graph so far along; at a lift by its height.
        func match(_ s: Double, _ h: Double?, _ g: R.Prepared) -> Match? {
            let hits = (1 ..< max(1, cum.count)).filter { (i: Int) -> Bool in
                guard cum[i - 1] <= s + 1e-6, cum[i] >= s - 1e-6 else { return false }
                return i <= route.edges.count && route.edges[i - 1] >= 0
            }
            func off(_ i: Int) -> Double {
                guard let h else { return 0 }
                let low = min(z[i - 1], z[i]), top = max(z[i - 1], z[i])
                return max(0, low - h, h - top)
            }
            guard let i = hits.min(by: { off($0) < off($1) }) else { return nil }
            let a = route.points[i - 1], b = route.points[i], len = cum[i] - cum[i - 1], up = z[i] - z[i - 1]
            var t = 0.0
            if len > 1e-3 { t = (s - cum[i - 1]) / len } else if let h,
                                                                 up != 0 { t = min(1, max(0, (h - z[i - 1]) / up)) }
            let p = Station3D.XYL(a.x + t * (b.x - a.x), a.y + t * (b.y - a.y), a.level + t * (b.level - a.level)),
                e = route.edges[i - 1]
            let u = g.nodes[g.EA[e]], v = g.nodes[g.EB[e]], dx = v.x - u.x, dy = v.y - u.y, l2 = dx * dx + dy * dy
            var share = 0.0
            if l2 > 1e-6 { share = ((p.x - u.x) * dx + (p.y - u.y) * dy) / l2 }
            else if u.level != v.level { share = (p.level - u.level) / (v.level - u.level) }
            return Match(point: p, edge: e, share: min(1, max(0, share)))
        }
        /// Its points between two places on it, either way round.
        func points(_ a: Double, _ b: Double, _ g: R.Prepared) -> [Station3D.XYL] {
            let lo = min(a, b), hi = max(a, b)
            var some: [Station3D.XYL] = []
            if let p = match(lo, nil, g) { some.append(p.point) }
            for i in cum.indices where cum[i] > lo + 0.01 && cum[i] < hi - 0.01 { some.append(route.points[i]) }
            if let p = match(hi, nil, g) { some.append(p.point) }
            return a <= b ? some : some.reversed()
        }
    }

    /// Where they were seen last.
    private(set) var last: Match?
    /// The level they are on, the model's number.
    private(set) var floor: Double?
    var route: R.Route? { line?.route }
    private var line: Line?
    /// Metres along `route`, and the furthest they were.
    private(set) var along = 0.0
    private var furthest = 0.0, joined: Double?
    private var target: Station3DPoint?, settings: R.Prefs?
    /// When a way was worked out anew.
    private var changed: [Double] = []
    private var isOn = false, offSince: Double?, lookedAt: Double?, seenAt: Double?
    private var pressure = Pressure()
    private var coming: [Double]?, other: [Double]?
    /// Since when the filter has them on a platform they cannot have come to.
    private var elsewhere: Double?
    /// The air pressure has told of the way here, if it says nothing now.
    private var hasHeard = false
    /// The level they came from, while they are still on the stairs between.
    private var left: Double?
    /// They are on the platform the walk goes to: what they do there is waiting and boarding.
    private(set) var isThere = false
    /// Surely not on the platform the walk goes to: on another level, or the sensors, sure of the place, have them on another one that is no edge of the same island.
    private(set) var isElsewhere = false
    /// They are on another level than the way's end.
    private var isOffLevel: Bool {
        guard let line, let last else { return false }
        return abs(last.point.level - line.level) > 0.6
    }
    /// The steps they had made when they last came further along.
    private var stepsThen: Int?
    private var told: Told?
    /// The level they have said, until the journey has them there too: without the air pressure nothing else says it.
    private var holds: Double?
    private var steps: Int?, steppedAt: Double?, heldAt: (height: Double?, at: Double)?

    init() {}

    /// Which stairs they are on the height tells better than steps do: the filter's guesses are to gather there (`IndoorSession.climbs`). Once each `Tuning.tells`.
    private(set) var stairs: Station3D.XY?
    private var toldAt: Double?

    // MARK: Where they are

    // Only the model knows which lifts and escalators connect the nearby floors.
    // The pressure history and baseline travel with the value-type follower between looks.
    private struct Pressure: Codable, Sendable {
        struct Reading: Codable, Sendable { var height: Double, at: Double }
        struct Sample: Codable, Sendable { var height: Double, at: Double, steps: Int }
        struct Rest: Codable, Sendable { var height: Double, at: Double, fast: Bool, jump: Bool }
        var zero: Double?, heard: Reading?, rest: Rest?
        var history: [Sample] = []
    }
    private struct Lifts: Encodable { var lift: Double?, escalator: Double?, floors: [Double] }
    private struct Height: Encodable {
        var state: Pressure, now: Double, at: Double, height: Double, reference: Double, floor: Double?
        var slope: Bool, steps: Int, counts: Bool, steppedAt: Double?, estimate: Double, probability: Double
        var lifts: Lifts?
    }
    private struct Measured: Decodable { var state: Pressure, z: Double }
    private struct Along: Encodable {
        var at: Double, dt: Double, steps: Int?, along: Double, joined: Double?, furthest: Double, stepsThen: Int?
    }
    private struct Advanced: Decodable { var along: Double, joined: Double, furthest: Double, stepsThen: Int? }

    /// Their height over the model's street; nil: the air pressure says nothing.
    private mutating func height(_ m: Station3D.Model, _ a: Look) -> Double? {
        guard let r = a.reading, let h = r.height else {
            pressure = Pressure(history: pressure.history)
            return nil
        }
        let g = R.prepare(m)
        let slope = last.map { g.nodes[g.EA[$0.edge]].level != g.nodes[g.EB[$0.edge]].level } ?? false
        let nearby = last.flatMap { hit -> Lifts? in
            guard !slope else { return nil }
            let l = Self.lifts(g, m, near: hit.point, within: Self.reach(a, T.around))
            return Lifts(lift: l.lift.isFinite ? l.lift : nil, escalator: l.escalator.isFinite ? l.escalator : nil,
                         floors: l.z)
        }
        let input = Height(
            state: pressure, now: a.now, at: r.heightAt ?? a.now, height: h,
            reference: m.z(floor ?? a.level), floor: floor.map { m.z($0) },
            slope: slope, steps: r.steps, counts: r.counts, steppedAt: steppedAt,
            estimate: m.z(r.estimate.level), probability: r.estimate.levelProb, lifts: nearby
        )
        guard let next = Rules.ask(.tracking, ["height": input], as: Measured.self) else { return nil }
        pressure = next.state
        hasHeard = true
        return next.z
    }

    /// How far the next lift is, and the next escalator, and the heights of the floors that those within `Tuning.around` go to.
    private static func lifts(_ g: R.Prepared, _ m: Station3D.Model,
                              near p: Station3D.XYL, within: Double) -> (lift: Double, escalator: Double, z: [Double])
    {
        var out = (lift: Double.infinity, escalator: Double.infinity, z: [Double]())
        for e in g.lifts {
            let u = g.nodes[g.EA[e]], v = g.nodes[g.EB[e]], d = R.segDist(p.x, p.y, u.xy, v.xy)
            guard d < within, min(u.level, v.level) - 0.3 < p.level,
                  max(u.level, v.level) + 0.3 > p.level else { continue }
            if m.graph.edges[e].kind == "elevator" { out.lift = min(out.lift, d) } else { out.escalator = min(
                out.escalator,
                d
            ) }
            out.z += [g.nz[g.EA[e]], g.nz[g.EB[e]]]
        }
        return out
    }

    private struct RouteInput: Encodable {
        var route: [[Double]], under: [[Double]], theirs: Bool, goal: Bool
    }
    private struct Graph: Encodable {
        struct Edge: Encodable { var i: Int, a: [Double], b: [Double], flat: Int, main: Bool, lift: Bool }
        var levels: [[Double]], edges: [Edge]
        init(_ m: Station3D.Model, _ g: R.Prepared, _ day: String) {
            let closed = g.closed(on: day)
            func point(_ n: Int) -> [Double] {
                let p = g.nodes[n]
                return [p.x, p.y, p.level, g.nz[n]]
            }
            levels = m.levels.map { [$0.id, $0.z] }
            edges = (0 ..< g.E).compactMap { i in
                guard g.ok[i], !closed.contains(i) else { return nil }
                return Edge(i: i, a: point(g.EA[i]), b: point(g.EB[i]), flat: g.flat[g.EA[i]],
                            main: g.comp[g.EA[i]] == g.main, lift: m.graph.edges[i].kind == "elevator")
            }
        }
    }
    private struct Sensor: Encodable {
        var xy: [Double], sigma: Double, level: Double, prob: Double, steps: Int, counts: Bool
        var pressure: Bool, height: Double?, filter: UInt32?, guesses: [[Double]]
        init(_ r: Reading) {
            let e = r.estimate
            (xy, sigma, level, prob) = ([e.x, e.y], e.sigma, e.level, e.levelProb)
            (steps, counts, pressure, height, filter) = (r.steps, r.counts, r.hasPressure, r.height, r.filter)
            guesses = r.guesses.map { [$0.x, $0.y, $0.z, $0.w] }
        }
    }
    private struct Hit: Codable {
        var edge: Int, point: [Double], share: Double
        var match: Match { .init(point: .init(point[0], point[1], point[2]), edge: edge, share: share) }
        init(_ h: Match) {
            (edge, point, share) = (h.edge, [h.point.x, h.point.y, h.point.level], h.share)
        }
    }
    private struct State: Codable {
        var floor: Double?, left: Double?, holds: Double?, zero: Double?, coming: [Double]?, other: [Double]?
        var elsewhere: Double?, isOn: Bool, toldAt: Double?
    }
    private struct Locate: Encodable {
        var graph: Graph? = nil
        var id: UInt64?, state: State, line: RouteInput?, last: Hit?, level: Double
        var fix: [Double], acc: Double, z: Double?, sensor: Sensor?, along: Double, stepsThen: Int?
        var steppedAt: Double?, seenAt: Double?, now: Double, heard: Bool, there: Bool, told: [Double]?
    }
    private struct Seen: Decodable { var at: Double?, hit: Hit?, stairs: [Double]? }
    private struct Location: Decodable { var id: UInt64, state: State, result: Seen }
    private var graphID: (day: String, model: R.Prepared, id: UInt64)?

    private mutating func locate(_ m: Station3D.Model, _ g: R.Prepared, _ z: Double?, _ a: Look,
                                 told: Station3D.XY? = nil) -> Seen?
    {
        let day = a.prefs.day ?? R.today(), p = m.toLocal(a.fix.coordinate)
        let id = graphID.flatMap { $0.day == day && $0.model === g ? $0.id : nil }
        let state = State(floor: floor, left: left, holds: holds, zero: pressure.zero, coming: coming,
                          other: other, elsewhere: elsewhere, isOn: isOn, toldAt: toldAt)
        var q = Locate(id: id, state: state, line: line?.wire, last: last.map(Hit.init),
                       level: m.levels.floor(of: a.level), fix: [p.x, p.y], acc: a.fix.accuracy,
                       z: z, sensor: a.reading.map(Sensor.init), along: along, stepsThen: stepsThen,
                       steppedAt: steppedAt, seenAt: seenAt, now: a.now, heard: hasHeard, there: isThere,
                       told: told.map { [$0.x, $0.y] })
        var result = id.flatMap { _ in Rules.ask(.tracking, ["locate": q], as: Location.self) }
        if result == nil {
            q.graph = Graph(m, g, day)
            result = Rules.ask(.tracking, ["locate": q])
        }
        guard let result else { return nil }
        graphID = (day, g, result.id)
        let next = result.state
        (floor, left, holds, pressure.zero) = (next.floor, next.left, next.holds, next.zero)
        (coming, other, elsewhere, isOn, toldAt) = (next.coming, next.other, next.elsewhere, next.isOn, next.toldAt)
        stairs = result.result.stairs.map { .init($0[0], $0[1]) }
        return result.result
    }

    /// (weather and doors move the pressure slowly: on a level floor it is that floor's height)
    private mutating func settle(_ m: Station3D.Model, _ g: R.Prepared, _ hit: Match, _ dt: Double) {
        func isFlat(_ e: Int) -> Bool {
            g.nodes[g.EA[e]].level == g.nodes[g.EB[e]].level
        }
        guard let zero = pressure.zero, let h = pressure.heard?.height, let last, isFlat(hit.edge), isFlat(last.edge),
              case let d = m.z(hit.point.level) - zero - h, abs(d) < 1 else { return }
        pressure.zero = zero + max(-T.drift * dt, min(T.drift * dt, d))
    }

    /// The way's length in plan.
    var length: Double { line?.cum.last ?? 0 }

    // MARK: The way on

    /// The walk goes another way by now, one of the engine's: metres along the station's are none of that one's, and the next one begins where they are. What the sensors have told of the level stays known.
    private mutating func leaveWay() {
        (line, along, furthest, joined, offSince, isOn, isThere, stepsThen) = (
            nil,
            0,
            0,
            nil,
            nil,
            false,
            false,
            nil
        )
    }

    /// One look. nil: nobody can tell, and all stays as it is.
    mutating func look(_ a: Look, in m: Station3D.Model) -> News? {
        let news = looks(a, in: m)
        isElsewhere = isOnAnother(a, R.prepare(m))
        return news
    }
    private func isOnAnother(_ a: Look, _ g: R.Prepared) -> Bool {
        if isOffLevel { return true }
        guard !isThere, let line, !line.goal.isEmpty, let last, let r = a.reading, r.counts,
              r.estimate.sigma <= T.surely, let refs = g.platKeys[last.edge], line.goal.isDisjoint(with: refs)
        else { return false }
        let flat = g.flat[g.EA[last.edge]], p = last.point
        return !(0 ..< g.E).contains { e in
            line.isGoal(e, g) && g.flat[g.EA[e]] == flat &&
                R.segDist(p.x, p.y, g.nodes[g.EA[e]].xy, g.nodes[g.EB[e]].xy) < T.island
        }
    }
    /// They say which level they are on, and know it: the height is that level's from here on, and the way goes on at once from the place on it that is nearest to where they were.
    private mutating func tells(_ t: Told, _ m: Station3D.Model, _ g: R.Prepared, _ a: Look) -> News? {
        let p = last?.point.xy ?? line?.match(along, nil, g)?.point.xy ?? m.toLocal(a.fix.coordinate)
        (told, floor, holds, last, coming, other, left) = (t, t.level, t.level, nil, nil, nil, nil)
        pressure = Pressure(zero: a.reading?.height.map { m.z(t.level) - $0 }, heard: pressure.heard)
        (heldAt, elsewhere, offSince, changed) = (nil, nil, nil, [])
        (isOn, isThere, lookedAt) = (false, false, a.now)
        guard let result = locate(m, g, nil, a, told: p), let hit = result.hit?.match else { return nil }
        (last, seenAt) = (hit, a.now)
        if let line, let at = result.at {
            (along, furthest, joined, isOn) = (at, max(furthest, at), joined ?? at, true)
            stepsThen = a.reading?.steps
            isThere = line.isGoal(hit.edge, g)
            return .on(at)
        }
        // (out in the street GPS and the engine know better)
        if a.leavesStreet, abs(t.level) <= 0.6, g.outdoor[hit.edge], g.platKeys[hit.edge] == nil { return nil }
        let news = anew(hit, m, g, a)
        isThere = line?.isGoal(hit.edge, g) ?? false
        return news
    }
    private mutating func looks(_ a: Look, in m: Station3D.Model) -> News? {
        let g = R.prepare(m)
        stairs = nil
        if !a.isStations, line != nil { leaveWay() }
        if target != a.to || settings != a.prefs {
            // (another platform by now, or other wishes: the way that is shown is no more)
            let isFirst = target == nil
            (target, settings, offSince, isOn, isThere) = (a.to, a.prefs, nil, false, false)
            line = isFirst && a.isShown ? R.route(
                m,
                from: a.from.endpoint(in: m),
                to: a.to.endpoint(in: m),
                prefs: a.prefs
            ).map { Line($0, m) } : nil
            isOn = line != nil
        }
        if floor == nil { floor = m.levels.floor(of: a.level) }
        if a.reading?.steps != steps { steppedAt = a.now }
        if let t = a.told, t != told {
            steps = a.reading?.steps
            return tells(t, m, g, a)
        }
        // (at every look: how fast it changes tells what it is)
        let z = height(m, a)
        // (they stand)
        if let r = a.reading, r.counts, line != nil, isOn, r.steps == steps, let held = heldAt,
           a.now - held.at < T.hold,
           abs((r.height ?? 0) - (held.height ?? 0)) < 0.4 { return .on(along) }
        (steps, heldAt) = (a.reading?.steps, a.reading.map { ($0.height, a.now) })
        let dt = min(3, lookedAt.map { max(0, a.now - $0) } ?? 0)
        lookedAt = a.now
        guard let seen = locate(m, g, z, a) else { return nil }
        if let at = seen.at {
            seenAt = a.now
            let input = Along(at: at, dt: dt, steps: a.reading?.steps, along: along, joined: joined,
                              furthest: furthest, stepsThen: stepsThen)
            guard let next = Rules.ask(.tracking, ["along": input], as: Advanced.self) else { return nil }
            offSince = nil
            (along, joined, furthest, stepsThen) = (next.along, next.joined, next.furthest, next.stepsThen)
            if let hit = line?
                .match(along, pressure.zero.flatMap { z in pressure.heard.map { z + $0.height } }, g)
            { settle(
                m,
                g,
                hit,
                dt
            ); last = hit }
            isThere = last.map { line!.isGoal($0.edge, g) } ?? false
            return .on(along)
        } else {
            guard let hit = seen.hit?.match else { return nil }
            seenAt = a.now
            // (out in the street; the way's own piece of it is `along`)
            if a.leavesStreet, g.nodes[g.EA[hit.edge]].level == g.nodes[g.EB[hit.edge]].level,
               abs(hit.point.level) <= 0.6, g.outdoor[hit.edge], g.platKeys[hit.edge] == nil
            { (
                isThere,
                offSince
            ) = (false, nil); return nil }
            settle(m, g, hit, dt)
            last = hit
            isThere = line?.isGoal(hit.edge, g) ?? false
            if let line {
                let endM = line.route.points.last.flatMap { end -> Double? in
                    guard m.levels.floor(of: end.level) == floor else { return nil }
                    return hypot(end.x - hit.point.x, end.y - hit.point.y)
                }
                let match = Beside(
                    now: a.now, offSince: offSince, joined: joined != nil, remainingM: length - furthest,
                    endM: endM, platformGoal: !line.goal.isEmpty, onGoal: isThere,
                    startsOnGoal: line.isGoal(line.route.edges.first ?? -1, g),
                    otherStairs: isOnOtherStairs(hit, m, g, a),
                    sigma: a.reading.flatMap { $0.counts ? $0.estimate.sigma : nil },
                    recent: changed.count { a.now - $0 < T.often }
                )
                guard let next = Rules.ask(.ways, ["indoor": match], as: Decision.self) else { return nil }
                offSince = next.offSince
                switch next.action {
                case .on: return .on(along)
                case .wait: return nil
                case .route: break
                }
            }
            return anew(hit, m, g, a)
        }
    }

    private mutating func anew(_ hit: Match, _ m: Station3D.Model, _ g: R.Prepared, _ a: Look) -> News? {
        guard var new = R.route(m, from: hit.endpoint, to: a.to.endpoint(in: m), prefs: a.prefs), !new.incomplete,
              !new.throughClosed, new.points.count > 1 else { return nil }
        if new.same {
            // (they are there already, by a way of their own)
            let p = g.nodes[g.EA[hit.edge]], q = g.nodes[g.EB[hit.edge]], len = max(0.01, hypot(q.x - p.x, q.y - p.y)),
                s = hit.share < 0.5 ? 1.0 : -1
            guard p.level == q.level else { return nil }
            new.points[1] = .init(
                hit.point.x + s * (q.x - p.x) / len,
                hit.point.y + s * (q.y - p.y) / len,
                hit.point.level
            )
            (new.dists, new.edges, new.length, new.seconds) = ([0, 1], [hit.edge], 1, 1)
        }
        // (behind them: the way as far as they are on it, and from it to where they are; not where they went to and fro)
        var past: [Station3D.XYL] = []
        if let line, let joined {
            past = line.points(joined, along, g)
            if let left = line.match(along, nil, g) { past += Self.path(m, left, hit, a.prefs.day).dropFirst() }
        }
        let way = Way(
            walk: StationWalks.walk(in: m, route: new),
            past: past.count < 2 ? nil : WalkedPiece(
                coordinates: past.map { m.toCoordinate($0.xy) },
                levels: m.levels.numbers(past.map(\.level))
            ),
            joined: joined
        )
        changed = changed.filter { a.now - $0 < T.often } + [a.now]
        (line, along, furthest, joined, offSince, isOn, stepsThen) = (
            Line(new, m, isTheirs: true),
            0,
            0,
            0,
            nil,
            true,
            a.reading?.steps
        )
        return .way(way)
    }

    private struct Beside: Encodable {
        var now: Double, offSince: Double?, joined: Bool, remainingM: Double, endM: Double?
        var platformGoal: Bool, onGoal: Bool, startsOnGoal: Bool, otherStairs: Bool
        var sigma: Double?, recent: Int
    }
    private struct Decision: Decodable {
        enum Action: String, Decodable { case on, wait, route }
        var action: Action, offSince: Double?
    }

    /// How far off stairs may be from where they are taken to be, `least` (m) where the filter is sure.
    private static func reach(_ a: Look, _ least: Double) -> Double {
        guard let r = a.reading, r.counts, r.estimate.sigma > T.lost else { return least }
        return max(least, min(T.lostAtMost, T.lostBy * r.estimate.sigma))
    }
    private func isOnOtherStairs(_ hit: Match, _ m: Station3D.Model, _ g: R.Prepared, _ a: Look) -> Bool {
        let p = g.nodes[g.EA[hit.edge]], q = g.nodes[g.EB[hit.edge]], z = m.z(hit.point.level)
        return a.reading?.height != nil && p.level != q.level && min(abs(z - m.z(p.level)), abs(z - m.z(q.level))) > 0.8
    }

    /// From one place to the next as one walks there, whatever they wished for: they have done it.
    private static func path(_ m: Station3D.Model, _ a: Match, _ b: Match, _ day: String?) -> [Station3D.XYL] {
        if a.edge == b.edge { return [a.point, b.point] }
        return R.plan(m, a.endpoint, b.endpoint, .init(day: day)).flatMap { $0.incomplete ? nil : $0.r.pts } ?? []
    }
}

nonisolated extension StationProgress {
    /// Away from the main thread.
    @concurrent func looked(_ a: Look, in m: Station3D.Model) async -> (StationProgress, News?) {
        var next = self
        let news = next.look(a, in: m)
        return (next, news)
    }
}

/// The walk the station has put them on, when, and to which boarding place that went.
nonisolated struct StationMatch: Sendable, Equatable {
    var step: Int, at: Double, goal: String?
    /// On the platform it goes to; surely on another one, or on another level than that.
    var isThere = false, isElsewhere = false
    /// The level they are on, as the walk has it.
    var level: Double?
    /// How far along its way they were when they had last gone on, and when that was.
    var walked: (metres: Double, at: Double)

    static func == (a: Self, b: Self) -> Bool {
        a.step == b.step && a.at == b.at && a.goal == b.goal && a.isThere == b.isThere && a.isElsewhere == b
            .isElsewhere && a.level == b.level && a.walked == b.walked
    }
}

nonisolated extension TripFollower {
    /// So long what the station said of them holds (s): a fix beside it, tens of metres off below ground, takes them nowhere meanwhile.
    static let stationHoldS = 3.0
    func stationFix(now: Double) -> LiveFix? {
        guard var fix = taken, let reading = trackingView(now: now)?.stationFix else { return nil }
        fix.coordinate = CLLocationCoordinate2D(latitude: reading.point[0], longitude: reading.point[1])
        fix.speed = reading.speed
        fix.accuracy = reading.accuracy
        return fix
    }

    func isStationMatched(_ i: Int, now: Double) -> Bool {
        trackingView(now: now)?.station == i
    }

    /// The station's way on from where they are, in the place of the one they left. False: it is none for this walk.
    @discardableResult
    mutating func stationWay(_ way: StationProgress.Way, step i: Int, now: Double, isThere: Bool = false,
                             isElsewhere: Bool = false, level: Double? = nil) -> Bool
    {
        guard let t = track, t.i == i, !t.arrived, t.missed == nil, trip.steps[i].isFoot,
              let old = trip.steps[i].walks.last ?? trip.bareWalk(i) else { return false }
        let inside = StationWay(inside: way.walk, after: trip.steps[i].stationExit)
        var walk = inside.walk(for: old)
        guard let first = way.walk.coordinates.first, let parts = WalkParts(walk) else { return false }
        walk.from = .with { $0.pos = Kante_V1_Coord(first) }
        // (behind them is where they went: the street to the station, the old way as far as they were on it, and from there on their own)
        if walked[i] == nil {
            let from = trip.steps[i].stationFromKm
            walked[i] = walkedPieces(
                i,
                upTo: way.joined.map { from + $0 / 1000 } ?? (trip.steps[i].isStations && stationMatch?.step != i ? min(
                    from,
                    t.kmIn
                ) : t.kmIn)
            )
        } else if way.past == nil {
            // (nobody looked for a while, as with the phone locked: as far as they were on the way since)
            walked[i] = walkedPieces(i, upTo: t.kmIn)
        }
        if let past = way
            .past { goneOn(i, to: past.coordinates.first, level: past.levels.first); walked[i]!.append(past) }
        goneOn(i, to: first, level: way.walk.levels.first)
        walked[i] = walked[i].map { WalkedPiece.withoutLoops($0) }
        let exit = trip.steps[i].stationExit
        trip.rewalked(i, walk, speed: options.paceMps)
        trip.steps[i].walks = [walk]
        (trip.steps[i].isStations, trip.steps[i].notice, trip.steps[i].stationExit, trip.steps[i].stationFromKm) = (
            true,
            way.walk.notice,
            exit,
            0
        )
        relaid()
        reroute.reset()
        stationAlong(0, step: i, now: now, isThere: isThere, isElsewhere: isElsewhere, level: level, newLine: true)
        rerouteTimes(i, onKm: 0, now: now)
        trip.steps[i].reroute?.eta = now + parts.walkS
        trip.applyLiveTimes(at: track!.snap.place, now: now)
        return true
    }
    /// What is behind them goes on without a gap: straight there where nobody saw them walk. (`TripLayout` measures it as it is drawn.)
    private mutating func goneOn(_ i: Int, to p: CLLocationCoordinate2D?, level: Double?) {
        guard let p, let piece = walked[i]?.last, let left = piece.coordinates.last,
              LiveGeo.distKm(left, p) > 0.001 else { return }
        walked[i]!.append(WalkedPiece(
            coordinates: [left, p],
            levels: piece.levels.last.flatMap { a in level.map { [a, $0] } } ?? [],
            guess: true
        ))
    }
}
