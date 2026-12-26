import SwiftUI

/// The sheet the app begins with (src/app/home.ts): "Where to?", your saved places, and what leaves nearby. At its lowest only the first is there.
struct HomeSheet: View {
    let nearby: NearbyDepartures
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(\.scenePhase) private var phase

    private var isLow: Bool { app.homeDetent == .low }
    /// Only then it asks for departures, and only then your position is sent for them (Settings › Privacy).
    private var isOnShow: Bool { !isLow && !app.isCovered(search) && phase == .active }

    var body: some View {
        VStack(spacing: 0) {
            TripForm(isHome: true).padding(.horizontal, 16)
            VStack(spacing: 0) {
                SavedChips(isHome: true)
                LastWayRow(isOnShow: isOnShow)
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        LeaveReminders(isOnShow: isOnShow)
                        NearbyDeparturesView(model: nearby, isOnShow: isOnShow)
                    }
                    .padding(.horizontal, 18)
                    .padding(.bottom, 18)
                }
                .sceneScroll()
                .clipped() // (it ends where the system's line begins, and does not run on under that)
            }
            // (gone once the sheet is down)
            .opacity(isLow ? 0 : 1)
            .animation(isLow ? .linear(duration: 0.01).delay(0.32) : nil, value: isLow)
            .accessibilityHidden(isLow)
        }
        .id(app.clockEra)
        .task(id: isOnShow) { if isOnShow { await app.location.keepFixGood(for: "home") } }
    }
}
