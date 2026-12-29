import Foundation

/// What the timetable offers while no destination is chosen: your saved places and what you searched last, each a tap away.
struct TimetableOffers {
    static let savedShown = 4, recentShown = 5
    var saved: [SavedPlace]
    /// Places and trips; a saved place is offered once, as saved.
    var recent: [HistoryEntry]
    var isEmpty: Bool { saved.isEmpty && recent.isEmpty }

    /// - Parameter start: where the trip starts, if that is chosen: nobody goes there, and trips are offered from there only
    init(saved: SavedPlaces, history: SearchHistory, start: HistoryPlace? = nil) {
        func isStart(_ p: HistoryPlace) -> Bool {
            start.map { HistoryRules.samePlace($0, p) } ?? false
        }
        let unsaved = saved.notSaved()
        self.saved = Array(saved.list.filter { !isStart($0.p) }.prefix(Self.savedShown))
        recent = history.recent(Self.recentShown) { e in
            switch e.item {
            case .place(let p): return unsaved(e) && !isStart(p)
            case .trip(let from, _): return start == nil || isStart(from)
            case .category: return false
            }
        }
    }
}
