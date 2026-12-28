import CoreLocation
import Foundation

// What the live data changes on a journey (apps/web/src/app/live-engine.ts, ride-trouble.ts, routing.ts and the places of
// journey-steps.ts): which trips to ask for, a ride cancelled or your stop left out, the news to say, walks to route
// again, and where the traveller is on the via's stay.

/// What live data takes from a ride since it was planned: the ride itself, or your stop on it.
nonisolated enum RideTrouble: String, Codable, Sendable { case cancelled, from, to }

nonisolated extension JourneyRide {
    /// Your stop on it that is left out now: where you get on (not once you are on board), else where you get off.
    func skippedStop(aboard: Bool) -> RideTrouble? {
        !aboard && from.skipped ? .from : to.skipped ? .to : nil
    }

    /// By what was heard last, however long ago (`cancelled`), without a signal too.
    func trouble(aboard: Bool = false) -> RideTrouble? {
        cancelled ? .cancelled : skippedStop(aboard: aboard)
    }

    /// "Cancelled", "No longer stops at Olten".
    func words(_ trouble: RideTrouble) -> String {
        trouble == .cancelled ? String(localized: "Cancelled") :
            String(localized: "No longer stops at \((trouble == .from ? from : to).stopName)")
    }

    /// Whether leg `n`'s vehicle is seen or predicted live.
    func liveTrip(_ n: Int, now: Date) -> Kante_V1_Trip? {
        live[n].fresh(now: now).flatMap { $0.isLive ? $0 : nil }
    }
}

nonisolated extension Kante_V1_Trip {
    var isLive: Bool { hasLiveInfo && (liveInfo.state == .observed || liveInfo.state == .predicted) }
}

nonisolated extension JourneyTimeline {
    // MARK: Asking

    static let pollS = 30.0
    /// The live times matter from half an hour before the start to half an hour after the end.
    func isLiveTime(now: Double) -> Bool {
        now > start - 1800 && now < end + 1800
    }

    /// Before that a journey with a reminder to leave is asked for this often: who hears two hours ahead that a ride is cancelled has the most of it.
    static let earlyS = 300.0
    /// When a journey with a reminder is asked for again, in seconds: early on at the latest as its live times begin to matter.
    func awaitedS(now: Double) -> Double {
        min(Self.earlyS, max(Self.pollS, start - 1800 - now))
    }

    struct LiveAsk: Hashable, Sendable { var ride: Int; var leg: Int; var trip: String; var date: String }
    typealias LiveAnswer = (ask: LiveAsk, trip: Kante_V1_Trip?)
    /// The trips to ask for again: of the rides that are not over for two minutes yet, and of those that should be over by what was heard last, but
    /// not two minutes after that. They may have become later since: the phone was locked, in a tunnel, or the app closed. For some hours: later no
    /// train is still on its way.
    /// - Parameters:
    ///   - isEarly: also long before the start
    ///   - isFollowed: they are on it: also more than half an hour after its end
    ///   - unknown: of these the engine has said that it knows nothing
    func toAsk(now: Double, isEarly: Bool = false, isFollowed: Bool = false,
               except unknown: Set<LiveAsk> = []) -> [LiveAsk]
    {
        guard isLiveTime(now: now) || (isEarly && now < start) || (isFollowed && now >= end) else { return [] }
        return rides.enumerated().flatMap { i, r in
            let there = r.to.live(arrival: true) ?? 0, isAhead = there > now - 120
            guard isAhead || now - there < Self.stillS else { return [LiveAsk]() }
            return r.legs.enumerated().map { LiveAsk(
                ride: i,
                leg: $0.offset,
                trip: $0.element.tripID,
                date: $0.element.serviceDate
            ) }
            .filter { isAhead || (r.live[$0.leg].at.timeIntervalSince1970 < there + 120 && !unknown.contains($0)) }
        }
    }
    /// So long after it should be there a ride may still be under way, for all that is known.
    static let stillS = 6 * 3600.0

    /// Puts what the engine has answered on it (nil: nothing came).
    mutating func take(_ answers: [LiveAnswer], at: Date) {
        for (a, trip) in answers {
            if let trip { apply(trip, ride: a.ride, leg: a.leg, at: at) } else { noteFailure(ride: a.ride, leg: a.leg) }
        }
        _ = requay()
        applyLiveTimes(now: at.timeIntervalSince1970)
    }
    /// Its trips have been answered for, at some time.
    func hasHeard(ride n: Int) -> Bool {
        rides.indices.contains(n) && rides[n].live.allSatisfy { $0.trip != nil }
    }

    /// Set where the live times shown are old: nothing came for 75 s, or the phone is offline. Those of a ride count until it was heard after its
    /// arrival: until then it may be later than it says.
    func stale(now: Date, offline: Bool, asking: Bool = false) -> String? {
        let t = now.timeIntervalSince1970
        guard isLiveTime(now: t), offline || !asking else { return nil }
        func there(_ r: JourneyRide) -> Double {
            r.to.live(arrival: true) ?? 0
        }
        let at = rides.flatMap { r in r.live.filter { $0.trip?.isLive == true && there(r) > min(
            t,
            $0.at.timeIntervalSince1970
        ) } }.map(\.at).max()
        // (the plan's own times may be live too, before any trip was asked for)
        if offline {
            return at != nil || rides
                .contains { there($0) > t && $0.stops.contains(where: \.live) } ?
                String(localized: "Offline · check times at the stop") : nil
        }
        guard let at, now.timeIntervalSince(at) >= 75 else { return nil }
        return String(localized: "Live times unavailable")
    }

    // MARK: Walks

    /// A platform at one end of walk `i` is another one than planned.
    func hasMovedPlatform(_ i: Int) -> Bool {
        func hasMoved(_ now: Kante_V1_Quay,
                      _ was: Kante_V1_Quay?) -> Bool
        {
            now.label != was?.label || now.pos != was?.pos
        }
        return steps[i].prevRide.map { hasMoved(rides[$0].to.quay, rides[$0].legs.last?.to.quay) } == true
            || steps[i].nextRide.map { hasMoved(rides[$0].from.quay, rides[$0].legs.first?.from.quay) } == true
    }

    /// The request that routes a walk again between the platforms as they are now: `limitS` keeps a change within its time.
    func walkRequest(_ i: Int, options: Kante_V1_PlanOptions, time: UInt32? = nil) -> Kante_V1_WalkRequest? {
        let st = steps[i]
        guard st.isFoot, let a = st.lines.first?.first, let b = st.lines.last?.last else { return nil }
        var r = Kante_V1_WalkRequest()
        r.from.pos = Kante_V1_Coord(a)
        r.to.pos = Kante_V1_Coord(st.isFinal || st.via == .to ? st.end ?? b : b)
        if st.reroute == nil, let n = st.prevRide, let q = rides[n].stops.last?.quay.id, !q.isEmpty { r.from.quay = q }
        if let n = st.nextRide, let q = rides[n].stops.first?.quay.id, !q.isEmpty { r.to.quay = q }
        r.options = options
        if st.kind == .change, st.lines.count == 1, let room = changeRoomS(i) { r.limitS = Float(room) }
        if let time { r.time = time }
        return r
    }

    /// "Go up to street level", where a walk ends on another floor than it starts and its line does not say so.
    func levelChange(_ i: Int) -> (from: Double, to: Double, text: String, short: String)? {
        let st = steps[i]
        guard st.isFoot else { return nil }
        let toRide = st.kind == .walk && !st.isFinal && st.via != .to
        let before = st.prevRide.map { rides[$0].platform(at: rides[$0].stops.count - 1).level } ?? 0
        let after = st.nextRide.map { rides[$0].platform(at: 0).level } ?? 0
        let from = toRide || st.reroute != nil ? 0 : before, to = st.kind == .walk && !toRide ? 0 : after
        guard from != to else { return nil }
        let floor = QuayText.level(Float(to))
        switch (to < from, to == 0) {
        case (true, true): return (
                from,
                to,
                String(localized: "Go down to street level"),
                String(localized: "down to street level")
            )
        case (false, true): return (
                from,
                to,
                String(localized: "Go up to street level"),
                String(localized: "up to street level")
            )
        case (true, false): return (
                from,
                to,
                String(localized: "Go down to level \(floor)"),
                String(localized: "down to level \(floor)")
            )
        case (false, false): return (
                from,
                to,
                String(localized: "Go up to level \(floor)"),
                String(localized: "up to level \(floor)")
            )
        }
    }

    // MARK: Along a ride

    /// Each stop's km along the ride's path.
    func stopKms(_ i: Int) -> [Double] {
        let st = steps[i], cum = LiveGeo.cumKm(st.path)
        return st.stopAt.map { cum.indices.contains($0) ? cum[$0] : 0 }
    }
    static let atStopKm = 0.05
    /// How far along the line the first stop goes: a train's platform is long. At most half way to the next stop.
    func platformKm(_ i: Int, kms: [Double]) -> Double {
        let long = rides[steps[i].ride!].line.mode == .train ? 0.3 : 0.1, k0 = kms.first ?? 0
        return k0 + max(Self.atStopKm, min(long, ((kms.count > 1 ? kms[1] : .infinity) - k0) / 2))
    }
    /// On its way with you: past its first stop, or seen rolling there. Beside the line along the platform you may still be waiting for it.
    func movedOff(_ i: Int, kmIn: Double, rolling: Bool = false) -> Bool {
        let kms = stopKms(i), n = steps[i].ride!,
            rolling = rolling || self.rolling.contains(n) || rides[n].legs[0].onboard
        return kmIn > (rolling ? (kms.first ?? 0) + Self.atStopKm : platformKm(i, kms: kms))
    }

    // MARK: The vias' stays

    private func rodePast(_ i: Int, _ p: StepPlace?) -> Bool {
        guard let p, p.i > i, steps.indices.contains(p.i) else { return false }
        return steps[(i + 1) ..< p.i].contains { $0.kind == .ride } || (steps[p.i].kind == .ride && movedOff(
            p.i,
            kmIn: p.kmIn
        ))
    }

    /// Whether a via (the first, or the one of number `n`) and its stay are behind the traveller, and since when they are there; nil where the
    /// journey does not go through it.
    func viaNow(_ n: Int? = nil, place p: StepPlace?, here: CLLocationCoordinate2D? = nil,
                now: Double) -> (behind: Bool, since: Double?)?
    {
        guard let via = via.flatMap({ $0.numbered(n ?? $0.number) }), let v = spot(via.number) else { return nil }
        let a = viaArrival(via.number, place: p, now: now)
        let by = a.flatMap { a in a.ends ? steps[a.i] : a.i > 0 ? steps[a.i - 1] : nil },
            at = a.flatMap { $0.t < now ? $0.t : nil }
        if let at, now >= at + Double(via.stayS) { return (true, at) }
        let st = steps[v.i]
        if v.walk == nil, let k = v.stop, k > 0, k < rides[st.ride!].stops.count - 1 {
            guard let p else { return (false, at) }
            return (p.i > v.i || (p.i == v.i && !(stopKms(v.i)[k] > p.kmIn + 0.03)), at)
        }
        let on = v.walk == .to ? v.i + 1 : v.walk != nil || v.stop == 0 ? v.i : v.i + 1
        let well = via.place.station != nil ? 300.0 : 100
        let left = here.flatMap { h in by?.got.map { OutsideModel.distanceM(h, $0.coordinate) >= well } } ?? false
        let past = at != nil && p != nil && p!.i >= on && steps.indices.contains(on) && steps[on]
            .kind != .ride && (p!.i > on || left)
        return (rodePast(on - 1, p) || past, at)
    }

    /// Where the traveller is, from the part of the journey (`Journey.parts`) they are on.
    func place(part: Int, kmIn: Double) -> StepPlace? {
        guard journey.parts.indices.contains(part) else { return nil }
        let n = journey.parts[..<part].count { if case .ride = $0 { true } else { false } }
        guard case .walk(let w) = journey.parts[part]
        else { return steps.firstIndex { $0.kind == .ride && $0.ride == n }.map { StepPlace(
            i: $0,
            kmIn: kmIn
        ) } }
        // the walks between two rides: one step, or with a via between them one to it and one on from it
        let after = steps.firstIndex { $0.kind == .ride && $0.ride == n - 1 }.map { $0 + 1 } ?? 0
        let next = steps.firstIndex { $0.kind == .ride && $0.ride == n } ?? steps.count
        let feet = steps.indices[after ..< max(after, next)].filter { steps[$0].isFoot }
        // (of several vias between them: the very walk)
        guard let i = feet.first(where: { steps[$0].walks.contains { $0.dep == w.dep && $0.kind == w.kind } }) ?? feet
            .first(where: { w.kind == .fromVia && steps[$0].via == .from }) ?? feet.first
        else { return n > 0 ? StepPlace(
            i: after - 1,
            kmIn: .infinity
        ) : nil }
        return StepPlace(i: i, kmIn: kmIn)
    }

    /// The first via that is not behind the traveller, with those after it, as a new plan from here should ask for it: with what is left of a stay
    /// begun; nil once all are behind. (One the journey does not go through any more is still to come.)
    func viaAhead(place p: StepPlace?, here: CLLocationCoordinate2D? = nil, now: Double) -> JourneyVia? {
        for var v in via?.all ?? [] {
            let s = viaNow(v.number, place: p, here: here, now: now)
            if s?.behind == true { continue }
            if let at = s?.since { v.stayS = Int(max(0, Double(v.stayS) - (now - at))) }
            return v
        }
        return nil
    }
}

/// What changed on the rides since it was last said, for VoiceOver.
nonisolated struct LiveNews: Sendable {
    private struct Said: Sendable { var late: Int; var platform: String?; var cancelled: Bool; var skip: RideTrouble? }
    private var said: [Said]

    static func name(_ line: ShownLine) -> String {
        switch line.mode {
        case .train: return line.label
        case .tram: return String(localized: "Tram \(line.label)")
        case .boat: return String(localized: "Boat \(line.label)")
        case .cable: return String(localized: "Cable car \(line.label)")
        default: return String(localized: "Bus \(line.label)")
        }
    }

    /// The journey as it is on show now: nothing of it is news.
    init(_ rides: [JourneyRide]) {
        said = rides.map { r in
            Said(late: r.from.lateMinutes(arrival: false), platform: QuayText.label(r.from),
                 cancelled: r.cancelled, skip: r.skippedStop(aboard: false))
        }
    }

    /// The news of the rides as they are now; `aboard`: whether the traveller is on ride `n`; `isOffSaid`: a notification says which ride is
    /// cancelled or leaves out their stop, and it is not said twice.
    mutating func changes(
        _ rides: [JourneyRide],
        now: Date,
        isOffSaid: Bool = false,
        aboard: (Int) -> Bool = { _ in false }
    ) -> [String] {
        guard rides.count == said.count else { self = LiveNews(rides); return [] }
        var news: [String] = []
        let t = now.timeIntervalSince1970
        for (i, r) in rides.enumerated() {
            let last = said[i], dep = r.from.live(arrival: false), late = r.from.lateMinutes(arrival: false),
                platform = QuayText.label(r.from)
            let states = r.legs.indices.map { r.live[$0].fresh(now: now)?.cancelled }
            let off = r.legs.indices.contains { states[$0] ?? (r.live[$0].trip == nil && r.legs[$0].cancelled) },
                unsure = !off && states.contains(nil), skip = r.skippedStop(aboard: aboard(i))
            // (your stop to get off, left out while you ride)
            let riding = skip == .to && last.skip != .to && (r.to.live(arrival: true) ?? 0) > t
            if (dep == nil || dep! < t - 60) && !riding { said[i] = Said(
                late: late,
                platform: platform,
                cancelled: off,
                skip: skip
            ); continue }
            let name = Self.name(r.line)
            if off { if !last.cancelled, !isOffSaid { news.append(String(localized: "\(name) is cancelled.")) } }
            else if let skip { if skip != last.skip,
                                  !isOffSaid
                {
                    news
                        .append(
                            String(
                                localized: "\(name) no longer stops at \((skip == .from ? r.from : r.to).stopName)."
                            )
                        )
                }
            } else if let dep, !(unsure && last.cancelled) {
                if let platform, let was = last.platform, platform != was { news.append(QuayText.Kind(r.line).nowLeaves(
                    name,
                    from: platform
                )) }
                if abs(late - last.late) >= 2 {
                    let at = SwissTime.clock(UInt32(dep))
                    news.append(late >= 1 ? String(localized: "\(name) is \(late) min late, leaves at \(at).")
                        : late <= -1 ? String(localized: "\(name) leaves \(-late) min early, at \(at).") :
                        String(localized: "\(name) is on time again, leaves at \(at)."))
                    said[i].late = late
                }
            }
            if let platform { said[i].platform = platform }
            if !unsure { said[i].cancelled = off }
            said[i].skip = skip
        }
        return news
    }
}
