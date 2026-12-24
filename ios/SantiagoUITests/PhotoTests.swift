import XCTest

/// Over an aerial photo the soft edges and the side menu hold animations still, and UIKit ends the app when one of those is let go as it is
/// (`HeldBlur`). The scene switches by itself: over a photo the app never counts as at rest, and every tap from here would wait for that.
final class PhotoTests: XCTestCase {
    @MainActor func testSatelliteAndBackKeepsTheAppRunning() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SANTIAGO_SCENE"] = "satellite-switch"
        app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
        app.launch()
        sleep(16) // (the scene takes 14 s)
        XCTAssertEqual(app.state, .runningForeground)
        XCUIDevice.shared.press(.home)
        sleep(3)
        XCTAssertTrue([.runningBackground, .runningBackgroundSuspended].contains(app.state))
        app.activate()
        sleep(2)
        XCTAssertEqual(app.state, .runningForeground)
    }
}
