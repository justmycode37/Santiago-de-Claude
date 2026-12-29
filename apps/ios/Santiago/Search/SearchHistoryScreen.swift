import SwiftUI

/// Whichever screen switches it off: what is kept for Now goes too, it tells where you went, and what is said now with its "Undo". What is too old goes as the app is
/// opened again (at its start `NowStore` and `NearbyDepartures` see to it).
struct HistoryOff: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(SearchStore.self) private var search
    @Environment(\.scenePhase) private var scene

    var body: some View {
        Color.clear
            .onChange(of: settings.settings.searchHistory) { _, isOn in
                guard !isOn else { return }
                NowKept.forget()
                NearbyKept.forget()
                search.closeNotice()
            }
            .onChange(of: scene) { was, _ in
                guard was == .background else { return }
                let now = Date().timeIntervalSince1970
                NowKept.dropGone(.standard, now: now)
                _ = NearbyKept.current(now: now)
            }
    }
}

/// Everything the search remembers on this device, its switch and the way to clear it (apps/web/src/app/search-history-ui.ts).
struct SearchHistoryScreen: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(SearchStore.self) private var search
    @State private var confirmClear = false

    var body: some View {
        @Bindable var settings = settings
        let isOn = settings.settings.searchHistory
        let entries = isOn ? search.history.log.list : []
        GroupedList {
            Section {
                Toggle("Remember searches", isOn: $settings.settings.searchHistory)
            } footer: {
                Text("Keep recent places and trips on this device until cleared.")
            }
            if !entries.isEmpty {
                Section {
                    ForEach(entries) { HistoryRow(entry: $0).groupedRow() }
                } header: {
                    Text("Recent")
                }
            }
            if search.history.count > 0 {
                Section {
                    Button("Clear search history", role: .destructive) { confirmClear = true }
                        .foregroundStyle(Palette.alert)
                        .confirmationDialog(
                            Text(
                                "Clear your recent and frequent searches on this device? Your saved places and journeys stay."
                            ),
                            isPresented: $confirmClear,
                            titleVisibility: .visible
                        ) {
                            Button("Clear search history", role: .destructive) {
                                withAnimation { search.history.clear() }
                                search.flash(String(localized: "Search history cleared."), .done)
                            }
                        }
                }
            }
        }
        .overlay {
            if isOn, entries.isEmpty {
                ContentUnavailableView {
                    Label("No recent searches", systemImage: "clock.arrow.circlepath")
                } description: {
                    Text("Places and trips you look for show up here.")
                }
            }
        }
        .navigationTitle(Text("Search history"))
        .navigationBarTitleDisplayMode(.inline)
        .searchNotices()
    }
}
