import XCTest

/// One touch, one answer, with real fingers on the real sheet: what is felt is read from the file the app writes it to (`Haptics.write`).
final class HapticTouchTests: XCTestCase {
    private let app = XCUIApplication()
    /// (in the folder of the tests: only in the simulator may the app write there)
    private let file = FileManager.default.temporaryDirectory.appending(path: "haptics-\(UUID().uuidString).txt")

    private var felt: [String] { ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }

    override func setUp() { executionTimeAllowance = 360 }

    @MainActor private func open(_ scene: String) throws {
        continueAfterFailure = false
        try Data().write(to: file)
        app.launchEnvironment["SANTIAGO_SCENE"] = scene
        app.launchEnvironment["SANTIAGO_HAPTICS"] = file.path
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
        app.launch()
    }

    /// So much was felt so far, and no more comes after it. (The second is for what is not to come: it cannot be waited for.)
    @MainActor private func feels(_ all: [String], _ what: String = "") {
        _ = until { felt.count >= all.count }
        sleep(1)
        XCTAssertEqual(felt, all, what)
    }

    /// What the grip says changes with the sheet's height.
    private var grip: XCUIElement { app.buttons.matching(NSPredicate(format: "label IN {'Show nearby departures', 'Show more of the map', 'Show more of the list'}")).firstMatch }

    /// The sheet's upper edge is pulled to a height of the screen (0 is its top), and all has come to rest.
    @MainActor private func pull(to y: CGFloat) {
        let edge = grip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        edge.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y)))
        rest(of: grip)
    }

    /// The sheet the app begins with is silent; pulling it is felt once each time.
    @MainActor func testASheetIsFeltOncePerPull() throws {
        try open("home")
        XCTAssertTrue(grip.waitForExistence(timeout: 20))
        rest(of: grip)
        feels([], "opened by the app")
        pull(to: 0.88)
        feels(["snap"])
        pull(to: 0.5)
        feels(["snap", "snap"])
    }

    /// What opens is felt softly, what closes ticks, one each.
    @MainActor func testAButtonHasOneAnswer() throws {
        try open("home")
        let menu = app.buttons["Menu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 20))
        feels([], "nothing by itself")
        menu.tap()
        feels(["open"])
        app.buttons["Close"].firstMatch.tap()
        feels(["open", "select"])
        app.buttons["Destination"].firstMatch.tap()
        feels(["open", "select", "open"])
    }

    /// While a trip is followed the lowest height grows and shrinks with what to do now: nothing is felt of that.
    @MainActor func testAFollowedTripsSheetIsSilentByItself() throws {
        try open("tracking-walk")
        guard app.buttons["Stop following the trip"].firstMatch.waitForExistence(timeout: 25) else { throw XCTSkip("no engine to plan the trip") }
        // (the seconds are for what is not to come)
        func snaps(_ n: Int, for seconds: UInt32) {
            _ = until { felt.count { $0 == "snap" } >= n }
            sleep(seconds)
            XCTAssertEqual(felt.count { $0 == "snap" }, n, "\(felt)")
        }
        snaps(0, for: 4)
        pull(to: 0.4) // (it starts at the lowest)
        snaps(1, for: 5)
        pull(to: 0.72)
        snaps(2, for: 5)
    }
}
