import XCTest
@testable import Santiago
// LOGIC_TEST

final class OnboardingTests: XCTestCase {
    func testTheStationModelFrameMatchesTheWebApp() {
        // x = (lng − lng0) × 111 320 × cos(lat0), y = (lat − lat0) × 110 540
        let c = DemoRoute.coordinate((x: 100, y: 200))
        XCTAssertEqual((c.latitude - 46.9488) * 110_540, 200, accuracy: 1e-6)
        XCTAssertEqual((c.longitude - 7.4391) * 111_320 * cos(46.9488 * .pi / 180), 100, accuracy: 1e-6)
    }

    func testTheWalksAreAsLongAsTheWebAppSaysTheyAre() {
        // "40 m" across Hirschengraben, "100 m" to the main entrance
        XCTAssertEqual(DemoRoute.walk1.total, 40, accuracy: 4)
        XCTAssertEqual(DemoRoute.walk3.total, 100, accuracy: 15)
    }

    func testTheTramStopsAreAlongTheTrack() {
        XCTAssertGreaterThan(DemoRoute.sBahnhof, DemoRoute.sHirschengraben)
        XCTAssertLessThan(DemoRoute.rideEnd, DemoRoute.track.total)
        XCTAssertGreaterThan(DemoRoute.rideStart, 0)
    }

    func testBearingsPointTheWayTheLineGoes() {
        let line = DemoRoute.Line([(0, 0), (0, 100), (100, 100)])
        XCTAssertEqual(line.bearing(50), 0, accuracy: 0.01)     // north
        XCTAssertEqual(line.bearing(150), 90, accuracy: 0.01)   // east
        let corner = line.smoothBearing(100)
        XCTAssertTrue(corner > 0 && corner < 90)                // the camera turns through the corner
    }

    func testTheNearestPointOnALine() {
        let line = DemoRoute.Line([(0, 0), (100, 0)])
        XCTAssertEqual(line.nearest(to: (30, 10)), 30, accuracy: 1e-9)
        XCTAssertEqual(line.nearest(to: (-20, 5)), 0, accuracy: 1e-9)
        XCTAssertEqual(line.nearest(to: (500, 5)), 100, accuracy: 1e-9)
    }

    // MARK: The film

    func testTheGuideSaysOneThingAfterTheOther() {
        func card(_ t: Double) -> DemoCard { DemoTimeline.frame(at: t).card }
        XCTAssertEqual(card(0), .walkToTram)
        XCTAssertEqual(card(DemoTimeline.t2 + 1), .waiting)
        XCTAssertEqual(card(DemoTimeline.t3 + 0.5), .onTram)
        XCTAssertEqual(card(DemoTimeline.t4 + 3), .onTram)
        XCTAssertEqual(card(DemoTimeline.t5 + 0.5), .getOff)
        XCTAssertEqual(card(DemoTimeline.t6 + 3), .walkToStation)
        XCTAssertEqual(card(DemoTimeline.end + 5), .arrived)
        XCTAssertEqual(DemoTimeline.tram(at: 0), DemoRoute.rideStart)
        XCTAssertEqual(DemoTimeline.tram(at: DemoTimeline.t5), DemoRoute.rideEnd, accuracy: 0.01)
    }

    func testNeitherYouNorTheCameraEverJump() {
        var last = DemoTimeline.frame(at: 0), t = 0.0
        while t < DemoTimeline.end + 1 {
            t += 1.0 / 60
            let f = DemoTimeline.frame(at: t)
            XCTAssertLessThan(PaceTracker.distance(last.you, f.you), 1.3, "you, at \(t) s")
            XCTAssertLessThan(PaceTracker.distance(last.camera.center, f.camera.center), 1.3, "the camera, at \(t) s")
            XCTAssertLessThan(abs(f.camera.zoom - last.camera.zoom), 0.03, "its height, at \(t) s")
            XCTAssertLessThan(abs(Self.turn(last.camera.heading, f.camera.heading)), 3, "its bearing, at \(t) s")
            last = f
        }
        // the walk ends at the main entrance
        XCTAssertLessThan(PaceTracker.distance(DemoTimeline.frame(at: DemoTimeline.end).you, DemoRoute.coordinate(DemoRoute.walk3Points.last!)), 0.5)
    }

    private static func turn(_ a: Double, _ b: Double) -> Double { let d = (b - a).truncatingRemainder(dividingBy: 360); return d > 180 ? d - 360 : d < -180 ? d + 360 : d }

    func testTheFlightComesDownToTheStationAndStands() {
        XCTAssertEqual(TourFlight.shot(at: 0).zoom, TourFlight.town.zoom)
        let there = TourFlight.shot(at: TourFlight.takes), end = TourFlight.shot(at: TourFlight.end)
        XCTAssertEqual(there.zoom, TourFlight.station.zoom, accuracy: 0.001)
        XCTAssertLessThan(PaceTracker.distance(there.center, TourFlight.station.center), 0.5)
        XCTAssertEqual(end.heading, TourFlight.station.heading + TourFlight.turn, accuracy: 0.001)
        XCTAssertEqual(TourFlight.shot(at: TourFlight.end + 9).heading, end.heading)
        var t = 0.0, last = TourFlight.shot(at: 0)
        while t < TourFlight.end {
            t += 1.0 / 60
            let f = TourFlight.shot(at: t)
            XCTAssertGreaterThanOrEqual(f.zoom, last.zoom - 1e-9)
            XCTAssertLessThan(f.zoom - last.zoom, 0.04)
            XCTAssertLessThan(abs(f.heading - last.heading), 0.5)
            last = f
        }
    }

    // MARK: Which pages, and when

    func testWhatIsAnsweredIsNotAskedAgain() {
        XCTAssertEqual(TourPlan.pages(asksLocation: true, hasHome: false, hasWork: false), TourPage.allCases)
        XCTAssertEqual(TourPlan.pages(asksLocation: false, hasHome: true, hasWork: true), [.hello, .search, .guide, .explore, .travel])
        XCTAssertTrue(TourPlan.pages(asksLocation: false, hasHome: true, hasWork: false).contains(.places), "work is still to be said")
        XCTAssertEqual(TourPlan.pages(asksLocation: true, hasHome: true, hasWork: true).last, .location, "the question comes last")
    }

    func testItComesByItselfOnTheVeryFirstStartOnly() {
        XCTAssertTrue(TourPlan.comesByItself(isUsed: false, asksLocation: true, isOpenedFor: false))
        XCTAssertFalse(TourPlan.comesByItself(isUsed: true, asksLocation: true, isOpenedFor: false), "who has the app already")
        XCTAssertFalse(TourPlan.comesByItself(isUsed: false, asksLocation: false, isOpenedFor: false), "the system's question has its answer")
        XCTAssertFalse(TourPlan.comesByItself(isUsed: false, asksLocation: true, isOpenedFor: true), "a link opened it")
    }

    // MARK: Its journeys

    private func at(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    func testTheJourneysAreNeverInThePast() {
        for now in ["2026-12-28T00:10:00+01:00", "2026-12-28T06:50:00+01:00", "2026-12-28T11:58:00+01:00", "2026-12-28T18:58:00+01:00", "2027-03-28T01:30:00+01:00", "2027-07-01T23:59:00+02:00"].map(at) {
            let found = TourTrips.departures(after: now)
            XCTAssertEqual(found.count, 3)
            XCTAssertEqual(found, found.sorted())
            for d in found {
                XCTAssertGreaterThanOrEqual(d.timeIntervalSince(now), 600)
                let c = SwissDate.calendar.dateComponents([.hour, .minute], from: d)
                XCTAssertEqual(c.minute, 7)
                XCTAssertTrue(TourTrips.hours.contains(c.hour!))
            }
        }
        // (in the evening: tomorrow's first ones)
        XCTAssertEqual(TourTrips.departures(after: at("2026-12-28T19:00:00+01:00")).first, at("2026-12-29T07:07:00+01:00"))
        XCTAssertEqual(TourTrips.chillon(after: at("2026-12-28T10:00:00+01:00")).leaves, "11:04")
        XCTAssertEqual(TourTrips.chillon(after: at("2026-12-28T10:00:00+01:00")).arrives, "13:02")
    }

    func testAJourneyIsWhole() throws {
        let j = try XCTUnwrap(TourTrips.journeys(now: at("2026-12-28T09:41:00+01:00")).first)
        XCTAssertEqual(j.api.legs.count, 2)
        let first = j.api.legs[0].ride, second = j.api.legs[1].ride
        XCTAssertEqual(first.line.name, "IC6")
        XCTAssertEqual((first.from.quay.stationName, second.to.quay.stationName).0, "Bern")
        XCTAssertEqual(second.to.quay.stationName, "Zermatt")
        XCTAssertLessThan(first.to.arr, second.from.dep)
        XCTAssertEqual(j.api.arr - j.api.dep, 127 * 60)
    }
}
