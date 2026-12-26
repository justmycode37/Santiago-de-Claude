import CoreLocation
import SwiftUI
import XCTest
@testable import Santiago

/// The tour inside the app: what was open before is there again after it, and its film goes along with the iPhone (docs/tour.md).
@MainActor final class TourTests: XCTestCase {
    /// Journeys are open over the map, and the tour is opened from Settings: they are not over.
    func testAnOpenTripIsThereAgainAfterTheTour() async throws {
        let app = AppModel(), scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Color.clear.journeyLinks().environment(app).environment(app.journeys))
        window.isHidden = false
        defer { window.isHidden = true }
        app.to = .currentLocation(CLLocationCoordinate2D(latitude: 46.9488, longitude: 7.4391))
        app.page = .map
        app.open(.journeys)
        app.page = .now
        try await Task.sleep(for: .milliseconds(200))
        app.makeRoomForTour()
        app.makeRoomForTour() // (once as it is asked for, once as it comes)
        XCTAssertFalse(app.paths.everywhere.contains(where: \.isTrip))
        try await Task.sleep(for: .seconds(1))
        XCTAssertNotNil(app.to, "the trip waits")
        app.endTour()
        XCTAssertEqual(app.page, .now)
        XCTAssertTrue(app.paths[.map].contains(.journeys))
        XCTAssertFalse(app.tripWaits)
        try await Task.sleep(for: .seconds(1))
        XCTAssertNotNil(app.to)
        // (and it can be closed as always)
        app.paths[.map] = []
        try await Task.sleep(for: .seconds(1))
        XCTAssertNil(app.to)
    }

    /// A page that rests on a picture keeps its own when the iPhone goes over to dark.
    func testAPageAtRestKeepsItsPictureInTheDark() async throws {
        let film = TourFilm(isCalm: false, isDark: false)
        defer { film.strike() }
        film.show(.guide)
        film.show(.location)
        XCTAssertEqual(film.picture, TourStill.platform(isDark: false))
        film.wear(isDark: true)
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(film.picture, TourStill.platform(isDark: true))
        XCTAssertFalse(film.isPlaying)
    }
}
