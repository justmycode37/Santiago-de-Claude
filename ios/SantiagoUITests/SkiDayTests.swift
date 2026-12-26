import XCTest

/// Ski day from the search, with real taps. The search's answers and the ski areas come from the app itself (scene "search-stand-in"); whether the
/// engine answers with journeys makes no difference here.
final class SkiDayTests: XCTestCase {
    /// (longer than it takes: the Mac may have much to do)
    override func setUp() { executionTimeAllowance = 360 }

    @MainActor func testFromTheSearchToTheSkiDayOfAnAreaAndBack() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SANTIAGO_SCENE"] = "search-stand-in:ski"
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
        app.launch()
        let home = app.buttons["Destination"].firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 20))
        home.tap()
        let field = app.textFields["Destination"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        field.typeText("Skitag")
        let entry = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Ski day' AND label CONTAINS 'Where to go up'")).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        entry.tap()

        let find = app.textFields["Search ski areas"]
        XCTAssertTrue(find.waitForExistence(timeout: 20), "the ski areas")
        rest(of: find)
        find.tap()
        find.typeText("hoch-ybrig")
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Hoch-Ybrig'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        keep(app, "typing")
        row.tap()

        // its Ski day: from where, and by when
        let from = app.textFields["From"], back = app.buttons["All ski areas"]
        XCTAssertTrue(from.waitForExistence(timeout: 20), "Ski day of the area")
        XCTAssertTrue(app.staticTexts["Hoch-Ybrig"].firstMatch.exists)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'At the lift by'")).firstMatch.exists)
        keep(app, "ski day")
        // another start
        rest(of: from)
        from.tap()
        from.typeText("Zürich")
        let start = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Zürich HB'")).firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        start.tap()
        XCTAssertTrue(until(10) { from.value as? String == "Zürich HB" })
        // back at the ski areas, with what was typed; and out of it
        back.tap()
        XCTAssertTrue(until { row.exists && row.isHittable })
        XCTAssertFalse(from.exists)
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(until { !find.exists }, "the list can be closed")
    }

    @MainActor private func keep(_ app: XCUIApplication, _ name: String) {
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }
}
