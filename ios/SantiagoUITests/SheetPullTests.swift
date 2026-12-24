import XCTest

/// The sheet of a followed journey under a real finger: in its list it scrolls and the sheet stays (`presentationContentInteraction(.scrolls)`); pulled up
/// by its top it has the whole journey, at the step under way. The journey comes from the engine; without it the test is left out.
final class SheetPullTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() { executionTimeAllowance = 360 }

    @MainActor func testPulledUpItIsAtTheStepUnderWay() throws {
        app.launchEnvironment["SANTIAGO_SCENE"] = "tracking-pull:Thun>Winterthur"
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
        app.launch()
        let whole = app.buttons["Show full journey"], start = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Thun, '")).firstMatch
        let step = app.buttons.matching(NSPredicate(format: "selected == YES AND label CONTAINS ', Platform'")).firstMatch
        try XCTSkipUnless(whole.waitForExistence(timeout: 90), "no journey came")
        rest(of: step)
        let screen = app.frame, was = step.frame.midY
        func drag(_ from: CGFloat, _ to: CGFloat) {
            let origin = app.coordinate(withNormalizedOffset: .zero), x = screen.midX
            origin.withOffset(CGVector(dx: x, dy: from)).press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: x, dy: to)))
        }
        drag(was, was - 150)
        rest(of: step)
        XCTAssertTrue(whole.exists, "a finger in the list does not pull the sheet")
        XCTAssertLessThan(step.frame.midY, was - 40, "it scrolls")

        // (the sheet's top edge, where it is pulled: just under the middle of the screen)
        let edge = screen.height * 0.518
        drag(edge, 90)
        XCTAssertTrue(until { !whole.exists }, "the sheet is not up")
        rest(of: step)
        XCTAssertTrue((60...screen.height * 0.8).contains(step.frame.midY), "the step under way is at \(step.frame)")
        XCTAssertTrue(!start.exists || start.frame.maxY < 100, "and the start of the journey above the screen: \(start.frame)")
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.lifetime = .keepAlways
        add(picture)
    }
}
