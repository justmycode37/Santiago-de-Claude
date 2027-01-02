import Foundation

nonisolated extension JourneyEnd {
    /// As the shared rules compare it with another end of a trip.
    var timelineEnd: TimelineWire.End {
        .init(id: kanteID ?? "", point: .init(lat: latitude, lon: longitude), title: title)
    }
}

nonisolated extension FollowWire.End {
    init(_ e: JourneyEnd) {
        self.init(id: e.kanteID ?? "", point: .init(lat: e.latitude, lon: e.longitude), title: e.title)
    }
}

nonisolated extension [JourneyEnd] {
    /// Without a stop that comes right after itself, by this name or another of its station.
    var withoutRepeats: [JourneyEnd] {
        TimelineWire.distinct(.init(places: map(\.timelineEnd)))?.map { self[$0] } ?? self
    }
}

nonisolated extension JourneyTimeline {
    /// The row that is the via's: the start, the destination, or where ride `n` is boarded or left.
    enum ViaHost: Hashable, Sendable { case start, end, board(Int), alight(Int) }

    /// Whose row says a via; nil where it has one of its own (reached on foot) or the ride goes through it.
    func viaHost(_ spot: FollowWire.Spot?) -> ViaHost? {
        guard let host = spot?.host else { return nil }
        switch host.row {
        case .start: return .start
        case .end: return .end
        case .board: return steps[host.step].ride.map { .board($0) }
        case .alight: return steps[host.step].ride.map { .alight($0) }
        }
    }

    /// "Via", "Via · Stay 30 min": what the row of a stop says that is a via too.
    func viaMark(_ host: ViaHost) -> String? {
        let here = viaVisits.filter { viaHost($0.spot) == host }
        guard !here.isEmpty else { return nil }
        let stay = here.reduce(0) { $0 + $1.via.stayS }
        return stay > 0 ? "\(String(localized: "Via")) · \(JourneyVia.stayText(stay, chip: true))" :
            String(localized: "Via")
    }
}
