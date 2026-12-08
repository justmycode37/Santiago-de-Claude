import MapKit
import SwiftUI

/// The pins of the places a search or a category listed, the card's place and a pin dropped by hand (Search/). Tapping
/// one opens its card; the open one is larger.
struct SearchPinsLayer: MapContent {
    var store: SearchStore

    var body: some MapContent {
        ForEach(store.pins) { r in
            Annotation(r.title, coordinate: r.coordinate, anchor: .bottom) {
                SearchPinView(icon: r.icon, selected: r.id == store.selectedID)
                    .onTapGesture { store.select(r) }
                    .accessibilityLabel(r.title)
                    .accessibilityAddTraits(.isButton)
            }
            .annotationTitles(.hidden)
        }
    }
}
