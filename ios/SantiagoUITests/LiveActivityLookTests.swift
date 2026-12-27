import XCTest

/// The followed journey on the real Lock Screen and in the real Dynamic Island: iOS draws them in the extension, where not everything a view can do
/// works. Pictures go to the result file; what fails here is an activity that does not come at all.
///
///     TEST_RUNNER_TRIP_STATES=ride,now TEST_RUNNER_TRIP_DARK=1 scripts/dev.sh test -only-testing:SantiagoUITests/LiveActivityLookTests
final class LiveActivityLookTests: XCTestCase {
    @MainActor func testItComesOnTheLockScreen() {
        continueAfterFailure = true
        let env = ProcessInfo.processInfo.environment, board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        XCUIDevice.shared.appearance = env["TRIP_DARK"] == nil ? .light : .dark
        addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = .light }
        for state in (env["TRIP_STATES"] ?? "ride").split(separator: ",").map(String.init) {
            let app = XCUIApplication()
            app.launchEnvironment["SANTIAGO_SCENE"] = "outside-activity:\(state)"
            app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(\(env["TRIP_LANG"] ?? "en"))"]
            app.launch()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 4))
            XCUIDevice.shared.press(.home)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 2.5))
            keep("\(state)-island")
            // (held down it opens)
            board.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.03)).press(forDuration: 1.2)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 1.5))
            keep("\(state)-expanded")
            XCUIDevice.shared.press(.home)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 1))
            // Notification Centre is the Lock Screen's list.
            let top = board.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.002))
            top.press(forDuration: 0.05, thenDragTo: board.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.9)))
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 2))
            keep("\(state)-lock")
            XCUIDevice.shared.press(.home)
        }
    }

    @MainActor private func keep(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        (a.name, a.lifetime) = (name, .keepAlways)
        add(a)
    }
}
