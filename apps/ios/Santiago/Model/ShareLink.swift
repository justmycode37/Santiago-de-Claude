import Foundation

/// Cross-platform compact trip share link codec matching Web & Android byte-for-byte.
///
/// JSON schema (version 1):
/// `{"v":1,"f":{"i":"...","n":"...","y":46.9488,"x":7.4391},"t":{...},"via":[...],"at":1767000000,"ab":false,"w":["IC8|8507000|1767000000|8503000"]}`
/// Encoded with unpadded URL-safe Base64 (`-`, `_`, no `=`) into `#trip=<b64url>` or `?trip=<b64url>`.
nonisolated struct SharedTripPayload: Equatable, Sendable {
    static let currentVersion = 1
    static let defaultWebBase = URL(string: "https://justmycode37.github.io/Santiago-de-Claude/")!
    static let maxPayloadBytes = 8 * 1024

    var from: AppPlace
    var to: AppPlace
    var via: [AppPlace]
    var at: UInt32?
    var arriveBy: Bool
    var wantedRides: [String]

    init(
        from: AppPlace,
        to: AppPlace,
        via: [AppPlace] = [],
        at: UInt32? = nil,
        arriveBy: Bool = false,
        wantedRides: [String] = []
    ) {
        self.from = from
        self.to = to
        self.via = via
        self.at = at
        self.arriveBy = arriveBy
        self.wantedRides = wantedRides
    }

    init(journey: JourneySummary, from: AppPlace, to: AppPlace, via: [AppPlace] = [], arriveBy: Bool = false) {
        self.from = from
        self.to = to
        self.via = via
        self.at = arriveBy ? journey.arr : journey.dep
        self.arriveBy = arriveBy
        self.wantedRides = journey.shareRideTokens
    }

    /// Converts compact share ride tokens (`"LINE|FROM|DEP|TO"`) into a Kante `Wanted` message
    /// (`"st:FROM|DEP|st:TO|LINE"` joined by spaces).
    var kanteWanted: Kante_V1_Wanted? {
        let converted = wantedRides.compactMap { token -> String? in
            let parts = token.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 4 else { return nil }
            let line = parts[0]
            let fromID = parts[1].hasPrefix("st:") ? parts[1] : "st:\(parts[1])"
            let dep = parts[2]
            let toID = parts[3].hasPrefix("st:") ? parts[3] : "st:\(parts[3])"
            guard !line.isEmpty, !dep.isEmpty else { return nil }
            return "\(fromID)|\(dep)|\(toID)|\(line)"
        }
        guard !converted.isEmpty else { return nil }
        var wanted = Kante_V1_Wanted()
        wanted.rides = converted.joined(separator: " ")
        return wanted
    }
}

/// Errors raised when decoding a shared trip link.
nonisolated enum ShareLinkError: Error, Equatable, Sendable {
    case missingTripParameter
    case invalidBase64
    case payloadTooLarge
    case invalidJSON
    case unsupportedVersion(Int)
    case invalidCoordinates
}

/// Stateless encoder/decoder for Santiago share links.
nonisolated enum ShareLinkCodec {
    private struct WirePlace: Codable {
        var i: String?
        var n: String
        var y: Double
        var x: Double

        init(place: AppPlace) {
            self.i = place.id.hasPrefix("coord:") ? nil : place.id
            self.n = place.name
            self.y = Self.roundCoord(place.point.lat)
            self.x = Self.roundCoord(place.point.lon)
        }

        func toAppPlace() throws -> AppPlace {
            let point = GeoPoint(lat: y, lon: x)
            guard point.isValid else {
                throw ShareLinkError.invalidCoordinates
            }
            if let id = i, !id.isEmpty {
                let kind: AppPlaceKind = id.hasPrefix("st:") ? .station : .address
                return AppPlace(id: id, kind: kind, name: n.isEmpty ? id : n, point: point)
            }
            return AppPlace.coordinate(point, name: n.isEmpty ? nil : n)
        }

        private static func roundCoord(_ value: Double) -> Double {
            (value * 100_000.0).rounded() / 100_000.0
        }
    }

    private struct WirePayload: Codable {
        var v: Int
        var f: WirePlace
        var t: WirePlace
        var via: [WirePlace]?
        var at: UInt32?
        var ab: Bool?
        var w: [String]?
    }

    /// Encodes a payload into an unpadded URL-safe Base64 string.
    static func encodeToken(_ payload: SharedTripPayload) throws -> String {
        guard payload.from.point.isValid, payload.to.point.isValid,
              payload.via.allSatisfy(\.point.isValid)
        else {
            throw ShareLinkError.invalidCoordinates
        }
        let wire = WirePayload(
            v: SharedTripPayload.currentVersion,
            f: WirePlace(place: payload.from),
            t: WirePlace(place: payload.to),
            via: payload.via.isEmpty ? nil : payload.via.map(WirePlace.init(place:)),
            at: payload.at,
            ab: payload.arriveBy,
            w: payload.wantedRides.isEmpty ? nil : payload.wantedRides
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let json = try encoder.encode(wire)
        return base64URLEncode(json)
    }

    /// Encodes a payload into a shareable HTTPS URL (`.../#trip=<base64url>`).
    static func encodeURL(_ payload: SharedTripPayload, baseURL: URL = SharedTripPayload.defaultWebBase) throws -> URL {
        let token = try encodeToken(payload)
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.fragment = "trip=\(token)"
        guard let url = components?.url else {
            throw ShareLinkError.invalidJSON
        }
        return url
    }

    /// Decodes a shared trip from a full URL (`#trip=...`, `?trip=...`, `santiago://...`).
    static func decode(url: URL) throws -> SharedTripPayload {
        guard let token = extractTripToken(from: url) else {
            throw ShareLinkError.missingTripParameter
        }
        return try decodeToken(token)
    }

    /// Decodes a raw unpadded URL-safe Base64 token into a `SharedTripPayload`.
    static func decodeToken(_ token: String) throws -> SharedTripPayload {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= SharedTripPayload.maxPayloadBytes else {
            throw trimmed.isEmpty ? ShareLinkError.missingTripParameter : ShareLinkError.payloadTooLarge
        }
        guard let data = base64URLDecode(trimmed) else {
            throw ShareLinkError.invalidBase64
        }
        guard data.count <= SharedTripPayload.maxPayloadBytes else {
            throw ShareLinkError.payloadTooLarge
        }
        let wire: WirePayload
        do {
            wire = try JSONDecoder().decode(WirePayload.self, from: data)
        } catch {
            throw ShareLinkError.invalidJSON
        }
        guard wire.v == SharedTripPayload.currentVersion else {
            throw ShareLinkError.unsupportedVersion(wire.v)
        }
        let from = try wire.f.toAppPlace()
        let to = try wire.t.toAppPlace()
        let via = try (wire.via ?? []).map { try $0.toAppPlace() }
        return SharedTripPayload(
            from: from,
            to: to,
            via: via,
            at: wire.at,
            arriveBy: wire.ab ?? false,
            wantedRides: wire.w ?? []
        )
    }

    static func extractTripToken(from url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        if let fragment = components.fragment, !fragment.isEmpty {
            for part in fragment.split(separator: "&") {
                let pair = part.split(separator: "=", maxSplits: 1)
                if pair.count == 2, pair[0] == "trip" {
                    return String(pair[1]).removingPercentEncoding ?? String(pair[1])
                }
            }
        }
        if let item = components.queryItems?.first(where: { $0.name == "trip" }), let value = item.value {
            return value
        }
        return nil
    }

    static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func base64URLDecode(_ string: String) -> Data? {
        var standard = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = standard.count % 4
        if remainder == 1 {
            return nil
        }
        if remainder > 0 {
            standard.append(String(repeating: "=", count: 4 - remainder))
        }
        return Data(base64Encoded: standard)
    }
}
