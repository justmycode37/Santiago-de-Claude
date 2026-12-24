import XCTest

/// The cards in the map's sheet have a head of their own in place of the navigation bar, and still go back with a swipe from the edge
/// (`ownHeader`): where there is something to go back to, for what was opened first is the sheet's ground (`MapSheet`).
final class CardSwipeTests: XCTestCase {
    private let app = XCUIApplication()

    @MainActor private func open(_ scene: String) {
        continueAfterFailure = false
        app.launchEnvironment["SANTIAGO_SCENE"] = scene
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
        app.launch()
    }

    /// One from a file, opened from the list of hikes: no network is needed. The sheet is as tall as it gets, at the edge of the screen.
    @MainActor func testAHikeGoesBackToTheListOfHikes() {
        let head = app.staticTexts["Gurten round"].firstMatch, list = app.buttons["Import a GPX file"].firstMatch
        open("hike-opened:tall") // (from here on it is one of yours)
        XCTAssertTrue(head.waitForExistence(timeout: 20))
        open("hikes-search:Gurten")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Gurten round'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        sleep(2) // (the sheet has grown to its full height, and the row with it moved)
        row.tap()
        XCTAssertTrue(app.buttons["Directions"].firstMatch.waitForExistence(timeout: 10))
        sleep(2) // (what was opened has come to rest)
        XCTAssertFalse(list.exists && list.isHittable)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.6)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.6)))
        XCTAssertTrue(app.buttons["Directions"].firstMatch.waitForNonExistence(timeout: 10))
        XCTAssertTrue(list.waitForExistence(timeout: 10) && list.isHittable)
        sleep(1)
        row.tap() // (the list takes taps again, and so does the button at the foot of the card)
        XCTAssertTrue(app.buttons["Directions"].firstMatch.waitForExistence(timeout: 10))
        sleep(2)
        app.buttons["Directions"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Directions"].firstMatch.waitForNonExistence(timeout: 10))
    }
}
