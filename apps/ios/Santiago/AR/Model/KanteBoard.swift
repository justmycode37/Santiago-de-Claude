import Foundation

/// The Kante engine's answers as the AR camera's inputs (apps/web/src/artrack.ts `boardOf`).
nonisolated extension VehicleBoard {
    /// `Due`'s answer as a board; entries without a line or headsign are left out (nothing to compare a display with).
    init(due d: Kante_V1_DueResponse, at: Double) {
        self.init(
            at: at,
            entries: d.due.filter { $0.hasLine && !$0.line.name.isEmpty && !$0.headsign.isEmpty }
                .map(BoardEntry.init(due:)),
            complete: d.complete
        )
    }
}

nonisolated extension BoardEntry {
    init(due x: Kante_V1_Due) {
        let state: State?
        switch x.state {
        case .approaching: state = .approaching
        case .atStop: state = .atStop
        case .departed: state = .departed
        default: state = nil
        }
        self.init(tripID: x.tripID, serviceDate: x.serviceDate, line: x.line.name, headsign: x.headsign, vias: x.vias,
                  quayID: x.quayID, quayLabel: x.quayLabel, state: state, etaS: Double(x.etaS),
                  dep: x.hasDep ? Double(x.dep) : nil, pickup: x.pickup, cancelled: x.cancelled,
                  servesTo: x.hasServesTo ? x.servesTo : nil, live: x.hasDelayS)
    }
}

nonisolated enum KanteAR {
    /// What is due at a stop (or around a spot), for the vehicle labels: before 300 s, so a late vehicle timed as
    /// departed is still on the board (and still blocks green for a twin display).
    static func dueRequest(station: String?, near: Kante_V1_Coord?, to: String?,
                           limit: UInt32 = 80) -> Kante_V1_DueRequest
    {
        var r = Kante_V1_DueRequest()
        if let station, !station.isEmpty { r.station = station } else if let near { r.near = near; r.radius = 200 }
        if let to, !to.isEmpty { r.to = to }
        r.before = 300
        r.after = 900
        r.limit = limit
        return r
    }

    /// The display a vehicle on the board shows, as the matcher's candidate.
    static func candidates(_ board: VehicleBoard) -> [DisplayCandidate] {
        board.entries.filter { !$0.cancelled }.map { DisplayCandidate(
            line: $0.line,
            destination: $0.headsign,
            vias: $0.vias
        ) }
    }
}
