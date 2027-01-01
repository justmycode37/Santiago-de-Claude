import CoreLocation
import SwiftUI
import XCTest
@testable import Santiago

/// The app gone through by its names, as somebody does who uses VoiceOver: each button is there, says what it is and does it.
final class PressedTests: XCTestCase {
    private var stage: AppOnStage!
    private var running: Task<Void, Never>?

    override func setUp() async throws {
        executionTimeAllowance = 120 // (all pages of a test with names)
        stage = try AppOnStage()
    }

    override func tearDown() async throws {
        end()
        stage?.leave()
        stage = nil
        (TourScreen.firstPage, TourScreen.isDone) = (nil, false)
    }

    /// The scene that was begun is over.
    private func end() {
        running?.cancel()
        running = nil
        unsetenv("SANTIAGO_SCENE")
        AppClock.shared.stop()
    }

    /// In Bern, by a good fix.
    private func stand() {
        stage.app.location.pretend(CLLocation(
            coordinate: .init(latitude: 46.94798, longitude: 7.45174), altitude: 0, horizontalAccuracy: 8,
            verticalAccuracy: -1, timestamp: .now
        ))
        stage.app.location.changed(.authorizedWhenInUse, isPrecise: true)
    }

    private let field = "Destination: search places, food, shops and addresses"

    private func typed(_ text: String) async {
        await stage.press("Where to?")
        await stage.sees(field)
        await stage.type(text, into: field)
    }

    // MARK: The search

    func testAPlaceThatIsFoundIsPlannedTo() async {
        await typed("Zürich HB")
        await stage.press("Zürich HB, ")
        await stage.sees("Timetable")
        await stage.says("Zürich HB", "Destination")
        XCTAssertEqual(stage.app.to?.name, "Zürich HB")
    }

    func testAStopsDepartures() async {
        await typed("Zürich HB")
        await stage.choose("Departures", of: "Zürich HB, ")
        await stage.sees("Departures")
        XCTAssertNil(stage.app.to)
    }

    func testTheStarSavesAPlaceAndTakesItAway() async {
        await typed("Zürich HB")
        await stage.choose("Save", of: "Zürich HB, ")
        await stage.says("Saved", "Zürich HB, ")
        await stage.choose("Remove from saved places", of: "Zürich HB, ")
        await stage.says("", "Zürich HB, ")
    }

    // MARK: A place's card

    func testTheStarOfACardIsKeptForTheNextStart() async throws {
        let sight = SearchResult(
            title: "Zytglogge",
            subtitle: "Attraction",
            kind: .building,
            origin: .kante,
            position: LatLon(lat: 46.9480, lon: 7.4478)
        )
        for (button, isKept) in [("Save", true), ("Saved", false)] {
            stage.app.page = .map
            stage.search.openCard(sight)
            await stage.sees("Share")
            await stage.press(button)
            await stage.sees(isKept ? "Saved" : "Save")
            await stage.press("Close")
            let isGone = await stage.comes { !self.stage.names.contains("Share") }
            XCTAssertTrue(isGone)
            let before = stage!
            before.leave()
            stage = try AppOnStage(after: before)
            stage.app.searching = true
            await stage.sees("Add a place")
            XCTAssertEqual(stage.names.contains { $0.hasPrefix("Zytglogge") }, isKept)
            stage.app.searching = false
        }
    }

    /// A card has two layouts with buttons of the same names (`MapSheet`): only those of the one that is seen are there.
    func testOnlyTheLayoutOfACardThatIsSeenIsThere() async {
        func has(_ there: [String], of words: Set<String>, at detent: PresentationDetent) async {
            stage.app.detent = detent
            _ = await stage.comes { self.stage.names.filter(words.contains).sorted() == there }
            XCTAssertEqual(stage.names.filter(words.contains).sorted(), there, "\(detent)")
        }
        stage.app.page = .map
        stage.app.open(.place(AppPlace(
            name: "Zytglogge", coordinate: .init(latitude: 46.9480, longitude: 7.4478), kind: .pin
        )))
        // (the tall one has "Share" too)
        for (detent, there) in [
            (PresentationDetent.half, ["Close", "Directions", "Share"]), (.peek, ["Close", "Directions"]),
            (.half, ["Close", "Directions", "Share"])
        ] { await has(there, of: ["Close", "Directions", "Share"], at: detent) }
        // (a vehicle that is followed: a way out at every height)
        stage.app.paths[.map] = [.vehicle("1|2")]
        for detent in [PresentationDetent.half, .peek, .large] {
            await has(["Follow", "Stop following"], of: ["Follow", "Stop following", "Close", "Back"], at: detent)
        }
    }

    // MARK: A card on Now

    /// As VoiceOver offers it, and as a swipe and the bin do it (`NowStoreTests`, `NowModelTests`).
    func testACardIsPinnedRemovedAndComesBack() async throws {
        SearchScenes.fill(stage.search)
        stand()
        await stage.choose("Pin", of: "Work. ")
        await stage.sees("Work. Pinned")
        await stage.choose("Unpin", of: "Work. ")
        let isBack = await stage.comes { !self.stage.names.contains { $0.hasPrefix("Work. Pinned") } }
        XCTAssertTrue(isBack)
        await stage.choose("Remove", of: "Work. ")
        let isGone = await stage.comes { !self.stage.names.contains { $0.hasPrefix("Work. ") } }
        XCTAssertTrue(isGone)
        await stage.press("Undo")
        await stage.sees("Work. ")
    }

    // MARK: The timetable

    private func openTimetable() async {
        await stage.press("Choose where the trip starts")
        await stage.sees("Timetable")
    }

    func testAPickedDestinationIsPlannedAndTheArrowBackEndsTheTrip() async {
        await openTimetable()
        await stage.says("Where to?", "Destination")
        await stage.press("Destination")
        await stage.type("Zürich HB", into: "Where to?")
        await stage.press("Zürich HB, ")
        stage.app.tripSheet = nil
        await stage.says("Zürich HB", "Destination")
        await stage.press("Back")
        await stage.sees("Now")
        _ = await stage.comes { self.stage.app.to == nil }
        await openTimetable()
        await stage.says("Where to?", "Destination")
    }

    /// Each page is as it was left, and what is pressed is the front one's.
    func testAPageIsAsItWasLeft() async {
        SearchScenes.fill(stage.search)
        await openTimetable()
        await stage.press("Explore")
        await stage.press("Day trips")
        await stage.sees("Day trips")
        let wasOpen = stage.app.paths[.explore]
        XCTAssertEqual(wasOpen.count, 1)
        await stage.press("Now")
        await stage.press("Work")
        await stage.says("Bundesplatz 3", "Destination")
        await stage.press("Explore")
        await stage.sees("Day trips")
        XCTAssertEqual(stage.app.paths[.explore], wasOpen)
        await stage.press("Now")
        await stage.says("Bundesplatz 3", "Destination")
    }

    // MARK: Ski day

    func testFromTheSearchToTheSkiDayOfAnAreaAndBack() async {
        OutdoorScenes.addons?.install(.ski)
        await typed("Skitag")
        await stage.press("Ski day")
        await stage.sees("Worth a day")
        await stage.type("hoch-ybrig", into: "Search ski areas")
        await stage.press("Hoch-Ybrig")
        await stage.sees("From")
        await stage.press("Close")
        await stage.sees("Hoch-Ybrig")
    }

    // MARK: The tour

    private func tour(_ page: TourPage? = nil) {
        TourScreen.firstPage = page
        stage.app.wantsOnboarding = true
    }

    func testTheTourGoesToTheSearch() async {
        tour()
        await stage.press("Start")
        for (title, button) in [
            ("Say where to.", "Continue"),
            ("Know when to leave.", "Continue"),
            ("One step at a time.", "Continue"),
            ("Never miss your stop.", "Continue"),
            ("You have arrived.", "Make it yours"),
            ("Where are you often?", "Continue"),
            ("How do you walk?", "Continue"),
            ("Do you have a travelcard?", "Continue")
        ] {
            await stage.sees(title)
            await stage.sees("Skip")
            await stage.press(button)
        }
        await stage.sees("Light or dark?")
        await stage.press("Dark")
        XCTAssertEqual(stage.app.settings.settings.appearance, "dark")
        // (on a Mac the question for the location has its answer already, or the last page has it)
        if stage.names.contains("Continue") {
            await stage.press("Continue")
            await stage.sees("Start from where you are.")
            XCTAssertFalse(stage.names.contains("Skip"), "the page that asks has no way round the question")
        } else {
            await stage.press("Where to?")
            await stage.sees(field)
        }
    }

    func testTheTourIsLeftAtOnce() async {
        tour()
        await stage.press("Skip")
        await stage.sees("Now")
        XCTAssertFalse(stage.app.isTouring || stage.app.searching)
    }

    func testTheFilmCanBeStopped() async {
        tour(.walk)
        await stage.press("Pause")
        await stage.press("Play")
        await stage.sees("Pause")
    }

    func testTheMessageToGetOffComesByItselfAndGoes() async {
        tour(.ride)
        await stage.sees("Next stop: Zürich HB")
        await stage.press("Continue")
        let isGone = await stage.comes { !self.stage.names.contains { $0.hasPrefix("Next stop: Zürich HB") } }
        XCTAssertTrue(isGone)
    }

    /// Whoever sets the app up at home is there: one press takes the place they stand at.
    func testHomeIsWhereTheyStand() async throws {
        stand()
        var home: AppPlace?
        stage.show(PlacePicker(end: .to, role: .home) { home = $0 })
        await stage.press("Where you are")
        _ = await stage.comes { home != nil }
        XCTAssertEqual(try XCTUnwrap(home).coordinate.latitude, 46.94798, accuracy: 1e-4)
    }

    // MARK: Names

    /// The app anew, in one of its scenes.
    private func begin(_ scene: String, line: UInt = #line) async throws {
        let parts = scene.split(separator: ":", maxSplits: 1).map(String.init)
        stage.leave()
        setenv("SANTIAGO_SCENE", scene, 1)
        stage = try AppOnStage()
        await stage.sees("Now", line: line)
        let run = try XCTUnwrap(DebugScene.all[parts[0]], "no scene \(scene)", line: line)
        let app = stage.app
        if ShellScenes.all[parts[0]] == nil { app.page = .map }
        running = Task { await run(app, parts.count > 1 ? parts[1] : "") }
    }

    /// Everything that can be pressed has a name in words, said once.
    private func check(_ pages: [(scene: String, words: [String])], line: UInt = #line) async throws {
        for (scene, words) in pages {
            try await begin(scene, line: line)
            for w in words {
                let isThere = await stage.comes { self.stage.names.contains { $0.localizedCaseInsensitiveContains(w) } }
                XCTAssertTrue(isThere, "\(scene): no “\(w)” among \(stage.names)", line: line)
            }
            XCTAssertEqual(VoiceOverTree.badNames(in: stage.window), [], scene, line: line)
            end()
        }
        XCTAssertGreaterThan(VoiceOverTree.symbolNames.count, 20, "the system names its symbols", line: line)
    }

    func testNamesOfNowAndTheSearch() async throws {
        try await check([
            ("now", ["Where to?", "Explore"]),
            ("now-saved-days", ["Where to?"]),
            ("search-start", ["Edit saved places", "Saved journeys"]),
            ("search-from:now/Bern", ["Zürich HB"]),
            ("saved-places", ["Change home", "Change work"]),
            ("search-history", ["Remember searches", "Clear search history"]),
            ("first-start", ["Start from where you are", "Continue"]),
            ("side-menu", ["Follow a train", "New trip"]),
            ("notices", ["Undo"]),
        ])
    }

    func testNamesOfTheTimetableAndAJourney() async throws {
        try await check([
            ("timetable-start", ["Timetable", "Starting point", "Destination"]),
            ("timetable-disrupted", ["Cancelled"]),
            ("timetable-disrupted:off", ["Cancelled"]),
            ("journey-strip:2,open", ["Winterthur"]),
            ("place-pin", ["Directions"]),
            ("place-map", ["Public toilet"]),
            ("departures", ["Departures"]),
        ])
    }

    /// (a journey of the scenes' own, without the engine)
    func testNamesOfATripUnderWay() async throws {
        try await check([
            ("tracking-ride:long", ["Get off at Bern", "End following"]),
            ("tracking-steps:long", ["Winterthur"]),
            ("tracking-arrived:long", ["Winterthur"]),
            ("tracking-missed:long", ["Thun"]),
            ("strip-trip", ["Explore"]),
        ])
    }

    func testNamesOfExplore() async throws {
        try await check([
            ("explore:2026-12-28T09:00", ["Day trips"]),
            ("explore-list", ["Barrier-free", "Nearest first"]),
            ("events", ["Free food", "Search events"]),
            ("event", ["German conversation café in Witikon", "Website"]),
            ("hikes", ["Hikes"]),
            ("ski-day:hoch-ybrig", ["Ski day"]),
        ])
    }

    func testNamesOfTheSettings() async throws {
        try await check([
            ("map-layers", ["Satellite", "Look across in 3D"]),
            ("settings", ["New to Switzerland", "Remember searches"]),
            ("settings-privacy", ["There is no account, no advertising"]),
            ("settings-language", ["German", "French"]),
            ("settings-transport", ["Tram", "Cable car and funicular"]),
            ("addons", ["3D stations", "Community events"]),
            ("addon-detail:events", ["Community events", "About this add-on"]),
            ("fares", ["Travel profile", "Trip history"]),
            ("stations", ["Stations in 3D", "Aarau"]),
        ])
    }

    func testNamesOfTheTour() async throws {
        try await check(TourPage.allCases
            .map { ("tour-page:\($0.rawValue)", [$0 == .hello ? "Start" : "Take a tour"]) })
    }
}
