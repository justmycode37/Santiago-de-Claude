import Foundation

/// Following a route: where a position is along it (station-route.ts `snap`), and why there is none.
nonisolated extension StationRouter {
    /// JavaScript's `Math.round` (halves go up, also below zero), so that numbers read as on the web.
    static func jsRound(_ v: Double) -> Double {
        (v + 0.5).rounded(.down)
    }

    /// A position projected on a route.
    struct Snap: Codable, Hashable, Sendable {
        /// The piece points[index] → points[index + 1], and how far along it (0…1).
        var index: Int
        var t: Double
        var point: XYL
        /// Metres from the position to `point`.
        var dist: Double
        /// Metres walked and left to walk.
        var along: Double
        var remaining: Double
        var step: Int
        /// The furthest you have been along the route.
        var progress: Double
    }

    struct StepRange: Encodable {
        let kind: String, from: Int, to: Int
    }
    struct FollowRequest: Encodable {
        var points: [XYL], dists: [Double], steps: [StepRange]
        var xy: XY, bbox: SIMD4<Double>
        var hint: Snap?, level: Double?, accuracy: Double?
        var current: Int, candidate: Int, seen: Int
        var manualAgo: Double?, playing: Bool
    }
    struct FollowResult: Decodable {
        let away: Double?
        let accuracy: Double?, snap: Snap?, onWay: Bool?
        let candidate: Int?, seen: Int?, turn: Int?
    }

    /// Why there is no route, or only one that ends early or leads through something closed.
    enum Why: String, Sendable {
        case unknownStop = "unknown-stop", unknownEntrance = "unknown-entrance", unknownNode = "unknown-node",
             unknownPosition = "unknown-position"
        case notConnected = "not-connected", closed
    }

    static func why(_ model: Station3D.Model, from: Endpoint, to: Endpoint, prefs: Prefs = Prefs()) -> Why? {
        guard !model.graph.nodes.isEmpty else { return .unknownPosition }
        let reply = ask(prepare(model), "route", from, to, prefs: prefs)
        guard let r = reply?.route else { return reply?.fail.flatMap(Why.init(rawValue:)) ?? .notConnected }
        return r.incomplete || r.through ? .closed : nil
    }

    /// Prepares a model ahead of its first route.
    static func warm(_ model: Station3D.Model) {
        _ = prepare(model).closed(on: today())
    }
}
