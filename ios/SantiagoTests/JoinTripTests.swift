// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// Joining a friend's trip from another start (src/join-trip.ts, tools/test_engine_journeys.mts).
final class JoinTripTests: XCTestCase {
    private let t = 1_796_025_600, stops = 40
    private let home = CLLocationCoordinate2D(latitude: 46.5, longitude: 7), dest = JourneyEnd(title: "End", latitude: 47.2, longitude: 7.5)
    private var calls: [Kante_V1_StopCall] {
        (0..<stops).map { k in Fx.call(UInt32(k), "S\(k)", id: "st:S\(k)", arr: UInt32(t + 3600 + k * 120), dep: UInt32(t + 3600 + k * 120), quay: "q\(k)") }
    }
    private var friend: Journey {
        var leg = Fx.ride("ic", line: Fx.ic, headsign: "Brig", from: calls[10], to: calls[stops - 1])
        leg.ride.otherWays = [.with { $0.walkS = 60 }]
        return Journey(Fx.journey("friend", [leg]))
    }
    private nonisolated func single(_ id: String, trip: String, dep: Int, to: Kante_V1_StopCall) -> Kante_V1_Journey {
        Fx.journey(id, [Fx.ride(trip, line: Fx.s3, headsign: "x", from: Fx.call(90, "Home", id: "st:h", dep: UInt32(dep)), to: to)])
    }

    /// Notes what was asked, and how many at a time.
    private actor Log {
        var asked: [Kante_V1_PlanRequest] = [], busy = 0, most = 0, sent = 0
        /// The first ones wait until so many are under way.
        private var together: Int, held: [CheckedContinuation<Void, Never>] = []
        init(together: Int = 0) { self.together = together }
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
        func end() { busy -= 1 }
    }
    private nonisolated enum Way { case bus, down, refused, everyFourthDown }
    private func planner(_ log: Log, way: Way = .bus, solo: Int? = nil, trips: Bool = true) -> JoinPlanner {
        let calls = calls, t = t
        let bus: @Sendable (Kante_V1_StopCall, Int) -> Kante_V1_Journey = { [self] c, by in
            var to = c
            (to.arr, to.aimedArr) = (UInt32(by), UInt32(by))
            return single("bus", trip: "bus", dep: by - 600, to: to)
        }
        let alone = single("solo", trip: "r1", dep: solo ?? t + 1800, to: Fx.call(91, "End", id: "st:e", arr: UInt32((solo ?? t + 1800) + 1800)))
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
        })
    }
    private func join(_ p: JoinPlanner) async throws -> JoinPlanner.Answer? {
        try await p.ways(from: home, to: dest, friend: friend, options: .with { $0.maxWalkMin = 20 }, now: Double(t))
    }

    func testTheWaysWorthTheirTime() {
        func ranked(_ ways: [(Double, Double)]) -> [String] {
            JoinPlanner.rank(ways.map { .init(api: .init(), dep: -$0.0 * 60, togetherS: $0.1 * 60, meet: .init(), tripID: "") })
                .map { "\(Int($0.way.togetherS / 60))\($0.offered ? "" : " hidden")" }
        }
        XCTAssertEqual(ranked([(90, 211), (0, 111), (56, 190), (30, 173)]), ["111", "173", "190 hidden", "211 hidden"])
        XCTAssertEqual(ranked([(0, 32), (1, 111), (58, 173)]), ["111", "173"], "a minute later is not worth over an hour less together")
        XCTAssertEqual(ranked([(0, 60), (10, 60)]), ["60"], "no earlier start for the same time together")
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

    /// Their notices move with the legs before their ride; one for a leg no journey has stays such a one.
    func testNoticesMoveWithTheLegs() async throws {
        var api = friend.api
        api.alerts = [Fx.alert(.platformChange, leg: 0), Fx.alert(.platformChange, leg: UInt32.max)]
        let a = try await planner(Log()).ways(from: home, to: dest, friend: Journey(api), options: .with { $0.maxWalkMin = 20 }, now: Double(t)), first = try XCTUnwrap(a?.list.first)
        XCTAssertEqual(first.rides.map { $0.legs[0].tripID }, ["bus", "ic"])
        XCTAssertEqual(first.api.alerts.map(\.leg), [1, UInt32.max])
    }

    func testAnEngineThatIsDown() async throws {
        do { _ = try await join(planner(Log(), trips: false)); XCTFail("an error, not no connection") } catch let e as KanteError { XCTAssertEqual(e.reason, .down) }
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
}
