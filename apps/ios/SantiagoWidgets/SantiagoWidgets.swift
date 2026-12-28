import SwiftUI
import WidgetKit

/// Everything Santiago shows outside the app, each kind in its folder: the followed journey, a stop's departures, the next trip, the
/// saved places, the controls. What the app compiles too is in `SantiagoShared/`. How to add one: docs/outside.md.
@main
struct SantiagoWidgets: WidgetBundle {
    var body: some Widget {
        TripLiveActivity()
        DeparturesWidget()
        NextTripWidget()
        PlacesWidget()
        SearchControl()
        TripHomeControl()
        NearbyDeparturesControl()
    }
}
