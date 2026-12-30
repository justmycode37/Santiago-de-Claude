import Foundation

/// A place the Now page has a card for: how soon to leave for it from where you are.
nonisolated struct NowTarget: Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case home, work, route }
    /// What it was made of: what "Remove" takes away.
    enum Source: Hashable, Sendable {
        case savedPlace(String), history(String)
        /// Nothing else but the pin: it is no usual place (any more).
        case pin
    }

    var kind: Kind
    var source: Source
    var to: HistoryPlace
    /// It stands above the others until it is unpinned.
    var isPinned = false

    /// The same place keeps its card, whatever put it there.
    var id: String {
        kind == .route ? "route:\(to.kanteID ?? String(format: "%.4f,%.4f", to.lat, to.lon))" : kind.rawValue
    }
}

/// Which places get a card, and in what order. All of it is worked out on the phone from what is kept there: Home and Work, the search
/// history, and what you pinned. (A saved journey has a card of its own: `SavedCard`.)
nonisolated enum NowTargets {
    private struct End: Encodable {
        let at: [Double]
        let id: String?

        init(_ p: HistoryPlace) {
            at = [p.lat, p.lon]
            id = p.kanteID
        }
    }

    private struct Candidate: Encodable {
        let role: String
        let at: [Double]
        let id: String?
        var from: End?
        var score: Double?
        var hour: Int?
        var t: Double?
    }

    private struct Pin: Encodable {
        let kind: NowTarget.Kind
        let p: End?
    }

    private struct Query: Encodable {
        let hour: Int
        let here: [Double]?
        let places: [Candidate]
        let pins: [Pin]
        let journeys: [End]
    }

    private struct Card: Decodable {
        let index, pin: Int?
        let back, pinned: Bool
    }

    static func targets(
        pins: [NowPin] = [],
        saved: [SavedPlace],
        journeys: [HistoryPlace] = [],
        history: [HistoryEntry],
        here: LatLon?,
        hour: Int,
        now: Double,
        hourOf: (Double) -> Int
    ) -> [NowTarget] {
        // Keep names and removal identities in the same snapshot as the rule's indices.
        var places: [Candidate] = []
        var sources: [NowTarget] = []
        var origins: [HistoryPlace?] = []
        for s in saved where s.role != .fav {
            let p = End(s.p)
            places.append(Candidate(role: s.role.rawValue, at: p.at, id: p.id))
            sources.append(NowTarget(kind: s.role == .home ? .home : .work, source: .savedPlace(s.id), to: s.p))
            origins.append(nil)
        }
        for e in history {
            let from: HistoryPlace?, to: HistoryPlace
            switch e.item {
            case .trip(let f, let t): (from, to) = (f, t)
            case .place(let p): (from, to) = (nil, p)
            case .category: continue
            }
            let p = End(to)
            places.append(Candidate(role: "recent", at: p.at, id: p.id, from: from.map(End.init),
                                    score: HistoryLog.score(e, now: now), hour: hourOf(e.t), t: e.t))
            sources.append(NowTarget(kind: .route, source: .history(e.id), to: to))
            origins.append(from)
        }
        let query = Query(hour: hour, here: here.map { [$0.lat, $0.lon] }, places: places,
                          pins: pins.map { Pin(kind: $0.kind, p: $0.p.map(End.init)) },
                          journeys: journeys.map(End.init))
        let cards: [Card] = Rules.ask(.now, ["targets": query]) ?? []
        return cards.compactMap { card in
            let source = card.index.map { sources[$0] }
            if let pin = card.pin, let p = pins[pin].p {
                return NowTarget(kind: .route, source: source?.source ?? .pin, to: p, isPinned: true)
            }
            guard var target = source else { return nil }
            if let i = card.index, card.back, let from = origins[i] { target.to = from }
            if target.kind == .route { target.to = target.to.rounded }
            target.isPinned = card.pinned
            return target
        }
    }

    static func keepingOrder(_ old: [NowTarget], _ new: [NowTarget]) -> [NowTarget] {
        struct Visible: Encodable { let id: String, pinned: Bool }
        struct Order: Encodable { let old: [String], cards: [Visible] }
        let order = Order(old: old.map(\.id), cards: new.map { Visible(id: $0.id, pinned: $0.isPinned) })
        let indices: [Int]? = Rules.ask(.now, ["order": order])
        return indices?.map { new[$0] } ?? new
    }

    static func isSame(_ a: HistoryPlace, _ b: HistoryPlace) -> Bool {
        Rules.ask(.now, ["same": ["a": End(a), "b": End(b)]]) ?? false
    }
}
