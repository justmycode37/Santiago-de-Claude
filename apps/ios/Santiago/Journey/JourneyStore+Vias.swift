import Foundation

/// The trip's stops on the way (`[JourneyVia]` in Model/ViaRows.swift). Whoever changes them has the journeys planned again.
extension JourneyStore {
    var vias: [JourneyVia] {
        get { via?.all ?? [] }
        set { via = .chain(newValue) }
    }
    /// Whether the last connection of an evening can be looked for: both ends are known, and with a stop on the way it is not.
    var hasLastConnection: Bool { app.to != nil && app.origin != nil && vias.isEmpty }
    /// (written out: "… ? … : nil" of such a closure breaks the compiler of Xcode 26)
    var findLast: ((String) async throws -> Date?)? {
        guard hasLastConnection else { return nil }
        return { try await self.lastDeparture(on: $0) }
    }
    /// The trip can have one more (the engine takes three; onto a friend's trains none).
    var takesAnotherVia: Bool {
        app.to != nil && features.contains("via") && join == nil && vias.count < JourneyVia.most
    }
}
