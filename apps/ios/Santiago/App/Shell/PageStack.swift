import SwiftUI

extension EnvironmentValues {
    /// The page a screen is on: on the map it stands in the sheet, on the others it fills the screen.
    @Entry var page = AppPage.map
    /// What a photo grows in from a page to the card opened from it.
    @Entry var photoZoom: Namespace.ID?
}

/// Now or Explore with what is opened from it: a navigation of its own (`app.paths[page]`).
struct PageStack<Root: View>: View {
    let page: AppPage
    @ViewBuilder let root: () -> Root
    @Environment(AppModel.self) private var app
    @Environment(TrackingStore.self) private var tracking
    @State private var behind = PageBehind()
    @Namespace private var zoom

    var body: some View {
        NavigationStack(path: Binding { app.paths[page] } set: { app.paths[page] = $0 }) {
            root()
                .id(app.clockEra)
                .background { NavigationFinder(behind: behind) }
                .containerBackground(Palette.sheet, for: .navigation)
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: SheetRoute.self) { route in
                    SheetDestination(route: route)
                        .safeAreaInset(edge: .top, spacing: 0) { if tracking.isAsking { TripQuestions().padding(
                            .horizontal,
                            ShellSize.side
                        ).padding(.vertical, 6) } }
                        .background { NavigationFinder(behind: behind) }
                        .safeAreaBar(edge: .bottom, spacing: 0) {
                            BarRoom(height: app.hasKeyboard ? 1 : ShellSize.tabs + 10 - app
                                .footInset + (tracking.isTracking ? app.stripHeight + ShellSize.gap : 0))
                        }
                        .blurredFoot(strip: tracking.isTracking ? app.stripHeight : nil)
                        .containerBackground(Palette.sheet, for: .navigation)
                }
        }
        .background(Palette.sheet.ignoresSafeArea())
        .environment(\.page, page)
        .environment(\.photoZoom, zoom)
        .onChange(of: app.isBehind(page), initial: true) { _, now in behind.isBehind = now }
    }
}

/// The first screen of Now and of Explore: its name, large, and what scrolls under the round buttons and the strip.
struct PageFrame<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: () -> Content
    @Environment(AppModel.self) private var app

    init(_ title: LocalizedStringKey, @ViewBuilder content: @escaping () -> Content) {
        (self.title, self.content) = (
            title,
            content
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader).padding(.bottom, 12)
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, Self.clear)
        }
        .sceneScroll()
        .softEdges()
        .safeAreaBar(edge: .top, spacing: 0) { BarRoom(height: RoundGlassButton.size + 6) } // (the round buttons)
        .safeAreaBar(edge: .bottom, spacing: 0) {
            BarRoom(height: ShellSize.tabs + ShellSize.gap + app.stripHeight + 10 - app.footInset - Self
                .clear)
        } // (the strip and the tabs)
        .blurredFoot(strip: app.stripHeight)
    }

    /// The effect goes a little beyond its bar: the row over the strip is sharp all the same.
    private static var clear: CGFloat { 14 }
}

extension View {
    /// On a page that scrolls under the tabs, and under the strip where that is there (its height), in place of the system's soft edge.
    /// - Parameter hasPhotos: they keep their own colours under it
    func blurredFoot(strip: CGFloat?, hasPhotos: Bool = false) -> some View {
        scrollEdgeEffectHidden(true, for: .bottom)
            .overlayPreferenceValue(HasOwnFoot.self, alignment: .bottom) { if !$0 { PageFoot(
                strip: strip,
                hasPhotos: hasPhotos
            ) } }
    }

    /// While the search is open: behind its field, which stands on the keyboard, and between the two.
    func blurredField(strip: CGFloat) -> some View {
        scrollEdgeEffectHidden(true, for: .bottom)
            .overlay(alignment: .bottom) { EdgeBlur(
                edge: .bottom,
                span: EdgeReach.field(gap: ShellSize.field, strip: strip)
            ).offset(y: EdgeReach.under) }
    }

    /// The bar with buttons at the foot of an opened screen. One blur goes from behind it down to the edge of the screen, or of the sheet over the map, between
    /// what scrolls and the buttons.
    func footBar(hasPhotos: Bool = false, @ViewBuilder _ bar: () -> some View) -> some View {
        modifier(FootBarRoom(
            hasPhotos: hasPhotos,
            bar: bar()
        ))
    }
}

private struct HasOwnFoot: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

private struct FootBarRoom<Bar: View>: ViewModifier {
    let hasPhotos: Bool, bar: Bar
    @Environment(\.page) private var page
    @Environment(AppModel.self) private var app
    @Environment(TrackingStore.self) private var tracking
    @State private var height: CGFloat = 0

    func body(content: Content) -> some View {
        if page == .map {
            content
                .scrollEdgeEffectHidden(true, for: .bottom)
                .safeAreaBar(edge: .bottom, spacing: 0) { BarRoom(height: height) }
                .overlay { SheetFoot(bar: height) }
                .overlay(alignment: .bottom) { measured }
        } else {
            // (over the bar's room and under the bar: what lies under a `safeAreaBar` is not blurred, only paler)
            content
                .safeAreaBar(edge: .bottom, spacing: 0) { BarRoom(height: height) }
                .overlay(alignment: .bottom) { PageFoot(
                    strip: tracking.isTracking ? app.stripHeight : nil,
                    bar: height,
                    hasPhotos: hasPhotos
                ) }
                .overlay(alignment: .bottom) { measured }
                .preference(key: HasOwnFoot.self, value: true)
        }
    }

    private var measured: some View {
        VStack(spacing: 0) { bar }
            .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded() } action: { height = $0 }
    }
}

/// The same in the sheet over the map, where only the buttons are at the foot: large words would stand in others between them.
private struct SheetFoot: View {
    let bar: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if bar > 0 {
            GeometryReader { g in
                EdgeBlur(
                    edge: .bottom,
                    span: EdgeReach.sheet(bar: bar, safe: g.safeAreaInsets.bottom),
                    tint: contrast == .increased ? 0.95 : EdgeReach.overGlass
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom).ignoresSafeArea()
            }
            .allowsHitTesting(false)
        }
    }
}

/// What scrolls is strongly blurred behind the tabs, as the map is there (`EdgeBlur`), so that no word stands among the tabs. Over photos it wears
/// only a little of the page's colour. (The system's own edge lets large words through, only paler.)
private struct PageFoot: View {
    let strip: CGFloat?
    var bar: CGFloat = 0
    let hasPhotos: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        EdgeBlur(
            edge: .bottom,
            span: EdgeReach.page(tabs: ShellSize.tabs, gap: ShellSize.gap, strip: strip, bar: bar),
            tint: contrast == .increased ? 0.95 : hasPhotos ? EdgeReach.overPhotos : EdgeReach.colour
        )
        .frame(maxHeight: .infinity, alignment: .bottom).ignoresSafeArea()
    }
}
