import XCTest

/// The list of journeys and one of them with real taps, on journeys that are always the same (scene "journeys-disrupted").
final class JourneysTests: XCTestCase {
    private let app = XCUIApplication()

    @MainActor private func opened() {
        continueAfterFailure = false
        app.launchEnvironment["SANTIAGO_SCENE"] = "journeys-disrupted"
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Journeys"].waitForExistence(timeout: 20))
    }

    @MainActor private func open(_ line: String) {
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", line)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(app.buttons["All journeys"].waitForExistence(timeout: 10))
    }

    @MainActor func testAJourneyIsOpenedAndLeftAgain() {
        opened()
        open("IR 16")
        XCTAssertTrue(app.buttons["Start"].exists)
        XCTAssertFalse(app.buttons["Share journey"].exists)
        app.buttons["More journey options"].tap()
        XCTAssertTrue(app.buttons["Share journey"].waitForExistence(timeout: 5))
        app.buttons["All journeys"].tap()
        XCTAssertTrue(app.staticTexts["Journeys"].waitForExistence(timeout: 10))
    }

    /// The first letter takes the place of the old destination. A journey opened over the keyboard has its button at the foot of the screen, and its sheet where it always is.
    @MainActor func testAJourneyIsOpenedWhileSomethingIsTyped() {
        opened()
        open("IC 1")
        let head = app.buttons["All journeys"], foot = app.buttons["More journey options"]
        rest(of: head, foot)
        let before = [head.frame, foot.frame]
        head.tap()
        XCTAssertTrue(app.staticTexts["Journeys"].waitForExistence(timeout: 10))
        app.buttons["Destination"].firstMatch.tap()
        let field = app.textFields["Destination"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.typeText("xqzvkw")
        XCTAssertEqual(field.value as? String, "xqzvkw")
        // (at its upper edge: the keyboard may lie over its middle)
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'IC 1'")).firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.15)).tap()
        XCTAssertTrue(head.waitForExistence(timeout: 10))
        XCTAssertFalse(field.exists)
        rest(of: head, foot)
        XCTAssertEqual([head.frame, foot.frame], before)
    }

    @MainActor func testInPlaceOfACancelledTrainTheNextOneIsOffered() {
        opened()
        open("IC 1")
        XCTAssertTrue(app.buttons["Replan"].exists)
        XCTAssertFalse(app.buttons["Start"].exists)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Next at'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["Start"].waitForExistence(timeout: 10))
    }
}
