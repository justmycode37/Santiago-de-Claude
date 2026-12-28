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
    /// At most this many cards; more only where more are pinned.
    static let most = 4
    /// Nearer than this you are there: no card.
    static let hereM = 250.0
    /// Two entries nearer than this are one place.
    static let sameM = 150.0
    /// A route last used within this many hours of the time of day goes before the others.
    static let hoursAround = 2

    /// - Parameters:
    ///   - pins: they come first, whatever the time of day
    ///   - journeys: where the saved journeys go that are not there yet: a place that is only searched for often needs no second card then
    ///   - here: where you are; nil while nobody knows
    ///   - hour: of the day in Switzerland, 0 … 23
    ///   - hourOf: the hour a time (Unix milliseconds) was in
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
        func isHere(_ p: HistoryPlace) -> Bool {
            here.map { $0.metres(to: p.position) < hereM } ?? false
        }
        var out: [NowTarget] = []
        func add(_ t: NowTarget) {
            guard !isHere(t.to), !out.contains(where: { isSame($0.to, t.to) }) else { return }
            out.append(t)
        }

        // to work in the morning, home for the rest of the day
        for role in hour < 12 && hour >= 3 ? [SavedRole.work, .home] : [.home, .work] {
            if let s = saved.first(where: { $0.role == role }) { add(NowTarget(
                kind: role == .home ? .home : .work,
                source: .savedPlace(s.id),
                to: s.p
            )) }
        }
        // (a place that is Home or Work already is not a route as well, also while you are there)
        let own = saved.filter { $0.role != .fav }.map(\.p)
        func addRoute(_ source: NowTarget.Source, from: HistoryPlace?, to: HistoryPlace) {
            // at its end already: the way back
            let end = isHere(to) ? from : to
            // (rounded as a pin is kept: pinned, it is the same card, by its `id`)
            if let end = end?.rounded, !own.contains(where: { isSame($0, end) }) { add(NowTarget(
                kind: .route,
                source: source,
                to: end
            )) }
        }

        let usual = history.filter { HistoryLog.score($0, now: now) >= HistoryLog.frequentMin }
        func rank(_ e: HistoryEntry) -> (Int, Double, Double) {
            (
                isAround(hourOf(e.t), hour) ? 1 : 0,
                HistoryLog.score(e, now: now),
                e.t
            )
        }
        for e in usual.sorted(by: { rank($0) > rank($1) }) {
            switch e.item {
            case .trip(let f, let t): addRoute(.history(e.id), from: f, to: t)
            case .place(let p): addRoute(.history(e.id), from: nil, to: p)
            case .category: break
            }
        }

        var top: [NowTarget] = []
        for pin in pins {
            var card = out.first(where: pin.isOf)
            if let p = pin.p, card?.kind ?? .route == .route {
                // (it stays the place that was pinned, under its name; Home or Work by now, it has no card where you are)
                guard !isHere(p), !own.contains(where: { isSame($0, p) }) else { continue }
                card = NowTarget(kind: .route, source: card?.source ?? .pin, to: p)
            }
            guard var card, !top.contains(where: { isSame($0.to, card.to) }) else { continue }
            card.isPinned = true
            top.append(card)
        }
        let rest = out
            .filter { o in !top.contains { isSame($0.to, o.to) } && (o.kind != .route || !journeys.contains { isSame(
                $0,
                o.to
            ) }) }
        return top + rest.prefix(max(0, most - top.count))
    }

    /// While the page is looked at the cards keep their places: the pinned ones, then those still there, as they stood, then the new ones.
    static func keepingOrder(_ old: [NowTarget], _ new: [NowTarget]) -> [NowTarget] {
        let rest = new.filter { !$0.isPinned }
        return new.filter(\.isPinned) + old.compactMap { o in rest.first { $0.id == o.id } } + rest
            .filter { n in !old.contains { $0.id == n.id } }
    }

    /// One place, perhaps under two names.
    static func isSame(_ a: HistoryPlace, _ b: HistoryPlace) -> Bool {
        HistoryRules.samePlace(a, b) || a.position.metres(to: b.position) < sameM
    }

    private static func isAround(_ a: Int, _ b: Int) -> Bool {
        let d = abs(a - b) % 24
        return min(d, 24 - d) <= hoursAround
    }
}
