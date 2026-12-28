// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

final class GuidanceMathTests: XCTestCase {
    private let bern = CLLocationCoordinate2D(latitude: 46.9490, longitude: 7.4390)
    private let zurich = CLLocationCoordinate2D(latitude: 47.3782, longitude: 8.5402)

    func testDistance() {
        XCTAssertEqual(GuidanceMath.distance(bern, zurich), 95_500, accuracy: 1_500)
        XCTAssertEqual(GuidanceMath.distance(bern, bern), 0, accuracy: 1e-6)
        // 0.001° of latitude is about 111 m
        XCTAssertEqual(
            GuidanceMath.distance(bern, CLLocationCoordinate2D(latitude: 46.9500, longitude: 7.4390)),
            111.2,
            accuracy: 0.5
        )
    }

    func testBearing() {
        let north = CLLocationCoordinate2D(latitude: 46.96, longitude: 7.439)
        let east = CLLocationCoordinate2D(latitude: 46.949, longitude: 7.46)
        let south = CLLocationCoordinate2D(latitude: 46.94, longitude: 7.439)
        let west = CLLocationCoordinate2D(latitude: 46.949, longitude: 7.42)
        XCTAssertEqual(GuidanceMath.bearing(bern, north), 0, accuracy: 0.01)
        XCTAssertEqual(GuidanceMath.bearing(bern, east), 90, accuracy: 0.1)
        XCTAssertEqual(GuidanceMath.bearing(bern, south), 180, accuracy: 0.01)
        XCTAssertEqual(GuidanceMath.bearing(bern, west), 270, accuracy: 0.1)
        // Bern → Zürich: north-east
        XCTAssertEqual(GuidanceMath.bearing(bern, zurich), 59.5, accuracy: 1.5)
    }

    func testTurn() {
        XCTAssertEqual(GuidanceMath.turn(toward: 10, from: 350), 20, accuracy: 1e-9)
        XCTAssertEqual(GuidanceMath.turn(toward: 350, from: 10), -20, accuracy: 1e-9)
        XCTAssertEqual(GuidanceMath.turn(toward: 180, from: 0), 180, accuracy: 1e-9)
        XCTAssertEqual(GuidanceMath.turn(toward: 90, from: 90), 0, accuracy: 1e-9)
        XCTAssertEqual(GuidanceMath.normalized(-90), 270)
        XCTAssertEqual(GuidanceMath.normalized(720), 0)
        XCTAssertEqual(GuidanceMath.turnWords(-5), "Straight ahead")
        XCTAssertEqual(GuidanceMath.turnWords(30), "Slightly right")
        XCTAssertEqual(GuidanceMath.turnWords(-100), "Turn left")
        XCTAssertEqual(GuidanceMath.turnWords(170), "Behind you")
    }

    func testCameraHeading() {
        // ARKit aligned with gravity and heading: −z is north, +x east
        XCTAssertEqual(GuidanceMath.cameraHeading(forwardX: 0, y: 0, z: -1)!, 0, accuracy: 1e-9)
        XCTAssertEqual(GuidanceMath.cameraHeading(forwardX: 1, y: 0, z: 0)!, 90, accuracy: 1e-9)
        XCTAssertEqual(GuidanceMath.cameraHeading(forwardX: 0, y: 0.3, z: 1)!, 180, accuracy: 1e-9)
        XCTAssertEqual(GuidanceMath.cameraHeading(forwardX: -1, y: -0.5, z: 0)!, 270, accuracy: 1e-9)
        XCTAssertNil(GuidanceMath.cameraHeading(forwardX: 0.01, y: -1, z: 0), "pointing at the floor")
    }

    func testArrowNeedsGoodFixHeadingAndDistance() {
        XCTAssertTrue(GuidanceMath.showsArrow(accuracy: 10, heading: 90, distance: 50))
        XCTAssertFalse(GuidanceMath.showsArrow(accuracy: 45, heading: 90, distance: 50), "GPS too rough")
        XCTAssertFalse(GuidanceMath.showsArrow(accuracy: 10, heading: nil, distance: 50), "no heading")
        XCTAssertFalse(GuidanceMath.showsArrow(accuracy: 10, heading: 90, distance: 5), "already there")
        XCTAssertEqual(GuidanceMath.distanceWords(123.4), "123 m")
        XCTAssertEqual(GuidanceMath.distanceWords(1450), "1.4 km")
    }

    // MARK: Phases

    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func context() -> ARGuidanceContext {
        let ride = ARGuidanceContext.Ride(line: "9", destination: "Wabern, Tram-Endstation", mode: "tram",
                                          boardingStopName: "Bern, Zytglogge", boardingLatitude: 46.9478,
                                          boardingLongitude: 7.4475,
                                          quayLabel: "B", quayNoun: "Bay", departure: t0,
                                          alightStopName: "Wabern, Gurtenbahn", alightLatitude: 46.9310,
                                          alightLongitude: 7.4520,
                                          arrival: t0.addingTimeInterval(600))
        return ARGuidanceContext(
            rides: [ride],
            destinationName: "Gurten",
            destinationLatitude: 46.9300,
            destinationLongitude: 7.4500
        )
    }

    /// A fix taken `at` seconds after t0; by default one that is never too old.
    private func fix(_ lat: Double, _ lon: Double, _ acc: Double = 8, at: Double? = nil) -> CLLocation {
        CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
            altitude: 0,
            horizontalAccuracy: acc,
            verticalAccuracy: 5,
            timestamp: at.map { t0.addingTimeInterval($0) } ?? Date.distantFuture
        )
    }

    func testPhaseWithoutGPSFollowsTheTimetable() {
        let c = context()
        XCTAssertEqual(ARPhase.of(c, now: t0.addingTimeInterval(-300), location: nil), .board(0))
        XCTAssertEqual(
            ARPhase.of(c, now: t0.addingTimeInterval(60), location: nil),
            .board(0),
            "two minutes' grace on the platform"
        )
        XCTAssertEqual(ARPhase.of(c, now: t0.addingTimeInterval(200), location: nil), .ride(0))
        XCTAssertEqual(
            ARPhase.of(c, now: t0.addingTimeInterval(700), location: nil),
            .ride(0),
            "a late arrival still counts as on board"
        )
        XCTAssertEqual(ARPhase.of(c, now: t0.addingTimeInterval(950), location: nil), .walk)
    }

    func testWithoutADepartureTimeDistanceDecides() {
        var c = context()
        c.rides[0].departure = nil
        XCTAssertEqual(ARPhase.of(c, now: t0, location: fix(46.9478, 7.4475)), .board(0))
        XCTAssertEqual(ARPhase.of(c, now: t0, location: fix(46.9400, 7.4490)), .ride(0))
    }

    func testAnOldFixCountsAsNone() {
        let c = context()
        // underground: the last fix is the platform's, taken before departure
        let platform = fix(46.9478, 7.4475, at: -30)
        XCTAssertEqual(
            ARPhase.of(c, now: t0.addingTimeInterval(-20), location: platform),
            .board(0),
            "fresh: on the platform"
        )
        XCTAssertEqual(
            ARPhase.of(c, now: t0.addingTimeInterval(300), location: platform),
            .ride(0),
            "stale: the timetable decides"
        )
    }

    func testAFixThatComesAndGoesOnALateRideDoesNotFlap() {
        let c = context()
        let onTheWay = fix(46.9400, 7.4490)
        for t in stride(from: 650.0, through: 880, by: 30) {
            XCTAssertEqual(
                ARPhase.of(c, now: t0.addingTimeInterval(t), location: onTheWay),
                .ride(0),
                "with a fix at \(t) s"
            )
            XCTAssertEqual(
                ARPhase.of(c, now: t0.addingTimeInterval(t), location: nil),
                .ride(0),
                "without one at \(t) s"
            )
        }
    }

    func testPhaseWithGPS() {
        let c = context()
        let atStop = fix(46.9478, 7.4475), onTheWay = fix(46.9400, 7.4490), atEnd = fix(46.9311, 7.4521), there = fix(
            46.9300,
            7.4501
        )
        XCTAssertEqual(ARPhase.of(c, now: t0.addingTimeInterval(-120), location: atStop), .board(0))
        XCTAssertEqual(
            ARPhase.of(c, now: t0.addingTimeInterval(400), location: atStop),
            .board(0),
            "missed it: still on its stop"
        )
        XCTAssertEqual(ARPhase.of(c, now: t0.addingTimeInterval(120), location: onTheWay), .ride(0))
        XCTAssertEqual(ARPhase.of(c, now: t0.addingTimeInterval(600), location: atEnd), .walk)
        XCTAssertEqual(ARPhase.of(c, now: t0.addingTimeInterval(800), location: there), .arrived)
        XCTAssertEqual(ARPhase.of(c, now: t0.addingTimeInterval(120), location: fix(46.9400, 7.4490, 200)), .board(0),
                       "a rough fix counts as none")
    }

    func testRideToBoardCarriesTheRide() {
        let r = context().rides[0]
        XCTAssertEqual(r.boardingPointName, "Bay B")
        XCTAssertEqual(r.rideToBoard.line, "9")
        XCTAssertEqual(r.rideToBoard.dep, t0.timeIntervalSince1970)
    }
}
