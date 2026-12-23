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
    /// Lower case, without accents, ß as ss, spaces collapsed: what two spellings of a name are compared by.
    static func fold(_ s: String) -> String {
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
        fold(s).unicodeScalars.split { u in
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
        fold(s).split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) }).map(String.init)
    }

    /// "pharmacies" → "pharmacy", "toilets" → "toilet": the same word for what is asked for and what is called.
    static func stem(_ w: String) -> String {
        if w.count > 4 && w.hasSuffix("ies") { return String(w.dropLast(3)) + "y" }
        if w.count > 3 && w.hasSuffix("s") && !w.hasSuffix("ss") { return String(w.dropLast()) }
        return w
    }
}

nonisolated enum Distance {
    /// The place search's words: "120 m", "1.4 km", "12 km".
    static func place(_ m: Double) -> String {
        if m < 950 { return "\(Int(max(10, (m / 10).rounded() * 10))) m" }
        if m < 9950 { return String(format: "%.1f km", m / 1000) }
        return "\(Int((m / 1000).rounded())) km"
    }

    /// The engine's rows: "850 m", "1.2 km" (to 10 m, at least 10 m).
    static func engine(_ m: Double) -> String {
        m >= 1000 ? String(format: "%.1f km", m / 1000) : "\(Int(max(10, (m / 10).rounded() * 10))) m"
    }
}
