import Foundation

/// The links a place is shared with: Apple Maps', which every phone and browser opens (and Santiago, `SharedPlace`).
nonisolated enum PlaceLinks {
    static func share(name: String, lat: Double, lon: Double) -> URL? {
        guard lat.isFinite, lon.isFinite, var c = URLComponents(string: "https://maps.apple.com/") else { return nil }
        c.queryItems = [
            URLQueryItem(name: "ll", value: String(format: "%.5f,%.5f", lat, lon)),
            URLQueryItem(name: "q", value: name)
        ]
        // (a plus in a name is a plus, not a space)
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url
    }
}

extension PlaceLinks {
    static func share(_ p: AppPlace) -> URL? {
        share(name: p.name, lat: p.latitude, lon: p.longitude)
    }
}
