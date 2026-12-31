// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

/// A change from a train deep below a station to the street, with what a phone says there: nothing in the tunnel, then places some tens of metres off that hop among a few and stand for seconds, always
/// said to be better than they are, and good ones only out in the street. Made up, in the shape such fixes have (docs/live.md). They get off anywhere along the platform; the journey knows only which one.
nonisolated struct StationBelowTests {
    typealias R = StationRouter
    init() throws {
        try RulesDoor.open()
    }

    struct Score {
        /// The way was worked out anew; the shown next change of level was another one than theirs: how often, the longest and all of it (s); metres of the walked line that go back over itself.
        var ways = 0, wrong = 0, longest = 0.0, wrongS = 0.0, again = 0.0, seconds = 0.0
        /// Seconds after they came out until the level was the street's; and whether the way ended where they are.
        var outAfter: Double?, ends = false
        /// Seconds in which the level said was another one than theirs, but for 5 s after each change.
        var level = 0.0
    }
    struct Case: Sendable { var key: String, from: String, exit: (Station3D.Model) -> Int?, name: String }

    private static let day = R.Prefs(day: "2026-12-28")

    /// Their next change of level from here on: which level it leads to; nil: there is none any more.
    private static func next(_ pts: [Station3D.XYL], after k: Int) -> Double? {
        guard pts.indices.contains(k) else { return nil }
        return pts[k...].dropFirst().first { abs($0.level - pts[k].level) > 0.6 }
            .map { $0.level > pts[k].level ? 1 : -1 }
    }

    static func run(_ m: Station3D.Model, from ref: String, share: Double, to end: Int, seed: Int,
                    trace: Bool = false) async throws -> Score
    {
        let sim = WalkSim(m: m), stop = try #require(m.stops.firstIndex { $0.mode == "train" && $0.ref == ref }),
            g = R.prepare(m), here = m.stops[stop].walkNodes.map { ($0, g.nodes[$0]) }
        let on = here.map(\.1), wide = on.map(\.x).max()! - on.map(\.x).min()! > on.map(\.y).max()! - on.map(\.y).min()!
        let sorted = here.sorted { wide ? $0.1.x < $1.1.x : $0.1.y < $1.1.y },
            start = sorted[min(sorted.count - 1, Int(share * Double(sorted.count)))].0
        let walk = try #require(sim.path([start, end])), all = sim.truth(walk.pts, walk.edges)
        let e = g.nodes[end], to = Station3DPoint.coordinate(
            latitude: m.toCoordinate(e.xy).latitude, longitude: m.toCoordinate(e.xy).longitude, level: e.level
        ), from = Station3DPoint.platform(uic: nil, ref: ref)
        let planned = try #require(R.route(m, from: from.endpoint(in: m), to: to.endpoint(in: m), prefs: day))
        var rnd = WalkSim.Random(seed), s = Score(), shown = planned.points, along = 0.0, progress = StationProgress()
        let session = IndoorSession(m, day: "2026-12-28",
                                    options: .init(seed: UInt32(seed + 1)))
        let first = shown[0], compassOff = 25 * rnd.gauss(), high = 1 + 0.1 * rnd.gauss()
        // (WALK_KNOWN=1: it is known to some metres where they got off)
        let off = all[0].p, isKnown = ProcessInfo.processInfo.environment["WALK_KNOWN"] != nil
        await session.start(
            level: first.level,
            at: isKnown ? .init(off.x + 8, off.y) : first.xy,
            within: isKnown ? 12 : nil,
            key: "walk 1"
        )
        // (the fix before the tunnel, half a kilometre back)
        var fix = LiveFix(coordinate: m.toCoordinate(.init(first.x + 420, first.y)), accuracy: 53, time: -20_000)
        // the few places it hops among, and when the next one comes
        let around = (0 ..< 5).map { _ in SIMD2(rnd.gauss(), rnd.gauss()) * 38 }
        var comes = 35 + 25 * rnd.next(), spot = 0, phase = 0.0, heading = 0.0, lastTurn: Double?, wrongSince: Double?,
            changed = -99.0, was = m.levels.floor(of: walk.pts[0].level), out: Double?, past: [SIMD2<Double>] = []
        for (k, now) in all.enumerated() {
            let t = 100 + now.t, next = all[min(k + 1, all.count - 1)].p, dx = next.x - now.p.x, dy = next.y - now.p.y,
                walks = now.kind != "elevator" && now.kind != "escalator" && hypot(dx, dy) > 0.01
            if walks { heading = (atan2(dx, dy) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360) }
            let turn = lastTurn.map { IndoorFilter.angle(heading, $0) } ?? 0
            lastTurn = heading
            for n in 0 ..< 5 {
                phase += walks ? 0.02 * (now.kind == "stairs" ? 1.7 : 1.8) : 0
                let up = walks ? 3 * sin(2 * .pi * phase) + 0.2 * rnd.gauss() : 0.15 * rnd.gauss()
                await session.moved(t: t + Double(n) * 0.02, gravity: .init(0, 1, 0.05),
                                    acceleration: .init(0, up / 9.81, 0),
                                    rotation: .init(0, turn / 0.1 * .pi / 180, 0))
            }
            let isOut = now.p.level > -0.3 && sim.isOutdoors(now.p), z = m.z(now.p.level) * high
            if k % 5 == 0 {
                await session.compass((heading + compassOff + (isOut ? 6 : 30) * rnd.gauss() + 720)
                    .truncatingRemainder(dividingBy: 360), accuracy: isOut ? 15 : 35, now: t)
            }
            if k % 10 == 0 {
                await session.pressure(960 - z / 8.8 + 0.02 * rnd.gauss() + 0.03 * sin(now.t / 40), t: t,
                                       height: z + 0.12 * rnd.gauss() + 0.25 * sin(now.t / 40))
            }
            if isOut, out == nil { (out, comes) = (now.t, now.t + 4) }
            if now.t >= comes {
                if rnd.next() < 0.4 { spot = Int(rnd.next() * 5) }
                let off = isOut ? SIMD2(rnd.gauss(), rnd.gauss()) * 5 : around[spot],
                    acc = isOut ? 8 + 6 * rnd.next() : 14 + 25 * rnd.next(), at = m.toCoordinate(now.p.xy + off)
                fix = LiveFix(coordinate: at, accuracy: acc, time: now.t * 1000)
                await session.gps(
                    latitude: at.latitude,
                    longitude: at.longitude,
                    accuracy: acc,
                    course: nil,
                    at: t,
                    now: t
                )
                comes = now.t + (isOut ? 1 : rnd.next() < 0.1 ? 21 : 1 + 4 * rnd.next())
            }
            guard k % 3 == 0 else { continue }
            func place() -> (k: Int, p: Station3D.XYL) {
                // (a lift at the very beginning has no length)
                guard along > 0.01 else { return (0, shown[0]) }
                var left = along
                for i in shown.indices.dropLast() {
                    let l = hypot(shown[i + 1].x - shown[i].x, shown[i + 1].y - shown[i].y)
                    if left <= l, l > 0 { return (i, shown[i]) }
                    left -= l
                }
                return (shown.count - 1, shown.last!)
            }
            let reading = await session.reading(for: m.key, now: t)
            let news = progress.look(.init(
                fix: fix, reading: reading,
                level: progress.last == nil ? first.level : m.levels.floor(of: place().p.level),
                from: from, to: to, prefs: day, isShown: true, now: now.t
            ), in: m)
            if let p = progress.stairs { await session.climbs(at: p, now: t) }
            if case .way(let w) = news {
                s.ways += 1
                (shown, along) = (progress.route!.points, 0)
                past += (w.past?.coordinates ?? []).map { m.toLocal($0) }.map { SIMD2($0.x, $0.y) }
            } else if case .on(let a) = news { along = a }
            let floor = m.levels.floor(of: now.p.level)
            if floor != was { (was, changed) = (floor, now.t) }
            if now.t - changed > 5, now.kind == "walk", let f = progress.floor, f != floor { s.level += 0.3 }
            // what they are told to look for next, and what is next (out in the street GPS and the engine say it)
            if now.kind == "walk", !(out != nil && progress.floor == 0), now.t - changed > 5 {
                let mine = walk.pts.indices.dropLast().min { a, b in
                    func d(_ i: Int) -> Double {
                        R
                            .segDist(now.p.x, now.p.y, walk.pts[i].xy, walk.pts[i + 1].xy) + 30 *
                            abs(walk.pts[i].level - now.p.level)
                    }
                    return d(a) < d(b)
                }!
                let isWrong = Self.next(shown, after: place().k) != Self.next(walk.pts, after: mine)
                    || abs(place().p.level - now.p.level) > 0.6
                if isWrong { if wrongSince == nil { wrongSince = now.t; s.wrong += 1 }; s.wrongS += 0.3 }
                if let w = wrongSince { s.longest = max(s.longest, now.t - w) }
                if !isWrong { wrongSince = nil }
            }
            if let out, s.outAfter == nil, progress.floor == 0 { s.outAfter = now.t - out }
            if trace, k % 30 == 0 {
                let e = reading?.estimate
                print(
                    "B \(Int(now.t)) \(now.kind) \(Int(now.p.x)),\(Int(now.p.y)) L\(now.p.level) est \(e.map { "\(Int($0.x)),\(Int($0.y)) L\($0.level) s\(Int($0.sigma))" } ?? "-") floor \(progress.floor ?? .nan) along \(Int(along)) at L\(place().p.level) ways \(s.ways) \(wrongSince == nil ? "" : "WRONG")"
                )
            }
        }
        // (a piece that goes back along one before it)
        for i in past.indices.dropFirst(2) {
            let a = past[i - 1], b = past[i], mid = (a + b) / 2
            if (1 ..< i - 1).contains(where: { R.segDist(
                mid.x,
                mid.y,
                .init(past[$0 - 1].x, past[$0 - 1].y),
                .init(past[$0].x, past[$0].y)
            ) < 1.5 }) {
                s.again += hypot(b.x - a.x, b.y - a.y)
            }
        }
        s.seconds = all.last!.t
        s.ends = progress.floor == m.levels.floor(of: walk.pts.last!.level)
        return s
    }

    /// Where they got off is known to some metres: they are looked for there, not all along the platform.
    @Test func whoGotOffHereBeginsHere() async throws {
        let m = try LevelWordsTests.model("zurich").0, g = R.prepare(m),
            stop = try #require(m.stops.firstIndex { $0.mode == "train" && $0.ref == "43" }),
            ends = m.stops[stop].walkNodes.map { g.nodes[$0] }.sorted { $0.x < $1.x }, at = try #require(ends.first)
        func sigma(_ within: Double?) async -> (off: Double, sigma: Double) {
            let s = IndoorSession(m, day: "2026-12-28", options: .init(seed: 3))
            await s.start(level: at.level, at: at.xy, within: within, key: "walk 1")
            let e = await s.reading(for: m.key, now: 0)!.estimate
            return (hypot(e.x - at.x, e.y - at.y), e.sigma)
        }
        let known = await sigma(12), unknown = await sigma(nil)
        #expect(known.off < 20 && known.sigma < 25, "\(known)")
        #expect(unknown.sigma > 2 * known.sigma, "\(unknown)")
    }

    /// The ways out to the street: the end of the way to one of the model's stops out there, else its exits.
    static func ends(_ m: Station3D.Model) -> [Int] {
        let g = R.prepare(m), sim = WalkSim(m: m)
        let stops = m.stops.indices.filter { m.stops[$0].mode != "train" }.compactMap { m.stops[$0].walkNodes.first }
            .filter { g.nodes[$0].level == 0 && g.comp[$0] == g.main && sim.isOutdoors(g.nodes[$0]) }
        return stops.enumerated().filter { $0.offset % max(1, stops.count / 3) == 0 }.prefix(3).map(\.element)
    }

    /// What a change of the rules may not make worse, of the walks with the first seed: the means of the ways worked out anew, of the seconds with a wrong next step and on a wrong level, and the longest time with a wrong next step.
    struct Limit: Sendable { var key: String, ref: String, ways: Double, wrongS: Double, levelS: Double,
                                 longest: Double,
                                 ends: Int
    }
    static let limits = [
        Limit(key: "zurich", ref: "43", ways: 5.5, wrongS: 22, levelS: 15, longest: 95, ends: 8),
        Limit(key: "zurich", ref: "32", ways: 5, wrongS: 56, levelS: 52, longest: 190, ends: 7),
        Limit(key: "bern", ref: "2", ways: 4, wrongS: 20, levelS: 17, longest: 80, ends: 7),
        Limit(key: "stadelhofen", ref: "2", ways: 3, wrongS: 9, levelS: 4, longest: 35, ends: 8)
    ]

    /// (A large station and a small one; all of them when `WALK_SEEDS` asks for more.)
    @Test(.timeLimit(.minutes(5)), arguments: limits.filter {
        ["43", "2"].contains($0.ref) && $0.key != "bern" || ProcessInfo.processInfo.environment["WALK_SEEDS"] != nil
    })
    func theWayIsKeptWithAPoorPosition(_ limit: Limit) async throws {
        let (key, ref) = (limit.key, limit.ref), m = try LevelWordsTests.model(key).0
        let env = ProcessInfo.processInfo.environment, seeds = env["WALK_SEEDS"].flatMap(Int.init) ?? 1
        var all: [Score] = []
        for end in Self.ends(m) {
            for share in [0.08, 0.5, 0.92] {
                for seed in 1 ... seeds {
                    all.append(try await Self.run(m, from: ref, share: share, to: end, seed: seed,
                                                  trace: env["WALK_TRACE"] != nil))
                }
            }
        }
        func average(_ f: (Score) -> Double) -> Double {
            all.map(f).reduce(0, +) / Double(max(1, all.count))
        }
        func mean(_ f: (Score) -> Double) -> String {
            String(format: "%.1f", average(f))
        }
        print(
            "BELOW \(key) \(ref): \(all.count) walks of \(mean(\.seconds)) s; anew \(mean { Double($0.ways) }) (at most \(all.map(\.ways).max() ?? 0)); next step wrong \(mean { Double($0.wrong) }) times, \(mean(\.wrongS)) s, longest \(Int(all.map(\.longest).max() ?? 0)) s; level wrong \(mean(\.level)) s; back over itself \(mean(\.again)) m; street after \(mean { $0.outAfter ?? 60 }) s; ends right \(all.filter(\.ends).count)"
        )
        #expect(!all.isEmpty)
        // (with a place this poor some walks go wrong for a while; no way may be worked out again and again)
        #expect(all.allSatisfy { $0.ways <= 20 }, "\(all.map(\.ways))")
        #expect(all.filter(\.ends).count * 4 >= all.count * 3)
        guard seeds == 1 else { return }
        #expect(all.count == 9)
        #expect(average { Double($0.ways) } <= limit.ways)
        #expect(average(\.wrongS) <= limit.wrongS)
        #expect(average(\.level) <= limit.levelS)
        #expect((all.map(\.longest).max() ?? 0) <= limit.longest)
        #expect(all.filter(\.ends).count >= limit.ends)
    }
}
