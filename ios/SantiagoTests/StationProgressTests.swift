// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

/// Walks through real stations' models that are not the planned ones, with what a phone would say on the way: made up, but made of raw readings that go through the app's own step detector and filter
/// (docs/live.md, "Its walks"). They test the logic; how a phone behaves in a pocket in Thun nobody can say from them.
nonisolated struct WalkSim: Sendable {
    typealias R = StationRouter
    struct Truth: Sendable { var t: Double, p: Station3D.XYL, kind: String }
    struct Score: CustomStringConvertible {
        /// Seconds from leaving the shown way until it began at them again; how often it changed while they were on it; their level's changes: how long after half the height it was theirs, seconds.
        var late: [Double] = [], needless = 0, ways = 0, levels: [Double] = [], wrongLevelS = 0.0, off: [Double] = [], ms: [Double] = []
        /// Metres from the stairs, the ramp or the lift they were on when their level changed: 0 on them; and the level at the end was theirs.
        var beside: [Double] = [], endsRight = false
        var description: String {
            func r(_ v: [Double]) -> String { "[" + v.map { String(format: "%.1f", $0) }.joined(separator: " ") + "]" }
            return "ways \(ways), needless \(needless), right after s \(r(late)), level s \(r(levels)), wrong level \(String(format: "%.1f", wrongLevelS)) s, start off m p50 \(Self.at(off, 0.5)) p90 \(Self.at(off, 0.9)), ms p95 \(Self.at(ms, 0.95)) max \(Self.at(ms, 1))"
        }
        static func at(_ v: [Double], _ q: Double) -> Double { v.isEmpty ? 0 : (v.sorted()[min(v.count - 1, Int(Double(v.count) * q))] * 10).rounded() / 10 }
    }
    struct Random { // (the same on every run)
        var g: IndoorFilter.Random
        init(_ seed: Int) { g = .init(seed: UInt32(seed * 7919 + 13)) }
        mutating func gauss() -> Double { max(-3, min(3, g.gauss())) }
        mutating func next() -> Double { g.next() }
    }

    let m: Station3D.Model
    var speed = 1.3
    /// Metres they walk beside the drawn middle of a way.
    var aside = 1.0

    /// Every tenth of a second of a walk along these points.
    func truth(_ pts: [Station3D.XYL], _ edges: [Int]) -> [Truth] {
        var out: [Truth] = [], t = 0.0
        for i in 0..<(pts.count - 1) {
            let a = pts[i], b = pts[i + 1], kind = edges[i] >= 0 ? m.graph.edges[edges[i]].kind : "walk", dz = m.z(b.level) - m.z(a.level), flat = hypot(b.x - a.x, b.y - a.y)
            let isLift = kind == "elevator", v = isLift ? 1 : kind == "escalator" ? 0.5 : kind == "stairs" ? 0.65 : speed
            if isLift, out.last?.kind != "elevator" { for _ in 0..<100 { out.append(Truth(t: t, p: a, kind: "elevator")); t += 0.1 } }
            let n = max(1, Int(hypot(flat, dz) / v * 10))
            let side = kind == "walk" && flat > 3 ? aside : 0
            for k in 0..<n {
                let s = Double(k) / Double(n), w = side * min(1, 4 * min(s, 1 - s))
                out.append(Truth(t: t, p: .init(a.x + s * (b.x - a.x) - (flat > 0 ? w * (b.y - a.y) / flat : 0), a.y + s * (b.y - a.y) + (flat > 0 ? w * (b.x - a.x) / flat : 0), a.level + s * (b.level - a.level)), kind: kind))
                t += 0.1
            }
        }
        return out + (0..<30).map { Truth(t: t + Double($0) / 10, p: pts.last!, kind: "escalator") }
    }
    func path(_ stops: [Int]) -> (pts: [Station3D.XYL], edges: [Int])? {
        var pts: [Station3D.XYL] = [], edges: [Int] = []
        for (a, b) in zip(stops, stops.dropFirst()) {
            guard let p = R.plan(m, .node(a), .node(b), .init(day: "2026-12-28")), !p.incomplete else { return nil }
            pts += pts.isEmpty ? p.r.pts : Array(p.r.pts.dropFirst())
            edges += p.r.segs.map(\.edge)
        }
        return pts.count > 1 ? (pts, edges) : nil
    }

    /// They walk `stops`, the journey has them go from the first of them to `to`.
    func run(_ stops: [Int], to: Station3DPoint, seed: Int, pocket: Bool = false, trace: String? = nil) async throws -> Score {
        let walk = try #require(path(stops)), all = truth(walk.pts, walk.edges)
        let session = IndoorSession(m, day: "2026-12-28", options: .init(baroSigma: 0.7, stairsStep: 0.36, seed: UInt32(seed + 1)))
        var rnd = Random(seed), score = Score(), neededNot = 0, progress = StationProgress(), gps = SIMD2(0.0, 0.0), shown: [Station3D.XYL] = [], along = 0.0
        let first = walk.pts[0], from = Station3DPoint.coordinate(latitude: m.toCoordinate(first.xy).latitude, longitude: m.toCoordinate(first.xy).longitude, level: first.level)
        let compassOff = 12 * rnd.gauss(), stride = 1 + 0.08 * rnd.gauss(), p0 = 960.0, high = 1 + 0.1 * rnd.gauss() // (the model's heights are not the station's)
        shown = try #require(R.route(m, from: from.endpoint(in: m), to: to.endpoint(in: m), prefs: .init(day: "2026-12-28"))).points
        func floor(_ p: Station3D.XYL) -> Double { m.levels.floor(of: p.level) }
        func isOnShown(_ p: Station3D.XYL, _ tol: Double) -> Bool {
            zip(shown, shown.dropFirst()).contains { a, b in
                let lo = min(a.level, b.level) - 0.35, hi = max(a.level, b.level) + 0.35
                return p.level >= lo && p.level <= hi && R.segDist(p.x, p.y, a.xy, b.xy) < tol
            }
        }
        await session.start(level: first.level, at: first.xy, key: "walk 1")
        var fix = LiveFix(coordinate: m.toCoordinate(first.xy), accuracy: 10, time: 0), phase = 0.0, heading = 0.0, lastTurn: Double?
        var leftAt: Double?, sinceStairs = 100.0, crossed: (at: Double, to: Double)?, said = floor(first), was = floor(first), standing = first
        for (k, now) in all.enumerated() {
            let t = 100 + now.t, next = all[min(k + 1, all.count - 1)].p, dx = next.x - now.p.x, dy = next.y - now.p.y, isWalking = now.kind != "elevator" && now.kind != "escalator" && hypot(dx, dy) > 0.01
            if isWalking { heading = (atan2(dx, dy) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360) }
            // the phone: five readings of its motion each tenth of a second
            let turn = lastTurn.map { IndoorFilter.angle(heading, $0) } ?? 0
            lastTurn = heading
            for n in 0..<5 {
                phase += isWalking ? 0.02 * (now.kind == "stairs" ? 1.7 : speed / 0.72 / stride) : 0
                let up = isWalking ? 3 * sin(2 * .pi * phase) + 0.2 * rnd.gauss() : 0.15 * rnd.gauss()
                await session.moved(t: t + Double(n) * 0.02, gravity: pocket ? .init(0, 1, 0.05) : .init(0, 0, -1), acceleration: pocket ? .init(0, up / 9.81, 0) : .init(0, 0, -up / 9.81),
                                    rotation: pocket ? .init(0, turn / 5 / 0.02 * .pi / 180, 0) : .init(0, 0, -turn / 5 / 0.02 * .pi / 180))
            }
            if k % 5 == 0 { await session.compass((heading + compassOff + 6 * rnd.gauss() + 720).truncatingRemainder(dividingBy: 360), accuracy: 15, now: t) }
            let isUnder = now.p.level < -0.3
            if k % 10 == 0 {
                let z = m.z(now.p.level) * high
                await session.pressure(p0 - z / 8.8 + 0.02 * rnd.gauss() + 0.03 * sin(now.t / 40), t: t, height: z + 0.12 * rnd.gauss() + 0.25 * sin(now.t / 40))
                // (GPS wanders: what it is off by now it still is in a while)
                let acc = isUnder ? 35 + 30 * rnd.next() : 7 + 8 * rnd.next()
                gps = gps * 0.93 + SIMD2(rnd.gauss(), rnd.gauss()) * acc * 0.26
                if !isUnder || rnd.next() < 0.3 {
                    let at = m.toCoordinate(now.p.xy + gps)
                    fix = LiveFix(coordinate: at, accuracy: acc, time: now.t * 1000)
                    await session.gps(latitude: at.latitude, longitude: at.longitude, accuracy: acc, course: nil, at: t, now: t)
                }
            }
            sinceStairs = now.kind == "walk" ? sinceStairs + hypot(dx, dy) : 0
            if floor(now.p) != was { (was, crossed) = (floor(now.p), (now.t, floor(now.p))) }
            guard k % 3 == 0 else { continue }
            // the app: a look every third of a second
            let reading = await session.reading(for: m.key, now: t), began = Date()
            let news = progress.look(.init(fix: fix, reading: reading, level: first.level, from: from, to: to, prefs: .init(day: "2026-12-28"), isShown: true, now: now.t), in: m)
            score.ms.append(-began.timeIntervalSinceNow * 1000)
            if let p = progress.stairs { await session.climbs(at: p, now: t) }
            let isOn = isOnShown(now.p, 3)
            if case .way = news {
                score.ways += 1
                if isOn, isOnShown(standing, 3), isOnShown(all[min(k + 100, all.count - 1)].p, 3) { score.needless += 1 }
                (shown, along) = (progress.route!.points, 0)
            } else if case .on(let m) = news { along = m }
            let isNeedless = score.needless > neededNot
            (standing, neededNot) = (now.p, score.needless)
            if let trace, k % 15 == 0 || { if case .way = news { true } else { false } }(), let e = reading?.estimate {
                func f(_ v: Double) -> String { String(format: "%.1f", v) }
                print("T \(trace) \(f(now.t)) \(now.kind) at \(f(now.p.x)),\(f(now.p.y)) L\(f(now.p.level)) est \(f(e.x)),\(f(e.y)) L\(e.level) p\(f(e.levelProb)) s\(f(e.sigma)) steps \(reading!.steps) h \(f(reading!.height ?? .nan)) | match \(progress.last.map { "\(f($0.point.x)),\(f($0.point.y)) L\(f($0.point.level)) e\($0.edge) \(m.graph.edges[$0.edge].kind)" } ?? "-") floor \(progress.floor ?? .nan) along \(f(progress.along)) \(isOn ? "on" : "OFF") \({ if isNeedless { "WAY NEEDLESS" } else if case .way = news { "WAY" } else if news == nil { "nil" } else { "" } }())")
            }
            // how far the way begins from where they are
            if progress.last != nil {
                let begins = place(shown, along), d = hypot(begins.x - now.p.x, begins.y - now.p.y), isRight = d < 6 && abs(m.z(begins.level) - m.z(now.p.level)) < 2
                if now.kind != "elevator" { score.off.append(d) }
                if !isOnShown(now.p, 3), leftAt == nil { leftAt = now.t }
                if let l = leftAt, isRight, isOnShown(now.p, 3) { score.late.append(now.t - l); leftAt = nil }
            }
            if let f = progress.floor {
                if f != said { said = f; score.beside.append(now.kind != "walk" ? 0 : sinceStairs); if let c = crossed, c.to == f { score.levels.append(now.t - c.at); crossed = nil } }
                if f != was { score.wrongLevelS += 0.3 }
            }
        }
        if let l = leftAt { score.late.append(all.last!.t - l) }
        score.endsRight = progress.floor == was
        return score
    }
    private func place(_ pts: [Station3D.XYL], _ metres: Double) -> Station3D.XYL {
        var left = metres
        for (a, b) in zip(pts, pts.dropFirst()) {
            let l = hypot(b.x - a.x, b.y - a.y)
            if left <= l, l > 0 { let s = left / l; return .init(a.x + s * (b.x - a.x), a.y + s * (b.y - a.y), a.level + s * (b.level - a.level)) }
            left -= l
        }
        return pts.last!
    }
}

nonisolated struct StationProgressTests {
    private static let day = StationRouter.Prefs(day: "2026-12-28")

    /// The ends of what leads down from (or up to) a platform's level, but for what the way from `a` to `b` takes: the nearest first.
    private static func others(_ m: Station3D.Model, _ a: Int, _ b: Int, _ kinds: Set<String>) throws -> [(near: Int, far: Int)] {
        let g = StationRouter.prepare(m), p = try #require(StationRouter.plan(m, .node(a), .node(b), day)), taken = Set(p.r.segs.map(\.edge)), l = g.nodes[a].level
        let ends = m.graph.edges.indices.filter { g.ok[$0] && !taken.contains($0) && kinds.contains(m.graph.edges[$0].kind) && g.comp[g.EA[$0]] == g.main && !m.graph.edges[$0].oneway }.compactMap { e -> (Int, Int)? in
            let x = g.nodes[g.EA[e]], y = g.nodes[g.EB[e]]
            if x.level == l, y.level != l { return (g.EA[e], g.EB[e]) }
            return y.level == l && x.level != l ? (g.EB[e], g.EA[e]) : nil
        }
        // (from the same platform: one comes to it without another level)
        return ends.compactMap { n, f -> (Int, Int, Double)? in
            guard let r = n == a ? nil : StationRouter.plan(m, .node(a), .node(n), day), !r.incomplete, r.r.pts.allSatisfy({ $0.level == l }) else { return nil }
            return (n, f, r.r.segs.reduce(0) { $0 + $1.len })
        }.filter { $0.2 > 12 }.sorted { $0.2 < $1.2 }.map { ($0.0, $0.1) }
    }
    private static func node(_ m: Station3D.Model, _ ref: String, _ share: Double) throws -> Int {
        let s = try #require(m.stops.firstIndex { $0.mode == "train" && $0.ref == ref }), g = StationRouter.prepare(m), ns = g.stopNodes[s].map { ($0, g.nodes[$0]) }
        let xs = ns.map(\.1), wide = (xs.map(\.x).max()! - xs.map(\.x).min()!) > (xs.map(\.y).max()! - xs.map(\.y).min()!)
        let sorted = ns.sorted { wide ? $0.1.x < $1.1.x : $0.1.y < $1.1.y }
        return sorted[min(sorted.count - 1, Int(Double(sorted.count) * share))].0
    }

    @Test(arguments: [("thun", "1", "3"), ("bern", "3", "8"), ("olten", "2", "8"), ("zurich", "7", "12")])
    func theWayFollowsWhoeverGoesAnother(_ key: String, _ a: String, _ b: String) async throws {
        let m = try LevelTests.model(key).0, sim = WalkSim(m: m), from = try Self.node(m, a, 0.1), to = Station3DPoint.platform(uic: nil, ref: b)
        let planned = try #require(StationRouter.route(m, from: .node(from), to: to.endpoint(in: m), prefs: Self.day))
        let end = try #require(planned.nodes.last { $0 >= 0 }), others = try Self.others(m, from, end, ["stairs", "escalator", "ramp"]), lifts = try Self.others(m, from, end, ["elevator"])
        var walks: [(String, [Int])] = [("as planned", [from, end])]
        if let o = others.first { walks += [("other stairs", [from, o.near, o.far, end]), ("down and back up", [from, o.near, o.far, o.near, end])] }
        if let l = lifts.first { walks.append(("lift", [from, l.near, l.far, end])) }
        // (past the place where the way leaves the lower level, and back)
        let g = StationRouter.prepare(m), low = planned.points.map(\.level).min()!
        if let far = g.nodes.indices.filter({ g.nodes[$0].level == low && g.comp[$0] == g.main && StationRouter.lineDist(g.nodes[$0].x, g.nodes[$0].y, planned.points.map(\.xy)) > 20 }).min(by: {
            hypot(g.nodes[$0].x - g.nodes[end].x, g.nodes[$0].y - g.nodes[end].y) < hypot(g.nodes[$1].x - g.nodes[end].x, g.nodes[$1].y - g.nodes[end].y) }), low < g.nodes[from].level { walks.append(("too far", [from, far, end])) }
        // (WALK_SEEDS=4 walks each four times, WALK_TRACE=1 prints every step of it)
        let env = ProcessInfo.processInfo.environment, seeds = env["WALK_SEEDS"].flatMap(Int.init) ?? 1
        if seeds == 1, m.graph.edges.count > 2000 { walks.removeAll { $0.0 == "down and back up" } }
        for (name, stops) in walks {
            var needless = 0, late: [Double] = [], beside: [Double] = [], off: [Double] = []
            for seed in 1...seeds {
                let s = try await sim.run(stops, to: to, seed: seed, trace: env["WALK_TRACE"] == nil ? nil : "\(key) \(name) #\(seed)")
                print("WALK \(key) \(name) #\(seed): \(s)")
                (needless, late, beside, off) = (needless + s.needless, late + s.late, beside + s.beside, off + s.off)
                #expect(s.endsRight, "\(name) \(seed): the level")
                if name == "as planned" { #expect(s.ways == 0, "\(seed): they go where it says, and it says something else") }
                #expect(s.ways > 0 || !["other stairs", "too far"].contains(name) || s.late.isEmpty, "\(name) \(seed): the way stays where they are not")
            }
            print("WALKS \(key) \(name): needless \(needless), late p50 \(WalkSim.Score.at(late, 0.5)) max \(WalkSim.Score.at(late, 1)), level m beside \(beside.max() ?? 0), start off m p50 \(WalkSim.Score.at(off, 0.5)) p90 \(WalkSim.Score.at(off, 0.9))")
            // (they turn round twice there, and a lift says nothing of the place before it moves: beside another one a dozen metres off they are put into the wrong one)
            #expect(needless <= seeds * (name == "lift" || name == "down and back up" ? 2 : 1), "\(name)")
            #expect(beside.allSatisfy { $0 < 8 }, "\(name): the level changes on the stairs, not \(beside)")
            #expect(WalkSim.Score.at(off, 0.5) < 5, "\(name): the way begins at them")
            if name != "lift" { #expect(WalkSim.Score.at(late, 0.5) < 6, "\(name): \(late)") }
        }
    }

    /// Between any two platforms the way lies on the floors that are drawn: never in solid ground.
    @Test(arguments: ["thun", "bern", "zurich", "olten", "luzern", "lausanne", "basel", "spiez"])
    func theWayLiesOnTheFloors(_ key: String) throws {
        let (m, solid) = try LevelTests.model(key), g = StationRouter.prepare(m), stops = m.stops.filter { $0.mode == "train" && !$0.ref.isEmpty }
        let lifts = Set(m.graph.edges.indices.filter { m.graph.edges[$0].kind == "elevator" }.flatMap { [g.EA[$0], g.EB[$0]] })
        var edges: [Int: String] = [:], bad: [String] = [], pairs = 0
        for a in stops { for b in stops where a.id != b.id {
            let r = try #require(StationRouter.plan(m, .stop(.init(uic: a.uic, ref: a.ref, at: a.xy)), .stop(.init(uic: b.uic, ref: b.ref, at: b.xy)), Self.day), "\(a.ref)-\(b.ref)")
            pairs += 1
            for s in r.r.segs where edges[s.edge] == nil { edges[s.edge] = "\(a.ref)-\(b.ref)" }
        } }
        for (e, pair) in edges.sorted(by: { $0.key < $1.key }) where e >= 0 {
            // (on the street the land is all round)
            let x = g.nodes[g.EA[e]], y = g.nodes[g.EB[e]]
            guard x.level == y.level, abs(x.level) >= 0.5 else { continue }
            let slabs = solid.slabs.filter { $0.level == x.level }, n = max(1, Int(ceil(g.L[e] / 0.5)))
            let out = (0...n).filter { j in
                let t = Double(j) / Double(n), u = x.x + t * (y.x - x.x), v = x.y + t * (y.y - x.y)
                return !slabs.contains { s in s.rings.reduce(false) { $0 != StationRouter.inRing(u, v, $1) } }
            }
            let gone = Double(out.count) * g.L[e] / Double(n + 1)
            // (the last metre to a lift's door is not drawn as a floor)
            if gone > (lifts.contains(g.EA[e]) || lifts.contains(g.EB[e]) ? 1.5 : 1) { bad.append("\(e) L\(x.level) (\(Int(x.x)),\(Int(x.y)))-(\(Int(y.x)),\(Int(y.y))) \(String(format: "%.1f", gone)) of \(String(format: "%.1f", g.L[e])) m, \(pair)") }
        }
        #expect(pairs > 10)
        #expect(bad.isEmpty, "beside the floors: \(bad.joined(separator: "; "))")
    }

    /// On stairs the level is the next one that they lead to, once: never one they only pass, and never to and fro between the two. The place is theirs all the way.
    @Test(arguments: ["zurich", "luzern", "lausanne", "basel", "bern"])
    func aFlightChangesTheLevelOnce(_ key: String) throws {
        let m = try LevelTests.model(key).0, stops = m.stops.filter { $0.mode == "train" && !$0.ref.isEmpty }, ids = Set(m.levels.map(\.id))
        var seen: Set<[Double]> = []
        for a in stops { for b in stops where a.id != b.id && seen.count < 4 {
            guard let r = StationRouter.route(m, from: .stop(.init(uic: a.uic, ref: a.ref, at: a.xy)), to: .stop(.init(uic: b.uic, ref: b.ref, at: b.xy)), prefs: Self.day), !r.incomplete else { continue }
            func once(_ v: [Double]) -> [Double] { v.reduce(into: []) { if $0.last != $1 { $0.append($1) } } }
            let levels = once(r.points.map(\.level).filter(ids.contains))
            guard levels.count > 1, seen.insert(levels).inserted else { continue }
            let c = m.toCoordinate(r.points[0].xy), from = Station3DPoint.coordinate(latitude: c.latitude, longitude: c.longitude, level: r.points[0].level), to = Station3DPoint.platform(uic: b.uic, ref: b.ref)
            var s = StationProgress(), floors: [Double] = [], away = 0.0, now = 0.0
            for (p, q) in zip(r.points, r.points.dropFirst()) {
                let n = max(1, Int(hypot(hypot(p.x - q.x, p.y - q.y), m.z(p.level) - m.z(q.level)) / 0.4))
                for k in 0..<n {
                    let t = Double(k) / Double(n), at = Station3D.XYL(p.x + t * (q.x - p.x), p.y + t * (q.y - p.y), p.level + t * (q.level - p.level)), z = m.z(p.level) + t * (m.z(q.level) - m.z(p.level)), l = m.levels.floor(of: at.level)
                    var a = Self.look(m, at, from, to, accuracy: 30, now: now)
                    a.level = r.points[0].level
                    a.reading = .init(estimate: .init(x: at.x, y: at.y, li: 0, level: l, levelProb: 0.6, levelProbs: [l: 0.6], sigma: 3, confident: true), height: z, steps: Int(now * 1.9), hasPressure: true, guesses: [SIMD4(at.x, at.y, z, 1)])
                    _ = s.look(a, in: m)
                    if let f = s.floor { floors.append(f) }
                    if let l = s.last { away = max(away, hypot(l.point.x - at.x, l.point.y - at.y)) }
                    now += 0.33
                }
            }
            #expect(once(floors) == levels, "\(a.ref)-\(b.ref)")
            #expect(away < 5, "\(a.ref)-\(b.ref): the dot is \(away) m from them")
        } }
        #expect(!seen.isEmpty)
    }

    // MARK: Without the sensors, and other cases

    private static func look(_ m: Station3D.Model, _ p: Station3D.XYL, _ from: Station3DPoint, _ to: Station3DPoint, accuracy: Double, level: Double = 0, now: Double) -> StationProgress.Look {
        .init(fix: .init(coordinate: m.toCoordinate(p.xy), accuracy: accuracy, time: now * 1000), reading: nil, level: level, from: from, to: to, prefs: day, isShown: true, now: now)
    }

    /// A good fix on the platform is enough to go along the way; a poor one says nothing, and below ground none does.
    @Test func aGoodFixAloneIsEnoughOnThePlatform() throws {
        let m = try LevelTests.model("thun").0, a = try Self.node(m, "1", 0.1), to = Station3DPoint.platform(uic: nil, ref: "3"), g = StationRouter.prepare(m), p = g.nodes[a]
        let c = m.toCoordinate(p.xy), from = Station3DPoint.coordinate(latitude: c.latitude, longitude: c.longitude, level: 0)
        let r = try #require(StationRouter.route(m, from: from.endpoint(in: m), to: to.endpoint(in: m), prefs: Self.day))
        var s = StationProgress(), along: [Double] = []
        for k in 0...20 {
            if case .on(let metres) = s.look(Self.look(m, r.point(at: Double(k) * 1.3), from, to, accuracy: 5, now: Double(k)), in: m) { along.append(metres) } else { Issue.record("\(k) s: not on it") }
        }
        #expect(along == along.sorted() && abs(along.last! - 26) < 2, "\(along)")
        let poor = s.look(Self.look(m, r.point(at: 60), from, to, accuracy: 40, now: 21), in: m), below = s.look(Self.look(m, r.point(at: 60), from, to, accuracy: 5, level: -1, now: 22), in: m)
        #expect(poor == nil && below == nil && s.along == along.last)
    }

    /// Another platform on the way: it goes on from where they are. Behind them is where they went, with its levels.
    @Test func anotherPlatformIsReachedFromWhereTheyAre() throws {
        let m = try LevelTests.model("thun").0, a = try Self.node(m, "1", 0.1), g = StationRouter.prepare(m), c = m.toCoordinate(g.nodes[a].xy)
        let from = Station3DPoint.coordinate(latitude: c.latitude, longitude: c.longitude, level: 0), to = Station3DPoint.platform(uic: nil, ref: "3"), other = Station3DPoint.platform(uic: nil, ref: "5")
        let r = try #require(StationRouter.route(m, from: from.endpoint(in: m), to: to.endpoint(in: m), prefs: Self.day))
        var s = StationProgress()
        for k in 0...10 { _ = s.look(Self.look(m, r.point(at: Double(k) * 1.3), from, to, accuracy: 5, now: Double(k)), in: m) }
        let here = r.point(at: 14)
        guard case .way(let way) = s.look(Self.look(m, here, from, other, accuracy: 5, now: 11), in: m) else { Issue.record("no way"); return }
        let begins = m.toLocal(way.walk.coordinates[0]), end = m.toLocal(way.walk.coordinates.last!)
        #expect(hypot(begins.x - here.x, begins.y - here.y) < 2)
        #expect(way.walk.endsAtPlatform && m.stops.filter { $0.ref == "5" }.contains { hypot($0.xy.x - end.x, $0.xy.y - end.y) < 250 })
        #expect(!way.walk.directions.isEmpty && way.walk.seconds > 20 && way.walk.levels.contains { $0 < 0 })
    }
}
