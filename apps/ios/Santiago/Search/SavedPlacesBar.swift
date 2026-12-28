import SwiftUI

/// Home, Work and the places you starred as chips in one row, as on the web: a small round symbol and the word beside it. A tap goes
/// there. Home and Work offer to be set until they are, and the last one adds another (apps/web/src/app/saved-places-ui.ts).
struct SavedPlacesBar: View {
    /// The way to the page of all of them, at the end.
    var offersEdit = false
    @Environment(SearchStore.self) private var search
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let saved = search.saved
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 20) {
                ForEach([SavedRole.home, .work], id: \.self) { role in
                    if let s = saved.get(role) { item(s) } else {
                        Button { search.startAssigning(role) } label: { SavedPlaceChip(
                            icon: role.icon,
                            title: role == .home ? Text("Set home") : Text("Set work")
                        ) }
                        .buttonStyle(PressFade())
                    }
                }
                ForEach(saved.favs) { item($0) }
                Button { search.startAssigning(.fav) } label: { SavedPlaceChip(
                    icon: SearchIcon(symbol: "plus"),
                    title: Text("Add")
                ) }
                .buttonStyle(PressFade())
                .accessibilityLabel("Add a place")
                if offersEdit, saved.count > 0 {
                    Button { search.page = .saved } label: { SavedPlaceChip(
                        icon: SearchIcon(symbol: "slider.horizontal.3"),
                        title: Text("Edit")
                    ) }
                    .buttonStyle(PressFade())
                    .accessibilityLabel("Edit saved places")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 4)
        }
        .knowsItsDrag()
    }

    private func item(_ s: SavedPlace) -> some View {
        Button { search.pick(saved: s) } label: { SavedPlaceChip(icon: s.searchIcon, title: s.title) }
            .buttonStyle(PressFade())
            .accessibilityValue(s.role == .fav ? Text(verbatim: "") : Text(verbatim: s.label))
            .accessibilityHint(s.role == .fav ? Text("Shows the place") : Text("Plans the way there"))
            .accessibilityActions { SavedPlaceActions(place: s) }
            .contextMenu { SavedPlaceActions(place: s) }
            .transition(still ? .opacity : .scale(scale: 0.8).combined(with: .opacity))
    }
}

/// One of them: a symbol on a very light disc, and its word.
struct SavedPlaceChip: View {
    let icon: SearchIcon
    let title: Text
    @ScaledMetric(relativeTo: .body) private var scale = 1.0

    var body: some View {
        let d = SearchIconView.width(36, scale)
        HStack(spacing: 10) {
            Image(symbol: icon.symbol).font(.system(size: d * 0.44)).frame(width: d, height: d).background(
                Palette.quiet,
                in: Circle()
            ).accessibilityHidden(true)
            title.font(.body.weight(.semibold)).lineLimit(1)
                .fixedSize() // (a name is never cut; the last one runs off the edge)
        }
        .foregroundStyle(.primary)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// What can be done with a saved place: its menu in the bar and in the search.
struct SavedPlaceActions: View {
    let place: SavedPlace
    @Environment(SearchStore.self) private var search

    var body: some View {
        let app = place.p.searchResult.appPlace
        if place.role != .fav { Button("Show on the map", systemImage: "map") { search.select(place.p.searchResult) } }
        else { Button("Directions", systemImage: AppSymbol.directions) { search.plan(to: app) } }
        Button("Start here", systemImage: "location") { search.startHere(app) }
        if app.kind == .stop { Button("Departures", systemImage: "clock") { search.openDepartures(app) } }
        if place.role != .fav { Button("Change", systemImage: "pencil") { search.startAssigning(place.role) } }
        Button("Edit saved places", systemImage: "list.bullet") { search.page = .saved }
        Button("Remove", systemImage: "trash", role: .destructive) { withAnimation { search.removeSaved(place) } }
    }
}
