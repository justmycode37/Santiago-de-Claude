import Foundation

/// The trip's stops on the way (`[JourneyVia]` in Model/ViaRows.swift). Whoever changes them has the journeys planned again.
extension JourneyStore {
    var vias: [JourneyVia] {
        get { via?.all ?? [] }
        set { via = .chain(newValue) }
    }
}
