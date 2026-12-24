import XCTest

/// The settings' pages with a real finger: a page behind a row goes back by its button and by a swipe from the edge, though it has no bar of
/// the system's.
final class SettingsPagesTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() { executionTimeAllowance = 180 }

    private var close: XCUIElement { app.buttons["Close settings"].firstMatch }
    private var search: XCUIElement { app.textFields["Search languages"].firstMatch }

    @MainActor private func openLanguages() {
        XCTAssertTrue(until { close.exists && close.isHittable })
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Language'")).firstMatch.tap()
        XCTAssertTrue(search.waitForExistence(timeout: 20))
        rest(of: search)
    }

    @MainActor func testAPageGoesBackAndTheSettingsClose() {
        continueAfterFailure = false
        app.launchEnvironment["SANTIAGO_SCENE"] = "settings"
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
        app.launch()
        openLanguages()
        app.buttons["Back"].firstMatch.tap()
        XCTAssertTrue(search.waitForNonExistence(timeout: 10), "its button")
        openLanguages()
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.5))
        edge.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        XCTAssertTrue(search.waitForNonExistence(timeout: 10), "a swipe from the edge")
        XCTAssertTrue(until { close.exists && close.isHittable }, "the finger has chosen the language it lay on")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 10))
    }
}
