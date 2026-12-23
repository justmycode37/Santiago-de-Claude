import SwiftUI

/// All the trips that are saved, as a page or in the map's sheet: the side menu shows the first of them.
struct TripsScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search

    var body: some View {
        let trips = search.savedTrips?.list() ?? []
        List {
            if trips.isEmpty { SheetNote("No saved trips yet", detail: Text("Open a journey and tap the bookmark to keep it here."), symbol: "bookmark").sheetRow() }
            ForEach(trips) { SavedTripRow(trip: $0) }
        }
        .sheetList()
        .safeAreaBar(edge: .top, spacing: 0) { SheetHeader(Text("Trips"), onClose: close) }
        .ownHeader()
        .accessibilityAction(.escape, close)
    }

    private func close() { app.path.removeAll { $0 == .trips } }
}
