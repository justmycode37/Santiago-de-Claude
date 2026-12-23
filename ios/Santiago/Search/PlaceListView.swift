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
        if let c = list.category, !list.loading {
            Button { search.load(c) } label: { Label("Search this area again", systemImage: "arrow.clockwise") }
                .font(.subheadline)
                .padding(.bottom, 4)
        }
        if list.loading {
            HStack { ProgressView(); Text("Finding the best \(list.title.lowercased()) here…").foregroundStyle(.secondary) }.padding(.vertical, 16)
        } else if list.places.isEmpty {
            ContentUnavailableView("No \(list.title.lowercased()) found here", systemImage: "mappin.slash",
                                   description: Text("Move the map and search this area again."))
        }
        ForEach(list.places) { r in
            Button { search.select(r) } label: { ResultRow(r) }
                .buttonStyle(.plain)
            Divider()
        }
        if !list.places.isEmpty {
            Text("Places © OpenStreetMap contributors").font(.caption2).foregroundStyle(.tertiary).padding(.top, 8)
        }
    }
}
