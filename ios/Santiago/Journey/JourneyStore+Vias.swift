import Foundation

/// The trip's stops on the way (`[JourneyVia]` in Model/ViaRows.swift). Whoever changes them has the journeys planned again.
extension JourneyStore {
    var vias: [JourneyVia] {
        get { via?.all ?? [] }
        set { via = .chain(newValue) }
    }
    /// The trip can have one more (the engine takes three; onto a friend's trains none).
    var takesAnotherVia: Bool { app.to != nil && features.contains("via") && join == nil && vias.count < JourneyVia.most }
}
