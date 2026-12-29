import Foundation

nonisolated extension Guidance {
    /// For the strip over the tabs, the same step in two short lines: "Get off at Olten in 4 min", "2 stops · 14:32". The line has its
    /// badge beside them.
    func strip(now: Double, destination: String) -> (title: String, detail: String) {
        var title = title, more = details
        if kind != .trouble {
            if action == .ride || action == .alight, let place, let arrivesAt,
               case let minutes = Int(((arrivesAt - now) / 60).rounded(.up)), minutes > 0
            {
                title = String(localized: "Get off at \(place) in \(minutes) min")
            }
            more = [
                movedText,
                metres.map(JourneyTimeline.distance),
                leaves,
                stopsText,
                arrivesAt.map(Self.clock),
                late >= 2 ? SwissTime.delay(late) : nil,
                // (where nobody knows how far it still is: what to look for. After the times, for the line may be cut off at its end)
                metres == nil && action == .walk ? cue : nil,
                second
            ].compactMap { $0 }
        }
        if more.isEmpty, action != .arrived, !destination.isEmpty { more = [String(localized: "to \(destination)")] }
        return (title, more.joined(separator: " · "))
    }
}
