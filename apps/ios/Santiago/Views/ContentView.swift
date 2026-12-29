import SwiftUI

/// Root container pairing the full-bleed Apple MapKit map with a bottom panel for journeys, departures, saved items, and settings.
struct ContentView: View {
    @Bindable var store: AppStore
    @State private var sheetExpanded = true

    var body: some View {
        GeometryReader { geometry in
            let sheetHeight = sheetExpanded
                ? min(geometry.size.height * 0.58, 560)
                : 156

            ZStack(alignment: .bottom) {
                MapScreen(store: store, bottomInset: sheetHeight)
                    .ignoresSafeArea(edges: .top)

                VStack(spacing: 0) {
                    if let toast = store.statusToast {
                        toastBanner(toast)
                            .padding(.bottom, 8)
                    }

                    bottomPanel
                        .frame(height: sheetHeight)
                        .background(.regularMaterial)
                        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22))
                        .shadow(color: .black.opacity(0.18), radius: 12, y: -3)
                }
            }
        }
        .task(id: store.statusToast) {
            guard store.statusToast != nil else { return }
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if !Task.isCancelled { store.statusToast = nil }
        }
        .sheet(isPresented: $store.isSearchPresented) {
            SearchSheet(store: store)
        }
        .sheet(isPresented: $store.isJourneyDetailPresented) {
            if let journey = store.selectedJourney {
                NavigationStack {
                    JourneyDetailView(store: store, journey: journey)
                }
            }
        }
        .sheet(item: $store.activeTrip) { trip in
            NavigationStack {
                TripDetailSheet(store: store, trip: trip)
            }
        }
    }

    private var bottomPanel: some View {
        VStack(spacing: 0) {
            panelHandle
            tabBar
            Divider()
            Group {
                switch store.activeTab {
                case .plan:
                    PlannerView(store: store)
                case .departures:
                    BoardView(store: store)
                case .saved:
                    SavedView(store: store)
                case .settings:
                    SettingsView(store: store)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var panelHandle: some View {
        Button {
            withAnimation(.spring(duration: 0.3)) {
                sheetExpanded.toggle()
            }
        } label: {
            VStack(spacing: 4) {
                Capsule()
                    .fill(Color.secondary.opacity(0.45))
                    .frame(width: 40, height: 5)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 8)
            .padding(.bottom, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var tabBar: some View {
        HStack(spacing: 6) {
            ForEach(AppTab.allCases) { tab in
                let selected = store.activeTab == tab
                Button {
                    store.activeTab = tab
                    if !sheetExpanded {
                        withAnimation(.spring(duration: 0.3)) {
                            sheetExpanded = true
                        }
                    }
                    if tab == .departures, store.boardStation == nil {
                        Task { await store.loadNearbyDepartures() }
                    }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tab.symbolName)
                            .font(.subheadline.weight(.semibold))
                        Text(store.t(tab.i18nKey))
                            .font(.caption2.weight(.medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(selected ? Color.accentColor.opacity(0.12) : .clear)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private func toastBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text(message)
                .font(.subheadline.weight(.medium))
            Button {
                store.statusToast = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: Capsule())
        .shadow(radius: 4)
    }
}
