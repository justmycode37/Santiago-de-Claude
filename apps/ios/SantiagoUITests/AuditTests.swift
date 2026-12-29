import XCTest

/// What VoiceOver says and reaches on the app's pages: everything that can be tapped has a name in words, said once. (The tour's: TourUITests.)
final class AuditTests: XCTestCase {
    override func setUp() {
        (continueAfterFailure, executionTimeAllowance) = (true, 600)
    }

    @MainActor func testNowAndTheSearch() throws {
        try check([
            "now",
            "now-last-way-near",
            "now-reminder",
            "search-start",
            "search-from:now/Bern",
            "saved-places",
            "search-history"
        ])
    }
    @MainActor func testTheTimetableAndAJourney() throws {
        try check([
            "timetable",
            "timetable-start",
            "timetable-vias-options",
            "journeys-time",
            "timetable-journey",
            "journey-step",
            "journeys-saved"
        ])
    }
    @MainActor func testStopsPlacesAndVehicles() throws {
        try check([
            "board-full",
            "vehicle-full",
            "place-full",
            "place-stop",
            "place-sight",
            "line"
        ])
    }
    @MainActor func testExplore() throws {
        try check([
            "explore:2026-12-28T09:00",
            "explore-open:0",
            "explore-list",
            "events",
            "event",
            "ski-day",
            "ski-area-full",
            "hikes",
            "hike-full",
            "mtb-area"
        ])
    }
    @MainActor func testATrip() throws {
        try check([
            "tracking-ride",
            "tracking-steps",
            "tracking-arrived",
            "tracking-missed",
            "tracking-vias",
            "strip-trip",
            "onboard-ask"
        ])
    }
    @MainActor func testSettings() throws {
        try check([
            "side-menu",
            "map-layers",
            "settings",
            "settings-privacy",
            "settings-language",
            "settings-transport",
            "addons",
            "addon-detail:events",
            "fares",
            "stations",
            "ar-denied",
            "notices",
            "first-start"
        ])
    }

    @MainActor private func check(_ scenes: [String]) throws {
        for scene in scenes {
            let app = XCUIApplication()
            app.launchEnvironment["SANTIAGO_SCENE"] = scene
            app.launchArguments = ["-santiago.onboarded", "YES", "-AppleLanguages", "(en)"]
            app.launch()
            _ = app.buttons.firstMatch.waitForExistence(timeout: 30)
            sleep(6) // (what it shows is loaded)
            // (a control's frame says nothing of its touch area, and iOS's own audit also names what is hidden from VoiceOver: here only the names)
            let page = try app.snapshot()
            let wrong = Self.controls(page).filter { !Self.isDrawn($0) && !Self.isStepperOfARow($0, page) }
                .filter { $0.label.isEmpty || $0.label.contains(/^[a-z0-9]+(\.[a-z0-9]+)+$|^(.+), \2$/) }
                .map { "\($0.type.rawValue) “\($0.label)” \($0.frame.integral)" }
            XCTAssertEqual(wrong, [], scene)
        }
    }

    private struct Control { let type: XCUIElement.ElementType, label: String, frame: CGRect }

    /// Hidden from VoiceOver, but listed all the same: the pill behind the chosen tab, and the map's dots without a name.
    private static func isDrawn(_ c: Control) -> Bool {
        c.label.isEmpty && (c.frame.size == CGSize(
            width: 74,
            height: 46
        ) || c.frame.width < 12)
    }

    /// The system's stepper in a row that has its name, its value and up and down itself (`SettingStepper`).
    private static func isStepperOfARow(_ c: Control, _ page: any XCUIElementSnapshot) -> Bool {
        func isRow(_ e: any XCUIElementSnapshot) -> Bool {
            !e.label.isEmpty && "\(e.value ?? "")".isEmpty == false && e.frame.height < 200 && e.frame.contains(CGPoint(
                x: c.frame.midX,
                y: c.frame.midY
            )) || e.children.contains(where: isRow)
        }
        return c.type == .stepper && isRow(page)
    }

    /// (what stands in a control with a name, as the switch itself in its row, is not read alone)
    private static func controls(_ e: any XCUIElementSnapshot) -> [Control] {
        let kinds: Set<XCUIElement.ElementType> = [
            .button,
            .link,
            .switch,
            .slider,
            .stepper,
            .textField,
            .searchField,
            .picker,
            .menuItem
        ]
        // (the system's keyboard and, beside it, the places for its suggestions: these have no names as long as there are none)
        if ["inputView", "SystemInputAssistantView"].contains(e.identifier) { return [] }
        guard kinds.contains(e.elementType) else { return e.children.flatMap(controls) }
        return [Control(type: e.elementType, label: e.label, frame: e.frame)] +
            (e.label.isEmpty ? e.children.flatMap(controls) : [])
    }
}
