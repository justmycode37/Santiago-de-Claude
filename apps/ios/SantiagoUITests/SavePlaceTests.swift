import XCTest

/// The star of a place's card, and the buttons in the card's head, with real taps: what was saved is still there when the app is opened again.
final class SavePlaceTests: XCTestCase {
    private let app = XCUIApplication()

    /// (the app starts more than once, or the Mac has much to do)
    override func setUp() {
        executionTimeAllowance = 360
    }

    @MainActor private func open(_ scene: String) {
        app.launchEnvironment["SANTIAGO_SCENE"] = scene
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
        app.launch()
    }

    /// Only a place's card has it. (The place's name is on Now too, behind the map, once it is among the recent places.)
    private var share: XCUIElement { app.buttons["Share"].firstMatch }

    @MainActor private func openCard() {
        open("place-sight")
        XCTAssertTrue(share.waitForExistence(timeout: 20))
        rest(of: share)
        XCTAssertNotNil(find("Zytglogge", in: app.staticTexts, beside: share), "another card")
    }

    /// The search with nothing typed: Home, Work and the starred places are its first row. (Not by the side menu: while that is open the app
    /// never counts as at rest, and each tap waits a minute for it.)
    @MainActor private func openSearch() {
        open("search-empty")
        XCTAssertTrue(add.waitForExistence(timeout: 20))
        rest(of: add)
    }

    /// The last one in the row of saved places.
    private var add: XCUIElement { app.buttons["Add a place"].firstMatch }
    /// In that row, not further down among the recent places.
    @MainActor private var isKept: Bool { find("Zytglogge", in: app.buttons, beside: add) != nil }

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

    @MainActor func testTheButtonsInTheHeadTakeTheirTaps() {
        continueAfterFailure = false
        openCard()
        find("Close", in: app.buttons, beside: share)?.tap()
        XCTAssertTrue(share.waitForNonExistence(timeout: 10))
        openCard()
        share.tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 20))
    }
}
