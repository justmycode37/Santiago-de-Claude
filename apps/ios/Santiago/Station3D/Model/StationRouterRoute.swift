import Foundation

nonisolated extension StationRouter {
    // MARK: - route

    /// The quickest walk from one endpoint to the other; nil when an endpoint cannot be found, or the two are not
    /// connected even ignoring closures.
    /// - Parameter isDrawn: with the line one walks on the floors (`crates/ways/src/shape.rs`); who only compares ways needs none.
    static func route(_ model: Station3D.Model, from: Endpoint, to: Endpoint, prefs: Prefs = Prefs(),
                      isDrawn: Bool = true) -> Route?
    {
        let what = isDrawn && model.floor != nil ? "walk" : "route"
        guard let r = ask(prepare(model), what, from, to, prefs: prefs, directions: true)?.directions
        else { return nil }
        return Route(
            points: r.points, nodes: r.nodes, length: r.length, seconds: r.seconds,
            steps: r.steps.map(\.step), dists: r.dists, edges: r.edges,
            fromDist: r.fromDist, toDist: r.toDist,
            isLaid: r.laid, graph: r.graph.map { ($0.point, $0.index) }, same: r.same,
            relaxed: r.relaxed, closed: r.closed, incomplete: r.incomplete,
            throughClosed: r.throughClosed, blocked: r.blocked,
            fromAssumed: r.fromAssumed, toAssumed: r.toAssumed,
            notice: AppText.language == .english ? r.notice : r.notice.map { _ in
                r.said.map(\.localized).joined(separator: " ")
            },
            fromStop: r.fromStop.map { model.stops[$0] }, toStop: r.toStop.map { model.stops[$0] },
            fromSectors: r.fromSectors, toSectors: r.toSectors, fromAt: r.fromAt, toAt: r.toAt
        )
    }

    struct Plan {
        var r: Walked
        var incomplete: Bool { r.incomplete }
        var through: Bool { r.through }
    }

    static func plan(_ model: Station3D.Model, _ from: Endpoint, _ to: Endpoint, _ prefs: Prefs,
                     isDrawn: Bool = false) -> Plan?
    {
        ask(prepare(model), isDrawn && model.floor != nil ? "walk" : "route", from, to, prefs: prefs)?.route
            .map { Plan(r: $0) }
    }

    // MARK: - Sector times

    /// For each sector of a platform the walk from there to `to` (one backward search from the destination).
    static func sectorTimes(_ model: Station3D.Model, from: Endpoint, to: Endpoint,
                            prefs: Prefs = Prefs()) -> SectorTimes?
    {
        ask(prepare(model), "sectors", from, to, prefs: prefs)?.times
    }
}
