import SwiftUI

extension View {
    /// Tells the journeys when the app comes back and goes away, and ends the trip once its page is left. (Links to shared ones: `AppRouter`.)
    func journeyLinks() -> some View { modifier(JourneyLinks()) }
}

private struct JourneyLinks: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var store
    @Environment(SearchStore.self) private var search
    @Environment(OnboardStore.self) private var onboard
    @Environment(\.scenePhase) private var scene

    func body(content: Content) -> some View {
        content
            .background { if app.isTripOpen { PositionWatch() } }
            .onChange(of: scene) { _, phase in
                if phase == .active { Task { await store.returned() } } else if phase == .background { store.keepCopy() }
            }
            .onChange(of: app.path) { old, now in
                if old.contains(where: \.isTrip), !now.contains(where: \.isTrip) { left() }
                if now.contains(where: { ($0.isJourney || $0.isGuide) && !old.contains($0) }) { onboard.end() }
            }
            .onChange(of: isLooking) { _, looks in if !looks, store.isPutAside { left() } }
    }

    /// Something that was found is looked at, or searched for: it may be the trip's next destination.
    private var isLooking: Bool { search.openName != nil || app.searching }

    /// Something else took its place: the trip is over, as with "Close", unless it is being followed or waits for a tap on the map. For a category, a
    /// place's card or the hikes only its destination goes, until they are left too. (Once the sheet is gone, so that it does not empty on its way out.)
    private func left() {
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            guard !app.path.contains(where: \.isTrip), !app.tripWaits else { return }
            if isLooking { store.putAside() } else { store.close() }
        }
    }
}

/// Tells the store of each new position while the planner is open, whatever lies over its list. A view of its own: each fix is read by nothing else.
private struct PositionWatch: View {
    @Environment(AppModel.self) private var app

    var body: some View { Color.clear.onChange(of: app.location.location, initial: true) { app.journeys.positionCame() } }
}

