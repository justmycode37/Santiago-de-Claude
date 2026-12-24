import Foundation

/// A place the Now page has a card for: how soon to leave for it from where you are.
nonisolated struct NowTarget: Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case home, work, route }
    /// What it was made of: what "Remove" takes away.
    enum Source: Hashable, Sendable { case savedPlace(String), savedJourney(String), history(String) }

    var kind: Kind
    var source: Source
    var to: HistoryPlace

    /// The same place keeps its card, whatever put it there.
    var id: String { kind == .route ? "route:\(to.kanteID ?? String(format: "%.4f,%.4f", to.lat, to.lon))" : kind.rawValue }
}

/// Which places get a card, and in what order. All of it is worked out on the phone from what is kept there: Home and Work, the saved
/// journeys, and the search history.
nonisolated enum NowTargets {
    /// At most this many cards.
    static let most = 4
    /// Nearer than this you are there: no card.
    static let hereM = 250.0
    /// Two entries nearer than this are one place.
    static let sameM = 150.0
    /// A route last used within this many hours of the time of day goes before the others.
    static let hoursAround = 2

    /// A journey you saved: its two ends.
    struct Route: Hashable, Sendable { var id: String; var from: HistoryPlace; var to: HistoryPlace }

    /// - Parameters:
    ///   - here: where you are; nil while nobody knows
    ///   - hour: of the day in Switzerland, 0 … 23
    ///   - hourOf: the hour a time (Unix milliseconds) was in
    static func targets(saved: [SavedPlace], journeys: [Route], history: [HistoryEntry], here: LatLon?, hour: Int, now: Double,
                        hourOf: (Double) -> Int) -> [NowTarget] {
        func isHere(_ p: HistoryPlace) -> Bool { here.map { $0.metres(to: p.position) < hereM } ?? false }
        var out: [NowTarget] = []
        func add(_ t: NowTarget) {
            guard out.count < most, !isHere(t.to), !out.contains(where: { isSame($0.to, t.to) }) else { return }
            out.append(t)
        }

        // to work in the morning, home for the rest of the day
        for role in hour < 12 && hour >= 3 ? [SavedRole.work, .home] : [.home, .work] {
            if let s = saved.first(where: { $0.role == role }) { add(NowTarget(kind: role == .home ? .home : .work, source: .savedPlace(s.id), to: s.p)) }
        }
        // (a place that is Home or Work already is not a route as well, also while you are there)
        let own = saved.filter { $0.role != .fav }.map(\.p)
        func addRoute(_ source: NowTarget.Source, from: HistoryPlace?, to: HistoryPlace) {
            // at its end already: the way back
            let end = isHere(to) ? from : to
            if let end, !own.contains(where: { isSame($0, end) }) { add(NowTarget(kind: .route, source: source, to: end)) }
        }
        for j in journeys { addRoute(.savedJourney(j.id), from: j.from, to: j.to) }

        let usual = history.filter { HistoryLog.score($0, now: now) >= HistoryLog.frequentMin }
        func rank(_ e: HistoryEntry) -> (Int, Double, Double) { (isAround(hourOf(e.t), hour) ? 1 : 0, HistoryLog.score(e, now: now), e.t) }
        for e in usual.sorted(by: { rank($0) > rank($1) }) {
            switch e.item {
            case .trip(let f, let t): addRoute(.history(e.id), from: f, to: t)
            case .place(let p): addRoute(.history(e.id), from: nil, to: p)
            case .category: break
            }
        }
        return out
    }

    /// While the page is looked at the cards keep their places: those still there first, as they stood, then the new ones.
    static func keepingOrder(_ old: [NowTarget], _ new: [NowTarget]) -> [NowTarget] {
        old.compactMap { o in new.first { $0.id == o.id } } + new.filter { n in !old.contains { $0.id == n.id } }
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
