import SwiftUI

/// Your saved places: Home, Work, the starred ones in your order, and saved journeys. Opened from Settings and from the search
/// (apps/web/src/app/saved-places-ui.ts, "Saved places" in Settings). What is removed can be brought back for a few seconds.
struct SavedPlacesScreen: View {
    @Environment(SearchStore.self) private var search
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var edited: SavedPlace?

    var body: some View {
        let favs = search.saved.favs, trips = search.savedTrips?.list() ?? []
        GroupedList {
            Section {
                ForEach([SavedRole.home, .work], id: \.self) { role($0).groupedRow() }
            }
            Section {
                ForEach(favs) { fav($0).groupedRow() }
                    .onDelete { at in at.map { favs[$0] }.forEach { search.removeSaved($0) } }
                    .onMove { from, to in
                        var ids = favs.map(\.id)
                        ids.move(fromOffsets: from, toOffset: to)
                        search.saved.order(ids)
                    }
                if favs.count < SavedLog.maxFavs {
                    Button("Add a place", systemImage: "plus") { search.assignFromPage(.fav) }
                        .foregroundStyle(Palette.accentInk)
                }
            } header: {
                editable("Starred places", hasButton: !favs.isEmpty)
            } footer: {
                Text("Kept on this device. Clearing the search history keeps them.")
            }
            if !trips.isEmpty {
                Section {
                    ForEach(trips) { t in
                        Button { search.openTrip(t) } label: {
                            RowLabel(
                                title: Text(verbatim: t.title),
                                subtitle: t.subtitle,
                                icon: SearchIcon(symbol: "bookmark")
                            )
                        }
                        .buttonStyle(.row)
                        .groupedRow()
                    }
                    .onDelete { at in at.map { trips[$0] }.forEach { search.removeTrip($0) } }
                } header: {
                    editable("Saved journeys", hasButton: favs.isEmpty)
                }
            }
        }
        .navigationTitle(Text("Saved places"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $edited) { SavedPlaceEditor(place: $0) }
        .searchNotices()
    }

    /// (as "Recent" in the search: beside the screen's title there is no room for it in German)
    private func editable(_ title: LocalizedStringKey, hasButton: Bool) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { Text(title); Spacer(minLength: 0); if hasButton { edit } }
            VStack(alignment: .leading, spacing: 10) { Text(title); if hasButton { edit.padding(.bottom, 10) } }
        }
    }
    private var edit: some View {
        EditButton().buttonStyle(.words).font(.body).foregroundStyle(Palette.accentInk).frame(minHeight: 44)
            .contentShape(Rectangle()).padding(
                .vertical,
                -10
            )
    }

    @ViewBuilder private func role(_ role: SavedRole) -> some View {
        // (large text needs the whole width: its button goes below)
        let row = typeSize
            .isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) :
            AnyLayout(HStackLayout(spacing: 12))
        if let s = search.saved.get(role) {
            row {
                RowLabel(title: Text(role.word), subtitle: s.p.title, icon: role.icon)
                Button { search.assignFromPage(role) } label: {
                    Text("Change").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.words).foregroundStyle(Palette.accentInk)
                .accessibilityLabel(role == .home ? Text("Change home") : Text("Change work"))
            }
            .swipeActions {
                Button("Remove", systemImage: "trash", role: .destructive) { search.removeSaved(s) }
                    .tint(Palette.alertGround)
            }
            .contextMenu {
                Button("Change", systemImage: "pencil") { search.assignFromPage(role) }
                Button("Remove", systemImage: "trash", role: .destructive) { search.removeSaved(s) }
            }
        } else {
            row {
                RowLabel(title: Text(role.word), subtitle: "Not set", icon: role.icon)
                Button { search.assignFromPage(role) } label: {
                    Text("Set").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.words).foregroundStyle(Palette.accentInk)
                .accessibilityLabel(role == .home ? Text("Set home") : Text("Set work"))
            }
        }
    }

    private func fav(_ s: SavedPlace) -> some View {
        Button { edited = s } label: {
            HStack(spacing: 8) {
                RowLabel(title: s.title, subtitle: s.detail, icon: s.searchIcon)
                Image(systemName: "pencil").font(.subheadline).foregroundStyle(.secondary).accessibilityHidden(true)
            }
        }
        .buttonStyle(.row)
        .accessibilityHint("Name and symbol")
        .contextMenu {
            Button("Name and symbol", systemImage: "pencil") { edited = s }
            Button("Remove", systemImage: "trash", role: .destructive) { search.removeSaved(s) }
        }
    }
}

/// A starred place's own name and symbol.
struct SavedPlaceEditor: View {
    let place: SavedPlace
    @Environment(SearchStore.self) private var search
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var icon: String
    @ScaledMetric(relativeTo: .body) private var cell = 52.0

    init(place: SavedPlace) {
        self.place = place
        _name = State(initialValue: place.label)
        _icon = State(initialValue: place.icon ?? SavedIcon.star)
    }

    var body: some View {
        NavigationStack {
            GroupedList {
                Section {
                    TextField(text: $name, prompt: Text(verbatim: place.p.title)) { Text("Name") }
                        .submitLabel(.done)
                        .onSubmit(save)
                        .onChange(of: name) { _, new in
                            if new.count > SavedLog.maxName { name = String(new.prefix(SavedLog.maxName)) }
                        }
                } header: {
                    Text("Name")
                } footer: {
                    PartsText([place.p.title, SearchWords.line(place.p.sub)].filter { !$0.isEmpty }
                        .joined(separator: " · "))
                }
                Section {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: min(cell, 84)), spacing: 8)], spacing: 8) {
                        ForEach(SavedIcon.all, id: \.self) { symbol in choice(symbol) }
                    }
                    .padding(.vertical, 6)
                } header: {
                    Text("Symbol")
                }
                Section {
                    Button("Remove", role: .destructive) { dismiss(); search.removeSaved(place) }
                        .foregroundStyle(Palette.alert)
                }
            }
            .navigationTitle(Text("Saved place"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save) }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func choice(_ symbol: String) -> some View {
        Button { icon = symbol } label: {
            Image(systemName: SavedIcon.outline(symbol))
                .font(.system(size: 20))
                .foregroundStyle(symbol == icon ? AnyShapeStyle(Palette.accentInk) : AnyShapeStyle(.primary))
                .frame(width: 46, height: 46)
                .background(
                    symbol == icon ? AnyShapeStyle(Palette.accent.opacity(0.18)) : AnyShapeStyle(.fill.tertiary),
                    in: Circle()
                )
        }
        .buttonStyle(PressFade())
        .accessibilityLabel(Text(verbatim: SavedIcon.name(symbol)))
        .accessibilityAddTraits(symbol == icon ? .isSelected : [])
        .haptic(.select, trigger: icon) { _, new in new == symbol }
    }

    private func save() {
        search.saved.rename(place.id, name)
        search.saved.setIcon(place.id, icon)
        Haptics.play(.success)
        dismiss()
    }
}
