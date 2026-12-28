import Foundation

/// A train that divides on the way (apps/web/src/train-split.ts): the part that goes on to where you go.
nonisolated struct TrainSplit: Sendable, Equatable {
    /// The leg (of the ride's legs) on which the train goes on as your part.
    var next: Int
    /// The station where it divides.
    var at: String
    /// Where your part goes: the section to board.
    var destination: String

    /// Swiss headsigns list coupled destinations with "|". The formation can omit the country marker.
    static func destinationKey(_ s: String) -> String {
        s.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacing(#/\s+\((I|D|F|A)\)$/#, with: "").replacing(#/\s+/#, with: " ").lowercased()
    }

    init?(legs: [Kante_V1_RideLeg]) {
        for i in legs.indices.dropFirst() {
            let before = legs[i - 1], leg = legs[i], here = leg.from.quay
            guard leg.stayOnBoard, before.line.mode == .rail, leg.line.mode == .rail,
                  !here.stationID.isEmpty, here.stationID == before.to.quay.stationID,
                  !here.stationName.isEmpty else { continue }
            let parts = before.headsign.split(separator: "|", omittingEmptySubsequences: false)
                .map { Self.destinationKey(String($0)) }
            guard parts.count >= 2, !parts.contains(""), Set(parts).count == parts.count,
                  parts.contains(Self.destinationKey(leg.headsign)) else { continue }
            next = i
            at = here.stationName
            destination = leg.headsign.trimmingCharacters(in: .whitespaces)
            return
        }
        return nil
    }
}
