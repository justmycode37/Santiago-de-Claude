import CoreLocation
import Foundation

// Ways to get on a friend's trains from another start (apps/web/src/join-trip.ts): each stop of their rides, the latest way
// there, and their rides from then on.

/// Where and when both are on the same vehicle.
nonisolated struct Meeting: Hashable, Sendable {
    var stop: String
    var at: Double
    var until: Double
    var tripID: String
    var seq: UInt32
    var mineStart: Double
    var mineEnd: Double
    var theirsStart: Double
    /// Seconds together, and seconds the trip is longer than going alone.
    var togetherS: Double
    var extraS: Double
    /// Worth its time; the rest is behind "More ways to meet".
    var offered: Bool

    /// "1 h 12 min together · +14 min".
    var text: String {
        String(localized: "\(SwissTime.shortDuration(Int(togetherS))) together") +
            (extraS >= 60 ?
                " · \(SignedNumber.text(1, amount: SwissTime.shortDuration(Int(extraS)), isRightToLeft: AppText.language.isRightToLeft))" :
                "")
    }
}

/// Asks the engine a few things at a time, and nothing more once as many in a row found it down.
actor JoinAsker {
    static let most = 6
    private var free = JoinAsker.most, failed = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    /// Why an answer did not come (the engine down or switched off).
    private(set) var lost: Error?

    func get<T: Sendable>(_ ask: @Sendable () async throws -> T) async -> T? {
        if free > 0 { free -= 1 } else { await withCheckedContinuation { waiting.append($0) } }
        defer { if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() } }
        if failed >= Self.most || Task.isCancelled { return nil }
        do {
            let r = try await ask()
            failed = 0
            return r
        } catch {
            if let e = error as? KanteError,
               e.reason == .refused { failed = 0 } else if !(error is CancellationError)
            { (
                lost,
                failed
            ) = (error, failed + 1) }
            return nil
        }
    }
}

nonisolated struct JoinPlanner: Sendable {
    var plan: @Sendable (Kante_V1_PlanRequest) async throws -> Kante_V1_PlanResponse
    var walk: @Sendable (Kante_V1_WalkRequest) async throws -> Kante_V1_Walk
    var trip: @Sendable (Kante_V1_TripRequest) async throws -> Kante_V1_Trip
    var refresh: @Sendable ([Kante_V1_HeldJourney]) async throws -> Kante_V1_RefreshResponse

    struct Found: Sendable {
        var api: Kante_V1_Journey; var dep: Double; var togetherS: Double; var meet: Kante_V1_StopCall; var tripID: String
    }
    struct Answer: Sendable { var list: [Journey]; var meetings: [String: Meeting] }

    static let spareS = 60.0, walkM = 1500.0, maxCalls = 60, minTogetherS = 300.0, sameS = 300.0
    private static func secs(_ c: Kante_V1_StopCall) -> Double {
        Double(c.expectedDep ?? c.expectedArr ?? 0)
    }

    // MARK: Which ways are worth it

    // Leaving up to five minutes earlier is no loss when it gains time together.
    private static func better(_ a: Found, than b: Found) -> Bool {
        if a.togetherS != b.togetherS { return a.togetherS > b.togetherS && a.dep >= b.dep - sameS }
        if a.dep != b.dep { return a.dep > b.dep }
        if a.api.transfers != b.api.transfers { return a.api.transfers < b.api.transfers }
        return a.api.walkM < b.api.walkM
    }

    /// The ways worth it, last departure first. Offered: the latest, then each that gains at least as much time together as it costs.
    static func rank<J>(_ found: [(way: Found, journey: J)]) -> [(way: Found, journey: J, offered: Bool)] {
        let all = found.map(\.way)
        let kept = all.indices.filter { a in !all.indices.contains { $0 != a && better(all[$0], than: all[a]) } }
            .map { found[$0] }.sorted { $0.way.dep > $1.way.dep }
        var last: Found?
        return kept.map { way, journey in
            let offered = last.map { way.togetherS - $0.togetherS >= $0.dep - way.dep } ?? true
            if offered { last = way }
            return (way, journey, offered)
        }
    }

    // MARK: As they run now

    /// One question may be of so many legs.
    private static let mostLegs = 100
    /// The ways that can be made, as the engine says now, with their times by the trains as they run: only then is it known which are worth it.
    private func running(_ asker: JoinAsker, _ found: [Found], at now: Date) async -> [(way: Found, journey: Journey)] {
        var asks: [[(way: Found, trip: JourneyTimeline)]] = []
        for way in found {
            let one = (way, JourneyTimeline(Journey(way.api), destination: ""))
            let legs = asks.last?.reduce(way.api.legs.count) { $0 + $1.way.api.legs.count } ?? .max
            if legs > Self.mostLegs { asks.append([one]) } else { asks[asks.count - 1].append(one) }
        }
        return await withTaskGroup(of: (Int, [(way: Found, journey: Journey)]).self) { group in
            for (n, some) in asks.enumerated() {
                group.addTask {
                    let all = some.map(\.trip.wholeQuestion)
                    let answer = await asker.get { try await refresh(all.map(\.journey)) }
                    return (n, some.indices.compactMap { i in
                        var (way, t) = some[i]
                        t.write(answer, to: all[i], i, at: now)
                        guard t.journey.canBeMade else { return nil }
                        for r in t.rides {
                            if let n = r.legs.firstIndex(where: { $0.tripID == way.tripID }),
                               let k = r.seqIndex[n][way.meet.seq] { way.meet = r.stops[k] }
                        }
                        if t.journey.api.hasSaid { way.dep = Double(t.journey.api.said.leave) }
                        if let end = t.rides.last?.to {
                            way.togetherS = Double(end.expectedArr ?? end.expectedDep ?? 0) - Self.secs(way.meet)
                        }
                        return (way, t.journey)
                    })
                }
            }
            var out: [(Int, [(way: Found, journey: Journey)])] = []
            for await x in group { out.append(x) }
            return out.sorted { $0.0 < $1.0 }.flatMap(\.1)
        }
    }

    // MARK: Asking

    private static func leg(_ w: Kante_V1_Walk, _ kind: Kante_V1_WalkKind, dep: Double) -> Kante_V1_Leg {
        var w = w
        (w.kind, w.dep, w.arr) = (kind, UInt32(max(0, dep)), UInt32(max(0, dep + Double(w.durationS))))
        return .with { $0.walk = w }
    }

    /// What the engine has for `ask` (none where it refuses it); nil where it did not answer.
    private func journeys(_ asker: JoinAsker, _ ask: Kante_V1_PlanRequest) async -> [Kante_V1_Journey]? {
        await asker
            .get { try await JourneyPlanner(plan: plan).ask(ask)?.answer.journeys.filter(JourneyPlanning.isWhole) ?? []
            }
    }
    /// The first of those with the highest `worth`.
    private static func first(_ list: [Kante_V1_Journey], by worth: (Kante_V1_Journey) -> Int) -> Kante_V1_Journey? {
        var best: Kante_V1_Journey?
        for j in list where best.map({ worth(j) > worth($0) }) ?? true { best = j }
        return best
    }

    private struct Way { var legs: [Kante_V1_Leg]; var walkM: UInt32; var alerts: [Kante_V1_JourneyAlert] }

    /// The latest way from `from` to the call `c` with time in hand: legs up to its boarding point.
    private func way(
        _ asker: JoinAsker,
        from: CLLocationCoordinate2D,
        to c: Kante_V1_StopCall,
        options: Kante_V1_PlanOptions
    ) async -> Way? {
        guard c.quay.hasPos else { return nil }
        let here = c.quay.pos.coordinate, dep = Self.secs(c), spare = max(Self.spareS, Double(options.transferMarginS))
        func walkTo(_ a: CLLocationCoordinate2D, quay: String? = nil) async -> Kante_V1_Walk? {
            var r = Kante_V1_WalkRequest()
            r.from.pos = Kante_V1_Coord(a)
            if let quay { r.from.quay = quay }
            r.to.pos = c.quay.pos
            r.to.quay = c.quay.id
            r.options = options
            r.time = UInt32(dep)
            let ask = r
            return await asker.get { try await walk(ask) }
        }
        if GuidanceMath.distance(from, here) < Self.walkM, let w = await walkTo(from),
           Double(w.durationS) <= Double(options.maxWalkMin) * 60
        {
            return Way(
                legs: [Self.leg(w, .access, dep: dep - spare - Double(w.durationS))],
                walkM: w.distanceM,
                alerts: []
            )
        }
        var by = dep - spare
        for _ in 0 ..< 2 {
            let ask = JourneyPlanning.request(
                from: from,
                to: here,
                toKanteID: c.quay.stationID,
                at: Date(timeIntervalSince1970: by),
                arriveBy: true,
                options: options
            )
            let usable = (await journeys(asker, ask) ?? []).filter { j in
                let r = j.legs.compactMap { $0.rideLeg }
                return !r.isEmpty && !r.contains { $0.cancelled }
            }
            guard let best = Self.first(usable, by: { Int($0.dep) - Int($0.transfers) * 180 }),
                  let end = best.legs.lastIndex(where: { $0.rideLeg != nil }),
                  let last = best.legs[end].rideLeg else { return nil }
            let kept = Array(best.legs[...end]), alerts = best.alerts.filter { !$0.hasLeg || Int($0.leg) <= end }
            if last.to.quay.id == c.quay.id { return Way(legs: kept, walkM: best.walkM, alerts: alerts) }
            guard let w = await walkTo(last.to.quay.pos.coordinate, quay: last.to.quay.id) else { return nil }
            let arr = Double(last.to.expectedArr ?? last.to.expectedDep ?? 0)
            if arr + Double(w.durationS) + spare <= dep {
                return Way(
                    legs: kept + [Self.leg(w, .transfer, dep: arr)],
                    walkM: best.walkM &+ w.distanceM,
                    alerts: alerts
                )
            }
            by = dep - Double(w.durationS) - spare
        }
        return nil
    }

    private func ways(
        _ asker: JoinAsker,
        from: CLLocationCoordinate2D,
        friend: Kante_V1_Journey,
        options: Kante_V1_PlanOptions,
        now: Double
    ) async -> [Found] {
        struct Call: Sendable { var leg: Int; var call: Kante_V1_StopCall; var trip: Kante_V1_Trip; var own: Bool }
        let rides = friend.legs.indices.compactMap { i in friend.legs[i].rideLeg.map { (i, $0) } }
        guard let end = rides.last?.1.to else { return [] }
        var calls = await withTaskGroup(of: (Int, [Call]).self) { group in
            for (i, r) in rides {
                group.addTask {
                    let ask = Kante_V1_TripRequest.with { $0.id = r.tripID; $0.date = r.serviceDate }
                    guard let t = await asker.get({ try await trip(ask) }) else { return (i, []) }
                    return (
                        i,
                        t.calls
                            .filter {
                                $0.seq < r.to.seq && $0.hasDep && !$0
                                    .skipped && Double($0.dep) > now && (!r.stayOnBoard || $0.seq >= r.from.seq)
                            }
                            .map { Call(leg: i, call: $0, trip: t, own: $0.seq >= r.from.seq) }
                    )
                }
            }
            var out: [(Int, [Call])] = []
            for await x in group { out.append(x) }
            return out.sorted { $0.0 < $1.0 }.flatMap(\.1)
        }
        if calls.count > Self
            .maxCalls { calls = Array((calls.filter(\.own) + calls.filter { !$0.own }).prefix(Self.maxCalls)) }
        let theirs = Set(rides.map(\.1.tripID))
        let found = await withTaskGroup(of: (Int, Found?).self) { group in
            for (n, x) in calls.enumerated() {
                group.addTask {
                    guard let way = await way(asker, from: from, to: x.call, options: options),
                          let first = way.legs.first
                    else { return (
                        n,
                        nil
                    ) }
                    // on their train already: an earlier stop is that way
                    if way.legs.contains(where: { $0.rideLeg.map { theirs.contains($0.tripID) } ?? false }) { return (
                        n,
                        nil
                    ) }
                    let r = friend.legs[x.leg].rideLeg!,
                        dep = Double(first.rideLeg?.from.dep ?? first.walkLeg?.dep ?? 0)
                    if dep < now { return (n, nil) }
                    var ride = JourneyPlanning.ride(r, of: x.trip, from: x.call.seq)
                    (ride.stayOnBoard, ride.onboard, ride.otherWays) = (false, false, [])
                    let rest = Array(friend.legs[(x.leg + 1)...]), meet = x.own ? x.call : r.from
                    var j = friend
                    j.clearSaid()
                    j.id = "join:\(r.tripID):\(x.call.seq)"
                    j.dep = UInt32(dep)
                    j.durationS = Int32(clamping: Int(friend.arr) - Int(dep))
                    j.legs = way.legs + [.with { $0.ride = ride }] + rest
                    j.alerts = way.alerts + friend.alerts.filter { $0.hasLeg && Int($0.leg) >= x.leg }.map { a in
                        var a = a
                        a.leg = UInt32(Int(a.leg) - x.leg + way.legs.count)
                        return a
                    }
                    j.transfers = UInt32(max(
                        0,
                        j.legs.filter { $0.rideLeg.map { !$0.stayOnBoard } ?? false }.count - 1
                    ))
                    j.walkM = way.walkM &+ rest.compactMap(\.walkLeg).reduce(0) { $0 &+ $1.distanceM }
                    return (
                        n,
                        Found(
                            api: j,
                            dep: dep,
                            togetherS: Double(end.expectedArr ?? end.expectedDep ?? 0) - Self.secs(meet),
                            meet: meet,
                            tripID: r.tripID
                        )
                    )
                }
            }
            var out: [(Int, Found?)] = []
            for await x in group { out.append(x) }
            return out.sorted { $0.0 < $1.0 }.compactMap(\.1)
        }
        return found.filter { $0.togetherS >= Self.minTogetherS }
    }

    /// The ways to be on the friend's vehicles, and the way alone that arrives with them where every way together costs
    /// time; nil where there is none of either (the journeys from now are planned then). Throws when the engine did not
    /// answer for any of them.
    func ways(
        from: CLLocationCoordinate2D,
        to: JourneyEnd,
        friend: Journey,
        options: Kante_V1_PlanOptions,
        now: Double = AppClock.now.timeIntervalSince1970
    ) async throws -> Answer? {
        let asker = JoinAsker()
        let ask = JourneyPlanning.request(
            from: from,
            to: to.coordinate,
            toKanteID: to.kanteID,
            at: Date(kante: friend.arr),
            arriveBy: true,
            options: options
        )
        async let all = ways(asker, from: from, friend: friend.api, options: options, now: now)
        async let alone = journeys(asker, ask)
        let (found, answer) = await (all, alone)
        if found.isEmpty, answer == nil, let lost = await asker.lost { throw lost }
        let solo = Self
            .first((answer ?? []).filter { j in
                Double(j.dep) >= now && j.legs.contains { $0.rideLeg != nil }
            }) { Int($0.dep) }
        var list: [Journey] = [], meetings: [String: Meeting] = [:]
        for (way, j, offered) in Self.rank(await running(asker, found, at: Date(timeIntervalSince1970: now))) {
            let at = Self.secs(way.meet)
            meetings[j.id] = Meeting(
                stop: way.meet.stopName,
                at: at,
                until: at + way.togetherS,
                tripID: way.tripID,
                seq: way.meet.seq,
                mineStart: Double(j.dep),
                mineEnd: Double(j.timetabledArrival),
                theirsStart: Double(friend.dep),
                togetherS: way.togetherS,
                extraS: solo.map { max(0, Double($0.dep) - way.dep) } ?? 0,
                offered: offered
            )
            list.append(j)
        }
        // going alone is only worth showing when every way together costs time
        if let solo, list.first.map({ meetings[$0.id]!.extraS >= 300 }) ?? true { list.append(Journey(solo)) }
        return list.isEmpty ? nil : Answer(list: list, meetings: meetings)
    }
}
