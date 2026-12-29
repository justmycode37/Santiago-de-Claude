import SwiftUI

/// The app's frame (docs/layout.md): the three pages, each alive while another is on show once it has been made (`MadeAhead`), and over them what is always there: the two
/// lines of the side menu, the strip and the tabs. The search lies over the page, the menu over everything.
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(Addons.self) private var addons
    @Environment(PlacesStore.self) private var places
    @Environment(LiveVehiclesStore.self) private var live
    @State private var hasMap = false
    @State private var hasExplore = false

    private var sheetIsUp: Bool { app.sheetIsUp(search) }
    /// (also from outside: a link, a widget, a notification)
    private var wantsMap: Bool {
        app.page == .map || !app.mapPath.isEmpty || search.list != nil || search.pickingOnMap != nil
    }
    private var wantsExplore: Bool { app.page == .explore || !app.paths[.explore].isEmpty }

    var body: some View {
        ZStack(alignment: .bottom) {
            // (what is typed in is the strip's field, or one of an opened page: then the page ends at the keyboard, which covers strip and tabs)
            pages.ignoresSafeArea(app.searching || app.page == .map || app.path.isEmpty ? .keyboard : [])
            if app.searching { SearchPageView().transition(.opacity).zIndex(1) }
            ShellFoot(isAway: sheetIsUp)
                .modifier(OnPhoto())
                .frame(maxHeight: .infinity, alignment: .bottom)
                .ignoresSafeArea(app.searching ? [] : .all,
                                 edges: .bottom) // (from the edge of the screen: right from the first frame on every iPhone)
                .zIndex(2)
        }
        .overlay(alignment: .top) {
            if !app
                .searching { ShellTop(sheetIsUp: sheetIsUp).modifier(OnPhoto(isTop: true)).ignoresSafeArea(.keyboard) }
        }
        .animation(.smooth(duration: 0.32), value: app.searching)
        .animation(.smooth(duration: 0.28), value: sheetIsUp)
        .modifier(ShellNotices(isOn: !sheetIsUp))
        .background { PageClock() }
        .modifier(UnderMenu(menu: app.menu))
        .overlay { SideMenu(menu: app.menu) }
        .gesture(MenuSwipe(menu: app.menu, isAllowed: letsMenuIn))
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { // (more is the keyboard)
            if $0 < 60 { app.footInset = $0 }
            if app.hasKeyboard != ($0 >= 60) { app.hasKeyboard = $0 >= 60 }
        }
        .modifier(MapSheetHost(isWanted: sheetIsUp))
        .modifier(MadeAhead(hasMap: $hasMap, hasExplore: $hasExplore))
        .background { MapTraveller() }
        .stationsAhead(app)
        .outdoorNotices()
        .onAppear {
            search.attach(app)
            search.use(places)
            search.openLine = { [live, app] line in
                live.show(line: line)
                app.open(.line)
            }
            app.map.isMadeInSteps = true // (what is asked for in the first frame is there by now)
            search.hasEvents = { [addons] in addons.isEnabled(.events) }
            app.journeys.isCovered = { [weak app, weak search] in search.map { app?.hasCover($0) ?? false } ?? false }
            // (Siri and Shortcuts only leave what they want done)
            app.started(isOpenedFor: AppRouter.shared.wasOpenedFor || AppRouter.shared.waiting != nil)
        }
        .onChange(of: places.setState) { search.placesCame() }
        .onChange(of: wantsMap, initial: true) { _, on in if on { hasMap = true } }
        .onChange(of: wantsExplore, initial: true) { _, on in if on { hasExplore = true } }
        // (VoiceOver stays on the tab that was chosen, and leaves what went with the other page)
        .onChange(of: app.page) { _, _ in Task { AccessibilityNotification.LayoutChanged().post() } }
        .onReceive(NotificationCenter.default.publisher(for: AppClock.changed)) { _ in app.clockChanged() }
        .onChange(of: search.hasLeftPick) { _, left in if left { search.dropPick() } }
        .onChange(of: AppText.bundle) { _, _ in search.languageChanged(); app.journeys.languageChanged() }
        .journeyLinks()
        .outsideRoot()
    }

    /// (on the map a finger moves the map, and on a page that was opened it goes back)
    private var letsMenuIn: Bool { app.page != .map && app.path.isEmpty && !app.searching && !app.askingLocation }

    private var pages: some View {
        ZStack {
            if hasMap || wantsMap {
                page(.map) { MapPage() }
                // (over the map that is still drawn behind another page: nothing of it is seen while the pages change)
                Palette.sheet.ignoresSafeArea()
                    .opacity(app.page == .map ? 0 : 1)
                    .animation(.easeOut(duration: 0.16), value: app.page == .map)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .zIndex(0.5)
            }
            page(.now) { PageStack(page: .now) { NowPage() } }
            if hasExplore ||
                wantsExplore
            {
                page(.explore) { PageStack(page: .explore) { ExplorePage() } }.modifier(PhotosOfExplore())
            }
        }
    }

    private func page(_ p: AppPage, @ViewBuilder content: () -> some View) -> some View {
        let isShown = app.page == p
        return content()
            .modifier(PageOpacity(isShown: isShown, isMap: p == .map))
            .allowsHitTesting(isShown && !app.searching)
            .accessibilityElement(children: .contain) // (one thing to hide, whatever the page is made of)
            .accessibilityHidden(app.isBehind(p)) // (and within the page: PageBehind, MapCanvasView)
            .animation(.easeOut(duration: 0.16), value: isShown)
            // (what is tapped or read at a point is the front page's, whatever lies behind; the map is always under the others: a page that goes fades away over it)
            .zIndex(p == .map ? 0 : isShown ? 1 : 0.75)
    }
}

/// The app's first picture is Now's alone. What comes after it has its own turn: the map behind Now, and once nobody touches the phone Explore. Who opens one of them
/// before has it made then. (Of its own: the shell is not laid out anew as the app comes and goes.)
private struct MadeAhead: ViewModifier {
    @Binding var hasMap: Bool
    @Binding var hasExplore: Bool
    @Environment(AppModel.self) private var app
    @Environment(LiveVehiclesStore.self) private var live
    @Environment(\.scenePhase) private var scene

    /// (the tour has the phone for its film, and in the background nobody opens a page)
    private var may: Bool { !app.isTouring && scene != .background }

    func body(content: Content) -> some View {
        content
            .task(id: may) { if may { await make() } }
            // (what a followed trip and a journey's pages know from the map, whether there is one or not)
            .task {
                let stops = app.stops as? StopStore
                async let index = stops?.load()
                async let tunnels = RailTunnels.load()
                await live.know(index, tunnels)
            }
    }

    private func make() async {
        guard (try? await Task.sleep(for: .milliseconds(40))) != nil else { return }
        // (in Low Power Mode, or on a hot phone, the page has the start for itself a little longer)
        if !hasMap, MapModel.isSparing { await calm(15) }
        if !hasMap, !Task.isCancelled {
            let map = app.map, zoom = map.start.zoom
            // (its programs come first, on a thread of their own: Now needs none of this one for them)
            if !MapWarmUp.prepare(
                map.style == .satellite ? .satellite : .light,
                zoom: zoom,
                pitch: map.in3D ? MapTilt().pitch(at: zoom) : 0
            ) { await calm(2) }
            guard !Task.isCancelled else { return }
            hasMap = true
        }
        guard !hasExplore, (try? await Task.sleep(for: .seconds(3))) != nil else { return }
        await calm(6)
        if !Task.isCancelled { hasExplore = true }
    }

    /// Goes on once nobody has dragged a page, typed or had the menu open for so many tenths of a second, after 12 s at the latest.
    private func calm(_ tenths: Int) async {
        var n = 0
        for _ in 0 ..< 120 where n < tenths {
            guard (try? await Task.sleep(for: .milliseconds(100))) != nil else { return }
            n = RunLoop.main.currentMode == .tracking || app.menu.isOpen || app.searching ? 0 : n + 1
        }
    }
}

/// The page in front is seen, and so is the map while it still draws behind another one. iOS takes no pictures from a layer that is not in the
/// screen's picture: after the third MapLibre would wait on the main thread for one to come back, a whole second until it gives up.
/// (a view of its own: the shell is not laid out anew when the map is done)
private struct PageOpacity: ViewModifier {
    @Environment(AppModel.self) private var app
    let isShown: Bool, isMap: Bool

    func body(content: Content) -> some View {
        content.opacity(isShown || isMap && app.map.isDrawnBehind ? 1 : 0)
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
            .onReceive(NotificationCenter.default
                .publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in gallery.memoryIsShort() }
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
    var body: some View {
        WhiteClock(isOn: scheme == .light && app.isTopDark(isSolid: contrast == .increased || isOpaque) && !app
            .hasCover(search))
    }
}

extension AppModel {
    /// The sheet over the map is there only while something is in it.
    func sheetIsUp(_ search: SearchStore) -> Bool {
        page == .map && !searching && (!mapPath.isEmpty || search.list != nil || search.pickingOnMap != nil)
    }

    /// The strip stands over the tabs. (A page that was opened has its own content there; the trip under way is on every one.)
    func showsStrip(isUnderWay: Bool) -> Bool {
        searching || path.isEmpty || isUnderWay
    }
}

/// How large the things are that are always there, in points from the foot of the screen up.
enum ShellSize {
    static let bar: CGFloat = 56, gap: CGFloat = 10, side: CGFloat = 16
    /// Between the search's field and the keyboard.
    static let field: CGFloat = 10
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
            if !app
                .searching { PageTabs(page: app.page, isOnPhoto: app.isOnPhoto) { app.show($0) }.transition(.opacity) }
        }
        .padding(.horizontal, ShellSize.side)
        .padding(.bottom, app.searching ? ShellSize.field : ShellSize.foot)
        .frame(maxWidth: .infinity)
        .animation(.smooth(duration: 0.28), value: showsStrip)
        .opacity(isAway || app.askingLocation || app.isTouring ? 0 : 1)
        .offset(y: isAway && !still ? 40 : 0)
        .allowsHitTesting(!isAway && !app.askingLocation && !app.isTouring)
        .accessibilityHidden(isAway || app.askingLocation)
    }
}

/// The top of the screen: the two lines, on the map also what stands over it, and the first question of a new installation.
struct ShellTop: View {
    let sheetIsUp: Bool
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 8) {
            if !app.askingLocation, !app.isTouring {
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
            RideRecordingChip()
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
            .contrastEdge(Circle())
            .glassEffect(.regular.interactive(), in: .circle)
        }
        .buttonStyle(.feltPlain)
        .accessibilityLabel("Menu")
        .accessibilityFocused($isFocused)
        .onChange(of: app.menu.isOpen) { _, isOpen in
            if !isOpen { Task { isFocused = true } }
        } // (once the page is there for VoiceOver again)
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
            .onChange(of: keepsTrips) { _, on in
                if !on { search.closeNotice() }
            } // (the "Undo" of a removed trip would bring nothing back)
    }
}
