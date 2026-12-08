import Foundation

/// One list from the sources, and a small pull towards what is near you: src/app/search-rank.ts and combineResults()
/// in src/app/search-places.ts. (The web's own places tiles, map-places/, are another feature's data; their rows are
/// left out of the mix.)
nonisolated enum SearchRank {
    // MARK: Near you

    /// At most this many places down for being far away: over one, so a much nearer neighbour can pass a far result;
    /// under two, so it never passes more than one.
    static let nearPull = 1.5
    private static let farKm = 200.0

    /// How far down a result `km` from you is pulled, in places (0 … nearPull): log scale up to the full pull at `farKm`.
    static func pull(km: Double) -> Double {
        if !(km > 0) { return 0 }
        return nearPull * min(1, log10(1 + km) / log10(1 + farKm))
    }

    /// The list with the pull applied. `here` is where you are by GPS (nil: as it is); `nearestFirst` says the list is
    /// ordered by distance already (a kind of place), then it is returned as it is. A result named exactly what was
    /// typed keeps its place.
    static func nudgeNearYou(text: String, list: [SearchResult], nearestFirst: Bool, here: LatLon?) -> [SearchResult] {
        guard !nearestFirst, let here, list.count >= 2 else { return list }
        let typed = Folding.fold(text)
        let scored = list.enumerated().map { i, r -> (r: SearchResult, i: Int, s: Double) in
            let exact = !typed.isEmpty && Folding.fold(r.title) == typed
            return (r, i, Double(i) + (exact ? 0 : pull(km: here.km(to: r.position))))
        }
        return scored.sorted { $0.s != $1.s ? $0.s < $1.s : $0.i < $1.i }.map(\.r)
    }

    // MARK: Combining the sources

    private static func nearM(_ a: LatLon, _ b: LatLon, _ m: Double) -> Bool { a.metres(to: b) < m }

    /// The same thing from two sources: the same name at the same spot, or the same address.
    static func sameAs(_ a: SearchResult, _ b: SearchResult) -> Bool {
        (Folding.fold(a.title) == Folding.fold(b.title) && nearM(a.position, b.position, 200))
            || (a.kind == .address && b.kind == .address && nearM(a.position, b.position, 30))
    }

    /// The sources' answers. `online` is Photon's, with the category it recognised (nil for a name).
    struct Sources {
        var swisstopo: [SearchResult]?
        var online: PhotonSearch.PlaceAnswer?
        var kante: [SearchResult]?
    }

    /// One list from the sources: the engine's list leads, ranked as it ranks it, except for a kind of place
    /// ("pharmacy", "toilet"), where the nearest of that kind lead; what another source has as well is left out of the
    /// others.
    static func combine(text: String, _ s: Sources) -> [SearchResult] {
        let rest = combineOthers(text: text, swiss: s.swisstopo, online: s.online)
        guard let kante = s.kante, !kante.isEmpty else { return rest }
        let kindAsked = s.online?.category != nil
        if kindAsked {
            // the places of that kind from all sources, nearest first; then the rest. A place found online that the
            // engine has too keeps the engine's row, which has its cuisine, icon and photo.
            let kept = rest.filter { r in !(r.origin == .place && kante.contains { sameAs($0, r) }) }
            let fresh = kante.filter { k in !kept.contains { sameAs(k, $0) } }
            func isPlace(_ r: SearchResult) -> Bool { r.isPlace && r.distance != nil }
            let near = (kept.filter { $0.origin == .place } + fresh.filter(isPlace)).sorted { ($0.distance ?? .infinity) < ($1.distance ?? .infinity) }
            return near + kept.filter { $0.origin != .place } + fresh.filter { !isPlace($0) }
        }
        return kante + rest.filter { r in !kante.contains { sameAs($0, r) } }
    }

    /// The others: places online, then swisstopo.
    private static func combineOthers(text: String, swiss: [SearchResult]?, online: PhotonSearch.PlaceAnswer?) -> [SearchResult] {
        let places = online?.results ?? []
        // a place swisstopo also knows keeps the place (it has the category and the distance)
        let s = (swiss ?? []).filter { r in !places.contains { Folding.fold($0.title) == Folding.fold(r.title) && nearM($0.position, r.position, 150) } }
        // Places first for "restaurant", "Migros", "Einstein Kaffee"; swisstopo first for "Bern", "3011", "Kramgasse 1":
        // whichever top result has more of the typed words in its name, swisstopo on a tie if its name is the query
        let qw = Folding.words(text)
        func matched(_ r: SearchResult?) -> Double {
            guard let r else { return 0 }
            let tw = Folding.words(r.title)
            let n = qw.filter { w in tw.contains { $0.hasPrefix(w) || ($0.count >= 3 && w.hasPrefix($0)) } }.count
            return Double(n) / Double(qw.isEmpty ? 1 : qw.count)
        }
        let pm = matched(places.first), sm = matched(s.first)
        let hasDigit = text.contains { $0.isNumber }
        let placesFirst = online?.category != nil
            || (!hasDigit && !places.isEmpty && (pm > sm || (pm == sm && pm > 0 && Folding.fold(s.first?.title ?? "") != Folding.fold(text))))
        return placesFirst ? places + s : s + places
    }
}
