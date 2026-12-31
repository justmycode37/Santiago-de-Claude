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
        var late: [Double] = [], needless = 0, ways = 0, levels: [Double] = [], wrongLevelS = 0.0, off: [Double] = [],
            ms: [Double] = []
        /// Metres from the stairs, the ramp or the lift they were on when their level changed: 0 on them; and the level at the end was theirs.
        var beside: [Double] = [], endsRight = false
        /// New ways, and changes of the level, while they stood; seconds until the station let go of who is out in the street beside the way, and new ways it made there.
        var rested = 0, heldS = 0.0, back = 0
        var description: String {
            func r(_ v: [Double]) -> String {
                "[" + v.map { String(format: "%.1f", $0) }.joined(separator: " ") + "]"
            }
            return "ways \(ways), needless \(needless), right after s \(r(late)), level s \(r(levels)), wrong level \(String(format: "%.1f", wrongLevelS)) s, start off m p50 \(Self.at(off, 0.5)) p90 \(Self.at(off, 0.9)), ms p95 \(Self.at(ms, 0.95)) max \(Self.at(ms, 1))"
        }
        static func at(_ v: [Double], _ q: Double) -> Double {
            v.isEmpty ? 0 : (v.sorted()[min(
                v.count - 1,
                Int(Double(v.count) * q)
            )] * 10).rounded() / 10
        }
    }
    struct Random { // (the same on every run)
        private var state: UInt32
        init(_ seed: Int) {
            let value = UInt32(seed * 7919 + 13)
            state = value == 0 ? 0x9e37_79b9 : value
        }
        mutating func gauss() -> Double {
            let radius = (-2 * log(next())).squareRoot()
            return max(-3, min(3, radius * cos(2 * .pi * next())))
        }
        mutating func next() -> Double {
            state ^= state << 13
            state ^= state >> 17
            state ^= state << 5
            return Double(state) / 4_294_967_296
        }
    }

    /// What is wrong with the phone, or round it.
    struct Phone {
        /// GPS is off by so many metres, always; the barometer; the motion sensors; seconds after the first stairs in which the barometer says nothing.
        var off: ClosedRange<Double>?, hasBarometer = true, moves = true, gap = 0.0
        /// They stand somewhere for a while, and three seconds later the air pressure changes by so many metres, and back again.
        var rests: (seconds: Double, metres: Double, within: Double, by: (Station3D.XYL) -> Double)?
        var leavesStreet = false
    }
    let m: Station3D.Model
    var speed = 1.3
    /// Metres they walk beside the drawn middle of a way.
    var aside = 1.0

    func isOutdoors(_ p: Station3D.XYL) -> Bool {
        let g = R.prepare(m),
            e = (0 ..< g.E).filter { g.ok[$0] && abs(g.nodes[g.EA[$0]].level - p.level) < 0.3 }.min { R.segDist(
                p.x,
                p.y,
                g.nodes[g.EA[$0]].xy,
                g.nodes[g.EB[$0]].xy
            ) < R.segDist(p.x, p.y, g.nodes[g.EA[$1]].xy, g.nodes[g.EB[$1]].xy) }
        return e.map { g.outdoor[$0] && g.platKeys[$0] == nil } ?? false
    }

    /// Every tenth of a second of a walk along these points.
    func truth(_ pts: [Station3D.XYL], _ edges: [Int]) -> [Truth] {
        var out: [Truth] = [], t = 0.0
        for i in 0 ..< (pts.count - 1) {
            let a = pts[i], b = pts[i + 1], kind = edges[i] >= 0 ? m.graph.edges[edges[i]].kind : "walk",
                dz = m.z(b.level) - m.z(a.level), flat = hypot(
                    b.x - a.x,
                    b.y - a.y
                )
            let isLift = kind == "elevator",
                v = isLift ? 1 : kind == "escalator" ? 0.5 : kind == "stairs" ? 0.65 : speed
            if isLift, out.last?.kind != "elevator" { for _ in 0 ..< 100 { out.append(Truth(
                t: t,
                p: a,
                kind: "elevator"
            )); t += 0.1 } }
            let n = max(1, Int(hypot(flat, dz) / v * 10))
            let side = kind == "walk" && flat > 3 ? aside : 0
            for k in 0 ..< n {
                let s = Double(k) / Double(n), w = side * min(1, 4 * min(s, 1 - s))
                out.append(Truth(
                    t: t,
                    p: .init(a.x + s * (b.x - a.x) - (flat > 0 ? w * (b.y - a.y) / flat : 0),
                             a.y + s * (b.y - a.y) + (flat > 0 ? w * (b.x - a.x) / flat : 0),
                             a.level + s * (b.level - a.level)),
                    kind: kind
                ))
                t += 0.1
            }
        }
        return out + (0 ..< 30).map { Truth(t: t + Double($0) / 10, p: pts.last!, kind: "escalator") }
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

    /// WALK_ONLY="thun lift|GPS": only the walks with one of these in their name.
    static func isAsked(_ name: String) -> Bool {
        ProcessInfo.processInfo.environment["WALK_ONLY"]
            .map { $0.split(separator: "|").contains { name.contains($0) } } ?? true
    }

    /// They walk `stops`, the journey has them go from the first of them to `to`.
    func run(
        _ stops: [Int],
        to: Station3DPoint,
        seed: Int,
        phone: Phone = Phone(),
        pocket: Bool = false,
        trace: String? = nil
    ) async throws -> Score {
        let walk = try #require(path(stops))
        var all = truth(walk.pts, walk.edges)
        if let r = phone.rests,
           let i = all.indices.dropFirst(100).filter({ all[$0].kind == "walk" && all[$0].p.level == all[0].p.level })
               .min(by: { r.by(all[$0].p) < r.by(all[$1].p) })
        {
            let from = all[i].t, stay = (0 ..< Int(r.seconds * 10)).map { Truth(
                t: from + Double($0) / 10,
                p: all[i].p,
                kind: "stand"
            ) }
            all = all[..<i] + stay + all[i...].map { Truth(t: $0.t + r.seconds, p: $0.p, kind: $0.kind) }
        }
        let stood = all.first { $0.kind == "stand" }?.t ?? .infinity
        let session = IndoorSession(
            m,
            day: "2026-12-28",
            options: .init(seed: UInt32(seed + 1))
        )
        var rnd = Random(seed), score = Score(), neededNot = 0, progress = StationProgress(), gps = SIMD2(0.0, 0.0),
            shown: [Station3D.XYL] = [], along = 0.0
        let first = walk.pts[0], from = Station3DPoint.coordinate(
            latitude: m.toCoordinate(first.xy).latitude,
            longitude: m.toCoordinate(first.xy).longitude,
            level: first.level
        )
        let compassOff = 12 * rnd.gauss(), stride = 1 + 0.08 * rnd.gauss(), p0 = 960.0,
            high = 1 + 0.1 * rnd.gauss() // (the model's heights are not the station's)
        let planned = try #require(R.route(
            m,
            from: from.endpoint(in: m),
            to: to.endpoint(in: m),
            prefs: .init(day: "2026-12-28")
        ))
        shown = planned.points
        // (they walk along the graph, and the line is laid beside it)
        var under = planned.graph.map(\.point)
        func floor(_ p: Station3D.XYL) -> Double {
            m.levels.floor(of: p.level)
        }
        func isOnShown(_ p: Station3D.XYL, _ tol: Double) -> Bool {
            [shown, under].contains { l in zip(l, l.dropFirst()).contains { a, b in
                let lo = min(a.level, b.level) - 0.35, hi = max(a.level, b.level) + 0.35
                return p.level >= lo && p.level <= hi && R.segDist(p.x, p.y, a.xy, b.xy) < tol
            } }
        }
        func isStreet(_ p: Station3D.XYL) -> Bool {
            p.level == 0 && !isOnShown(p, 15) && isOutdoors(p)
        }
        var stairsAt: Double?, wander = 360 * rnd.next(), out: Double?
        await session.start(level: first.level, at: first.xy, key: "walk 1")
        var fix = LiveFix(coordinate: m.toCoordinate(first.xy), accuracy: 10, time: 0), phase = 0.0, heading = 0.0,
            lastTurn: Double?
        var leftAt: Double?, sinceStairs = 100.0, crossed: (at: Double, to: Double)?, said = floor(first),
            was = floor(first), standing = first
        for (k, now) in all.enumerated() {
            let t = 100 + now.t, next = all[min(k + 1, all.count - 1)].p, dx = next.x - now.p.x, dy = next.y - now.p.y,
                isWalking = now.kind != "elevator" && now.kind != "escalator" && hypot(
                    dx,
                    dy
                ) > 0.01
            if isWalking { heading = (atan2(dx, dy) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360) }
            // the phone: five readings of its motion each tenth of a second
            let turn = lastTurn.map { IndoorFilter.angle(heading, $0) } ?? 0
            lastTurn = heading
            for n in 0 ..< (phone.moves ? 5 : 0) {
                phase += isWalking ? 0.02 * (now.kind == "stairs" ? 1.7 : speed / 0.72 / stride) : 0
                let up = isWalking ? 3 * sin(2 * .pi * phase) + 0.2 * rnd.gauss() : 0.15 * rnd.gauss()
                await session.moved(
                    t: t + Double(n) * 0.02,
                    gravity: pocket ? .init(0, 1, 0.05) : .init(0, 0, -1),
                    acceleration: pocket ? .init(0, up / 9.81, 0) : .init(0, 0, -up / 9.81),
                    rotation: pocket ? .init(0, turn / 5 / 0.02 * .pi / 180, 0) : .init(
                        0,
                        0,
                        -turn / 5 / 0.02 * .pi / 180
                    )
                )
            }
            if k % 5 == 0 { await session.compass(
                (heading + compassOff + 6 * rnd.gauss() + 720).truncatingRemainder(dividingBy: 360),
                accuracy: 15,
                now: t
            ) }
            let isUnder = now.p.level < -0.3
            if stairsAt == nil, now.kind != "walk", now.kind != "stand",
               all[min(k + 5, all.count - 1)].kind == "walk" { stairsAt = now.t }
            if k % 10 == 0 {
                var z = m.z(now.p.level) * high
                if let r = phone.rests { z += r.metres * min(1, max(0, (now.t - stood - 3) / r.within)) * min(
                    1,
                    max(0, (stood + r.seconds - 8 - now.t) / r.within)
                ) }
                if phone.hasBarometer,
                   !(stairsAt.map { now.t > $0 && now.t < $0 + phone.gap } ?? false)
                { await session.pressure(
                    p0 - z / 8.8 + 0.02 * rnd.gauss() + 0.03 * sin(now.t / 40),
                    t: t,
                    height: z + 0.12 * rnd.gauss() + 0.25 * sin(now.t / 40)
                ) }
                // (GPS wanders: what it is off by now it still is in a while)
                var acc = isUnder ? 35 + 30 * rnd.next() : 7 + 8 * rnd.next()
                gps = gps * 0.93 + SIMD2(rnd.gauss(), rnd.gauss()) * acc * 0.26
                if !isUnder || rnd.next() < 0.3 {
                    if let off = phone.off {
                        wander += 8 * rnd.gauss()
                        let d = off.lowerBound + (off.upperBound - off.lowerBound) * (0.5 + 0.5 * sin(now.t / 50))
                        acc = max(acc, 0.6 * d) // (it says so, but too little)
                        gps = d * SIMD2(cos(wander * .pi / 180), sin(wander * .pi / 180))
                    }
                    let at = m.toCoordinate(now.p.xy + gps)
                    fix = LiveFix(coordinate: at, accuracy: acc, time: now.t * 1000)
                    await session.gps(
                        latitude: at.latitude,
                        longitude: at.longitude,
                        accuracy: acc,
                        course: nil,
                        at: t,
                        now: t
                    )
                }
            }
            sinceStairs = now.kind == "walk" ? sinceStairs + hypot(dx, dy) : 0
            if floor(now.p) != was { (was, crossed) = (floor(now.p), (now.t, floor(now.p))) }
            guard k % 3 == 0 else { continue }
            // the app: a look every third of a second
            let reading = await session.reading(for: m.key, now: t), began = Date()
            let news = progress.look(
                .init(fix: fix, reading: reading,
                      level: progress.last == nil ? first.level : floor(place(shown, along)),
                      from: from, to: to, prefs: .init(day: "2026-12-28"), isShown: true,
                      leavesStreet: phone.leavesStreet,
                      now: now.t),
                in: m
            )
            score.ms.append(-began.timeIntervalSinceNow * 1000)
            if let p = progress.stairs { await session.climbs(at: p, now: t) }
            let isOn = isOnShown(now.p, 3)
            if now
                .kind ==
                "stand"
            {
                if case .way = news { score.rested += 1 }; if progress.floor != floor(now.p) { score.rested += 1 }
            }
            if phone.leavesStreet {
                if !isStreet(now.p) { out = nil } else if out == nil { out = now.t }
                if let out,
                   now.t - out > 3 { if news != nil { score.heldS += 0.3 }; if case .way = news { score.back += 1 } }
            }
            if case .way = news {
                score.ways += 1
                if isOn, isOnShown(standing, 3),
                   isOnShown(all[min(k + 100, all.count - 1)].p, 3) { score.needless += 1 }
                (shown, under, along) = (progress.route!.points, progress.route!.graph.map(\.point), 0)
            } else if case .on(let m) = news { along = m }
            let isNeedless = score.needless > neededNot
            (standing, neededNot) = (now.p, score.needless)
            if let trace, k % 15 == 0 || { if case .way = news { true } else { false } }(), let e = reading?.estimate {
                func f(_ v: Double) -> String {
                    String(format: "%.1f", v)
                }
                print(
                    "T \(trace) \(f(now.t)) \(now.kind) at \(f(now.p.x)),\(f(now.p.y)) L\(f(now.p.level)) est \(f(e.x)),\(f(e.y)) L\(e.level) p\(f(e.levelProb)) s\(f(e.sigma)) steps \(reading!.steps) h \(f(reading!.height ?? .nan)) | match \(progress.last.map { "\(f($0.point.x)),\(f($0.point.y)) L\(f($0.point.level)) e\($0.edge) \(m.graph.edges[$0.edge].kind)" } ?? "-") floor \(progress.floor ?? .nan) along \(f(progress.along)) \(isOn ? "on" : "OFF") \({ if isNeedless { "WAY NEEDLESS" } else if case .way = news { "WAY" } else if news == nil { "nil" } else { "" } }())"
                )
            }
            // how far the way begins from where they are
            if progress.last != nil {
                let begins = place(shown, along), d = hypot(begins.x - now.p.x, begins.y - now.p.y),
                    isRight = d < 6 && abs(m.z(begins.level) - m.z(now.p.level)) < 2
                if now.kind != "elevator" { score.off.append(d) }
                if !isOnShown(now.p, 3), leftAt == nil { leftAt = now.t }
                if let l = leftAt, isRight, isOnShown(now.p, 3) { score.late.append(now.t - l); leftAt = nil }
            }
            if let f = progress.floor {
                if f !=
                    said
                { said = f; score.beside.append(now.kind != "walk" ? 0 : sinceStairs); if let c = crossed,
                                                                                          c
                                                                                              .to ==
                                                                                              f
                    {
                        score.levels
                            .append(now.t - c
                                .at); crossed = nil
                    }
                }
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
            if left <= l, l > 0 { let s = left / l; return .init(
                a.x + s * (b.x - a.x),
                a.y + s * (b.y - a.y),
                a.level + s * (b.level - a.level)
            ) }
            left -= l
        }
        return pts.last!
    }
}

nonisolated struct StationProgressTests {
    init() throws {
        try RulesDoor.open()
    }

    private static let day = StationRouter.Prefs(day: "2026-12-28")

    /// The ends of what leads down from (or up to) a platform's level, but for what the way from `a` to `b` takes: the nearest first.
    private static func others(_ m: Station3D.Model, _ a: Int, _ b: Int, _ kinds: Set<String>) throws -> [(
        near: Int,
        far: Int
    )] {
        let g = StationRouter.prepare(m), p = try #require(StationRouter.plan(m, .node(a), .node(b), day)),
            taken = Set(p.r.segs.map(\.edge)), l = g.nodes[a].level
        let ends = m.graph.edges.indices
            .filter {
                g.ok[$0] && !taken.contains($0) && kinds.contains(m.graph.edges[$0].kind) && g.comp[g.EA[$0]] == g
                    .main && !m.graph.edges[$0].oneway
            }.compactMap { e -> (
                Int,
                Int
            )? in
                let x = g.nodes[g.EA[e]], y = g.nodes[g.EB[e]]
                if x.level == l, y.level != l { return (g.EA[e], g.EB[e]) }
                return y.level == l && x.level != l ? (g.EB[e], g.EA[e]) : nil
            }
        // (from the same platform: one comes to it without another level)
        return ends.compactMap { n, f -> (Int, Int, Double)? in
            guard let r = n == a ? nil : StationRouter.plan(m, .node(a), .node(n), day), !r.incomplete,
                  r.r.pts.allSatisfy({ $0.level == l }) else { return nil }
            return (n, f, r.r.segs.reduce(0) { $0 + $1.len })
        }.filter { $0.2 > 12 }.sorted { $0.2 < $1.2 }.map { ($0.0, $0.1) }
    }
    private static func node(_ m: Station3D.Model, _ ref: String, _ share: Double) throws -> Int {
        let s = try #require(m.stops.firstIndex { $0.mode == "train" && $0.ref == ref }), g = StationRouter.prepare(m),
            ns = m.stops[s].walkNodes.map { (
                $0,
                g.nodes[$0]
            ) }
        let xs = ns.map(\.1),
            wide = (xs.map(\.x).max()! - xs.map(\.x).min()!) > (xs.map(\.y).max()! - xs.map(\.y).min()!)
        let sorted = ns.sorted { wide ? $0.1.x < $1.1.x : $0.1.y < $1.1.y }
        return sorted[min(sorted.count - 1, Int(Double(sorted.count) * share))].0
    }

    // (hundreds of walks: minutes without the optimiser on a slow Mac, so not the 3 minutes every other test has)
    @Test(
        .timeLimit(.minutes(10)),
        arguments: [("thun", "1", "3"), ("bern", "3", "8"), ("olten", "2", "8"), ("zurich", "7", "12")]
    )
    func theWayFollowsWhoeverGoesAnother(_ key: String, _ a: String, _ b: String) async throws {
        let m = try StationFiles.model(key).0, sim = WalkSim(m: m), from = try Self.node(m, a, 0.1),
            to = Station3DPoint.platform(
                uic: nil,
                ref: b
            )
        let planned = try #require(StationRouter.route(m, from: .node(from), to: to.endpoint(in: m), prefs: Self.day))
        let end = try #require(planned.nodes.last { $0 >= 0 }), others = try Self.others(
            m,
            from,
            end,
            ["stairs", "escalator", "ramp"]
        ), lifts = try Self.others(m, from, end, ["elevator"])
        var walks: [(String, [Int])] = [("as planned", [from, end])]
        if let o = others.first { walks += [
            ("other stairs", [from, o.near, o.far, end]),
            ("down and back up", [from, o.near, o.far, o.near, end])
        ] }
        if let l = lifts.first { walks.append(("lift", [from, l.near, l.far, end])) }
        // (past the place where the way leaves the lower level, and back)
        let g = StationRouter.prepare(m), low = planned.points.map(\.level).min()!
        if let far = g.nodes.indices
            .filter({ g.nodes[$0].level == low && g.comp[$0] == g.main && StationRouter.lineDist(
                g.nodes[$0].x,
                g.nodes[$0].y,
                planned.points.map(\.xy)
            ) > 20 }).min(by: {
                hypot(g.nodes[$0].x - g.nodes[end].x, g.nodes[$0].y - g.nodes[end].y) < hypot(
                    g.nodes[$1].x - g.nodes[end].x,
                    g.nodes[$1].y - g.nodes[end].y
                )
            }), low < g.nodes[from].level { walks.append(("too far", [from, far, end])) }
        // (WALK_SEEDS=4 walks each four times, WALK_TRACE=1 prints every step of it)
        let env = ProcessInfo.processInfo.environment, seeds = env["WALK_SEEDS"].flatMap(Int.init) ?? 1
        if seeds == 1, m.graph.edges.count > 2000 { walks.removeAll { $0.0 == "down and back up" } }
        for (name, stops) in walks where WalkSim.isAsked("\(key) \(name)") {
            var ways = 0, needless = 0, late: [Double] = [], beside: [Double] = [], off: [Double] = []
            for seed in 1 ... seeds {
                let s = try await sim.run(
                    stops,
                    to: to,
                    seed: seed,
                    trace: env["WALK_TRACE"] == nil ? nil : "\(key) \(name) #\(seed)"
                )
                print("WALK \(key) \(name) #\(seed): \(s)")
                (ways, needless, late, beside, off) = (
                    ways + s.ways,
                    needless + s.needless,
                    late + s.late,
                    beside + s.beside,
                    off + s.off
                )
                #expect(s.endsRight, "\(name) \(seed): the level")
                #expect(
                    s.ways > 0 || !["other stairs", "too far"].contains(name) || s.late.isEmpty,
                    "\(name) \(seed): the way stays where they are not"
                )
            }
            print(
                "WALKS \(key) \(name): needless \(needless), late p50 \(WalkSim.Score.at(late, 0.5)) max \(WalkSim.Score.at(late, 1)), level m beside \(beside.max() ?? 0), start off m p50 \(WalkSim.Score.at(off, 0.5)) p90 \(WalkSim.Score.at(off, 0.9))"
            )
            if name == "as planned" { #expect(ways <= seeds / 2, "they go where it says, and it says something else") }
            // (they turn round twice there, and a lift says nothing of the place before it moves: beside another one a dozen metres off they are put into the wrong one)
            #expect(needless <= seeds * (name == "lift" || name == "down and back up" ? 2 : 1), "\(name)")
            #expect(beside.allSatisfy { $0 < 8 }, "\(name): the level changes on the stairs, not \(beside)")
            #expect(WalkSim.Score.at(off, 0.5) < 5, "\(name): the way begins at them")
            // (past the stairs they are late seen to be so in a wide hall, where the filter is ten metres and more unsure: rather a way that is late than one that changes for nothing)
            if name !=
                "lift" { #expect(WalkSim.Score.at(late, 0.5) < (name == "too far" ? 20 : 7), "\(name): \(late)") }
        }
    }

    /// The same, where something is wrong with the phone, or round it: they still go where they go, and nobody is sent to and fro.
    // (hundreds of walks: minutes without the optimiser on a slow Mac, so not the 3 minutes every other test has)
    @Test(.timeLimit(.minutes(10)), arguments: [("thun", "1", "3"), ("bern", "3", "8"), ("zurich", "7", "12")])
    func theWayFollowsWithAWorsePhone(_ key: String, _ a: String, _ b: String) async throws {
        let m = try StationFiles.model(key).0, sim = WalkSim(m: m), g = StationRouter.prepare(m), from = try Self.node(
            m,
            a,
            0.1
        ), to = Station3DPoint.platform(uic: nil, ref: b)
        let planned = try #require(StationRouter.route(m, from: .node(from), to: to.endpoint(in: m), prefs: Self.day)),
            end = try #require(planned.nodes.last { $0 >= 0 })
        let o = try #require(try Self.others(m, from, end, ["stairs", "escalator", "ramp"]).first), other = [
            from,
            o.near,
            o.far,
            end
        ]
        // up and down their platform, some 30 to 60 m from where the way ends
        func flat(_ a: Int, _ b: Int) -> Double {
            hypot(g.nodes[a].x - g.nodes[b].x, g.nodes[a].y - g.nodes[b].y)
        }
        let spots = [0.1, 0.3, 0.5, 0.7, 0.9].compactMap { try? Self.node(m, b, $0) }
            .filter { n in sim.path([end, n])?.pts.allSatisfy { $0.level == g.nodes[end].level } == true },
            away = try #require(spots.min { abs(flat(
                $0,
                end
            ) - 45) < abs(flat($1, end) - 45) })
        let turns = max(1, Int(240 * 1.3 / (2 * max(10, flat(end, away)))))
        // out in the street on the other side
        func isStreet(_ n: Int) -> Bool {
            guard g.comp[n] == g.main, g.nodes[n].level == 0, (80 ..< 220).contains(flat(n, from)),
                  !g.outs[n].isEmpty else { return false }
            return g.outs[n].allSatisfy { g.outdoor[$0 / 2] && g.platKeys[$0 / 2] == nil }
        }
        let streets = g.nodes.indices.filter(isStreet), exit = try #require(streets.first),
            far = try #require(streets.max { flat(
                $0,
                exit
            ) < flat($1, exit) }), c = m.toCoordinate(g.nodes[exit].xy)
        func room(_ p: Station3D.XYL) -> Double {
            let d = g.lifts.map { StationRouter.segDist(
                p.x,
                p.y,
                g.nodes[g.EA[$0]].xy,
                g.nodes[g.EB[$0]].xy
            ) }.min() ?? .infinity; return d < 5 ? .infinity : d
        }
        typealias Phone = WalkSim.Phone
        let cases: [(name: String, stops: [Int], to: Station3DPoint, phone: Phone)] = [
            ("walking about on the platform", [from] + (0 ..< turns).flatMap { _ in [end, away] } + [end], to, Phone()),
            (
                "another exit",
                [from, far],
                .coordinate(latitude: c.latitude, longitude: c.longitude, level: 0),
                Phone(leavesStreet: true)
            ),
            ("pressure +8.5 m near a lift", [from, end], to, Phone(rests: (30, 8.5, 5, room))),
            ("pressure +12.7 m near a lift", [from, end], to, Phone(rests: (30, 12.7, 4, room))),
            ("barometer silent for 10 s", other, to, Phone(gap: 10)),
            ("GPS 20 to 60 m off", other, to, Phone(off: 20 ... 60)),
            ("no barometer", other, to, Phone(hasBarometer: false)),
            ("no motion", other, to, Phone(moves: false)),
        ]
        let env = ProcessInfo.processInfo.environment, all = env["WALK_SEEDS"].flatMap(Int.init) ?? 1
        for c in cases where WalkSim.isAsked("\(key) \(c.name)") {
            // (four minutes up and down: now and then a place drifts over the tracks, so one such walk alone says little)
            let seeds = c.name == "walking about on the platform" ? max(3, all) : all
            var needless = 0, ways = 0, late: [Double] = [], rested = 0, held = 0.0, back = 0, right = 0
            for seed in 1 ... seeds {
                let s = try await sim.run(
                    c.stops,
                    to: c.to,
                    seed: seed,
                    phone: c.phone,
                    trace: env["WALK_TRACE"] == nil ? nil : "\(key) \(c.name) #\(seed)"
                )
                (needless, ways, late, rested, held, back, right) = (
                    needless + s.needless,
                    ways + s.ways,
                    late + s.late,
                    rested + s.rested,
                    max(held, s.heldS),
                    back + s.back,
                    right + (s.endsRight ? 1 : 0)
                )
            }
            print(
                "WALKS \(key) \(c.name): ways \(ways), needless \(needless), late p50 \(WalkSim.Score.at(late, 0.5)) max \(WalkSim.Score.at(late, 1)), while standing \(rested), held in the street s \(held), ways there \(back), level right at the end \(right) of \(seeds)"
            )
            switch c.name {
            case "walking about on the platform": #expect(ways <= 2 * seeds, "\(c.name): \(ways) ways")
            case "another exit": #expect(held < 6 && back <= seeds, "\(c.name): held for \(held) s, \(back) ways")
            case "barometer silent for 10 s": #expect(
                    right == seeds && needless <= seeds && WalkSim.Score.at(late, 0.5) < 10,
                    "\(c.name): \(needless) needless, \(late)"
                )
            // (nothing says which of two platforms it is but the stairs they take: until then the way may begin on the next one)
            case "GPS 20 to 60 m off": #expect(
                    right == seeds && needless <= 3 * seeds,
                    "\(c.name): \(needless) needless"
                )
            case "no barometer", "no motion": #expect(needless <= 3 * seeds, "\(c.name): \(needless) needless")
            default: #expect(rested == 0 && ways <= seeds / 2, "\(c.name): \(rested) while they stood, \(ways) ways")
            }
        }
    }

    /// Between any two platforms the way lies on the floors that are drawn: never in solid ground.
    @Test(arguments: ["thun", "bern", "zurich", "olten", "luzern", "lausanne", "basel", "spiez"])
    func theWayLiesOnTheFloors(_ key: String) throws {
        struct Floors: Decodable {
            struct Slab: Decodable { var level: Double, rings: [[SIMD2<Double>]] }
            var slabs: [Slab]
        }
        let solid = try StationScriptPayload.decode(
            Floors.self, from: RepoFiles.data("data/stations3d/\(key).solid.js"), kind: .solid
        )
        let m = try StationFiles.model(key).0, g = StationRouter.prepare(m),
            stops = m.stops.filter { $0.mode == "train" && !$0.ref.isEmpty }
        let flights = Set(m.graph.edges.indices
            .filter { m.graph.edges[$0].kind == "elevator" || g.nodes[g.EA[$0]].level != g.nodes[g.EB[$0]].level }
            .flatMap { [
                g.EA[$0],
                g.EB[$0]
            ] })
        var edges: [Int: String] = [:], bad: [String] = [], pairs = 0
        for a in stops { for b in stops where a.id != b.id {
            let r = try #require(
                StationRouter.plan(m, .stop(.init(uic: a.uic, ref: a.ref, at: a.xy)), .stop(.init(
                    uic: b.uic,
                    ref: b.ref,
                    at: b.xy
                )), Self.day),
                "\(a.ref)-\(b.ref)"
            )
            pairs += 1
            for s in r.r.segs where edges[s.edge] == nil { edges[s.edge] = "\(a.ref)-\(b.ref)" }
        } }
        for (e, pair) in edges.sorted(by: { $0.key < $1.key }) where e >= 0 {
            // (on the street the land is all round)
            let x = g.nodes[g.EA[e]], y = g.nodes[g.EB[e]]
            guard x.level == y.level, abs(x.level) >= 0.5 else { continue }
            let slabs = solid.slabs.filter { $0.level == x.level }, n = max(1, Int(ceil(g.L[e] / 0.5)))
            let out = (0 ... n).filter { j in
                let t = Double(j) / Double(n), u = x.x + t * (y.x - x.x), v = x.y + t * (y.y - x.y)
                return !slabs.contains { s in s.rings.reduce(false) { $0 != StationRouter.inRing(u, v, $1) } }
            }
            let gone = Double(out.count) * g.L[e] / Double(n + 1)
            // (the last metres to a lift's door and to the foot of some stairs are not drawn as a floor)
            if gone >
                (flights.contains(g.EA[e]) || flights.contains(g.EB[e]) ? 1.8 : 1)
            {
                bad
                    .append(
                        "\(e) L\(x.level) (\(Int(x.x)),\(Int(x.y)))-(\(Int(y.x)),\(Int(y.y))) \(String(format: "%.1f", gone)) of \(String(format: "%.1f", g.L[e])) m, \(pair)"
                    )
            }
        }
        #expect(pairs > 10)
        #expect(bad.isEmpty, "beside the floors: \(bad.joined(separator: "; "))")
    }

    /// On stairs the level is the next one that they lead to, once: never one they only pass, and never to and fro between the two. The place is theirs all the way.
    @Test(arguments: ["zurich", "luzern", "lausanne", "basel", "bern"])
    func aFlightChangesTheLevelOnce(_ key: String) throws {
        let m = try StationFiles.model(key).0, stops = m.stops.filter { $0.mode == "train" && !$0.ref.isEmpty },
            ids = Set(m.levels.map(\.id))
        var seen: Set<[Double]> = []
        for a in stops { for b in stops where a.id != b.id && seen.count < 4 {
            guard let r = StationRouter.route(
                m,
                from: .stop(.init(uic: a.uic, ref: a.ref, at: a.xy)),
                to: .stop(.init(uic: b.uic, ref: b.ref, at: b.xy)),
                prefs: Self.day
            ), !r.incomplete else { continue }
            func once(_ v: [Double]) -> [Double] {
                v.reduce(into: []) { if $0.last != $1 { $0.append($1) } }
            }
            let levels = once(r.points.map(\.level).filter(ids.contains))
            guard levels.count > 1, seen.insert(levels).inserted else { continue }
            let c = m.toCoordinate(r.points[0].xy), from = Station3DPoint.coordinate(
                latitude: c.latitude,
                longitude: c.longitude,
                level: r.points[0].level
            ), to = Station3DPoint.platform(uic: b.uic, ref: b.ref)
            var s = StationProgress(), floors: [Double] = [], away = 0.0, place = "", now = 0.0
            for (p, q) in zip(r.points, r.points.dropFirst()) {
                let n = max(1, Int(hypot(hypot(p.x - q.x, p.y - q.y), m.z(p.level) - m.z(q.level)) / 0.4))
                for k in 0 ..< n {
                    let t = Double(k) / Double(n), at = Station3D.XYL(
                        p.x + t * (q.x - p.x),
                        p.y + t * (q.y - p.y),
                        p.level + t * (q.level - p.level)
                    ), z = m.z(p.level) + t * (m.z(q.level) - m.z(p.level)), l = m.levels.floor(of: at.level)
                    var a = Self.look(m, at, from, to, accuracy: 30, now: now)
                    a.level = r.points[0].level
                    a.reading = .init(
                        estimate: .init(x: at.x, y: at.y, li: 0, level: l, levelProb: 0.6, levelProbs: [l: 0.6],
                                        sigma: 3, confident: true),
                        height: z,
                        steps: Int(now * 1.9),
                        hasPressure: true,
                        guesses: [SIMD4(at.x, at.y, z, 1)]
                    )
                    _ = s.look(a, in: m)
                    if let f = s.floor { floors.append(f) }
                    if let l = s.last, case let d = hypot(l.point.x - at.x, l.point.y - at.y), d > away {
                        (away, place) = (
                            d,
                            "\(at) \(p.level)>\(q.level) h \(z), seen at \(l.point), along \(s.along) of \((s.route?.points ?? []).filter { hypot($0.x - at.x, $0.y - at.y) < 14 }.map { "\(Int($0.x)),\(Int($0.y)) L\($0.level)" })"
                        )
                    }
                    now += 0.33
                }
            }
            #expect(once(floors) == levels, "\(a.ref)-\(b.ref)")
            // (where two flights go up beside each other the way may take the other one, some metres beside them)
            #expect(away < 7, "\(a.ref)-\(b.ref): the dot is \(away) m from them, at \(place)")
        } }
        #expect(!seen.isEmpty)
    }

    // MARK: What must not make a new way

    /// Somebody whose phone is right about everything, but for what a test makes wrong.
    private struct Exact {
        let m: Station3D.Model, from: Station3DPoint, to: Station3DPoint
        var s = StationProgress(), now = 0.0, steps = 0, leavesStreet = false, drift = 0.0, counts = true,
            hasHeight = true, level = 0.0
        var ways = 0, floors: Set<Double> = [], last: StationProgress.News?
        init(_ m: Station3D.Model, from p: Station3D.XYL, to: Station3DPoint) {
            let c = m.toCoordinate(p.xy)
            (self.m, self.to, level) = (m, to, p.level)
            from = .coordinate(latitude: c.latitude, longitude: c.longitude, level: p.level)
        }
        mutating func look(_ p: Station3D.XYL, z: Double? = nil, walks: Bool = true) {
            if walks, counts { steps += 1 }
            let high = z ?? m.z(p.level), l = m.levels.floor(of: p.level)
            var a = StationProgressTests.look(m, p, from, to, accuracy: 30, level: level, now: now)
            a.leavesStreet = leavesStreet
            a.reading = .init(
                estimate: .init(x: p.x, y: p.y, li: 0, level: l, levelProb: 0.6, levelProbs: [l: 0.6], sigma: 3,
                                confident: true),
                height: hasHeight ? high + drift : nil,
                steps: steps,
                hasPressure: hasHeight,
                guesses: [SIMD4(p.x, p.y, high, 1)],
                counts: counts
            )
            last = s.look(a, in: m)
            if case .way = last {
                ways += 1; if ProcessInfo.processInfo
                    .environment["WALK_TRACE"] !=
                    nil
                {
                    print(
                        "EXACT \(m.key) \(now) way at \(p) match \(s.last!) floor \(s.floor!) there \(s.isThere) keys \(StationRouter.prepare(m).platKeys[s.last!.edge] ?? []) ends \(m.graph.edges[s.last!.edge].name) \(s.route!.edges.last!) \(StationRouter.prepare(m).platKeys[s.route!.edges.last { $0 >= 0 }!] ?? [])"
                    )
                }
            }
            if let f = s
                .floor
            { if floors.insert(f).inserted,
                 ProcessInfo.processInfo
                     .environment["WALK_TRACE"] !=
                     nil { print("EXACT \(m.key) \(now) floor \(f) drift \(drift)") }
            }
            now += 0.33
        }
        mutating func walk(_ pts: [Station3D.XYL]) {
            for (p, q) in zip(pts, pts.dropFirst()) {
                let dz = m.z(q.level) - m.z(p.level), n = max(1, Int(hypot(hypot(p.x - q.x, p.y - q.y), dz) / 0.45))
                for k in 1 ... n { let t = Double(k) / Double(n); look(
                    .init(p.x + t * (q.x - p.x), p.y + t * (q.y - p.y), p.level + t * (q.level - p.level)),
                    z: m.z(p.level) + t * dz
                ) }
            }
        }
        mutating func stand(_ p: Station3D.XYL, _ seconds: Double, drift to: Double? = nil) {
            let was = drift, n = max(1, Int(seconds / 0.33))
            for k in 1 ... n { if let to { drift = was + (to - was) * Double(k) / Double(n) }; look(p, walks: false) }
        }
    }
    private static func route(_ m: Station3D.Model, _ a: Int, _ b: Int) throws -> [Station3D.XYL] {
        let r = try #require(StationRouter.plan(m, .node(a), .node(b), day))
        try #require(!r.incomplete)
        return r.r.pts
    }

    /// The walk ends somewhere along the platform; they wait elsewhere on it, and walk up and down.
    @Test(arguments: [
        ("thun", "1", "3"),
        ("bern", "3", "8"),
        ("zurich", "7", "12")
    ]) func whoWalksAboutOnTheirPlatformKeepsTheWay(_ key: String, _ a: String, _ b: String) throws {
        let m = try StationFiles.model(key).0, start = try Self.node(m, a, 0.1),
            ends = [0.1, 0.5, 0.9].map { try? Self.node(
                m,
                b,
                $0
            ) }.compactMap(\.self), g = StationRouter.prepare(m)
        let c = m.toCoordinate(g.nodes[ends[1]].xy), spot = Station3DPoint(
            latitude: c.latitude,
            longitude: c.longitude,
            level: g.nodes[ends[1]].level,
            isSpot: true
        )
        for to in [spot, .platform(uic: nil, ref: b)] {
            var x = Exact(m, from: g.nodes[start], to: to)
            x.walk(try #require(StationRouter.route(
                m,
                from: x.from.endpoint(in: m),
                to: to.endpoint(in: m),
                prefs: Self.day
            )).points)
            #expect(x.ways == 0, "as planned")
            let here = try #require(ends.min { hypot(
                g.nodes[$0].x - x.s.last!.point.x,
                g.nodes[$0].y - x.s.last!.point.y
            ) < hypot(g.nodes[$1].x - x.s.last!.point.x, g.nodes[$1].y - x.s.last!.point.y) })
            for n in ends where n != here { x.walk(try Self.route(m, here, n)); x.walk(try Self.route(m, n, here)) }
            #expect(x.ways == 0, "\(to.isSpot ? "to a coach" : "to the platform"): \(x.ways) new ways")
        }
    }

    /// The walk goes on to a place in the town, and they leave the station another way: out there the engine finds the way from where they are.
    @Test(arguments: ["thun", "bern", "olten"]) func whoLeavesByAnotherExitIsLeftToGPS(_ key: String) throws {
        let m = try StationFiles.model(key).0, g = StationRouter.prepare(m), start = try Self.node(
            m,
            key == "olten" ? "2" : "3",
            0.5
        ), p = g.nodes[start]
        func isStreet(_ n: Int) -> Bool {
            g.comp[n] == g.main && g.nodes[n].level == 0 && (g.outs[n])
                .allSatisfy {
                    let e = $0 / 2; return m.graph.edges.indices.contains(e) && g.outdoor[e] && g
                        .platKeys[e] == nil && m
                        .graph
                        .edges[e].kind == "walk"
                }
        }
        let streets = g.nodes.indices.filter { isStreet($0) && (60 ..< 260).contains(hypot(
            g.nodes[$0].x - p.x,
            g.nodes[$0].y - p.y
        )) }
        let one = try #require(streets.first), other = try #require(streets.max { hypot(
            g.nodes[$0].x - g.nodes[one].x,
            g.nodes[$0].y - g.nodes[one].y
        ) < hypot(g.nodes[$1].x - g.nodes[one].x, g.nodes[$1].y - g.nodes[one].y) })
        let c = m.toCoordinate(g.nodes[one].xy)
        var x = Exact(m, from: p, to: .coordinate(latitude: c.latitude, longitude: c.longitude, level: 0))
        x.leavesStreet = true
        let way = try Self.route(m, start, other), last = way.suffix(2)
        x.walk(way)
        // (up and down the last piece of street: far from the planned exit)
        let ways = x.ways
        var said = 0
        for k in 0 ..< 60 { x.look(k % 2 == 0 ? last.first! : last.last!); if x.last != nil { said += 1 } }
        #expect(x.ways == ways && said == 0, "\(x.ways - ways) ways back, \(said) of 60 looks held them")
    }

    /// A train runs into an underground station, a door opens: the air pressure goes up or down by some metres, and nobody has moved.
    @Test(arguments: [
        ("zurich", "31", "7"),
        ("bern", "3", "8"),
        ("olten", "2", "8")
    ]) func whoStandsIsInNoLift(_ key: String, _ a: String, _ b: String) throws {
        let m = try StationFiles.model(key).0, g = StationRouter.prepare(m), start = try Self.node(m, a, 0.1),
            to = Station3DPoint.platform(
                uic: nil,
                ref: b
            )
        let r = try #require(StationRouter.route(m, from: .node(start), to: to.endpoint(in: m), prefs: Self.day)),
            lifts = m.graph.edges.indices.filter { [
                "elevator",
                "escalator"
            ].contains(m.graph.edges[$0].kind) }
        func room(_ p: Station3D.XYL) -> Double {
            lifts.map { StationRouter.segDist(
                p.x,
                p.y,
                g.nodes[g.EA[$0]].xy,
                g.nodes[g.EB[$0]].xy
            ) }.min() ?? .infinity
        }
        // the place on the way that is nearest to a lift, but clearly not in it
        let cum = Int(r.length),
            places = (3 ..< max(4, cum - 15)).map { ($0, r.point(at: Double($0))) }
            .filter { p in m.levels.contains { $0.id == p.1.level } && (5.5 ..< 30).contains(room(p.1)) }
        let (at, p) = try #require(places.min { room($0.1) < room($1.1) })
        for (metres, seconds) in [(8.5, 5.0), (-8.5, 5), (12.7, 4), (4.2, 3), (-25, 9)] {
            var x = Exact(m, from: g.nodes[start], to: to)
            x.walk((0 ... at).map { r.point(at: Double($0)) })
            let floor = x.s.floor
            x.floors = []
            x.stand(p, 4)
            x.stand(p, seconds, drift: metres)
            x.stand(p, 7)
            x.stand(p, seconds, drift: 0)
            x.stand(p, 7)
            #expect(
                x.ways == 0 && x.floors == [floor],
                "\(metres) m in \(seconds) s, \(Int(room(p))) m from a lift: \(x.ways) ways, levels \(x.floors)"
            )
            x.walk((at ... (at + 10)).map { r.point(at: Double($0)) })
            #expect(x.ways == 0, "and they go on")
        }
    }

    /// The barometer says nothing for a while, after they have gone down where the journey did not say.
    @Test func afterAGapInThePressureTheLevelIsTheirs() throws {
        let m = try StationFiles.model("thun").0, g = StationRouter.prepare(m), a = try Self.node(m, "1", 0.1),
            to = Station3DPoint.platform(
                uic: nil,
                ref: "3"
            )
        let r = try #require(StationRouter.route(m, from: .node(a), to: to.endpoint(in: m), prefs: Self.day)),
            low = try #require(r.points.firstIndex { $0.level == -1 })
        var x = Exact(m, from: g.nodes[a], to: to)
        x.walk(Array(r.points[...low]) + [r.points[low + 1]])
        #expect(x.s.floor == -1)
        x.hasHeight = false
        for _ in 0 ..< 15 { x.look(r.points[low + 1]) }
        x.hasHeight = true
        x.floors = []
        for _ in 0 ..< 15 { x.look(r.points[low + 1]) }
        #expect(x.floors == [-1] && x.ways == 0, "\(x.floors), \(x.ways) ways")
    }

    // MARK: Without the sensors, and other cases

    fileprivate static func look(
        _ m: Station3D.Model,
        _ p: Station3D.XYL,
        _ from: Station3DPoint,
        _ to: Station3DPoint,
        accuracy: Double,
        level: Double = 0,
        now: Double
    ) -> StationProgress.Look {
        .init(
            fix: .init(coordinate: m.toCoordinate(p.xy), accuracy: accuracy, time: now * 1000),
            reading: nil,
            level: level,
            from: from,
            to: to,
            prefs: day,
            isShown: true,
            now: now
        )
    }

    /// A good fix on the platform is enough to go along the way; a poor one says nothing, and below ground none does.
    @Test func aGoodFixAloneIsEnoughOnThePlatform() throws {
        let m = try StationFiles.model("thun").0, a = try Self.node(m, "1", 0.1), to = Station3DPoint.platform(
            uic: nil,
            ref: "3"
        ), g = StationRouter.prepare(m), p = g.nodes[a]
        let c = m.toCoordinate(p.xy), from = Station3DPoint.coordinate(
            latitude: c.latitude,
            longitude: c.longitude,
            level: 0
        )
        let r = try #require(StationRouter.route(
            m,
            from: from.endpoint(in: m),
            to: to.endpoint(in: m),
            prefs: Self.day
        ))
        var s = StationProgress(), along: [Double] = []
        for k in 0 ... 20 {
            if case .on(let metres) = s.look(
                Self.look(m, r.point(at: Double(k) * 1.3), from, to, accuracy: 5, now: Double(k)),
                in: m
            ) { along.append(metres) } else { Issue.record("\(k) s: not on it") }
        }
        #expect(along == along.sorted() && abs(along.last! - 26) < 2, "\(along)")
        let poor = s.look(Self.look(m, r.point(at: 60), from, to, accuracy: 40, now: 21), in: m), below = s.look(
            Self.look(m, r.point(at: 60), from, to, accuracy: 5, level: -1, now: 22),
            in: m
        )
        #expect(poor == nil && below == nil && s.along == along.last)
    }

    /// The map is not in sight, or the phone may not tell its motion: only fixes. They wait at the end of the way, and every minute the fix is on the next platform for a while.
    @Test(arguments: [
        ("thun", "1", "3"),
        ("olten", "2", "8"),
        ("bern", "3", "8")
    ]) func whoWaitsOnTheRightPlatformStaysThereWithFixesAlone(_ key: String, _ a: String, _ b: String) throws {
        let m = try StationFiles.model(key).0, g = StationRouter.prepare(m), p = g.nodes[try Self.node(m, a, 0.1)],
            c = m.toCoordinate(p.xy)
        let from = Station3DPoint.coordinate(latitude: c.latitude, longitude: c.longitude, level: p.level),
            to = Station3DPoint.platform(
                uic: nil,
                ref: b
            )
        let r = try #require(StationRouter.route(
            m,
            from: from.endpoint(in: m),
            to: to.endpoint(in: m),
            prefs: Self.day
        )), end = try #require(r.points.last)
        // (the nearest place on another platform of that height)
        func far(_ q: Station3D.XYL) -> Double {
            hypot(q.x - end.x, q.y - end.y)
        }
        var next = Station3D.XYL(1e6, 1e6, end.level)
        for e in 0 ..< g.E where g.ok[e] && g.comp[g.EA[e]] == g.main {
            guard let refs = g.platKeys[e], !refs.contains(b) else { continue }
            let q = g.nodes[g.EA[e]]
            if q.level == end.level, g.nodes[g.EB[e]].level == end.level, far(q) > 8, far(q) < far(next) { next = q }
        }
        try #require(far(next) < 60)
        var s = StationProgress(), now = 0.0, ways = 0
        func look(_ p: Station3D.XYL) {
            now += 0.33; if case .way = s.look(
                Self.look(m, p, from, to, accuracy: 9, level: end.level, now: now),
                in: m
            ) { ways += 1 }
        }
        let steps = Int(Double(r.length) / 0.43)
        for k in 0 ... steps { look(r.point(at: Double(k) * 0.43)) }
        let planned = ways
        for _ in 0 ..< 15 { for _ in 0 ..< 30 { look(end) }; for _ in 0 ..< 30 { look(next) } }
        #expect(ways == planned, "\(ways - planned) new ways, the next one \(far(next)) m off")
        // (a quarter of an hour with the error of an ordinary phone: 6 m either way, a new one every twenty seconds)
        var random = WalkSim.Random(1), e = SIMD2(0.0, 0.0), keep = exp(-0.33 / 20)
        ways = 0
        for _ in 0 ..< 2700 {
            e = e * keep + SIMD2(random.gauss(), random.gauss()) * 6 * (1 - keep * keep).squareRoot()
            look(.init(end.x + e.x, end.y + e.y, end.level))
        }
        print("WALKS \(key) waiting 15 min with fixes alone: \(ways) new ways")
        #expect(ways <= 2, "\(ways) new ways in a quarter of an hour")
    }

    /// The engine's walk took the place of the station's: metres along the old way are none of that one's, so the station begins again from where they are.
    @Test func afterAnotherWalkTheStationBeginsAnew() throws {
        let m = try StationFiles.model("thun").0, a = try Self.node(m, "1", 0.1), g = StationRouter.prepare(m),
            c = m.toCoordinate(g.nodes[a].xy)
        let from = Station3DPoint.coordinate(latitude: c.latitude, longitude: c.longitude, level: 0),
            to = Station3DPoint.platform(
                uic: nil,
                ref: "3"
            )
        let r = try #require(StationRouter.route(
            m,
            from: from.endpoint(in: m),
            to: to.endpoint(in: m),
            prefs: Self.day
        ))
        var s = StationProgress()
        for k in 0 ... 10 { _ = s.look(
            Self.look(m, r.point(at: Double(k) * 1.3), from, to, accuracy: 5, now: Double(k)),
            in: m
        ) }
        let floor = s.floor, here = r.point(at: 14)
        var next = Self.look(m, here, from, to, accuracy: 5, now: 11)
        next.isStations = false
        guard case .way(let way) = s.look(next, in: m) else { Issue.record("it goes on along the old one"); return }
        let begins = m.toLocal(way.walk.coordinates[0])
        #expect(s.floor == floor && hypot(begins.x - here.x, begins.y - here.y) < 2 && way.past == nil && way
            .joined == nil)
    }

    /// They say that they are a level below: the way goes on from there at once, near to where they were, also without the sensors, and the journey's old level does not take them back.
    @Test func whoSaysTheirLevelIsThereAtOnce() throws {
        let m = try StationFiles.model("thun").0, a = try Self.node(m, "1", 0.1), g = StationRouter.prepare(m),
            c = m.toCoordinate(g.nodes[a].xy), to = Station3DPoint.platform(uic: nil, ref: "3"),
            from = Station3DPoint.coordinate(latitude: c.latitude, longitude: c.longitude, level: 0)
        let r = try #require(StationRouter.route(
            m,
            from: from.endpoint(in: m),
            to: to.endpoint(in: m),
            prefs: Self.day
        )),
            low = try #require(r.points.firstIndex { $0.level == -1 }), here = r.points[low]
        // (ten metres before the stairs)
        let flat = zip(r.points[...low], r.points[1 ... low]).reduce(0) { $0 + hypot($1.0.x - $1.1.x, $1.0.y - $1.1.y) }
        var s = StationProgress()
        for k in 0 ... 5 { _ = s.look(
            Self.look(m, r.point(at: max(0, flat - 25 + Double(k) * 1.3)), from, to, accuracy: 5, now: Double(k)),
            in: m
        ) }
        var look = Self.look(m, here, from, to, accuracy: 5, now: 6)
        look.told = .init(level: -1, n: 1)
        #expect(s.look(look, in: m) != nil && s.floor == -1)
        #expect(s.last.map { m.levels.floor(of: $0.point.level) } == -1)
        for k in 7 ... 20 {
            look.now = Double(k)
            _ = s.look(look, in: m)
            #expect(s.floor == -1, "\(k) s")
        }
    }

    /// Another platform on the way: it goes on from where they are. Behind them is where they went, with its levels.
    @Test func anotherPlatformIsReachedFromWhereTheyAre() throws {
        let m = try StationFiles.model("thun").0, a = try Self.node(m, "1", 0.1), g = StationRouter.prepare(m),
            c = m.toCoordinate(g.nodes[a].xy)
        let from = Station3DPoint.coordinate(latitude: c.latitude, longitude: c.longitude, level: 0),
            to = Station3DPoint.platform(
                uic: nil,
                ref: "3"
            ), other = Station3DPoint.platform(uic: nil, ref: "5")
        let r = try #require(StationRouter.route(
            m,
            from: from.endpoint(in: m),
            to: to.endpoint(in: m),
            prefs: Self.day
        ))
        var s = StationProgress()
        for k in 0 ... 10 { _ = s.look(
            Self.look(m, r.point(at: Double(k) * 1.3), from, to, accuracy: 5, now: Double(k)),
            in: m
        ) }
        let here = r.point(at: 14)
        guard case .way(let way) = s.look(Self.look(m, here, from, other, accuracy: 5, now: 11), in: m)
        else { Issue.record("no way"); return }
        let begins = m.toLocal(way.walk.coordinates[0]), end = m.toLocal(way.walk.coordinates.last!)
        #expect(hypot(begins.x - here.x, begins.y - here.y) < 2)
        #expect(way.walk.endsAtPlatform && m.stops.filter { $0.ref == "5" }.contains { hypot(
            $0.xy.x - end.x,
            $0.xy.y - end.y
        ) < 250 })
        #expect(!way.walk.directions.isEmpty && way.walk.seconds > 20 && way.walk.levels.contains { $0 < 0 })
    }
}

nonisolated extension Station3D.Stop {
    /// Where a walk can begin or end at it.
    var walkNodes: [Int] { nodes.isEmpty ? node < 0 ? [] : [node] : nodes }
}
