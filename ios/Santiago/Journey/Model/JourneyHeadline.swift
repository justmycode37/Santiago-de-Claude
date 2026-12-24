import Foundation

/// A journey looked at before they press Start.
nonisolated extension TripFollower {
    /// What the head says of it; nil where that is when to leave: by the timetable alone only a ride under way counts, and what is wrong.
    func headline(_ c: SheetContext) -> Guidance? {
        guard let g = guidance(now: c.now) else { return nil }
        switch g.kind {
        case .gps: return g
        case .trouble: return c.onboard && track == nil ? nil : g // (they are on it: it still counts)
        case .estimated: return !c.onboard && (g.action == .ride || g.action == .alight) ? g : nil
        }
    }
}
