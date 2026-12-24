import XCTest

/// A place found by typing, with real taps: its card opens in the sheet, and the map shows its pin above the card. The answers come from the app itself (scene
/// "search-stand-in"), not from the network.
final class OpenPlaceTests: XCTestCase {
    private let app = XCUIApplication()

    /// (longer than it takes: the Mac may have much to do)
    override func setUp() { executionTimeAllowance = 180 }

    @MainActor private func open(_ name: String) {
        continueAfterFailure = false
        app.launchEnvironment["SANTIAGO_SCENE"] = "search-stand-in"
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
        app.launch()
        let home = app.buttons["Destination"].firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 20))
        home.tap()
        let field = app.textFields["Destination"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        field.typeText(name)
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS 'Attraction'", name)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
    }

    /// The chosen pin, whole between the top of the screen and the card.
    @MainActor private func pinIsAboveTheCard(_ name: String) {
        let names = app.staticTexts.matching(identifier: name)
        XCTAssertTrue(names.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Directions"].firstMatch.waitForExistence(timeout: 10))
        let pin = app.buttons.matching(NSPredicate(format: "label == %@ AND selected == YES", name)).firstMatch
        XCTAssertTrue(pin.waitForExistence(timeout: 10), "no pin on the map")
        rest(of: pin)
        // (the lower one is the sheet's: over the pin stands a small card with the name)
        let at = pin.frame, sheet = names.allElementsBoundByIndex.map(\.frame.minY).max() ?? 0
        XCTAssertTrue(at.minY > 126 + 170 - 40 && at.maxY < sheet - 10, "the pin is at \(at), the sheet's head at \(sheet)")
        XCTAssertEqual(at.midX, app.frame.midX, accuracy: 2)
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.lifetime = .keepAlways
        add(picture)
    }

    @MainActor func testAPlaceFarAwayIsShownAboveItsCard() {
        open("Kapellbrücke")
        pinIsAboveTheCard("Kapellbrücke")
    }

    @MainActor func testAPlaceWhereTheMapBeginsIsShownAboveItsCard() {
        open("Zytglogge")
        pinIsAboveTheCard("Zytglogge")
    }
}
