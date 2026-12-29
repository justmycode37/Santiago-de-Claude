import Foundation

/// The answer to a place search: the kind asked for ("Restaurants" for "restaurant near me", nil for a name), whether
/// "open now" was part of it, and the places.
nonisolated struct PlaceAnswer: Sendable {
    var category: String?
    var openNow: Bool
    var results: [SearchResult]
}

/// A part of the map: the search in it finds only what is there.
nonisolated struct SearchArea: Hashable, Sendable {
    var west: Double, south: Double, east: Double, north: Double

    func contains(_ p: LatLon) -> Bool {
        p.lon >= west && p.lon <= east && p.lat >= south && p.lat <= north
    }
    var box: GeoBox { GeoBox(west: west, south: south, east: east, north: north) }
}

nonisolated extension GeoBox {
    init(around p: LatLon, km: Double) {
        let h = km / 111.32, w = h / max(cos(p.lat * .pi / 180), 0.01)
        self.init(west: p.lon - w, south: p.lat - h, east: p.lon + w, north: p.lat + h)
    }

    /// The part of it in the other box; without room (west after east) when they do not meet.
    func clipped(to b: GeoBox) -> GeoBox {
        GeoBox(west: max(west, b.west), south: max(south, b.south), east: min(east, b.east), north: min(north, b.north))
    }
}

/// Places by name or kind: the engine's own, and while the server is away those of Photon, OpenStreetMap's API and Wikidata
/// (apps/web/src/places.ts `PlaceSearch`).
nonisolated struct PlaceSearch: Sendable {
    var engine: any SearchEngine
    var web: SearchWeb = .live
    var memory: AnswerMemory
    var pictures: WikidataMemory

    static let attribution = "Places © OpenStreetMap contributors"
    /// How much further a place without a name of its own counts.
    static let unnamedM = 250.0
    static let engineWaitS = 2.5

    // MARK: Order

    /// Its distance, a place without a name of its own a little further.
    static func nearKey(_ r: SearchResult) -> Double {
        (r.distance ?? .infinity) + (r.unnamed ? unnamedM : 0)
    }

    static func nearestFirst(_ list: [SearchResult], from: LatLon) -> [SearchResult] {
        list.map { ($0, from.metres(to: $0.position) + ($0.unnamed ? unnamedM : 0)) }.stableSorted { $0.1 < $1.1 }
            .map(\.0)
    }

    /// The nearest `n`, and the nearest `n` with a name of their own: what a category is ranked from.
    static func nearestPool(_ list: [SearchResult], from: LatLon, _ n: Int = 30) -> [SearchResult] {
        let all = nearestFirst(list, from: from), near = Array(all.prefix(n)), ids = Set(near.map(\.id))
        return near + all.filter { !$0.unnamed }.prefix(n).filter { !ids.contains($0.id) }
    }

    /// Open ones first, then those whose hours are unknown; the closed ones are left out.
    static func openFirst(_ list: [SearchResult]) -> [SearchResult] {
        list.filter { $0.openNow == true } + list.filter { $0.openNow == nil }
    }

    /// The same place often comes twice (the shop and its building, a node and an area): one per name and spot.
    static func dedupe(_ list: [SearchResult]) -> [SearchResult] {
        var out: [SearchResult] = [], titles: [String] = []
        for r in list {
            let title = Folding.fold(r.title)
            if let i = out.indices
                .first(where: { titles[$0] == title && out[$0].position.metres(to: r.position) < 80 })
            {
                if out[i].building && !r.building { out[i] = r }
            } else {
                out.append(r)
                titles.append(title)
            }
        }
        return out
    }

    // MARK: Words

    private static let openNowRe =
        Rx(
            #"(^|\s)(open now|opened now|open right now|jetzt offen|jetzt geoffnet|offen jetzt|geoffnet jetzt|ouvert maintenant|ouvert en ce moment|aperto ora|aperto adesso)(\s|\z)|\s(geoffnet|offen|ouvert|aperto)\z"#
        )

    /// The text without "open now", and whether it was there ("pharmacy open now" → ("pharmacy", true)).
    static func splitOpenNow(_ text: String) -> (text: String, openNow: Bool) {
        let f = Folding.fold(text)
        guard let m = openNowRe.exec(f) else { return (text, false) }
        let rest = (f[..<m.range.lowerBound] + " " + f[m.range.upperBound...]).split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return rest.isEmpty ? (text, false) : (rest, true) // "Offen" alone may be a name
    }

    /// The grey line of a place: category, distance, open or closed, address.
    static func subtitle(_ r: SearchResult) -> String {
        var open = ""
        if let t = r.openText, !t.isEmpty { open = t.components(separatedBy: " · ")[0] }
        else if let o = r.openNow { open = o ? "Open" : "Closed" }
        return [r.category ?? "", r.distance.map(Distance.place) ?? "", open, r.address ?? ""].filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    static func adding(_ extra: String, to kind: String) -> String {
        extra.isEmpty || kind.lowercased().contains(extra.lowercased(
        )) ? kind : kind.isEmpty ? extra : "\(kind), \(extra)"
    }

    // MARK: The search

    /// Places for what was typed: the nearest of a kind for a category word, else places with that name.
    /// - Parameters:
    ///   - center: the middle of the map, where they are looked for
    ///   - origin: where the distances are measured from
    ///   - area: only there ("Search this area")
    @concurrent func search(
        _ text: String,
        center: LatLon,
        origin: LatLon?,
        radiusKm: Double = 1.5,
        area: SearchArea? = nil
    ) async throws -> PlaceAnswer {
        let (q, openNow) = Self.splitOpenNow(text.trimmingCharacters(in: .whitespacesAndNewlines))
        if q.utf16.count < 2 { return PlaceAnswer(category: nil, openNow: openNow, results: []) }
        let cat = PlaceCategory.match(q)
        var list: [SearchResult]?
        if engine.isAvailable, !engine.isAlone {
            list = await Within.seconds(Self.engineWaitS) {
                if let cat { return try? await engineNearby(
                    cat,
                    center: center,
                    origin: origin,
                    radiusKm: radiusKm,
                    area: area
                ) }
                return try? await engineByName(q, center: center, origin: origin, area: area)
            }
        }
        try Task.checkCancellation() // (another text by now: nothing more is asked for this one)
        var found: [SearchResult]
        if let list { found = list }
        else if let cat { found = try await photonNearby(
            cat,
            center: center,
            origin: origin,
            radiusKm: radiusKm,
            area: area
        ) } else { found = try await photonByName(q, center: center, origin: origin, area: area) }
        for i in found.indices { found[i].subtitle = Self.subtitle(found[i]) }
        return PlaceAnswer(category: cat?.label, openNow: openNow, results: found)
    }

    /// Asked in the circle, and once more in a wider one when there are few; an area is asked as it is.
    private func widening(_ radiusKm: Double, area: SearchArea?, enough: ([SearchResult]) -> Int,
                          _ run: (Double) async throws -> [SearchResult]) async throws -> [SearchResult]
    {
        var found: [SearchResult] = []
        for r in area != nil ? [radiusKm] : [radiusKm, max(radiusKm * 4, 5)] {
            try Task.checkCancellation()
            found = try await run(r)
            if enough(found) >= 6 || r >= 25 { break }
        }
        return found
    }

    // MARK: The engine

    private func ask(_ req: Kante_V1_SearchRequest) async throws -> [Kante_V1_Place] {
        let key = "places|" + ((try? req.serializedData().base64EncodedString()) ?? req.q)
        return try await memory.kept(key) { try await engine.search(req, quiet: false).results }
    }

    private static func near(_ p: LatLon) -> Kante_V1_Coord {
        Kante_V1_Coord(p.fixed(3).coordinate)
    }

    static func nearbyRequest(_ cat: PlaceCategory, center: LatLon, radiusKm: Double,
                              area: SearchArea?) -> Kante_V1_SearchRequest
    {
        var req = Kante_V1_SearchRequest()
        req.near = near(center)
        req.tags = cat.tags
        req.limit = 40
        req.named = 40
        if let area { req.within = area.box.bbox } else { req.radiusM = UInt32((min(radiusKm, 25) * 1000).rounded()) }
        return req
    }

    static func nameRequest(_ text: String, center: LatLon, area: SearchArea?) -> Kante_V1_SearchRequest {
        var req = Kante_V1_SearchRequest()
        req.q = text
        req.near = near(center)
        req.limit = 30
        if let area { req.within = area.box.bbox }
        return req
    }

    private func engineNearby(
        _ cat: PlaceCategory,
        center: LatLon,
        origin: LatLon?,
        radiusKm: Double,
        area: SearchArea?
    ) async throws -> [SearchResult] {
        let found = try await widening(radiusKm, area: area, enough: { $0.count { !$0.unnamed } }) { r in
            let places = try await ask(Self.nearbyRequest(cat, center: center, radiusKm: r, area: area))
            return Self
                .dedupe(places.filter { p in
                    cat.names.map { p.tag == "amenity:townhall" || $0.test(p.name) } ?? true
                }.compactMap { Self.place(
                    $0,
                    origin: origin
                ) })
        }
        return Self.nearestFirst(found, from: origin ?? center)
    }

    func engineByName(_ text: String, center: LatLon, origin: LatLon?,
                      area: SearchArea?) async throws -> [SearchResult]
    {
        let places = try await ask(Self.nameRequest(text, center: center, area: area))
        return Self.dedupe(places.filter { p in
            !PhotonSearch.skipKeys.contains(p.tag.components(separatedBy: ":")[0]) && p.category != "Postcode"
        }.compactMap { Self.place($0, origin: origin) })
    }

    /// One of the engine's places as a place found online; nil for a stop or an address.
    static func place(_ p: Kante_V1_Place, origin: LatLon?) -> SearchResult? {
        guard p.kind == .poi, !p.name.isEmpty else { return nil }
        let pos = LatLon(p.pos.coordinate), tag = p.tag.components(separatedBy: ":"), key = tag[0],
            value = tag.count > 1 ? tag[1] : ""
        let detail = p.detail.components(separatedBy: " · ")
        let cuisine = p.info.cuisine.components(separatedBy: ", ")[0]
        let extra = !cuisine.isEmpty ? cuisine : p.info.stars.isEmpty ? "" : "\(p.info.stars)★ hotel"
        let what = [p.category, detail[0], PhotonSearch.humanize(value)].first { !$0.isEmpty } ?? ""
        let open = OpeningHours.openState(p.info.openingHours)
        var r = SearchResult(
            id: p.id,
            title: p.name,
            ownName: OwnName(engine: p.name, category: p.category),
            kind: PhotonSearch.kind(for: [value, p.icon]),
            origin: .place,
            position: pos,
            distance: origin.map { $0.metres(to: pos) },
            kanteID: p.id
        )
        r.fromOSM = true
        r.enriched = true
        r.building = key == "building"
        r.category = r.building ? "" : adding(extra, to: what)
        r.address = detail.dropFirst().joined(separator: " · ")
        r.info = KanteSearch.info(p.info)
        r.photo = p.info.image.isEmpty ? nil : p.info.image
        r.openNow = open?.open
        r.openText = open?.text ?? ""
        r.score = Double(p.prominence) / 10
        r.prominence = p.hasProminence ? Int(p.prominence) : nil
        r.unnamed = !p.category.isEmpty && (p.name == p.category || p.name.hasPrefix("\(p.category) ("))
        return r
    }

    // MARK: Photon

    private func photon(_ url: URL, origin: LatLon?) async throws -> [SearchResult] {
        Self
            .dedupe((try await PhotonSearch.answer(url, web: web, memory: memory).features ?? [])
                .compactMap { PhotonSearch.place(
                    $0,
                    origin: origin
                ) })
    }

    private func photonNearby(
        _ cat: PlaceCategory,
        center: LatLon,
        origin: LatLon?,
        radiusKm: Double,
        area: SearchArea?
    ) async throws -> [SearchResult] {
        let found = try await widening(radiusKm, area: area, enough: \.count) { r in
            try await photon(
                PhotonSearch.nearbyURL(cat, center: center, radiusKm: r, language: PhotonSearch.language),
                origin: origin
            )
            .filter { p in cat.names.map { p.category == "Town hall" || $0.test(p.title) } ?? true }
        }
        let from = origin ?? center
        return found.stableSorted { from.metres(to: $0.position) < from.metres(to: $1.position) }
    }

    private func photonByName(_ text: String, center: LatLon, origin: LatLon?,
                              area: SearchArea?) async throws -> [SearchResult]
    {
        let url = PhotonSearch.nameURL(text, center: center, area: area, language: PhotonSearch.language)
        return PhotonSearch.rank(try await photon(url, origin: origin), from: origin ?? center)
    }

    // MARK: What stands at a point

    /// What stands at a point, for a pin on the map: the place it is on, else the nearest address ("Kramgasse 12"), "Near …"
    /// when that is some way off; nil when nothing is known there.
    @concurrent func reverse(_ at: LatLon) async throws -> String? {
        if engine.isAvailable {
            var req = Kante_V1_ReverseRequest()
            req.pos = Kante_V1_Coord(at.coordinate)
            if let p = try? await engine.reverse(req), p.hasDistM { return p.nameAtPoint }
        }
        return PhotonSearch.reverseTitle(
            try await PhotonSearch
                .answer(PhotonSearch.reverseURL(at, language: PhotonSearch.language), web: web, memory: memory),
            at: at
        )
    }
}

nonisolated extension Kante_V1_Place {
    private static let subNumber = Rx(#"(\s[0-9]+\s?[a-z]?)\.[0-9]+\z"#, ignoringCase: true)

    /// What a point is called where the engine found this (`reverse`); nil when nothing is known there.
    var nameAtPoint: String? {
        // (without a distance its name only stands for "nothing")
        if name.isEmpty || !hasDistM { return nil }
        let name = kind == .poi || !tag.isEmpty ? name : Self.subNumber.replace(name) { $0[1] ?? "" }
        return distM > 80 ? String(localized: "Near \(name)") : name
    }
}

nonisolated extension Sequence {
    /// Sorted, equal ones in the order they came (as JavaScript's sort).
    func stableSorted(_ before: (Element, Element) -> Bool) -> [Element] {
        enumerated()
            .sorted { before($0.element, $1.element) || (!before($1.element, $0.element) && $0.offset < $1.offset) }
            .map(\.element)
    }
}
