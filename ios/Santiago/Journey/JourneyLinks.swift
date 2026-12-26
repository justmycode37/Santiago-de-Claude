import SwiftUI

extension View {
    /// Tells the journeys when the app comes back and goes away, and ends the trip once its page is left. (Links to shared ones: `AppRouter`.)
    func journeyLinks() -> some View { modifier(JourneyLinks()) }
}

private struct JourneyLinks: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var store
    @Environment(\.scenePhase) private var scene

    func body(content: Content) -> some View {
        content
            .onChange(of: scene) { _, phase in
                if phase == .active { Task { await store.returned() } } else if phase == .background { store.keepCopy() }
            }
            .onChange(of: app.path) { old, now in if old.contains(where: \.isTrip), !now.contains(where: \.isTrip) { left() } }
    }

    /// Something else took its place: the trip is over, as with "Close", unless it is being followed or waits for a tap on the map. (Once the
    /// sheet is gone, so that it does not empty on its way out.)
    private func left() {
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            if !app.path.contains(where: \.isTrip), !app.tripWaits { store.close() }
        }
    }
}

