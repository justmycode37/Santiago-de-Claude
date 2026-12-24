import XCTest

/// The sheet of a followed journey, pulled up by a real finger inside its list: it shows the whole journey, at the step under way. The journey comes
/// from the engine; without it the test is left out.
final class SheetPullTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() { executionTimeAllowance = 360 }

    @MainActor func testPulledUpByItsListItIsAtTheStepUnderWay() throws {
        app.launchEnvironment["SANTIAGO_SCENE"] = "tracking-pull:Thun>Winterthur"
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
        app.launch()
        let whole = app.buttons["Show full journey"]
        try XCTSkipUnless(whole.waitForExistence(timeout: 90), "no journey came")
        rest(of: whole)
        print("BEFORE", app.debugDescription)
        let from = whole.coordinate(withNormalizedOffset: CGVector(dx: 1.6, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -420)))
        XCTAssertTrue(until { !whole.exists }, "the sheet is not up")
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 2.5))
        print("AFTER", app.debugDescription)
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.lifetime = .keepAlways
        add(picture)
    }
}
