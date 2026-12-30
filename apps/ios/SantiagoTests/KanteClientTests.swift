// LOGIC_TEST
import XCTest
@testable import Santiago

/// How long the engine's client waits, and what it keeps of what the engine said of itself.
final class KanteClientTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    func testMatchingPublicGrantsUseTheSameEligibilityOnEveryPlatform() throws {
        struct Point: Decodable {
            let id: String?, name: String?, exact: Bool?, positioned: Bool?

            var place: Kante_V1_PlaceRef {
                .with { p in
                    if let id { p.id = id }
                    if let name { p.name = name }
                    p.exact = exact == true
                    if positioned == true { p.pos.latE7 = 470_000_000; p.pos.lonE7 = 80_000_000 }
                }
            }
        }
        struct Grant: Decodable {
            let name: String, source: Kante_V1_PlanRequest.PlanGrant, from: Point, to: Point
            let via: [Point]?, wanted: Bool?, allow: Bool
        }
        for item in try RepoFiles.json("shared/plan-privacy.json", as: [Grant].self) {
            let request = Kante_V1_PlanRequest.with { request in
                request.page = "next"
                request.from = item.from.place
                request.to = item.to.place
                request.via = (item.via ?? []).map { point in .with { $0.place = point.place } }
                if item.wanted == true { request.choose.wanted.rides = "r" }
            }
            XCTAssertEqual(request.eligible(for: item.source), item.allow, item.name)
            // No iOS selection issues directory grants. Neither path may send these positions.
            if item.source == .directory {
                XCTAssertFalse(request.canFetchPlanFiles(linked: false), item.name)
                XCTAssertFalse(request.canFetchPlanFiles(linked: true), item.name)
            } else {
                XCTAssertEqual(request.canFetchPlanFiles(linked: item.source == .link), item.allow, item.name)
            }
        }
    }

    func testAStationPageLosesPermissionWhenItsViaOrPayloadChanges() throws {
        var request = publicTrip
        request.page = "later"
        request.via = [.with { $0.place.id = "st:Zug" }, .with { $0.place.id = "st:Olten" }]
        XCTAssertTrue(request.canFetchPlanFiles(linked: false))
        #if !canImport(KanteEngine)
            Rules.$isShut.withValue(true) {
                XCTAssertFalse(request.canFetchPlanFiles(linked: true))
            }
        #endif
        request.via[1].place.heading = 0
        XCTAssertFalse(request.canFetchPlanFiles(linked: true))
        request.via[1].place.clearHeading()
        request.via[0] = try Kante_V1_Via(serializedBytes: request.via[0].serializedData() + Data([0x0A, 1, 65]))
        XCTAssertFalse(request.canFetchPlanFiles(linked: true))
        request.via = []
        request.to = try Kante_V1_PlaceRef(serializedBytes: request.to.serializedData() + Data([0x78, 1]))
        XCTAssertFalse(request.canFetchPlanFiles(linked: false))
    }

    /// The engine over the wire, which can be slow or away.
    private nonisolated final class Wire: URLProtocol {
        struct State {
            var isOff = false
            /// Its answers come in this many pieces, one every 40 ms; nil: a byte at a time, without end.
            var pieces: Int? = 1
            var validTo = "2026-12-12"
            var asked: [String] = [], cancelled: [String] = []
            /// So many pieces were sent.
            var sent = 0
        }
        private static let lock = NSLock()
        /// By the engine's host: each test has its own, so that a call one of them leaves behind is not counted by the next.
        nonisolated(unsafe) private static var states: [String: State] = [:]
        static func state(_ host: String) -> State {
            lock.withLock { states[host] ?? State() }
        }
        static func change(_ host: String, _ change: (inout State) -> Void) {
            lock.withLock { change(&states[
                host,
                default: State()
            ]) }
        }
        private func note(_ change: (inout State) -> Void) {
            Self.change(host, change)
        }
        private var host: String { request.url!.host()! }

        private let own = NSLock()
        private var _isOver = false
        private var isOver: Bool { get { own.withLock { _isOver } } set { own.withLock { _isOver = newValue } } }
        private var method: String { request.url!.lastPathComponent }

        override class func canInit(with request: URLRequest) -> Bool {
            true
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest {
            request
        }
        override func stopLoading() {
            if !isOver { note { $0.cancelled.append(method) } }
            isOver = true
        }
        override func startLoading() {
            note { $0.asked.append(method) }
            let state = Self.state(host)
            if state.isOff {
                isOver = true
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                return
            }
            client?.urlProtocol(
                self,
                didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                            headerFields: ["Content-Type": "application/grpc-web+proto"])!,
                cacheStoragePolicy: .notAllowed
            )
            func frame(_ flag: UInt8,
                       _ d: Data) -> Data
            {
                Data([flag]) + withUnsafeBytes(of: UInt32(d.count).bigEndian) { Data($0) } + d
            }
            guard let pieces = state.pieces else { return send { _ in Data([0]) } }
            let meta = Kante_V1_Meta.with { $0.validTo = state.validTo }
            let whole = frame(
                0,
                (method == "GetMeta" ? try? meta.serializedData() : try? Kante_V1_Formation().serializedData()) ??
                    Data()
            ) + frame(0x80, Data("grpc-status: 0\r\n".utf8))
            let size = whole.count / pieces + 1
            send { n in
                n * size < whole.count ? whole.subdata(in: n * size ..< min(whole.count, (n + 1) * size)) : nil
            }
        }
        /// A piece every 40 ms until there is none, or nobody waits for it any more.
        private func send(_ n: Int = 0, _ piece: @escaping @Sendable (Int) -> Data?) {
            if isOver { return }
            guard let d = piece(n) else {
                isOver = true
                client?.urlProtocolDidFinishLoading(self)
                return
            }
            client?.urlProtocol(self, didLoad: d)
            note { $0.sent += 1 }
            nonisolated(unsafe) let wire = self // (one piece after the other, and `isOver` has its lock)
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(40)) { wire.send(n + 1, piece) }
        }
    }

    private nonisolated final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var _t = 1000.0
        var t: Double { get { lock.withLock { _t } } set { lock.withLock { _t = newValue } } }
    }
    private let clock = Clock()
    private let host = "\(UUID().uuidString.lowercased()).test"
    private var wire: Wire.State { Wire.state(host) }

    private func client(limit: Double = 20, local: LocalEngine? = nil) -> KanteClient {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [Wire.self]
        return KanteClient(
            baseURL: URL(string: "https://\(host)")!,
            session: URLSession(configuration: c),
            local: local,
            limit: { _ in limit },
            clock: { [clock] in clock.t }
        )
    }

    private var publicTrip: Kante_V1_PlanRequest {
        .with { $0.from.id = "st:Bern"; $0.from.exact = true; $0.to.id = "st:Thun" }
    }

    func testPrivateRequestsNeverGoOverTheWireWithoutALocalEngine() async throws {
        let c = client()
        var trip = publicTrip
        trip.from.exact = false
        _ = try? await c.plan(trip)
        trip = publicTrip
        trip.choose.wanted.rides = "st:Bern|1|st:Thun|IC"
        _ = try? await c.plan(trip)
        let incoming = trip
        trip = publicTrip
        trip.from.pos.latE7 = 469_500_000
        _ = try? await c.plan(trip)
        _ = try? await c.plan(trip, linked: true)
        trip.page = "later"
        _ = try? await c.plan(trip)
        trip = publicTrip
        trip.to.name = "Home"
        _ = try? await c.plan(trip)
        trip = publicTrip
        trip.via = [.with { $0.place.pos.lonE7 = 74_000_000 }]
        _ = try? await c.plan(trip)
        _ = try? await c.planWalk(.with { $0.from = trip.via[0].place })
        _ = try? await c.refresh([.with { $0.legs = [.with { $0.walk.distanceM = 121 }] }])
        var unknown = Kante_V1_HeldJourney.with { $0.legs = [.with { $0.ride.tripID = "ride" }] }
        unknown.said.first = try Kante_V1_SaidChange(serializedBytes: Data([0x78, 1]))
        _ = try? await c.refresh([unknown])
        unknown.said.first = .init()
        unknown.said.first.stationWalk.board.pos = try Kante_V1_Coord(serializedBytes: Data([0x78, 1]))
        _ = try? await c.refresh([unknown])
        _ = try? await c.cachedVehicles(.with { $0.bbox.southWest.latE7 = 469_500_000 })
        let point = trip.via[0].place.pos
        _ = try? await c.due(.with { $0.near = point })
        _ = try? await c.identify(.with { $0.pos = point })
        _ = try? await c.reverse(.with { $0.pos = point })
        _ = try? await c.reverse(.with { $0.station = "st:Bern"; $0.pos = point })
        _ = try? await c.due(.with { $0.station = "st:Bern" })
        _ = try? await c.match(.with { $0.from = "st:Bern" })
        XCTAssertEqual(wire.asked, [])
        _ = try? await c.plan(publicTrip)
        _ = try? await c.plan(incoming, linked: true)
        _ = try? await c.reverse(.with { $0.station = "st:Bern" })
        _ = try? await c.search(.with { $0.q = "Bern" })
        _ = try? await c.reach(.init())
        _ = try? await c.departures(.with { $0.station = "st:Bern" })
        _ = try? await c.vehicles(.init())
        _ = try? await c.liveTrip(.init())
        XCTAssertTrue(wire.asked.isEmpty)
        await c.ready()
        _ = try await c.formation(.init())
        XCTAssertEqual(wire.asked, ["GetMeta", "GetFormation"])
    }

    func testAnAvailableServerCannotReceiveUnansweredLocalQueries() async {
        let world = LocalEngineTests.World(), local = await world.opened()
        let c = client(local: local)
        world.change {
            $0.replies = [
                "Search": .done(Data([0xff]), isLive: false),
                "Plan": .none,
                "Vehicles": .done(Data(), isLive: false),
                "Reverse": .refused(KanteError.notFound, "unknown"),
                "Reach": .notYet
            ]
        }
        let search = try? await c.search(.with { $0.q = "Bern" })
        let plan = try? await c.plan(publicTrip)
        let vehicles = try? await c.vehicles(.init())
        let reverse = try? await c.reverse(.with { $0.station = "st:Bern" })
        let reach = try? await c.reach(.init())
        XCTAssertNil(search)
        XCTAssertNil(plan)
        XCTAssertNil(vehicles)
        XCTAssertNil(reverse)
        XCTAssertNil(reach)
        XCTAssertEqual(world.now.asked, ["Search", "Plan", "Vehicles", "Reverse", "Reach"])
        XCTAssertTrue(wire.asked.isEmpty)
    }

    func testPublicAndPrivateRidesStayLocalWithoutTheEngine() async {
        let c = client(), held = Journey(Fx.direct("held", dep: 10)).asked()
        let trip = Kante_V1_TripRequest.with { $0.id = "trip-held"; $0.date = "2026-12-08" }
        _ = try? await c.refresh([held])
        _ = try? await c.cachedTrip(trip)
        _ = try? await c.cachedTrip(trip, liveOnly: true)
        XCTAssertEqual(wire.asked, [])
        _ = try? await c.trip(trip)
        await c.ready()
        XCTAssertEqual(wire.asked, ["GetMeta"])
    }

    // MARK: How long it waits

    /// A byte now and then keeps the pause short for ever: the whole answer has a limit too, and the request ends with it.
    func testAnAnswerThatOnlyTricklesEnds() async {
        Wire.change(host) { $0.pieces = nil }
        do {
            _ = try await client(limit: 0.3).formation(.init())
            XCTFail("there was no answer")
        } catch { XCTAssertEqual((error as? KanteError)?.reason, .down) }
        // (counted in what came, 40 ms each: where the Mac stands still, so does the wire)
        XCTAssertLessThan(wire.sent, 125, "not after 5 s and more")
        await eventually { wire.cancelled.contains("GetFormation") }
        XCTAssertTrue(wire.cancelled.contains("GetFormation"), "nothing goes on in the background")
    }

    func testASlowAnswerIsWaitedFor() async throws {
        Wire.change(host) { $0.pieces = 6 }
        let answer = try await client().meta()
        XCTAssertEqual(answer.validTo, "2026-12-12")
    }

    func testTheLimitIsGenerous() {
        XCTAssertEqual([15, 8, 4, 2.5].map { KanteClient.limit(pause: $0) }, [45, 24, 12, 10])
    }

    // MARK: What the engine says of itself

    private var askedMeta: Int { wire.asked.count { $0 == "GetMeta" } }

    func testWhatItSaysOfItselfIsAskedAgainAfterHalfADay() async {
        let c = client(), first = await c.ready()
        XCTAssertEqual(first?.validTo, "2026-12-12")
        Wire.change(host) { $0.validTo = "2027-12-11" }
        clock.t += KanteClient.metaS - 1
        let kept = await c.ready()
        XCTAssertEqual(kept?.validTo, "2026-12-12")
        XCTAssertEqual(askedMeta, 1)
        clock.t += 1
        let new = await c.ready()
        XCTAssertEqual(new?.validTo, "2027-12-11")
        XCTAssertEqual(askedMeta, 2)
    }

    func testTheOldOneStaysWhileNoNewOneComes() async {
        let c = client()
        await c.ready()
        clock.t += KanteClient.metaS
        Wire.change(host) { $0.isOff = true }
        for _ in 0 ..< 2 {
            let old = await c.ready()
            XCTAssertEqual(old?.validTo, "2026-12-12")
        }
        XCTAssertEqual(askedMeta, 2, "then it rests for half a minute")
        Wire.change(host) { ($0.isOff, $0.validTo) = (false, "2027-12-11") }
        clock.t += KanteClient.retryS
        let new = await c.ready()
        XCTAssertEqual(new?.validTo, "2027-12-11")
    }

    /// Nobody asks for it by itself for days: any answer does.
    func testAnyAnswerAsksAgainForAnOldOne() async throws {
        let c = client()
        await c.ready()
        _ = try await c.formation(.init())
        XCTAssertEqual(askedMeta, 1)
        Wire.change(host) { $0.validTo = "2027-12-11" }
        clock.t += KanteClient.metaS
        _ = try await c.formation(.init())
        await eventually { c.knownMeta?.validTo == "2027-12-11" }
        XCTAssertEqual(c.knownMeta?.validTo, "2027-12-11")
        XCTAssertEqual(askedMeta, 2)
    }
}
