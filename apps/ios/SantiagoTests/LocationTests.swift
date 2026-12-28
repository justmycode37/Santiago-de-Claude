import CoreLocation
import XCTest
@testable import Santiago

/// What the app does with the traveller's place, and what it forgets when it may not know it any more.
@MainActor
final class LocationTests: XCTestCase {
    private let bern = CLLocationCoordinate2D(latitude: 46.94, longitude: 7.43)

    /// A service that has a fix of its own; the simulator's answers do not come in between.
    private func known(accuracy: Double = 6) -> LocationService {
        let l = LocationService()
        l.pretend(
            CLLocation(coordinate: bern, altitude: 540, horizontalAccuracy: accuracy, verticalAccuracy: 8, course: 90,
                       speed: 1, timestamp: Date()),
            heading: 90
        )
        return l
    }

    func testWithoutPermissionThePlaceIsForgotten() {
        for gone in [CLAuthorizationStatus.denied, .notDetermined] {
            let l = known(), app = AppModel(location: l, kante: KanteClient(baseURL: nil))
            l.changed(.authorizedWhenInUse, isPrecise: true)
            XCTAssertNotNil(app.origin)
            l.changed(gone, isPrecise: true)
            XCTAssertNil(l.location)
            XCTAssertNil(l.heading)
            XCTAssertNil(l.headingAccuracy)
            XCTAssertTrue(l.recentFixes.isEmpty)
            XCTAssertNil(app.origin, "no journey starts at the old place")
        }
    }

    /// A page that only asks whether there is a good fix is not drawn again with every one of them.
    func testWhetherThereIsAGoodFixChangesOnlyWhenItDoes() {
        let l = known()
        func fix(_ metres: Double, accuracy: Double = 6, age: Double = 0) -> CLLocation {
            CLLocation(
                coordinate: .init(latitude: bern.latitude + metres / 111_195, longitude: bern.longitude),
                altitude: 540,
                horizontalAccuracy: accuracy,
                verticalAccuracy: 8,
                timestamp: Date(timeIntervalSinceNow: -age)
            )
        }
        l.changed(.authorizedWhenInUse, isPrecise: true)
        XCTAssertTrue(l.hasGoodFix)
        nonisolated(unsafe) var told = 0
        withObservationTracking { _ = l.hasGoodFix } onChange: { told += 1 }
        l.pretend(fix(20))
        l.pretend(fix(40))
        XCTAssertEqual(told, 0)
        l.pretend(fix(60, accuracy: 3000))
        XCTAssertFalse(l.hasGoodFix)
        XCTAssertEqual(told, 1)
        l.simulate(bern)
        XCTAssertTrue(l.hasGoodFix)
        l.pretend(fix(5000, age: 300))
        XCTAssertFalse(l.hasGoodFix, "the phone's own is an old one")
    }

    /// "Precise Location" is off: the start says so, until an exact fix has come or a start is chosen.
    func testARoughStartIsKnownAsOne() {
        let l = known(), app = AppModel(location: l, kante: KanteClient(baseURL: nil))
        XCTAssertFalse(app.isStartRough)
        l.changed(.authorizedWhenInUse, isPrecise: false)
        l.pretend(CLLocation(
            coordinate: bern,
            altitude: 0,
            horizontalAccuracy: 4200,
            verticalAccuracy: -1,
            timestamp: Date()
        ))
        XCTAssertTrue(app.isStartRough)
        app.from = AppPlace(name: "Home", coordinate: bern, kind: .address)
        XCTAssertFalse(app.isStartRough, "a start of their own")
        app.from = nil
        l.changed(.authorizedWhenInUse, isPrecise: true)
        XCTAssertTrue(app.isStartRough, "allowed, but the place is still the old one")
        l.pretend(CLLocation(
            coordinate: bern,
            altitude: 0,
            horizontalAccuracy: 4200,
            verticalAccuracy: -1,
            timestamp: Date()
        ))
        XCTAssertTrue(app.isStartRough)
        l.pretend(CLLocation(
            coordinate: bern,
            altitude: 0,
            horizontalAccuracy: 9,
            verticalAccuracy: 5,
            timestamp: Date()
        ))
        XCTAssertFalse(app.isStartRough)
    }

    /// What the timetable reads of the start does not change with a fix: its rows are not drawn again once a second.
    func testAFixDoesNotChangeWhatThePageReadsOfTheStart() {
        let l = known(), app = AppModel(location: l, kante: KanteClient(baseURL: nil))
        nonisolated final class Count: @unchecked Sendable { var n = 0 }
        let changes = Count()
        XCTAssertEqual(app.originID, app.origin?.id)
        withObservationTracking { _ = (app.originID, app.isStartRough) } onChange: { changes.n += 1 }
        for metres in 1 ... 3 {
            let at = CLLocationCoordinate2D(
                latitude: bern.latitude + Double(metres) / 111_195,
                longitude: bern.longitude
            )
            l.pretend(CLLocation(
                coordinate: at,
                altitude: 540,
                horizontalAccuracy: 6,
                verticalAccuracy: 8,
                timestamp: Date()
            ))
        }
        XCTAssertEqual(changes.n, 0)
        app.from = AppPlace(name: "Home", coordinate: bern, kind: .address)
        XCTAssertEqual(changes.n, 1)
        XCTAssertEqual(app.originID, app.origin?.id)
        app.from = nil
        l.changed(.authorizedWhenInUse, isPrecise: true)
        l.changed(.denied, isPrecise: true)
        XCTAssertFalse(l.isKnown)
        XCTAssertNil(app.originID)
    }

    /// The journey and the day on skis each keep it going in the background, and neither ends it for the other.
    func testTwoReasonsToGoOnInTheBackground() {
        let l = known()
        XCTAssertFalse(l.goesOnUnseen)
        l.setTracking(.precise)
        l.want([.record], for: "outdoors")
        l.setTracking(.off)
        XCTAssertTrue(l.goesOnUnseen, "the journey is over, the day is not")
        l.setTracking(.ride)
        l.want([.measure], for: "outdoors")
        XCTAssertTrue(l.goesOnUnseen)
        l.setTracking(.off)
        XCTAssertFalse(l.goesOnUnseen)
    }

    func testEveryFixIsHeard() {
        let l = known()
        var heard: [Double] = [], first: [Double] = []
        l.listen("a") { first.append($0.horizontalAccuracy) }
        XCTAssertEqual(first, [6], "those of the last minutes too")
        l.onFix = { heard.append($0.horizontalAccuracy) }
        l.pretend(CLLocation(
            coordinate: bern,
            altitude: 540,
            horizontalAccuracy: 7,
            verticalAccuracy: 8,
            timestamp: Date()
        ))
        XCTAssertEqual([first, heard], [[6, 7], [7]])
    }

    func testWhatTheScreenNeedsItFor() {
        let app = AppModel(location: known(), kante: KanteClient(baseURL: nil)), all = app.settings.settings
        defer { app.settings.settings = all }
        app.settings.settings.autoSpeed = false
        XCTAssertEqual(app.locationNeeds, [], "Now does not run the compass, before there is a map either")
        app.map.isCovered = false
        XCTAssertEqual(app.locationNeeds, [.compass], "the map with its dot, and nothing else")
        app.map.isCovered = true
        XCTAssertEqual(app.locationNeeds, [])
        app.map.follow = .location
        app.path = [.journeys]
        app.showAR = true
        app.settings.settings.autoSpeed = true
        XCTAssertEqual(app.locationNeeds, [.map, .way, .camera, .measure])
    }

    /// Then no exact place is to be had: the last one from before is none to leave from either, and the phone does not go on looking for a better one.
    func testWithoutPreciseLocationNothingExactIsLookedFor() {
        let l = known()
        l.changed(.authorizedWhenInUse, isPrecise: true)
        XCTAssertNotNil(l.goodFix)
        XCTAssertEqual(l.plan?.accuracy, .best)
        l.changed(.authorizedWhenInUse, isPrecise: false)
        XCTAssertNil(l.goodFix)
        XCTAssertFalse(l.hasGoodFix)
        XCTAssertEqual(l.plan?.accuracy, .hundredMetres)
        l.renew()
        XCTAssertEqual(l.plan?.accuracy, .hundredMetres, "nor when it is asked for anew")
        // (a place that is only pretended, in the testing tools, counts all the same)
        l.simulate(bern)
        XCTAssertNotNil(l.goodFix)
    }

    func testInAStationTheDotStandsOnItsWays() throws {
        let name = "location-inside-tests", defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let map = MapModel(defaults: defaults), platform = CLLocationCoordinate2D(
            latitude: bern.latitude + 0.0004,
            longitude: bern.longitude
        )
        map.located(bern, accuracy: 40)
        map.stands(inside: platform, accuracy: 5)
        XCTAssertEqual(map.here?.at.latitude, platform.latitude)
        XCTAssertEqual(map.here?.accuracy, 5)
        let later = CLLocationCoordinate2D(latitude: bern.latitude - 0.0003, longitude: bern.longitude)
        map.located(later, accuracy: 50)
        XCTAssertEqual(map.here?.at.latitude, platform.latitude, "a fix through the roof takes it nowhere")
        map.stands(inside: nil)
        XCTAssertEqual(
            map.here?.at.latitude,
            later.latitude,
            "and the last one counts again when the station says nothing any more"
        )
        XCTAssertEqual(map.here?.accuracy, 50)
        // What the dot stands on goes by that place and its level, not by what a fix says meanwhile, nor by what comes of the world for that fix.
        map.stands(inside: platform, accuracy: 4, level: -1)
        map.located(later, accuracy: 30, height: (400, 5))
        map.stands(at: later)
        XCTAssertEqual(map.fix?.goes, .walks(under: true))
        XCTAssertNil(map.fix?.altitude)
        XCTAssertEqual(map.fix?.at.latitude, platform.latitude)
        XCTAssertEqual(map.here?.at.latitude, platform.latitude)
        map.stands(inside: platform, accuracy: 4, level: 0)
        XCTAssertEqual(map.fix?.goes, .walks(under: false), "the same place, a level higher")
        map.stands(inside: nil)
        XCTAssertEqual(map.fix?.altitude, 400, "the last fix again")
        map.stands(inside: platform)
        map.forgetPlace()
        XCTAssertNil(map.here)
        XCTAssertNil(map.fix)
    }

    func testTheMapForgetsItToo() throws {
        let name = "location-tests", defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let map = MapModel(defaults: defaults)
        map.located(bern, accuracy: 6)
        map.follow = .location
        XCTAssertEqual(MapModel(defaults: defaults).start.zoom, 15, "the next start opens there")
        map.forgetPlace()
        XCTAssertNil(map.here)
        XCTAssertEqual(map.follow, .none)
        XCTAssertEqual(MapModel(defaults: defaults).start.zoom, 13)
    }
}
