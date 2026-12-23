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
    private static let afterNameRe = Rx(#"^[\s\S]*</b>"#, ignoringCase: true), muniRe = Rx(#"(?:^|\s)-\s([\s\S]*)\z"#)

    private static func first(_ re: NSRegularExpression, in s: String) -> String? {
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges > 1 else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    private static func tagContent(_ open: String, _ close: String, in s: String) -> String? {
        guard let r1 = s.range(of: open, options: .caseInsensitive),
              let r2 = s.range(of: close, options: .caseInsensitive, range: r1.upperBound..<s.endIndex) else { return nil }
        let inner = s[r1.upperBound..<r2.lowerBound]
        // Match non-dotall `<b>(.*?)</b>`: reject line breaks inside the tag.
        guard !inner.utf8.contains(10) && !inner.utf8.contains(13) else { return nil }
        return String(inner)
    }

    private static func firstCanton(in s: String) -> String? {
        let u = s.utf8
        var i = u.startIndex
        while i < u.endIndex {
            if u[i] == 40 { // '('
                let i1 = u.index(after: i)
                if u.distance(from: i1, to: u.endIndex) >= 3 {
                    let i2 = u.index(after: i1), i3 = u.index(after: i2)
                    if u[i1] >= 65 && u[i1] <= 90 && u[i2] >= 65 && u[i2] <= 90 && u[i3] == 41 {
                        return String(decoding: u[i1..<i3], as: UTF8.self)
                    }
                }
            }
            i = u.index(after: i)
        }
        return nil
    }

    private static func stripTags(_ s: String) -> String {
        if PerfFlags.useOld {
            return tagRe.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard s.utf8.contains(60) else { return s.trimmingCharacters(in: .whitespacesAndNewlines) } // '<'
        var out: [UInt8] = []
        out.reserveCapacity(s.utf8.count)
        var inside = false
        for b in s.utf8 {
            if b == 60 { inside = true }
            else if b == 62 { inside = false }
            else if !inside { out.append(b) }
        }
        return String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripBoldBlocks(_ s: String) -> String {
        var cur = s
        while let r1 = cur.range(of: "<b>", options: .caseInsensitive),
              let r2 = cur.range(of: "</b>", options: .caseInsensitive, range: r1.upperBound..<cur.endIndex) {
            cur.removeSubrange(r1.lowerBound..<r2.upperBound)
        }
        return cur
    }

    private static func collapse(_ s: String) -> String { s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }

    private static func containsWord(_ word: String, in s: String) -> Bool {
        var searchRange = s.startIndex..<s.endIndex
        while let r = s.range(of: word, range: searchRange) {
            let leftOK = r.lowerBound == s.startIndex || !(s[s.index(before: r.lowerBound)].isLetter || s[s.index(before: r.lowerBound)].isNumber || s[s.index(before: r.lowerBound)] == "_")
            let rightOK = r.upperBound == s.endIndex || !(s[r.upperBound].isLetter || s[r.upperBound].isNumber || s[r.upperBound] == "_")
            if leftOK && rightOK { return true }
            searchRange = r.upperBound..<s.endIndex
        }
        return false
    }

    /// The gazetteer's class and type words → a kind and a short label ("Lake", "Place").
    static func gazetteerKind(type: String, objectclass oc: String) -> (kind: SearchKind, label: String) {
        let t = type.lowercased()
        if PerfFlags.useOld {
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
        if t.contains("local name") || t.contains("field name") { return (.nature, "Area") }
        if oc.contains("SIEDLUNG") || t.contains("populated") || t.contains("settlement") || t.contains("place") || t.contains("quarter") || t.contains("district") { return (.city, "Place") }
        if oc.contains("GEWAESSER") || t.contains("lake") || t.contains("pond") || t.contains("reservoir") {
            return (.water, (t.contains("river") || t.contains("stream") || t.contains("brook")) ? "River" : "Lake")
        }
        if t.contains("river") || t.contains("stream") || t.contains("brook") || t.contains("waterfall") { return (.water, type) }
        if t.contains("peak") || t.contains("summit") || t.contains("mountain") || t.contains("hill") || t.contains("pass") || t.contains("viewpoint") || t.contains("ridge") || t.contains("rock") || t.contains("glacier") { return (.mountain, type) }
        if containsWord("station", in: t) || containsWord("stop", in: t) { return (.station, type) }
        if t.contains("forest") || t.contains("wood") || t.contains("park") || t.contains("meadow") || t.contains("nature") { return (.nature, type) }
        if oc.contains("GEBAEUDE") || t.contains("building") { return (.building, "Building") }
        return (.other, type)
    }

    /// swisstopo's label → a short main name and a grey detail line.
    static func parse(_ attrs: Answer.Attrs) -> (title: String, subtitle: String, kind: SearchKind) {
        let label = attrs.label ?? ""
        let bold: String, italic: String, canton: String
        if PerfFlags.useOld {
            bold = stripTags(first(boldRe, in: label) ?? "")
            italic = collapse(stripTags(first(italicRe, in: label) ?? ""))
            canton = first(cantonRe, in: label) ?? ""
        } else {
            bold = stripTags(tagContent("<b>", "</b>", in: label) ?? "")
            italic = collapse(stripTags(tagContent("<i>", "</i>", in: label) ?? ""))
            canton = firstCanton(in: label) ?? ""
        }
        let cantonName = cantons[canton] ?? canton
        switch attrs.origin {
        case "address":
            // the street and number are what is left of the label without its <b>postcode town</b>
            var street: String
            if PerfFlags.useOld {
                street = stripTags(boldRe.stringByReplacingMatches(in: label, options: [], range: NSRange(location: 0, length: (label as NSString).length), withTemplate: ""))
                street = street.replacingOccurrences(of: "\\s*#\\s*$", with: "", options: .regularExpression)
            } else {
                street = stripTags(stripBoldBlocks(label))
                while street.last == " " || street.last == "\t" { street.removeLast() }
                if street.last == "#" {
                    street.removeLast()
                    while street.last == " " || street.last == "\t" { street.removeLast() }
                }
            }
            return (street.isEmpty ? bold : street, bold, .address)
        case "gg25":
            var name = bold
            if PerfFlags.useOld {
                name = bold.replacingOccurrences(of: "\\s*\\([A-Z]{2}\\)\\s*$", with: "", options: .regularExpression)
            } else {
                var end = name.endIndex
                while end > name.startIndex && name[name.index(before: end)].isWhitespace { end = name.index(before: end) }
                if name.distance(from: name.startIndex, to: end) >= 4 {
                    let closeIdx = name.index(before: end)
                    let c2 = name.index(before: closeIdx), c1 = name.index(before: c2), openIdx = name.index(before: c1)
                    if name[closeIdx] == ")" && name[openIdx] == "(" &&
                       name[c1].isASCII && name[c1].isUppercase && name[c2].isASCII && name[c2].isUppercase {
                        var cut = openIdx
                        while cut > name.startIndex && name[name.index(before: cut)].isWhitespace { cut = name.index(before: cut) }
                        name = String(name[..<cut])
                    }
                }
            }
            return (name, ["Municipality", cantonName].filter { !$0.isEmpty }.joined(separator: " · "), .city)
        case "zipcode":
            if PerfFlags.useOld {
                if let m = bold.range(of: "^(\\d{4})\\s*-\\s*(.+)$", options: .regularExpression) {
                    let parts = bold[m].split(separator: "-", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                    if parts.count == 2 { return (parts[1], "Postcode \(parts[0])", .postcode) }
                }
                return (bold, "Postcode", .postcode)
            }
            let u = bold.utf8
            if u.count >= 6 {
                let i4 = u.index(u.startIndex, offsetBy: 4)
                if u[u.startIndex..<i4].allSatisfy({ $0 >= 48 && $0 <= 57 }) {
                    var j = i4
                    while j < u.endIndex && (u[j] == 32 || u[j] == 9) { j = u.index(after: j) }
                    if j < u.endIndex && u[j] == 45 { // '-'
                        var k = u.index(after: j)
                        while k < u.endIndex && (u[k] == 32 || u[k] == 9) { k = u.index(after: k) }
                        if k < u.endIndex {
                            return (String(bold[k...]).trimmingCharacters(in: .whitespaces), "Postcode \(bold[..<i4])", .postcode)
                        }
                    }
                }
            }
            return (bold, "Postcode", .postcode)
        default: // gazetteer: "<i>Type</i> <b>Name</b> (BE) - Municipality,Municipality,…"
            let afterBold: String
            if PerfFlags.useOld {
                afterBold = stripTags(afterNameRe.replace(label, ""))
            } else if let r = label.range(of: "</b>", options: [.caseInsensitive, .backwards]) {
                afterBold = stripTags(String(label[r.upperBound...]))
            } else {
                afterBold = stripTags(label)
            }
            let muniRaw: Substring
            if let r = afterBold.range(of: " - ") {
                muniRaw = afterBold[r.upperBound...]
            } else if afterBold.hasPrefix("- ") {
                muniRaw = afterBold.dropFirst(2)
            } else {
                muniRaw = ""
            }
            let munis = muniRaw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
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

    static func url(_ text: String) -> URL { url(text, language: SearchHTTP.language(of: ["de", "fr", "it", "rm", "en"])) }

    @concurrent static func search(_ text: String, web: SearchWeb, memory: AnswerMemory) async throws -> [SearchResult] {
        let url = url(text)
        return results(try await memory.kept(url.absoluteString) { try JSONDecoder().decode(Answer.self, from: try await web.get(url, 8)) })
    }
}
