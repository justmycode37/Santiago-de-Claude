import XCTest

/// The sheet of a followed journey under a real finger: from its lowest height a swipe on what to do now leads into the journey; at half height the list
/// scrolls to the last step, above the buttons, and the sheet stays; pulled up by its top it has the journey at the step under way. The journey is the same
/// at every hour (`SceneTrip.long`). A slow finger on a train only scrolls.
final class SheetPullTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() {
        executionTimeAllowance = 360
    }

    private var start: XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Thun, '")).firstMatch }
    /// The step under way. (In the list of journeys, which is there first, the chosen one is a button too, that says when to leave.)
    private var step: XCUIElement {
        app.buttons
            .matching(
                NSPredicate(format: "selected == YES AND label CONTAINS ', Platform' AND NOT label BEGINSWITH 'Leave'")
            )
            .firstMatch
    }
    /// (the strip behind the sheet has one of that name too, a cross)
    private var end: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == 'End following' AND identifier != 'xmark'")).firstMatch
    }

    /// The sheet's upper edge.
    private var edge: CGFloat { app.buttons["Sheet Grabber"].frame.minY }

    @MainActor private func open(_ scene: String) {
        app.launchEnvironment["SANTIAGO_SCENE"] = scene
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)", "-santiago.list-pause", "2"]
        app.launch()
    }
    @MainActor private func drag(_ from: CGFloat, _ to: CGFloat) {
        let origin = app.coordinate(withNormalizedOffset: .zero), x = app.frame.midX
        origin.withOffset(CGVector(dx: x, dy: from)).press(
            forDuration: 0.05,
            thenDragTo: origin.withOffset(CGVector(dx: x, dy: to)),
            withVelocity: .default,
            thenHoldForDuration: 0
        )
    }
    /// Moves the list with the finger and no further. (Quicker, it runs on, 220 points after 70, however long the finger rests: its last speed counts.)
    @MainActor private func scroll(_ from: CGFloat, by way: CGFloat, speed: XCUIGestureVelocity = 200) {
        let origin = app.coordinate(withNormalizedOffset: .zero), x = app.frame.midX
        origin.withOffset(CGVector(dx: x, dy: from)).press(
            forDuration: 0.05,
            thenDragTo: origin.withOffset(CGVector(dx: x, dy: from + way)),
            withVelocity: speed,
            thenHoldForDuration: 0.2
        )
    }
    /// Goes on until it is there or the list moves no more, however long the journey is. (A busy simulator can lose a finger: three in a row have to move nothing.)
    @MainActor private func whileItMoves(_ row: XCUIElement, until isThere: () -> Bool, _ move: () -> Void) {
        var still = 0
        while still < 3, row.exists, !isThere() {
            let was = row.frame.minY
            move()
            still = row.exists && row.frame.minY == was ? still + 1 : 0
        }
    }
    /// The card of a train in the open part of the list.
    @MainActor private var train: CGRect? {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Follow '")).allElementsBoundByIndex.map(\.frame)
            .first { $0.midY > app.frame.height * 0.64 && $0.midY < end.frame.minY }
    }
    /// (by its grabber. A busy simulator can lose a finger: then once more)
    @MainActor private func pullUp() {
        for _ in 0 ..< 3 where edge > app.frame.height * 0.3 {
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

    /// How bright the darkest point there is, 0…1.
    @MainActor private func darkest(in part: CGRect) throws -> Double {
        let picture = app.screenshot().image, all = try XCTUnwrap(picture.cgImage),
            scale = CGFloat(all.width) / app.frame.width
        let cut = try XCTUnwrap(all.cropping(to: CGRect(
            x: part.minX * scale,
            y: part.minY * scale,
            width: part.width * scale,
            height: part.height * scale
        ).integral))
        var grey = [UInt8](repeating: 255, count: cut.width * cut.height)
        grey.withUnsafeMutableBytes { bytes in
            CGContext(
                data: bytes.baseAddress,
                width: cut.width,
                height: cut.height,
                bitsPerComponent: 8,
                bytesPerRow: cut.width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            )?
                .draw(cut, in: CGRect(x: 0, y: 0, width: cut.width, height: cut.height))
        }
        return Double(try XCTUnwrap(grey.min())) / 255
    }

    @MainActor func testPulledUpItIsAtTheStepUnderWay() throws {
        open("tracking-pull:long")
        XCTAssertTrue(step.waitForExistence(timeout: 90), "no journey came")
        rest(of: step)
        let screen = app.frame
        XCTAssertTrue(
            (screen.height * 0.5 ..< end.frame.minY).contains(step.frame.minY),
            "it opens at the step under way, which is at \(step.frame)"
        )
        // (the first line is not under what to do now. The gap depends on the journey: once it was 14.7 points, and the line was free)
        let now = app.staticTexts
            .matching(NSPredicate(format: "label BEGINSWITH 'Get off at Winterthur' AND label CONTAINS ' · '"))
            .firstMatch
        XCTAssertGreaterThan(step.frame.minY, now.frame.maxY + 12, "its first line is covered")

        pullUp()
        rest(of: step)
        XCTAssertTrue((60 ... screen.height * 0.8).contains(step.frame.midY), "the step under way is at \(step.frame)")
        XCTAssertTrue(
            !start.exists || start.frame.minY < edge,
            "and the start of the journey goes out above: \(start.frame), the sheet is at \(edge)"
        )
        keepPicture("up")
    }

    /// Scrolled back to the start of the journey, they are on its last ride: pulled up long after that, the sheet has the start still, and so it does at half height again.
    @MainActor func testPulledUpItStaysWhereTheyRead() throws {
        open("tracking-pull:long")
        XCTAssertTrue(step.waitForExistence(timeout: 90), "no journey came")
        rest(of: step)
        // (the finger begins well inside the list. What to do now covers the first points of the step under way: on that a finger pulls the sheet)
        let foot = end.frame.minY, top = step.frame.minY, from = top + 45
        func isSeen() -> Bool {
            start.exists && (top - 8 ..< foot).contains(start.frame.midY)
        }
        // (step by step: thrown, the list runs past the place where its start is looked for, and at its end the next finger pulls the sheet down)
        whileItMoves(start, until: isSeen) { scroll(from, by: 130) }
        XCTAssertTrue(isSeen(), "the list does not come to its start")
        rest(of: start)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 4))
        pullUp()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 2))
        XCTAssertTrue(start.exists && (edge ..< foot).contains(start.frame.minY), "pulled up it has gone elsewhere")
        keepPicture("read")
    }

    @MainActor func testAtHalfHeightItScrollsToTheLastStep() throws {
        open("tracking-half:long")
        XCTAssertTrue(start.waitForExistence(timeout: 90), "no journey came")
        let head = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Winterthur'")), buttons = end
        rest(of: buttons)
        let screen = app.frame, foot = buttons.frame, last = head.allElementsBoundByIndex.last
        let goal = try XCTUnwrap(last, "no last step")
        whileItMoves(goal, until: { goal.frame.maxY < foot.minY }) {
            drag(foot.minY - 20, foot.minY - 170)
            rest(of: goal)
        }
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
        XCTAssertTrue(
            (edge ..< foot.minY).contains(goal.frame.minY),
            "pulled up it is where they read, but the last step is at \(goal.frame)"
        )
    }

    @MainActor func testASwipeOnTheLowestHeightLeadsIntoTheJourney() throws {
        open("tracking-ride:long")
        XCTAssertTrue(end.waitForExistence(timeout: 90), "no journey came")
        rest(of: end)
        XCTAssertFalse(step.exists, "at the lowest height only what to do now")
        // (between the buttons there is nothing but the sheet: the first line of the journey stood there, in grey)
        let more = app.buttons["More"].firstMatch.frame, foot = end.frame
        XCTAssertGreaterThan(
            try darkest(in: CGRect(
                x: foot.maxX + 8,
                y: foot.minY - 8,
                width: more.minX - foot.maxX - 16,
                height: foot.height
            )),
            0.8,
            "the journey shows through between the buttons"
        )
        let low = edge
        for _ in 0 ..< 3
            where abs(edge - low) < 20
        { // (a busy simulator can lose a finger: the sheet has not moved at all)
            let from = end.frame.minY - 60
            drag(from, from - 190)
            _ = until(5) { abs(edge - low) >= 20 }
        }
        XCTAssertTrue(step.waitForExistence(timeout: 20), "the journey does not come")
        rest(of: step)
        XCTAssertLessThan(step.frame.minY, end.frame.minY, "the step under way is at \(step.frame)")
        keepPicture("swiped")
    }

    /// A slow finger that begins on a train scrolls the list and opens nothing: iOS can leave it on the button though the list goes along.
    @MainActor func testASlowFingerOnATrainOnlyScrolls() throws {
        open("tracking-pull:long")
        XCTAssertTrue(step.waitForExistence(timeout: 90), "no journey came")
        rest(of: step)
        for way in [-60.0, 60, -60, 60] {
            let was = try XCTUnwrap(train, "no train to begin on")
            var moved: CGFloat = 0
            for _ in 0 ..< 3 where moved <= 20 { // (a busy simulator can lose a finger)
                scroll(was.midY, by: way, speed: 80)
                XCTAssertFalse(until(1) { !end.exists }, "the train's page has opened")
                moved = abs(try XCTUnwrap(train, "the train is gone").minY - was.minY)
            }
            XCTAssertGreaterThan(moved, 20, "the list has not moved")
        }
        let card = try XCTUnwrap(train)
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: card.midX, dy: card.midY)).tap()
        XCTAssertTrue(until(20) { !end.exists }, "a tap opens it still")
    }
}
