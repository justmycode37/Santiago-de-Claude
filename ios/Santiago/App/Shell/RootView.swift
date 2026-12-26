import SwiftUI

/// The app's frame (docs/layout.md): the three pages, each alive while another is on show, and over them what is always there: the two
/// lines of the side menu, the strip and the tabs. The search lies over the page, the menu over everything.
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(Addons.self) private var addons
    @Environment(PlacesStore.self) private var places
    @Environment(LiveVehiclesStore.self) private var live

    private nonisolated struct RootSafe: Equatable, Sendable { var top: CGFloat, leading: CGFloat, bottom: CGFloat, trailing: CGFloat }
    private var sheetIsUp: Bool { app.sheetIsUp(search) }

    /// Off-screen pages mount lazily on first visit (or sliced early behind Now for the map) and stay alive once mounted (docs/layout.md).
    @State private var mapMounted = false
    @State private var exploreMounted = false
    @State private var rootSafe = RootSafe(top: 0, leading: 0, bottom: 0, trailing: 0)

    private var wantsMap: Bool {
        app.page == .map || !app.mapPath.isEmpty || search.list != nil || search.pickingOnMap != nil
    }
    private var wantsExplore: Bool {
        app.page == .explore || !app.paths[.explore].isEmpty
    }

    private func prewarmStyle() -> MapStyle {
        let dark: Bool = switch app.settings.settings.appearance {
        case "dark": true
        case "light": false
        default: UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.traitCollection.userInterfaceStyle == .dark
        }
        return MapStyle(MapTheme(dark: dark, satellite: app.map.style == .satellite, textScale: 1))
    }

    private func syncPreMountInsets(_ safe: RootSafe) {
        guard !mapMounted, safe.top > 0 || safe.bottom > 0 || app.stripHeight > 0 else { return }
        let foot = ShellSize.tabs + ShellSize.gap + app.stripHeight
        app.map.insets = UIEdgeInsets(top: max(safe.top, app.topCard > 0 ? app.topCard + 8 : 0),
                                      left: safe.leading, bottom: foot + 16, right: safe.trailing)
    }

    var body: some View {
        let _ = StartBench.mark("root_body_first")
        rootContent
            .modifier(MapSheetHost(isWanted: sheetIsUp))
            .stationsAhead(app)
            .outdoorNotices()
            .onAppear(perform: handleAppear)
            .onChange(of: wantsMap) { _, on in
                if on {
                    app.map.promoteForTap()
                    if !mapMounted {
                        app.map.prepareInSlices = true
                        mapMounted = true
                    }
                }
            }
            .onChange(of: wantsExplore) { _, on in if on, !exploreMounted { exploreMounted = true } }
            .onChange(of: app.page != .map, initial: true) { _, away in if !mapMounted { app.map.away = away ? .page : .no } }
            .onChange(of: app.locationNeeds, initial: true) { _, needs in app.location.want(needs, for: "app") }
            .onChange(of: app.location.isAuthorized) { _, may in
                if !may, app.location.location == nil { app.map.forgetPlace(); NearbyKept.forget() }
            }
            .onChange(of: app.searching) { _, on in if on { search.warmSearch() } }
            .onChange(of: app.settings.settings.map3d) { _, on in app.map.in3D = on && MapModel.has3D }
            .task { await runStartupPrewarm() }
            #if DEBUG || SANTIAGO_START_BENCH
            .background { if StartBench.isEnabled { StartBenchHost() } }
            #endif
            // (VoiceOver stays on the tab that was chosen, and leaves what went with the other page)
            .onChange(of: app.page) { _, _ in Task { AccessibilityNotification.LayoutChanged().post() } }
            .onReceive(NotificationCenter.default.publisher(for: AppClock.changed)) { _ in app.clockChanged() }
            .onChange(of: search.hasLeftPick) { _, left in if left { search.dropPick() } }
            .onChange(of: AppText.bundle) { _, _ in search.languageChanged(); app.journeys.languageChanged() }
            .journeyLinks()
            .outsideRoot()
    }

    private var rootContent: some View {
        ZStack(alignment: .bottom) {
            // (what is typed in is the strip's field, or one of an opened page: then the page ends at the keyboard, which covers strip and tabs)
            pages.ignoresSafeArea(app.searching || app.page == .map || app.path.isEmpty ? .keyboard : [])
            if app.searching { SearchPageView().transition(.opacity).zIndex(1) }
            ShellFoot(isAway: sheetIsUp)
                .modifier(OnPhoto())
                .frame(maxHeight: .infinity, alignment: .bottom)
                .ignoresSafeArea(app.searching ? [] : .all, edges: .bottom) // (from the edge of the screen: right from the first frame on every iPhone)
                .zIndex(2)
        }
        .overlay(alignment: .top) { if !app.searching { ShellTop(sheetIsUp: sheetIsUp).modifier(OnPhoto(isTop: true)).ignoresSafeArea(.keyboard) } }
        .animation(.smooth(duration: 0.32), value: app.searching)
        .animation(.smooth(duration: 0.28), value: sheetIsUp)
        .modifier(ShellNotices(isOn: !sheetIsUp))
        .background { PageClock() }
        .modifier(UnderMenu(menu: app.menu))
        .overlay { SideMenu(menu: app.menu) }
        .gesture(MenuSwipe(menu: app.menu, isAllowed: letsMenuIn))
        .onGeometryChange(for: RootSafe.self) {
            RootSafe(top: $0.safeAreaInsets.top, leading: $0.safeAreaInsets.leading, bottom: $0.safeAreaInsets.bottom, trailing: $0.safeAreaInsets.trailing)
        } action: { safe in // (more is the keyboard)
            rootSafe = safe
            if safe.bottom < 60 { app.footInset = safe.bottom }
            if app.hasKeyboard != (safe.bottom >= 60) { app.hasKeyboard = safe.bottom >= 60 }
            syncPreMountInsets(safe)
        }
        .onChange(of: app.stripHeight) { _, _ in syncPreMountInsets(rootSafe) }
        .onChange(of: app.topCard) { _, _ in syncPreMountInsets(rootSafe) }
    }

    /// Startup prewarms run during foreground launch (`.inactive`) and `.active`, never during `.background` wakes.
    static func mayRunStartupPrewarm(state: UIApplication.State = UIApplication.shared.applicationState) -> Bool {
        state != .background
    }

    private func handleAppear() {
        StartBench.span("root_on_appear") {
            search.attach(app)
            search.use(places)
            search.openLine = { [live, app] line in
                live.show(line: line)
                app.open(.line)
            }
            search.hasEvents = { [addons] in addons.isEnabled(.events) }
            app.journeys.isCovered = { [weak app, weak search] in search.map { app?.hasCover($0) ?? false } ?? false }
            app.started()
            let style = prewarmStyle()
            MapStyle.preload(style)
            MapSnapshot.preload(style: style)
            let p = ProcessInfo.processInfo
            let isSparing = p.isLowPowerModeEnabled || p.thermalState == .serious || p.thermalState == .critical
            if app.map.in3D,
               app.map.usesMap || app.map.wantsBackgroundMount,
               Self.mayRunStartupPrewarm(),
               !isSparing {
                WorldGPU.prewarm()
            }
            if wantsMap {
                app.map.prepareInSlices = true
                mapMounted = true
            }
            if wantsExplore { exploreMounted = true }
        }
    }

    private func runStartupPrewarm() async {
        #if DEBUG
        let worldBehindScene = ["world-open", "world-open-moving", "world-behind", "world-quiet"].contains(DebugScene.requested?.name ?? "")
        if worldBehindScene {
            try? await Task.sleep(for: .milliseconds(100))
            if !Task.isCancelled { mapMounted = true }
            return
        }
        #endif
        let cold = MapWarmUp.isColdDue
        // On a cold start (empty Metal shader cache), start MapLibre's off-main shader prewarm right after frame 1
        // and mount the map immediately in slices so taps at +1/+2 s never wait behind a 250 ms delay.
        if cold {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(16))
        } else {
            try? await Task.sleep(for: .milliseconds(40))
        }
        guard !Task.isCancelled else { return }
        if cold, !wantsMap,
           app.map.usesMap || app.map.wantsBackgroundMount,
           Self.mayRunStartupPrewarm() {
            let pitch = app.map.in3D ? MapTilt().pitch(at: app.map.start.zoom) : 0
            MapWarmUp.startColdPrewarm(pitch: pitch)
        }
        // Mount the Map early in small slices (right after frame 1 on cold start; ~+250 ms on warm start),
        // waiting briefly if the user is actively dragging/scrolling Now.
        if !mapMounted {
            // (without the preparation, in Low Power Mode or heat, MapLibre makes its programs on the main thread: then Now stands first)
            await waitForEarlyMapSlice(immediate: cold && MapWarmUp.isPrewarming)
            if !Task.isCancelled, !mapMounted, app.map.usesMap || app.map.wantsBackgroundMount {
                app.map.prepareInSlices = true
                mapMounted = true
            }
        }
        await waitUntilQuiet()
        guard !Task.isCancelled else { return }
        Task { await ExploreGallery.shared.load() }
    }

    /// (on the map a finger moves the map, and on a page that was opened it goes back)
    private var letsMenuIn: Bool { app.page != .map && app.path.isEmpty && !app.searching && !app.askingLocation }

    /// Waits for Now to stand and take taps (~250 ms on warm start, immediate on cold start), then waits if the user is actively dragging/scrolling.
    private func waitForEarlyMapSlice(immediate: Bool) async {
        if !immediate {
            try? await Task.sleep(for: .milliseconds(210))
        }
        for _ in 0..<80 {
            guard !Task.isCancelled, !mapMounted else { return }
            let isQuiet = RunLoop.main.currentMode == .default && Self.mayRunStartupPrewarm() && !app.menu.isOpen && !app.searching
            if isQuiet { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Waits past the 3 s launch window and then until the main run loop has been out of UI tracking/scrolling and
    /// menus/search are closed for 600 ms continuously, so low-priority background work never hitches under a user's finger.
    private func waitUntilQuiet() async {
        try? await Task.sleep(for: .milliseconds(3400))
        var calmTicks = 0
        for _ in 0..<120 {
            guard !Task.isCancelled else { return }
            let isDefaultMode = RunLoop.main.currentMode == .default
            let isQuiet = isDefaultMode && UIApplication.shared.applicationState == .active && !app.menu.isOpen && !app.searching
            calmTicks = isQuiet ? calmTicks + 1 : 0
            if calmTicks >= 4 { return }
            try? await Task.sleep(for: .milliseconds(150))
        }
    }

    private var pages: some View {
        ZStack {
            if mapMounted || wantsMap {
                page(.map) { MapPage() }
                // Solid backing between the composited map and Now/Explore so nothing of the map can shine through
                // Now, its glass, the side menu, or Now <-> Explore crossfades while the map finishes its first picture.
                Palette.sheet.ignoresSafeArea()
                    .opacity(app.page == .map ? 0 : 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .animation(.easeOut(duration: 0.16), value: app.page == .map)
                    .zIndex(0.5)
            }
            page(.now) { PageStack(page: .now) { NowPage() } }
            if exploreMounted || wantsExplore {
                page(.explore) { PageStack(page: .explore) { ExplorePage() } }.modifier(PhotosOfExplore())
            }
        }
    }

    private func page(_ p: AppPage, @ViewBuilder content: () -> some View) -> some View {
        let isShown = app.page == p
        // Keep the map composited while it actively draws behind another page so Core Animation consumes its
        // CAMetalLayer drawables (opacity 0 starves nextDrawable into a 1 s timeout); drop back to 0 once asleep.
        let keepComposited = p == .map && !isShown && app.map.isDrawingBehind
        return content()
            .opacity(isShown || keepComposited ? 1 : 0)
            .allowsHitTesting(isShown && !app.searching)
            .accessibilityElement(children: .contain) // (one thing to hide, whatever the page is made of)
            .accessibilityHidden(app.isBehind(p)) // (and within the page: PageBehind, MapCanvasView)
            .animation(.easeOut(duration: 0.16), value: isShown)
            .zIndex(isShown ? 1 : 0) // (what is tapped or read at a point is the front page's, whatever lies behind)
    }
}

/// When Explore's photos are made and loaded, and when they have to go (`PhotoStage`, `PhotoShelf`).
private struct PhotosOfExplore: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scene
    private let gallery = ExploreGallery.shared

    func body(content: Content) -> some View {
        content
            .onChange(of: app.page == .explore && scene != .background, initial: true) { gallery.turn(inFront: $1) }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in gallery.memoryIsShort() }
            .onChange(of: app.journeys.takesPhotos) { if $1 { gallery.retry() } }
    }
}

/// Whether the clock is white. (Of its own: as one scrolls through the photos of Explore it changes, and the frame need not be made anew.)
private struct PageClock: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var isOpaque

    /// (what lies over the page has the clock on its own ground; a sheet pulled all the way up dims the page and leaves the clock on it)
    var body: some View { WhiteClock(isOn: scheme == .light && app.isTopDark(isSolid: contrast == .increased || isOpaque) && !app.hasCover(search)) }
}

extension AppModel {
    /// The sheet over the map is there only while something is in it.
    func sheetIsUp(_ search: SearchStore) -> Bool {
        page == .map && !searching && (!mapPath.isEmpty || search.list != nil || search.pickingOnMap != nil)
    }

    /// The strip stands over the tabs. (A page that was opened has its own content there; the trip under way is on every one.)
    func showsStrip(isUnderWay: Bool) -> Bool { searching || path.isEmpty || isUnderWay }
}

/// How large the things are that are always there, in points from the foot of the screen up.
enum ShellSize {
    static let bar: CGFloat = 56, gap: CGFloat = 10, side: CGFloat = 16
    /// Under the tabs, over the edge of the screen (within what the system keeps for its line).
    static let foot: CGFloat = 24
    /// Up to the top of the tabs.
    static let tabs = foot + bar
}

/// The strip and the tabs. While the search is open only the strip is left: it is the field then, and stands on the keyboard.
struct ShellFoot: View {
    /// The sheet over the map has the foot of the screen.
    let isAway: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(TrackingStore.self) private var tracking

    private var showsStrip: Bool { app.showsStrip(isUnderWay: tracking.isTracking) }

    var body: some View {
        VStack(spacing: ShellSize.gap) {
            if showsStrip {
                Strip(isAway: isAway)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { app.stripHeight = $0 }
                    .transition(still ? .opacity : .opacity.combined(with: .offset(y: 24)))
            }
            if !app.searching { PageTabs().transition(.opacity) }
        }
        .padding(.horizontal, ShellSize.side)
        .padding(.bottom, app.searching ? 10 : ShellSize.foot)
        .frame(maxWidth: .infinity)
        .animation(.smooth(duration: 0.28), value: showsStrip)
        .opacity(isAway || app.askingLocation ? 0 : 1)
        .offset(y: isAway && !still ? 40 : 0)
        .allowsHitTesting(!isAway && !app.askingLocation)
        .accessibilityHidden(isAway || app.askingLocation)
    }
}

/// The top of the screen: the two lines, on the map also what stands over it, and the first question of a new installation.
struct ShellTop: View {
    let sheetIsUp: Bool
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 8) {
            if !app.askingLocation {
                HStack(alignment: .top, spacing: 10) {
                    if !sheetIsUp, app.page == .map || app.path.isEmpty {
                        MenuButton()
                    }
                    if app.page == .map { MapTopBar() } else {
                        Spacer(minLength: 0)
                        if app.page == .now, app.path.isEmpty { LocateButton() }
                    }
                }
            }
            // (on the map they stand under the trip's bar, MapTopBar, and on a page that was opened over its own bar, PageStack)
            if app.page != .map, app.path.isEmpty { TripQuestions() }
            SimulatedTime()
            LocationCard()
        }
        .padding(.horizontal, ShellSize.side)
        .padding(.top, 6)
    }
}

/// The two lines that open the side menu.
private struct MenuButton: View {
    @Environment(AppModel.self) private var app
    @AccessibilityFocusState private var isFocused: Bool

    var body: some View {
        Button { app.menu.open() } label: {
            VStack(alignment: .leading, spacing: 6) {
                Capsule().frame(width: 18, height: 2)
                Capsule().frame(width: 12, height: 2)
            }
            .foregroundStyle(Palette.ink)
            .frame(width: RoundGlassButton.size, height: RoundGlassButton.size)
            .contentShape(Circle())
            .glassEffect(.regular.interactive(), in: .circle)
        }
        .buttonStyle(.feltPlain)
        .accessibilityLabel("Menu")
        .accessibilityFocused($isFocused)
        .onChange(of: app.menu.isOpen) { _, isOpen in if !isOpen { Task { isFocused = true } } } // (once the page is there for VoiceOver again)
    }
}

/// What the search, the journeys and the slopes say for a moment, over the strip.
private struct ShellNotices: ViewModifier {
    let isOn: Bool
    @Environment(AppModel.self) private var app
    @Environment(TrackingStore.self) private var tracking
    @Environment(SearchStore.self) private var search
    @Environment(Addons.self) private var addons

    /// Trips are kept (as `FareStore.keeping`): switched off in the settings, or with its add-on.
    private var keepsTrips: Bool { addons.isEnabled(.fares) && app.settings.settings.fareTracking }

    func body(content: Content) -> some View {
        let strip = app.showsStrip(isUnderWay: tracking.isTracking) ? app.stripHeight : 0
        let foot = app.searching ? strip + 16 : ShellSize.tabs + ShellSize.gap + strip + 10 - app.footInset
        content
            .notices(isOn: isOn, foot: foot)
            .onChange(of: keepsTrips) { _, on in if !on { search.closeNotice() } } // (the "Undo" of a removed trip would bring nothing back)
    }
}
