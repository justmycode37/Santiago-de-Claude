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
        var mode: Kante_V1_Mode { hops.first?.mode ?? .unspecified }
    }

    private(set) var ride: OwnRide?
    private(set) var plan: Plan?
    private var detect = OwnDetect()
    private var ways: [String: (way: OwnWay, length: Double, isLive: Bool, t: Double)] = [:]
    private var lookedAt = -Double.infinity
    /// The ones they have just got off, which are not to be taken again for standing beside them.
    private var left: [String: Double] = [:]
    /// How often in a row it did not look as if they were in it.
    private var doubts = 0
    /// Another one that they are rather in, and how often in a row it looked so: one that goes beside theirs for a while is not taken for it.
    private var rival: (id: String, times: Int)?
    /// It is their journey's, and much later than anybody has said, and nothing is known of the others that run there: it may be the next one of the line.
    private(set) var isDoubtful = false
    /// When the vehicles around were told of last.
    private var knownAt = -Double.infinity
    private static let rivalTimes = 4
    /// `doubted`: it looked otherwise for a while; `refuted`: several of its stops say that they are not in it.
    private static let doubt = 7.0, bansS = (left: 60.0, doubted: 60.0, refuted: 600.0)

    /// So near a vehicle has to be to be looked at (m), and how often is looked (s): while none is known, and in case it is another one.
    private static let nearM = 4000.0, looksS = 2.0, checksS = 8.0
    /// Who stands at a stop so long after it should have gone is not in it any more (s): with a planned ride, and else.
    private static let staysS = (planned: 600.0, other: 90.0)

    init() {}

    /// They are in one, or move as if they were in one that may be far from where the engine has it.
    var isGoing: Bool { ride != nil || detect.isFast }

    /// The vehicles around, with each answer.
    mutating func know(_ all: [Near], at now: Double) {
        knownAt = now
        let here = detect.fixes.last?.coordinate
        for v in all {
            if let ride, ride.id == v.id { self.ride?.take([v.hop]); continue }
            guard v.id != plan?.id else { continue }
            // (without a place nobody is near)
            guard let here, near(v.hop, here) else { continue }
            var way = ways[v.id]?.way ?? OwnWay(mode: v.hop.mode)
            way.take(v.hop)
            if let s = way.timed(at: now) { way.forget(behind: s) }
            ways[v.id] = (way, v.length, v.isLive, now)
        }
        ways = ways.filter { now - $0.value.t < 300 }
    }
    private func near(_ v: VehicleHop, _ p: CLLocationCoordinate2D) -> Bool {
        // (a hop may be long: near is who drives past, too)
        let a = LiveGeo.project(p, onSegment: v.from, v.to)
        return a.d < Self.nearM + LiveGeo.distM(v.from, v.to) / 4
    }

    /// The ride of a followed journey, or nil. It is told again whenever its times or its way are others.
    mutating func plan(_ p: Plan?) {
        // (one that was planned is one like the others from now on)
        if let old = plan?.id, old != p?.id, ways[old] != nil { ways[old]!.t = detect.fixes.last.map { $0.time / 1000 } ?? 0 }
        plan = p
        guard let p else { return }
        if ride?.id == p.id { ride?.take(p.hops); return }
        var way = OwnWay(mode: p.mode)
        way.take(p.hops)
        // (the same train under another number: they sit where they sat)
        if let old = ride, old.id == p.follows, let f = detect.fixes.last, let here = old.way.point(at: old.middle + old.seat), let hit = way.project(here, run: 0) {
            ride = OwnRide(id: p.id, way: way, length: old.length, at: f, place: hit.s, seat: old.seat, shown: hit.s - old.seat)
            detect.last = (p.id, f.time / 1000)
            return
        }
        ways[p.id] = way.isEmpty ? nil : (way, p.length, p.isLive, .infinity)
    }

    /// A fix. - Parameters:
    ///   - stands: where the middle of a vehicle so long is when it stands at a stop of its way
    ///   - shown: how far along its hop the map has a vehicle now
    mutating func take(_ fix: LiveFix, stands: (OwnWay, Double, Double) -> Double = { $2 }, shown: (String) -> (seq: Int, share: Double)? = { _ in nil }) {
        detect.take(fix)
        let t = fix.time / 1000
        if var r = ride {
            let (way, length) = (r.way, r.length)
            r.take(fix) { stands(way, length, $0) }
            ride = r
            if r.isLeft || isOver(r, t) { leave(t); return }
        }
        guard t - lookedAt >= (ride == nil ? Self.looksS : Self.checksS), detect.isMoving else { return }
        lookedAt = t
        left = left.filter { t < $0.value }
        var all = ways.filter { left[$0.key] == nil }.map { OwnDetect.Candidate(id: $0.key, way: $0.value.way, length: $0.value.length, isLive: $0.value.isLive, isPlanned: $0.key == plan?.id, isSure: $0.key == plan?.id && plan?.isSure == true) }
        if let ride {
            detect.last = (ride.id, t)
            let own = OwnDetect.Candidate(id: ride.id, way: ride.way, length: ride.length, isPlanned: ride.id == plan?.id)
            // (what its stops say, one after the other: a single one that it ran through may be one where nobody wanted to get on or off)
            let seen = detect.cost(own), proof = detect.proofs[ride.id] ?? .init(), isInTraffic = own.way.mode == .bus || own.way.mode == .onDemand || own.way.mode == .tram
            if !own.isPlanned, own.way.mode != .bus, own.way.mode != .onDemand, own.way.mode == .tram ? proof.isBehind(ride.length) : proof.isThrough(beside: seen?.beside ?? 0) { leave(t, for: Self.bansS.refuted); return }
            // (until it has stood at a stop with them, it has to go where they go as exactly as when it was taken)
            let isStrange = !own.isPlanned && !isInTraffic && proof.stood.count < 2 && seen.map { abs($0.beside) > (proof.through.isEmpty ? OwnDetect.Tuning.besides + 1 : 3) } == true
            doubts = (seen?.cost ?? 0) > Self.doubt || isStrange ? doubts + 1 : 0
            if doubts >= (proof.stood.isEmpty ? 2 : 4) { leave(t, for: Self.bansS.doubted); return }
            all.append(own)
            isDoubtful = isDoubtful && t - knownAt > 60
        }
        guard let found = detect.look(all), found.id != ride?.id, let c = all.first(where: { $0.id == found.id }) else { rival = nil; return }
        if ride != nil {
            rival = (found.id, rival?.id == found.id ? rival!.times + 1 : 1)
            guard rival!.times >= Self.rivalTimes else { return }
        }
        rival = nil
        let at = shown(c.id).flatMap { c.way.metres(of: .init(seq: $0.seq, share: $0.share)) }
        // (what it did since it was at its last stop tells where in it they sit)
        let fixes = detect.fixes
        var r: OwnRide?
        for f in fixes {
            if r != nil { r!.take(f) { stands(c.way, c.length, $0) }; continue }
            guard let hit = c.way.project(f.coordinate, run: found.run, in: (found.place - 6000) ... found.place), abs(hit.right) < max(20, 1.5 * f.accuracy), t - f.time / 1000 < 90 else { continue }
            r = OwnRide(id: c.id, way: c.way, length: c.length, run: found.run, at: f, place: hit.s, shown: at)
        }
        guard let r, !r.isLeft else { return }
        if let old = ride { ways[old.id] = (old.way, old.length, true, t) }
        ways[c.id] = nil
        ride = r
        doubts = 0
        isDoubtful = c.isPlanned && !c.isSure && found.late > OwnDetect.Tuning.doubtful && t - knownAt > 60
        detect.last = (r.id, t)
    }

    private func isOver(_ r: OwnRide, _ t: Double) -> Bool {
        guard let stop = r.stop, let k = r.way.pieces.firstIndex(where: { $0.seq == stop.seq }) else { return false }
        guard k + 1 < r.way.pieces.count, r.way.pieces[k + 1].isTimed else { return t - stop.since > 60 }
        return t - max(stop.since + 20, r.way.pieces[k + 1].hop.dep) > (r.id == plan?.id ? Self.staysS.planned : Self.staysS.other)
    }

    #if DEBUG
    /// What is thought of the vehicles around, for the scenes' trace.
    var debugSaid: String {
        let z = detect.fixes.last
        return ways.compactMap { id, w -> String? in
            guard let z, let hit = (0..<w.way.runCount).compactMap({ w.way.project(z.coordinate, run: $0) }).min(by: { abs($0.right) < abs($1.right) }), abs(hit.right) < 60 else { return nil }
            var d = detect
            let c = d.cost(.init(id: id, way: w.way, length: w.length, isLive: w.isLive, isPlanned: id == plan?.id))
            return "\(id.prefix(24)) at \(Int(hit.s)) of \(Int(w.way.start))-\(Int(w.way.end)) right \(Int(hit.right)) late \(Int(w.way.late(at: hit.s, z.time / 1000) ?? -9999)) cost \(c.map { "\(Int($0.cost * 10)) beside \(Int($0.beside * 10)) " } ?? "-")"
        }.joined(separator: " | ") + " of \(ways.count), moving \(detect.isMoving)"
    }
    #endif

    /// They are not in it any more: it goes on by its times.
    mutating func leave(_ t: Double, for ban: Double = bansS.left) {
        guard let r = ride else { return }
        left[r.id] = t + ban
        doubts = 0
        if r.id == plan?.id { ways[r.id] = (r.way, r.length, true, .infinity) }
        ride = nil
        detect.reset(r.id)
        detect.last = nil
    }

    /// Moves it on to `now`.
    mutating func show(at now: Double) -> OwnRide.Now? {
        guard ride != nil else { return nil }
        // (nobody knows for that long whether they are still in it, but for who follows a journey)
        if now - ride!.fixedAt > (ride!.id == plan?.id ? 3600 : 1800) { leave(now); return nil }
        return ride!.show(at: now)
    }
}
