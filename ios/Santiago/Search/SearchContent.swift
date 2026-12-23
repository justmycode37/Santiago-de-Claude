import SwiftUI

/// What the search shows under its field: with nothing typed your saved places and journeys, recent and frequent searches and the
/// categories; while typing, saved places, history, categories, stops, addresses and places (src/app/search-pins.ts,
/// saved-places-ui.ts, search-history-ui.ts, categories.ts).
struct SearchContent: View {
    @Environment(SearchStore.self) private var search

    var body: some View {
        List {
            if let role = search.assigning { AssigningHead(role: role).sheetRow(separator: .hidden) }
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

/// While Home, Work or a new favourite waits for a tap on the map: it takes the place of the field, so that it is seen with the
/// sheet down.
struct MapPickHint: View {
    let role: SavedRole
    @Environment(SearchStore.self) private var search

    private var title: LocalizedStringKey {
        switch role {
        case .home: "Tap the map to set your home"
        case .work: "Tap the map to set your work"
        case .fav: "Tap the map to save a place"
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            if search.isNamingSpot {
                ProgressView().accessibilityLabel("Searching…")
            } else {
                Image(systemName: "hand.tap.fill").font(.title3).foregroundStyle(Palette.accentInk).accessibilityHidden(true)
            }
            Text(title).font(.headline).lineLimit(2).minimumScaleFactor(0.7).frame(maxWidth: .infinity, alignment: .leading)
            Button("Cancel") { search.leavePicking() }.buttonStyle(.chip())
        }
        .frame(minHeight: 48)
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 10)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge) // (the sheet is as high as the field)
        .task { AccessibilityNotification.ScreenChanged().post() }
    }
}

/// "Set your home", and the way out.
private struct AssigningHead: View {
    let role: SavedRole
    @Environment(SearchStore.self) private var search

    var body: some View {
        SheetHeading(role.setTitle) { Button("Cancel") { search.cancelAssigning() }.buttonStyle(.borderless).foregroundStyle(Palette.accentInk) }
    }
}

// MARK: - Nothing typed

private struct EmptySearch: View {
    @Environment(SearchStore.self) private var search
    @State private var allTrips = false
    static let tripsShown = 3

    var body: some View {
        if let role = search.assigning {
            Button { search.pickOnMap(role) } label: {
                RowLabel(title: Text("Pick a spot on the map"), icon: SearchIcon(symbol: "hand.tap.fill", tint: .navy))
            }
            .buttonStyle(.row)
            .sheetRow()
            HistorySections()
        } else {
            SheetHeading("Saved places") {
                Button("Edit") { search.page = .saved }.buttonStyle(.borderless).foregroundStyle(Palette.accentInk)
            }
            .sheetRow(separator: .hidden)
            SavedPlacesBar().listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
            trips
            HistorySections()
            CategoryChips().sheetRow(separator: .hidden)
        }
    }

    @ViewBuilder private var trips: some View {
        let trips = search.savedTrips?.list() ?? []
        if !trips.isEmpty {
            SheetHeading("Saved journeys").sheetRow(separator: .hidden)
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
            RowLabel(title: Text(verbatim: trip.title), subtitle: trip.subtitle, icon: SearchIcon(symbol: "bookmark.fill", tint: .rose))
        }
        .buttonStyle(.row)
        .sheetRow()
        .swipeActions { remove.tint(Palette.rose) }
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
            SheetHeading("Recent") {
                if search.assigning == nil { Button("Edit") { search.page = .history }.buttonStyle(.borderless).foregroundStyle(Palette.accentInk) }
            }
            .sheetRow(separator: .hidden)
            ForEach(recent) { HistoryRow(entry: $0).sheetRow() }
            if !frequent.isEmpty {
                SheetHeading("Frequent").sheetRow(separator: .hidden)
                ForEach(frequent) { HistoryRow(entry: $0).sheetRow() }
            }
        }
    }
}

/// A recent search: a place, a category or a trip. While typing, its arrow puts its name into the field.
struct HistoryRow: View {
    let entry: HistoryEntry
    var fills = false
    @Environment(SearchStore.self) private var search
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 0) {
            Button { search.pick(history: entry) } label: { label }
                .buttonStyle(.row)
                .accessibilityActions { actions }
            if fills, !typeSize.isAccessibilitySize, let fill {
                RowIconButton(symbol: "arrow.up.left", label: Text("Fill in the search box"), action: fill).accessibilityHidden(true)
            }
        }
        .swipeActions { remove.tint(Palette.rose) }
        .contextMenu { actions }
    }

    @ViewBuilder private var label: some View {
        switch entry.item {
        case .place(let p): RowLabel(title: Text(verbatim: p.title), subtitle: p.sub, icon: fills ? Self.clock : p.searchResult.icon)
        case .category(let c):
            RowLabel(title: Text(verbatim: SearchWords.string(c.label)), subtitle: "Category",
                     icon: fills ? Self.clock : SearchCategories.fromHistory(c)?.icon ?? SearchKind.other.icon)
        case .trip(let f, let t):
            RowLabel(title: Text(verbatim: "\(f.title) → \(t.title)"), subtitle: "Trip",
                     icon: SearchIcon(symbol: "arrow.triangle.turn.up.right.diamond.fill", tint: .navy))
        }
    }

    private static let clock = SearchIcon(symbol: "clock.arrow.circlepath", tint: .navy)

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
        Button("Remove from history", systemImage: "trash", role: .destructive) { withAnimation { search.history.remove(entry.id) } }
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
        ForEach(session.visible) { FoundRow(result: $0).sheetRow() }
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
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 0) {
            Button { search.pick(saved: place) } label: { RowLabel(title: place.title, subtitle: place.detail, icon: place.searchIcon) }
                .buttonStyle(.row)
                .accessibilityActions { SavedPlaceActions(place: place) }
            if !typeSize.isAccessibilitySize {
                RowIconButton(symbol: "arrow.up.left", label: Text("Fill in the search box")) { search.fill(place.p.searchResult) }.accessibilityHidden(true)
            }
        }
        .contextMenu { SavedPlaceActions(place: place) }
        .swipeActions { Button("Remove", systemImage: "trash", role: .destructive) { search.removeSaved(place) }.tint(Palette.rose) }
    }
}

/// Where the places come from.
struct PlaceAttribution: View {
    var commons = false

    var body: some View {
        Group {
            if commons { Text("Places © OpenStreetMap contributors · Photo: Wikimedia Commons") } else { Text("Places © OpenStreetMap contributors") }
        }
        .font(.caption).foregroundStyle(.secondary).padding(.vertical, 10)
    }
}

/// "Show more…" under a list.
struct MoreRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.subheadline.weight(.medium)).foregroundStyle(Palette.accentInk)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.5 : 1)
    }
}

extension ButtonStyle where Self == MoreRowStyle {
    static var moreRow: MoreRowStyle { MoreRowStyle() }
}
