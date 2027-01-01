import XCTest

/// One touch, one answer, with real fingers on the real sheet: what is felt is read from the file the app writes it to (`Haptics.write`).
final class HapticTouchTests: XCTestCase {
    private let app = XCUIApplication()
    /// (in the folder of the tests: only in the simulator may the app write there)
    private let file = FileManager.default.temporaryDirectory.appending(path: "haptics-\(UUID().uuidString).txt")

    private var felt: [String] {
        ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    override func setUp() {
        executionTimeAllowance = 360
    }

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

    /// The sheet's upper edge is pulled to a height of the screen (0 is its top), and all has come to rest.
    @MainActor private func pull(to y: CGFloat) {
        let grabber = app.buttons["Sheet Grabber"].firstMatch, edge = grabber.coordinate(withNormalizedOffset: CGVector(
            dx: 0.5,
            dy: 0.5
        ))
        edge.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y)))
        rest(of: grabber)
    }

    /// A list opened by the app is silent; pulling its sheet is felt once each time.
    @MainActor func testASheetIsFeltOncePerPull() throws {
        try open("hikes")
        XCTAssertTrue(app.buttons["Import a GPX file"].firstMatch.waitForExistence(timeout: 20))
        rest(of: app.buttons["Sheet Grabber"].firstMatch)
        feels([], "opened by the app")
        pull(to: 0.88) // (the lowest height: pulled below it the sheet closes, by how fast the finger lets go)
        feels(["snap"])
        pull(to: 0.5)
        feels(["snap", "snap"])
    }

    /// A tab ticks, what opens is felt softly, one each. (Not the side menu: under its blur the app never counts as at rest.)
    @MainActor func testAButtonHasOneAnswer() throws {
        try open("now")
        XCTAssertTrue(app.buttons["Menu"].firstMatch.waitForExistence(timeout: 20))
        feels([], "nothing by itself")
        app.buttons["Explore"].firstMatch.tap()
        feels(["select"])
        app.buttons["Where to?"].firstMatch.tap()
        feels(["select", "open"])
        let close = app.buttons["Close the search"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 20))
        close.tap()
        feels(["select", "open", "select"])
    }

    /// Two taps on the empty map lay it flat or tilt it, and nothing else: each is felt as the map coming to lie. One with nothing under it is not felt.
    @MainActor func testTwoTapsOnTheMapTiltIt() throws {
        try open("map-3d:46.5050,8.0350,16") // (the middle of the Aletsch Glacier: no stop, hut or summit within a kilometre, whatever the height of the screen)
        XCTAssertTrue(app.descendants(matching: .any)["Where to?"].firstMatch.waitForExistence(timeout: 20))
        sleep(5) // (the map comes and lies still)
        let at = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        for n in 1 ... 2 {
            at.doubleTap()
            feels(Array(repeating: "snap", count: n))
        }
    }

    /// While a trip is followed the lowest height grows and shrinks with what to do now: nothing is felt of that.
    @MainActor func testAFollowedTripsSheetIsSilentByItself() throws {
        try open("tracking-walk")
        guard app.buttons["End following"].firstMatch.waitForExistence(timeout: 25)
        else { throw XCTSkip("no engine to plan the trip") }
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
