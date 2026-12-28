import XCTest

/// The page in front takes the taps, and one that was behind is as it was. (The elements a UI test lists hold also what is hidden: what
/// VoiceOver finds is in ShellHostTests.)
final class PagesTests: XCTestCase {
    /// (the way there and back takes more than a minute on a busy Mac)
    override func setUp() {
        executionTimeAllowance = 180
    }

    @MainActor func testThePageInFrontTakesTheTapsAndTheOthersStayAsTheyWere() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SANTIAGO_SCENE"] = "timetable-stand-in"
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
        app.launch()
        let arrow = app.buttons["Choose where the trip starts"],
            work = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Work' AND label CONTAINS 'Bundesplatz'"))
            .firstMatch
        XCTAssertTrue(arrow.waitForExistence(timeout: 20))
        arrow.tap()
        XCTAssertTrue(work.waitForExistence(timeout: 10))
        app.buttons["Explore"].tap()
        sleep(1)
        tapDayTrips(app)
        XCTAssertTrue(app.staticTexts["Day trips"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["Now"].tap()
        sleep(1)
        work.tap()
        let destination = app.buttons["Destination"]
        let said = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == 'Bundesplatz 3'"),
            object: destination
        )
        XCTAssertEqual(
            XCTWaiter.wait(for: [said], timeout: 10),
            .completed,
            "the timetable was still open, and took the tap"
        )
    }

    /// The last tile, below the cover: scrolled clear of the strip and the tabs, which would take the tap.
    @MainActor private func tapDayTrips(_ app: XCUIApplication) {
        let tile = app.buttons["Day trips"]
        for _ in 1 ... 4 where tile.frame.midY > app.frame.height * 0.7 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65)).press(
                forDuration: 0.05,
                thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)),
                withVelocity: .slow,
                thenHoldForDuration: 0.3
            )
            sleep(1)
        }
        tile.tap()
    }

    /// docs/design.md, "Layout"
    @MainActor func testStaysUprightWhenTheIPhoneIsTurned() {
        let app = XCUIApplication()
        app.launchEnvironment["SANTIAGO_SCENE"] = "timetable-stand-in"
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
        app.launch()
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(app.buttons["Explore"].waitForExistence(timeout: 20))
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        XCTAssertGreaterThan(app.frame.height, app.frame.width)
    }

    /// How far it was scrolled, what was opened in it and where a trip goes.
    @MainActor func testAPageComesBackWhereItWasLeft() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SANTIAGO_SCENE"] = "timetable-stand-in"
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
        app.launch()
        let now = app.buttons["Now"], explore = app.buttons["Explore"], tile = app.buttons["Day trips"]
        XCTAssertTrue(explore.waitForExistence(timeout: 20))
        explore.tap()
        XCTAssertTrue(tile.waitForExistence(timeout: 10))
        sleep(1)
        tapDayTrips(app)
        let row = app
            .buttons["Place 3"] // (the scene has a list of its own, under a photo; this one is still on the screen after the swipe)
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        sleep(1)
        let top = row.frame.minY
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        var left = top
        // (on a busy Mac the simulator now and then takes the whole swipe for a finger that rests)
        for _ in 1 ... 3 where left > top - 50 {
            from.press(
                forDuration: 0.05,
                thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)),
                withVelocity: .slow,
                thenHoldForDuration: 0.3
            )
            sleep(2)
            left = row.frame.minY
        }
        XCTAssertLessThan(left, top - 50, "scrolled at all")

        now.tap()
        app.buttons["Choose where the trip starts"].tap()
        let work = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Work' AND label CONTAINS 'Bundesplatz'"))
            .firstMatch
        XCTAssertTrue(work.waitForExistence(timeout: 10))
        work.tap()
        explore.tap()
        sleep(1)
        XCTAssertTrue(row.isHittable, "still open")
        XCTAssertEqual(row.frame.minY, left, accuracy: 1, "as far down as before")

        now.tap()
        let destination = app.buttons["Destination"]
        let said = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == 'Bundesplatz 3'"),
            object: destination
        )
        XCTAssertEqual(XCTWaiter.wait(for: [said], timeout: 10), .completed)
    }

    /// A slow finger that begins on a card of a shelf moves the shelf and opens nothing. (What is suggested comes from outside: with fewer than two
    /// cards on both shelves there is nothing to move.)
    @MainActor func testASlowFingerOnAShelfOnlyMovesIt() throws {
        executionTimeAllowance = 360
        let app = XCUIApplication(), origin = app.coordinate(withNormalizedOffset: .zero)
        app.launchEnvironment["SANTIAGO_SCENE"] = "explore:2026-12-28T09:00"
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
        app.launch()
        let titles = ["More ideas near you", "Good for tomorrow", "For the weekend"]
            .map { app.staticTexts[$0].firstMatch }
        /// The cards beside each other under a title, the one in the middle of the screen first. (Only the buttons of that shelf: all of the page asked
        /// one by one take most of a minute.)
        func cards(_ title: XCUIElement) -> [String] {
            guard title.exists else { return [] }
            let foot = title.frame.maxY, middle = app.frame.midX
            guard let row = app.scrollViews.allElementsBoundByIndex
                .first(where: { (0 ... 40).contains($0.frame.minY - foot) }) else { return [] }
            return row.buttons.allElementsBoundByIndex.map { ($0.label, $0.frame.midX) }
                .sorted { abs($0.1 - middle) < abs($1.1 - middle) }.map(\.0)
        }
        var shelf: XCUIElement?
        _ = until(60) { shelf = titles.first { cards($0).count > 1 }; return shelf != nil }
        guard let shelf else { throw XCTSkip("nothing to move: fewer than two cards came") }
        sleep(3) // (what is suggested comes in one after the other, and moves what is under it)
        let high = app.frame.height
        for _ in 0 ..< 12 where shelf.frame.midY > high * 0.4 {
            origin.withOffset(CGVector(dx: 12, dy: high * 0.65)).press(
                forDuration: 0.05,
                thenDragTo: origin.withOffset(CGVector(
                    dx: 12,
                    dy: high * 0.65 - min(260, shelf.frame.midY - high * 0.3)
                )),
                withVelocity: 400,
                thenHoldForDuration: 0.2
            )
            rest(of: shelf)
        }
        XCTAssertTrue(shelf.isHittable, "the shelf is at \(shelf.frame)")
        // (so far that it comes to rest at the next card)
        for n in 0 ..< 8 {
            let was = try XCTUnwrap(cards(shelf).first), (from, to) = n.isMultiple(of: 2) ? (300.0, 90.0) : (90, 300)
            for _ in 0 ..< 3 where cards(shelf).first == was { // (a busy simulator can lose a finger)
                let y = shelf.frame.maxY + 120
                origin.withOffset(CGVector(dx: from, dy: y)).press(
                    forDuration: 0.05,
                    thenDragTo: origin.withOffset(CGVector(dx: to, dy: y)),
                    withVelocity: 80,
                    thenHoldForDuration: 0.2
                )
                XCTAssertFalse(until(1) { !shelf.isHittable }, "drag \(n) has opened a card")
            }
            XCTAssertNotEqual(cards(shelf).first, was, "drag \(n) has not moved the shelf")
        }
        origin.withOffset(CGVector(dx: 150, dy: shelf.frame.maxY + 120)).tap()
        XCTAssertTrue(until(20) { !shelf.isHittable }, "a tap opens it still")
    }
}
