import Foundation

/// What OpenStreetMap's API and Wikidata add to a place found by name: its website, opening hours, phone, a photo and
/// how well known it is (OpenStreetMap has no ratings, so that stands in for one). The port of enrich() and
/// wikidataImages() in src/places.ts.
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
        let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)?.replacingOccurrences(of: "/", with: "%2F") ?? name
        return "https://commons.wikimedia.org/wiki/Special:FilePath/\(encoded)?width=400"
    }

    /// The pictures of Wikidata items, as "Q72:P18" → URL for those that have one. At most 40 items are asked at a time.
    @concurrent static func wikidataImages(_ wanted: [(qid: String, prop: String)]) async -> [String: String] {
        let valid = wanted.filter { $0.qid.range(of: "^Q\\d+$", options: .regularExpression) != nil }
        var asked: [String] = []
        for w in valid where !asked.contains(w.qid) { asked.append(w.qid) }
        var ask: [String] = []
        for q in asked {
            if await WikidataMemory.shared.url(for: "\(q):P18") == nil { ask.append(q) }
        }
        ask = Array(ask.prefix(40))
        if !ask.isEmpty {
            var c = URLComponents(string: "https://www.wikidata.org/w/api.php")!
            c.queryItems = [.init(name: "action", value: "wbgetentities"), .init(name: "props", value: "claims"), .init(name: "format", value: "json"),
                            .init(name: "origin", value: "*"), .init(name: "ids", value: ask.joined(separator: "|"))]
            var req = URLRequest(url: c.url!)
            req.timeoutInterval = 5
            if let (data, _) = try? await SearchHTTP.session.data(for: req), let claims = try? JSONDecoder().decode(Claims.self, from: data) {
                for q in ask {
                    let set = claims.entities?[q]?.claims
                    let p18 = set?.P18?.first?.mainsnak?.datavalue?.value
                    let p154 = set?.P154?.first?.mainsnak?.datavalue?.value
                    await WikidataMemory.shared.set("\(q):P18", p18.map(commonsFile) ?? "")
                    await WikidataMemory.shared.set("\(q):P154", p154.map(commonsFile) ?? "")
                }
            }
        }
        var found: [String: String] = [:]
        for w in valid {
            let key = "\(w.qid):\(w.prop)"
            if let url = await WikidataMemory.shared.url(for: key), !url.isEmpty { found[key] = url }
        }
        return found
    }

    /// Photos for the engine's places that OpenStreetMap only links to Wikidata: the place's own photo, else its brand's
    /// logo (a Migros, a Coop). Returns the rows that got one.
    @concurrent static func fillPhotos(_ results: [SearchResult]) async -> [SearchResult] {
        let want = results.filter { $0.photo == nil && ($0.info[PlaceInfo.wikidata] != nil || $0.info[PlaceInfo.brandWikidata] != nil) }.prefix(12)
        if want.isEmpty { return [] }
        var asks: [(String, String)] = []
        for r in want {
            if let q = r.info[PlaceInfo.wikidata] { asks.append((q, "P18")) }
            if let q = r.info[PlaceInfo.brandWikidata] { asks.append((q, "P154")) }
        }
        let pics = await wikidataImages(asks)
        var out: [SearchResult] = []
        for var r in want {
            if let q = r.info[PlaceInfo.wikidata], let own = pics["\(q):P18"] { r.photo = own; out.append(r) }
            else if let q = r.info[PlaceInfo.brandWikidata], let logo = pics["\(q):P154"] { r.photo = logo; r.photoIsLogo = true; out.append(r) }
        }
        return out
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

    private static let osmTypes: [(letter: Character, word: String)] = [("N", "node"), ("W", "way"), ("R", "relation")]

    /// The "osm:N123" of a place found online, split into its type letter and number.
    static func osmParts(_ id: String?) -> (type: Character, number: String)? {
        guard let id, id.range(of: "^osm:[NWR]\\d+$", options: .regularExpression) != nil else { return nil }
        let rest = id.dropFirst(4)
        return (rest.first!, String(rest.dropFirst()))
    }

    /// OpenStreetMap's tags by "osm:N123", from its own API (fast, one request per type) and Overpass when that fails.
    @concurrent static func tags(for ids: [String]) async -> [String: [String: String]] {
        var byType: [Character: [String]] = [:]
        for id in ids { if let p = osmParts(id) { byType[p.type, default: []].append(p.number) } }
        var out: [String: [String: String]] = [:]
        func keep(_ e: Elements) {
            for el in e.elements ?? [] { out["osm:\(el.type.prefix(1).uppercased())\(el.id)"] = el.tags ?? [:] }
        }
        func get(_ url: URL, timeout: TimeInterval) async throws -> Elements {
            var req = URLRequest(url: url)
            req.timeoutInterval = timeout
            let (data, response) = try await SearchHTTP.session.data(for: req)
            try SearchHTTP.check(response)
            return try JSONDecoder().decode(Elements.self, from: data)
        }
        do {
            for (letter, word) in osmTypes {
                guard let numbers = byType[letter] else { continue }
                keep(try await get(URL(string: "https://api.openstreetmap.org/api/0.6/\(word)s.json?\(word)s=\(numbers.joined(separator: ","))")!, timeout: 5))
            }
        } catch {
            // one of them deleted since Photon's copy (the API then answers nothing at all): Overpass skips those
            let parts = osmTypes.compactMap { t in byType[t.letter].map { "\(t.word)(id:\($0.joined(separator: ",")));" } }.joined()
            let query = "[out:json][timeout:8];(\(parts));out tags;"
            if let q = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+;"))),
               let url = URL(string: "https://overpass-api.de/api/interpreter?data=\(q)"), let e = try? await get(url, timeout: 6) { keep(e) }
        }
        return out
    }

    /// A place with what its OpenStreetMap tags say: website, hours, phone, photo, a score.
    static func apply(_ tags: [String: String], to place: SearchResult) -> SearchResult {
        var r = place
        let site = tags["website"] ?? tags["contact:website"] ?? ""
        let website = site.hasPrefix("http://") || site.hasPrefix("https://") ? site : (site.isEmpty ? "" : "https://" + site)
        let hours = tags["opening_hours"] ?? ""
        let phone = tags["phone"] ?? tags["contact:phone"] ?? ""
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
        if let i = tags["image"], i.range(of: "^https://[^\\s]+\\.(jpe?g|png|webp)$", options: [.regularExpression, .caseInsensitive]) != nil { image = i }
        if image.isEmpty, let c = tags["wikimedia_commons"], c.lowercased().hasPrefix("file:") { image = commonsFile(c) }
        if !image.isEmpty { r.photo = image; r.info[PlaceInfo.image] = image }
        var extra = ""
        if let c = tags["cuisine"], !c.isEmpty { extra = String(c.split(separator: ";").first ?? "").replacingOccurrences(of: "_", with: " ") }
        else if let s = tags["stars"], !s.isEmpty { extra = "\(s)★ hotel" }
        let category = r.category ?? ""
        if !extra.isEmpty && !category.lowercased().contains(extra.lowercased()) { r.category = category.isEmpty ? extra : "\(category), \(extra)" }
        // well known: on Wikidata, with a photo, a website, its opening hours, more of its details mapped
        r.score = (tags["wikidata"] != nil ? 3 : 0) + (image.isEmpty ? 0 : 2) + (website.isEmpty ? 0 : 1.5) + (hours.isEmpty ? 0 : 1)
            + (Double(tags["stars"] ?? "").map { $0 * 0.4 } ?? 0) + Double(min(tags.count, 25)) / 10
        r.enriched = true
        r.subtitle = PhotonSearch.subtitle(r)
        return r
    }

    /// The places with their OpenStreetMap details (and Wikidata photos for those that only have an entry there).
    @concurrent static func enrich(_ list: [SearchResult]) async -> [SearchResult] {
        let todo = list.filter { $0.origin == .place && !$0.enriched && osmParts($0.osmID) != nil }
        if todo.isEmpty { return list }
        let tags = await tags(for: todo.compactMap(\.osmID))
        var updated: [String: SearchResult] = [:]
        for r in todo { updated[r.id] = apply(tags[r.osmID ?? ""] ?? [:], to: r) }
        let wikidata = updated.values.filter { $0.photo == nil && $0.info[PlaceInfo.wikidata] != nil }
        if !wikidata.isEmpty {
            let pics = await wikidataImages(wikidata.map { ($0.info[PlaceInfo.wikidata]!, "P18") })
            for r in wikidata {
                if let url = pics["\(r.info[PlaceInfo.wikidata]!):P18"], var u = updated[r.id] {
                    u.photo = url
                    u.info[PlaceInfo.image] = url
                    u.score = (u.score ?? 0) + 2
                    updated[r.id] = u
                }
            }
        }
        return list.map { updated[$0.id] ?? $0 }
    }
}

/// The Wikidata pictures found so far ("Q72:P18" → URL, "" for none): typing asks for the same ones.
actor WikidataMemory {
    static let shared = WikidataMemory()
    private var seen: [String: String] = [:]
    func url(for key: String) -> String? { seen[key] }
    func set(_ key: String, _ url: String) { seen[key] = url }
}
