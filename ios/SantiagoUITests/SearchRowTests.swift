import XCTest

/// Real taps on a row of the search. A stop's row has four things to tap: the row itself, "Departures" in its grey line, its star, and the
/// arrow that puts its name into the field. The answers come from the app itself (scene "search-stand-in"), not from the network.
final class SearchRowTests: XCTestCase {
    private let app = XCUIApplication()

    private var field: XCUIElement { app.textFields["Destination"].firstMatch }

    @MainActor private func typed() -> XCUIElement {
        continueAfterFailure = false
        app.launchEnvironment["SANTIAGO_SCENE"] = "search-stand-in"
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
        app.launch()
        let home = app.buttons["Destination"].firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 20))
        home.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        field.typeText("Zürich")
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Zürich HB, '")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        rest(of: row)
        return row
    }

    /// `x` in points from the row's start (from its end where it is negative), `y` as a part of its height.
    @MainActor private func tap(_ row: XCUIElement, x: CGFloat, y: CGFloat) {
        row.coordinate(withNormalizedOffset: CGVector(dx: x < 0 ? 1 : 0, dy: y)).withOffset(CGVector(dx: x, dy: 0)).tap()
    }

    @MainActor private func planned() -> Bool {
        let said = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == 'Zürich HB'"), object: app.buttons["Destination"].firstMatch)
        return XCTWaiter.wait(for: [said], timeout: 10) == .completed && !field.exists
    }

    @MainActor func testATapOnTheNamePlansTheTrip() {
        tap(typed(), x: 90, y: 0.3)
        XCTAssertTrue(planned())
    }

    @MainActor func testATapOnTheSignPlansTheTrip() {
        tap(typed(), x: 34, y: 0.5)
        XCTAssertTrue(planned())
    }

    @MainActor func testDeparturesInTheGreyLineOpensTheBoard() {
        let row = typed()
        // ("Train · 95.9 km · Departures": the row is one thing for VoiceOver, so the word is looked for with the finger)
        tap(row, x: 180, y: 0.72)
        XCTAssertTrue(app.staticTexts["Zürich HB"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(field.exists)
        XCTAssertFalse(app.buttons["Starting point"].firstMatch.exists, "a trip was planned")
        XCTAssertEqual(app.buttons["Destination"].firstMatch.value as? String, "Zürich")
    }

    @MainActor func testTheArrowPutsTheNameIntoTheField() {
        tap(typed(), x: -26, y: 0.5)
        XCTAssertTrue(until(10) { (field.value as? String)?.hasPrefix("Zürich HB") == true })
    }

    @MainActor func testTheStarSavesThePlaceAndTakesItAway() {
        let row = typed()
        func isSaved(_ yes: Bool) -> Bool { until(10) { (row.value as? String == "Saved") == yes } }
        func star() { tap(row, x: -70, y: 0.5) }
        if row.value as? String == "Saved" { star(); XCTAssertTrue(isSaved(false)) } // (left by a run that broke off)
        star()
        XCTAssertTrue(isSaved(true))
        star()
        XCTAssertTrue(isSaved(false))
    }
}
