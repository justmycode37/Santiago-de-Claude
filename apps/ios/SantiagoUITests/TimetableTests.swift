import XCTest

/// The timetable's page with real taps: opened from Now, a destination picked, and left again. The places come from the app itself (scene
/// "timetable-stand-in"); whether the engine answers with journeys makes no difference here.
final class TimetableTests: XCTestCase {
    private let app = XCUIApplication()
    private var destination: XCUIElement { app.buttons["Destination"] }

    @MainActor private func opened() {
        continueAfterFailure = false
        app.launchEnvironment["SANTIAGO_SCENE"] = "timetable-stand-in"
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
        app.launch()
        open()
        XCTAssertEqual(destination.value as? String, "Where to?")
    }

    @MainActor private func open() {
        let arrow = app.buttons["Choose where the trip starts"]
        XCTAssertTrue(arrow.waitForExistence(timeout: 20))
        arrow.tap()
        XCTAssertTrue(app.staticTexts["Timetable"].waitForExistence(timeout: 10))
    }

    /// The destination's row says `name`.
    @MainActor private func says(_ name: String) -> Bool {
        let said = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", name), object: destination)
        return XCTWaiter.wait(for: [said], timeout: 10) == .completed
    }

    @MainActor func testAPickedDestinationIsPlannedAndTheArrowBackEndsTheTrip() {
        opened()
        destination.tap()
        let field = app.textFields["Where to?"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("Zürich HB")
        // (of the list the search found: the page under it has one of that name as well)
        let row = app.collectionViews.buttons
            .matching(NSPredicate(format: "label BEGINSWITH 'Zürich HB' AND label CONTAINS 'Train'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(says("Zürich HB"))
        app.buttons["Back"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Now"].waitForExistence(timeout: 10))
        sleep(1) // (the trip ends once the page is gone)
        open()
        XCTAssertTrue(says("Where to?"))
    }

    @MainActor func testASavedPlaceIsOneTapAndASwipeGoesBack() {
        opened()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Work' AND label CONTAINS 'Bundesplatz'")).firstMatch
            .tap()
        XCTAssertTrue(says("Bundesplatz 3"))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.6)).press(
            forDuration: 0.05,
            thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.6))
        )
        XCTAssertTrue(app.buttons["Choose where the trip starts"].waitForExistence(timeout: 10))
    }
}
