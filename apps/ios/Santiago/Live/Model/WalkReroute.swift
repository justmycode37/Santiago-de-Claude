import CoreLocation
import Foundation

/// The follower owns the state of the on-device rules. A reset also invalidates requests from its previous run.
nonisolated struct WalkReroute: Sendable {
    private var state: String?
    private(set) var run = 0

    struct Fix: Encodable {
        var at: Double, fresh: Bool, p: [Double], acc: Double, under: Bool
        var d: Double, km: Double, tol: Double, endM: Double, off: Bool
    }

    struct Reply: Encodable {
        var id: Int, result: String
        var at: Double?, acc: Double?, d: Double?, km: Double?
    }

    private struct Question<Event: Encodable>: Encodable {
        var state: String?, step: Int, version: Int, now: Double, event: [String: Event]
    }

    struct Decision: Decodable {
        var state: String, hold: Bool, id: Int, fromKm: Double?, take: Bool
    }

    mutating func reset() {
        if state != nil { run += 1 }
        state = nil
    }

    mutating func decide<Event: Encodable>(_ event: [String: Event], step: Int, version: Int,
                                           now: Double) -> Decision?
    {
        let q = Question(state: state, step: step, version: version, now: now * 1000, event: event)
        guard let decision = Rules.ask("guidance", q, as: Decision.self) else {
            reset()
            return nil
        }
        state = decision.state
        return decision
    }
}

/// The walk to ask the engine for, from where the traveller is.
nonisolated struct WalkAsk: Sendable {
    var step: Int
    var run: Int, id: Int
    /// A newer station match supersedes a proposed path even after the match expires.
    var stationAt: Double?
    /// Where they were, and how far into the step's line they had left its way.
    var from: CLLocationCoordinate2D
    var fromKm: Double
    var request: Kante_V1_WalkRequest
}

nonisolated extension TripFollower {
    func walkedKm(_ i: Int) -> Double {
        (walked[i] ?? []).reduce(0) { $0 + $1.lengthKm }
    }
    private var rawAccuracy: Double { max(taken?.accuracy ?? accuracy, accuracy) }

    /// A fix on or near a walk: keeps its time of arrival, and watches for the traveller leaving its way. Whether "Off the route" waits.
    mutating func noteWalk(_ s: TripSnap, fresh: Bool, tol: Double, now: Double, ask: inout WalkAsk?) -> Bool {
        let st = trip.steps[s.i]
        guard let p = position, st.isFoot else { reroute.reset(); return false }
        let leftM = max(0, layout.lens[s.i] - s.kmIn) * 1000
        if fresh {
            if let r = st.reroute { trip.steps[s.i].reroute!.eta = fixAt / 1000 + leftM * r.sPerM }
            noteThere(s.i, leftM: leftM, at: fixAt / 1000)
            if st.reroute != nil { trip.applyLiveTimes(at: s.place, now: now) }
        }
        // A temporary station match shields this walk from GPS. Replacing the walk resets the rules in stationWay.
        if isStationMatched(s.i, now: now) { return true }
        let line = st.lines.flatMap { $0 }
        guard !s.guess, track?.arrived != true, track?.missed == nil, !arrivedForGood, st.routed,
              let parts = st.parts, !parts.approximate, let end = line.last,
              let near = LiveGeo.project(p, onto: line, LiveGeo.cumKm(line))
        else { reroute.reset(); return false }
        let levels = parts.levels
        let under = st.lines.count == 1 && levels.count == line.count && levels.count > 1 &&
            min(levels[near.i] ?? 0, levels[near.i + 1] ?? 0) < 0
        let fix = WalkReroute.Fix(
            at: fixAt, fresh: fresh, p: [p.longitude, p.latitude], acc: rawAccuracy, under: under,
            d: near.d, km: walkedKm(s.i) + near.km, tol: tol, endM: min(leftM, LiveGeo.distM(p, end)),
            off: track?.off ?? false
        )
        guard let out = reroute.decide(["fix": fix], step: s.i, version: version, now: now) else { return false }
        if let fromKm = out.fromKm {
            guard var r = trip.walkRequest(s.i, options: options.plan) else { reroute.reset(); return false }
            r.from = .init()
            r.from.pos = Kante_V1_Coord(p)
            if let deg = course.walkCourse(fixAt: fixAt) { r.from.heading = Float(deg.rounded()) }
            rerouteLimit(&r, st, now: now)
            ask = WalkAsk(step: s.i, run: reroute.run, id: out.id, stationAt: stationMatch?.at,
                          from: p, fromKm: fromKm, request: r)
        }
        return out.hold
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
        let i = ask.step
        guard ask.run == reroute.run else { return false }
        var reply = WalkReroute.Reply(id: ask.id, result: "drop")
        guard trip.steps.indices.contains(i), !arrivedForGood,
              track.map({ $0.i == i && !$0.arrived && $0.missed == nil }) ?? true
        else {
            _ = reroute.decide(["reply": reply], step: i, version: version, now: now)
            return false
        }
        guard var w, !w.approximate, let parts = WalkParts(w), !parts.approximate, (parts.approxTo ?? 0) == 0 else {
            reply.result = w != nil || refused ? "refused" : "down"
            _ = reroute.decide(["reply": reply], step: i, version: version, now: now)
            return false
        }
        guard let t = track, let here = position, stationMatch?.step != i || stationMatch?.at == ask.stationAt,
              let near = LiveGeo.project(here, onto: parts.coordinates, LiveGeo.cumKm(parts.coordinates))
        else {
            _ = reroute.decide(["reply": reply], step: i, version: version, now: now)
            return false
        }
        let line = parts.coordinates
        let st = trip.steps[i]
        var behind = walkedPieces(i, upTo: ask.fromKm)
        if let left = behind.last?.coordinates.last ?? st.lines.first?.first,
           LiveGeo.distKm(left, line[0]) > 0.001
        { behind.append(WalkedPiece(
            coordinates: [left, line[0]],
            guess: true
        )) }
        behind = WalkedPiece.withoutLoops(behind)
        let kmIn = behind.reduce(near.km) { $0 + $1.lengthKm }
        reply = WalkReroute.Reply(id: ask.id, result: "way", at: fixAt, acc: rawAccuracy, d: near.d, km: kmIn)
        guard reroute.decide(["reply": reply], step: i, version: version, now: now)?.take == true else { return false }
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
        track!.snap = TripSnap(cost: t.snap.cost, d: near.d, i: i, kmIn: kmIn, km: layout.km0[i] + kmIn)
        (track!.version, track!.offCount, track!.off, track!.aside) = (version, 0, false, 0)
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
                let n = LiveGeo.segAt(cum, left)
                out.append(WalkedPiece(
                    coordinates: p.coordinates[..<n] + [at],
                    levels: p.levels.count == p.coordinates.count ? p.levels[..<n] + [p.levels[max(0, n - 1)]] : [],
                    guess: p.guess
                ))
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
