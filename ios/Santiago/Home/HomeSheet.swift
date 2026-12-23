import SwiftUI

/// The sheet's first screen, Santiago's: "Where to?", your saved places and the departures near you; with the field in use, the
/// search (Search/SearchContent.swift), and after a category or a search its places. The field stays; what is under it blurs out.
struct HomeSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(LiveVehiclesStore.self) private var vehicles
    @FocusState private var focused: Bool
    @State private var nearby = NearbyDepartures()

    private var isSearching: Bool { app.searching || !search.query.isEmpty || search.assigning != nil || search.pickingOnMap != nil }

    var body: some View {
        // (one stack around whichever is on show, so that the field above stays the same one)
        ZStack(alignment: .top) {
            if search.pickingOnMap != nil {
                Color.clear
            } else if isSearching {
                SearchContent().transition(.opacity)
            } else if let list = search.list {
                PlaceListView(list: list).transition(.opacity)
            } else {
                home.transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.25), value: isSearching)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .opacity(app.detent == .peek ? 0 : 1)
        .animation(.easeOut(duration: 0.15), value: app.detent)
        .safeAreaBar(edge: .top, spacing: 0) {
            if let role = search.pickingOnMap { MapPickHint(role: role) } else { WhereField(isSearching: isSearching, focused: $focused, leave: leaveSearch) }
        }
        .toolbar(.hidden, for: .navigationBar)
        #if DEBUG
        .onAppear { PerfMeter.homeAppeared() }
        #endif
        .task { search.attach(app) }
        .onChange(of: app.path) { old, path in
            search.mapReturn?.moved(from: old, to: path, willReturn: vehicles.stopFollowing)
            guard !path.isEmpty else { return }
            focused = false // a card or the journeys opened: the keyboard goes, and what was open over the search
            search.page = nil
        }
        .onChange(of: focused) { _, isFocused in
            guard isFocused else { return }
            app.searching = true
            app.detent = .large
        }
        .onChange(of: search.assigning) { _, role in if role != nil { focused = true } }
        .onChange(of: search.pickingOnMap) { _, role in if role != nil { focused = false } }
        .onChange(of: app.detent) { _, detent in
            if detent != .large, focused { focused = false }
        }
        .sheet(item: Bindable(search).page) { page in
            NavigationStack {
                Group {
                    switch page {
                    case .saved: SavedPlacesScreen()
                    case .history: SearchHistoryScreen()
                    }
                }
                .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Close", systemImage: "xmark") { search.page = nil } } }
            }
            .presentationDragIndicator(.visible)
        }
    }

    private var home: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SavedPlacesBar().padding(.horizontal, -20)
                PaceNotice()
                NearbyDeparturesView(model: nearby)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
    }

    private func leaveSearch() {
        focused = false
        search.setQuery("")
        search.cancelAssigning()
        app.searching = false
        app.detent = .half
    }
}
