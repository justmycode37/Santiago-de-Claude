import SwiftUI

/// The sheet's root: the search field; empty, it offers your saved places, recent and frequent searches and the
/// categories; typing, it lists stops, addresses and places (src/app/search.ts, saved-places-ui.ts,
/// search-history-ui.ts, categories.ts).
struct HomeSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @FocusState private var focused: Bool
    @State private var confirmClear = false

    var body: some View {
        VStack(spacing: 0) {
            field
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let notice = search.notice {
                        Label(notice, systemImage: "checkmark.circle.fill")
                            .font(.subheadline).foregroundStyle(Palette.accentInk).padding(.vertical, 6)
                    }
                    content
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .toolbar(.hidden, for: .navigationBar)
        .confirmationDialog("Clear what you searched for?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear search history", role: .destructive) { search.history.clear() }
        } message: {
            Text("Your saved places stay.")
        }
        .task { search.attach(app) }
        .onChange(of: app.path) { _, path in
            if !path.isEmpty { focused = false } // a card or the journeys opened: the keyboard goes
        }
        .onChange(of: focused) { _, isFocused in
            if isFocused { app.detent = .large }
        }
    }

    private var typed: String { search.query.trimmingCharacters(in: .whitespacesAndNewlines) }

    // MARK: The field

    private var field: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(placeholder, text: Binding(get: { search.query }, set: { search.setQuery($0) }))
                .focused($focused)
                .submitLabel(.search)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit { submitTyped(); focused = false; app.detent = .fraction(0.32) }
            if !search.query.isEmpty {
                Button { search.setQuery("") } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .accessibilityLabel("Clear the search")
            }
            if focused {
                Button("Cancel") { focused = false; search.setQuery(""); app.detent = .fraction(0.32) }
                    .font(.body)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 8)
    }

    private var placeholder: String {
        switch search.assigning {
        case .home: return "Search for your home"
        case .work: return "Search for your work"
        default: return "Search places and addresses"
        }
    }

    // MARK: What the sheet shows

    @ViewBuilder private var content: some View {
        if search.pickingOnMap != nil {
            mapPickHint
        } else if !typed.isEmpty {
            typedResults
        } else if let list = search.list {
            PlaceListView(list: list)
        } else {
            emptySearch
        }
    }

    private var mapPickHint: some View {
        VStack(spacing: 12) {
            Image(systemName: "hand.tap.fill").font(.largeTitle).foregroundStyle(Palette.accentInk)
            Text(search.pickingOnMap == .home ? "Tap the map to set your home" : "Tap the map to set your work").font(.headline)
            Button("Cancel") { search.cancelAssigning() }.buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 28)
    }

    // MARK: Nothing typed

    @ViewBuilder private var emptySearch: some View {
        if let role = search.assigning {
            HStack {
                Text(role == .home ? "Set your home" : "Set your work").font(.title3.weight(.semibold))
                Spacer()
                Button("Cancel") { search.cancelAssigning() }
            }
            .padding(.top, 6)
            Button { search.pickOnMap(role) } label: {
                ResultRow(title: "Pick a spot on the map", subtitle: "Tap where you live or work",
                          icon: SearchIcon(symbol: "hand.tap.fill", tint: .navy), accessory: "chevron.right")
            }
            .buttonStyle(.plain)
            historySections(placesOnly: true)
        } else {
            SavedPlacesBar()
            historySections(placesOnly: false)
            CategoryChips()
        }
    }

    @ViewBuilder private func historySections(placesOnly: Bool) -> some View {
        let filter: HistoryLog.Filter = { e in
            if placesOnly, case .place = e.item { return search.saved.notSaved()(e) }
            return !placesOnly && search.saved.notSaved()(e)
        }
        let recent = search.history.recent(4, filter: filter)
        let frequent = search.history.frequent(3, except: recent, filter: filter)
        if !recent.isEmpty {
            SheetHeading(title: "Recent") {
                Button("Clear") { confirmClear = true }.font(.footnote)
            }
            ForEach(recent) { historyRow($0) }
            if !frequent.isEmpty {
                SheetHeading("Frequent")
                ForEach(frequent) { historyRow($0) }
            }
        }
    }

    private func historyRow(_ e: HistoryEntry) -> some View {
        Button { search.pick(history: e) } label: {
            switch e.item {
            case .place(let p):
                ResultRow(title: p.title, subtitle: p.sub, icon: p.searchResult.icon, accessory: "clock.arrow.circlepath")
            case .category(let c):
                ResultRow(title: c.label, subtitle: "The best ones in this area", icon: SearchCategories.fromHistory(c)?.icon ?? SearchKind.other.icon,
                          accessory: "clock.arrow.circlepath")
            case .trip(let f, let t):
                ResultRow(title: "\(f.title) → \(t.title)", subtitle: "Plan this trip", icon: SearchIcon(symbol: "arrow.triangle.turn.up.right.diamond.fill", tint: .navy),
                          accessory: "clock.arrow.circlepath")
            }
        }
        .buttonStyle(.plain)
        .contextMenu { Button("Forget", systemImage: "trash", role: .destructive) { search.history.remove(e.id) } }
    }

    // MARK: Typing

    /// The saved places the typed text names, shown above the results.
    private func savedMatches(_ q: String) -> [SavedPlace] {
        search.assigning == nil ? Array(search.saved.matching(q, 2)) : []
    }

    /// The history rows the typed text names, shown above the results (places only while Home or Work is being set).
    private func historyMatches(_ q: String) -> ArraySlice<HistoryEntry> {
        let inResults = { (p: HistoryPlace) in search.results.contains { HistoryRules.samePlace(p, $0.historyPlace) } }
        return search.history.matching(q, 40) { e in
            switch e.item {
            case .place(let p): return !inResults(p)
            case .category(let c): return search.assigning == nil && search.typedCategory?.key != c.key
            case .trip: return app.from == nil && search.assigning == nil
            }
        }.prefix(2)
    }

    /// Enter: the saved place or history row on top opens first (pickTypedHistory in search-history-ui.ts), else the search.
    private func submitTyped() {
        let q = typed
        if let s = savedMatches(q).first {
            search.pick(saved: s)
        } else if let e = historyMatches(q).first {
            search.pick(history: e)
        } else {
            search.submit()
        }
    }

    @ViewBuilder private var typedResults: some View {
        let q = typed
        let savedMatches = savedMatches(q)
        let entries = historyMatches(q)
        if let role = search.assigning {
            HStack {
                Text(role == .home ? "Set your home" : "Set your work").font(.subheadline.weight(.semibold))
                Spacer()
                Button("Cancel") { search.cancelAssigning() }.font(.subheadline)
            }
            .padding(.vertical, 6)
        }
        ForEach(savedMatches) { s in
            Button { search.pick(saved: s) } label: {
                ResultRow(title: s.label, subtitle: s.role == .fav ? s.p.sub : s.role.name,
                          icon: SavedPlacesBar.icon(for: s.role), accessory: "star.fill")
            }
            .buttonStyle(.plain)
        }
        ForEach(Array(entries)) { historyRow($0) }
        if let c = search.typedCategory, search.assigning == nil {
            Button { search.open(c) } label: {
                ResultRow(title: c.label, subtitle: c.subtitle ?? "The best ones in this area", icon: c.icon, accessory: "chevron.right")
            }
            .buttonStyle(.plain)
        }
        ForEach(search.results) { r in
            Button { search.pick(r) } label: { ResultRow(r) }
                .buttonStyle(.plain)
                .contextMenu { resultMenu(r) }
        }
        if search.results.isEmpty {
            switch search.status {
            case .searching, .idle:
                HStack { ProgressView(); Text("Searching…").foregroundStyle(.secondary) }.padding(.vertical, 16)
            case .done:
                if savedMatches.isEmpty && entries.isEmpty && search.typedCategory == nil {
                    ContentUnavailableView.search(text: q)
                }
            case .unavailable:
                ContentUnavailableView("Search unavailable", systemImage: "wifi.slash", description: Text("Check your connection and try again."))
            }
        } else if search.status == .searching {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 8)
        }
    }

    @ViewBuilder private func resultMenu(_ r: SearchResult) -> some View {
        Button("Directions", systemImage: "arrow.triangle.turn.up.right.diamond") { search.plan(to: r.appPlace) }
        Button("Start from here", systemImage: "location") { app.from = r.appPlace }
        Button("Set as Home", systemImage: "house") { search.setRole(.home, r.appPlace) }
        Button("Set as Work", systemImage: "briefcase") { search.setRole(.work, r.appPlace) }
    }
}
