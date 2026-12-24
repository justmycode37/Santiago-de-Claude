import XCTest

/// The cards in the map's sheet have a head of their own in place of the navigation bar, and still go back with a swipe from the edge
/// (`ownHeader`).
final class CardSwipeTests: XCTestCase {
    private let app = XCUIApplication()

    @MainActor private func open(_ scene: String) {
        continueAfterFailure = false
        app.launchEnvironment["SANTIAGO_SCENE"] = scene
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
        app.launch()
    }

    /// From the edge of the screen, where the sheet is as tall as it gets. (Lower it stands a little off the edge.)
    @MainActor private func swipeBack() {
        sleep(2) // (what was opened has come to rest)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.6)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.6)))
    }

    @MainActor func testAPlace() {
        open("place-map")
        let head = app.staticTexts["Public toilet"].firstMatch
        XCTAssertTrue(head.waitForExistence(timeout: 20))
        swipeBack()
        XCTAssertTrue(head.waitForNonExistence(timeout: 10))
    }

    /// One from a file, over the list of hikes: no network is needed.
    @MainActor func testAHikeAndThenTheListOfHikes() {
        open("hike-opened:tall")
        let head = app.staticTexts["Gurten round (Wabern - Kehrsatz)"].firstMatch, list = app.buttons["Import a GPX file"]
        XCTAssertTrue(head.waitForExistence(timeout: 20))
        XCTAssertFalse(list.exists && list.isHittable)
        swipeBack()
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        swipeBack()
        XCTAssertTrue(list.waitForNonExistence(timeout: 10))
    }

    /// (its data comes from the web app's site)
    @MainActor func testASkiArea() throws {
        open("ski-area-full")
        let head = app.staticTexts["Zermatt - Breuil-Cervinia"].firstMatch
        guard head.waitForExistence(timeout: 40) else { throw XCTSkip("no answer from the site") }
        swipeBack()
        XCTAssertTrue(head.waitForNonExistence(timeout: 10))
    }
}
