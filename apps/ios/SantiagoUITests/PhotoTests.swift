import XCTest

/// Over an aerial photo the soft edges and the side menu hold animations still, and UIKit ends the app when one of those is let go as it is
/// (`HeldBlur`). The scene switches by itself: over a photo the app never counts as at rest, and every tap from here would wait for that.
final class PhotoTests: XCTestCase {
    /// Waits with the run loop going: XCTest hears there whether the app still runs, and with `sleep` it would never learn that it has ended.
    @MainActor private func rest(_ s: TimeInterval) {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: s))
    }

    @MainActor func testSatelliteAndBackKeepsTheAppRunning() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SANTIAGO_SCENE"] = "satellite-switch"
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
        app.launch()
        rest(16) // (the scene takes 14 s)
        XCTAssertEqual(app.state, .runningForeground)
        XCUIDevice.shared.press(.home)
        let away: [XCUIApplication.State] = [.runningBackground, .runningBackgroundSuspended]
        for _ in 0 ..< 15 where app.state == .runningForeground { rest(1) }
        rest(3)
        XCTAssertTrue(away.contains(app.state), "state \(app.state.rawValue)")
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15), "state \(app.state.rawValue)")
        rest(2)
        XCTAssertEqual(app.state, .runningForeground)
    }
}
