import SwiftUI

/// Home, Work and the places you starred as chips in one row (`.saved-chips`). A tap goes there. Home and Work offer to be set until they are
/// (src/app/saved-places-ui.ts).
struct SavedChips: View {
    /// On the home sheet the chips have no ground.
    var isHome = false
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search

    var body: some View {
        let saved = search.saved
        FadingRow(spacing: isHome ? 14 : 8, insets: isHome ? EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16) : EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12)) {
            ForEach([SavedRole.home, .work], id: \.self) { role in
                if let s = saved.get(role) { item(s) } else {
                    Button { search.startAssigning(role) } label: {
                        IconChip(icon: role.icon, title: role == .home ? Text("Set home") : Text("Set work"), look: isHome ? .home : .ghost)
                    }
                    .contextMenu { EditSavedPlaces() }
                }
            }
            ForEach(saved.favs) { item($0) }
        }
        .buttonStyle(IconChipStyle())
    }

    private func item(_ s: SavedPlace) -> some View {
        Button { search.pick(saved: s) } label: {
            IconChip(icon: s.searchIcon, title: s.title, look: isHome ? .home : .plain).lineLimit(1).modifier(AtMost(width: app.screen.size.width * 0.6))
        }
        .accessibilityValue(s.role == .fav ? Text(verbatim: "") : Text(verbatim: s.label))
        .accessibilityHint(s.role == .fav ? Text("Shows the place") : Text("Plans the way there"))
        .accessibilityActions { SavedPlaceActions(place: s) }
        .contextMenu { SavedPlaceActions(place: s) }
    }

    /// As wide as it is, but no wider than this.
    private struct AtMost: ViewModifier {
        let width: CGFloat
        func body(content: Content) -> some View { ViewThatFits(in: .horizontal) { content.fixedSize(horizontal: true, vertical: false); content }.frame(maxWidth: width).fixedSize(horizontal: true, vertical: false) }
    }
}

private struct EditSavedPlaces: View {
    @Environment(SearchStore.self) private var search
    var body: some View { Button("Edit saved places", systemImage: "list.bullet") { search.page = .saved } }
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
        EditSavedPlaces()
        Button("Remove", systemImage: "trash", role: .destructive) { withAnimation { search.removeSaved(place) } }
    }
}
