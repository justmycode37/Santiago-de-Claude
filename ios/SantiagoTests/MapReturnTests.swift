import CoreLocation
import MapKit
import XCTest
@testable import Santiago

/// Back from a departure's vehicle the map is as it was, unless the traveller moved it.
final class MapReturnTests: XCTestCase {
    private lazy var map: MapModel = {
        let d = UserDefaults(suiteName: "map-return-tests")!
        d.removePersistentDomain(forName: "map-return-tests")
        let m = MapModel(defaults: d)
        m.settled(Self.view(46.948, 7.4474))
        return m
    }()
    private static func view(_ lat: Double, _ lon: Double) -> MapViewport {
        let c = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        return MapViewport(center: c, region: .init(center: c, latitudinalMeters: 900, longitudinalMeters: 900), bounds: GeoBox(west: 7.4, south: 46.9, east: 7.5, north: 47),
                           zoom: 15, heading: 20, pitch: 0, distance: 1500, size: CGSize(width: 393, height: 852))
    }
    private lazy var back = MapReturn(map: map)
    private let card = SheetRoute.vehicle("a|1")
    private var returns = 0

    private func go(_ old: [SheetRoute], _ path: [SheetRoute]) { back.moved(from: old, to: path) { self.returns += 1 } }

    func testBackFromTheCardReturns() {
        back.keep(for: "a|1")
        go([], [card])
        go([card], [card, .journeys])
        go([card, .journeys], [card])
        XCTAssertEqual(back.view?.zoom, 15)
        XCTAssertEqual(returns, 0)
        go([card], [])
        XCTAssertEqual(returns, 1)
        XCTAssertNil(back.view)
        go([.vehicle("a|1")], [])
        XCTAssertEqual(returns, 1, "once")
    }

    func testAPanKeepsTheMapWhereItIs() {
        back.keep(for: "a|1")
        map.gesture(.zoom)
        XCTAssertNotNil(back.view, "a pinch looks closer at what is followed")
        map.gesture(.pan)
        go([card], [])
        XCTAssertEqual(returns, 0)
    }

    func testAnotherScreenInItsPlaceKeepsTheMap() {
        back.keep(for: "a|1")
        go([card], [.vehicle("b|1")])
        go([.vehicle("b|1")], [])
        back.keep(for: "a|1")
        go([card, .journeys], [])
        XCTAssertEqual(returns, 0)
    }

    /// A stop's board that comes back from under a vehicle does not send the map to the stop again; one that is opened anew does.
    func testABoardThatComesBackLeavesTheMap() {
        let stop = AppPlace.currentLocation(map.center), board = SheetRoute.departures(stop)
        XCTAssertTrue(back.isNew(board: board))
        go([board], [board, card])
        go([board, card], [board])
        XCTAssertFalse(back.isNew(board: board))
        go([board], [])
        XCTAssertTrue(back.isNew(board: board))
    }

    /// After a trip the map is where the home sheet had it, or at your place where it was there.
    func testATripEndsWhereItBegan() {
        let bern = map.center, me = CLLocationCoordinate2D(latitude: 46.9485, longitude: 7.4478), far = CLLocationCoordinate2D(latitude: 47.1, longitude: 7.4)
        XCTAssertNil(back.middleOfHome(me: nil))
        XCTAssertEqual(back.middleOfHome(me: me)?.latitude, me.latitude, "the app was opened with the trip")
        back.leftHome(me: me)
        XCTAssertEqual(back.middleOfHome(me: far)?.latitude, far.latitude)
        back.leftHome(me: far)
        XCTAssertEqual(back.middleOfHome(me: me)?.latitude, bern.latitude)
    }

    /// The home sheet is there before the map: it asks for the departures of where that goes, not of where the trip had it.
    func testOnItsWayHomeTheMiddleIsAlreadyThatOfHome() {
        let me = CLLocationCoordinate2D(latitude: 46.9481, longitude: 7.4475)
        back.leftHome(me: me)
        map.settled(Self.view(47.16, 7.99))
        XCTAssertEqual(back.middle.latitude, 47.16)
        back.cameHome(me: me)
        XCTAssertEqual(back.middle.latitude, me.latitude)
        map.settled(Self.view(46.95, 7.45))
        XCTAssertEqual(back.middle.latitude, me.latitude, "at rest for a moment on its way, as the sheets change")
        map.gesture(.pan)
        map.settled(Self.view(46.96, 7.45))
        XCTAssertEqual(back.middle.latitude, 46.96, "moved by a finger")
        back.cameHome(me: me)
        map.setCamera(center: CLLocationCoordinate2D(latitude: 47.1, longitude: 7.4))
        map.settled(Self.view(47.1, 7.4))
        XCTAssertEqual(back.middle.latitude, 47.1, "sent elsewhere")
    }

    func testFollowingYouGoesOn() {
        map.follow = .location
        back.keep(for: "a|1")
        map.follow = .none // (the vehicle's camera)
        go([card], [])
        XCTAssertEqual(map.follow, .location)
    }
}
