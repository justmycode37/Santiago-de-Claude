import SwiftUI

/// What the search shows under its field (index.html `.results`): with nothing typed your saved places and journeys, recent and frequent
/// searches and the categories; while typing, what matches (src/app/search-pins.ts, saved-places-ui.ts, search-history-ui.ts,
/// categories.ts). As high as what is in it, down to the keyboard.
struct SearchContent: View {
    @Environment(SearchStore.self) private var search

    /// (a stop on the way is only searched for; what the field said already is not looked for again)
    private var isEmpty: Bool { search.isUntouched || search.typed.isEmpty && search.field == .via && search.assigning == nil }

    var body: some View {
        if !isEmpty {
            FoundList(isTyped: !search.typed.isEmpty)
                .id(search.typed.isEmpty) // (what is typed is shown from its top)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .circular))
            .surface(in: RoundedRectangle(cornerRadius: 18, style: .circular))
            .task(id: TypedSearch.announcement(search)) {
                // what came is said once the typing rests
                guard let said = TypedSearch.announcement(search), (try? await Task.sleep(for: .milliseconds(900))) != nil else { return }
                AccessibilityNotification.Announcement(said).post()
            }
        }
    }
}

/// As high as its rows. (Each has a height of its own: while one goes and the other comes, what goes would set that of what comes.)
private struct FoundList: View {
    let isTyped: Bool
    @State private var height: CGFloat = 0

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                if isTyped { TypedSearch() } else { EmptySearch() }
            }
            .padding(.vertical, 4)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .frame(maxHeight: height)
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
                    .background(Palette.pressed, in: Capsule(style: .circular))
                    .contentShape(Rectangle().inset(by: -9))
            }
            .buttonStyle(PressFade())
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .padding(.vertical, 5)
        .surface(Palette.barBg, in: Capsule(style: .circular))
        .task { AccessibilityNotification.ScreenChanged().post() }
    }
}

// MARK: - Nothing typed

private struct EmptySearch: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search

    var body: some View {
        if let role = search.assigning {
            SearchHead(role == .home ? "Set your home" : role == .work ? "Set your work" : "Save a place") { HeadButton("Cancel") { search.cancelAssigning() } }
            SearchOffer(Text("Pick a spot on the map"), WebIcon.Kind.address) { search.pickOnMap(.saved(role)) }
        } else {
            SavedChips().padding(.top, 8).padding(.bottom, 4)
            if search.field == .to { SavedTripRows() }
        }
        HistorySections()
        if search.field == .to, search.assigning == nil, app.to == nil { CategoryChips() }
    }
}

/// The small head of a part of the list (`.hist-head`), with a button at its end.
struct SearchHead<End: View>: View {
    let title: LocalizedStringKey
    let end: End

    init(_ title: LocalizedStringKey, @ViewBuilder end: () -> End) { (self.title, self.end) = (title, end()) }

    var body: some View {
        HStack(spacing: 8) {
            Text(title).type(12, 600, tracking: 0.24).textCase(.uppercase).foregroundStyle(Palette.barSecondary).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            end
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .frame(minHeight: 44)
    }
}

extension SearchHead where End == EmptyView {
    init(_ title: LocalizedStringKey) { self.init(title) { EmptyView() } }
}

private struct HeadButton: View {
    let title: LocalizedStringKey
    var tint = Palette.accentInk
    let action: () -> Void

    init(_ title: LocalizedStringKey, tint: Color = Palette.accentInk, action: @escaping () -> Void) { (self.title, self.tint, self.action) = (title, tint, action) }

    var body: some View {
        Button(action: action) {
            Text(title).type(13, 600).foregroundStyle(tint).contentShape(Rectangle().inset(by: -14))
        }
        .buttonStyle(.words)
    }
}

/// A row in the middle of the list that is something to do (`.on-map`, `.more`).
struct SearchOffer: View {
    let title: Text
    var icon: WebIcon?
    let action: () -> Void

    init(_ title: Text, _ icon: WebIcon? = nil, action: @escaping () -> Void) { (self.title, self.icon, self.action) = (title, icon, action) }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon { Icon(icon, size: 17, line: 2.2) }
                title.type(15, icon == nil ? 500 : 600)
            }
            .foregroundStyle(icon == nil ? Palette.barSecondary : Palette.accentInk)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.row(bleed: 0))
    }
}

/// The journeys you saved: the next three of them, or all.
private struct SavedTripRows: View {
    @Environment(SearchStore.self) private var search
    @State private var showsAll = false
    private static let shown = 3

    var body: some View {
        let trips = search.savedTrips?.list() ?? []
        if !trips.isEmpty {
            SearchHead("Saved journeys") {
                if trips.count > Self.shown { HeadButton(showsAll ? "Show fewer" : "Show all") { showsAll.toggle() } }
            }
            ForEach(showsAll ? trips : Array(trips.prefix(Self.shown))) { trip in
                ResultRow(label: RowLabel(title: Text(verbatim: trip.title), subtitle: trip.subtitle, icon: .journey), name: trip.title, about: trip.subtitle, margin: 0) {
                    search.openTrip(trip)
                } ends: { RemoveButton(label: "Remove from saved journeys") { search.removeTrip(trip) } }
            }
        }
    }
}

/// The cross at the end of a kept row.
private struct RemoveButton: View {
    let label: LocalizedStringKey
    let action: () -> Void
    var body: some View { RowButton(icon: WebIcon.Search.remove, size: 16, label: Text(label), action: action).padding(.leading, -4) }
}

/// "Recent" and "Frequent".
private struct HistorySections: View {
    @Environment(SearchStore.self) private var search
    /// "Clear" was tapped once: the next tap within a few seconds does it.
    @State private var isArmed = false

    var body: some View {
        let filter = search.historyFilter
        let recent = search.history.recent(4, filter: filter)
        let frequent = search.history.frequent(3, except: recent, filter: filter)
        if !recent.isEmpty {
            SearchHead("Recent") {
                HeadButton(isArmed ? "Clear recent searches?" : "Clear", tint: isArmed ? Palette.pinRed : Palette.accentInk) {
                    if isArmed { search.history.clear() }
                    isArmed.toggle()
                }
                .task(id: isArmed) { if isArmed, (try? await Task.sleep(for: .seconds(4))) != nil { isArmed = false } }
            }
            ForEach(recent) { HistoryRow(entry: $0) }
            if !frequent.isEmpty {
                SearchHead("Frequent")
                ForEach(frequent) { HistoryRow(entry: $0) }
            }
        }
    }
}

/// A recent search: a place, a category or a trip. While typing (`fills`) the arrow puts a place's name into the field.
struct HistoryRow: View {
    let entry: HistoryEntry
    var fills = false
    @Environment(SearchStore.self) private var search

    var body: some View {
        let (title, subtitle, icon) = said
        ResultRow(label: RowLabel(title: Text(line: title), subtitle: subtitle, icon: fills ? .recent : icon), name: title, about: SearchWords.line(subtitle), margin: 0) {
            search.pick(history: entry)
        } ends: {
            RemoveButton(label: "Remove from history") { search.removeRecent(entry) }
            if fills, case .place(let p) = entry.item { FillButton { search.fill(p.searchResult) } }
        }
        .contextMenu { if search.assigning == nil, case .place(let p) = entry.item { PlaceActions(place: p.searchResult.appPlace) } }
    }

    private var said: (title: String, subtitle: String, icon: SearchIcon) {
        switch entry.item {
        case .place(let p): (p.title, p.sub, p.searchResult.icon)
        case .category(let c): (SearchWords.string(c.label), "Category", SearchCategories.fromHistory(c)?.icon ?? SearchKind.other.icon)
        case .trip(let from, let to): ("\(from.title) → \(to.title)", "Trip", .trip)
        }
    }
}

// MARK: - Typing

private struct TypedSearch: View {
    @Environment(SearchStore.self) private var search

    var body: some View {
        let session = search.session, found = session.visible.filter(search.fits), history = search.historyMatches, saved = search.savedMatches
        if session.isPartial {
            Text(verbatim: SearchWords.string(session.partialNote)).type(13).foregroundStyle(Palette.barSecondary)
                .padding(.horizontal, 16).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .bottom) { Palette.hair.frame(height: 1) }
        }
        if let c = search.typedCategory, search.assigning == nil {
            let about = c.subtitle ?? "The best ones in this area", title = SearchWords.string(c.label)
            ResultRow(label: RowLabel(title: Text(verbatim: title), subtitle: about, icon: c.icon), name: title, about: SearchWords.line(about)) { search.open(c) }
        }
        ForEach(saved) { SavedRow(place: $0) }
        ForEach(history) { HistoryRow(entry: $0, fills: true) }
        ForEach(search.lines) { line in
            ResultRow(label: RowLabel(title: Text(verbatim: line.title), subtitle: Text(line: line.subtitle)) {
                LineBadge(ShownLine(line.line, to: line.headsigns.first ?? ""), size: .large).frame(minWidth: 36, minHeight: 36)
            }, name: line.title, about: line.subtitle) { search.choose(line) }
        }
        if session.results.isEmpty, search.lines.isEmpty, let message = session.message, message != .noResults || !Self.findsCategory(search),
           search.typed.count > 1 || saved.isEmpty && history.isEmpty {
            Text(verbatim: message.text).type(15).foregroundStyle(Palette.barSecondary)
                .padding(.horizontal, 16).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
        }
        if session.placeCategory != nil { onMap }
        ForEach(found) { FoundRow(result: $0) }
        if session.placeCategory == nil { onMap }
        if session.hasMore { SearchOffer(Text("Show more…")) { session.isExpanded = true } }
        if found.contains(where: \.fromOSM) { PlaceAttribution().foregroundStyle(Palette.barSecondary).padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 8) }
    }

    /// (a kind of place that is found is a result: "No results" under it would not be true)
    private static func findsCategory(_ search: SearchStore) -> Bool { search.typedCategory != nil && search.assigning == nil }

    /// "5 results", or why there are none.
    static func announcement(_ search: SearchStore) -> String? {
        let session = search.session, n = session.results.count
        guard session.isDone, !search.typed.isEmpty else { return nil }
        if n == 0, session.message == .noResults, findsCategory(search) { return nil }
        let said = n == 0 ? session.message.map { SearchWords.string($0.text) } : n == 1 ? String(localized: "1 result") : String(localized: "\(n) results")
        return [said, session.isPartial ? SearchWords.string(session.partialNote) : nil].compactMap(\.self).joined(separator: ". ")
    }

    @ViewBuilder private var onMap: some View {
        if let text = search.showPlacesText { SearchOffer(Text(verbatim: text), WebIcon.Search.onMap) { search.showPlaces() } }
    }
}

/// Home, Work or a starred place the typed text names.
private struct SavedRow: View {
    let place: SavedPlace
    @Environment(SearchStore.self) private var search

    var body: some View {
        ResultRow(label: RowLabel(title: place.title, subtitle: place.detail, icon: place.searchIcon), name: place.role == .fav ? place.label : AppText.string(place.role.name), about: SearchWords.line(place.detail)) {
            search.pick(saved: place)
        }
        .contextMenu {
            SavedPlaceActions(place: place)
            Button("Fill in the search box", systemImage: "arrow.up.left") { search.fill(place.p.searchResult) }
        }
    }
}

/// Where the places come from (`.attr`, `.ps-attr`), and whose photo is shown with them.
struct PlaceAttribution: View {
    var photo: PhotoCredit?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) { words }
            VStack(spacing: 0) { words }
        }
        .type(11)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var words: some View {
        Text("Places © OpenStreetMap contributors")
        if let photo {
            Text(verbatim: " · ").accessibilityHidden(true)
            Link(destination: photo.page) { Text("Photo: \(photo.name)").contentShape(Rectangle().inset(by: -14)) }
        }
    }
}

/// The page of the search that opens over everything: the saved places.
struct SearchPageScreen: View {
    let page: SearchPage
    @Environment(SearchStore.self) private var search

    var body: some View {
        NavigationStack {
            Group { switch page { case .saved: SavedPlacesScreen() } }
                .toolbar { ToolbarItem(placement: .topBarTrailing) { PageClose(label: "Close") { search.page = nil } }.sharedBackgroundVisibility(.hidden) }
        }
        .searchNotices()
        .presentationDragIndicator(.visible)
    }
}
