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
}
