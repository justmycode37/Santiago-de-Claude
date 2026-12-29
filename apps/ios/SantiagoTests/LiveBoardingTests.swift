// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// Who stands where their next ride is boarded is there: nothing says to walk, nothing to hurry, no line is left, and no other way is asked for (docs/live.md). Made-up places and fixes.
final class LiveBoardingTests: XCTestCase {
    private let noon = Town.noon

    /// From a door 200 m to the south, through the underpass, to the train's platform that goes to the east.
    private func toTrain(leaves: Double = 600, climbs: Bool = false) -> Traveller {
        var walk = Town.walk(
            .access,
            [Town.at(-120, -160), Town.at(-120, -40), Town.at(0, -40), Town.at(0, 0)],
            dep: noon,
            seconds: 300
        )
        if climbs {
            walk.walk.levels = [0, 0, -1, 0].map { level in .with { $0.level = level } }
            walk.walk.stairsUp = 20
        }
        return Traveller([walk, train(leaves)], to: "B")
    }
    private func train(_ leaves: Double) -> Kante_V1_Leg {
        Town.ride(
            "S1",
            Town.stop(1, "a", "A", Town.at(0, 0), at: noon + leaves, label: "2"),
            Town.stop(2, "b", "B", Town.at(9000, 0), at: noon + leaves + 500, label: "1"),
            category: "S",
            mode: .rail
        )
    }
    /// They stand at a place, with a position that hops so many metres round it. What is said at the end, and after how many seconds they were first told to wait.
    @discardableResult
    private func stand(
        _ m: inout Traveller, _ e: Double, _ n: Double, hop: Double = 4, acc: Double = 14, speed: Double? = 0.1,
        from: Double, for s: Int
    ) -> Int? {
        var first: Int?
        for i in 0 ..< s {
            let a = Double(i) * 2.4
            m.fix(e + hop * cos(a), n + hop * sin(1.7 * a), from + Double(i), acc: acc, speed: speed)
            if first == nil, m.says?.action == .wait { first = i }
        }
        return first
    }

    func testOnThePlatformNobodyIsSentThere() throws {
        // (90 m along the platform, 40 m further than the walk ends and beside it, and on the far side of it)
        for (e, n) in [(-90.0, 6.0), (-40, 8), (150, -8), (20, 28)] {
            var m = toTrain()
            let after = stand(&m, e, n, from: noon + 400, for: 60), g = try XCTUnwrap(m.says)
            XCTAssertLessThan(try XCTUnwrap(after, "\(e) \(n)"), 25)
            XCTAssertEqual(g.action, .wait)
            XCTAssertEqual(g.place, "Platform 2")
            XCTAssertNil(g.metres)
            XCTAssertNil(g.hurry)
            XCTAssertEqual(g.leaves, "in 2 min")
            XCTAssertTrue(m.asked.isEmpty, "another way asked for \(m.asked.count) times")
            // (nothing of the walk is left to draw)
            let p = try XCTUnwrap(m.f.mapProgress(now: m.now))
            XCTAssertTrue(p.step > 0 || p.km >= m.f.layout.lens[0] - 0.01, "\(p)")
            XCTAssertFalse(m.shown.off)
        }
    }

    func testAlsoBeforeTheTripStartsAndOnTheLockScreen() throws {
        var m = toTrain(leaves: 1200)
        stand(&m, -60, 5, from: noon - 300, for: 40)
        let g = try XCTUnwrap(m.says), t = TripNow(m.f, g, now: m.now)
        XCTAssertEqual(g.action, .wait)
        XCTAssertEqual(t.verb, "Get on")
    }

    func testAPositionThatHopsAndAGapDoNotSendThemBack() {
        var m = toTrain(leaves: 900)
        stand(&m, -90, 6, from: noon + 300, for: 40)
        // (tens of metres off for a moment, then nothing for two minutes, then coarse)
        for (k, p) in [(-60.0, 70.0), (-150, -45), (-90, 40)].enumerated() {
            m.fix(p.0, p.1, noon + 341 + Double(k), acc: 25)
            XCTAssertEqual(m.says?.action, .wait, "\(p)")
        }
        stand(&m, -80, 15, hop: 20, acc: 30, speed: nil, from: noon + 460, for: 30)
        XCTAssertEqual(m.says?.action, .wait)
        XCTAssertTrue(m.asked.isEmpty)
    }

    func testWhoWalksOffIsOnTheirWayAgain() {
        var m = toTrain(leaves: 1200)
        stand(&m, 0, 5, from: noon + 300, for: 30)
        for i in 0 ..< 110 { m.fix(0, -1.3 * Double(i), noon + 330 + Double(i), acc: 8, speed: 1.3) }
        XCTAssertNotEqual(m.says?.action, .wait)
    }

    func testBelowThePlatformAndAcrossTheTracksTheyAreNot() {
        // on their way there through the underpass, seen as well as in the open
        var m = toTrain(climbs: true)
        for i in 0 ..< 80 {
            m.fix(-120 + 1.3 * Double(i), -40, noon + 200 + Double(i), acc: 12, speed: 1.3)
            XCTAssertEqual(m.says?.action, .walk, "\(i)")
        }
        // on platform 1, which others leave from
        m = toTrain(climbs: true)
        m.f.otherEdges = [0: [PlatformEdge(
            ref: "1",
            key: "1",
            recordedBearing: false,
            longitude: Town.at(0, -25).longitude,
            latitude: Town.at(0, -25).latitude
        )]]
        XCTAssertNil(stand(&m, -70, -24, from: noon + 300, for: 90))
    }

    func testAnotherPlatformIsAnotherPlace() {
        var m = toTrain(leaves: 1200)
        stand(&m, -90, 6, from: noon + 300, for: 40)
        XCTAssertEqual(m.says?.action, .wait)
        m.live { t in (t.calls[0].quay.label, t.calls[0].quay.pos) = ("7", Kante_V1_Coord(Town.at(0, 120))) }
        stand(&m, -90, 6, from: noon + 345, for: 30)
        XCTAssertEqual(m.says?.action, .walk)
    }

    /// They stand there already when they press Start: the fixes of before count.
    func testWhoStartsAtTheStopIsThereAtOnce() {
        var m = toTrain()
        for i in 0 ..< 30 { _ = m.f.note(LiveFix(
            coordinate: Town.at(-40, 8 + Double(i % 3)), accuracy: 9, time: (noon + 100 + Double(i)) * 1000
        ), now: noon + 130) }
        m.now = noon + 130
        XCTAssertEqual(m.says?.action, .wait)
        XCTAssertNil(m.says?.hurry)
    }

    /// Metres by a rough fix, or an old one, are none to go by.
    func testNoMetresAreSaidByAPoorPosition() {
        var m = toTrain()
        m.fix(-120, -140, noon + 10, acc: 12)
        XCTAssertNotNil(m.says?.metres)
        m.wait(until: noon + 35)
        XCTAssertNil(m.says?.metres)
        XCTAssertEqual(m.says?.action, .walk)
        m.fix(-120, -120, noon + 36, acc: 48)
        XCTAssertNil(m.says?.metres)
        m.fix(-120, -110, noon + 40, acc: 15)
        XCTAssertNotNil(m.says?.metres)
    }

    /// The station has them on the platform, and their train is moved to another one: what it said was of the old one.
    func testWhatTheStationSaidOfTheOldPlatformIsOver() {
        var m = toTrain(leaves: 1200)
        for i in 0 ..< 60 { m.fix(-120 + 2 * Double(i), -40, noon + 200 + Double(i), acc: 12, speed: 1.3) }
        m.f.stationAlong(240, step: 0, now: m.now, isThere: true)
        m.wait(until: m.now + 1)
        XCTAssertEqual(m.says?.action, .wait)
        m.live { t in (t.calls[0].quay.label, t.calls[0].quay.pos) = ("7", Kante_V1_Coord(Town.at(0, 120))) }
        XCTAssertFalse(m.f.isStationMatched(0, now: m.now))
        m.wait(until: m.now + 1)
        XCTAssertEqual(m.says?.action, .walk)
    }

    /// Near the end of the walk by its metres, and by the station's model on another platform or before the stairs: they still walk.
    func testNearTheEndButElsewhereTheyWalk() {
        for isElsewhere in [false, true] {
            var m = toTrain(leaves: 1200)
            for i in 0 ..< 60 { m.fix(-120 + 2 * Double(i), -40, noon + 200 + Double(i), acc: 12, speed: 1.3) }
            m.f.stationAlong(m.f.layout.lens[0] * 1000 - 10, step: 0, now: m.now, isElsewhere: isElsewhere)
            XCTAssertEqual(m.says?.action, isElsewhere ? .walk : .wait)
        }
    }

    /// Up on the platform while the station still has them on the stairs to it: no hurry once they stand there; but for who stands somewhere else, or still walks.
    func testNobodyIsHurriedOnThePlatformThoughTheStationIsLate() {
        for (n, isHurried) in [(3.0, false), (-90, true)] {
            var m = toTrain(climbs: true)
            for i in 0 ..< 60 { m.fix(-120 + 2 * Double(i), -40, noon + 440 + Double(i), acc: 12, speed: 1.3) }
            func onStairs() {
                m.f.stationAlong(m.f.layout.lens[0] * 1000 - 20, step: 0, now: m.now, isElsewhere: true)
            }
            onStairs()
            for k in 1 ... 25 {
                m.fix(0, -40 + (n + 40) * Double(k) / 25, m.now + 1, acc: 9, speed: 1.7)
                onStairs()
            }
            XCTAssertNotNil(m.says?.hurry, "\(n): they walk")
            for _ in 0 ..< 2 { m.fix(0, n, m.now + 1, acc: 9, speed: 0.1); onStairs() }
            XCTAssertEqual(m.says?.action, .walk)
            XCTAssertEqual(m.says?.hurry != nil, isHurried, "\(n)")
        }
    }

    // MARK: Below ground

    /// Down from the street to a platform three floors below, and the train from there; then the walk up from the next station like it.
    private func below(egress: Bool = false) -> Traveller {
        var walk = Town.walk(
            .access,
            [Town.at(-200, 0), Town.at(-100, 0), Town.at(-60, 0), Town.at(0, 0)],
            dep: noon,
            seconds: 200
        )
        walk.walk.levels = [0, 0, -3, -3].map { level in .with { $0.level = level } }
        var legs = [walk, train(300)]
        if egress {
            var up = Town.walk(
                .egress,
                [Town.at(9000, 0), Town.at(9060, 0), Town.at(9100, 0), Town.at(9300, 0)],
                dep: noon + 800,
                seconds: 250
            )
            up.walk.levels = [-3, -3, 0, 0].map { level in .with { $0.level = level } }
            legs.append(up)
        }
        var m = Traveller(legs, to: "B")
        for i in m.f.trip.steps.indices where m.f.trip.steps[i].isFoot { m.f.trip.steps[i].isStations = true }
        for i in 0 ..< 120 { m.fix(-200 + 1.3 * Double(i), 0, noon + 100 + Double(i), acc: 10, speed: 1.3) }
        return m
    }

    /// Fixes come through the roof, coarse: they stay on the way until the train goes, and are in it then, whether the phone tells its speed, or not, or nothing comes at all.
    func testTheTrainBelowGroundTakesThemAlong() throws {
        for (speed, comes) in [(15.0 as Double?, true), (nil, true), (nil, false)] {
            var m = below()
            for i in 0 ..< 70 where i % 5 == 0 { m.fix(-40, 45, noon + 225 + Double(i), acc: 45) }
            XCTAssertEqual(m.f.track?.i, 0)
            for i in 1 ... 120 {
                let t = noon + 300 + Double(i)
                if comes, i % 4 == 0 { m.fix(15 * Double(i), 40, t, acc: speed == nil ? 80 : 45, speed: speed) }
                else { m.wait(until: t) }
            }
            XCTAssertEqual(m.f.progress(now: m.now)?.i, 1, "speed \(speed ?? -1), fixes \(comes)")
            XCTAssertNotEqual(m.says?.action, .walk)
        }
    }

    /// The vehicle's own tracker knows it first.
    func testTheVehicleTheyAreInTakesThemFromTheWalk() {
        var m = below()
        let id = m.f.trip.rides[0].legs[0]
        m.f.underWay = m.f.step(riding: "\(id.tripID)|\(id.serviceDate)")
        XCTAssertEqual(m.f.underWay, 1)
        m.fix(60, 40, noon + 290, acc: 60)
        XCTAssertEqual(m.f.track?.i, 1)
        XCTAssertFalse(m.shown.off)
    }

    /// Off the train at the next station below ground a coarse fix puts them on no walk before it, and holds them on this one.
    func testAfterTheRideTheNextWalkBelowHoldsThem() throws {
        var m = below(egress: true)
        for i in 1 ... 98 { m.fix(90 * Double(i), 30, noon + 300 + 5 * Double(i), acc: 45, speed: 18) }
        m.f.gotOff(1, .init(id: "x", seq: 2, t: noon + 800, place: nil, sigma: 20), now: noon + 800)
        XCTAssertEqual(m.f.track?.i, 2)
        for i in 1 ... 30 { m.fix(8950, 60, noon + 800 + 4 * Double(i), acc: 45) }
        XCTAssertEqual(m.f.track?.i, 2)
        XCTAssertEqual(m.f.track?.off, false)
        // Fixes of 15 m that hop among a few places have them nowhere else …
        for i in 0 ..< 40 {
            let (e, n) = [(8960.0, 40.0), (9040, -35), (9075, 30)][i / 4 % 3]
            m.fix(e, n, noon + 930 + Double(i), acc: 15)
        }
        XCTAssertLessThan(try XCTUnwrap(m.f.track).kmIn, 0.06)
        // … and those that go along the street do, though none is better than that.
        for i in 0 ..< 40 { m.fix(9110 + 1.3 * Double(i), 6, noon + 975 + Double(i), acc: 17, speed: 1.3) }
        XCTAssertGreaterThan(try XCTUnwrap(m.f.track).kmIn, 0.11)
        XCTAssertEqual(m.f.track?.off, false)
    }

    /// No fix for minutes, and their train has left: who still walks through the station by the phone's motion walks, and is not told where to get off.
    func testWhoStillWalksBelowIsNotOnTheTrainThatLeft() {
        var m = below()
        for i in 0 ... 180 {
            m.wait(until: noon + 220 + Double(i))
            m.f.stationAlong(155 + Double(i) / 6, step: 0, now: m.now)
            XCTAssertEqual(m.f.track?.i, 0, "\(i)")
            XCTAssertNotEqual(m.says?.action, .alight, "\(i)")
        }
        // (they walk no more: they may as well be in a train that nobody has seen)
        for _ in 0 ..< 40 {
            m.wait(until: m.now + 1)
            m.f.stationAlong(185, step: 0, now: m.now)
        }
        XCTAssertNil(m.f.track)
    }

    /// The last fix is one of the train: once they are off, or it is old, it does not keep the station from leading them; and they are shown where the station has them, not at their coach.
    func testTheTrainsLastFixDoesNotHoldThemBelow() throws {
        var m = below(egress: true)
        for i in 1 ... 98 { m.fix(90 * Double(i), 30, noon + 300 + 5 * Double(i), acc: 45, speed: 18) }
        XCTAssertNil(m.f.stationFix(now: noon + 792), "they ride")
        let coach = Town.at(8950, 0)
        m.wait(until: noon + 800)
        m.f.gotOff(1, .init(id: "x", seq: 2, t: noon + 800, place: coach, sigma: 20), now: noon + 800)
        let fix = try XCTUnwrap(m.f.stationFix(now: noon + 801))
        XCTAssertNil(fix.speed)
        XCTAssertLessThan(LiveGeo.distM(fix.coordinate, Town.at(9000, 0)), 60)
        m.wait(until: noon + 820)
        XCTAssertLessThan(LiveGeo.distM(try XCTUnwrap(m.f.shownPosition(now: m.now)), coach), 1)
        m.f.stationAlong(70, step: 2, now: m.now)
        XCTAssertLessThan(LiveGeo.distM(try XCTUnwrap(m.f.shownPosition(now: m.now)), Town.at(9070, 0)), 2)
        // (a new one of a train does)
        m.fix(9070, 30, noon + 825, acc: 45, speed: 18)
        XCTAssertNil(m.f.stationFix(now: m.now))
        XCTAssertNotNil(m.f.stationFix(now: m.now + 11), "it is old")
    }

    /// Two lifts one after the other at the same place: in the second nobody is told of the first.
    func testTheNextOfTwoLiftsIsSaid() {
        var m = Traveller([Town.walk(.access, [Town.at(0, 0), Town.at(300, 0)], dep: noon, seconds: 230)], to: "Work")
        m.fix(0, 0, noon)
        let (a, b) = (Town.at(0, 0), Town.at(60, 0))
        func lift(_ from: Double, _ to: Double) -> StationWalk.Direction {
            .init(
                kind: .stairsUp,
                text: "Lift to \(Int(to))",
                coordinates: [b, b],
                connector: "lift",
                from: from,
                to: to
            )
        }
        let walk = StationWalk(
            coordinates: [a, b, b, b, Town.at(120, 0)],
            levels: [-2, -2, -1, 0, 0],
            length: 120,
            seconds: 200,
            directions: [
                .init(kind: .depart, text: "Walk 60 m", coordinates: [a, b]), lift(-2, -1), lift(-1, 0),
                .init(kind: .walk, text: "Walk 60 m", coordinates: [b, Town.at(120, 0)])
            ],
            floors: [],
            startsAtPlatform: true,
            endsAtPlatform: false
        )
        XCTAssertTrue(m.f.stationWay(.init(walk: walk, past: nil, joined: nil), step: 0, now: noon + 1, level: -2))
        func cue(_ metres: Double, _ level: Double) -> String? {
            m.f.stationAlong(metres, step: 0, now: noon + 2, level: level)
            return m.f.guidance(now: noon + 2)?.cue
        }
        XCTAssertEqual(cue(30, -2), "Lift to -1")
        XCTAssertEqual(cue(60, -2), "Lift to -1")
        XCTAssertEqual(cue(60, -1), "Lift to 0")
        XCTAssertNil(cue(80, 0))
    }

    /// The tram's stop in the street, with the position of one who came up from below: rough, no speed, hopping among a few places.
    /// They wait at bay C, and the bus leaves from the next one now: while the walk still ends at C they are not told to wait there. Where nobody knows the bays, nobody can tell.
    func testAnotherBayOfTheStopIsNotTheirs() {
        for isKnown in [true, false] {
            var m = Traveller([
                Town.walk(.access, [Town.at(-200, 0), Town.at(0, 0)], dep: noon, seconds: 160),
                Town.ride(
                    "10",
                    Town.stop(1, "c", "A", Town.at(0, 0), at: noon + 900, label: "C"),
                    Town.stop(2, "b", "B", Town.at(900, 0), at: noon + 1100)
                )
            ], to: "B")
            if isKnown {
                m.f.otherEdges = [0: [("C", 0.0), ("D", 40)].map { ref, e in PlatformEdge(
                    ref: ref,
                    key: ref,
                    recordedBearing: false,
                    longitude: Town.at(e, 0).longitude,
                    latitude: Town.at(e, 0).latitude
                ) }]
            }
            stand(&m, 0, 3, from: noon + 200, for: 40)
            XCTAssertEqual(m.says?.action, .wait)
            m.live(refines: false) { t in
                (t.calls[0].quay.label, t.calls[0].quay.pos) = ("D", Kante_V1_Coord(Town.at(40, 0)))
            }
            stand(&m, 0, 3, from: noon + 240, for: 4)
            XCTAssertEqual(m.says?.action, isKnown ? .walk : .wait, "\(isKnown)")
        }
    }

    func testAtTheTramStopThePositionMayWander() throws {
        var m = Traveller([
            Town.walk(.access, [Town.at(-200, 0), Town.at(-60, 40), Town.at(0, 0)], dep: noon, seconds: 200),
            Town.ride(
                "6",
                Town.stop(1, "a", "A", Town.at(0, 0), at: noon + 600, label: "C"),
                Town.stop(2, "b", "B", Town.at(0, 900), at: noon + 800),
                category: "T",
                mode: .tram
            )
        ], to: "B")
        for i in 0 ..< 12 { m.fix(-160 + 12 * Double(i), 60 - 3 * Double(i), noon + 100 + 5 * Double(i), acc: 40) }
        let asked = m.asked.count
        let after = stand(&m, -24, 22, hop: 10, acc: 12, speed: nil, from: noon + 170, for: 120)
        XCTAssertLessThan(try XCTUnwrap(after), 50)
        XCTAssertEqual(m.says?.action, .wait)
        XCTAssertNil(m.says?.hurry)
        XCTAssertLessThanOrEqual(m.asked.count - asked, 1)
        // (and it leaves with them: they are on it)
        for i in 0 ..< 40 { m.fix(0, 10 * Double(i), noon + 600 + Double(i), acc: 10, speed: 10) }
        XCTAssertEqual(m.says?.action, .alight)
    }
}
