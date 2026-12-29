import AVFoundation
import CoreLocation
import SwiftUI
import XCTest
@testable import Santiago

/// The tour inside the app: what was open before is there again after it, and its film goes along with the iPhone (docs/tour.md).
@MainActor final class TourTests: XCTestCase {
    /// The search for Home names the addresses and stops first, as the search has them; the one for Work leaves all as it is.
    func testForHomeAddressesComeBeforeShops() {
        let all = [
            (SearchKind.shop, "VOI"),
            (.address, "Kramgasse 49"),
            (.building, "Einsteinhaus"),
            (.station, "Bern, Zytglogge")
        ].map { kind, name in
            var r = SearchStore.pin(LatLon(lat: 46.948, lon: 7.45), title: name)
            r.kind = kind
            return r
        }
        XCTAssertEqual(
            PlacePicker.ordered(all, for: .home).map(\.title),
            ["Kramgasse 49", "Bern, Zytglogge", "VOI", "Einsteinhaus"]
        )
        XCTAssertEqual(PlacePicker.ordered(all, for: .work).map(\.title), all.map(\.title))
        XCTAssertEqual(PlacePicker.ordered(all, for: nil).map(\.title), all.map(\.title))
    }

    /// Journeys are open over the map, and the tour is opened from Settings: they are not over.
    func testAnOpenTripIsThereAgainAfterTheTour() async throws {
        let app = AppModel(),
            scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window
            .rootViewController = UIHostingController(rootView: Color.clear.journeyLinks().environment(app)
                .environment(app.journeys))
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
        XCTAssertEqual(film.picture, TourStill.name(.stmoritz, isDark: false))
        film.wear(isDark: true)
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(film.picture, TourStill.name(.stmoritz, isDark: true))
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
            film.show(.walk)
            for _ in 0 ..< 100
                where film.picture != TourStill
                .name(.walk, isDark: false) { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertEqual(film.picture, TourStill.name(.walk, isDark: false))
            XCTAssertTrue(film.isPlaying)
            let metres = film.metres
            for _ in 0 ..< 100 where film.metres == metres { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertLessThan(film.metres, metres, "it goes on")
            film.toggle()
            XCTAssertFalse(film.isPlaying)
            film.show(.hello)
            XCTAssertEqual(film.picture, TourStill.name(.round, isDark: false))
            XCTAssertFalse(film.canStop, "there is nothing that moves")
        }
    }

    /// The film in the app is the one the pages play: as long as all their parts, by day and by night.
    func testTheFilmIsAsLongAsItsPages() async throws {
        for look in ["light", "dark"] {
            let file = try XCTUnwrap(Bundle.main.url(forResource: "tour-\(look)", withExtension: "mov"))
            let seconds = try await AVURLAsset(url: file).load(.duration).seconds
            XCTAssertEqual(seconds, TourReel.end, accuracy: 0.05, look)
        }
    }

    /// The first page never stands still: at its end the film begins again, and does not run on into the walk.
    func testTheFirstPageGoesRoundAndRound() async throws {
        let film = TourFilm(isCalm: false, isDark: true), end = TourShot.round.seconds
        defer { film.strike() }
        film.show(.hello)
        for _ in 0 ..< 100
            where film.player.currentTime().seconds < 0.2 { try await Task.sleep(for: .milliseconds(50)) }
        await film.player.seek(
            to: CMTime(seconds: end - 0.6, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
        var latest = 0.0
        for _ in 0 ..< 60 {
            try await Task.sleep(for: .milliseconds(50))
            latest = max(latest, film.player.currentTime().seconds)
        }
        XCTAssertLessThanOrEqual(latest, end, "nothing of the walk is seen")
        XCTAssertLessThan(film.player.currentTime().seconds, 4, "it has begun again")
        XCTAssertTrue(film.isPlaying)
        XCTAssertFalse(film.isOver)
        film.toggle()
        XCTAssertFalse(film.isPlaying, "and it can be stopped")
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
