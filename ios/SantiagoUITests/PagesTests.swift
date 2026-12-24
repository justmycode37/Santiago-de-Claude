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
        // (whatever is in the list today: a row in its lower half, which the swipe leaves on the screen)
        let rows = app.collectionViews.buttons.matching(NSPredicate(format: "label MATCHES '.*[0-9].k?m away'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10))
        sleep(2) // (until all of it is there)
        let height = app.frame.height, low = rows.allElementsBoundByIndex.first { (height * 0.55...height * 0.75).contains($0.frame.midY) }
        guard let label = low?.label else { return XCTFail("fewer places than fill half the screen") }
        let row = rows.matching(NSPredicate(format: "label == %@", label)).firstMatch
        let top = row.frame.minY
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        var left = top
        // (on a busy Mac the simulator now and then takes the whole swipe for a finger that rests)
        for _ in 1...3 where left > top - 50 {
            from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)), withVelocity: .slow, thenHoldForDuration: 0.3)
            sleep(2)
            left = row.frame.minY
        }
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
