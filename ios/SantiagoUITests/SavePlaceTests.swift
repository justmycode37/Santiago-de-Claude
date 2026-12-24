import XCTest

/// The star of a place's card, and the buttons in the card's head, with real taps: what was saved is still there when the app is opened again.
final class SavePlaceTests: XCTestCase {
    private let app = XCUIApplication()

    @MainActor private func open(_ scene: String?) {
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

    /// Opened as anyone does it: by the side menu.
    @MainActor private func openSavedPlaces() {
        open(nil)
        let menu = app.buttons["Menu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 20))
        menu.tap()
        let row = app.buttons["Saved places"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        sleep(1)
        row.tap()
        XCTAssertTrue(app.navigationBars["Saved places"].waitForExistence(timeout: 10))
    }

    @MainActor func testTheStarKeepsThePlaceAndTakesItAway() {
        continueAfterFailure = false
        let save = app.buttons["Save"].firstMatch, saved = app.buttons["Saved"].firstMatch
        let kept = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Zytglogge'")).firstMatch
        openCard()
        if saved.exists { saved.tap() } // (left by a run that broke off)
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        save.tap()
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        openSavedPlaces()
        XCTAssertTrue(kept.waitForExistence(timeout: 10))
        openCard()
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        saved.tap()
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        openSavedPlaces()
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
