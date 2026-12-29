import XCTest

/// The cards of the Now page under a finger: to the left the bin, to the right the pin, and never a tap at the end of a drag.
/// (What comes of which swipe: NowModelTests.)
@MainActor
final class NowSwipeTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        executionTimeAllowance = 480
        continueAfterFailure = false
    }

    /// - Parameter pins: what is pinned at first; nil: what the last start left
    private func open(pins: String?) {
        app.launchEnvironment["SANTIAGO_SCENE"] = "timetable-stand-in"
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
        if let pins { app.launchArguments += [
            "-santiago.now-pins.v1",
            "<" + Data(#"{"v":1,"items":[\#(pins)]}"#.utf8).map { String(format: "%02x", $0) }.joined() + ">"
        ] }
        app.launch()
        XCTAssertTrue(card("Work").waitForExistence(timeout: 40))
        rest(of: card("Work"))
    }
    private static let zurich = #"{"kind":"route","p":{"title":"Zürich HB","sub":"","kind":"station","origin":"kante","lat":47.37819,"lon":8.54020}}"#

    /// (its whole sentence begins with its name; "Home" and "Work" are other buttons' names too)
    private func card(_ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@",
            name + ". "
        )).firstMatch
    }

    private func drag(
        _ e: XCUIElement,
        from: CGFloat = 0.5,
        by d: CGVector,
        _ speed: XCUIGestureVelocity = 400,
        hold: TimeInterval = 0.2
    ) {
        let start = e.coordinate(withNormalizedOffset: CGVector(dx: from, dy: 0.5))
        start.press(forDuration: 0.03, thenDragTo: start.withOffset(d), withVelocity: speed, thenHoldForDuration: hold)
    }
    /// On a busy Mac the simulator now and then takes the whole swipe for a finger that rests: up to three times.
    private func drag(_ e: XCUIElement, by d: CGVector, until isThere: () -> Bool, _ line: UInt = #line) {
        for _ in 1 ... 3 {
            drag(e, by: d)
            if until(6, isThere) { return }
        }
        XCTFail("nothing came of it", line: line)
    }

    /// The page runs on after a drag, and a card that has gone under the bar takes no finger: back to where it was.
    private func scrollBack(_ e: XCUIElement, to top: CGFloat, _ line: UInt = #line) {
        let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        for _ in 1 ... 6 where e.frame.minY < top - 2 {
            middle.press(
                forDuration: 0.03,
                thenDragTo: middle.withOffset(CGVector(dx: 0, dy: top - e.frame.minY + 40)),
                withVelocity: 400,
                thenHoldForDuration: 0.2
            )
            rest(of: e)
        }
        XCTAssertEqual(e.frame.minY, top, accuracy: 2, "the page did not come back", line: line)
    }

    func testAPinnedCardIsOnTopAlsoAfterAStart() {
        open(pins: "")
        let work = card("Work"), home = card("Home")
        let (top, low) = work.frame.minY < home.frame.minY ? (("Work", work), ("Home", home)) : (
            ("Home", home),
            ("Work", work)
        )
        drag(low.1, by: CGVector(dx: 130, dy: 0)) { card("\(low.0). Pinned").exists }
        XCTAssertTrue(until { low.1.frame.minY < top.1.frame.minY })
        XCTAssertFalse(app.buttons["Close"].exists, "the menu stayed away")
        open(pins: nil)
        XCTAssertTrue(card("\(low.0). Pinned").exists)
        XCTAssertLessThan(low.1.frame.minY, top.1.frame.minY)
        drag(low.1, by: CGVector(dx: 130, dy: 0)) { !card("\(low.0). Pinned").exists }
    }

    func testTheBinStandsAndALongSwipeDeletes() {
        open(pins: Self.zurich)
        let zurich = card("Zürich HB"), home = card("Home"), bin = app.buttons["Remove"], undo = app.buttons["Undo"]
        XCTAssertTrue(zurich.exists)
        let top = zurich.frame.minY
        // short: the bin stays, and a tap elsewhere puts it away
        drag(zurich, by: CGVector(dx: -80, dy: 0)) { bin.exists }
        home.tap()
        XCTAssertTrue(until { !bin.exists })
        XCTAssertTrue(home.isHittable, "no journey was opened")
        // and so does scrolling
        drag(zurich, by: CGVector(dx: -80, dy: 0)) { bin.exists }
        drag(home, by: CGVector(dx: 0, dy: -70)) { !bin.exists }
        rest(of: zurich)
        scrollBack(zurich, to: top)
        // long: gone at once, and back in its place
        drag(zurich, by: CGVector(dx: -300, dy: 0)) { undo.exists }
        XCTAssertTrue(until { !zurich.exists })
        undo.tap()
        XCTAssertTrue(card("Zürich HB. Pinned").waitForExistence(timeout: 20))
        rest(of: zurich, home)
        XCTAssertLessThan(zurich.frame.minY, home.frame.minY)
    }

    /// The only way to delete Home or Work. "Undo" follows at once, while the card may still be on its way out.
    func testASavedAddressGoesOnlyWithTheBin() {
        open(pins: "")
        let bin = app.buttons["Remove"], undo = app.buttons["Undo"]
        for name in ["Home", "Work", "Home", "Work"] {
            let one = card(name)
            drag(one, by: CGVector(dx: -300, dy: 0)) { bin.exists }
            XCTAssertTrue(one.exists)
            rest(of: bin)
            bin.tap()
            XCTAssertTrue(undo.waitForExistence(timeout: 20), "the bin deletes")
            undo.tap()
            XCTAssertTrue(one.waitForExistence(timeout: 20))
            rest(of: one)
            XCTAssertTrue(one.isHittable, "back in sight, at \(one.frame)")
        }
        // with one open, another opens and the first closes
        drag(card("Home"), by: CGVector(dx: -80, dy: 0)) { bin.exists }
        let was = bin.frame.midY
        drag(card("Work"), by: CGVector(dx: -80, dy: 0)) { bin.exists && abs(bin.frame.midY - was) > 40 }
        XCTAssertEqual(app.buttons.matching(identifier: "Remove").count, 1)
    }

    func testSwipedOnFromTheBinItIsDeletedAndTheOthersTakeATap() {
        open(pins: Self.zurich)
        let zurich = card("Zürich HB"), home = card("Home"), bin = app.buttons["Remove"]
        drag(zurich, by: CGVector(dx: -80, dy: 0)) { bin.exists }
        rest(of: bin)
        drag(zurich, by: CGVector(dx: -200, dy: 0)) { !zurich.exists }
        rest(of: home)
        home.tap()
        XCTAssertTrue(app.buttons["Destination"].waitForExistence(timeout: 20), "one tap is enough")
    }

    func testTheMenuComesFromTheEdgeAlsoOverACard() {
        open(pins: "")
        let work = card("Work"), close = app.buttons["Close"]
        let y = work.frame.midY / app.frame.height
        for _ in 1 ... 3 where !close.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: y)).press(
                forDuration: 0.03,
                thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: y)),
                withVelocity: 400,
                thenHoldForDuration: 0.2
            )
            _ = close.waitForExistence(timeout: 6)
        }
        XCTAssertTrue(close.exists)
    }

    /// iOS does not always take the touch from a button when a slow drag begins to scroll.
    func testNoDragEverOpensAJourney() {
        open(pins: Self.zurich)
        let zurich = card("Zürich HB"), timetable = app.buttons["Destination"], top = zurich.frame.minY
        var scrolled = 0, drags = 0
        for speed in [60, 80, 100] as [CGFloat] {
            for way in [
                CGVector(dx: 0, dy: -70),
                CGVector(dx: 0, dy: 70),
                CGVector(dx: 40, dy: 0),
                CGVector(dx: -35, dy: 0),
                CGVector(dx: 25, dy: 25)
            ] {
                for hold in [0, 0.2] {
                    scrollBack(zurich, to: top) // (each begins on the card)
                    drag(zurich, by: way, XCUIGestureVelocity(speed), hold: hold)
                    drags += 1
                    XCTAssertFalse(timetable.waitForExistence(timeout: 0.7), "\(way) at \(speed)")
                    if way.dy < 0, zurich.frame.minY < top - 20 { scrolled += 1 }
                }
            }
        }
        XCTAssertEqual(drags, 30)
        XCTAssertGreaterThanOrEqual(scrolled, 4, "of the six up the page (a busy simulator can lose a finger)")
        scrollBack(zurich, to: top)
        XCTAssertTrue(card("Zürich HB. Pinned").exists)
        // and a tap still does, right after
        drag(zurich, by: CGVector(dx: 40, dy: 0), 80)
        XCTAssertFalse(app.buttons["Remove"].exists)
        rest(of: zurich)
        zurich.tap()
        XCTAssertTrue(timetable.waitForExistence(timeout: 20))
    }
}
