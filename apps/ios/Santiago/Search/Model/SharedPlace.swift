import Foundation

/// A place that comes from another app: a link of Google Maps, Apple Maps, OpenStreetMap or OsmAnd, a `geo:` address,
/// coordinates in a text, or an address written on one line or two. The port of `sharedPlace()` in
/// apps/web/src/shared-journey.ts. Pure code: the app reads links with it, and a share extension can.
nonisolated struct SharedPlace: Equatable, Sendable {
    /// Where it is, when the text or link says so.
    var at: LatLon?
    var name: String?
    /// What to search for when it does not.
    var q: String?

    /// What was shared: a share sheet's title, text and link; each may be missing.
    struct Shared: Equatable, Sendable {
        var title: String?
        var text: String?
        var url: String?
        init(title: String? = nil, text: String? = nil, url: String? = nil) {
            self.title = title; self.text = text; self.url = url
        }
    }

    /// What is read of each field, and the longest text searched for.
    static let maxField = 4000, maxQuery = 120

    /// The place in what was shared; nil when there is none ("No place found in what was shared.").
    init?(_ shared: Shared) {
        func field(_ s: String?) -> String {
            String((s ?? "").prefix(Self.maxField))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let title = field(shared.title), text = field(shared.text), url = field(shared.url)
        let all = [text, url, title].filter { !$0.isEmpty }.joined(separator: "\n")
        if all.isEmpty { return nil }
        let links = P.url.all(all).map { P.linkEnd.replace($0[0] ?? "", "") }
        let lines = P.url.replace(text + "\n" + title, " ").components(separatedBy: .newlines)
            .map { P.label.replace(P.tidy($0), "") }
            .filter { P.letter.test($0) && !P.dms.test($0) }
        let found = lines.map(LineAddress.init(line:)), address = LineAddress.best(found)
        let name = lines.indices.first { i in !(address?.used.contains(i) ?? false) && !(found[i]?.post ?? false) }
            .map { lines[$0] }
            ?? address?.before.flatMap { P.digit.test($0) ? nil : $0 }
        let label = name ?? address?.q

        if let geo = P.geo.exec(all) {
            var place = SharedPlace(at: P.point(geo[1], geo[2]))
            if let query = geo[3], !query.isEmpty { place.read(geoQuery: query) }
            if place.at != nil, (place.name ?? "").isEmpty, let label { place.name = label }
            if place.at != nil || !(place.q ?? "").isEmpty { self = place; return }
        }
        for link in links {
            if let p = P.linkPoint(link) { self.init(at: p.at, name: name ?? p.name ?? address?.q); return }
        }
        if let at = P.pointOf(P.textAt.exec(P.url.replace(all, " "))) { self.init(at: at, name: label); return }
        if let d = P.dms.exec(all), let at = P.point(P.degrees(d, 1), P.degrees(d, 5)) { self.init(
            at: at,
            name: label
        ); return }

        let fromLink = P.linkQuery.exec(url) ?? P.linkQuery.exec(all)
        let q = address?.q ?? fromLink.map { P.tidy(P.decode($0[1] ?? $0[2] ?? "")) } ?? ""
        if !q.isEmpty { self.init(name: name == q ? nil : name, q: q) }
        else if let name { self.init(q: name) }
        else { return nil }
    }

    init(at: LatLon? = nil, name: String? = nil, q: String? = nil) {
        self.at = at
        self.name = (name ?? "").isEmpty ? nil : name
        self.q = q
    }

    /// `?q=` of a geo: address: "47.37,8.54(Name)", a name beside the point, or a text to search for.
    private mutating func read(geoQuery query: String) {
        let text = P.decode(P.geoQ.exec(query)?[1] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let m = P.geoPoint.exec(text), let at = P.point(m[1], m[2]) {
            self.at = at
            if let n = m[3], !n.isEmpty { name = P.tidy(n) }
        } else if !text.isEmpty {
            if at != nil { name = P.tidy(text) } else { q = P.tidy(text) }
        }
    }

    // MARK: Links into the app

    /// What a link into the app shares: `#go=share&text=…`, or the web app's share target `?title=…&text=…&url=…`.
    static func shared(hash: String, search: String) -> Shared? {
        if hash == "#go=share" || hash.hasPrefix("#go=share&") { return read(P.fields(String(hash.dropFirst()))) }
        let p = P.fields(search.hasPrefix("?") ? String(search.dropFirst()) : search)
        return ["title", "text", "url"].contains { p[$0] != nil } ? read(p) : nil
    }

    /// The same of a whole address (`https://…/?text=…`, `santiago://…#go=share&text=…`).
    static func shared(url: URL) -> Shared? {
        let c = URLComponents(url: url, resolvingAgainstBaseURL: false)
        return shared(hash: c?.percentEncodedFragment.map { "#" + $0 } ?? "", search: c?.percentEncodedQuery ?? "")
    }

    private static func read(_ p: [String: String])
        -> Shared
    {
        Shared(title: p["title"], text: p["text"], url: p["url"])
    }
}

/// An address found in one line: "Kunsthaus Zürich, Heimplatz 1, 8001 Zürich".
private nonisolated struct LineAddress {
    var text: String
    var town: String?
    var before: String?
    var street: Bool
    var post: Bool

    init?(line: String) {
        // "6, Place du Petit-Saconnex" → "Place du Petit-Saconnex 6"
        let turned = P.numberFirst.replace(line) { m in
            "\(m[1] ?? "")\((m[3] ?? "").trimmingCharacters(in: .whitespaces)) \((m[2] ?? "").trimmingCharacters(in: .whitespaces))"
        }
        let parts = P.comma.split(turned)
        // where a part has its postcode: 0 = at its start (a town), later = after the street ("Kramgasse 12 3011 Bern")
        let posts = parts
            .map { p in P.postcode.exec(p).map { p.distance(from: p.startIndex, to: $0.range.lowerBound) } }
        let streets = parts.indices.map { P.street.test(parts[$0]) || (posts[$0] ?? 0) > 0 }
        guard let first = parts.indices.first(where: { streets[$0] || posts[$0] != nil }) else { return nil }
        let lastPost = posts.lastIndex { $0 != nil }, lastStreet = streets.lastIndex(of: true)
        let to = lastPost.map { max($0, lastStreet ?? -1) } ?? parts.count - 1
        street = lastStreet != nil
        post = lastPost != nil
        text = parts[(street ? first : 0) ... to].joined(separator: ", ")
        town = posts.firstIndex { $0 != nil }.map { parts[$0 ... to].joined(separator: ", ") }
        before = street && first > 0 ? parts[..<first].joined(separator: ", ") : nil
    }

    /// The address of a text: the line with a postcode, joined to the street above it when it has none itself; otherwise
    /// the first line with a street and number.
    static func best(_ found: [LineAddress?]) -> (q: String, used: [Int], before: String?)? {
        if let pi = found.firstIndex(where: { $0?.post == true }), let a = found[pi] {
            if !a.street, pi > 0, let above = found[pi - 1], above.street, !above.post {
                return (
                    String("\(above.text), \(a.town ?? "")".prefix(SharedPlace.maxQuery)),
                    [pi - 1, pi],
                    above.before
                )
            }
            return (a.text, [pi], a.before)
        }
        guard let i = found.firstIndex(where: { $0?.street == true }), let a = found[i] else { return nil }
        return (a.text, [i], a.before)
    }
}

/// The patterns, as in apps/web/src/shared-journey.ts.
private nonisolated enum P {
    static let num = #"(-?[0-9]{1,3}(?:\.[0-9]+)?)"#, dec = #"(-?[0-9]{1,3}\.[0-9]+)"#
    /// A coordinate ends here: "12.50,13.20+CHF" is a price.
    static let end = #"(?![0-9.])(?=\s*(?:\z|[,&#/;?(]))"#
    static let geo = Rx("geo:\(num),\(num)[^?\\s]*(?:\\?([^\\n]*))?", ignoringCase: true)
    static let geoQ = Rx("(?:^|&)q=([^&]*)")
    static let geoPoint = Rx("^\(num)\\s*,\\s*\(num)\\s*(?:\\((.*)\\))?\\z")
    static let linkAt = Rx(
        "[?&](?:q|ll|query|destination|daddr|center|coordinate|pin)=(?:loc:\\s*)?\(dec)(?:\\s*,\\s*|\\s+)\(dec)\(end)",
        ignoringCase: true
    )
    static let pinAt = Rx(#"!3d(-?[0-9]{1,3}\.[0-9]+)!4d(-?[0-9]{1,3}\.[0-9]+)(?![0-9.])"#)
    static let viewAt = Rx("@\(dec),\\s*\(dec)\(end)")
    static let searchLink = Rx("/maps/search/", ignoringCase: true)
    static let osmAt = Rx(
        "#map=[0-9]{1,2}(?:\\.[0-9]+)?/\(dec)/\(dec)\(end)|[?&]m?lat=\(dec)&m?(?:lon|lng)=\(dec)\(end)",
        ignoringCase: true
    )
    static let linkNames = [
        Rx(#"[?&]name=([^&#\s]+)"#, ignoringCase: true),
        Rx(#"/maps/place/([^/@?#\s]+)"#, ignoringCase: true),
        Rx(#"[?&](?:q|query)=([^&#\s]+)"#, ignoringCase: true)
    ]
    static let linkQuery = Rx(
        #"[?&](?:q|query|destination|daddr|address)=([^&#\s]+)|/maps/search/([^/@?#\s]+)"#,
        ignoringCase: true
    )
    static let textAt = Rx(#"(?<![0-9.])(-?[0-9]{1,2}\.[0-9]{3,})\s*[,;]\s*(-?[0-9]{1,3}\.[0-9]{3,})(?![0-9.])"#)
    private static func dmsPart(_ digits: String) -> String {
        "([0-9]{\(digits)})°\\s*([0-9]{1,2})['′’‘]\\s*([0-9]{1,2}(?:\\.[0-9]+)?)(?:[\"″”“]|['’]{2})?\\s*"
    }
    static let dms = Rx("\(dmsPart("1,2"))([NS])[\\s,]+\(dmsPart("1,3"))([EW])", ignoringCase: true)
    static let url = Rx(#"https?://\S+|geo:[^\s?]*(?:\?[^\n]*)?"#, ignoringCase: true)
    /// (tried only where a row of these signs begins, here and in `tail`: from each sign of a long one it takes seconds)
    static let linkEnd = Rx(#"(?<![.,;:!?"'])[.,;:!?"']+\z"#)
    static let country = Rx(#"(?:^|,)\s*(?:Switzerland|Schweiz|Suisse|Svizzera|Svizra|CH)\s*\z"#, ignoringCase: true)
    static let label = Rx(
        #"^(?:(?:my |current |live |shared )?location|dropped pin|pin|(?:mein )?standort|ort|adresse|address|position|lieu|"#
            +
            #"emplacement|posizione|indirizzo|luogo|coordinates|koordinaten|treffpunkt|meeting point|here|hier|map|karte|link)\s*(?::\s*|\z)"#,
        ignoringCase: true
    )
    static let number = #"[0-9]{1,4}\s*[a-z]?(?:\s*(?:bis|ter))?(?:\s*[-/–]\s*[0-9]{1,4}\s*[a-z]?)?"#
    static let street = Rx("^\\p{L}.*?\\p{L}{3}\\.?\\s+\(number)\\z", ignoringCase: true)
    static let postcode = Rx(#"(?<![\p{L}0-9.])(?:CH-)?[1-9][0-9]{3}\s+\p{L}"#)
    static let numberFirst = Rx(
        "(^|,\\s*)(\(number))\\s*,?\\s+((?:rue|ruelle|place|pl\\.|avenue|av\\.|chemin|ch\\.|route|rte\\.?|boulevard|bd|quai|allée|"
            + "impasse|passage|promenade|sentier|via|viale|piazza|vicolo|strada)(?=\\s)[^,]*)",
        ignoringCase: true
    )
    static let comma = Rx(#"\s*,\s*"#), letter = Rx(#"\p{L}"#), digit = Rx("[0-9]"), decimal = Rx(#"[0-9]\.[0-9]"#)
    static let escapes = Rx("(?:%[0-9a-f]{2})+", ignoringCase: true), spaces = Rx(#"\s+"#),
               tail = Rx("(?<![ :;,–-])[ :;,–-]+\\z")

    static func point(_ lat: Double?, _ lon: Double?) -> LatLon? {
        guard let lat, let lon, lat.isFinite, lon.isFinite, abs(lat) <= 90, abs(lon) <= 180,
              lat != 0 || lon != 0 else { return nil }
        return LatLon(lat: lat, lon: lon)
    }
    static func point(_ lat: String?, _ lon: String?) -> LatLon? {
        point(
            lat.flatMap(Double.init),
            lon.flatMap(Double.init)
        )
    }

    static func pointOf(_ m: Rx.Match?) -> LatLon? {
        let g = (m?.groups.dropFirst() ?? []).compactMap { $0 }
        return g.count >= 2 ? point(g[0], g[1]) : nil
    }

    /// Degrees, minutes, seconds and side from group `i` on.
    static func degrees(_ m: Rx.Match, _ i: Int) -> Double? {
        guard let d = m[i].flatMap(Double.init), let min = m[i + 1].flatMap(Double.init),
              let s = m[i + 2].flatMap(Double.init), let side = m[i + 3] else { return nil }
        return (d + min / 60 + s / 3600) * (["S", "W"].contains(side.uppercased()) ? -1 : 1)
    }

    /// "+" and %-escapes as text; an escape that is not UTF-8 stays as written.
    static func decode(_ s: String) -> String {
        escapes
            .replace(s.replacingOccurrences(of: "+", with: " ")) { m in
                (m[0] ?? "").removingPercentEncoding ?? m[0] ?? ""
            }
    }

    static func tidy(_ s: String) -> String {
        var t = tail.replace(spaces.replace(s, " "), "")
        t = country.replace(t, "").trimmingCharacters(in: .whitespacesAndNewlines)
        return tail.replace(String(t.prefix(SharedPlace.maxQuery)), "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The point a map link carries (its pin, before its query, before the middle of its view), and the place's name.
    static func linkPoint(_ raw: String) -> (at: LatLon, name: String?)? {
        let link = decode(raw)
        guard let at = pointOf(pinAt.exec(link)) ?? pointOf(linkAt.exec(link)) ?? pointOf(osmAt.exec(link))
            ?? (searchLink.test(link) ? nil : pointOf(viewAt.exec(link))) else { return nil }
        for re in linkNames {
            let name = re.exec(raw).map { tidy(decode($0[1] ?? "")) } ?? ""
            if letter.test(name) && !decimal.test(name) { return (at, name) }
        }
        return (at, nil)
    }

    /// The fields of a query (`a=1&b=2`), the first of each name.
    static func fields(_ query: String) -> [String: String] {
        var out: [String: String] = [:]
        for pair in query.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                .map { decode(String($0)) }
            if out[kv[0]] == nil { out[kv[0]] = kv.count > 1 ? kv[1] : "" }
        }
        return out
    }
}
