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
        /// The number of the stop where they want to get off.
        var to: Int?
        var mode: Kante_V1_Mode { hops.first?.mode ?? .unspecified }
    }

    private(set) var ride: OwnRide?
    /// Why they are not in the last one any more.
    private(set) var out: OwnRide.Out?
    private(set) var plan: Plan?
    /// Where they get off the one their journey was with until now: once they are there, the next one is the journey's.
    private var before: (id: String, to: Int)?
    /// The one they got out of last, when and where: while they are about there they are not in it again, though it may go past them.
    private var gotOut: (id: String, t: Double, at: CLLocationCoordinate2D, isExit: Bool)?
    /// The stop where they want to get off the one they are in.
    private var exit: Int? { ride.flatMap { r in r.id == plan?.id ? plan?.to : r.id == before?.id ? before?.to : nil } }
    private var detect = OwnDetect()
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
    private static let rivalS = 16.0, unlikelyS = 40.0

    /// So near a vehicle has to be to be looked at (m), and how often is looked (s): while none is known, and in case it is another one.
    private static let nearM = 4000.0, looksS = 2.0, checksS = 4.0
    /// Who stands at a stop so long after it should have gone is not in it any more (s): on the ride of their journey before they are there, and else.
    private static let staysS = (planned: 600.0, long: 180.0, other: 75.0)
    /// So long after it came to the stop where they want to get off they have (s).
    private static let getsOffS = 60.0
    /// For so long, and within so far of the place, they are not put back into the one they got out of: at the stop where they wanted to get off, and anywhere else.
    private static let staysOutS = 900.0, staysOutM = (exit: 800.0, other: 300.0)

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
        return !isDoubtful && ride.isCertain(now, mayWait: mayWait) && unlikely == nil && rival == nil && now - ride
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
    mutating func walks(at now: Double) -> Bool {
        guard !isUnderWay(at: now) else { return false }
        leave(now, .onFoot)
        return true
    }

    /// The vehicles around are to be told of: it is not clear which one they are in, or it is none that their journey tells of.
    var isLooking: Bool { ride == nil || isDoubtful || ride?.id != plan?.id }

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
        guard let p else { return }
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
    mutating func take(
        _ fix: LiveFix,
        stands: (String, OwnWay, Double, Double) -> Double = { $3 },
        shown: (String) -> (seq: Int, share: Double)? = { _ in nil }
    ) {
        detect.take(fix)
        here = (fix.coordinate, fix.accuracy)
        let t = fix.time / 1000
        if let w = waiting, detect.isMoving { waiting = nil; learn(w.all, at: max(w.t, min(t, w.t + 60))) }
        if var r = ride {
            let (id, way, length) = (r.id, r.way, r.length)
            r.take(fix) { stands(id, way, length, $0) }
            // (where they want to get off they do; on the ride of their journey, before they are there, they rather are in it all the same)
            let isExit = r.waits.map { $0.seq == exit } == true, isTheirs = r.id == plan?.id
            let stays = isExit ? Self.staysS.other : isTheirs ? Self.staysS.planned : r.waitsLong ? Self.staysS
                .long : Self
                .staysS.other
            let isOver = r.isOver(t, by: stays) || isExit && t - r.waits!.since > Self.getsOffS
            ride = r
            if let why = r.out ?? (isOver ? .overdue : nil) { leave(t, why) }
        }
        guard t - lookedAt >= (ride == nil ? Self.looksS : Self.checksS) else { return }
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
            detect.last = (ride.id, t)
            all.append(OwnDetect.Candidate(
                id: ride.id,
                way: ride.way,
                length: ride.length,
                isPlanned: ride.id == plan?.id,
                isSure: ride.id == plan?.id && plan?.isSure == true
            ))
            isDoubtful = isDoubtful && t - knownAt > 60
        }
        let found = detect.look(all, own: ride?.id)
        if ride != nil, let c = all.last, let own = detect.found(c) {
            // (none of them, or another one: only what holds for a while counts.)
            if own.score + OwnDetect.Tuning.stays > 0 { unlikely = nil } else if unlikely == nil { unlikely = t }
            if let u = unlikely, t - u > Self.unlikelyS { leave(t, .unlikely); return }
        }
        if let g = gotOut, found?.id == g.id, ride == nil, t - g.t < Self.staysOutS,
           let here = detect.fixes.last?.coordinate,
           LiveGeo.distM(here, g.at) < (g.isExit ? Self.staysOutM.exit : Self.staysOutM.other) { return }
        guard let found, found.id != ride?.id,
              let c = all.first(where: { $0.id == found.id }) else { rival = nil; return }
        if ride != nil {
            if rival?.id != found.id { rival = (found.id, t) }
            guard t - rival!.since >= Self.rivalS else { return }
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
            r = OwnRide(id: c.id, way: c.way, length: c.length, run: found.run, at: f, place: hit.s, shown: at)
        }
        guard let r, !r.isLeft else { return }
        if let old = ride { ways[old.id] = (old.way, old.length, true, t) }
        ways[c.id] = nil
        ride = r
        unlikely = nil
        isDoubtful = c.isPlanned && !c.isSure && found.late > OwnDetect.Tuning.doubtful && t - knownAt > 60
        detect.last = (r.id, t)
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
        gotOut = detect.fixes.last.map { (r.id, t, $0.coordinate, r.waits.map { $0.seq == exit } == true) }
        ways[r.id] = (r.way, r.length, true, r.id == plan?.id ? .infinity : t)
        ride = nil
        detect.reset(r.id)
        detect.last = nil
    }

    /// Moves it on to `now`.
    mutating func show(at now: Double) -> OwnRide.Now? {
        guard ride != nil else { return nil }
        // (nobody knows for that long whether they are still in it, but for who follows a journey)
        if now - ride!.fixedAt > (ride!.id == plan?.id ? 3600 : 1800) { leave(now, .forgotten); return nil }
        return ride!.show(at: now)
    }
}
