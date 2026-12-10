import CoreLocation
import Foundation

// A walk rerouted from where you are (src/app/walk-reroute.ts, docs/walking-routes.md "Leaving the walk's way"). Following a
// journey by GPS on a walk (to the first stop, a change, to the destination): when you leave the walk's way for another way that
// leads to the same place, the engine is asked for the walk again from where you are (`PlanWalk`), and the walk is drawn and timed
// along that, as a navigation app reroutes. GPS noise does not do it: only fixes clearly off the way, several in a row and some
// seconds apart; on coarser GPS (`coarseAcc` to `maxAcc`) more of them, over longer, moving on and keeping away from the way. The
// engine decides whether you are on a way at all: a walk from you that starts with a guess, or that it finds no way for, is not
// taken, and you are off the route as before; no answer leaves the walk as it was. This is the pure part that decides.

nonisolated enum WalkRerouteTuning {
    /// GPS worse than this (m, the accuracy the phone gives) cannot tell a street beside the way from the way: nothing is rerouted.
    /// From `coarseAcc` on, it takes more to be sure.
    static let maxAcc = 60.0
    static let coarseAcc = 30.0
    /// Further off the walk's way than this (m) counts as off it; within `clearTol` you are back on it; between the two, neither (a
    /// fix wavering about one line does not start and stop it). Below the off-route tolerance (45 m and up).
    static func enterTol(_ acc: Double) -> Double { max(20, acc) + 12 }
    static func clearTol(_ acc: Double) -> Double { max(15, acc) }
    /// Fixes off the way in a row that are believed: two at least 2 s apart beyond the off-route tolerance, else three over at least
    /// 3 s that have moved 10 m; a gap of more than 10 s between two of them starts the count again.
    static let normal = Confirm(farN: 2, farMs: 2000, n: 3, ms: 3000, movedM: 10, movedAcc: 0, gapMs: 10_000, backM: 0)
    /// …on coarse GPS: three beyond the off-route tolerance over 5 s, else five over 8 s that have moved 25 m (or 60 % of the accuracy,
    /// if more) and kept as far from the way as the first of them; a gap of more than 15 s starts again.
    static let coarse = Confirm(farN: 3, farMs: 5000, n: 5, ms: 8000, movedM: 25, movedAcc: 0.6, gapMs: 15_000, backM: 5)
    /// "Off the route" is held back while a reroute is being made sure of (at most this long from the first fix off the way), or while
    /// one is being asked for (at most `flightMs`).
    static let holdMs = 15_000.0, flightMs = 10_000.0
    /// How long before the walk is asked for again (ms): after a reroute was taken; after the engine found you on no way (sooner once
    /// you have gone 30 m on from there, 5 s on); after it did not answer.
    static let waitTaken = 10_000.0, waitRefused = 20_000.0, waitDown = 30_000.0, movedMs = 5000.0, movedM = 30.0
    /// Not within this (m) of the walk's end, along it or as the crow flies: there is nothing left to reroute.
    static let endM = 30.0

    struct Confirm: Sendable {
        var farN: Int, farMs: Double, n: Int, ms: Double, movedM: Double, movedAcc: Double, gapMs: Double, backM: Double
    }
}

nonisolated struct WalkReroute: Sendable {
    typealias T = WalkRerouteTuning

    /// A run of fixes off the walk's way, for one step; `farN`: the last of them in a row beyond the off-route tolerance, the first of
    /// those at `farAt`; `fromKm`: where you left it, km into the step's line.
    struct Candidate: Sendable {
        var step: Int
        var version: Int
        var n = 0
        var firstAt: Double
        var firstLL: CLLocationCoordinate2D
        var firstD: Double
        var lastAt: Double
        var farN = 0
        var farAt: Double
        var fromKm: Double
    }

    enum Wait: Sendable { case none, taken, refused, down }
    enum Eligible: Sendable { case yes, coarse, no }

    private(set) var cand: Candidate?
    private var lastOn: (step: Int, km: Double, at: Double, version: Int)?
    /// When (ms, by the clock) the first fix off the way of this time off it came; 0: on it.
    private var offSince = 0.0
    private(set) var flight: (step: Int, at: Double, from: CLLocationCoordinate2D, fromKm: Double, version: Int)?
    private var waitUntil = 0.0
    private var waitFor = Wait.none
    private var refusedAt: (ll: CLLocationCoordinate2D, at: Double)?

    init() {}

    mutating func reset() { self = WalkReroute() }

    /// What one fix on a foot step is made of.
    struct Input {
        var step: Int
        var version: Int
        /// This fix: where, how accurate (as the phone gives it), when (ms), whether it is one not counted before.
        var p: CLLocationCoordinate2D
        var acc: Double
        var fixAt: Double
        var fresh: Bool
        var nowMs: Double
        /// Metres off the walk's way and km along it (the line as the step has it).
        var nearD: Double
        var nearKm: Double
        /// The off-route tolerance at this fix.
        var tol: Double
        var eligible: Eligible
        /// The tracker already says "off the route".
        var offAlready: Bool
    }

    struct Outcome {
        /// "Off the route" is held back for now (a reroute is being made sure of, or asked for).
        var hold = false
        /// Ask for the walk from here.
        var ask: Candidate?
    }

    /// A fix followed on a foot step. Watches for you leaving a walk's way and says when to ask for the walk from where you are.
    mutating func noteFix(_ x: Input) -> Outcome {
        if x.eligible == .coarse { return Outcome(hold: holding(x)) } // (one fix too coarse to tell: what was being made sure of stays)
        if x.eligible == .no { cand = nil; offSince = 0; return Outcome(hold: holding(x)) }
        let coarse = x.acc > T.coarseAcc, C = coarse ? T.coarse : T.normal
        if x.nearD <= T.clearTol(x.acc) {
            // back on the way: an answer still on its way for where you were off it is not wanted any more
            lastOn = (x.step, x.nearKm, x.fixAt, x.version)
            cand = nil
            offSince = 0
            flight = nil
            return Outcome(hold: holding(x))
        }
        if x.nearD <= T.enterTol(x.acc) || !x.fresh { return Outcome(hold: holding(x)) }
        if offSince == 0 { offSince = x.nowMs }
        var c = cand
        if c == nil || c!.step != x.step || c!.version != x.version || x.fixAt - c!.lastAt > C.gapMs {
            // where you left the way: the last fix on it (a minute ago at most, not ahead of here), else across from here
            let on = lastOn
            let fromKm = on.flatMap { $0.step == x.step && $0.version == x.version && x.fixAt - $0.at < 60_000 && $0.km <= x.nearKm ? $0.km : nil } ?? x.nearKm
            c = Candidate(step: x.step, version: x.version, firstAt: x.fixAt, firstLL: x.p, firstD: x.nearD, lastAt: x.fixAt, farAt: x.fixAt, fromKm: fromKm)
        }
        c!.n += 1
        c!.lastAt = x.fixAt
        if x.nearD > x.tol { if c!.farN == 0 { c!.farAt = x.fixAt }; c!.farN += 1 } else { c!.farN = 0 }
        cand = c
        let movedM = coarse ? max(C.movedM, C.movedAcc * x.acc) : C.movedM
        let cc = c!
        let sure = (cc.farN >= C.farN && x.fixAt - cc.farAt >= C.farMs)
            || (cc.n >= C.n && x.fixAt - cc.firstAt >= C.ms && LiveGeo.distM(cc.firstLL, x.p) >= movedM && (!coarse || x.nearD >= cc.firstD - C.backM))
        var out = Outcome()
        if sure, mayAsk(x) {
            flight = (x.step, x.nowMs, x.p, cc.fromKm, x.version)
            cand = nil
            out.ask = cc
        }
        out.hold = holding(x)
        return out
    }

    // Whether "Off the route" waits, on this step: while a request for it is on its way, or while fixes off its way are being made sure
    // of and a request could follow (not while the engine has just found you on no way, or not answered). Once said, it is not taken
    // back for a retry.
    private func holding(_ x: Input) -> Bool {
        if x.offAlready { return false }
        if let f = flight { return f.step == x.step && x.nowMs - f.at < T.flightMs }
        guard let c = cand, c.step == x.step, offSince != 0, x.nowMs - offSince < T.holdMs else { return false }
        return waitFor == .taken || x.nowMs >= waitUntil || movedOn(x)
    }

    private func movedOn(_ x: Input) -> Bool {
        waitFor == .refused && refusedAt.map { x.nowMs - $0.at >= T.movedMs && LiveGeo.distM($0.ll, x.p) >= T.movedM } == true
    }

    private func mayAsk(_ x: Input) -> Bool { flight == nil && (x.nowMs >= waitUntil || movedOn(x)) }

    // MARK: Answers

    /// The walk from here was taken: the reroute is on.
    mutating func taken(nowMs: Double, fixAt: Double, step: Int, kmIn: Double, version: Int) {
        flight = nil
        lastOn = (step, kmIn, fixAt, version)
        waitUntil = nowMs + T.waitTaken
        waitFor = .taken
        refusedAt = nil
        offSince = 0
    }

    /// The engine found you on no way (or the answer was not taken): not asked again for a while.
    mutating func refused(at p: CLLocationCoordinate2D, nowMs: Double) {
        flight = nil
        waitUntil = nowMs + T.waitRefused
        waitFor = .refused
        refusedAt = (p, nowMs)
    }

    /// No answer (the engine down).
    mutating func failed(nowMs: Double) {
        flight = nil
        waitUntil = nowMs + T.waitDown
        waitFor = .down
    }

    /// The answer came when it was no longer wanted (you moved on, GPS got worse): nothing is taken, nothing waits.
    mutating func dropped() { flight = nil }

    // MARK: Is it a way you can be on

    /// Is a walk from where you are worth taking? The engine decides whether you are on a way at all: one that starts with a guess (a
    /// straight line of over 20 m onto its network) or that it finds no way for is not taken.
    static func routeIsTaken(approximate: Bool, approxStart: UInt32?) -> Bool { !approximate && (approxStart ?? 0) == 0 }

    /// A walk that may be rerouted, with you where you are on it: not a straight line, GPS recent, you have not arrived or missed the
    /// next ride, and are not about at its end; `.coarse`: all that, but this fix is too coarse to tell.
    static func eligible(step: TripStep, kmIn: Double, len: Double, p: CLLocationCoordinate2D, acc: Double, fixAgeMs: Double,
                         arrivedOrMissed: Bool) -> Eligible {
        if arrivedOrMissed || fixAgeMs > 20_000 || step.isRide || step.line.points.count < 2 || step.approximate { return .no }
        guard let end = step.line.points.last, (len - kmIn) * 1000 > T.endM, LiveGeo.distM(p, end) > T.endM else { return .no }
        return acc > 0 && acc <= T.maxAcc ? .yes : .coarse
    }
}
