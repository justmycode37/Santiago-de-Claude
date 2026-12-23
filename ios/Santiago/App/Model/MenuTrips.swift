/// The trips of the side menu beside the saved ones: those searched for lately.
nonisolated enum MenuTrips {
    static let shown = 5

    /// The latest trips that are not saved under the same name already, as many as there is room for after those.
    static func recent(_ history: [HistoryEntry], saved: [String]) -> [HistoryEntry] {
        var known = Set(saved)
        let trips = history.filter { if case .trip = $0.item { known.insert($0.item.title).inserted } else { false } }
        return Array(trips.prefix(max(0, shown - saved.count)))
    }
}
