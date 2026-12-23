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

    /// Now and Explore ask for nothing, and send no position, under whatever lies over them.
    func testWhatCoversAPage() throws {
        let app = AppModel(), search = SearchStore()
        let covers: [String: (put: () -> Void, take: () -> Void)] = [
            "showSettings": ({ app.showSettings = true }, { app.showSettings = false }),
            "showMapLayers": ({ app.showMapLayers = true }, { app.showMapLayers = false }),
            "showAR": ({ app.showAR = true }, { app.showAR = false }),
            "showOnboarding": ({ app.showOnboarding = true }, { app.showOnboarding = false }),
            "station3D": ({ app.station3D = Station3DRequest(stationID: "8507000") }, { app.station3D = nil }),
            "tripSheet": ({ app.tripSheet = .time }, { app.tripSheet = nil }),
            "openMap": ({ app.pisteMap = .init(area: SportAreaInfo(id: "a", name: "A", box: SportBox(7, 46, 8, 47)), map: PisteMap(url: URL(string: "https://x.ch/a.jpg")!)) },
                        { app.pisteMap = nil }),
            "page": ({ search.page = .saved }, { search.page = nil }),
        ]
        for page in [AppPage.now, .explore] {
            app.page = page
            XCTAssertTrue(app.isOnShow(page, search))
            XCTAssertFalse(app.isOnShow(page == .now ? .explore : .now, search), "the page behind it")
            for (name, cover) in covers {
                cover.put()
                XCTAssertFalse(app.isOnShow(page, search), "\(page) under \(name)")
                cover.take()
                XCTAssertTrue(app.isOnShow(page, search), "\(page) after \(name)")
            }
            app.searching = true
            XCTAssertFalse(app.isOnShow(page, search), "under the search")
            app.searching = false
            app.paths[page] = [.events]
            XCTAssertFalse(app.isOnShow(page, search), "with something opened from it")
            app.paths[page] = []
        }
        // a new cover belongs into `hasCover`, and here: all that the shell presents
        var presented = Set<String>()
        for file in ["App/Shell/Covers.swift", "Journey/Views/TripEditor.swift"] {
            let source = try String(contentsOf: RepoFiles.root.appending(path: "ios/Santiago/\(file)"), encoding: .utf8)
            for m in source.matches(of: #/(?:sheet|fullScreenCover)\((?:isPresented|item): [^,\n]*?\.?(\w+)\.only\(isOn\)/#) { presented.insert(String(m.1)) }
        }
        XCTAssertEqual(presented, Set(covers.keys))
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
}
