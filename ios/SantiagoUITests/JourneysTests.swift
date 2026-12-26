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

    @MainActor func testInPlaceOfACancelledTrainTheNextOneIsOffered() {
        opened()
        open("IC 1")
        XCTAssertTrue(app.buttons["Replan"].exists)
        XCTAssertFalse(app.buttons["Start"].exists)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Next at'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["Start"].waitForExistence(timeout: 10))
    }
}
