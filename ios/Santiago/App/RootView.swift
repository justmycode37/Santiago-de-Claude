import MapKit
import SwiftUI

/// The map fills the screen; a sheet that is always there holds search, places, journeys and the rest (like Apple
/// Maps). Settings, onboarding and the AR camera open over it.
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(LocationService.self) private var location

    var body: some View {
        @Bindable var app = app
        MapScreen()
            .ignoresSafeArea()
            .sheet(isPresented: .constant(!app.showOnboarding)) {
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
            .fullScreenCover(isPresented: $app.showOnboarding) { OnboardingScreen() }
            .onAppear { location.start() }
    }
}
