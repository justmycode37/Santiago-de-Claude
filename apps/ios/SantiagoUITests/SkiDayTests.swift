import XCTest

/// Ski day from the search, with real taps. The search's answers and the ski areas come from the app itself (scene "search-stand-in"); whether the
/// engine answers with journeys makes no difference here.
final class SkiDayTests: XCTestCase {
    /// (longer than it takes: the Mac may have much to do)
    override func setUp() {
        executionTimeAllowance = 360
    }

    @MainActor func testFromTheSearchToTheSkiDayOfAnAreaAndBack() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SANTIAGO_SCENE"] = "search-stand-in:ski"
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
        app.launch()
        let strip = app.buttons["Where to?"]
        XCTAssertTrue(strip.waitForExistence(timeout: 20))
        strip.tap()
        let field = app.textFields["Destination: search places, food, shops and addresses"]
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        field.typeText("Skitag")
        let entry = app.buttons
            .matching(NSPredicate(format: "label BEGINSWITH 'Ski day' AND label CONTAINS 'Where to go up'")).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        entry.tap()

        let find = app.searchFields["Search ski areas"]
        XCTAssertTrue(find.waitForExistence(timeout: 20), "the ski areas")
        XCTAssertTrue(app.staticTexts["Worth a day"].waitForExistence(timeout: 10), "the larger areas first")
        rest(of: find)
        find.tap()
        find.typeText("hoch-ybrig")
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Hoch-Ybrig'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Worth a day"].exists, "while one types there is one list")
        keep(app, "typing")
        row.tap()

        // its Ski day: from where, and by when
        let from = NSPredicate(format: "label BEGINSWITH 'From'")
        XCTAssertTrue(until { self.onTop(app.buttons.matching(from)) != nil }, "Ski day of the area")
        XCTAssertTrue(app.staticTexts["Hoch-Ybrig"].firstMatch.exists)
        XCTAssertNil(onTop(app.navigationBars.buttons), "a ‹ of the system lies over its head")
        keep(app, "ski day")
        // another start can be chosen (the first ✕ there ends the typing, the next one the page)
        if let from = onTop(app.buttons.matching(from)) { rest(of: from); from.tap() }
        let start = app.textFields["Search a start"], cancel = app.buttons.matching(identifier: "Cancel"),
            close = app.buttons.matching(identifier: "Close")
        XCTAssertTrue(start.waitForExistence(timeout: 20))
        rest(of: start)
        for _ in 1 ... 3 where start.exists {
            (onTop(cancel) ?? onTop(close))?.tap()
            sleep(1)
        }
        XCTAssertFalse(start.exists)
        XCTAssertTrue(until { self.onTop(app.buttons.matching(from)) != nil })
        onTop(close)?.tap()
        XCTAssertTrue(until { row.exists && row.isHittable }, "back at the ski areas, with what was typed")
        // and out of it (the first ✕ ends the typing here too)
        for _ in 1 ... 3 where app.searchFields.firstMatch.exists {
            onTop(close)?.tap()
            sleep(1)
        }
        XCTAssertFalse(app.searchFields.firstMatch.exists, "the list can be closed")
    }

    @MainActor private func keep(_ app: XCUIApplication, _ name: String) {
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }

    /// The one that can be tapped: the pages behind have buttons called the same.
    @MainActor private func onTop(_ all: XCUIElementQuery) -> XCUIElement? {
        all.allElementsBoundByIndex
            .first { $0.isHittable }
    }
}
