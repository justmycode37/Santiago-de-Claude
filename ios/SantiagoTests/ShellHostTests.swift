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

    /// (what the app says for a moment stands over the strip, wherever that is there)
    func testTheStripIsOnAnOpenedPageOnlyUnderWay() {
        let app = AppModel()
        app.page = .now
        XCTAssertTrue(app.showsStrip(isUnderWay: false))
        app.open(.events)
        XCTAssertFalse(app.showsStrip(isUnderWay: false))
        XCTAssertTrue(app.showsStrip(isUnderWay: true))
        app.searching = true
        XCTAssertTrue(app.showsStrip(isUnderWay: false), "it is the field of the search")
    }
}
