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
    /// It has stood at a stop with them since they are thought to be in it.
    private var hasStood = false
    private static let rivalTimes = 4
    private static let doubt = 7.0, bansS = (left: 60.0, doubted: 600.0)

    /// So near a vehicle has to be to be looked at (m), and how often is looked (s): while none is known, and in case it is another one.
    private static let nearM = 4000.0, looksS = 2.0, checksS = 8.0
    /// Who stands at a stop so long after it should have gone is not in it any more (s): with a planned ride, and else.
    private static let staysS = (planned: 600.0, other: 90.0)

    init() {}

    /// They are in one, or move as if they were.
    var isGoing: Bool { ride != nil || detect.isMoving }

    /// The vehicles around, with each answer.
    mutating func know(_ all: [Near], at now: Double) {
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
            if r.stop != nil { hasStood = true }
            if r.isLeft || isOver(r, t) { leave(t); return }
        }
        guard t - lookedAt >= (ride == nil ? Self.looksS : Self.checksS), detect.isMoving else { return }
        lookedAt = t
        left = left.filter { t < $0.value }
        var all = ways.filter { left[$0.key] == nil }.map { OwnDetect.Candidate(id: $0.key, way: $0.value.way, length: $0.value.length, isLive: $0.value.isLive, isPlanned: $0.key == plan?.id) }
        if let ride {
            detect.last = (ride.id, t)
            let own = OwnDetect.Candidate(id: ride.id, way: ride.way, length: ride.length, isPlanned: ride.id == plan?.id)
            all.append(own)
            // (it runs through the stops of the one they were thought to be in, or beside its way: they are in a car)
            // (until it has stood at a stop with them, it has to go where they go as exactly as when it was taken)
            let seen = detect.cost(own), isStrange = !own.isPlanned && seen.map { abs($0.beside) > OwnDetect.Tuning.besides } == true && !hasStood
            doubts = (seen?.cost ?? 0) > Self.doubt || isStrange ? doubts + 1 : 0
            if doubts >= 2 || !own.isPlanned && own.way.mode != .bus && own.way.mode != .onDemand && (seen?.through ?? 0) > 0 { leave(t, for: Self.bansS.doubted); return }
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
        hasStood = found.stood > 0 && r.stop != nil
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
            let c = detect.cost(.init(id: id, way: w.way, length: w.length, isLive: w.isLive, isPlanned: id == plan?.id))
            return "\(id.prefix(24)) at \(Int(hit.s)) of \(Int(w.way.start))-\(Int(w.way.end)) right \(Int(hit.right)) late \(Int(w.way.late(at: hit.s, z.time / 1000) ?? -9999)) cost \(c.map { "\(Int($0.cost * 10)) beside \(Int($0.beside * 10)) through \($0.through)" } ?? "-")"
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
        detect.reset()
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
