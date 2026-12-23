import MapKit
import SwiftUI

/// The map fills the screen; a sheet that is always there holds search, places, journeys and the rest (as Apple
/// Maps). Settings, the tour and the AR camera open over it.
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
            .overlay(alignment: .top) {
                VStack(spacing: 8) {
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

/// The sheet and its navigation. It has no background of its own, so it is the system's glass while the map shows
/// behind it.
struct MainSheet: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        NavigationStack(path: $app.path) {
            HomeSheet()
                .id(app.clockEra)
                .containerBackground(.clear, for: .navigation)
                .navigationDestination(for: SheetRoute.self) {
                    SheetDestination(route: $0).containerBackground(.clear, for: .navigation)
                }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height + $0.safeAreaInsets.bottom } action: { app.sheetHeight = $0 }
        .presentationDetents([.peek, .half, .large], selection: $app.detent)
        .presentationBackgroundInteraction(.enabled(upThrough: .half))
        .presentationContentInteraction(.scrolls)
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled()
        .stationsAhead(app)
        .sensoryFeedback(.selection, trigger: app.detent)
        .searchNotices()
    }
}
