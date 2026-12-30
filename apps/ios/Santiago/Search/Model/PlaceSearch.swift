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

/// Name, category and reverse lookups use only the on-device engine.
nonisolated struct PlaceSearch: Sendable {
    var engine: any SearchEngine
    var memory: AnswerMemory

    static let attribution = "Places © OpenStreetMap contributors"

    // MARK: Order

    static func nearestFirst(_ list: [SearchResult], from: LatLon) -> [SearchResult] {
        SearchRank.list("nearest", list, from: from)
    }

    static func nearestPool(_ list: [SearchResult], from: LatLon, _ n: Int = 30) -> [SearchResult] {
        SearchRank.list("nearest", list, from: from, limit: n)
    }

    static func openFirst(_ list: [SearchResult]) -> [SearchResult] {
        SearchRank.list("open", list)
    }

    static func dedupe(_ list: [SearchResult]) -> [SearchResult] {
        SearchRank.list("dedupe", list)
    }

    // MARK: Words

    static func splitOpenNow(_ text: String) -> (text: String, openNow: Bool) {
        struct Split: Decodable { var text: String, open: Bool }
        let split: Split = Rules.ask(.searchIntent, ["open": text])!
        return (split.text, split.open)
    }

    /// The grey line of a place: category, distance, open or closed, address.
    static func subtitle(_ r: SearchResult) -> String {
        var open = ""
        if let t = r.openText, !t.isEmpty { open = t.components(separatedBy: " · ")[0] }
        else if let o = r.openNow { open = o ? "Open" : "Closed" }
        return [r.category ?? "", r.distance.map(Distance.place) ?? "", open, r.address ?? ""].filter { !$0.isEmpty }
            .joined(separator: " · ")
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
        area: SearchArea? = nil,
        publicMap: Bool = false
    ) async throws -> PlaceAnswer {
        let query = Lookup(text: text, publicMap: publicMap, radiusKm: radiusKm, area: area != nil)
        guard let plan: Plan = SearchFlow.ask("places", query) else { throw KanteError(reason: .private) }
        var answer = PlaceAnswer(category: plan.label, openNow: plan.open, results: [])
        guard let request = plan.request else { return answer }
        guard engine.isAvailable else { throw KanteError(reason: .private) }
        let list = await Within.seconds(plan.timeout / 1000) {
            try? await self.lookup(
                query,
                request: request,
                category: plan.label,
                center: center,
                origin: origin,
                area: area
            )
        }
        try Task.checkCancellation()
        guard let list else { throw KanteError(reason: .private) }
        answer.results = list
        return answer
    }

    private struct Lookup: Encodable {
        var text: String, publicMap: Bool, radiusKm: Double, area: Bool
        var named: Int?
    }
    private struct Request: Decodable {
        var q: String, limit: UInt32, tags: [String]?, named: UInt32?, radius: UInt32?
    }
    private struct Plan: Decodable {
        var label: String?, open: Bool, request: Request?, timeout: Double
    }

    private func lookup(_ initial: Lookup, request: Request, category: String?, center: LatLon, origin: LatLon?,
                        area: SearchArea?) async throws -> [SearchResult]
    {
        var query = initial
        var next: Request? = request
        var found: [SearchResult] = []
        while let step = next {
            try Task.checkCancellation()
            var req = Kante_V1_SearchRequest()
            req.q = step.q
            req.limit = step.limit
            if let tags = step.tags {
                req.near = Kante_V1_Coord(center.fixed(3).coordinate)
                req.tags = tags
                if let n = step.named { req.named = n }
                if let area { req.within = area.box.bbox } else if let radius = step.radius { req.radiusM = radius }
            }
            let places = try await ask(req)
            let rows: [SearchResult] = zip(places, SearchFlow.describe(places, category: category)).compactMap { p, f in
                if !f.searchable { return nil }
                guard var row = Self.place(p, origin: origin, feature: f),
                      area?.contains(row.position) != false else { return nil }
                row.subtitle = Self.subtitle(row)
                return row
            }
            found = Self.dedupe(rows)
            guard step.tags != nil else { return found }
            if query.named != nil { break }
            query.named = found.count { !$0.unnamed }
            let plan: Plan? = SearchFlow.ask("places", query)
            next = plan?.request
        }
        return Self.nearestFirst(found, from: origin ?? center)
    }

    private func ask(_ req: Kante_V1_SearchRequest) async throws -> [Kante_V1_Place] {
        let key = "places|" + ((try? req.serializedData().base64EncodedString()) ?? req.q)
        return try await memory.kept(key) { try await engine.search(req, quiet: false).results }
    }

    /// One of the engine's places as a search row; nil for a stop or an address.
    static func place(_ p: Kante_V1_Place, origin: LatLon?, feature: SearchFlow.Description? = nil) -> SearchResult? {
        guard p.kind == .poi, !p.name.isEmpty else { return nil }
        guard let f = feature ?? SearchFlow.describe([p]).first else { return nil }
        let pos = LatLon(p.pos.coordinate)
        let open = OpeningHours.openState(p.info.openingHours)
        var r = SearchResult(
            id: p.id,
            title: p.name,
            ownName: OwnName(engine: p.name, category: p.category),
            kind: f.tagKind,
            origin: .place,
            position: pos,
            distance: origin.map { $0.metres(to: pos) },
            kanteID: p.id
        )
        r.fromOSM = true
        r.destinationPlace = true
        r.building = f.building
        r.category = f.category
        r.address = f.address
        r.info = KanteSearch.info(p.info)
        r.photo = p.info.image.isEmpty ? nil : p.info.image
        r.openNow = open?.open
        r.openText = open?.text ?? ""
        r.score = Double(p.prominence) / 10
        r.prominence = p.hasProminence ? Int(p.prominence) : nil
        r.unnamed = f.unnamed
        return r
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
        return nil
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
