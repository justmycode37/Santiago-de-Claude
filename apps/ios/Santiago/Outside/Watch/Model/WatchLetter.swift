import Foundation

// What goes into a letter to the watch (docs/watch.md, "Between iPhone and watch").

nonisolated extension WatchSpot {
    /// - Parameter id: the engine's. (Only a station is planned to by its id: any other is where it is.)
    init(latitude: Double, longitude: Double, id: String?) {
        self.init(latitude: latitude, longitude: longitude, station: id.flatMap { $0.hasPrefix("st:") ? $0 : nil })
    }
}

nonisolated extension WatchNews {
    /// The stop opened last, then the starred ones, each once and not more than the watch has room for.
    static func stops(last: OutsideStop?, starred: [OutsideStop]) -> [OutsideStop] {
        var seen: Set<String> = []
        return Array(([last].compactMap(\.self) + starred).filter { seen.insert($0.uic).inserted }.prefix(maxStops))
    }

    // MARK: How large it is

    /// The most a message and a context hold (bytes). The system refuses more than 65,536 and 262,144; the rest is for the envelope.
    static let messageMost = 60_000, contextMost = 250_000

    var size: Int { (try? JSONEncoder().encode(self).count) ?? .max }

    /// It with no more than `most` bytes. What is missed least goes first: the saved journeys after the next one, the starred places and the stops from the last
    /// on, the other journeys, the trip's line. The words, Home and Work, and what the trip says always stay.
    func fitted(_ most: Int) -> WatchNews {
        var n = self
        while n.size > most, n.leaveOut() {}
        return n
    }
    private mutating func leaveOut() -> Bool {
        if journeys.count > 2 { journeys.removeLast() }
        else if let i = state.places.lastIndex(where: { $0.role == .star }) {
            spots[state.places.remove(at: i).id] = nil
        } else if stops.count > 1 { stops.removeLast() }
        else if let i = journeys.lastIndex(where: { !$0.isFollowed }) { journeys.remove(at: i) }
        else if trip?.now.legs != nil { trip?.now.legs = nil }
        else { return false }
        return true
    }

    // MARK: What a link is called

    /// For the notification that opens it; nil: it has no name of its own.
    func name(of link: OutsideLink) -> String? {
        func place(_ id: String) -> String? {
            state.places.first { $0.id == id }?.title
        }
        return switch link {
        case .home: place(OutsidePlace.home) ?? state.words.home
        case .work: place(OutsidePlace.work) ?? state.words.work
        case .saved(let id): place(id)
        case .board(let uic): stops.first { $0.uic == uic }?.name
        case .journey(let id): journeys.first { $0.id == id }?.destination
        case .departures: state.words.departures
        case .search(let typed): typed.isEmpty ? nil : typed
        case .recent: nil
        }
    }
}
