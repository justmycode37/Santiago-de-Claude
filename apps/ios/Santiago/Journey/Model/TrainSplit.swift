import Foundation

/// A train that divides on the way (apps/web/src/train-split.ts): the part that goes on to where you go.
nonisolated struct TrainSplit: Sendable, Equatable, Decodable {
    /// The leg (of the ride's legs) on which the train goes on as your part.
    var next: Int
    /// The station where it divides.
    var at: String
    /// Where your part goes: the section to board.
    var destination: String

    /// Swiss headsigns list coupled destinations with "|". The formation can omit the country marker.
    static func destinationKey(_ s: String) -> String {
        Rules.ask(.formation, ["destination": s]) ?? ""
    }

    private struct Leg: Encodable {
        var rail, stay: Bool
        var from, to, station, headsign: String
    }

    init?(legs: [Kante_V1_RideLeg]) {
        guard legs.count > 1 else { return nil }
        let input = legs.map {
            Leg(rail: $0.line.mode == .rail, stay: $0.stayOnBoard, from: $0.from.quay.stationID,
                to: $0.to.quay.stationID, station: $0.from.quay.stationName, headsign: $0.headsign)
        }
        guard let split: TrainSplit = Rules.ask(.formation, ["split": input]) else { return nil }
        self = split
    }
}
