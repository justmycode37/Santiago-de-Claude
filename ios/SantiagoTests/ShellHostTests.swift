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

    /// The buttons in a list (`softEdges`) and what lies around it (`ClosesCards` on Now) both have to hear that it is scrolled.
    func testTwoCanListenToOneScrollView() async throws {
        final class Heard { var inner = 0, outer = 0 }
        struct Page: View {
            let heard: Heard
            @State private var at = ScrollPosition(edge: .top)
            var body: some View {
                ScrollView { Color.gray.frame(height: 4000) }
                    .scrollPosition($at)
                    .onScrollPhaseChange { _, _ in heard.inner += 1 }
                    .softEdges()
                    .safeAreaBar(edge: .top, spacing: 0) { Color.clear.frame(height: 40) }
                    .onScrollPhaseChange { _, _ in heard.outer += 1 }
                    .task {
                        try? await Task.sleep(for: .milliseconds(300))
                        withAnimation(.smooth(duration: 0.3)) { at.scrollTo(y: 900) }
                    }
            }
        }
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)), heard = Heard()
        window.rootViewController = UIHostingController(rootView: Page(heard: heard))
        window.isHidden = false
        defer { window.isHidden = true }
        await eventually { heard.inner > 0 && heard.outer > 0 }
        XCTAssertGreaterThan(heard.inner, 0)
        XCTAssertGreaterThan(heard.outer, 0)
    }

    /// While its radius moves a blur holds an animation still. UIKit ends the app when one of those is let go as it stands.
    func testABlurOverAPhotoCanGoAtAnyTime() async throws {
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        window.isHidden = false
        func moment() async throws { try await Task.sleep(for: .milliseconds(60)) }
        weak var gone: HeldBlur?
        func each(_ how: (HeldBlur) async throws -> Void) async throws {
            var blur: HeldBlur? = HeldBlur(radius: 6)
            gone = blur
            try await how(blur!)
            blur = nil
            try await moment()
            XCTAssertNil(gone)
        }
        try await each { _ in } // (never in a window)
        try await each { window.addSubview($0); $0.removeFromSuperview() }
        try await each { window.addSubview($0); try await moment(); $0.removeFromSuperview() }
        try await each { window.addSubview($0); try await moment(); $0.radius = 0; $0.radius = 9; $0.removeFromSuperview() }
        try await each { window.addSubview($0); try await moment(); window.overrideUserInterfaceStyle = .dark; try await moment(); $0.removeFromSuperview() }

        // a page that goes with all that is in it
        var page: UIView? = UIView()
        page?.addSubview(HeldBlur(radius: 6))
        window.addSubview(page!)
        try await moment()
        page?.removeFromSuperview()
        page = nil
        try await moment()
    }

    /// A list hears of its own scrolling only, not of a row's in it, so each has a `ListDrag` of its own; and a row that goes away while it moves is
    /// never told that it has come to rest.
    func testAListDoesNotHearTheRowsInIt() async throws {
        final class Heard { var row: [ScrollPhase] = [], list: [ScrollPhase] = [], hasRow = true }
        struct Page: View {
            let heard: Heard
            @State private var side = ScrollPosition(edge: .leading)
            @State private var hasRow = true
            var body: some View {
                ScrollView {
                    if hasRow {
                        ScrollView(.horizontal) { Color.orange.frame(width: 9000, height: 60) }
                            .scrollPosition($side)
                            .onScrollPhaseChange { _, now in heard.row.append(now) }
                    }
                    Color.gray.frame(height: 4000)
                }
                .onScrollPhaseChange { _, now in heard.list.append(now) }
                .task {
                    try? await Task.sleep(for: .milliseconds(300))
                    withAnimation(.smooth(duration: 5)) { side.scrollTo(x: 6000) }
                    while !heard.row.contains(.animating), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
                    hasRow = false
                    try? await Task.sleep(for: .milliseconds(500))
                    heard.hasRow = false
                }
            }
        }
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)), heard = Heard()
        window.rootViewController = UIHostingController(rootView: Page(heard: heard))
        window.isHidden = false
        defer { window.isHidden = true }
        await eventually { !heard.hasRow }
        XCTAssertEqual(heard.row.last, .animating, "the row has moved, and its end is not told")
        XCTAssertFalse(heard.list.contains { $0 != .idle }, "the list has heard \(heard.list)")
    }

    /// An animation that is held, even one that stands still, keeps the app from counting as at rest: every real tap in a test waits for that.
    func testABlurHoldsNoAnimationOnceItsRadiusStays() async throws {
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        window.isHidden = false
        defer { window.isHidden = true }
        func animations(_ l: CALayer) -> Int { (l.animationKeys()?.count ?? 0) + (l.sublayers ?? []).map(animations).reduce(0, +) }
        func rests(_ blur: HeldBlur) async throws -> Bool {
            for _ in 0..<150 where animations(blur.layer) > 0 { try await Task.sleep(for: .milliseconds(20)) }
            return animations(blur.layer) == 0 && blur.effect != nil
        }
        let blur = HeldBlur(radius: 6)
        blur.frame = CGRect(x: 0, y: 0, width: 200, height: 200)
        window.addSubview(blur)
        for _ in 0..<150 where blur.effect == nil { try await Task.sleep(for: .milliseconds(20)) }
        for radius: CGFloat in [16, 4, 9] {
            blur.radius = radius
            XCTAssertGreaterThan(animations(blur.layer), 0)
            let isAtRest = try await rests(blur)
            XCTAssertTrue(isAtRest, "\(radius)")
        }
    }

    func testTheWhiteClockGoesWithItsPage() throws {
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        let spot = WhiteClock.Spot()
        window.addSubview(spot)
        spot.isOn = true
        let over = try XCTUnwrap(spot.over)
        XCTAssertFalse(over.isHidden)
        WhiteClock.dismantleUIView(spot, coordinator: ())
        XCTAssertNil(spot.over)
        XCTAssertTrue(over.isHidden)
    }

    /// (its "Undo" may be of what is erased now)
    func testSwitchingTheHistoryOffClosesItsNote() async throws {
        let app = AppModel(), search = SearchStore(), wasOn = app.settings.settings.searchHistory
        defer { app.settings.settings.searchHistory = wasOn }
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        app.settings.settings.searchHistory = true
        window.rootViewController = UIHostingController(rootView: HistoryOff().environment(app.settings).environment(search))
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(200)) // (SwiftUI has seen it)
        search.flash("Removed", undo: {})
        app.settings.settings.searchHistory = false
        for _ in 0..<500 where search.notice != nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(search.notice)
    }

    /// The home sheet asks for nothing, and sends no position, under whatever lies over it.
    func testWhatCoversTheHomeSheet() throws {
        let app = AppModel(), search = SearchStore()
        let covers: [String: (put: () -> Void, take: () -> Void)] = [
            "showAR": ({ app.showAR = true }, { app.showAR = false }),
            "showOnboarding": ({ app.showOnboarding = true }, { app.showOnboarding = false }),
            "station3D": ({ app.station3D = Station3DRequest(stationID: "8507000") }, { app.station3D = nil }),
            "tripSheet": ({ app.tripSheet = .time }, { app.tripSheet = nil }),
            "openMap": ({ app.pisteMap = .init(area: SportAreaInfo(id: "a", name: "A", box: SportBox(7, 46, 8, 47)), map: PisteMap(url: URL(string: "https://x.ch/a.jpg")!)) },
                        { app.pisteMap = nil }),
            "page": ({ search.page = .saved }, { search.page = nil }),
        ]
        XCTAssertTrue(app.isLookedAt(nil, search))
        for (name, cover) in covers {
            cover.put()
            XCTAssertTrue(app.isCovered(search), name)
            XCTAssertFalse(app.isLookedAt(nil, search), "under \(name)")
            cover.take()
            XCTAssertTrue(app.isLookedAt(nil, search), "after \(name)")
        }
        app.fareDialog = .suggestions
        XCTAssertTrue(app.isCovered(search))
        XCTAssertFalse(app.isLookedAt(nil, search))
        XCTAssertTrue(app.back(), "closes it first")
        XCTAssertNil(app.fareDialog)
        app.showSettings = true
        XCTAssertTrue(app.isCovered(search))
        XCTAssertFalse(app.isLookedAt(nil, search))
        app.showSettings = false
        app.searching = true
        XCTAssertFalse(app.isLookedAt(nil, search), "under the search")
        app.searching = false
        app.open(.stations3D)
        XCTAssertTrue(app.isCovered(search), "a page")
        XCTAssertFalse(app.isLookedAt(nil, search), "with something opened over it")
        // a new cover belongs into `hasCover`, and here: all that the shell presents
        let source = try String(contentsOf: RepoFiles.root.appending(path: "ios/Santiago/App/Shell/Covers.swift"), encoding: .utf8)
        let presented = source.matches(of: #/(?:sheet|fullScreenCover)\((?:isPresented|item): [^,\n]*?\.?(\w+)\.only\(up == \.\w+\)/#).map { String($0.1) }
        XCTAssertEqual(Set(presented + ["tripSheet"]), Set(covers.keys)) // (the time is not a yes or no: it has a binding of its own)
    }

    /// Something else takes the trip's place: it ends once its sheet has gone, not before, and not when it is open again by then.
    func testTheTripEndsAfterItsSheetHasGone() async throws {
        let app = AppModel(), scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Color.clear.journeyLinks().environment(app).environment(app.journeys))
        window.isHidden = false
        defer { window.isHidden = true }
        func open() async throws {
            app.to = .currentLocation(CLLocationCoordinate2D(latitude: 46.9488, longitude: 7.4391))
            app.open(.journeys)
            try await Task.sleep(for: .milliseconds(200)) // (SwiftUI has seen it)
        }

        try await open()
        let start = ContinuousClock.now
        app.popToRoot()
        XCTAssertNotNil(app.to)
        for _ in 0..<500 where app.to != nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(app.to, "it is over")
        XCTAssertGreaterThan(ContinuousClock.now - start, .milliseconds(400), "but not while the sheet was on its way out")

        try await open()
        app.popToRoot()
        try await Task.sleep(for: .milliseconds(30))
        app.open(.journeys)
        try await Task.sleep(for: .seconds(1))
        XCTAssertNotNil(app.to, "it was opened again meanwhile")

        app.journeys.followedID = "1"
        app.popToRoot()
        try await Task.sleep(for: .seconds(1))
        XCTAssertNotNil(app.to, "the one that is followed goes on")
    }

    /// One of its places is picked on the map: the trip's sheet makes way for that, and the trip is not over.
    func testATripWaitsForATapOnTheMap() async throws {
        let app = AppModel(), search = SearchStore(), scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Color.clear.journeyLinks().environment(app).environment(app.journeys))
        window.isHidden = false
        defer { window.isHidden = true }
        search.attach(app)
        app.to = .currentLocation(CLLocationCoordinate2D(latitude: 46.9488, longitude: 7.4391))
        app.open(.journeys)
        try await Task.sleep(for: .milliseconds(200))
        search.pickOnMap(.trip(.from))
        XCTAssertFalse(app.showsTrip)
        try await Task.sleep(for: .seconds(1))
        XCTAssertNotNil(app.to)
        search.leavePicking()
        XCTAssertTrue(app.showsTrip)
        XCTAssertFalse(app.tripWaits)
    }

    /// Out of a vehicle that is followed, in one tap: the map stays where it is, with what was open below.
    func testLeavingAVehicleEndsFollowingIt() {
        let app = AppModel(kante: KanteClient(baseURL: nil)), vehicles = LiveVehiclesStore(app: app)
        app.open(.vehicle("1|2"))
        vehicles.open("1|2")
        vehicles.follow("1|2")
        XCTAssertTrue(app.map.hasCamera(vehicles))
        app.leave(vehicle: "1|2", vehicles)
        XCTAssertNil(vehicles.followedKey)
        XCTAssertFalse(app.map.hasCamera(vehicles))
        XCTAssertTrue(app.path.isEmpty)

        // (from a journey back to it)
        app.path = [.journeyDetail("a"), .vehicle("1|2")]
        app.leave(vehicle: "1|2", vehicles)
        XCTAssertEqual(app.path, [.journeyDetail("a")])
    }

    /// Under a guide or a vehicle the map goes along with, a list of journeys that changes does not take it.
    func testWhenATripMayMoveTheMap() {
        let app = AppModel(), bern = AppPlace(name: "Bern", coordinate: .init(latitude: 46.95, longitude: 7.44), kind: .stop)
        for (path, may) in [
            ([], false),
            ([.journeys], true),
            ([.journeys, .journeyDetail("a")], true),
            ([.journeys, .journeyDetail("a"), .tracking("a")], false),
            ([.journeys, .journeyDetail("a"), .tracking("a"), .departures(bern)], false),
            // (a new trip, asked for from a guide)
            ([.tracking("a"), .place(bern), .journeys], true),
            ([.tracking("a"), .place(bern), .journeys, .tracking("b")], false),
            // (followed or only looked at)
            ([.journeys, .journeyDetail("a"), .vehicle("1|2")], false),
            ([.vehicle("1|2"), .journeys], true),
            ([.journeys, .journeyDetail("a"), .departures(bern)], false),
            ([.journeys, .place(bern)], false),
        ] as [([SheetRoute], Bool)] {
            app.path = path
            XCTAssertEqual(app.tripHasMap, may, "\(path)")
        }
    }

    /// VoiceOver finds only what lies on top: the home sheet, the menu's buttons only while they are out, the search, a page.
    func testOnlyWhatIsInFrontIsThereForVoiceOver() async throws {
        VoiceOverTree.read(true)
        defer { VoiceOverTree.read(false) }
        let app = AppModel(kante: KanteClient(baseURL: nil)), live = LiveServices(app: app), search = SearchStore()
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        window.rootViewController = UIHostingController(rootView: RootView().environment(app).environment(app.settings).environment(app.location)
            .environment(search).environment(app.journeys).outdoorStores(app).addonStores(app, search).liveStores(live))
        window.isHidden = false
        defer { window.isHidden = true }

        func expect(_ there: Set<VoiceOverTree.Part>, _ when: String) async throws {
            var found: Set<VoiceOverTree.Part> = []
            for _ in 0..<40 where found != there || found.isEmpty {
                try await Task.sleep(for: .milliseconds(100))
                found = VoiceOverTree.parts(in: window)
            }
            XCTAssertEqual(found, there, when)
        }
        try await expect([.map, .home], "at the start")
        app.menu = .open
        try await expect([.map, .home, .menu], "the menu")
        app.menu = .closed
        try await expect([.map, .home], "the menu closed")
        app.open(.place(AppPlace(name: "Zytglogge", coordinate: .init(latitude: 46.9480, longitude: 7.4478), kind: .pin)))
        try await expect([.map, .card], "a place in the sheet")
        app.open(.stations3D)
        try await expect([.page], "a page over it")
        app.back()
        try await expect([.map, .card], "back")
        app.back()
        try await expect([.map, .home], "and back")
        app.showSettings = true
        try await expect([.settings], "Settings")
        app.showSettings = false

        // a vehicle that is followed: a way out at every height
        app.path = [.vehicle("1|2")]
        for detent in SheetDetent.allCases {
            app.detent = detent
            var found: [String] = []
            for _ in 0..<40 where found != ["Stop following"] {
                try await Task.sleep(for: .milliseconds(100))
                found = VoiceOverTree.labels(in: window).filter { ["Close", "Stop following"].contains($0) }
            }
            XCTAssertEqual(found, ["Stop following"], "\(detent)")
        }
    }
}

/// The elements VoiceOver goes through.
enum VoiceOverTree {
    enum Part: CaseIterable { case map, home, card, page, menu, settings }

    static func parts(in window: UIWindow) -> Set<Part> {
        let all = elements(of: window)
        func has(_ label: String, _ trait: UIAccessibilityTraits = []) -> Bool { all.contains { $0.accessibilityLabel == label && $0.accessibilityTraits.isSuperset(of: trait) } }
        return Set(Part.allCases.filter {
            switch $0 {
            case .map: has("© swisstopo · © OpenStreetMap")
            case .home: has("Nearby departures", .header)
            case .card: has("Zytglogge", .header)
            case .page: has("Stations in 3D", .header)
            case .menu: has("Views")
            case .settings: has("Settings", .header)
            }
        })
    }

    /// All of them, and where they are.
    static func frames(in window: UIWindow) -> [(name: String, frame: CGRect)] { elements(of: window).compactMap { e in e.accessibilityLabel.map { ($0, e.accessibilityFrame) } } }
    static func labels(in window: UIWindow) -> [String] { elements(of: window).compactMap(\.accessibilityLabel) }

    private static func elements(of o: NSObject) -> [NSObject] {
        if o.accessibilityElementsHidden { return [] }
        if let v = o as? UIView, v.isHidden || v.alpha < 0.01 { return [] }
        if o.isAccessibilityElement { return [o] }
        return ((o.accessibilityElements as? [NSObject]) ?? (o as? UIView)?.subviews ?? []).flatMap { elements(of: $0) }
    }

    /// SwiftUI makes its elements only while something reads them, as VoiceOver does.
    static func read(_ on: Bool) {
        let library = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW)
        for name in ["_AXSSetAutomationEnabled", "_AXSApplicationAccessibilitySetEnabled"] {
            if let f = dlsym(library, name) { unsafeBitCast(f, to: (@convention(c) (Int32) -> Void).self)(on ? 1 : 0) }
        }
    }
}
