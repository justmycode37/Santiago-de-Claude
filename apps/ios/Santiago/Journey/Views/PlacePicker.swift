import CoreLocation
import SwiftUI

/// Which place of the trip a picker edits.
enum TripEnd: Hashable, Identifiable {
    /// A via by its place among the trip's, from 0; the one past the last is one more.
    case from, via(Int), to
    var id: Self { self }
    var isVia: Bool { if case .via = self { true } else { false } }
}

/// Picks one place of the trip: "Your location" for the start, a spot on the map, the saved and recent places, and what the search finds (a
/// session of its own of `SearchStore`). It looks as the app's own search: the question, a large field, and the same rows on the card itself.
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
    @State private var session: SearchSession?
    @State private var text = ""
    @FocusState private var isTyping: Bool
    /// Enter waits for what the search finds; a row that is tapped or leaving the picker ends that.
    @State private var entering: Task<Void, Never>?
    /// "Where you are" is being found out, or could not be.
    @State private var here = Here.idle
    private enum Here { case idle, finding, failed }

    var body: some View {
        List {
            if text.trimmingCharacters(in: .whitespaces).isEmpty { offered } else if let session { found(session) }
        }
        .sheetList(hasHead: true)
        .scrollDismissesKeyboard(.immediately)
        .cardHead {
            VStack(spacing: 6) {
                SheetHeader(Text(title), onClose: { dismiss() })
                SheetSearchField(prompt, text: $text, isTyping: $isTyping, symbol: symbol, isLarge: true)
                    .onSubmit { submit() }.padding(
                        .horizontal,
                        20
                    ).padding(.bottom, 10)
            }
        }
        .onAppear {
            isTyping = true
            if session == nil { session = search.makeSession(end == .from ? .from : end.isVia ? .via : .to) }
            #if DEBUG
                if case .pick(_, let typed) = JourneyScenes.sheet { text = typed }
            #endif
        }
        .onChange(of: text) { _, now in session?.type(now) }
        .task(id: here == .finding) { if here == .finding { await findHere() } }
        .onDisappear { entering?.cancel(); session?.stop() }
        .presentationDetents([.large])
    }

    private var title: LocalizedStringKey {
        role.map { $0 == .home ? "Where do you live?" : "Where do you work?" } ?? tripTitle
    }
    private var symbol: String { role.map { $0 == .home ? AppSymbol.house : "briefcase" } ?? "magnifyingglass" }
    private var tripTitle: LocalizedStringKey {
        end == .from ? "Starting point" : end.isVia ? "Via stop" : "Destination"
    }
    private var prompt: LocalizedStringKey {
        if role != nil { return "Stop, place or address" }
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
        if !stationsOnly, role == nil, offersMap { row(
            Text("Pick a spot on the map"),
            icon: SearchIcon(symbol: "hand.tap")
        ) { if let onMap { onMap() } else { search.pickOnMap(.trip(end)) } } }
        // (whoever sets the app up at home, or at work, is there)
        if role != nil, app.location.isAuthorized || app.location.authorization == .notDetermined {
            Button { here = .finding } label: {
                RowLabel(
                    title: Text("Where you are"),
                    subtitle: here == .idle ? "" : here == .finding ?
                        String(localized: "Finding your current location…") : String(localized: "No location found"),
                    icon: SearchIcon(symbol: "location")
                )
            }
            .buttonStyle(.row)
            .disabled(here == .finding)
            .sheetRow()
        }
        let saved = role == nil ? search.saved.list.filter { fits($0.p.searchResult) } : []
        ForEach(saved) { s in
            let r = s.p.searchResult
            row(
                s.role == .fav ? Text(verbatim: s.label) : Text(LocalizedStringKey(s.role.name)),
                detail: s.role == .fav && s.name == nil ? r.subtitle : r.title,
                icon: s.role == .home ? SearchIcon(symbol: AppSymbol.house) : s
                    .role == .work ? SearchIcon(symbol: "briefcase") : r.icon
            ) { onPick(r.appPlace) }
        }
        let unsaved = search.saved.notSaved(), stations = stationsOnly
        let recent = search.history
            .recent(6) { e in
                if case .place(let p) = e.item { return unsaved(e) && (!stations || p.searchResult.kind == .station) }
                else { return false }
            }
        if !recent.isEmpty {
            LargeHeading("Recent").sheetRow()
            ForEach(recent) { e in
                if case .place(let p) = e.item { row(p.searchResult) }
            }
        }
    }

    private func fits(_ r: SearchResult) -> Bool {
        !stationsOnly || r.kind == .station
    }
    private func rows(_ s: SearchSession) -> [SearchResult] {
        Self.ordered(s.results.filter(fits), for: role)
    }

    /// Nobody lives in a supermarket: for Home the addresses and stops come before the shops of that street.
    static func ordered(_ all: [SearchResult], for role: SavedRole?) -> [SearchResult] {
        guard role == .home else { return all }
        let homes: Set<SearchKind> = [.address, .city, .postcode, .station]
        return all.filter { homes.contains($0.kind) } + all.filter { !homes.contains($0.kind) }
    }

    /// Asks for the location if nobody has yet, waits for a fix good enough for a house, and takes its address.
    private func findHere() async {
        let service = app.location
        service.want([.way], for: "picker")
        defer { service.want([], for: "picker") }
        service.start()
        while service.authorization == .notDetermined,
              !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
        let end = ContinuousClock.now + .seconds(10)
        var fix: CLLocation?
        while .now < end, !Task.isCancelled {
            fix = service.goodFix
            if let fix, fix.horizontalAccuracy <= 35 { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        guard !Task.isCancelled else { return }
        guard let fix, fix.horizontalAccuracy <= 100, let place = await search.spot(at: fix.coordinate) else {
            Haptics.play(.warning)
            return here = .failed
        }
        guard !Task.isCancelled else { return }
        onPick(place)
        dismiss()
    }

    // MARK: What is found

    @ViewBuilder private func found(_ s: SearchSession) -> some View {
        if s.isPartial,
           !s.results.isEmpty
        { Text(verbatim: s.partialNote).font(.subheadline).foregroundStyle(.secondary).sheetRow(
            top: 4,
            bottom: 4
        ) }
        ForEach(rows(s)) { row($0) }
        if s.results
            .contains(where: \.fromOSM)
        {
            Text(verbatim: PlaceSearch.attribution).font(.caption).foregroundStyle(.secondary).sheetRow(top: 8)
        }
        if s.results.isEmpty, let message = s.message {
            Group {
                switch message {
                case .searching: ProgressView().frame(maxWidth: .infinity).padding(.vertical, 28)
                case .noResults: SheetNote(
                        "No results",
                        detail: Text("Check the spelling or try another name."),
                        symbol: "magnifyingglass"
                    )
                case .noConnection, .unavailable: SheetNote(
                        verbatim: message.text,
                        symbol: message == .noConnection ? "wifi.slash" : "exclamationmark.triangle"
                    ) {
                        Button("Try again") { s.again() }.buttonStyle(.chip())
                    }
                }
            }
            .sheetRow()
        }
    }

    /// Enter takes the first row.
    private func submit() {
        guard let s = session else { return }
        let asked = text
        entering?.cancel()
        entering = Task {
            await s.searchNow()
            if !Task.isCancelled, text == asked, let r = rows(s).first { onPick(r.appPlace); dismiss() }
        }
    }

    private func row(_ r: SearchResult)
        -> some View
    {
        row(Text(verbatim: r.title), detail: r.subtitle, icon: r.icon) { onPick(r.appPlace) }
    }

    private func row(_ name: Text, detail: String = "", icon: SearchIcon, pick: @escaping () -> Void) -> some View {
        Button { entering?.cancel(); pick(); dismiss() } label: { RowLabel(
            title: name,
            subtitle: detail,
            icon: icon,
            lines: 2
        ) }
        .buttonStyle(.row)
        .sheetRow()
    }
}
