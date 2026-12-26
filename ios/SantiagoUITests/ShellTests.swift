import XCTest

/// What lies over the map, with real taps (ios/docs/layout.md): what opens takes the sheet's place, and the home sheet is there again after it.
final class ShellTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() { executionTimeAllowance = 180 }

    @MainActor private func open(_ scene: String) {
        continueAfterFailure = false
        app.launchEnvironment["SANTIAGO_SCENE"] = scene
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
        app.launch()
    }

    private var destination: XCUIElement { app.buttons["Destination"].firstMatch }

    /// The home sheet's field, or the destination's row of a trip's card, says `name`.
    @MainActor private func says(_ name: String, _ line: UInt = #line) {
        let said = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", name), object: destination)
        XCTAssertEqual(XCTWaiter.wait(for: [said], timeout: 10), .completed, line: line)
    }

    @MainActor func testATripOpensAndClosesOverTheHomeSheet() {
        open("search-stand-in")
        let arrow = app.buttons["Choose where the trip starts"].firstMatch
        XCTAssertTrue(arrow.waitForExistence(timeout: 20))
        arrow.tap()
        XCTAssertTrue(app.buttons["Starting point"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(arrow.exists)
        says("Where to?")
        destination.tap()
        let field = app.textFields["Destination"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.typeText("Zürich HB")
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Zürich HB, '")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.3)).withOffset(CGVector(dx: 90, dy: 0)).tap() // (on its name: in its grey line stands "Departures")
        says("Zürich HB")
        // (as on the web it is typed anew at once)
        app.buttons["Clear the destination"].firstMatch.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        app.buttons["Done"].firstMatch.tap()
        says("Where to?")
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(arrow.waitForExistence(timeout: 10))
        says("Where to?")
    }

    /// A finger beside it puts the menu away, and does nothing else.
    @MainActor func testTheMenuOpensAndATapBesideItClosesIt() {
        open("home")
        let menu = app.buttons["More"].firstMatch, settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 20))
        menu.tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.25)).tap()
        XCTAssertTrue(until(10) { !settings.isHittable })
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        menu.tap()
        XCTAssertTrue(until(10) { settings.isHittable })
        settings.tap()
        XCTAssertTrue(app.staticTexts["Settings"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["Close settings"].firstMatch.tap()
        XCTAssertTrue(until(10) { menu.isHittable })
        // (the word beside the round button is the button too)
        menu.tap()
        XCTAssertTrue(until(10) { settings.isHittable })
        settings.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: -30, dy: 0)).tap()
        XCTAssertTrue(app.staticTexts["Settings"].firstMatch.waitForExistence(timeout: 10))
    }

    @MainActor func testStaysUprightWhenTheIPhoneIsTurned() {
        open("home")
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(app.buttons["More"].firstMatch.waitForExistence(timeout: 20))
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        XCTAssertGreaterThan(app.frame.height, app.frame.width)
    }
}
