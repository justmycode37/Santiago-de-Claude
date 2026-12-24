import CoreLocation
import MapKit
import XCTest
@testable import Santiago

/// Back from a departure's vehicle the map is as it was, unless the traveller moved it.
final class MapReturnTests: XCTestCase {
    private lazy var map: MapModel = {
        let d = UserDefaults(suiteName: "map-return-tests")!
        d.removePersistentDomain(forName: "map-return-tests")
        let m = MapModel(defaults: d), bern = CLLocationCoordinate2D(latitude: 46.948, longitude: 7.4474)
        m.settled(MapViewport(center: bern, region: .init(center: bern, latitudinalMeters: 900, longitudinalMeters: 900), bounds: GeoBox(west: 7.4, south: 46.9, east: 7.5, north: 47),
                              zoom: 15, heading: 20, pitch: 0, distance: 1500, size: CGSize(width: 393, height: 852)))
        return m
    }()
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

    func testFollowingYouGoesOn() {
        map.follow = .location
        back.keep(for: "a|1")
        map.follow = .none // (the vehicle's camera)
        go([card], [])
        XCTAssertEqual(map.follow, .location)
    }
}
