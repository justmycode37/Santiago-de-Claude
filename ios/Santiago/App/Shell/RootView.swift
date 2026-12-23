import SwiftUI

/// The app's frame (docs/layout.md): the three pages, each alive while another is on show, and over them what is always there: the two
/// lines of the side menu, the strip and the tabs. The search lies over the page, the menu over everything.
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(Addons.self) private var addons
    /// How much of the screen is below the safe area.
    @State private var foot: CGFloat = 34

    private var sheetIsUp: Bool { app.sheetIsUp(search) }

    var body: some View {
        ZStack(alignment: .bottom) {
            pages.ignoresSafeArea(.keyboard)
            if app.searching { SearchPageView().transition(.opacity).zIndex(1) }
            ShellFoot(foot: foot, isAway: sheetIsUp).zIndex(2)
        }
        .overlay(alignment: .top) { if !app.searching { ShellTop(sheetIsUp: sheetIsUp).ignoresSafeArea(.keyboard) } }
        .animation(.smooth(duration: 0.32), value: app.searching)
        .animation(.smooth(duration: 0.28), value: sheetIsUp)
        .modifier(ShellNotices(isOn: !sheetIsUp))
        .modifier(MenuBlur(menu: app.menu))
        .overlay { SideMenu(menu: app.menu) }
        .gesture(MenuSwipe(menu: app.menu, isAllowed: letsMenuIn))
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { if $0 < 60 { foot = $0 } } // (more is the keyboard)
        .modifier(MapSheetHost(isWanted: sheetIsUp))
        .stationsAhead(app)
        .outdoorNotices()
        .onAppear {
            search.attach(app)
            search.hasEvents = { [addons] in addons.isEnabled(.events) }
            app.started()
        }
        .onReceive(NotificationCenter.default.publisher(for: AppClock.changed)) { _ in app.clockChanged() }
        .onChange(of: AppText.bundle) { _, _ in search.languageChanged() }
        .journeyLinks()
    }

    /// (on the map a finger moves the map, and on a page that was opened it goes back)
    private var letsMenuIn: Bool { app.page != .map && app.path.isEmpty && !app.searching && !app.askingLocation }

    private var pages: some View {
        ZStack {
            page(.map) { MapPage() }
            page(.now) { PageStack(page: .now) { NowPage() } }
            page(.explore) { PageStack(page: .explore) { ExplorePage() } }
        }
    }

    private func page(_ p: AppPage, @ViewBuilder content: () -> some View) -> some View {
        let isShown = app.page == p
        return content()
            .opacity(isShown ? 1 : 0)
            .allowsHitTesting(isShown && !app.searching)
            .accessibilityHidden(!isShown || app.searching)
            .animation(.easeOut(duration: 0.16), value: isShown)
    }
}

extension AppModel {
    /// The sheet over the map is there only while something is in it.
    func sheetIsUp(_ search: SearchStore) -> Bool {
        page == .map && !searching && (!mapPath.isEmpty || search.list != nil || search.pickingOnMap != nil)
    }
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
    let foot: CGFloat
    /// The sheet over the map has the foot of the screen.
    let isAway: Bool
    @Environment(AppModel.self) private var app
    @Environment(TrackingStore.self) private var tracking

    /// (a page that was opened has its own content there; the trip under way is on every one)
    private var showsStrip: Bool { app.searching || app.path.isEmpty || tracking.isTracking }

    var body: some View {
        VStack(spacing: ShellSize.gap) {
            if showsStrip {
                Strip()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { app.stripHeight = $0 }
                    .transition(.opacity.combined(with: .offset(y: 24)))
            }
            if !app.searching { PageTabs().transition(.opacity) }
        }
        .padding(.horizontal, ShellSize.side)
        .padding(.bottom, app.searching ? 10 : max(ShellSize.foot, 8) - foot)
        .frame(maxWidth: .infinity)
        .background(alignment: .bottom) {
            if app.searching {
                FootFade(height: app.stripHeight + 44, plain: 14).padding(.horizontal, -ShellSize.side)
            } else {
                FootFade(height: ShellSize.tabs + ShellSize.gap + (showsStrip ? app.stripHeight + 56 : 40), plain: ShellSize.tabs + 4, isOnMap: app.page == .map)
                    .padding(.horizontal, -ShellSize.side)
                    .padding(.bottom, -foot) // (down to the edge of the screen)
            }
        }
        .animation(.smooth(duration: 0.28), value: showsStrip)
        .opacity(isAway || app.askingLocation ? 0 : 1)
        .offset(y: isAway ? 40 : 0)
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
        .buttonStyle(.plain)
        .accessibilityLabel("Menu")
    }
}

/// What the search, the journeys and the slopes say for a moment, over the strip.
private struct ShellNotices: ViewModifier {
    let isOn: Bool
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        let foot = app.searching ? app.stripHeight + 16 : ShellSize.tabs + ShellSize.gap + (app.path.isEmpty ? app.stripHeight : 0) - 24
        content.searchNotices(isOn: isOn, foot: foot).journeyNotices(isOn: isOn, foot: foot)
    }
}
