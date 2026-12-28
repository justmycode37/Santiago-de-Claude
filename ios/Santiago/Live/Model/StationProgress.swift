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
        /// Seconds.
        var now: Double
    }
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
        /// Metres back that are none, and as fast as they are taken along the way at most (m/s).
        static let still = 3.0, speed = 4.0
        /// So near its end (m) a way is not worked out again.
        static let end = 12.0
        /// So much of the height to the next level is gone when one is on it; and so much of it to be on the last one again, for who turns round on the stairs.
        static let share = 0.4, back = 0.7
        /// What the air pressure may drift by itself, m/s; faster than this (m/s) no stairs and no lift go.
        static let drift = 0.03, jump = 2.5
        /// So far (m) from every floor's height they are between two of them; stairs and lifts have to begin this near (m) to where they were.
        static let between = 0.7, reach = 14.0
        /// So far (m) from every floor there is no doubt which stairs they are on: the filter is told, so often (s).
        static let flight = 1.2, tells = 1.5
        /// Walking on for so long (s), up or down by less than so much (m/s), is walking on a floor: its height is theirs, if it is not further off than this (m). (A model's heights are not the station's to the metre.)
        static let level = 0.08, levelS = 4.0, wrong = 1.6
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
        init(_ r: R.Route, _ m: Station3D.Model, isTheirs: Bool = false) {
            (route, self.isTheirs) = (r, isTheirs)
            cum = r.points.indices.reduce(into: []) { c, i in c.append(i == 0 ? 0 : c[i - 1] + hypot(r.points[i].x - r.points[i - 1].x, r.points[i].y - r.points[i - 1].y)) }
            z = r.points.map { m.z($0.level) }
        }
        /// How far along it something is, and how far beside it; of two such places the one nearer to `s`. nil: not within `near` and `high`.
        func place(_ x: Double, _ y: Double, _ h: Double, near: Double, high: Double, by s: Double) -> Double? {
            var best: (cost: Double, at: Double)?
            for i in 1..<max(1, cum.count) {
                let a = route.points[i - 1], b = route.points[i], dx = b.x - a.x, dy = b.y - a.y, l2 = dx * dx + dy * dy
                let t = l2 > 1e-6 ? min(1, max(0, ((x - a.x) * dx + (y - a.y) * dy) / l2)) : z[i] == z[i - 1] ? 0 : min(1, max(0, (h - z[i - 1]) / (z[i] - z[i - 1])))
                let d = hypot(a.x + t * dx - x, a.y + t * dy - y), v = abs(z[i - 1] + t * (z[i] - z[i - 1]) - h)
                guard d <= (isTheirs && i == 1 && t == 0 ? min(near, 2.5) : near), v <= high else { continue }
                let at = cum[i - 1] + t * (cum[i] - cum[i - 1]), cost = d + v + 0.1 * abs(at - s)
                if best.map({ cost < $0.cost }) ?? true { best = (cost, at) }
            }
            return best?.at
        }
        /// Where the height says they are, some metres around `s`: on stairs nothing tells it better.
        func place(high h: Double, by s: Double) -> Double {
            var best = (cost: Double.infinity, at: s)
            for i in 1..<max(1, cum.count) where cum[i] >= s - 14 && cum[i - 1] <= s + 14 {
                let n = max(1, Int((cum[i] - cum[i - 1]) / 0.5))
                for k in 0...n {
                    let t = Double(k) / Double(n), at = cum[i - 1] + t * (cum[i] - cum[i - 1]), up: Double = (z[i - 1] + t * (z[i] - z[i - 1]) - h) / 0.5
                    let cost = abs(at - s) / 5 + up * up
                    if cost < best.cost - 1e-9 { best = (cost, at) }
                }
            }
            return best.at
        }
        /// The place on the graph so far along; at a lift by its height.
        func match(_ s: Double, _ h: Double?, _ g: R.Prepared) -> Match? {
            let hits = (1..<max(1, cum.count)).filter { (i: Int) -> Bool in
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
            if len > 1e-3 { t = (s - cum[i - 1]) / len } else if let h, up != 0 { t = min(1, max(0, (h - z[i - 1]) / up)) }
            let p = Station3D.XYL(a.x + t * (b.x - a.x), a.y + t * (b.y - a.y), a.level + t * (b.level - a.level)), e = route.edges[i - 1]
            let u = g.nodes[g.EA[e]], v = g.nodes[g.EB[e]], dx = v.x - u.x, dy = v.y - u.y, l2 = dx * dx + dy * dy
            var share = 0.0
            if l2 > 1e-6 { share = ((p.x - u.x) * dx + (p.y - u.y) * dy) / l2 } else if u.level != v.level { share = (p.level - u.level) / (v.level - u.level) }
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
    private var isOn = false, offSince: Double?, lookedAt: Double?, seenAt: Double?
    /// Metres above the model's street of a height of 0, the last height, and the level that is about to be theirs.
    private var zero: Double?, heard: (height: Double, at: Double)?, coming: (level: Double, since: Double)?, other: (level: Double, since: Double)?
    /// The level they came from, while they are still on the stairs between.
    private var left: Double?
    /// The steps they had made when they last came further along.
    private var stepsThen: Int?
    private var steps: Int?, steppedAt: Double?, heldAt: (height: Double?, at: Double)?
    private var heights: [(at: Double, height: Double, steps: Int)] = []

    init() {}

    /// Which stairs they are on the height tells better than steps do: the filter's guesses are to gather there (`IndoorSession.climbs`). Once each `Tuning.tells`.
    private(set) var stairs: Station3D.XY?
    private var toldAt: Double?

    // MARK: Where they are

    /// Their height over the model's street; nil: the air pressure says nothing.
    private mutating func height(_ m: Station3D.Model, _ a: Look) -> Double? {
        guard let h = a.reading?.height else { (zero, heard) = (nil, nil); return nil }
        if zero == nil { zero = m.z(a.level) - h }
        // (a door, a train in the tunnel)
        if let heard, a.now > heard.at, abs(h - heard.height) / max(0.3, a.now - heard.at) > T.jump { zero! += heard.height - h }
        heard = (h, a.now)
        heights = heights.filter { a.now - $0.at < T.levelS + 0.5 } + [(a.now, h, a.reading!.steps)]
        if let floor, let first = heights.first, a.now - first.at >= T.levelS, a.reading!.steps - first.steps >= 5 {
            let n = Double(heights.count), t = heights.reduce(0) { $0 + $1.at } / n, mean = heights.reduce(0) { $0 + $1.height } / n
            let climb = heights.reduce(0) { $0 + ($1.at - t) * ($1.height - mean) } / heights.reduce(0) { $0 + ($1.at - t) * ($1.at - t) }, d = m.z(floor) - zero! - mean
            if abs(climb) < T.level, abs(d) < T.wrong { zero! += d }
        }
        return zero! + h
    }

    /// Between two floors: the stairs, the ramp or the lift there, as far up as the height says.
    private func climb(_ m: Station3D.Model, _ g: R.Prepared, _ closed: [Bool], _ z: Double, _ cloud: Station3D.XY, _ a: Look) -> Match? {
        guard let last, !m.levels.contains(where: { abs($0.z - z) < T.between }) else { return nil }
        let isStanding = a.now - (steppedAt ?? a.now) > 2.5
        var best: (cost: Double, match: Match)?
        for i in 0..<g.E where g.ok[i] && !closed[i] && g.comp[g.EA[i]] == g.main {
            let p = g.nodes[g.EA[i]], q = g.nodes[g.EB[i]], zp = g.nz[g.EA[i]], zq = g.nz[g.EB[i]]
            guard p.level != q.level, abs(zq - zp) > 0.2, z > min(zp, zq) - 0.3, z < max(zp, zq) + 0.3 else { continue }
            let t = min(1, max(0, (z - zp) / (zq - zp))), at = Station3D.XYL(p.x + t * (q.x - p.x), p.y + t * (q.y - p.y), p.level + t * (q.level - p.level)), d = hypot(at.x - last.point.x, at.y - last.point.y)
            let c = hypot(at.x - cloud.x, at.y - cloud.y)
            guard min(c, d) < T.reach else { continue }
            var cost = 0.5 * d + 0.7 * c
            if last.edge == i { cost -= 3 }
            if isOn, line?.place(at.x, at.y, z, near: 0.7, high: 0.5, by: along) != nil { cost -= 4 }
            // (in a lift nobody walks, and on stairs somebody does)
            if m.graph.edges[i].kind == "elevator" { cost += isStanding ? -6 : 6 }
            if best == nil || cost < best!.cost { best = (cost, Match(point: at, edge: i, share: t)) }
        }
        return best?.match
    }

    /// Goes to the next level where the height and stairs beside them say so.
    private mutating func rise(_ m: Station3D.Model, _ g: R.Prepared, _ closed: [Bool], _ xy: Station3D.XY, _ off: Double, _ z: Double?, _ a: Look) {
        guard let z else {
            // (no air pressure: what the filter makes of the steps, once it is sure of it)
            if let e = a.reading?.estimate, a.reading?.hasPressure == true { if e.levelProb > 0.8 { floor = e.level } } else { floor = m.levels.floor(of: a.level) }
            return
        }
        let ids = m.levels.map(\.id).sorted()
        if let l = floor, abs(z - m.z(l)) < T.between { left = nil }
        for _ in ids {
            guard let l = floor, let i = ids.firstIndex(of: l), case let d = z - m.z(l), abs(d) > 0.8, ids.indices.contains(i + (d > 0 ? 1 : -1)), case let next = ids[i + (d > 0 ? 1 : -1)] else { coming = nil; break }
            // What leads there beside them, and to which level: a long flight passes some that nobody gets off at. That they are on it counts before all others.
            var near = false, n: Double?, isOwn = false
            for e in 0..<g.E where g.ok[e] && !closed[e] && !isOwn {
                let p = g.nodes[g.EA[e]], q = g.nodes[g.EB[e]]
                guard p.level != q.level, max(p.level, q.level) > min(l, next), min(p.level, q.level) < max(l, next), R.segDist(xy.x, xy.y, p.xy, q.xy) < max(8, off + 4) else { continue }
                near = true
                let end = d > 0 ? max(p.level, q.level) : min(p.level, q.level)
                guard ids.contains(end) else { continue }
                isOwn = last?.edge == e
                if isOwn || n.map({ abs(end - l) < abs($0 - l) }) ?? true { n = end }
            }
            let to = n ?? next
            guard abs(d) > max(0.8, (to == left ? T.back : T.share) * abs(m.z(to) - m.z(l))) else { coming = nil; break }
            if coming?.level != to { coming = (to, a.now) }
            guard near || a.now - coming!.since > 4 && a.reading?.estimate.level == to else { break }
            (left, floor) = (l, to)
        }
        // (the journey had them on another level than they are: the filter finds that out by the way they walk)
        guard let e = a.reading?.estimate, e.level != floor, e.levelProb > 0.9, e.sigma < 10, coming == nil else { other = nil; return }
        if other?.level != e.level { other = (e.level, a.now) }
        if a.now - other!.since > 6 { (floor, zero, other) = (e.level, m.z(e.level) - (a.reading?.height ?? 0), nil) }
    }

    /// Where they are: along the way that is shown, or somewhere else on the graph.
    private enum Seen { case along(Double), beside(Match) }

    private mutating func locate(_ m: Station3D.Model, _ g: R.Prepared, _ a: Look) -> Seen? {
        let closed = g.closed(on: a.prefs.day ?? R.today()).mask, r = a.reading
        if floor == nil { floor = m.levels.floor(of: a.level) }
        let z = height(m, a)
        // (a fix alone knows no level, and below ground nothing at all)
        guard r != nil || a.fix.accuracy >= 0 && a.fix.accuracy <= T.fixAcc && m.levels.floor(of: a.level) >= 0 else { return nil }
        let xy = r.map { Station3D.XY($0.estimate.x, $0.estimate.y) } ?? m.toLocal(a.fix.coordinate)
        rise(m, g, closed, last.map { hypot($0.point.x - xy.x, $0.point.y - xy.y) < 15 ? $0.point.xy : xy } ?? xy, r.map { min(20, $0.estimate.sigma) } ?? a.fix.accuracy, z, a)
        guard let floor else { return nil }

        // the guesses, those at another height hardly count; not if none is at theirs
        let h = z ?? m.z(floor), near = r == nil ? max(T.near, a.fix.accuracy) : T.near
        var gs = r?.guesses ?? [.init(xy.x, xy.y, h, 1)]
        if z != nil {
            let all = gs.reduce(0) { $0 + $1.w }, here = gs.reduce(0) { $0 + (abs($1.z - h) < 1.6 ? $1.w : 0) }
            if here > 0.1 * all { for i in gs.indices { gs[i].w *= max(0.02, exp(-pow((gs[i].z - h) / 0.8, 2) / 2)) } }
        } else { for i in gs.indices where abs(gs[i].z - h) > T.high { gs[i].w *= 0.1 } }
        let isPast = isOn && isPastStairs(r?.steps)
        if isPast { for i in gs.indices where hypot(gs[i].x - (last?.point.x ?? .infinity), gs[i].y - (last?.point.y ?? .infinity)) < 5 { gs[i].w *= 0.1 } }
        let total = gs.reduce(0) { $0 + $1.w }
        guard total > 0 else { return nil }

        // where most of them are, from where they were
        var c = SIMD2(xy.x, xy.y), inside = 0.0
        for from in [isPast || a.now - (seenAt ?? 0) > 5 ? nil : last.map { SIMD2($0.point.x, $0.point.y) }, SIMD2(xy.x, xy.y)].compactMap(\.self) where inside < T.sure * total {
            var at = from, here = 0.0
            for _ in 0..<6 {
                var sum = SIMD2(0.0, 0.0)
                here = 0
                for p in gs where hypot(p.x - at.x, p.y - at.y) < T.round { sum += SIMD2(p.x, p.y) * p.w; here += p.w }
                if here > 0 { at = sum / here }
            }
            if here > inside { (c, inside) = (at, here) }
        }
        if let z, let hit = climb(m, g, closed, z, .init(c.x, c.y), a) {
            if a.now - (toldAt ?? -.infinity) >= T.tells, hypot(hit.point.x - c.x, hit.point.y - c.y) < T.round, !m.levels.contains(where: { abs($0.z - z) < T.flight }) { (stairs, toldAt) = (hit.point.xy, a.now) }
            if let at = line?.place(hit.point.x, hit.point.y, z, near: 2.5, high: 1.2, by: along) { isOn = true; return .along(at) }
            isOn = false
            return .beside(hit)
        }

        if let line, !isPast {
            var on: [(at: Double, w: Double)] = [], share = 0.0
            for p in gs where p.w > 0 { if let at = line.place(p.x, p.y, z ?? p.z, near: near, high: T.high, by: along) { on.append((at, p.w)); share += p.w } }
            if share >= (isOn ? T.isOff : T.isOn) * total {
                on.sort { $0.at < $1.at }
                var w = 0.0
                let mid = on.first { w += $0.w; return w >= share / 2 }!.at
                isOn = true
                return .along(z.map { line.place(high: $0, by: mid) } ?? mid)
            }
        }
        guard inside >= (isOn ? T.surer : T.sure) * total else { return nil }
        var best: (score: Double, match: Match)?
        for i in 0..<g.E where g.ok[i] && !closed[i] && g.comp[g.EA[i]] == g.main {
            let p = g.nodes[g.EA[i]], q = g.nodes[g.EB[i]], dx = q.x - p.x, dy = q.y - p.y, isFlat = p.level == q.level
            var t = ((c.x - p.x) * dx + (c.y - p.y) * dy) / max(0.001, dx * dx + dy * dy)
            if !isFlat, z != nil, abs(g.nz[g.EB[i]] - g.nz[g.EA[i]]) > 0.2 { t = (h - g.nz[g.EA[i]]) / (g.nz[g.EB[i]] - g.nz[g.EA[i]]) }
            t = min(1, max(0, t))
            let at = Station3D.XYL(p.x + t * dx, p.y + t * dy, p.level + t * (q.level - p.level)), high = m.z(at.level), d = hypot(at.x - c.x, at.y - c.y)
            guard d <= 10, isFlat ? m.levels.floor(of: at.level) == floor : z == nil ? m.levels.floor(of: at.level) == floor : abs(high - h) < 0.8 else { continue }
            var score = d + (z == nil ? isFlat ? 0 : 1 : 4 * min(4, abs(high - h)))
            if let last { score += 0.1 * hypot(last.point.x - at.x, last.point.y - at.y) - (last.edge == i ? 0.6 : 0) }
            if best == nil || score < best!.score { best = (score, Match(point: at, edge: i, share: t)) }
        }
        guard let best else { return nil }
        isOn = false
        return .beside(best.match)
    }

    /// They walk and walk, and are no further than the foot of the stairs the way takes.
    private func isPastStairs(_ n: Int?) -> Bool {
        guard let n, let line, let stepsThen, n - stepsThen >= T.past, let i = line.cum.indices.dropFirst().first(where: { line.z[$0] != line.z[$0 - 1] && line.cum[$0] > along - 1 }) else { return false }
        return line.cum[i - 1] - along < 4
    }

    /// (weather and doors move the pressure slowly: on a level floor it is that floor's height)
    private mutating func settle(_ m: Station3D.Model, _ g: R.Prepared, _ hit: Match, _ dt: Double) {
        func isFlat(_ e: Int) -> Bool { g.nodes[g.EA[e]].level == g.nodes[g.EB[e]].level }
        guard let zero, let h = heard?.height, let last, isFlat(hit.edge), isFlat(last.edge), case let d = m.z(hit.point.level) - zero - h, abs(d) < 1 else { return }
        self.zero = zero + max(-T.drift * dt, min(T.drift * dt, d))
    }

    /// The way's length in plan.
    var length: Double { line?.cum.last ?? 0 }

    // MARK: The way on

    /// One look. nil: nobody can tell, and all stays as it is.
    mutating func look(_ a: Look, in m: Station3D.Model) -> News? {
        let g = R.prepare(m)
        stairs = nil
        if target != a.to || settings != a.prefs {
            // (another platform by now, or other wishes: the way that is shown is no more)
            let isFirst = target == nil
            (target, settings, offSince, isOn) = (a.to, a.prefs, nil, false)
            line = isFirst && a.isShown ? R.route(m, from: a.from.endpoint(in: m), to: a.to.endpoint(in: m), prefs: a.prefs).map { Line($0, m) } : nil
            isOn = line != nil
        }
        // (they stand)
        if let r = a.reading, line != nil, isOn, r.steps == steps, let held = heldAt, a.now - held.at < T.hold, abs((r.height ?? 0) - (held.height ?? 0)) < 0.4 { return .on(along) }
        if a.reading?.steps != steps { steppedAt = a.now }
        (steps, heldAt) = (a.reading?.steps, a.reading.map { ($0.height, a.now) })
        let dt = min(3, lookedAt.map { max(0, a.now - $0) } ?? 0)
        lookedAt = a.now
        guard let seen = locate(m, g, a) else { return nil }
        seenAt = a.now
        switch seen {
        case .along(let at):
            offSince = nil
            if joined == nil { (along, furthest, joined) = (at, at, at) }
            // (what was wrong is made good soon, but nobody jumps)
            if at > along || along - at > T.still { along += max(-T.speed * dt - 0.5, min(T.speed * dt + 0.5, at - along)) }
            if along > furthest + 0.3 || stepsThen == nil { stepsThen = a.reading?.steps }
            furthest = max(furthest, along)
            if let hit = line?.match(along, zero.flatMap { z in heard.map { z + $0.height } }, g) { settle(m, g, hit, dt); last = hit }
            return .on(along)
        case .beside(let hit):
            settle(m, g, hit, dt)
            last = hit
            if let line {
                if let end = line.route.points.last, m.levels.floor(of: end.level) == floor, hypot(end.x - hit.point.x, end.y - hit.point.y) < T.end { return .on(along) }
                if !isOnOtherStairs(hit, m, g, a) {
                    offSince = offSince ?? a.now
                    if a.now - offSince! < (joined == nil ? T.offAtFirst : a.reading == nil ? T.offByFix : T.off) { return joined == nil ? nil : .on(along) }
                }
            }
            return anew(hit, m, g, a)
        }
    }

    private mutating func anew(_ hit: Match, _ m: Station3D.Model, _ g: R.Prepared, _ a: Look) -> News? {
        guard var new = R.route(m, from: hit.endpoint, to: a.to.endpoint(in: m), prefs: a.prefs), !new.incomplete, !new.throughClosed, new.points.count > 1 else { return nil }
        if new.same {
            // (they are there already, by a way of their own)
            let p = g.nodes[g.EA[hit.edge]], q = g.nodes[g.EB[hit.edge]], len = max(0.01, hypot(q.x - p.x, q.y - p.y)), s = hit.share < 0.5 ? 1.0 : -1
            guard p.level == q.level else { return nil }
            new.points[1] = .init(hit.point.x + s * (q.x - p.x) / len, hit.point.y + s * (q.y - p.y) / len, hit.point.level)
            (new.dists, new.edges, new.length, new.seconds) = ([0, 1], [hit.edge], 1, 1)
        }
        // (behind them: the way as far as they were on it, there and back, and from it to where they are)
        var past: [Station3D.XYL] = []
        if let line, let joined {
            past = furthest - along > 2 * T.still ? line.points(joined, furthest, g) + line.points(furthest, along, g).dropFirst() : line.points(joined, along, g)
            if let left = line.match(along, nil, g) { past += Self.path(m, left, hit, a.prefs.day).dropFirst() }
        }
        let way = Way(walk: StationWalks.walk(in: m, route: new), past: past.count < 2 ? nil : WalkedPiece(coordinates: past.map { m.toCoordinate($0.xy) }, levels: past.map { m.levels.number($0.level) }), joined: joined)
        (line, along, furthest, joined, offSince, isOn, stepsThen) = (Line(new, m, isTheirs: true), 0, 0, 0, nil, true, a.reading?.steps)
        return .way(way)
    }

    /// Half a flight up or down where the way does not go: there is nothing to wait for.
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

nonisolated extension TripFollower {
    /// So long what the station said of them holds (s): a fix beside it, tens of metres off below ground, takes them nowhere meanwhile.
    static let stationHoldS = 3.0
    func isStationMatched(_ i: Int, now: Double) -> Bool { stationMatch.map { $0.step == i && now - $0.at < Self.stationHoldS } ?? false }

    /// They are so far along the station's way of walk `i` (metres of the way inside).
    mutating func stationAlong(_ metres: Double, step i: Int, now: Double) {
        guard let t = track, t.i == i, !t.arrived, t.missed == nil else { return }
        stationMatch = (i, now)
        stand(i, atKm: walkedKm(i) + trip.steps[i].stationFromKm + metres / 1000)
        if let r = trip.steps[i].reroute { trip.steps[i].reroute!.eta = now + max(0, layout.lens[i] - track!.kmIn) * 1000 * r.sPerM }
        trip.applyLiveTimes(at: track!.snap.place, now: now)
    }
    private mutating func stand(_ i: Int, atKm km: Double) {
        let km = min(km, layout.lens[i]), snap = TripSnap(cost: 0, d: 0, i: i, kmIn: km, km: layout.km0[i] + km)
        track = TrackState(snap: snap, version: version, onRoute: true, lastOn: snap.place)
    }

    /// The station's way on from where they are, in the place of the one they left.
    mutating func stationWay(_ way: StationProgress.Way, step i: Int, now: Double) {
        guard let t = track, t.i == i, !t.arrived, t.missed == nil, trip.steps[i].isFoot, let old = trip.steps[i].walks.last else { return }
        let inside = StationWay(inside: way.walk, after: trip.steps[i].stationExit)
        var walk = inside.walk(for: old)
        guard let first = way.walk.coordinates.first, let parts = WalkParts(walk) else { return }
        walk.from = .with { $0.pos = Kante_V1_Coord(first) }
        // (behind them is where they went: the street to the station, the old way as far as they were on it, and from there on their own)
        if walked[i] == nil {
            let from = trip.steps[i].stationFromKm
            walked[i] = walkedPieces(i, upTo: way.joined.map { from + $0 / 1000 } ?? (trip.steps[i].isStations ? min(from, t.kmIn) : t.kmIn))
        }
        if let past = way.past { walked[i]!.append(past) }
        let exit = trip.steps[i].stationExit
        trip.rewalked(i, walk, speed: options.paceMps)
        trip.steps[i].walks = [walk]
        (trip.steps[i].isStations, trip.steps[i].notice, trip.steps[i].stationExit, trip.steps[i].stationFromKm) = (true, way.walk.notice, exit, 0)
        relaid()
        reroute.reset()
        stationMatch = (i, now)
        stand(i, atKm: walkedKm(i))
        rerouteTimes(i, onKm: 0, now: now)
        trip.steps[i].reroute?.eta = now + parts.walkS
        trip.applyLiveTimes(at: track!.snap.place, now: now)
    }
}
