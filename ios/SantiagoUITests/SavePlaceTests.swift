import XCTest

/// The star of a place's card, and its other buttons, with real taps: what was saved is still there when the app is opened again.
final class SavePlaceTests: XCTestCase {
    private let app = XCUIApplication()

    /// (the app starts more than once, or the Mac has much to do)
    override func setUp() { executionTimeAllowance = 360 }

    @MainActor private func open(_ scene: String) {
        app.launchEnvironment["SANTIAGO_SCENE"] = scene
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
        app.launch()
    }

    /// Only a place's card has it.
    private var start: XCUIElement { app.buttons["Start here"].firstMatch }

    @MainActor private func openCard() {
        open("place-sight")
        XCTAssertTrue(start.waitForExistence(timeout: 20))
        rest(of: start)
        XCTAssertTrue(app.staticTexts["Zytglogge"].firstMatch.exists, "another card")
    }

    /// The search with nothing typed: Home, Work and the starred places are its first row.
    @MainActor private func openSearch() {
        open("search-first")
        XCTAssertTrue(work.waitForExistence(timeout: 20))
        rest(of: work)
    }

    private var work: XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Work' OR label == 'Set work'")).firstMatch }
    /// In that row, not further down among the recent places.
    @MainActor private var isKept: Bool { find("Zytglogge", in: app.buttons, beside: work) != nil }

    @MainActor func testTheStarKeepsThePlaceAndTakesItAway() {
        continueAfterFailure = false
        let save = app.buttons["Save"].firstMatch, saved = app.buttons["Saved"].firstMatch
        openCard()
        if saved.exists { saved.tap() } // (left by a run that broke off)
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        save.tap()
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        openSearch()
        XCTAssertTrue(isKept)
        openCard()
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        saved.tap()
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        openSearch()
        XCTAssertFalse(isKept)
    }

    @MainActor func testItClosesAndShares() {
        continueAfterFailure = false
        openCard()
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(start.waitForNonExistence(timeout: 10))
        openCard()
        let share = app.buttons["Share"].firstMatch
        // (at the end of a row that scrolls)
        for _ in 0..<3 where !share.isHittable { start.swipeLeft() }
        share.tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 20))
    }
}
