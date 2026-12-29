import Foundation
import Observation
import SwiftUI

// What add-ons put on a place's card (the web app's slot `place.actions`): "Ski route" for a hut in a ski area. The card asks
// `PlaceAddons` and knows nothing of who answers, as the journey screens do with `TripAddons`.

/// A button of an add-on on a place's card.
struct PlaceAction: Identifiable {
    var id: String
    var title: LocalizedStringKey
    /// SF Symbol.
    var symbol: String
    var run: () -> Void
}

protocol PlaceAddon: AnyObject {
    /// What it offers for this place; asked while drawing, so it only reads what is known.
    func actions(for place: AppPlace) -> [PlaceAction]
}

/// The add-ons that have something for places, in the environment.
@Observable
final class PlaceAddons {
    private(set) var list: [any PlaceAddon] = []

    func add(_ addon: any PlaceAddon) {
        if !list.contains(where: { $0 === addon }) { list.append(addon) }
    }
    func remove(_ addon: any PlaceAddon) {
        list.removeAll { $0 === addon }
    }

    func actions(for place: AppPlace) -> [PlaceAction] {
        list.flatMap { $0.actions(for: place) }
    }
}
