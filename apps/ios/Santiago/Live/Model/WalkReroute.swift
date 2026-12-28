import CoreLocation
import Foundation

// A walk rerouted from where you are (apps/web/src/app/walk-reroute.ts, docs/walking-routes.md "Leaving the walk's way"). Following a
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
    /// …and where the walk is below ground, no fix worse than this can: there GPS is often tens of metres off, and a walk from it would start on the street.
    static let underAcc = 15.0
    /// Further off the walk's way than this (m) counts as off it; within `clearTol` you are back on it; between the two, neither (a
    /// fix wavering about one line does not start and stop it). Below the off-route tolerance (45 m and up).
    static func enterTol(_ acc: Double) -> Double {
        max(20, acc) + 12
    }
    static func clearTol(_ acc: Double) -> Double {
        max(15, acc)
    }
    /// Fixes off the way in a row that are believed: two at least 2 s apart beyond the off-route tolerance, else three over at least
    /// 3 s that have moved 10 m; a gap of more than 10 s between two of them starts the count again.
    static let normal = Confirm(farN: 2, farMs: 2000, n: 3, ms: 3000, movedM: 10, movedAcc: 0, gapMs: 10_000, backM: 0)
    /// …on coarse GPS: three beyond the off-route tolerance over 5 s, else five over 8 s that have moved 25 m (or 60 % of the accuracy,
    /// if more) and kept as far from the way as the first of them; a gap of more than 15 s starts again.
    static let coarse = Confirm(
        farN: 3,
        farMs: 5000,
        n: 5,
        ms: 8000,
        movedM: 25,
        movedAcc: 0.6,
        gapMs: 15_000,
        backM: 5
    )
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

    mutating func reset() {
        self = WalkReroute()
    }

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
        if x
            .eligible ==
            .coarse
        {
            return Outcome(hold: holding(x))
        } // (one fix too coarse to tell: what was being made sure of stays)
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
            let fromKm = on
                .flatMap {
                    $0.step == x.step && $0.version == x.version && x.fixAt - $0.at < 60_000 && $0.km <= x.nearKm ? $0
                        .km : nil
                } ?? x.nearKm
            c = Candidate(
                step: x.step,
                version: x.version,
                firstAt: x.fixAt,
                firstLL: x.p,
                firstD: x.nearD,
                lastAt: x.fixAt,
                farAt: x.fixAt,
                fromKm: fromKm
            )
        }
        c!.n += 1
        c!.lastAt = x.fixAt
        if x.nearD > x.tol { if c!.farN == 0 { c!.farAt = x.fixAt }; c!.farN += 1 } else { c!.farN = 0 }
        cand = c
        let movedM = coarse ? max(C.movedM, C.movedAcc * x.acc) : C.movedM
        let cc = c!
        let sure = (cc.farN >= C.farN && x.fixAt - cc.farAt >= C.farMs)
            ||
            (cc.n >= C.n && x.fixAt - cc.firstAt >= C.ms && LiveGeo
                .distM(cc.firstLL, x.p) >= movedM && (!coarse || x.nearD >= cc.firstD - C.backM))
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
        waitFor == .refused && refusedAt
            .map { x.nowMs - $0.at >= T.movedMs && LiveGeo.distM($0.ll, x.p) >= T.movedM } == true
    }

    private func mayAsk(_ x: Input) -> Bool {
        flight == nil && (x.nowMs >= waitUntil || movedOn(x))
    }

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
    mutating func dropped() {
        flight = nil
    }
}

/// The walk to ask the engine for, from where the traveller is.
nonisolated struct WalkAsk: Sendable {
    var step: Int
    var version: Int
    /// Where they were, and how far into the step's line they had left its way.
    var from: CLLocationCoordinate2D
    var fromKm: Double
    var request: Kante_V1_WalkRequest
}

nonisolated extension TripFollower {
    private typealias R = WalkRerouteTuning

    func walkedKm(_ i: Int) -> Double {
        (walked[i] ?? []).reduce(0) { $0 + $1.lengthKm }
    }
    private var rawAccuracy: Double { max(taken?.accuracy ?? accuracy, accuracy) }

    /// A fix on or near a walk: keeps its time of arrival, and watches for the traveller leaving its way. Whether "Off the route" waits.
    mutating func noteWalk(_ s: TripSnap, fresh: Bool, tol: Double, now: Double, ask: inout WalkAsk?) -> Bool {
        let st = trip.steps[s.i], nowMs = now * 1000
        guard let p = position, st.isFoot else { return false }
        let leftM = max(0, layout.lens[s.i] - s.kmIn) * 1000
        if fresh {
            if let r = st.reroute { trip.steps[s.i].reroute!.eta = fixAt / 1000 + leftM * r.sPerM }
            noteThere(s.i, leftM: leftM, at: fixAt / 1000)
            if st.reroute != nil { trip.applyLiveTimes(at: s.place, now: now) }
        }
        if isStationMatched(s.i, now: now) { return true }
        let line = st.lines.flatMap { $0 }, done = walkedKm(s.i), near = LiveGeo.project(
            p,
            onto: line,
            LiveGeo.cumKm(line)
        ) ?? (0, .infinity, 0)
        var eligible = WalkReroute.Eligible.no
        if !s.guess, track?.arrived != true, track?.missed == nil, !arrivedForGood, fixAge(now: now) <= 20_000,
           let end = line.last, st.routed, st.parts?.approximate == false,
           leftM > R.endM, LiveGeo.distKm(p, end) * 1000 > R.endM
        {
            eligible = rawAccuracy > 0 && rawAccuracy <= (Self.isUnder(st, at: near.km) ? R.underAcc : R.maxAcc) ?
                .yes :
                .coarse
        }
        let out = reroute.noteFix(.init(
            step: s.i,
            version: version,
            p: p,
            acc: rawAccuracy,
            fixAt: fixAt,
            fresh: fresh,
            nowMs: nowMs,
            nearD: near.d,
            nearKm: done + near.km,
            tol: tol,
            eligible: eligible,
            offAlready: track?.off ?? false
        ))
        if let c = out.ask { ask = walkAsk(c, from: p, now: now) }
        return out.hold
    }

    /// Whether walk `st` is below ground so far along its line.
    private static func isUnder(_ st: JourneyStep, at km: Double) -> Bool {
        guard let p = st.parts, st.lines.count == 1, p.levels.count == p.coordinates.count,
              p.levels.count > 1 else { return false }
        let n = LiveGeo.segAt(LiveGeo.cumKm(p.coordinates), km)
        return min(p.levels[n - 1] ?? 0, p.levels[n] ?? 0) < 0
    }

    private func walkAsk(_ c: WalkReroute.Candidate, from p: CLLocationCoordinate2D, now: Double) -> WalkAsk? {
        guard var r = trip.walkRequest(c.step, options: options.plan) else { return nil }
        let st = trip.steps[c.step]
        r.from = .init()
        r.from.pos = Kante_V1_Coord(p)
        if let deg = course.walkCourse(fixAt: fixAt) { r.from.heading = Float(deg.rounded()) }
        rerouteLimit(&r, st, now: now)
        return WalkAsk(step: c.step, version: version, from: p, fromKm: c.fromKm, request: r)
    }
    /// A walk from where the traveller is: from now, and within the time until the ride leaves.
    func rerouteLimit(_ r: inout Kante_V1_WalkRequest, _ st: JourneyStep, now: Double) {
        r.time = UInt32(max(0, now))
        r.clearLimitS()
        if st.kind == .change || !st.isFinal, let n = st.nextRide, let dep = trip.rides[n].from.live(arrival: false) {
            r.limitS = Float(max(0, (dep - now - (st.kind == .change ? Double(options.extraMin * 60) : 0)).rounded()))
        }
    }

    /// The engine's answer to `ask`; `refused`: it found no way (else it could not be reached). True when the walk was taken.
    @discardableResult
    mutating func answered(_ ask: WalkAsk, walk w: Kante_V1_Walk?, refused: Bool = false, now: Double) -> Bool {
        let nowMs = now * 1000, i = ask.step
        guard let f = reroute.flight, f.step == i, f.version == ask.version,
              f.from.isSame(as: ask.from) else { return false }
        guard var w else {
            if refused { reroute.refused(at: ask.from, nowMs: nowMs) } else { reroute.failed(nowMs: nowMs) }
            return false
        }
        guard version == ask.version, let t = track, t.i == i, !t.arrived, t.missed == nil, !arrivedForGood,
              fixAge(now: now) < 20_000, let here = position,
              // (the station has found them on its ways meanwhile)
              !isStationMatched(i, now: now),
              rawAccuracy > 0, rawAccuracy <= R.maxAcc else { reroute.dropped(); return false }
        // (a walk that begins with a guess: the engine does not have them on a way)
        guard !w.approximate, let parts = WalkParts(w), !parts.approximate,
              (parts.approxTo ?? 0) == 0
        else { reroute.refused(
            at: ask.from,
            nowMs: nowMs
        ); return false }
        let line = parts.coordinates, near = LiveGeo.project(here, onto: line, LiveGeo.cumKm(line))!
        guard near.d <= R.enterTol(rawAccuracy) else { reroute.dropped(); return false }

        let st = trip.steps[i]
        var behind = walkedPieces(i, upTo: ask.fromKm)
        if let left = behind.last?.coordinates.last ?? st.lines.first?.first,
           LiveGeo.distKm(left, line[0]) > 0.001
        { behind.append(WalkedPiece(
            coordinates: [left, line[0]],
            guess: true
        )) }
        walked[i] = behind
        if !w.to.hasQuay, let old = st.walks.last?.to, old.hasQuay { w.to = old }
        (trip.steps[i].lines, trip.steps[i].walks, trip.steps[i].parts, trip.steps[i].routed) = (
            [line],
            [w],
            parts,
            true
        )
        (trip.steps[i].isStations, trip.steps[i].notice, trip.steps[i].stationExit, trip.steps[i].stationFromKm) = (
            false,
            nil,
            nil,
            0
        )
        relaid()
        let kmIn = walkedKm(i) + near.km
        track!.snap = TripSnap(cost: t.snap.cost, d: near.d, i: i, kmIn: kmIn, km: layout.km0[i] + kmIn)
        (track!.version, track!.offCount, track!.off, track!.aside) = (version, 0, false, 0)
        reroute.taken(nowMs: nowMs, fixAt: fixAt, step: i, kmIn: kmIn, version: version)
        rerouteTimes(i, onKm: near.km, now: now)
        return true
    }

    /// The walk's line up to `km`: what is behind the traveller.
    func walkedPieces(_ i: Int, upTo km: Double) -> [WalkedPiece] {
        var out = walked[i] ?? [], left = km - walkedKm(i)
        for p in TripLayout.pieces(trip.steps[i]) where left > 0 {
            let len = p.lengthKm
            if len <= left { out.append(p) } else {
                let cum = LiveGeo.cumKm(p.coordinates), at = LiveGeo.pointAt(p.coordinates, cum, km: left)
                out.append(WalkedPiece(coordinates: p.coordinates[..<LiveGeo.segAt(cum, left)] + [at], guess: p.guess))
            }
            left -= len
        }
        return out
    }

    /// The times of a walk that goes on from where the traveller left its way: they get there at the walk's own pace from where they are.
    mutating func rerouteTimes(_ i: Int, onKm: Double? = nil, now: Double) {
        let st = trip.steps[i], line = st.lines.flatMap { $0 }, cum = LiveGeo.cumKm(line), km = cum.last ?? 0,
            pace = max(
                0.1,
                options.paceMps
            )
        let metres = st.parts?.metres.map(Double.init) ?? km * 1000,
            s = st.routed ? st.parts?.walkS ?? km * 1000 / pace : km * 1000 * 1.35 / pace
        let t = track, onIt = t?.i == i && position != nil
        let on = onKm ?? (onIt ? LiveGeo.project(position!, onto: line, cum)?.km ?? 0 : 0)
        let sPerM = s / max(1, km * 1000), at = fixAge(now: now) < 20_000 ? fixAt / 1000 : now,
            past = t.map { $0.i > i } == true && st.reroute != nil
        let leftM = max(0, km - on) * 1000, doneM = walkedKm(i) * 1000
        trip.steps[i].reroute = .init(eta: past ? st.reroute!.eta : at + leftM * sPerM, sPerM: sPerM)
        if !past { noteThere(i, leftM: onIt ? leftM : .infinity, at: at) }
        let walkS = (doneM / pace + s).rounded(), shown = doneM + metres >= 10 ? max(30, walkS) : walkS
        (trip.steps[i].walkS, trip.steps[i].minutes, trip.steps[i].estimated) = (
            walkS,
            Int((shown / 60).rounded()),
            !st.routed
        )
        trip.applyLiveTimes(at: t?.snap.place, now: now)
    }

    /// They are at the walk's end: since when.
    private mutating func noteThere(_ i: Int, leftM: Double, at: Double) {
        let st = trip.steps[i]
        guard let end = st.footEnd, trip.gotAt(st) == nil, let p = position, LiveGeo.distKm(p, end) * 1000 < 30,
              leftM < 90 else { return }
        trip.steps[i].got = .init(at: min(at, max(st.t1 ?? at, st.seen ?? -.infinity)), coordinate: end)
    }

    /// A walk routed again because a platform moved (nil: no answer, its straight line).
    mutating func rewalked(_ answers: [(step: Int, walk: Kante_V1_Walk?)], watch: inout WalkWatch, now: Double) {
        let answers = answers.filter { trip.steps.indices.contains($0.step) && trip.steps[$0.step].kind != .ride }
        for a in answers { watch.answered(a.step, a.walk, in: &trip, speed: options.paceMps) }
        relaid()
        for a in answers where trip.steps[a.step].reroute != nil { rerouteTimes(a.step, now: now) }
        if answers.contains(where: { $0.walk != nil }) || hasRideAhead(now: now) { trip.applyLiveTimes(
            at: track?.snap.place,
            now: now
        ) }
    }
    /// What the 3D station's model is asked for walk `i`, as it is now; nil: none is, or the walk is one from where they are.
    func stationAsk(_ i: Int, prefs: (_ day: String?) -> StationRouter.Prefs) -> StationAsk? {
        JourneyStations(trip, startIsChosen: startsElsewhere, destination: destination).ask(
            forStep: i,
            options: options.plan,
            prefs: prefs
        )
    }
    /// The stations' own ways for walks of the trip (`refineStep` of apps/web/src/app/routing.ts): found only after the start, or anew for a platform
    /// that has moved. A walk that is another one since it was asked for keeps what it has. Returns those that took theirs.
    @discardableResult
    mutating func took(
        _ ways: [(step: Int, ask: StationAsk, way: StationWay)],
        prefs: (_ day: String?) -> StationRouter.Prefs,
        watch: inout WalkWatch,
        now: Double
    ) -> Set<Int> {
        let still = ways.filter { stationAsk($0.step, prefs: prefs) == $0.ask }
        guard !still.isEmpty else { return [] }
        for w in still { trip.takeStationWay(w.way, for: w.step, speed: options.paceMps) }
        relaid()
        trip.applyLiveTimes(at: track?.snap.place, now: now)
        for w in still { watch.took(w.step, in: trip) }
        return Set(still.map(\.step))
    }
    /// Walk `i` is still the one it was in `before`: an answer asked for then is for it.
    func isSameWalk(_ i: Int, as before: TripFollower) -> Bool {
        guard trip.steps.indices.contains(i), before.trip.steps.indices.contains(i) else { return false }
        let a = trip.steps[i], b = before.trip.steps[i]
        return (a.reroute == nil) == (b.reroute == nil) && a.isStations == b.isStations
            && a.lines.elementsEqual(b.lines) { $0.count == $1.count && zip($0, $1).allSatisfy { $0.isSame(as: $1) } }
    }
    /// The requests for the walks that a moved platform or a change of the times makes different.
    func walkRequests(_ due: [Int], now: Double) -> [(step: Int, request: Kante_V1_WalkRequest)] {
        due.compactMap { i in
            guard var r = trip.walkRequest(i, options: options.plan) else { return nil }
            if trip.steps[i].reroute != nil { rerouteLimit(&r, trip.steps[i], now: now) }
            return (i, r)
        }
    }
}
