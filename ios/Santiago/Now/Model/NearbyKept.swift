import Foundation
import SwiftProtobuf

/// The last nearby stops and their departure boards, kept on the device so the Now page shows them on the very first
/// frame (marked with their time, never as live) and refreshes them quietly. They tell where you were: they are deleted
/// with the search history and whenever location permission is revoked.
nonisolated struct NearbyKept: Codable, Sendable {
    struct Entry: Codable, Sendable {
        var id: String
        var name: String
        var lat: Double
        var lon: Double
        var distance: Double
        /// Serialized `Kante_V1_DeparturesResponse`, trimmed to upcoming departures to stay tiny.
        var board: Data
    }

    var lat: Double
    var lon: Double
    var isRough: Bool
    /// Unix seconds when the boards were read.
    var at: Double
    var entries: [Entry]

    static let key = "santiago.nearby.v1"
    /// Not shown when older than this (matches `NowKept.maxS`).
    static let maxS = 12 * 3600.0
    /// Keep at most this many upcoming departures per stop (~1–2 KB each).
    static let maxDepartures = 48

    static func read(_ defaults: UserDefaults = .standard) -> NearbyKept? {
        guard let data = defaults.data(forKey: key),
              let kept = try? JSONDecoder().decode(NearbyKept.self, from: data),
              kept.at.isFinite, kept.lat.isFinite, kept.lon.isFinite,
              !kept.entries.isEmpty else { return nil }
        return kept
    }

    /// Trims a raw departures response to upcoming departures and serializes it compactly.
    static func pack(_ response: Kante_V1_DeparturesResponse, now: Double) -> Data? {
        var trimmed = Kante_V1_DeparturesResponse()
        let cutoff = now - NearbyBoard.graceS
        var list: [Kante_V1_Departure] = []
        list.reserveCapacity(min(response.departures.count, maxDepartures))
        for d in response.departures {
            let t = Double(d.dep)
            if t >= cutoff {
                list.append(d)
                if list.count >= maxDepartures { break }
            }
        }
        guard !list.isEmpty else { return nil }
        trimmed.departures = list
        return try? trimmed.serializedData()
    }

    func write(_ defaults: UserDefaults = .standard) {
        guard !entries.isEmpty, let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.key)
    }

    /// Whether this snapshot is fresh enough to display at `now` (Unix seconds).
    func isValid(at now: Double) -> Bool {
        abs(now - at) < Self.maxS && !entries.isEmpty
    }

    /// How many times they were deleted since the app started: who has them in memory lets go of them too.
    @MainActor private(set) static var deletions = 0

    @MainActor static func forget(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
        deletions += 1
    }
}
