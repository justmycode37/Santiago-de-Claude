import XCTest

/// The tour as somebody goes through it: it comes by itself on the first start only, it can be left at once, and its last button leads to "Where to?" (docs/tour.md).
final class TourUITests: XCTestCase {
    private let app = XCUIApplication()
    private var skip: XCUIElement { app.buttons["Skip"] }
    private var next: XCUIElement { app.buttons["tour-next"] }

    override func setUp() { (executionTimeAllowance, continueAfterFailure) = (240, false) }

    /// - Parameter scene: nil: as somebody opens it, with nothing asked of it
    @MainActor private func open(_ scene: String?, _ arguments: [String]) {
        app.launchEnvironment["SANTIAGO_SCENE"] = scene
        app.launchArguments = ["-AppleLanguages", "(en)"] + arguments
        app.launch()
    }

    @MainActor func testItComesByItselfOnTheFirstStartOnly() {
        app.resetAuthorizationStatus(for: .location)
        open(nil, ["-santiago.onboarded", "NO", "-santiago.tour.came", "NO"])
        XCTAssertTrue(skip.waitForExistence(timeout: 30))
        skip.tap()
        // (who has not been asked for the location is asked now, by the card)
        XCTAssertTrue(app.staticTexts["Start from where you are"].waitForExistence(timeout: 20))
        XCTAssertFalse(skip.exists)
        open(nil, ["-santiago.onboarded", "NO"]) // (that it came is kept)
        XCTAssertTrue(app.staticTexts["Start from where you are"].waitForExistence(timeout: 30))
        XCTAssertFalse(skip.exists)
    }

    @MainActor func testTheButtonGoesThroughAllOfItToTheSearch() {
        app.resetAuthorizationStatus(for: .location)
        // (nothing saved, whatever another test has left: with Home and Work known the tour has no "Where are you often?")
        open("tour", ["-santiago.onboarded", "NO", "-santiago.saved-places.v1", "none"])
        XCTAssertTrue(next.waitForExistence(timeout: 30))
        for title in ["Say where to.", "It takes you there.", "No plan yet?", "Where are you often?", "How do you travel?", "Start from where you are."] {
            next.tap()
            let head = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
            XCTAssertTrue(until { head.exists && head.isHittable || app.frame.contains(head.exists ? head.frame : .infinite) }, title)
        }
        XCTAssertFalse(skip.exists, "the page that asks has no way round the question")
        next.tap()
        let answer = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow While Using App"]
        XCTAssertTrue(answer.waitForExistence(timeout: 20))
        answer.tap()
        XCTAssertTrue(app.textFields["Destination: search places, food, shops and addresses"].waitForExistence(timeout: 30))
    }

    @MainActor func testTheFilmCanBeStopped() {
        open("tour-page:guide", ["-santiago.onboarded", "YES"])
        let pause = app.buttons["Pause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 30))
        pause.tap()
        XCTAssertTrue(app.buttons["Play"].waitForExistence(timeout: 10))
        app.buttons["Play"].tap()
        XCTAssertTrue(app.buttons["Play again"].waitForExistence(timeout: 90), "it comes to its end")
    }

    /// Whoever opens the app with a link gets what the link is for, on the very first start too.
    @MainActor func testALinkOpensTheAppWithoutTheTour() {
        app.resetAuthorizationStatus(for: .location)
        app.launchArguments = ["-AppleLanguages", "(en)", "-santiago.onboarded", "NO", "-santiago.tour.came", "NO"]
        app.open(URL(string: "geo:46.9480,7.4474?q=Bundeshaus")!)
        XCTAssertTrue(app.staticTexts["Start from where you are"].waitForExistence(timeout: 30))
        XCTAssertFalse(skip.exists)
    }

    /// What VoiceOver says and reaches on each page: everything has a name, and nothing that can be tapped is too small.
    @MainActor func testEachPageCanBeUsedWithVoiceOver() throws {
        continueAfterFailure = true
        for page in ["hello", "search", "guide", "explore", "places", "travel", "location"] {
            open("tour-page:" + page, ["-santiago.onboarded", "YES"])
            XCTAssertTrue(next.waitForExistence(timeout: 30), page)
            var found: [String] = []
            try app.performAccessibilityAudit(for: [.sufficientElementDescription, .trait, .hitRegion]) { issue in
                found.append("\(issue.compactDescription): \(issue.element?.debugDescription.prefix(200) ?? "-")")
                return true
            }
            XCTAssertEqual(found, [], page)
        }
    }
}
