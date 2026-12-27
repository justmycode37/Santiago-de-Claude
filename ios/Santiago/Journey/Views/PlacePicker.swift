import SwiftUI

/// Which place of the trip a picker edits.
enum TripEnd: Hashable, Identifiable {
    /// A via by its place among the trip's, from 0; the one past the last is one more.
    case from, via(Int), to
    var id: Self { self }
    var isVia: Bool { if case .via = self { true } else { false } }
}

/// Picks one place of the trip: "Your location" for the start, a spot on the map, the saved and recent places, and what the search finds (a
/// session of its own of `SearchStore`).
struct PlacePicker: View {
    let end: TripEnd
    /// Only stations can be a via with this engine.
    var stationsOnly = false
    /// Getting onto a friend's trip, from a start still to be picked.
    var asksForStart = false
    /// It is for Home or Work, and no trip's: only places that are found or were searched for.
    var role: SavedRole?
    /// "Pick a spot on the map": it sets the trip's own end, so only there.
    var offersMap = true
    /// Instead of that: another trip than the planned one waits for the spot.
    var onMap: (() -> Void)?
    /// nil: your location.
    let onPick: (AppPlace?) -> Void

    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var size
    @State private var session: SearchSession?
    @State private var text = ""
    @State private var isActive = true
    /// Enter waits for what the search finds; a row that is tapped or leaving the picker ends that.
    @State private var entering: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            List {
                if text.trimmingCharacters(in: .whitespaces).isEmpty { offered } else if let session { found(session) }
            }
            .listStyle(.plain)
            .softEdges()
            .navigationTitle(Text(title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } } }
            .searchable(text: $text, isPresented: $isActive, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(prompt))
            .onSubmit(of: .search) { submit() }
            .autocorrectionDisabled()
        }
        .onAppear {
            if session == nil { session = search.makeSession(end == .from ? .from : end.isVia ? .via : .to) }
            #if DEBUG
            if case .pick(_, let typed) = JourneyScenes.sheet { text = typed }
            #endif
        }
        .onChange(of: text) { _, now in session?.type(now) }
        .onDisappear { entering?.cancel(); session?.stop() }
        .presentationDetents([.large])
    }

    private var title: LocalizedStringKey { role.map { $0 == .home ? "Home" : "Work" } ?? tripTitle }
    private var tripTitle: LocalizedStringKey { end == .from ? "Starting point" : end.isVia ? "Via stop" : "Destination" }
    private var prompt: LocalizedStringKey {
        if let role { return role == .home ? "Search for your home" : "Search for your work" }
        switch end {
        case .from: return asksForStart ? "Where do you start?" : "Search a start"
        case .via: return stationsOnly ? "Via station" : "Via stop"
        case .to: return "Where to?"
        }
    }

    // MARK: Nothing typed

    @ViewBuilder private var offered: some View {
        if end == .from, app.location.isKnown {
            row(Text("Your location"), icon: SearchIcon(symbol: "location")) { onPick(nil) }
        }
        // (a spot is no station)
        if !stationsOnly, role == nil, offersMap { row(Text("Pick a spot on the map"), icon: SearchIcon(symbol: "hand.tap")) { if let onMap { onMap() } else { search.pickOnMap(.trip(end)) } } }
        let saved = role == nil ? search.saved.list.filter { fits($0.p.searchResult) } : []
        ForEach(saved) { s in
            let r = s.p.searchResult
            row(s.role == .fav ? Text(verbatim: s.label) : Text(LocalizedStringKey(s.role.name)), detail: s.role == .fav && s.name == nil ? r.subtitle : r.title,
                icon: s.role == .home ? SearchIcon(symbol: AppSymbol.house) : s.role == .work ? SearchIcon(symbol: "briefcase") : r.icon) { onPick(r.appPlace) }
        }
        let unsaved = search.saved.notSaved(), stations = stationsOnly
        let recent = search.history.recent(6) { e in if case .place(let p) = e.item { return unsaved(e) && (!stations || p.searchResult.kind == .station) } else { return false } }
        if !recent.isEmpty {
            Section("Recent") {
                ForEach(recent) { e in
                    if case .place(let p) = e.item { row(p.searchResult) }
                }
            }
        }
    }

    private func fits(_ r: SearchResult) -> Bool { !stationsOnly || r.kind == .station }

    // MARK: What is found

    @ViewBuilder private func found(_ s: SearchSession) -> some View {
        if s.isPartial, !s.results.isEmpty { Text(verbatim: s.partialNote).font(.subheadline).foregroundStyle(.secondary).listRowSeparator(.hidden) }
        ForEach(s.results.filter(fits)) { row($0) }
        if s.results.contains(where: \.fromOSM) { Text(verbatim: PlaceSearch.attribution).font(.caption).foregroundStyle(.secondary).listRowSeparator(.hidden) }
        if s.results.isEmpty, let message = s.message {
            Group {
                switch message {
                case .searching: ProgressView().frame(maxWidth: .infinity).padding(.vertical, 28)
                case .noResults: SheetNote("No results", detail: Text("Check the spelling or try another name."), symbol: "magnifyingglass")
                case .noConnection, .unavailable: SheetNote(verbatim: message.text, symbol: message == .noConnection ? "wifi.slash" : "exclamationmark.triangle") {
                    Button("Try again") { s.again() }.buttonStyle(.chip())
                }
                }
            }
            .listRowSeparator(.hidden)
        }
    }

    /// Enter takes the first row.
    private func submit() {
        guard let s = session else { return }
        let asked = text
        entering?.cancel()
        entering = Task {
            await s.searchNow()
            if !Task.isCancelled, text == asked, let r = s.results.first(where: fits) { onPick(r.appPlace); dismiss() }
        }
    }

    private func row(_ r: SearchResult) -> some View { row(Text(verbatim: r.title), detail: r.subtitle, icon: r.icon) { onPick(r.appPlace) } }

    private func row(_ name: Text, detail: String = "", icon: SearchIcon, pick: @escaping () -> Void) -> some View {
        Button { entering?.cancel(); pick(); dismiss() } label: {
            HStack(spacing: 12) {
                SearchIconView(icon: icon, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    name.foregroundStyle(.primary).lineLimit(size.isAccessibilitySize ? 4 : 2)
                    if !detail.isEmpty { Text(verbatim: detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(size.isAccessibilitySize ? 4 : 2) }
                }
            }
            .frame(minHeight: 44)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}
