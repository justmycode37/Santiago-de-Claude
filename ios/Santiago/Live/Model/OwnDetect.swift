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
        /// It has been seen at a stop of late: its times are right to some minutes.
        var isSure = false

        fileprivate var isBus: Bool { way.mode == .bus || way.mode == .onDemand }
        /// Where it goes there are cars and bicycles too.
        fileprivate var isInTraffic: Bool { isBus || way.mode == .tram }
    }
    struct Found: Sendable, Equatable {
        var id: String, run: Int, place: Double, cost: Double, late: Double
        /// How far beside its way they are on average (m).
        var beside = 0.0
        static func == (a: Found, b: Found) -> Bool { a.id == b.id }
    }
    /// What its stops have told, one after the other: a single one tells little.
    struct Proof: Sendable {
        /// Where they stood when it was at a stop: metres ahead of the middle of its place there, by the stop's number.
        var stood: [Int: Double] = [:]
        /// Those they went through, though it does not run through them for want of somebody.
        var through: Set<Int> = []
        fileprivate var t = 0.0

        /// How far ahead of its middle they sit by all of them; nil: it has not stood anywhere with them.
        var offset: Double? { stood.isEmpty ? nil : stood.values.reduce(0, +) / Double(stood.count) }
        /// It stood at several with them, and they sat in it.
        func isInside(_ length: Double) -> Bool {
            guard let o = offset.map(abs), stood.count >= 2 else { return false }
            return o < length / 2 - 8 || stood.count >= 3 && o < length / 2 + 1
        }
        /// They went through more of its stops than they stood at. One of them may be a stop that nobody wanted, where they go exactly where it does.
        func isThrough(beside: Double) -> Bool { through.count > stood.count + (abs(beside) < 3 ? 1 : 0) }
        /// Beside a tram: they are not in it, by its stops.
        func isBehind(_ length: Double) -> Bool { stood.count >= 4 && abs(offset!) > length / 2 + 1 || through.count > 1 && through.count * 2 > stood.count }
    }

    enum Tuning {
        /// Seconds of fixes that are looked at, and how accurate they have to be (m); more of them where few come.
        static let backS = 75.0, backInTrafficS = 200.0, backAtMostS = 240.0, good = 50.0
        /// How far and how long they have to have gone with one, and how fast at some time: with the ride of their journey, and with any other.
        static let planned = (metres: 60.0, seconds: 8.0, speed: 3.0), other = (metres: 200.0, seconds: 18.0, speed: 5.0)
        /// What speaks against the one that is taken at most, by how much less than against the next one, and for how long that has to hold (s).
        static let most = 3.0, mostUnproven = 2.5, mostPlanned = 6.0, margin = 2.5, holdsS = 4.0
        /// So far beside its way on average (m) nobody is put into one: a road may be there. But the line may be drawn beside the track: who has stood at its stops with it may be further off.
        static let besides = 4.5, besidesProven = 18.0
        static let plan = 3.0
        /// How late one may be (s) whose times are right, and one of which nothing is known but the timetable; from `unsure` on nothing speaks for it but that no other one does.
        static let sure = -180.0 ... 300.0, unsure = -120.0 ... 1800.0, doubtful = 300.0
    }

    /// The fixes of the last while, the newest last.
    private(set) var fixes: [LiveFix] = []
    private(set) var proofs: [String: Proof] = [:]
    private var first: (id: String, t: Double)?
    /// The one they were in before: they may go on in it.
    var last: (id: String, t: Double)?

    mutating func take(_ f: LiveFix) {
        guard f.accuracy <= Tuning.good, f.time > (fixes.last?.time ?? 0) else { return }
        fixes.append(f)
        fixes.removeAll { $0.time < f.time - (Tuning.backAtMostS + 20) * 1000 }
        proofs = proofs.filter { f.time / 1000 - $0.value.t < 1200 }
    }
    /// They are out of one: what is to come tells more than what was.
    mutating func reset(_ id: String) { (fixes, first) = ([], nil); proofs[id]?.stood = [:] }

    /// They have gone clearly faster than on foot of late: only then the vehicles around are looked at.
    var isMoving: Bool { hasGone(metres: 60, faster: 3, within: 60) }
    /// …and faster than a bicycle: such a vehicle may be far from where the engine has it.
    var isFast: Bool { hasGone(metres: 100, faster: 8, within: 90) }
    private func hasGone(metres: Double, faster: Double, within s: Double) -> Bool {
        guard let z = fixes.last else { return false }
        return fixes.reversed().dropFirst().prefix { $0.time > z.time - s * 1000 }.contains { f in
            let d = LiveGeo.distM(f.coordinate, z.coordinate)
            return d > metres && d > faster * (z.time - f.time) / 1000
        }
    }

    /// The one they are in, once that is clear. - Parameter all: those near them
    mutating func look(_ all: [Candidate]) -> Found? {
        guard isMoving, let now = fixes.last.map({ $0.time / 1000 }) else { first = nil; return nil }
        var some: [(Candidate, Found)] = []
        for c in all { if let f = cost(c) { some.append((c, f)) } }
        some.sort { $0.1.cost < $1.1.cost }
        guard let (c, best) = some.first, isGood(c, best), some.count < 2 || some[1].1.cost - best.cost >= Tuning.margin,
              // (on the next track goes another train: as long as no stop has told, the one whose way is nearer is not left out)
              c.isPlanned || proofs[c.id]?.stood.isEmpty == false || !some.contains(where: { abs($0.1.beside) < abs(best.beside) - 2 }) else { first = nil; return nil }
        if first?.id != c.id { first = (c.id, now) }
        return now - first!.t >= (c.isPlanned ? Tuning.holdsS / 2 : Tuning.holdsS) ? best : nil
    }
    private func isGood(_ c: Candidate, _ f: Found) -> Bool {
        if c.isPlanned { return f.cost <= Tuning.mostPlanned }
        let proof = proofs[c.id] ?? Proof(), stood = proof.stood.count
        // (on the road, and on the rails in it, there are cars: only who has stood at its stops where it stood is in it)
        if c.isInTraffic, last?.id != c.id, stood < 2 || c.way.mode == .tram && (!proof.isInside(c.length) || proof.through.count * 3 >= stood) { return false }
        // (who went through one of its stops may be in a car beside the railway, or nobody wanted that stop)
        if !c.isBus, !proof.through.isEmpty, proof.isThrough(beside: f.beside) || stood < 2 && abs(f.beside) > 3 { return false }
        return f.cost <= (stood > 0 ? Tuning.most : Tuning.mostUnproven) && abs(f.beside) < (stood > 1 && proof.through.isEmpty ? Tuning.besidesProven : Tuning.besides)
    }

    /// How fast they go at each of them (m/s): what the phone says, else by the places some seconds around.
    private static func speeds(_ on: [(f: LiveFix, hit: OwnWay.Hit)]) -> [Double] {
        on.indices.map { k in
            if let v = on[k].f.speed { return v }
            let t = on[k].f.time, a = on[...k].last { t - $0.f.time >= 5000 } ?? on[0], b = on[k...].first { $0.f.time - t >= 5000 } ?? on[on.count - 1], s = (b.f.time - a.f.time) / 1000
            return s > 3 ? abs(b.hit.s - a.hit.s) / s : 2
        }
    }

    /// What speaks against being in one (the less the better); nil: they cannot be in it. What its stops tell is kept.
    mutating func cost(_ c: Candidate) -> Found? {
        guard let z = fixes.last, !c.way.isEmpty else { return nil }
        let t1 = z.time / 1000, allowed = c.isPlanned ? c.isSure ? Tuning.sure : Tuning.unsure : (c.isLive ? -75.0 : -100) ... (c.isLive ? 420 : 900), usual = c.isPlanned ? 150.0 : c.isLive ? 45 : 100
        // Some are late, few are early.
        func odd(_ late: Double) -> Double { 2 * log(1 + pow(late / usual * (late < 0 ? 1.6 : 1), 2) / 3) }
        // Since when they go along: the last while, but not what was before they came to it.
        guard let due = c.way.timed(at: t1) else { return nil }
        let reach = (c.isPlanned ? 1200.0 : 600) * 25, near = (due - reach) ... (due + reach), wide = max(25, 2 * z.accuracy)
        // (a line may come by twice: then the times and the direction say which it is)
        var at: (run: Int, hit: OwnWay.Hit, late: Double, odd: Double)?
        for n in 0..<c.way.runCount {
            for h in c.way.passes(z.coordinate, run: n, in: near, within: wide) where turn(h, z) ?? 0 < 60 {
                guard let late = Self.late(c.way, h.s, t1), allowed.contains(late), case let x = odd(late) + pow(h.right / (4 + z.accuracy), 2) / 2, x < at?.odd ?? .infinity else { continue }
                at = (n, h, late, x)
            }
        }
        guard let (run, hit, late, _) = at else { return nil }
        var on: [(f: LiveFix, hit: OwnWay.Hit)] = [(z, hit)], s = hit.s, off = 0, was = z
        for f in fixes.reversed().dropFirst() {
            let ago = (z.time - f.time) / 1000
            guard ago < (c.isInTraffic ? Tuning.backInTrafficS : Tuning.backS) || on.count < 7 else { break }
            guard was.time - f.time >= 900 else { continue }
            let fast = max(f.speed ?? 0, was.speed ?? 0, 4) * (was.time - f.time) / 1000, far = max(1.4 * fast, f.speed == nil || ago > 20 ? 1.3 * LiveGeo.distM(f.coordinate, was.coordinate) : 0) + 2 * f.accuracy + 25
            guard let h = c.way.project(f.coordinate, run: run, in: (s - far) ... (s + f.accuracy + 15)), abs(h.right) < max(22, 2 * f.accuracy) else { off += 1; if off > 2 { break }; continue }
            (off, s, was) = (0, h.s, f)
            on.append((f, h))
        }
        on.reverse()
        // (so many as follow each other tell what each of them does)
        let a = on[0], seconds = (z.time - a.f.time) / 1000, metres = hit.s - a.hit.s
        guard on.count >= 5 || on.count >= 3 && seconds >= 40 else { return nil }
        let isBack = last.map { $0.id == c.id && t1 - $0.t < 600 } == true, need = c.isPlanned && late < Tuning.doubtful || isBack ? Tuning.planned : Tuning.other, speeds = Self.speeds(on)
        guard metres >= need.metres, seconds >= need.seconds, speeds.contains(where: { $0 >= need.speed }) else { return nil }
        let proof = note(c, on, speeds, t1)

        var cost = odd(late)
        // Beside it: what the fixes are off on average. Those that follow each other are off by the same.
        let each = max(1, min(seconds / 12, Double(on.count) / 4)), weights = on.map { 1 / pow(max(4, $0.f.accuracy), 2) }, all = weights.reduce(0, +)
        let beside = zip(on, weights).reduce(0) { $0 + $1.0.hit.right * $1.1 } / all, error = (Double(on.count) / all).squareRoot()
        let aside = pow(beside, 2) / (2 * (pow(2.6, 2) + pow(0.55 * error, 2) / each))
        // (all of a line may be drawn some metres beside its track: with the ride of their journey, or after some stops with it, that says little)
        cost += abs(beside) < Tuning.besidesProven && (c.isPlanned || proof.stood.count > 1 && proof.through.isEmpty) ? min(1.5, aside) : aside
        let spread = (zip(on, weights).reduce(0) { $0 + pow($1.0.hit.right - beside, 2) * $1.1 } / all).squareRoot()
        cost += pow(max(0, spread - 0.8 * error) / 4, 2) / 2 * min(3, each)
        // Its direction, all the way.
        let turns = on.compactMap { turn($0.hit, $0.f) }
        if !turns.isEmpty {
            let mean = turns.reduce(0, +) / Double(turns.count)
            guard mean < 45 else { return nil }
            cost += pow(max(0, mean - 6) / 10, 2)
        }
        // None is later by much more within one minute.
        if let before = c.way.late(at: a.hit.s, a.f.time / 1000) {
            // (at a stop it is in time for as long as it may stand there)
            cost += min(c.isInTraffic ? 2 : 6, pow(max(0, abs(late - before) - 5) / (9 + 0.16 * seconds), 2) / 2)
        }
        // Its stops: it does not run through them, and stands at them as they do. One standing elsewhere is on another way, or in a car; in traffic it is that as well.
        cost += proof.through.isEmpty ? 0 : c.isInTraffic ? 1.5 * Double(proof.through.count) : proof.isThrough(beside: beside) ? 9 : 1
        cost += Double(elsewhere(c, on, speeds)) * (c.isInTraffic ? 0.2 : 1) - min(3, 1.5 * Double(proof.stood.count))
        if let v = on.compactMap(\.f.speed).max(), v > OwnMotion.of(c.way.mode).fastest * (c.way.mode == .rail ? 1.3 : 1.15) { return nil }
        // (as late as this another one of the same line is as likely)
        if c.isPlanned, late < Tuning.doubtful { cost -= Tuning.plan }
        if isBack { cost -= 2 }
        return Found(id: c.id, run: run, place: hit.s, cost: cost, late: late, beside: beside)
    }

    /// How late it is at a place; at its last stop, too, where it may stay for ever.
    private static func late(_ way: OwnWay, _ s: Double, _ t: Double) -> Double? {
        if let w = way.when(at: s), w.upperBound == .infinity, w.lowerBound > -.infinity, t > w.lowerBound { return max(0, t - w.lowerBound - 60) }
        return way.late(at: s, t)
    }

    /// Those of them that stand: from which to which.
    private func standing(_ on: [(f: LiveFix, hit: OwnWay.Hit)], _ v: [Double]) -> [(range: Range<Int>, s: Double, seconds: Double)] {
        var out: [(range: Range<Int>, s: Double, seconds: Double)] = [], k = 0
        while k < on.count {
            func stands(_ i: Int) -> Bool { v[i] < (on[i].f.speed == nil ? 1.2 : 0.7) }
            guard stands(k) else { k += 1; continue }
            let from = k
            while k < on.count, stands(k) { k += 1 }
            let part = on[from..<k]
            out.append((from..<k, part.reduce(0) { $0 + $1.hit.s } / Double(part.count), (on[min(k, on.count - 1)].f.time - on[from].f.time) / 1000))
        }
        return out
    }
    private func reach(_ c: Candidate) -> Double { c.length / 2 + (c.way.mode == .tram ? 25 : 40) }
    private func elsewhere(_ c: Candidate, _ on: [(f: LiveFix, hit: OwnWay.Hit)], _ v: [Double]) -> Int {
        let stops = c.way.stops
        return standing(on, v).filter { h in h.seconds >= 4 && !stops.contains { abs($0 - h.s) < reach(c) } }.count
    }

    private mutating func note(_ c: Candidate, _ on: [(f: LiveFix, hit: OwnWay.Hit)], _ v: [Double], _ now: Double) -> Proof {
        var p = proofs[c.id] ?? Proof()
        p.t = now
        let halts = c.way.halts, from = on[0].hit.s, to = on[on.count - 1].hit.s
        for h in standing(on, v) where h.seconds >= 5 && h.range.upperBound < on.count {
            guard let stop = halts.min(by: { abs($0.at - h.s) < abs($1.at - h.s) }), abs(stop.at - h.s) < reach(c) else { continue }
            p.stood[stop.seq] = h.s - stop.at
            p.through.remove(stop.seq)
        }
        for stop in halts.dropFirst() where !stop.onRequest && stop.at > from + 20 && stop.at < to - 60 && p.stood[stop.seq] == nil {
            let there = on.indices.filter { abs(on[$0].hit.s - stop.at) < max(60, c.length / 2 + 30) }
            // (seen all the way through it, and by the speed the phone says)
            guard let i = there.first, let k = there.last, k > i, on[i].hit.s < stop.at, on[k].hit.s > stop.at, there.allSatisfy({ on[$0].f.speed != nil }), zip(there, there.dropFirst()).allSatisfy({ on[$1].f.time - on[$0].f.time < 4000 }),
                  there.map({ v[$0] }).min()! > (c.isInTraffic ? 3 : 6) else { continue }
            p.through.insert(stop.seq)
        }
        proofs[c.id] = p
        return p
    }

    /// Degrees between the way and where the phone goes, where it says so.
    private func turn(_ h: OwnWay.Hit, _ f: LiveFix) -> Double? { (f.speed ?? 0) > 2.5 ? f.course.map { LiveGeo.turn($0, h.course) } : nil }
}
