// LOGIC_TEST
import Foundation
@testable import Santiago

/// Stands in for the engine in the tests with made-up trips: what a journey says of itself, by the rules of engine/rust/crates/answer/src/said.rs
/// (`say`, `held`). Whether those rules are right is tested there, and how the app shows the engine's own answers in ExampleTripsTests.
nonisolated enum SaidStandIn {
    private static func late(_ c: Kante_V1_StopCall, _ at: UInt32?, _ aimed: UInt32?) -> Int32? {
        guard c.live, let at, let aimed else { return nil }
        return Int32(OutsideClock.delay(at, aimed))
    }
    private static func moved(_ c: Kante_V1_StopCall) -> String? {
        c.hasPlannedLabel && !c.plannedLabel.isEmpty && QuayText.key(c.plannedLabel) != QuayText
            .key(c.quay.label) ? c.plannedLabel : nil
    }
    private static func stop(_ c: Kante_V1_StopCall, board: Bool, runs: Bool) -> Kante_V1_SaidStop {
        .with {
            guard runs else { return }
            $0.leftOut = c.skipped
            if !c.skipped, let m = board ? late(c, c.expectedDep, c.timetabledDep) : late(
                c,
                c.expectedArr,
                c.timetabledArr
            ) { $0.lateMin = m }
            if let was = moved(c) { $0.movedFrom = was }
        }
    }

    private static func change(
        from arr: UInt32?,
        _ off: Kante_V1_StopCall?,
        to on: Kante_V1_StopCall,
        _ walks: [Kante_V1_Walk],
        stay: Int
    ) -> Kante_V1_SaidChange {
        .with {
            $0.stayS = UInt32(stay)
            guard let arr, let dep = on.expectedDep else { return }
            let room = Int(dep) - Int(arr) - stay, walk = walks.reduce(0) { $0 + Int($1.durationS) },
                spare = room - walk
            let isPlace = off == nil || walks.contains { $0.kind == .toVia || $0.kind == .fromVia }
            let isWalk = walks
                .contains { $0.kind != .transfer || $0.distanceM > 0 || $0.durationS > 0 || !$0.steps.isEmpty }
            let isMoved = [off, on].compactMap { $0 }.contains { moved($0) != nil }
            let stands = !isPlace && isWalk && !isMoved && room > 0 && walk - room < 60
            $0.level = spare < 0 && !stands ? .missed : spare < 120 && !isPlace ? .tight : .ok
            ($0.spareS, $0.tightOverS) = (Int32(spare), Int32(isPlace ? room : room - 120))
            if !stands { $0.missedOverS = Int32(room) }
        }
    }

    /// - Parameter stays: the seconds one wants to stay on the way, each with the leg it is before or in
    static func say(_ legs: [Kante_V1_Leg], dep: UInt32, arr: UInt32,
                    stays: [(leg: Int, s: Int)]) -> Kante_V1_JourneySaid
    {
        var rides: [ClosedRange<Int>] = []
        for (i, l) in legs.enumerated() {
            guard let r = l.rideLeg else { continue }
            if r.stayOnBoard, let last = rides.last, last.upperBound + 1 == i {
                rides[rides.count - 1] = last.lowerBound ... i
            } else { rides.append(i ... i) }
        }
        func on(_ r: ClosedRange<Int>) -> Kante_V1_RideLeg {
            legs[r.lowerBound].ride
        }
        func off(_ r: ClosedRange<Int>) -> Kante_V1_StopCall {
            legs[r.upperBound].ride.to
        }
        func stay(_ from: Int,
                  _ to: Int) -> Int
        {
            stays.filter { $0.leg >= from && $0.leg <= to }.reduce(0) { $0 + $1.s }
        }
        func counts(_ w: Kante_V1_Walk) -> Bool {
            w.durationS >= 30 || w.distanceM >= 10
        }
        return .with { said in
            (said.leave, said.arrive) = (dep, arr)
            said.rides = rides.map { r in
                .with {
                    let isOff = r.contains { legs[$0].ride.cancelled }
                    ($0.firstLeg, $0.lastLeg, $0.cancelled) = (UInt32(r.lowerBound), UInt32(r.upperBound), isOff)
                    $0.board = stop(on(r).from, board: true, runs: !isOff)
                    if on(r).onboard { $0.board.leftOut = false }
                    $0.alight = stop(off(r), board: false, runs: !isOff)
                }
            }
            said.changes = zip(rides, rides.dropFirst()).map { a, b in
                let between = a.upperBound + 1 ..< b.lowerBound
                return change(
                    from: off(a).expectedArr,
                    off(a),
                    to: on(b).from,
                    between.compactMap { legs[$0].walkLeg },
                    stay: stay(a.upperBound + 1, b.lowerBound)
                )
            }
            guard let first = rides.first, let last = rides.last else { return }
            if let w = legs[0].walkLeg {
                if w.kind == .toVia {
                    said.first = change(
                        from: w.arr,
                        nil,
                        to: on(first).from,
                        (1 ..< first.lowerBound).compactMap { legs[$0].walkLeg },
                        stay: stay(1, first.lowerBound)
                    )
                }
                if counts(w) || w.kind == .toVia { said.beThere = w.arr }
            }
            let there = off(last).expectedArr
            if let there { said.arrive = there }
            if let there, let w = legs[legs.count - 1].walkLeg {
                let isFromVia = w.kind == .fromVia
                if isFromVia || counts(w) || w.hasDoor || w.dep > there {
                    if isFromVia { said.stayS = UInt32(stay(legs.count - 1, legs.count)) }
                    said.freeAt = isFromVia ? (legs.dropLast().last?.walkLeg?.arr ?? there) + said.stayS : w.dep
                    said.arrive = (said.freeAt + UInt32(max(0, w.durationS)) + 30) / 60 * 60
                }
            }
            if !said.rides.contains(where: \.cancelled), !on(first).onboard, said.rides[0].board.hasLateMin,
               !(0 ..< 2).contains(said.rides[0].board.lateMin) { said.lateMin = said.rides[0].board.lateMin }
        }
    }

    /// The journey with what it says; the stays it was told of before stay.
    static func said(_ j: Kante_V1_Journey, stays: [(leg: Int, s: Int)] = []) -> Kante_V1_Journey {
        var j = j
        j.said = say(j.legs, dep: j.dep, arr: j.arr, stays: stays.isEmpty ? Self.stays(j.said, j.legs.count) : stays)
        return j
    }
    /// The journey as the engine says it where its only change is missed.
    static func missed(_ j: Kante_V1_Journey) -> Kante_V1_Journey {
        var j = j
        j.said.changes = [.with { $0.level = .missed }]
        return j
    }
    private static func stays(_ said: Kante_V1_JourneySaid, _ legs: Int) -> [(leg: Int, s: Int)] {
        let on = said.rides.map { Int($0.firstLeg) }
        return ([(on.first ?? 0, said.first)] + Array(zip(on.dropFirst(), said.changes)))
            .map { (leg: $0, s: Int($1.stayS)) } + [(leg: legs - 1, s: Int(said.stayS))]
    }

    /// What a journey the app asks for says, with its trips as in `trips`. One without calls says only whether it runs.
    static func held(_ j: Kante_V1_HeldJourney, _ trips: [Kante_V1_Trip]) -> Kante_V1_JourneySaid {
        func by(_ now: UInt32?, _ was: UInt32?) -> Int {
            now.flatMap { n in was.map { Int(n) - Int($0) } } ?? 0
        }
        func ride(_ i: Int) -> (leg: Kante_V1_RideLeg, held: Kante_V1_HeldRide)? {
            guard j.legs.indices.contains(i), case .ride(let h)? = j.legs[i].kind else { return nil }
            let known = (
                board: j.said.rides.first { $0.firstLeg == i }?.board,
                alight: j.said.rides.first { $0.lastLeg == i }?.alight
            )
            func call(_ seq: UInt32, _ at: UInt32?, _ said: Kante_V1_SaidStop?) -> Kante_V1_StopCall {
                .with {
                    $0.seq = seq
                    ($0.skipped, $0.live) = (said?.leftOut == true, said?.hasLateMin == true)
                    if said?.hasMovedFrom == true { ($0.plannedLabel, $0.quay.label) = (said!.movedFrom, "?") }
                    guard let at else { return }
                    ($0.arr, $0.dep) = (at, at)
                    let aimed = UInt32(Int(at) - Int(said?.lateMin ?? 0) * 60)
                    ($0.aimedArr, $0.aimedDep) = (aimed, aimed)
                }
            }
            var leg = Kante_V1_RideLeg()
            (leg.stayOnBoard, leg.onboard, leg.cancelled) = (h.stayOnBoard, h.onboard, h.cancelled)
            leg.from = call(h.fromSeq, h.hasLastDep ? h.lastDep : h.hasDep ? h.dep : nil, known.board)
            leg.to = call(h.toSeq, h.hasLastArr ? h.lastArr : h.hasArr ? h.arr : nil, known.alight)
            if let t = trips.first(where: { $0.tripID == h.tripID && $0.serviceDate == h.serviceDate }) {
                leg.cancelled = t.cancelled
                if let a = t.calls.first(where: { $0.seq == h.fromSeq }),
                   let b = t.calls.first(where: { $0.seq == h.toSeq }) { (leg.from, leg.to) = (a, b) }
            }
            return (leg, h)
        }
        let legs = j.legs.indices.map { i -> Kante_V1_Leg in
            guard case .walk(let h)? = j.legs[i].kind else { return .with { $0.ride = ride(i)!.leg } }
            var shift = 0
            if let (r, h) = ride(i - 1) { shift = by(r.to.expectedArr, h.hasArr ? h.arr : nil) }
            else if i == 0, h.kind == .access, let (r, ride) = ride(1) {
                shift = by(r.from.expectedDep, ride.hasDep ? ride.dep : nil)
                if r.cancelled { shift = min(0, shift) }
            }
            return .with {
                ($0.walk.kind, $0.walk.dep) = (h.kind, UInt32(Int(h.dep) + shift))
                ($0.walk.arr, $0.walk.durationS) = ($0.walk.dep + UInt32(max(0, h.durationS)), h.durationS)
                $0.walk.distanceM = h.distanceM
                if h.door { $0.walk.door = .init() }
            }
        }
        let first = legs.first, last = legs.last
        let dep = first?.walkLeg?.dep ?? (first?.ride.onboard == true ? j.said.leave : first?.ride.from.dep) ?? 0
        return say(legs, dep: dep, arr: last?.walkLeg?.arr ?? last?.ride.to.arr ?? 0, stays: stays(j.said, legs.count))
    }

    /// The journeys of a question of the rules.
    static func asked(_ question: String) -> [Kante_V1_HeldJourney] {
        Kante_V1_RefreshRequest(words: question)?.journeys ?? []
    }
    /// An engine that is asked so.
    static func refresh(
        _ answer: @escaping @Sendable ([Kante_V1_HeldJourney]) async throws -> Kante_V1_RefreshResponse
    ) -> @Sendable (String) async throws -> String {
        { try await answer(asked($0)).words }
    }
    static func refresh(_ journeys: [Kante_V1_HeldJourney], _ trips: [Kante_V1_Trip]) -> Kante_V1_RefreshResponse {
        .with { ($0.trips, $0.said, $0.realtime) = (trips, journeys.map { held($0, trips) }, true) }
    }
}

nonisolated extension Kante_V1_HeldJourney {
    /// The trips it is asked for on.
    var trips: [String] {
        legs.compactMap { if case .ride(let r)? = $0.kind { "\(r.tripID)|\(r.serviceDate)" } else { nil } }
    }
}

nonisolated extension JourneyTimeline {
    /// What the engine is asked of all of it, whenever it runs.
    var question: String { ask(now: 0, whole: true)?.requests.first?.question ?? "" }
    var asked: Kante_V1_HeldJourney { SaidStandIn.asked(question).first ?? .init() }
    /// It is asked for now.
    func isDue(_ now: Double, early: Bool = false) -> Bool {
        ask(now: now, early: early)?.requests.isEmpty == false
    }

    /// The engine has answered this; nil: no answer came. `lay` follows.
    mutating func take(answer: Kante_V1_RefreshResponse?, at: Double) {
        if let heard = Self.heard(answer?.words, of: [self], now: at)[0] { take(heard.shown) }
    }
    /// The engine has been asked, if it is time for that, and has these trips; nil: no answer came.
    mutating func hear(_ trips: [Kante_V1_Trip]?, at: Double) {
        guard isDue(at) else { return }
        take(answer: trips.map { SaidStandIn.refresh([asked], $0) }, at: at)
        lay(now: at)
    }
    /// The engine has this trip for leg `n` of a ride, and says what the journey is by it. `lay` follows.
    mutating func hear(_ trip: Kante_V1_Trip, ride: Int, leg n: Int, at: Date) {
        let trip = own(trip, ride, n)
        take(answer: SaidStandIn.refresh([asked], [trip]), at: at.timeIntervalSince1970)
    }
    /// The same of an engine that says nothing by it.
    mutating func apply(_ trip: Kante_V1_Trip, ride: Int, leg n: Int, at: Date) {
        let trip = own(trip, ride, n)
        take(answer: .with { ($0.trips, $0.realtime) = ([trip], true) }, at: at.timeIntervalSince1970)
    }
    private func own(_ trip: Kante_V1_Trip, _ ride: Int, _ n: Int) -> Kante_V1_Trip {
        var trip = trip
        (trip.tripID, trip.serviceDate) = (rides[ride].legs[n].tripID, rides[ride].legs[n].serviceDate)
        return trip
    }
}

nonisolated extension AwaitedJourney {
    mutating func hear(_ trips: [Kante_V1_Trip], at: Double) {
        guard timeline.isDue(at, early: true) else { return }
        let answer = SaidStandIn.refresh([timeline.asked], trips)
        if let heard = JourneyTimeline.heard(answer.words, of: [timeline], now: at)[0] { take(heard.shown, now: at) }
    }
}

nonisolated extension JourneyEngine {
    /// One that knows its trips from `trip`, and says of a journey what follows from those.
    init(
        known: @escaping @Sendable () -> Kante_V1_Meta?,
        ready: @escaping @Sendable () async -> Kante_V1_Meta?,
        plan: @escaping @Sendable (Kante_V1_PlanRequest) async throws -> Kante_V1_PlanResponse,
        walk: @escaping @Sendable (Kante_V1_WalkRequest) async throws -> Kante_V1_Walk,
        trip: @escaping @Sendable (Kante_V1_TripRequest) async throws -> Kante_V1_Trip,
        reverse: @escaping @Sendable (Kante_V1_ReverseRequest) async throws -> Kante_V1_Place = { _ in
            throw KanteError(reason: .down)
        }
    ) {
        self.init(
            known: known,
            ready: ready,
            plan: {
                var answer = try await plan($0)
                answer.journeys = answer.journeys.map { SaidStandIn.said($0) }
                return answer
            },
            walk: walk,
            trip: trip,
            reverse: reverse,
            refresh: SaidStandIn.refresh { try await Self.refresh($0, trip) }
        )
    }
    /// The engine is down where it has none of the trips for that; one it refuses it does not know.
    static func refresh(
        _ journeys: [Kante_V1_HeldJourney],
        _ trip: @Sendable (Kante_V1_TripRequest) async throws -> Kante_V1_Trip
    ) async throws -> Kante_V1_RefreshResponse {
        var seen: Set<String> = [], found: [Kante_V1_Trip] = [], lost: Error?
        for case .ride(let r)? in journeys.flatMap(\.legs).map(\.kind)
            where seen.insert(r.tripID + r.serviceDate).inserted
        {
            do {
                var t = try await trip(.with { ($0.id, $0.date) = (r.tripID, r.serviceDate) })
                (t.tripID, t.serviceDate) = (r.tripID, r.serviceDate)
                found.append(t)
            } catch { if (error as? KanteError)?.reason != .refused { lost = error } }
        }
        if found.isEmpty, let lost { throw lost }
        return SaidStandIn.refresh(journeys, found)
    }
}
