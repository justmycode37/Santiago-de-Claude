import Foundation
import Observation
import os
import SwiftProtobuf

/// The stops round you and their departures as they were last read, kept on the device: Now has them in the app's first picture, with their time and never as live,
/// and asks anew. They tell where you were, and go with the search history and with the permission to know where you are.
nonisolated struct NearbyKept: Codable, Sendable {
    struct Entry: Codable, Sendable {
        var id: String
        var name: String
        var lat: Double
        var lon: Double
        /// A `Kante_V1_DeparturesResponse` with the next departures only (`pack`).
        var board: Data
    }

    var lat: Double
    var lon: Double
    var isRough: Bool
    /// When they were read, in Unix seconds.
    var at: Double
    var entries: [Entry]

    static let key = "santiago.nearby.v1"
    /// Older ones are not shown, and go from the device as the app is opened (`current`).
    static let maxS = NowKept.maxS
    /// Of each stop.
    static let maxDepartures = 48

    private static let writeLock = OSAllocatedUnfairLock<Int>(initialState: 0)

    /// Another one after each `forget`: what was about to be written then is not.
    static var currentGeneration: Int { writeLock.withLock { $0 } }

    static func read(_ defaults: UserDefaults = .standard) -> NearbyKept? {
        guard let data = defaults.data(forKey: key),
              let kept = try? JSONDecoder().decode(NearbyKept.self, from: data),
              kept.at.isFinite, kept.lat.isFinite, kept.lon.isFinite,
              !kept.entries.isEmpty else { return nil }
        return kept
    }

    /// Those to be shown at `now`, in Unix seconds. What is too old, or cannot be read, is deleted.
    static func current(_ defaults: UserDefaults = .standard, now: Double) -> NearbyKept? {
        guard defaults.object(forKey: key) != nil else { return nil }
        if let kept = read(defaults), kept.isValid(at: now) { return kept }
        nonisolated(unsafe) let defaults = defaults
        writeLock.withLock { _ in defaults.removeObject(forKey: key) }
        return nil
    }

    /// The next departures of an answer, with the platforms they leave from.
    static func pack(_ response: Kante_V1_DeparturesResponse, now: Double) -> Data? {
        let cutoff = now - NearbyBoard.graceS
        let list = response.departures
            .filter { Double($0.dep) >= cutoff }
            .sorted { $0.dep < $1.dep }
            .prefix(maxDepartures)
        guard !list.isEmpty else { return nil }
        var trimmed = Kante_V1_DeparturesResponse()
        trimmed.departures = Array(list)
        let usedQuays = Set(list.compactMap { $0.quayID.isEmpty ? nil : $0.quayID })
        if !usedQuays.isEmpty {
            trimmed.quays = response.quays.filter { usedQuays.contains($0.id) }
        }
        return try? trimmed.serializedData()
    }

    /// Not once they were deleted since `generation` was asked for.
    @discardableResult
    func writeIfCurrent(generation: Int, _ defaults: UserDefaults = .standard) -> Bool {
        guard !entries.isEmpty, let data = try? JSONEncoder().encode(self) else { return false }
        nonisolated(unsafe) let defaults = defaults
        return Self.writeLock.withLock { current in
            guard current == generation else { return false }
            defaults.set(data, forKey: Self.key)
            return true
        }
    }

    /// - Parameter now: Unix seconds
    func isValid(at now: Double) -> Bool {
        abs(now - at) < Self.maxS && !entries.isEmpty
    }

    /// How many times they were deleted since the app started: who has them in memory lets go of them too.
    @MainActor static var deletions: Int { NearbyKeptMemory.shared.deletions }

    @MainActor static func forget(_ defaults: UserDefaults = .standard) {
        nonisolated(unsafe) let defaults = defaults
        writeLock.withLock { current in
            current += 1
            defaults.removeObject(forKey: key)
        }
        NearbyKeptMemory.shared.bump()
    }
}

/// (observed: a page that shows them lets go of them at once)
@Observable
private final class NearbyKeptMemory {
    static let shared = NearbyKeptMemory()
    private(set) var deletions = 0
    func bump() { deletions += 1 }
}
