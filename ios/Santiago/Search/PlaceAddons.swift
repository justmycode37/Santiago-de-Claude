import Foundation
import Observation
import SwiftUI

// What add-ons put on a place's card (the web app's slot `place.actions`): "Ski route" for a hut in a ski area; and in what a long press on
// the map offers (`map.press`): "Ski here". Both ask `PlaceAddons` and know nothing of who answers, as the journey screens do with `TripAddons`.

/// A button on a place's card, or in the menu of a long press.
struct PlaceAction: Identifiable {
    var id: String
    var title: LocalizedStringKey
    var icon: WebIcon
    var run: () -> Void
}

protocol PlaceAddon: AnyObject {
    /// What it offers for this place; asked while drawing, so it only reads what is known.
    func actions(for place: AppPlace) -> [PlaceAction]
    /// The same for a spot that was pressed long.
    func actions(pressedAt spot: AppPlace) -> [PlaceAction]
}

/// The add-ons that have something for places, in the environment.
@Observable
final class PlaceAddons {
    private(set) var list: [any PlaceAddon] = []

    func add(_ addon: any PlaceAddon) { if !list.contains(where: { $0 === addon }) { list.append(addon) } }
    func remove(_ addon: any PlaceAddon) { list.removeAll { $0 === addon } }

    func actions(for place: AppPlace) -> [PlaceAction] { list.flatMap { $0.actions(for: place) } }
    func actions(pressedAt spot: AppPlace) -> [PlaceAction] { list.flatMap { $0.actions(pressedAt: spot) } }
}
