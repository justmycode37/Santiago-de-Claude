import SwiftUI
import WidgetKit

/// The complications, Smart Stack cards and controls (docs/watch.md). Their definitions are shared with the iPhone's (`SantiagoWidgets`).
@main
struct SantiagoWatchWidgets: WidgetBundle {
    var body: some Widget {
        NextTripWidget()
        DeparturesWidget()
        PlacesWidget()
        TripHomeControl()
        NearbyDeparturesControl()
    }
}
