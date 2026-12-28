// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

final class JourneyPlanningTests: XCTestCase {
    private func response(_ js: [Kante_V1_Journey], walk: Kante_V1_Journey? = nil) -> Kante_V1_PlanResponse {
        var r = Kante_V1_PlanResponse()
        r.journeys = js
        if let walk { r.walkOnly = walk }
        return r
    }

    func testStayingOnBoardIsOneRideAndTheStopWhereTheTripChangesKeepsBothTimes() {
        let a = Fx.call(1, "Bern", label: "7", dep: Fx.at(0))
        let mid1 = Fx.call(5, "Olten", arr: Fx.at(30), aimedArr: Fx.at(28))
        let mid2 = Fx.call(1, "Olten", dep: Fx.at(34))
        let z = Fx.call(9, "Zürich", id: "st:Parentch:1:sloid:3000", label: "3", arr: Fx.at(60))
        let j = Journey(Fx.journey("j", [
            Fx.ride("t1", line: Fx.ic, headsign: "Zürich", from: a, to: mid1),
            Fx.ride(
                "t2",
                line: Fx.line("IC9", category: "IC", mode: .rail),
                headsign: "Luzern",
                from: mid2,
                to: z,
                stay: true
            ),
        ]))
        XCTAssertEqual(j.rides.count, 1)
        XCTAssertEqual(j.transfers, 1, "the engine's count is kept")
        let ride = j.rides[0]
        XCTAssertEqual(ride.stops.map(\.stopName), ["Bern", "Olten", "Zürich"])
        XCTAssertEqual(ride.stops[1].expectedArr, Fx.at(30))
        XCTAssertEqual(ride.stops[1].timetabledArr, Fx.at(28))
        XCTAssertEqual(ride.stops[1].expectedDep, Fx.at(34))
        XCTAssertEqual(ride.continuations.count, 1)
        XCTAssertEqual(JourneyNotes.continuesText(ride), ["Stay on board, it goes on as IC 9 → Luzern"])
    }

    func testAChangeAtTheSameBoardingPointInNoTimeHasNoWalk() {
        let a = Fx.call(1, "A", label: "1", dep: Fx.at(0)), b = Fx.call(2, "B", label: "2", arr: Fx.at(10))
        let c = Fx.call(1, "B", label: "2", dep: Fx.at(14)), d = Fx.call(2, "C", label: "4", arr: Fx.at(30))
        var legs = [
            Fx.ride("t1", line: Fx.ic, headsign: "B", from: a, to: b),
            Fx.walk(.transfer, dep: Fx.at(10), arr: Fx.at(10), metres: 0),
            Fx.ride("t2", line: Fx.ic, headsign: "C", from: c, to: d)
        ]
        var j = Journey(Fx.journey("j", legs))
        XCTAssertEqual(j.parts.count, 2)
        // a lift between two platforms at one point has its time: kept
        legs[1] = Fx.walk(.transfer, dep: Fx.at(10), arr: Fx.at(11), metres: 0)
        j = Journey(Fx.journey("j", legs))
        XCTAssertEqual(j.parts.count, 3)
    }

    func testTheTimetabledArrivalIsTheLastRidesPlusTheWalkAfterIt() {
        let a = Fx.call(1, "A", label: "1", dep: Fx.at(0))
        let b = Fx.call(2, "B", label: "2", arr: Fx.at(10, 20), aimedArr: Fx.at(9, 20))
        let j = Journey(Fx.journey("j", [Fx.ride("t", line: Fx.ic, headsign: "B", from: a, to: b),
                                         Fx.walk(.egress, dep: Fx.at(10, 20), arr: Fx.at(13, 20), metres: 200)]))
        // 9:20 + 180 s = 12:20 → the nearest minute
        XCTAssertEqual(j.timetabledArrival, Fx.at(12))
        XCTAssertEqual(j.arr, Fx.at(13, 20), "the live arrival")
    }

    func testAShortWalkCountsAsHalfAMinute() {
        var w = Kante_V1_Walk(); w.distanceM = 12; w.durationS = 8
        XCTAssertEqual(Journey.shownSeconds(w), 30)
        w.distanceM = 5
        XCTAssertEqual(Journey.shownSeconds(w), 8)
    }

    func testRidesKeyAndCore() {
        let bus = Fx.ride(
            "b",
            line: Fx.line("10", category: "B", mode: .bus),
            headsign: "x",
            from: Fx.call(3, "A", label: "A", dep: Fx.at(0)),
            to: Fx.call(4, "B", label: "B", arr: Fx.at(5))
        )
        let train = Fx.ride(
            "t",
            line: Fx.ic,
            headsign: "z",
            from: Fx.call(1, "B", label: "1", dep: Fx.at(8)),
            to: Fx.call(2, "C", label: "2", arr: Fx.at(40))
        )
        let j = Journey(Fx.journey("j", [bus, train]))
        XCTAssertEqual(j.ridesKey, "b|2026-12-08|3|4 t|2026-12-08|1|2")
        XCTAssertEqual(j.coreKey, "t|2026-12-08|1|2", "the bus to the train is only the way to it")
        let direct = Journey(Fx.journey("d", [train]))
        XCTAssertEqual(direct.coreKey, "", "nothing left out")
    }

    // MARK: Which journeys to offer

    func testMissedConnectionsAreLeftOutWhereAnotherWorks() {
        let good = Fx.direct("good", dep: 10)
        var missed = Fx.direct("missed", dep: 5)
        missed.alerts = [Fx.alert(.missedConnection)]
        let o = JourneyPlanning.offers(response([good, missed]), arriveBy: false, time: nil)
        XCTAssertEqual(o.list.map(\.id), ["good"])
        // with nothing else, it stays
        let only = JourneyPlanning.offers(response([missed]), arriveBy: false, time: nil)
        XCTAssertEqual(only.list.map(\.id), ["missed"])
    }

    func testAJourneyWithARideWithoutItsStopsIsLeftOut() {
        let fine = Fx.direct("ok", dep: 10)
        var noEnd = Fx.direct("end", dep: 10), noStops = Fx.direct("none", dep: 10), unknown = Fx.direct("leg", dep: 10)
        noEnd.legs[1].ride.clearTo()
        noStops.legs[1].ride = Kante_V1_RideLeg()
        unknown.legs.append(Kante_V1_Leg())
        let o = JourneyPlanning.offers(
            .with { $0.journeys = [noEnd, noStops, unknown, .init(), fine] },
            arriveBy: false,
            time: nil
        )
        XCTAssertEqual(o.list.map(\.id), ["ok"])
        // and one that comes some other way does not stop the app
        for j in [noEnd, noStops, unknown] {
            XCTAssertFalse(JourneyTimeline(Journey(j), destination: "Home").steps.isEmpty)
        }
    }

    func testAJourneyThatGoesBackInTimeIsNoJourney() {
        let a = Fx.call(1, "A", label: "1", dep: Fx.at(20)), b = Fx.call(2, "B", label: "2", arr: Fx.at(10))
        var back = Fx.journey("back", [Fx.ride("t", line: Fx.ic, headsign: "B", from: a, to: b)])
        back.arr = Fx.at(30)
        XCTAssertFalse(JourneyPlanning.runsForward(back))
        XCTAssertTrue(JourneyPlanning.runsForward(Fx.direct("ok", dep: 10)))
        // a ride that starts before the walk to it ends
        let early = Fx.journey("early", [Fx.walk(.access, dep: Fx.at(0), arr: Fx.at(10)),
                                         Fx.ride(
                                             "t",
                                             line: Fx.ic,
                                             headsign: "B",
                                             from: Fx.call(1, "A", label: "1", dep: Fx.at(5)),
                                             to: Fx.call(2, "B", label: "2", arr: Fx.at(30))
                                         )])
        XCTAssertFalse(JourneyPlanning.runsForward(early))
    }

    func testTheQuickestIsShownFirstAndAChangeCostsThreeMinutes() {
        // A arrives at 60 with a change; B arrives at 62 direct: 62 beats 60 + 3
        let a = Fx.call(1, "A", label: "1", dep: Fx.at(0)), m = Fx.call(2, "M", label: "2", arr: Fx.at(20)),
            m2 = Fx.call(
                1,
                "M",
                label: "3",
                dep: Fx.at(25)
            )
        let z = Fx.call(2, "Z", label: "9", arr: Fx.at(60))
        let withChange = Fx.journey(
            "change",
            [
                Fx.ride("t1", line: Fx.ic, headsign: "M", from: a, to: m),
                Fx.ride("t2", line: Fx.s3, headsign: "Z", from: m2, to: z)
            ]
        )
        let slowDirect = Fx.direct("direct", dep: 6)
        let o = JourneyPlanning.offers(response([withChange, slowDirect]), arriveBy: false, time: nil)
        XCTAssertEqual(JourneyPlanning.pick(o, arriveBy: false, maxWalkMin: 20)?.id, "direct")
        // arriving by: the one that leaves last
        XCTAssertEqual(JourneyPlanning.pick(o, arriveBy: true, maxWalkMin: 20)?.id, "direct")
    }

    func testACancelledJourneyIsNeverShownFirstButStaysInTheList() {
        let sound = Fx.direct("sound", dep: 20)
        let cancelled = Fx.journey(
            "cancelled",
            [Fx.ride("c", line: Fx.ic, headsign: "Z", from: Fx.call(1, "A", label: "1", dep: Fx.at(0)),
                     to: Fx.call(2, "Z", label: "2", arr: Fx.at(40)),
                     cancelled: true)]
        )
        let o = JourneyPlanning.offers(response([cancelled, sound]), arriveBy: false, time: nil)
        XCTAssertEqual(JourneyPlanning.pick(o, arriveBy: false, maxWalkMin: 20)?.id, "sound")
        let kept = JourneyPlanning.prune(o.list, lessOutside: false, shelter: .empty)
        XCTAssertEqual(Set(kept.map(\.id)), ["sound", "cancelled"], "it neither beats another nor is beaten")
        // every ride cancelled, walking does run
        let walk = Fx.journey("walk", [Fx.walk(.direct, dep: Fx.at(0), arr: Fx.at(50), metres: 3000)])
        let all = JourneyPlanning.offers(response([cancelled], walk: walk), arriveBy: false, time: nil)
        XCTAssertEqual(JourneyPlanning.pick(all, arriveBy: false, maxWalkMin: 20)?.id, "walk")
    }

    func testWalkingWinsWhenItIsNoSlowerAndWithinTheMaximumWalk() {
        let ride = Fx.direct("ride", dep: 10, mins: 10) // arrives at 20
        let near = Fx.journey("walk", [Fx.walk(.direct, dep: Fx.at(0), arr: Fx.at(15), metres: 1000)])
        let far = Fx.journey("walk", [Fx.walk(.direct, dep: Fx.at(0), arr: Fx.at(40), metres: 3000)])
        let slow = Fx.journey("walk", [Fx.walk(.direct, dep: Fx.at(0), arr: Fx.at(25), metres: 1500)])
        func pick(_ w: Kante_V1_Journey, max: Double = 20) -> String? {
            JourneyPlanning.pick(
                JourneyPlanning.offers(response([ride], walk: w), arriveBy: false, time: nil),
                arriveBy: false,
                maxWalkMin: max
            )?.id
        }
        XCTAssertEqual(pick(near), "walk")
        XCTAssertEqual(pick(slow), "ride", "slower than the ride")
        XCTAssertEqual(pick(far), "ride")
        XCTAssertEqual(pick(near, max: 10), "ride", "longer than the maximum walk")
    }

    func testTheWalkOnlyAnswerIsMovedToEndAtTheTimeArrivedBy() {
        let walk = Fx.journey("walk", [Fx.walk(.direct, dep: Fx.at(0), arr: Fx.at(20), metres: 1500)])
        let o = JourneyPlanning.offers(
            response([Fx.direct("r", dep: 10)], walk: walk),
            arriveBy: true,
            time: Fx.at(100)
        )
        XCTAssertEqual(o.walk?.arr, Fx.at(100))
        XCTAssertEqual(o.walk?.dep, Fx.at(80))
        XCTAssertEqual(o.walk?.walks.first?.arr, Fx.at(100))
    }

    func testAWalkLongerThanTheTimeArrivedByStartsAtZero() {
        let walk = Fx.journey("walk", [Fx.walk(.direct, dep: Fx.at(0), arr: Fx.at(20), metres: 1500)])
        let o = JourneyPlanning.offers(response([Fx.direct("r", dep: 10)], walk: walk), arriveBy: true, time: 60)
        XCTAssertEqual(o.walk?.dep, 0)
        XCTAssertEqual(o.walk?.arr, 60)
    }

    func testAJourneyAnotherBeatsOutrightIsPruned() {
        let early = Fx.direct("early", dep: 10, mins: 50) // 10 → 60
        let slower = Fx.direct("slower", dep: 8, mins: 56) // 8 → 64: leaves earlier but arrives later than early does
        let worse = Fx.direct("worse", dep: 10, mins: 60) // 10 → 70: early leaves no earlier and arrives sooner
        let later = Fx.direct("later", dep: 20, mins: 56) // 20 → 76: leaves after early: not beaten
        let list = JourneyPlanning.offers(response([early, slower, worse, later]), arriveBy: false, time: nil).list
        let kept = JourneyPlanning.prune(list, lessOutside: false, shelter: .empty).map(\.id)
        XCTAssertEqual(Set(kept), ["early", "later"])
    }

    func testAJourneyWithALongWalkBeatsNoneThatKeepsToTheMaximum() {
        let normal = Fx.direct("normal", dep: 10, mins: 60)
        var long = Fx.direct("long", dep: 10, mins: 40)
        long.alerts = [Fx.alert(.longWalk, leg: 0)]
        let list = JourneyPlanning.offers(response([normal, long]), arriveBy: false, time: nil).list
        XCTAssertEqual(list.first { $0.id == "long" }?.longWalks, [.access])
        let kept = JourneyPlanning.prune(list, lessOutside: false, shelter: .empty).map(\.id)
        XCTAssertEqual(Set(kept), ["normal", "long"], "offered beside it, not in its place")
    }

    func testMergingAPageReplacesAJourneyWithTheSameRides() {
        let old = Journey(Fx.direct("old", dep: 10))
        var movedAPI = Fx.direct("new", dep: 10, late: 2)
        movedAPI.legs[1].ride.tripID = "trip-old" // the same trip, its times moved by a live update
        let moved = Journey(movedAPI)
        let other = Journey(Fx.direct("later", dep: 90))
        let merged = JourneyPlanning.merge([old], with: [moved, other], keep: [], lessOutside: false, shelter: .empty)
        XCTAssertEqual(merged.map(\.id), ["new", "later"])
        let kept = JourneyPlanning.merge([old], with: [other], keep: ["old"], lessOutside: false, shelter: .empty)
        XCTAssertEqual(kept.map(\.id), ["old", "later"])
    }

    // MARK: Ids that move with live times

    /// The journey "old" (leaves 10 minutes after noon) as another id: its times moved by a live update.
    private func again(_ id: String, late: Int = 2) -> Journey {
        var api = Fx.direct(id, dep: 10, late: late)
        api.legs[1].ride.tripID = "trip-old"
        return Journey(api)
    }

    func testAnIdThatChangesTwiceStillLeadsToTheJourney() {
        let a = Journey(Fx.direct("old", dep: 10)), b = again("b"), c = again("c", late: 4)
        var known = JourneyPlanning.aliases(old: [a], known: [:], new: [b])
        XCTAssertEqual(known, ["old": "b"])
        known = JourneyPlanning.aliases(old: [b], known: known, new: [c])
        XCTAssertEqual(known, ["b": "c", "old": "c"], "the first id leads on to the latest")
        let other = Journey(Fx.direct("other", dep: 90))
        XCTAssertEqual(
            JourneyPlanning.aliases(old: [c], known: known, new: [other]),
            [:],
            "none lead to a journey that is gone"
        )
    }

    func testTheChosenWalkIsReplacedByTheWalkOfTheNewAnswerNotAddedToTheRides() {
        let ride = Journey(Fx.direct("r", dep: 10))
        let oldWalk = Journey(Fx.journey("walk-1", [Fx.walk(.direct, dep: Fx.at(0), arr: Fx.at(20), metres: 1500)]))
        let newWalk = Journey(Fx.journey("walk-2", [Fx.walk(.direct, dep: Fx.at(1), arr: Fx.at(21), metres: 1500)]))
        let result = PlanResult(list: [ride], walk: newWalk, best: ride, earlier: nil, later: nil)
        let (list, kept) = JourneyPlanning.keeping(oldWalk, in: result)
        XCTAssertEqual(list.map(\.id), ["r"])
        XCTAssertEqual(kept?.id, "walk-2")
        XCTAssertEqual(
            JourneyPlanning.aliases(old: [ride, oldWalk], known: [:], new: list + [newWalk]),
            ["walk-1": "walk-2"]
        )
        let none = PlanResult(list: [ride], walk: nil, best: ride, earlier: nil, later: nil)
        let gone = JourneyPlanning.keeping(oldWalk, in: none)
        XCTAssertEqual(gone.list.map(\.id), ["r"])
        XCTAssertNil(gone.kept)
    }

    func testAPageThatMakesTheChosenRidesAgainUnderANewIdReplacesItWithoutAddingItTwice() {
        let old = Journey(Fx.direct("old", dep: 10)), moved = again("moved"), later = Journey(Fx.direct(
            "later",
            dep: 90
        ))
        XCTAssertEqual(JourneyPlanning.replacements(in: [old, later], by: [moved]), ["old": "moved"])
        // the id kept as chosen is the old one: it stays as its replacement, once
        let merged = JourneyPlanning.merge(
            [old],
            with: [moved, later],
            keep: ["old"],
            lessOutside: false,
            shelter: .empty
        )
        XCTAssertEqual(merged.map(\.id), ["moved", "later"])
    }

    func testTheChosenRideThatHasLeftStaysInTheList() {
        let left = Journey(Fx.direct("left", dep: 10)), now = Journey(Fx.direct("now", dep: 60))
        let result = PlanResult(list: [now], walk: nil, best: now, earlier: nil, later: nil)
        let (list, kept) = JourneyPlanning.keeping(left, in: result)
        XCTAssertEqual(list.map(\.id), ["left", "now"])
        XCTAssertEqual(kept?.id, "left")
        XCTAssertEqual(
            JourneyPlanning.keeping(again("moved"), in: PlanResult(
                list: [again("fresh")],
                walk: nil,
                best: again("fresh"),
                earlier: nil,
                later: nil
            )).kept?.id,
            "fresh"
        )
    }

    // MARK: The request

    func testTheRequestSendsAStationByItsIdAndTheTimeAsGiven() {
        var o = Kante_V1_PlanOptions(); o.walkSpeed = 1.3
        let here = CLLocationCoordinate2D(latitude: 46.95, longitude: 7.44), there = CLLocationCoordinate2D(
            latitude: 47.37,
            longitude: 8.54
        )
        let r = JourneyPlanning.request(
            from: here,
            to: there,
            toKanteID: "st:Parentch:1:sloid:3000",
            at: nil,
            arriveBy: false,
            options: o
        )
        XCTAssertEqual(r.to.id, "st:Parentch:1:sloid:3000")
        XCTAssertFalse(r.hasTime)
        XCTAssertEqual(r.from.pos.latE7, 469_500_000)
        let r2 = JourneyPlanning.request(
            from: here,
            to: there,
            toKanteID: "ad:123",
            at: Date(kante: Fx.at(30)),
            arriveBy: true,
            options: o
        )
        XCTAssertFalse(r2.to.hasID, "an address is a position, not an id")
        XCTAssertEqual(r2.time, Fx.at(30))
        XCTAssertTrue(r2.arriveBy)
    }

    func testLessOutsideAsksAlsoForShorterWalksAndMoreTimeAtChanges() {
        var o = Kante_V1_PlanOptions(); o.maxWalkMin = 20; o.transferMarginS = 60
        let r = JourneyPlanning.request(
            from: .init(latitude: 1, longitude: 1),
            to: .init(latitude: 2, longitude: 2),
            toKanteID: nil,
            at: nil,
            arriveBy: false,
            options: o
        )
        let c = JourneyPlanning.closerRequest(r)
        XCTAssertEqual(c.options.maxWalkMin, 8)
        XCTAssertEqual(c.options.transferMarginS, 180)
        o.maxWalkMin = 5
        XCTAssertEqual(
            JourneyPlanning.closerRequest(JourneyPlanning.request(
                from: .init(latitude: 1, longitude: 1),
                to: .init(latitude: 2, longitude: 2),
                toKanteID: nil,
                at: nil,
                arriveBy: false,
                options: o
            )).options.maxWalkMin,
            5
        )
    }
}
