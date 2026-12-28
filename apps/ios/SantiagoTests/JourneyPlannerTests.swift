// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// Vias, the rides of a link, pages and planning from on board (apps/web/tests/test_engine_journeys.mts, apps/web/tests/test_via_plan.mts).
final class JourneyPlannerTests: XCTestCase {
    private let bern = CLLocationCoordinate2D(latitude: 46.948, longitude: 7.439), zurich = CLLocationCoordinate2D(
        latitude: 47.378,
        longitude: 8.54
    )
    private let pin = JourneyVia(
        place: JourneyEnd(title: "Pin", latitude: 47, longitude: 7.5, kanteID: "poi:1"),
        stayS: 900
    )
    private let olten = JourneyVia(
        place: JourneyEnd(title: "Olten", latitude: 47.35, longitude: 7.9, kanteID: "st:o"),
        stayS: 0
    )
    private let atEnd = KanteError(
        reason: .refused,
        code: 3,
        message: "engine: a via station or place is an end of the journey"
    )

    /// Answers from a list, and notes what was asked.
    private actor Engine {
        var asked: [Kante_V1_PlanRequest] = []
        let answer: @Sendable (Kante_V1_PlanRequest) throws -> Kante_V1_PlanResponse
        init(_ answer: @escaping @Sendable (Kante_V1_PlanRequest) throws -> Kante_V1_PlanResponse) {
            self.answer = answer
        }
        func plan(_ r: Kante_V1_PlanRequest) throws -> Kante_V1_PlanResponse {
            asked.append(r); return try answer(r)
        }
        nonisolated var planner: JourneyPlanner { JourneyPlanner(plan: { try await self.plan($0) }) }
        var stays: [UInt32?] { asked.map { $0.via.first?.stayS } }
    }
    private func request(
        via: JourneyVia? = nil,
        byPlace: Bool = true,
        options: Kante_V1_PlanOptions = .with { $0.maxWalkMin = 20 }
    ) -> Kante_V1_PlanRequest {
        JourneyPlanning.request(
            from: bern,
            to: zurich,
            toKanteID: nil,
            at: nil,
            arriveBy: false,
            options: options,
            via: via,
            viaByPlace: byPlace
        )
    }
    private func response(_ js: [Kante_V1_Journey], earlier: String? = nil,
                          later: String? = nil) -> Kante_V1_PlanResponse
    {
        .with { r in
            r.journeys = js
            if let earlier { r.earlier = earlier }
            if let later { r.later = later }
        }
    }

    // MARK: Vias

    func testAViaGoesAsAPlaceOrAsAStationToAnOlderEngine() {
        XCTAssertEqual(request(via: pin).via.first?.place.id, "", "only a station by its id")
        XCTAssertEqual(request(via: pin).via.first?.stayS, 900)
        XCTAssertEqual(request(via: olten).via.first?.place.id, "st:o")
        XCTAssertEqual(request(via: olten, byPlace: false).via.first?.station, "st:o")
        XCTAssertFalse(request(via: olten, byPlace: false).via.first!.hasPlace)
    }

    func testAViaTooCloseToAnEndIsLeftOutAndSaidSo() async throws {
        let js = [Fx.direct("a", dep: 10)], refusal = atEnd
        let e = Engine { r in
            if !r.via.isEmpty { throw refusal }; return .with { $0.journeys = js; $0.earlier = "e1" }
        }
        let found = try await e.planner.journeys(request(via: pin), lessOutside: false)
        let r = try XCTUnwrap(found)
        XCTAssertTrue(r.viaLeftOut)
        XCTAssertEqual(r.request.via.count, 1, "the pages before and after ask for it again")
        _ = try await e.planner.more(r, earlier: true, lessOutside: false)
        let stays = await e.stays, pages = await e.asked.map(\.page)
        XCTAssertEqual(stays, [900, nil, 900, nil])
        XCTAssertEqual(pages, ["", "", "e1", "e1"])
    }

    func testOneOfSeveralViasIsNotLeftOut() async throws {
        let both = JourneyVia.chain([pin, olten])!
        XCTAssertEqual(request(via: both).via.map(\.stayS), [pin.stayS, olten.stayS].map(UInt32.init))
        XCTAssertEqual(request(via: .chain([olten, olten])!, byPlace: false).via.map(\.station), ["st:o", "st:o"])
        for (message, says) in [("engine: a via station or place is an end of the journey", "A via stop is too close"),
                                (
                                    "engine: two via places in a row are within walking distance of each other: give them as one via",
                                    "Two via stops in a row"
                                )]
        {
            let refusal = KanteError(reason: .refused, code: 3, message: message), e = Engine { _ in throw refusal }
            do {
                _ = try await e.planner.journeys(request(via: both), lessOutside: false)
                XCTFail("refused")
            } catch { XCTAssertEqual(JourneyPlanner.viaRefusal(error)?.hasPrefix(says), true) }
            let asked = await e.asked.count
            XCTAssertEqual(asked, 1, "nor asked without them")
        }
        XCTAssertNil(JourneyPlanner.viaRefusal(KanteError(reason: .refused, code: 3, message: "engine: no such place")))
        let meta = Kante_V1_Meta.with { $0.features = ["via"] }
        XCTAssertEqual(JourneyTrip.viaBy(.chain([olten, olten])!, meta), .station)
        XCTAssertEqual(JourneyTrip.viaBy(both, meta), .none, "an older engine takes stations only")
    }

    func testOnlyTheCompanionLeavesTheViaOut() async throws {
        let a = Fx.direct("a", dep: 10), b = Fx.direct("b", dep: 40), refusal = atEnd
        let e = Engine { r in
            if r.options.maxWalkMin != 8 { return .with { $0.journeys = [a] } }
            if !r.via.isEmpty { throw refusal }
            return .with { $0.journeys = [b] }
        }
        let r = try await e.planner.journeys(request(via: pin), lessOutside: true)
        XCTAssertEqual(r?.list.map { "\($0.id):\($0.viaLeftOut)" }, ["a:false", "b:true"])
    }

    func testOnFootAllTheWayDoesNotGoByTheVia() {
        var res = response([Fx.direct("a", dep: 10)])
        res.walkOnly = Fx.journey("w", [Fx.walk(.direct, dep: Fx.at(0), arr: Fx.at(20))])
        XCTAssertNil(JourneyPlanning.result(
            answer: res,
            extra: nil,
            request: request(via: pin),
            lessOutside: false,
            shelter: .empty
        )?.walk)
        XCTAssertNotNil(JourneyPlanning.result(
            answer: res,
            extra: nil,
            request: request(),
            lessOutside: false,
            shelter: .empty
        )?.walk)
        XCTAssertNotNil(JourneyPlanning.result(
            answer: res,
            extra: nil,
            request: request(via: pin),
            lessOutside: false,
            shelter: .empty,
            leftOut: (true, false)
        )?.walk)
    }

    func testARefusalIsNoWayAndADayOutsideTheTimetableIsSaid() async throws {
        let none = try await Engine { _ in throw KanteError(reason: .refused, code: 5) }.planner.ask(request())
        XCTAssertNil(none)
        for error in [KanteError(reason: .refused, code: 11), KanteError(reason: .down)] {
            do {
                _ = try await Engine { _ in throw error }.planner.ask(request())
                XCTFail("thrown on")
            } catch let e as KanteError { XCTAssertEqual(e.reason, error.reason) }
        }
    }

    func testTheCompanionOfLessOutsideNotForASendersOptions() async throws {
        let js = [Fx.direct("a", dep: 10)], e = Engine { _ in .with { $0.journeys = js } }
        let options = Kante_V1_PlanOptions.with { $0.maxWalkMin = 15; $0.transferMarginS = 60 }
        _ = try await e.planner.journeys(request(options: options), lessOutside: true)
        let asked = await e.asked.map { [Int($0.options.maxWalkMin), Int($0.options.transferMarginS)] }
            .sorted { $0[0] > $1[0] }
        XCTAssertEqual(asked, [[15, 60], [8, 180]])
        _ = try await e.planner.journeys(request(options: options), lessOutside: true, asSent: true)
        let n = await e.asked.count
        XCTAssertEqual(n, 3)
    }

    // MARK: The rides of a link

    private func trips(_ id: String, _ names: [String], dep: Int, mode: Kante_V1_Mode = .rail) -> Kante_V1_Journey {
        Fx.journey(id, names.enumerated().map { i, n in
            Fx.ride(
                n,
                line: Fx.line(n, category: n.hasPrefix("bus") ? "B" : "IC", mode: n.hasPrefix("bus") ? .bus : .rail),
                headsign: "Z",
                from: Fx.call(1, "A\(i)", label: "1", dep: Fx.at(dep + i * 20)),
                to: Fx.call(2, "A\(i + 1)", label: "1", arr: Fx.at(dep + i * 20 + 15))
            )
        })
    }

    func testTheSharedRidesAreShownFirst() {
        let quick = trips("quick", ["x"], dep: 0), theirs = trips("theirs", ["ic1", "ic2"], dep: 10), more = trips(
            "more",
            ["bus1", "ic1", "ic2"],
            dep: 5
        )
        func shared(_ js: [Kante_V1_Journey], _ want: PlanResult.Wanted) -> PlanResult? {
            JourneyPlanning.result(
                answer: response(js),
                extra: nil,
                request: request(),
                lessOutside: false,
                shelter: .empty,
                wanted: want
            )
        }
        let key = Journey.ridesKey(theirs)
        XCTAssertEqual(shared([quick, theirs, more], .init(rides: key))?.best.id, "theirs")
        XCTAssertEqual(
            shared([quick, theirs], .init(rides: SharedJourney.ridesKey(key)))?.shared?.id,
            "theirs",
            "by its short key"
        )
        XCTAssertEqual(shared([quick, more], .init(rides: key))?.shared?.id, "more", "with another ride before")
        let core = shared([quick, more], .init(rides: "bus9|2026-12-08|1|2 " + key, core: key))
        XCTAssertEqual(core?.shared?.id, "more", "the long ones, with another bus to them")
        let gone = shared([quick], .init(rides: key))
        XCTAssertEqual(gone?.best.id, "quick")
        XCTAssertTrue(gone!.isSharedMissing)
    }

    func testAPageThatHasTheSharedRidesShowsThem() async throws {
        let theirs = trips("theirs", ["ic1"], dep: -30), now = trips("now", ["x"], dep: 0)
        let e = Engine { r in
            .with { $0.journeys = r.page.isEmpty ? [now] : [theirs]; if r.page.isEmpty { $0.earlier = "p" } }
        }
        let first = try await e.planner.journeys(
            request(),
            lessOutside: false,
            wanted: .init(rides: Journey.ridesKey(theirs))
        )
        let more = try await e.planner.more(XCTUnwrap(first), earlier: true, lessOutside: false)
        XCTAssertEqual(more?.result.shared?.id, "theirs")
        XCTAssertEqual(more?.result.best.id, "theirs")
        XCTAssertNil(more?.result.earlier)
        let none = try await e.planner.more(XCTUnwrap(more?.result), earlier: true, lessOutside: false)
        XCTAssertNil(none, "no page before it")
    }

    func testAPageWithTheSameRidesReplacesThem() async throws {
        var again = trips("again", ["x"], dep: 0)
        again.legs[0].ride.to.arr = Fx.at(18)
        again.arr = Fx.at(18)
        let old = trips("old", ["x"], dep: 0), page = again
        let e = Engine { r in
            .with { $0.journeys = r.page.isEmpty ? [old] : [page]; $0.later = r.page.isEmpty ? "p" : "" }
        }
        let first = try await e.planner.journeys(request(), lessOutside: false)
        let more = try await e.planner.more(XCTUnwrap(first), earlier: false, lessOutside: false)
        XCTAssertEqual(more?.result.list.map(\.id), ["again"])
        XCTAssertEqual(more?.result.best.arr, Fx.at(18))
        XCTAssertEqual(more?.moved, ["old": "again"])
        XCTAssertNil(more?.result.later)
    }

    // MARK: The engine's own choice

    private nonisolated static func offer(_ j: Kante_V1_Journey, outsideMs: UInt32 = 0) -> Kante_V1_Offer {
        .with { o in
            o.id = j.id
            o.rides = "h" + j.id
            o.dep = j.dep
            o.arr = j.arr
            o.outsideMs = outsideMs
        }
    }

    func testTheEnginesChoiceIsShownAsItIs() async throws {
        // (a list these rules would not make: "slow" leaves before and arrives after "quick", and "quick" is not the first)
        var slow = Fx.direct("slow", dep: 0, mins: 90)
        slow.outside = .with { o in
            o.secs = 90
            o.waits = [.with { $0.ride = 0; $0.secs = 90; $0.cover = .roof; $0.refugeS = 30; $0.refuge = true }]
        }
        let quick = Fx.direct("quick", dep: 10), walk = Fx.journey(
            "w",
            [Fx.walk(.direct, dep: Fx.at(0), arr: Fx.at(20))]
        )
        let answer = Kante_V1_PlanResponse.with { r in
            r.journeys = [quick, slow]
            r.walkOnly = walk
            r.later = "l"
            r.choice.offers = [Self.offer(slow, outsideMs: 45_000), Self.offer(quick)]
            r.choice.best = "slow"
        }
        let e = Engine { _ in answer }
        var planner = e.planner
        planner.chooses = true
        let found = try await planner.journeys(request(), lessOutside: true, wanted: .init(rides: "gone", core: "g"))
        let r = try XCTUnwrap(found)
        XCTAssertEqual(r.list.map(\.id), ["slow", "quick"])
        XCTAssertEqual(r.best.id, "slow")
        XCTAssertEqual(r.walk?.id, "w")
        XCTAssertTrue(r.isSharedMissing)
        XCTAssertNil(r.earlier)
        XCTAssertEqual(r.later, "l")
        XCTAssertEqual(
            r.list[0].outside?.waits,
            [OutsideWait(ride: 0, secs: 90, cover: .roof, refugeS: 30, refuge: true)]
        )
        XCTAssertEqual(r.list[0].outside?.secs, 90)
        XCTAssertEqual(r.list[0].outside?.cost, 45)
        let asked = await e.asked
        XCTAssertEqual(asked.count, 1, "no search of its own on top")
        XCTAssertTrue(asked[0].choose.lessOutside)
        XCTAssertEqual(asked[0].choose.wanted.rides, "gone")
        XCTAssertEqual(asked[0].choose.wanted.core, "g")
        XCTAssertFalse(r.request.hasChoose)

        let nothing = try await Engine { _ in .with { $0.choice = .init() } }.planner.journeys(
            request(),
            lessOutside: false
        )
        XCTAssertNil(nothing)
    }

    func testAPageOfTheEnginesChoice() async throws {
        let old = trips("old", ["x"], dep: 0), beaten = trips("beaten", ["y"], dep: 5), left = trips(
            "left",
            ["z"],
            dep: -40
        )
        var again = trips("again", ["x"], dep: 0)
        again.arr = Fx.at(18)
        let moved = again, late = trips("late", ["v"], dep: 60)
        let e = Engine { r in
            r.page.isEmpty
                ? .with { $0.journeys = [old, beaten]; $0.later = "p"; $0.choice.offers = [
                    Self.offer(old),
                    Self.offer(beaten)
                ]; $0.choice.best = "old" }
                :
                .with {
                    $0.journeys = [moved, late]; $0.choice.offers = [Self.offer(moved), Self.offer(late)]; $0.choice
                        .best = "again"; $0.choice.wanted = "late"
                }
        }
        let found = try await e.planner.journeys(
            request(),
            lessOutside: false,
            wanted: .init(rides: Journey.ridesKey(late))
        )
        var first = try XCTUnwrap(found)
        first.list = JourneyPlanning.keeping(Journey(left), in: first).list
        let next = try await e.planner.more(first, earlier: false, lessOutside: false), r = try XCTUnwrap(next)
        XCTAssertEqual(r.result.list.map(\.id), ["left", "again", "late"], "what the engine does not know of stays")
        XCTAssertEqual(r.result.best.id, "again")
        XCTAssertEqual(r.result.shared?.id, "late")
        XCTAssertEqual(r.moved, ["old": "again"])
        XCTAssertNil(r.result.later)
        let shown = await e.asked.last?.choose.shown
        XCTAssertEqual(shown?.offers.map(\.id), ["old", "beaten"], "its choice goes back as it came")
        XCTAssertEqual(r.result.choice?.offers.map(\.id), ["again", "late"])

        let kept = try await e.planner.more(first, earlier: false, chosen: Journey(beaten), lessOutside: false)
        XCTAssertEqual(kept?.result.list.map(\.id), ["left", "again", "beaten", "late"], "the one on show too")
    }

    // MARK: On board

    private var trip: Kante_V1_Trip {
        .with { t in
            t.tripID = "t1"
            t.serviceDate = "2026-12-08"
            t.calls = (1 ... 5).map { i in Fx.call(
                UInt32(i),
                "S\(i)",
                label: "1",
                arr: Fx.at(i * 10),
                dep: Fx.at(i * 10 + 1)
            ) }
            t.path = Polyline.encode((0 ... 8).map { CLLocationCoordinate2D(
                latitude: 46.95 + Double($0) / 200,
                longitude: 7.44
            ) })
            t.pathAt = [0, 2, 4, 6, 8]
            t.straightHops = [0, 2]
        }
    }
    private func leg(from: UInt32, to: UInt32) -> Kante_V1_Leg {
        let c = trip.calls
        return Fx.ride(
            "t1",
            line: Fx.ic,
            headsign: "S5",
            from: c[Int(from) - 1],
            to: c[Int(to) - 1],
            via: Array(c[Int(from) ..< (Int(to) - 1)])
        )
    }

    func testARideBoardedAtAnEarlierStopOfItsTrip() {
        let r = JourneyPlanning.ride(leg(from: 3, to: 5).ride, of: trip, from: 2)
        XCTAssertEqual(r.calls.map(\.seq), [2, 3, 4, 5])
        XCTAssertEqual(r.pathAt, [0, 2, 4, 6])
        XCTAssertEqual(Polyline.decode(r.path).count, 7)
        XCTAssertEqual(r.straightHops, [1])
        XCTAssertEqual(r.bearing, 0, "north")
        XCTAssertEqual(
            JourneyPlanning.ride(leg(from: 3, to: 5).ride, of: trip, from: 9).calls.map(\.seq),
            [3, 4, 5],
            "a stop the trip does not have"
        )
        var odd = trip
        odd.pathAt = [0, 90, 4, 6, 8]
        XCTAssertEqual(
            JourneyPlanning.ride(leg(from: 3, to: 5).ride, of: odd, from: 2).path,
            "",
            "places past the way's end"
        )
    }

    func testWhatIsAskedFromOnBoard() {
        let to = JourneyEnd(title: "Z", latitude: 47, longitude: 8, kanteID: "st:z")
        let r = JourneyPlanning.onboardRequest(
            trip,
            lastSeq: 2,
            nextSeq: 3,
            to: to,
            options: .init(),
            via: pin,
            now: Date(kante: Fx.at(30))
        )
        XCTAssertEqual(r.onboard.tripID, "t1")
        XCTAssertEqual(r.onboard.nextSeq, 3)
        XCTAssertEqual(r.choose.afterSeq, 2)
        XCTAssertEqual(r.to.id, "st:z")
        XCTAssertEqual(r.via.count, 1)
        XCTAssertFalse(
            JourneyPlanning.onboardRequest(trip, nextSeq: 3, to: to, options: .init(), now: Date(kante: Fx.at(32)))
                .onboard.hasNextSeq,
            "more than a minute past"
        )
        XCTAssertFalse(JourneyPlanning.onboardRequest(
            trip,
            nextSeq: nil,
            to: to,
            options: .init(),
            now: Date(kante: Fx.at(0))
        ).onboard.hasNextSeq)
    }

    func testTheJourneyFromOnBoardIsDrawnFromTheStopPassedLast() throws {
        var live = trip
        live.calls[4].arr = Fx.at(55)
        live.calls[4].live = true
        let own = Fx.journey("own", [leg(from: 3, to: 5)]), other = trips("other", ["x"], dep: 0)
        var cancelled = Fx.journey("off", [leg(from: 3, to: 4)])
        cancelled.legs[0].ride.cancelled = true
        let j = try XCTUnwrap(JourneyPlanning.onboard(
            response([other, cancelled, own]),
            trip: live,
            tripAt: Date(kante: Fx.at(22)),
            fromSeq: 2
        ))
        XCTAssertEqual(j.rides[0].stops.map(\.seq), [2, 3, 4, 5])
        XCTAssertEqual(j.dep, Fx.at(21))
        XCTAssertEqual(j.rides[0].to.arr, Fx.at(55), "the trip's live times")
        XCTAssertNotNil(j.rides[0].live[0].trip)
        XCTAssertNil(
            JourneyPlanning.onboard(response([own]), trip: live, tripAt: .now, fromSeq: 5),
            "it is off there already"
        )
        XCTAssertNil(JourneyPlanning.onboard(response([other]), trip: live, tripAt: .now, fromSeq: 2))
    }

    // MARK: Live times of a ride

    func testATripsTimesAreWrittenWhereTheRideGoesOnAsAnother() {
        let a = Fx.ride(
            "t1",
            line: Fx.ic,
            headsign: "Z",
            from: Fx.call(1, "A", dep: Fx.at(0)),
            to: Fx.call(3, "B", arr: Fx.at(20)),
            via: [Fx.call(2, "M", arr: Fx.at(10), dep: Fx.at(11))]
        )
        let b = Fx.ride(
            "t2",
            line: Fx.ic,
            headsign: "Z",
            from: Fx.call(1, "B", dep: Fx.at(25)),
            to: Fx.call(2, "C", arr: Fx.at(40)),
            stay: true
        )
        var ride = JourneyRide(legs: [a.ride, b.ride])
        ride.apply(
            .with { $0.calls = [
                Fx.call(1, "A", dep: Fx.at(3)),
                Fx.call(2, "M", arr: Fx.at(1), dep: Fx.at(14)),
                Fx.call(3, "B", arr: Fx.at(27), dep: Fx.at(99))
            ] },
            leg: 0
        )
        XCTAssertEqual(ride.stops[1].arr, Fx.at(3), "never before the stop it left")
        XCTAssertEqual(ride.stops[2].arr, Fx.at(27))
        XCTAssertEqual(ride.stops[2].dep, Fx.at(27), "the next trip's departure, not before it is there")
        ride.apply(
            .with { $0.calls = [Fx.call(1, "B", arr: Fx.at(1), dep: Fx.at(29)), Fx.call(2, "C", arr: Fx.at(45))] },
            leg: 1
        )
        XCTAssertEqual(ride.stops[2].arr, Fx.at(27), "the arrival stays the first trip's")
        XCTAssertEqual(ride.stops[2].dep, Fx.at(29))
        XCTAssertEqual(ride.to.arr, Fx.at(45))
        ride.apply(Kante_V1_Trip(), leg: 7)
    }

    /// Planned without the stop M, which the vehicle makes after all: it is a stop like the others, with its place on the way.
    func testAStopMadeAfterAllIsOnTheRide() throws {
        func at(_ k: Int) -> CLLocationCoordinate2D {
            .init(latitude: 47 + Double(k) / 100, longitude: 8)
        }
        func call(_ seq: UInt32, _ name: String, _ min: Int, _ change: (inout Kante_V1_StopCall) -> Void = { _ in
        }) -> Kante_V1_StopCall {
            var c = Fx.call(seq, name, arr: Fx.at(min), dep: Fx.at(min + 1), pos: at(Int(seq)))
            change(&c)
            return c
        }
        func leg(_ trip: String, _ calls: [Kante_V1_StopCall], stay: Bool = false) -> Kante_V1_Leg {
            var l = Fx.ride(
                trip,
                line: Fx.ic,
                headsign: "Z",
                from: calls[0],
                to: calls[calls.count - 1],
                via: Array(calls.dropFirst().dropLast()),
                stay: stay
            )
            l.ride.path = Polyline.encode(calls.map(\.quay.pos.coordinate))
            l.ride.pathAt = calls.indices.map(UInt32.init)
            return l
        }
        let first = [call(1, "A", 0), call(2, "M", 5) { $0.skipped = true }, call(3, "N", 10), call(4, "B", 20)]
        let second = [call(4, "B", 20), call(5, "O", 25), call(6, "C", 30)]
        let j = Journey(Fx.journey("j", [leg("t1", first), leg("t2", second, stay: true)]))
        var l = JourneyTimeline(j, destination: "Home")
        XCTAssertEqual(l.rides[0].stops.map(\.stopName), ["A", "N", "B", "O", "C"])
        XCTAssertEqual(l.steps[0].stopAt.count, 5)

        let trip = Kante_V1_Trip.with { $0.calls = first; $0.calls[1].skipped = false }
        l.apply(trip, ride: 0, leg: 0, at: Date(kante: Fx.at(1)))
        XCTAssertEqual(l.rides[0].stops.map(\.stopName), ["A", "M", "N", "B", "O", "C"])
        XCTAssertEqual(l.rides[0].stops[1].arr, Fx.at(5))
        XCTAssertNotNil(l.requay(), "what is measured along the ride is measured again")
        let step = l.steps[0]
        XCTAssertTrue(step.hasWay)
        XCTAssertEqual(step.stopAt.map { step.path[$0].latitude }, (1 ... 6).map { at($0).latitude })
        // the trip after it still finds its own stops, and nothing is put in twice
        l.apply(.with { $0.calls = second; $0.calls[1].arr = Fx.at(27) }, ride: 0, leg: 1, at: Date(kante: Fx.at(1)))
        l.apply(trip, ride: 0, leg: 0, at: Date(kante: Fx.at(2)))
        XCTAssertEqual(l.rides[0].stops.map(\.stopName), ["A", "M", "N", "B", "O", "C"])
        XCTAssertEqual(l.rides[0].stops[4].arr, Fx.at(27))
        XCTAssertNil(l.requay())

        // one the plan had not heard of at all, with the trip's own way
        var more = trip
        more.calls = [call(1, "A", 0), call(2, "M", 5), call(3, "N", 10), call(4, "B", 20)]
        var plain = JourneyRide(legs: [leg("t1", [first[0], first[2], first[3]]).ride])
        more.path = Polyline.encode((1 ... 4).map(at))
        more.pathAt = [0, 1, 2, 3]
        plain.live[0] = RideLive(trip: more)
        plain.apply(more, leg: 0)
        XCTAssertEqual(plain.stops.map(\.stopName), ["A", "M", "N", "B"])
        XCTAssertEqual(try XCTUnwrap(plain.way()).stopAt, [0, 1, 2, 3])
    }

    func testTheWaitBeforeTheLastWalkCounts() {
        let j = Journey(Fx.journey(
            "j",
            [
                Fx.ride(
                    "t",
                    line: Fx.ic,
                    headsign: "B",
                    from: Fx.call(1, "A", dep: Fx.at(0)),
                    to: Fx.call(2, "B", arr: Fx.at(10))
                ),
                Fx.walk(.egress, dep: Fx.at(14), arr: Fx.at(17))
            ]
        ))
        XCTAssertEqual(j.waits, [1: 240])
        XCTAssertEqual(j.timetabledArrival, Fx.at(17))
    }

    func testTimesNoEngineWouldSendDoNotStopTheApp() {
        var w = Fx.walk(.egress, dep: 0, arr: 10, metres: 0)
        w.walk.durationS = .min
        var r = Fx.ride("t", line: Fx.ic, headsign: "B", from: Fx.call(1, "A", dep: 1), to: Fx.call(2, "B", arr: 2))
        r.ride.pathAt = [.max, .max]
        r.ride.path = Polyline.encode([bern, zurich])
        let j = Journey(.with { $0.legs = [r, w] })
        XCTAssertEqual(j.timetabledArrival, 0)
        XCTAssertNil(j.rides[0].way())
    }
}
