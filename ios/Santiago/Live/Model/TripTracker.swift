import CoreLocation
import Foundation

// Following a journey by GPS (src/app/tracking.ts `snapToTrip`, `trackOnce`, `missedRide`, `boarded`): each fix is snapped onto the
// trip's lines, going forward and not boarding before the vehicle has left, and says whether you are on the route, off it, have
// missed a ride, or have arrived. Where you can have got to since the last fix is limited by the pace of the step you were on.

/// A GPS position snapped onto the trip.
nonisolated struct TripSnap: Sendable, Equatable {
    /// What the snap was chosen by: metres off the line, plus the penalties for going backwards and boarding early.
    var cost: Double
    /// Metres off the line.
    var d: Double
    var i: Int
    var kmIn: Double
    /// Km into the whole trip.
    var km: Double
}

/// GPS progress: the last fix snapped onto the trip.
nonisolated struct TrackState: Sendable, Equatable {
    var snap: TripSnap
    /// The plan's geometry version the km were measured on (a walk rerouted changes the lines).
    var version: Int
    /// Fixes in a row that were off the line; two make it `off` (on coarse GPS three, over `offPoorMs` at least).
    var offCount = 0
    /// When the first of those was taken (ms).
    var offAt: Double?
    var off = false
    /// Off the route, fixes in a row back near it: one ends it (on coarse GPS, two).
    var backCount = 0
    /// You have been on the route at some fix (a trip that starts elsewhere is not "off the route" before that).
    var onRoute = false
    /// The index of the ride that has left without you.
    var missed: Int?
    /// Within 25 m of the trip's end along its line, or within the GPS accuracy of the destination.
    var arrived = false

    var i: Int { snap.i }
    var kmIn: Double { snap.kmIn }
    var km: Double { snap.km }
    var d: Double { snap.d }
}

/// What the tracker asks of the world around it.
nonisolated struct TrackContext {
    /// Now, Unix seconds.
    var now: Double
    /// Whether the ride at a step's index has been measured gone (`rideGone`).
    var rideGone: (Int) -> Bool = { _ in false }
    /// Whether the ride has a live forecast for its departure.
    var hasForecast: (Int) -> Bool = { _ in false }
    /// Where its vehicle is by the live data, km along the ride's line.
    var vehicleKm: (Int) -> Double? = { _ in nil }
    /// Milliseconds since the last fix.
    var fixAgeMs: Double = 0
    /// The trip was planned from somewhere else than where you are (a picked start): not "off the route" before you are on it.
    var startsElsewhere = false
    /// The walk was rerouted or is being made sure of: "off the route" is held back (`WalkReroute`).
    var reroute: (TripSnap, _ fresh: Bool, _ fixAt: Double, _ tol: Double) -> Bool = { _, _, _, _ in false }
}

nonisolated enum TrackTuning {
    /// GPS coarser than this (m, as the phone gives it) is "coarse": more fixes, and longer, before it says much.
    static let poorAcc = 50.0
    /// On coarse GPS, "Off the route" only after the first fix off it is this old (ms).
    static let offPoorMs = 8000.0
    /// When a ride counts as gone without you, from when it was due to leave: measured leaving after `measured`. Nothing measured:
    /// while you are at its stop, never; on the way there, after `forecast` when the engine has a forecast for it, `timetable`
    /// when it has only the timetable (seconds).
    static let missedMeasured = 90.0, missedForecast = 3.0 * 60, missedTimetable = 8.0 * 60
    /// At a ride's stop: within this (km) of where it starts, or of the end of the walk to it.
    static let atStopKm = 0.05
    /// On board for sure: GPS has you well along a ride (this km on from where it starts), after it has left.
    static let boardedKm = 0.3
    /// No fix for this long (ms) on board (a tunnel, GPS lost in the train): your place follows the vehicle meanwhile.
    static let rideStaleMs = 15_000.0
}

nonisolated struct TripTracker: Sendable {
    typealias T = TrackTuning

    private(set) var track: TrackState?
    /// The time of the last fix counted (ms): the same fix followed again gets you no further.
    private var fixAt = 0.0
    /// Where a fix put you elsewhere on the trip, and how many in a row agreed.
    private var jump: (km: Double, at: Double, n: Int)?
    /// Arrived for good: you stay arrived (walking on into the building, GPS straying there or lost for a while do not undo it).
    private(set) var arrivedForGood = false

    init() {}

    mutating func reset() { self = TripTracker() }

    // MARK: Snapping

    /// How much the metres off the line count in the snap within reach: all of them on precise GPS, less as it gets coarser
    /// (down to 0.3 at 100 m), so that keeping on along the trip decides where a coarse fix puts you.
    static func offWeight(_ acc: Double) -> Double { min(1, max(0.3, 30 / max(1, acc))) }

    /// The fastest you can move on a step, m/s: on foot (running for it), or on board (the line's mode).
    static func topSpeed(_ st: TripStep) -> Double {
        guard st.isRide else { return 7 }
        return st.mode == .train ? 70 : 28
    }

    struct Reach { var lo: Double; var hi: Double }

    /// Snap a GPS position onto the trip. Ties go to the earlier step (waiting at the stop, not yet riding); going backwards and
    /// boarding before the vehicle has left are penalised, so loops and parallel lines stay right. `best`: within reach; `free`:
    /// the best anywhere on the trip (a place outside reach is not taken from one fix: it costs a kilometre and more).
    static func snap(_ p: CLLocationCoordinate2D, in plan: TripPlan, ref: Double, now: Double, reach: Reach? = nil, weight dw: Double = 1)
        -> (best: TripSnap?, free: TripSnap?) {
        var best: TripSnap?, free: TripSnap?
        for (i, st) in plan.steps.enumerated() {
            let cs = st.line.points
            if cs.isEmpty { continue }
            let early = st.isRide && st.t0 != nil && now < st.t0! - 60 ? 150.0 : 0.0
            func consider(_ d: Double, _ kmIn: Double, reachOnly: Bool = false) {
                let km = plan.km0[i] + kmIn
                let cost = d * dw + early + (km < ref ? (ref - km) * 500 : (km - ref) * 20)
                let out = reach.map { max(0, $0.lo - km, km - $0.hi) } ?? 0
                let c = cost + (out > 0 ? 1000 + out * 2000 : 0)
                // free: where the fix is nearest the line, wherever that is (ties to the nearer to where you were)
                let near = d + early + abs(km - ref) * 2
                if best == nil || c < best!.cost { best = TripSnap(cost: c, d: d, i: i, kmIn: kmIn, km: km) }
                if !reachOnly, free == nil || near < free!.cost { free = TripSnap(cost: near, d: d, i: i, kmIn: kmIn, km: km) }
            }
            if cs.count == 1 { consider(LiveGeo.distM(p, cs[0]), 0); continue }
            let cum = st.line.cum
            for j in 0..<(cs.count - 1) {
                let q = LiveGeo.project(p, onSegment: cs[j], cs[j + 1]), k = cum[j] + q.t * (cum[j + 1] - cum[j])
                consider(q.d, k)
                // the fix's foot on the segment is out of reach, but some of the segment is not: its nearest place within reach
                // (a long straight stretch must not let one fix carry you to its far end)
                if let reach {
                    let s0 = plan.km0[i] + cum[j], s1 = plan.km0[i] + cum[j + 1], kk = plan.km0[i] + k
                    let lo = max(s0, reach.lo), hi = min(s1, reach.hi)
                    if lo <= hi, kk < lo || kk > hi, s1 > s0 {
                        let kc = min(hi, max(lo, kk)), t = (kc - s0) / (s1 - s0)
                        let pt = CLLocationCoordinate2D(latitude: cs[j].latitude + (cs[j + 1].latitude - cs[j].latitude) * t,
                                                        longitude: cs[j].longitude + (cs[j + 1].longitude - cs[j].longitude) * t)
                        consider(LiveGeo.distM(p, pt), kc == s0 ? cum[j] : kc - plan.km0[i], reachOnly: true)
                    }
                }
            }
        }
        return (best, free)
    }

    /// The step's line was replaced (a walk rerouted): you are on the new one, at this snap, and the fixes counted off the way are
    /// forgotten.
    mutating func rebased(to snap: TripSnap, version: Int) {
        guard var t = track else { return }
        t.snap = snap
        t.version = version
        t.offCount = 0
        t.offAt = nil
        t.off = false
        t.backCount = 0
        track = t
        jump = nil
    }

    // MARK: A ride that has left without you

    /// The ride that has left where you board it without you, or nil. Not as soon as its time has passed: only once it was
    /// measured leaving, or, on the way there, after long enough that it is not just late.
    func missedRide(at t: TrackState, plan: TripPlan, ctx: TrackContext) -> Int? {
        if ctx.fixAgeMs > 20_000 { return nil }
        let st = plan.steps[t.i]
        guard let r = st.isRide ? st : plan.nextRide(after: t.i), let t0 = r.t0, ctx.now >= t0 + T.missedMeasured else { return nil }
        if st.index == r.index, t.kmIn > 0.1 { return nil } // moving along it: on board
        if ctx.rideGone(r.index) { return r.index }
        // (not measured: at its stop you are waiting for it; on the way, its vehicle placed by its times still about the stop)
        if st.index == r.index ? t.kmIn <= T.atStopKm : plan.lens[t.i] - t.kmIn <= T.atStopKm { return nil }
        if let v = ctx.vehicleKm(r.index), v <= 0.4 { return nil }
        return ctx.now >= t0 + (ctx.hasForecast(r.index) ? T.missedForecast : T.missedTimetable) ? r.index : nil
    }

    /// On board for sure: GPS has you well along a ride, after it has left, not off the route nor left behind.
    func boarded(_ t: TrackState, plan: TripPlan, now: Double) -> Bool {
        let st = plan.steps[t.i]
        return st.isRide && !t.off && t.missed == nil && !t.arrived && t.kmIn >= T.boardedKm && (st.t0.map { now >= $0 } ?? false)
    }

    // MARK: A fix

    /// Follows one fix. `p`: where the filter puts you; `acc`: how sure (m); `taken`: the fix behind it as the phone gave it, for
    /// what must not go by a position steadied between fixes (how coarse GPS is, "off the route", arriving for good); `version`:
    /// the plan's lines' version. Returns the new place on the trip, nil when the trip is not under way or GPS has nothing to say.
    mutating func update(_ p: CLLocationCoordinate2D, acc steadyAcc: Double, taken: LiveFix, fixAt fixTime: Double, plan: TripPlan,
                         version: Int, ctx: TrackContext) -> TrackState? {
        let now = ctx.now
        guard !plan.steps.isEmpty, plan.isLive(now: now) else { track = nil; return nil }
        let tp = plan.timeProgress(now: now)
        // where you were at the last fix (measured on today's lines), else where the timetable puts you
        let prev = track.flatMap { !$0.off && $0.version == version ? $0 : nil }
        let ref = prev?.km ?? tp.map { plan.km0[$0.i] + $0.kmIn } ?? 0
        let fresh = fixTime > fixAt
        let acc = min(max(steadyAcc, 10), 150)
        // From a place on the trip you can only have got so far since that fix (at the top speed of the step you were on or the
        // next ones: from the platform onto a train between two fixes)
        let vmax = prev.map { pr in plan.steps[pr.i..<min(plan.steps.count, pr.i + 3)].map(Self.topSpeed).max() ?? 7 } ?? 0
        let reach = prev.map { pr in Reach(lo: -.infinity, hi: pr.km + (fresh ? (vmax * max(0, fixTime - fixAt) / 1000 + 2 * acc + 100) / 1000 : 0)) }
        if reach == nil { jump = nil } // nothing to jump from (a trip just opened, or you were off it)
        // (coarse GPS: keeping on along the trip weighs more than which line a fix is nearest, from a place on it only)
        let rawAcc = taken.accuracy, poor = rawAcc > T.poorAcc
        let both = Self.snap(p, in: plan, ref: ref, now: now, reach: reach, weight: prev != nil ? Self.offWeight(steadyAcc) : 1)
        guard var s = both.best else { track = nil; return nil }
        // Somewhere else on the trip, much nearer the fix than the place within reach, is believed when three fixes in a row (each
        // taken later than the one before) agree on it: the line really does go on there (you got on a vehicle the timetable did
        // not expect, GPS was lost for a while), or you were put on the wrong pass of a line that passes the same place twice
        let free = both.free
        if reach != nil, let free, abs(free.km - s.km) > 0.2, free.d + max(25, acc / 2) < s.d {
            var n = 1
            if let j = jump {
                // (how far along the line you can have got since the fix before, km)
                let top: Double = Self.topSpeed(plan.steps[free.i])
                let gone: Double = top * max(0, fixTime - j.at) / 1000
                let along: Double = (gone + 2 * acc + 100) / 1000
                if fixTime == j.at { n = j.n } else if abs(free.km - j.km) <= along { n = j.n + 1 }
            }
            jump = (free.km, fixTime, n)
            if n >= 3 { s = free; jump = nil }
        } else { jump = nil }
        fixAt = fixTime
        func arrive(_ t: TripSnap) -> TrackState {
            var a = TrackState(snap: TripSnap(cost: t.cost, d: t.d, i: plan.steps.count - 1, kmIn: 0, km: plan.total), version: version)
            a.onRoute = true
            a.arrived = true
            return a
        }
        // Arrived for good: you stay arrived until another trip is opened
        if arrivedForGood { track = arrive(s); return track }
        // walks follow exact footpaths, so leaving one shows sooner than leaving a ride's line
        let here = plan.steps[s.i]
        let onFoot = !here.isRide && !here.approximate
        // (by the fix's own accuracy: the steadied position can look surer than the street it is in)
        let tolAcc = min(max(steadyAcc, rawAcc), 150)
        let tol = onFoot ? max(25, tolAcc) + 20 : max(35, tolAcc) + 30
        // A trip that starts somewhere else: you are not "off the route" before you have been on it
        let near = min(s.d, free?.d ?? .infinity)
        let onRoute = (track?.onRoute ?? false) || near <= tol
        if ctx.startsElsewhere && !onRoute { track = nil; return nil }
        // Off the route: two fixes in a row beyond the tolerance, so one stray fix doesn't count; on coarse GPS three, the first of
        // them `offPoorMs` old at least. Back on it: one fix near it, on coarse GPS two in a row.
        let was = track, wasOff = was?.off ?? false
        var offCount = near > tol ? (was?.offCount ?? 0) + (fresh ? 1 : 0) : 0
        let offAt: Double? = near > tol ? ((was?.offCount ?? 0) > 0 ? was?.offAt : nil) ?? fixTime : nil
        let backCount = wasOff && near <= tol ? (was!.backCount + (fresh ? 1 : 0)) : 0
        if wasOff && near <= tol && backCount < (poor ? 2 : 1) { offCount = was!.offCount } // (still off until that is sure)
        let offNow = poor ? offCount >= 3 && fixTime - (offAt ?? fixTime) >= T.offPoorMs : offCount >= 2
        // on another way to where the walk leads, the walk is rerouted from where you are: while that is being made sure of or asked
        // for, you are not told you are off the route
        let hold = onRoute && ctx.reroute(s, fresh, fixTime, tol)
        var t = TrackState(snap: s, version: version, offCount: offCount, offAt: offAt ?? (wasOff ? was?.offAt : nil), off: (offNow || (wasOff && offCount > 0)) && !hold,
                           backCount: backCount, onRoute: onRoute)
        track = t
        if t.off { return t }
        // Arrived: within 25 m of the trip's end along its line (a trip that ends on foot only past its last ride), or with the fix
        // itself at the end: within the GPS accuracy (counted as 20 to 40 m) of the destination, or of where the trip's line ends.
        // That one counts past the last ride, or from a minute before the last ride gets to its stop (live) on.
        let pastRides = plan.steps[s.i...].allSatisfy { !$0.isRide }
        let onFootLast = plan.steps.contains { !$0.isRide && $0.isFinal }
        let radius = min(0.04, max(0.02, rawAcc / 1000)) // km
        let there = (plan.destination.map { LiveGeo.distKm(taken.coordinate, $0) < radius } ?? false)
            || (plan.end.map { LiveGeo.distKm(taken.coordinate, $0) < max(0.025, radius) } ?? false)
        let lastRide = plan.steps.last(where: \.isRide)
        let pullingIn = here.index == lastRide?.index && plan.lens[s.i] - s.kmIn < 0.025
        let ridden = pastRides || (lastRide.flatMap { r in r.t1.map { now >= $0 || (now >= $0 - 60 && !pullingIn) } } ?? false)
        if ((pastRides || !onFootLast) && plan.total - s.km < 0.025) || (there && ridden) {
            var a = arrive(s)
            a.offCount = t.offCount
            a.onRoute = onRoute
            t = a
            // for good only on a fix that is itself there (not one that is only snapped onto the trip's end from far off: a stray fix)
            if there { arrivedForGood = true }
        }
        t.missed = t.arrived ? nil : missedRide(at: t, plan: plan, ctx: ctx)
        track = t
        return t
    }

    /// Your place on the trip after `fixAgeMs` without a fix on board: where the last fix put you, or once that is `rideStaleMs`
    /// old, where the vehicle is by its live times when that is further on (no further than the ride's end). Only shown (the bar, the
    /// live line, the dot), never taken as where GPS put you: it cannot tell boarding, getting off or arrival.
    func ridingPlace(_ t: TrackState, plan: TripPlan, ctx: TrackContext, shownBefore: Double? = nil) -> TripPlace {
        let here = TripPlace(i: t.i, kmIn: t.kmIn)
        guard ctx.fixAgeMs > T.rideStaleMs, boarded(t, plan: plan, now: ctx.now) else { return here }
        let st = plan.steps[t.i], len = plan.lens[t.i]
        let past = st.t1.map { ctx.now >= $0 } == true ? len : t.kmIn
        var km = min(max(ctx.vehicleKm(t.i) ?? past, past), len)
        if let shownBefore { km = max(km, shownBefore) }
        return km > t.kmIn ? TripPlace(i: t.i, kmIn: km) : here
    }
}
