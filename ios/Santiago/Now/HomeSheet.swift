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
                LastWayLine()
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        LeaveReminders(isOnShow: isOnShow)
                        NearbyDeparturesView(model: nearby, isOnShow: isOnShow)
                    }
                    .padding(.horizontal, 18)
                    .padding(.bottom, 18)
                }
                .sceneScroll()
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

/// "Last way home · Leave by 23:41" (`.home-last`), in the evening with a Home saved. A tap plans it.
private struct LastWayLine: View {
    @Environment(LastWayStore.self) private var lastWay

    var body: some View {
        if let line = lastWay.line {
            Button { lastWay.open() } label: {
                HStack(spacing: 10) {
                    Icon(WebIcon.K.shelter, size: 18)
                    Text("Last way home").frame(maxWidth: .infinity, alignment: .leading)
                    Text(verbatim: line.text).type(15, 700).monospacedDigit().foregroundStyle(line.isNear ? Palette.warn : Palette.barText)
                }
                .type(15)
                .foregroundStyle(Palette.barSecondary)
                .padding(.horizontal, 18)
                .padding(.top, 4)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.row(bleed: 0))
        }
    }
}
