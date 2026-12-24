import SwiftUI

/// What the search shows under its field: with nothing typed your saved places and journeys, recent and frequent searches and the
/// categories; while typing, saved places, history, categories, stops, addresses and places (src/app/search-pins.ts,
/// saved-places-ui.ts, search-history-ui.ts, categories.ts).
struct SearchContent: View {
    @Environment(SearchStore.self) private var search

    var body: some View {
        List {
            if search.typed.isEmpty { EmptySearch() } else { TypedSearch() }
        }
        .sheetList()
        .scrollDismissesKeyboard(.immediately)
        .task(id: TypedSearch.announcement(search)) {
            // what came is said once the typing rests
            guard let said = TypedSearch.announcement(search), (try? await Task.sleep(for: .milliseconds(900))) != nil else { return }
            AccessibilityNotification.Announcement(said).post()
        }
    }
}

/// While Home, Work, a new favourite or a place of the trip waits for a tap on the map (`.pin-hint`).
struct MapPickHint: View {
    let pick: MapPick
    @Environment(SearchStore.self) private var search

    private var title: LocalizedStringKey {
        switch pick {
        case .saved(.home): "Tap the map to set your home"
        case .saved(.work): "Tap the map to set your work"
        case .saved(.fav): "Tap the map to save a place"
        case .trip(.from): "Tap the map to set the start"
        case .trip(.via): "Tap the map to set the via stop"
        case .trip(.to): "Tap the map to set the destination"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            if search.isNamingSpot { ProgressView().controlSize(.small).accessibilityLabel("Searching…") }
            Text(title).type(14.5, 600).foregroundStyle(Palette.barText)
            Button { search.leavePicking() } label: {
                Text("Cancel").type(13.5, 600).foregroundStyle(Palette.barSecondary)
                    .padding(.horizontal, 10).padding(.vertical, 3).frame(minHeight: 26)
                    .background(Palette.pressed, in: Capsule())
                    .contentShape(Rectangle().inset(by: -9))
            }
            .buttonStyle(PressFade())
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .padding(.vertical, 5)
        .surface(Palette.barBg, in: Capsule())
        .task { AccessibilityNotification.ScreenChanged().post() }
    }
}

// MARK: - Nothing typed

private struct EmptySearch: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @State private var allTrips = false
    static let tripsShown = 3

    var body: some View {
        if search.assigning != nil || search.field != .to {
            if search.assigning == nil, search.field == .from, app.location.isKnown {
                Button { search.pickEnd(nil) } label: { RowLabel(title: Text("Your location"), icon: SearchIcon(symbol: "location")) }.buttonStyle(.row).sheetRow()
            }
            // (a spot is no station)
            if !search.onlyStations {
                Button { search.pickOnMap(search.assigning.map { .saved($0) } ?? .trip(search.field)) } label: {
                    RowLabel(title: Text("Pick a spot on the map"), icon: SearchIcon(symbol: "hand.tap"))
                }
                .buttonStyle(.row)
                .sheetRow()
            }
            if search.assigning == nil { ForEach(search.saved.list.filter { search.fits($0.p.searchResult) }) { SavedRow(place: $0).sheetRow() } }
            HistorySections()
        } else {
            SavedPlacesBar(offersEdit: true).listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
            trips
            HistorySections()
            CategoryChips().sheetRow(separator: .hidden)
        }
    }

    @ViewBuilder private var trips: some View {
        let trips = search.savedTrips?.list() ?? []
        if !trips.isEmpty {
            LargeHeading("Saved journeys").sheetRow(separator: .hidden)
            ForEach(allTrips ? trips : Array(trips.prefix(Self.tripsShown))) { SavedTripRow(trip: $0) }
            if trips.count > Self.tripsShown {
                Button(allTrips ? "Show fewer" : "Show all") { withAnimation { allTrips.toggle() } }
                    .buttonStyle(.moreRow).sheetRow(separator: .hidden)
            }
        }
    }
}

/// A journey you saved: a tap opens it.
struct SavedTripRow: View {
    let trip: SavedTrips.Trip
    @Environment(SearchStore.self) private var search

    var body: some View {
        Button { search.openTrip(trip) } label: {
            RowLabel(title: Text(verbatim: trip.title), subtitle: trip.subtitle, icon: SearchIcon(symbol: "bookmark"))
        }
        .buttonStyle(.row)
        .accessibilityInputLabels([trip.title])
        .sheetRow()
        .swipeActions { remove.tint(Palette.alertGround) }
        .contextMenu { remove }
    }

    private var remove: some View {
        Button("Remove from saved journeys", systemImage: "bookmark.slash.fill", role: .destructive) { search.removeTrip(trip) }
    }
}

/// "Recent" and "Frequent".
private struct HistorySections: View {
    @Environment(SearchStore.self) private var search

    var body: some View {
        let filter = search.historyFilter
        let recent = search.history.recent(4, filter: filter)
        let frequent = search.history.frequent(3, except: recent, filter: filter)
        if !recent.isEmpty {
            LargeHeading("Recent") {
                if search.assigning == nil { Button("Edit") { search.page = .history }.buttonStyle(.borderless) }
            }
            .sheetRow(separator: .hidden)
            ForEach(recent) { HistoryRow(entry: $0).sheetRow() }
            if !frequent.isEmpty {
                LargeHeading("Frequent").sheetRow(separator: .hidden)
                ForEach(frequent) { HistoryRow(entry: $0).sheetRow() }
            }
        }
    }
}

/// A recent search: a place, a category or a trip. While typing, its menu puts its name into the field.
struct HistoryRow: View {
    let entry: HistoryEntry
    var fills = false
    @Environment(SearchStore.self) private var search

    var body: some View {
        Button { search.pick(history: entry) } label: { label }
            .buttonStyle(.row)
            .accessibilityInputLabels([entry.item.title])
            .accessibilityActions { actions }
            .swipeActions { remove.tint(Palette.alertGround) }
            .contextMenu { actions }
    }

    @ViewBuilder private var label: some View {
        switch entry.item {
        case .place(let p): RowLabel(title: Text(verbatim: p.title), subtitle: p.sub, icon: fills ? Self.clock : p.searchResult.icon)
        case .category(let c):
            RowLabel(title: Text(verbatim: SearchWords.string(c.label)), subtitle: "Category",
                     icon: fills ? Self.clock : SearchCategories.fromHistory(c)?.icon ?? SearchKind.other.icon)
        case .trip(let f, let t):
            RowLabel(title: Text(line: "\(f.title) → \(t.title)"), subtitle: "Trip",
                     icon: SearchIcon(symbol: AppSymbol.directions))
        }
    }

    private static let clock = SearchIcon(symbol: "clock.arrow.circlepath")

    private var fill: (() -> Void)? {
        switch entry.item {
        case .place(let p): { search.fill(p.searchResult) }
        case .category(let c): { search.setQuery(SearchWords.string(c.label)) }
        case .trip: nil
        }
    }

    @ViewBuilder private var actions: some View {
        if search.assigning == nil, case .place(let p) = entry.item { PlaceActions(place: p.searchResult.appPlace) }
        if fills, let fill { Button("Fill in the search box", systemImage: "arrow.up.left", action: fill) }
        remove
    }

    private var remove: some View {
        Button("Remove from history", systemImage: "trash", role: .destructive) { withAnimation { search.removeRecent(entry) } }
    }
}

// MARK: - Typing

private struct TypedSearch: View {
    @Environment(SearchStore.self) private var search

    var body: some View {
        let session = search.session
        if session.isPartial {
            Label { Text(verbatim: SearchWords.string(session.partialNote)) } icon: { Image(systemName: "wifi.exclamationmark") }
                .font(.footnote).foregroundStyle(.secondary).sheetRow(separator: .hidden, top: 4, bottom: 8)
        }
        if let c = search.typedCategory, search.assigning == nil {
            Button { search.open(c) } label: {
                RowLabel(title: Text(verbatim: SearchWords.string(c.label)), subtitle: c.subtitle ?? "The best ones in this area", icon: c.icon)
            }
            .buttonStyle(.row).sheetRow()
        }
        ForEach(search.savedMatches) { SavedRow(place: $0).sheetRow() }
        ForEach(search.historyMatches) { HistoryRow(entry: $0, fills: true).sheetRow() }
        ForEach(search.lines) { l in
            Button { search.choose(l) } label: { RowLabel(title: Text(verbatim: l.title), subtitle: l.subtitle, icon: SearchKind.station.icon) }
                .buttonStyle(.row).sheetRow()
        }
        if session.placeCategory != nil { showPlaces }
        ForEach(session.visible.filter(search.fits)) { FoundRow(result: $0).sheetRow() }
        if session.placeCategory == nil { showPlaces }
        if session.hasMore {
            Button("Show more…") { withAnimation { session.isExpanded = true } }.buttonStyle(.moreRow).sheetRow(separator: .hidden)
        }
        if session.visible.contains(where: \.fromOSM) { PlaceAttribution().sheetRow(separator: .hidden) }
        if session.results.isEmpty, search.lines.isEmpty, let message = session.message { note(message).sheetRow(separator: .hidden) }
    }

    /// "5 results", or why there are none.
    static func announcement(_ search: SearchStore) -> String? {
        let session = search.session, n = session.results.count
        guard session.isDone, !search.typed.isEmpty else { return nil }
        let said = n == 0 ? session.message.map { SearchWords.string($0.text) } : n == 1 ? String(localized: "1 result") : String(localized: "\(n) results")
        return [said, session.isPartial ? SearchWords.string(session.partialNote) : nil].compactMap(\.self).joined(separator: ". ")
    }

    @ViewBuilder private var showPlaces: some View {
        if let text = search.showPlacesText {
            Button { search.showPlaces() } label: {
                Label(text, systemImage: "map.fill").font(.body.weight(.medium)).foregroundStyle(Palette.accentInk)
                    .frame(minHeight: 50)
            }
            .buttonStyle(.row).sheetRow()
        }
    }

    @ViewBuilder private func note(_ message: SearchSession.Message) -> some View {
        switch message {
        case .searching:
            HStack(spacing: 12) { ProgressView().id(search.typed); Text("Searching…").foregroundStyle(.secondary) }.frame(minHeight: 56)
        case .noResults:
            SheetNote("No results", detail: Text("Check the spelling, or try a stop, an address or a kind of place."), symbol: "magnifyingglass")
        case .noConnection:
            SheetNote("No connection", detail: Text("The search works again once you’re online."), symbol: "wifi.slash") { again }
        case .unavailable:
            SheetNote("Search unavailable", symbol: "exclamationmark.magnifyingglass") { again }
        }
    }

    private var again: some View { Button("Try again") { search.searchAgain() }.buttonStyle(.chip()) }
}

/// Home, Work or a starred place the typed text names.
private struct SavedRow: View {
    let place: SavedPlace
    @Environment(SearchStore.self) private var search

    var body: some View {
        Button { search.pick(saved: place) } label: { RowLabel(title: place.title, subtitle: place.detail, icon: place.searchIcon) }
        .buttonStyle(.row)
        .accessibilityInputLabels([place.title])
        .accessibilityActions { SavedPlaceActions(place: place) }
        .contextMenu {
            SavedPlaceActions(place: place)
            Button("Fill in the search box", systemImage: "arrow.up.left") { search.fill(place.p.searchResult) }
        }
        .swipeActions { Button("Remove", systemImage: "trash", role: .destructive) { search.removeSaved(place) }.tint(Palette.alertGround) }
    }
}

/// Where the places come from.
struct PlaceAttribution: View {
    /// Whose photo is shown with them.
    var photo: PhotoCredit?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Places © OpenStreetMap contributors").foregroundStyle(.secondary).padding(.vertical, 10)
            if let photo {
                Link(destination: photo.page) {
                    Text("Photo: \(photo.name)").multilineTextAlignment(.leading).frame(minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }
                .foregroundStyle(Palette.accentInk)
            }
        }
        .font(.caption)
    }
}

/// "Show more…" under a list.
struct MoreRowStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.felt().buttonStyle(MoreRowLook()) }
}

private struct MoreRowLook: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.subheadline.weight(.medium)).foregroundStyle(Palette.accentInk)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.5 : 1)
    }
}

extension PrimitiveButtonStyle where Self == MoreRowStyle {
    static var moreRow: MoreRowStyle { MoreRowStyle() }
}

/// The pages of the search that open over everything: the saved places, and what was searched for.
struct SearchPageScreen: View {
    let page: SearchPage
    @Environment(SearchStore.self) private var search

    var body: some View {
        NavigationStack {
            Group {
                switch page {
                case .saved: SavedPlacesScreen()
                case .history: SearchHistoryScreen()
                }
            }
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Close", systemImage: "xmark") { search.page = nil } } }
        }
        .searchNotices()
        .presentationDragIndicator(.visible)
    }
}
