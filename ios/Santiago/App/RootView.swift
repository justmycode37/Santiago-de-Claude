import MapKit
import SwiftUI

/// The map fills the screen; at its top floats what belongs to it (`TopBar`), and a sheet that is always there holds search,
/// places, journeys and the rest. Settings, the tour and the AR camera open over it.
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(Addons.self) private var addons
    /// The sheet is shown only once the tour's cover has gone: presenting one while the other is still being dismissed can
    /// be dropped by SwiftUI, and a constant binding would never retry it.
    @State private var sheetShown = false

    var body: some View {
        @Bindable var app = app
        MapScreen() // (it goes under the bars by itself, and its buttons keep clear of them)
            .overlay(alignment: .top) { EdgeBlur().frame(height: 112).ignoresSafeArea(edges: .top) }
            .overlay(alignment: .top) {
                VStack(spacing: 8) {
                    if !app.askingLocation { TopBar() } // (the first question has the screen to itself)
                    SimulatedTime()
                    LocationCard()
                }
            }
            .sheet(isPresented: $sheetShown, onDismiss: {
                guard app.wantsOnboarding else { return }
                app.wantsOnboarding = false
                app.showSettings = false
                app.showOnboarding = true
            }) {
                MainSheet()
                    .journeyNotices()
                    .modifier(TripSheets())
                    .sheet(isPresented: $app.showSettings) { SettingsScreen() }
                    .fullScreenCover(isPresented: $app.showAR) { ARScreen() }
                    .fullScreenCover(item: $app.station3D) { r in
                        Station3DScreen(request: r, settings: app.settings, onDone: { app.station3DDone(r) }, close: { app.station3D = nil })
                    }
            }
            .fullScreenCover(isPresented: $app.showOnboarding, onDismiss: { sheetShown = true }) { OnboardingScreen() }
            .onAppear {
                search.hasEvents = { [addons] in addons.isEnabled(.events) }
                app.started()
                sheetShown = true
            }
            .onReceive(NotificationCenter.default.publisher(for: AppClock.changed)) { _ in app.clockChanged() }
            .onChange(of: AppText.bundle) { _, _ in search.languageChanged() }
            .onChange(of: app.wantsOnboarding) { _, wants in
                // The tour (from Settings): take the sheet down; its onDismiss opens the tour, whose onDismiss brings
                // the sheet back.
                if wants { sheetShown = false }
            }
            .journeyLinks()
    }
}

/// The sheet and its navigation. Pulled down it is the system's glass over the map; the more there is to read, the calmer its
/// ground: at half height the map only just shines through, at full height not at all.
struct MainSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize
    private var background: Color {
        switch app.detent {
        case .peek: .clear
        case .large where !isBelowCard: Palette.sheet
        default: Palette.sheet.opacity(0.8)
        }
    }

    /// With the trip's card at the top the sheet stops below it; with very large text the card needs the room itself, and the
    /// sheet goes over it.
    private var isBelowCard: Bool { app.showsTrip && !typeSize.isAccessibilitySize }
    private var detents: Set<PresentationDetent> { isBelowCard ? [.peek, .half, .belowCard] : [.peek, .half, .large] }

    var body: some View {
        @Bindable var app = app
        NavigationStack(path: $app.path) {
            HomeSheet()
                .id(app.clockEra)
                .containerBackground(background, for: .navigation)
                .navigationDestination(for: SheetRoute.self) {
                    SheetDestination(route: $0).containerBackground(background, for: .navigation)
                }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height + $0.safeAreaInsets.bottom } action: { app.sheetHeight = $0 }
        .presentationDetents(detents, selection: Binding { isBelowCard && app.detent == .large ? .belowCard : app.detent } set: { app.detent = $0 == .belowCard ? .large : $0 })
        .presentationBackgroundInteraction(.enabled(upThrough: isBelowCard ? .belowCard : .half))
        .presentationContentInteraction(.scrolls)
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled()
        .stationsAhead(app)
        .sensoryFeedback(.selection, trigger: app.detent)
        .softEdges()
        .searchNotices()
        .outdoorNotices()
    }
}
