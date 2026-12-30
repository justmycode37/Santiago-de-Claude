// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

final class LiveVehicleMotionTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private let a = CLLocationCoordinate2D(latitude: 46.9480, longitude: 7.4400)
    private var b: CLLocationCoordinate2D { LiveGeo.offset(a, east: 0, north: 1000) } // 1 km north
    private var c: CLLocationCoordinate2D { LiveGeo.offset(b, east: 1000, north: 0) } // then 1 km east
    private let paths = HopPaths()

    private func path(_ pts: [CLLocationCoordinate2D]) -> String {
        Polyline
            .encode(pts, precision: Polyline.hopPrecision)
    }

    /// A hop of 100 s along a bent way a → b → c that is 2 km long.
    private func bentHop(frac: Double? = 0, t: Double? = 1000, motion: HopMotion? = nil) -> VehicleHop {
        VehicleHop(from: a, to: c, dep: 1000, arr: 1100, nextSeq: 2, frac: frac, t: t,
                   way: HopWayData(path: path([a, b, c]), motion: motion))
    }

    func testTheWayShareEvenWithoutMotionAndWithIt() {
        XCTAssertEqual(VehicleMotion.wayShare(nil, 100, 0.3), 0.3)
        // (cruise as the engine works it out: accel · brake · cruise cover the 2 km in just the 100 s of the hop)
        let m = HopMotion(accel: 1, brake: 1, cruise: 27.64, lenM: 2000)
        var last = -1.0
        for i in 0 ... 20 {
            let s = VehicleMotion.wayShare(m, 100, Double(i) / 20)
            XCTAssertGreaterThanOrEqual(s, last, "never back")
            last = s
        }
        XCTAssertEqual(VehicleMotion.wayShare(m, 100, 0), 0, accuracy: 1e-9)
        XCTAssertEqual(VehicleMotion.wayShare(m, 100, 1), 1, accuracy: 1e-9)
        // it speeds up from the stop: less than an even pace in the first tenth, and has gone most of the way by the
        // last tenth
        XCTAssertLessThan(VehicleMotion.wayShare(m, 100, 0.1), 0.1)
        XCTAssertGreaterThan(VehicleMotion.wayShare(m, 100, 0.9), 0.9)
    }

    func testAVehicleGoesOnFromItsAnswerAtThePaceOfItsHop() {
        let v = bentHop(frac: 0.25, t: 1000)
        XCTAssertEqual(VehicleMotion.hopFrac(v, 1000), 0.25, accuracy: 1e-9)
        XCTAssertEqual(VehicleMotion.hopFrac(v, 1025), 0.5, accuracy: 1e-9)
        XCTAssertEqual(VehicleMotion.hopFrac(v, 5000), 1, "stays at the stop it was heading for")
        // no answer time: by its times
        var timed = v
        timed.frac = nil
        timed.t = nil
        XCTAssertEqual(VehicleMotion.hopFrac(timed, 1050), 0.5, accuracy: 1e-9)
        XCTAssertEqual(VehicleMotion.hopFrac(timed, 900), 0)
    }

    func testItIsPlacedAlongItsWayNotOnTheStraightLine() {
        let v = bentHop()
        // half the time of an even hop on a way that is 1 km north, then 1 km east: at the corner
        let mid = VehicleMotion.position(v, at: 1050, paths: paths)
        XCTAssertEqual(LiveGeo.distM(mid, b), 0, accuracy: 3)
        // a quarter of the way: 500 m north
        XCTAssertEqual(
            LiveGeo.distM(VehicleMotion.position(v, at: 1025, paths: paths), LiveGeo.offset(a, east: 0, north: 500)),
            0,
            accuracy: 3
        )
        XCTAssertEqual(LiveGeo.distM(VehicleMotion.position(v, at: 1100, paths: paths), c), 0, accuracy: 3)
    }

    func testWithoutAWayItGoesStraight() {
        var v = bentHop()
        v.way = nil
        let mid = VehicleMotion.position(v, at: 1050, paths: paths)
        XCTAssertEqual(
            LiveGeo.distM(mid, CLLocationCoordinate2D(
                latitude: (a.latitude + c.latitude) / 2,
                longitude: (a.longitude + c.longitude) / 2
            )),
            0,
            accuracy: 1
        )
    }

    func testAPartOfTheWaySentIsReadAsPartOfTheWhole() {
        // the part of the way near the box: from 25 % to 75 % of the whole way (2 km north)
        let part = path([LiveGeo.offset(a, east: 0, north: 500), LiveGeo.offset(a, east: 0, north: 1500)])
        let v = VehicleHop(
            from: a,
            to: LiveGeo.offset(a, east: 0, north: 2000),
            dep: 0,
            arr: 200,
            nextSeq: 1,
            frac: 0.5,
            t: 0,
            way: HopWayData(path: part, start: 0.25, end: 0.75)
        )
        XCTAssertEqual(
            LiveGeo.distM(VehicleMotion.position(v, at: 0, paths: paths), LiveGeo.offset(a, east: 0, north: 1000)),
            0,
            accuracy: 3
        )
        // run off the part sent: it waits at its end until the next answer
        XCTAssertEqual(
            LiveGeo.distM(VehicleMotion.position(v, at: 190, paths: paths), LiveGeo.offset(a, east: 0, north: 1500)),
            0,
            accuracy: 3
        )
    }

    func testAfterItsHopItStandsAtTheStopAndThenDrivesOnward() {
        var v = bentHop()
        v.onward = OnwardHop(
            nextSeq: 3,
            to: LiveGeo.offset(c, east: 0, north: 1000),
            dep: 1130,
            arr: 1190,
            way: HopWayData()
        )
        // reached the stop at 1100, leaves at 1130
        let hop = VehicleMotion.hopAt(v, 1110, paths: paths)
        XCTAssertTrue(hop.standing)
        XCTAssertEqual(LiveGeo.distM(VehicleMotion.position(v, at: 1110, paths: paths), c), 0, accuracy: 3)
        // on the way to the next stop at 1160: halfway
        let next = VehicleMotion.hopAt(v, 1160, paths: paths)
        XCTAssertEqual(next.nextSeq, 3)
        XCTAssertEqual(VehicleMotion.hopFrac(next, 1160), 0.5, accuracy: 1e-9)
        XCTAssertEqual(
            LiveGeo.distM(VehicleMotion.position(v, at: 1160, paths: paths), LiveGeo.offset(c, east: 0, north: 500)),
            0,
            accuracy: 2
        )
    }

    // MARK: Shown

    func testWhatIsShownNeverGoesBackAndCatchesUpAtMostTwiceAsFast() {
        let v = bentHop(frac: 0.2, t: 1000)
        var shown = VehicleMotion.show(nil, answer: v, at: 1020, dt: 0, paths: paths)
        XCTAssertEqual(shown.f, 0.4, accuracy: 1e-6, "the first time it is put where it is")
        // an answer that has it behind (a delay: it is only at 0.3 by its own times now)
        let late = bentHop(frac: 0.3, t: 1030)
        var last = shown.f
        for step in 1 ... 20 {
            shown = VehicleMotion.show(shown, answer: late, at: 1030 + Double(step) * 0.5, dt: 0.5, paths: paths)
            XCTAssertGreaterThanOrEqual(shown.f, last - 1e-9, "never back along its way")
            last = shown.f
        }
    }

    func testItComesToAStandAtTheEndOfItsHop() {
        let m = HopMotion(accel: 1.5, brake: 1.5, cruise: 23.8, lenM: 2000)
        let v = bentHop(frac: 0, t: 1000, motion: m)
        var shown = VehicleMotion.show(nil, answer: v, at: 1000, dt: 0, paths: paths)
        var t = 1000.0
        while t < 1105 {
            t += 0.5
            shown = VehicleMotion.show(shown, answer: v, at: t, dt: 0.5, paths: paths)
        }
        XCTAssertEqual(shown.f, 1, accuracy: 0.005)
        XCTAssertEqual(shown.speed, 0, accuracy: 0.5)
        XCTAssertEqual(LiveGeo.distM(shown.coordinate, c), 0, accuracy: 15)
    }

    func testANewerAnswerForTheSameHopIsFollowedNotJumpedTo() {
        let v = bentHop(frac: 0.2, t: 1000)
        var shown = VehicleMotion.show(nil, answer: v, at: 1000, dt: 0, paths: paths)
        // the next answer has it 8 % further on than shown: it closes the gap over some seconds
        let newer = bentHop(frac: 0.28, t: 1000)
        let after = VehicleMotion.show(shown, answer: newer, at: 1000, dt: 0.5, paths: paths)
        XCTAssertLessThan(after.f, 0.28)
        XCTAssertGreaterThanOrEqual(after.f, shown.f)
        shown = after
        var t = 1000.0
        for _ in 0 ..< 60 {
            t += 0.5
            shown = VehicleMotion.show(shown, answer: newer, at: t, dt: 0.5, paths: paths)
        }
        XCTAssertEqual(shown.f, VehicleMotion.hopFrac(newer, t), accuracy: 0.02)
    }

    /// Its departure is known only a minute after it: it is to be a kilometre further on, and goes away and comes there, never seen between.
    func testOneThatIsFarAheadIsNotSeenToLeap() {
        let end = LiveGeo.offset(a, east: 6000, north: 0)
        func hop(_ dep: Double) -> VehicleHop {
            VehicleHop(
                from: a,
                to: end,
                dep: dep,
                arr: dep + 200,
                nextSeq: 2,
                way: HopWayData(path: path([a, end]))
            )
        }
        let paths = HopPaths()
        var s = VehicleMotion.show(nil, answer: hop(1000), at: 1001, dt: 0, paths: paths), was = s, least = 1.0,
            t = 1001.0
        for k in 1 ... 60 {
            t = 1001 + Double(k) / 30
            s = VehicleMotion.show(s, answer: hop(k < 10 ? 1000 : 930), at: t, dt: 1 / 30, paths: paths)
            if LiveGeo.distM(s.coordinate, was.coordinate) > 10 { XCTAssertLessThan(s.strength, 0.2) }
            (least, was) = (min(least, s.strength), s)
        }
        XCTAssertLessThan(least, 0.2)
        XCTAssertEqual(s.strength, 1)
        XCTAssertEqual(LiveGeo.distM(a, s.coordinate), (t - 930) * 30, accuracy: 60)
        // (seen again after a while it is there at once)
        XCTAssertEqual(
            VehicleMotion
                .show(VehicleMotion.show(nil, answer: hop(1000), at: 1001, dt: 0, paths: paths), answer: hop(930),
                      at: 1010, dt: 9, paths: paths).strength,
            1
        )
    }

    func testBoxes() {
        let box = LiveBox(south: 46.9, west: 7.4, north: 47.0, east: 7.5)
        XCTAssertTrue(VehicleMotion.pad(box, 0.3).contains(box))
        XCTAssertFalse(box.contains(VehicleMotion.pad(box, 0.3)))
        XCTAssertTrue(box.isAskable)
        XCTAssertFalse(LiveBox(south: 46, west: 6, north: 48, east: 9).isAskable)
    }

    func testOnlyAPointInsideTheBoxIsOnTheMap() {
        let b = LiveBox(south: 46.9, west: 7.4, north: 47.0, east: 7.5)
        XCTAssertTrue(b.contains(point: .init(latitude: 46.95, longitude: 7.45)))
        XCTAssertFalse(b.contains(point: .init(latitude: 47.01, longitude: 7.45)))
        XCTAssertFalse(b.contains(point: .init(latitude: 46.95, longitude: 7.39)))
        let wider = VehicleMotion.pad(b, 0.15)
        XCTAssertTrue(wider.contains(point: .init(latitude: 47.01, longitude: 7.45)), "a little around the map is kept")
    }

    /// The way of a ride is text: one that is none may lie anywhere, and is short enough to be asked for.
    func testABoxNowhereOnEarthCanBeAskedFor() {
        let box = LiveBox(south: 300, west: 300, north: 300.01, east: 300.01)
        XCTAssertTrue(box.isAskable)
        XCTAssertEqual(box.proto.southWest.latE7, .max)
        XCTAssertEqual(box.proto.northEast.lonE7, .max)
    }

    func testAPlaceNowhereOnEarthIsTheLastTheEngineKnows() {
        func e7(_ lat: Double, _ lon: Double) -> [Int32] {
            let c = Kante_V1_Coord(CLLocationCoordinate2D(latitude: lat, longitude: lon))
            return [c.latE7, c.lonE7]
        }
        XCTAssertEqual(e7(1e300, -300), [.max, .min])
        XCTAssertEqual(e7(.infinity, -.infinity), [.max, .min])
        XCTAssertEqual(e7(.nan, 7.44), [0, 74_400_000])
        // every place on earth as it is
        XCTAssertEqual(e7(46.9480123, 7.4400001), [469_480_123, 74_400_001])
        XCTAssertEqual(e7(-90, 180), [-900_000_000, 1_800_000_000])
        XCTAssertEqual(e7(90, -180), [900_000_000, -1_800_000_000])
    }

    func testAPathNowhereOnEarthIsWritten() {
        let out: [Double] = [1e300, -1e300, .infinity, -.infinity, .nan, 9.3e11]
        let far: [CLLocationCoordinate2D] = out.map { CLLocationCoordinate2D(latitude: $0, longitude: -$0) } + [a]
        let back = Polyline.decode(Polyline.encode(far))
        XCTAssertEqual(back.count, far.count)
        XCTAssertEqual(back.last?.latitude ?? 0, a.latitude, accuracy: 1e-7)
        XCTAssertEqual(back.last?.longitude ?? 0, a.longitude, accuracy: 1e-7)
    }
}
