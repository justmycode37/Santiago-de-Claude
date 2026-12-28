import CoreLocation
import Foundation

/// Which of the vehicles around someone is in: the one whose way they go along, in its direction, about when its times say, and that has stood where they stood. Beside a railway there are roads, on the next track goes another
/// train, and at the other edge of the platform stands a third one. So nobody is put into a vehicle before they have gone some way with it, nor while a second one would do nearly as well.
nonisolated struct OwnDetect: Sendable {
    struct Candidate: Sendable {
        var id: String, way: OwnWay, length: Double
        /// Its times are measured ones, not the timetable's.
        var isLive = true
        /// It is the ride of the journey they follow.
        var isPlanned = false
    }
    struct Found: Sendable, Equatable {
        var id: String, run: Int, place: Double, cost: Double
        /// They have stood at its stops with it, so many times; and how far beside its way they are on average (m).
        var stood = 0, beside = 0.0
        /// They went through one where it stops: they are not in it.
        var through = 0
        static func == (a: Found, b: Found) -> Bool { a.id == b.id }
    }

    enum Tuning {
        /// Seconds of fixes that are looked at, and how accurate they have to be (m).
        static let backS = 75.0, backOnRoadS = 140.0, good = 50.0
        /// How far and how long they have to have gone with one, and how fast at some time: with the ride of their journey, and with any other.
        static let planned = (metres: 60.0, seconds: 8.0, speed: 3.0), other = (metres: 200.0, seconds: 18.0, speed: 5.0)
        /// What speaks against the one that is taken at most, by how much less than against the next one, and for how long that has to hold (s).
        static let most = 3.0, mostUnproven = 2.5, mostPlanned = 9.0, margin = 2.5, holdsS = 4.0
        /// So far beside its way on average (m) nobody is put into one: a road may be there.
        static let besides = 6.5
        static let plan = 3.0
    }

    /// The fixes of the last while, the newest last.
    private(set) var fixes: [LiveFix] = []
    private var first: (id: String, t: Double)?
    /// The one they were in before: they may go on in it.
    var last: (id: String, t: Double)?

    mutating func take(_ f: LiveFix) {
        guard f.accuracy <= Tuning.good, f.time > (fixes.last?.time ?? 0) else { return }
        fixes.append(f)
        fixes.removeAll { $0.time < f.time - 150_000 }
    }
    mutating func reset() { (fixes, first) = ([], nil) }

    /// They have gone fast and far enough of late to be in one at all: only then the vehicles around are looked at.
    var isMoving: Bool {
        guard let z = fixes.last, let a = fixes.first(where: { $0.time >= z.time - 30_000 }) else { return false }
        return LiveGeo.distM(a.coordinate, z.coordinate) > Tuning.planned.metres - 10
    }

    /// The one they are in, once that is clear. - Parameter all: those near them
    mutating func look(_ all: [Candidate]) -> Found? {
        guard isMoving, let now = fixes.last.map({ $0.time / 1000 }) else { first = nil; return nil }
        let some = all.compactMap { c in cost(c).map { (c, $0) } }.sorted { $0.1.cost < $1.1.cost }
        guard let (c, best) = some.first, best.cost <= (c.isPlanned ? Tuning.mostPlanned - Tuning.plan : best.stood > 0 ? Tuning.most : Tuning.mostUnproven), c.isPlanned || abs(best.beside) < Tuning.besides && (best.through == 0 || isRoad(c)), some.count < 2 || some[1].1.cost - best.cost >= Tuning.margin else { first = nil; return nil }
        if first?.id != c.id { first = (c.id, now) }
        return now - first!.t >= (c.isPlanned ? Tuning.holdsS / 2 : Tuning.holdsS) ? best : nil
    }

    /// What speaks against being in one (the less the better); nil: they cannot be in it.
    func cost(_ c: Candidate) -> Found? {
        guard let z = fixes.last, !c.way.isEmpty else { return nil }
        let t1 = z.time / 1000
        // Since when they go along: the last while, but not what was before they came to it.
        guard let due = c.way.timed(at: t1) else { return nil }
        let reach = (c.isPlanned ? 1200.0 : 600) * 25, near = (due - reach) ... (due + reach)
        guard let last = (0..<c.way.runCount).compactMap({ n in c.way.project(z.coordinate, run: n, in: near).map { (n, $0) } }).filter({ turn($0.1, z) ?? 0 < 60 }).min(by: { abs($0.1.right) < abs($1.1.right) }),
              abs(last.1.right) < max(25, 2 * z.accuracy), let late = c.way.late(at: last.1.s, t1) else { return nil }
        let run = last.0
        guard late < (c.isPlanned ? 1800 : c.isLive ? 420 : 900), late > (c.isPlanned ? -240 : -100) else { return nil }
        var on: [(f: LiveFix, hit: OwnWay.Hit)] = [(z, last.1)], s = last.1.s, off = 0, was = z
        for f in fixes.reversed().dropFirst() where f.time > z.time - (isRoad(c) ? Tuning.backOnRoadS : Tuning.backS) * 1000 {
            guard was.time - f.time >= 900 else { continue }
            let far = max(f.speed ?? 0, was.speed ?? 0, 4) * 1.4 * (was.time - f.time) / 1000 + 2 * f.accuracy + 25
            guard let h = c.way.project(f.coordinate, run: run, in: (s - far) ... (s + f.accuracy + 15)), abs(h.right) < max(22, 2 * f.accuracy) else { off += 1; if off > 2 { break }; continue }
            (off, s, was) = (0, h.s, f)
            on.append((f, h))
        }
        on.reverse()
        // (so many as follow each other tell what each of them does)
        guard on.count >= 5, let a = on.first else { return nil }
        let need = c.isPlanned || self.last.map({ $0.id == c.id && t1 - $0.t < 600 }) == true ? Tuning.planned : Tuning.other, seconds = (z.time - a.f.time) / 1000, metres = last.1.s - a.hit.s
        guard metres >= need.metres, seconds >= need.seconds, on.contains(where: { ($0.f.speed ?? metres / seconds) >= need.speed }) else { return nil }

        var cost = 0.0
        // Beside it: what the fixes are off on average. Those that follow each other are off by the same.
        let each = max(1, min(seconds / 12, Double(on.count) / 4)), weights = on.map { 1 / pow(max(4, $0.f.accuracy), 2) }, all = weights.reduce(0, +)
        let beside = zip(on, weights).reduce(0) { $0 + $1.0.hit.right * $1.1 } / all, error = (on.count.asDouble / all).squareRoot()
        cost += pow(beside, 2) / (2 * (pow(2.6, 2) + pow(0.55 * error, 2) / each))
        let spread = (zip(on, weights).reduce(0) { $0 + pow($1.0.hit.right - beside, 2) * $1.1 } / all).squareRoot()
        cost += pow(max(0, spread - 0.8 * error) / 4, 2) / 2 * min(3, each)
        // Its direction, all the way.
        let turns = on.compactMap { turn($0.hit, $0.f) }
        if !turns.isEmpty {
            let mean = turns.reduce(0, +) / Double(turns.count)
            guard mean < 45 else { return nil }
            cost += pow(max(0, mean - 6) / 10, 2) / 2 * 2
        }
        // Its times: some are late, few are early, and none of them by much more in one minute.
        let usual = c.isPlanned ? 150.0 : c.isLive ? 45 : 100
        cost += 2 * log(1 + pow(late / usual * (late < 0 ? 1.6 : 1), 2) / 3)
        if let before = c.way.late(at: a.hit.s, a.f.time / 1000) {
            // (at a stop it is in time for as long as it may stand there)
            let more = late - before
            cost += min(6, pow(max(0, abs(more) - 5) / (9 + 0.16 * seconds), 2) / 2)
        }
        // Its stops: it does not run through one, and stands at it as they do.
        var stood = 0, through = 0
        for stop in c.way.stops.dropFirst() where stop > a.hit.s + 20 && stop < last.1.s - 60 {
            let there = on.filter { abs($0.hit.s - stop) < max(60, c.length / 2 + 30) }
            guard there.count >= 2 else { continue }
            let slow = there.map { $0.f.speed ?? 1 }.min()!
            if slow > 6 { cost += isRoad(c) ? 4 : 8; through += 1 } else if slow < 1 { stood += 1 }
        }
        // One standing where it does not stop is on another way, or in a car.
        var k = 0
        while k < on.count {
            guard let v = on[k].f.speed, v < 0.7 else { k += 1; continue }
            let from = k
            while k < on.count, on[k].f.speed ?? 0 < 0.7 { k += 1 }
            let long = (on[min(k, on.count - 1)].f.time - on[from].f.time) / 1000, isThere = c.way.stops.contains { abs($0 - on[from].hit.s) < c.length / 2 + 40 }
            if isThere, long >= 5 { stood += 1 } else if !isThere, long >= 4 { cost += isRoad(c) ? 0.5 : 1 }
        }
        // On the road there are cars: only who has stood at two of its stops with it is in a bus.
        if isRoad(c), !c.isPlanned, stood < 2, self.last?.id != c.id { return nil }
        cost -= min(3, 1.5 * Double(stood))
        if let v = on.compactMap(\.f.speed).max(), v > OwnMotion.of(c.way.mode).fastest * (isRail(c) ? 1.3 : 1.15) { return nil }
        if c.isPlanned { cost -= Tuning.plan }
        if self.last.map({ $0.id == c.id && t1 - $0.t < 600 }) == true { cost -= 2 }
        return Found(id: c.id, run: run, place: last.1.s, cost: cost, stood: stood, beside: beside, through: through)
    }

    private func isRoad(_ c: Candidate) -> Bool { c.way.mode == .bus || c.way.mode == .onDemand }
    private func isRail(_ c: Candidate) -> Bool { c.way.mode == .rail }
    /// Degrees between the way and where the phone goes, where it says so.
    private func turn(_ h: OwnWay.Hit, _ f: LiveFix) -> Double? { (f.speed ?? 0) > 2.5 ? f.course.map { LiveGeo.turn($0, h.course) } : nil }
}

nonisolated private extension Int { var asDouble: Double { Double(self) } }
