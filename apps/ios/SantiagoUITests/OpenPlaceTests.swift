import XCTest

/// A place found by typing, with real taps: its card opens, and the map shows its pin above the card. The answers come from the app itself (scene
/// "search-stand-in"), not from the network.
final class OpenPlaceTests: XCTestCase {
    private let app = XCUIApplication()

    /// (longer than it takes: the Mac may have much to do)
    override func setUp() {
        executionTimeAllowance = 360
    }

    @MainActor private func open(_ name: String) {
        continueAfterFailure = false
        app.launchEnvironment["SANTIAGO_SCENE"] = "search-stand-in"
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
        app.launch()
        let strip = app.buttons["Where to?"]
        XCTAssertTrue(strip.waitForExistence(timeout: 20))
        strip.tap()
        let field = app.textFields["Destination: search places, food, shops and addresses"]
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        field.typeText(name)
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS 'Attraction'", name))
            .firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
    }

    /// The chosen pin, whole between the top of the screen and the card.
    @MainActor private func pinIsAboveTheCard(_ name: String) {
        // (in the card's head, beside the name: the name itself may be on Now too, behind the map)
        let share = app.buttons["Share"].firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 10))
        let pin = app.buttons.matching(NSPredicate(format: "label == %@ AND selected == YES", name)).firstMatch
        XCTAssertTrue(pin.waitForExistence(timeout: 10), "no pin on the map")
        rest(of: pin, share)
        XCTAssertNotNil(find(name, in: app.staticTexts, beside: share), "another card")
        let screen = app.frame, at = pin.frame, card = share.frame
        XCTAssertTrue(
            at.minY > 50 && at.maxY < card.minY - 10 && at.minX >= 0 && at.maxX <= screen.maxX,
            "the pin is at \(at), the card's head at \(card)"
        )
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
