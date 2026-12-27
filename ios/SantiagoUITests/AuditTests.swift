import XCTest

/// What VoiceOver says and reaches on the app's pages: everything has a name, and nothing that can be tapped is too small. (The tour's: TourUITests.)
final class AuditTests: XCTestCase {
    override func setUp() { (continueAfterFailure, executionTimeAllowance) = (true, 600) }

    @MainActor func testNowAndTheSearch() throws { try check(["now", "now-last-way-near", "now-reminder", "search-start", "search-from:now/Bern", "saved-places", "search-history"]) }
    @MainActor func testTheTimetableAndAJourney() throws { try check(["timetable", "timetable-start", "timetable-vias-options", "journeys-time", "timetable-journey", "journey-step", "journeys-saved"]) }
    @MainActor func testStopsPlacesAndVehicles() throws { try check(["board-full", "vehicle-full", "place-full", "place-stop", "place-sight", "line"]) }
    @MainActor func testExplore() throws { try check(["explore:2026-12-28T09:00", "explore-open:0", "explore-list", "events", "event", "ski-day", "ski-area-full", "hikes", "hike-full", "mtb-area"]) }
    @MainActor func testATrip() throws { try check(["tracking-ride", "tracking-steps", "tracking-arrived", "tracking-missed", "tracking-vias", "strip-trip", "onboard-ask"]) }
    @MainActor func testSettings() throws { try check(["side-menu", "map-layers", "settings", "settings-privacy", "settings-language", "settings-transport", "addons", "addon-detail:events", "fares", "stations", "ar-denied", "notices", "first-start"]) }

    @MainActor private func check(_ scenes: [String]) throws {
        for scene in scenes {
            let app = XCUIApplication()
            app.launchEnvironment["SANTIAGO_SCENE"] = scene
            app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
            app.launch()
            _ = app.buttons.firstMatch.waitForExistence(timeout: 30)
            sleep(6) // (what it shows is loaded)
            var found: [String] = []
            try app.performAccessibilityAudit(for: [.sufficientElementDescription, .trait, .hitRegion]) { issue in
                let e = issue.element
                found.append("\(issue.compactDescription): \(e.map { "\($0.elementType.rawValue) “\($0.label)” \($0.frame.integral)" } ?? "-")")
                return true
            }
            XCTAssertEqual(found, [], scene)
        }
    }
}
