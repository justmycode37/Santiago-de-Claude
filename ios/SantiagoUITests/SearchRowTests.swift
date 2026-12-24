import XCTest

/// Real taps on a row of the search. A stop's row has two things to tap: the row itself, and "Departures" in its grey line. The answers
/// come from the app itself (scene "search-stand-in"), not from the network.
final class SearchRowTests: XCTestCase {
    private let app = XCUIApplication()

    @MainActor private func typed() throws -> XCUIElement {
        continueAfterFailure = false
        app.launchEnvironment["SANTIAGO_SCENE"] = "search-stand-in"
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
        app.launch()
        let strip = app.buttons["Where to?"]
        XCTAssertTrue(strip.waitForExistence(timeout: 20))
        strip.tap()
        let field = app.textFields["Destination: search places, food, shops and addresses"]
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        field.typeText("Zürich HB")
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Zürich HB'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        return row
    }

    /// `x` in points from the row's start, `y` as a part of its height.
    @MainActor private func tap(_ row: XCUIElement, x: CGFloat, y: CGFloat) {
        row.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: y)).withOffset(CGVector(dx: x, dy: 0)).tap()
    }

    /// (the journeys have a head of their own in place of the navigation bar)
    @MainActor private func opensJourneys() -> Bool {
        app.buttons["Close journey"].waitForExistence(timeout: 10) && app.staticTexts["Journeys"].exists
    }

    @MainActor func testATapOnTheNamePlansTheTrip() throws {
        tap(try typed(), x: 80, y: 0.3)
        XCTAssertTrue(opensJourneys())
    }

    @MainActor func testATapOnTheSymbolPlansTheTrip() throws {
        tap(try typed(), x: 14, y: 0.5)
        XCTAssertTrue(opensJourneys())
    }

    @MainActor func testATapOnTheGreyLinePlansTheTrip() throws {
        tap(try typed(), x: 60, y: 0.7)
        XCTAssertTrue(opensJourneys())
    }

    @MainActor func testDeparturesInTheGreyLineOpensTheBoard() throws {
        tap(try typed(), x: 190, y: 0.7)
        XCTAssertTrue(app.navigationBars["Departures"].waitForExistence(timeout: 10))
    }
}
