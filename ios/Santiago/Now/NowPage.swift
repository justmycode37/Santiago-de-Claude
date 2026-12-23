import SwiftUI

/// Now: when to leave for the usual places, and what leaves from here (docs/layout.md, "Now").
struct NowPage: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(LiveVehiclesStore.self) private var vehicles
    @State private var nearby = NearbyDepartures()

    var body: some View {
        PageFrame("Now") {
            SavedPlacesBar().padding(.horizontal, -20)
            PaceNotice()
            NearbyDeparturesView(model: nearby)
        }
        // (this page is always there: back from a departure's vehicle the map is as it was)
        .onChange(of: app.mapPath) { old, path in search.mapReturn?.moved(from: old, to: path, willReturn: vehicles.stopFollowing) }
    }
}
