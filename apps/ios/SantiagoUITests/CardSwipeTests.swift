import XCTest

/// The cards in the map's sheet have a head of their own in place of the navigation bar, and still go back with a swipe from the edge
/// (`ownHeader`): where there is something to go back to, for what was opened first is the sheet's ground (`MapSheet`).
final class CardSwipeTests: XCTestCase {
    private let app = XCUIApplication()

    /// (longer than it takes: the Mac may have much to do)
    override func setUp() {
        executionTimeAllowance = 180
    }

    @MainActor private func open(_ scene: String) {
        continueAfterFailure = false
        app.launchEnvironment["SANTIAGO_SCENE"] = scene
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
        app.launch()
    }

    /// It is there and no longer moves: the same place twice, a moment apart.
    @MainActor private func rests(_ element: XCUIElement, _ line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 20), line: line)
        var last = CGRect.null
        for _ in 0 ..< 40 {
            let now = element.frame
            if now == last, element.isHittable { return }
            last = now
            usleep(300_000)
        }
        XCTFail("still moves", line: line)
    }

    /// One from a file, opened from the list of hikes: no network is needed. The sheet is as tall as it gets, at the edge of the screen.
    @MainActor func testAHikeGoesBackToTheListOfHikes() {
        let head = app.staticTexts["Gurten round"].firstMatch, list = app.buttons["Import a GPX file"].firstMatch,
            directions = app.buttons["Directions"].firstMatch
        open("hike-opened:tall") // (from here on it is one of yours)
        XCTAssertTrue(head.waitForExistence(timeout: 20))
        open("hikes-search:Gurten")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Gurten round'")).firstMatch
        rests(row) // (the sheet grows to its full height, and the row with it moves)
        row.tap()
        rests(directions)
        XCTAssertFalse(list.exists && list.isHittable)
        // (on a busy Mac the simulator now and then takes the whole swipe for a finger that rests)
        for _ in 1 ... 3 where directions.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.6)).press(
                forDuration: 0.05,
                thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.6)),
                withVelocity: .slow,
                thenHoldForDuration: 0.1
            )
            _ = directions.waitForNonExistence(timeout: 5)
        }
        XCTAssertFalse(directions.exists)
        rests(list)
        rests(row)
        row.tap() // (the list takes taps again, and so does the button at the foot of the card)
        rests(directions)
        directions.tap()
        XCTAssertTrue(directions.waitForNonExistence(timeout: 10))
    }
}
