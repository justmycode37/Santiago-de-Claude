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
        m.settled(MapViewport(
            center: bern,
            region: .init(center: bern, latitudinalMeters: 900, longitudinalMeters: 900),
            bounds: GeoBox(west: 7.4, south: 46.9, east: 7.5, north: 47),
            zoom: 15,
            heading: 20,
            pitch: 0,
            distance: 1500,
            size: CGSize(width: 393, height: 852)
        ))
        return m
    }()
    private lazy var back = MapReturn(map: map)
    private let card = SheetRoute.vehicle("a|1")
    private var returns = 0

    private func go(_ old: [SheetRoute], _ path: [SheetRoute]) {
        back.moved(from: old, to: path) { self.returns += 1 }
    }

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

    func testFollowingYouGoesOn() {
        let host = map.hostView()
        host.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        host.view.layoutIfNeeded()
        map.goAlong(.here)
        back.keep(for: "a|1")
        map.goAlong(.vehicle("a|1", near: true))
        go([card], [])
        XCTAssertEqual(map.follows, .here)
    }
}
