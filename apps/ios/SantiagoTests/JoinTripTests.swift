// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// Joining a friend's trip from another start (apps/web/src/join-trip.ts, apps/web/tests/test_engine_journeys.mts).
final class JoinTripTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private let t = 1_796_025_600, stops = 40
    private let home = CLLocationCoordinate2D(latitude: 46.5, longitude: 7), dest = JourneyEnd(
        title: "End",
        latitude: 47.2,
        longitude: 7.5
    )
    private var calls: [Kante_V1_StopCall] {
        (0 ..< stops).map { k in Fx.call(
            UInt32(k),
            "S\(k)",
            id: "st:S\(k)",
            arr: UInt32(t + 3600 + k * 120),
            dep: UInt32(t + 3600 + k * 120),
            quay: "q\(k)"
        ) }
    }
    private var friend: Journey {
        var leg = Fx.ride("ic", line: Fx.ic, headsign: "Brig", from: calls[10], to: calls[stops - 1])
        leg.ride.otherWays = [.with { $0.walkS = 60 }]
        return Journey(Fx.journey("friend", [leg]))
    }
    private nonisolated func single(_ id: String, trip: String, dep: Int, to: Kante_V1_StopCall) -> Kante_V1_Journey {
        Fx.journey(
            id,
            [Fx.ride(trip, line: Fx.s3, headsign: "x", from: Fx.call(90, "Home", id: "st:h", dep: UInt32(dep)), to: to)]
        )
    }

    /// Notes what was asked, and how many at a time.
    private actor Log {
        var asked: [Kante_V1_PlanRequest] = [], busy = 0, most = 0, sent = 0
        /// The first ones wait until so many are under way.
        private var together: Int, held: [CheckedContinuation<Void, Never>] = []
        init(together: Int = 0) {
            self.together = together
        }
        func hold() async {
            if busy >= together {
                together = 0
                held.forEach { $0.resume() }
                held = []
            } else { await withCheckedContinuation { held.append($0) } }
        }
        /// Returns the number of the request.
        func start(_ r: Kante_V1_PlanRequest) -> Int {
            (busy, sent) = (busy + 1, sent + 1)
            most = max(most, busy)
            asked.append(r)
            return sent
        }
        func end() {
            busy -= 1
        }
    }
    private nonisolated enum Way { case bus, down, refused, everyFourthDown }
    private func planner(_ log: Log, way: Way = .bus, solo: Int? = nil, trips: Bool = true,
                         refresh: (@Sendable ([Kante_V1_HeldJourney]) async throws -> Kante_V1_RefreshResponse)? = nil)
        -> JoinPlanner
    {
        let calls = calls, t = t
        let bus: @Sendable (Kante_V1_StopCall, Int) -> Kante_V1_Journey = { [self] c, by in
            var to = c
            (to.arr, to.aimedArr) = (UInt32(by), UInt32(by))
            return single("bus", trip: "bus", dep: by - 600, to: to)
        }
        let alone = single(
            "solo",
            trip: "r1",
            dep: solo ?? t + 1800,
            to: Fx.call(91, "End", id: "st:e", arr: UInt32((solo ?? t + 1800) + 1800))
        )
        return JoinPlanner(plan: { r in
            let n = await log.start(r)
            await log.hold()
            try? await Task.sleep(for: .milliseconds(1))
            await log.end()
            guard let c = calls.first(where: { $0.quay.stationID == r.to.id }) else {
                if !trips { throw KanteError(reason: .down) }
                return .with { $0.journeys = [alone] }
            }
            if way == .down || (way == .everyFourthDown && n % 4 == 0) { throw KanteError(reason: .down) }
            if way == .refused { throw KanteError(reason: .refused) }
            return .with { $0.journeys = [bus(c, Int(r.time))] }
        }, walk: { _ in throw KanteError(reason: .refused) }, trip: { _ in
            if !trips { throw KanteError(reason: .down) }
            return .with { $0.calls = calls }
        }, refresh: SaidStandIn.refresh(refresh ?? { SaidStandIn.refresh($0, []) }))
    }
    private func join(_ p: JoinPlanner, _ their: Journey? = nil) async throws -> JoinPlanner.Answer? {
        try await p.ways(
            from: home,
            to: dest,
            friend: their ?? friend,
            options: .with { $0.maxWalkMin = 20 },
            now: Double(t)
        )
    }

    /// The engine is asked how they run now before they are offered: at most 100 legs at a time, and what cannot be made is left out.
    func testTheWaysGoByTheTrainsAsTheyRun() async throws {
        final class Asked: @unchecked Sendable { var legs: [Int] = []; let lock = NSLock() }
        let asked = Asked(), t = UInt32(t)
        func ways(_ change: @escaping @Sendable (inout Kante_V1_Trip) -> Void) async throws -> JoinPlanner.Answer? {
            asked.legs = []
            return try await join(planner(Log()) { journeys in
                asked.lock.withLock { asked.legs.append(journeys.reduce(0) { $0 + $1.legs.count }) }
                var ic = Kante_V1_Trip.with { $0.tripID = "ic"; $0.serviceDate = "2026-12-08" }
                change(&ic)
                return SaidStandIn.refresh(journeys, [ic])
            })
        }
        let calls = calls, plain = try await ways { $0.calls = calls }, a = try XCTUnwrap(plain)
        XCTAssertGreaterThan(asked.legs.count, 0)
        XCTAssertLessThanOrEqual(asked.legs.max() ?? 0, 100)
        XCTAssertGreaterThanOrEqual(asked.legs.reduce(0, +), stops)
        XCTAssertTrue(a.list.allSatisfy { !$0.rides.contains { $0.said == nil } || $0.id == "solo" })
        let off = try await ways { $0.calls = calls; $0.cancelled = true }
        XCTAssertEqual(off?.list.map(\.id), ["solo"], "their train does not run")
        let late = try await ways { trip in
            trip.calls = calls.map { c in
                var c = c
                (c.arr, c.dep, c.live) = (c.arr + 300, c.dep + 300, true)
                return c
            }
        }
        let first = try XCTUnwrap(late?.list.first), was = try XCTUnwrap(a.list.first)
        XCTAssertEqual(first.id, was.id)
        XCTAssertEqual(late?.meetings[first.id]?.at, (a.meetings[was.id]?.at).map { $0 + 300 })
        XCTAssertGreaterThan(late?.meetings[first.id]?.at ?? 0, Double(t))
    }

    /// The friend's trip with a second train, after half an hour at the change.
    private func changing(cancelled: Bool = false) -> Journey {
        let first = friend.api.legs[0], arr = Int(first.ride.to.arr)
        var second = Fx.ride(
            "s3",
            line: Fx.s3,
            headsign: "x",
            from: Fx.call(1, "S39", id: "st:S39", dep: UInt32(arr + 1800)),
            to: Fx.call(2, "End", id: "st:e", arr: UInt32(arr + 3600))
        )
        second.ride.cancelled = cancelled
        return Journey(SaidStandIn.said(Fx.journey("friend", [first, second]), stays: [(leg: 1, s: 600)]))
    }

    /// The engine does not say how they run now: what was said of the friend's trip counts still, of each of its trains.
    func testWhatWasSaidOfTheirTripIsKept() async throws {
        let down: @Sendable ([Kante_V1_HeldJourney]) async throws -> Kante_V1_RefreshResponse = { _ in
            throw KanteError(reason: .down)
        }
        let found = try await join(planner(Log(), refresh: down), changing()), a = try XCTUnwrap(found)
        let way = try XCTUnwrap(a.list.first { $0.id.hasPrefix("join:ic:") })
        XCTAssertEqual(way.rides.map(\.leg), [0, 1, 2])
        XCTAssertEqual(way.api.said.rides.map(\.firstLeg), [0, 1, 2])
        XCTAssertEqual(way.api.said.rides.map(\.lastLeg), [0, 1, 2])
        XCTAssertFalse(way.rides.contains { $0.said == nil })
        XCTAssertEqual(way.api.said.changes.map(\.stayS), [0, 600])
        XCTAssertNil(way.saidChange(to: 1), "nobody has said anything of the change to their train")
        XCTAssertEqual(way.saidChange(to: 2)?.level, .ok)
        XCTAssertEqual(way.api.said.leave, way.api.dep)
        // their second train is cancelled: no way with it, whoever boards the first
        let off = try await join(planner(Log(), refresh: down), changing(cancelled: true))
        XCTAssertEqual(off?.list.map(\.id), ["solo"])
    }

    /// A way nobody could check comes after what is known to run, and pushes none of it out.
    func testAWayNobodyCouldCheckIsNotPreferred() async throws {
        let none = try await join(planner(Log()) { _ in throw KanteError(reason: .down) }), a = try XCTUnwrap(none)
        XCTAssertEqual(a.list.first?.id, "solo")
        XCTAssertGreaterThan(a.list.count, 1)
        XCTAssertTrue(a.meetings.values.allSatisfy { !$0.isChecked && $0.text.hasSuffix("Live times unavailable") })
        // an answer by the timetable alone checks nothing either
        let planned = try await join(planner(Log()) { j in
            var r = SaidStandIn.refresh(j, [])
            r.realtime = false
            return r
        })
        XCTAssertEqual(planned?.list.first?.id, "solo")
        // some of them checked: those first
        let part = try await join(planner(Log()) { j in
            var r = SaidStandIn.refresh(j, [])
            for i in r.said.indices where i % 2 == 0 { r.said[i] = .init() }
            return r
        }), b = try XCTUnwrap(part)
        let sure = b.list.compactMap { b.meetings[$0.id]?.isChecked }
        XCTAssertEqual(sure, sure.sorted { $0 && !$1 })
        XCTAssertEqual(Set(sure), [true, false])
    }

    func testEveryStopIsTriedSixAtATime() async throws {
        let log = Log(together: 6), a = try await join(planner(log)), r = try XCTUnwrap(a)
        let most = await log.most, asked = await log.asked.count
        XCTAssertEqual(most, 6)
        XCTAssertEqual(asked, stops)
        XCTAssertFalse(r.meetings.isEmpty)
        let first = r.list[0], m = r.meetings[first.id]!
        XCTAssertTrue(first.id.hasPrefix("join:ic:"))
        XCTAssertEqual(first.rides.map { $0.legs[0].tripID }, ["bus", "ic"])
        XCTAssertEqual(first.rides[1].legs[0].otherWays.count, 0, "their other ways start at their stop")
        XCTAssertEqual(m.until, Double(friend.arr))
        XCTAssertTrue(m.offered)
    }

    func testAnEngineThatIsDown() async throws {
        do { _ = try await join(planner(Log(), trips: false)); XCTFail("an error, not no connection")
        } catch let e as KanteError { XCTAssertEqual(
            e.reason,
            .down
        ) }
        let log = Log(), a = try await join(planner(log, way: .down))
        XCTAssertEqual(a?.list.map(\.id), ["solo"], "ways together lost, the way alone answered")
        let sent = await log.sent
        XCTAssertLessThanOrEqual(sent, 14, "not every stop is asked of an engine that is down")
        let some = try await join(planner(Log(), way: .everyFourthDown))
        XCTAssertEqual(some?.meetings.isEmpty, false)
    }

    func testNoneCaught() async throws {
        let alone = try await join(planner(Log(), way: .refused))
        XCTAssertEqual(alone?.list.map(\.id), ["solo"])
        let gone = try await join(planner(Log(), way: .refused, solo: t - 60))
        XCTAssertNil(gone, "planned from now then")
    }

    /// From where they stand, and at once.
    func testWhereNobodyIsMetItIsPlannedFromNow() async throws {
        let log = Log()
        let engine = JourneyEngine(known: { nil }, ready: { nil }, plan: { r in
            _ = await log.start(r)
            return .init()
        }, walk: Self.none, trip: Self.none, reverse: Self.none, refresh: Self.none)
        let trip = JourneyTrip(
            from: JourneyEnd(title: "Here", at: home),
            to: dest,
            query: .init(),
            options: .init(),
            friend: friend
        )
        _ = try await trip.plan(engine, now: Date(timeIntervalSince1970: Double(t)))
        let asked = await log.asked
        XCTAssertTrue(asked.contains { $0.arriveBy })
        XCTAssertEqual(asked.last?.arriveBy, false)
        XCTAssertTrue(asked.allSatisfy { $0.from.hasPos })
    }
    private nonisolated static func none<Q: Sendable, A: Sendable>(_: Q) async throws -> A {
        throw KanteError(reason: .refused)
    }
}
