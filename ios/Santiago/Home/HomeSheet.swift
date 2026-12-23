import SwiftUI

/// The sheet's first screen: "Where to?", your saved places and the departures near you; with the field in use, the
/// search (Search/SearchContent.swift), and after a category or a search its places.
struct HomeSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(\.dynamicTypeSize) private var typeSize
    @FocusState private var focused: Bool
    @State private var nearby = NearbyDepartures()

    private var isSearching: Bool { app.searching || !search.query.isEmpty || search.assigning != nil || search.pickingOnMap != nil }

    var body: some View {
        VStack(spacing: 0) {
            if let role = search.pickingOnMap { MapPickHint(role: role) } else { field }
            Group {
                if search.pickingOnMap != nil {
                    Color.clear
                } else if isSearching {
                    SearchContent()
                } else if let list = search.list {
                    PlaceListView(list: list)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            PaceNotice()
                            SavedPlacesBar().padding(.horizontal, -20)
                            NearbyDeparturesView(model: nearby)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 24)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .opacity(app.detent == .peek ? 0 : 1)
            .animation(.easeOut(duration: 0.15), value: app.detent)
        }
        .toolbar(.hidden, for: .navigationBar)
        .task { search.attach(app) }
        .onChange(of: app.path) { _, path in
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
        .onChange(of: search.wantsField) { _, _ in focused = true }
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
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { search.page = nil } } }
            }
            .presentationDragIndicator(.visible)
        }
    }

    // MARK: The field

    private var field: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                if search.isSubmitting {
                    ProgressView().controlSize(.small).accessibilityLabel("Searching…")
                } else {
                    Image(systemName: "magnifyingglass").fontWeight(.semibold).foregroundStyle(.secondary).accessibilityHidden(true)
                }
                TextField(text: Binding(get: { search.query }, set: { search.setQuery($0) }),
                          prompt: Text(placeholder).foregroundStyle(Color.primary.opacity(0.6))) { Text("Destination: search places, food, shops and addresses") }
                    .focused($focused)
                    .submitLabel(.search)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit { search.submitTyped(); focused = false; app.searching = false; app.detent = .half }
                if !search.query.isEmpty {
                    Button { search.setQuery("") } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear the destination")
                }
            }
            .font(.title3)
            .padding(.leading, 14)
            .padding(.trailing, 2)
            .frame(minHeight: 48)
            .background(.fill.tertiary, in: Capsule())
            .contentShape(Capsule())
            .onTapGesture { focused = true }

            if isSearching {
                RoundButton("xmark", label: "Close the search", action: leaveSearch)
                    .transition(.scale.combined(with: .opacity))
            } else {
                Button { app.showSettings = true } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 48, height: 48)
                        .background(.fill.tertiary, in: Circle())
                }
                .buttonStyle(PressFade())
                .accessibilityLabel("Settings")
                .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.25), value: isSearching)
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 10)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    private func leaveSearch() {
        focused = false
        search.setQuery("")
        search.cancelAssigning()
        app.searching = false
        app.detent = .half
    }

    private var placeholder: LocalizedStringKey {
        search.assigning?.searchPrompt ?? "Where to?"
    }
}
