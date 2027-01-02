// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// The journey as steps, its live times, changes, platforms and via (apps/web/src/app/journey-steps.ts, live-engine.ts).
final class JourneyStepsTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private let here = CLLocationCoordinate2D(latitude: 46.95, longitude: 7.44)
    private func north(_ metres: Double) -> CLLocationCoordinate2D {
        .init(
            latitude: here.latitude + metres / 111_195,
            longitude: here.longitude
        )
    }
    private func t(_ m: Int, _ s: Int = 0) -> Double {
        Double(Fx.at(m, s))
    }
    private let bern = "st:Parentch:1:sloid:7000", olten = "st:Parentch:1:sloid:218", zurich = "st:Parentch:1:sloid:3000"

    /// Walk 5 min, IC 12:10–12:40, change (5 min walk), S3 12:50–13:10, walk 3 min.
    private func twoRides(live: Bool = false, dep2: Int = 50, toLabel: String = "4",
                          nextLabel: String = "7") -> Journey
    {
        Journey(Fx.journey("two", [
            Fx.walk(.access, dep: Fx.at(4), arr: Fx.at(9), from: north(0), to: north(400)),
            Fx.ride(
                "ic",
                line: Fx.ic,
                headsign: "Zürich HB",
                from: Fx.call(1, "Bern", id: bern, label: "7", dep: Fx.at(10), pos: north(400)),
                to: Fx.call(5, "Olten", id: olten, label: toLabel, arr: Fx.at(40), pos: north(5000))
            ),
            Fx.walk(.transfer, dep: Fx.at(40), arr: Fx.at(45), from: north(5000), to: north(5200)),
            Fx.ride(
                "s3",
                line: Fx.s3,
                headsign: "Aarau",
                from: Fx.call(2, "Olten", id: olten, label: nextLabel, dep: Fx.at(dep2), pos: north(5200)),
                to: Fx.call(6, "Aarau", id: zurich, label: "1", arr: Fx.at(70), pos: north(9000))
            ),
            Fx.walk(.egress, dep: Fx.at(70), arr: Fx.at(73), from: north(9000), to: north(9300)),
        ]))
    }
    private func trip(_ j: Journey, _ n: Int, cancelled: Bool = false,
                      _ change: (inout [Kante_V1_StopCall]) -> Void) -> Kante_V1_Trip
    {
        .with { t in
            let leg = j.rides[n].legs[0]
            (t.tripID, t.serviceDate, t.calls) = (leg.tripID, leg.serviceDate, leg.calls)
            for k in t.calls.indices { t.calls[k].live = true }
            change(&t.calls)
            t.cancelled = cancelled
            t.liveInfo.state = .predicted
        }
    }

    func testStepsOfAJourneyWithAChange() {
        let l = JourneyTimeline(twoRides(), destination: "Home")
        XCTAssertEqual(l.steps.map(\.kind), [.walk, .ride, .change, .ride, .walk, .arrive])
        XCTAssertEqual(l.steps[0].toName, "Bern")
        XCTAssertEqual(l.steps[0].minutes, 5)
        XCTAssertEqual([l.steps[2].from, l.steps[2].next], [0, 1])
        XCTAssertEqual([l.steps[2].t0, l.steps[2].t1], [t(40), t(45)])
        XCTAssertTrue(l.steps[4].isFinal)
        XCTAssertEqual(l.steps[4].toName, "Home")
        XCTAssertEqual([l.start, l.end], [t(4), t(73)])
        XCTAssertEqual(l.steps[0].nextRide, 0)
        XCTAssertEqual(l.steps[4].prevRide, 1)
        // the walk goes to the platform itself
        XCTAssertTrue(l.steps[2].lines[0][1].isSame(as: l.steps[3].depAt!.coordinate))
    }

    /// The rules lay it out anew by what the engine says now, and the journey itself has the same times.
    func testLiveTimesMoveTheSteps() {
        let j = twoRides()
        var l = JourneyTimeline(j, destination: "Home")
        l.hear(trip(j, 0) { $0[0].dep += 180; $0[1].arr += 240 }, ride: 0, leg: 0, at: Date())
        l.hear(trip(j, 1) { $0[1].arr += 60 }, ride: 1, leg: 0, at: Date())
        l.lay(now: 0)
        XCTAssertEqual([l.steps[0].t0, l.steps[0].t1], [t(7), t(12)], "the first walk follows the live departure")
        XCTAssertEqual([l.steps[2].t0, l.steps[2].t1], [t(44), t(49)])
        XCTAssertEqual(l.end, t(74))
        XCTAssertEqual(l.spare(at: 2)?.text, "1 min to spare")
        XCTAssertEqual(l.spare(at: 2)?.level, .tight)
        XCTAssertEqual(l.journey.rides[0].from.dep, Fx.at(13))
    }

    /// The train on leaves from another platform: the walk there is asked for, and drawn once there is an answer.
    func testAWalkToAnotherPlatform() throws {
        let j = twoRides()
        var l = JourneyTimeline(j, destination: "Home"), watch = WalkWatch()
        XCTAssertEqual(watch.due(l), [])
        l.hear(trip(j, 1) {
            $0[0].quay.label = "9"; $0[0].quay.id = "q9"; $0[0].quay.pos = Kante_V1_Coord(self.north(5300))
        }, ride: 1, leg: 0, at: Date())
        l.lay(now: 0)
        XCTAssertEqual(watch.due(l), [2])
        XCTAssertEqual(watch.due(l), [], "once")
        XCTAssertEqual(l.steps[2].lines[0][1].latitude, north(5300).latitude, accuracy: 1e-6)
        XCTAssertEqual(l.spare(at: 2)?.estimated, true)
        let ask = try XCTUnwrap(l.walkRequest(2, options: .init(), now: 0)), before = l
        XCTAssertEqual(ask.to.quay, "q9")
        XCTAssertEqual(ask.limitS, 600)
        // nobody answers: it is reckoned by how far it is
        l.answer(2, nil, asked: before)
        l.lay(now: 0)
        XCTAssertEqual(l.steps[2].walkS!, 300 * 1.35 / 1.3, accuracy: 1)
        XCTAssertTrue(l.steps[2].isGuess)
        l.answer(2, .with {
            ($0.durationS, $0.distanceM) = (240, 320)
            $0.geometry = Polyline.encode([north(5000), north(5150), north(5300)])
        }, asked: before)
        l.lay(now: 0)
        XCTAssertEqual(l.steps[2].lines[0].count, 3)
        XCTAssertEqual(l.spare(at: 2)?.estimated, false)
        XCTAssertEqual(l.walkMetres(2), 320)
        XCTAssertEqual(l.journey.parts[2].walk?.distanceM, 320, "the map has it too")
    }

    func testAChangeWithoutAWalkHasALineOnlyToAnotherPlace() {
        func change(_ metres: Double) -> JourneyStep {
            JourneyTimeline(Journey(Fx.journey("c", [
                Fx.ride(
                    "a",
                    line: Fx.ic,
                    headsign: "x",
                    from: Fx.call(1, "Bern", id: bern, dep: Fx.at(0)),
                    to: Fx.call(2, "Olten", id: olten, label: "4", arr: Fx.at(20), pos: north(0))
                ),
                Fx.ride(
                    "b",
                    line: Fx.s3,
                    headsign: "y",
                    from: Fx.call(1, "Olten", id: olten, label: "5", dep: Fx.at(25), pos: north(metres)),
                    to: Fx.call(2, "Aarau", arr: Fx.at(40))
                ),
            ])), destination: "x").steps[1]
        }
        XCTAssertTrue(change(10).lines.isEmpty)
        XCTAssertEqual(change(20).lines.count, 1)
        XCTAssertEqual(change(10).t1, t(25), "no walk: until the next departure")
    }

    /// What goes to the engine: which trips, from which stop to which, when they were planned and what was heard last. No place, and no walk measured here.
    func testWhatTheEngineIsAskedOfAJourney() throws {
        let j = twoRides()
        var l = JourneyTimeline(j, destination: "Home")
        func ride(_ i: Int) throws -> Kante_V1_HeldRide {
            guard case .ride(let r)? = l.journey.asked().legs[i].kind else { throw XCTSkip("no ride") }
            return r
        }
        let new = try ride(1)
        XCTAssertEqual([new.tripID, new.serviceDate], ["ic", "2026-12-08"])
        XCTAssertEqual([new.fromSeq, new.toSeq, new.dep, new.arr], [1, 5, Fx.at(10), Fx.at(40)])
        XCTAssertFalse(new.hasLastDep || new.hasLastArr || new.hasLastAt)
        l.hear(trip(j, 0) { $0[0].dep += 180; $0[1].arr += 240 }, ride: 0, leg: 0, at: Date(kante: Fx.at(5)))
        l.lay(now: 0)
        let heard = try ride(1)
        XCTAssertEqual([heard.dep, heard.arr], [Fx.at(10), Fx.at(40)], "as it was planned")
        XCTAssertEqual([heard.lastDep, heard.lastArr, heard.lastAt], [Fx.at(13), Fx.at(44), Fx.at(5)])
        XCTAssertEqual(l.journey.asked().said.leave, Fx.at(7), "what it said last goes with it")
        // on another vehicle: that one, by the times of the plan, and nothing of what was said of the other
        var other = trip(j, 0) { $0[0].dep += 600; $0[1].arr += 600 }
        (other.tripID, other.serviceDate, other.line) = ("ic-later", "2026-12-08", Fx.ic)
        XCTAssertTrue(l.ride(0, with: other, at: Date(kante: Fx.at(6))))
        let on = try ride(1)
        XCTAssertEqual([on.tripID, l.journey.asked().trips[0]], ["ic-later", "ic-later|2026-12-08"])
        XCTAssertEqual([on.dep, on.lastDep], [Fx.at(10), Fx.at(20)])
        XCTAssertEqual(l.journey.asked().said.rides.map(\.firstLeg), [3])
        XCTAssertNil(l.rides[0].said)
        // the walks as the engine planned them, whatever the station's own way is
        var own = try XCTUnwrap(j.parts[2].walk)
        own.durationS = 999
        l.goInside(2, own)
        l.lay(now: 0)
        guard case .walk(let w)? = l.journey.asked().legs[2].kind else { return XCTFail() }
        XCTAssertEqual([w.dep, UInt32(w.durationS)], [Fx.at(40), 300])
    }

    func testSpareInWords() {
        XCTAssertTrue(Spare(120, level: .ok, estimated: false, extraMin: 0).easy)
        XCTAssertTrue(Spare(200, level: .ok, estimated: false, extraMin: 4).short)
        XCTAssertEqual(Spare(45, level: .tight, estimated: true, extraMin: 0).text, "Less than a minute to spare")
        XCTAssertEqual(Spare(200, level: .ok, estimated: true, extraMin: 0).text, "About 3 min to spare")
    }

    // MARK: By the place of the vehicle they sit in

    /// Once its place makes no times any more (they are off it, or it is not known where they are) the engine's own hold again.
    func testTimesByThePlaceGiveWayToTheEnginesOwn() throws {
        let j = twoRides(), id = "ic|\(j.rides[0].legs[0].serviceDate)"
        var l = JourneyTimeline(j, destination: "Home")
        l.apply(trip(j, 0) { $0[$0.count - 1].arr += 120 }, ride: 0, leg: 0, at: Date())
        l.lay(now: 0)
        let engine = try XCTUnwrap(l.rides[0].live[0].trip), said = l.steps[1].t1
        XCTAssertEqual(said, t(42))
        let times = [OwnRide.Times(seq: 5, arr: t(46), dep: nil)]
        XCTAssertFalse(l.hasOwnTimes)
        XCTAssertTrue(l.isNews(times, of: id))
        XCTAssertTrue(l.correct(isSeen: true) { $0 == id ? times : [] })
        l.lay(now: 0)
        XCTAssertTrue(l.hasOwnTimes)
        XCTAssertEqual(l.steps[1].t1, t(46))
        XCTAssertFalse(l.isNews(times, of: id))
        XCTAssertTrue(l.isNews([], of: id), "it makes none now")
        XCTAssertTrue(l.isNews([], of: nil), "they are in none now")
        XCTAssertTrue(l.isNews(times, of: "another"), "they are in another one now")
        XCTAssertTrue(l.correct(isSeen: false) { _ in [] })
        l.lay(now: 0)
        XCTAssertEqual(l.rides[0].live[0].trip, engine)
        XCTAssertEqual(l.steps[1].t1, said)
        XCTAssertFalse(l.hasOwnTimes || l.isNews([], of: nil))
        XCTAssertFalse(l.correct(isSeen: false) { _ in [] }, "nothing is left to change")
    }

    /// Nobody waits for a ride that does not run: the vehicle that comes in its place has to show itself.
    func testACancelledRideIsNotTheOneToLookFor() {
        let j = twoRides(), date = j.rides[0].legs[0].serviceDate
        func ride(_ l: JourneyTimeline, _ id: String? = nil) -> [Int]? {
            TripFollower(l).ownRide(id.map { "\($0)|\(date)" }, now: t(20)).map { [$0.ride, $0.leg] }
        }
        var l = JourneyTimeline(j, destination: "Home")
        XCTAssertEqual(ride(l), [0, 0])
        l.apply(trip(j, 0, cancelled: true) { _ in }, ride: 0, leg: 0, at: Date())
        XCTAssertNil(ride(l), "nor the one after it")
        XCTAssertNil(ride(l, "ic"))
        XCTAssertEqual(ride(l, "s3"), [1, 0], "they sit in that one")
        l.apply(trip(j, 0) { _ in }, ride: 0, leg: 0, at: Date())
        XCTAssertEqual(ride(l), [0, 0], "it runs after all")
    }

    /// A train goes on under another number, and stands for eight minutes: it is the first until it is there, then the next, and known under that one it is not the
    /// first again, whenever that is to arrive.
    func testATrainThatChangesItsNumberIsTheNextOneOnceItIsThere() {
        let mid = Fx.call(5, "Olten", id: olten, label: "4", arr: Fx.at(40), dep: Fx.at(48), pos: north(5000))
        let j = Journey(Fx.journey("through", [
            Fx.ride("one", line: Fx.ic, headsign: "Aarau",
                    from: Fx.call(1, "Bern", id: bern, label: "7", dep: Fx.at(10), pos: north(400)), to: mid),
            Fx.ride("two", line: Fx.ic, headsign: "Aarau", from: mid,
                    to: Fx.call(6, "Aarau", id: zurich, label: "1", arr: Fx.at(70), pos: north(9000)), stay: true),
        ]))
        XCTAssertEqual(j.rides.map(\.legs.count), [2])
        var l = JourneyTimeline(j, destination: "Home")
        func leg(_ id: String?, _ now: Double) -> Int? {
            TripFollower(l).ownRide(id.map { "\($0)|\(j.rides[0].legs[0].serviceDate)" }, now: now)?.leg
        }
        XCTAssertEqual([leg(nil, t(20)), leg("one", t(39)), leg("one", t(41)), leg(nil, t(41))], [0, 0, 1, 1])
        // (the time by its place has gone, and the engine has it come later)
        l.apply(trip(j, 0) { $0[$0.count - 1].arr += 300 }, ride: 0, leg: 0, at: Date())
        XCTAssertEqual([leg("one", t(41)), leg("two", t(41)), leg("two", t(50))], [0, 1, 1])
    }

    // MARK: Platforms

    /// Nobody knows its way: nothing is said of its floors.
    func testAChangeWhoseWayIsNotKnown() {
        var api = twoRides().api
        api.legs[2].walk.approximate = true
        api.legs[3].ride.from.quay.level = -1
        let l = JourneyTimeline(Journey(api), destination: "Home")
        XCTAssertTrue(l.steps[2].isWayUnknown)
        XCTAssertFalse(l.steps[2].isGuess, "its time is the timetable's")
        XCTAssertNil(l.levelChange(2))
    }

    /// Whole minutes as the other apps have them.
    func testTheMinutesOfAWalk() {
        let l = JourneyTimeline(Journey(Fx.direct("a", dep: 10)), destination: "Home")
        for (s, m, minutes) in [(61, 80, 1), (91, 100, 2), (20, 25, 1), (4, 5, 0)] {
            var t = l
            t.add(StepWay(.with {
                ($0.durationS, $0.distanceM) = (Int32(s), UInt32(m))
                $0.geometry = Polyline.encode([north(0), north(Double(m))])
            }, step: 0, ends: l.steps[0].ends!))
            t.lay(now: 0)
            XCTAssertEqual(t.steps[0].minutes, minutes, "\(s) s")
        }
    }

    func testAnotherFloorIsSaid() {
        var api = twoRides().api
        api.legs[1].ride.from.quay.level = -2
        let l = JourneyTimeline(Journey(api), destination: "Home")
        XCTAssertEqual(l.levelChange(0)?.text, "Go down to level −2")
        XCTAssertNil(l.levelChange(2))
        api.legs[1].ride.to.quay.level = -1
        XCTAssertEqual(JourneyTimeline(Journey(api), destination: "Home").levelChange(2)?.text, "Go up to street level")
    }

    func testAChangedPlatformIsAnotherNumber() {
        for (planned, was) in [("8A", nil), ("7", "7")] {
            var api = twoRides().api
            (api.legs[1].ride.from.quay.label, api.legs[1].ride.from.plannedLabel) = ("8", planned)
            XCTAssertEqual(QuayInfo(Journey(SaidStandIn.said(api)).rides[0], arrival: false).planned, was)
            api.clearSaid()
            XCTAssertNil(QuayInfo(Journey(api).rides[0], arrival: false).planned, "nothing is said of it yet")
        }
        XCTAssertEqual(QuayText.key("Gleis 12AB"), "12")
        XCTAssertEqual(QuayText.key("Kante H"), "H")
    }

    // MARK: Via

    private func viaWalk(stay: Int = 900) -> (Journey, JourneyVia) {
        let pin = JourneyVia(
            place: JourneyEnd(title: "Pin", latitude: north(500).latitude, longitude: 7.44),
            stayS: stay
        )
        return (Journey(Fx.journey("v", [
            Fx.walk(.toVia, dep: Fx.at(0), arr: Fx.at(6), from: north(0), to: north(500)),
            Fx.walk(.fromVia, dep: Fx.at(21), arr: Fx.at(24), from: north(500), to: north(700)),
            Fx.ride(
                "b",
                line: Fx.tram9,
                headsign: "x",
                from: Fx.call(1, "Zytglogge", id: bern, label: "A", dep: Fx.at(26), pos: north(700)),
                to: Fx.call(2, "Wabern", id: olten, label: "A", arr: Fx.at(35), pos: north(3000))
            ),
        ])), pin)
    }

    func testAViaOnFoot() {
        let (j, pin) = viaWalk(), l = JourneyTimeline(j, destination: "Home", via: pin)
        XCTAssertEqual(l.steps.map(\.kind), [.walk, .walk, .ride, .arrive])
        XCTAssertEqual(l.steps[0].toName, "Pin")
        XCTAssertEqual([l.steps[1].t0, l.steps[1].t1], [t(21), t(24)])
        XCTAssertNil(l.steps[0].nextRide)
        XCTAssertEqual(l.visit(1)?.i, 0)
        XCTAssertEqual(l.visit(1)?.arrival, t(6))
        XCTAssertEqual(l.viaSpare(at: 1)?.seconds, 120)
        XCTAssertEqual(l.viaOnward(1), 0)
        // what stands at the pin is known: the walk to it says so too, and nothing else is another
        var named = l
        named.nameVias { JourneyEnd(title: "Kramgasse 1", at: $0.coordinate) }
        XCTAssertEqual(named.via?.place.title, "Kramgasse 1")
        XCTAssertEqual(named.steps.map(\.toName), ["Kramgasse 1"] + l.steps.dropFirst().map(\.toName))
    }

    func testAViaStationWithinAChangeTakesItsStayOfTheSpareTime() {
        let stop = JourneyVia(place: JourneyEnd(title: "Olten", latitude: 0, longitude: 0, kanteID: olten), stayS: 120)
        let planned = Journey(SaidStandIn.said(twoRides().api, stays: [(leg: 3, s: 120)]))
        let l = JourneyTimeline(planned, destination: "Home", via: stop, extraMin: 1)
        XCTAssertEqual(l.visit(1)?.i, 2)
        XCTAssertEqual(l.steps[2].spare?.stayS, 120)
        XCTAssertEqual(l.spare(at: 2)?.seconds, 180)
        let gone = stop
        var j = twoRides()
        j.viaLeftOut = true
        XCTAssertNil(JourneyTimeline(j, destination: "Home", via: gone).visit(1))
        // (the next journey is to go by it again)
        let trip = FollowedTrip(to: JourneyEnd(title: "Home", latitude: 0, longitude: 0), via: gone)
        XCTAssertEqual(trip.by([], after: j), trip)
        XCTAssertNil(trip.by([], after: twoRides()).via)
    }

    // MARK: News

    func testWhatChangedIsSaidOnce() {
        let j = twoRides(), now = Date(timeIntervalSince1970: t(0))
        var l = JourneyTimeline(j, destination: "Home"), news = LiveNews(l.rides)
        l.hear(trip(j, 0) { $0[0].dep += 240; $0[0].quay.label = "9" }, ride: 0, leg: 0, at: now)
        XCTAssertEqual(
            news.changes(l.rides, now: now),
            ["IC 8 now leaves from platform 9.", "IC 8 is 4 min late, leaves at 12:14."]
        )
        XCTAssertEqual(news.changes(l.rides, now: now), [])
        l.hear(trip(j, 0) { $0[0].quay.label = "9" }, ride: 0, leg: 0, at: now)
        XCTAssertEqual(news.changes(l.rides, now: now), ["IC 8 is on time again, leaves at 12:10."])
        l.hear(trip(j, 0, cancelled: true) { $0[0].quay.label = "9" }, ride: 0, leg: 0, at: now)
        XCTAssertEqual(news.changes(l.rides, now: now), ["IC 8 is cancelled."])
        XCTAssertEqual(news.changes(l.rides, now: now.addingTimeInterval(200)), [], "not heard of lately: nothing new")
        l.hear(trip(j, 1) { $0[0].skipped = true }, ride: 1, leg: 0, at: now)
        XCTAssertEqual(news.changes(l.rides, now: now), ["S3 no longer stops at Olten."])
        XCTAssertEqual(l.rides[1].trouble(), .from)
        XCTAssertNil(l.rides[1].trouble(aboard: true))
    }

    /// The reminder's notification says it: it is not said twice, and what it does not say is.
    func testWhatANotificationSaysIsNotSaidAgain() {
        let j = twoRides(), now = Date(timeIntervalSince1970: t(0))
        var l = JourneyTimeline(j, destination: "Home"), news = LiveNews(l.rides)
        l.hear(trip(j, 0, cancelled: true) { _ in }, ride: 0, leg: 0, at: now)
        l.hear(trip(j, 1) { $0[0].quay.label = "9" }, ride: 1, leg: 0, at: now)
        XCTAssertEqual(news.changes(l.rides, now: now, isOffSaid: true), ["S3 now leaves from platform 9."])
        XCTAssertEqual(news.changes(l.rides, now: now), [])
    }

    func testARideGoneIsNoNewsButTheStopToGetOffIs() {
        let j = twoRides(), now = Date(timeIntervalSince1970: t(20))
        var l = JourneyTimeline(j, destination: "Home"), news = LiveNews(l.rides)
        l.hear(trip(j, 0) { $0[0].dep += 240; $0[1].skipped = true }, ride: 0, leg: 0, at: now)
        XCTAssertEqual(news.changes(l.rides, now: now), ["IC 8 no longer stops at Olten."])
    }

    func testOldLiveTimesAreSaid() {
        let j = twoRides(), now = Date(timeIntervalSince1970: t(5))
        var l = JourneyTimeline(j, destination: "Home")
        XCTAssertEqual(l.toAsk(now: t(5)).map(\.trip), ["ic", "s3"])
        XCTAssertEqual(l.toAsk(now: t(-40)), [])
        // with a reminder: early too, every five minutes until the live times matter
        XCTAssertEqual(l.toAsk(now: t(-400), isEarly: true).map(\.trip), ["ic", "s3"])
        XCTAssertEqual(l.toAsk(now: l.end + 1900, isEarly: true), [])
        // one that should be there by now too, until it is heard after that: it may be later (the phone was locked)
        XCTAssertEqual(l.toAsk(now: t(43)).map(\.trip), ["ic", "s3"])
        XCTAssertEqual(l.toAsk(now: l.end + 1900), [], "only while its live times matter")
        // (not what the engine knows nothing of; a ride to come is asked for all the same)
        var on = l, none = l
        none.hear([], at: t(43))
        XCTAssertEqual(none.toAsk(now: t(43)).map(\.trip), ["s3"])
        on.hear(trip(j, 0) { _ in }, ride: 0, leg: 0, at: Date(timeIntervalSince1970: t(43)))
        XCTAssertEqual(on.toAsk(now: t(43)).map(\.trip), ["s3"])
        XCTAssertEqual([-10_000, -2000, -1801, -1700, 60].map { l.awaitedS(now: l.start + $0) }, [300, 200, 30, 30, 30])
        XCTAssertNil(l.stale(now: now, offline: true), "no live times: none are old")
        l.hear(trip(j, 0) { _ in }, ride: 0, leg: 0, at: now)
        XCTAssertNil(l.stale(now: now.addingTimeInterval(74), offline: false))
        XCTAssertEqual(l.stale(now: now.addingTimeInterval(75), offline: false), "Live times unavailable")
        XCTAssertNil(l.stale(now: now.addingTimeInterval(75), offline: false, asking: true))
        XCTAssertEqual(l.stale(now: now, offline: true), "Offline · check times at the stop")
    }

    /// The train they are in is four minutes late by where it is, and the engine knows nothing of it: the journey goes by that on the screen, and what the engine is
    /// asked, and what is kept, by what the engine said.
    func testTheTimesOfTheTrainTheyAreInStayOnThePhone() throws {
        SaidStandIn.open()
        let j = twoRides(), now = Date(timeIntervalSince1970: t(20))
        var l = JourneyTimeline(j, destination: "Home")
        l.hear([trip(j, 0) { _ in }, trip(j, 1) { _ in }].enumerated().map { n, x in
            var x = x
            (x.tripID, x.serviceDate) = (j.rides[n].legs[0].tripID, j.rides[n].legs[0].serviceDate)
            return x
        }, at: now.timeIntervalSince1970)
        let asked = l.journey.asked(), arr = try XCTUnwrap(l.rides[0].to.live(arrival: true)),
            spare = try XCTUnwrap(l.journey.saidChange(to: 1)).spareS, leg = l.rides[0].legs[0]
        func correct(by s: Double) {
            l.correct(isSeen: true) {
                $0 == "\(leg.tripID)|\(leg.serviceDate)" ? [.init(seq: Int(leg.to.seq), arr: arr + s, dep: nil)] : []
            }
        }
        for s in [240.0, 300, 240] { correct(by: s) }
        XCTAssertEqual(l.rides[0].to.live(arrival: true), arr + 240)
        XCTAssertEqual(l.journey.saidChange(to: 1)?.spareS, spare - 240, "each time from what the engine said")
        XCTAssertEqual(l.rides[0].said?.alight.lateMin, 4)
        XCTAssertEqual(l.journey.asked(), asked, "nothing of it is asked")
        let kept = try XCTUnwrap(KeptJourney(l, withLive: true)?.timeline(to: "Home"))
        XCTAssertEqual(kept.journey.asked(), asked, "nor kept")
        XCTAssertEqual(kept.rides[0].to.live(arrival: true), arr)
        // (no answer: it stays so; the next one counts again)
        let q = try XCTUnwrap(l.question(now: now.timeIntervalSince1970))
        l.take(nil, to: q, at: now)
        XCTAssertEqual(l.rides[0].to.live(arrival: true), arr + 240)
        l.take(SaidStandIn.refresh([q.journey], [try XCTUnwrap(l.rides[0].live[0].told)]), to: q, at: now)
        XCTAssertEqual(l.rides[0].to.live(arrival: true), arr)
        XCTAssertEqual(l.journey.saidChange(to: 1)?.spareS, spare)
        // by the engine it is there, and it says nothing more of it; they are still on it: that is no failure, and the times are not old
        correct(by: 600)
        let later = Date(timeIntervalSince1970: arr + 200), ask = try XCTUnwrap(l.question(now: arr + 200))
        XCTAssertEqual(ask.asks.map(\.ride), [0, 1])
        l.take(SaidStandIn.refresh([ask.journey], []), to: ask, at: later)
        XCTAssertEqual(l.rides[0].live[0].at, later)
        XCTAssertEqual(l.rides[0].live[0].fails, 0)
        XCTAssertEqual(l.rides[0].to.live(arrival: true), arr + 600)
    }

    /// Heard last on the way, it should have arrived by now: it may be late, for all that is known.
    func testLiveTimesAreOldAlsoPastThePlannedArrival() {
        let j = twoRides(), later = Date(timeIntervalSince1970: t(76))
        var l = JourneyTimeline(j, destination: "Home")
        l.hear(trip(j, 1) { _ in }, ride: 1, leg: 0, at: Date(timeIntervalSince1970: t(60)))
        XCTAssertEqual(l.stale(now: later, offline: false), "Live times unavailable")
        XCTAssertEqual(l.stale(now: later, offline: true), "Offline · check times at the stop")
        // the answer: ten minutes late
        l.hear(trip(j, 1) { $0[$0.count - 1].arr += 600 }, ride: 1, leg: 0, at: later)
        l.lay(now: later.timeIntervalSince1970)
        XCTAssertEqual(l.end, t(83))
        XCTAssertNil(l.stale(now: later, offline: false))
        // heard after its arrival it is there, and nothing gets old; it is asked for until two minutes after that (case 37 of apps/web/tests/test_walkrefine.mts)
        for (heard, asked) in [(t(81), ["s3"]), (t(82) + 30, [])] {
            l.hear(trip(j, 1) { $0[$0.count - 1].arr += 600 }, ride: 1, leg: 0, at: Date(timeIntervalSince1970: heard))
            XCTAssertNil(l.stale(now: Date(timeIntervalSince1970: t(84)), offline: true))
            XCTAssertEqual(l.toAsk(now: t(84)).map(\.trip).filter { $0 == "s3" }, asked)
        }
    }

    /// The network goes right after the plan, before any trip was asked for: the plan's times are live ones that move on.
    func testThePlansLiveTimesAreOldOffline() {
        var a = Fx.direct("a", dep: 10, late: 4)
        let l = JourneyTimeline(Journey(a), destination: "Home"), now = Date(timeIntervalSince1970: t(5))
        XCTAssertNil(l.stale(now: now, offline: true), "the timetable's do not get old")
        a.legs[1].ride.from.live = true
        let live = JourneyTimeline(Journey(a), destination: "Home")
        XCTAssertEqual(live.stale(now: now, offline: true), "Offline · check times at the stop")
        XCTAssertNil(live.stale(now: now, offline: false))
        XCTAssertNil(live.stale(now: Date(timeIntervalSince1970: t(75)), offline: true), "it is over")
    }

    // MARK: Walks

    private func routed(_ change: (inout Kante_V1_Walk) -> Void = { _ in }) -> Kante_V1_Walk {
        .with { w in
            let line = [north(0), north(100), north(200), north(300)]
            w.geometry = Polyline.encode(line)
            w.distanceM = 300
            w.durationS = 240
            w.levels = [0, 0, -1, -1].map { l in .with { $0.level = l } }
            let steps: [(Kante_V1_WalkStepKind, UInt32, UInt32, String)] = [
                (.depart, 0, 1, "Head north"),
                (.stairsDown, 1, 2, "Take the stairs down"),
                (.walk, 2, 3, "Continue"),
                (.arrive, 3, 3, "Arrive")
            ]
            w.steps = steps.map { s in .with { $0.kind = s.0; $0.from = s.1; $0.to = s.2; $0.text = s.3 } }
            change(&w)
        }
    }

    func testTheDirectionsOfAWalk() {
        let p = WalkParts(routed())!
        XCTAssertEqual(p.directions.map(\.kind), [.depart, .stairsDown, .walk])
        XCTAssertEqual(p.directions[1].connector, "stairs")
        XCTAssertEqual(p.floors.map { [$0.from, $0.to] }, [[0, -1]])
        XCTAssertEqual(p.metres, 300)
        XCTAssertFalse(p.isUnchecked)
        XCTAssertNil(WalkParts(.init()))
    }

    func testWhereNoWayIsMappedIsSaid() {
        let p = WalkParts(routed { $0.approxStart = 1; $0.approxEnd = 3 })!
        XCTAssertEqual(p.directions.first?.text, "Walk about 100 m where no way is mapped")
        XCTAssertEqual(p.approxTo, 1)
        XCTAssertNil(p.approxFrom, "the end of the line is no guess")
        XCTAssertTrue(p.isUnchecked)
        let flat = WalkParts(routed { $0.levels = []; $0.steps = []; $0.approxStart = 3 })!
        XCTAssertEqual(flat.directions.map(\.text), ["Walk about 300 m where no way is mapped"])
        XCTAssertTrue(flat.approximate)
    }

    func testDoorsAndAFlatterWay() {
        let p = WalkParts(routed { w in
            w.noStepFreeDoor = true
            w.door.addr = "Kornhausplatz 18"
            w.flatter.extraS = 130
            w.flatter.lessClimbM = 25
        })!
        XCTAssertEqual(p.directions.first?.text, "There is time for a flatter way: 25 m less uphill, 2 min longer")
        XCTAssertEqual(
            p.directions.suffix(2).map(\.text),
            ["No step-free entrance is mapped for this building", "In at the entrance, Kornhausplatz 18"]
        )
        XCTAssertEqual(WalkParts(routed { $0.door.kind = .main })!.directions.last?.text, "In at the main entrance")
    }

    func testTheOfficialChangeTimeHasNoDistance() {
        XCTAssertNil(WalkParts(routed { $0.kind = .transfer; $0.durationS = 60; $0.steps[0].durS = 300 })!.metres)
    }

    func testChangesAcrossTheViaAreNoChanges() {
        XCTAssertEqual(JourneyTimeline(twoRides(), destination: "Home").rowSpares.map(\.seconds), [300])
        var api = twoRides().api
        api.legs[2].walk.kind = .toVia
        XCTAssertEqual(
            JourneyTimeline(Journey(SaidStandIn.said(api)), destination: "Home").rowSpares.count,
            0
        )
    }
}
