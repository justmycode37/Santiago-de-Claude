import Foundation

/// Addresses, towns, postcodes, mountains, lakes: swisstopo's SearchServer (api3.geo.admin.ch), as the web's
/// searchSwisstopo() and parseResult() in src/app/search.ts and search-places.ts.
nonisolated enum SwisstopoSearch {
    struct Answer: Decodable {
        var results: [Entry]?
        struct Entry: Decodable { var attrs: Attrs }
        struct Attrs: Decodable {
            /// The name as HTML: "<b>3011 - Bern</b>", "<i>Lake</i> <b>Thunersee</b> (BE) - Thun,Spiez".
            var label: String?
            var origin: String
            var lon: Double
            var lat: Double
            /// Gazetteer entries: the swissNAMES3D class ("TLM_SIEDLUNGSNAME", "TLM_GEWAESSER" …).
            var objectclass: String?
        }
    }

    static let cantons: [String: String] = [
        "AG": "Aargau", "AI": "Appenzell I.Rh.", "AR": "Appenzell A.Rh.", "BE": "Bern", "BL": "Basel-Landschaft", "BS": "Basel-Stadt",
        "FR": "Fribourg", "GE": "Geneva", "GL": "Glarus", "GR": "Graubünden", "JU": "Jura", "LU": "Lucerne", "NE": "Neuchâtel",
        "NW": "Nidwalden", "OW": "Obwalden", "SG": "St. Gallen", "SH": "Schaffhausen", "SO": "Solothurn", "SZ": "Schwyz",
        "TG": "Thurgau", "TI": "Ticino", "UR": "Uri", "VD": "Vaud", "VS": "Valais", "ZG": "Zug", "ZH": "Zurich",
    ]

    private static func regex(_ p: String, _ o: NSRegularExpression.Options = []) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: o) }
    private static let boldRe = regex("<b>(.*?)</b>", .caseInsensitive)
    private static let italicRe = regex("<i>(.*?)</i>", .caseInsensitive)
    private static let cantonRe = regex("\\(([A-Z]{2})\\)")
    private static let tagRe = regex("<[^>]*>")

    private static func first(_ re: NSRegularExpression, in s: String) -> String? {
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges > 1 else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    private static func stripTags(_ s: String) -> String {
        tagRe.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func collapse(_ s: String) -> String { s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }

    /// The gazetteer's class and type words → a kind and a short label ("Lake", "Place").
    static func gazetteerKind(type: String, objectclass oc: String) -> (kind: SearchKind, label: String) {
        let t = type.lowercased()
        func has(_ pattern: String, _ s: String) -> Bool { s.range(of: pattern, options: [.regularExpression]) != nil }
        if has("local name|field name", t) { return (.nature, "Area") }
        if has("SIEDLUNG", oc) || has("populated|settlement|place|quarter|district", t) { return (.city, "Place") }
        if has("GEWAESSER", oc) || has("lake|pond|reservoir", t) { return (.water, has("river|stream|brook", t) ? "River" : "Lake") }
        if has("river|stream|brook|waterfall", t) { return (.water, type) }
        if has("peak|summit|mountain|hill|pass|viewpoint|ridge|rock|glacier", t) { return (.mountain, type) }
        if has("\\bstation\\b|\\bstop\\b", t) { return (.station, type) }
        if has("forest|wood|park|meadow|nature", t) { return (.nature, type) }
        if has("GEBAEUDE", oc) || has("building", t) { return (.building, "Building") }
        return (.other, type)
    }

    /// swisstopo's label → a short main name and a grey detail line.
    static func parse(_ attrs: Answer.Attrs) -> (title: String, subtitle: String, kind: SearchKind) {
        let label = attrs.label ?? ""
        let bold = stripTags(first(boldRe, in: label) ?? "")
        let italic = collapse(stripTags(first(italicRe, in: label) ?? ""))
        let canton = first(cantonRe, in: label) ?? ""
        let cantonName = cantons[canton] ?? canton
        switch attrs.origin {
        case "address":
            // the street and number are what is left of the label without its <b>postcode town</b>
            var street = stripTags(boldRe.stringByReplacingMatches(in: label, options: [], range: NSRange(location: 0, length: (label as NSString).length), withTemplate: ""))
            street = street.replacingOccurrences(of: "\\s*#\\s*$", with: "", options: .regularExpression)
            return (street.isEmpty ? bold : street, bold, .address)
        case "gg25":
            let name = bold.replacingOccurrences(of: "\\s*\\([A-Z]{2}\\)\\s*$", with: "", options: .regularExpression)
            return (name, ["Municipality", cantonName].filter { !$0.isEmpty }.joined(separator: " · "), .city)
        case "zipcode":
            if let m = bold.range(of: "^(\\d{4})\\s*-\\s*(.+)$", options: .regularExpression) {
                let parts = bold[m].split(separator: "-", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2 { return (parts[1], "Postcode \(parts[0])", .postcode) }
            }
            return (bold, "Postcode", .postcode)
        default: // gazetteer: "<i>Type</i> <b>Name</b> (BE) - Municipality,Municipality,…"
            let after = stripTags(label).components(separatedBy: " - ")
            let munis = (after.count > 1 ? after[1] : "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let (kind, typeLabel) = gazetteerKind(type: italic, objectclass: attrs.objectclass ?? "")
            var whereText = ""
            if let m = munis.first, m != bold { whereText = m + (munis.count > 1 ? " +\(munis.count - 1)" : "") }
            var seen = Set<String>()
            whereText = [whereText, cantonName].filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: ", ") // not "Bern, Bern"
            return (bold, [typeLabel, whereText].filter { !$0.isEmpty }.joined(separator: " · "), kind)
        }
    }

    /// The rows of an answer: titled, without repeats.
    static func results(_ answer: Answer) -> [SearchResult] {
        var seen = Set<String>()
        return (answer.results ?? []).compactMap { entry -> SearchResult? in
            let a = entry.attrs
            let p = parse(a)
            let key = (p.title + "|" + p.subtitle).lowercased()
            guard !p.title.isEmpty, seen.insert(key).inserted else { return nil }
            return SearchResult(title: p.title, subtitle: p.subtitle, kind: p.kind, origin: SearchOrigin(rawValue: a.origin) ?? .gazetteer,
                                position: LatLon(lat: a.lat, lon: a.lon))
        }
    }

    static func url(_ text: String, language: String) -> URL {
        var c = URLComponents(string: "https://api3.geo.admin.ch/rest/services/api/SearchServer")!
        c.queryItems = [
            .init(name: "searchText", value: text), .init(name: "type", value: "locations"),
            .init(name: "origins", value: "zipcode,gg25,gazetteer,address"), .init(name: "sr", value: "4326"),
            .init(name: "limit", value: "15"), .init(name: "lang", value: language),
        ]
        return c.url!
    }

    @concurrent static func search(_ text: String) async throws -> [SearchResult] {
        let (data, response) = try await SearchHTTP.session.data(from: url(text, language: SearchHTTP.language(of: ["de", "fr", "it", "rm", "en"])))
        try SearchHTTP.check(response)
        return results(try JSONDecoder().decode(Answer.self, from: data))
    }
}

/// The search's shared HTTP: one session, a generic client name, the device's language.
nonisolated enum SearchHTTP {
    static let session: URLSession = {
        // Nothing asked (what you typed, near where) is kept on disk, and no cookie tells these services it is you again.
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.timeoutIntervalForRequest = 8
        c.httpAdditionalHeaders = ["User-Agent": "Santiago-iOS"]
        return URLSession(configuration: c)
    }()

    struct Failure: Error { var status: Int }

    static func check(_ response: URLResponse) throws {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw Failure(status: http.statusCode) }
    }

    /// The device's language when it is one of `supported`, else English.
    static func language(of supported: [String]) -> String {
        let code = Locale.current.language.languageCode?.identifier ?? "en"
        return supported.contains(code) ? code : "en"
    }
}
