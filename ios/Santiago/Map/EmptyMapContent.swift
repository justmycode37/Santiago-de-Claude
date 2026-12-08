import MapKit
import SwiftUI

/// Nothing on the map: what a layer draws while it has nothing to show.
struct EmptyMapContent: MapContent {
    var body: some MapContent {
        ForEach([CLLocationCoordinate2D](), id: \.latitude) { Marker("", coordinate: $0) }
    }
}
