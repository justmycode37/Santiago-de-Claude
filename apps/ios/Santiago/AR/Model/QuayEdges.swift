import Foundation

/// Scan uses the same assignment of quays to map edges as the departure board.
nonisolated enum QuayEdges {
    /// The engine's departures at a stop, as Scan lists them: soonest first, without the cancelled ones.
    static func departures(_ st: PlatformStop, _ res: Kante_V1_DeparturesResponse) -> [ScanDeparture] {
        let board = BoardStop(edges: st.edges.map { .init(key: $0.key, coordinate: $0.coordinate) })
        let edges = DepartureBoard.edges(of: res.quays, at: board)
        return res.departures.filter { !$0.cancelled }.sorted { $0.dep < $1.dep }.map { d in
            ScanDeparture(id: "\(d.tripID)|\(d.serviceDate)|\(d.seq)", time: Date(kante: d.dep),
                          late: d.live && d.hasAimedDep ? max(0, (Int(d.dep) - Int(d.aimedDep)) / 60) : 0,
                          line: ShownLine(d.line, to: d.headsign), to: d.headsign, edges: edges[d.quayID] ?? [])
        }
    }
}
