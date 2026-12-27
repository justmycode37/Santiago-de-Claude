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
                        .safeAreaInset(edge: .top, spacing: 0) { if tracking.isAsking { TripQuestions().padding(.horizontal, ShellSize.side).padding(.vertical, 6) } }
                        .background { NavigationFinder(behind: behind) }
                        .safeAreaBar(edge: .bottom, spacing: 0) { BarRoom(height: app.hasKeyboard ? 1 : ShellSize.tabs + 10 - app.footInset + (tracking.isTracking ? app.stripHeight + ShellSize.gap : 0)) }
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

    init(_ title: LocalizedStringKey, @ViewBuilder content: @escaping () -> Content) { (self.title, self.content) = (title, content) }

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
        .safeAreaBar(edge: .bottom, spacing: 0) { BarRoom(height: ShellSize.tabs + ShellSize.gap + app.stripHeight + 10 - app.footInset - Self.clear) } // (the strip and the tabs)
    }

    /// The effect goes a little beyond its bar: the row over the strip is sharp all the same.
    private static var clear: CGFloat { 14 }
}
