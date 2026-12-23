import CoreLocation
import Foundation

/// A point on the map as two numbers, so results stay Hashable, Codable and Sendable.
nonisolated struct LatLon: Hashable, Codable, Sendable {
    var lat: Double
    var lon: Double

    init(lat: Double, lon: Double) { self.lat = lat; self.lon = lon }
    init(_ c: CLLocationCoordinate2D) { lat = c.latitude; lon = c.longitude }

    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }

    /// Great-circle distance in kilometres.
    func km(to o: LatLon) -> Double {
        let r = Double.pi / 180
        let dLat = (o.lat - lat) * r, dLon = (o.lon - lon) * r
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(lat * r) * cos(o.lat * r) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * 6371.0 * asin(min(1, h.squareRoot()))
    }

    func metres(to o: LatLon) -> Double { km(to: o) * 1000 }

    /// Whether the point lies in Switzerland or Liechtenstein (a rough box: pins can only be dropped there).
    var inSwitzerland: Bool { lat > 45.7 && lat < 47.9 && lon > 5.8 && lon < 10.6 }
}

/// Text helpers the search shares (src/app/search-places.ts, src/search-history.ts).
nonisolated enum Folding {
    /// Latin-1 Supplement (U+00C0..U+00FF, UTF-8 second byte 0x80..0xBF after 0xC3) -> folded ASCII byte.
    /// 0 means special/non-single-byte (0x9F = ß -> "ss", 0x97 = ×, 0xB7 = ÷, etc. -> fallback or literal).
    private static let latin1Fold: [UInt8] = [
        // 0x80..0x8F: À Á Â Ã Ä Å Æ Ç È É Ê Ë Ì Í Î Ï
        97, 97, 97, 97, 97, 97,  0, 99, 101, 101, 101, 101, 105, 105, 105, 105,
        // 0x90..0x9F: Ð Ñ Ò Ó Ô Õ Ö × Ø Ù Ú Û Ü Ý Þ ß
         0, 110, 111, 111, 111, 111, 111, 0,  0, 117, 117, 117, 117, 121,  0,  1,
        // 0xA0..0xAF: à á â ã ä å æ ç è é ê ë ì í î ï
        97, 97, 97, 97, 97, 97,  0, 99, 101, 101, 101, 101, 105, 105, 105, 105,
        // 0xB0..0xBF: ð ñ ò ó ô õ ö ÷ ø ù ú û ü ý þ ÿ
         0, 110, 111, 111, 111, 111, 111, 0,  0, 117, 117, 117, 117, 121,  0, 121,
    ]

    /// Lower case, without accents, ß as ss, spaces collapsed: what two spellings of a name are compared by.
    static func fold(_ s: String) -> String {
        if PerfFlags.useOld { return foldSlow(s) }
        var copy = s
        let fast: String? = copy.withUTF8 { buf in
            let n = buf.count
            if n == 0 { return "" }
            // Check if already folded ASCII (common for cached/pre-folded strings!)
            var alreadyClean = true
            var prevSpace = true
            for i in 0..<n {
                let b = buf[i]
                if b >= 128 || (b >= 65 && b <= 90) { alreadyClean = false; break }
                if b == 32 {
                    if prevSpace { alreadyClean = false; break }
                    prevSpace = true
                } else if b <= 32 {
                    alreadyClean = false; break
                } else {
                    prevSpace = false
                }
            }
            if alreadyClean && !prevSpace { return s }

            var out: [UInt8] = []
            out.reserveCapacity(n)
            var space = false
            var i = 0
            while i < n {
                let b = buf[i]
                if b < 128 {
                    if b == 32 || b == 9 || b == 10 || b == 13 || b == 11 || b == 12 {
                        space = true
                    } else {
                        if space && !out.isEmpty { out.append(32) }
                        space = false
                        out.append(b >= 65 && b <= 90 ? b + 32 : b)
                    }
                    i += 1
                } else if b == 0xC3 && i + 1 < n {
                    let b2 = buf[i + 1]
                    guard b2 >= 0x80 && b2 <= 0xBF else { return nil }
                    let mapped = latin1Fold[Int(b2 - 0x80)]
                    if mapped == 0 { return nil }
                    if space && !out.isEmpty { out.append(32) }
                    space = false
                    if mapped == 1 { // ß -> ss
                        out.append(115); out.append(115)
                    } else {
                        out.append(mapped)
                    }
                    i += 2
                } else if b == 0xC2 && i + 1 < n && buf[i + 1] == 0xA0 { // NBSP
                    space = true
                    i += 2
                } else {
                    return nil
                }
            }
            return String(decoding: out, as: UTF8.self)
        }
        return fast ?? foldSlow(s)
    }

    private static func foldSlow(_ s: String) -> String {
        var out = String.UnicodeScalarView(), space = false
        func put(_ u: Unicode.Scalar) {
            if space, !out.isEmpty { out.append(" ") }
            space = false
            out.append(u)
        }
        // (only the accents of Latin, Greek and Cyrillic go: other scripts' marks are part of their words)
        for u in s.lowercased().decomposedStringWithCanonicalMapping.unicodeScalars where !(0x300...0x36F).contains(u.value) {
            if u.properties.isWhitespace { space = true } else if u == "ß" { put("s"); put("s") } else { put(u) }
        }
        return String(out)
    }

    /// The words of a text in any script (letters and digits with their marks, folded).
    static func anyWords(_ s: String) -> [String] {
        var f = fold(s)
        if !PerfFlags.useOld {
            let ascii: [String]? = f.withUTF8 { buf in
                for b in buf where b >= 128 { return nil }
                var out: [String] = []
                var start = -1
                for i in 0..<buf.count {
                    let b = buf[i]
                    let isWord = (b >= 97 && b <= 122) || (b >= 48 && b <= 57)
                    if isWord {
                        if start < 0 { start = i }
                    } else if start >= 0 {
                        out.append(String(decoding: buf[start..<i], as: UTF8.self))
                        start = -1
                    }
                }
                if start >= 0 { out.append(String(decoding: buf[start..<buf.count], as: UTF8.self)) }
                return out
            }
            if let ascii { return ascii }
        }
        return f.unicodeScalars.split { u in
            switch u.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber, .letterNumber, .otherNumber,
                 .nonspacingMark, .spacingMark, .enclosingMark: return false
            default: return true
            }
        }.map { String(Substring($0)) }
    }

    /// Whether the text starts with the word, compared by code points: in Devanagari or Thai a word being typed ends in the
    /// middle of what Swift counts as one character.
    static func starts(_ text: String, with word: String) -> Bool { text.unicodeScalars.starts(with: word.unicodeScalars) }

    /// The words of a text (Latin letters and digits, folded), as the search compares names.
    static func words(_ s: String) -> [String] {
        var f = fold(s)
        if PerfFlags.useOld {
            return f.split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) }).map(String.init)
        }
        return f.withUTF8 { buf in
            var out: [String] = []
            var start = -1
            for i in 0..<buf.count {
                let b = buf[i]
                let isWord = (b >= 97 && b <= 122) || (b >= 48 && b <= 57)
                if isWord {
                    if start < 0 { start = i }
                } else if start >= 0 {
                    out.append(String(decoding: buf[start..<i], as: UTF8.self))
                    start = -1
                }
            }
            if start >= 0 { out.append(String(decoding: buf[start..<buf.count], as: UTF8.self)) }
            return out
        }
    }

    /// "pharmacies" → "pharmacy", "toilets" → "toilet": the same word for what is asked for and what is called.
    static func stem(_ w: String) -> String {
        if w.count > 4 && w.hasSuffix("ies") { return String(w.dropLast(3)) + "y" }
        if w.count > 3 && w.hasSuffix("s") && !w.hasSuffix("ss") { return String(w.dropLast()) }
        return w
    }
}

nonisolated extension LatLon {
    /// Rounded as the web's `toFixed`, so the same spot asks for the same answer.
    func fixed(_ digits: Int) -> LatLon {
        if PerfFlags.useOld {
            func fix(_ x: Double) -> Double { Double(String(format: "%.\(digits)f", x)) ?? x }
            return LatLon(lat: fix(lat), lon: fix(lon))
        }
        let scale: Double = switch digits {
        case 0: 1
        case 1: 10
        case 2: 100
        case 3: 1_000
        case 4: 10_000
        case 5: 100_000
        default: pow(10.0, Double(digits))
        }
        return LatLon(lat: (lat * scale).rounded(.toNearestOrEven) / scale,
                      lon: (lon * scale).rounded(.toNearestOrEven) / scale)
    }
}

nonisolated enum Distance {
    // (rounded half up, as the web does)
    private static func tenths(_ m: Double) -> String {
        if PerfFlags.useOld { return String(format: "%.1f km", (m / 100 + 0.5).rounded(.down) / 10) }
        let t = Int((m / 100 + 0.5).rounded(.down))
        return "\(t / 10).\(abs(t % 10)) km"
    }
    private static func tens(_ m: Double) -> Int { Int((m / 10 + 0.5).rounded(.down)) * 10 }

    /// The place search's words (src/places.ts `formatDistance`): "120 m", "1.4 km", "12 km".
    static func place(_ m: Double) -> String {
        if m < 950 { return "\(max(10, tens(m))) m" }
        if m < 9950 { return tenths(m) }
        return "\(Int((m / 1000 + 0.5).rounded(.down))) km"
    }

    /// The other rows' (src/util.ts `fmtDist`): "850 m", "1.2 km" (to 10 m, at least 10 m).
    static func engine(_ m: Double) -> String { tens(m) >= 1000 ? tenths(m) : "\(max(10, tens(m))) m" }
}
