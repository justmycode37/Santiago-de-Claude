import XCTest

/// The sheet of a followed journey under a real finger: from its lowest height a swipe on what to do now leads into the journey; at half height the list
/// scrolls to the last step, above the buttons, and the sheet stays; pulled up by its top it has the journey at the step under way. The journey comes from the
/// engine; without it the test is left out.
final class SheetPullTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() { executionTimeAllowance = 360 }

    private var start: XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Thun, '")).firstMatch }
    /// The step under way. (In the list of journeys, which is there first, the chosen one is a button too, that says when to leave.)
    private var step: XCUIElement { app.buttons.matching(NSPredicate(format: "selected == YES AND label CONTAINS ', Platform' AND NOT label BEGINSWITH 'Leave'")).firstMatch }
    /// (the strip behind the sheet has one of that name too, a cross)
    private var end: XCUIElement { app.buttons.matching(NSPredicate(format: "label == 'End following' AND identifier != 'xmark'")).firstMatch }

    /// The sheet's upper edge.
    private var edge: CGFloat { app.buttons["Sheet Grabber"].frame.minY }

    @MainActor private func open(_ scene: String) {
        app.launchEnvironment["SANTIAGO_SCENE"] = scene
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)", "-santiago.list-pause", "2"]
        app.launch()
    }
    /// - Parameter hold: seconds the finger rests before it lets go: then nothing runs on from it
    @MainActor private func drag(_ from: CGFloat, _ to: CGFloat, hold: TimeInterval = 0) {
        let origin = app.coordinate(withNormalizedOffset: .zero), x = app.frame.midX
        origin.withOffset(CGVector(dx: x, dy: from)).press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: x, dy: to)), withVelocity: .default, thenHoldForDuration: hold)
    }
    /// (by its grabber. A busy simulator can lose a finger: then once more)
    @MainActor private func pullUp() {
        for _ in 0..<3 where edge > app.frame.height * 0.3 {
            drag(edge + 12, 90)
            _ = until(5) { edge < app.frame.height * 0.3 }
        }
        XCTAssertLessThan(edge, app.frame.height * 0.3, "the sheet is not up")
    }
    @MainActor private func keepPicture(_ name: String) {
        let picture = XCTAttachment(screenshot: app.screenshot())
        (picture.lifetime, picture.name) = (.keepAlways, name)
        add(picture)
    }

    @MainActor func testPulledUpItIsAtTheStepUnderWay() throws {
        open("tracking-pull:Thun>Winterthur")
        try XCTSkipUnless(step.waitForExistence(timeout: 90), "no journey came")
        rest(of: step)
        let screen = app.frame
        XCTAssertTrue((screen.height * 0.5..<end.frame.minY).contains(step.frame.minY), "it opens at the step under way, which is at \(step.frame)")
        // (the first line is not under what to do now, also when the live times have made the rows over it higher. The gap is not the same for every
        // journey: once it was 14.7 points, and the line was free)
        let now = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Get off at Winterthur' AND label CONTAINS ' · '")).firstMatch
        XCTAssertGreaterThan(step.frame.minY, now.frame.maxY + 12, "its first line is covered")

        pullUp()
        rest(of: step)
        XCTAssertTrue((60...screen.height * 0.8).contains(step.frame.midY), "the step under way is at \(step.frame)")
        XCTAssertTrue(!start.exists || start.frame.minY < edge, "and the start of the journey goes out above: \(start.frame), the sheet is at \(edge)")
        keepPicture("up")
    }

    /// Scrolled back to the start of the journey, they are on its last ride: pulled up long after that, the sheet has the start still, and so it does at half height again.
    @MainActor func testPulledUpItStaysWhereTheyRead() throws {
        open("tracking-pull:Thun>Winterthur")
        try XCTSkipUnless(step.waitForExistence(timeout: 90), "no journey came")
        rest(of: step)
        // (the finger begins well inside the list. What to do now covers the first points of the step under way: on that a finger pulls the sheet)
        let foot = end.frame.minY, top = step.frame.minY, from = top + 45
        func isSeen() -> Bool { start.exists && (top - 8..<foot).contains(start.frame.midY) }
        // (step by step: thrown, the list runs past the place where its start is looked for, and at its end the next finger pulls the sheet down)
        for _ in 0..<25 where !isSeen() { drag(from, from + 70, hold: 0.2) }
        XCTAssertTrue(isSeen(), "the list does not come to its start")
        rest(of: start)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 4))
        pullUp()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 2))
        XCTAssertTrue(start.exists && (edge..<foot).contains(start.frame.minY), "pulled up it has gone elsewhere")
        keepPicture("read")
    }

    @MainActor func testAtHalfHeightItScrollsToTheLastStep() throws {
        open("tracking-half:Thun>Winterthur")
        try XCTSkipUnless(step.waitForExistence(timeout: 90) || start.waitForExistence(timeout: 5), "no journey came")
        let head = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Winterthur'")), buttons = end
        rest(of: buttons)
        let screen = app.frame, foot = buttons.frame, last = head.allElementsBoundByIndex.last
        let goal = try XCTUnwrap(last, "no last step")
        for _ in 0..<12 where !(goal.exists && goal.frame.maxY < foot.minY) { drag(foot.minY - 20, foot.minY - 170) }
        rest(of: goal)
        XCTAssertLessThan(goal.frame.maxY, foot.minY, "the last step is seen above the buttons")
        XCTAssertGreaterThan(goal.frame.minY, screen.height * 0.5)
        XCTAssertEqual(buttons.frame.midY, foot.midY, accuracy: 2)
        XCTAssertEqual(edge, screen.height * 0.5, accuracy: 40, "the sheet has stayed")
        keepPicture("end")

        // (not back at the walk, which they are on, also long after the last touch)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 4))
        pullUp()
        rest(of: goal)
        XCTAssertTrue((edge..<foot.minY).contains(goal.frame.minY), "pulled up it is where they read, but the last step is at \(goal.frame)")
    }

    @MainActor func testASwipeOnTheLowestHeightLeadsIntoTheJourney() throws {
        open("tracking-ride:Thun>Winterthur")
        try XCTSkipUnless(end.waitForExistence(timeout: 90), "no journey came")
        rest(of: end)
        XCTAssertFalse(step.exists, "at the lowest height only what to do now")
        let from = end.frame.minY - 60
        drag(from, from - 190)
        XCTAssertTrue(step.waitForExistence(timeout: 20), "the journey does not come")
        rest(of: step)
        XCTAssertLessThan(step.frame.minY, end.frame.minY, "the step under way is at \(step.frame)")
        keepPicture("swiped")
    }
}
