import XCTest

/// The page in front takes the taps, and one that was behind is as it was. (The elements a UI test lists hold also what is hidden: what
/// VoiceOver finds is in ShellHostTests.)
final class PagesTests: XCTestCase {
    @MainActor func testThePageInFrontTakesTheTapsAndTheOthersStayAsTheyWere() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SANTIAGO_SCENE"] = "timetable-stand-in"
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
        app.launch()
        let arrow = app.buttons["Choose where the trip starts"], work = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Work' AND label CONTAINS 'Bundesplatz'")).firstMatch
        XCTAssertTrue(arrow.waitForExistence(timeout: 20))
        arrow.tap()
        XCTAssertTrue(work.waitForExistence(timeout: 10))
        app.buttons["Explore"].tap()
        sleep(1)
        app.buttons["Day trips"].tap()
        XCTAssertTrue(app.staticTexts["Day trips"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["Now"].tap()
        sleep(1)
        work.tap()
        let destination = app.buttons["Destination"]
        let said = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == 'Bundesplatz 3'"), object: destination)
        XCTAssertEqual(XCTWaiter.wait(for: [said], timeout: 10), .completed, "the timetable was still open, and took the tap")
    }

    /// How far it was scrolled, what was opened in it and where a trip goes.
    @MainActor func testAPageComesBackWhereItWasLeft() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SANTIAGO_SCENE"] = "timetable-stand-in"
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
        app.launch()
        let now = app.buttons["Now"], explore = app.buttons["Explore"], tile = app.buttons["Day trips"]
        XCTAssertTrue(explore.waitForExistence(timeout: 20))
        explore.tap()
        XCTAssertTrue(tile.waitForExistence(timeout: 10))
        sleep(3) // (what is good for today comes in above it)
        tile.tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Bernisches Historisches Museum'")).firstMatch // (still there after the swipe)
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        let top = row.frame.minY
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)), withVelocity: .slow, thenHoldForDuration: 0.3)
        sleep(2)
        let left = row.frame.minY
        XCTAssertLessThan(left, top - 50, "scrolled at all")

        now.tap()
        app.buttons["Choose where the trip starts"].tap()
        let work = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Work' AND label CONTAINS 'Bundesplatz'")).firstMatch
        XCTAssertTrue(work.waitForExistence(timeout: 10))
        work.tap()
        explore.tap()
        sleep(1)
        XCTAssertTrue(row.isHittable, "still open")
        XCTAssertEqual(row.frame.minY, left, accuracy: 1, "as far down as before")

        now.tap()
        let destination = app.buttons["Destination"]
        let said = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == 'Bundesplatz 3'"), object: destination)
        XCTAssertEqual(XCTWaiter.wait(for: [said], timeout: 10), .completed)
    }
}
