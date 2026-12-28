import Foundation

/// How text read off a vehicle's display (or a stop sign) is normalised and compared, without a dictionary: OCR text is
/// never rewritten, only folded to comparable words. A port of the web app's `apps/web/src/arcore.ts` (DisplayText), itself a
/// port of the archived RightSide app's matcher; same rules and constants, so the display bench gives the same numbers.
nonisolated enum DisplayText {
    static let abbreviations: [String: String] = [
        "bhf": "bahnhof", "bf": "bahnhof", "bahnhf": "bahnhof", "hbf": "hauptbahnhof", "hb": "hauptbahnhof",
        "str": "strasse", "pl": "platz", "stn": "station",
    ]

    /// "ß" → "ss", accents dropped, lower case: "Zürich" → "zurich".
    static func fold(_ s: String) -> String {
        let decomposed = s.replacingOccurrences(of: "ß", with: "ss").decomposedStringWithCompatibilityMapping
        var out = String.UnicodeScalarView()
        for scalar in decomposed.unicodeScalars where !(0x300 ... 0x36F).contains(scalar.value) {
            out.append(scalar)
        }
        return String(out).lowercased()
    }

    /// Lowercased, accent-free ASCII alphanumeric words; "9Wankdorf" → "9", "wankdorf"; known abbreviations expanded.
    static func words(_ value: String) -> [String] {
        if let hit = wordCache.get(value) { return hit }
        let out = makeWords(value)
        wordCache.put(value, out)
        return out
    }

    private static let wordCache = ClearingCache<[String]>(limit: 4096)
    private static let variantCache = ClearingCache<[Variant]>(limit: 512)

    private static func makeWords(_ value: String) -> [String] {
        var raw: [String] = []
        var current = ""
        for scalar in fold(value).unicodeScalars {
            if (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9") {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                raw.append(current)
                current = ""
            }
        }
        if !current.isEmpty { raw.append(current) }
        var split: [String] = []
        for w in raw {
            // "9wankdorf": a route number glued to a word of at least three letters
            let digits = w.prefix(while: \.isASCIIDigit)
            let rest = w.dropFirst(digits.count)
            if (1 ... 3).contains(digits.count), rest.count >= 3, rest.allSatisfy(\.isASCIILetter) {
                split.append(String(digits))
                split.append(String(rest))
            } else {
                split.append(w)
            }
        }
        var out: [String] = []
        for w in split {
            if w.count > 4, w.hasSuffix("bhf") {
                out.append(String(w.dropLast(3)))
                out.append("bahnhof")
                continue
            }
            out.append(abbreviations[w] ?? w)
        }
        return out
    }

    static func canonical(_ value: String) -> String {
        words(value).joined(separator: " ")
    }

    /// Route numerals on Swiss displays: 1–3 digits, an optional one- or two-letter prefix (N1, S7) or one-letter
    /// suffix (10E).
    static func isRouteToken(_ w: String) -> Bool {
        let s = Array(w)
        var i = 0
        while i < s.count, i < 2, s[i].isASCIILetter { i += 1 }
        var digits = 0
        while i < s.count, s[i].isASCIIDigit { i += 1; digits += 1 }
        guard (1 ... 3).contains(digits) else { return false }
        if i < s.count, s[i].isASCIILetter { i += 1 }
        return i == s.count && s.allSatisfy { $0.isASCIILetter || $0.isASCIIDigit }
    }

    /// "Bus 10" → "10", "T 9" → "9", "S7" → "s7".
    static func lineKey(_ line: String) -> String {
        let joined = words(line).joined()
        for p in ["bus", "tram", "nfb", "nft", "b", "t"] where joined.hasPrefix(p) {
            let rest = String(joined.dropFirst(p.count))
            if isNumberWithOptionalLetter(rest) { return rest }
        }
        return joined
    }

    /// /^\d{1,3}[a-z]?$/
    private static func isNumberWithOptionalLetter(_ s: String) -> Bool {
        let digits = s.prefix(while: \.isASCIIDigit)
        guard (1 ... 3).contains(digits.count) else { return false }
        let rest = s.dropFirst(digits.count)
        return rest.isEmpty || (rest.count == 1 && rest.first!.isASCIILetter)
    }

    /// Glyphs OCR confuses on LED displays, mapped to one: O/0, I/1, L/1, S/5, B/8, Z/2, G/6.
    static func confusionKey(_ t: String) -> String {
        let map: [Character: Character] = ["o": "0", "i": "1", "l": "1", "s": "5", "b": "8", "z": "2", "g": "6"]
        return String(t.map { map[$0] ?? $0 })
    }

    // MARK: Destinations as a display may render them

    static let genericStop: Set<String> = ["endstation", "busendstation", "tramendstation", "bahnhof", "post", "dorf",
                                           "zentrum", "schleife", "station", "gare", "stazione"]
    static let droppedTerminus: Set<String> = [
        "endstation",
        "busendstation",
        "tramendstation",
        "schleife",
        "post",
        "dorf"
    ]

    struct Variant: Equatable, Sendable {
        var words: [String]
        var weight: Double
    }

    /// How a display may render a destination ("Bern, Wankdorf Bahnhof" → "Wankdorf Bahnhof"), with a weight.
    static func weightedVariants(_ destination: String) -> [Variant] {
        if let hit = variantCache.get(destination) { return hit }
        var out: [Variant] = []
        func add(_ w: [String], _ weight: Double) {
            if !w.isEmpty, !out.contains(where: { $0.words == w }) { out.append(Variant(words: w, weight: weight)) }
        }
        add(words(destination), 1)
        if let comma = destination.firstIndex(of: ",") {
            let localityText = String(destination[..<comma])
            let locality = words(localityText), stop = words(String(destination[destination.index(after: comma)...]))
            if locality.count >= 2 { add(Array(locality.dropFirst()) + stop, 1) }
            if genericStop.contains(stop.joined()) || stop.allSatisfy({ genericStop.contains($0) }) {
                if droppedTerminus.contains(stop.joined()) || stop.allSatisfy({ droppedTerminus.contains($0) }) {
                    add(words(localityText), 0.92)
                }
                add(stop, 0.75)
            } else {
                add(stop, 1)
            }
        }
        variantCache.put(destination, out)
        return out
    }

    static func variants(_ d: String) -> [[String]] {
        weightedVariants(d).map(\.words)
    }

    // MARK: LED-aware edit distance

    /// The substitution cost of every pair of ASCII codes: letters LED matrices render alike cost half an edit, glyphs
    /// of the same shape none.
    static let cost: [Double] = {
        var c = [Double](repeating: 1, count: 128 * 128)
        for i in 0 ..< 128 { c[i * 128 + i] = 0 }
        func set(_ a: Character, _ b: Character, _ v: Double) {
            let x = Int(a.asciiValue!), y = Int(b.asciiValue!)
            c[x * 128 + y] = v
            c[y * 128 + x] = v
        }
        for (a, b) in [("a", "o"), ("c", "e"), ("f", "t"), ("b", "h"), ("h", "n"), ("i", "l"), ("u", "v"), ("v", "w"),
                       ("u", "w"), ("m", "w"), ("m", "n"), ("e", "o"), ("c", "o")] as [(Character, Character)]
        {
            set(a, b, 0.5)
        }
        for (a, b) in [("o", "0"), ("i", "1"), ("l", "1"), ("i", "l"), ("s", "5"), ("b", "8"), ("z", "2"), ("g", "6")]
            as [(Character, Character)]
        {
            set(a, b, 0)
        }
        return c
    }()

    static func bytes(_ s: String) -> [Int] {
        s.unicodeScalars.map { Int($0.value & 127) }
    }

    /// 1 − (LED-aware) Levenshtein distance / the longer length.
    static func similarity(bytes x: [Int], _ y: [Int]) -> Double {
        if x.isEmpty && y.isEmpty { return 1 }
        if x.isEmpty || y.isEmpty { return 0 }
        var prev = [Double](repeating: 0, count: y.count + 1)
        var cur = prev
        for j in 0 ... y.count { prev[j] = Double(j) }
        for i in 1 ... x.count {
            cur[0] = Double(i)
            let row = x[i - 1] * 128
            for j in 1 ... y.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost[row + y[j - 1]])
            }
            swap(&prev, &cur)
        }
        return 1 - prev[y.count] / Double(max(x.count, y.count))
    }

    static func similarity(_ a: String, _ b: String) -> Double {
        similarity(bytes: bytes(words(a).joined()), bytes(words(b).joined()))
    }

    static func destinationSimilarity(_ a: String, _ b: String) -> Double {
        var best = 0.0
        for x in variants(a) {
            for y in variants(b) { best = max(best, similarity(x.joined(), y.joined())) }
        }
        return best
    }

    /// Whether two names are the same destination. Only full renderings count, so a shared generic part ("Bahnhof" of
    /// "Bern, Bahnhof" and "Bern Wankdorf, Bahnhof") or a shared locality alone never makes two destinations one.
    static func sameDestination(_ a: String, _ b: String, threshold: Double = 0.9) -> Bool {
        let x = weightedVariants(a).filter { $0.weight >= 1 }, y = weightedVariants(b).filter { $0.weight >= 1 }
        for u in x {
            for v in y where similarity(u.words.joined(), v.words.joined()) >= threshold { return true }
        }
        return false
    }

    // MARK: Unicode words (VehicleTextRules)

    /// Lowercase, accent-free words joined by spaces; Unicode letters, marks and numbers kept.
    static func normalize(_ v: String) -> String {
        var parts: [String] = []
        var current = ""
        for scalar in fold(v).unicodeScalars {
            if isLetter(scalar) || isMark(scalar) || isNumber(scalar) {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                parts.append(current)
                current = ""
            }
        }
        if !current.isEmpty { parts.append(current) }
        return parts.joined(separator: " ")
    }

    static func hasLetter(_ s: String) -> Bool {
        s.unicodeScalars.contains(where: isLetter)
    }

    static func isLetter(_ s: Unicode.Scalar) -> Bool {
        switch s.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: return true
        default: return false
        }
    }

    static func isMark(_ s: Unicode.Scalar) -> Bool {
        switch s.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: return true
        default: return false
        }
    }

    static func isNumber(_ s: Unicode.Scalar) -> Bool {
        switch s.properties.generalCategory {
        case .decimalNumber, .letterNumber, .otherNumber: return true
        default: return false
        }
    }
}

nonisolated extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
    var isASCIILetter: Bool { isASCII && isLetter }
}

/// A memo the matcher's hot loop reads (words of a destination, its renderings): emptied when it grows past `limit`.
nonisolated final class ClearingCache<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Value] = [:]
    private let limit: Int

    init(limit: Int) {
        self.limit = limit
    }

    func get(_ key: String) -> Value? {
        lock.withLock { values[key] }
    }

    func put(_ key: String, _ value: Value) {
        lock.withLock {
            if values.count > limit { values.removeAll(keepingCapacity: true) }
            values[key] = value
        }
    }
}
