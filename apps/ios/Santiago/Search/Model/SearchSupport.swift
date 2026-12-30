import CoreLocation
import Foundation

/// A point on the map as two numbers, so results stay Hashable, Codable and Sendable.
nonisolated struct LatLon: Hashable, Codable, Sendable {
    var lat: Double
    var lon: Double

    init(lat: Double, lon: Double) {
        self.lat = lat; self.lon = lon
    }
    init(_ c: CLLocationCoordinate2D) {
        lat = c.latitude; lon = c.longitude
    }

    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }

    /// Great-circle distance in kilometres.
    func km(to o: LatLon) -> Double {
        let r = Double.pi / 180
        let dLat = (o.lat - lat) * r, dLon = (o.lon - lon) * r
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(lat * r) * cos(o.lat * r) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * 6371.0 * asin(min(1, h.squareRoot()))
    }

    func metres(to o: LatLon) -> Double {
        km(to: o) * 1000
    }

    /// Whether the point lies in Switzerland or Liechtenstein (a rough box: pins can only be dropped there).
    var inSwitzerland: Bool { lat > 45.7 && lat < 47.9 && lon > 5.8 && lon < 10.6 }
}

/// Text helpers the search shares (apps/web/src/app/search-places.ts, apps/web/src/search-history.ts).
nonisolated enum Folding {
    /// Lower case, without accents, ß as ss, spaces collapsed: what two spellings of a name are compared by.
    static func fold(_ s: String) -> String {
        Rules.ask(.searchIntent, ["fold": s]) ?? s.lowercased()
    }

    static func many(_ values: [String]) -> [String] {
        Rules.ask(.searchIntent, ["foldMany": values]) ?? values.map { $0.lowercased() }
    }

    /// Only its letters and digits: "St. Moritz" and "st moritz", "Hoch-Ybrig" and "Hochybrig" are the same.
    static func plain(_ s: String) -> String {
        fold(s).filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// The words of a text in any script (letters and digits with their marks, folded).
    static func anyWords(_ s: String) -> [String] {
        Rules.ask(.searchIntent, ["words": s]) ?? []
    }

    /// The words of a text (Latin letters and digits, folded), as the search compares names.
    static func words(_ s: String) -> [String] {
        fold(s).split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) }).map(String.init)
    }

    /// "pharmacies" → "pharmacy", "toilets" → "toilet": the same word for what is asked for and what is called.
    static func stem(_ w: String) -> String {
        Rules.ask(.searchIntent, ["stem": w]) ?? w
    }
}

nonisolated extension LatLon {
    /// Rounded as the web's `toFixed`, so the same spot asks for the same answer.
    func fixed(_ digits: Int) -> LatLon {
        func fix(_ x: Double) -> Double {
            Double(String(format: "%.\(digits)f", x)) ?? x
        }
        return LatLon(lat: fix(lat), lon: fix(lon))
    }
}

nonisolated enum Distance {
    // (rounded half up, as the web does)
    private static func tenths(_ m: Double) -> String {
        String(format: "%.1f km", (m / 100 + 0.5).rounded(.down) / 10)
    }
    private static func tens(_ m: Double) -> Int {
        Int((m / 10 + 0.5).rounded(.down)) * 10
    }

    /// The place search's words (apps/web/src/places.ts `formatDistance`): "120 m", "1.4 km", "12 km".
    static func place(_ m: Double) -> String {
        if m < 950 { return "\(max(10, tens(m))) m" }
        if m < 9950 { return tenths(m) }
        return "\(Int((m / 1000 + 0.5).rounded(.down))) km"
    }

    /// The other rows' (apps/web/src/util.ts `fmtDist`): "850 m", "1.2 km" (to 10 m, at least 10 m).
    static func engine(_ m: Double) -> String {
        tens(m) >= 1000 ? tenths(m) : "\(max(10, tens(m))) m"
    }
}
