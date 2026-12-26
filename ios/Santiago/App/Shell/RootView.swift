import SwiftUI

/// The app's frame, as the web's (docs/layout.md): one map that is always there, over it the round buttons, the sheet, the search bar or the
/// trip's card and the menu; what is said for a moment; pages and Settings over everything.
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(Addons.self) private var addons
    @Environment(TrackingStore.self) private var tracking
    @Environment(\.colorScheme) private var scheme

    /// VoiceOver finds only what lies on top.
    private var isUnderPage: Bool { app.hasPage || app.showSettings }

    var body: some View {
        ZStack {
            ZStack {
                MapPage()
                PlacePinCard()
                MapCardHost()
                MapControls()
                // (over who the map is from, which goes along with the sheet: `MapPage`)
                SimulatedTime()
                    .padding(.leading, 10)
                    .padding(.bottom, max(app.sheetHeight, app.screen.foot) + 29)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .ignoresSafeArea()
                    .animation(WebCurve.sheetSlide.animation(), value: app.sheetHeight)
                if app.searching || app.menu != .closed { OutsideTap() }
                SheetHost()
                TopBar()
                if !app.hasBar {
                    FanMenuButton()
                        .padding(12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .opacity(hasMenu ? 1 : 0)
                        .animation(.easeOut(duration: 0.15), value: hasMenu)
                        .allowsHitTesting(hasMenu)
                        .accessibilityElement(children: .contain)
                        .accessibilityHidden(!hasMenu)
                }
            }
            .ignoresSafeArea(app.searching ? [] : .keyboard)
            .accessibilityElement(children: .contain)
            .accessibilityHidden(isUnderPage)
            PageHost()
            if app.hasBar, !app.searching, !app.askingLocation, app.fareDialog == nil, !app.hasPage || app.showSettings { MapBar().ignoresSafeArea(.keyboard) }
            Toasts()
            StatusEdge()
        }
        .background { WhiteClock(isOn: scheme == .light && !app.hasCover(search)) }
        .background { ScreenSize() }
        .asksTripTime()
        .modifier(Covers())
        .modifier(MapReturns())
        .stationsAhead(app)
        .outdoorNotices()
        .onAppear {
            search.attach(app)
            search.hasEvents = { [addons] in addons.isEnabled(.events) }
            app.journeys.isCovered = { [weak app, weak search] in search.map { app?.isCovered($0) ?? false } ?? false }
            app.started()
        }
        .onReceive(NotificationCenter.default.publisher(for: AppClock.changed)) { _ in app.clockChanged() }
        .onChange(of: search.hasLeftPick) { _, left in if left { search.dropPick() } }
        .onChange(of: AppText.bundle) { _, _ in search.languageChanged(); app.journeys.languageChanged() }
        .journeyLinks()
        .outsideRoot()
    }

    /// (while you search the results have its place; a single journey, or the guide, pulled all the way up covers it)
    private var hasMenu: Bool {
        guard !app.searching, !app.askingLocation else { return false }
        if case .journeyDetail = app.inSheet, app.detent == .full { return false }
        return !(app.isGuiding(tracking) && app.detent == .full)
    }
}

/// A finger on the map while something is typed or the menu is out puts that away, and does nothing else.
private struct OutsideTap: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Color.clear.contentShape(Rectangle()).ignoresSafeArea()
            .gesture(DragGesture(minimumDistance: 0).onChanged { _ in if app.menu != .closed { app.menu = .closed } else { app.leaveSearch() } })
            .accessibilityHidden(true)
    }
}

/// Tells the app how large the screen is. (Without the keyboard, which takes from the safe area as well.)
private struct ScreenSize: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Color.clear.ignoresSafeArea(.keyboard)
            .onGeometryChange(for: AppModel.Screen.self) {
                let i = $0.safeAreaInsets
                return .init(size: CGSize(width: $0.size.width + i.leading + i.trailing, height: $0.size.height + i.top + i.bottom), top: i.top, foot: i.bottom)
            } action: { app.screen = $0 }
    }
}

/// The strip under the clock (`.edge-top`, `.edge-shade`): what scrolls there is blurred, and by day a little darker under the white clock.
private struct StatusEdge: View {
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme
    /// The web's mask, from the top of the screen down.
    private static let mask: [(at: CGFloat, share: CGFloat)] = [(0, 0.9), (0.29, 0.9), (0.43, 0.57), (0.55, 0.48), (0.67, 0.36), (0.78, 0.22), (0.9, 0.13), (1, 0)]

    var body: some View {
        ZStack {
            Blur()
            if scheme == .light {
                LinearGradient(stops: [.init(color: .black.opacity(0.3), location: 0), .init(color: .black.opacity(0.24), location: 0.55), .init(color: .clear, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
        }
        .frame(height: app.screen.top)
        .frame(maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private struct Blur: UIViewRepresentable {
        func makeUIView(context: Context) -> HeldBlur {
            let blur = HeldBlur(radius: 7)
            blur.fade(from: CGPoint(x: 0.5, y: 0), to: CGPoint(x: 0.5, y: 1), (0...24).map { StatusEdge.share(at: CGFloat($0) / 24) })
            return blur
        }
        func updateUIView(_ view: HeldBlur, context: Context) {}
    }

    private static func share(at y: CGFloat) -> CGFloat {
        guard let i = mask.lastIndex(where: { $0.at <= y }), i + 1 < mask.count else { return 0 }
        let (a, b) = (mask[i], mask[i + 1])
        return a.share + (b.share - a.share) * (y - a.at) / (b.at - a.at)
    }
}
