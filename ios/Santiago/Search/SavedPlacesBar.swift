import SwiftUI

/// Home, Work and the places you starred in a row of round icons, as Apple Maps' favourites: a tap goes there. Home and Work offer
/// to be set until they are, and the last one adds another (src/app/saved-places-ui.ts).
struct SavedPlacesBar: View {
    @Environment(SearchStore.self) private var search
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let saved = search.saved
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 2) {
                ForEach([SavedRole.home, .work], id: \.self) { role in
                    if let s = saved.get(role) { item(s) } else {
                        Button { search.startAssigning(role) } label: {
                            SavedPlaceIcon(icon: role.icon, title: Text(role.word), detail: Text("Set"), isEmpty: true)
                        }
                        .buttonStyle(PressFade())
                        .accessibilityLabel(role == .home ? Text("Set home") : Text("Set work"))
                    }
                }
                ForEach(saved.favs) { item($0) }
                Button { search.startAssigning(.fav) } label: {
                    SavedPlaceIcon(icon: SearchIcon(symbol: "plus", tint: .navy), title: Text("Add"), isEmpty: true)
                }
                .buttonStyle(PressFade())
                .accessibilityLabel("Add a place")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    private func item(_ s: SavedPlace) -> some View {
        Button { search.pick(saved: s) } label: {
            SavedPlaceIcon(icon: s.searchIcon, title: s.title, detail: s.role == .fav || s.label == s.role.name ? nil : Text(verbatim: s.label))
        }
        .buttonStyle(PressFade())
        .accessibilityHint(s.role == .fav ? Text("Shows the place") : Text("Plans the way there"))
        .accessibilityActions { SavedPlaceActions(place: s) }
        .contextMenu { SavedPlaceActions(place: s) }
        .transition(still ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
    }
}

/// One of them: a round icon with its name below; an empty one is outlined.
struct SavedPlaceIcon: View {
    let icon: SearchIcon
    let title: Text
    var detail: Text?
    var isEmpty = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption) private var scale = 1.0

    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: icon.symbol)
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(isEmpty ? Palette.accentInk : icon.tint.ink)
                .frame(width: 60, height: 60)
                .background(isEmpty ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(icon.tint.color.gradient), in: Circle())
            VStack(spacing: 0) {
                title.font(.caption.weight(.semibold)).foregroundStyle(.primary)
                if let detail { detail.font(.caption2).foregroundStyle(.secondary) }
            }
            .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
            .multilineTextAlignment(.center)
        }
        .frame(width: min(80 * max(scale, 1), 170))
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
        else { Button("Directions", systemImage: "arrow.triangle.turn.up.right.diamond") { search.plan(to: app) } }
        Button("Start here", systemImage: "location") { search.startHere(app) }
        if app.kind == .stop { Button("Departures", systemImage: "clock") { search.openDepartures(app) } }
        if place.role != .fav { Button("Change", systemImage: "pencil") { search.startAssigning(place.role) } }
        Button("Edit saved places", systemImage: "list.bullet") { search.page = .saved }
        Button("Remove", systemImage: "trash", role: .destructive) { withAnimation { search.removeSaved(place) } }
    }
}
