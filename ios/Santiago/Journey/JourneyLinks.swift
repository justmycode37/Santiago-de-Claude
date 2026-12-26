import SwiftUI

extension View {
    /// Tells the journeys when the app comes back and goes away, and ends the trip once its page is left. (Links to shared ones: `AppRouter`.)
    func journeyLinks() -> some View { modifier(JourneyLinks()) }
}

private struct JourneyLinks: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var store
    @Environment(SearchStore.self) private var search
    @Environment(\.scenePhase) private var scene

    func body(content: Content) -> some View {
        content
            .background { if app.isTripOpen { PositionWatch() } }
            .onChange(of: scene) { _, phase in
                if phase == .active { Task { await store.returned() } } else if phase == .background { store.keepCopy() }
            }
            // (once the sheet is gone, so that it does not empty on its way out)
            .onChange(of: isGone) { _, gone in if gone { left() } }
            .onChange(of: app.endsTrip) { _, ends in if ends, isGone { left() } }
            .onChange(of: isLooking) { _, looks in if !looks, store.isPutAside { left() } }
    }

    /// Nothing shows the trip, not even a sheet on its way out.
    private var isGone: Bool { !app.stillOpen.contains(where: \.isTrip) }

    /// Something that was found is looked at, or searched for: it may be the trip's next destination.
    private var isLooking: Bool { search.openName != nil || app.searching }

    /// It was closed, or something else took its place: the trip is over, unless it is being followed or (not closed) waits for a tap on the map.
    /// For a category, a place's card or the hikes only its destination goes, until they are left too.
    private func left() {
        guard app.endsTrip || !app.tripWaits else { return }
        if isLooking, !app.endsTrip { store.putAside() } else { store.close() }
        app.endsTrip = false
    }
}

/// Tells the store of each new position while the planner is open, whatever lies over its list. A view of its own: each fix is read by nothing else.
private struct PositionWatch: View {
    @Environment(AppModel.self) private var app

    var body: some View { Color.clear.onChange(of: app.location.location, initial: true) { app.journeys.positionCame() } }
}

