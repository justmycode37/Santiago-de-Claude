import Foundation

/// A pin or search read on the device, including in the share extension.
nonisolated struct SharedPlace: Equatable, Sendable {
    var at: LatLon?
    var name: String?
    var q: String?
    var inside = true

    struct Shared: Equatable, Codable, Sendable {
        var title: String?
        var text: String?
        var url: String?
    }

    static let maxField = 4000
    static let webApp = "https://justmycode37.github.io/Santiago-de-Claude/"

    init?(_ shared: Shared) {
        struct Result: Decodable { var at: [Double]?, name: String?, q: String? }
        struct Resolve: Encodable {
            var fields: Shared
            let site = SharedPlace.webApp
            let server = OwnServer.address
        }
        struct Answer: Decodable { let place: Result?, inside: Bool }
        guard let answer: Answer = Rules.ask(.incoming, ["resolve": Resolve(fields: shared)]),
              let p = answer.place else { return nil }
        at = p.at.map { LatLon(lat: $0[1], lon: $0[0]) }
        inside = answer.inside
        name = p.name
        q = p.q
    }

    init(at: LatLon? = nil, name: String? = nil, q: String? = nil) {
        self.at = at
        self.name = name
        self.q = q
    }

    static func shared(hash: String, search: String) -> Shared? {
        Rules.ask(.incoming, ["fields": ["hash": hash, "search": search]])
    }

    /// Reads fields alone. AppLink validates the full address before acting on it.
    static func shared(url: URL) -> Shared? {
        shared(hash: url.fragment(percentEncoded: true) ?? "", search: url.query(percentEncoded: true) ?? "")
    }
}
