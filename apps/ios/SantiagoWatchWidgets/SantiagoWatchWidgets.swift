import SwiftUI
import WidgetKit

/// The complications, and the cards in the Smart Stack (docs/watch.md). Their insides are those of the iPhone's Lock Screen (`SantiagoWidgets`).
@main
struct SantiagoWatchWidgets: WidgetBundle {
    var body: some Widget {
        NextTripWidget()
        DeparturesWidget()
    }
}
