import SwiftUI

/// What the search shows under its field: with nothing typed your saved places, recent and frequent searches and the
/// categories; while typing, saved places, history, categories, stops, addresses and places (src/app/search.ts,
/// saved-places-ui.ts, search-history-ui.ts, categories.ts).
struct SearchContent: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(PlacesStore.self) private var places
    @State private var confirmClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if search.pickingOnMap != nil {
                mapPickHint
            } else if !search.typed.isEmpty {
                typedResults
            } else {
                emptySearch
            }
        }
        .onAppear { search.use(places) }
        .confirmationDialog("Clear what you searched for?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear search history", role: .destructive) { search.history.clear() }
        } message: {
            Text("Your saved places stay.")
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
            historySections
        } else {
            SavedPlacesBar()
            historySections
            CategoryChips()
        }
    }

    @ViewBuilder private var historySections: some View {
        let filter = search.historyFilter
        let recent = search.history.recent(4, filter: filter)
        let frequent = search.history.frequent(3, except: recent, filter: filter)
        if !recent.isEmpty {
            SheetHeading("Recent") {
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
                ResultRow(title: c.label, subtitle: "Category", icon: SearchCategories.fromHistory(c)?.icon ?? SearchKind.other.icon,
                          accessory: "clock.arrow.circlepath")
            case .trip(let f, let t):
                ResultRow(title: "\(f.title) → \(t.title)", subtitle: "Trip", icon: SearchIcon(symbol: "arrow.triangle.turn.up.right.diamond.fill", tint: .navy),
                          accessory: "clock.arrow.circlepath")
            }
        }
        .buttonStyle(.plain)
        .contextMenu { Button("Forget", systemImage: "trash", role: .destructive) { search.history.remove(e.id) } }
    }

    // MARK: Typing

    @ViewBuilder private var typedResults: some View {
        let savedMatches = search.savedMatches
        let entries = search.historyMatches, session = search.session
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
                ResultRow(title: s.role == .fav ? s.label : s.role.name, subtitle: s.role == .fav && s.name == nil ? s.p.sub : s.p.title,
                          icon: SavedPlacesBar.icon(for: s.role), accessory: "star.fill")
            }
            .buttonStyle(.plain)
        }
        ForEach(entries) { historyRow($0) }
        if let c = search.typedCategory, search.assigning == nil {
            Button { search.open(c) } label: {
                ResultRow(title: c.label, subtitle: c.subtitle ?? "The best ones in this area", icon: c.icon, accessory: "chevron.right")
            }
            .buttonStyle(.plain)
        }
        ForEach(search.lines) { l in
            Button { search.choose(l) } label: {
                ResultRow(title: l.title, subtitle: l.subtitle, icon: SearchKind.station.icon, accessory: "chevron.right")
            }
            .buttonStyle(.plain)
        }
        if session.isPartial { Text(session.partialNote).font(.footnote).foregroundStyle(.secondary).padding(.vertical, 6) }
        if session.placeCategory != nil { showPlacesRow }
        ForEach(session.visible) { r in
            Button { search.pick(r) } label: { ResultRow(r) }
                .buttonStyle(.plain)
                .contextMenu { resultMenu(r) }
        }
        if session.placeCategory == nil { showPlacesRow }
        if session.hasMore {
            Button("Show more…") { session.isExpanded = true }.font(.subheadline).padding(.vertical, 10)
        }
        if session.visible.contains(where: \.fromOSM) {
            Text(PlaceSearch.attribution).font(.caption2).foregroundStyle(.tertiary).padding(.top, 8)
        }
        if session.results.isEmpty, search.lines.isEmpty, let message = session.message {
            if message == .searching {
                HStack { ProgressView(); Text(message.text).foregroundStyle(.secondary) }.padding(.vertical, 16)
            } else {
                Text(message.text).foregroundStyle(.secondary).padding(.vertical, 16)
            }
        }
    }

    @ViewBuilder private var showPlacesRow: some View {
        if let text = search.showPlacesText {
            Button { search.showPlaces() } label: { Label(text, systemImage: "map").font(.subheadline.weight(.medium)) }.padding(.vertical, 10)
        }
    }

    @ViewBuilder private func resultMenu(_ r: SearchResult) -> some View {
        Button("Fill in the search box", systemImage: "arrow.up.backward") { search.fill(r) }
        Button("Directions", systemImage: "arrow.triangle.turn.up.right.diamond") { search.plan(to: r.appPlace) }
        Button("Start from here", systemImage: "location") { app.from = r.appPlace }
        Button("Set as Home", systemImage: "house") { search.setRole(.home, r.appPlace) }
        Button("Set as Work", systemImage: "briefcase") { search.setRole(.work, r.appPlace) }
    }
}
