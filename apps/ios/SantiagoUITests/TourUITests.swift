import CoreLocation
import XCTest

/// The tour as somebody goes through it: it comes by itself on the first start only, it can be left at once, and its last button leads to "Where to?" (docs/tour.md).
final class TourUITests: XCTestCase {
    private let app = XCUIApplication()
    private var skip: XCUIElement { app.buttons["Skip"] }
    private var next: XCUIElement { app.buttons["tour-next"] }

    override func setUp() {
        (executionTimeAllowance, continueAfterFailure) = (240, false)
    }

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
        for title in [
            "Say where to.",
            "Know when to leave.",
            "One step at a time.",
            "Never miss your stop.",
            "You have arrived.",
            "Where are you often?",
            "How do you walk?",
            "Do you have a travelcard?",
            "Light or dark?",
            "Start from where you are."
        ] {
            next.tap()
            let head = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", title))
                .firstMatch
            XCTAssertTrue(
                until { head.exists && head.isHittable || app.frame.contains(head.exists ? head.frame : .infinite) },
                title
            )
        }
        XCTAssertFalse(skip.exists, "the page that asks has no way round the question")
        next.tap()
        let answer = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow While Using App"]
        XCTAssertTrue(answer.waitForExistence(timeout: 20))
        answer.tap()
        XCTAssertTrue(app.textFields["Destination: search places, food, shops and addresses"]
            .waitForExistence(timeout: 30))
    }

    /// "Where do you live?" on the first start: the spot they stand on becomes Home, and the tour does not ask for the location once more at its end.
    @MainActor func testHomeIsWhereTheyStand() {
        app.resetAuthorizationStatus(for: .location)
        XCUIDevice.shared.location = XCUILocation(location: CLLocation(latitude: 46.94798, longitude: 7.45174))
        defer { XCUIDevice.shared.location = nil }
        open("tour-page:places", ["-santiago.onboarded", "NO", "-santiago.saved-places.v1", "none"])
        let home = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Home'")).firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 30))
        XCTAssertTrue(home.label.contains("Add"))
        home.tap()
        let here = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Where you are'")).firstMatch
        XCTAssertTrue(here.waitForExistence(timeout: 20))
        here.tap()
        let answer = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow While Using App"]
        XCTAssertTrue(answer.waitForExistence(timeout: 20))
        answer.tap()
        XCTAssertTrue(here.waitForNonExistence(timeout: 30), "the search closes with it")
        XCTAssertTrue(until { !home.label.contains("Add") }, home.label)
        for title in ["How do you walk?", "Do you have a travelcard?", "Light or dark?"] {
            next.tap()
            let head = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", title))
                .firstMatch
            XCTAssertTrue(
                until { head.exists && head.isHittable || app.frame.contains(head.exists ? head.frame : .infinite) },
                title
            )
        }
        XCTAssertTrue(until { self.next.label == "Where to?" }, "that was the last page")
    }

    @MainActor func testTheFilmCanBeStopped() {
        open("tour-page:walk", ["-santiago.onboarded", "YES"])
        let pause = app.buttons["Pause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 30))
        pause.tap()
        XCTAssertTrue(app.buttons["Play"].waitForExistence(timeout: 10))
        app.buttons["Play"].tap()
        XCTAssertTrue(app.buttons["Play again"].waitForExistence(timeout: 90), "it comes to its end")
    }

    /// On board the message to get off comes by itself, in the words the app sends, and the way out stays where it can be tapped.
    @MainActor func testTheMessageToGetOffComesDown() {
        open("tour-page:ride", ["-santiago.onboarded", "YES"])
        let message = app.descendants(matching: .any).matching(NSPredicate(
            format: "label BEGINSWITH %@",
            "Next stop: Zürich HB"
        )).firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 30))
        XCTAssertTrue(until { self.skip.isHittable && self.skip.frame.minY >= message.frame.maxY - 1 })
        skip.tap()
        XCTAssertTrue(until { !message.exists })
    }

    /// Dark is chosen, and the tour goes on in it.
    @MainActor func testTheLookIsChosen() {
        open("tour-page:look", ["-santiago.onboarded", "YES"])
        let dark = app.buttons["Dark"]
        XCTAssertTrue(dark.waitForExistence(timeout: 30))
        dark.tap()
        XCTAssertTrue(until { dark.isSelected })
        XCTAssertTrue(next.isHittable)
        // (it is kept: the tests after this one have the app as it was)
        let same = app.buttons["Same as the iPhone"]
        same.tap()
        XCTAssertTrue(until { same.isSelected })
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
        for page in [
            "hello",
            "search",
            "leave",
            "walk",
            "ride",
            "arrived",
            "places",
            "pace",
            "ticket",
            "look",
            "location"
        ] {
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
