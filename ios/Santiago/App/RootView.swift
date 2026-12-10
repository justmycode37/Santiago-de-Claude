import MapKit
import SwiftUI

/// The map fills the screen; a sheet that is always there holds search, places, journeys and the rest (like Apple
/// Maps). Settings, onboarding and the AR camera open over it.
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(LocationService.self) private var location
    /// The bottom sheet is shown only once the onboarding cover has gone: presenting one while the other is still
    /// being dismissed can be dropped by SwiftUI, and a constant binding would never retry it.
    @State private var sheetShown = false

    var body: some View {
        @Bindable var app = app
        MapScreen()
            .ignoresSafeArea()
            .sheet(isPresented: $sheetShown, onDismiss: {
                guard app.wantsOnboarding else { return }
                app.wantsOnboarding = false
                app.showSettings = false
                app.showOnboarding = true
            }) {
                NavigationStack(path: $app.path) {
                    HomeSheet()
                        .navigationDestination(for: SheetRoute.self) { SheetDestination(route: $0) }
                }
                .presentationDetents([.fraction(0.12), .fraction(0.32), .large], selection: $app.detent)
                .presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.32)))
                .presentationContentInteraction(.scrolls)
                .interactiveDismissDisabled()
                .sheet(isPresented: $app.showSettings) { SettingsScreen() }
                .fullScreenCover(isPresented: $app.showAR) { ARScreen() }
            }
            .fullScreenCover(isPresented: $app.showOnboarding, onDismiss: { sheetShown = true }) { OnboardingScreen() }
            .onAppear {
                if !app.showOnboarding { location.start() } // a first visit asks for location when the introduction ends
                if !app.showOnboarding { sheetShown = true }
            }
            .onChange(of: app.wantsOnboarding) { _, wants in
                // The introduction again (from Settings): take the sheet down; its onDismiss opens the introduction,
                // and the introduction's onDismiss brings the sheet back.
                if wants { sheetShown = false }
            }
    }
}
