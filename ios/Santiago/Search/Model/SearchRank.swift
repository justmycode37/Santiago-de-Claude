import Foundation

/// One list from the sources, and a small pull towards what is near you: `nudgeNearYou` in src/places.ts, `combineResults`
/// in src/app/search-places.ts.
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

    /// A place of exactly the typed name further away than this gives way to a much nearer one of that name.
    static let sameNameKm = 30.0

    /// The names a title answers to: "Zürich, Bellevue" also to "Bellevue".
    private static func names(_ title: String) -> [String] {
        let t = Folding.fold(title)
        return [t] + (t.range(of: ", ", options: .backwards).map { [String(t[$0.upperBound...])] } ?? [])
    }

    /// The list with the pull applied. `here` is where you are by GPS (nil: as it is); `nearestFirst` says the list is ordered
    /// by distance already (a kind of place), then it is returned as it is. A result named exactly what was typed keeps its
    /// place, unless it is over 30 km away and another of that name is ten times nearer.
    static func nudgeNearYou(text: String, list: [SearchResult], nearestFirst: Bool, here: LatLon?) -> [SearchResult] {
        guard !nearestFirst, let here, list.count >= 2 else { return list }
        let typed = Folding.fold(text), kms = list.map { here.km(to: $0.position) }
        if PerfFlags.useOld {
            let nearestNamed = typed.isEmpty ? .infinity : zip(list, kms).filter { names($0.0.title).contains(typed) }.map(\.1).min() ?? .infinity
            return list.indices.map { i -> (r: SearchResult, s: Double) in
                let exact = !typed.isEmpty && Folding.fold(list[i].title) == typed && !(kms[i] > sameNameKm && nearestNamed < kms[i] / 10)
                return (list[i], Double(i) + (exact ? 0 : pull(km: kms[i])))
            }.stableSorted { $0.s < $1.s }.map(\.r)
        }
        // Pre-fold every title ONCE instead of twice per row.
        let foldedTitles = list.map { Folding.fold($0.title) }
        var nearestNamed = Double.infinity
        if !typed.isEmpty {
            for i in list.indices {
                let ft = foldedTitles[i]
                let matches = ft == typed || (ft.range(of: ", ", options: .backwards).map { ft[$0.upperBound...] == typed } ?? false)
                if matches && kms[i] < nearestNamed { nearestNamed = kms[i] }
            }
        }
        return list.indices.map { i -> (r: SearchResult, s: Double) in
            let exact = !typed.isEmpty && foldedTitles[i] == typed && !(kms[i] > sameNameKm && nearestNamed < kms[i] / 10)
            return (list[i], Double(i) + (exact ? 0 : pull(km: kms[i])))
        }.stableSorted { $0.s < $1.s }.map(\.r)
    }

    // MARK: Combining the sources

    @inline(__always)
    private static func isNear(_ a: LatLon, _ b: LatLon, _ m: Double) -> Bool {
        // Fast bounding-box reject before Haversine (~0.002° ≈ 220 m).
        let dDeg = m * 0.000016 + 0.0001
        if abs(a.lat - b.lat) > dDeg || abs(a.lon - b.lon) > dDeg * 1.6 { return false }
        return a.metres(to: b) < m
    }

    /// The same thing from two sources: the same name at the same spot, or the same address.
    static func sameAs(_ a: SearchResult, _ b: SearchResult) -> Bool {
        (Folding.fold(a.title) == Folding.fold(b.title) && isNear(a.position, b.position, 200))
            || (a.kind == .address && b.kind == .address && isNear(a.position, b.position, 30))
    }

    @inline(__always)
    private static func sameFolded(_ a: SearchResult, _ af: String, _ b: SearchResult, _ bf: String) -> Bool {
        (af == bf && isNear(a.position, b.position, 200))
            || (a.kind == .address && b.kind == .address && isNear(a.position, b.position, 30))
    }

    /// A stop, a bike station, a car park: how you get somewhere. "Bahnhof" the restaurant is not one of them.
    private static let getThereRe = Rx(#"\b(bike|bicycle|velo|parking|car park|charging|car sharing|car rental|taxi|fuel|petrol)"#)
    private static func getsYouThere(_ r: SearchResult) -> Bool { r.kind == .station || getThereRe.test(Folding.fold(r.category ?? "")) }

    /// A well-known place counts as nearer: half the distance for every 15 over a prominence of 50.
    static func fameKey(_ r: SearchResult, prominence: Int?) -> Double {
        PlaceSearch.nearKey(r) * pow(2, -Double(max(0, (prominence ?? 0) - 50)) / 15)
    }

    /// The sources' answers: swisstopo's rows, the places online with the category they recognised, the bundled places, the
    /// engine's rows. nil: no answer.
    struct Sources: Sendable {
        var swisstopo: [SearchResult]?
        var online: PlaceAnswer?
        var local = BundledPlaces.Matches()
        var kante: [SearchResult]?
    }

    struct Combined: Sendable {
        var results: [SearchResult]
        /// The kind of place the text asks for ("Pharmacies"); nil for a name.
        var category: String?
    }

    /// One list from the sources: the engine's list leads, ranked as it ranks it, except for a kind of place ("pharmacy",
    /// "toilet"), where the nearest of that kind lead; what another source has as well is left out of the others.
    static func combine(text: String, _ sources: Sources) -> Combined {
        var online = sources.online
        let q = PlaceSearch.splitOpenNow(PlaceCategory.withoutNearPhrase(text)).text
        // "Parc" the stop, not every park
        if online?.category != nil, let top = sources.kante?.first, Folding.fold(top.title) == Folding.fold(q), PlaceCategory.match(q, whole: true) == nil { online?.category = nil }
        let category = online?.category, rest = combineOthers(text: text, swiss: sources.swisstopo ?? [], online: online, local: sources.local)
        guard let kante = sources.kante, !kante.isEmpty else { return Combined(results: rest, category: category) }
        let kanteFolded = kante.map { Folding.fold($0.title) }
        let restFolded = rest.map { Folding.fold($0.title) }
        guard !sources.local.kinds.isEmpty || category != nil else {
            var filtered: [SearchResult] = []
            filtered.reserveCapacity(rest.count)
            for j in rest.indices {
                var dup = false
                for i in kante.indices where sameFolded(kante[i], kanteFolded[i], rest[j], restFolded[j]) { dup = true; break }
                if !dup { filtered.append(rest[j]) }
            }
            return Combined(results: kante + filtered, category: category)
        }
        // the places of that kind from all sources, nearest first; then the rest. A place found online that the engine has too
        // keeps the engine's row, which has its cuisine, icon and photo.
        let kanteGets = kante.map(getsYouThere)
        let restGets = rest.map(getsYouThere)
        var kept: [SearchResult] = [], keptFolded: [String] = [], keptGets: [Bool] = []
        for j in rest.indices {
            if rest[j].fromOSM {
                var dup = false
                for i in kante.indices where kanteGets[i] == restGets[j] && sameFolded(kante[i], kanteFolded[i], rest[j], restFolded[j]) { dup = true; break }
                if dup { continue }
            }
            kept.append(rest[j]); keptFolded.append(restFolded[j]); keptGets.append(restGets[j])
        }
        var fresh: [SearchResult] = []
        for i in kante.indices {
            var dup = false
            for j in kept.indices where kanteGets[i] == keptGets[j] && sameFolded(kante[i], kanteFolded[i], kept[j], keptFolded[j]) { dup = true; break }
            if !dup { fresh.append(kante[i]) }
        }
        func isPlace(_ r: SearchResult) -> Bool { r.isPlace && r.distance != nil }
        var near: [(SearchResult, Double)] = []
        for j in kept.indices where kept[j].origin == .place {
            let r = kept[j]
            var prom = r.prominence
            if prom == nil {
                for i in kante.indices where kanteGets[i] == keptGets[j] && sameFolded(kante[i], kanteFolded[i], r, keptFolded[j]) {
                    prom = kante[i].prominence; break
                }
            }
            near.append((r, fameKey(r, prominence: prom)))
        }
        for k in fresh where isPlace(k) { near.append((k, fameKey(k, prominence: k.prominence))) }
        return Combined(results: near.stableSorted { $0.1 < $1.1 }.map(\.0) + kept.filter { $0.origin != .place } + fresh.filter { !isPlace($0) }, category: category)
    }

    /// The others: the bundled places and those online, and swisstopo's.
    private static func combineOthers(text: String, swiss: [SearchResult], online: PlaceAnswer?, local: BundledPlaces.Matches) -> [SearchResult] {
        let (kinds, names) = (local.kinds, local.names), own = kinds + names
        let ownFolded = own.map { Folding.fold($0.title) }
        let onlineResults = online?.results ?? []
        var found: [SearchResult] = []
        found.reserveCapacity(onlineResults.count)
        for p in onlineResults {
            if local.toilets && local.toiletSpots.contains(where: { isNear($0, p.position, 50) }) { continue }
            let pf = Folding.fold(p.title)
            var dup = false
            for i in own.indices where ownFolded[i] == pf && isNear(own[i].position, p.position, 150) { dup = true; break }
            if !dup { found.append(p) }
        }
        let allFar = found.allSatisfy { $0.distance != nil }
        let places: [SearchResult]
        if local.toilets, online?.category == "Toilets", allFar {
            places = (kinds + found).stableSorted { PlaceSearch.nearKey($0) < PlaceSearch.nearKey($1) } + names
        } else if kinds.isEmpty, !names.isEmpty, allFar {
            places = (found + names).stableSorted { ($0.distance ?? 0) < ($1.distance ?? 0) }
        } else {
            places = kinds + found + names
        }
        // a place swisstopo also knows keeps the place (it has the category and the distance)
        let placesFolded = places.map { Folding.fold($0.title) }
        var s: [SearchResult] = []
        s.reserveCapacity(swiss.count)
        for r in swiss {
            let rf = Folding.fold(r.title)
            var dup = false
            for i in places.indices where placesFolded[i] == rf && isNear(places[i].position, r.position, 150) { dup = true; break }
            if !dup { s.append(r) }
        }
        // Places first for "restaurant", "Migros", "Einstein Kaffee"; swisstopo first for "Bern", "3011", "Kramgasse 1": whichever
        // top result has more of the typed words in its name, swisstopo on a tie if its name is the query
        let qw = Folding.words(text)
        func matched(_ r: SearchResult?) -> Double {
            guard let r else { return 0 }
            let tw = Folding.words(r.title)
            return Double(qw.count { w in tw.contains { $0.hasPrefix(w) || ($0.utf8.count >= 3 && w.hasPrefix($0)) } }) / Double(max(qw.count, 1))
        }
        let pm = matched(places.first), sm = matched(s.first)
        let hasDigit = text.utf8.contains { $0 >= 48 && $0 <= 57 }
        let placesFirst = !kinds.isEmpty || online?.category != nil
            || (!hasDigit && !places.isEmpty && (pm > sm || (pm == sm && pm > 0 && Folding.fold(s.first?.title ?? "") != Folding.fold(text))))
        return placesFirst ? places + s : s + places
    }
}
