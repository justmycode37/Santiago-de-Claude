import CoreLocation
import Foundation

/// Which of the vehicles around someone is in. One number says how well each of them explains what the phone has seen since they go along its way, against their being in none of them (the logarithm of how many times likelier it is): its place, its times,
/// and its stops, each weighed by how wrong it may be. The one that explains it clearly better than all others is theirs. Beside a railway there are roads, on the next track goes another train, and at the other edge of the platform stands a third one.
nonisolated struct OwnDetect: Sendable {
    struct Candidate: Sendable {
        var id: String, way: OwnWay, length: Double
        /// Its times are measured ones, not the timetable's.
        var isLive = true
        /// It is the ride of the journey they follow.
        var isPlanned = false
        /// It has been seen at a stop of late: its times are right to some minutes.
        var isSure = false

        /// Where it goes there are cars and bicycles too.
        fileprivate var isInTraffic: Bool { way.mode == .bus || way.mode == .onDemand || way.mode == .tram }
        /// So near a stop (m) somebody in it stands while it stands there. How long a train is nobody knows for sure.
        fileprivate var reach: Double {
            way.mode == .rail ? max(230, length / 2 + 40) : length / 2 + (way.mode == .tram ? 25 : 40)
        }
    }
    struct Found: Sendable, Equatable {
        var id: String, run: Int, place: Double, score: Double, late: Double
        /// How far beside its way they are on average (m).
        var beside = 0.0
        /// It goes: who has just got off is not to be put into it.
        var isGoing = false
        /// The score if it were late and nobody had heard of it.
        fileprivate var ifLate = 0.0
        /// What of it is of the stops before the last one, and since when it stood there; since when they go along with it.
        fileprivate var past = 0.0, stoodFrom: Double?, began = 0.0
    }
    /// What its stops have told: where they stood when it was at one (metres ahead of its middle, by the stop's number), and those they went through.
    /// Where they got on tells little: others set off there too.
    struct Stops: Sendable { var stood: [Int: Double] = [:], on: Int?, rough = 0.0, through: Set<Int> = [],
                                 elsewhere = 0, t = 0.0
    }

    /// Going along the way of one: what has been seen since.
    struct Trace: Sendable {
        /// The run it is on, by its last stop.
        fileprivate(set) var run: Int, mark: OwnWay.Mark, t: Double
        /// How far along the way, how fast at most, by how many fixes, and by how many of them faster than anybody walks.
        fileprivate(set) var began: Double, metres = 0.0, fastest = 0.0, count = 0, fastCount = 0
        /// When it went for certain, and not only they on foot.
        fileprivate(set) var goes = -Double.infinity
        fileprivate var recent: [(t: Double, s: Double, acc: Double)] = []
        /// The last speeds the phone said, those of late, and how much harder than such a vehicle does it sped up or braked (m/s² for some seconds).
        fileprivate var said: [(t: Double, v: Double)] = [], speeds: [(t: Double, v: Double)] = [], hard = 0.0
        /// Metres it is behind the farthest place it has been at: none goes back.
        fileprivate var back = 0.0
        /// Beside it: the mean, how sure that is, how much the fixes go to and fro more than they should, and for how many metres it has been so.
        fileprivate(set) var right = 0.0
        fileprivate var weight = 0.0, seconds = 0.0, error = 0.0, wild = 1.0, along = 0.0, turn = 0.0
        /// How late it is, how much of that came while it stood; since the last stop: how late it was there, and for how long it has gone.
        fileprivate(set) var late = 0.0
        fileprivate var held = 0.0, since: (late: Double, moving: Double, isStop: Bool)?, uneven = 0.0
        /// What the engine said last of when it is at the next stop: that it has it later now is no news of the train.
        fileprivate var told: (seq: Int, arr: Double)?
        fileprivate var stand: (from: Double, s: Double, count: Double, late: Double)?
        /// The slowest near the stop that is next (m/s).
        fileprivate var slowest: (seq: Int, v: Double, from: Double)?
        fileprivate var off: (count: Int, from: Double)?
        /// When it came to the last stop at which it stood for long enough to change there.
        fileprivate var stoodFrom: Double?

        /// The engine may have heard that it is later: what was measured already is not added to that.
        fileprivate mutating func heard(_ way: OwnWay) {
            if let was = told, let p = way.pieces.first(where: { $0.seq == was.seq }), p.isTimed,
               abs(p.hop.arr - was.arr) > 1, let s = way.metres(of: mark), let new = OwnDetect.late(
                   way,
                   s,
                   t
               ), case let more = late - new
            {
                late -= more
                held = max(0, held - more)
                since?.late -= more
                stand?.late -= more
            }
            if let p = way.metres(of: mark).map({ way.pieces[way.index(at: $0)] }) { told = p.isTimed ? (
                p.seq,
                p.hop.arr
            ) : nil }
        }
    }

    enum Tuning {
        /// Seconds of fixes that are kept, and how accurate they have to be (m).
        static let backS = 240.0, good = 50.0
        /// So long after the last good fix they may still go as fast as they did (s).
        static let freshS = 60.0
        /// How far and how long they have to have gone with one, and how fast at some time: with the ride of their journey or the one they were in, and with any other.
        static let known = (metres: 20.0, seconds: 4.0, speed: 3.0), other = (metres: 200.0, seconds: 18.0, speed: 5.0)
        /// So much has to speak for one, more than for the next one, and for so long (s).
        static let least = 4.0, margin = 2.0, holdsS = 5.5, holdsPlannedS = 1.0
        /// By so much another one has to be better before they are taken out of the ride of their journey for it, unless it left the stop where that one stood last.
        static let marginPlanned = 5.0
        /// …and one that has not stood at a stop with them on their way yet, if it is not one of the street's.
        static let leastBefore = 5.0
        /// By so much more than any other that may be late without anybody knowing it has to explain it before they are put into it: from the second stop on, and until then.
        static let clear = (stood: 3.5, before: 5.0)
        /// Until it has stood at two stops with them it may be drawn so far beside them (m).
        static let aside = 12.0
        /// Seconds after which half and more of what was seen of the place is forgotten.
        static let keepsS = 250.0
        /// What it counts that it is the ride of their journey, and that they are in it already.
        static let planned = 3.0, stays = 2.0
        /// Somebody on foot (m/s), and for how long that has to be seen (s).
        static let walks = 0.5 ... 2.3, walksS = 8.0, walksUnsureS = 16.0
        /// So long (s), and so much further beside its way (m), goes who has got off where they were not to.
        static let awayS = 8.0, awayM = 15.0
        /// For so long (s) somebody has to ride along the way of a vehicle that they were let go from.
        static let ridesS = 20.0
        /// How late one may be (s) to be looked at.
        static let late = -150.0 ... 900.0, latePlanned = -200.0 ... 1800.0
        /// Later than this nothing speaks for the ride of a journey but that no other one does.
        static let doubtful = 300.0
    }

    /// The fixes of the last while, the newest last.
    private(set) var fixes: [LiveFix] = []
    private(set) var traces: [String: Trace] = [:]
    private(set) var stops: [String: Stops] = [:]
    private var first: (id: String, t: Double)?
    /// The one they were in before: they may go on in it.
    var last: (id: String, t: Double)?

    mutating func take(_ f: LiveFix) {
        guard f.accuracy <= Tuning.good, f.time > (fixes.last?.time ?? 0) else { return }
        fixes.append(f)
        fixes.removeAll { $0.time < f.time - (Tuning.backS + 20) * 1000 }
        stops = stops.filter { f.time / 1000 - $0.value.t < 1200 }
        traces = traces.filter { f.time / 1000 - $0.value.t < 60 }
    }
    /// They are out of one: what is to come tells more than what was.
    mutating func reset(_ id: String) {
        (fixes, traces, first) = ([], [:], nil); stops[id] = nil
    }

    /// The phone says how fast they go, and that is no faster than on foot: its places may wander as they like.
    private var recentStandingBySpeed: Bool {
        guard let now = fixes.last?.time else { return false }
        let spds = fixes.reversed().prefix { now - $0.time < 15_000 }.compactMap(\.speed)
        return spds.count >= 2 && spds.allSatisfy { $0 < 2.2 }
    }
    /// They have gone clearly faster than on foot of late: only then the vehicles around are looked at.
    var isMoving: Bool {
        hasGone(metres: 60, faster: 3, within: 60)
    }
    /// They go off: with the ride of their journey around less is enough.
    var isDeparting: Bool {
        if isMoving { return true }
        if recentStandingBySpeed { return false }
        let recent = fixes.suffix(3)
        let hasFastSpeed = recent.filter { ($0.speed ?? 0) >= 2.8 && $0.accuracy <= 25 }.count >= 2
        if hasFastSpeed,
           hasGone(metres: 20, faster: 2.8, within: 25, accuracyScale: 1.5, accuracyFloor: 12) { return true }
        // (without a speed only places say so, and those wander)
        return recent.allSatisfy({ $0.speed == nil }) && hasGone(
            metres: 35,
            faster: 3.0,
            within: 25,
            accuracyScale: 1.5
        )
    }
    /// …and faster than a bicycle: such a vehicle may be far from where the engine has it.
    /// Not for long after the last good fix: who came into a house with it does not go on.
    func isFast(at now: Double) -> Bool {
        hasGone(metres: 100, faster: 8, within: 90) && fixes.last
            .map { abs(now - $0.time / 1000) < Tuning.freshS } == true
    }
    /// How hard they have set off at most (m/s²).
    private func pull(since t: Double) -> Double {
        var out = 0.0, stood = Double.infinity, last: LiveFix?
        for f in fixes where f.time / 1000 > t {
            defer { last = f }
            // (a phone at rest may say no speed at all: then it is where it was)
            let rests = f.speed.map { $0 < OwnStart.Tuning.stands.speed } ??
                (f.accuracy < 25 && last
                    .map { f.time - $0.time < 5000 && LiveGeo.distM($0.coordinate, f.coordinate) < 0.3 * f.accuracy } ==
                    true)
            if rests { stood = f.time / 1000 } else if let p = OwnStart.pull(f, since: stood) { out = max(out, p) }
        }
        return out
    }
    /// They have gone at a walk since `t` (s), for some seconds and to another place: not once has it been faster.
    func isWalking(since t: Double, for s: Double = Tuning.walksS) -> Bool {
        let on = fixes.reversed()
            .prefix { $0.time / 1000 > t && $0.accuracy < 40 && $0.speed.map(Tuning.walks.contains) == true }
        guard let z = on.first, let a = on.last, z.time - a.time >= s * 1000 else { return false }
        return LiveGeo.distM(a.coordinate, z.coordinate) > max(6, z.accuracy / 2)
    }
    /// Good fixes have them ride along this way, for so long that it is no crossing of it, and none of them beside it.
    func isRiding(along way: OwnWay, run: Int) -> Bool {
        let on = fixes.reversed().prefix { f in
            f.accuracy <= 20 && f.speed.map { $0 > 3 } == true && way.project(f.coordinate, run: run)
                .map { abs($0.right) < f.accuracy } == true
        }
        guard let z = on.first, let a = on.last else { return false }
        return z.time - a.time >= Tuning.ridesS * 1000
    }
    /// …and away from this way, further beside it than they were by more than the fixes hop: through a carriage nobody gets there.
    func isWalkingAway(from way: OwnWay, since t: Double) -> Bool {
        let on = fixes.reversed()
            .prefix { $0.time / 1000 > t && $0.accuracy <= 20 && $0.speed.map(Tuning.walks.contains) == true }
        func beside(_ f: LiveFix) -> Double? {
            (0 ..< way.runCount).compactMap { way.project(f.coordinate, run: $0).map { abs($0.right) } }.min()
        }
        guard let z = on.first, let a = on.last, z.time - a.time >= Tuning.awayS * 1000,
              let from = beside(a), let to = beside(z) else { return false }
        return to - from > max(Tuning.awayM, 1.2 * z.accuracy)
    }
    private func hasGone(
        metres: Double,
        faster: Double,
        within s: Double,
        accuracyScale: Double = 0,
        accuracyFloor: Double = 0
    ) -> Bool {
        guard let z = fixes.last else { return false }
        return fixes.reversed().dropFirst().prefix { $0.time > z.time - s * 1000 }.contains { f in
            let d = LiveGeo.distM(f.coordinate, z.coordinate)
            let accNeed = max(0, accuracyScale * (f.accuracy + z.accuracy) - accuracyFloor)
            return d > max(metres, accNeed) && d > faster * (z.time - f.time) / 1000
        }
    }

    /// The one they are in, once that is clear. - Parameters:
    ///   - all: those near them
    ///   - own: the one they are in now
    mutating func look(_ all: [Candidate], own: String? = nil) -> Found? {
        guard let now = fixes.last.map({ $0.time / 1000 }) else { return nil }
        let hasPlanned = all.contains { $0.isPlanned }
        let active = isMoving || (hasPlanned && isDeparting)
        for c in all { follow(c, active: active) }
        guard active else { first = nil; return nil }
        var some: [(c: Candidate, f: Found)] = []
        for c in all {
            if var f = found(c) {
                f.score += c.id == own ? Tuning.stays : last.map { $0.id == c.id && now - $0.t < 600 } == true ? Tuning
                    .stays / 2 : 0; some.append((
                        c,
                        f
                    ))
            }
        }
        // (two coupled ones are one until they part)
        some.sort { a, b in abs(a.f.score - b.f.score) > 0.01 ? a.f.score > b.f.score : a.c.id < b.c.id }
        guard var (c, best) = some.first else { first = nil; return nil }
        // (another one that began at the stop where theirs stood last: they may have changed there. That they were in theirs until then says nothing)
        if c.id == own, let from = best.stoodFrom,
           let k = some.first(where: { $0.c.id != own && $0.f.began > from - 60 && $0.f.isGoing && !Self.isSame(
               $0.c,
               c,
               now
           ) }),
           k.f.score - best.score + best.past >= Tuning.margin { (c, best) = k }
        let same = some.filter { $0.c.id != c.id && Self.isSame($0.c, c, now) }
        if let k = same.first(where: { $0.c.id == own }) ?? same.first(where: \.c.isPlanned),
           c.id != own { (c, best) = k }
        var others = some.filter { o in o.c.id != c.id && !same.contains { $0.c.id == o.c.id } && !Self.isSame(
            o.c,
            c,
            now
        ) }
        // (before they are put into theirs the others count too that they have not gone far with yet)
        if c.isPlanned, c.id != own {
            let knownIDs = Set(some.map(\.c.id))
            for cand in all where cand.id != c.id && !knownIDs.contains(cand.id) && !Self.isSame(cand, c, now) {
                if let rf = found(cand, asRival: true) {
                    others.append((cand, rf))
                }
            }
        }
        // (that they were in theirs until the last stop says nothing against another one that they got into there)
        func ahead(_ f: Found) -> Double {
            best.score - f
                .score + (f.id == own && f.stoodFrom.map { best.began > $0 - 60 } == true ? f.past : 0)
        }
        // (one that has not stood at a stop with them on their way yet has to go along with them all the better)
        let least = c.id == own || c.isPlanned || hasStood(c.id) || c.isInTraffic ? Tuning.least : Tuning.leastBefore
        guard c.id == own || best.isGoing, best.score >= least,
              // (out of the ride of their journey, which they chose, into the one on the next track only where that is far clearer; and into it not only because it is theirs, where another one fits as well)
              others
                  .allSatisfy({
                      let needMargin: Double
                      if $0.c.id == own && $0.c.isPlanned && !($0.f.stoodFrom.map { best.began > $0 - 60 } ?? false) {
                          needMargin = Tuning.marginPlanned
                      } else if c.isPlanned && c.id != own && $0.f.score >= 3.0 {
                          needMargin = Tuning.planned + 1.0
                      } else {
                          needMargin = Tuning.margin
                      }
                      return ahead($0.f) >= needMargin
                  }),
              // (rather in none than in the wrong one: while it has not stood at a stop with them on their way yet, they may be on the road beside it, or in another one that is late)
              c.id == own || c
                  .isPlanned ||
                  ((stops[c.id]?.stood.count ?? 0) > 1 || c.way.mode == .boat || abs(best.beside) < Tuning.aside) &&
                  !others
                  .contains(where: {
                      $0.c.id != own && best.score - $0.f
                          .ifLate < ((stops[c.id]?.stood.count ?? 0) > 1 ? Tuning.clear.stood : Tuning.clear.before)
                  })
        else { first = nil; return nil }
        if first?.id != c.id { first = (c.id, now) }
        return now - first!.t >= (c.isPlanned ? Tuning.holdsPlannedS : Tuning.holdsS) ? best : nil
    }

    /// It has stood at a stop with them, after the one where they got on.
    func hasStood(_ id: String) -> Bool {
        stops[id].map { x in x.stood.keys.contains { $0 != x.on } } ?? false
    }

    /// Two that go the same way at the same time: parts of one train with a number each.
    static func isSame(_ a: Candidate, _ b: Candidate, _ now: Double) -> Bool {
        guard a.way.mode == b.way.mode, let s = a.way.timed(at: now), let t = b.way.timed(at: now) else { return false }
        let p = a.way.pieces[a.way.index(at: s + 1)].hop, q = b.way.pieces[b.way.index(at: t + 1)].hop
        return abs(p.dep - q.dep) < 30 && abs(p.arr - q.arr) < 30 && LiveGeo.distM(p.from, q.from) < 80 && LiveGeo
            .distM(
                p.to,
                q.to
            ) < 80
    }

    // MARK: Going along with one

    private mutating func follow(_ c: Candidate, active: Bool) {
        guard let z = fixes.last, !c.way.isEmpty else { return }
        if var trace = traces[c.id], let s = c.way.metres(of: trace.mark), let run = c.way.run(ofStop: trace.run) {
            var at = s
            trace.heard(c.way)
            for f in fixes[(fixes.lastIndex { $0.time / 1000 <= trace.t }.map { $0 + 1 } ?? 0)...] {
                let dt = f.time / 1000 - trace.t
                guard dt >= 0.9 else { continue }
                let far = 1.4 * max(f.speed ?? 0, trace.recent.last.map { _ in trace.fastest } ?? 0, 4) * dt + 2 * f
                    .accuracy + 25
                guard let h = c.way.project(f.coordinate, run: run, in: (at - f.accuracy - 20) ... (at + far)),
                      abs(h.right) < Self.wide(
                          c,
                          f
                      ), trace.back - (h.s - at) < 60 + 2 * f.accuracy
                else {
                    trace.off = (trace.off.map { $0.count + 1 } ?? 1, trace.off?.from ?? f.time / 1000)
                    if trace.off!.count > 2, f.time / 1000 - trace.off!.from > 12 { traces[c.id] = nil; return }
                    continue
                }
                trace.off = nil
                step(&trace, c, f, h)
                at = h.s
            }
            traces[c.id] = trace
        } else if active, let on = along(c, z) {
            var trace = Trace(
                run: c.way.stop(ofRun: on.run),
                mark: c.way.mark(at: on.hits[0].hit.s)!,
                t: on.hits[0].f.time / 1000 - 1,
                began: on.hits[0].f.time / 1000
            )
            for (f, h) in on.hits { step(&trace, c, f, h) }
            traces[c.id] = trace
        }
    }
    private static func wide(_ c: Candidate, _ f: LiveFix) -> Double {
        max(
            c.way.mode == .boat ? 100 : 25,
            2.5 * f.accuracy
        )
    }

    /// Since when they go along with one: the last while, but not what was before they came to it.
    private func along(_ c: Candidate, _ z: LiveFix) -> (run: Int, hits: [(f: LiveFix, hit: OwnWay.Hit)])? {
        let t1 = z.time / 1000, allowed = c.isPlanned ? Tuning.latePlanned : Tuning.late
        guard let due = c.way.timed(at: t1) else { return nil }
        let reach = allowed.upperBound * 30, near = (due - reach) ... (due + reach)
        // (a line may come by twice: then the times and the direction say which it is)
        var at: (run: Int, hit: OwnWay.Hit, odd: Double)?
        for n in 0 ..< c.way.runCount {
            for h in c.way.passes(z.coordinate, run: n, in: near, within: Self.wide(c, z)) where turn(h, z) ?? 0 < 60 {
                guard let late = Self.late(c.way, h.s, t1), allowed.contains(late),
                      case let x = -Self.odds(late, c) + pow(
                          h.right / (4 + z.accuracy),
                          2
                      ) / 2, x < at?.odd ?? .infinity else { continue }
                at = (n, h, x)
            }
        }
        guard let (run, hit, _) = at else { return nil }
        var on: [(f: LiveFix, hit: OwnWay.Hit)] = [(z, hit)], s = hit.s, off = 0, was = z
        for f in fixes.reversed().dropFirst() {
            let dt = (was.time - f.time) / 1000
            guard dt >= 0.9 else { continue }
            guard dt < 60 else { break }
            let far = max(
                1.4 * max(f.speed ?? 0, was.speed ?? 0, 4) * dt,
                f.speed == nil || dt > 10 ? 1.3 * LiveGeo.distM(f.coordinate, was.coordinate) : 0
            ) + 2 * f.accuracy + 25
            guard let h = c.way.project(f.coordinate, run: run, in: (s - far) ... (s + f.accuracy + 20)),
                  abs(h.right) < Self.wide(
                      c,
                      f
                  ), turn(h, f) ?? 0 < 75 else { off += 1; if off > 2 { break }; continue }
            (off, s, was) = (0, h.s, f)
            on.append((f, h))
        }
        guard on.count >= 3 else { return nil }
        on.reverse()
        return (run, on)
    }

    /// One more fix on its way.
    private mutating func step(_ r: inout Trace, _ c: Candidate, _ f: LiveFix, _ h: OwnWay.Hit) {
        let t = f.time / 1000, dt = min(30, max(0.5, t - r.t)), s0 = c.way.metres(of: r.mark) ?? h.s
        r.recent = (r.recent + [(t, h.s, f.accuracy)]).suffix(12).filter { t - $0.t < 40 }
        // How fast: what the phone says, else by the places of the last seconds (as far as those go beyond what they may be off, and the phone does not say that it stands).
        let before = r.recent.last { t - $0.t >= 8 }, gone = before.map { abs(h.s - $0.s) / (t - $0.t) },
            v = f.speed ?? (recentStandingBySpeed ? 0 : gone ?? 2),
            // (as far as the places go beyond what they may be off)
            sure = f.speed ?? before.map { abs(h.s - $0.s) > 1.2 * (f.accuracy + $0.acc) ? v : 0 } ?? 0
        let stands = v < (f.speed == nil ? max(
            1,
            f.accuracy / 12
        ) : 0.7)
        r.count += 1
        r.metres += h.s - s0
        r.back = max(0, r.back - (h.s - s0))
        r.fastest = max(r.fastest, v)
        if sure > (f.accuracy <= 25 ? 2.8 : 3) { r.goes = t; r.fastCount += 1 }
        // (a speed that may be wrong by more than a train changes it in some seconds says nothing of that)
        if let v = f.speed, f.accuracy < 25, f.speedAccuracy ?? 0 < 2 {
            // (one that is wrong all alone is none: of three that follow each other the middle one counts. In the street each counts: a car behind the tram is told from it by little else)
            r.said = (r.said + [(t, v)]).suffix(c.isInTraffic ? 1 : 3)
            let mid = r.said.map(\.v).sorted()[r.said.count / 2], at = r.said[r.said.count / 2].t
            r.speeds = r.speeds.filter { at - $0.t < 7 } + [(at, mid)]
            if let a = r.speeds.first(where: { at - $0.t <= 6 }), at - a.t >= 4 {
                r.hard = max(r.hard, abs(mid - a.v) / (at - a.t) - OwnMotion.of(c.way.mode).hardest)
            }
        }
        r.t = t
        r.mark = c.way.mark(at: h.s) ?? r.mark
        r.heard(c.way)

        // Beside it. (fixes that follow each other are off by the same: a minute of them says about as much as three)
        let sigma = 0.55 * f.accuracy + 1, keeps = exp(-dt / Tuning.keepsS), w = dt / (sigma * sigma)
        r.weight = r.weight * keeps + w
        r.seconds = r.seconds * keeps + dt
        r.error = r.error * keeps + dt * sigma
        let miss = h.right - r.right, most = 3.5 * sigma
        r.right += w / r.weight * min(most, max(-most, miss))
        if r.count > 5 { r.wild += min(0.3, dt / 40) * (min(16, pow(miss / sigma, 2)) - r.wild) }
        if v > 3 { r.along += max(0, h.s - s0) }
        if let x = turn(h, f) { r.turn += min(0.2, dt / 20) * (x - r.turn) }

        // Its stops.
        let halts = c.way.halts, stop = halts.min { abs($0.at - h.s) < abs($1.at - h.s) }!,
            isThere = abs(stop.at - h.s) < c.reach
        var seen = stops[c.id] ?? Stops()
        seen.t = t
        if stands {
            // (at a stop it is in time for as long as it may stand there)
            let late = Self.late(c.way, isThere ? stop.at : h.s, t) ?? r.late
            if r.stand == nil { r.stand = (t, h.s, 0, late) }
            r.stand!.count += 1
            r.stand!.s += (h.s - r.stand!.s) / r.stand!.count
            r.late = late
        } else {
            if let a = r.stand {
                let long = t - a.from, at = halts.min { abs($0.at - a.s) < abs($1.at - a.s) }!,
                    isStop = abs(at.at - a.s) < c.reach
                if long >= 5 {
                    if isStop { if seen.stood.isEmpty, a.s - (r.recent.first?.s ?? a.s) < 50,
                                   r.metres < 150 { seen.on = at.seq }; seen.stood[at.seq] = a.s - at.at; seen
                            .rough += (sigma - seen.rough) / Double(seen.stood.count); seen.through
                            .remove(at.seq)
                    } else if long >= 8 { seen.elsewhere += 1 }
                    // (one is held on the open line now and then: how much later it has become there, nobody holds against it)
                    if !isStop { r.held += max(0, r.late - a.late) }
                    r.since = isStop ? (r.late, 0, true) : nil
                    if isStop, long > 15 {
                        // (somebody may have changed to another one here, on the next track)
                        r.stoodFrom = a.from
                        (r.weight, r.seconds, r.error, r.along) = (r.weight * 0.15, r.seconds * 0.15, r.error * 0.15, 0)
                    }
                }
                r.stand = nil
            }
            // (near a stop nobody can tell: they may sit far ahead of its middle or behind it)
            if !isThere || r.since == nil && v > 3, let late = Self.late(c.way, h.s, t) { r.late = late }
            if v > 3 {
                r.since = r.since ?? (r.late, 0, false)
                r.since!.moving += dt
                let odd = max(0, abs(r.late - r.since!.late) - 8 - c.reach / 15) / (8 + 0.2 * r.since!.moving)
                r.uneven = isThere ? r.uneven : min(5, odd * odd / 2)
            }
        }
        // (it goes through one it should stand at: seen all along there)
        if abs(stop.at - h.s) < max(60, c.reach) {
            if r.slowest?.seq != stop.seq { r.slowest = (stop.seq, 99, h.s) }
            r.slowest!.v = f.speed == nil || dt > 6 ? 0 : min(r.slowest!.v, v)
        } else if let x = r.slowest {
            r.slowest = nil
            if let at = halts.first(where: { $0.seq == x.seq }), !at.onRequest, x.from < at.at - 25, h.s > at.at + 25,
               x.v > (c.isInTraffic ? 3 : 5), seen.stood[x.seq] == nil,
               at.seq != halts[0].seq { seen.through.insert(x.seq) }
        }
        stops[c.id] = seen
    }

    // MARK: How well it explains that

    /// - Returns: nil: nothing can be said, or they cannot be in it
    func found(_ c: Candidate, asRival: Bool = false) -> Found? {
        guard let r = traces[c.id], let z = fixes.last, case let now = z.time / 1000, now - r.t < 20,
              let s = c.way.metres(of: r.mark), let run = c.way.run(ofStop: r.run),
              r.count >= 4 || r.count >= 3 && r.t - r.began >= 40 else { return nil }
        let isKnown = asRival || c.isPlanned && r.late < Tuning.doubtful || last
            .map { $0.id == c.id && now - $0.t < 600 } == true,
            need = isKnown ? Tuning.known : Tuning.other
        let minMetres = isKnown ? max(need.metres, max(0, 1.5 * z.accuracy - 6)) : need.metres
        guard r.metres >= minMetres, r.t - r.began >= need.seconds,
              // (it was seen elsewhere of late: somebody so far behind it is in another one)
              !c.isSure || c.id == last?.id || r.late < Tuning.doubtful * 2,
              r.fastest >= (!isKnown && c.way.mode == .rail ? 9 : need.speed),
              r.fastCount >= 2 || r.metres >= 60,
              r.fastest < OwnMotion.of(c.way.mode).fastest * (c.way.mode == .rail ? 1.3 : 1.2) + 2,
              r.turn < 45 else { return nil }
        return Found(
            id: c.id,
            run: run,
            place: s,
            score: score(c, r),
            late: r.late,
            beside: r.right,
            isGoing: now - r.goes < (r.metres < 60 ? 3.0 : 8.0),
            ifLate: r.late > Tuning.doubtful * 2 ? -.infinity : score(c, r, isLate: true),
            past: min(2.5, stops[c.id].map { 1.5 * Double(max(0, $0.stood.count - 1)) } ?? 0),
            stoodFrom: r.stoodFrom,
            began: r.began
        )
    }

    /// How many times likelier it is that they are in this one than in none, as a logarithm.
    private func score(_ c: Candidate, _ r: Trace, isLate: Bool = false) -> Double {
        // Its place. A line may be drawn some metres beside its track; a road goes beside a railway for a while, but not for long exactly where that goes.
        let many = max(1, r.seconds / 25), e = r.error / max(0.1, r.seconds) / many.squareRoot(), m = abs(r.right)
        func bell(_ x: Double, _ s: Double) -> Double {
            exp(-x * x / (2 * s * s)) / (s * 2.5066)
        }
        func under(_ x: Double) -> Double {
            erfc(-x / (e * 1.41421)) / 2
        }
        let isBoat = c.way.mode == .boat, inIt = 0.75 * bell(m, hypot(isBoat ? 12 : 2.5, e)) + 0.25 * bell(
            m,
            hypot(isBoat ? 40 : 8, e)
        )
        let road = (under(60 - m) - under(6 - m) + under(60 + m) - under(6 + m)) / 108,
            elsewhere = exp(-r.along / 3000) / 120
        var out = log((inIt + 1e-9) / ((isBoat ? 0 : road) + elsewhere + 1e-9))
        // (in the street a car is where the bus is)
        if c.isInTraffic { out = min(0.5, out) }
        out -= min(3, 1.5 * max(0, r.wild - 2.5))
        out -= pow(max(0, r.turn - 8) / 10, 2)

        // Its times. (what it was held for on its way is seen, and the engine may know of it or not)
        // (between two stops far from each other it may go faster and slower than anybody thinks; but it leaves none before its time)
        out += max(
            isLate && Self.unheard.contains(r.late) ? Self.odds(100, c) : -9,
            Self.odds(r.late, c),
            Self.odds(r.late - r.held, c) - 0.3,
            r.since
                .map { $0.isStop && r.late > min(0, $0.late) - 20 - 0.15 * $0.moving ? Self.odds($0.late, c) - 0.3 : -9
                } ??
                -9
        )
        out -= c.isInTraffic ? min(2, r.uneven) : r.uneven
        // (it goes as evenly as a train does by its times: on the road nobody does for long)
        if !c.isInTraffic, let x = r.since {
            out += 2 * max(0, log((4 + 0.3 * x.moving) / (10 + 0.12 * x.moving))) * exp(-r.uneven)
        }

        // (on the road they start and brake harder than a train can)
        out -= OwnStart.isTooHard(pull(since: r.began - 15), c.way.mode) ? 3 : min(3, 10 * max(0, r.hard))

        // Its stops.
        if let x = stops[c.id] {
            // (where they sit, each time the same: that is in it, and not behind it; few sit in the last metres)
            let sat = x.stood.values.sorted(),
                many = Double(sat.count) - (x.on.map { x.stood[$0] != nil } == true ? c.isInTraffic ? 0.7 : 0.4 : 0),
                mid = sat.isEmpty ? 0 : sat[(sat.count - 1) / 2], beyond = max(
                    mid,
                    3 - mid
                ) - c.length / 2
            var said = max(
                -4,
                many *
                    (c
                        .isInTraffic ? 1.5 + log(
                            erfc((beyond - 1) / (x.rough / many.squareRoot() + 1.5) / 1.41421) / 2 + 0.02
                        ) :
                        beyond < 50 ? 2 : 1)
            )
            said -= Double(x.through.count) *
                (c.way.mode == .bus || c.way.mode == .onDemand ? 0.8 : c.way.mode == .tram ? 1.7 : 2.5)
            said -= c.isInTraffic ? 0 : min(2, Double(x.elsewhere))
            out += min(4, max(-9, said))
        }
        return out +
            (!c.isPlanned ? 0 : r.late < Tuning.doubtful * 2 ? Tuning.planned : c.isSure ? 0 : Tuning.planned / 2)
    }

    #if DEBUG
        func said(_ id: String) -> String {
            let t = traces[id], x = stops[id]
            return "[held \(Int(t?.held ?? 0)) uneven \(Int((t?.uneven ?? 0) * 10)) wild \(Int((t?.wild ?? 0) * 10)) turn \(Int(t?.turn ?? 0)) along \(Int(t?.along ?? 0)) stood \(x?.stood.mapValues { Int($0) } ?? [:]) through \(x?.through.sorted() ?? []) else \(x?.elsewhere ?? 0)]"
        }
    #endif

    /// So late one may be without anybody knowing (s).
    private static let unheard = 0.0 ... 420.0
    /// How likely one is so late, against a vehicle nobody knows of that comes at any time (as a logarithm): most are nearly in time, some are late, few are early.
    static func odds(_ late: Double, _ c: Candidate) -> Double {
        func t(_ x: Double, _ s: Double) -> Double {
            let u = (x < 0 ? 1.6 : 1) * x / s; return 0.3675 / s / pow(
                1 + u * u / 3,
                2
            )
        }
        let p = c.isPlanned && !c.isSure ? 0.45 * t(late, 60) + 0.45 * t(late, 300) + (late > 0 ? 0.2 / 1800 : 0) : c
            .isLive || c.isSure ? 0.75 * t(
                late - 5,
                30
            ) + 0.25 * t(late - 30, 150) : 0.6 * t(late - 10, 60) + 0.4 * t(late - 60, 250)
        return max(-4, log(p * 1800))
    }

    /// How late it is at a place; at its last stop, too, where it may stay for ever.
    fileprivate static func late(_ way: OwnWay, _ s: Double, _ t: Double) -> Double? {
        if let w = way.when(at: s), w.upperBound == .infinity, w.lowerBound > -.infinity, t > w.lowerBound { return max(
            0,
            t - w.lowerBound - 60
        ) }
        return way.late(at: s, t)
    }

    /// Degrees between the way and where the phone goes, where it says so.
    private func turn(_ h: OwnWay.Hit, _ f: LiveFix) -> Double? {
        (f.speed ?? 0) > 2.5 ? f.course.map { LiveGeo.turn(
            $0,
            h.course
        ) } : nil
    }
}
