import Foundation

nonisolated extension StationRouter {
    /// JavaScript's `Math.round` (halves go up, also below zero), so that numbers read as on the web.
    static func jsRound(_ v: Double) -> Double {
        (v + 0.5).rounded(.down)
    }

    /// Why there is no route, or only one that ends early or leads through something closed.
    enum Why: String, Sendable {
        case unknownStop = "unknown-stop", unknownEntrance = "unknown-entrance", unknownNode = "unknown-node",
             unknownPosition = "unknown-position"
        case notConnected = "not-connected", closed
    }

    static func why(_ model: Station3D.Model, from: Endpoint, to: Endpoint, prefs: Prefs = Prefs()) -> Why? {
        guard !model.graph.nodes.isEmpty else { return .unknownPosition }
        let reply = ask(model, "route", from, to, prefs: prefs)
        guard let r = reply?.route else { return reply?.fail.flatMap(Why.init(rawValue:)) ?? .notConnected }
        return r.incomplete || r.through ? .closed : nil
    }
}
