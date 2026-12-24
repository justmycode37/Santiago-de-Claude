import XCTest

/// One touch, one answer, with real fingers on the real sheet: what is felt is read from the file the app writes it to (`Haptics.write`).
final class HapticTouchTests: XCTestCase {
    private let app = XCUIApplication()
    private let file = FileManager.default.temporaryDirectory.appending(path: "haptics-\(UUID().uuidString).txt")

    private var felt: [String] { ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }

    @MainActor private func open(_ scene: String) throws {
        continueAfterFailure = false
        try Data().write(to: file)
        app.launchEnvironment["SANTIAGO_SCENE"] = scene
        app.launchEnvironment["SANTIAGO_HAPTICS"] = file.path
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
        app.launch()
    }

    /// The sheet's upper edge is pulled to a height of the screen (0 is its top), and all has come to rest.
    @MainActor private func pull(to y: CGFloat) {
        let edge = app.buttons["Sheet Grabber"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        edge.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y)))
        sleep(2)
    }

    /// A list opened by the app is silent; pulling its sheet is felt once each time.
    @MainActor func testASheetIsFeltOncePerPull() throws {
        try open("hikes")
        XCTAssertTrue(app.buttons["Import a GPX file"].firstMatch.waitForExistence(timeout: 20))
        sleep(3)
        XCTAssertEqual(felt, [], "opened by the app")
        pull(to: 0.95)
        XCTAssertEqual(felt, ["snap"])
        pull(to: 0.5)
        XCTAssertEqual(felt, ["snap", "snap"])
    }

    /// A tab ticks, what opens is felt softly, one each. (Not the side menu: under its blur the app never counts as at rest.)
    @MainActor func testAButtonHasOneAnswer() throws {
        try open("now")
        XCTAssertTrue(app.buttons["Menu"].firstMatch.waitForExistence(timeout: 20))
        sleep(2)
        XCTAssertEqual(felt, [], "nothing by itself")
        app.buttons["Explore"].firstMatch.tap()
        sleep(2)
        XCTAssertEqual(felt, ["select"])
        app.buttons["Where to?"].firstMatch.tap()
        sleep(2)
        XCTAssertEqual(felt, ["select", "open"])
        app.buttons["Close the search"].firstMatch.tap()
        sleep(2)
        XCTAssertEqual(felt, ["select", "open", "select"])
    }

    /// While a trip is followed the lowest height grows and shrinks with what to do now: nothing is felt of that.
    @MainActor func testAFollowedTripsSheetIsSilentByItself() throws {
        try open("tracking-walk")
        guard app.buttons["End following"].firstMatch.waitForExistence(timeout: 25) else { throw XCTSkip("no engine to plan the trip") }
        sleep(4)
        func snaps() -> Int { felt.count { $0 == "snap" } }
        XCTAssertEqual(snaps(), 0, "\(felt)")
        pull(to: 0.4) // (it starts at the lowest)
        XCTAssertEqual(snaps(), 1, "\(felt)")
        sleep(5)
        XCTAssertEqual(snaps(), 1, "\(felt)")
        pull(to: 0.72)
        sleep(5)
        XCTAssertEqual(snaps(), 2, "\(felt)")
    }
}
