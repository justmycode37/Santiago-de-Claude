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
            // (a control's frame says nothing of its touch area, and iOS's own audit also names what is hidden from VoiceOver: here only the names)
            let page = try snapshot(app, for: scene)
            let checked = Self.controls(page).filter { !Self.isDrawn($0) && !Self.isStepperOfARow($0, page) }
            XCTAssertFalse(checked.isEmpty, scene)
            let wrong = checked
                .filter { $0.label.isEmpty || $0.label.contains(/^[a-z0-9]+(\.[a-z0-9]+)+$|^(.+), \2$/) }
                .map { "\($0.type.rawValue) “\($0.label)” \($0.frame.integral)" }
            XCTAssertEqual(wrong, [], scene)
        }
    }

    /// Words from the scene's own content. For a list filled later, wait for a row or a section that needs rows.
    private static let content = [
        "search-start": ["Edit saved places", "Saved journeys"],
        "saved-places": ["Change home", "Change work"],
        "search-history": ["Remember searches", "Clear search history"],
        "timetable-start": ["Timetable", "Starting point", "Destination"],
        "explore-list": ["Barrier-free", "Nearest first"],
        "event": ["German conversation café in Witikon", "Website"],
        "side-menu": ["Follow a train", "New trip"],
        "map-layers": ["Satellite", "Look across in 3D"],
        "settings": ["New to Switzerland", "Remember searches"],
        "settings-privacy": ["There is no account, no advertising"],
        "settings-language": ["German", "French"],
        "settings-transport": ["Tram", "Cable car and funicular"],
        "addons": ["3D stations", "Community events"],
        "addon-detail:events": ["Community events", "About this add-on"],
        "fares": ["Travel profile", "Trip history"],
        "stations": ["Stations in 3D", "Aarau"],
        "ar-denied": ["Camera access is off", "Open Settings"],
        "first-start": ["Start from where you are", "Continue"],
    ]

    /// Audit the very snapshot that has the content. Even on timeout, report bad names alongside what never appeared.
    @MainActor private func snapshot(_ app: XCUIApplication, for scene: String) throws -> any XCUIElementSnapshot {
        guard let words = Self.content[scene] else {
            // Keep the old wait where more controls can arrive independently, e.g. departures under the notices.
            _ = app.buttons.firstMatch.waitForExistence(timeout: 30)
            sleep(6)
            return try app.snapshot()
        }
        var page: (any XCUIElementSnapshot)?, missing = words
        let ready = until {
            guard let next = try? app.snapshot() else { return false }
            page = next
            missing = words.filter { !Self.has($0, in: next) }
            return missing.isEmpty
        }
        if !ready {
            let labels = page.map { Self.controls($0).prefix(20).map(\.label) } ?? []
            XCTFail("\(scene) missing \(missing), found \(labels)")
        }
        return try page ?? app.snapshot()
    }

    private static func has(_ words: String, in e: any XCUIElementSnapshot) -> Bool {
        e.label.localizedCaseInsensitiveContains(words) || e.children.contains { has(words, in: $0) }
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
