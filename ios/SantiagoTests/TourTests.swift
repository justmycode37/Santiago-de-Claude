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
        film.show(.arrived)
        film.show(.look)
        XCTAssertEqual(film.picture, TourStill.name(.arrival, isDark: false))
        film.wear(isDark: true)
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(film.picture, TourStill.name(.arrival, isDark: true))
        XCTAssertFalse(film.isPlaying)
    }

    /// A file that is no film, and none at all: the pictures take its place, and what the guide says goes on.
    func testWhereTheFilmCannotBeOpenedItsPicturesAreShown() async throws {
        let broken = URL.temporaryDirectory.appending(path: "tour-broken.mov")
        try Data("no film".utf8).write(to: broken)
        defer { try? FileManager.default.removeItem(at: broken) }
        for file in [broken, nil] {
            let film = TourFilm(isCalm: false, isDark: false) { _ in file }
            defer { film.strike() }
            film.show(.hello)
            for _ in 0..<100 where film.picture != TourStill.name(.bern, isDark: false) { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertEqual(film.picture, TourStill.name(.bern, isDark: false))
            XCTAssertTrue(film.isPlaying)
            for _ in 0..<200 where film.shot == .bern { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertEqual(film.shot, .aare, "it goes on")
            film.toggle()
            XCTAssertFalse(film.isPlaying)
        }
    }

    /// The tour comes over the page that is there: the map is not opened for it, so it stays asleep.
    func testTheTourDoesNotOpenTheMap() {
        let app = AppModel()
        app.wantsOnboarding = true
        XCTAssertTrue(app.isTouring)
        app.makeRoomForTour()
        XCTAssertEqual(app.page, .now, "the page stays")
        app.endTour()
        XCTAssertFalse(app.isTouring)
    }
}
