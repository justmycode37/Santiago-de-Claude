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
            for _ in 0 ..< 50
                where window.overrideUserInterfaceStyle != style { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(window.overrideUserInterfaceStyle, style, look)
        }
    }

    /// iOS takes a picture in light and one in dark of an app in the background: no page is laid out anew for them.
    func testInTheBackgroundTheLookStays() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene), spot = WindowLook.Spot(.unspecified)
        window.addSubview(spot)
        window.isHidden = false
        defer { window.isHidden = true }
        for system in [UIUserInterfaceStyle.dark, .light] {
            scene.traitOverrides.userInterfaceStyle = system
            for _ in 0 ..< 50
                where window.traitCollection
                .userInterfaceStyle != system { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(window.traitCollection.userInterfaceStyle, system)
            spot.wentBehind()
            XCTAssertEqual(window.overrideUserInterfaceStyle, system, "held")
            spot.comesBack()
            XCTAssertEqual(window.overrideUserInterfaceStyle, .unspecified, "as the iPhone again")
        }
        scene.traitOverrides.remove(UITraitUserInterfaceStyle.self)
        // chosen in the settings it is that one, there too
        spot.wentBehind()
        spot.style = .dark
        for _ in 0 ..< 50
            where window.overrideUserInterfaceStyle != .dark { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(window.overrideUserInterfaceStyle, .dark)
        spot.comesBack()
        XCTAssertEqual(window.overrideUserInterfaceStyle, .dark)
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
        let window =
            UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first)), heard = Heard()
        window.rootViewController = UIHostingController(rootView: Page(heard: heard))
        window.isHidden = false
        defer { window.isHidden = true }
        await eventually { heard.inner > 0 && heard.outer > 0 }
        XCTAssertGreaterThan(heard.inner, 0)
        XCTAssertGreaterThan(heard.outer, 0)
    }

    /// While its radius moves a blur holds an animation still. UIKit ends the app when one of those is let go as it stands.
    func testABlurOverAPhotoCanGoAtAnyTime() async throws {
        let window =
            UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first))
        window.isHidden = false
        func moment() async throws {
            try await Task.sleep(for: .milliseconds(60))
        }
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
        try await each {
            window.addSubview($0); try await moment(); $0.radius = 0; $0.radius = 9; $0.removeFromSuperview()
        }
        try await each {
            window.addSubview($0); try await moment(); window.overrideUserInterfaceStyle = .dark; try await moment(); $0
                .removeFromSuperview()
        }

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
                    while !heard.row.contains(.animating),
                          !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
                    hasRow = false
                    try? await Task.sleep(for: .milliseconds(500))
                    heard.hasRow = false
                }
            }
        }
        let window =
            UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first)), heard = Heard()
        window.rootViewController = UIHostingController(rootView: Page(heard: heard))
        window.isHidden = false
        defer { window.isHidden = true }
        await eventually { !heard.hasRow }
        XCTAssertEqual(heard.row.last, .animating, "the row has moved, and its end is not told")
        XCTAssertFalse(heard.list.contains { $0 != .idle }, "the list has heard \(heard.list)")
    }

    /// An animation that is held, even one that stands still, keeps the app from counting as at rest: every real tap in a test waits for that.
    func testABlurHoldsNoAnimationOnceItsRadiusStays() async throws {
        let window =
            UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first))
        window.isHidden = false
        defer { window.isHidden = true }
        func animations(_ l: CALayer) -> Int {
            (l.animationKeys()?.count ?? 0) + (l.sublayers ?? []).map(animations)
                .reduce(
                    0,
                    +
                )
        }
        func rests(_ blur: HeldBlur) async throws -> Bool {
            for _ in 0 ..< 150 where animations(blur.layer) > 0 { try await Task.sleep(for: .milliseconds(20)) }
            return animations(blur.layer) == 0 && blur.effect != nil
        }
        let blur = HeldBlur(radius: 6)
        blur.frame = CGRect(x: 0, y: 0, width: 200, height: 200)
        window.addSubview(blur)
        for _ in 0 ..< 150 where blur.effect == nil { try await Task.sleep(for: .milliseconds(20)) }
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
        XCTAssertEqual(
            [false, true].map(app.isTopDark),
            [true, true],
            "white from the first frame, before Explore says so itself"
        )
        app.photoTop.page = false
        XCTAssertEqual([false, true].map(app.isTopDark), [false, false])
        app.photoTop.page = true
        XCTAssertEqual([false, true].map(app.isTopDark), [true, true])
        app.page = .map
        app.map.style = .satellite
        XCTAssertEqual([false, true].map(app.isTopDark), [true, false])
    }

    func testTheWhiteClockGoesWithItsPage() throws {
        let window =
            UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first))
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
        let app = AppModel(), search = SearchStore(), wasOn = app.settings.settings.searchHistory,
            was = UserDefaults.standard.data(forKey: NowKept.key),
            wasNearby = UserDefaults.standard.data(forKey: NearbyKept.key)
        defer {
            app.settings.settings.searchHistory = wasOn
            UserDefaults.standard.set(was, forKey: NowKept.key)
            UserDefaults.standard.set(wasNearby, forKey: NearbyKept.key)
        }
        let window =
            UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first))
        app.settings.settings.searchHistory = true
        window
            .rootViewController = UIHostingController(rootView: HistoryOff().environment(app.settings)
                .environment(search))
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(200)) // (SwiftUI has seen it)
        UserDefaults.standard.set(Data("{}".utf8), forKey: NowKept.key)
        UserDefaults.standard.set(Data("{}".utf8), forKey: NearbyKept.key)
        search.flash("Removed", undo: {})
        app.settings.settings.searchHistory = false
        for _ in 0 ..< 500 where search.notice != nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(UserDefaults.standard.data(forKey: NowKept.key))
        XCTAssertNil(UserDefaults.standard.data(forKey: NearbyKept.key))
        XCTAssertNil(search.notice)
    }

    /// The runs could not be read without a network. Once it is back they are asked for again, with the app in front all the time.
    func testTheRunsAreAskedForAgainOnceTheNetworkIsBack() async throws {
        nonisolated final class Asked: @unchecked Sendable { var lists = 0 }
        final class Seen { var isOnline: Bool? }
        /// Hears of the network with the stores around it.
        struct Page: View {
            let app: AppModel, seen: Seen
            var body: some View { Color.clear.onChange(of: app.journeys.isOnline, initial: true) { seen.isOnline = $1 }
            }
        }
        let suite = "shell-network", defaults = try XCTUnwrap(UserDefaults(suiteName: suite)), asked = Asked()
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = AppModel(kante: KanteClient(baseURL: nil)), addons = Addons(
            defaults: defaults,
            existingDevice: false
        ),
            connection = try XCTUnwrap(app.journeys.connection), seen = Seen()
        // (the simulator's own network is none of this test's)
        connection.stopListening()
        connection.changed(true, false)
        addons.install(.ski)
        let files = SiteFiles { path in
            if path == "ski/areas.json" { await MainActor.run { asked.lists += 1 } }
            return nil
        }
        let window =
            UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first))
        window.rootViewController = UIHostingController(rootView: Page(app: app, seen: seen).outdoorStores(
            app,
            files: files
        ).environment(addons).environment(app))
        window.isHidden = false
        defer { window.isHidden = true }
        await eventually("the add-on is on") { asked.lists > 0 && seen.isOnline == true }
        connection.changed(false, false)
        await eventually("the page has seen that it is gone") { seen.isOnline == false }
        let before = asked.lists
        connection.changed(true, false)
        await eventually("they are asked for again") { asked.lists > before }
    }

    /// With very large text the walking speed's slider has the width of its row: the words at its ends stand under it.
    func testTheSpeedSliderHasItsWay() async throws {
        func slider(in v: UIView) -> UISlider? {
            v as? UISlider ?? v.subviews.lazy.compactMap { slider(in: $0) }.first
        }
        let window =
            UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first))
        window.rootViewController = UIHostingController(rootView: SpeedSlider(kmh: .constant(4.5)).frame(width: 300)
            .environment(\.dynamicTypeSize, .accessibility5))
        window.isHidden = false
        defer { window.isHidden = true }
        await eventually("the slider is there") { slider(in: window).map { $0.bounds.width > 0 } ?? false }
        XCTAssertGreaterThan(try XCTUnwrap(slider(in: window)).bounds.width, 270)
    }

    /// Written from right to left the cursor of an empty field stands at the right, where its prompt begins, and from left to right at the left.
    func testAFieldIsWrittenFromWhereItsPromptBegins() async throws {
        struct Field: View {
            @FocusState var isTyping: Bool
            var body: some View { SheetSearchField("Search", text: .constant(""), isTyping: $isTyping) }
        }
        func field(in v: UIView) -> UITextField? {
            v as? UITextField ?? v.subviews.lazy.compactMap { field(in: $0) }.first
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for direction in [LayoutDirection.rightToLeft, .leftToRight] {
            let window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(rootView: Field().environment(\.layoutDirection, direction))
            window.isHidden = false
            defer { window.isHidden = true }
            await eventually("the field is there") { field(in: window).map { $0.bounds.width > 100 } ?? false }
            let f = try XCTUnwrap(field(in: window))
            window.makeKey()
            f.becomeFirstResponder() // (before that an empty field tells the same of its cursor on either side)
            try await Task.sleep(for: .milliseconds(400))
            XCTAssertEqual(
                f.caretRect(for: f.beginningOfDocument).midX,
                direction == .rightToLeft ? f.bounds.width : 0,
                accuracy: 12,
                "\(direction)"
            )
        }
    }

    /// So much more of a list there is than is seen, with a bar over it and one under it (`TripListKeeper.over`).
    func testHowMuchMoreOfAListThereIs() async throws {
        final class Heard { var over: CGFloat? }
        let heard = Heard()
        let list = ScrollView { Color.red.frame(height: 500) }
            .modifier(HowMuchMore { heard.over = $0 })
            .safeAreaBar(edge: .top, spacing: 0) { Color.clear.frame(height: 40) }
            .safeAreaBar(edge: .bottom, spacing: 0) { Color.clear.frame(height: 60) }
            .frame(height: 300)
        let window =
            UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first))
        window.rootViewController = UIHostingController(rootView: list)
        window.isHidden = false
        defer { window.isHidden = true }
        await eventually("it is measured") { heard.over != nil }
        XCTAssertEqual(try XCTUnwrap(heard.over), 300, accuracy: 1)
    }

    /// In a tile of an iPhone's width a figure is never cut, however large the text; short ones stay side by side.
    func testALongFigureHasAColumnWideEnough() {
        let gap = 12.0
        // (in a ski day's tile, and over all the width of a hike's card)
        for (tile, long) in [(322.0, "1 Std. 57 Min."), (362, "3 Std. 40 min")] {
            for size in DynamicTypeSize.allCases {
                let least = Double(OutdoorFacts.least(for: ["12:03", "14:00", long], at: size)), columns = max(
                    1,
                    ((tile + gap) / (least + gap)).rounded(.down)
                )
                let font = UIFont.monospacedDigitSystemFont(
                    ofSize: UIFont
                        .preferredFont(forTextStyle: .headline,
                                       compatibleWith: UITraitCollection(
                                           preferredContentSizeCategory: UIContentSizeCategory(size)
                                       ))
                        .pointSize,
                    weight: .semibold
                )
                // (at the very smallest it may be SwiftUI cuts it)
                let needs = Double((long as NSString).size(withAttributes: [.font: font]).width) *
                    (OutdoorFacts.smallest + 0.03)
                XCTAssertLessThanOrEqual(needs, (tile - (columns - 1) * gap) / columns, "\(long), \(size)")
            }
        }
        XCTAssertLessThan(
            OutdoorFacts.least(for: ["12:03", "14:00", "1 h 57 min"], at: .large),
            74,
            "in English all is as it was"
        )
    }

    /// What scrolls in a card over the map: gone behind its head and behind a button that floats at its foot, all there between them, and on a page
    /// as the system has it.
    func testNothingIsSeenBehindTheHeadOfACard() async throws {
        struct Card: View {
            var foot = false
            var body: some View {
                ScrollView { Color(red: 1, green: 0, blue: 0).frame(height: 4000) }
                    .defaultScrollAnchor(.center)
                    .cardEdges(foot: foot)
                    .safeAreaBar(edge: .bottom, spacing: 0) { BarRoom(height: 80) }
                    .cardHead { BarRoom(height: 100) }
                    .background(Color.white.ignoresSafeArea())
            }
        }
        let window =
            UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first))
        window.overrideUserInterfaceStyle = .light
        window.isHidden = false
        defer { window.isHidden = true }
        /// How red it is at these heights, 0 to 1, as soon as it is as it should be, or after ten seconds as it is.
        func red(_ view: some View, _ heights: [CGFloat], _ isRight: ([Double]) -> Bool) async throws -> [Double] {
            window.rootViewController = UIHostingController(rootView: view)
            let end = ContinuousClock.now + .seconds(10)
            while true {
                try await Task.sleep(for: .milliseconds(50))
                let now = try redNow(heights)
                if isRight(now) || ContinuousClock.now > end { return now }
            }
        }
        func redNow(_ heights: [CGFloat]) throws -> [Double] {
            let format = UIGraphicsImageRendererFormat()
            (format.scale, format.preferredRange) = (1, .standard)
            let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format)
                .image { _ in window.drawHierarchy(
                    in: window.bounds,
                    afterScreenUpdates: true
                ) }
            let picture = try XCTUnwrap(image.cgImage)
            return try heights.map { y in
                var p = [UInt8](repeating: 0, count: 4)
                let c = try XCTUnwrap(CGContext(
                    data: &p,
                    width: 1,
                    height: 1,
                    bitsPerComponent: 8,
                    bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ))
                c.draw(
                    picture,
                    in: CGRect(
                        x: -40,
                        y: y + 1 - CGFloat(picture.height),
                        width: CGFloat(picture.width),
                        height: CGFloat(picture.height)
                    )
                )
                return 1 - Double(p[1]) / 255
            }
        }
        let height = window.bounds.height, foot = height - window.safeAreaInsets.bottom - 60
        let plain = try await red(Card(), [80, height / 2]) { $0[0] < 0.02 && $0[1] > 0.9 }
        XCTAssertLessThan(plain[0], 0.02, "behind the head")
        XCTAssertGreaterThan(plain[1], 0.9, "between them")
        let floating = try await red(Card(foot: true), [80, height / 2, foot]) {
            $0[0] < 0.02 && $0[1] > 0.9 && $0[2] < 0.02
        }
        XCTAssertLessThan(floating[0], 0.02)
        XCTAssertGreaterThan(floating[1], 0.9)
        XCTAssertLessThan(floating[2], 0.02, "behind the button")
        let page = try await red(Card().environment(\.page, .now), [height / 2, window.safeAreaInsets.top + 90]) {
            $0[0] > 0.9 && $0[1] > 0.05
        }
        XCTAssertGreaterThan(page[0], 0.9)
        XCTAssertGreaterThan(page[1], 0.05, "a page keeps the system's edge")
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
            "openMap": (
                { app.pisteMap = .init(
                    area: SportAreaInfo(id: "a", name: "A", box: SportBox(7, 46, 8, 47)),
                    map: PisteMap(url: URL(string: "https://x.ch/a.jpg")!)
                ) },
                { app.pisteMap = nil }
            ),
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
            let source = try String(
                contentsOf: RepoFiles.root.appending(path: "apps/ios/Santiago/\(file)"),
                encoding: .utf8
            )
            for m in source
                .matches(of: #/(?:sheet|fullScreenCover)\((?:isPresented|item): [^,\n]*?\.?(\w+)\.only\(isOn\)/#)
            {
                presented.insert(String(m.1))
            }
        }
        XCTAssertEqual(presented, Set(covers.keys))
    }

    /// Back from the timetable: the trip ends once its page has slid out, not before, and not when it is open again by then.
    func testTheTripEndsAfterItsPageHasGone() async throws {
        let app = AppModel(),
            scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window
            .rootViewController = UIHostingController(rootView: Color.clear.journeyLinks().environment(app)
                .environment(app.journeys))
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
        for _ in 0 ..< 500 where app.to != nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(app.to, "it is over")
        XCTAssertGreaterThan(
            ContinuousClock.now - start,
            .milliseconds(400),
            "but not while the page was on its way out"
        )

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
        let app = AppModel(),
            scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene), place = AppPlace.currentLocation(CLLocationCoordinate2D(
            latitude: 46.9488,
            longitude: 7.4391
        ))
        window
            .rootViewController = UIHostingController(rootView: Color.clear.journeyLinks().environment(app)
                .environment(app.journeys))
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
        for _ in 0 ..< 500 where app.to != nil { try await Task.sleep(for: .milliseconds(20)) }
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
        let app = AppModel(), search = SearchStore(),
            scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window
            .rootViewController = UIHostingController(rootView: Color.clear.journeyLinks().environment(app)
                .environment(app.journeys))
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
        let app = AppModel(), bern = AppPlace(
            name: "Bern",
            coordinate: .init(latitude: 46.95, longitude: 7.44),
            kind: .stop
        )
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

    /// The menu's views are made as it is first opened, by a tap or a finger.
    func testTheMenuIsMadeOnceItIsWanted() {
        let byTap = MenuState(), byFinger = MenuState()
        XCTAssertFalse(byTap.isActive || byFinger.isActive)
        byTap.open()
        XCTAssertTrue(byTap.isActive && byTap.isOpen)
        byFinger.fingerDown()
        XCTAssertTrue(byFinger.isActive && !byFinger.isOpen)
    }

    /// Now is the app's first picture alone; the map and Explore are made as soon as something wants them, and stay.
    func testAPageIsMadeAsItIsOpenedAndStays() async throws {
        let app = AppModel(kante: KanteClient(baseURL: nil)), live = LiveServices(app: app), search = SearchStore()
        XCTAssertTrue(app.map.isAway && app.map.isCovered, "nobody sees a map that is not there")
        // (who followed the traveller before there is a map finds them on it)
        app.map.located(CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5403))
        XCTAssertEqual(app.map.start.center.latitude, 47.3779, accuracy: 1e-6)
        let window =
            UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first))
        window
            .rootViewController = UIHostingController(rootView: RootView().environment(app).environment(app.settings)
                .environment(app.location)
                .environment(search).environment(app.journeys).outdoorStores(app).addonStores(app).liveStores(live))
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        func map() -> MapCanvasView? {
            func find(_ v: UIView) -> MapCanvasView? {
                v as? MapCanvasView ?? v.subviews.lazy.compactMap(find).first
            }
            return find(window)
        }
        XCTAssertNil(map())
        app.show(.map)
        for _ in 0 ..< 250 where map() == nil { try await Task.sleep(for: .milliseconds(20)) }
        let made = try XCTUnwrap(map())
        for _ in 0 ..< 250 where app.map.isAway || app.map.isCovered { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(app.map.isSeen)
        app.show(.now)
        for _ in 0 ..< 250 where !app.map.isAway { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(map() === made && app.map.isCovered)
    }

    private func shell(_ app: AppModel) throws -> UIWindow {
        let window =
            UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first))
        window
            .rootViewController = UIHostingController(rootView: RootView().environment(app).environment(app.settings)
                .environment(app.location)
                .environment(SearchStore()).environment(app.journeys).outdoorStores(app).addonStores(app)
                .liveStores(LiveServices(app: app)).environment(
                    \.scenePhase,
                    .active
                ))
        window.isHidden = false
        window.layoutIfNeeded()
        return window
    }

    /// Whoever has the app open on Now has the map made behind it, and then Explore, without looking at either of them.
    func testTheMapAndExploreAreMadeBehindNow() async throws {
        let app = AppModel(kante: KanteClient(baseURL: nil)), window = try shell(app)
        defer { window.isHidden = true }
        func hasMap(_ v: UIView) -> Bool {
            v is MapCanvasView || v.subviews.contains(where: hasMap)
        }
        func stacks(_ c: UIViewController?) -> Int {
            c
                .map { ($0 is UINavigationController ? 1 : 0) + $0.children.map(stacks).reduce(
                    0,
                    +
                ) } ?? 0
        }
        // (Now and Explore have a navigation each; the map's is in a sheet, which is there only on the map)
        XCTAssertTrue(!hasMap(window) && stacks(window.rootViewController) == 1, "the first picture is Now's alone")
        for _ in 0 ..< 1000 where !hasMap(window) { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(hasMap(window))
        for _ in 0 ..< 1500 where stacks(window.rootViewController) < 2 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(stacks(window.rootViewController), 2)
        XCTAssertTrue(app.page == .now && app.map.isAway && !app.map.wasLookedAt)
    }

    /// Something was opened on Explore before there is an Explore: it is there as it is made.
    func testWhatIsOpenedOnExploreIsThereAsItIsMade() async throws {
        VoiceOverTree.read(true)
        defer { VoiceOverTree.read(false) }
        let app = AppModel(kante: KanteClient(baseURL: nil)), window = try shell(app)
        defer { window.isHidden = true }
        app.show(.explore)
        app.open(.addons)
        var found: Set<VoiceOverTree.Part> = []
        for _ in 0 ..< 100 where found != [.opened] {
            try await Task.sleep(for: .milliseconds(100))
            found = VoiceOverTree.parts(in: window)
        }
        XCTAssertEqual(found, [.opened])
        XCTAssertEqual(app.paths[.explore], [.addons])
        app.paths[.explore] = []
        for _ in 0 ..< 100 where found != [.explore] {
            try await Task.sleep(for: .milliseconds(100))
            found = VoiceOverTree.parts(in: window)
        }
        XCTAssertEqual(found, [.explore], "and Explore itself below it")
    }

    /// VoiceOver finds the page in front, and the menu only while it is open.
    func testOnlyWhatIsInFrontIsThereForVoiceOver() async throws {
        VoiceOverTree.read(true)
        defer { VoiceOverTree.read(false) }
        let app = AppModel(kante: KanteClient(baseURL: nil)), live = LiveServices(app: app)
        let window =
            UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first))
        app.page = .now
        window
            .rootViewController = UIHostingController(rootView: RootView().environment(app).environment(app.settings)
                .environment(app.location)
                .environment(SearchStore()).environment(app.journeys).outdoorStores(app).addonStores(app)
                .liveStores(live))
        window.isHidden = false
        defer { window.isHidden = true }

        func expect(_ there: Set<VoiceOverTree.Part>, _ when: String) async throws {
            var found: Set<VoiceOverTree.Part> = []
            for _ in 0 ..< 40 where found != there || found.isEmpty {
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
        let window =
            UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first)), now = AppClock.now
        let list = ["a", "b"].map { Suggestion(
            id: "trip:\($0)",
            kind: .trip,
            name: "Town \($0)",
            why: .sight(kind: "town"),
            at: SportPoint(7.44, 46.95),
            km: 12,
            travel: .takes(minutes: 40, arrival: now, by: .train)
        ) }
        let cover = ExploreCover(
            list: list,
            picks: [:],
            opening: nil,
            data: ExploreData(),
            lack: nil,
            size: CGSize(width: 390, height: 640),
            clock: 60,
            foot: 0,
            softEnd: 100,
            isShown: false,
            looksAt: { _ in }
        ) { _ in }
        window
            .rootViewController = UIHostingController(rootView: cover.environment(AppModel())
                .environment(SearchStore()))
        window.isHidden = false
        defer { window.isHidden = true }
        var read: [[String]] = []
        for _ in 0 ..< 250 where read.count < 2 {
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
        let window =
            UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first))
        app.page = .map
        window
            .rootViewController = UIHostingController(rootView: RootView().environment(app).environment(app.settings)
                .environment(app.location)
                .environment(search).environment(app.journeys).outdoorStores(app).addonStores(app).liveStores(live))
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(700))
        app.open(.place(AppPlace(
            name: "Zytglogge",
            coordinate: .init(latitude: 46.9480, longitude: 7.4478),
            kind: .pin
        )))

        // (the tall one has "Share" too)
        func expect(_ there: [String], of words: Set<String>, at detent: PresentationDetent) async throws {
            app.detent = detent
            var found: [String] = []
            for _ in 0 ..< 40 where found != there {
                try await Task.sleep(for: .milliseconds(100))
                found = VoiceOverTree.labels(in: window).filter(words.contains).sorted()
            }
            XCTAssertEqual(found, there, "\(detent)")
        }
        for (detent, there) in [
            (PresentationDetent.half, ["Close", "Directions", "Share"]),
            (.peek, ["Close", "Directions"]),
            (.half, ["Close", "Directions", "Share"])
        ] {
            try await expect(there, of: ["Close", "Directions", "Share"], at: detent)
        }

        // a vehicle that is followed: a way out at every height
        app.paths[.map] = [.vehicle("1|2")]
        for detent in [PresentationDetent.half, .peek, .large] { try await expect(
            ["Follow", "Stop following"],
            of: ["Follow", "Stop following", "Close", "Back"],
            at: detent
        ) }
    }

    /// Name, badge and buttons of a card at its lowest: in the middle of the sheet as the system draws it, which is the glass, with small and large text.
    func testASmallCardStandsInTheMiddleOfItsGlass() async throws {
        VoiceOverTree.read(true)
        defer { VoiceOverTree.read(false) }
        let app = AppModel(kante: KanteClient(baseURL: nil)), live = LiveServices(app: app), search = SearchStore()
        let window =
            UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first))
        app.page = .map
        window
            .rootViewController = UIHostingController(rootView: RootView().environment(app).environment(app.settings)
                .environment(app.location)
                .environment(search).environment(app.journeys).outdoorStores(app).addonStores(app).liveStores(live))
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(700))
        app.detent = .peek
        for size in [UIContentSizeCategory.large, .accessibilityLarge] {
            window.traitOverrides.preferredContentSizeCategory = size
            for route in [
                SheetRoute.place(AppPlace(
                    name: "Zytglogge",
                    coordinate: .init(latitude: 46.9480, longitude: 7.4478),
                    kind: .pin
                )),
                .vehicle("1|2")
            ] {
                app.paths[.map] = [route]
                var off = CGFloat.infinity, glass = CGRect.null
                for _ in 0 ..< 50 where abs(off) > 1 {
                    try await Task.sleep(for: .milliseconds(100))
                    guard let sheet = window.rootViewController?.presentedViewController?.view,
                          let close = VoiceOverTree.frame(
                              of: ["Close", "Stop following"],
                              in: window
                          ) else { continue }
                    glass = sheet.convert(sheet.bounds, to: nil)
                    off = close.midY - glass.midY
                }
                XCTAssertLessThanOrEqual(abs(off), 1, "\(size.rawValue), \(route): the glass is at \(glass)")
                XCTAssertTrue((60 ... 170).contains(glass.height), "it is the lowest height: \(glass)")
            }
        }
    }
}

/// The elements VoiceOver goes through.
enum VoiceOverTree {
    enum Part: CaseIterable { case now, map, explore, opened, menu, search }

    static func parts(in window: UIWindow) -> Set<Part> {
        let all = elements(of: window)
        func has(_ label: String,
                 _ trait: UIAccessibilityTraits = []) -> Bool
        {
            all
                .contains { $0.accessibilityLabel == label && $0.accessibilityTraits.isSuperset(of: trait) }
        }
        return Set(Part.allCases.filter {
            switch $0 {
            case .now: has("Now", .header)
            case .map: has("Map", .adjustable)
            case .explore: has("Explore", .header)
            case .opened: has("Add-ons", .header)
            case .menu: has("New trip")
            case .search: has("Close the search")
            }
        })
    }

    /// All of them, and where they are.
    static func frames(in window: UIWindow) -> [(name: String, frame: CGRect)] {
        elements(of: window).compactMap { e in
            e.accessibilityLabel.map { (
                $0,
                e.accessibilityFrame
            ) }
        }
    }
    static func labels(in window: UIWindow) -> [String] {
        elements(of: window).compactMap(\.accessibilityLabel)
    }
    /// Each with its value, in the order they are read.
    static func values(in window: UIWindow) -> [[String]] {
        elements(of: window).compactMap { e in
            e.accessibilityLabel.map { [
                $0,
                e.accessibilityValue ?? ""
            ] }
        }
    }
    /// Where the first of that name is (in the window, which fills the screen).
    static func frame(of names: Set<String>,
                      in window: UIWindow) -> CGRect?
    {
        elements(of: window)
            .first { $0.accessibilityLabel.map(names.contains) == true }?.accessibilityFrame
    }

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
