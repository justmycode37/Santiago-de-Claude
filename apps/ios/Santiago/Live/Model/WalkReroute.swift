import CoreLocation
import Foundation

/// The follower owns the state of the on-device rules. A reset also invalidates requests from its previous run.
nonisolated struct WalkReroute: Sendable {
    var state: String?
    private(set) var run = 0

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
        guard let decision = Rules.ask(.guidance, q, as: Decision.self) else {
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

    /// The shared follower has already requested a walk and chosen the split point.
    mutating func walkRequest(_ decision: WalkReroute.Decision?, step: Int?, now: Double) -> WalkAsk? {
        guard let decision else {
            if step != nil { reroute.reset() }
            return nil
        }
        reroute.state = decision.state
        guard let km = decision.fromKm, let i = step, let p = position else { return nil }
        guard var r = trip.walkRequest(i, options: options.plan) else { reroute.reset(); return nil }
        r.from = .init()
        r.from.pos = Kante_V1_Coord(p)
        if let deg = course.walkCourse(fixAt: fixAt) { r.from.heading = Float(deg.rounded()) }
        guard rerouteLimit(&r, trip.steps[i], now: now) else { reroute.reset(); return nil }
        return WalkAsk(step: i, run: reroute.run, id: decision.id, stationAt: stationMatch?.at,
                       from: p, fromKm: km, request: r)
    }

    private struct Window: Encodable {
        var nowS: Double, departureS: Double?, change: Bool, finalWalk: Bool, marginS: Double
    }
    private struct Budget: Decodable { var time: UInt32, limitS: Float? }

    /// A walk from where the traveller is, with the time remaining before boarding.
    private func rerouteLimit(_ r: inout Kante_V1_WalkRequest, _ st: JourneyStep, now: Double) -> Bool {
        let q = Window(nowS: now, departureS: st.nextRide.flatMap { trip.rides[$0].from.live(arrival: false) },
                       change: st.kind == .change, finalWalk: st.isFinal, marginS: Double(options.extraMin * 60))
        guard let budget = Rules.ask(.ways, ["reroute": q], as: Budget.self) else { return false }
        r.time = budget.time
        r.clearLimitS()
        if let limit = budget.limitS { r.limitS = limit }
        return true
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
        reanchor()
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

    private struct Piece: Encodable { var km: Double, metres: Double?, seconds: Double?, straight: Bool }
    private struct Walk: Encodable {
        var pieces: [Piece], pace: Double, doneKm: Double, onKm: Double, now: Double, fixAt: Double?, pastEta: Double?
    }
    private struct Times: Decodable {
        var eta: Double, sPerM: Double, walkS: Double, minutes: Int, leftM: Double, at: Double
    }

    /// The new line supplies the pace. Already walked pieces still count in the total time.
    mutating func rerouteTimes(_ i: Int, onKm: Double? = nil, now: Double) {
        let st = trip.steps[i], line = st.lines.flatMap { $0 }, cum = LiveGeo.cumKm(line)
        let t = track, onIt = t?.i == i && position != nil
        let on = onKm ?? (onIt ? LiveGeo.project(position!, onto: line, cum)?.km ?? 0 : 0)
        let piece = Piece(km: cum.last ?? 0, metres: st.parts?.metres.map(Double.init),
                          seconds: st.routed ? st.parts?.walkS : nil, straight: !st.routed)
        let pastEta = t.map { $0.i > i } == true ? st.reroute.map { $0.eta * 1000 } : nil
        let q = Walk(pieces: [piece], pace: options.paceMps, doneKm: walkedKm(i), onKm: on, now: now * 1000,
                     fixAt: taken == nil ? nil : fixAt, pastEta: pastEta)
        guard let times = Rules.ask(.tracking, ["walk": q], as: Times.self) else { return }
        trip.steps[i].reroute = .init(eta: times.eta / 1000, sPerM: times.sPerM)
        if pastEta == nil, onIt { progress(i, leftM: times.leftM, at: times.at) }
        (trip.steps[i].walkS, trip.steps[i].minutes, trip.steps[i].estimated) = (times.walkS, times.minutes, !st.routed)
        trip.applyLiveTimes(at: t?.snap.place, now: now)
    }

    private struct ProgressInput: Encodable {
        var at: Double, leftM: Double, sPerM: Double?, endM: Double?, scheduled: Double?, seen: Double?
    }
    private struct ProgressResult: Decodable { var eta: Double?, got: Double? }

    private mutating func progress(_ i: Int, leftM: Double, at: Double, sPerM: Double? = nil) {
        let st = trip.steps[i], end = trip.gotAt(st) == nil ? st.footEnd : nil
        let endM = position.flatMap { p in end.map { LiveGeo.distKm(p, $0) * 1000 } }
        let q = ProgressInput(at: at, leftM: leftM, sPerM: sPerM, endM: endM,
                              scheduled: st.t1.map { $0 * 1000 }, seen: st.seen.map { $0 * 1000 })
        guard let result = Rules.ask(.tracking, ["progress": q], as: ProgressResult.self) else { return }
        if let eta = result.eta { trip.steps[i].reroute?.eta = eta / 1000 }
        if let got = result.got, let end { trip.steps[i].got = .init(at: got / 1000, coordinate: end) }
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
            if trip.steps[i].reroute != nil, !rerouteLimit(&r, trip.steps[i], now: now) { return nil }
            return (i, r)
        }
    }
}
