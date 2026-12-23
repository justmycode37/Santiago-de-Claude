import SwiftUI

/// Now: when to leave for the usual places, and what leaves from here (docs/layout.md, "Now").
struct NowPage: View {
    @State private var nearby = NearbyDepartures()

    var body: some View {
        PageFrame("Now") {
            SavedPlacesBar().padding(.horizontal, -20)
            PaceNotice()
            NearbyDeparturesView(model: nearby)
        }
    }
}
