import CoreLocation
import Foundation

// The local join rules choose stops and rank ways. The app asks for journeys and combines their legs and live times.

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
    /// The engine has said how the trains run now.
    var isChecked = true

    /// "1 h 12 min together · +14 min".
    var text: String {
        String(localized: "\(SwissTime.shortDuration(Int(togetherS))) together") +
            (extraS >= 60 ?
                " · \(SignedNumber.text(1, amount: SwissTime.shortDuration(Int(extraS)), isRightToLeft: AppText.language.isRightToLeft))" :
                "") + (isChecked ? "" : " · " + String(localized: "Live times unavailable"))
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

    private struct Found: Sendable {
        var api: Kante_V1_Journey
        var meet: Kante_V1_StopCall
        var tripID: String
    }
    struct Answer: Sendable { var list: [Journey]; var meetings: [String: Meeting] }

    private static func secs(_ c: Kante_V1_StopCall) -> UInt32 {
        c.expectedDep ?? c.expectedArr ?? 0
    }

    // MARK: As they run now

    private struct Together: Encodable, Sendable {
        let dep, at, until, transfers, walkM: UInt32
        let checked, runs: Bool
    }
    private struct Solo: Encodable {
        let dep: UInt32
        let ride, checked, runs: Bool
    }
    private struct Rank: Encodable {
        let now: Double
        let ways: [Together]
        let alone: [Solo]
    }
    private struct Row: Decodable {
        let way, solo: Int?
        let offered: Bool
        let togetherS, extraS: Double
    }
    private typealias Running = (way: Found, journey: Journey, times: Together)

    /// Refresh every way before asking which ones to offer. Without a live answer the parts still have their own times.
    private func running(_ asker: JoinAsker, _ found: [Found], at now: Date) async -> [Running] {
        let batches: [[Int]] = Rules.ask("join", ["batches": found.map { $0.api.legs.count }]) ?? []
        return await withTaskGroup(of: (Int, [Running]).self) { group in
            for (n, indices) in batches.enumerated() {
                group.addTask {
                    let some = indices.map { JourneyTimeline(Journey(found[$0].api), destination: "") }
                    let all = some.map(\.wholeQuestion)
                    let answer = await asker.get { try await refresh(all.map(\.journey)) }
                    return (n, some.indices.compactMap { i in
                        var way = found[indices[i]], t = some[i]
                        t.write(answer, to: all[i], i, at: now)
                        guard let end = t.rides.last?.to else { return nil }
                        for r in t.rides {
                            if let n = r.legs.firstIndex(where: { $0.tripID == way.tripID }),
                               let k = r.seqIndex[n][way.meet.seq] { way.meet = r.stops[k] }
                        }
                        let api = t.journey.api
                        let times = Together(
                            dep: api.hasSaid ? api.said.leave : api.dep,
                            at: Self.secs(way.meet),
                            until: end.expectedArr ?? end.expectedDep ?? 0,
                            transfers: api.transfers,
                            walkM: api.walkM,
                            checked: answer
                                .map { $0.realtime && $0.said.indices.contains(i) && $0.said[i].leave > 0 } ?? false,
                            runs: t.journey.canBeMade
                        )
                        return (way, t.journey, times)
                    })
                }
            }
            var out: [(Int, [Running])] = []
            for await x in group { out.append(x) }
            return out.sorted { $0.0 < $1.0 }.flatMap(\.1)
        }
    }

    // MARK: Asking

    private static func leg(_ w: Kante_V1_Walk, _ kind: Kante_V1_WalkKind, dep: UInt32) -> Kante_V1_Leg {
        var w = w
        (w.kind, w.dep, w.arr) = (kind, dep, UInt32(clamping: Int(dep) + Int(w.durationS)))
        return .with { $0.walk = w }
    }

    /// What the engine has for `ask` (none where it refuses it); nil where it did not answer.
    private func journeys(_ asker: JoinAsker, _ ask: Kante_V1_PlanRequest) async -> [Kante_V1_Journey]? {
        await asker
            .get { try await JourneyPlanner(plan: plan).ask(ask)?.answer.journeys.filter(JourneyPlanning.isWhole) ?? []
            }
    }

    private struct Stop: Decodable, Sendable {
        let ride, call: Int
        let own, walk: Bool
        let by: UInt32
    }
    private struct Access: Encodable {
        let by: UInt32
        let walkS: Int32
        let maxWalkMin: Float
    }
    private struct Feeder: Encodable {
        let dep, transfers: UInt32
        let rides: [[String: Bool]]
    }
    private struct Change: Decodable {
        let fits: Bool
        let by: UInt32
    }

    private struct Way {
        var legs: [Kante_V1_Leg]; var walkM: UInt32; var alerts: [Kante_V1_JourneyAlert]
        /// Of the journey its rides are from.
        var said = Kante_V1_JourneySaid()
    }

    /// What was said of the two journeys a way is put together from: `way` up to the friend's trip at their leg `i`, which is `ride` from there on, and theirs
    /// after it. Of the change between the two nothing is known yet. nil: nothing was said of theirs.
    private static func said(_ way: Way, _ friend: Kante_V1_Journey, from i: Int,
                             ride: Kante_V1_RideLeg) -> Kante_V1_JourneySaid?
    {
        guard let n = friend.said.rides.firstIndex(where: { $0.firstLeg <= i && $0.lastLeg >= i }) else { return nil }
        let own = way.said.rides.filter { $0.lastLeg < way.legs.count }
        guard own.isEmpty == !way.legs.contains(where: { $0.rideLeg != nil }) else { return nil }
        var out = friend.said
        (out.first, out.lateMin) = (way.said.first, way.said.lateMin)
        if !way.said.hasFirst { out.clearFirst() }
        if !way.said.hasLateMin { out.clearLateMin() }
        out.clearBeThere()
        out.rides = own + friend.said.rides[n...].map { r in
            var r = r
            if r.firstLeg <= i {
                r.clearBoard()
                r.cancelled = r.cancelled || ride.cancelled
            }
            r.firstLeg = UInt32(max(0, Int(r.firstLeg) - i) + way.legs.count)
            r.lastLeg = UInt32(Int(r.lastLeg) - i + way.legs.count)
            return r
        }
        out.changes = (own.isEmpty ? [] : way.said.changes.prefix(own.count - 1) + [.init()]) + friend.said.changes
            .dropFirst(n)
        return out
    }

    /// The latest way from `from` to the call `c` with time in hand: legs up to its boarding point.
    private func way(
        _ asker: JoinAsker,
        from: CLLocationCoordinate2D,
        to c: Kante_V1_StopCall,
        stop: Stop,
        options: Kante_V1_PlanOptions
    ) async -> Way? {
        func walkTo(_ a: CLLocationCoordinate2D, quay: String? = nil) async -> Kante_V1_Walk? {
            var r = Kante_V1_WalkRequest()
            r.from.pos = Kante_V1_Coord(a)
            if let quay { r.from.quay = quay }
            r.to.pos = c.quay.pos
            r.to.quay = c.quay.id
            r.options = options
            r.time = Self.secs(c)
            let ask = r
            return await asker.get { try await walk(ask) }
        }
        if stop.walk, let w = await walkTo(from) {
            let access = Access(by: stop.by, walkS: w.durationS, maxWalkMin: options.maxWalkMin)
            let start: [String: UInt32]? = Rules.ask("join", ["access": access])
            if let dep = start?["dep"] {
                return Way(legs: [Self.leg(w, .access, dep: dep)], walkM: w.distanceM, alerts: [])
            }
        }
        var by = stop.by
        for _ in 0 ..< 2 {
            let ask = JourneyPlanning.request(
                from: from,
                to: c.quay.pos.coordinate,
                toKanteID: c.quay.stationID,
                at: Date(kante: by),
                arriveBy: true,
                options: options
            )
            guard let list = await journeys(asker, ask) else { return nil }
            let choices = list.map { j in
                Feeder(dep: j.dep, transfers: j.transfers, rides: j.legs.compactMap { leg in
                    leg.rideLeg.map { ["cancelled": $0.cancelled] }
                })
            }
            let choice: [String: Int]? = Rules.ask("join", ["best": choices])
            guard let index = choice?["index"] else { return nil }
            let best = list[index]
            guard let end = best.legs.lastIndex(where: { $0.rideLeg != nil }),
                  let last = best.legs[end].rideLeg else { return nil }
            let kept = Array(best.legs[...end]), alerts = best.alerts.filter { !$0.hasLeg || Int($0.leg) <= end }
            if last.to.quay.id == c.quay.id { return Way(
                legs: kept,
                walkM: best.walkM,
                alerts: alerts,
                said: best.said
            ) }
            guard let w = await walkTo(last.to.quay.pos.coordinate, quay: last.to.quay.id) else { return nil }
            let arr = last.to.expectedArr ?? last.to.expectedDep ?? 0
            let change = ["by": stop.by, "arr": arr, "walkS": UInt32(clamping: w.durationS)]
            guard let next: Change = Rules.ask("join", ["change": change]) else { return nil }
            if next.fits {
                return Way(
                    legs: kept + [Self.leg(w, .transfer, dep: arr)],
                    walkM: best.walkM &+ w.distanceM,
                    alerts: alerts,
                    said: best.said
                )
            }
            by = next.by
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
        struct Call: Encodable {
            let seq: UInt32
            let dep: UInt32?
            let skipped: Bool
            let metres: Double?
        }
        struct Ride: Encodable {
            let from, to: UInt32
            let stay: Bool
            let calls: [Call]
        }
        struct Calls: Encodable {
            let now: Double
            let marginS: Int32
            let rides: [Ride]
        }
        struct Keep: Encodable {
            let now: Double
            let dep, at, until: UInt32
            let theirs, mine: [String]
        }
        let rides = friend.legs.indices.compactMap { i in friend.legs[i].rideLeg.map { (i, $0) } }
        guard let end = rides.last?.1.to else { return [] }
        let trips = await withTaskGroup(of: (Int, Kante_V1_Trip).self) { group in
            for (i, r) in rides {
                group.addTask {
                    let ask = Kante_V1_TripRequest.with { $0.id = r.tripID; $0.date = r.serviceDate }
                    return (i, await asker.get { try await trip(ask) } ?? .init())
                }
            }
            var out: [(Int, Kante_V1_Trip)] = []
            for await x in group { out.append(x) }
            return out.sorted { $0.0 < $1.0 }.map(\.1)
        }
        let calls = Calls(now: now, marginS: options.transferMarginS, rides: zip(rides, trips).map { pair, trip in
            let r = pair.1
            return Ride(from: r.from.seq, to: r.to.seq, stay: r.stayOnBoard, calls: trip.calls.map { c in
                Call(seq: c.seq, dep: c.expectedDep, skipped: c.skipped,
                     metres: c.quay.hasPos ? GuidanceMath.distance(from, c.quay.pos.coordinate) : nil)
            })
        })
        let stops: [Stop] = Rules.ask("join", ["calls": calls]) ?? []
        let theirs = rides.map(\.1.tripID)
        return await withTaskGroup(of: (Int, Found?).self) { group in
            for (n, stop) in stops.enumerated() {
                group.addTask {
                    let (leg, r) = rides[stop.ride], trip = trips[stop.ride], call = trip.calls[stop.call]
                    guard let way = await way(asker, from: from, to: call, stop: stop, options: options),
                          let first = way.legs.first else { return (n, nil) }
                    let dep = first.rideLeg?.from.dep ?? first.walkLeg?.dep ?? 0
                    let meet = stop.own ? call : r.from
                    let keep = Keep(
                        now: now,
                        dep: dep,
                        at: Self.secs(meet),
                        until: end.expectedArr ?? end.expectedDep ?? 0,
                        theirs: theirs,
                        mine: way.legs.compactMap { $0.rideLeg?.tripID }
                    )
                    guard Rules.ask("join", ["keep": keep], as: Bool.self) == true else { return (n, nil) }
                    var ride = JourneyPlanning.ride(r, of: trip, from: call.seq)
                    (ride.stayOnBoard, ride.onboard, ride.otherWays) = (false, false, [])
                    ride.cancelled = ride.cancelled || trip.cancelled
                    let rest = Array(friend.legs[(leg + 1)...])
                    var j = friend
                    j.id = "join:\(r.tripID):\(call.seq)"
                    j.dep = dep
                    if var said = Self.said(way, friend, from: leg, ride: ride) {
                        said.leave = j.dep
                        j.said = said
                    } else { j.clearSaid() }
                    j.durationS = Int32(clamping: Int(friend.arr) - Int(dep))
                    j.legs = way.legs + [.with { $0.ride = ride }] + rest
                    j.alerts = way.alerts + friend.alerts.filter { $0.hasLeg && Int($0.leg) >= leg }.map { a in
                        var a = a
                        a.leg = UInt32(Int(a.leg) - leg + way.legs.count)
                        return a
                    }
                    j.transfers = UInt32(max(
                        0,
                        j.legs.filter { $0.rideLeg.map { !$0.stayOnBoard } ?? false }.count - 1
                    ))
                    j.walkM = way.walkM &+ rest.compactMap(\.walkLeg).reduce(0) { $0 &+ $1.distanceM }
                    return (n, Found(api: j, meet: meet, tripID: r.tripID))
                }
            }
            var out: [(Int, Found?)] = []
            for await x in group { out.append(x) }
            return out.sorted { $0.0 < $1.0 }.compactMap(\.1)
        }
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
        async let together = ways(asker, from: from, friend: friend.api, options: options, now: now)
        async let alone = journeys(asker, ask)
        let (found, answer) = await (together, alone)
        if found.isEmpty, answer == nil, let lost = await asker.lost { throw lost }
        let ways = await running(asker, found, at: Date(timeIntervalSince1970: now))
        let solos = answer ?? []
        let rank = Rank(now: now, ways: ways.map(\.times), alone: solos.map { j in
            Solo(
                dep: j.dep,
                ride: j.legs.contains { $0.rideLeg != nil },
                checked: j.hasSaid,
                runs: Journey(j).canBeMade
            )
        })
        let rows: [Row] = Rules.ask("join", ["rank": rank]) ?? []
        var list: [Journey] = [], meetings: [String: Meeting] = [:]
        for row in rows {
            if let i = row.solo { list.append(Journey(solos[i])) }
            guard let i = row.way else { continue }
            let (way, j, times) = ways[i]
            meetings[j.id] = Meeting(
                stop: way.meet.stopName,
                at: Double(times.at),
                until: Double(times.until),
                tripID: way.tripID,
                seq: way.meet.seq,
                mineStart: Double(j.dep),
                mineEnd: Double(j.timetabledArrival),
                theirsStart: Double(friend.dep),
                togetherS: row.togetherS,
                extraS: row.extraS,
                offered: row.offered,
                isChecked: times.checked
            )
            list.append(j)
        }
        return list.isEmpty ? nil : Answer(list: list, meetings: meetings)
    }
}
