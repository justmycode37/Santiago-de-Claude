import Foundation

/// What OpenStreetMap's API and Wikidata add to a place found by name: its website, opening hours, phone, a photo and
/// how well known it is (OpenStreetMap has no ratings, so that stands in for one). The port of enrich() and
/// wikidataImages() in apps/web/src/places.ts.
nonisolated enum PlaceEnrichment {
    // MARK: Wikidata pictures

    struct Claims: Decodable, Sendable {
        var entities: [String: Entity]?
        struct Entity: Decodable, Sendable { var claims: ClaimSet? }
        struct ClaimSet: Decodable, Sendable {
            var P18: [Claim]?
            var P154: [Claim]?
        }
        struct Claim: Decodable, Sendable {
            var mainsnak: Snak?
            struct Snak: Decodable, Sendable {
                var datavalue: Value?
                struct Value: Decodable, Sendable {
                    var value: String?
                    init(from decoder: Decoder) throws {
                        // other properties hold objects here: only a string (a file name) counts
                        value = try? decoder.container(keyedBy: Keys.self).decodeIfPresent(String.self, forKey: .value)
                    }
                    enum Keys: String, CodingKey { case value }
                }
            }
        }
    }

    /// A Commons file name → an https address of a 400 px wide copy.
    static func commonsFile(_ file: String) -> String {
        var name = file
        if name.lowercased().hasPrefix("file:") { name = String(name.dropFirst(5)) }
        let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)?.replacingOccurrences(
            of: "/",
            with: "%2F"
        ) ?? name
        return "https://commons.wikimedia.org/wiki/Special:FilePath/\(encoded)?width=400"
    }

    // MARK: OpenStreetMap's tags

    struct Elements: Decodable, Sendable {
        var elements: [Element]?
        struct Element: Decodable, Sendable {
            var type: String
            var id: Int64
            var tags: [String: String]?
        }
    }

    static let osmTypes: [(letter: Character, word: String)] = [("N", "node"), ("W", "way"), ("R", "relation")]

    /// The "osm:N123" of a place found online, split into its type letter and number.
    static func osmParts(_ id: String?) -> (type: Character, number: String)? {
        guard let id, id.range(of: "^osm:[NWR]\\d+$", options: .regularExpression) != nil else { return nil }
        let rest = id.dropFirst(4)
        return (rest.first!, String(rest.dropFirst()))
    }

    /// A place with what its OpenStreetMap tags say: website, hours, phone, photo, a score.
    static func apply(_ tags: [String: String], to place: SearchResult) -> SearchResult {
        var r = place
        let website = ContactText.withScheme(ContactText.first(tags["website"] ?? tags["contact:website"]))
        let hours = tags["opening_hours"] ?? ""
        let phone = ContactText.first(tags["phone"] ?? tags["contact:phone"])
        let wheelchair = tags["wheelchair"] ?? ""
        if !website.isEmpty { r.info[PlaceInfo.website] = website }
        if !hours.isEmpty { r.info[PlaceInfo.openingHours] = hours }
        if !phone.isEmpty { r.info[PlaceInfo.phone] = phone }
        if !wheelchair.isEmpty { r.info[PlaceInfo.wheelchair] = wheelchair }
        if let q = tags["wikidata"] { r.info[PlaceInfo.wikidata] = q }
        let open = OpeningHours.openState(hours)
        r.openNow = open?.open
        r.openText = open?.text ?? ""
        var image = ""
        // (the app loads nothing over plain http: the picture is asked for over https)
        if let i = tags["image"], imageURL.test(i) { image = i.hasPrefix("http:") ? "https:" + i.dropFirst(5) : i }
        if image.isEmpty, let c = tags["wikimedia_commons"],
           c.lowercased().hasPrefix("file:") { image = commonsFile(c) }
        if !image.isEmpty { r.photo = image; r.info[PlaceInfo.image] = image }
        var extra = ""
        if let c = tags["cuisine"],
           !c.isEmpty
        { extra = String(c.split(separator: ";").first ?? "").replacingOccurrences(
            of: "_",
            with: " "
        ) } else if let s = tags["stars"], !s.isEmpty { extra = "\(s)★ hotel" }
        r.category = PlaceSearch.adding(extra, to: r.category ?? "")
        // well known: on Wikidata, with a photo, a website, its opening hours, more of its details mapped
        r
            .score = (tags["wikidata"] != nil ? 3 : 0) + (image.isEmpty ? 0 : 2) + (website.isEmpty ? 0 : 1.5) +
            (hours.isEmpty ? 0 : 1)
            + (Double(tags["stars"] ?? "").map { $0 * 0.4 } ?? 0) + Double(min(tags.count, 25)) / 10
        r.enriched = true
        r.subtitle = PlaceSearch.subtitle(r)
        return r
    }

    private static let imageURL = Rx(#"^https?://[^\s]+\.(jpe?g|png|webp)\z"#, ignoringCase: true)
}

/// The Wikidata pictures found so far ("Q72:P18" → URL, "" for none): typing asks for the same ones.
actor WikidataMemory {
    /// Above this many the oldest go, a quarter at a time.
    static let most = 2000
    private var seen: [String: String] = [:], order: [String] = []

    func url(for key: String) -> String? {
        seen[key]
    }
    func set(_ key: String, _ url: String) {
        if seen.updateValue(url, forKey: key) == nil { order.append(key) }
        guard order.count > Self.most else { return }
        for old in order.prefix(Self.most / 4) { seen[old] = nil }
        order.removeFirst(Self.most / 4)
    }
}

nonisolated extension PlaceSearch {
    private static let qid = Rx(#"^Q[0-9]+\z"#)

    /// The pictures of Wikidata items (P18 a photo, P154 a logo), as "Q72:P18" → URL for those that have one. At most 40
    /// items are asked at a time.
    @concurrent func wikidataImages(_ wanted: [(qid: String, prop: String)]) async -> [String: String] {
        var ask: [String] = []
        for w in wanted where ask.count < 40 && Self.qid.test(w.qid) && !ask.contains(w.qid) {
            if await pictures.url(for: "\(w.qid):P18") == nil { ask.append(w.qid) }
        }
        if !ask.isEmpty {
            var c = URLComponents(string: "https://www.wikidata.org/w/api.php")!
            c.queryItems = [
                .init(name: "action", value: "wbgetentities"),
                .init(name: "props", value: "claims"),
                .init(name: "format", value: "json"),
                .init(name: "origin", value: "*"),
                .init(name: "ids", value: ask.joined(separator: "|"))
            ]
            if let data = try? await web.get(c.url!, 5), let claims = try? JSONDecoder().decode(
                PlaceEnrichment.Claims.self,
                from: data
            ) {
                for q in ask {
                    let set = claims.entities?[q]?.claims
                    for (prop, found) in [("P18", set?.P18), ("P154", set?.P154)] {
                        await pictures.set(
                            "\(q):\(prop)",
                            found?.first?.mainsnak?.datavalue?.value.map(PlaceEnrichment.commonsFile) ?? ""
                        )
                    }
                }
            }
        }
        var out: [String: String] = [:]
        for w in wanted {
            if let url = await pictures.url(for: "\(w.qid):\(w.prop)"), !url.isEmpty { out["\(w.qid):\(w.prop)"] = url }
        }
        return out
    }

    /// Photos for the engine's rows that OpenStreetMap only links to Wikidata: the place's own photo, else its brand's logo
    /// (a Migros, a Coop). Returns the rows that got one; none while the engine has the pictures itself.
    @concurrent func fillPhotos(_ results: [SearchResult]) async -> [SearchResult] {
        if engine.hasPictures { return [] }
        let want = results
            .filter {
                $0.photo == nil && ($0.info[PlaceInfo.wikidata] != nil || $0.info[PlaceInfo.brandWikidata] != nil)
            }
            .prefix(12)
        if want.isEmpty { return [] }
        let pics = await wikidataImages(want.flatMap { r in
            [(r.info[PlaceInfo.wikidata], "P18"), (r.info[PlaceInfo.brandWikidata], "P154")]
                .compactMap { q, prop in q.map { (
                    $0,
                    prop
                ) } }
        })
        return want.compactMap { row in
            var r = row
            if let q = r.info[PlaceInfo.wikidata], let own = pics["\(q):P18"] { r.photo = own; return r }
            if let q = r.info[PlaceInfo.brandWikidata],
               let logo = pics["\(q):P154"] { r.photo = logo; r.photoIsLogo = true; return r }
            return nil
        }
    }

    /// OpenStreetMap's tags by "osm:N123", from its own API, one request for each kind of object.
    func tags(for ids: [String]) async -> [String: [String: String]] {
        var byType: [Character: [String]] = [:]
        for id in ids { if let p = PlaceEnrichment.osmParts(id) { byType[p.type, default: []].append(p.number) } }
        return await withTaskGroup(of: PlaceEnrichment.Elements?.self) { group in
            for (letter, word) in PlaceEnrichment.osmTypes {
                guard let numbers = byType[letter] else { continue }
                let url =
                    URL(
                        string: "https://api.openstreetmap.org/api/0.6/\(word)s.json?\(word)s=\(numbers.joined(separator: ","))"
                    )!
                group.addTask {
                    try? await memory.kept(url.absoluteString) { try JSONDecoder().decode(
                        PlaceEnrichment.Elements.self,
                        from: try await web.get(url, 5)
                    ) }
                }
            }
            var out: [String: [String: String]] = [:]
            for await answer in group {
                for el in answer?
                    .elements ?? [] { out["osm:\(el.type.prefix(1).uppercased())\(el.id)"] = el.tags ?? [:] }
            }
            return out
        }
    }

    private func wantsPhoto(_ r: SearchResult) -> Bool {
        r.enriched && r.photo == nil && PlaceEnrichment.osmParts(r.osmID) == nil && r
            .info[PlaceInfo.wikidata] != nil && !engine.hasPictures
    }

    /// Whether `enrich` would have something to ask for.
    func wantsDetails(_ list: [SearchResult]) -> Bool {
        list
            .contains {
                ($0.origin == .place && !$0.enriched && PlaceEnrichment.osmParts($0.osmID) != nil) || wantsPhoto($0)
            }
    }

    /// The places with their OpenStreetMap details, and Wikidata's photos for those that only have an entry there.
    @concurrent func enrich(_ list: [SearchResult]) async -> [SearchResult] {
        guard wantsDetails(list) else { return list }
        let todo = list.filter { $0.origin == .place && !$0.enriched && PlaceEnrichment.osmParts($0.osmID) != nil }
        let tags = todo.isEmpty ? [:] : await tags(for: todo.compactMap(\.osmID))
        var updated: [String: SearchResult] = [:]
        for r in todo { updated[r.id] = PlaceEnrichment.apply(tags[r.osmID ?? ""] ?? [:], to: r) }
        for r in list where wantsPhoto(r) { updated[r.id] = r }
        let wanting = list.compactMap { updated[$0.id] }
            .filter { $0.photo == nil && $0.info[PlaceInfo.wikidata] != nil }
        let pics = await wikidataImages(wanting.map { ($0.info[PlaceInfo.wikidata]!, "P18") })
        for var r in wanting {
            guard let url = pics["\(r.info[PlaceInfo.wikidata]!):P18"] else { continue }
            r.photo = url
            r.info[PlaceInfo.image] = url
            r.score = (r.score ?? 0) + 2
            updated[r.id] = r
        }
        return list.map { updated[$0.id] ?? $0 }
    }
}
