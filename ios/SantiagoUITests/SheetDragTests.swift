import XCTest

/// A finger on the home sheet: where it comes to rest. The heights are those of src/app/home.ts on this screen, computed as the web does.
final class SheetDragTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() { executionTimeAllowance = 180 }

    /// The grip is the upper edge of the sheet. (What it says changes with the height.)
    @MainActor private var grip: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label IN {'Show nearby departures', 'Show more of the map'}")).firstMatch
    }

    /// Below the clock (62 points on an iPhone with the island) and over the home indicator (34).
    @MainActor private func heights() throws -> (full: CGFloat, mid: CGFloat, low: CGFloat) {
        let height = app.frame.height
        guard app.frame.width == 402, height == 874 else { throw XCTSkip("the numbers are for the screen of the pictures") }
        return (62 + 64, height - max(310, min(height * 0.56, 540)), height - 30 - 68 - 34)
    }

    @MainActor private func open() {
        continueAfterFailure = false
        app.launchEnvironment["SANTIAGO_SCENE"] = "home"
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
        app.launch()
        XCTAssertTrue(grip.waitForExistence(timeout: 20))
        rest(of: grip)
    }

    @MainActor private func isAt(_ y: CGFloat, _ what: String, _ line: UInt = #line) {
        rest(of: grip)
        XCTAssertEqual(grip.frame.minY, y, accuracy: 1, what, line: line)
    }

    /// Slowly, and held before it lets go: only the place counts. From wherever the sheet is, on what is in it.
    @MainActor private func pull(from: CGFloat, by dy: CGFloat, held: TimeInterval = 0.3, _ speed: XCUIGestureVelocity = .slow) {
        let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 380, dy: from))
        start.press(forDuration: 0.02, thenDragTo: start.withOffset(CGVector(dx: 0, dy: dy)), withVelocity: speed, thenHoldForDuration: held)
    }

    @MainActor func testItRestsWhereTheWebsDoes() throws {
        open()
        let at = try heights()
        isAt(at.mid, "as it opens")
        pull(from: at.mid + 14, by: -230)
        isAt(at.full, "near the top")
        pull(from: at.full + 14, by: 40)
        isAt(at.full, "a little is not enough")
        pull(from: at.full + 14, by: 240)
        isAt(at.mid, "to the middle")
        pull(from: at.mid + 14, by: 330)
        isAt(at.low, "all the way down")
        pull(from: at.low + 14, by: 90)
        isAt(at.low, "it gives way and comes back")
    }

    /// A flick takes it one height on, however short it was.
    @MainActor func testAFlickGoesOneFurther() throws {
        open()
        let at = try heights()
        pull(from: at.mid + 14, by: 70, held: 0, .init(1800))
        isAt(at.low, "down")
        pull(from: at.low + 14, by: -70, held: 0, .init(1800))
        isAt(at.mid, "up")
        pull(from: at.mid + 14, by: -70, held: 0, .init(1800))
        isAt(at.full, "up again")
    }

    @MainActor func testATapOnTheGripGoesUpAndThenAllTheWayDown() throws {
        open()
        let at = try heights()
        grip.tap()
        isAt(at.full, "up")
        grip.tap()
        isAt(at.low, "down")
        grip.tap()
        isAt(at.mid, "and up again")
    }
}
