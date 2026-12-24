import XCTest

/// The star of a place's card, and the buttons in the card's head, with real taps: what was saved is still there when the app is opened again.
final class SavePlaceTests: XCTestCase {
    private let app = XCUIApplication()

    /// (the app starts more than once, or the Mac has much to do)
    override func setUp() { executionTimeAllowance = 180 }

    @MainActor private func open(_ scene: String) {
        app.launchEnvironment["SANTIAGO_SCENE"] = scene
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
        app.launch()
    }

    /// (the card has come to rest)
    @MainActor private func openCard() {
        open("place-sight")
        XCTAssertTrue(app.staticTexts["Zytglogge"].firstMatch.waitForExistence(timeout: 20))
        sleep(2)
    }

    /// The search with nothing typed: Home, Work and the starred places are its first row. (Not by the side menu: while that is open the app
    /// never counts as at rest, and each tap waits a minute for it.)
    @MainActor private func openSearch() {
        open("search-empty")
        XCTAssertTrue(app.buttons["Add a place"].firstMatch.waitForExistence(timeout: 20))
    }

    @MainActor func testTheStarKeepsThePlaceAndTakesItAway() {
        continueAfterFailure = false
        let save = app.buttons["Save"].firstMatch, saved = app.buttons["Saved"].firstMatch
        let kept = app.buttons["Zytglogge"].firstMatch
        openCard()
        if saved.exists { saved.tap() } // (left by a run that broke off)
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        save.tap()
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        openSearch()
        XCTAssertTrue(kept.waitForExistence(timeout: 10))
        openCard()
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        saved.tap()
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        openSearch()
        XCTAssertFalse(kept.waitForExistence(timeout: 3))
    }

    @MainActor func testTheButtonsInTheHeadTakeTheirTaps() {
        continueAfterFailure = false
        openCard()
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Zytglogge"].firstMatch.waitForNonExistence(timeout: 10))
        openCard()
        app.buttons["Share"].firstMatch.tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 20))
    }
}
