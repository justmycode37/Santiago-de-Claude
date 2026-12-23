import CoreLocation
import SwiftUI
import XCTest
@testable import Santiago

/// What the shell does to the window, and what waits for a sheet to go.
final class ShellHostTests: XCTestCase {
    func testTheWindowFollowsTheSetting() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene), spot = WindowLook.Spot(WindowLook.style("dark"))
        window.addSubview(spot)
        XCTAssertEqual(window.overrideUserInterfaceStyle, .dark, "from the start")
        for (look, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark), ("system", .unspecified)] {
            spot.style = WindowLook.style(look)
            for _ in 0..<50 where window.overrideUserInterfaceStyle != style { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(window.overrideUserInterfaceStyle, style, look)
        }
    }

    func testThePisteMapComesOnceTheLayersAreGone() {
        let outdoors = Outdoors(app: AppModel())
        let area = SportAreaInfo(id: "a", name: "A", box: SportBox(7, 46, 8, 47))
        outdoors.nextMap = .init(area: area, map: PisteMap(url: URL(string: "https://x.ch/a.jpg")!))
        XCTAssertNil(outdoors.openMap, "not while the sheet is still up")
        outdoors.openNextMap()
        XCTAssertEqual(outdoors.openMap?.area.id, "a")
        XCTAssertNil(outdoors.nextMap)
        outdoors.openMap = nil
        outdoors.openNextMap()
        XCTAssertNil(outdoors.openMap, "only once")
    }

    /// Back from the timetable: the trip ends once its page has slid out, not before, and not when it is open again by then.
    func testTheTripEndsAfterItsPageHasGone() async throws {
        let app = AppModel(), scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Color.clear.journeyLinks().environment(app).environment(app.journeys))
        window.isHidden = false
        defer { window.isHidden = true }
        func open() async throws {
            app.page = .now
            app.to = .currentLocation(CLLocationCoordinate2D(latitude: 46.9488, longitude: 7.4391))
            app.open(.journeys)
            try await Task.sleep(for: .milliseconds(200)) // (SwiftUI has seen it)
        }

        try await open()
        let start = ContinuousClock.now
        app.show(.now)
        XCTAssertNotNil(app.to)
        for _ in 0..<500 where app.to != nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(app.to, "it is over")
        XCTAssertGreaterThan(ContinuousClock.now - start, .milliseconds(400), "but not while the page was on its way out")

        try await open()
        app.show(.now)
        try await Task.sleep(for: .milliseconds(30))
        app.open(.journeys)
        try await Task.sleep(for: .seconds(1))
        XCTAssertNotNil(app.to, "it was opened again meanwhile")

        app.journeys.followedID = "1"
        app.show(.now)
        try await Task.sleep(for: .seconds(1))
        XCTAssertNotNil(app.to, "the one that is followed goes on")
    }

    /// A link or a widget takes the map's sheet from a trip: it is over too. Given a new start, it only loses its page.
    func testATripOverTheMapEndsWithItsSheet() async throws {
        let app = AppModel(), scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene), place = AppPlace.currentLocation(CLLocationCoordinate2D(latitude: 46.9488, longitude: 7.4391))
        window.rootViewController = UIHostingController(rootView: Color.clear.journeyLinks().environment(app).environment(app.journeys))
        window.isHidden = false
        defer { window.isHidden = true }
        func open() async throws {
            app.page = .map
            app.open(.journeys)
            try await Task.sleep(for: .milliseconds(200))
        }

        app.to = place
        try await open()
        app.popToRoot()
        for _ in 0..<500 where app.to != nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(app.to)

        try await open()
        app.from = place
        app.popToRoot()
        app.searching = true
        try await Task.sleep(for: .seconds(1))
        XCTAssertNotNil(app.from, "the search asks for where to")
    }

    /// A vehicle's card over the guide, pulled down: the map, not the page the trip came from.
    func testPullingDownACardUnderWayLeavesTheMap() {
        let app = AppModel(), search = SearchStore()
        app.page = .now
        app.paths[.now] = [.journeys, .journeyDetail("a")]
        app.showOnMap()
        app.open(.tracking("a"))
        app.open(.vehicle("1|2"))
        app.sheetPulledDown(search)
        XCTAssertEqual(app.page, .map)
        XCTAssertTrue(app.paths.everywhere.isEmpty)
    }
}
