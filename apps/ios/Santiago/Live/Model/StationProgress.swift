import CoreLocation
import Foundation

/// Where somebody walks inside a station with a model, and the way on from there (docs/live.md, "Its walks"). Each look puts them on the station's walking graph, from what the phone's sensors say
/// (`IndoorSession`), or by a good fix alone. On the way that is shown they go along it; off it, or turned back, the way is worked out anew from where they are. Nothing here needs a network.
nonisolated struct StationProgress: Sendable {
    typealias R = StationRouter

    /// What the sensors say: the filter's place and all its guesses (x, y, metres over the street, how likely), the height the phone has gone up or down, its steps.
    struct Reading: Sendable {
        var estimate: IndoorEstimate
        var height: Double?
        var steps: Int
        var hasPressure: Bool
        var guesses: [SIMD4<Double>]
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
        /// Without the sensors a fix has to be as good as this (m).
        static let fixAcc = 12.0
        /// A guess this near the way (m, in plan and in height) is on it. Fewer of them than `isOff` are there: they left it; they come to one with `isOn`.
        static let near = 3.5, high = 1.2, isOff = 0.25, isOn = 0.5
        /// Off the way they are where most guesses are, so many metres around; fewer than this share of them there: nobody knows. (More of them, `surer`, to take them off the way.)
        static let round = 12.0, sure = 0.45, surer = 0.6
        /// So long somebody has to be beside the way (s) by the sensors, and by GPS alone; not on stairs the way does not take.
        static let off = 1.2, offByFix = 3.0, offAtFirst = 4.0
        /// The filter is off by some metres itself: for each one more than `sharp` (m) so much longer (s), to `offAtMost` (s).
        static let sharp = 6.0, unsure = 0.4, offAtMost = 5.0
        /// And where a way was worked out anew within the last `often` (s) already, each time so much longer, to `calm` (s): what changes to and fro is no help. Of a sure place only from more than `usual` on.
        static let often = 120.0, again = 5.0, calm = 30.0, usual = 3
        /// Unsure by more than `lost` (m) they may be so many times further from the stairs that the height says they are on, to `lostAtMost` (m).
        static let lost = 10.0, lostBy = 3.0, lostAtMost = 60.0
        /// Metres back that are none, and as fast as they are taken along the way at most (m/s).
        static let still = 3.0, speed = 4.0
        /// So near its end (m) a way is not worked out again; and who has been there may walk about so far from it (m), where that is no platform.
        static let end = 12.0, about = 100.0
        /// Over the tracks to the next platform nobody comes without stairs: they are taken to be on theirs up to so many metres (m) beside it. Were they never on it, the filter says so for so long (s).
        static let beside = 25.0, wrongly = 20.0
        /// Where the filter is this sure (m) of a platform it is that one; two edges so near to each other (m) are one island's.
        static let surely = 8.0, island = 12.0
        /// So much of the height to the next level is gone when one is on it; and so much of it to be on the last one again, for who turns round on the stairs.
        static let share = 0.4, back = 0.7
        /// What the air pressure may drift by itself, m/s; faster than this (m/s) no stairs and no lift go.
        static let drift = 0.03, jump = 2.5
        /// Nor does anybody on foot (m/s), nor an escalator, as far as `lift` (m) from a lift.
        static let onFoot = 1.4, lift = 4.0
        /// Who takes no step for `stands` (s) stands: the height is the last step's, until it has kept for `keeps` (s) to `same` (m) another one to which a lift or an escalator within `around` goes.
        static let stands = 2.0, keeps = 3.0, same = 0.4, floor = 1.2, part = 0.3
        /// Or until it has gone so far (m) towards one, never faster than an escalator (m/s): air pressure that changes so slowly seldom changes by that much.
        static let rides = 1.5, escalator = 0.8
        /// So far (m) from every floor's height they are between two of them; stairs and lifts have to begin this near (m) to where they were.
        static let between = 0.7, reach = 14.0
        /// A ramp that rises by less than this for each metre is walked like a floor.
        static let gentle = 0.15
        /// A lift or an escalator that is as near (m) can be what takes up who stands: their place is worst after a while of standing.
        static let around = 25.0
        /// So far (m) from every floor there is no doubt which stairs they are on: the filter is told, so often (s).
        static let flight = 1.2, tells = 1.5
        /// Walking on for so long (s), up or down by less than so much (m/s), is walking on a floor: its height is theirs, if it is not further off than this (m). (A model's heights are not the station's to the metre.)
        static let level = 0.08, levelS = 4.0, wrong = 1.6
        /// And for longer, more level than any ramp: then also on stairs or a ramp they were taken to be on, and half a storey off.
        static let long = 0.04, longS = 8.0, far = 3.0
        /// So many steps at the foot of the way's stairs, at the same height: they went past them. (The place is no better than some ten metres: fewer would take many for past who are still on their way there.)
        static let past = 14
        /// How far a match is held without a step (s).
        static let hold = 4.0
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
        /// How far along it something is, and how far beside it; of two such places the one nearer to `s`. nil: not within `near` and `high`.
        func place(_ x: Double, _ y: Double, _ h: Double, near: Double, high: Double, by s: Double) -> Double? {
            [
                Self.place(x, y, h, on: route.points, cum, z, isTheirs, near: near, high: high, by: s),
                // (the line is laid beside the graph, and the guesses go along that)
                Self.place(x, y, h, on: under.points, under.cum, under.z, isTheirs, near: near, high: high, by: s)
            ].compactMap(\.self).min { $0.cost < $1.cost }?.at
        }
        private static func place(
            _ x: Double, _ y: Double, _ h: Double, on points: [Station3D.XYL], _ cum: [Double], _ z: [Double],
            _ isTheirs: Bool, near: Double, high: Double, by s: Double
        ) -> (cost: Double, at: Double)? {
            var best: (cost: Double, at: Double)?
            for i in 1 ..< max(1, cum.count) {
                let a = points[i - 1], b = points[i], dx = b.x - a.x, dy = b.y - a.y, l2 = dx * dx + dy * dy
                let t = l2 > 1e-6 ? min(1, max(0, ((x - a.x) * dx + (y - a.y) * dy) / l2)) : z[i] == z[i - 1] ? 0 : min(
                    1,
                    max(0, (h - z[i - 1]) / (z[i] - z[i - 1]))
                )
                let d = hypot(a.x + t * dx - x, a.y + t * dy - y), v = abs(z[i - 1] + t * (z[i] - z[i - 1]) - h)
                guard d <= (isTheirs && i == 1 && t == 0 ? min(near, 2.5) : near), v <= high else { continue }
                let at = cum[i - 1] + t * (cum[i] - cum[i - 1]), cost = d + v + 0.1 * abs(at - s)
                if best.map({ cost < $0.cost }) ?? true { best = (cost, at) }
            }
            return best
        }
        /// Where the height says they are, some metres around `s`: on stairs nothing tells it better.
        func place(high h: Double, by s: Double) -> Double {
            // (on a gentle ramp a height that is a hand's breadth off would be many metres)
            if let i = (1 ..< max(1, cum.count))
                .first(where: { cum[$0 - 1] <= s && cum[$0] >= s && cum[$0] > cum[$0 - 1] }),
               case let run = cum[i] - cum[i - 1], case let up = z[i] - z[i - 1], up != 0, abs(up) < T.gentle * run,
               abs(z[i - 1] + (s - cum[i - 1]) / run * up - h) < T.between { return s }
            var best = (cost: Double.infinity, at: s)
            for i in 1 ..< max(1, cum.count) where cum[i] >= s - 14 && cum[i - 1] <= s + 14 {
                let n = max(1, Int((cum[i] - cum[i - 1]) / 0.5))
                for k in 0 ... n {
                    let t = Double(k) / Double(n), at = cum[i - 1] + t * (cum[i] - cum[i - 1]),
                        up: Double = (z[i - 1] + t * (z[i] - z[i - 1]) - h) / 0.5
                    let cost = abs(at - s) / 5 + up * up
                    if cost < best.cost - 1e-9 { best = (cost, at) }
                }
            }
            return best.at
        }
        /// Where its stairs are that high: the ones next to `s`, not further than one walks to them in a minute.
        func flight(_ h: Double, by s: Double) -> Double? {
            var best: Double?
            for i in 1 ..< max(1, cum.count) where z[i] != z[i - 1] && min(z[i], z[i - 1]) <= h && h <= max(
                z[i],
                z[i - 1]
            ) {
                let at = cum[i - 1] + (h - z[i - 1]) / (z[i] - z[i - 1]) * (cum[i] - cum[i - 1])
                if abs(at - s) < min(80, best.map { abs($0 - s) } ?? .infinity) { best = at }
            }
            return best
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
    /// Metres above the model's street of a height of 0, the last height, and the level that is about to be theirs.
    private var zero: Double?, heard: (height: Double, at: Double)?, rest: (
        height: Double,
        at: Double,
        isFast: Bool,
        isJump: Bool
    )?, coming: (level: Double, since: Double)?, other: (level: Double, since: Double)?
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
    private var heights: [(at: Double, height: Double, steps: Int)] = []

    init() {}

    /// Which stairs they are on the height tells better than steps do: the filter's guesses are to gather there (`IndoorSession.climbs`). Once each `Tuning.tells`.
    private(set) var stairs: Station3D.XY?
    private var toldAt: Double?

    // MARK: Where they are

    /// Their height over the model's street; nil: the air pressure says nothing.
    private mutating func height(_ m: Station3D.Model, _ a: Look) -> Double? {
        guard let r = a.reading, let h = r.height else { (zero, heard, rest) = (nil, nil, nil); return nil }
        // (after a gap they are where they were, not where the journey has them)
        if zero == nil { zero = m.z(floor ?? a.level) - h }
        hasHeard = true
        let g = R.prepare(m), was = heard
        let lifts = last.flatMap { l in g.nodes[g.EA[l.edge]].level == g.nodes[g.EB[l.edge]].level ? Self.lifts(
            g,
            m,
            near: l.point, within: Self.reach(a, T.around)
        ) : nil }
        // (a door, a train in the tunnel. The barometer speaks once a second, and is asked more often)
        let at = r.heightAt ?? a.now
        if let was, h != was.height {
            if at > was.at,
               abs(h - was.height) / max(0.3, at - was.at) >
               (lifts.map { $0.lift > T.lift } == true ? T.onFoot : T.jump)
            {
                zero! += was.height - h
                rest?.height += h - was.height
                rest?.isFast = true
                rest?.isJump = true
                for i in heights.indices { heights[i].height += h - was.height }
            }
            heard = (h, at)
        } else if was == nil { heard = (h, at) }
        heights = heights.filter { a.now - $0.at < T.longS + 0.5 } + [(a.now, h, a.reading!.steps)]
        if let held = hold(m, h, lifts, a) { return held }
        // (a gentle ramp rises hardly faster than the air pressure wavers: half way up it is no floor, unless they walk on level for longer)
        let isSlope = last.map { g.nodes[g.EA[$0.edge]].level != g.nodes[g.EB[$0.edge]].level } ?? false
        for (s, slow, wrong) in [(T.levelS, T.level, isSlope ? T.between : T.wrong), (T.longS, T.long, T.far)] {
            guard let floor, let k = heights.lastIndex(where: { a.now - $0.at >= s }), case let some = heights[k...],
                  r.steps - some.first!.steps >= Int(1.25 * s) || !r.counts else { continue }
            let n = Double(some.count), t = some.reduce(0) { $0 + $1.at } / n,
                mean = some.reduce(0) { $0 + $1.height } / n
            let climb = some.reduce(0) { $0 + ($1.at - t) * ($1.height - mean) } / some
                .reduce(0) { $0 + ($1.at - t) * ($1.at - t) }
            var d = m.z(floor) - zero! - mean
            // (half way between two floors: the one the filter is sure of)
            if s == T.longS, r.counts, r.estimate.levelProb > 0.9, r.estimate.level != floor,
               case let e = m.z(r.estimate.level) - zero! - mean, abs(e) < abs(d) { d = e }
            if abs(climb) < slow, abs(d) < wrong { zero! += d; break }
        }
        return zero! + h
    }

    /// Who takes no step and stands in no lift stays as high as they are, whatever the air pressure does: a train runs into a station below ground, a door opens. Where they stand is known to some ten
    /// metres only: a lift a little further off counts once the height stays at one of its floors. nil: the height as it is said.
    private mutating func hold(
        _ m: Station3D.Model,
        _ h: Double,
        _ lifts: (lift: Double, escalator: Double, z: [Double])?,
        _ a: Look
    ) -> Double? {
        guard a.reading!.counts, let lifts, lifts.lift > T.lift, let floor else { rest = nil; return nil }
        // (no lift does what the air pressure did just now: what is left of it is no floor either)
        func isFloor(_ d: Double) -> Bool {
            rest?.isJump != true && lifts.z.map { $0 - m.z(floor) }
                .contains { abs($0 - d) < min(
                    T.floor,
                    T.part * abs($0)
                ) }
        }
        func isRide(_ d: Double) -> Bool {
            rest?
                .isFast == false && abs(d) >= (lifts.escalator > T.lift ? T.rides : T.same) && lifts.z
                .map { $0 - m.z(floor) }.contains { $0 * d > 0 && abs(d) < abs($0) + T.floor }
        }
        guard steppedAt != a.now else {
            if let rest, a.now - rest.at > T.stands, heights.count > 1,
               case let d = heights[heights.count - 2].height - rest.height, abs(d) >= T.same, !isFloor(d),
               !isRide(d) { zero! -= d }
            rest = nil
            return nil
        }
        // (the height of the last step)
        if rest == nil { rest = (heights.dropLast().last?.height ?? h, steppedAt ?? a.now, false, false) }
        if let was = heights.last(where: { a.now - $0.at >= 2 && $0.at >= rest!.at }),
           abs(h - was.height) > T.escalator * (a.now - was.at) { rest!.isFast = true }
        let d = h - rest!.height
        guard abs(d) >= T.same else { return nil }
        let since = heights.filter { a.now - $0.at <= T.keeps }
        if a.now - (heights.first?.at ?? a.now) >= T.keeps, since.allSatisfy({ abs($0.height - h) < T.same }) {
            if !isFloor(d) { zero! -= d }
            rest = (h, a.now, false, false)
            return nil
        }
        if isRide(d) { return nil }
        return zero! + rest!.height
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

    /// Between two floors: the stairs, the ramp or the lift there, as far up as the height says.
    private func climb(
        _ m: Station3D.Model,
        _ g: R.Prepared,
        _ closed: [Bool],
        _ z: Double,
        _ cloud: Station3D.XY,
        _ a: Look
    ) -> Match? {
        guard let last, !m.levels.contains(where: { abs($0.z - z) < T.between }) else { return nil }
        let isStanding = a.reading?.counts == true ? a.now - (steppedAt ?? a.now) > 2.5 : nil
        var best: (cost: Double, match: Match)?
        for i in 0 ..< g.E where g.ok[i] && !closed[i] && g.comp[g.EA[i]] == g.main {
            let p = g.nodes[g.EA[i]], q = g.nodes[g.EB[i]], zp = g.nz[g.EA[i]], zq = g.nz[g.EB[i]]
            guard p.level != q.level, abs(zq - zp) > 0.2, z > min(zp, zq) - 0.3, z < max(zp, zq) + 0.3 else { continue }
            let t = min(1, max(0, (z - zp) / (zq - zp))), at = Station3D.XYL(
                p.x + t * (q.x - p.x),
                p.y + t * (q.y - p.y),
                p.level + t * (q.level - p.level)
            ), d = hypot(at.x - last.point.x, at.y - last.point.y)
            let c = hypot(at.x - cloud.x, at.y - cloud.y)
            let isOwn = isOn && line?.place(at.x, at.y, z, near: 0.7, high: 0.5, by: along) != nil
            // (and nobody is on stairs who is far from them by all the filter's guesses)
            guard min(c, d) < Self.reach(a, isOwn ? T.around : T.reach),
                  c < Self.reach(a, T.around + (a.reading?.estimate.sigma ?? 0)) else { continue }
            var cost = 0.5 * d + 0.7 * c
            if last.edge == i { cost -= 3 }
            // (the way's own, the more so the less the filter knows)
            if isOwn { cost -= 4 + max(0, (a.reading?.estimate.sigma ?? 0) - T.sharp) }
            // (in a lift nobody walks, and on stairs somebody does)
            if m.graph.edges[i].kind == "elevator" { cost += isStanding.map { $0 ? -6 : 6 } ?? 0 }
            if best == nil || cost < best!.cost { best = (cost, Match(point: at, edge: i, share: t)) }
        }
        return best?.match
    }

    /// Goes to the next level where the height and stairs beside them say so.
    private mutating func rise(
        _ m: Station3D.Model,
        _ g: R.Prepared,
        _ closed: [Bool],
        _ xy: Station3D.XY,
        _ off: Double,
        _ z: Double?,
        _ a: Look
    ) {
        guard let z else {
            // (no air pressure: what the filter makes of the steps, once it is sure of it)
            if let e = a.reading?.estimate,
               a.reading?.hasPressure == true { if e.levelProb > 0.8, isWalking(a) { floor = e.level } }
            else if !hasHeard {
                let journeys = m.levels.floor(of: a.level)
                if holds == nil || holds == journeys { (holds, floor) = (nil, journeys) }
            }
            return
        }
        let ids = m.levels.map(\.id).sorted()
        if let l = floor, abs(z - m.z(l)) < T.between { left = nil }
        for _ in ids {
            guard let l = floor, let i = ids.firstIndex(of: l), case let d = z - m.z(l), abs(d) > 0.8,
                  ids.indices.contains(i + (d > 0 ? 1 : -1)),
                  case let next = ids[i + (d > 0 ? 1 : -1)] else { coming = nil; break }
            // What leads there beside them, and to which level: a long flight passes some that nobody gets off at. That they are on it counts before all others.
            var near = false, n: Double?, isOwn = false
            for e in 0 ..< g.E where g.ok[e] && !closed[e] && !isOwn {
                let p = g.nodes[g.EA[e]], q = g.nodes[g.EB[e]]
                guard p.level != q.level, max(p.level, q.level) > min(l, next), min(p.level, q.level) < max(l, next),
                      R.segDist(
                          xy.x,
                          xy.y,
                          p.xy,
                          q.xy
                      ) < max(8, off + 4) else { continue }
                near = true
                let end = d > 0 ? max(p.level, q.level) : min(p.level, q.level)
                guard ids.contains(end) else { continue }
                isOwn = last?.edge == e
                if isOwn || n.map({ abs(end - l) < abs($0 - l) }) ?? true { n = end }
            }
            let to = n ?? next
            guard abs(d) > max(0.8, (to == left ? T.back : T.share) * abs(m.z(to) - m.z(l)))
            else { coming = nil; break }
            if coming?.level != to { coming = (to, a.now) }
            guard near || a.now - coming!.since > 4 && a.reading?.estimate.level == to else { break }
            (left, floor) = (l, to)
        }
        // (the journey had them on another level than they are: the filter finds that out by the way they walk)
        guard let e = a.reading?.estimate, e.level != floor, e.levelProb > 0.9, e.sigma < 10, coming == nil,
              isWalking(a) else { other = nil; return }
        if other?.level != e.level { other = (e.level, a.now) }
        if a.now - other!.since > 6 { (floor, zero, other) = (e.level, m.z(e.level) - (a.reading?.height ?? 0), nil) }
    }

    private func isWalking(_ a: Look) -> Bool {
        a.reading?.counts == true && a.now - (steppedAt ?? a.now) < 2.5
    }

    /// Where they are: along the way that is shown, or somewhere else on the graph.
    private enum Seen { case along(Double), beside(Match) }

    private mutating func locate(_ m: Station3D.Model, _ g: R.Prepared, _ z: Double?, _ a: Look) -> Seen? {
        // (without its steps the filter has them stand where they were, and is sure of it: then the fix and the height are all there is)
        let closed = g.closed(on: a.prefs.day ?? R.today()).mask, r = a.reading?.counts == true ? a.reading : nil
        // (a fix alone knows no level, and below ground nothing at all)
        guard r != nil || a.fix.accuracy >= 0 && a.fix.accuracy <= T
            .fixAcc && (z == nil ? holds ?? m.levels.floor(of: a.level) : floor!) >= 0
        else {
            guard z != nil else { return nil }
            rise(m, g, closed, last?.point.xy ?? m.toLocal(a.fix.coordinate), T.reach, z, a)
            guard let z, !m.levels.contains(where: { abs($0.z - z) < T.between }),
                  let at = line?.flight(z, by: along) else { return nil }
            isOn = true
            return .along(at)
        }
        let xy = r.map { Station3D.XY($0.estimate.x, $0.estimate.y) } ?? m.toLocal(a.fix.coordinate)
        rise(
            m,
            g,
            closed,
            last.map { hypot($0.point.x - xy.x, $0.point.y - xy.y) < 15 ? $0.point.xy : xy } ?? xy,
            r.map { Self.reach(a, min(20, $0.estimate.sigma)) } ?? a.fix.accuracy,
            z,
            a
        )
        guard let floor else { return nil }

        // the guesses, those at another height hardly count; not if none is at theirs
        let h = z ?? m.z(floor), near = r == nil ? max(T.near, a.fix.accuracy) : T.near
        var gs = r?.guesses ?? [.init(xy.x, xy.y, h, 1)]
        if z != nil {
            let all = gs.reduce(0) { $0 + $1.w }, here = gs.reduce(0) { $0 + (abs($1.z - h) < 1.6 ? $1.w : 0) }
            if here > 0.1 * all { for i in gs.indices { gs[i].w *= max(0.02, exp(-pow((gs[i].z - h) / 0.8, 2) / 2)) } }
        } else { for i in gs.indices where abs(gs[i].z - h) > T.high { gs[i].w *= 0.1 } }
        let isPast = isOn && isPastStairs(r?.steps)
        if isPast { for i in gs.indices where hypot(
            gs[i].x - (last?.point.x ?? .infinity),
            gs[i].y - (last?.point.y ?? .infinity)
        ) < 5 { gs[i].w *= 0.1 } }
        let total = gs.reduce(0) { $0 + $1.w }
        guard total > 0 else { return nil }

        // where most of them are, from where they were
        var c = SIMD2(xy.x, xy.y), inside = 0.0
        for from in [
            isPast || a.now - (seenAt ?? 0) > 5 ? nil : last.map { SIMD2($0.point.x, $0.point.y) },
            SIMD2(xy.x, xy.y)
        ].compactMap(\.self) where inside < T.sure * total {
            var at = from, here = 0.0
            for _ in 0 ..< 6 {
                var sum = SIMD2(0.0, 0.0)
                here = 0
                for p in gs where hypot(p.x - at.x, p.y - at.y) < T.round { sum += SIMD2(p.x, p.y) * p.w; here += p.w }
                if here > 0 { at = sum / here }
            }
            if here > inside { (c, inside) = (at, here) }
        }
        if let z, let hit = climb(m, g, closed, z, .init(c.x, c.y), a) {
            if a.now - (toldAt ?? -.infinity) >= T.tells, hypot(hit.point.x - c.x, hit.point.y - c.y) < T.round,
               !m.levels.contains(where: { abs($0.z - z) < T.flight })
            { (
                stairs,
                toldAt
            ) = (hit.point.xy, a.now) }
            if let at = line?
                .place(hit.point.x, hit.point.y, z, near: 2.5, high: 1.2, by: along) { isOn = true; return .along(at) }
            isOn = false
            return .beside(hit)
        }

        if let line, !isPast {
            var on: [(at: Double, w: Double)] = [], share = 0.0
            for p in gs
                where p
                .w > 0
            { if let at = line.place(p.x, p.y, z ?? p.z, near: near, high: T.high, by: along) { on.append((
                at,
                p.w
            )); share += p.w } }
            if share >= (isOn ? T.isOff : T.isOn) * total {
                on.sort { $0.at < $1.at }
                var w = 0.0
                let mid = on.first { w += $0.w; return w >= share / 2 }!.at
                isOn = true
                return .along(z.map { line.place(high: $0, by: mid) } ?? mid)
            }
        }
        guard inside >= (isOn ? T.surer : T.sure) * total else { return nil }
        // (what they can have come to without another level, and all else)
        let theirs = last
            .flatMap { l in
                z != nil && g.nodes[g.EA[l.edge]].level == g.nodes[g.EB[l.edge]].level && m.levels
                    .floor(of: l.point.level) == floor ? g.flat[g.EA[l.edge]] : nil
            }
        var best: (score: Double, match: Match)?, own: (score: Double, match: Match)?
        for i in 0 ..< g.E where g.ok[i] && !closed[i] && g.comp[g.EA[i]] == g.main {
            let p = g.nodes[g.EA[i]], q = g.nodes[g.EB[i]], dx = q.x - p.x, dy = q.y - p.y, isFlat = p.level == q.level
            var t = ((c.x - p.x) * dx + (c.y - p.y) * dy) / max(0.001, dx * dx + dy * dy)
            if !isFlat, z != nil,
               abs(g.nz[g.EB[i]] - g.nz[g.EA[i]]) > 0.2 { t = (h - g.nz[g.EA[i]]) / (g.nz[g.EB[i]] - g.nz[g.EA[i]]) }
            t = min(1, max(0, t))
            let at = Station3D.XYL(p.x + t * dx, p.y + t * dy, p.level + t * (q.level - p.level)), high = m.z(at.level),
                d = hypot(
                    at.x - c.x,
                    at.y - c.y
                )
            let isTheirs = isFlat && g.flat[g.EA[i]] == theirs
            guard d <= (isTheirs ? T.beside : 10),
                  isFlat ? m.levels.floor(of: at.level) == floor : z == nil ? m.levels
                      .floor(of: at.level) == floor : abs(high - h) < 0.8 else { continue }
            var score = d + (z == nil ? isFlat ? 0 : 1 : 4 * min(4, abs(high - h)))
            if let last { score += 0.1 * hypot(last.point.x - at.x, last.point.y - at.y) - (last.edge == i ? 0.6 : 0) }
            if d <= 10, best == nil || score < best!.score { best = (score, Match(point: at, edge: i, share: t)) }
            if isTheirs, own == nil || score < own!.score { own = (score, Match(point: at, edge: i, share: t)) }
        }
        if let own, let b = best, g.nodes[g.EA[b.match.edge]].level == g.nodes[g.EB[b.match.edge]].level,
           g.flat[g.EA[b.match.edge]] != theirs
        {
            if elsewhere == nil { elsewhere = a.now }
            if a.now - elsewhere! < T.wrongly || r.map({ $0.estimate.sigma > 8 }) ?? false { best = own }
        } else { elsewhere = nil; if best == nil { best = own } }
        guard let best else { return nil }
        // (still on the way, and only the guesses are beside it)
        if let own, own.match.edge == best.match.edge, line?.goal.isEmpty == false || !isThere, let at = line?.place(
            best.match.point.x,
            best.match.point.y,
            h,
            near: 1,
            high: T.high,
            by: along
        ), abs(at - along) < T.beside { return .along(at) }
        isOn = false
        return .beside(best.match)
    }

    /// They walk and walk, and are no further than the foot of the stairs the way takes.
    private func isPastStairs(_ n: Int?) -> Bool {
        guard let n, let line, let stepsThen, n - stepsThen >= T.past,
              let i = line.cum.indices.dropFirst()
                  .first(where: { line.z[$0] != line.z[$0 - 1] && line.cum[$0] > along - 1 }) else { return false }
        return line.cum[i - 1] - along < 4
    }

    /// (weather and doors move the pressure slowly: on a level floor it is that floor's height)
    private mutating func settle(_ m: Station3D.Model, _ g: R.Prepared, _ hit: Match, _ dt: Double) {
        func isFlat(_ e: Int) -> Bool {
            g.nodes[g.EA[e]].level == g.nodes[g.EB[e]].level
        }
        guard let zero, let h = heard?.height, let last, isFlat(hit.edge), isFlat(last.edge),
              case let d = m.z(hit.point.level) - zero - h, abs(d) < 1 else { return }
        self.zero = zero + max(-T.drift * dt, min(T.drift * dt, d))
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
        (told, floor, holds, last, rest, coming, other, left) = (t, t.level, t.level, nil, nil, nil, nil, nil)
        zero = a.reading?.height.map { m.z(t.level) - $0 }
        (heights, heldAt, elsewhere, offSince, changed) = ([], nil, nil, nil, [])
        (isOn, isThere, lookedAt) = (false, false, a.now)
        guard let hit = nearest(p, on: t.level, m, g, a) else { return nil }
        (last, seenAt) = (hit, a.now)
        if let line, let at = line.place(
            hit.point.x, hit.point.y, m.z(t.level), near: T.near, high: T.high, by: along
        ) {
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
    private func nearest(_ p: Station3D.XY, on level: Double, _ m: Station3D.Model, _ g: R.Prepared,
                         _ a: Look) -> Match?
    {
        let closed = g.closed(on: a.prefs.day ?? R.today()).mask
        var best: (d: Double, match: Match)?
        for i in 0 ..< g.E where g.ok[i] && !closed[i] && g.comp[g.EA[i]] == g.main {
            let u = g.nodes[g.EA[i]], v = g.nodes[g.EB[i]], dx = v.x - u.x, dy = v.y - u.y
            guard u.level == v.level, m.levels.floor(of: u.level) == level else { continue }
            let t = min(1, max(0, ((p.x - u.x) * dx + (p.y - u.y) * dy) / max(0.001, dx * dx + dy * dy))),
                at = Station3D.XYL(u.x + t * dx, u.y + t * dy, u.level), d = hypot(at.x - p.x, at.y - p.y)
            if d <= T.about, best.map({ d < $0.d }) ?? true { best = (d, Match(point: at, edge: i, share: t)) }
        }
        return best?.match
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
        seenAt = a.now
        switch seen {
        case .along(let at):
            offSince = nil
            if joined == nil { (along, furthest, joined) = (at, at, at) }
            // (what was wrong is made good soon, but nobody jumps)
            if at > along || along - at > T.still { along += max(
                -T.speed * dt - 0.5,
                min(T.speed * dt + 0.5, at - along)
            ) }
            if along > furthest + 0.3 || stepsThen == nil { stepsThen = a.reading?.steps }
            furthest = max(furthest, along)
            if let hit = line?.match(along, zero.flatMap { z in heard.map { z + $0.height } }, g) { settle(
                m,
                g,
                hit,
                dt
            ); last = hit }
            isThere = last.map { line!.isGoal($0.edge, g) } ?? false
            return .on(along)
        case .beside(let hit):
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
                // (without the sensors a fix drifts to the next platform and stays there for seconds: who has come to the end of the way has arrived)
                if a.reading?.counts != true, furthest >= length - T.end, let end = line.route.points.last,
                   m.levels.floor(of: end.level) == floor,
                   hypot(end.x - hit.point.x, end.y - hit.point.y) < T.about { offSince = nil; return .on(along) }
                // (who has been there, or has a way along this platform already, waits, walks up and down, and gets on somewhere else)
                if isThere,
                   furthest >= length - T.end || line
                       .isGoal(line.route.edges.first ?? -1, g) { offSince = nil; return .on(along) }
                if let end = line.route.points.last, line.goal.isEmpty, furthest >= length - T.end,
                   m.levels.floor(of: end.level) == floor,
                   hypot(end.x - hit.point.x, end.y - hit.point.y) < T.about { offSince = nil; return .on(along) }
                if let end = line.route.points.last, m.levels.floor(of: end.level) == floor, hypot(
                    end.x - hit.point.x,
                    end.y - hit.point.y
                ) < T.end { return .on(along) }
                if changedLately(a.now) > T.usual || !isOnOtherStairs(hit, m, g, a) {
                    offSince = offSince ?? a.now
                    if a.now - offSince! < patience(a) { return joined == nil ? nil : .on(along) }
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
                levels: past.map { m.levels.number($0.level) }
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

    /// Half a flight up or down where the way does not go: there is nothing to wait for.
    private func changedLately(_ now: Double) -> Int {
        changed.count { now - $0 < T.often }
    }
    /// So long they have to be beside the way (s) before another one is worked out.
    private func patience(_ a: Look) -> Double {
        guard joined != nil else { return T.offAtFirst }
        // (some are somebody who goes their own way, however sure the filter is: more of them are to and fro)
        let some = changedLately(a.now), many = min(T.calm, T.again * Double(max(0, some - T.usual)))
        guard let r = a.reading, r.counts else { return T.offByFix + many }
        let off = min(T.offAtMost, T.off + T.unsure * max(0, r.estimate.sigma - T.sharp))
        guard r.estimate.sigma > T.lost else { return off + many }
        return min(T.calm, off + T.again * Double(some))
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
    /// Metres that are a walk and no wavering, and how long they still count as walking (s).
    private static let goesM = 2.0, goesS = 30.0
    /// The station sees them walk: they are in no vehicle, whatever has left by now, and need no fix.
    func walksInside(_ i: Int, now: Double) -> Bool {
        isStationMatched(i, now: now) && now - stationMatch!.walked.at < Self.goesS
    }
    /// They are further on walk `i` than where it begins, or the station says where they are on it.
    func hasWalkedOn(_ i: Int, now: Double) -> Bool {
        isStationMatched(i, now: now) || track.map { $0.i > i || $0.i == i && $0.kmIn > 0.01 } == true
    }
    /// The last fix, for the station to go by; nil: it says that they ride. One from before they got off, or an old one, says nothing of that:
    /// below ground the next may not come for minutes.
    func stationFix(now: Double) -> LiveFix? {
        guard var fix = taken, let position else { return nil }
        fix.coordinate = position
        if let gotOff, fix.time / 1000 < gotOff.off.t {
            (fix.coordinate, fix.accuracy, fix.speed) = (
                shownPosition(now: now) ?? position,
                max(fix.accuracy, 50),
                nil
            )
        } else if fixAge(now: now) > T.watchMs { fix.speed = nil }
        return fix.speed ?? 0 < Self.ridesMps ? fix : nil
    }
    /// Nobody walks as fast (m/s).
    private static let ridesMps = 4.0
    func isStationMatched(_ i: Int,
                          now: Double) -> Bool
    {
        // (on the way to another platform by now what was said of the one before is over)
        stationMatch.map { $0.step == i && now - $0.at < Self.stationHoldS && $0.goal == boardingKey(i + 1) } ?? false
    }

    /// They are so far along the station's way of walk `i` (metres of the way inside).
    /// `isThere`: on the platform it goes to; `isElsewhere`: surely on another one, or on another level; `level`: the one they are on, as the walk has it.
    mutating func stationAlong(
        _ metres: Double,
        step i: Int,
        now: Double,
        isThere: Bool = false,
        isElsewhere: Bool = false,
        level: Double? = nil
    ) {
        guard let t = track, t.i == i, !t.arrived, t.missed == nil else { return }
        let was = stationMatch.flatMap { $0.step == i ? $0.walked : nil }
        stationMatch = .init(
            step: i, at: now, goal: boardingKey(i + 1), isThere: isThere, isElsewhere: isElsewhere, level: level,
            walked: was.flatMap { abs($0.metres - metres) < Self.goesM ? $0 : nil } ?? (metres, now)
        )
        stand(
            i,
            atKm: isThere && isAtBoarding(i) ? layout.lens[i] : walkedKm(i) + trip.steps[i]
                .stationFromKm + metres / 1000,
            now: now
        )
        if let r = trip.steps[i]
            .reroute { trip.steps[i].reroute!.eta = now + max(0, layout.lens[i] - track!.kmIn) * 1000 * r.sPerM }
        trip.applyLiveTimes(at: track!.snap.place, now: now)
    }
    private mutating func stand(_ i: Int, atKm km: Double, now: Double) {
        let km = min(km, layout.lens[i]), snap = TripSnap(cost: 0, d: 0, i: i, kmIn: km, km: layout.km0[i] + km)
        track = TrackState(snap: snap, version: version, onRoute: true, lastOn: snap.place)
        // (they have got off, also where no fix says so below ground)
        lastSeen = (i, km, now)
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
        stationMatch = .init(
            step: i, at: now, goal: boardingKey(i + 1), isThere: isThere, isElsewhere: isElsewhere, level: level,
            walked: (0, now)
        )
        stand(i, atKm: walkedKm(i), now: now)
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
