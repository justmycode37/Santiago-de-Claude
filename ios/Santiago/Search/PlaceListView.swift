import SwiftUI

/// A list of places with their pins on the map: a category's best ones in the part of the map in view, or the places a
/// typed search found. A row opens the place's card (like Google Maps' place sheet).
struct PlaceListView: View {
    @Environment(SearchStore.self) private var search
    let list: PlaceList

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(list.title).font(.title2.weight(.semibold))
            Spacer()
            Button { search.closeList() } label: {
                Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.secondary)
            }
            .accessibilityLabel("Close the list")
        }
        .padding(.top, 6)
        if search.areaOffered, !list.loading {
            Button { search.searchArea() } label: { Label("Search this area", systemImage: "arrow.clockwise") }
                .font(.subheadline)
                .padding(.bottom, 4)
        }
        if list.loading {
            HStack { ProgressView(); Text(list.category == nil ? "Searching…" : list.findingText).foregroundStyle(.secondary) }.padding(.vertical, 16)
        } else if let message = list.message {
            ContentUnavailableView(message, systemImage: "mappin.slash")
        }
        ForEach(list.places) { r in
            Button { search.select(r) } label: { ResultRow(r) }
                .buttonStyle(.plain)
            Divider()
        }
        if list.places.contains(where: \.fromOSM) {
            Text(PlaceSearch.attribution).font(.caption2).foregroundStyle(.tertiary).padding(.top, 8)
        }
    }
}
