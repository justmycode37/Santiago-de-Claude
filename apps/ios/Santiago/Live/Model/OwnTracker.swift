import CoreLocation
import Foundation

/// Knows which vehicle someone is in and where that is: it looks at the vehicles around while they move (`OwnDetect`), and goes with the one they are in from then on (`OwnRide`), until they have left it.
/// All of it on the phone: the vehicles are those that the map has anyway, and nobody is told where the phone is.
nonisolated struct OwnTracker: Sendable {
    /// One of the vehicles around, as the newest answer has it.
    struct Near: Sendable {
        /// `tripID|serviceDate`
        var id: String, hop: VehicleHop, length: Double, isLive = true
    }
    /// The ride of the journey that is followed: all of its hops, laid on their tracks.
    struct Plan: Sendable {
        var id: String, hops: [VehicleHop], length: Double, isLive = true
        /// The one that goes on as this one, with them on board.
        var follows: String?
        /// It has been seen at a stop of late: somebody a quarter of an hour behind it is in another one.
        var isSure = false
        /// The numbers of the stops where they get on and off.
        var from: Int?, to: Int?
        var mode: Kante_V1_Mode { hops.first?.mode ?? .unspecified }
    }

    private(set) var ride: OwnRide?
    /// Why they are not in the last one any more.
    private(set) var out: OwnRide.Out?
    private(set) var plan: Plan?
    /// Where they get off the one their journey was with until now: once they are there, the next one is the journey's.
    private var before: (id: String, to: Int)?
    /// The one they got out of last, when and where: while they are about there they are not in it again, though it may go past them.
    private var gotOut: (id: String, t: Double, at: CLLocationCoordinate2D, isExit: Bool, late: Double)?
    /// The stop where they want to get off the one they are in.
    private var exit: Int? { ride.flatMap { r in r.id == plan?.id ? plan?.to : r.id == before?.id ? before?.to : nil } }
    private var detect = OwnDetect()
    /// The first seconds of a ride, and one that only they speak for: its times are not said yet.
    private var start = OwnStart()
    private(set) var trial: OwnStart.Trial?
    /// When they got in.
    private var began = -Double.infinity
    private var ways: [String: (way: OwnWay, length: Double, isLive: Bool, t: Double)] = [:]
    /// The hop that each of them was told with last: most answers tell the same again.
    private var told: [String: VehicleHop] = [:]
    /// The vehicles of the last answer while they sit still: their ways are made once they move, and most answers come to somebody who does not.
    private var waiting: (all: [Near], t: Double)?
    private var lookedAt = -Double.infinity
    /// Where the last fix was, however rough.
    private var here: (at: CLLocationCoordinate2D, accuracy: Double)?
    /// Since when it is likelier that they are in none at all.
    private var unlikely: Double?
    /// Another one that they are rather in, and since when: one that goes beside theirs for a while is not taken for it.
    private var rival: (id: String, since: Double)?
    /// It is their journey's, and much later than anybody has said, and nothing is known of the others that run there: it may be the next one of the line.
    private(set) var isDoubtful = false
    /// When the vehicles around were told of last.
    private var knownAt = -Double.infinity
    /// So long without a signal (s) it is as late as it was.
    private static let sureS = 900.0
    private static let rivalS = 16.0, unlikelyS = 40.0, unlikelyYoungS = 20.0

    /// So near a vehicle has to be to be looked at (m), and how often is looked (s): while none is known, and in case it is another one.
    private static let nearM = 4000.0, looksS = 1.0, youngS = 90.0, checksS = 4.0
    /// Who stands at a stop so long after it should have gone is not in it any more (s): on the ride of their journey before they are there, and else.
    private static let staysS = (planned: 600.0, long: 180.0, other: 75.0)
    /// So long after it came to the stop where they want to get off they have (s).
    /// …and in a train that may stand at a signal before it.
    private static let getsOffS = (there: 60.0, held: 600.0)
    /// For so long, and within so far of the place, they are not put back into the one they got out of: at the stop where they wanted to get off, and anywhere else.
    private static let staysOutS = 900.0, staysOutM = (exit: 800.0, other: 300.0)
    /// …and nor are they later, where it would have to be so much later (s) than it was as they got out: it has gone on without them.
    private static let goneS = 120.0

    /// The steps the phone has counted, as it told of them last: how many in all, and up to when. Somebody may go through the standing train to its door; on and on goes who has left it.
    private var steps: [(t: Double, n: Double, up: Double?)] = []
    /// So many steps (`seen`: the vehicle stands there by the fixes; else only its times have it there), since so long after it came (s).
    /// `unsure`: the train may be held at a signal before the stop, and they walk to the door meanwhile.
    /// …and so few where they go up or down by so many metres as well: on the stairs, an escalator or in a lift.
    private static let walksOff = (seen: 10.0, unsure: 30.0, blind: 18.0, doorsS: 5.0), climbs = (
        steps: 5.0,
        metres: 2.5
    )
    /// The steps counted in the station as it began to speak while their train may be at a signal (`walks`): since when that stands.
    private var inside: (since: Double, steps: Int)?
    /// So many steps a second somebody makes who walks slowly.
    private static let paceHz = 1.5

    init() {}

    /// They are in one, or move as if they were in one that may be far from where the engine has it.
    func isGoing(at now: Double) -> Bool {
        ride != nil || detect.isFast(at: now)
    }

    /// Its times are to be said: they are in it as far as anybody can tell, and it has been seen of late.
    private func isSure(at now: Double) -> Bool {
        guard let ride else { return false }
        // (the train of their journey may be held at a stop, and nobody has said so yet: before they are where they get off they wait in it)
        let mayWait = ride.id == plan?.id && ride.waits.map { w in exit.map { w.seq < $0 } ?? true } == true
        return !isDoubtful && trial == nil && ride
            .isCertain(now, mayWait: mayWait) && unlikely == nil && rival == nil && now - ride
            .fixedAt < Self.sureS
    }

    /// When it is at its next stops, as far as that is sure: what is not stays as the engine has it. Where they want to get off is the last one, as nobody knows out of sight whether they did.
    mutating func times(at now: Double) -> [OwnRide.Times] {
        guard isSure(at: now) else { return [] }
        // (out of sight no frame moves it on)
        _ = show(at: now)
        guard let ride else { return [] }
        let all = ride.times(at: now)
        return exit.map { to in all.filter { $0.seq <= to } } ?? all
    }

    /// The vehicle leads, and not the ways of a station: it goes. Where it stands at a stop, or has come out of sight to the one where they get off, they may walk about there.
    func isUnderWay(at now: Double) -> Bool {
        guard let ride, ride.waits == nil, !ride.isAside else { return false }
        guard !ride.isSeen(now), let exit, let to = ride.way.halts.first(where: { $0.seq == exit }) else { return true }
        return ride.middle < to.at - 60
    }
    /// They walk on the ways of a station: then they are out of it. - Returns: false: they cannot be, it goes with them
    /// - Parameters:
    ///   - steps: what the phone has counted there; nil: it does not say
    ///   - isProven: it is known that they walk
    mutating func walks(at now: Double, steps: Int? = nil, isProven: Bool = false) -> Bool {
        // (nor while nobody but its first metres says that they are in it: the station still has the walk from before)
        guard trial == nil, !isUnderWay(at: now) else { return false }
        // (it may be held at a signal: a place on the station's ways is no walk there, only their steps are)
        if !isProven, let ride, ride.isUnsure, ride.isAt == nil || ride.isHeld(now), let w = ride.waits {
            guard let steps else { return false }
            if inside?.since != w.since { inside = (w.since, steps) }
            guard Double(steps - inside!.steps) >= Self.walksOff.unsure else { return false }
        }
        inside = nil
        leave(now, .onFoot)
        return true
    }

    /// The vehicles around are to be told of: it is not clear which one they are in, or it is none that their journey tells of.
    var isLooking: Bool { ride == nil || isDoubtful || ride?.id != plan?.id || trial != nil || isYoung }
    /// They have just got in: that it is another one, on the next track, is still looked at closely.
    private var isYoung: Bool { ride != nil && lookedAt - began < Self.youngS }

    /// The vehicles around, with each answer.
    mutating func know(_ all: [Near], at now: Double) {
        knownAt = now
        waiting = nil
        guard ride != nil || detect.isMoving else { waiting = (all, now); return }
        learn(all, at: now)
    }
    private mutating func learn(_ all: [Near], at now: Double) {
        let here = detect.fixes.last?.coordinate
        for v in all {
            if let ride, ride.id == v.id { self.ride?.take([v.hop]); continue }
            guard v.id != plan?.id else { continue }
            // (without a place nobody is near)
            guard let here, Self.near(v.hop, here) else { continue }
            if let was = told[v.id], ways[v.id] != nil, was.tellsTheSame(v.hop) {
                (ways[v.id]!.length, ways[v.id]!.isLive, ways[v.id]!.t) = (v.length, v.isLive, now)
                continue
            }
            told[v.id] = v.hop
            var way = ways[v.id]?.way ?? OwnWay(mode: v.hop.mode)
            way.take(v.hop)
            if let s = way.timed(at: now) { way.forget(behind: s) }
            ways[v.id] = (way, v.length, v.isLive, now)
        }
        ways = ways.filter { now - $0.value.t < 300 }
        told = told.filter { ways[$0.key] != nil }
    }
    /// It is one of those that `know` does something with, or may once they move (`waiting`).
    func looksAt(_ v: Near) -> Bool {
        v.id == ride?.id || here.map { Self.near(v.hop, $0.at, within: Self.nearM * 1.5 + $0.accuracy) } ?? true
    }
    private static func near(_ v: VehicleHop, _ p: CLLocationCoordinate2D, within m: Double = nearM) -> Bool {
        // (a hop may be long: near is who drives past, too)
        let a = LiveGeo.project(p, onSegment: v.from, v.to)
        return a.d < m + LiveGeo.distM(v.from, v.to) / 4
    }

    /// The ride of a followed journey, or nil. It is told again whenever its times or its way are others.
    mutating func plan(_ p: Plan?) {
        // (one that was planned is one like the others from now on)
        if let old = plan?.id, old != p?.id,
           ways[old] != nil { ways[old]!.t = detect.fixes.last.map { $0.time / 1000 } ?? 0 }
        if let old = plan, let to = old.to, old.id != p?.id { before = (old.id, to) }
        plan = p
        // (nobody follows a journey any more: the next one, or the same again, begins anew)
        if p?.id != gotOffEarly?.id { gotOffEarly = nil }
        guard let p else { gotOff = nil; return }
        if ride?.id == p.id { ride?.take(p.hops); return }
        var way = OwnWay(mode: p.mode)
        way.take(p.hops)
        // (the same train under another number: they sit where they sat)
        if let old = ride, old.id == p.follows, let f = detect.fixes.last,
           let here = old.way.point(at: old.middle + old.seat), let hit = way.project(
               here,
               run: 0
           )
        {
            ride = OwnRide(
                id: p.id,
                way: way,
                length: old.length,
                at: f,
                place: hit.s,
                seat: old.seat,
                shown: hit.s - old.seat
            )
            detect.last = (p.id, f.time / 1000)
            return
        }
        ways[p.id] = way.isEmpty ? nil : (way, p.length, p.isLive, .infinity)
    }

    /// A fix. - Parameters:
    ///   - stands: where the middle of a vehicle, so long and on this way, is when it stands at a stop of it
    ///   - shown: how far along its hop the map has a vehicle now
    ///   - dot: where the map has them now
    mutating func take(
        _ fix: LiveFix,
        stands: (String, OwnWay, Double, Double) -> Double = { $3 },
        shown: (String) -> (seq: Int, share: Double)? = { _ in nil },
        dot: CLLocationCoordinate2D? = nil
    ) {
        detect.take(fix)
        let go = start.take(fix)
        here = (fix.coordinate, fix.accuracy)
        let t = fix.time / 1000
        if let w = waiting, detect.isMoving { waiting = nil; learn(w.all, at: max(w.t, min(t, w.t + 60))) }
        if var r = ride {
            let (id, way, length) = (r.id, r.way, r.length)
            // (before they come to where they get off)
            r.needsProof = r.id == plan?.id && !(exit.map { to in
                r.waits?.seq == to || r.way.halts.first { $0.seq == to }.map { r.middle > $0.at - 60 } ?? false
            } ?? false)
            r.take(fix) { stands(id, way, length, $0) }
            // (where they want to get off they do; on the ride of their journey, before they are there, they rather are in it all the same)
            let isExit = r.waits.map { $0.seq == exit } == true, isTheirs = r.id == plan?.id
            let stays = isExit ? Self.staysS.other : isTheirs ? Self.staysS.planned : r.waitsLong ? Self.staysS
                .long : Self
                .staysS.other
            let isOver = r.isOver(t, by: stays, isExit: isExit) || isExit && r.isAt.map {
                r.isHeld(t) || r.isGuess ? t - $0.since > Self.getsOffS.held :
                    t - max($0.since, r.isUnsure ? r.expected ?? 0 : 0) > Self.getsOffS.there
            } == true
            ride = r
            if let why = r.out ?? (isOver ? .overdue : nil) { leave(t, why) }
            // (no steps are told of, or they come late: where they want to get off, going on at a walk is having got off)
            if let ride, let w = ride.isAt, w.seq == exit, detect.isWalking(
                since: w.since,
                for: ride.isHeld(t) || ride.isGuess ? OwnDetect.Tuning.walksUnsureS : OwnDetect.Tuning.walksS
            ) { leave(t, .onFoot) }
            // (at a stop before that too, where they go away from its way: they have got off early)
            if let ride, trial == nil, let w = ride.waits, w.seq != exit || ride.isAt == nil,
               detect.isWalkingAway(from: ride.way, since: w.since) { leave(t, .onFoot) }
            // (nobody has left with them: it goes without them, and they may still get into it, or into the next one)
            if let ride,
               trial?.holds(fix) == false || trial != nil && OwnStart
                   .isTooHard(start.pull, ride.way.mode)
            { let last = gotOut; leave(
                t,
                .platform
            ); gotOut = last }
        } else if let go, begin(go, t, stands, shown, dot) { return }
        guard t - lookedAt >= (ride == nil || trial != nil || isYoung ? Self.looksS : Self.checksS) else { return }
        lookedAt = t
        var all = ways.map { OwnDetect.Candidate(
            id: $0.key,
            way: $0.value.way,
            length: $0.value.length,
            isLive: $0.value.isLive,
            isPlanned: $0.key == plan?.id,
            isSure: $0.key == plan?.id && plan?.isSure == true
        ) }
        if let ride {
            if trial == nil { detect.last = (ride.id, t) }
            all.append(OwnDetect.Candidate(
                id: ride.id,
                way: ride.way,
                length: ride.length,
                isPlanned: ride.id == plan?.id,
                isSure: ride.id == plan?.id && plan?.isSure == true
            ))
            isDoubtful = isDoubtful && t - knownAt > 60
        }
        let found = detect.look(all, own: trial == nil ? ride?.id : nil)
        if let ride, found?.id == ride.id, trial?.isRide ?? true { (trial, detect.last) = (nil, (ride.id, t)) }
        if ride != nil, let c = all.last, let own = detect.found(c) {
            // (none of them, or another one: only what holds for a while counts.)
            if own.score + OwnDetect.Tuning.stays > 0 { unlikely = nil } else if unlikely == nil { unlikely = t }
            if let u = unlikely,
               t - u > (isYoung ? Self.unlikelyYoungS : Self.unlikelyS) { leave(t, .unlikely); return }
        }
        if let g = gotOut, found?.id == g.id, ride == nil, t - g.t < Self.staysOutS,
           let here = detect.fixes.last?.coordinate,
           LiveGeo.distM(here, g.at) < (g.isExit ? Self.staysOutM.exit : Self.staysOutM.other) ||
           found!.late - g.late > Self.goneS &&
           // (let go in a jam, wrongly, they ride on in it: late as well)
           (g.isExit || ways[g.id].map { detect.isRiding(along: $0.way, run: found!.run) } != true) { return }
        guard let found, found.id != ride?.id,
              let c = all.first(where: { $0.id == found.id }) else { rival = nil; return }
        if ride != nil {
            if rival?.id != found.id { rival = (found.id, t) }
            guard t - rival!.since >= (trial == nil ? Self.rivalS : 0) else { return }
        }
        rival = nil
        let at = shown(c.id).flatMap { c.way.metres(of: .init(seq: $0.seq, share: $0.share)) }
        // (what it did since it was at its last stop tells where in it they sit)
        var r: OwnRide?
        for f in detect.fixes {
            if r != nil { r!.take(f) { stands(c.id, c.way, c.length, $0) }; continue }
            guard let hit = c.way.project(f.coordinate, run: found.run, in: (found.place - 6000) ... found.place),
                  abs(hit.right) < max(OwnRide.wide(c.way.mode), 1.5 * f.accuracy),
                  t - f.time / 1000 < 90 else { continue }
            r = OwnRide(
                id: c.id,
                way: c.way,
                length: c.length,
                run: found.run,
                at: f,
                place: hit.s,
                shown: at,
                entry: Self.entry(c.way, found.run, dot, body: at, near: found.place)
            )
        }
        guard let r, !r.isLeft else { return }
        if let old = ride { ways[old.id] = (old.way, old.length, true, t) }
        ways[c.id] = nil
        // (a short way says little: whoever ran beside it stands or walks again)
        let isShort = detect.fixes.count > 3 && detect.fixes.allSatisfy { t - $0.time / 1000 > 60 || LiveGeo.distM(
            $0.coordinate,
            fix.coordinate
        ) < 100 }
        let from = detect.fixes.first { t - $0.time / 1000 < 25 }
        (trial, unlikely) = (
            ride == nil && isShort ? from.map { .init(from: $0.coordinate, now: fix, length: c.length) } : nil,
            nil
        )
        (ride, began, gotOffEarly) = (r, t, nil)
        isDoubtful = c.isPlanned && !c.isSure && found.late > OwnDetect.Tuning.doubtful && t - knownAt > 60
        detect.last = (r.id, t)
    }

    /// They have just gone off from a stop, and one of the vehicles around goes off with them. - Returns: which one is clear
    private mutating func begin(
        _ go: OwnStart.Go,
        _ t: Double,
        _ stands: (String, OwnWay, Double, Double) -> Double,
        _ shown: (String) -> (seq: Int, share: Double)?,
        _ dot: CLLocationCoordinate2D?
    ) -> Bool {
        if let w = waiting { waiting = nil; learn(w.all, at: max(w.t, min(t, w.t + 60))) }
        let all = ways.map { OwnDetect.Candidate(
            id: $0.key,
            way: $0.value.way,
            length: $0.value.length,
            isLive: $0.value.isLive,
            isPlanned: $0.key == plan?.id,
            isSure: $0.key == plan?.id && plan?.isSure == true
        ) }
        guard let (c, run) = OwnStart.which(go, all, from: plan?.from), !OwnStart.isTooHard(start.pull, c.way.mode),
              // (it goes past where they got out of it)
              !(gotOut.map { $0.id == c.id && t - $0.t < Self.staysOutS } ?? false) else { return false }
        let at = shown(c.id).flatMap { c.way.metres(of: .init(seq: $0.seq, share: $0.share)) }
        var r: OwnRide?
        for f in start.since(go.since) {
            if r != nil { r!.take(f) { stands(c.id, c.way, c.length, $0) }; continue }
            guard let hit = c.way.project(f.coordinate, run: run),
                  abs(hit.right) < max(30, 1.5 * f.accuracy) else { continue }
            r = OwnRide(
                id: c.id,
                way: c.way,
                length: c.length,
                run: run,
                at: f,
                place: hit.s,
                shown: at,
                entry: Self.entry(c.way, run, dot, body: at, near: hit.s)
            )
        }
        guard let r, !r.isLeft else { return false }
        ways[c.id] = nil
        (ride, trial, unlikely, rival, isDoubtful) = (
            r,
            .init(from: go.from, now: go.now, length: c.length),
            nil,
            nil,
            false
        )
        (began, lookedAt, gotOffEarly) = (t, t, nil)
        return true
    }
    private static func entry(_ way: OwnWay, _ run: Int, _ dot: CLLocationCoordinate2D?, body: Double?,
                              near s: Double) -> OwnRide.Entry?
    {
        guard let dot, let hit = way.project(dot, run: run, in: (s - 400) ... (s + 400)), abs(hit.right) < 100,
              let on = way.point(at: hit.s, run: run) else { return nil }
        let off = LiveGeo.xy(dot, from: on)
        return .init(body: body, dot: hit.s, east: off.x, north: off.y)
    }

    /// The phone counts steps: `n` in all up to `t`, and how high it is above where it began to (`up`, m), where it knows that. Below ground, where fixes are rough or none, only they tell that somebody has got off.
    mutating func step(_ n: Int, up: Double? = nil, at t: Double) {
        // (the steps are told of a little later than the height)
        let t = max(t, (steps.last?.t ?? -.infinity) + 0.01)
        // (the last one of before stays: the steps to come are counted from there)
        let from = steps.last { t - $0.t >= 120 }?.t ?? -.infinity
        steps = steps.filter { $0.t >= from && $0.n <= Double(n) } + [(t, Double(n), up)]
        _ = show(at: t)
        if hasWalkedOff(t) { leave(t, .onFoot) }
    }
    /// At the stop where they want to get off, and nowhere else: whoever walks about in the moving vehicle stays in it.
    private func hasWalkedOff(_ t: Double) -> Bool {
        guard let ride, let exit else { return false }
        if let w = ride.isAt, w.seq == exit {
            return hasGone(
                since: w.since,
                to: t,
                ride.isHeld(t) || ride.isGuess ? Self.walksOff.unsure : Self.walksOff.seen
            )
        }
        guard !ride.isSeen(t), let since = ride.coastedTo, since.seq == exit else { return false }
        return hasGone(since: since.t, to: t, Self.walksOff.blind)
    }
    private func hasGone(since a: Double, to t: Double, _ least: Double) -> Bool {
        let from = a + Self.walksOff.doorsS, n = walked(from: from, to: t)
        guard n < least else { return true }
        let ups = steps.filter { $0.t >= from }.compactMap(\.up)
        return n >= Self.climbs
            .steps && (ups.last.map { z in ups.contains { abs($0 - z) >= Self.climbs.metres } } ?? false)
    }
    /// The stop where they want to get off is less than two minutes away, or they are there: from then on steps say something.
    func isNearExit(at now: Double) -> Bool {
        guard let ride, let exit, let k = ride.way.pieces.firstIndex(where: { $0.seq == exit }) else { return false }
        let p = ride.way.pieces[k]
        return ride.waits?.seq == exit || ride.middle > p
            .start && (p.end - ride.middle < 600 || p.isTimed && p.hop.arr + (ride.late ?? 0) - now < 120)
    }
    private func walked(from a: Double, to b: Double) -> Double {
        func at(_ t: Double) -> Double? {
            guard let k = steps.firstIndex(where: { $0.t >= t }) else { return steps.last?.n }
            guard k > 0, case let (p, q) = (steps[k - 1], steps[k]) else { return steps[k].n }
            // (they are told of as they are made: after a while of none they are the last ones, and not spread over it)
            let from = max(p.t, q.t - (q.n - p.n) / Self.paceHz)
            return t <= from ? p.n : p.n + (q.n - p.n) * (t - from) / (q.t - from)
        }
        return a < b ? at(b).flatMap { n in at(a).map { n - $0 } } ?? 0 : 0
    }
    /// They have got off where they wanted to: the one moment from which on they walk.
    struct GotOff: Sendable {
        /// Which vehicle, which stop of it, and when.
        var id: String, seq: Int, t: Double
        /// Where they sat, on its track as it stands there, and to how many metres along the platform that is known.
        var place: CLLocationCoordinate2D?, sigma: Double
    }
    private(set) var gotOff: GotOff?
    /// They have got off the ride of their journey on foot at a stop where they were not to: which vehicle, and when. Until they are in one again, or their journey is another one.
    private(set) var gotOffEarly: (id: String, t: Double)?

    /// They are in it, as far as anybody can tell, and it does not stand where they get off, nor has come there out of sight: where they are on their journey is where it is.
    func isAboard(at now: Double) -> Bool {
        guard let ride else { return false }
        guard let exit else { return true }
        // (held before it they are still in it)
        return (ride.waits?.seq != exit || ride.isUnsure) && (ride.isSeen(now) || ride.coastedTo?.seq != exit)
    }

    /// The vehicle they are in stands at a stop, as far as can be told (`OwnRide.standsLikely`): which, and which.
    func stands(at now: Double) -> (id: String, seq: Int)? {
        ride.flatMap { r in r.standsLikely(at: now).map { (r.id, $0) } }
    }

    /// What it thinks now, for a recorded ride (`RideLog`). The times are what it would say if it were asked now.
    func said(at now: Double) -> RideLog.Said {
        var a = self
        var s = RideLog.Said()
        s.out = out.map { "\($0)" }
        s.rival = rival?.id
        guard let on = a.show(at: now), let r = a.ride else { return s }
        (s.id, s.middle, s.speed, s.seat) = (r.id, on.s, on.v, r.seat)
        (s.isSeen, s.isSure, s.waits, s.doubt) = (r.isSeen(now), isSure(at: now), r.waits?.seq, r.doubt)
        s.times = a.times(at: now).map { [Double($0.seq), $0.arr] + ($0.dep.map { [$0] } ?? []) }
        return s
    }

    #if DEBUG
        /// What is thought of the vehicles around, for the scenes' trace.
        var debugSaid: String {
            let z = detect.fixes.last
            var own = ""
            if let r = ride {
                let f = detect.found(.init(
                    id: r.id,
                    way: r.way,
                    length: r.length,
                    isPlanned: r.id == plan?.id,
                    isSure: r.id == plan?.id && plan?.isSure == true
                ))
                own = "own \(r.id) doubt \(Int(r.doubt * 10)) \(r.way.pieces.map { "\($0.seq):\(Int($0.end))@\(Int($0.hop.arr) % 100_000)" }.suffix(4)) score \(f.map { "\(Int($0.score * 10)) beside \(Int($0.beside * 10)) late \(Int($0.late))" } ?? "-") \(detect.said(r.id)) waits \(r.waits.map { "\($0.seq)" } ?? "-") unlikely \(unlikely.map { "\(Int($0) % 100_000)" } ?? "-") rival \(rival?.id ?? "-") | "
            }
            return own + ways.compactMap { id, w -> String? in
                guard let z,
                      let hit = (0 ..< w.way.runCount).compactMap({ w.way.project(z.coordinate, run: $0) })
                          .min(by: { abs($0.right) < abs($1.right) }), abs(hit.right) < 60 else { return nil }
                let c = detect.found(.init(
                    id: id,
                    way: w.way,
                    length: w.length,
                    isLive: w.isLive,
                    isPlanned: id == plan?.id
                ))
                return "\(id.prefix(24)) at \(Int(hit.s)) of \(Int(w.way.start))-\(Int(w.way.end)) right \(Int(hit.right)) late \(Int(w.way.late(at: hit.s, z.time / 1000) ?? -9999)) score \(c.map { "\(Int($0.score * 10)) beside \(Int($0.beside * 10)) " } ?? "-")"
            }.joined(separator: " | ") + " of \(ways.count), moving \(detect.isMoving)"
        }
    #endif

    /// They are not in it any more: it goes on by its times.
    mutating func leave(_ t: Double, _ why: OwnRide.Out) {
        guard let r = ride else { return }
        (unlikely, rival, out) = (nil, nil, why)
        let to = exit, isExit = to != nil && (r.waits?.seq == to || !r.isSeen(t) && r.coastedTo?.seq == to)
        gotOut = here.map { (r.id, t, $0.at, isExit, r.late ?? 0) }
        if isExit, plan != nil, let to { gotOff = GotOff(
            id: r.id,
            seq: to,
            t: t,
            place: r.way.point(at: r.middle + r.seat),
            sigma: r.seatSigma
        ) }
        // (on foot by the phone's own word: whom a rough fix has beside the way is still in it)
        if !isExit, to != nil, trial == nil, r.id == plan?.id, why == .onFoot || why == .platform || why == .beside,
           let v = detect.fixes.last?.speed, OwnDetect.Tuning.walks.contains(v) { gotOffEarly = (r.id, t) }
        ways[r.id] = (r.way, r.length, true, r.id == plan?.id ? .infinity : t)
        (ride, trial) = (nil, nil)
        // (who has not left with it may still do so: what is known of the ways stays)
        if why != .platform { detect.reset(r.id) }
        detect.last = nil
    }

    /// Where the traveller is in it.
    func place(at _: Double, ahead s: Double = 0) -> CLLocationCoordinate2D? {
        ride.flatMap { r in
            r.way.point(at: r.middle + r.seatDrawn + r.ahead + s)
                .map { LiveGeo.offset($0, east: r.aside.east, north: r.aside.north) }
        }
    }

    /// Moves it on to `now`.
    mutating func show(at now: Double) -> OwnRide.Now? {
        guard ride != nil else { return nil }
        // (nobody knows for that long whether they are still in it, but for who follows a journey)
        if now - ride!.fixedAt > (ride!.id == plan?.id ? 3600 : 1800) { leave(now, .forgotten); return nil }
        return ride!.show(at: now, onTrial: trial != nil)
    }
}
