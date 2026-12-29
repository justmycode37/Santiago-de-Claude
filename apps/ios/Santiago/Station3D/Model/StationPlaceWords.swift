import Foundation

/// Which words of a way out's name are ours ("underpass", "north side") and which a name ("Bahnhofplatz"), so that only
/// ours are translated (station-route.ts `placeWords`).
nonisolated enum StationPlaceWords {
    struct Piece: Hashable, Sendable { var text: String; var isName: Bool }

    private static let ours = Set("""
    underpass overpass footbridge bridge tunnel passage gallery concourse hall forecourt promenade plaza terrace deck island portal ramp stairs steps lift lifts escalator exit \
    entrance doors door path footpath sidewalk crossing access building station stop stops terminal bus tram ferry pier bay bays platform platforms tracks railway parking car \
    cycle foot main central middle lower upper sunken underground provisional harbour lake village town centre tower top end side hillside north south east west north-east \
    north-west south-east south-west northbound southbound to and the from of under along towards across road former eastbound westbound east-bound west-bound zebra wing \
    unnumbered southeast south-bound north-bound skybridge public passages mouth lakeside hub historic gondola elevator edges edge cycleway canopy boats atrium arcade viaduct \
    park breezeway riverbank canopies street streets underpasses
    """.split(separator: " ").map(String.init))
    private static let namesToo: Set<String> = [
        "Passage",
        "Promenade",
        "Plaza",
        "Tunnel",
        "Terminal",
        "Gallery",
        "Park"
    ]

    private static func isOurs(_ w: String) -> Bool {
        ours.contains(w.lowercased()) && !namesToo.contains(w)
    }
    private static func isGlueChar(_ c: Character) -> Bool {
        c.isWhitespace || ",&/()".contains(c)
    }
    private static func isGlue(_ t: String) -> Bool {
        t.allSatisfy(isGlueChar) || t.range(
            of: #"^(?:[A-Z]|[\d/.]+|[A-Z\d]{1,2}[–-][A-Z\d]{1,2})$"#,
            options: .regularExpression
        ) != nil
    }

    /// "(…)" pieces, and the text between them cut after each " / ".
    private static func segments(_ text: String) -> [String] {
        var out: [String] = [], cur = "", inside = false
        func flush() {
            if !cur.isEmpty { out.append(cur) }; cur = ""
        }
        for c in text {
            if c == "(" { flush(); cur = "("; inside = true }
            else if c == ")" {
                if inside { cur.append(c); flush(); inside = false } else { flush(); out.append(")") }
            } else {
                cur.append(c)
                if !inside && cur.hasSuffix(" / ") { flush() }
            }
        }
        flush()
        return out
    }

    private static func tokens(_ seg: String) -> [String] {
        var out: [String] = [], glue: Bool?
        for c in seg {
            let g = isGlueChar(c)
            if g == glue { out[out.count - 1].append(c) } else { out.append(String(c)); glue = g }
        }
        return out
    }

    static func split(_ text: String) -> [Piece] {
        var out: [Piece] = []
        for seg in segments(text) {
            let toks = tokens(seg), words = toks.filter { !isGlue($0) }, paren = seg.hasPrefix("("),
                allOurs = words.allSatisfy(isOurs)
            var from = toks.count
            if !paren && !allOurs {
                for k in toks.indices.reversed() where !isGlue(toks[k]) {
                    if isOurs(toks[k]) && toks[k] == toks[k].lowercased() { from = k } else { break }
                }
            }
            let name = toks.indices.map { paren || allOurs ? !isOurs(toks[$0]) : $0 < from }
            var prev: Bool?
            for (k, t) in toks.enumerated() {
                let glue = isGlue(t)
                let isName = glue ? prev ?? (k ..< toks.count).first { !isGlue(toks[$0]) }
                    .map { name[$0] } ?? false : name[k]
                if let last = out.last, last.isName == isName { out[out.count - 1].text += t } else { out.append(Piece(
                    text: t,
                    isName: isName
                )) }
                if !glue { prev = name[k] }
            }
        }
        return out
    }
}
