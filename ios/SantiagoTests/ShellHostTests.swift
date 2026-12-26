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

        // the whole edge: to a photo and back, and away with the page
        var edge: EdgeBlurView? = EdgeBlurView(.top)
        edge?.frame = CGRect(x: 0, y: 0, width: 300, height: 100)
        window.addSubview(edge!)
        for isPhoto in [true, false, true] { edge?.isPhoto = isPhoto; try await moment() }
        edge?.removeFromSuperview()
        edge = nil
        try await moment()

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

    /// Explore's photos lie under the clock with every setting and are shaded for white; the map's edge is solid with Increase Contrast.
    func testTheClockIsWhiteOverPhotos() {
        let app = AppModel(), was = app.map.style
        defer { app.map.style = was }
        app.page = .explore
        XCTAssertEqual([false, true].map(app.isTopDark), [true, true], "white clock from the first frame before lazy Explore mounts")
        app.photoTop.page = false
        XCTAssertEqual([false, true].map(app.isTopDark), [false, false])
        app.photoTop.page = true
        XCTAssertEqual([false, true].map(app.isTopDark), [true, true])
        app.page = .map
        app.map.style = .satellite
        XCTAssertEqual([false, true].map(app.isTopDark), [true, false])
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

    /// Now's kept connections tell where you went: they go when the search history is switched off, whichever screen does it.
    func testSwitchingTheHistoryOffForgetsNowsConnections() async throws {
        let app = AppModel(), search = SearchStore(), wasOn = app.settings.settings.searchHistory, was = UserDefaults.standard.data(forKey: NowKept.key), wasNearby = UserDefaults.standard.data(forKey: NearbyKept.key)
        defer {
            app.settings.settings.searchHistory = wasOn
            UserDefaults.standard.set(was, forKey: NowKept.key)
            UserDefaults.standard.set(wasNearby, forKey: NearbyKept.key)
        }
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        app.settings.settings.searchHistory = true
        window.rootViewController = UIHostingController(rootView: HistoryOff().environment(app.settings).environment(search))
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(200)) // (SwiftUI has seen it)
        UserDefaults.standard.set(Data("{}".utf8), forKey: NowKept.key)
        UserDefaults.standard.set(Data("{}".utf8), forKey: NearbyKept.key)
        search.flash("Removed", undo: {})
        app.settings.settings.searchHistory = false
        for _ in 0..<500 where search.notice != nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(UserDefaults.standard.data(forKey: NowKept.key))
        XCTAssertNil(UserDefaults.standard.data(forKey: NearbyKept.key))
        XCTAssertNil(search.notice)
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

    /// One of its places is picked on the map: the trip's sheet makes way for that, and the trip is not over.
    func testATripWaitsForATapOnTheMap() async throws {
        let app = AppModel(), search = SearchStore(), scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Color.clear.journeyLinks().environment(app).environment(app.journeys))
        window.isHidden = false
        defer { window.isHidden = true }
        search.attach(app)
        app.to = .currentLocation(CLLocationCoordinate2D(latitude: 46.9488, longitude: 7.4391))
        app.page = .map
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

    /// Out of a vehicle that is followed, in one tap: the map stays where it is, with the strip and the tabs over it again.
    func testLeavingAVehicleEndsFollowingIt() {
        let app = AppModel(kante: KanteClient(baseURL: nil)), vehicles = LiveVehiclesStore(app: app)
        app.page = .map
        app.open(.vehicle("1|2"))
        vehicles.open("1|2")
        vehicles.follow("1|2")
        XCTAssertTrue(app.map.hasCamera(vehicles))
        app.leave(vehicle: "1|2", vehicles)
        XCTAssertNil(vehicles.followedKey)
        XCTAssertFalse(app.map.hasCamera(vehicles))
        XCTAssertEqual(app.page, .map)
        XCTAssertTrue(app.mapPath.isEmpty)

        // (from a journey's page back to it)
        (app.paths[.map]) = [.journeyDetail("a"), .vehicle("1|2")]
        app.leave(vehicle: "1|2", vehicles)
        XCTAssertEqual(app.mapPath, [.journeyDetail("a")])
    }

    /// Under a guide or a vehicle the map goes along with, a list of journeys that changes does not take it.
    func testWhenATripMayMoveTheMap() {
        let app = AppModel(), bern = AppPlace(name: "Bern", coordinate: .init(latitude: 46.95, longitude: 7.44), kind: .stop)
        app.page = .map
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
            app.paths[.map] = path
            XCTAssertEqual(app.tripHasMap, may, "\(path)")
        }
        app.paths[.map] = [.journeys]
        app.page = .now
        XCTAssertFalse(app.tripHasMap)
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

    func testMenuStaysInactiveUntilOpenedOrDragged() {
        let byTap = MenuState()
        XCTAssertFalse(byTap.isActive)
        XCTAssertFalse(byTap.isOpen)
        byTap.open()
        XCTAssertTrue(byTap.isActive)
        XCTAssertTrue(byTap.isOpen)

        let bySwipe = MenuState()
        XCTAssertFalse(bySwipe.isActive)
        bySwipe.fingerDown()
        XCTAssertTrue(bySwipe.isActive)
    }

    /// Re-evaluating `RootView.body` (tabs, search, sheet/keyboard insets) must never re-allocate or re-hydrate Now's stores.
    func testNowHomeHydratesOnceAcrossMultipleRootViewBodies() async throws {
        let app = AppModel(kante: KanteClient(baseURL: nil)), live = LiveServices(app: app), search = SearchStore()
        let nowHome = NowHome(app: app, search: search)
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        window.rootViewController = UIHostingController(rootView: RootView().environment(app).environment(app.settings).environment(app.location)
            .environment(search).environment(nowHome).environment(app.journeys).outdoorStores(app).addonStores(app).liveStores(live))
        window.isHidden = false
        defer { window.isHidden = true }

        try await Task.sleep(for: .milliseconds(100))
        app.footInset = 20
        app.searching = true
        try await Task.sleep(for: .milliseconds(50))
        app.searching = false
        app.show(.explore)
        try await Task.sleep(for: .milliseconds(50))
        app.show(.now)
        app.footInset = 34
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertEqual(nowHome.hydrations, 1)
        XCTAssertEqual(nowHome.store.hydrationCount, 1)
        XCTAssertLessThanOrEqual(nowHome.nearby.hydrationCount, 1)
    }

    /// Deferred `endOrphans()` in `LiveServices.appeared()` must re-check `isTracking` and `isResuming` after sleeping.
    func testLiveServicesDoesNotEndOrphansWhenTripResumesDuringWait() async throws {
        nonisolated final class Counter: @unchecked Sendable { var count = 0 }
        let name = "live-orphans-\(UUID().uuidString)", d = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }

        // Case 1: Trip starts resuming during the sleep -> must NOT end orphans.
        let blocked = Counter()
        var holdResume: CheckedContinuation<JourneyStore.Reopened, Never>?
        let app1 = AppModel(kante: KanteClient(baseURL: nil))
        let live1 = LiveServices(app: app1, defaults: d, reopen: { _ in
            await withCheckedContinuation { holdResume = $0 }
        }, orphanWait: .milliseconds(60), endOrphans: { blocked.count += 1 })
        let now = Date().timeIntervalSince1970
        let place = JourneyEnd(title: "Thun", at: .init(latitude: 46.75, longitude: 7.62))
        let kept = KeptTrip(journey: SharedJourney(from: place, to: place, arriveBy: false, at: Int(now), rides: "a@b"), end: now + 3600)
        kept.keep(d)
        KeptTrip.settle()
        live1.appeared()
        live1.tracking.resume()
        XCTAssertTrue(live1.tracking.isResuming)
        try await Task.sleep(for: .milliseconds(160))
        XCTAssertEqual(blocked.count, 0, "must not end Live Activities while a trip is resuming")
        for _ in 0..<40 where holdResume == nil { try await Task.sleep(for: .milliseconds(10)) }
        holdResume?.resume(returning: .gone)

        // Case 2: No trip tracking or resuming -> runs once after the wait.
        KeptTrip.forget(d)
        let ran = Counter()
        let app2 = AppModel(kante: KanteClient(baseURL: nil))
        let live2 = LiveServices(app: app2, defaults: d, orphanWait: .milliseconds(40), endOrphans: { ran.count += 1 })
        live2.appeared()
        for _ in 0..<40 where ran.count == 0 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(ran.count, 1)
    }

    /// Snapshot curtain lifts on first touch; snapshot disk writes enforce generation, file protection, and backup exclusion.
    func testMapSnapshotCurtainLiftsOnTouchAndWriteRespectsGenerationAndProtection() throws {
        final class TouchEvent: UIEvent { override var type: UIEvent.EventType { .touches } }
        let canvas = MapCanvasView()
        let img = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { ctx in
            UIColor.green.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }
        canvas.cover(.white, snapshot: img)
        XCTAssertTrue(canvas.curtain is UIImageView)
        _ = canvas.hitTest(CGPoint(x: 10, y: 10), with: TouchEvent())
        XCTAssertNil(canvas.curtain, "first touch must lift the snapshot curtain immediately")

        let folder = FileManager.default.temporaryDirectory.appending(path: "map-snap-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let gen = MapSnapshot.currentGeneration
        let ok = MapSnapshot.writeFilesIfCurrent(jpeg: Data([0xFF, 0xD8, 0xFF, 0xD9]), metaBytes: Data("{}".utf8), styleKey: "light", generation: gen, in: folder)
        XCTAssertTrue(ok)
        let imgURL = folder.appending(path: "light.jpg")
        XCTAssertTrue(FileManager.default.fileExists(atPath: imgURL.path))
        let vals = try imgURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(vals.isExcludedFromBackup, true)

        // Forget bumps generation: any stale in-flight write with the old generation must be rejected.
        MapSnapshot.forgetAll(in: folder)
        let stale = MapSnapshot.writeFilesIfCurrent(jpeg: Data([0xFF, 0xD8]), metaBytes: Data("{}".utf8), styleKey: "light", generation: gen, in: folder)
        XCTAssertFalse(stale, "stale detached write after forgetAll() must not write files back")
    }

    /// Outdoor stores must start immediately when a ski/bike recording, underway hike, or background wake is active.
    func testOutdoorStoresStartsImmediatelyForActiveRecordingHikeOrBackground() {
        XCTAssertFalse(OutdoorStores.shouldStartImmediately(page: .now, searching: false, hasOpenRoute: false, hasIncomingFile: false, isActive: true, skiRecording: false, bikeRecording: false, hikeUnderway: false, hikeAround: false))
        XCTAssertTrue(OutdoorStores.shouldStartImmediately(page: .now, searching: false, hasOpenRoute: false, hasIncomingFile: false, isActive: true, skiRecording: true, bikeRecording: false, hikeUnderway: false, hikeAround: false))
        XCTAssertTrue(OutdoorStores.shouldStartImmediately(page: .now, searching: false, hasOpenRoute: false, hasIncomingFile: false, isActive: true, skiRecording: false, bikeRecording: true, hikeUnderway: false, hikeAround: false))
        XCTAssertTrue(OutdoorStores.shouldStartImmediately(page: .now, searching: false, hasOpenRoute: false, hasIncomingFile: false, isActive: true, skiRecording: false, bikeRecording: false, hikeUnderway: true, hikeAround: false))
        XCTAssertTrue(OutdoorStores.shouldStartImmediately(page: .now, searching: false, hasOpenRoute: false, hasIncomingFile: false, isActive: false, skiRecording: false, bikeRecording: false, hikeUnderway: false, hikeAround: false))
    }

    /// `SideMenu` mounts lazily on first open while `menu.isOpen` is already true, so its focus hook must fire initially.
    func testSideMenuFirstOpenMovesVoiceOverFocus() throws {
        let source = try String(contentsOf: RepoFiles.root.appending(path: "ios/Santiago/App/Shell/SideMenu.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains(".onChange(of: menu.isOpen, initial: true)"), "lazy SideMenu must request VoiceOver focus on initial open")
    }

    /// Startup prewarms (`WorldGPU.prewarm`, `MapWarmUp.startColdPrewarm`) must run during launch (`.inactive`) and `.active`,
    /// never during `.background` wakes, Low Power Mode, or serious thermal states.
    func testStartupPrewarmAllowsLaunchInactiveAndBlocksBackground() {
        XCTAssertTrue(RootView.mayRunStartupPrewarm(state: .inactive), "app is .inactive during initial launch onAppear")
        XCTAssertTrue(RootView.mayRunStartupPrewarm(state: .active))
        XCTAssertFalse(RootView.mayRunStartupPrewarm(state: .background))

        XCTAssertTrue(MapWarmUp.mayPrewarm(state: .inactive, lowPower: false, thermal: .nominal), "cold prewarm must run during launch .inactive")
        XCTAssertTrue(MapWarmUp.mayPrewarm(state: .active, lowPower: false, thermal: .fair))
        XCTAssertFalse(MapWarmUp.mayPrewarm(state: .background, lowPower: false, thermal: .nominal))
        XCTAssertFalse(MapWarmUp.mayPrewarm(state: .active, lowPower: true, thermal: .nominal))
        XCTAssertFalse(MapWarmUp.mayPrewarm(state: .active, lowPower: false, thermal: .serious))
        XCTAssertFalse(MapWarmUp.mayPrewarm(state: .active, lowPower: false, thermal: .critical))
    }

    /// Cold-start MapLibre shader prewarm style must be valid offline GeoJSON with zero URLs, glyphs, or sprites.
    func testColdPrewarmStyleIsValidOfflineJSON() throws {
        let raw = MapWarmUp.offlineStyleJSON
        XCTAssertFalse(raw.contains("://"), "offline style must contain zero URL schemes")
        let data = Data(raw.utf8)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj["version"] as? Int, 8)
        XCTAssertNil(obj["glyphs"], "offline style must not reference remote glyph endpoints")
        XCTAssertNil(obj["sprite"], "offline style must not reference remote sprite endpoints")
        let sources = try XCTUnwrap(obj["sources"] as? [String: [String: Any]])
        XCTAssertFalse(sources.isEmpty, "offline style must define at least one inline GeoJSON source")
        for (id, src) in sources {
            XCTAssertEqual(src["type"] as? String, "geojson", "source \(id) must be geojson")
            XCTAssertTrue(src["data"] is [String: Any], "source \(id) must embed inline GeoJSON data, not a URL")
            XCTAssertNil(src["url"], "source \(id) must not reference a URL")
            XCTAssertNil(src["tiles"], "source \(id) must not reference tile URLs")
        }
        let layers = try XCTUnwrap(obj["layers"] as? [[String: Any]])
        XCTAssertFalse(layers.isEmpty, "offline style must define layers to exercise shaders")
    }

    /// VoiceOver finds the page in front, and the menu only while it is open.
    func testOnlyWhatIsInFrontIsThereForVoiceOver() async throws {
        VoiceOverTree.read(true)
        defer { VoiceOverTree.read(false) }
        let app = AppModel(kante: KanteClient(baseURL: nil)), live = LiveServices(app: app)
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        app.page = .now
        window.rootViewController = UIHostingController(rootView: RootView().environment(app).environment(app.settings).environment(app.location)
            .environment(SearchStore()).environment(app.journeys).outdoorStores(app).addonStores(app).liveStores(live))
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
        try await expect([.now], "at the start")
        app.show(.map)
        try await expect([.map], "the map")
        app.show(.explore)
        try await expect([.explore], "Explore")
        app.menu.open()
        try await expect([.menu], "the menu over Explore")
        app.menu.close()
        try await expect([.explore], "the menu closed")
        app.open(.addons)
        try await expect([.opened], "a page opened on Explore")
        app.show(.now)
        try await expect([.now], "Now, with that one behind it")
        app.searching = true
        try await expect([.search], "the search")
        app.searching = false
        app.show(.explore)
        try await expect([.opened], "back on the opened page")
    }

    /// The cover of Explore: its heading first, though it lies in the middle of the photo, then the cards, each with its place among them.
    func testTheCoverIsReadInItsOrder() async throws {
        VoiceOverTree.read(true)
        defer { VoiceOverTree.read(false) }
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)), now = AppClock.now
        let list = ["a", "b"].map { Suggestion(id: "trip:\($0)", kind: .trip, name: "Town \($0)", why: .sight(kind: "town"), at: SportPoint(7.44, 46.95), km: 12, travel: .takes(minutes: 40, arrival: now, by: .train)) }
        let cover = ExploreCover(list: list, picks: [:], opening: nil, data: ExploreData(), lack: nil, size: CGSize(width: 390, height: 640), clock: 60, foot: 0, softEnd: 100, isShown: false, looksAt: { _ in }) { _ in }
        window.rootViewController = UIHostingController(rootView: cover.environment(AppModel()).environment(SearchStore()))
        window.isHidden = false
        defer { window.isHidden = true }
        var read: [[String]] = []
        for _ in 0..<250 where read.count < 2 {
            try await Task.sleep(for: .milliseconds(20))
            read = VoiceOverTree.values(in: window)
        }
        XCTAssertEqual(read.first?.first, "Explore")
        XCTAssertEqual(read.dropFirst().first?.last, "1 of 2", "\(read)")
        XCTAssertTrue(read.dropFirst().first?.first?.contains("Town a") ?? false, "\(read)")
    }

    /// A card has two layouts with buttons of the same names (`MapSheet`): VoiceOver finds those of the one that is seen.
    func testOnlyTheLayoutOfACardThatIsSeenIsThereForVoiceOver() async throws {
        VoiceOverTree.read(true)
        defer { VoiceOverTree.read(false) }
        let app = AppModel(kante: KanteClient(baseURL: nil)), live = LiveServices(app: app), search = SearchStore()
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        app.page = .map
        window.rootViewController = UIHostingController(rootView: RootView().environment(app).environment(app.settings).environment(app.location)
            .environment(search).environment(app.journeys).outdoorStores(app).addonStores(app).liveStores(live))
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(700))
        app.open(.place(AppPlace(name: "Zytglogge", coordinate: .init(latitude: 46.9480, longitude: 7.4478), kind: .pin)))

        // (the tall one has "Share" too)
        func expect(_ there: [String], of words: Set<String>, at detent: PresentationDetent) async throws {
            app.detent = detent
            var found: [String] = []
            for _ in 0..<40 where found != there {
                try await Task.sleep(for: .milliseconds(100))
                found = VoiceOverTree.labels(in: window).filter(words.contains).sorted()
            }
            XCTAssertEqual(found, there, "\(detent)")
        }
        for (detent, there) in [(PresentationDetent.half, ["Close", "Directions", "Share"]), (.peek, ["Close", "Directions"]), (.half, ["Close", "Directions", "Share"])] {
            try await expect(there, of: ["Close", "Directions", "Share"], at: detent)
        }

        // a vehicle that is followed: a way out at every height
        app.paths[.map] = [.vehicle("1|2")]
        for detent in [PresentationDetent.half, .peek, .large] { try await expect(["Follow", "Stop following"], of: ["Follow", "Stop following", "Close", "Back"], at: detent) }
    }

    /// Name, badge and buttons of a card at its lowest: in the middle of the sheet as the system draws it, which is the glass, with small and large text.
    func testASmallCardStandsInTheMiddleOfItsGlass() async throws {
        VoiceOverTree.read(true)
        defer { VoiceOverTree.read(false) }
        let app = AppModel(kante: KanteClient(baseURL: nil)), live = LiveServices(app: app), search = SearchStore()
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        app.page = .map
        window.rootViewController = UIHostingController(rootView: RootView().environment(app).environment(app.settings).environment(app.location)
            .environment(search).environment(app.journeys).outdoorStores(app).addonStores(app).liveStores(live))
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(700))
        app.detent = .peek
        for size in [UIContentSizeCategory.large, .accessibilityLarge] {
            window.traitOverrides.preferredContentSizeCategory = size
            for route in [SheetRoute.place(AppPlace(name: "Zytglogge", coordinate: .init(latitude: 46.9480, longitude: 7.4478), kind: .pin)), .vehicle("1|2")] {
                app.paths[.map] = [route]
                var off = CGFloat.infinity, glass = CGRect.null
                for _ in 0..<50 where abs(off) > 1 {
                    try await Task.sleep(for: .milliseconds(100))
                    guard let sheet = window.rootViewController?.presentedViewController?.view, let close = VoiceOverTree.frame(of: ["Close", "Stop following"], in: window) else { continue }
                    glass = sheet.convert(sheet.bounds, to: nil)
                    off = close.midY - glass.midY
                }
                XCTAssertLessThanOrEqual(abs(off), 1, "\(size.rawValue), \(route): the glass is at \(glass)")
                XCTAssertTrue((60...170).contains(glass.height), "it is the lowest height: \(glass)")
            }
        }
    }
}

/// The elements VoiceOver goes through.
enum VoiceOverTree {
    enum Part: CaseIterable { case now, map, explore, opened, menu, search }

    static func parts(in window: UIWindow) -> Set<Part> {
        let all = elements(of: window)
        func has(_ label: String, _ trait: UIAccessibilityTraits = []) -> Bool { all.contains { $0.accessibilityLabel == label && $0.accessibilityTraits.isSuperset(of: trait) } }
        return Set(Part.allCases.filter {
            switch $0 {
            case .now: has("Now", .header)
            case .map: has("© swisstopo, OpenStreetMap")
            case .explore: has("Explore", .header)
            case .opened: has("Add-ons", .header)
            case .menu: has("New trip")
            case .search: has("Close the search")
            }
        })
    }

    /// All of them, and where they are.
    static func frames(in window: UIWindow) -> [(name: String, frame: CGRect)] { elements(of: window).compactMap { e in e.accessibilityLabel.map { ($0, e.accessibilityFrame) } } }
    static func labels(in window: UIWindow) -> [String] { elements(of: window).compactMap(\.accessibilityLabel) }
    /// Each with its value, in the order they are read.
    static func values(in window: UIWindow) -> [[String]] { elements(of: window).compactMap { e in e.accessibilityLabel.map { [$0, e.accessibilityValue ?? ""] } } }
    /// Where the first of that name is (in the window, which fills the screen).
    static func frame(of names: Set<String>, in window: UIWindow) -> CGRect? { elements(of: window).first { $0.accessibilityLabel.map(names.contains) == true }?.accessibilityFrame }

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
