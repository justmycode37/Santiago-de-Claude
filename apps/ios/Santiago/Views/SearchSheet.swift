import SwiftUI

/// Unified search sheet for selecting origin, destination, via stops, or a departure board station.
struct SearchSheet: View {
    @Bindable var store: AppStore
    @FocusState private var fieldFocused: Bool

    private var promptTitle: String {
        switch store.activeSearchField {
        case .origin: return store.t("Where from?")
        case .destination: return store.t("Where to?")
        case .via: return store.t("Add a via stop")
        case .boardStation: return store.t("Departures")
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                routeInputsHeader
                Divider()
                resultsList
            }
            .navigationTitle(promptTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(store.t("Cancel")) {
                        store.isSearchPresented = false
                    }
                }
            }
            .onAppear {
                fieldFocused = true
            }
        }
    }

    private var routeInputsHeader: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(
                    promptTitle,
                    text: Binding(
                        get: { store.searchQuery },
                        set: { store.updateSearchQuery($0) }
                    )
                )
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($fieldFocused)
                .onSubmit {
                    Task { await store.runSearch() }
                }

                if !store.searchQuery.isEmpty {
                    Button {
                        store.updateSearchQuery("")
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(10)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            if store.activeSearchField != .boardStation {
                HStack(spacing: 8) {
                    if store.userLocation != nil {
                        Button {
                            Task { await store.useCurrentLocation(for: store.activeSearchField) }
                        } label: {
                            Label(store.t("Your location"), systemImage: "location.fill")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                    }

                    if store.origin != nil || store.destination != nil {
                        Button {
                            Task { await store.swapOriginAndDestination() }
                        } label: {
                            Label(store.t("Swap start and destination"), systemImage: "arrow.up.arrow.down")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                        }
                        .buttonStyle(.bordered)
                    }

                    Spacer()
                }
            }
        }
        .padding(14)
    }

    private var resultsList: some View {
        List {
            if let error = store.searchError {
                ErrorBanner(message: error, retryTitle: store.t("Try again")) {
                    Task { await store.runSearch() }
                }
                .listRowSeparator(.hidden)
            }

            if store.isSearching {
                HStack {
                    ProgressView()
                    Text(store.t("Search"))
                        .foregroundStyle(.secondary)
                }
            } else if !store.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if store.searchResults.isEmpty {
                    EmptyStateView(
                        symbol: "magnifyingglass",
                        title: store.t("No place by that name.")
                    )
                    .listRowSeparator(.hidden)
                } else {
                    ForEach(store.searchResults) { place in
                        placeRow(place)
                    }
                }
            } else {
                if !store.savedPlaces.isEmpty {
                    Section(store.t("Saved places")) {
                        ForEach(store.savedPlaces) { place in
                            placeRow(place)
                        }
                    }
                }
                if !store.recentPlaces.isEmpty {
                    Section(store.t("Recent")) {
                        ForEach(store.recentPlaces) { place in
                            placeRow(place)
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
    }

    private func placeRow(_ place: AppPlace) -> some View {
        HStack(spacing: 12) {
            Button {
                Task { await store.selectPlace(place) }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: place.kind.symbolName)
                        .font(.body)
                        .foregroundStyle(place.isStation ? Color.accentColor : Color.secondary)
                        .frame(width: 24)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(place.name)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        HStack(spacing: 6) {
                            if let detail = place.detail {
                                Text(detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            if let dist = place.distanceMeters {
                                Text(TransitFormat.distance(meters: dist))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if place.isStation && store.activeSearchField != .boardStation {
                Button {
                    Task { await store.selectPlace(place, for: .boardStation) }
                } label: {
                    Image(systemName: "clock")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(store.t("Departures"))
            }

            Button {
                store.toggleSavedPlace(place)
            } label: {
                Image(systemName: store.isPlaceSaved(place) ? "bookmark.fill" : "bookmark")
                    .font(.subheadline)
                    .foregroundStyle(store.isPlaceSaved(place) ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(store.t("Save"))
        }
    }
}
